import AppKit
import Observation

/// A version published on GitHub. The CI workflow publishes one after every
/// check has passed on `main`, tagged `build-<number>`.
struct AppRelease: Equatable, Sendable {
    var build: Int
    /// What changed, on GitHub.
    var page: URL

    var tag: String { "build-\(build)" }

    init(build: Int, page: URL) {
        self.build = build
        self.page = page
    }

    /// Reads GitHub's answer. `nil` for anything this app didn't expect, so
    /// that nothing but a number ever reaches the update script.
    init?(json: Data) {
        struct Answer: Decodable {
            var tag_name: String
            var html_url: URL
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: json),
              answer.tag_name.hasPrefix("build-"),
              let build = Int(answer.tag_name.dropFirst("build-".count)), build > 0,
              answer.tag_name == "build-\(build)",
              answer.html_url.scheme == "https", answer.html_url.host() == "github.com" else { return nil }
        self.init(build: build, page: answer.html_url)
    }
}

/// Finds new versions on GitHub and installs them.
///
/// CI publishes a finished app with every version, and `get.sh` downloads it,
/// compares its checksum and puts it in place. A copy that someone built
/// from the source stays one: its update fetches the new source and builds it
/// with the same signing settings, which needs Xcode.
///
/// A check is a plain request to GitHub's public API without any identifier.
@MainActor
@Observable
final class UpdateController {
    enum Phase: Equatable {
        case idle, checking, downloading, building, installing
        /// GitHub couldn't be reached.
        case checkFailed
        /// Building failed. The installed copy is untouched.
        case installFailed

        var isBusy: Bool {
            switch self {
            case .checking, .downloading, .building, .installing: true
            case .idle, .checkFailed, .installFailed: false
            }
        }
    }

    /// The copy of the app that would be replaced.
    struct Installation: Sendable {
        /// As `TokenLensUpdates` in the property list says.
        enum Method: String, Sendable {
            case download, source

            var script: String { self == .download ? "get" : "update" }

            func arguments(for release: AppRelease, replacing app: URL) -> [String] {
                switch self {
                case .download: ["--tag", release.tag, "--replace", app.path, "--from-app"]
                case .source: [release.tag, app.path]
                }
            }
        }

        var app: URL
        var build: Int
        var method: Method
        var script: URL

        /// `nil` for a copy in Xcode's build folder and in unit tests.
        init?(bundle: Bundle, defaults: UserDefaults) {
            let app = bundle.bundleURL.resolvingSymlinksInPath().standardizedFileURL
            guard !defaults.bool(forKey: "UsageNowTesting"),
                  WidgetInstallation.isInstalledApp(app, homeDirectory: FileManager.default.homeDirectoryForCurrentUser),
                  let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap({ Int($0) }),
                  let updates = bundle.object(forInfoDictionaryKey: "TokenLensUpdates") as? String,
                  let method = Method(rawValue: updates),
                  let script = bundle.url(forResource: method.script, withExtension: "sh") else { return nil }
            self.init(app: app, build: build, method: method, script: script)
        }

        init(app: URL, build: Int, method: Method, script: URL) {
            self.app = app
            self.build = build
            self.method = method
            self.script = script
        }
    }

    static let latest = URL(string: "https://api.github.com/repos/emirarslanoglu/token-lens/releases/latest")!
    static let log = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Token Lens/update.log")
    static let checkInterval: TimeInterval = 24 * 3600

    private enum Key {
        static let checks = "updates.checksAutomatically"
        static let installs = "updates.installsAutomatically"
        static let lastCheck = "updates.lastCheckedAt"
        static let failedBuild = "updates.failedBuild"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let installation: Installation?
    @ObservationIgnored private let transport: any HTTPTransport
    @ObservationIgnored private let findXcode: @MainActor () async -> Bool
    @ObservationIgnored private let run: @MainActor (Installation, AppRelease, @escaping @MainActor (String) -> Void) async -> Bool
    @ObservationIgnored private var schedule: Task<Void, Never>?

    private(set) var phase: Phase = .idle
    /// Newer than this copy.
    private(set) var available: AppRelease?
    private(set) var lastCheckedAt: Date?
    /// Whether this Mac can build the source. Known after the first check.
    private(set) var hasXcode = true

    var checksAutomatically: Bool {
        didSet { defaults.set(checksAutomatically, forKey: Key.checks) }
    }

    /// Builds and installs a new version as soon as it is found.
    var installsAutomatically: Bool {
        didSet {
            defaults.set(installsAutomatically, forKey: Key.installs)
            if installsAutomatically { Task { await installFoundUpdate() } }
        }
    }

    /// False for copies that run from Xcode's build folder.
    var isSupported: Bool { installation != nil }
    var buildsFromSource: Bool { installation?.method == .source }
    var needsXcode: Bool { buildsFromSource && !hasXcode }
    var canCheckForUpdates: Bool { isSupported && !phase.isBusy }
    var canInstall: Bool { available != nil && !needsXcode && !phase.isBusy }

