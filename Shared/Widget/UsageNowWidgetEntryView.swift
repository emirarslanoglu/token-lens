import SwiftUI
import WidgetKit

/// One rendered moment of the widget: the snapshot the app published, or
/// nothing if it hasn't published one yet.
struct UsageNowWidgetEntry: TimelineEntry, Sendable {
    var date: Date
    var snapshot: WidgetSnapshot?
}

struct UsageNowWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family

    let entry: UsageNowWidgetEntry
    var planning: PlanningWidgetKind? = nil

    private var snapshot: WidgetSnapshot? { entry.snapshot?.asOf(entry.date) }

    var body: some View {
        content
            .environment(\.usageAmountStyle, entry.snapshot?.usageAmountStyle ?? .default)
            .widgetURL(destination)
            .containerBackground(.background, for: .widget)
    }

    private var destination: URL {
        if let planning, family == .systemSmall,
           let first = snapshot?.planningRows(for: planning, at: entry.date).first {
            return WidgetRoute.destination(for: first.provider)
        }
        guard let providers = snapshot?.providers, providers.count == 1, let provider = providers.first else {
            return WidgetRoute.base
        }
        return WidgetRoute.destination(for: provider)
    }

    @ViewBuilder
    private var content: some View {
        if let snapshot {
            switch snapshot.state {
            case .noProvidersEnabled:
                WidgetMessageView(
                    title: "No providers enabled",
                    message: "Open Token Lens to choose providers."
                )
            case .noProvidersDetected:
                WidgetMessageView(
                    title: "No providers detected",
                    message: "Install or use a supported AI coding tool to start tracking usage."
                )
            case .providers(let providers):
                if providers.isEmpty {
                    WidgetMessageView(title: "Selected account unavailable", message: "Edit this widget to choose an enabled provider and account.")
                } else if let planning {
                    PlanningWidgetView(kind: planning, snapshot: snapshot, now: entry.date, family: family)
                } else if family == .systemSmall {
                    SmallUsageWidgetView(snapshot: snapshot, now: entry.date)
                } else if family == .systemLarge {
                    LargeUsageWidgetView(snapshot: snapshot, now: entry.date)
                } else {
                    MediumUsageWidgetView(snapshot: snapshot, now: entry.date)
                }
            }
        } else {
            WidgetMessageView(
                title: "Open Token Lens",
                message: "Open Token Lens to load usage data."
            )
        }
    }
}

private extension View {
    func accountLink(_ provider: WidgetProviderSnapshot) -> some View {
        Link(destination: WidgetRoute.destination(for: provider)) {
            self.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// One main thing: a limit as a large number, two limits as rings, or
/// today's tokens when no provider reports a percentage.
struct SmallUsageWidgetView: View {
    nonisolated static let maxRows = 2

    let snapshot: WidgetSnapshot
    let now: Date

    var body: some View {
        let limits = snapshot.rows(fitting: Self.maxRows, limitsOnly: true)
        if snapshot.providers.count > 1, limits.count > 1 {
            rings(limits)
        } else if let row = snapshot.providers.count == 1 ? tightest : limits.first,
                  let window = row.window, let usage = window.usage {
            single(row, window: window, usage: usage)
        } else {
            activity
        }
    }

    /// A provider chosen on its own shows its tightest limit, not two rings.
    private var tightest: WidgetSummaryRow? {
        guard let provider = snapshot.providers.first, let window = provider.mostRelevantWindow else { return nil }
        return WidgetSummaryRow(provider: provider, window: window)
    }

    private func single(_ row: WidgetSummaryRow, window: UsageWindow, usage: UsagePercentage) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            title(row.provider)
            window.scopedTitle.widgetCaption()
            Spacer(minLength: 0)
            WidgetSinglePercentage(usage: usage)
            WidgetLimitBar(usage: usage)
                .padding(.top, 2)
                .padding(.bottom, 7)
            if row.isStale(at: now), let captured = window.observedAt ?? row.provider.updatedAt {
                WidgetUpdatedLine(updatedAt: captured, now: now)
            } else if let resetsAt = window.resetsAt {
                WidgetResetLine(resetsAt: resetsAt, now: now)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetLimitAccessibility(row, now: now)
    }

    private func rings(_ limits: [WidgetSummaryRow]) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                ForEach(limits) { WidgetRingCell(row: $0, now: now, size: 52) }
            }
            Spacer(minLength: 0)
            if let stale = snapshot.staleReadingDate(at: now) {
                WidgetUpdatedLine(updatedAt: stale, now: now)
            } else if let next = limits.compactMap(\.window?.resetsAt).filter({ $0 > now }).min() {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        Text("Next reset")
                        WidgetCountdown(resetsAt: next, now: now)
                    }
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                        WidgetCountdown(resetsAt: next, now: now)
                    }
                }
                .widgetCaption()
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var activity: some View {
        let single = snapshot.providers.count == 1 ? snapshot.providers.first : nil
        VStack(alignment: .leading, spacing: 0) {
            if let single { title(single) }
            if let tokens = snapshot.tokensToday {
                WidgetTotal(tokens: tokens, size: 34, showsTitle: single == nil, staleSince: snapshot.staleReadingDate(at: now), now: now)
            } else {
                ForEach(snapshot.providers.prefix(3)) { provider in
                    if single == nil { title(provider).padding(.top, 2) }
                    WidgetProviderStatus(provider: provider)
                }
            }
            if let days = snapshot.recentDays {
                WidgetActivityChart(days: days, spacing: 2.5).padding(.top, 8)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(_ provider: WidgetProviderSnapshot) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: provider.displayName).font(WidgetLayout.title).lineLimit(1)
            Spacer(minLength: 0)
            WidgetLogo(provider: provider.provider, size: 15)
        }
    }
}

