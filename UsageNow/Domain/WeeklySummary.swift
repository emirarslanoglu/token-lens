import Foundation

/// The last complete calendar week, compared with the one before it.
struct WeeklySummary: Equatable {
    /// Midnight at the start of the week, and at the start of the next one.
    let start: Date
    let end: Date
    private(set) var tokens: Int64 = 0
    private(set) var cost: Decimal?
    private(set) var isCostComplete = true
    /// Relative to the week before; `nil` when nothing was recorded then.
    private(set) var change: Double?
    private(set) var busiestDay: Date?
    private(set) var topModel: String?
    private(set) var topProject: String?

    /// The last day of the week.
    func lastDay(calendar: Calendar = .autoupdatingCurrent) -> Date {
        calendar.date(byAdding: .day, value: -1, to: end) ?? end
    }

    /// Midnight at the start of the current week.
    static func currentWeek(at now: Date, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        calendar.dateInterval(of: .weekOfYear, for: now)?.start
    }

    /// `nil` when no tokens were recorded last week. Tools that meter in
    /// credits or requests are left out, so units never mix.
    init?(states: [ProviderState], now: Date, calendar: Calendar = .autoupdatingCurrent, home: String = NSHomeDirectory()) {
        guard let end = Self.currentWeek(at: now, calendar: calendar),
              let start = calendar.date(byAdding: .weekOfYear, value: -1, to: end),
              let earlier = calendar.date(byAdding: .weekOfYear, value: -1, to: start) else { return nil }
        self.start = start
        self.end = end
        var before: Int64 = 0
        var byDay: [Date: Int64] = [:]
        var byModel: [String: Int64] = [:]
        var folders: [ProjectBreakdown.Source] = []
        for state in states {
            guard let snapshot = state.snapshot, snapshot.status == .available,
                  let history = snapshot.activity.history, history.metric == .tokens else { continue }
            let days = history.days.filter { $0.start >= start && $0.start < end && $0.tokens > 0 }
            before += history.days.filter { $0.start >= earlier && $0.start < start }.reduce(0) { $0 + $1.tokens }
            for day in days {
                tokens += day.tokens
                byDay[day.start, default: 0] += day.tokens
                if let value = day.estimatedCost { cost = (cost ?? 0) + value }
                isCostComplete = isCostComplete && day.isCostComplete && day.estimatedCost != nil
                for model in day.models { byModel[model.displayName, default: 0] += model.totalTokens }
            }
            folders.append(.init(provider: state.provider, folders: days.flatMap(\.folders)))
        }
        guard tokens > 0 else { return nil }
        if before > 0 { change = Double(tokens - before) / Double(before) }
        busiestDay = byDay.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
        topModel = byModel.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
        topProject = ProjectBreakdown(sources: folders, home: home).projects.first?.name
    }
}

/// Says once a week how much was used the week before.
@MainActor
final class WeeklySummaryNotifier {
    nonisolated static let identifier = "weekly.summary"
    /// Not at midnight, when the week turns.
    static let earliestHour = 9
    private static let memoryKey = "weeklySummary.lastWeek"

    private let defaults: UserDefaults
    private let delivery: any LimitNoticeDelivering

    init(defaults: UserDefaults = .standard, delivery: any LimitNoticeDelivering = SystemNoticeDelivery()) {
        self.defaults = defaults
        self.delivery = delivery
    }

    /// Turned on in the middle of a week, it starts with the next one.
    func start(now: Date = .now, calendar: Calendar = .autoupdatingCurrent) {
        defaults.set(WeeklySummary.currentWeek(at: now, calendar: calendar), forKey: Self.memoryKey)
    }

    /// - Parameter states: The enabled sources, unmasked.
    func update(states: [ProviderState], quietHours: NotificationPolicy, now: Date = .now,
                calendar: Calendar = .autoupdatingCurrent) {
        guard let week = WeeklySummary.currentWeek(at: now, calendar: calendar),
              let earliest = calendar.date(bySettingHour: Self.earliestHour, minute: 0, second: 0, of: week), now >= earliest,
              // Waits for quiet hours to end rather than skipping the week.
              !quietHours.isQuiet(at: now, calendar: calendar) else { return }
        guard let announced = defaults.object(forKey: Self.memoryKey) as? Date else { return start(now: now, calendar: calendar) }
        guard announced < week else { return }
        // A source not read since the week ended may miss its last hours.
        let isWaiting = states.contains { state in
            state.failure == nil && (state.isRefreshing || (state.snapshot?.updatedAt ?? .distantPast) < week)
        }
        guard !isWaiting else { return }
        defaults.set(week, forKey: Self.memoryKey)
        guard let summary = WeeklySummary(states: states, now: now, calendar: calendar) else { return }
        delivery.deliver(identifier: Self.identifier, title: String(localized: "Weekly summary"), body: Self.body(summary), at: nil)
    }

    /// Numbers only. A project's name could show on the lock screen.
    static func body(_ summary: WeeklySummary, locale: Locale = AppLocale.current) -> String {
        let tokens = UsageFormatter.tokens(summary.tokens, locale: locale)
        var lines: [String] = []
        if let cost = summary.cost {
            let amount = (summary.isCostComplete ? "≈ " : "≥ ") + UsageFormatter.money(cost, locale: locale)
            lines.append(String(localized: "Last week: \(tokens) tokens, \(amount) at API prices"))
        } else {
            lines.append(String(localized: "Last week: \(tokens) tokens"))
        }
        if let change = summary.change {
            lines.append(String(localized: "\(WeeklySummary.percent(change, locale: locale)) compared with the week before"))
        }
        return lines.joined(separator: "\n")
    }
}

extension WeeklySummary {
    static func percent(_ change: Double, locale: Locale) -> String {
        change.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)).locale(locale))
    }
}
