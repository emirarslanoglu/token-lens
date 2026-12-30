import Foundation
import Testing

@testable import UsageNow

/// What is remembered between launches gives the same totals as reading the
/// sessions again, and never holds more than counts.
struct SessionIndexTests {
    private let noon = TestDates.noon
    private var period: ActivityPeriod { ActivityPeriod(now: noon, calendar: TestDates.utc) }
    private var allTime: ActivityPeriod { .allTime(now: noon, calendar: TestDates.utc) }

    private struct Fixture {
        let sessions: TemporaryDirectory
        let index: TemporaryDirectory

        init() throws {
            sessions = try TemporaryDirectory()
            index = try TemporaryDirectory()
        }

        var files: [URL] {
            let found = FileManager.default.enumerator(at: index.url, includingPropertiesForKeys: [.isRegularFileKey])
            return (found?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        }

        /// A reader of its own, as after a launch.
        func claude(_ period: ActivityPeriod) async -> ClaudeSessionReader.Result {
            await ClaudeSessionReader(indexFolder: index.url).activity(roots: [sessions.url], period: period)
        }

        func codex(_ period: ActivityPeriod) async -> CodexSessionReader.Result {
            await CodexSessionReader(indexFolder: index.url).activity(roots: [sessions.url], period: period)
        }
    }

    private func line(_ id: Int, _ seconds: Double, input: Int = 10, split: String = "") -> String {
        ClaudeFixture.assistant(noon.addingTimeInterval(seconds), messageID: "m-\(id)", requestID: "r-\(id)",
                                model: "claude-opus-4-8", input: input, cacheSplit: split)
    }

    /// Changes bytes in place, so the file stays the same one.
    private func overwrite(_ text: String, with other: String, in file: URL) throws {
        try #require(text.utf8.count == other.utf8.count)
        let range = try #require(try Data(contentsOf: file).range(of: Data(text.utf8)))
        let handle = try FileHandle(forWritingTo: file)
        try handle.seek(toOffset: UInt64(range.lowerBound))
        try handle.write(contentsOf: Data(other.utf8))
        try handle.close()
    }

    @Test func aLaunchReadsOnlyWhatWasAdded() async throws {
        let fixture = try Fixture()
        let file = try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: [line(1, -90, input: 111), line(2, -80), line(3, -70)], modified: noon)
        let before = await fixture.claude(period)
        #expect(before.activity.requests == 3)
        #expect(await fixture.claude(period) == before)

        // Reading the start again would find another number there.
        try overwrite(#""input_tokens":111"#, with: #""input_tokens":999"#, in: file)
        try fixture.sessions.append([line(4, -60)], to: file, modified: noon.addingTimeInterval(1))
        let after = await fixture.claude(period)
        #expect(after.activity.requests == 4)
        #expect(after.activity.tokens == before.activity.tokens + 100)
    }

    @Test func keepsOneHourCacheWritesAndLimitHits() async throws {
        let fixture = try Fixture()
        let hit = #"{"type":"assistant","timestamp":"\#(TestDates.iso(noon))","quotaLimits":{"status":"rejected","rateLimitType":"five_hour","resetsAt":\#(Int(noon.timeIntervalSince1970) + 3600)}}"#
        try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: [
            line(1, -90, split: #""cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":15},"#), hit,
        ], modified: noon)
        let plain = await ClaudeSessionReader().activity(roots: [fixture.sessions.url], period: period)
        let first = await fixture.claude(period), second = await fixture.claude(period)
        #expect(plain.limitHits.count == 1)
        #expect(first == plain)
        #expect(second == plain)

        let session = try #require(SessionFileFinder.jsonlFiles(in: [fixture.sessions.url], modifiedSince: .distantPast).first)
        let index = try #require(SessionIndex(ClaudeSessionFileState.codec, roots: [fixture.sessions.url], base: fixture.index.url))
        let saved = try #require(index.load(session.url) { _ in "/tmp/example" })
        #expect(saved.state.records.first?.breakdown?.cacheWriteOneHour == 15)
        #expect(saved.state.records.first?.breakdown?.cacheWrite == 20)
    }

    @Test func foldersComeBackButAreNeverWritten() async throws {
        let fixture = try Fixture()
        try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: [line(1, -90), line(2, -80)], modified: noon)
        let first = await fixture.claude(period)
        #expect(await fixture.claude(period) == first)
        #expect(first.history.days.last?.folders.map(\.folder) == ["/tmp/example"])