/// "11% left", as large as the small widget allows.
private struct WidgetSinglePercentage: View {
    let usage: UsagePercentage
    @Environment(\.usageAmountStyle) private var style

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            WidgetPercentage(usage: usage, size: 40, showsSymbol: false).layoutPriority(1)
            ViewThatFits(in: .horizontal) {
                style.unit
                style.compactUnit
            }
            .font(WidgetLayout.title.weight(.regular))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            // Above the word, where it takes no width from either.
            .overlay(alignment: .topLeading) {
                if let symbol = usage.level.symbolName {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(usage.level.widgetTint)
                        .widgetAccentable()
                        .offset(y: -17)
                }
            }
        }
    }
}

/// Today's tokens and two weeks of activity, beside up to three rings.
struct MediumUsageWidgetView: View {
    nonisolated static let maxRows = 3

    let snapshot: WidgetSnapshot
    let now: Date

    var body: some View {
        let limits = snapshot.rows(fitting: Self.maxRows, limitsOnly: true)
        let tokens = snapshot.tokensToday
        HStack(spacing: 12) {
            if let tokens {
                total(tokens)
                    .frame(minWidth: 88, maxWidth: .infinity, alignment: .leading)
            }
            if !limits.isEmpty {
                HStack(alignment: .top, spacing: 2) {
                    ForEach(limits) { row in
                        WidgetRingCell(row: row, now: now, size: ringSize(limits.count), isDetailed: tokens == nil)
                            .accountLink(row.provider)
                            .frame(maxWidth: tokens == nil ? .infinity : cellWidth(limits.count))
                    }
                }
                .layoutPriority(1)
            } else if tokens == nil || snapshot.providers.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(snapshot.providers(fitting: Self.maxRows)) { provider in
                        activity(provider).accountLink(provider)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func ringSize(_ count: Int) -> CGFloat { count == 1 ? 68 : count == 2 ? 58 : 52 }

    private func cellWidth(_ count: Int) -> CGFloat { count == 1 ? 110 : count == 2 ? 84 : 74 }

    private func total(_ tokens: Int64) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            WidgetTotal(tokens: tokens, staleSince: snapshot.staleReadingDate(at: now), now: now)
            if let days = snapshot.recentDays {
                WidgetActivityChart(days: days).padding(.top, 8)
            }
        }
    }

    private func activity(_ provider: WidgetProviderSnapshot) -> some View {
        HStack(spacing: 8) {
            WidgetLogo(provider: provider.provider, size: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: provider.displayName).font(WidgetLayout.title).lineLimit(1)
                WidgetProviderStatus(provider: provider)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The total and its chart, then one row per limit. The chart takes the
/// height the rows leave, so few rows never mean an empty half.
struct LargeUsageWidgetView: View {
    nonisolated static let maxRows = 4
    /// Without a total on top there is room for more.
    nonisolated static let maxRowsWithoutTotal = 6

    let snapshot: WidgetSnapshot
    let now: Date
    @Environment(\.locale) private var locale

    var body: some View {
        let tokens = snapshot.tokensToday
        let days = tokens == nil ? nil : snapshot.recentDays
        let rows = snapshot.rows(fitting: tokens == nil ? Self.maxRowsWithoutTotal : Self.maxRows)
        if tokens == nil, rows.count <= 2, rows.allSatisfy({ $0.window != nil }) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(rows) { row in
                    WidgetRingCell(row: row, now: now, size: rows.count == 1 ? 180 : 124, isDetailed: true)
                        .accountLink(row.provider)
                }
            }
            .frame(maxHeight: .infinity)
        } else {
            list(rows, tokens: tokens, days: days)
        }
    }

    private func list(_ rows: [WidgetSummaryRow], tokens: Int64?, days: [Double]?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let tokens {
                WidgetTotal(tokens: tokens, size: 36, unitBeside: true, staleSince: snapshot.staleReadingDate(at: now), now: now)
            }
            if let days {
                WidgetActivityChart(days: days, spacing: 4)
                    .frame(minHeight: 36, maxHeight: .infinity)
                    .padding(.top, 6)
                HStack {
                    if let first = Calendar.current.date(byAdding: .day, value: 1 - days.count, to: now) {
                        Text(verbatim: UzbekOrthography.dateText(
                            first.formatted(.dateTime.day().month(.abbreviated).locale(locale)), locale: locale))
                    }
                    Spacer(minLength: 4)
                    Text("Today")
                }
                .widgetCaption()
                .accessibilityHidden(true)
                .padding(.top, 3)
                .padding(.bottom, 8)
            }
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 {
                    Divider()
                        .padding(.leading, WidgetSummaryRowView.markSize + 10)
                        .padding(.vertical, 5)
                }
                WidgetSummaryRowView(row: row, now: now)
                    .accountLink(row.provider)
                    .frame(maxHeight: days == nil && (tokens != nil || rows.count > 2) ? .infinity : nil)
            }
        }
    }
}
