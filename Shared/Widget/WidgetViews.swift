import SwiftUI
import WidgetKit

/// Shared pieces of the desktop widget. The widget renders a snapshot the
/// main app produced and nothing else — no providers, files, credentials,
/// or network access live on this side.
enum WidgetLayout {
    static let title = Font.system(size: 13, weight: .semibold)
    /// Drawn at 12 pt and allowed to shrink to 11, the smallest size a
    /// widget should use. Longer text is cut instead of getting smaller.
    static let caption = Font.system(size: 12)
    static let captionScale: CGFloat = 11 / 12

    static func number(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .rounded)
    }
}

extension View {
    func widgetCaption() -> some View {
        font(WidgetLayout.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(WidgetLayout.captionScale)
            .allowsTightening(true)
    }

    func widgetNumber(_ size: CGFloat) -> some View {
        font(WidgetLayout.number(size))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

extension UsageLevel {
    /// Like the Batteries widget: green until little is left.
    var widgetTint: Color {
        switch self {
        case .normal, .elevated: .green
        case .high, .critical: tint
        }
    }
}

// MARK: Limits

/// The percentage, led by a symbol when little is left. The desktop can
/// draw widgets without color, so the tint is never the only sign.
struct WidgetPercentage: View {
    let usage: UsagePercentage
    let size: CGFloat
    var showsSymbol = true
    @Environment(\.usageAmountStyle) private var style

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size > 24 ? 4 : 2) {
            if showsSymbol, let symbol = usage.level.symbolName {
                Image(systemName: symbol)
                    .font(.system(size: max(11, size * 0.38), weight: .semibold))
                    .foregroundStyle(usage.level.widgetTint)
                    .widgetAccentable()
            }
            Text(verbatim: style.percent(usage)).widgetNumber(size)
        }
    }
}

/// A thick bar for the one limit a small widget shows.
struct WidgetLimitBar: View {
    let usage: UsagePercentage
    var height: CGFloat = 8
    @Environment(\.usageAmountStyle) private var style
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(contrast == .increased ? Palette.trackHighContrast : Palette.track)
                if style.displayValue(usage) > 0 {
                    Capsule()
                        .fill(usage.level.widgetTint)
                        .frame(width: max(height, proxy.size.width * style.barFraction(usage)))
                        .widgetAccentable()
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

struct WidgetLogo: View {
    let provider: ProviderID
    let size: CGFloat

    var body: some View {
        ProviderLogo(provider: provider)
            .frame(width: size, height: size)
            // Some marks sit on a tile of their own; soften its corners.
            .clipShape(.rect(cornerRadius: size * 0.2, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A limit as a ring around the provider's logo.
struct WidgetRing: View {
    let provider: ProviderID
    let usage: UsagePercentage
    /// Outer diameter, the line included.
    let size: CGFloat
    var line: CGFloat = 6
    @Environment(\.usageAmountStyle) private var style
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            Circle()
                .stroke(contrast == .increased ? Palette.trackHighContrast : Palette.track, lineWidth: line)
            if style.displayValue(usage) > 0 {
                Circle()
                    .trim(from: 0, to: style.barFraction(usage))
                    .stroke(usage.level.widgetTint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .widgetAccentable()
            }
            WidgetLogo(provider: provider, size: size * 0.32)
        }
        .padding(line / 2)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Ring, percentage and window name, stacked. Several stand side by side.
struct WidgetRingCell: View {
    let row: WidgetSummaryRow
    let usage: UsagePercentage
    let now: Date
    let size: CGFloat
    /// For rings that have the widget to themselves: a larger number, the
    /// reset, and a mark on an old reading.
    let isDetailed: Bool

    init?(row: WidgetSummaryRow, now: Date, size: CGFloat, isDetailed: Bool = false) {
        guard let usage = row.window?.usage else { return nil }
        self.row = row
        self.usage = usage
        self.now = now
        self.size = size
        self.isDetailed = isDetailed
    }

    var body: some View {
        VStack(spacing: 0) {
            WidgetRing(provider: row.provider.provider, usage: usage, size: size, line: max(6, size * 0.09))
                .padding(.bottom, 4)
            WidgetPercentage(usage: usage, size: max(17, size * 0.26))
            if let window = row.window {
                HStack(spacing: 2) {
                    if isDetailed, row.isStale(at: now) { WidgetStaleMark() }
                    Text(window.kind.titleKey).widgetCaption()
                }
                if let scope = window.scope {
                    Text(verbatim: scope).widgetCaption()
                }
                if isDetailed, let resetsAt = window.resetsAt {
                    WidgetResetLine(resetsAt: resetsAt, now: now)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .widgetLimitAccessibility(row, now: now)
    }
}

/// One line of the large widget. A provider without a percentage shows its
/// activity and no ring.
struct WidgetSummaryRowView: View {
    static let markSize: CGFloat = 36

    let row: WidgetSummaryRow
    let now: Date
    @Environment(\.locale) private var locale

    var body: some View {
        if let window = row.window, let usage = window.usage {
            HStack(spacing: 10) {
                WidgetRing(provider: row.provider.provider, usage: usage, size: Self.markSize, line: 5)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(verbatim: row.provider.displayName)
                            .font(WidgetLayout.title)
                            .lineLimit(1)
                        window.scopedTitle.widgetCaption().layoutPriority(1)
                        if row.isStale(at: now) { WidgetStaleMark() }
                    }
                    if let resetsAt = window.resetsAt {
                        WidgetResetLine(resetsAt: resetsAt, now: now)
                    }
                }
                Spacer(minLength: 4)
                WidgetPercentage(usage: usage, size: 20)
                    .fixedSize()
            }
            .widgetLimitAccessibility(row, now: now)
        } else {
            HStack(spacing: 10) {
                WidgetLogo(provider: row.provider.provider, size: 18)
                    .frame(width: Self.markSize, height: Self.markSize)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: row.provider.displayName)
                        .font(WidgetLayout.title)
                        .lineLimit(1)
                    if row.provider.tokensToday != nil {
                        Text("tokens today").widgetCaption()
                    } else {
                        WidgetProviderStatus(provider: row.provider)
                    }
                }
                Spacer(minLength: 4)
                if let tokens = row.provider.tokensToday {
                    Text(verbatim: UsageFormatter.tokens(tokens, locale: locale))
                        .widgetNumber(20)
                        .fixedSize()
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

private struct WidgetLimitAccessibility: ViewModifier {
    let row: WidgetSummaryRow
    let now: Date
    @Environment(\.usageAmountStyle) private var style

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: [row.provider.displayName, row.window?.accessibilityTitle]
                .compactMap(\.self).joined(separator: ", ")))
            .accessibilityValue(value)
    }

    private var value: String {
        guard let window = row.window, let usage = window.usage else { return String(localized: "Unavailable") }
        var parts = [style.accessibilityDescription(usage)]
        if let level = usage.level.accessibilityDescription { parts.append(level) }
        if let resetsAt = window.resetsAt {
            parts.append(ResetTimeFormatter().accessibleResetDescription(for: resetsAt, now: now))
        }
        return parts.joined(separator: ", ")
    }
}

extension View {
    func widgetLimitAccessibility(_ row: WidgetSummaryRow, now: Date) -> some View {
        modifier(WidgetLimitAccessibility(row: row, now: now))
    }
}

/// "58% left" or "42% used", with a warning glyph when little is left.
struct WidgetRemainingLabel: View {
    let usage: UsagePercentage?
    var font: Font = .callout
    /// Off where space is tight; the bar's color still shows the level.
    var showsLevelSymbol = true
    /// The word in its shortest form, for a fixed-width column.
    var compact = false

    @Environment(\.usageAmountStyle) private var style

    var body: some View {
        HStack(spacing: 3) {
            if showsLevelSymbol, let usage, usage.level >= .high {
                Image(systemName: usage.level.symbolName ?? "exclamationmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(usage.level.tint)
                    .accessibilityHidden(true)
            }
            if let usage {
                Text(verbatim: style.percent(usage))
                    .font(font.weight(.semibold))
                    .monospacedDigit()
                (compact ? style.compactUnit : style.unit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(verbatim: UsageFormatter.placeholder)
                    .font(font.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Activity

/// Today's tokens of every provider in the widget, as one large number.
struct WidgetTotal: View {
    let tokens: Int64
    var size: CGFloat = 30
    /// The unit beside the number, or below it where the column is narrow.
    var unitBeside = false
    /// Off under a provider's name, where the unit says "tokens today".
    var showsTitle = true
    var staleSince: Date? = nil
    let now: Date
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                if showsTitle {
                    Text("Today").font(WidgetLayout.title).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let staleSince {
                    if unitBeside {
                        WidgetUpdatedLine(updatedAt: staleSince, now: now)
                    } else {
                        WidgetStaleMark()
                    }
                }
            }
            if unitBeside {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    amount
                    Text("tokens").font(WidgetLayout.title.weight(.regular)).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                amount
                (showsTitle ? Text("tokens") : Text("tokens today")).widgetCaption()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var amount: some View {
        Text(verbatim: UsageFormatter.tokens(tokens, locale: locale)).widgetNumber(size)
    }
}

/// The last two weeks as bars, today in the accent color. Shape only: it
/// takes whatever height the widget has left.
struct WidgetActivityChart: View {
    let days: [Double]
    var spacing: CGFloat = 3

    var body: some View {
        GeometryReader { proxy in
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(Array(days.enumerated()), id: \.offset) { index, value in
                    let isToday = index == days.count - 1
                    UnevenRoundedRectangle(cornerRadii: .init(topLeading: 3, bottomLeading: 1.5, bottomTrailing: 1.5, topTrailing: 3),
                                           style: .continuous)
                        .fill(isToday ? Color.accentColor : Color.primary.opacity(value > 0 ? 0.2 : 0.1))
                        .widgetAccentable(isToday)
                        .frame(maxWidth: .infinity)
                        // An idle day stays a thin mark, so the gap reads as a day.
                        .frame(height: max(3, proxy.size.height * value))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Activity, last 14 days"))
    }
}

/// What a provider without a percentage can still say, on one line.
struct WidgetProviderStatus: View {
    let provider: WidgetProviderSnapshot

    var body: some View {
        Group {
            if provider.activityText() != nil {
                WidgetActivityLabel(provider: provider)
            } else if !provider.windows.isEmpty {
                Text("Waiting for update")
            } else {
                Text("Usage limits unavailable")
            }
        }
        .widgetCaption()
    }
}

struct WidgetActivityLabel: View {
    let provider: WidgetProviderSnapshot
    @Environment(\.locale) private var locale

    var body: some View {
        if let tokens = provider.tokensToday {
            let amount = UsageFormatter.tokens(tokens, locale: locale)
            Text("\(amount) tokens today")
        } else if let credits = provider.creditsToday {
            let amount = UsageFormatter.credits(credits, locale: locale)
            Text("\(amount) credits today")
        } else if let total = provider.totals?.first {
            let amount = UsageFormatter.credits(total.value, locale: locale)
            switch total.kind {
            case .creditsUsed: Text("\(amount) credits used")
            case .creditsRemaining: Text("\(amount) credits remaining")
            case .charactersUsed: Text("\(amount) characters used")
            case .charactersRemaining: Text("\(amount) characters remaining")
            }
        }
    }
}

// MARK: Times

/// Marks a reading that is too old to pass as current.
struct WidgetStaleMark: View {
    var body: some View {
        Image(systemName: "clock")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

/// Keep these labels as localizable Text, so a widget language change
/// doesn't depend on restarting the extension's cached Bundle language.
struct WidgetUpdatedLabel: View {
    let updatedAt: Date
    let now: Date
    var compact = false

    var text: Text {
        // WidgetKit advances this text even when it delays a new timeline.
        // A string calculated from entry.date would stay "10m ago" indefinitely.
        let elapsed = Text(.currentDate, format: Self.ageFormat(since: updatedAt))
        return compact ? elapsed : Text("Updated \(elapsed)")
    }

    static func ageFormat(since date: Date) -> SystemFormatStyle.DateReference {
        .reference(to: date, allowedFields: [.day, .hour, .minute], maxFieldCount: 1)
    }

    var body: some View { text }
}

/// WidgetKit renders the timer itself between timeline entries. Unlike a
/// formatted string it keeps counting even when the extension is asleep.
struct WidgetCountdown: View {
    let resetsAt: Date?
    let now: Date
    @Environment(\.locale) private var locale

    var body: some View {
        if let resetsAt, resetsAt > now {
            if resetsAt.timeIntervalSince(now) < ResetTimeFormatter.countdownThreshold {
                Text(timerInterval: now...resetsAt, countsDown: true, showsHours: true)
            } else {
                Text(verbatim: ResetTimeFormatter(locale: locale).weekdayTime(resetsAt))
            }
        } else {
            Text(verbatim: UsageFormatter.placeholder)
        }
    }
}

struct WidgetResetLabel: View {
    let resetsAt: Date
    let now: Date
    @Environment(\.locale) private var locale

    var body: some View {
        if resetsAt <= now {
            Text("Waiting for update", comment: "Widget: a limit reset, but its new usage has not been read yet")
        } else if resetsAt.timeIntervalSince(now) < ResetTimeFormatter.countdownThreshold {
            Text("Resets in \(timerInterval: now...resetsAt, countsDown: true, showsHours: true)")
        } else {
            Text("Resets \(ResetTimeFormatter(locale: locale).weekdayTime(resetsAt))")
        }
    }
}

/// The reset on one line. Languages that need more room than the widget has
/// get a symbol in place of the words.
struct WidgetResetLine: View {
    let resetsAt: Date
    let now: Date

    var body: some View {
        ViewThatFits(in: .horizontal) {
            WidgetResetLabel(resetsAt: resetsAt, now: now)
            HStack(spacing: 3) {
                Image(systemName: "arrow.clockwise")
                WidgetCountdown(resetsAt: resetsAt, now: now)
            }
        }
        .widgetCaption()
    }
}

/// The age of an old reading, in words where they fit.
struct WidgetUpdatedLine: View {
    let updatedAt: Date
    let now: Date

    var body: some View {
        ViewThatFits(in: .horizontal) {
            WidgetUpdatedLabel(updatedAt: updatedAt, now: now)
            HStack(spacing: 3) {
                WidgetStaleMark()
                WidgetUpdatedLabel(updatedAt: updatedAt, now: now, compact: true)
            }
        }
        .widgetCaption()
    }
}

// MARK: Shared with the planning widgets

/// Provider name with its logo, sized for a widget.
struct WidgetProviderName: View {
    let provider: WidgetProviderSnapshot
    let now: Date

    var body: some View {
        HStack(spacing: 5) {
            WidgetLogo(provider: provider.provider, size: 13)
            Text(verbatim: provider.displayName)
                .font(WidgetLayout.title)
                .lineLimit(1)
            if provider.isStale(at: now), let updatedAt = provider.updatedAt {
                WidgetStaleMark()
                    .accessibilityHidden(false)
                    .accessibilityLabel(WidgetUpdatedLabel(updatedAt: updatedAt, now: now).text)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Empty states. They never show numbers, only what to do next.
struct WidgetMessageView: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(WidgetLayout.title)
            Text(message)
                .font(WidgetLayout.caption)
                .foregroundStyle(.secondary)
                .minimumScaleFactor(WidgetLayout.captionScale)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