        let file = try #require(fixture.files.first)
        #expect(fixture.files.count == 1)
        for name in ["example", "lorem"] {
            #expect(try Data(contentsOf: file).range(of: Data(name.utf8)) == nil)
            #expect(!file.path.dropFirst(fixture.index.url.path.count).contains(name))
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let folder = try FileManager.default.attributesOfItem(atPath: file.deletingLastPathComponent().path)
        #expect((folder[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }

    @Test func damagedOrOutdatedFilesAreReadAgain() async throws {
        let fixture = try Fixture()
        try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: [line(1, -90), line(2, -80)], modified: noon)
        let expected = await fixture.claude(period)
        let file = try #require(fixture.files.first)
        let good = try Data(contentsOf: file)
        var flipped = good
        flipped[good.count / 2] ^= 0xFF
        for bad in [Data(), Data("TLIX".utf8), good.dropLast(), flipped, Data(repeating: 0xFF, count: 400)] {
            try bad.write(to: file)
            #expect(await fixture.claude(period) == expected)
            #expect(try Data(contentsOf: file) == good, "Written again")
        }

        let session = try #require(SessionFileFinder.jsonlFiles(in: [fixture.sessions.url], modifiedSince: .distantPast).first).url
        var newer = ClaudeSessionFileState.codec
        newer.version += 1
        let index = try #require(SessionIndex(newer, roots: [fixture.sessions.url], base: fixture.index.url))
        #expect(index.load(session) { _ in "/tmp/example" } == nil)
    }

    @Test func replacedAndShortenedSessionsStartOver() async throws {
        let fixture = try Fixture()
        let file = try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: [line(1, -90), line(2, -80), line(3, -70)], modified: noon)
        #expect(await fixture.claude(period).activity.requests == 3)
        try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: [line(9, -90)], modified: noon.addingTimeInterval(1))
        #expect(await fixture.claude(period).activity.requests == 1)

