import AppKit
import Foundation
import SwiftUI
import Testing

@testable import UsageNow

/// Which sessions used the most tokens and what for, from invented sessions.
struct TokenSourcesTests {
    private let noon = TestDates.noon
    private var period: ActivityPeriod { ActivityPeriod(now: noon, calendar: TestDates.utc) }
    private var allTime: ActivityPeriod { .allTime(now: noon, calendar: TestDates.utc) }
    private let folder = "/Users/example/Code/app"

    private func line(_ id: Int, _ seconds: Double = 0, session: String = "s-1", output: Int = 40, folder: String? = nil, sidechain: Bool = false,
                      extra: String = "") -> String {
        ClaudeFixture.assistant(noon.addingTimeInterval(seconds), messageID: "m-\(id)", requestID: "r-\(id)",
                                model: "claude-opus-4-8", output: output, sidechain: sidechain)
            .replacingOccurrences(of: "/tmp/example", with: folder ?? self.folder)
            .replacingOccurrences(of: #""sessionId":"s-1""#, with: #""sessionId":"\#(session)"\#(extra)"#)
    }

    private func read(_ sessions: TemporaryDirectory, index: TemporaryDirectory? = nil, _ period: ActivityPeriod) async -> ActivityHistory {
        await ClaudeSessionReader(indexFolder: index?.url).activity(roots: [sessions.url], period: period).history
    }

    private func state(_ history: ActivityHistory, _ provider: ProviderID = .claudeCode) -> ProviderState {
        var snapshot = Fixtures.snapshot(provider, at: noon)
        snapshot.activity.history = history
        return ProviderState(provider: provider, snapshot: snapshot)
    }

    private func sources(_ states: [ProviderState], _ period: OverviewPeriod = .month) -> TokenSources {
        let projects = ProjectBreakdown(states: states, period: period, now: noon, calendar: TestDates.utc, home: "/Users/example")
        return TokenSources(states: states, projects: projects, period: period, now: noon, calendar: TestDates.utc)
    }

    // MARK: Reading

    @Test func readsWhatAResponseWasFor() {
        func origin(_ extra: String, sidechain: Bool = false) -> ActivityOrigin? {
            var state = ClaudeSessionFileState()
            ClaudeSessionParser.fold(Data(line(1, sidechain: sidechain, extra: extra).utf8), into: &state, fileKey: "s.jsonl", since: .distantPast)
            return state.records.first?.origin
        }
        #expect(origin("") == ActivityOrigin())
        #expect(origin("", sidechain: true) == ActivityOrigin(isSubagent: true))
        #expect(origin(#","effort":"xhigh","attributionSkill":"private-skill""#) == ActivityOrigin(usesSkill: true, effort: .xhigh))
        #expect(origin(#","attributionMcpServer":"private-server","attributionSkill":null,"effort":"new""#) == ActivityOrigin(usesMCP: true, effort: .other))
        #expect(origin(#","attributionMcpServer":"""#) == ActivityOrigin())
    }

    /// A detail for the card must never cost a response its tokens.
    @Test(arguments: ["sessionId", "isSidechain", "effort", "attributionSkill", "attributionMcpServer"])
    func aDetailOfAnotherTypeLosesOnlyItself(field: String) throws {
        let good = line(1, sidechain: true, extra: #","effort":"high","attributionSkill":"a","attributionMcpServer":"b""#)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(good.utf8)) as? [String: Any])
        for value in [["level": "high"], ["high"], 3, NSNull()] as [Any] {
            var changed = json
            changed[field] = value
            var state = ClaudeSessionFileState()
            ClaudeSessionParser.fold(try JSONSerialization.data(withJSONObject: changed), into: &state, fileKey: "s-file.jsonl", since: .distantPast)
            let record = try #require(state.records.first)
            #expect(record.tokens == 100)
            #expect(record.breakdown?.output == 40)
            #expect(record.session == (field == "sessionId" ? "s-file" : "s-1"))
            #expect(record.origin == ActivityOrigin(isSubagent: field != "isSidechain", usesSkill: field != "attributionSkill",
                                                    usesMCP: field != "attributionMcpServer", effort: field == "effort" ? nil : .high))
        }
    }

    @Test func anOriginSurvivesItsByte() {
        for effort in ActivityOrigin.Effort.allCases.map(Optional.some) + [nil] {
            for flags in 0..<8 {
                let origin = ActivityOrigin(isSubagent: flags & 1 != 0, usesSkill: flags & 2 != 0, usesMCP: flags & 4 != 0, effort: effort)
                #expect(ActivityOrigin(rawValue: origin.rawValue) == origin)
                #expect(origin.effort == effort)
                #expect([origin.isSubagent, origin.usesSkill, origin.usesMCP] == [flags & 1 != 0, flags & 2 != 0, flags & 4 != 0])
            }
        }
        #expect(ActivityOrigin(rawValue: 0xFF) == nil)
    }

