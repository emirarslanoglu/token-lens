import Foundation

/// Reads local activity from Claude Code session transcripts
/// (`~/.claude/projects/**/*.jsonl`).
///
/// Only timestamps, session, request and message identifiers, model
/// identifiers, token counts, effort, the session's folder and whether a
/// subagent, skill or MCP server was involved are decoded. Prompts, assistant text, tool inputs, and
/// file contents are never decoded or kept.
///
/// Claude Code writes one line per content block of a response, repeating
/// the same usage on each, so responses are de-duplicated by
/// `(message.id, requestId)`. Token counts include cache reads and writes
/// as recorded locally; they're activity, not billing.
struct ClaudeSessionReader: Sendable {
    struct Result: Sendable, Equatable {
        /// Today's activity.
        var activity: ActivitySummary
        var history: ActivityHistory
        var hasSessionFiles: Bool
        /// The latest limit Claude Code reported hitting, per window.
        var limitHits: [ClaudeLimitHit] = []
    }

    private let cache = IncrementalFileCache<ClaudeSessionFileState>()
    private let memo = ReadingMemo<Result>()
    private let indexFolder: URL?

    /// - Parameter indexFolder: Where to remember what was read between
    ///   launches; `nil` to read everything again.
    init(indexFolder: URL? = nil) { self.indexFolder = indexFolder }

    func activity(roots: [URL], period: ActivityPeriod) async -> Result {
        let since = period.start
        let files = SessionFileFinder.jsonlFiles(in: roots, modifiedSince: since)
        let index = SessionIndex(ClaudeSessionFileState.codec, roots: roots, base: indexFolder)
        await cache.retain(only: Set(files.map(\.url)), savingTo: index)
        if let index { await cache.saveQuiet(to: index) }
        if let known = memo.value(files: files, period: period) { return known }
        var isComplete = true

        var batches: [[ActivityRecord]] = []
        var hits: [String: ClaudeLimitHit] = [:]
        for file in files {
            let key = file.url.lastPathComponent
            let directories = file.url.deletingLastPathComponent().pathComponents
            do {
                let state = try await cache.state(
                    for: file,
                    index: index,
                    initial: { ClaudeSessionFileState() },
                    // The index serves All Time as well, so it needs every record.
                    prune: { if index == nil { $0.records.discard(before: since) } },
                    fold: { line, state in
                        ClaudeSessionParser.fold(line, into: &state, fileKey: key, directories: directories,
                                                 since: index == nil ? since : Date(timeIntervalSince1970: 0))
                    }
                )
                batches.append(state.records)
                for hit in state.limitHits.values where hit.observedAt >= (hits[hit.window.id]?.observedAt ?? .distantPast) {
                    hits[hit.window.id] = hit
                }
            } catch {
                isComplete = false
                Log.provider.debug("Skipped an unreadable Claude Code session file")
            }
        }
        // The last 30 days show what is on this Mac. All Time also counts
        // sessions Claude Code has deleted since.
        if period.isAllTime, let index { batches += index.deletedSessions().map(Self.named) }
        // Joined rather than copied into one array of a month of records.
        let records = CanonicalRecords(batches.joined(), since: since)
        let result = Result(
            activity: ActivitySummary(records: records, since: period.today),
            history: ActivityHistory(records: records, period: period),
            hasSessionFiles: !files.isEmpty,
            limitHits: hits.values.sorted { $0.window.id < $1.window.id }
        )
        if isComplete { memo.store(result, files: files, period: period) }
        return result
    }
}

extension ClaudeSessionReader {
    /// Readings written before version 2 don't say which session they are
    /// of. A session's file is named after it; a subagent's isn't, so those
    /// responses count toward totals only.
    static func named(_ deleted: (name: String?, records: [ActivityRecord])) -> [ActivityRecord] {
        guard let name = deleted.name, !name.hasPrefix("agent-") else { return deleted.records }
        let session = ClaudeSessionParser.session(fileKey: name)
        return deleted.records.map { record in
            var record = record
            record.session = record.session ?? session
            return record
        }
    }
}

