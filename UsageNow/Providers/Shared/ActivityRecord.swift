import Foundation

/// One model response observed in a local session file. Holds counts,
/// identifiers and the session's folder — never prompt, response, or tool
/// content.
struct ActivityRecord: Sendable, Equatable {
    /// Identifies the response, so copies (resumed or forked sessions,
    /// repeated streaming records) are counted once.
    var key: String
    var timestamp: Date
    var tokens: Int64
    var model: String?
    /// Tokens split the way providers charge for them, when the tool records
    /// the split. Needed for a cost estimate: cached tokens cost a fraction
    /// of fresh ones, and output costs several times more.
    var breakdown: TokenBreakdown? = nil
    /// How many model responses this record stands for. One for tools that
    /// record each response; a whole turn's count for tools that record
    /// turns (Grok Build). Session totals may report tokens without a count.
    var requests: Int64? = 1
    /// What the tool itself recorded this activity as costing, in USD, when
    /// it records that (Cline, Grok Build). Used instead of an estimate from
    /// the price table: it's the tool's own figure for the models it ran.
    var cost: Decimal? = nil
    /// The folder the session ran in, when the tool records it.
    var folder: String? = nil
    /// The session the response belongs to, when the reader keeps track of it.
    var session: String? = nil
    /// What the response was for, when the tool records it.
    var origin: ActivityOrigin? = nil

    /// Everything billed as input: fresh tokens plus cache writes and reads.
    var inputTokens: Int64? {
        guard let breakdown else { return nil }
        return breakdown.input + breakdown.cacheWrite + breakdown.cacheRead
    }

    var outputTokens: Int64? { breakdown?.output }
}

/// What Claude Code recorded a response as being for. Says only whether a
/// skill or MCP server was involved: their names can be personal.
struct ActivityOrigin: Sendable, Equatable {
    enum Effort: UInt8, Sendable, CaseIterable {
        case low = 1, medium, high, xhigh, max
        /// A level this version of the app doesn't know.
        case other

        init(recorded name: String) {
            self = switch name {
            case "low": .low
            case "medium": .medium
            case "high": .high
            case "xhigh": .xhigh
            case "max": .max
            default: .other
            }
        }
    }

    /// One byte, because a month of sessions has a great many records:
    /// three flags, then the effort.
    let rawValue: UInt8

    init(isSubagent: Bool = false, usesSkill: Bool = false, usesMCP: Bool = false, effort: Effort? = nil) {
        rawValue = (isSubagent ? 1 : 0) | (usesSkill ? 2 : 0) | (usesMCP ? 4 : 0) | (effort?.rawValue ?? 0) << 3
    }

    init?(rawValue: UInt8) {
        guard rawValue >> 3 <= Effort.other.rawValue else { return nil }
        self.rawValue = rawValue
    }

    var isSubagent: Bool { rawValue & 1 != 0 }
    var usesSkill: Bool { rawValue & 2 != 0 }
    /// Whether the response worked on the result of an MCP tool.
    var usesMCP: Bool { rawValue & 4 != 0 }
    /// `nil` when none was recorded.
    var effort: Effort? { Effort(rawValue: rawValue >> 3) }
}

/// Each response once. A streamed response belongs to one calendar day, so of
/// its copies across files the earliest counts, and of equally early ones the
/// one with the most tokens.
///
/// Reads the records in place: a month of them is never copied into an array.
struct CanonicalRecords<Base: Collection>: Sequence where Base.Element == ActivityRecord {
    private struct Choice {
        var position: Int
        var timestamp: Date
        var tokens: Int64
    }

    struct Iterator: IteratorProtocol {
        fileprivate var base: Base.Iterator
        fileprivate var position = 0
        fileprivate let isChosen: (Int, ActivityRecord) -> Bool

        mutating func next() -> ActivityRecord? {
            while let record = base.next() {
                defer { position += 1 }
                if isChosen(position, record) { return record }
            }
            return nil
        }
    }

    private let base: Base
    private let choices: [String: Choice]

    init(_ base: Base, since: Date = .distantPast) {
        var choices: [String: Choice] = [:]
        for (position, record) in base.enumerated() where record.timestamp >= since {
            if let known = choices[record.key], known.timestamp < record.timestamp
                || (known.timestamp == record.timestamp && known.tokens >= record.tokens) { continue }
            choices[record.key] = Choice(position: position, timestamp: record.timestamp, tokens: record.tokens)
        }
        self.base = base
        self.choices = choices
    }

    func makeIterator() -> Iterator {
        Iterator(base: base.makeIterator()) { [choices] in choices[$1.key]?.position == $0 }
    }
}

/// Local activity aggregated from session records.
struct ActivitySummary: Sendable, Equatable {
    var tokens: Int64 = 0
    var requests: Int64 = 0
    var isRequestCountKnown = true
    var latestModel: String?
    var latestModelAt: Date?
    /// Activity per model, most active first. Records without a model count
    /// toward the totals only.
    var models: [ModelActivity] = []
    /// What this activity would have cost at list prices, in USD, summed over
    /// the models Token Lens has a price for. `nil` when it has none of them.
    var estimatedCost: Decimal?
    /// False when some activity is missing from `estimatedCost`, because a
    /// model has no published price or a tool recorded no token split. True
    /// when there was nothing to price.
    var isCostComplete = true

