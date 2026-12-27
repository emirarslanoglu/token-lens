import Foundation
import Testing

@testable import UsageNow

/// Refreshes that find nothing new reuse the last result, and never when
/// something did change.
struct ReadingMemoTests {
    private let noon = TestDates.noon
    private var period: ActivityPeriod { ActivityPeriod(now: noon, calendar: TestDates.utc) }

    private func file(_ name: String, size: UInt64 = 10) -> SessionFile {
        SessionFile(url: URL(filePath: "/tmp/\(name)"), size: size, modificationDate: noon)
    }

    @Test func answersOnlyForTheSameFilesAndPeriod() {
        let memo = ReadingMemo<Int>()
        #expect(memo.value(files: [], period: period) == nil)
        memo.store(1, files: [file("a")], period: period)
        #expect(memo.value(files: [file("a")], period: period) == 1)
        #expect(memo.value(files: [file("a", size: 11)], period: period) == nil, "Appended to")
        #expect(memo.value(files: [file("a"), file("b")], period: period) == nil, "New session")
        #expect(memo.value(files: [], period: period) == nil, "Deleted")
        let tomorrow = ActivityPeriod(now: noon.addingTimeInterval(86_400), calendar: TestDates.utc)
        #expect(memo.value(files: [file("a")], period: tomorrow) == nil, "Midnight passed")
    }

    @Test func claudeActivityFollowsAppendsDeletionsAndTheDay() async throws {
        let dir = try TemporaryDirectory()
        let reader = ClaudeSessionReader()
        let first = try dir.writeJSONL("p/a.jsonl", lines: [
            ClaudeFixture.assistant(noon.addingTimeInterval(-60), messageID: "m-1", requestID: "r-1"),
        ], modified: noon)
        let before = await reader.activity(roots: [dir.url], period: period)
        #expect(before.activity.requests == 1)
        #expect(await reader.activity(roots: [dir.url], period: period) == before)

        try dir.append([
            ClaudeFixture.assistant(noon.addingTimeInterval(-30), messageID: "m-2", requestID: "r-2"),
        ], to: first, modified: noon.addingTimeInterval(1))
        #expect(await reader.activity(roots: [dir.url], period: period).activity.requests == 2)

        try dir.writeJSONL("p/b.jsonl", lines: [
            ClaudeFixture.assistant(noon.addingTimeInterval(-20), messageID: "m-3", requestID: "r-3"),
        ], modified: noon)
        #expect(await reader.activity(roots: [dir.url], period: period).activity.requests == 3)

        let tomorrow = ActivityPeriod(now: noon.addingTimeInterval(86_400), calendar: TestDates.utc)
        let next = await reader.activity(roots: [dir.url], period: tomorrow)
        #expect(next.activity.requests == 0)
        #expect(next.history.requests == 3)

        try FileManager.default.removeItem(at: first)
        #expect(await reader.activity(roots: [dir.url], period: period).activity.requests == 1)
    }

    @Test func codexActivityFollowsAppends() async throws {
        let dir = try TemporaryDirectory()
        let reader = CodexSessionReader()
        let file = try dir.writeJSONL("rollout-a.jsonl", lines: [
            CodexFixture.turnContext(noon.addingTimeInterval(-90), model: "gpt-example"),
            CodexFixture.usageRecord(noon.addingTimeInterval(-60), responseID: "r-1", total: 500),
        ], modified: noon)
        #expect(await reader.activity(roots: [dir.url], period: period).activity.tokens == 500)
        #expect(await reader.activity(roots: [dir.url], period: period).activity.tokens == 500)
        try dir.append([
            CodexFixture.usageRecord(noon.addingTimeInterval(-30), responseID: "r-2", total: 700),
        ], to: file, modified: noon.addingTimeInterval(1))
        let after = await reader.activity(roots: [dir.url], period: period)
        #expect(after.activity.tokens == 1_200)
        #expect(after.activity.models.map(\.modelID) == ["gpt-example"])
    }

    /// Records leaving the period go away without disturbing the rest.
    @Test func discardingKeepsNewerRecords() {
        var records = [-3.0, -2, -1].map { ActivityRecord(key: "\($0)", timestamp: noon.addingTimeInterval($0), tokens: 1) }
        let all = records
        records.discard(before: noon.addingTimeInterval(-10))
        #expect(records == all)
        records.discard(before: noon.addingTimeInterval(-2))
        #expect(records.map(\.key) == ["-2.0", "-1.0"])
    }

    /// One response copied to another day belongs to the day it first appeared.
    @Test func aCopyOnAnotherDayCountsOnItsFirstDay() {
        let copies = [0.0, 60, -86_400, -86_340].map {
            ActivityRecord(key: "same", timestamp: noon.addingTimeInterval($0), tokens: 100, model: "m")
        }
        let history = ActivityHistory(records: copies, period: period)
        #expect(history.tokens == 100)
        #expect(history.requests == 1)
        #expect(history.days[29].tokens == 0)
        #expect(history.days[28].tokens == 100)
    }

    @Test func estimatorMatchesTheTableAndFollowsPriceChanges() throws {
        let table = try ModelPriceTable(data: Data("""
            {"models":{"m":{"input":"3","output":"15","cacheRead":"0.3","longContextThreshold":1000,"longInputMultiplier":"2",
              "changes":[{"effectiveFrom":"2026-09-01T00:00:00Z","price":{"input":"1","output":"5"}}]}}}
            """.utf8))
        var estimator = ModelPriceTable.Estimator(table)
        let old = Date(timeIntervalSince1970: 1_780_000_000)
        for split in [TokenBreakdown(input: 7, output: 11, cacheWrite: 13, cacheRead: 17), TokenBreakdown(input: 2_000, output: 1)] {
            for date in [old, noon, old] {
                #expect(estimator.cost(of: split, model: "m", at: date) == table.cost(of: split, model: "m", at: date))
            }
        }
        #expect(estimator.cost(of: TokenBreakdown(input: 100), model: "m", at: old) == Decimal(string: "0.0003"))
        #expect(estimator.cost(of: TokenBreakdown(input: 100), model: "m", at: noon) == Decimal(string: "0.0001"))
        #expect(estimator.cost(of: TokenBreakdown(input: 100), model: "unknown", at: noon) == nil)
        #expect(estimator.cost(of: TokenBreakdown(input: 100), model: "unknown", at: noon) == nil)
    }
}
