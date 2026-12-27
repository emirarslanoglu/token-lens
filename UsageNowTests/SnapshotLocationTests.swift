import Foundation
import Testing

@testable import UsageNow

struct SnapshotLocationTests {
    private let home = URL(filePath: "/Users/example", directoryHint: .isDirectory)

    @Test(arguments: [("ABCDE12345.group.example", true), ("group.io.github.emirarslanoglu.TokenLens", false),
                      (".group.example", false), ("", false)])
    func onlyATeamsGroupIsAnAppGroup(group: String, hasTeam: Bool) {
        #expect(SnapshotLocation.hasTeam(group) == hasTeam)
    }

    @Test func buildsWithoutATeamShareAFolder() {
        #expect(SnapshotLocation.folder(group: "ABCDE12345.group.example.Debug", home: home).path
            == "/Users/example/Library/Group Containers/ABCDE12345.group.example.Debug")
        #expect(SnapshotLocation.folder(group: "group.example", home: home).path
            == "/Users/example/Library/Application Support/Token Lens/Widget")
        #expect(SnapshotLocation.folder(group: "group.example.Debug", home: home).path
            == "/Users/example/Library/Application Support/Token Lens/Widget.Debug")
    }

    /// The widget can only read what its entitlement names.
    @Test func theEntitlementNamesTheSameFolder() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Config/UsageNowWidgetStandalone.entitlements")
        let plist = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        #expect(plist["com.apple.security.app-sandbox"] as? Bool == true)
        let key = "com.apple.security.temporary-exception.files.home-relative-path.read-only"
        let paths = try #require(plist[key] as? [String])
        #expect(paths.map { $0.replacing("$(USAGENOW_BUILD_SUFFIX)", with: ".Debug") }
            == [SnapshotLocation.folder(group: "group.example.Debug", home: URL(filePath: "/")).path + "/"])
    }
}
