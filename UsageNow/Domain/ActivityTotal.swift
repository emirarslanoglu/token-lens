import Foundation

/// The tokens and estimated cost of several sources over one period.
///
/// Sources metered in credits or requests have no token count and are left out,
/// so the total never mixes units.
struct ActivityTotal: Equatable {
    struct Part: Equatable, Identifiable {
        let provider: ProviderID
        var tokens: Int64
        var id: ProviderID { provider }
    }

    /// One per provider, largest first. A provider's accounts are added up.
    private(set) var parts: [Part] = []
    private(set) var tokens: Int64 = 0
    private(set) var cost: Decimal?
    /// False when some of the tokens couldn't be priced.
    private(set) var isCostComplete = true
    /// Whether part of the cost was worked out from another request mix.
    private(set) var isInferred = false
    private(set) var sourceCount = 0

    init(states: [ProviderState], period: OverviewPeriod, now: Date, calendar: Calendar = .autoupdatingCurrent) {
        for state in states {
            guard let snapshot = state.snapshot, snapshot.status == .available else { continue }
            let reading = OverviewReading(snapshot: snapshot, period: period, now: now, calendar: calendar)
            guard let tokens = reading.tokens, tokens > 0 else { continue }
            sourceCount += 1
            self.tokens += tokens
            if let index = parts.firstIndex(where: { $0.provider == state.provider }) {
                parts[index].tokens += tokens
            } else {
                parts.append(Part(provider: state.provider, tokens: tokens))
            }
            if let cost = reading.estimatedCost { self.cost = (self.cost ?? 0) + cost }
            isCostComplete = isCostComplete && reading.isCostComplete && reading.estimatedCost != nil
            if period == .allTime, (snapshot.activity.history?.coverage?.inferredTokens ?? 0) > 0 { isInferred = true }
        }
        parts.sort { $0.tokens == $1.tokens ? $0.provider < $1.provider : $0.tokens > $1.tokens }
    }
}
