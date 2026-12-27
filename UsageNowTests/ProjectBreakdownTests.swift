import Foundation
import SQLite3
import Testing
@testable import UsageNow

struct ProjectBreakdownTests {
    private let now = TestDates.noon
    private let home = "/Users/example"

    private func state(_ provider: ProviderID, _ records: [(folder: String?, tokens: Int64, cost: Decimal?)]) -> ProviderState {
        var snapshot = Fixtures.snapshot(provider, at: now)
        snapshot.activity.history = ActivityHistory(records: records.enumerated().map { index, record in
            ActivityRecord(key: "\(index)", timestamp: now, tokens: record.tokens, model: "unpriced-model",
                           cost: record.cost, folder: record.folder)
        }, period: ActivityPeriod(now: now, calendar: TestDates.utc))
        return ProviderState(provider: provider, snapshot: snapshot)
    }

    private func breakdown(_ states: [ProviderState], _ period: OverviewPeriod = .today) -> ProjectBreakdown {
        ProjectBreakdown(states: states, period: period, now: now, calendar: TestDates.utc, home: home)
    }

    @Test(arguments: [
        ("/Users/example/Desktop/Thesis", "/Users/example/Desktop/Thesis"),
        ("/Users/example/Desktop/Thesis/", "/Users/example/Desktop/Thesis"),
        ("/Users/example/Code/app/.claude/worktrees/fix-1/src", "/Users/example/Code/app"),
        ("/Users/example/Code/app/.worktrees/fix-1", "/Users/example/Code/app"),
        ("/Users/example/.codex/worktrees/1a2b/app", "/Users/example/.codex/worktrees/1a2b/app"),
        ("/Users/example/Library/Mobile Documents/notes", "/Users/example/Library/Mobile Documents/notes"),
        ("/Volumes/Disk/app", "/Volumes/Disk/app"),
        ("/Users/example", nil), ("/Users", nil), ("/", nil), ("", nil),
        ("/Users/example/Desktop", nil),
        ("/private/tmp/work/app", nil), ("/var/folders/ab/cd/T/app", nil),
        ("/Users/example/Library/Application Support/Claude/scratch-workspaces/a/b", nil),
        ("/Users/example/Documents/Codex/2026-09-11/a-chat", nil),
    ] as [(String, String?)])
    func findsTheProjectOfAFolder(folder: String, root: String?) {
        #expect(ProjectFolder.root(of: folder, home: home) == root)
    }

    @Test func subfoldersJoinTheirProjectButHomeFoldersTakeNothingIn() {
        let result = breakdown([state(.codex, [
            ("/Users/example/Desktop/Thesis", 10, 1), ("/Users/example/Desktop/Thesis/data/run", 5, 1),
            ("/Users/example/Code", 1, 1), ("/Users/example/Code/app", 7, 1), ("/Users/example/Desktop/Thesis 2", 2, 1),
        ])])
        #expect(result.projects.map(\.name) == ["Thesis", "app", "Thesis 2", "Code"])
        #expect(result.projects.map(\.tokens) == [15, 7, 2, 1])
    }

    @Test func addsUpProvidersAndMovedFoldersToTheTotal() throws {
        let states = [
            state(.claudeCode, [("/Users/example/Desktop/app", 100, 2), ("/Users/example/Desktop", 400, 1),
                                ("/Users/example/Code/app/.claude/worktrees/x", 50, 1)]),
            state(.codex, [("/Users/example/Code/app", 300, nil), (nil, 20, 1)]),
        ]
        let result = breakdown(states)
        let app = try #require(result.projects.first)
        #expect(app.name == "app", "Comes before the larger row for no project")
        #expect(app.tokens == 450)
        #expect(app.cost == 3)
        #expect(!app.isCostComplete)
        #expect(app.parts == [.init(provider: .codex, tokens: 300), .init(provider: .claudeCode, tokens: 150)])
        #expect(app.folders == ["/Users/example/Code/app", "/Users/example/Desktop/app"])
        #expect(result.projects.last?.name == nil)
        #expect(result.projects.last?.tokens == 420)
        let total = ActivityTotal(states: states, period: .today, now: now, calendar: TestDates.utc)
        #expect(result.projects.reduce(0) { $0 + $1.tokens } == total.tokens)
    }

    @Test func aRenamedProjectStaysOneRow() {
        let result = breakdown([state(.claudeCode, [
            ("/Users/example/Desktop/My:App", 10, 1), ("/Users/example/Code/my-app", 30, 1), ("/Users/example/Code/my-app-2", 5, 1),
        ])])
        #expect(result.projects.map(\.name) == ["my-app", "my-app-2"])
        #expect(result.projects.first?.folders == ["/Users/example/Code/my-app", "/Users/example/Desktop/My:App"])
        #expect(result.projects.first?.tokens == 40)
        #expect(ProjectFolder.name(of: "/Users/example/Desktop/My:App ") == "My/App", "As Finder shows it")
    }

