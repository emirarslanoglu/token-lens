import Foundation

/// The folder in which the app leaves its numbers for the widget and the
/// `tokenlens` command.
///
/// App Groups are meant for this, but need an Apple team. Builds without one
/// use a folder of their own, and the widget's sandbox may read that folder
/// and nothing else: see `UsageNowWidgetStandalone.entitlements`, whose
/// path must match the one here.
enum SnapshotLocation {
    static let fileName = "widget-snapshot.json"

    /// macOS only accepts groups that start with the ten characters of a team.
    static func hasTeam(_ group: String) -> Bool {
        group.range(of: "^[A-Z0-9]{10}\\.", options: .regularExpression) != nil
    }

    /// `home` is the person's home folder, not a sandbox's.
    static func standaloneFolder(group: String, home: URL) -> URL {
        let suffix = group.hasSuffix(".Debug") ? ".Debug" : ""
        return home.appending(path: "Library/Application Support/Token Lens/Widget\(suffix)", directoryHint: .isDirectory)
    }

    static func folder(group: String, home: URL) -> URL {
        hasTeam(group)
            ? home.appending(path: "Library/Group Containers/\(group)", directoryHint: .isDirectory)
            : standaloneFolder(group: group, home: home)
    }

    /// `NSHomeDirectory` answers with the container inside a sandbox.
    static var home: URL {
        guard let entry = getpwuid(getuid()), let path = entry.pointee.pw_dir else {
            return FileManager.default.homeDirectoryForCurrentUser
        }
        return URL(filePath: String(cString: path), directoryHint: .isDirectory)
    }
}
