import SwiftUI

/// Everything used in a period: the token total, its estimated cost, and how
/// the tokens split between providers.
struct ActivityTotalView: View {
    let total: ActivityTotal
    let period: OverviewPeriod
    /// Smaller type and spacing, for the popover.
    var compact = false
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack(alignment: .bottom, spacing: 16) {
                figure(Text(period.title), Text("\(UsageFormatter.tokens(total.tokens, locale: locale)) tokens",
                                                comment: "e.g. 2.18B tokens"), alignment: .leading)
                    .help(UsageFormatter.count(total.tokens, locale: locale))
                Spacer(minLength: 0)
                if let cost = total.cost {
                    figure(Text("API price estimate"),
                           Text(verbatim: prefix + UsageFormatter.money(cost, locale: locale)), alignment: .trailing)
                }
            }
            if total.parts.count > 1 {
                ShareBar(parts: total.parts).frame(height: compact ? 6 : 8)
                    .accessibilityHidden(true)
                legend
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(compact ? 13 : 20)
    }

    private var prefix: String { total.isInferred || total.isCostComplete ? "≈ " : "≥ " }

    private func figure(_ title: Text, _ value: Text, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: compact ? 2 : 4) {
            title.font(.caption).foregroundStyle(.secondary)
            value.font(compact ? .title3.weight(.semibold) : .title.weight(.bold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }

    private var legend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: compact ? 14 : 24) { legendEntries }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .leading), count: 2),
                      alignment: .leading, spacing: 4) { legendEntries }
        }
    }

    private var legendEntries: some View {
        ForEach(total.parts) { part in
            HStack(spacing: 5) {
                Circle().fill(part.provider.chartColor).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(verbatim: part.provider.displayName).foregroundStyle(.secondary)
                Text(verbatim: UsageFormatter.tokens(part.tokens, locale: locale)).monospacedDigit()
            }
            .font(compact ? .caption : .callout)
            .lineLimit(1)
            .accessibilityElement(children: .combine)
        }
    }
}

/// One bar split by provider.
struct ShareBar: View {
    let parts: [ActivityTotal.Part]

    var body: some View {
        GeometryReader { geometry in
            let gap: CGFloat = 2
            let minimum: CGFloat = 3
            // A sliver keeps small shares visible; the rest is split by size.
            let room = max(0, geometry.size.width - CGFloat(parts.count - 1) * gap - CGFloat(parts.count) * minimum)
            let sum = max(1, parts.reduce(0) { $0 + Double($1.tokens) })
            HStack(spacing: gap) {
                ForEach(parts) { part in
                    Rectangle().fill(part.provider.chartColor)
                        .frame(width: minimum + room * CGFloat(Double(part.tokens) / sum))
                }
            }
        }
        .clipShape(Capsule())
    }
}

extension ProviderID {
    /// The color of this provider's activity in charts. Quota bars don't use
    /// it: their color says how much of a limit is left.
    var chartColor: Color {
        switch self {
        case .codex: .blue
        case .claudeCode: .orange
        case .antigravity: .teal
        case .gemini: .indigo
        case .opencode: .gray
        case .qwen: .purple
        case .cline: .pink
        case .grok: .brown
        case .kiro: .mint
        case .qoder: .green
        case .mistral: .yellow
        default: .accentColor
        }
    }
}
