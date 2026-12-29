import Foundation
import SQLite3
import Testing
@testable import UsageNow

struct CodexArchiveTests {
    /// One made-up response of 100 tokens.
    private static let archive = Data(base64Encoded: "KLUv/SDdfQQA8kcaGnBpHYi9xQ7TDS1UruT/qkIZMW+x4Sf977oigGVZVI+233980oK0+KBWpSl0YFB6+gQ+1ni1e+dPlthfQ+eYCYNybTdlYQGpEpBjBNRAjh7o9p0d+zRFrtiKY2LDepIeI/rToGSofCYCDgBHWAUWw3kOBIJPL8FrVVWADRegydoo02ZaI2WXrlXMqso=")

    @Test func archiveAndTruncation() throws {
        let temp = try TemporaryDirectory()
        let url = temp.url.appending(path: "session.jsonl.zst")
        let bytes = try #require(Self.archive)
        try bytes.write(to: url)
        let records = try CodexArchive.read(url)
        #expect(records.count == 1)
        #expect(records.first?.tokens == 100)
        #expect(records.first?.breakdown?.cacheRead == 80)
        try bytes.dropLast().write(to: url)
        #expect(throws: (any Error).self) { try CodexArchive.read(url) }
    }

    /// Codex compresses sessions after a few days. The 30-day chart, the
    /// widget and the weekly summary have to go on counting them.
    @Test(arguments: [false, true])
    func thirtyDaysCountCompressedSessions(isIndexed: Bool) async throws {
        let home = try TemporaryDirectory(), index = try TemporaryDirectory()
        let file = home.url.appending(path: "rollout-a.jsonl.zst")
        let bytes = try #require(Self.archive)
        try bytes.write(to: file)
        let recorded = try #require(try CodexArchive.read(file).first?.timestamp)
        let now = recorded.addingTimeInterval(5 * 86_400)
        // Codex keeps the date of the session.
        try FileManager.default.setAttributes([.modificationDate: recorded], ofItemAtPath: file.path)
        try home.writeJSONL("rollout-b.jsonl", lines: [CodexFixture.usageRecord(now, responseID: "today", total: 700)], modified: now)

        let reader = CodexSessionReader(indexFolder: isIndexed ? index.url : nil)
        let period = ActivityPeriod(now: now, calendar: TestDates.utc)
        let result = await reader.activity(roots: [home.url], period: period)
        #expect(result.history.days.suffix(6).map(\.tokens) == [100, 0, 0, 0, 0, 700])
        #expect(result.activity.tokens == 700)
        #expect(await reader.activity(roots: [home.url], period: period) == result)

        // A copy of a session doesn't count again.
        try FileManager.default.copyItem(at: file, to: home.url.appending(path: "rollout-c.jsonl.zst"))
        #expect(await reader.activity(roots: [home.url], period: period).history.tokens == 800)

        // Once it is older than the period it isn't opened any more.
        let later = ActivityPeriod(now: now.addingTimeInterval(30 * 86_400), calendar: TestDates.utc)
        #expect(await reader.activity(roots: [home.url], period: later).history.tokens == 0)
    }

    @Test func aDamagedArchiveLeavesTheRestAndIsReadOnceReplaced() async throws {
        let home = try TemporaryDirectory()
        let file = home.url.appending(path: "rollout-a.jsonl.zst")
        let bytes = try #require(Self.archive)
        try bytes.write(to: file)
        let recorded = try #require(try CodexArchive.read(file).first?.timestamp)
        try bytes.dropLast().write(to: file)
        try home.writeJSONL("rollout-b.jsonl", lines: [CodexFixture.usageRecord(recorded, responseID: "other", total: 700)], modified: recorded)

        let reader = CodexSessionReader()
        let period = ActivityPeriod(now: recorded, calendar: TestDates.utc)
        #expect(await reader.activity(roots: [home.url], period: period).history.tokens == 700)
        try bytes.write(to: file)
        #expect(await reader.activity(roots: [home.url], period: period).history.tokens == 800)
    }

    @Test func pricesNetGapOnceWithTargetRates() {
        let now = TestDates.noon
        let rates = ModelPriceTable(generated: nil, prices: [
            "test": ModelPrice(input: 2, output: 5, cacheWrite: nil, cacheRead: 1),
            "old": ModelPrice(input: 4, output: 10, cacheWrite: nil, cacheRead: 2)
        ])
        let record = ActivityRecord(key: "a", timestamp: now, tokens: 100, model: "test",
                                    breakdown: .init(input: 10, output: 10, cacheRead: 80))
        let index = [CodexArchive.Thread(id: "a", date: now, model: "test", tokens: 90),
                     CodexArchive.Thread(id: "b", date: now, model: "old", tokens: 110)]
        let history = CodexArchive.reconcile(records: [record], counted: ["a":100], index: index,
                                             period: .allTime(now: now), prices: rates)
        #expect(history.tokens == 200)
        #expect(history.coverage?.inferredTokens == 100)
        #expect(history.estimatedCost == Decimal(450) / 1_000_000)
        #expect(history.days.count == 1)
        #expect(history.days.first?.tokens == 100)
        #expect(history.coverage?.models.count == 2)
    }

    @Test func noSampleDoesNotInventPrice() {
        let now = TestDates.noon
        let result = CodexArchive.reconcile(records: [], counted: [:],
            index: [.init(id: "x", date: now, model: "unknown", tokens: 200)], period: .allTime(now: now))
        #expect(result.estimatedCost == nil)
        #expect(result.coverage?.unpriced == 200)
        #expect(!result.isCostComplete)
    }

    /// Codex removes the index's sidecar files when it quits. Its older
    /// threads must still count then.
    @Test func readsTheIndexWhileCodexIsClosed() throws {
        let home = try TemporaryDirectory()
        let database = home.url.appending(path: "state_5.sqlite")
        let now = TestDates.noon
        var handle: OpaquePointer?
        try #require(sqlite3_open(database.path, &handle) == SQLITE_OK)
        try #require(sqlite3_exec(handle, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE threads(id TEXT, created_at INTEGER, model TEXT, tokens_used INTEGER);
            INSERT INTO threads VALUES ('a', \(Int(now.timeIntervalSince1970) - 86400), 'test', 700);
            """, nil, nil, nil) == SQLITE_OK)
        func load() throws -> ActivityHistory {
            try CodexArchive.load(.discover(environment: ["CODEX_HOME": home.url.path]), period: .allTime(now: now), now: now)
        }
        #expect(try load().tokens == 700, "While Codex is open")
        try #require(sqlite3_exec(handle, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)
        // Apple's SQLite leaves these behind; the one Codex ships doesn't.
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: database.path + suffix) }
        #expect(throws: ReadOnlyDatabase.Failure.self) {
            _ = try ReadOnlyDatabase(url: database).hasTable("threads")
        }
        let closed = try load()
        #expect(closed.tokens == 700, "After Codex quit")
        #expect(closed.coverage?.isIndexUnreadable == false)

        try Data("not a database".utf8).write(to: database)
        let broken = try load()
        #expect(broken.tokens == 0)
        #expect(broken.coverage?.isIndexUnreadable == true, "Says so instead of showing a smaller total")
        #expect(!broken.isCostComplete)

        try FileManager.default.removeItem(at: database)
        #expect(try load().coverage?.isIndexUnreadable == false, "Nothing to read isn't a failure")
    }
}
