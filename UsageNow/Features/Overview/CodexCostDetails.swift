import SwiftUI

struct CodexCostDetails: View {
    let history: ActivityHistory
    let coverage: CodexCoverage
    @Environment(\.locale) private var locale

    private var dayStyle: Date.FormatStyle {
        Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let since = history.indexedSince ?? history.days.first?.start {
                Text("Threads · \(since.formatted(dayStyle)) – \(Date.now.formatted(dayStyle))")
                    .font(.subheadline.weight(.semibold))
            }
            if let amount = coverage.detailed {
                row(Text("From request logs"), UsageFormatter.money(amount, locale: locale))
            }
            if coverage.inferredTokens > 0 {
                row(Text("Estimated from thread totals"), "≈ " + UsageFormatter.money(coverage.inferred, locale: locale))
                Text("\(UsageFormatter.tokens(coverage.inferredTokens, locale: locale)) tokens priced using the input, cache and output mix of detailed requests.")
                    .foregroundStyle(.secondary)
            }
            if coverage.unpriced > 0 {
                row(Text("Excluded from cost"), Text("\(UsageFormatter.tokens(coverage.unpriced, locale: locale)) tokens"))
            }
            if coverage.isIndexUnreadable {
                Text("The Codex thread index couldn’t be read. The total may be incomplete.")
                    .foregroundStyle(.orange)
            }
            if coverage.skipped > 0 {
                Text("Unreadable files: \(UsageFormatter.count(Int64(coverage.skipped), locale: locale))")
            }
            if !coverage.started.isEmpty {
                DisclosureGroup {
                    ForEach(coverage.started.keys.sorted(), id: \.self) { date in
                        row(Text(verbatim: date.formatted(.dateTime.month(.wide).year().locale(locale))),
                            UsageFormatter.tokens(coverage.started[date] ?? 0, locale: locale))
                    }
                    Text("Each thread’s lifetime total is grouped by its start month. Actual monthly usage can differ.")
                        .foregroundStyle(.secondary)
                } label: {
                    Text("Tokens by thread start month")
                }
            }
            if let first = history.days.first {
                Text("Daily chart and requests start on \(first.start.formatted(dayStyle))")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(12)
        .background(Color.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func row(_ title: Text, _ value: String) -> some View {
        row(title, Text(verbatim: value))
    }

    private func row(_ title: Text, _ value: Text) -> some View {
        HStack {
            title
            Spacer()
            value.monospacedDigit().fontWeight(.medium)
        }
    }
}
