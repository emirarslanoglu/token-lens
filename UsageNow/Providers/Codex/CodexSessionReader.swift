import Foundation

/// Reads local activity and the latest recorded rate limits from
/// Codex session files (`sessions/**/rollout-*.jsonl`), including the older
/// ones Codex has compressed (`.jsonl.zst`).
///
/// Only token counts, model identifiers, rate-limit fields, and the session's
/// folder are decoded.
/// Lines holding conversation content are skipped without being decoded,
/// and nothing read here is stored beyond the counts in `SessionIndex`.
struct CodexSessionReader: Sendable {
    struct Result: Sendable, Equatable {
        /// Today's activity.
        var activity: ActivitySummary
        var history: ActivityHistory
        var latestRateLimits: CodexRateLimitSnapshot?
        var hasSessionFiles: Bool
    }

    private let cache = IncrementalFileCache<CodexSessionFileState>()
    private let archives = CodexArchiveCache()
    private let memo = ReadingMemo<Result>()
    private let indexFolder: URL?

    /// - Parameter indexFolder: Where to remember what was read between
    ///   launches; `nil` to read everything again.
    init(indexFolder: URL? = nil) { self.indexFolder = indexFolder }

    /// Activity over `period`, from files modified since it began.
    func activity(roots: [URL], period: ActivityPeriod) async -> Result {
        let since = period.start
        // Codex compresses sessions within days, so the period holds both kinds.
        let files = SessionFileFinder.jsonlFiles(in: roots, modifiedSince: since, includingCompressed: true)
        let index = SessionIndex(CodexSessionFileState.codec, roots: roots, base: indexFolder)
        await cache.retain(only: Set(files.map(\.url)), savingTo: index)
        await archives.retain(only: Set(files))
        if let index { await cache.saveQuiet(to: index) }
        if let known = memo.value(files: files, period: period) { return known }
        var isComplete = true

        var states: [CodexSessionFileState] = []
        for file in files {
            let key = file.url.lastPathComponent
            do {
                if file.url.pathExtension == "zst" {
                    if let state = try await archives.state(for: file, index: index) { states.append(state) }
                    continue
                }
                let state = try await cache.state(
                    for: file,
                    index: index,
                    initial: { CodexSessionFileState() },
                    // The index serves All Time as well, so it needs every record.
                    prune: { if index == nil { $0.discardRecords(before: since) } },
                    fold: { line, state in
                        CodexSessionParser.fold(line, into: &state, fileKey: key,
                                                since: index == nil ? since : Date(timeIntervalSince1970: 0))
                    }
                )
                states.append(state)
            } catch {
                isComplete = false
                Log.provider.debug("Skipped an unreadable Codex session file")
            }
        }

        // Joined rather than copied into one array of a month of records.
        let records = CanonicalRecords(states.map(\.countedRecords).joined(), since: since)
        var activity = ActivitySummary(records: records, since: period.today)
        // A turn names its model before the first response. Only today's: the
        // states go back 30 days.
        if let latest = states.compactMap(\.latestModel).max(by: { $0.date < $1.date }),
           latest.date >= max(period.today, activity.latestModelAt ?? .distantPast) {
            activity.latestModel = latest.model
            activity.latestModelAt = latest.date
        }
        let result = Result(
            activity: activity,
            history: ActivityHistory(records: records, period: period),
            latestRateLimits: states.compactMap(\.latestRateLimits).max { $0.capturedAt < $1.capturedAt },
            hasSessionFiles: !files.isEmpty
        )
        if isComplete { memo.store(result, files: files, period: period) }
        return result
    }

    /// The most recent rate limits recorded in any session, looking only at
    /// the tail of the newest files. Fallback for when the app-server is
    /// unavailable and nothing was recorded today.
    func latestRecordedRateLimits(roots: [URL], maxFiles: Int = 3, maxBytesPerFile: UInt64 = 2 * 1024 * 1024) -> CodexRateLimitSnapshot? {
        let newest = SessionFileFinder.jsonlFiles(in: roots, modifiedSince: .distantPast)
            .sorted { $0.modificationDate > $1.modificationDate }
            .prefix(maxFiles)
        for file in newest {
            guard let lines = try? JSONLReader.trailingLines(in: file.url, maxBytes: maxBytesPerFile) else { continue }
            for line in lines.reversed() {
                var state = CodexSessionFileState()
                CodexSessionParser.fold(line, into: &state, fileKey: "", since: .distantFuture)
                if let limits = state.latestRateLimits { return limits }
            }
        }
        return nil
    }
}

