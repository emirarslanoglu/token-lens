import Foundation

/// Where Antigravity CLI (`agy`) lives on this Mac. Discovery reads file
/// metadata only.
struct AntigravityEnvironment: Sendable, Equatable {
    /// `~/.gemini/antigravity-cli`.
    var home: URL
    var homeExists: Bool
    var executable: URL?

    var conversationRoots: [URL] {
        let gemini = home.deletingLastPathComponent()
        return ["antigravity", "antigravity-cli", "antigravity-ide", "antigravity-backup"]
            .map { gemini.appending(path: $0 + "/conversations", directoryHint: .isDirectory) }
            + [gemini.deletingLastPathComponent().appending(path: ".config/antigravity/conversations", directoryHint: .isDirectory)]
    }

    var isInstalled: Bool { homeExists || executable != nil || conversationRoots.contains { FileManager.default.fileExists(atPath: $0.path) } }

    static func discover(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> AntigravityEnvironment {
        let fileManager = FileManager.default
        let home = homeDirectory.appending(path: ".gemini/antigravity-cli", directoryHint: .isDirectory)
        var isDirectory: ObjCBool = false
        return AntigravityEnvironment(
            home: home,
            homeExists: fileManager.fileExists(atPath: home.path, isDirectory: &isDirectory) && isDirectory.boolValue,
            executable: ExecutableLocator.newest(
                among: ExecutableLocator.commonCandidates(named: "agy", homeDirectory: homeDirectory, fileManager: fileManager),
                fileManager: fileManager
            )
        )
    }
}
