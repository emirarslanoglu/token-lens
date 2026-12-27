import Foundation
import Testing
@testable import UsageNow

@MainActor
struct WeeklySummaryTests {
    /// Weeks from Monday; noon is Friday, 11 September 2026.
    private let calendar: Calendar = {
        var calendar = TestDates.utc
        calendar.firstWeekday = 2
        return calendar
    }()
    private let now = TestDates.noon
    private let monday = TestDates.noon.addingTimeInterval(-(4 * 86_400 + 43_200))

    private final class Recorder: LimitNoticeDelivering {
        var sent: [(identifier: String, title: String, body: String)] = []
        func deliver(identifier: String, title: String, body: String, at date: Date?) { sent.append((identifier, title, body)) }
        func cancel(identifiers: [String]) {}
        func cancelAll() {}
    }

    private func state(_ provider: ProviderID, updated: Date? = nil,
                       _ records: [(day: Double, tokens: Int64, cost: Decimal?, folder: String)]) -> ProviderState {
        var snapshot = Fixtures.snapshot(provider, at: updated ?? now)
        snapshot.activity.history = ActivityHistory(records: records.enumerated().map { index, record in
            ActivityRecord(key: "\(index)", timestamp: monday.addingTimeInterval(record.day * 86_400), tokens: record.tokens,
                           model: "example-model", cost: record.cost, folder: "/Users/example/Code/" + record.folder)
        }, period: ActivityPeriod(now: now, calendar: calendar))
        return ProviderState(provider: provider, snapshot: snapshot)
    }

    private func summary(_ states: [ProviderState]) -> WeeklySummary? {
        WeeklySummary(states: states, now: now, calendar: calendar, home: "/Users/example")
    }

    // MARK: The summary

