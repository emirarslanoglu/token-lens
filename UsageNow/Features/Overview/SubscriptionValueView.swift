import SwiftUI

/// Each account's usage at API prices next to its monthly price, which is
/// entered right here.
struct SubscriptionValueView: View {
    let value: SubscriptionValue
    @Binding var prices: [String: Decimal]
    @State private var editing: SourceKey?
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Subscription value").font(.headline)
                Text("Last 30 days").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(value.rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: row.name).lineLimit(1)
                        Text(verbatim: estimate(row.value, row.isComplete)).font(.caption).foregroundStyle(.secondary)
                            .help(Text("API price estimate"))
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 2) {
                        if let multiple = row.multiple { times(multiple, row.isComplete) }
                        Button { editing = row.id } label: {
                            if let price = row.price {
                                Text("\(UsageFormatter.money(price, locale: locale)) a month")
                            } else {
                                Text("Add price…")
                            }
                        }
                        .buttonStyle(.link).font(row.price == nil ? .callout : .caption)
                        .popover(isPresented: Binding(get: { editing == row.id }, set: { if !$0 { editing = nil } }), arrowEdge: .bottom) {
                            SubscriptionPriceEditor(price: row.price) { price in
                                prices[row.id.description] = price
                                editing = nil
                            }
                        }
                    }
                }
                .font(.callout).monospacedDigit()
            }
            if let total = value.total {
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Total")
                        Text(verbatim: estimate(total.value, total.isComplete)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 2) {
                        times(total.multiple, total.isComplete)
                        Text("\(UsageFormatter.money(total.price, locale: locale)) a month").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .font(.callout).monospacedDigit()
            }
            if !value.rows.contains(where: { $0.price != nil }) {
                Text("Enter what you pay to see how much your usage would have cost at API prices.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }

    private func estimate(_ value: Decimal, _ isComplete: Bool) -> String {
        (isComplete ? "≈ " : "≥ ") + UsageFormatter.money(value, locale: locale)
    }

    private func times(_ multiple: Double, _ isComplete: Bool) -> some View {
        let number = multiple.formatted(.number.precision(.fractionLength(multiple < 10 ? 1 : 0)).locale(locale))
        return Text("\((isComplete ? "" : "≥ ") + number)× your price", comment: "How many times the monthly price the usage would have cost")
            .fontWeight(.semibold)
    }
}

private struct SubscriptionPriceEditor: View {
    @State var price: Decimal?
    let save: (Decimal?) -> Void
    private let wasSet: Bool
    @FocusState private var isFocused: Bool

    init(price: Decimal?, save: @escaping (Decimal?) -> Void) {
        _price = State(initialValue: price)
        self.save = save
        wasSet = price != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Monthly price in US dollars").font(.callout)
            TextField("Amount", value: $price, format: .number)
                .textFieldStyle(.roundedBorder).focused($isFocused)
                .onSubmit { commit() }
                .accessibilityLabel(Text("Monthly price in US dollars"))
            HStack {
                if wasSet { Button("Remove", role: .destructive) { save(nil) } }
                Spacer()
                Button("Save") { commit() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(14).frame(width: 230)
        .onAppear { isFocused = true }
    }

    private func commit() {
        save(SubscriptionValue.valid(price))
    }
}
