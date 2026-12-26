import Foundation

/// Read closed archives in memory. A failed frame never contributes partial records.
private final class ArchiveParser {
    var state = CodexSessionFileState()
    let key: String
    init(_ key: String) { self.key = key }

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
    var started: [Date: Int64] = [:]
    var models: [ModelActivity] = []
}

enum CodexArchive {
    struct Thread {
        let id: String
        let date: Date
        let model: String
        let tokens: Int64
    }

    static func read(_ file: URL) throws -> [ActivityRecord] {
        let compressed = file.pathExtension == "zst"
        let parser = ArchiveParser((compressed ? file.deletingPathExtension() : file).lastPathComponent)
        if compressed {
            let ok = lens_archive(file.path, Unmanaged.passUnretained(parser).toOpaque()) { context, bytes, size in
                guard let context, let bytes, !Task.isCancelled else { return 0 }
                let reader = Unmanaged<ArchiveParser>.fromOpaque(context).takeUnretainedValue()
                autoreleasepool { reader.fold(Data(bytes: bytes, count: size)) }
                return 1
            }
            guard ok == 1 else { throw CocoaError(.fileReadCorruptFile) }
        } else {
            _ = try JSONLReader.forEachLine(in: file, from: 0) { parser.fold($0) }
        }
        return parser.state.countedRecords
    }

    static func load(_ env: CodexEnvironment, period: ActivityPeriod, now: Date) throws -> ActivityHistory {
        var seen = Set<String>()
        var records: [ActivityRecord] = []
        var byThread: [String: Int64] = [:]
        var skipped = 0
        for root in env.sessionRoots {
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let file as URL in files {
                try Task.checkCancellation()
                let name = file.lastPathComponent
                guard name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst"),
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let id = String(name.components(separatedBy: ".jsonl")[0].suffix(36))
                guard let batch = try? read(file) else { skipped += 1; continue }
                for record in batch where record.timestamp <= now && seen.insert(record.key).inserted {
                    records.append(record)
                    byThread[id, default: 0] += max(0, record.tokens)
                }
            }
        }
        let index = (try? threads(env.home, now: now)) ?? []
        var history = reconcile(records: records, counted: byThread, index: index, period: period)
        history.coverage?.skipped = skipped
        return history
    }

    private static func threads(_ home: URL, now: Date) throws -> [Thread] {
        let db = try ReadOnlyDatabase(url: home.appending(path: "state_5.sqlite"))
        let sql = """
            SELECT id, created_at, model, tokens_used FROM threads
            WHERE tokens_used > 0 AND created_at BETWEEN 1 AND ?
            """
        return try db.rows(sql, values: [.integer(Int64(now.timeIntervalSince1970))]) { row in
            Thread(id: row.text(0) ?? "", date: Date(timeIntervalSince1970: Double(row.integer(1) ?? 0)),
                   model: row.text(2) ?? "unknown", tokens: row.integer(3) ?? 0)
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
            defer { models[thread.model] = model }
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
            coverage.inferred += estimate
            coverage.inferredTokens += n
            model.estimatedCost = (model.estimatedCost ?? 0) + estimate
        }
        coverage.models = Array(models.values).sortedByActivity()
        history.coverage = coverage
        if coverage.inferredTokens > 0 { history.estimatedCost = (coverage.detailed ?? 0) + coverage.inferred }
        history.isCostComplete = coverage.unpriced == 0
        return history
    }
}