    /// Sums records at or after `since`, counting each key once. Which copy
    /// counts is worked out as in `ActivityHistory`, also from the records
    /// before `since`: a copy made after midnight isn't activity of that day.
    init(records: some Collection<ActivityRecord>, since: Date, prices: ModelPriceTable = .bundled) {
        self.init(records: CanonicalRecords(records), since: since, prices: prices)
    }

    /// For readers that already worked out which copy of each response counts.
    init(records: CanonicalRecords<some Collection<ActivityRecord>>, since: Date, prices: ModelPriceTable = .bundled) {
        var reader = ActivityRecordReader(prices: prices)
        var tally = ActivityTally()
        for record in records where record.timestamp >= since {
            tally.add(reader.read(record))
        }
        self = tally.summary
    }

    init() {}
}

/// Works out what a record adds to a total: its model's name and its cost.
/// Shared by a day's total and the period's, so each record is priced once.
struct ActivityRecordReader {
    struct Reading {
        var record: ActivityRecord
        /// Trimmed; `nil` when the record names no model.
        var model: String?
        var cost: Decimal?
    }

    private var estimator: ModelPriceTable.Estimator
    private var names: [String: String] = [:]

    init(prices: ModelPriceTable) { estimator = ModelPriceTable.Estimator(prices) }

    mutating func read(_ record: ActivityRecord) -> Reading {
        guard let recorded = record.model else { return Reading(record: record) }
        let model: String
        if let known = names[recorded] {
            model = known
        } else {
            model = recorded.trimmingCharacters(in: .whitespacesAndNewlines)
            names[recorded] = model
        }
        guard !model.isEmpty else { return Reading(record: record) }
        // Price before aggregating: a model may change rates inside
        // one day or the 30-day history. Old activity keeps its rate.
        let cost = record.cost.map { max(0, $0) }
            ?? record.breakdown.flatMap { estimator.cost(of: $0, model: model, at: record.timestamp) }
        return Reading(record: record, model: model, cost: cost)
    }
}

/// Adds records up one at a time, so a month of them never has to be copied
/// or grouped first. The caller leaves out duplicates.
struct ActivityTally {
    private var total = ActivitySummary()
    private var byModel: [String: ModelActivity] = [:]
    private var unpricedTokens: Int64 = 0

    mutating func add(_ reading: ActivityRecordReader.Reading) {
        let record = reading.record
        let tokens = max(0, record.tokens)
        let requests = record.requests.map { max(1, $0) }
        total.tokens += tokens
        total.requests += requests ?? 0
        total.isRequestCountKnown = total.isRequestCountKnown && requests != nil
        guard let model = reading.model else {
            unpricedTokens += tokens
            return
        }

        if record.timestamp >= (total.latestModelAt ?? .distantPast) {
            total.latestModel = model
            total.latestModelAt = record.timestamp
        }
        Self.add(record, tokens: tokens, requests: requests, cost: reading.cost,
                 to: &byModel[model, default: ModelActivity(modelID: model, totalTokens: 0, requests: 0)])
        if reading.cost == nil {
            unpricedTokens += record.breakdown.map { max(0, $0.total) } ?? tokens
        }
    }

    var summary: ActivitySummary {
        var summary = total
        for cost in byModel.values.lazy.compactMap(\.estimatedCost) {
            summary.estimatedCost = (summary.estimatedCost ?? 0) + cost
        }
        // "Complete" means nothing was left out, which is also true of a day
        // with no activity at all — there the estimate is simply absent.
        summary.isCostComplete = unpricedTokens == 0
        summary.models = Array(byModel.values).sortedByActivity()
        return summary
    }

    private static func add(_ record: ActivityRecord, tokens: Int64, requests: Int64?, cost: Decimal?, to entry: inout ModelActivity) {
        entry.totalTokens += tokens
        entry.requests += requests ?? 0
        entry.isRequestCountKnown = entry.isRequestCountKnown && requests != nil
        entry.inputTokens = adding(record.inputTokens, to: entry.inputTokens)
        entry.outputTokens = adding(record.outputTokens, to: entry.outputTokens)
        entry.lastUsedAt = max(entry.lastUsedAt ?? .distantPast, record.timestamp)
        if let cost { entry.estimatedCost = (entry.estimatedCost ?? 0) + cost }
    }

    /// A split stays known once any record reports it.
    private static func adding(_ value: Int64?, to total: Int64?) -> Int64? {
        guard let value else { return total }
        return (total ?? 0) + max(0, value)
    }
}

extension [ActivityRecord] {
    /// Drops records older than `date`. Leaves the array untouched when there
    /// are none: `removeAll` copies a shared array even if nothing matches.
    mutating func discard(before date: Date) {
        guard contains(where: { $0.timestamp < date }) else { return }
        self = filter { $0.timestamp >= date }
    }

    /// `session`, sharing the previous record's copy, like `sharing(_:)`.
    func sharing(session: String) -> String {
        guard let previous = last?.session, previous == session else { return session }
        return previous
    }

    /// `model`, sharing the previous record's copy of the name. A session has
    /// thousands of records and rarely changes model; decoding gives each its
    /// own copy.
    func sharing(_ model: String?) -> String? {
        guard let previous = last?.model, previous == model else { return model }
        return previous
    }
}

enum SessionTimestamp {
    private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// Parses ISO 8601 timestamps as written by the tools: "Z" or "+00:00"
    /// offsets, with or without fractional seconds of any precision.
    static func parse(_ string: String?) -> Date? {
        guard let string else { return nil }
        return try? Date(string, strategy: style)
    }
}
