import Foundation
import Testing
@testable import UsageNow

struct ActivityTotalTests {
    private let now = TestDates.noon

    private func state(_ provider: ProviderID, account: String? = nil, records: [(day: Int, tokens: Int64, cost: Decimal?)]) -> ProviderState {
        var snapshot = Fixtures.snapshot(provider, at: now)
        snapshot.activity.history = ActivityHistory(records: records.enumerated().map { index, record in
            ActivityRecord(key: "\(index)", timestamp: now.addingTimeInterval(-Double(record.day) * 86_400), tokens: record.tokens,
                           model: "unpriced-model", cost: record.cost)
        }, period: ActivityPeriod(now: now, calendar: TestDates.utc))
        return ProviderState(provider: provider, account: account.map { AccountTag(id: $0, name: $0) }, snapshot: snapshot)
    }

    private func total(_ states: [ProviderState], _ period: OverviewPeriod) -> ActivityTotal {
        ActivityTotal(states: states, period: period, now: now, calendar: TestDates.utc)
    }

    @Test func addsProvidersAndTheirAccountsForThePeriod() {
        let states = [
            state(.codex, records: [(0, 100, 1), (10, 1_000, 5)]),
            state(.claudeCode, records: [(0, 300, 2)]),
            state(.claudeCode, account: "work", records: [(0, 50, 1)]),
        ]
        let today = total(states, .today)
        #expect(today.tokens == 450)
        #expect(today.cost == 4)
        #expect(today.isCostComplete)
        #expect(today.sourceCount == 3)
        #expect(today.parts == [.init(provider: .claudeCode, tokens: 350), .init(provider: .codex, tokens: 100)])
        let month = total(states, .month)
        #expect(month.tokens == 1_450)
        #expect(month.parts.first?.provider == .codex)
    }

    @Test func leavesOutOtherUnitsAndMarksMissingPrices() {
        var requests = Fixtures.snapshot(.warp, at: now)
        requests.activity.history = ActivityHistory(requests: [now, now], period: ActivityPeriod(now: now, calendar: TestDates.utc))
        let mixed = total([state(.codex, records: [(0, 100, 1)]), state(.gemini, records: [(0, 20, nil)]),
                           ProviderState(provider: .warp, snapshot: requests)], .today)
        #expect(mixed.tokens == 120)
        #expect(mixed.sourceCount == 2)
        #expect(mixed.cost == 1)
        #expect(!mixed.isCostComplete)
        #expect(total([], .today).sourceCount == 0)
    }

    @Test func privacyModeHidesTheCost() {
        let states = [state(.codex, records: [(0, 100, 1)]), state(.claudeCode, records: [(0, 100, 1)])]
        let hidden = total(states.map { $0.presented(privacyMode: true, among: states) }, .today)
        #expect(hidden.tokens == 200)
        #expect(hidden.cost == nil)
    }
}
