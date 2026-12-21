import SwiftUI

struct CodexCostDetails: View {
    let history: ActivityHistory
    let coverage: CodexCoverage
    @Environment(\.locale) private var locale

    private func label(_ tr: String, _ en: String) -> String {
        locale.language.languageCode?.identifier == "tr" ? tr : en
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let since = history.indexedSince ?? history.days.first?.start {
                Text(verbatim: label("Oturumlar · ", "Threads · ") +
                     since.formatted(date: .abbreviated, time: .omitted) + " – " +
                     Date.now.formatted(date: .abbreviated, time: .omitted))
                    .font(.subheadline.weight(.semibold))
            }
            if let amount = coverage.detailed {
                row(label("İstek kayıtlarından", "From request logs"), UsageFormatter.money(amount))
            }
            if coverage.inferredTokens > 0 {
                row(label("Eski oturum tahmini", "Estimated from thread totals"), "≈ " + UsageFormatter.money(coverage.inferred))
                Text(verbatim: UsageFormatter.tokens(coverage.inferredTokens) +
                     label(" token için giriş, önbellek ve çıkış oranları ayrıntılı isteklerden tahmin edildi.",
                           " tokens priced using the input, cache and output mix of detailed requests."))
                    .foregroundStyle(.secondary)
            }
            if coverage.unpriced > 0 {
                row(label("Fiyata dahil olmayan", "Excluded from cost"), UsageFormatter.tokens(coverage.unpriced) + " tokens")
            }
            if coverage.skipped > 0 {
                Text(verbatim: label("Okunamayan dosya sayısı ", "Unreadable files ") + String(coverage.skipped))
            }
            if !coverage.started.isEmpty {
                DisclosureGroup {
                    ForEach(coverage.started.keys.sorted(), id: \.self) { date in
                        row(date.formatted(.dateTime.month(.wide).year()),
                            UsageFormatter.tokens(coverage.started[date] ?? 0))
                    }
                    Text(verbatim: label("Oturumun tüm tokenları açıldığı aya yazılır. Aylık tüketim farklı olabilir.",
                                         "Each thread's lifetime total is grouped by its start month. Actual monthly usage can differ."))
                        .foregroundStyle(.secondary)
                } label: {
                    Text(verbatim: label("Oturumların başlangıç ayına göre tokenlar", "Tokens by thread start month"))
                }
            }
            if let first = history.days.first {
                Text(verbatim: label("Günlük grafik ve istek sayısının başlangıcı · ", "Daily chart and requests start on ") +
                    first.start.formatted(date: .abbreviated, time: .omitted))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(12)
        .background(Color.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(verbatim: title)
            Spacer()
            Text(verbatim: value).monospacedDigit().fontWeight(.medium)
        }
    }
}