/// What's been learned from one session file so far.
struct CodexSessionFileState: Sendable {
    /// One per model response (`token_usage_record`, current Codex versions).
    var usageRecords: [ActivityRecord] = []
    /// From `token_count` events, for older versions without usage records.
    var legacyRecords: [ActivityRecord] = []
    var lastLegacyTotal: Int64?
    var latestModel: (model: String, date: Date)?
    var latestRateLimits: CodexRateLimitSnapshot?
    /// The folder the session was started in.
    var folder: String?

    /// Prefers per-response records; falls back to legacy events only for
    /// files that have none, so a response is never counted twice.
    var countedRecords: [ActivityRecord] {
        usageRecords.isEmpty ? legacyRecords : usageRecords
    }

    mutating func discardRecords(before date: Date) {
        usageRecords.discard(before: date)
        legacyRecords.discard(before: date)
    }
}

extension CodexSessionFileState {
    static let codec = SessionIndexCodec<CodexSessionFileState>(
        name: "codex",
        version: 1,
        folder: { $0.folder },
        records: { $0.countedRecords },
        encode: { state, writer in
            try writer.write(state.usageRecords)
            try writer.write(state.legacyRecords)
            writer.write(state.lastLegacyTotal)
            writer.write(state.latestModel?.model)
            writer.write(state.latestModel?.date)
            writer.write(state.latestRateLimits != nil)
            guard let limits = state.latestRateLimits else { return }
            writer.write(limits.capturedAt)
            writer.write(limits.planType)
            writer.write(UInt64(limits.windows.count))
            for window in limits.windows {
                writer.write(window.usedPercent)
                writer.write(window.durationMinutes.map(Int64.init))
                writer.write(window.resetsAt)
            }
        },
        decode: { reader, folder in
            var state = CodexSessionFileState()
            state.folder = folder
            state.usageRecords = try reader.readRecords(folder: folder)
            state.legacyRecords = try reader.readRecords(folder: folder)
            state.lastLegacyTotal = try reader.readOptionalInteger()
            let model = try reader.readOptionalString(), date = try reader.readOptionalDate()
            if let model, let date { state.latestModel = (model, date) }
            guard try reader.readBool() else { return state }
            var limits = CodexRateLimitSnapshot(windows: [], planType: nil, capturedAt: try reader.readDate())
            limits.planType = try reader.readOptionalString()
            for _ in 0..<(try reader.readCount()) {
                limits.windows.append(.init(usedPercent: try reader.readDouble(),
                                            durationMinutes: try reader.readOptionalInteger().map(Int.init),
                                            resetsAt: try reader.readOptionalDate()))
            }
            state.latestRateLimits = limits
            return state
        }
    )
}

