import Foundation
import Testing
@testable import UsageNow

struct AllTimeTests {
    @Test func includesOlderRecordsAndKeepsShortPeriodsSeparate() {
        let now = TestDates.noon
        let old = now.addingTimeInterval(-400 * 86400)
        let first = ActivityRecord(key: "a", timestamp: old, tokens: 300, model: "test")
        let current = ActivityRecord(key: "b", timestamp: now, tokens: 100, model: "test")
        let future = ActivityRecord(key: "c", timestamp: now.addingTimeInterval(2 * 86400), tokens: 800, model: "test")
        var snapshot = Fixtures.snapshot(.codex, at: now)
        snapshot.activity.history = ActivityHistory(records: [first, first, current, future], period: .allTime(now: now))
        let all = OverviewReading(snapshot: snapshot, period: .allTime, now: now)
        #expect(all.tokens == 400)
        #expect(all.days.count == 2)
        #expect(all.requests == 2)
        #expect(all.models.first?.totalTokens == 400)
        #expect(OverviewReading(snapshot: snapshot, period: .month, now: now).tokens == 100)
        #expect(ActivityHistory(records: [first, current], period: ActivityPeriod(now: now, calendar: .current)).tokens == 100)
    }

    @Test func sparseCreditsAndRequests() {
        let now = TestDates.noon
        let old = now.addingTimeInterval(-100 * 86400)
        let period = ActivityPeriod.allTime(now: now)
        #expect(ActivityHistory(credits: [(old, 10), (now, 2)], period: period).credits == 12)
        #expect(ActivityHistory(requests: [old, old, now], period: period).requests == 3)
        #expect(ActivityHistory(requests: [], period: period).days.isEmpty)
    }

    @Test func indexAndSessionsNeverStack() {
        let now = TestDates.noon
        let record = ActivityRecord(key: "a", timestamp: now, tokens: 100, model: "test", cost: 1)
        var history = ActivityHistory(records: [record], period: .allTime(now: now))
        AllTimeActivity.include(.init(since: now, tokens: 98), in: &history)
        #expect(history.tokens == 100)
        #expect(history.indexedSince == nil)
        AllTimeActivity.include(.init(since: now.addingTimeInterval(-86400), tokens: 800), in: &history)
        var snapshot = Fixtures.snapshot(.codex, at: now)
        snapshot.activity.history = history
        let all = OverviewReading(snapshot: snapshot, period: .allTime, now: now)
        #expect(all.tokens == 800)
        #expect(all.estimatedCost == 1)
        #expect(!all.isCostComplete)
        #expect(all.days.first?.tokens == 100)
        #expect(OverviewReading(snapshot: snapshot, period: .month, now: now).tokens == 100)
    }

    @Test func copiesOfAResponseCountOnTheirFirstDayOnly() {
        let now = TestDates.noon
        let yesterday = now.addingTimeInterval(-86_400)
        func record(_ key: String, _ date: Date, _ tokens: Int64) -> ActivityRecord {
            ActivityRecord(key: key, timestamp: date, tokens: tokens, model: "test")
        }
        // The later copy comes first, as it does when a resumed session is read first.
        let records = CanonicalRecords([record("a", now, 900), record("a", yesterday, 40), record("a", yesterday, 50),
                                        record("b", now, 7), record("b", now, 7)])
        #expect(records.map(\.tokens) == [50, 7])
        #expect(Array(records) == Array(records), "Can be read again")
        #expect(ActivitySummary(records: records, since: TestDates.utc.startOfDay(for: now)).tokens == 7)
        let period = ActivityPeriod(now: now, calendar: TestDates.utc)
        let history = ActivityHistory(records: records, period: period)
        #expect(history.days.suffix(2).map(\.tokens) == [50, 7])
        #expect(history.requests == 2)
        // An older copy outside the period doesn't hide the one inside it.
        let recent = CanonicalRecords([record("a", yesterday, 50), record("a", now, 900)], since: now)
        #expect(recent.map(\.tokens) == [900])
    }

    @Test func privacyModeHidesAllTimeCosts() throws {
        let now = TestDates.noon
        let record = ActivityRecord(key: "a", timestamp: now, tokens: 100, model: "test", cost: 1)
        var snapshot = Fixtures.snapshot(.codex, at: now)
        snapshot.activity.history = CodexArchive.reconcile(records: [record], counted: [:], index: [], period: .allTime(now: now))
        let state = ProviderState(provider: .codex, snapshot: snapshot)
        #expect(OverviewReading(snapshot: snapshot, period: .allTime, now: now).estimatedCost == 1)
        let hidden = try #require(state.presented(privacyMode: true, among: [state]).snapshot)
        #expect(hidden.activity.history?.coverage == nil)
        let reading = OverviewReading(snapshot: hidden, period: .allTime, now: now)
        #expect(reading.tokens == 100)
        #expect(reading.estimatedCost == nil)
        #expect(reading.models.allSatisfy { $0.estimatedCost == nil })
    }

    @Test func reportedCostsCoverEveryDay() {
        let today = ReportedCosts.utc.startOfDay(for: TestDates.noon)
        let costs = ReportedCosts(days: [today: 2, today.addingTimeInterval(-90 * 86_400): 5], today: today)
        #expect(costs.total(period: .month) == 2)
        #expect(costs.total(period: .allTime) == 7)
    }
}