    @Test func privacyModeAndMissingFoldersShowNoProjects() {
        let states = [state(.codex, [("/Users/example/Desktop/app", 100, 1)])]
        let hidden = states.map { $0.presented(privacyMode: true, among: states) }
        #expect(breakdown(hidden).projects.isEmpty)
        #expect(hidden[0].snapshot?.activity.history?.days.allSatisfy(\.folders.isEmpty) == true)
        #expect(!breakdown([state(.gemini, [(nil, 100, 1)])]).hasProjects)
    }

    // MARK: Readers

    @Test func claudeUsesTheFolderTheSessionStartedIn() {
        func line(_ id: String, _ folder: String) -> Data {
            Data(ClaudeFixture.assistant(now, messageID: id, requestID: id)
                .replacingOccurrences(of: "/tmp/example", with: folder).utf8)
        }
        let start = "/Users/example/Desktop/Ünal: app"
        #expect(ClaudeSessionFileState.directoryName(for: start) == "-Users-example-Desktop--nal--app")
        var state = ClaudeSessionFileState()
        for (id, folder) in [("1", "/Users/example/Other"), ("2", start + "/src"), ("3", "/Users/example/Other")] {
            ClaudeSessionParser.fold(line(id, folder), into: &state, fileKey: "s",
                                     directories: ["projects", "-Users-example-Desktop--nal--app"], since: .distantPast)
        }
        #expect(state.records.map(\.folder) == [start, start, start])

        var unknown = ClaudeSessionFileState()
        ClaudeSessionParser.fold(line("1", "/Users/example/A"), into: &unknown, fileKey: "s", since: .distantPast)
        ClaudeSessionParser.fold(line("2", "/Users/example/B"), into: &unknown, fileKey: "s", since: .distantPast)
        #expect(unknown.records.map(\.folder) == ["/Users/example/A", "/Users/example/A"])
    }

    @Test func codexUsesTheSessionsOwnFolder() {
        func meta(_ folder: String) -> String {
            #"{"timestamp":"\#(TestDates.iso(now))","type":"session_meta","payload":{"id":"a","cwd":"\#(folder)","model":7,"base_instructions":{"text":"lorem"}}}"#
        }
        var state = CodexSessionFileState()
        for line in [meta("/Users/example/app"), meta("/Users/example/parent"), CodexFixture.turnContext(now, model: "m"),
                     CodexFixture.usageRecord(now, responseID: "r", total: 200)] {
            CodexSessionParser.fold(Data(line.utf8), into: &state, fileKey: "s", since: .distantPast)
        }
        #expect(state.countedRecords.map(\.folder) == ["/Users/example/app"])

        var older = CodexSessionFileState()
        for line in [CodexFixture.turnContext(now, model: "m"), CodexFixture.tokenCount(now, cumulative: 9, last: 9)] {
            CodexSessionParser.fold(Data(line.utf8), into: &older, fileKey: "s", since: .distantPast)
        }
        #expect(older.countedRecords.map(\.folder) == ["/tmp/example"])
    }

    @Test func codexIndexTokensKeepTheirFolder() throws {
        let home = try TemporaryDirectory()
        var handle: OpaquePointer?
        try #require(sqlite3_open(home.url.appending(path: "state_5.sqlite").path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        try #require(sqlite3_exec(handle, """
            CREATE TABLE threads(id TEXT, created_at INTEGER, model TEXT, tokens_used INTEGER, cwd TEXT);
            INSERT INTO threads VALUES ('a', \(Int(now.timeIntervalSince1970) - 86400), 'test', 700, '/Users/example/Desktop/app');
            """, nil, nil, nil) == SQLITE_OK)
        let history = try CodexArchive.load(.discover(environment: ["CODEX_HOME": home.url.path]), period: .allTime(now: now), now: now)
        #expect(history.coverage?.folders == [FolderActivity(folder: "/Users/example/Desktop/app", tokens: 700, isCostComplete: false)])
        var snapshot = Fixtures.snapshot(.codex, at: now)
        snapshot.activity.history = history
        let result = breakdown([ProviderState(provider: .codex, snapshot: snapshot)], .allTime)
        #expect(result.projects.map(\.name) == ["app"])
        #expect(result.projects.first?.tokens == 700)
    }

    @Test func antigravityReadsTheFirstWorkspaceFolder() {
        func block(_ key: UInt8, _ bytes: [UInt8]) -> [UInt8] { [key << 3 | 2, UInt8(bytes.count)] + bytes }
        func workspace(_ uri: String) -> [UInt8] { block(1, block(1, Array(uri.utf8))) }
        #expect(AntigravityUsageMetadata.workspace(Data(workspace("file:///Users/example/My%20app") + workspace("file:///b")))
            == "/Users/example/My app")
        #expect(AntigravityUsageMetadata.workspace(Data(workspace("https://example.com/a"))) == nil)
        #expect(AntigravityUsageMetadata.workspace(Data([0xFF])) == nil)
        #expect(AntigravityUsageMetadata.workspace(nil) == nil)
    }
}