    @Test func coversTheLastCompleteWeek() throws {
        let result = try #require(summary([
            // This week, last week's Sunday and Monday, and the Sunday before.
            state(.codex, [(0, 9_000, 9, "now"), (-0.01, 100, 1, "app"), (-7, 300, 2, "app"), (-7.01, 200, 5, "old")]),
            state(.claudeCode, [(-3, 200, 3, "site"), (-10, 100, 1, "old")]),
        ]))
        #expect(result.start == calendar.date(byAdding: .day, value: -7, to: monday))
        #expect(result.end == monday)
        #expect(result.lastDay(calendar: calendar) == calendar.date(byAdding: .day, value: -1, to: monday))
        #expect(result.tokens == 600)
        #expect(result.cost == 6)
        #expect(result.isCostComplete)
        #expect(result.change == 1, "600 after 300")
        #expect(result.busiestDay == result.start)
        #expect(result.topProject == "app")
        #expect(result.topModel != nil)
    }

    @Test func saysNothingWithoutActivityAndDoesNotInventAComparison() throws {
        #expect(summary([]) == nil)
        #expect(summary([state(.codex, [(0, 10, 1, "app")])]) == nil)
        let first = try #require(summary([state(.codex, [(-1, 10, nil, "app")])]))
        #expect(first.change == nil)
        #expect(first.cost == nil)
        #expect(!first.isCostComplete)
    }

    // MARK: The notification

    private func notifier() throws -> (WeeklySummaryNotifier, Recorder) {
        let defaults = try #require(UserDefaults(suiteName: "WeeklySummaryTests.\(UUID().uuidString)"))
        let recorder = Recorder()
        return (WeeklySummaryNotifier(defaults: defaults, delivery: recorder), recorder)
    }

    @Test func notifiesOncePerWeekFromTheNextOneOn() throws {
        let (notifier, recorder) = try notifier()
        let policy = NotificationPolicy()
        let states = [state(.codex, [(-1, 100, 1, "secret-project")])]
        func update(_ date: Date) { notifier.update(states: states, quietHours: policy, now: date, calendar: calendar) }
        notifier.start(now: monday.addingTimeInterval(-86_400), calendar: calendar)
        update(monday.addingTimeInterval(-3_600))
        update(monday.addingTimeInterval(8 * 3_600))
        #expect(recorder.sent.isEmpty, "Not before the week is over, nor at night")
        update(monday.addingTimeInterval(9 * 3_600))
        update(now)
        #expect(recorder.sent.count == 1)
        #expect(recorder.sent.first?.identifier == WeeklySummaryNotifier.identifier)
        #expect(recorder.sent.first?.body.contains("secret-project") == false)

        let (fresh, other) = try self.notifier()
        fresh.update(states: states, quietHours: policy, now: now, calendar: calendar)
        fresh.update(states: states, quietHours: policy, now: now, calendar: calendar)
        #expect(other.sent.isEmpty, "Turned on mid-week")
    }

    @Test func waitsForQuietHoursAndFreshReadings() throws {
        let (notifier, recorder) = try notifier()
        notifier.start(now: monday.addingTimeInterval(-86_400), calendar: calendar)
        let records: [(day: Double, tokens: Int64, cost: Decimal?, folder: String)] = [(-1, 100, 1, "app")]
        func update(_ state: ProviderState, _ policy: NotificationPolicy = NotificationPolicy()) {
            notifier.update(states: [state], quietHours: policy, now: now, calendar: calendar)
        }
        var quiet = NotificationPolicy()
        quiet.snoozedUntil = now.addingTimeInterval(60)
        update(state(.codex, records), quiet)
        update(state(.codex, updated: monday.addingTimeInterval(-60), records))
        update(ProviderState(provider: .codex))
        #expect(recorder.sent.isEmpty)
        update(state(.codex, records))
        #expect(recorder.sent.count == 1)
    }

    @Test func theMessageNamesTokensCostAndChange() throws {
        let english = Locale(identifier: "en_US")
        let full = try #require(summary([state(.codex, [(-1, 1_500_000, 12, "app"), (-8, 1_000_000, 1, "app")])]))
        let body = WeeklySummaryNotifier.body(full, locale: english)
        #expect(body.contains("1.5M") && body.contains("$12.00") && body.contains("+50%"))
        let bare = try #require(summary([state(.codex, [(-1, 1_500_000, nil, "app")])]))
        #expect(!WeeklySummaryNotifier.body(bare, locale: english).contains("$"))
        #expect(!WeeklySummaryNotifier.body(bare, locale: english).contains("%"))
    }

    // MARK: Subscriptions

    private func value(_ states: [ProviderState], _ prices: [String: Decimal]) -> SubscriptionValue {
        SubscriptionValue(states: states, prices: prices, now: now, calendar: calendar)
    }

    @Test func comparesTheLast30DaysWithTheMonthlyPrice() throws {
        let states = [state(.codex, [(0, 10, 50, "a"), (-20, 10, 150, "a")]), state(.claudeCode, [(0, 10, 90, "a"), (0, 10, nil, "a")]),
                      state(.antigravity, [(0, 10, 7, "a")]), state(.gemini, [(0, 10, nil, "a")])]
        let codex = states[0].id.description, claude = states[1].id.description
        let result = value(states, [codex: 20, claude: 100, states[2].id.description: 0])
        #expect(result.rows.map(\.id) == states.prefix(3).map(\.id), "Nothing to compare without an estimate")
        #expect(result.rows.map(\.value) == [200, 90, 7])
        #expect(result.rows.map(\.multiple) == [10, 0.9, nil])
        #expect(result.rows.map(\.isComplete) == [true, false, true])
        let total = try #require(result.total)
        #expect(total.value == 290)
        #expect(total.price == 120)
        #expect(!total.isComplete)
        #expect(value(states, [codex: 20]).total == nil, "One price is its own total")
        #expect(value(states.map { $0.presented(privacyMode: true, among: states) }, [codex: 20]).rows.isEmpty)
    }

    @Test func remembersPricesAndTheWeeklyChoice() throws {
        let defaults = try #require(UserDefaults(suiteName: "WeeklySummaryTests.\(UUID().uuidString)"))
        let preferences = AppPreferences(defaults: defaults, languageDomain: nil)
        #expect(preferences.subscriptionPrices.isEmpty)
        #expect(!preferences.sendsWeeklySummary)
        preferences.subscriptionPrices["codex"] = Decimal(string: "22.99")
        preferences.sendsWeeklySummary = true
        let again = AppPreferences(defaults: defaults, languageDomain: nil)
        #expect(again.subscriptionPrices == ["codex": Decimal(string: "22.99")!])
        #expect(again.sendsWeeklySummary)
    }
}
