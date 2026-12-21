import Foundation

/// A separate read keeps the rolling widget, quota and session caches intact.
enum AllTimeActivity {
    static func load(_ source: SourceKey, folder: String?, now: Date = .now) async throws -> ActivityHistory? {
        let period = ActivityPeriod.allTime(now: now)
        if source.account != nil && folder == nil { return nil }
        switch source.provider {
        case .codex:
            let env = folder.map { CodexEnvironment.discover(environment: ["CODEX_HOME": $0]) } ?? .discover()
            var history = await CodexSessionReader().activity(roots: env.sessionRoots, period: period).history
            if let index = try? threadTotal(home: env.home, now: now) {
                include(index, in: &history)
            }
            return history
        case .claudeCode:
            let env = folder.map { ClaudeCodeEnvironment.discover(environment: ["CLAUDE_CONFIG_DIR": $0]) } ?? .discover()
            return await ClaudeSessionReader().activity(roots: env.sessionRoots, period: period).history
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

    private static func threadTotal(home: URL, now: Date) throws -> IndexTotal? {
        let db = try ReadOnlyDatabase(url: home.appending(path: "state_5.sqlite"))
        let sql = """
            SELECT MIN(created_at), SUM(tokens_used) FROM threads
            WHERE tokens_used > 0 AND created_at BETWEEN 1 AND ?
            """
        let totals: [IndexTotal?] = try db.rows(sql, values: [.integer(Int64(now.timeIntervalSince1970))]) { row in
            guard let start = row.integer(0), let tokens = row.integer(1) else { return nil }
            return IndexTotal(since: Date(timeIntervalSince1970: Double(start)), tokens: tokens)
        }
        return totals.first ?? nil
    }
}
