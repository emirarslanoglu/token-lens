import Foundation

/// The days local activity is read for: today and the days before it.
///
/// Readers parse records from `start` on, so the same pass serves today's
/// numbers and the history chart. Days follow the user's calendar, so a day
/// is midnight to midnight where they are.
struct ActivityPeriod: Sendable, Equatable {
    /// Days shown in the history, today included. Claude Code deletes
    /// transcripts after 30 days by default, so a longer range would show
    /// gaps that aren't real.
    static let historyDays = 30

    var calendar: Calendar
    /// Midnight at the start of today.
    var today: Date
    /// Midnight at the start of the first day in the history.
    var start: Date
    var dayCount: Int
    private(set) var isAllTime = false

    static func allTime(now: Date, calendar: Calendar = .autoupdatingCurrent) -> Self {
        var period = Self(now: now, calendar: calendar, days: 1)
        period.start = Date(timeIntervalSince1970: 0)
        period.isAllTime = true
        return period
    }

    /// Avoid allocating empty days back to 1970 for sparse archives.
    func chartDays(_ recorded: some Sequence<Date>) -> [Date] {
        isAllTime ? recorded.filter { $0 <= today }.sorted() : dayStarts
    }

    init(now: Date, calendar: Calendar, days: Int = ActivityPeriod.historyDays) {
        self.calendar = calendar
        dayCount = max(1, days)
        today = calendar.startOfDay(for: now)
        start = calendar.date(byAdding: .day, value: -(dayCount - 1), to: today) ?? today
    }

    /// Each day's midnight, oldest first. Walks the calendar rather than
    /// adding 24 hours, so days around a clock change stay days.
    var dayStarts: [Date] {
        (0..<dayCount).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    func dayStart(for date: Date) -> Date {
        calendar.startOfDay(for: date)
    }
}

/// Finds the day of many dates. Sessions are recorded in order, so the next
/// date is nearly always on the same day and needs no calendar arithmetic.
private struct DayFinder {
    let period: ActivityPeriod
    private var current: DateInterval?

    init(period: ActivityPeriod) { self.period = period }

    mutating func dayStart(for date: Date) -> Date {
        // `DateInterval.contains` includes the end, which is the next day.
        if let current, date >= current.start, date < current.end { return current.start }
        current = period.calendar.dateInterval(of: .day, for: date)
        return current?.start ?? period.dayStart(for: date)
    }
}

/// Local activity per day over `ActivityPeriod`, for the popover's chart.
///
/// Like `LocalActivity`, this is what the tool recorded on this Mac — not
/// quota and not a bill.
struct ActivityHistory: Sendable, Equatable {
    /// What the chart's bars measure. Tokens where the tool records them;
    /// otherwise the tool's own meter.
    enum Metric: Sendable, Equatable {
        case tokens
        case credits
        case requests
    }

    struct Day: Sendable, Equatable, Identifiable {
        /// Midnight at the start of the day.
        var start: Date
        var tokens: Int64 = 0
        var requests: Int64 = 0
        var isRequestCountKnown = true
        var estimatedCost: Decimal?
        var isCostComplete = true
        var credits: Decimal?
        /// Numeric model aggregates only; never sessions or text.
        var models: [ModelActivity] = []
        /// Tokens per session folder. Shown in Overview and nowhere else:
        /// never exported, reported, or handed to the widget.
        var folders: [FolderActivity] = []
        /// Tokens per session and by what they were for, from tools that
        /// record it. Overview only, like `folders`.
        var sessions: [SessionActivity] = []
        var origins: TokenOrigins?

        var id: Date { start }
    }

    var metric: Metric
    /// Every day in the period, oldest first, including days with no activity.
    var days: [Day]
    var tokens: Int64
    var requests: Int64
    /// What the period's tokens would have cost at published API prices, in
    /// USD. `nil` when nothing could be priced.
    var estimatedCost: Decimal?
    var isCostComplete: Bool
    var credits: Decimal?
    /// The model with the most tokens over the period.
    var topModel: String?
    // The local thread index can outlive individual session logs.
    var indexedSince: Date? = nil
    var coverage: CodexCoverage? = nil

    /// True when any day has something to show.
    var hasActivity: Bool {
        indexedSince != nil || days.contains { $0.tokens > 0 || $0.requests > 0 || ($0.credits ?? 0) > 0 }
    }

