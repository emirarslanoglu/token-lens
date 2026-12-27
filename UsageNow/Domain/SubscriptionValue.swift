import Foundation

/// What the last 30 days would have cost at API prices, next to what the
/// person pays for their subscriptions.
///
/// The person enters the price: a plan's name doesn't tell what it costs them.
/// It's in US dollars, like the API prices, so nothing has to be converted.
struct SubscriptionValue: Equatable {
    struct Row: Equatable, Identifiable {
        let id: SourceKey
        let name: String
        /// The estimate at API prices, in USD.
        let value: Decimal
        let isComplete: Bool
        /// The monthly price in USD; `nil` until entered.
        let price: Decimal?

        /// How many times the price the usage would have cost.
        var multiple: Double? { SubscriptionValue.multiple(value, price) }
    }

    /// One per account with a cost estimate, in the order given.
    let rows: [Row]

    /// The accounts with a price together, when there are several.
    var total: (value: Decimal, price: Decimal, multiple: Double, isComplete: Bool)? {
        let priced = rows.filter { $0.price != nil }
        let value = priced.reduce(Decimal(0)) { $0 + $1.value }
        let price = priced.reduce(Decimal(0)) { $0 + ($1.price ?? 0) }
        guard priced.count > 1, let multiple = Self.multiple(value, price) else { return nil }
        return (value, price, multiple, priced.allSatisfy(\.isComplete))
    }

    /// - Parameter prices: Monthly prices in USD, by `SourceKey.description`.
    init(states: [ProviderState], prices: [String: Decimal], now: Date, calendar: Calendar = .autoupdatingCurrent) {
        rows = states.compactMap { state in
            guard !state.isMasked, let snapshot = state.snapshot, snapshot.status == .available,
                  // An API key is billed by use, not by subscription.
                  snapshot.reportedCosts == nil, ProviderCatalog.definition(for: state.provider).apiKey == nil else { return nil }
            let reading = OverviewReading(snapshot: snapshot, period: .month, now: now, calendar: calendar)
            guard let value = reading.estimatedCost, value > 0 else { return nil }
            return Row(id: state.id, name: state.displayName, value: value, isComplete: reading.isCostComplete,
                       price: Self.valid(prices[state.id.description]))
        }
    }

    static func valid(_ price: Decimal?) -> Decimal? { FinancialPolicy.valid(price) }

    private static func multiple(_ value: Decimal, _ price: Decimal?) -> Double? {
        guard let price, price > 0 else { return nil }
        return NSDecimalNumber(decimal: value / price).doubleValue
    }
}