struct ClaudeSessionFileState: Sendable {
    var records: [ActivityRecord] = []
    var limitHits: [String: ClaudeLimitHit] = [:]
    /// The folder the session was started in.
    var folder: String?
    /// Whether `folder` is the one the file is stored under.
    var isFolderConfirmed = false

    /// A session can move on to another folder with `cd`. Claude Code stores
    /// it under the one it started in, so that one is preferred.
    mutating func observe(folder path: String?, directories: [String]) {
        guard !isFolderConfirmed, let path, !path.isEmpty else { return }
        var candidate = path
        while candidate.count > 1 {
            if directories.contains(Self.directoryName(for: candidate)) {
                isFolderConfirmed = true
                if folder != candidate {
                    folder = candidate
                    for index in records.indices { records[index].folder = candidate }
                }
                return
            }
            candidate = (candidate as NSString).deletingLastPathComponent
        }
        folder = folder ?? path
    }

    /// How Claude Code names the directory for a folder's sessions.
    static func directoryName(for path: String) -> String {
        String(decoding: path.utf16.map { unit in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: unit
            default: 0x2D
            }
        }, as: UTF16.self)
    }
}

extension ClaudeSessionFileState {
    static let codec = SessionIndexCodec<ClaudeSessionFileState>(
        name: "claude",
        // 2 added the session and origin of each record, 3 leaves out
        // responses without tokens.
        version: 4,
        folder: { $0.folder },
        records: { $0.records },
        encode: { state, writer in
            writer.write(state.isFolderConfirmed)
            try writer.write(state.records)
            writer.write(UInt64(state.limitHits.count))
            for hit in state.limitHits.values {
                writer.write(String(decoding: try JSONEncoder().encode(hit.window), as: UTF8.self))
                writer.write(hit.observedAt)
            }
            // Records of one session follow each other.
            var rest = state.records[...]
            while let session = rest.first?.session {
                let count = rest.prefix { $0.session == session }.count
                writer.write(session)
                writer.write(UInt64(count))
                rest = rest.dropFirst(count)
            }
            guard rest.isEmpty else { throw SessionIndexWriter.Unsupported() }
            for record in state.records { writer.write(record.origin.map { UInt64($0.rawValue) + 1 } ?? 0) }
        },
        decode: { reader, folder in
            var state = ClaudeSessionFileState()
            state.folder = folder
            state.isFolderConfirmed = try reader.readBool()
            state.records = try reader.readRecords(folder: folder)
            for _ in 0..<(try reader.readCount()) {
                let window = try JSONDecoder().decode(UsageWindow.self, from: Data(try reader.readString().utf8))
                state.limitHits[window.id] = ClaudeLimitHit(window: window, observedAt: try reader.readDate())
            }
            guard reader.version >= 2 else {
                state.records.removeAll { $0.tokens <= 0 }
                return state
            }
            var position = 0
            while position < state.records.count {
                let session = try reader.readString(), count = try reader.readCount()
                guard count > 0, count <= state.records.count - position else { throw SessionIndexReader.Failure() }
                for index in position..<(position + count) { state.records[index].session = session }
                position += count
            }
            for index in state.records.indices {
                let value = try reader.readNumber()
                guard value > 0 else { continue }
                guard let origin = UInt8(exactly: value - 1).flatMap(ActivityOrigin.init(rawValue:)) else { throw SessionIndexReader.Failure() }
                state.records[index].origin = origin
            }
            if reader.version < 3 { state.records.removeAll { $0.tokens <= 0 } }
            return state
        }
    )
}

