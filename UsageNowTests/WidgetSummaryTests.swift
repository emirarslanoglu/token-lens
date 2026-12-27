import AppKit
import Foundation
import SwiftUI
import Testing
@testable import UsageNow

struct WidgetSummaryTests {
    private let now = TestDates.noon

    private func provider(_ id: ProviderID, _ used: [(UsageWindowKind, Double)] = [], tokens: Int64? = nil,
                          days: [Double]? = nil, peak: Int64? = nil) -> WidgetProviderSnapshot {
        WidgetProviderSnapshot(
            provider: id,
            windows: used.map { UsageWindow(kind: $0.0, usage: UsagePercentage(percent: $0.1), resetsAt: now.addingTimeInterval(3_600)) },
            tokensToday: tokens, recentDays: days, recentPeakTokens: peak, updatedAt: now
        )
    }

    private func snapshot(_ providers: [WidgetProviderSnapshot]) -> WidgetSnapshot {
        WidgetSnapshot(generatedAt: now, state: .providers(providers))
    }

    @Test func everyProviderGetsARowBeforeAnyGetsTwo() {
        let data = snapshot([
            provider(.codex, [(.fiveHour, 10), (.weekly, 80)]),
            provider(.claudeCode, [(.fiveHour, 90), (.weekly, 70)]),
        ])
        #expect(data.rows(fitting: 2).map(\.window?.kind) == [.weekly, .fiveHour])
        // The spare slot goes to the tightest limit left, in display order.
        let three = data.rows(fitting: 3)
        #expect(three.map(\.provider.provider) == [.codex, .claudeCode, .claudeCode])
        #expect(three.map(\.window?.kind) == [.weekly, .fiveHour, .weekly])
        #expect(Set(data.rows(fitting: 4).map(\.id)).count == 4)
    }

    @Test func aProviderWithoutAPercentageNeverGetsAGauge() {
        var expired = provider(.windsurf, [(.weekly, 40)])
        expired.windows[0].usage = nil
        let data = snapshot([provider(.codex, [(.weekly, 20)]), provider(.claudeCode, tokens: 5), expired])
        #expect(data.rows(fitting: 3, limitsOnly: true).map(\.provider.provider) == [.codex])
        let rows = data.rows(fitting: 4)
        #expect(rows.map(\.provider.provider) == [.codex, .claudeCode, .windsurf])
        #expect(rows.map { $0.window == nil } == [false, true, true])
    }

    @Test func totalsAddTokensAndNothingElse() {
        var credits = provider(.kiro)
        credits.creditsToday = 12
        #expect(snapshot([provider(.codex, tokens: 30), provider(.claudeCode, tokens: 12), credits]).tokensToday == 42)
        #expect(snapshot([credits]).tokensToday == nil)
    }

    @Test func daysAreAddedOnOneScale() throws {
        var small = [Double](repeating: 0, count: 14), large = small
        small[13] = 1
        large[12] = 1
        large[13] = 0.5
        let days = try #require(snapshot([
            provider(.codex, days: small, peak: 100), provider(.claudeCode, days: large, peak: 1_000),
        ]).recentDays)
        #expect(days.count == 14)
        #expect(days[12] == 1)
        #expect(abs(days[13] - 0.6) < 0.001)
        // Shares without a scale can't be added to another provider's.
        #expect(snapshot([provider(.codex, days: small), provider(.claudeCode, days: large)]).recentDays == nil)
        #expect(snapshot([provider(.codex, days: small)]).recentDays == small)
    }

    @Test func aNewDayClearsTheScaleWithTheDays() {
        let old = snapshot([provider(.codex, tokens: 5, days: [1], peak: 5)]).asOf(now.addingTimeInterval(2 * 86_400))
        #expect(old.providers.first?.recentPeakTokens == nil)
        #expect(old.recentDays == nil && old.tokensToday == nil)
    }
}

/// Every size with one to four providers, with and without percentages.
@MainActor
struct WidgetSummaryLayoutTests {
    private let now = Date.now
    private static let days: [Double] = [0.4, 0.62, 0, 0, 0.55, 0.8, 0.47, 0.71, 0.3, 0, 0.66, 1, 0.58, 0.52]

