import Foundation

/// One line of a widget: a provider and the limit shown for it. Without a
/// known percentage there is no limit, so no gauge is ever drawn empty.
struct WidgetSummaryRow: Identifiable, Equatable {
    let provider: WidgetProviderSnapshot
    var window: UsageWindow?

    var id: String { "\(provider.id)|\(window?.id ?? "")" }

    func isStale(at date: Date) -> Bool {
        guard let captured = window?.observedAt ?? provider.updatedAt else { return false }
        return date.timeIntervalSince(captured) > WidgetSnapshot.staleThreshold
    }
}

extension WidgetSnapshot {
    /// The rows for a widget with room for `limit` of them. Every provider
    /// gets its tightest limit before any gets a second one, and the order
    /// stays as configured, so rows don't jump between refreshes.
    ///
    /// - Parameter limitsOnly: Leaves out providers without a percentage.
    func rows(fitting limit: Int, limitsOnly: Bool = false) -> [WidgetSummaryRow] {
        var source = self
        if limitsOnly {
            source.state = .providers(providers.filter { $0.mostRelevantWindow != nil })
        }
        let shown = source.providers(fitting: limit)
        let extras = shown
            .flatMap { provider in
                provider.windows
                    .filter { $0.usage != nil && $0.id != provider.mostRelevantWindow?.id }
                    .map { WidgetSummaryRow(provider: provider, window: $0) }
            }
            .enumerated()
            .sorted { lhs, rhs in
                guard let left = lhs.element.window?.usage, let right = rhs.element.window?.usage, left != right else {
                    return lhs.offset < rhs.offset
                }
                return left > right
            }
            .prefix(max(0, limit - shown.count))
            .map(\.element)
        return shown.flatMap { provider -> [WidgetSummaryRow] in
            guard let tightest = provider.mostRelevantWindow else { return [WidgetSummaryRow(provider: provider)] }
            let windows = [tightest] + extras.filter { $0.provider.id == provider.id }.compactMap(\.window)
            return windows.sortedForDisplay().map { WidgetSummaryRow(provider: provider, window: $0) }
        }
    }

    /// Tokens used today by every provider that counts them, or `nil` when
    /// none does. Credits and requests are never mixed in.
    var tokensToday: Int64? {
        let counts = providers.compactMap(\.tokensToday)
        return counts.isEmpty ? nil : counts.reduce(0, +)
    }

    /// The last two weeks of all providers together, as shares of the
    /// busiest day. Each provider's own shares are first put back on a
    /// common scale; a provider without that scale is left out unless it is
    /// the only one shown.
    var recentDays: [Double]? {
        if providers.count == 1 { return providers[0].recentDays }
        var totals = [Double](repeating: 0, count: WidgetProviderSnapshot.recentDayCount)
        for provider in providers {
            guard let days = provider.recentDays, let peak = provider.recentPeakTokens else { continue }
            // Today is last in every series, so line them up from the end.
            for (offset, share) in days.reversed().enumerated() where offset < totals.count {
                totals[totals.count - 1 - offset] += share * Double(peak)
            }
        }
        guard let peak = totals.max(), peak > 0 else { return nil }
        return totals.map { $0 / peak }
    }

    /// When the oldest reading was made, once it is too old to pass as current.
    func staleReadingDate(at date: Date) -> Date? {
        let oldest = providers.compactMap(\.updatedAt).min() ?? generatedAt
        return date.timeIntervalSince(oldest) > Self.staleThreshold ? oldest : nil
    }
}