    /// Subagents have files of their own, and a fork starts with copies of
    /// the session it came from.
    @Test func sessionsAddUpToTheTotal() async throws {
        let dir = try TemporaryDirectory()
        try dir.writeJSONL("p/s-1.jsonl", lines: [line(1, -90), line(2, -80, extra: #","effort":"high""#)], modified: noon)
        try dir.writeJSONL("p/s-1/subagents/agent-a.jsonl", lines: [line(3, -70, output: 500, sidechain: true)], modified: noon)
        try dir.writeJSONL("p/s-2.jsonl", lines: [line(1, -90), line(2, -80), line(4, -60, session: "s-2")], modified: noon)
        try dir.writeJSONL("p/s-3.jsonl", lines: [line(5, -86_400, session: "s-3"), line(6, -50, session: "s-3")], modified: noon)
        let history = await read(dir, period)
        let result = sources([state(history)])
        #expect(result.sessions.map(\.tokens) == [760, 200, 100])
        #expect(result.sessionTokens == history.tokens)
        #expect(result.tokens == history.tokens)
        #expect(result.sessions.reduce(0) { $0 + ($1.cost ?? 0) } == history.estimatedCost)
        #expect(result.sessions.map(\.project) == ["app", "app", "app"])
        #expect(result.sessions[1].start == noon.addingTimeInterval(-86_400))
        #expect(result.sessions[1].end == noon.addingTimeInterval(-50))
        #expect(result.origins.tokens == history.tokens)
        #expect(result.origins.subagents == 560)

        let today = sources([state(history)], .today)
        #expect(today.sessionTokens == history.tokens - 100, "Only the day's own part of a longer session")
        #expect(today.sessions.map(\.tokens) == [760, 100, 100])
        #expect(today.sessions.last?.start == noon.addingTimeInterval(-50))
    }

    // MARK: The index

    @Test func theIndexKeepsSessionsAndOriginsWithoutNames() async throws {
        let dir = try TemporaryDirectory(), index = try TemporaryDirectory()
        try dir.writeJSONL("p/s-1.jsonl", lines: [
            line(1, -90, extra: #","effort":"max","attributionSkill":"private-skill","attributionMcpServer":"private-server","gitBranch":"private-branch""#),
            line(2, -80, session: "s-2"), line(3, -70, session: "s-2", sidechain: true),
        ], modified: noon)
        let plain = await read(dir, period)
        #expect(await read(dir, index: index, period) == plain)
        #expect(await read(dir, index: index, period) == plain, "From the index")
        #expect(plain.days.last?.sessions.map(\.id) == ["s-1", "s-2"])
        #expect(plain.days.last?.origins?.efforts == [.max: 100])

        let files = FileManager.default.enumerator(at: index.url, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        let written = files.filter { !$0.hasDirectoryPath }
        #expect(written.count == 1)
        for file in written { #expect(try Data(contentsOf: file).range(of: Data("private".utf8)) == nil) }

        // Deleted sessions keep all of it but the project.
        try FileManager.default.removeItem(at: dir.url.appending(path: "p/s-1.jsonl"))
        let deleted = await read(dir, index: index, allTime)
        #expect(deleted.days.last?.origins == plain.days.last?.origins)
        let result = sources([state(deleted)], .allTime)
        #expect(result.sessionTokens == plain.tokens)
        #expect(result.sessions.allSatisfy { !$0.isFolderKnown && $0.project == nil })
    }

    /// The format build 37 wrote, for a session of two responses, 100 and 160 tokens.
    private static let versionOne = "VExJWAIBC3Mtb2xkLmpzb25sAdvP9WQBjJajhN7B7su2Af8G/wYAAABgEirIQQEAvgMAAQ9jbGF1ZGUtb3B1cy00LTgCCW9sZC0xfHItMQAAgDMSKshBZAEDCigUHgAJb2xkLTJ8ci0yAAAANBIqyEGgAQEDCmQUHgAAzSaA+7+S4T/UVpK5HJ+lFZm487B2dNpW3T4+Bdi2gCM="

    @Test func filesOfTheFirstVersionStillCount() async throws {
        let dir = try TemporaryDirectory(), folder = try TemporaryDirectory()
        let old = try #require(Data(base64Encoded: Self.versionOne))
        let index = try #require(SessionIndex(ClaudeSessionFileState.codec, roots: [dir.url], base: folder.url))
        let deleted = index.location(of: dir.url.appending(path: "p/s-old.jsonl"))
        try FileManager.default.createDirectory(at: deleted.deletingLastPathComponent(), withIntermediateDirectories: true)
        try old.write(to: deleted)
        try dir.writeJSONL("p/s-1.jsonl", lines: [line(9, -30)], modified: noon)

        for _ in 0..<2 {
            let history = await read(dir, index: folder, allTime)
            #expect(history.tokens == 360)
            #expect(history.requests == 3)
            let result = sources([state(history)], .allTime)
            #expect(result.sessions.map(\.tokens) == [260, 100])
            #expect(result.sessions.map(\.isFolderKnown) == [false, true])
            #expect(result.sessionTokens == 360)
            #expect(result.origins.tokens == 100, "The old file doesn't say what its tokens were for")
            #expect(try Data(contentsOf: deleted) == old, "Never rewritten")
        }
        // For a session that still exists it is read again instead.
        #expect(index.load(dir.url.appending(path: "p/s-old.jsonl")) { _ in "/tmp/example" } == nil)
    }

    @Test func aDeletedSubagentOfTheFirstVersionHasNoSession() {
        let record = ActivityRecord(key: "k", timestamp: noon, tokens: 5)
        #expect(ClaudeSessionReader.named(("agent-a.jsonl", [record])).map(\.session) == [nil])
        #expect(ClaudeSessionReader.named((nil, [record])).map(\.session) == [nil])
        #expect(ClaudeSessionReader.named(("s-7.jsonl", [record])).map(\.session) == ["s-7"])
        let history = ActivityHistory(records: [record], period: period)
        #expect(sources([state(history)]).sessionTokens == 0)
        #expect(sources([state(history)]).tokens == 5)
    }

    // MARK: The card

    private func example() -> ActivityHistory {
        let records = (0..<12).map { (index: Int) -> ActivityRecord in
            let million = Int64(index + 1) * 1_000_000
            var record = ActivityRecord(key: "\(index)", timestamp: noon.addingTimeInterval(Double(index) * -40_000), tokens: million, model: "claude-opus-4-8")
            record.breakdown = TokenBreakdown(input: 0, output: million / 10, cacheWrite: 0, cacheRead: million / 10 * 9)
            record.session = "s-\(index % 10)"
            switch index {
            case 9: record.folder = nil
            case 8: record.folder = "/private/tmp/x"
            default: record.folder = "/Users/example/Code/app-\(index % 3)"
            }
            if index > 0 {
                record.origin = ActivityOrigin(isSubagent: index % 4 == 0, usesSkill: index % 5 == 0, usesMCP: index % 3 == 0,
                                               effort: index % 2 == 0 ? .high : .medium)
            }
            return record
        }
        return ActivityHistory(records: records, period: period)
    }

    @Test func listsTheFiveLargestSessions() {
        let result = sources([state(example()), state(example(), .codex)])
        #expect(result.sessionCount == 10)
        #expect(result.sessions.map(\.tokens) == [14_000_000, 12_000_000, 10_000_000, 9_000_000, 8_000_000])
        #expect(result.tokens == 78_000_000, "Claude Code alone")
        #expect(result.origins.tokens == 77_000_000)
        #expect(result.sessions[2].isFolderKnown == false)
        #expect(result.sessions[3].isFolderKnown && result.sessions[3].project == nil)
        #expect(result.origins.efforts.values.reduce(0, +) == result.origins.tokens)
        #expect(result.origins.share(result.origins.cacheReads) == 0.9)
    }

    @MainActor @Test func privacyModeAndExportsLeaveItOut() throws {
        let states = [state(example())]
        let hidden = states.map { $0.presented(privacyMode: true, among: states) }
        #expect(sources(hidden).sessions.isEmpty)
        #expect(hidden[0].snapshot?.activity.history?.days.allSatisfy { $0.sessions.isEmpty && $0.origins == nil } == true)

        var plain = example()
        for index in plain.days.indices { plain.days[index].sessions = []; plain.days[index].origins = nil }
        let quota = QuotaHistory(defaults: UserDefaults(suiteName: "TokenSources.\(UUID())")!)
        func csv(_ history: ActivityHistory) -> Data? {
            OverviewCSV.data(states: [state(history)], history: quota, period: .month, now: noon)
        }
        #expect(csv(example()) == csv(plain))
    }

    @MainActor @Test func theCardCanBeTurnedOff() throws {
        let defaults = try #require(UserDefaults(suiteName: "TokenSources.\(UUID())"))
        let preferences = AppPreferences(defaults: defaults)
        #expect(preferences.showsTokenSources)
        preferences.showsTokenSources = false
        #expect(!AppPreferences(defaults: defaults).showsTokenSources)
    }

    @MainActor @Test func theCardRenders() throws {
        let destination = URL(filePath: "/private/tmp/usagenow-1.1-ui", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let result = sources([state(example())])
        for (language, width) in [(AppLanguage.en, 740.0), (.tr, 740), (.de, 520), (.he, 740)] {
            for dark in [false, true] {
                try renderOffscreen(TokenSourcesView(sources: result, isShown: .constant(true)).appLanguage(language), width: width, height: 440,
                                    appearance: dark ? .darkAqua : .aqua,
                                    to: destination.appending(path: "token-sources-\(language.rawValue)\(dark ? "-dark" : "-light").png"))
            }
        }
    }
}