    private func cases() -> [(String, WidgetSnapshot)] {
        func window(_ kind: UsageWindowKind, _ used: Double, _ hours: Double, scope: String? = nil) -> UsageWindow {
            UsageWindow(kind: kind, scope: scope, usage: UsagePercentage(percent: used), resetsAt: now.addingTimeInterval(hours * 3_600 + 90))
        }
        func provider(_ id: ProviderID, _ windows: [UsageWindow], _ tokens: Int64?, account: String? = nil) -> WidgetProviderSnapshot {
            WidgetProviderSnapshot(provider: id, accountName: account, windows: windows, tokensToday: tokens,
                                   recentDays: tokens == nil ? nil : Self.days, recentPeakTokens: tokens, updatedAt: now)
        }
        let claude = provider(.claudeCode, [window(.fiveHour, 89, 1), window(.weekly, 34, 72)], 24_100_000)
        let codex = provider(.codex, [window(.weekly, 43, 96)], 12_800_000)
        let bare = provider(.claudeCode, [], 24_100_000)
        let gemini = provider(.gemini, [], 1_200_000)
        let antigravity = provider(.antigravity, [window(.weekly, 97, 30, scope: "Gemini"), window(.fiveHour, 12, 2, scope: "Gemini")], 3_400_000, account: "Studio")
        let cursor = provider(.cursor, [window(.monthly, 61, 300)], nil)
        func make(_ providers: [WidgetProviderSnapshot]) -> WidgetSnapshot { WidgetSnapshot(generatedAt: now, state: .providers(providers)) }
        var stale = make([claude, codex])
        stale.state = .providers([claude, codex].map { var old = $0; old.updatedAt = now.addingTimeInterval(-1_500); return old })
        var noChart = make([claude, codex])
        noChart.state = .providers([claude, codex].map { var plain = $0; plain.recentDays = nil; return plain })
        return [
            ("no-chart", noChart), ("1-limit", make([claude])), ("1-tokens", make([bare])), ("2", make([claude, codex])),
            ("2-mixed", make([bare, codex])), ("2-tokens", make([bare, gemini])), ("2-stale", stale),
            ("3", make([claude, codex, antigravity])), ("4", make([claude, codex, antigravity, gemini])),
            ("limits-only", make([cursor])), ("2-limits-only", make([cursor, provider(.copilot, [window(.monthly, 20, 200)], nil)])), ("nothing", make([provider(.cursor, [], nil), provider(.copilot, [], nil)])),
        ]
    }

    private func view(_ snapshot: WidgetSnapshot, _ size: String) -> AnyView {
        switch size {
        case "small": AnyView(SmallUsageWidgetView(snapshot: snapshot, now: now))
        case "medium": AnyView(MediumUsageWidgetView(snapshot: snapshot, now: now))
        default: AnyView(LargeUsageWidgetView(snapshot: snapshot, now: now))
        }
    }

    /// The smallest sizes macOS uses, without the 16 pt margins.
    private let sizes: [(String, CGFloat, CGFloat)] = [("small", 126, 126), ("medium", 297, 126), ("large", 297, 313)]

    @Test func everySizeFitsEveryLanguage() {
        for language in AppLanguage.allCases where language != .system {
            for (name, data) in cases() {
                for (size, width, height) in sizes {
                    let host = NSHostingView(rootView: view(data, size).appLanguage(language)
                        .frame(width: width).fixedSize(horizontal: false, vertical: true))
                    #expect(host.fittingSize.height <= height, "\(language) \(size) \(name) needs \(host.fittingSize.height) pt")
                }
            }
        }
    }

    @Test func renderExamples() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "build/Previews/widget", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for language in [AppLanguage.en, .tr, .de] {
            for theme in [NSAppearance.Name.aqua, .darkAqua] {
                // The usual size on a Mac: 170, 364 × 170 and 364 × 382 with margins.
                for (size, width, height) in [("small", 138.0, 138.0), ("medium", 332, 138), ("large", 332, 350)] {
                    let columns = size == "small" ? 5 : 2
                    let all = cases()
                    let sheet = Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                        ForEach(0..<(all.count + columns - 1) / columns, id: \.self) { line in
                            GridRow {
                                ForEach(Array(all[(line * columns)..<min(all.count, (line + 1) * columns)]), id: \.0) { item in
                                    view(item.1, size)
                                        .frame(width: width, height: height)
                                        .padding(16)
                                        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 22))
                                }
                            }
                        }
                    }
                    .padding(12)
                    .background(.gray)
                    .appLanguage(language)
                    let rows = CGFloat((all.count + columns - 1) / columns)
                    try renderOffscreen(sheet, width: CGFloat(columns) * (width + 44) + 12, height: rows * (height + 44) + 12, appearance: theme,
                                        to: folder.appending(path: "\(size)-\(language.rawValue)-\(theme == .aqua ? "light" : "dark").png"))
                }
            }
        }
    }
}
