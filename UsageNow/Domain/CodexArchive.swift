import Foundation

/// Read closed archives in memory. A failed frame never contributes partial records.
private final class ArchiveParser {
    var state = CodexSessionFileState()
    let key: String
    private let untilFolder: Bool
    /// Whether what was wanted from the archive is known before its end.
    var isDone: Bool { untilFolder && state.folder != nil }

    init(_ key: String, untilFolder: Bool) {
        self.key = key
        self.untilFolder = untilFolder
    }

    func fold(_ line: Data) {
        CodexSessionParser.fold(line, into: &state, fileKey: key, since: Date(timeIntervalSince1970: 0))
    }
}

struct CodexCoverage: Sendable, Equatable {
    var detailed: Decimal?
    var inferred: Decimal = 0
    var inferredTokens: Int64 = 0
    var unpriced: Int64 = 0
    var skipped = 0
    /// The index exists but couldn't be read, so older threads are missing.
    var isIndexUnreadable = false
    var started: [Date: Int64] = [:]
    var models: [ModelActivity] = []
    /// Tokens per session folder, estimated ones included.
    var folders: [FolderActivity] = []
}

enum CodexArchive {
    struct Thread {
        let id: String
        let date: Date
        let model: String
        let tokens: Int64
        var folder: String? = nil
    }

    static func read(_ file: URL, index: SessionIndex<CodexSessionFileState>? = nil) throws -> [ActivityRecord] {
        // A URL remembers these from when it was first asked.
        var file = file
        file.removeAllCachedResourceValues()
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let session = SessionFile(url: file, size: UInt64(values.fileSize ?? 0), modificationDate: values.contentModificationDate ?? .distantPast)
        return try file.pathExtension == "zst" ? readCompressed(session, index: index).countedRecords : readPlain(session, index: index)
    }

    private static func readPlain(_ file: SessionFile, index: SessionIndex<CodexSessionFileState>?) throws -> [ActivityRecord] {
        let key = file.url.lastPathComponent
        let fold: (Data, inout CodexSessionFileState) -> Void = {
            CodexSessionParser.fold($0, into: &$1, fileKey: key, since: Date(timeIntervalSince1970: 0))
        }
        let saved = index?.load(file.url, initial: CodexSessionFileState.init, fold: fold)
        var reading = saved ?? FileReading(state: CodexSessionFileState())
        try reading.update(from: file, initial: CodexSessionFileState.init, folder: CodexSessionFileState.codec.folder, fold: fold)
        if let index, saved?.size != reading.size || saved?.modificationDate != reading.modificationDate,
           SessionIndex.isWorthSaving(reading, savedOffset: saved?.offset ?? 0) {
            index.save(reading, for: file.url)
        }
        return reading.state.countedRecords
    }

