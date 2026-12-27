import SwiftUI

/// The Claude Code sessions that used the most tokens, and what for.
struct TokenSourcesView: View {
    let sources: TokenSources
    @Binding var isShown: Bool
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                ForEach(sources.sessions) { row($0) }
            }
            if sources.origins.tokens > 0 {
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 36) { origins(minWidth: 300) }
                    VStack(alignment: .leading, spacing: 14) { origins(minWidth: 0) }
                }
                Text("As recorded by Claude Code. Subagents, MCP results, skills and cache reads overlap, so these shares don’t add up.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if sources.origins.tokens < sources.tokens {
                    Text("Shares leave out older deleted sessions, which don’t say what their tokens were for.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Where tokens went").font(.headline)
                Text("Claude Code · largest of \(UsageFormatter.count(Int64(sources.sessionCount), locale: locale)) sessions",
                     comment: "The argument is a number of sessions")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { isShown = false } label: {
                Label("Hide this card", systemImage: "xmark").labelStyle(.iconOnly)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help(Text("Hide this card. Settings › General brings it back."))
        }
    }

    private func row(_ session: TokenSources.Session) -> some View {
        GridRow {
            name(of: session)
                .lineLimit(1).truncationMode(.middle)
                .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
            Text(verbatim: time(of: session)).foregroundStyle(.secondary).lineLimit(1)
            Text(verbatim: UsageFormatter.tokens(session.tokens, locale: locale))
                .monospacedDigit().gridColumnAlignment(.trailing)
            Text(verbatim: cost(of: session))
                .monospacedDigit().foregroundStyle(.secondary).gridColumnAlignment(.trailing)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func name(of session: TokenSources.Session) -> some View {
        if let project = session.project {
            Text(verbatim: project)
        } else if session.isFolderKnown {
            Text("Outside projects").foregroundStyle(.secondary)
        } else {
            Text("Project unknown").foregroundStyle(.secondary)
                .help(Text("This session is no longer on this Mac, so its project isn’t known."))
        }
    }

    /// When it started, and the day it ended if that is another one.
    private func time(of session: TokenSources.Session) -> String {
        var style = Date.FormatStyle(locale: locale).day().month(.abbreviated).hour().minute()
        if !calendar.isDate(session.start, equalTo: .now, toGranularity: .year) { style = style.year() }
        let start = session.start.formatted(style)
        guard !calendar.isDate(session.start, inSameDayAs: session.end) else { return start }
        return start + " – " + session.end.formatted(Date.FormatStyle(locale: locale).day().month(.abbreviated))
    }

    private func cost(of session: TokenSources.Session) -> String {
        guard let cost = session.cost else { return "—" }
        return (session.isCostComplete ? "≈ " : "≥ ") + UsageFormatter.money(cost, locale: locale)
    }

    @ViewBuilder private func origins(minWidth: CGFloat) -> some View {
        let origins = sources.origins
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
            share("Subagents", origins.subagents)
                .help(Text("Responses written by subagents."))
            share("MCP results", origins.mcp)
                .help(Text("Responses that worked on the result of an MCP tool."))
            share("Skills", origins.skills)
                .help(Text("Responses written while a skill was active."))
            share("Cache reads", origins.cacheReads)
                .help(Text("Tokens read again from the prompt cache, at a lower price."))
        }
        .frame(minWidth: minWidth, maxWidth: .infinity)
        let efforts = ActivityOrigin.Effort.allCases.reversed().filter { origins.efforts[$0, default: 0] > 0 }
        if !efforts.isEmpty {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                ForEach(efforts, id: \.self) { effort in
                    share("Effort: \(effort.name)", origins.efforts[effort, default: 0])
                }
            }
            .frame(minWidth: minWidth, maxWidth: .infinity)
        }
    }

    private func share(_ title: LocalizedStringKey, _ tokens: Int64) -> some View {
        let share = sources.origins.share(tokens)
        return GridRow {
            Text(title).fixedSize()
            GeometryReader { geometry in
                Capsule().fill(.quaternary)
                Capsule().fill(ProviderID.claudeCode.chartColor)
                    .frame(width: min(1, share) * geometry.size.width)
            }
            .frame(minWidth: 60).frame(height: 6)
            .accessibilityHidden(true)
            Text(verbatim: share.formatted(.percent.precision(.fractionLength(share < 0.1 ? 1 : 0)).locale(locale)))
                .monospacedDigit().foregroundStyle(.secondary).gridColumnAlignment(.trailing)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

private extension ActivityOrigin.Effort {
    /// As Claude Code writes it.
    var name: String {
        switch self {
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        case .xhigh: "xhigh"
        case .max: "max"
        case .other: "?"
        }
    }
}