        try FileManager.default.removeItem(at: file)
        try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: (10..<20).map { line($0, -60) }, modified: noon.addingTimeInterval(2))
        #expect(await fixture.claude(period).activity.requests == 10)
    }

    /// Claude Code deletes sessions after a while. All Time keeps their
    /// counts; the last 30 days show what is still there.
    @Test func deletedSessionsStayInAllTime() async throws {
        let fixture = try Fixture()
        let file = try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: [
            line(1, -90, split: #""cache_creation":{"ephemeral_1h_input_tokens":15},"#), line(3, -85),
        ], modified: noon)
        // A copy of a response from the other session.
        try fixture.sessions.writeJSONL("-tmp-example/b.jsonl", lines: [line(2, -80), line(3, -70)], modified: noon)
        let before = await fixture.claude(allTime).history
        #expect(before.requests == 3)
        try FileManager.default.removeItem(at: file)
        for _ in 0..<2 {
            let after = await fixture.claude(allTime).history
            #expect(after.tokens == before.tokens)
            #expect(after.requests == 3, "The copy counts once")
            #expect(after.estimatedCost == before.estimatedCost)
            #expect(Set(after.days.flatMap(\.folders).map(\.folder)) == [nil, "/tmp/example"])
            #expect(await fixture.claude(period).history.requests == 2)
        }
        #expect(fixture.files.count == 2)
    }

    /// Deleted right after its last response, before its reading was written.
    @Test func aSessionDeletedWhileInUseStaysInAllTime() async throws {
        let fixture = try Fixture()
        let file = try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: [line(1, -90)], modified: .now)
        let reader = ClaudeSessionReader(indexFolder: fixture.index.url)
        #expect(await reader.activity(roots: [fixture.sessions.url], period: period).activity.requests == 1)
        #expect(fixture.files.isEmpty)
        try FileManager.default.removeItem(at: file)
        #expect(await reader.activity(roots: [fixture.sessions.url], period: period).activity.requests == 0)
        #expect(await fixture.claude(allTime).history.requests == 1)
    }

    /// A fork repeats its parent's responses later. They stay on the parent's
    /// day, also once the parent's session is gone.
    @Test func forkedCodexResponsesStayOnTheirFirstDay() throws {
        let home = try TemporaryDirectory(), folder = try TemporaryDirectory()
        let ids = (1...2).map { "0b0d823f-0000-4000-8000-00000000000\($0)" }
        let first = noon.addingTimeInterval(-3 * 86_400)
        let parent = try home.writeJSONL("sessions/rollout-\(ids[1]).jsonl", lines: [
            CodexFixture.usageRecord(first, responseID: "r1", total: 500)], modified: noon)
        try home.writeJSONL("sessions/rollout-\(ids[0]).jsonl", lines: [
            CodexFixture.usageRecord(noon.addingTimeInterval(-90), responseID: "r1", total: 500),
            CodexFixture.usageRecord(noon.addingTimeInterval(-80), responseID: "r2", total: 100)], modified: noon)
        func load() throws -> [Int64] {
            try CodexArchive.load(.discover(environment: ["CODEX_HOME": home.url.path]), period: .allTime(now: noon, calendar: TestDates.utc),
                                  now: noon, indexFolder: folder.url).days.map(\.tokens)
        }
        #expect(try load() == [500, 100])
        try FileManager.default.removeItem(at: parent)
        #expect(try load() == [500, 100])
    }

    /// Codex compresses old sessions, which gives them another name.
    @Test func deletedCodexSessionsCountOnce() throws {
        let home = try TemporaryDirectory(), folder = try TemporaryDirectory()
        let lines = [CodexFixture.turnContext(noon.addingTimeInterval(-90), model: "gpt-example"),
                     CodexFixture.tokenCount(noon.addingTimeInterval(-80), cumulative: 500, last: 500)]
        let id = "0b0d823f-0000-4000-8000-000000000001"
        let file = try home.writeJSONL("sessions/rollout-\(id).jsonl", lines: lines, modified: noon)
        func load() throws -> ActivityHistory {
            try CodexArchive.load(.discover(environment: ["CODEX_HOME": home.url.path]), period: .allTime(now: noon, calendar: TestDates.utc),
                                  now: noon, indexFolder: folder.url)
        }
        #expect(try load().tokens == 500)
        let moved = home.url.appending(path: "archived_sessions/rollout-\(id).jsonl")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: moved)
        #expect(try load().tokens == 500, "Moved")
        try FileManager.default.removeItem(at: moved)
        let deleted = try load()
        #expect(deleted.tokens == 500)
        #expect(deleted.days.flatMap(\.folders).map(\.folder) == [nil])

        let index = try #require(SessionIndex(CodexSessionFileState.codec, roots: CodexEnvironment.discover(
            environment: ["CODEX_HOME": home.url.path]).sessionRoots, base: folder.url))
        #expect(index.deletedSessions().allSatisfy { $0.name == "rollout-\(id).jsonl" })
    }

    @Test func olderVersionsStillAnswerForDeletedSessions() async throws {
        let fixture = try Fixture()
        let file = try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: [line(1, -90)], modified: noon)
        _ = await fixture.claude(allTime)
        try FileManager.default.removeItem(at: file)
        var newer = ClaudeSessionFileState.codec
        newer.version += 1
        let index = try #require(SessionIndex(newer, roots: [fixture.sessions.url], base: fixture.index.url))
        #expect(index.deletedSessions().map(\.records.count) == [1])
        #expect(index.load(file) { _ in "/tmp/example" } == nil)
    }

    /// Version 2 kept responses without tokens. For a deleted session its
    /// reading is all there is, so they are left out when it is read.
    @Test func versionTwoReadingsLoseTheirEmptyResponses() async throws {
        let fixture = try Fixture()
        let file = fixture.sessions.url.appending(path: "-tmp-example/a.jsonl")
        var older = ClaudeSessionFileState.codec
        older.version = 2
        var state = ClaudeSessionFileState()
        state.records = [0, 100].map { tokens in
            ActivityRecord(key: "k-\(tokens)", timestamp: noon.addingTimeInterval(-90), tokens: tokens,
                           model: "claude-example-1", session: "a", origin: ActivityOrigin(isSubagent: tokens > 0))
        }
        try #require(SessionIndex(older, roots: [fixture.sessions.url], base: fixture.index.url))
            .save(FileReading(state: state), for: file)

        let index = try #require(SessionIndex(ClaudeSessionFileState.codec, roots: [fixture.sessions.url], base: fixture.index.url))
        #expect(index.deletedSessions().map(\.records) == [[state.records[1]]])
        #expect(await fixture.claude(allTime).activity.requests == 1)
    }

    @Test func theIndexMovesOutOfCachesOnce() throws {
        let dir = try TemporaryDirectory()
        let old = dir.url.appending(path: "Caches/SessionIndex"), new = dir.url.appending(path: "Support/app/SessionIndex")
        try dir.write("Caches/SessionIndex/claude/a", text: "1")
        SessionIndexFolder.move(old, to: new)
        #expect(try String(contentsOf: new.appending(path: "claude/a"), encoding: .utf8) == "1")
        #expect(!FileManager.default.fileExists(atPath: old.path))
        try dir.write("Caches/SessionIndex/claude/a", text: "2")
        SessionIndexFolder.move(old, to: new)
        #expect(try String(contentsOf: new.appending(path: "claude/a"), encoding: .utf8) == "1", "Never overwritten")
    }

    /// The 30-day reading and All Time use the same files.
    @Test func thirtyDaysAndAllTimeShareTheIndex() async throws {
        let fixture = try Fixture()
        try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: [line(1, -50 * 86_400), line(2, -80)], modified: noon)
        for _ in 0..<2 {
            #expect(await fixture.claude(period).history.requests == 1)
            #expect(await fixture.claude(allTime).history.requests == 2)
        }
        #expect(fixture.files.count == 1)
    }

    /// Writing on every refresh is what makes such an index expensive.
    @Test func aSessionInUseIsNotWrittenOnEveryRefresh() async throws {
        let fixture = try Fixture()
        let reader = ClaudeSessionReader(indexFolder: fixture.index.url)
        let file = try fixture.sessions.writeJSONL("-tmp-example/a.jsonl", lines: [line(1, -90)], modified: .now)
        for id in 2..<6 {
            _ = await reader.activity(roots: [fixture.sessions.url], period: period)
            try fixture.sessions.append([line(id, -80)], to: file, modified: .now)
        }
        #expect(await reader.activity(roots: [fixture.sessions.url], period: period).activity.requests == 5)
        #expect(fixture.files.isEmpty)

        func isSaved(offset: UInt64, quietFor seconds: Double) -> Bool {
            let reading = FileReading(offset: offset, modificationDate: noon, state: ClaudeSessionFileState())
            return SessionIndex.isWorthSaving(reading, savedOffset: 1_000, now: noon.addingTimeInterval(seconds))
        }
        #expect(!isSaved(offset: 2_000, quietFor: 60))
        #expect(isSaved(offset: 2_000, quietFor: 600))
        #expect(isSaved(offset: 1_000 + 4 * 1024 * 1024, quietFor: 0))
    }

    @Test func codexGoesOnWithTheModelAndCounterItKnew() async throws {
        let fixture = try Fixture()
        let limits = CodexFixture.limits(primaryPercent: 40, primaryMinutes: 300, resetsAt: noon.addingTimeInterval(3600))
        let file = try fixture.sessions.writeJSONL("rollout-a.jsonl", lines: [
            CodexFixture.turnContext(noon.addingTimeInterval(-90), model: "gpt-example"),
            CodexFixture.tokenCount(noon.addingTimeInterval(-80), cumulative: 500, last: 500, limits: limits),
        ], modified: noon)
        let first = await fixture.codex(period)
        #expect(first.latestRateLimits?.windows.first?.usedPercent == 40)
        #expect(await fixture.codex(period) == first)
        try fixture.sessions.append([
            CodexFixture.tokenCount(noon.addingTimeInterval(-70), cumulative: 500, last: 500),
            CodexFixture.tokenCount(noon.addingTimeInterval(-60), cumulative: 700, last: 200),
        ], to: file, modified: noon.addingTimeInterval(1))
        let after = await fixture.codex(period)
        #expect(after.activity.tokens == 700)
        #expect(after.activity.models.map(\.modelID) == ["gpt-example"])
        #expect(after.history.days.last?.folders.map(\.folder) == ["/tmp/example"])
    }

    @Test func codexArchivesAreReadOnce() throws {
        let fixture = try Fixture()
        let file = fixture.sessions.url.appending(path: "session.jsonl.zst")
        let bytes = try #require(Data(base64Encoded: "KLUv/SDdfQQA8kcaGnBpHYi9xQ7TDS1UruT/qkIZMW+x4Sf977oigGVZVI+233980oK0+KBWpSl0YFB6+gQ+1ni1e+dPlthfQ+eYCYNybTdlYQGpEpBjBNRAjh7o9p0d+zRFrtiKY2LDepIeI/rToGSofCYCDgBHWAUWw3kOBIJPL8FrVVWADRegydoo02ZaI2WXrlXMqso="))
        try bytes.write(to: file)
        let index = try #require(SessionIndex(CodexSessionFileState.codec, roots: [fixture.sessions.url], base: fixture.index.url))
        let plain = try CodexArchive.read(file)
        #expect(try CodexArchive.read(file, index: index) == plain)
        #expect(try CodexArchive.read(file, index: index) == plain)
        #expect(fixture.files.count == 1)
        // A damaged archive is never answered for from an older reading.
        try bytes.dropLast().write(to: file)
        #expect(throws: (any Error).self) { try CodexArchive.read(file, index: index) }
    }

    @Test func numbersAndDatesSurviveExactly() throws {
        var writer = SessionIndexWriter()
        let numbers: [UInt64] = [0, 1, 127, 128, 300, .max]
        let record = ActivityRecord(key: "k|ü", timestamp: noon.addingTimeInterval(0.123456789), tokens: -5, model: nil,
                                    breakdown: TokenBreakdown(input: 1, output: .max, cacheWrite: 3, cacheRead: 4, cacheWriteOneHour: 2))
        for number in numbers { writer.write(number) }
        try writer.write([record])
        var reader = SessionIndexReader(bytes: writer.bytes)
        for number in numbers { #expect(try reader.readNumber() == number) }
        #expect(try reader.readRecords(folder: nil) == [record])
        #expect(throws: SessionIndexReader.Failure.self) { try reader.readNumber() }

        var costed = record
        costed.cost = 1
        #expect(throws: SessionIndexWriter.Unsupported.self) { try writer.write([costed]) }
    }
}

