import Foundation

/// What was used in one folder, as the tool recorded the folder.
struct FolderActivity: Sendable, Equatable {
    /// The folder the session ran in; `nil` when the tool records none.
    var folder: String?
    var tokens: Int64 = 0
    var estimatedCost: Decimal?
    /// False when some of the tokens couldn't be priced.
    var isCostComplete = true

    mutating func add(tokens: Int64, cost: Decimal?) {
        self.tokens += tokens
        if let cost { estimatedCost = (estimatedCost ?? 0) + cost }
        if cost == nil, tokens > 0 { isCostComplete = false }
    }

    mutating func add(_ other: FolderActivity) {
        tokens += other.tokens
        if let cost = other.estimatedCost { estimatedCost = (estimatedCost ?? 0) + cost }
        isCostComplete = isCostComplete && other.isCostComplete
    }
}

/// Which project a folder belongs to. Works on the path alone: looking at the
/// folder itself would make macOS ask for access to Desktop and Documents.
enum ProjectFolder {
    /// The project's folder, or `nil` for a folder that isn't a project: a
    /// temporary one, or a general one such as Desktop.
    static func root(of folder: String, home: String = NSHomeDirectory()) -> String? {
        var parts = components(folder)
        // Working copies of a project that Claude Code and others keep inside it.
        if let index = parts.indices.dropLast().first(where: {
            parts[$0] == ".worktrees" || (parts[$0] == ".claude" && parts[$0 + 1] == "worktrees")
        }) { parts = Array(parts[..<index]) }
        let homeParts = components(home)
        guard !parts.isEmpty, !homeParts.starts(with: parts) else { return nil }
        if ["tmp", "private/tmp", "var/folders", "private/var"].contains(where: { parts.starts(with: components($0)) }) { return nil }
        // Codex gives a chat without a project a folder named after the day.
        if parts.dropLast().contains(where: isDay) { return nil }
        if parts.starts(with: homeParts) {
            let inHome = Array(parts.dropFirst(homeParts.count))
            if inHome.count == 1, ["Desktop", "Documents", "Downloads", "Developer"].contains(inHome[0]) { return nil }
            // Where the Claude app keeps chats without a project.
            if inHome.starts(with: ["Library", "Application Support"]) { return nil }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// The name shown for a project's folder.
    static func name(of root: String) -> String {
        (components(root).last ?? root)
            .replacingOccurrences(of: ":", with: "/") // As Finder shows it.
            .trimmingCharacters(in: .whitespaces)
            .precomposedStringWithCanonicalMapping
    }

    /// Equal for names that differ only in case or punctuation, as after a
    /// rename from "My:App" to "my-app".
    static func key(for name: String) -> String {
        String(name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// The outermost of `roots` that holds `root`, so work started in a
    /// project's subfolder counts for the project. A folder right in the home
    /// folder often holds many projects, so it doesn't take those in.
    static func outermost(_ root: String, among roots: Set<String>, home: String = NSHomeDirectory()) -> String {
        let parts = components(root), homeParts = components(home)
        let shortest = (parts.starts(with: homeParts) ? homeParts.count : 1) + 2
        guard parts.count > shortest else { return root }
        for count in shortest..<parts.count {
            let parent = "/" + parts[..<count].joined(separator: "/")
            if roots.contains(parent) { return parent }
        }
        return root
    }

    private static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    private static func isDay(_ name: String) -> Bool {
        name.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil
    }
}

/// How a period's tokens split between projects.
///
/// Folders of the same name are one project, so a project that moved, was
/// slightly renamed, or is open in several copies stays one row. The row names
/// its folders.
struct ProjectBreakdown: Equatable {
    struct Project: Equatable, Identifiable {
        /// `nil` for everything that belongs to no project.
        var name: String?
        var folders: [String] = []
        var tokens: Int64 = 0
        var cost: Decimal?
        var isCostComplete = true
        /// One per provider, largest first.
        var parts: [ActivityTotal.Part] = []

        var id: String { name.map { "project:" + $0 } ?? "none" }

        fileprivate mutating func add(_ activity: FolderActivity, provider: ProviderID) {
            tokens += activity.tokens
            if let value = activity.estimatedCost { cost = (cost ?? 0) + value }
            isCostComplete = isCostComplete && activity.isCostComplete
            if let index = parts.firstIndex(where: { $0.provider == provider }) {
                parts[index].tokens += activity.tokens
            } else {
                parts.append(.init(provider: provider, tokens: activity.tokens))
            }
        }
    }

    /// Largest first, with what belongs to no project last.
    private(set) var projects: [Project] = []
    /// The project of each folder, as the tools recorded the folder.
    private(set) var names: [String: String] = [:]

    var hasProjects: Bool { projects.contains { $0.name != nil } }

    init(states: [ProviderState], period: OverviewPeriod, now: Date, calendar: Calendar = .autoupdatingCurrent,
         home: String = NSHomeDirectory()) {
        var sources: [Source] = []
        for state in states where !state.isMasked {
            guard let snapshot = state.snapshot, snapshot.status == .available else { continue }
            let reading = OverviewReading(snapshot: snapshot, period: period, now: now, calendar: calendar)
            guard let tokens = reading.tokens, tokens > 0 else { continue }
            var folders: [String?: FolderActivity] = [:]
            let recorded = period == .allTime ? snapshot.activity.history?.coverage?.folders : nil
            for item in recorded ?? reading.days.flatMap(\.folders) {
                folders[item.folder, default: FolderActivity(folder: item.folder)].add(item)
            }
            // Whatever has no folder still belongs in the list, so that it
            // adds up to the total.
            let missing = tokens - folders.values.reduce(0) { $0 + $1.tokens }
            if missing > 0 { folders[nil, default: FolderActivity()].add(tokens: missing, cost: nil) }
            sources.append(Source(provider: state.provider, folders: Array(folders.values)))
        }
        self.init(sources: sources, home: home)
    }

    /// What one account used in each folder.
    struct Source {
        var provider: ProviderID
        var folders: [FolderActivity]
    }

    init(sources: [Source], home: String = NSHomeDirectory()) {
        let activity = sources.flatMap { source in
            source.folders.filter { $0.tokens > 0 }.map { item in
                (provider: source.provider, recorded: item.folder, root: item.folder.flatMap { ProjectFolder.root(of: $0, home: home) }, value: item)
            }
        }
        let roots = Set(activity.compactMap(\.root))
        var byKey: [String?: (project: Project, folders: [String: Int64])] = [:]
        var keys: [String: String] = [:]
        for (provider, recorded, root, value) in activity {
            let folder = root.map { ProjectFolder.outermost($0, among: roots, home: home) }
            let key = folder.map { ProjectFolder.key(for: ProjectFolder.name(of: $0)) }
            byKey[key, default: (Project(), [:])].project.add(value, provider: provider)
            if let folder { byKey[key]?.folders[folder, default: 0] += value.tokens }
            if let recorded, let key { keys[recorded] = key }
        }
        let named = byKey.mapValues { project, folders in
            var project = project
            // The most used folder gives the name.
            project.folders = folders.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key)
            project.name = project.folders.first.map(ProjectFolder.name)
            project.parts.sort { $0.tokens == $1.tokens ? $0.provider < $1.provider : $0.tokens > $1.tokens }
            return project
        }
        names = keys.compactMapValues { named[$0]?.name }
        projects = named.values.sorted {
            if ($0.name == nil) != ($1.name == nil) { return $1.name == nil }
            return $0.tokens == $1.tokens ? ($0.name ?? "") < ($1.name ?? "") : $0.tokens > $1.tokens
        }
    }
}
