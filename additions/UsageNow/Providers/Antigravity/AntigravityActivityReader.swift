import Foundation
import SQLite3

/// Scans the IDE and CLI stores independently of quota, without starting agy.
actor AntigravityActivityReader {
    private struct Observation {
        var ids: [String]
        /// Stands in when the request recorded no identifier; empty otherwise.
        var key: String
        var modelID: Int64
        var model: String?
        var date: Date
        var dateRank: Int
        var split: TokenBreakdown
    }
    private struct Scan {
        var rows: [Observation] = []
        var names: [Int64: Set<String>] = [:]
    }
    private struct Reading {
        var databases: Set<URL>
        var period: ActivityPeriod
        var records: [ActivityRecord]
    }
    private var cache: [URL: DatabaseReadCache<Scan>] = [:]
    /// Matching every request ever recorded against its copies is slow, and
    /// gives the same answer until a database changes.
    private var last: Reading?

    func records(in roots: [URL], period: ActivityPeriod) throws -> [ActivityRecord]? {
        let fm = FileManager.default
        var databases = Set<URL>()
        var found = false
        for root in roots where fm.fileExists(atPath: root.path) {
            found = true
            var failure: Error?
            let entries = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                        options: [.skipsHiddenFiles], errorHandler: { _, error in failure = error; return false })
            while let file = entries?.nextObject() as? URL {
                guard file.pathExtension == "db", try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                databases.insert(file.resolvingSymlinksInPath())
            }
            if let failure { throw failure }
        }
        guard found else { return nil }
        cache = cache.filter { databases.contains($0.key) }
        let previous = last
        last = nil
        var changed = false
        var scans: [Scan] = []
        for file in databases.sorted(by: { $0.path < $1.path }) {
            let item = cache[file] ?? DatabaseReadCache<Scan>()
            let scan = try item.value(database: file, period: period) {
                changed = true
                return try Self.read(file)
            }
            cache[file] = item
            scans.append(scan)
        }
        if !changed, let previous, previous.databases == databases, previous.period == period {
            last = previous
            return previous.records
        }
        var names: [Int64: Set<String>] = [:]
        for scan in scans { names.merge(scan.names) { $0.union($1) } }
        let records = Self.unique(scans.flatMap(\.rows), names: names).filter { $0.timestamp >= period.start }
        last = Reading(databases: databases, period: period, records: records)
        return records
    }

    private static func read(_ file: URL) throws -> Scan {
        do {
            return try decode(file, using: ReadOnlyDatabase(url: file))
        } catch ReadOnlyDatabase.Failure.query(SQLITE_CANTOPEN) {
            // Apple SQLite can't read some checkpointed WAL-mode CLI databases
            // read-only when both sidecar files are absent. Give it a private
            // APFS clone that can be opened as an immutable snapshot.
            let fm = FileManager.default
            let hasSidecars = { ["-wal", "-shm", "-journal"].contains { fm.fileExists(atPath: file.path + $0) } }
            guard !hasSidecars() else { throw ReadOnlyDatabase.Failure.query(SQLITE_CANTOPEN) }
            let directory = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: directory) }
            let copy = directory.appending(path: "checkpoint.db")
            let stamp = FileStamp.of(file)
            guard clonefile(file.path, copy.path, 0) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            guard !hasSidecars(), stamp == FileStamp.of(file) else {
                return try decode(file, using: ReadOnlyDatabase(url: file))
            }
            return try decode(file, using: ReadOnlyDatabase(url: copy, immutableCopy: true))
        }
    }

    private static func decode(_ file: URL, using db: ReadOnlyDatabase) throws -> Scan {
        _ = try db.rows("BEGIN", bind: []) { _ in true }
        let hasGenerations = try db.hasTable("gen_metadata")
        let hasSteps = try db.hasTable("steps")
        guard hasGenerations || hasSteps else { return Scan() }
        var trajectory: Date?
        if try db.hasTable("trajectory_metadata_blob") {
            trajectory = try db.rows("SELECT data FROM trajectory_metadata_blob", bind: []) {
                try AntigravityUsageMetadata.trajectoryDate($0.data(0))
            }.compactMap { $0 }.first
        }
        let fallback = FileStamp.of(file)?.modified ?? .distantPast
        func entries(_ query: String, step: Bool) throws -> [(Int64, AntigravityUsageMetadata)] {
            try db.rows(query, bind: []) { row in
                guard let idx = row.integer(0), let bytes = row.data(1) else { throw AntigravityDecodeError.malformed }
                return (idx, try AntigravityUsageMetadata(data: bytes, step: step))
            }
        }
        let generations = hasGenerations ? try entries("SELECT idx, data FROM gen_metadata WHERE data IS NOT NULL ORDER BY idx", step: false) : []
        let steps = hasSteps ? try entries("SELECT idx, metadata FROM steps WHERE metadata IS NOT NULL ORDER BY idx", step: true) : []
        let generationAt = Dictionary(generations, uniquingKeysWith: { _, last in last })
        var scan = Scan()
        for (kind, entries) in [("step", steps), ("generation", generations)] {
            for (idx, entry) in entries {
                if entry.modelID > 0, let model = entry.model, AntigravityUsageMetadata.concrete(model) {
                    scan.names[entry.modelID, default: []].insert(ModelPriceTable.antigravityBaseModel(for: model) ?? model)
                }
                for (offset, usage) in entry.usages.enumerated() {
                    let id = usage.modelID == 0 ? entry.modelID : usage.modelID
                    let other = generationAt[idx]
                    let model = (entry.modelID == id || id == 0 ? entry.model : nil)
                        ?? (kind == "step" && (other?.modelID == id || id == 0) ? other?.model : nil)
                    scan.rows.append(Observation(ids: usage.ids, key: usage.ids.isEmpty ? "\(file.path):\(kind):\(idx):\(offset)" : "",
                        modelID: id, model: model, date: entry.date ?? trajectory ?? fallback,
                        dateRank: entry.date != nil ? 2 : (trajectory != nil ? 1 : 0), split: usage.tokens))
                }
            }
        }
        return scan
    }

    /// The same request may appear in a step, a generation and a copied
    /// conversation. A retry may connect two previously separate identities.
    private static func unique(_ rows: [Observation], names: [Int64: Set<String>]) -> [ActivityRecord] {
        var parent = Array(rows.indices)
        func root(_ start: Int) -> Int {
            var i = start
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        var seen: [String: Int] = [:]
        for (i, row) in rows.enumerated() {
            for id in row.ids {
                if let previous = seen[id] {
                    let a = root(i), b = root(previous)
                    parent[max(a, b)] = min(a, b)
                }
                seen[id] = i
            }
        }
        var groups: [Int: (record: ActivityRecord, modelRank: Int, dateRank: Int)] = [:]
        for (i, row) in rows.enumerated() {
            let group = root(i)
            let known = names[row.modelID]
            let concrete = row.model.flatMap { AntigravityUsageMetadata.concrete($0) ? $0 : nil }
            let learned = known?.count == 1 ? known?.first : nil
            let mapped = (known?.count ?? 0) > 1 ? nil : AntigravityUsageMetadata.knownModels[row.modelID]
            let model = concrete ?? learned ?? mapped ?? row.model ?? (row.modelID == 0 ? "antigravity-unknown" : "antigravity-model-\(row.modelID)")
            let rank = concrete != nil ? 4 : (learned != nil ? 3 : (mapped != nil ? 2 : (row.model == nil ? 0 : 1)))
            guard var merged = groups[group], let before = merged.record.breakdown else {
                groups[group] = (ActivityRecord(key: row.ids.first ?? row.key, timestamp: row.date,
                                                tokens: row.split.total, model: model, breakdown: row.split), rank, row.dateRank)
                continue
            }
            let split = TokenBreakdown(input: max(before.input, row.split.input), output: max(before.output, row.split.output),
                                       cacheWrite: max(before.cacheWrite, row.split.cacheWrite), cacheRead: max(before.cacheRead, row.split.cacheRead))
            merged.record.breakdown = split
            merged.record.tokens = split.total
            if rank > merged.modelRank { merged.record.model = model; merged.modelRank = rank }
            if row.dateRank > merged.dateRank || (row.dateRank == merged.dateRank && row.date < merged.record.timestamp) {
                merged.record.timestamp = row.date
                merged.dateRank = row.dateRank
            }
            groups[group] = merged
        }
        return groups.sorted { $0.key < $1.key }.map { $0.value.record }
    }
}