enum CodexSessionParser {
    private static let tokenMarker = Data(#""token_"#.utf8)
    private static let sessionMarker = Data(#""type":"session_meta""#.utf8)
    private static let turnContextMarker = Data(#""turn_context""#.utf8)
    private static let decoder = JSONDecoder()
    /// Conversation content and compacted history — most of a session file's
    /// bytes, and never usage. Codex writes the record type near the start of
    /// the line, so these are recognized there without scanning the rest.
    private static let contentTypes = [Data(#""type":"response_item""#.utf8), Data(#""type":"compacted""#.utf8)]
    private static let headLength = 160

    /// Folds one JSONL line into `state`. Malformed, unknown, or unrelated
    /// lines are ignored. Records before `since` aren't kept.
    static func fold(_ line: Data, into state: inout CodexSessionFileState, fileKey: String, since: Date) {
        // Cheap filters: only a few record types are relevant.
        let head = line.prefix(headLength)
        guard !contentTypes.contains(where: { head.contains($0) }) else { return }
        if head.contains(sessionMarker) {
            // A forked session repeats its parent's after its own.
            if state.folder == nil {
                state.folder = (try? decoder.decode(CodexSessionMeta.self, from: line))?.payload?.cwd
            }
            return
        }
        guard line.contains(tokenMarker) || line.contains(turnContextMarker) else { return }
        guard let record = try? decoder.decode(CodexSessionLine.self, from: line),
              let timestamp = SessionTimestamp.parse(record.timestamp) else { return }
        let payload = record.payload

        switch record.type {
        case "token_usage_record":
            guard timestamp >= since, let usage = payload?.usage, let total = usage.totalTokens else { return }
            let key = payload?.response_id ?? "\(fileKey)#\(record.ordinal.map(String.init) ?? "\(timestamp.timeIntervalSince1970)")"
            // A response belongs to the model of the turn it's part of, which
            // the session records before the response.
            state.usageRecords.append(ActivityRecord(
                key: key,
                timestamp: timestamp,
                tokens: total,
                model: state.usageRecords.sharing(payload?.model ?? state.latestModel?.model),
                breakdown: usage.breakdown,
                folder: state.folder
            ))

        case "turn_context":
            if state.folder == nil { state.folder = payload?.cwd }
            if let model = payload?.model, !model.isEmpty, timestamp >= (state.latestModel?.date ?? .distantPast) {
                state.latestModel = (model, timestamp)
            }

        case "event_msg" where payload?.type == "token_count":
            if let limits = payload?.rate_limits?.snapshot(capturedAt: timestamp),
               timestamp >= (state.latestRateLimits?.capturedAt ?? .distantPast) {
                state.latestRateLimits = limits
            }
            // Token counts repeat when only rate limits changed; count each new total once.
            guard let info = payload?.info,
                  let lastUsage = info.last_token_usage,
                  let last = lastUsage.totalTokens,
                  let cumulative = info.total_token_usage?.totalTokens,
                  cumulative != state.lastLegacyTotal else { return }
            state.lastLegacyTotal = cumulative
            // Current versions write both, and these are only counted for
            // sessions without usage records.
            guard timestamp >= since, state.usageRecords.isEmpty else { return }
            let key = "\(fileKey)#legacy#\(cumulative)"
            state.legacyRecords.append(ActivityRecord(
                key: key,
                timestamp: timestamp,
                tokens: last,
                model: state.latestModel?.model,
                breakdown: lastUsage.breakdown,
                folder: state.folder
            ))

        default:
            return
        }
    }
}

private struct CodexSessionMeta: Decodable {
    struct Payload: Decodable { var cwd: String? }
    var payload: Payload?
}

/// The subset of a Codex session line Token Lens reads. Every field is
/// optional so schema changes degrade gracefully.
private struct CodexSessionLine: Decodable {
    struct Payload: Decodable {
        var type: String?
        var response_id: String?
        var usage: TokenUsage?
        var model: String?
        var cwd: String?
        var info: Info?
        var rate_limits: CodexRecordedRateLimits?
    }

    struct Info: Decodable {
        var total_token_usage: TokenUsage?
        var last_token_usage: TokenUsage?
    }

    struct TokenUsage: Decodable {
        var input_tokens: Int64?
        /// Part of `input_tokens`, not an addition to it: the share served
        /// from the prompt cache, which OpenAI bills at a tenth of the rate.
        var cached_input_tokens: Int64?
        var output_tokens: Int64?
        var total_tokens: Int64?

        var totalTokens: Int64? {
            total_tokens ?? input_tokens.map { $0 + (output_tokens ?? 0) }
        }

        var breakdown: TokenBreakdown? {
            guard input_tokens != nil || output_tokens != nil else { return nil }
            let cached = max(0, cached_input_tokens ?? 0)
            let input = max(0, input_tokens ?? 0)
            return TokenBreakdown(
                input: max(0, input - cached),
                output: max(0, output_tokens ?? 0),
                cacheRead: Swift.min(cached, input)
            )
        }
    }

    var timestamp: String?
    var ordinal: Int?
    var type: String?
    var payload: Payload?
}
