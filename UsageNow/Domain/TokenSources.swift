import Foundation

/// What one session used on one day.
struct SessionActivity: Sendable, Equatable {
    var id: String
    /// Its folder, tokens and cost.
    var usage = FolderActivity()
    /// The first and last response.
    var start: Date
    var end: Date

    init(id: String, at date: Date) {
        self.id = id
        start = date
        end = date
    }

    mutating func add(_ reading: ActivityRecordReader.Reading) {
        usage.folder = usage.folder ?? reading.record.folder
        usage.add(tokens: max(0, reading.record.tokens), cost: reading.cost)
        start = min(start, reading.record.timestamp)
        end = max(end, reading.record.timestamp)
    }

    mutating func add(_ other: SessionActivity) {
        usage.folder = usage.folder ?? other.usage.folder
        usage.add(other.usage)
        start = min(start, other.start)
        end = max(end, other.end)
    }
}

/// Tokens by what the tool recorded them as being for. The parts overlap: a
/// subagent can use a skill that reads an MCP server's result.
struct TokenOrigins: Sendable, Equatable {
    /// Tokens of every response that says what it was for.
    var tokens: Int64 = 0
    var subagents: Int64 = 0
    var skills: Int64 = 0
    var mcp: Int64 = 0
    var cacheReads: Int64 = 0
    /// These don't overlap. Responses without a recorded effort are missing.
    var efforts: [ActivityOrigin.Effort: Int64] = [:]

    mutating func add(_ record: ActivityRecord, origin: ActivityOrigin) {
        let count = max(0, record.tokens)
        tokens += count
        if origin.isSubagent { subagents += count }
        if origin.usesSkill { skills += count }
        if origin.usesMCP { mcp += count }
        cacheReads += max(0, record.breakdown?.cacheRead ?? 0)
        if let effort = origin.effort { efforts[effort, default: 0] += count }
    }

    mutating func add(_ other: TokenOrigins) {
        tokens += other.tokens
        subagents += other.subagents
        skills += other.skills
        mcp += other.mcp
        cacheReads += other.cacheReads
        efforts.merge(other.efforts, uniquingKeysWith: +)
    }

    func share(_ part: Int64) -> Double { tokens > 0 ? Double(part) / Double(tokens) : 0 }
}

/// Which Claude Code sessions used a period's tokens, and what for.
struct TokenSources: Equatable {
    struct Session: Equatable, Identifiable {
        var id: String
        /// `nil` for a general or temporary folder, or an unknown one.
        var project: String?
        /// False for deleted sessions: their folder went with them.
        var isFolderKnown: Bool
        var start: Date
        var end: Date
        var tokens: Int64
        var cost: Decimal?
        var isCostComplete: Bool
    }

    static let limit = 5

    /// The sessions with the most tokens, largest first.
    private(set) var sessions: [Session] = []
    private(set) var sessionCount = 0
    /// Everything Claude Code used in the period.
    private(set) var tokens: Int64 = 0
    /// What all sessions add up to, not only those listed. Less than `tokens`
    /// when a deleted subagent's session isn't known.
    private(set) var sessionTokens: Int64 = 0
    private(set) var origins = TokenOrigins()

    /// - Parameter projects: Names the projects as the Projects card does.
    init(states: [ProviderState], projects: ProjectBreakdown, period: OverviewPeriod, now: Date,
         calendar: Calendar = .autoupdatingCurrent) {
        var all: [Session] = []
        for state in states where state.provider == .claudeCode && !state.isMasked {
            guard let snapshot = state.snapshot, snapshot.status == .available else { continue }
            let days = OverviewReading(snapshot: snapshot, period: period, now: now, calendar: calendar).days
            var byID: [String: SessionActivity] = [:]
            for day in days {
                tokens += day.tokens
                if let value = day.origins { origins.add(value) }
                for session in day.sessions {
                    if byID[session.id]?.add(session) == nil { byID[session.id] = session }
                }
            }
            all += byID.values.map { session in
                Session(id: "\(state.id)/\(session.id)", project: session.usage.folder.flatMap { projects.names[$0] },
                        isFolderKnown: session.usage.folder != nil, start: session.start, end: session.end,
                        tokens: session.usage.tokens, cost: session.usage.estimatedCost,
                        isCostComplete: session.usage.isCostComplete)
            }
        }
        sessionCount = all.count
        sessionTokens = all.reduce(0) { $0 + $1.tokens }
        sessions = Array(all.filter { $0.tokens > 0 }
            .sorted { $0.tokens == $1.tokens ? $0.id < $1.id : $0.tokens > $1.tokens }.prefix(Self.limit))
    }
}
