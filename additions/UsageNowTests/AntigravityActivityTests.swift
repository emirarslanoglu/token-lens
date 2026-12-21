import Foundation
import SQLite3
import Testing
@testable import UsageNow

struct AntigravityActivityTests {
    private func varint(_ n: Int64) -> [UInt8] {
        var value = n
        var bytes = [UInt8]()
        while value >= 128 { bytes.append(UInt8(value & 127) | 128); value >>= 7 }
        return bytes + [UInt8(value)]
    }
    private func number(_ k: Int64, _ n: Int64) -> [UInt8] { varint(k * 8) + varint(n) }
    private func block(_ k: Int64, _ b: [UInt8]) -> [UInt8] { varint(k * 8 + 2) + varint(Int64(b.count)) + b }

    @Test @MainActor func copiedRecordsAndRetriesReachHistoryAndWidgetOnce() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "session.db")
        let now = TestDates.noon
        let date = number(1, Int64(now.timeIntervalSince1970))
        let identifier = Array("synthetic-request".utf8)
        let model = number(1, 1016) + block(12, Array("Gemini 3.1 Pro".utf8))
        let first = number(1, 1016) + number(2, 10) + number(3, 5) + number(5, 3) + block(11, identifier)
        let generation = block(1, number(3, 1016) + block(4, first) + block(9, block(4, date)))
        let retry = number(1, 1016) + number(2, 2) + number(9, 3) + number(10, 4) + block(11, Array("retry".utf8))
        let step = block(8, date) + block(24, model) + block(9, first) + block(28, block(2, retry))
        func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
        var handle: OpaquePointer?
        try #require(sqlite3_open(url.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        func execute(_ sql: String) throws { try #require(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK) }
        try execute("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB);
            CREATE TABLE steps(idx INTEGER PRIMARY KEY, metadata BLOB);
            INSERT INTO gen_metadata VALUES (1, X'\(hex(generation))');
            INSERT INTO steps VALUES (1, X'\(hex(step))');
            """)
        let period = ActivityPeriod(now: now, calendar: .current)
        let reader = AntigravityActivityReader()
        let records = try #require(try await reader.records(in: [directory.url, directory.url], period: period))
        #expect(records.count == 2)
        let history = ActivityHistory(records: records, period: period)
        #expect(history.tokens == 27)
        #expect(history.topModel == "gemini-3.1-pro")
        let provider = ProviderSnapshot(provider: .antigravity, status: .available,
            windows: [UsageWindow(kind: .weekly, usage: UsagePercentage(percent: 42))],
            activity: LocalActivity(tokensToday: 27, requestsToday: 2, history: history), updatedAt: now)
        let state = ProviderState(provider: .antigravity, snapshot: provider)
        let widget = WidgetSnapshotWriter.makeSnapshot(states: [state], enabledProviders: [.antigravity], generatedAt: now)
        let decoded = try JSONDecoder.widget.decode(WidgetSnapshot.self, from: JSONEncoder.widget.encode(widget))
        #expect(decoded.providers.first?.tokensLast30Days == 27)
        #expect(decoded.providers.first?.tokensToday == 27)
        #expect(decoded.providers.first?.windows == provider.windows)
        let hidden = WidgetSnapshotWriter.makeSnapshot(states: [state], enabledProviders: [.antigravity], generatedAt: now, includesRecentDays: false)
        #expect(hidden.providers.first?.tokensLast30Days == nil)
        #expect(hidden.providers.first?.tokensToday == 27)

        // A shared numeric ID is still identifiable when some rows include a thinking level.
        for (index, label) in [(3, "Gemini 4 Neon (High)"), (4, "Gemini 4 Neon"), (5, "")] {
            let info = number(1, 1532) + (label.isEmpty ? [] : block(12, Array(label.utf8)))
            let row = block(8, date) + block(24, info) + block(9, number(1, 1532) + number(2, 1))
            try execute("INSERT INTO steps VALUES (\(index), X'\(hex(row))')")
        }
        let resolved = try #require(try await reader.records(in: [directory.url], period: period))
        #expect(resolved.filter { $0.model == "gemini-4-neon" }.count == 2)

        let extra = block(8, date) + block(9, number(2, 8))
        try execute("INSERT INTO steps VALUES (2, X'\(hex(extra))')")
        let next = try #require(try await reader.records(in: [directory.url], period: period))
        #expect(next.reduce(Int64(0)) { $0 + $1.tokens } == 38)
    }

    @Test func rejectsTruncatedMetadata() {
        #expect(throws: AntigravityDecodeError.self) {
            try AntigravityUsageMetadata(data: Data([0x4a, 0x05, 0x08]), step: true)
        }
    }
}