/// A limit Claude Code reported reaching, from the notice it records when it
/// stops a request. It says the window is used up until it resets — nothing
/// about usage before that — so it's credential-free but only appears at 100%.
struct ClaudeLimitHit: Sendable, Equatable {
    var window: UsageWindow
    /// When Claude Code recorded it.
    var observedAt: Date
}

enum ClaudeSessionParser {
    private static let assistantMarker = Data(#""assistant""#.utf8)
    private static let usageMarker = Data(#""usage""#.utf8)
    /// Placeholder model Claude Code uses for locally generated messages.
    private static let syntheticModel = "<synthetic>"
    private static let decoder = JSONDecoder()

    private static let quotaLimitsMarker = Data(#""quotaLimits""#.utf8)

    static func fold(_ line: Data, into state: inout ClaudeSessionFileState, fileKey: String,
                     directories: [String] = [], since: Date) {
        if line.contains(quotaLimitsMarker) {
            foldLimitHit(line, into: &state)
        }
        guard line.contains(usageMarker), line.contains(assistantMarker),
              let record = try? decoder.decode(ClaudeSessionLine.self, from: line),
              record.type == "assistant",
              let usage = record.message?.usage,
              let timestamp = SessionTimestamp.parse(record.timestamp),
              timestamp >= since else { return }

        let model = record.message?.model
        // A response without any tokens is a failed or placeholder one. Kept,
        // it would count as a request and hide a later copy that has them.
        guard model != syntheticModel, usage.totalTokens > 0 else { return }

        let identity = [record.message?.id, record.requestId].compactMap { $0 }
        let key = identity.isEmpty ? "\(fileKey)#\(timestamp.timeIntervalSince1970)" : identity.joined(separator: "|")
        // The copies written per content block follow each other. Usage grows
        // while a response is streamed, so the largest copy is the final one.
        // It stays at the time of the first, as in `CanonicalRecords`.
        if let last = state.records.indices.last, state.records[last].key == key {
            if usage.totalTokens > state.records[last].tokens {
                state.records[last].tokens = usage.totalTokens
                state.records[last].breakdown = usage.breakdown
            }
            return
        }
        state.observe(folder: record.cwd, directories: directories)
        state.records.append(ActivityRecord(
            key: key,
            timestamp: timestamp,
            tokens: usage.totalTokens,
            model: state.records.sharing(model),
            breakdown: usage.breakdown,
            folder: state.folder,
            // A resumed or forked session's copies keep the session they are
            // from, and a subagent's responses name the one that started it.
            session: state.records.sharing(session: record.sessionId ?? session(fileKey: fileKey)),
            origin: ActivityOrigin(
                isSubagent: record.isSidechain ?? false,
                usesSkill: record.attributionSkill?.isEmpty == false,
                usesMCP: record.attributionMcpServer?.isEmpty == false,
                effort: record.effort.map(ActivityOrigin.Effort.init(recorded:))
            )
        ))
    }

    /// Claude Code names a session's file after the session.
    static func session(fileKey: String) -> String { (fileKey as NSString).deletingPathExtension }
}

extension ClaudeSessionParser {
    /// `quotaLimits` with `status: "rejected"` means the named window is used
    /// up until `resetsAt`. Other statuses carry no usable number.
    static func foldLimitHit(_ line: Data, into state: inout ClaudeSessionFileState) {
        guard let record = try? JSONDecoder().decode(ClaudeQuotaLimitsLine.self, from: line),
              let limits = record.quotaLimits,
              limits.status == "rejected",
              let type = limits.rateLimitType,
              let (kind, scope) = ClaudeUsageLimitsParser.window(forKey: type),
              let seconds = limits.resetsAt, seconds > 0,
              let observedAt = SessionTimestamp.parse(record.timestamp) else { return }
        let resetsAt = Date(timeIntervalSince1970: seconds > 1e12 ? seconds / 1000 : seconds)
        let window = UsageWindow(kind: kind, scope: scope, usage: UsagePercentage(percent: 100), resetsAt: resetsAt)
        if observedAt >= (state.limitHits[window.id]?.observedAt ?? .distantPast) {
            state.limitHits[window.id] = ClaudeLimitHit(window: window, observedAt: observedAt)
        }
    }
}

private struct ClaudeQuotaLimitsLine: Decodable {
    struct QuotaLimits: Decodable {
        var status: String?
        var rateLimitType: String?
        var resetsAt: Double?
    }

    var timestamp: String?
    var quotaLimits: QuotaLimits?
}

/// The subset of a Claude Code transcript line Token Lens reads.
private struct ClaudeSessionLine: Decodable {
    struct Message: Decodable {
        var id: String?
        var model: String?
        var usage: Usage?
    }

    struct Usage: Decodable {
        /// How long the cache writes are kept. Older records don't say.
        struct CacheCreation: Decodable {
            var ephemeral_1h_input_tokens: Int64?
        }

        var input_tokens: Int64?
        var cache_creation_input_tokens: Int64?
        var cache_creation: CacheCreation?
        var cache_read_input_tokens: Int64?
        var output_tokens: Int64?

        var totalTokens: Int64 {
            (inputSideTokens ?? 0) + (output_tokens ?? 0)
        }

        /// Fresh input plus cache writes and reads; `nil` when none is recorded.
        var inputSideTokens: Int64? {
            let parts = [input_tokens, cache_creation_input_tokens, cache_read_input_tokens].compactMap { $0 }
            return parts.isEmpty ? nil : parts.reduce(0, +)
        }

        /// The split Claude records, kept apart because each part is priced
        /// differently: a cache read costs a tenth of fresh input, a cache
        /// write a quarter more, or twice as much when kept for an hour.
        var breakdown: TokenBreakdown? {
            guard inputSideTokens != nil || output_tokens != nil else { return nil }
            let cacheWrite = max(0, cache_creation_input_tokens ?? 0)
            return TokenBreakdown(
                input: max(0, input_tokens ?? 0),
                output: max(0, output_tokens ?? 0),
                cacheWrite: cacheWrite,
                cacheRead: max(0, cache_read_input_tokens ?? 0),
                cacheWriteOneHour: min(max(0, cache_creation?.ephemeral_1h_input_tokens ?? 0), cacheWrite)
            )
        }
    }

    var type: String?
    var timestamp: String?
    var requestId: String?
    var cwd: String?
    var sessionId: String?
    /// Written by a subagent.
    var isSidechain: Bool?
    var effort: String?
    /// The skill in use and the MCP server whose result the response worked
    /// on. Read only to see whether there is one.
    var attributionSkill: String?
    var attributionMcpServer: String?
    var message: Message?

    private enum CodingKeys: String, CodingKey {
        case type, timestamp, requestId, cwd, sessionId, isSidechain, effort, attributionSkill, attributionMcpServer, message
    }

    init(from decoder: any Decoder) throws {
        let line = try decoder.container(keyedBy: CodingKeys.self)
        type = try line.decodeIfPresent(String.self, forKey: .type)
        timestamp = try line.decodeIfPresent(String.self, forKey: .timestamp)
        requestId = try line.decodeIfPresent(String.self, forKey: .requestId)
        cwd = try line.decodeIfPresent(String.self, forKey: .cwd)
        message = try line.decodeIfPresent(Message.self, forKey: .message)
        // Claude Code doesn't document its format. If one of these changes
        // its type, only that detail is lost, not the response's tokens.
        sessionId = try? line.decodeIfPresent(String.self, forKey: .sessionId)
        isSidechain = try? line.decodeIfPresent(Bool.self, forKey: .isSidechain)
        effort = try? line.decodeIfPresent(String.self, forKey: .effort)
        attributionSkill = try? line.decodeIfPresent(String.self, forKey: .attributionSkill)
        attributionMcpServer = try? line.decodeIfPresent(String.self, forKey: .attributionMcpServer)
    }
}
