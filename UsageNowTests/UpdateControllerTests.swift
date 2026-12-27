import Foundation
import Testing

@testable import UsageNow

private actor GitHubStub: HTTPTransport {
    private(set) var requests: [URLRequest] = []
    private let status: Int
    private let body: String

    init(_ body: String, status: Int = 200) {
        self.body = body
        self.status = status
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private func release(_ tag: String, page: String = "https://github.com/emirarslanoglu/token-lens/releases/tag/build-41") -> String {
    #"{"tag_name":"\#(tag)","html_url":"\#(page)","name":"Build","assets":[]}"#
}

@MainActor
struct UpdateControllerTests {
    private let defaults: UserDefaults
    private let installation = UpdateController.Installation(
        app: URL(filePath: "/Applications/Token Lens.app"), build: 40, method: .download, script: URL(filePath: "/usr/bin/false"))

    init() {
        let suite = "UpdateControllerTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    private final class Runs {
        var tags: [String] = []
        var succeeds = false
    }

    private func controller(_ stub: GitHubStub, method: UpdateController.Installation.Method = .download, xcode: Bool = false,
                            runs: Runs = Runs()) -> UpdateController {
        var installation = installation
        installation.method = method
        return UpdateController(defaults: defaults, installation: installation, transport: stub, findXcode: { xcode },
                         run: { _, release, _ in runs.tags.append(release.tag); return runs.succeeds })
    }

    @Test(arguments: [("build-41", 41), ("build-40", nil), ("build-39", nil), ("v1.6.0", nil), ("build-041", nil),
                      ("build--5", nil), ("build-41; rm", nil), ("build-", nil)] as [(String, Int?)])
    func offersOnlyANewerBuild(tag: String, build: Int?) async {
        let updates = controller(GitHubStub(release(tag)))
        await updates.check()
        #expect(updates.available?.build == build)
        #expect(updates.phase == .idle)
        #expect(updates.lastCheckedAt != nil)
    }

    /// The page opens in a browser, so it has to be GitHub's.
    @Test(arguments: ["http://github.com/x", "https://github.com.example.invalid/x", "file:///etc/hosts"])
    func refusesAPageOutsideGitHub(page: String) {
        #expect(AppRelease(json: Data(release("build-41", page: page).utf8)) == nil)
    }

    @Test func aRepositoryWithoutReleasesIsUpToDate() async {
        let updates = controller(GitHubStub("{}", status: 404))
        await updates.check()
        #expect(updates.available == nil)
        #expect(updates.phase == .idle)
    }

    @Test func aFailedCheckKeepsTheTimeOfTheLastGoodOne() async {
        let updates = controller(GitHubStub("", status: 503))
        await updates.check()
        #expect(updates.phase == .checkFailed)
        #expect(updates.lastCheckedAt == nil)
        #expect(updates.canCheckForUpdates)
    }

    @Test func aCheckIdentifiesNobody() async throws {
        let stub = GitHubStub(release("build-41"))
        await controller(stub).check()
        let request = try #require(await stub.requests.first)
        #expect(request.url == UpdateController.latest)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "TokenLens")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.httpBody == nil)
    }

    @Test func checksOnceADayUnlessTurnedOff() async {
        let stub = GitHubStub(release("build-40"))
        let updates = controller(stub)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        await updates.checkIfDue(now: start)
        await updates.checkIfDue(now: start.addingTimeInterval(3600))
        #expect(await stub.requests.count == 1)
        await updates.checkIfDue(isLaunch: true, now: start.addingTimeInterval(3600))
        #expect(await stub.requests.count == 2)
        await updates.checkIfDue(now: start.addingTimeInterval(3600 + 24 * 3600))
        #expect(await stub.requests.count == 3)
        updates.checksAutomatically = false
        await updates.checkIfDue(isLaunch: true, now: start.addingTimeInterval(9 * 24 * 3600))
        #expect(await stub.requests.count == 3)
    }

    @Test func installsByItselfOnlyWhenAskedTo() async {
        let runs = Runs()
        let updates = controller(GitHubStub(release("build-41")), runs: runs)
        await updates.checkIfDue(isLaunch: true)
        #expect(updates.available?.build == 41)
        #expect(runs.tags.isEmpty)
    }

    /// Otherwise a version that doesn't build here would be tried every day.
    @Test func aFailedBuildIsNotRepeatedByItself() async {
        let runs = Runs()
        defaults.set(true, forKey: "updates.installsAutomatically")
        let updates = controller(GitHubStub(release("build-41")), runs: runs)
        await updates.checkIfDue(isLaunch: true)
        #expect(runs.tags == ["build-41"])
        #expect(updates.phase == .installFailed)
        await updates.checkIfDue(isLaunch: true)
        #expect(runs.tags == ["build-41"])
        await updates.install()
        #expect(runs.tags == ["build-41", "build-41"])
    }

    /// Only a copy built from the source needs Xcode for its updates.
    @Test(arguments: [(UpdateController.Installation.Method.download, false, true), (.source, true, true), (.source, false, false)])
    func needsXcodeOnlyToBuildTheSource(method: UpdateController.Installation.Method, xcode: Bool, installs: Bool) async {
        let runs = Runs()
        let updates = controller(GitHubStub(release("build-41")), method: method, xcode: xcode, runs: runs)
        await updates.check()
        await updates.install()
        #expect(updates.available?.build == 41)
        #expect(updates.needsXcode == !installs)
        #expect(runs.tags == (installs ? ["build-41"] : []))
    }

    @Test func theScriptsStepsAreShown() {
        let updates = controller(GitHubStub(""))
        updates.follow("STEP build")
        #expect(updates.phase == .building)
        updates.follow("anything else")
        #expect(updates.phase == .building)
        updates.follow("STEP install")
        #expect(updates.phase == .installing)
        #expect(!updates.canCheckForUpdates)
    }

    @Test func aCopyInABuildFolderCannotUpdate() async {
        let stub = GitHubStub(release("build-41"))
        let updates = UpdateController(defaults: defaults, transport: stub)
        await updates.check()
        #expect(!updates.isSupported)
        #expect(await stub.requests.isEmpty)
    }

    /// The scripts get a tag and a path from the app and check both themselves.
    @Test(arguments: [("main", "/Applications/Token Lens.app"), ("build-41;ls", "/Applications/Token Lens.app"), ("build-41", "/Applications")],
          [UpdateController.Installation.Method.download, .source])
    func theScriptRefusesAnythingButABuildTag(arguments: (String, String), method: UpdateController.Installation.Method) throws {
        let script = try #require(Bundle.main.url(forResource: method.script, withExtension: "sh"))
        let process = Process()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = [script.path] + (method == .download
            ? ["--tag", arguments.0, "--replace", arguments.1, "--from-app"] : [arguments.0, arguments.1])
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 2)
    }
}
