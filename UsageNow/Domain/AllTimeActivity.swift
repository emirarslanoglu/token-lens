import Foundation

/// A separate read keeps the rolling widget, quota and session caches intact.
/// Claude Code and Codex share the index on disk with them.
enum AllTimeActivity {
    static func load(_ source: SourceKey, folder: String?, now: Date = .now,
                     indexFolder: URL? = SessionIndexFolder.standard) async throws -> ActivityHistory? {
        let period = ActivityPeriod.allTime(now: now)
        if source.account != nil && folder == nil { return nil }
        switch source.provider {
        case .codex:
            let env = folder.map { CodexEnvironment.discover(environment: ["CODEX_HOME": $0]) } ?? .discover()
            return try CodexArchive.load(env, period: period, now: now, indexFolder: indexFolder)
        case .claudeCode:
            let env = folder.map { ClaudeCodeEnvironment.discover(environment: ["CLAUDE_CONFIG_DIR": $0]) } ?? .discover()
            return await ClaudeSessionReader(indexFolder: indexFolder).activity(roots: env.sessionRoots, period: period).history
        case .antigravity:
            let roots = AntigravityEnvironment.discover().conversationRoots
            guard let records = try await AntigravityActivityReader().records(in: roots, period: period) else { return nil }
            return ActivityHistory(records: records, period: period)
        case .opencode:
            guard let db = OpenCodeEnvironment.discover().database else { return nil }
            return try OpenCodeActivityReader().activity(database: db, period: period).history
        case .gemini:
            return await GeminiSessionReader().activity(roots: GeminiEnvironment.discover().sessionRoots, period: period).history
        case .cline:
            return await ClineActivityReader().activity(environment: .discover(), period: period).history
        case .grok:
            return await GrokBuildSessionReader().activity(root: GrokBuildEnvironment.discover().sessionsRoot, period: period).history
        case .qwen:
            return await QwenCodeSessionReader().activity(root: QwenCodeEnvironment.discover().sessionsRoot, period: period).history
        case .kiro:
            return await KiroSessionReader().activity(root: KiroEnvironment.discover().sessionsRoot, period: period).history
        case .qoder:
            return await QoderSessionReader().activity(root: QoderEnvironment.discover().sessionsRoot, period: period).history
        case .warp:
            let env = WarpEnvironment.discover()
            guard env.databaseExists else { return nil }
            return try WarpActivityReader().activity(database: env.database, period: period).history
        default:
            return nil
        }
    }

    struct IndexTotal {
        let since: Date
        let tokens: Int64
    }

    /// The two sources overlap. Never add the index to detailed usage or
    /// assign a whole conversation's tokens to its creation day.
    static func include(_ index: IndexTotal, in history: inout ActivityHistory) {
        guard index.tokens > history.tokens else { return }
        history.indexedSince = index.since
        history.tokens = index.tokens
        history.isCostComplete = false
    }
}