    /// The bar height for `day`, in the chart's metric.
    func value(of day: Day) -> Double {
        switch metric {
        case .tokens: Double(day.tokens)
        case .credits: NSDecimalNumber(decimal: day.credits ?? 0).doubleValue
        case .requests: Double(day.requests)
        }
    }
}

extension ActivityHistory {
    /// Token history from model responses, priced per day the same way as
    /// today's estimate.
    init(records: some Collection<ActivityRecord>, period: ActivityPeriod, prices: ModelPriceTable = .bundled) {
        self.init(records: CanonicalRecords(records, since: period.start), period: period, prices: prices)
    }

    /// For readers that already worked out which copy of each response counts.
    init(records: CanonicalRecords<some Collection<ActivityRecord>>, period: ActivityPeriod, prices: ModelPriceTable = .bundled) {
        var reader = ActivityRecordReader(prices: prices)
        var finder = DayFinder(period: period)
        var byDay: [Date: ActivityTally] = [:]
        var folders: [Date: [String?: FolderActivity]] = [:]
        var sessions: [Date: [String: SessionActivity]] = [:]
        var origins: [Date: TokenOrigins] = [:]
        var all = ActivityTally()
        for record in records where record.timestamp >= period.start {
            let day = finder.dayStart(for: record.timestamp)
            if period.isAllTime, day > period.today { continue }
            let reading = reader.read(record)
            byDay[day, default: ActivityTally()].add(reading)
            all.add(reading)
            folders[day, default: [:]][record.folder, default: FolderActivity(folder: record.folder)]
                .add(tokens: max(0, record.tokens), cost: reading.cost)
            if let session = record.session {
                sessions[day, default: [:]][session, default: SessionActivity(id: session, at: record.timestamp)].add(reading)
            }
            if let origin = record.origin { origins[day, default: TokenOrigins()].add(record, origin: origin) }
        }
        let days = period.chartDays(byDay.keys).map { start in
            let summary = byDay[start]?.summary ?? ActivitySummary()
            return Day(
                start: start,
                tokens: summary.tokens,
                requests: summary.isRequestCountKnown ? summary.requests : 0,
                isRequestCountKnown: summary.isRequestCountKnown,
                estimatedCost: summary.estimatedCost,
                isCostComplete: summary.isCostComplete,
                models: summary.models,
                folders: (folders[start] ?? [:]).values.sorted { ($0.folder ?? "") < ($1.folder ?? "") },
                sessions: (sessions[start] ?? [:]).values.sorted { $0.id < $1.id },
                origins: origins[start]
            )
        }
        let total = all.summary
        self.init(
            metric: .tokens,
            days: days,
            tokens: total.tokens,
            requests: total.isRequestCountKnown ? total.requests : 0,
            estimatedCost: total.estimatedCost,
            isCostComplete: total.isCostComplete,
            credits: nil,
            topModel: total.models.first?.modelID
        )
    }

    /// Credit history for tools that meter in credits and record no tokens.
    init(credits entries: [(date: Date, credits: Decimal)], period: ActivityPeriod) {
        var byDay: [Date: (credits: Decimal, requests: Int64)] = [:]
        for entry in entries where entry.date >= period.start {
            let start = period.dayStart(for: entry.date)
            byDay[start, default: (0, 0)].credits += entry.credits
            byDay[start, default: (0, 0)].requests += 1
        }
        let days = period.chartDays(byDay.keys).map { start in
            Day(start: start, requests: byDay[start]?.requests ?? 0, credits: byDay[start]?.credits ?? 0)
        }
        self.init(
            metric: .credits,
            days: days,
            tokens: 0,
            requests: days.reduce(0) { $0 + $1.requests },
            estimatedCost: nil,
            isCostComplete: true,
            credits: days.reduce(Decimal.zero) { $0 + ($1.credits ?? 0) },
            topModel: nil
        )
    }

    /// Request history for tools that time each request but meter nothing
    /// per day.
    init(requests dates: [Date], period: ActivityPeriod) {
        var byDay: [Date: Int64] = [:]
        for date in dates where date >= period.start {
            byDay[period.dayStart(for: date), default: 0] += 1
        }
        let days = period.chartDays(byDay.keys).map { Day(start: $0, requests: byDay[$0] ?? 0) }
        self.init(
            metric: .requests,
            days: days,
            tokens: 0,
            requests: days.reduce(0) { $0 + $1.requests },
            estimatedCost: nil,
            isCostComplete: true,
            credits: nil,
            topModel: nil
        )
    }
}