    /// An archive is complete when Codex writes it, so it is known whole or
    /// not at all. Its folder is near the start.
    static func readCompressed(_ file: SessionFile, index: SessionIndex<CodexSessionFileState>?) throws -> CodexSessionFileState {
        let identity = (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.systemFileNumber] as? NSNumber)?.uint64Value
        if let index, let saved = index.load(file.url, folder: { _ in try? decompress(file.url, untilFolder: true).folder }),
           saved.size == file.size, saved.isContinued(by: file, identity: identity) {
            return saved.state
        }
        let state = try decompress(file.url)
        index?.save(FileReading(identity: identity, offset: file.size, size: file.size, modificationDate: file.modificationDate,
                                folderLine: state.folder.map { _ in .init(offset: 0, length: 0) }, state: state), for: file.url)
        return state
    }

    private static func decompress(_ file: URL, untilFolder: Bool = false) throws -> CodexSessionFileState {
        let parser = ArchiveParser(file.deletingPathExtension().lastPathComponent, untilFolder: untilFolder)
        let ok = lens_archive(file.path, Unmanaged.passUnretained(parser).toOpaque()) { context, bytes, size in
            guard let context, let bytes, !Task.isCancelled else { return 0 }
            let reader = Unmanaged<ArchiveParser>.fromOpaque(context).takeUnretainedValue()
            autoreleasepool { reader.fold(Data(bytes: bytes, count: size)) }
            return reader.isDone ? 0 : 1
        }
        guard ok == 1 || parser.isDone else { throw CocoaError(.fileReadCorruptFile) }
        return parser.state
    }

    static func load(_ env: CodexEnvironment, period: ActivityPeriod, now: Date, indexFolder: URL? = nil) throws -> ActivityHistory {
        let sessions = SessionIndex(CodexSessionFileState.codec, roots: env.sessionRoots, base: indexFolder)
        var known: [String: Int] = [:]
        var owners: [String?] = []
        var records: [ActivityRecord] = []
        var byThread: [String: Int64] = [:]
        var skipped = 0
        func add(_ batch: [ActivityRecord], from name: String?) {
            let id = name.map { String($0.components(separatedBy: ".jsonl")[0].suffix(36)) }
            for record in batch where record.timestamp <= now {
                // Of a response's copies the same one counts as in
                // `CanonicalRecords`, whichever file is read first.
                if let position = known[record.key] {
                    let other = records[position]
                    guard record.timestamp < other.timestamp
                        || (record.timestamp == other.timestamp && record.tokens > other.tokens) else { continue }
                    if let owner = owners[position] { byThread[owner, default: 0] -= max(0, other.tokens) }
                    records[position] = record
                    owners[position] = id
                } else {
                    known[record.key] = records.count
                    records.append(record)
                    owners.append(id)
                }
                if let id { byThread[id, default: 0] += max(0, record.tokens) }
            }
        }
        for root in env.sessionRoots {
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let file as URL in files {
                try Task.checkCancellation()
                let name = file.lastPathComponent
                guard name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst"),
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                guard let batch = try? read(file, index: sessions) else { skipped += 1; continue }
                add(batch, from: name)
            }
        }
        for session in sessions?.deletedSessions() ?? [] { add(session.records, from: session.name) }
        var index: [Thread] = []
        var isIndexUnreadable = false
        let database = env.home.appending(path: "state_5.sqlite")
        if FileManager.default.fileExists(atPath: database.path) {
            do { index = try threads(database, now: now) } catch { isIndexUnreadable = true }
        }
        var history = reconcile(records: records, counted: byThread, index: index, period: period)
        history.coverage?.skipped = skipped
        if isIndexUnreadable {
            history.coverage?.isIndexUnreadable = true
            history.isCostComplete = false
        }
        return history
    }

    private static func threads(_ database: URL, now: Date) throws -> [Thread] {
        try ReadOnlyDatabase.read(database) { db in
            let hasFolder = try !db.rows("SELECT 1 FROM pragma_table_info('threads') WHERE name = 'cwd'", bind: []) { _ in true }.isEmpty
            let sql = """
                SELECT id, created_at, model, tokens_used, \(hasFolder ? "cwd" : "NULL") FROM threads
                WHERE tokens_used > 0 AND created_at BETWEEN 1 AND ?
                """
            return try db.rows(sql, values: [.integer(Int64(now.timeIntervalSince1970))]) { row in
                Thread(id: row.text(0) ?? "", date: Date(timeIntervalSince1970: Double(row.integer(1) ?? 0)),
                       model: row.text(2) ?? "unknown", tokens: row.integer(3) ?? 0, folder: row.text(4))
            }
        }
    }

    /// Use the target model's own tariff on the observed request mix.
    /// The sample preserves the frequency and size of long-context calls.
    static func reconcile(records: [ActivityRecord], counted: [String: Int64], index: [Thread],
                          period: ActivityPeriod, prices: ModelPriceTable = .bundled) -> ActivityHistory {
        var history = ActivityHistory(records: records, period: period, prices: prices)
        var coverage = CodexCoverage(detailed: history.estimatedCost)
        for thread in index {
            if let month = period.calendar.dateInterval(of: .month, for: thread.date)?.start {
                coverage.started[month, default: 0] += thread.tokens
            }
        }
        var models = Dictionary(uniqueKeysWithValues: ActivitySummary(records: records, since: period.start, prices: prices)
            .models.map { ($0.id, $0) })
        var folders: [String?: FolderActivity] = [:]
        for item in history.days.flatMap(\.folders) {
            folders[item.folder, default: FolderActivity(folder: item.folder)].add(item)
        }
        var estimator = ModelPriceTable.Estimator(prices)
        let samples = records.filter { record in
            guard let split = record.breakdown, split.total > 0, let model = record.model,
                  estimator.price(for: model, at: record.timestamp) != nil else {
                coverage.unpriced += max(0, record.tokens)
                return false
            }
            return true
        }
        let groups = Dictionary(grouping: samples, by: { $0.model ?? "" })
        var rates: [String: [Decimal]] = [:]
        let indexTotal = index.reduce(Int64.zero) { $0 + $1.tokens }
        var missing = max(0, indexTotal - history.tokens)
        var weight = index.reduce(Int64.zero) { $0 + max(0, $1.tokens - counted[$1.id, default: 0]) }
        if missing > 0 {
            history.indexedSince = index.map(\.date).min()
            history.tokens = indexTotal
        }
        // Some logs slightly exceed their thread counter. Distribute only
        // the net gap across positive shortfalls, never the gross sum.
        for thread in index.sorted(by: { $0.id < $1.id }) where missing > 0 {
            let gap = max(0, thread.tokens - counted[thread.id, default: 0])
            guard gap > 0 else { continue }
            let n = gap == weight ? missing : Int64(Double(missing) * Double(gap) / Double(weight))
            missing -= n
            weight -= gap
            guard n > 0 else { continue }
            var model = models[thread.model] ?? ModelActivity(modelID: thread.model, totalTokens: 0, requests: 0)
            model.totalTokens += n
            model.isRequestCountKnown = false
            var estimated: Decimal?
            defer {
                models[thread.model] = model
                folders[thread.folder, default: FolderActivity(folder: thread.folder)].add(tokens: n, cost: estimated)
            }
            guard let price = prices.price(for: thread.model, at: thread.date), !samples.isEmpty else {
                coverage.unpriced += n
                continue
            }
            if rates[thread.model] == nil {
                let own = groups[thread.model] ?? []
                let mix = own.count >= 20 ? own : samples
                var normal = TokenBreakdown(), long = TokenBreakdown()
                for sample in mix {
                    guard let split = sample.breakdown else { continue }
                    if split.input + split.cacheRead + split.cacheWrite > (price.longContextThreshold ?? .max) {
                        long = long + split
                    } else { normal = normal + split }
                }
                let divisor = Decimal(normal.total + long.total)
                rates[thread.model] = [normal.input, normal.cacheRead, normal.output, long.input, long.cacheRead, long.output]
                    .map { Decimal($0) / divisor }
            }
            guard let r = rates[thread.model] else { continue }
            let input = r[0] + r[3] * price.longInputMultiplier
            let cache = r[1] + r[4] * price.longInputMultiplier
            let output = r[2] + r[5] * price.longOutputMultiplier
            let unit = input * price.input + cache * (price.cacheRead ?? price.input) + output * price.output
            let estimate = Decimal(n) * unit / 1_000_000
            estimated = estimate
            coverage.inferred += estimate
            coverage.inferredTokens += n
            model.estimatedCost = (model.estimatedCost ?? 0) + estimate
        }
        coverage.models = Array(models.values).sortedByActivity()
        coverage.folders = Array(folders.values)
        history.coverage = coverage
        if coverage.inferredTokens > 0 { history.estimatedCost = (coverage.detailed ?? 0) + coverage.inferred }
        history.isCostComplete = coverage.unpriced == 0
        return history
    }
}
