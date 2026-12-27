import Foundation

/// Real Antigravity usage.
///
/// - Quota: asked of the Antigravity app's language server while the app runs,
///   or the official read-only CLI report when the IDE cannot answer.
///   Antigravity's limits are shared by groups of
///   models, so each group's bucket becomes a scoped window. Between runs, the
///   last limits stay for a day, marked stale.
/// - Activity: recorded token counts from IDE and CLI SQLite metadata.
///
/// No credentials are read or sent.
struct AntigravityProvider: UsageProvider {
    let id: ProviderID = .antigravity

    private let discover: @Sendable () -> AntigravityEnvironment
    private let server: AntigravityLocalServer
    private let activityReader = AntigravityActivityReader()
    private let cli: AntigravityCLI
    private let now: @Sendable () -> Date

    init(
        discover: @escaping @Sendable () -> AntigravityEnvironment = { .discover() },
        server: AntigravityLocalServer = AntigravityLocalServer(),
        cli: AntigravityCLI = AntigravityCLI(),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.discover = discover
        self.server = server
        self.cli = cli
        self.now = now
    }

    func fetchSnapshot(trigger: RefreshTrigger) async throws -> ProviderSnapshot {
        let environment = discover()
        let date = now()

        let period = ActivityPeriod(now: date, calendar: .autoupdatingCurrent)
        async let usage = try? activityReader.records(in: environment.conversationRoots, period: period)
        var snapshot = await quota(environment: environment, date: date, trigger: trigger)
        if let records = await usage {
            let today = ActivitySummary(records: records, since: period.today)
            snapshot.activity = LocalActivity(tokensToday: today.tokens, requestsToday: today.requests,
                estimatedCostToday: today.estimatedCost, isCostComplete: today.isCostComplete,
                history: ActivityHistory(records: records, period: period))
            snapshot.modelActivity = today.models
            snapshot.recentModel = records.max { $0.timestamp < $1.timestamp }?.model
        }
        return snapshot
    }

    private func quota(environment: AntigravityEnvironment, date: Date, trigger: RefreshTrigger) async -> ProviderSnapshot {
        let limits = await server.windows(trigger: trigger, now: now)
        let reachability = await server.reachability
        if !environment.isInstalled, reachability == .notRunning || reachability == .unknown {
            return .notInstalled(.antigravity, at: date)
        }
        if reachability != .running, let executable = environment.executable {
            let report = await cli.windows(executable: executable, trigger: trigger, now: now)
            let cliAvailable = await cli.available
            if let report, cliAvailable || report.fetchedAt > (limits?.fetchedAt ?? .distantPast) {
                let windows = Self.visibleWindows(report.value.asOf(date))
                let reason = Self.reason(reachability: cliAvailable ? .running : reachability,
                                         hasCurrentReading: windows.contains { $0.usage != nil })
                // Do not attach a tier from the IDE: the CLI may be signed
                // into a different account. The report has no plan field.
                return ProviderSnapshot(provider: .antigravity, status: .available, windows: windows,
                    quotaUnavailableReason: reason, updatedAt: date, limitsUpdatedAt: report.fetchedAt,
                    sourceLabel: "Antigravity CLI")
            }
        }
        let windows = Self.visibleWindows(limits?.value.asOf(date) ?? [])
        let hasCurrentReading = windows.contains { $0.usage != nil && ($0.resetsAt ?? .distantFuture) > date }

        return ProviderSnapshot(
            provider: .antigravity,
            status: .available,
            planName: await server.tierName.map(AntigravityUserStatus.displayName),
            windows: windows,
            quotaUnavailableReason: Self.reason(reachability: reachability, hasCurrentReading: hasCurrentReading),
            updatedAt: date,
            limitsUpdatedAt: windows.isEmpty ? nil : limits?.fetchedAt
        )
    }

    /// Keep Antigravity's Gemini quotas independent of the standalone
    /// Codex and Claude Code subscriptions.
    private static func visibleWindows(_ windows: [UsageWindow]) -> [UsageWindow] {
        windows.filter { window in
            let scope = window.scope?.lowercased() ?? ""
            return !scope.contains("claude") && !scope.contains("gpt")
        }
    }

    private static func reason(reachability: AntigravityLocalServer.Reachability, hasCurrentReading: Bool) -> QuotaUnavailableReason? {
        switch reachability {
        case .running: hasCurrentReading ? nil : .temporarilyUnavailable
        case .unusableAnswer: .temporarilyUnavailable
        case .requiresCLI: .requiresAntigravityCLI
        case .notRunning, .unknown: .toolNotRunning
        }
    }
}