    init(
        defaults: UserDefaults = .standard,
        installation: Installation? = nil,
        available: AppRelease? = nil,
        transport: any HTTPTransport = URLSessionTransport.ephemeral(timeout: 20),
        findXcode: @escaping @MainActor () async -> Bool = UpdateRunner.findXcode,
        run: @escaping @MainActor (Installation, AppRelease, @escaping @MainActor (String) -> Void) async -> Bool = UpdateRunner.run
    ) {
        self.defaults = defaults
        self.installation = installation ?? Installation(bundle: .main, defaults: defaults)
        self.available = available
        self.transport = transport
        self.findXcode = findXcode
        self.run = run
        checksAutomatically = defaults.object(forKey: Key.checks) as? Bool ?? true
        installsAutomatically = defaults.bool(forKey: Key.installs)
        lastCheckedAt = defaults.object(forKey: Key.lastCheck) as? Date
    }

    /// Checks at launch and once a day after that. Asks hourly whether a day
    /// has passed, because a Mac that sleeps would stretch one long wait.
    func start() {
        guard isSupported, schedule == nil else { return }
        schedule = Task { [weak self] in
            // The first reading of the sessions goes first.
            try? await Task.sleep(for: .seconds(60), tolerance: .seconds(30))
            var isLaunch = true
            while !Task.isCancelled {
                await self?.checkIfDue(isLaunch: isLaunch)
                isLaunch = false
                try? await Task.sleep(for: .seconds(3600), tolerance: .seconds(600))
            }
        }
    }

    /// The version found by an earlier launch isn't remembered, so the first
    /// check after a launch doesn't wait for a day to pass.
    func checkIfDue(isLaunch: Bool = false, now: Date = .now) async {
        guard checksAutomatically, isLaunch || now.timeIntervalSince(lastCheckedAt ?? .distantPast) >= Self.checkInterval else { return }
        await check(now: now)
        await installFoundUpdate()
    }

    func check(now: Date = .now) async {
        guard let installation, canCheckForUpdates else { return }
        phase = .checking
        if buildsFromSource { hasXcode = await findXcode() }
        var request = URLRequest(url: Self.latest)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TokenLens", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await transport.send(request),
              // 404 means that nothing has been published yet.
              response.statusCode == 200 || response.statusCode == 404 else {
            phase = .checkFailed
            return
        }
        let release = response.statusCode == 200 ? AppRelease(json: data) : nil
        available = release.flatMap { $0.build > installation.build ? $0 : nil }
        lastCheckedAt = now
        defaults.set(now, forKey: Key.lastCheck)
        phase = .idle
    }

    /// Doesn't repeat a build that failed: only the person can ask for that.
    private func installFoundUpdate() async {
        guard installsAutomatically, let available, available.build != defaults.integer(forKey: Key.failedBuild) else { return }
        await install()
    }

    /// Fetches the new version. When it is ready the script says so, the app
    /// quits, and the script puts the new copy in its place and opens it.
    func install() async {
        guard let installation, let release = available, canInstall else { return }
        phase = .downloading
        let succeeded = await run(installation, release) { [weak self] line in self?.follow(line) }
        guard !succeeded else { return }
        defaults.set(release.build, forKey: Key.failedBuild)
        phase = .installFailed
    }

    /// One line the script printed.
    func follow(_ line: String) {
        switch line {
        case "STEP build": phase = .building
        case "STEP install": phase = .installing
        default: break
        }
    }

    /// What Settings says beside the buttons.
    var status: LocalizedStringResource {
        switch phase {
        case .checking: return "Checking for updates…"
        case .downloading: return "Downloading the update…"
        case .building: return "Building the update. This takes a few minutes…"
        case .installing: return "Installing the update…"
        case .checkFailed: return "GitHub couldn’t be reached. Try again later."
        case .installFailed: return "The update didn’t work. Your current version is unchanged."
        case .idle: break
        }
        if let available { return "Build \(String(available.build)) is available" }
        guard isSupported, let lastCheckedAt else { return "Not checked yet" }
        return "Last checked \(lastCheckedAt.formatted(.relative(presentation: .named).locale(AppLocale.current)))"
    }
}

/// Runs the script, which goes on after the app has quit.
@MainActor enum UpdateRunner {
    /// Looks for Xcode without starting a tool: on a Mac without developer
    /// tools, macOS would answer that with an offer to install them.
    static func findXcode() async -> Bool {
        let link = "/var/db/xcode_select_link"
        let chosen = try? FileManager.default.destinationOfSymbolicLink(atPath: link)
        return [chosen, "/Applications/Xcode.app/Contents/Developer"].compactMap { $0 }
            .contains { FileManager.default.isExecutableFile(atPath: $0 + "/usr/bin/xcodebuild") }
    }

    /// Returns only when something went wrong, or `true` once the app is
    /// about to quit.
    static func run(_ installation: UpdateController.Installation, _ release: AppRelease,
                    report: @escaping @MainActor (String) -> Void) async -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/bash")
        // Arguments, never spliced into the script.
        process.arguments = [installation.script.path] + installation.method.arguments(for: release, replacing: installation.app)
        let output = Pipe()
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            Log.app.error("Couldn’t start the update")
            return false
        }
        do {
            for try await line in output.fileHandleForReading.bytes.lines {
                report(line)
                if line == "READY" {
                    NSApplication.shared.terminate(nil)
                    return true
                }
            }
        } catch {}
        return false
    }
}
