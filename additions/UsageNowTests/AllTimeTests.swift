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
}