struct ByteSearchTests {
    private func reference(_ data: Data, _ marker: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            marker.withUnsafeBytes { memmem(bytes.baseAddress!, bytes.count, $0.baseAddress!, $0.count) != nil }
        }
    }

    @Test func agreesWithMemmem() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<4_000 {
            // Few different bytes, so that near misses and matches are common.
            let data = Data((0..<Int.random(in: 1...120, using: &random)).map { _ in UInt8.random(in: 0...2, using: &random) })
            let marker = Data((0..<Int.random(in: 1...6, using: &random)).map { _ in UInt8.random(in: 0...2, using: &random) })
            #expect(data.contains(marker) == reference(data, marker), "\(Array(data)) \(Array(marker))")
        }
    }

    @Test func findsAMarkerAtEveryPlace() {
        let marker = Data(#""usage""#.utf8)
        for size in 0..<80 {
            let blank = Data(repeating: 0x20, count: size)
            #expect(!blank.contains(marker))
            for place in 0...size {
                let data = blank.prefix(place) + marker + blank.dropFirst(place)
                #expect(data.contains(marker))
                // A slice, as lines are, that ends inside the marker.
                #expect(!data.prefix(place + marker.count - 1).contains(marker))
                #expect(!data.dropFirst(place + 1).contains(marker))
            }
        }
        #expect(Data().contains(Data()))
        #expect(!Data().contains(marker))
    }

    /// Offsets point at the line even across chunks and skipped lines.
    @Test func linesKnowWhereTheyStart() throws {
        let dir = try TemporaryDirectory()
        let long = String(repeating: "x", count: JSONLReader.chunkSize + 9)
        let huge = String(repeating: "y", count: JSONLReader.chunkSize * 3)
        let url = try dir.writeJSONL("a.jsonl", lines: ["first", long, "", huge, "last"], modified: .now)
        let bytes = try Data(contentsOf: url)
        var count = 0
        for start in [0, UInt64(6)] {
            _ = try JSONLReader.forEachLocatedLine(in: url, from: start, maxLineBytes: JSONLReader.chunkSize * 2) { line, offset in
                #expect(bytes[Int(offset)..<(Int(offset) + line.count)] == line)
                count += 1
            }
        }
        #expect(count == 5)
    }
}
