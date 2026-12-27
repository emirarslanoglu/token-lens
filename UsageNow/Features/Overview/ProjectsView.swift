import SwiftUI

/// Tokens per project over the selected period, split by provider.
struct ProjectsView: View {
    let breakdown: ProjectBreakdown
    @State private var showsAll = false
    @Environment(\.locale) private var locale

    private static let limit = 8

    private var shown: ArraySlice<ProjectBreakdown.Project> {
        breakdown.projects.prefix(showsAll || breakdown.projects.count <= Self.limit + 1 ? .max : Self.limit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Projects").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                ForEach(shown) { row($0) }
            }
            if shown.count < breakdown.projects.count || showsAll {
                Button { showsAll.toggle() } label: {
                    Text(showsAll ? "Show less" : "Show all")
                }
                .buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private func row(_ project: ProjectBreakdown.Project) -> some View {
        GridRow {
            name(of: project)
                .lineLimit(1).truncationMode(.middle)
                .frame(minWidth: 120, maxWidth: 240, alignment: .leading)
            GeometryReader { geometry in
                ShareBar(parts: project.parts)
                    .frame(width: max(CGFloat(project.parts.count) * 5, geometry.size.width * share(of: project)))
            }
            .frame(minWidth: 60).frame(height: 8)
            .accessibilityHidden(true)
            Text(verbatim: UsageFormatter.tokens(project.tokens, locale: locale))
                .monospacedDigit().gridColumnAlignment(.trailing)
                .help(split(of: project))
            Text(verbatim: cost(of: project))
                .monospacedDigit().foregroundStyle(.secondary).gridColumnAlignment(.trailing)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func name(of project: ProjectBreakdown.Project) -> some View {
        if let name = project.name {
            Text(verbatim: name)
                .help(Text(verbatim: project.folders.map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n")))
        } else {
            Text("Outside projects").foregroundStyle(.secondary)
                .help(Text("Work in general or temporary folders such as Desktop, and activity whose folder isn’t recorded."))
        }
    }

    /// Compared with the largest row, so the bars can be read against each other.
    private func share(of project: ProjectBreakdown.Project) -> CGFloat {
        CGFloat(Double(project.tokens) / Double(max(1, breakdown.projects.map(\.tokens).max() ?? 1)))
    }

    private func split(of project: ProjectBreakdown.Project) -> Text {
        Text(verbatim: project.parts.map { "\($0.provider.displayName): \(UsageFormatter.tokens($0.tokens, locale: locale))" }
            .joined(separator: "\n"))
    }

    private func cost(of project: ProjectBreakdown.Project) -> String {
        guard let cost = project.cost else { return "—" }
        return (project.isCostComplete ? "≈ " : "≥ ") + UsageFormatter.money(cost, locale: locale)
    }
}
