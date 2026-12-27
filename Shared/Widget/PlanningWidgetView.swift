import SwiftUI
import WidgetKit

enum PlanningWidgetKind: String, CaseIterable, Sendable {
    case allowance = "UsageNowDailyAllowance"
    case resets = "UsageNowUpcomingResets"

    var title: Text {
        switch self {
        case .allowance: Text("Daily allowance")
        case .resets: Text("Upcoming resets")
        }
    }
}

struct PlanningWidgetRow: Identifiable {
    let provider: WidgetProviderSnapshot
    let window: UsageWindow
    let reset: Date
    let allowance: DailyAllowance?
    var id: String { "\(provider.id)|\(window.id)" }
}

extension WidgetSnapshot {
    /// Work only with the widget's existing selection and sanitized readings.
    /// A known reset can outlive a percentage. Never extend an allowance
    /// past the original observation's freshness deadline.
    func planningRows(for kind: PlanningWidgetKind, at date: Date) -> [PlanningWidgetRow] {
        var seen: Set<String> = []
        var rows: [PlanningWidgetRow] = []
        for provider in providers where provider.quotaUnavailableReason == nil {
            for window in provider.windows {
                let observed = window.observedAt ?? provider.updatedAt ?? generatedAt
                guard observed <= date, let reset = window.resetsAt, reset > date else { continue }
                let allowance = DailyAllowance(window: window, observedAt: observed, now: date)
                guard kind == .resets || allowance != nil else { continue }
                let row = PlanningWidgetRow(provider: provider, window: window, reset: reset, allowance: allowance)
                if seen.insert(row.id).inserted { rows.append(row) }
            }
        }
        if kind == .resets { rows.sort { $0.reset < $1.reset } }
        return rows
    }
}

struct PlanningWidgetView: View {
    let kind: PlanningWidgetKind
    let snapshot: WidgetSnapshot
    let now: Date
    let family: WidgetFamily
    @Environment(\.locale) private var locale
    @Environment(\.usageAmountStyle) private var style

    private var capacity: Int {
        switch family {
        case .systemLarge: 5
        case .systemMedium: 2
        default: 1
        }
    }

    var body: some View {
        let rows = snapshot.planningRows(for: kind, at: now)
        if let first = rows.first {
            VStack(alignment: .leading, spacing: 0) {
                kind.title
                    .font(WidgetLayout.title).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                if family == .systemSmall {
                    Spacer(minLength: 0)
                    account(first)
                    value(first, size: 30)
                    detail(first)
                } else {
                    ForEach(Array(rows.prefix(capacity).enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Divider() }
                        Link(destination: WidgetRoute.destination(for: row.provider)) {
                            HStack(spacing: 8) {
                                account(row)
                                Spacer(minLength: 0)
                                VStack(alignment: .trailing, spacing: 1) {
                                    value(row, size: 17)
                                    detail(row)
                                }
                                .frame(maxWidth: 140, alignment: .trailing)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(maxHeight: .infinity)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if kind == .allowance {
            WidgetMessageView(title: "Daily allowance", message: "Requires a fresh multi-day limit with a reset time.")
        } else {
            WidgetMessageView(title: "Upcoming resets", message: "No upcoming resets reported.")
        }
    }

    private func account(_ row: PlanningWidgetRow) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            WidgetProviderName(provider: row.provider, now: now)
            row.window.scopedTitle.widgetCaption()
        }
    }

    private func value(_ row: PlanningWidgetRow, size: CGFloat) -> some View {
        Group {
            if kind == .allowance, let allowance = row.allowance {
                Text(verbatim: allowance.formatted(locale: locale))
            } else {
                WidgetCountdown(resetsAt: row.reset, now: now)
            }
        }
        .widgetNumber(size)
    }

    @ViewBuilder private func detail(_ row: PlanningWidgetRow) -> some View {
        if kind == .allowance {
            WidgetResetLine(resetsAt: row.reset, now: now)
        } else if let usage = row.window.usage,
                  now.timeIntervalSince(row.window.observedAt ?? row.provider.updatedAt ?? snapshot.generatedAt) <= WidgetSnapshot.staleThreshold {
            HStack(spacing: 3) {
                if let symbol = usage.level.symbolName {
                    Image(systemName: symbol).foregroundStyle(usage.level.widgetTint).accessibilityHidden(true)
                }
                Text(verbatim: style.percent(usage)).monospacedDigit()
                style.compactUnit
            }
            .widgetCaption()
        } else {
            Text("Waiting for update").widgetCaption()
        }
    }
}
