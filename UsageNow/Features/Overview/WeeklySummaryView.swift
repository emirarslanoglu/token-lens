import SwiftUI

struct WeeklySummaryView: View {
    let summary: WeeklySummary
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Weekly summary").font(.headline)
                Text(verbatim: (summary.start..<summary.lastDay()).formatted(
                    Date.IntervalFormatStyle(date: .abbreviated, time: .omitted, locale: locale)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("\(UsageFormatter.tokens(summary.tokens, locale: locale)) tokens", comment: "e.g. 2.18B tokens")
                    .font(.title3.weight(.semibold)).monospacedDigit()
                if let change = summary.change {
                    Text("\(WeeklySummary.percent(change, locale: locale)) compared with the week before")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                if let cost = summary.cost {
                    row("API price estimate", Text(verbatim: (summary.isCostComplete ? "≈ " : "≥ ") + UsageFormatter.money(cost, locale: locale)))
                }
                if let day = summary.busiestDay {
                    row("Busiest day", Text(day, format: .dateTime.weekday(.wide)))
                }
                if let project = summary.topProject { row("Top project", Text(verbatim: project)) }
                if let model = summary.topModel { row("Top model", Text(verbatim: model)) }
            }
            .font(.callout)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }

    private func row(_ title: LocalizedStringKey, _ value: Text) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).fixedSize()
            value.monospacedDigit().lineLimit(1).truncationMode(.middle).help(value)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
