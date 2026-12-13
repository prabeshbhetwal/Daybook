import AppKit
import Foundation
import SwiftUI

/// Regression checks for:
/// 1. Browsers and `.research` overrides never anchoring noisy `-> Browsing & research` suggestions.
/// 2. Persisted dismissal of learned App Category suggestions across reloads.
/// 3. Industry-standard Settings sidebar placement (Appearance after General, Permissions with Privacy)
///    and clean layout of the visual Appearance page across zoom levels.
/// 4. Settings typography hierarchy and natural-width `RowMenu` sizing.
enum SettingsPolishAndSigningChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Pinned browsers and Browsing & research overrides never anchor bogus co-usage suggestions",
         browsersAndResearchNeverAnchorSuggestions),
        ("Dismissed App Category suggestions persist across reloads and clear cleanly on reset",
         dismissedAppCategorySuggestionsPersist),
        ("Sidebar places Appearance after General and visual Appearance cards lay out across zooms",
         sidebarOrderAndVisualAppearanceLayout),
        ("Settings typography hierarchy holds and RowMenu sizes short values naturally narrower than long ones",
         settingsTypographyAndNaturalMenuWidths),
    ]

    private static func browsersAndResearchNeverAnchorSuggestions() -> [String] {
        var problems: [String] = []
        let now = SelfTest.anchoredNow()
        let t0 = now.addingTimeInterval(-6 * 86_400)
        var sessions: [SessionRecord] = []
        var usage: [AppUsageSession] = []

        // 6 sessions where Dia (browser) and a custom Search helper are pinned to
        // Browsing & research and sit open alongside Claude, ChatGPT, and a custom app.
        for index in 0..<6 {
            let start = t0.addingTimeInterval(TimeInterval(index * 86_400))
            let end = start.addingTimeInterval(25 * 60)
            sessions.append(SessionRecord(name: "Session \(index)", workType: .deepWork,
                                          start: start, end: end, workSeconds: 25 * 60))
            usage.append(AppUsageSession(bundleID: "company.thebrowser.dia", appName: "Dia",
                                         start: start, end: start.addingTimeInterval(12 * 60),
                                         endReason: .appSwitch))
            usage.append(AppUsageSession(bundleID: "com.officecommun.search", appName: "Search",
                                         start: start.addingTimeInterval(12 * 60),
                                         end: start.addingTimeInterval(18 * 60),
                                         endReason: .appSwitch))
            usage.append(AppUsageSession(bundleID: "com.anthropic.claudefordesktop", appName: "Claude",
                                         start: start.addingTimeInterval(18 * 60),
                                         end: start.addingTimeInterval(22 * 60),
                                         endReason: .appSwitch))
            usage.append(AppUsageSession(bundleID: "com.example.customtool", appName: "CustomTool",
                                         start: start.addingTimeInterval(22 * 60),
                                         end: end,
                                         endReason: .appSwitch))
        }

        let overrides = [
            "company.thebrowser.dia": AppPurpose.research.rawValue,
            "com.officecommun.search": AppPurpose.research.rawValue,
        ]
        let suggestions = AppCategoryLearner.suggestions(sessions: sessions, usage: usage,
                                                         overrides: overrides, now: now)
        let bogusResearch = suggestions.filter { $0.suggestedPurpose == .research }
        expect(bogusResearch.isEmpty,
               "pinned browser/research overrides must not trigger Browsing & research suggestions, got \(bogusResearch.map(\.appName))",
               &problems)

        // Specialist non-browser overrides (e.g. a custom coding tool pinned to Coding)
        // still work as legitimate anchors for multi-purpose AI assistants.
        var codingSessions: [SessionRecord] = []
        var codingUsage: [AppUsageSession] = []
        for index in 0..<4 {
            let start = t0.addingTimeInterval(TimeInterval(index * 86_400))
            let end = start.addingTimeInterval(20 * 60)
            codingSessions.append(SessionRecord(name: "Code \(index)", workType: .deepWork,
                                                start: start, end: end, workSeconds: 20 * 60))
            codingUsage.append(AppUsageSession(bundleID: "com.example.myide", appName: "MyIDE",
                                               start: start, end: start.addingTimeInterval(14 * 60),
                                               endReason: .appSwitch))
            codingUsage.append(AppUsageSession(bundleID: "com.openai.chat", appName: "ChatGPT",
                                               start: start.addingTimeInterval(14 * 60),
                                               end: end, endReason: .appSwitch))
        }
        let codingLearned = AppCategoryLearner.suggestions(
            sessions: codingSessions,
            usage: codingUsage,
            overrides: ["com.example.myide": AppPurpose.coding.rawValue],
            now: now)
        expect(codingLearned.contains { $0.id == "com.openai.chat" && $0.suggestedPurpose == .coding },
               "specialist non-browser override should still teach ChatGPT -> Coding, got \(codingLearned)",
               &problems)
        return problems
    }

    private static func dismissedAppCategorySuggestionsPersist() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-dismissed-suggestions-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let model = SettingsModel(store: persistence, isTrackingEnabled: true,
                                      onChange: {}, onTrackingChanged: { _ in })

            model.dismissAppCategorySuggestion(bundleID: "COM.OPENAI.CHAT")
            model.dismissAppCategorySuggestions(["com.anthropic.claudefordesktop", "com.example.App"])

            let reloaded = SettingsModel(store: PersistenceStore(defaults: defaults), isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            expect(reloaded.dismissedAppCategorySuggestions == [
                "com.anthropic.claudefordesktop", "com.example.app", "com.openai.chat"
            ], "dismissed suggestions did not persist normalised across reload: \(reloaded.dismissedAppCategorySuggestions)", &problems)

            let raw = [
                AppCategorySuggestion(bundleID: "com.openai.chat", appName: "ChatGPT",
                                      currentPurpose: .writingAI, suggestedPurpose: .coding,
                                      source: .coUsagePattern, confidence: 0.9, sessionCount: 4,
                                      reason: "Used alongside Terminal in 4 sessions"),
                AppCategorySuggestion(bundleID: "com.example.keep", appName: "KeepMe",
                                      currentPurpose: .utility, suggestedPurpose: .design,
                                      source: .coUsagePattern, confidence: 0.85, sessionCount: 4,
                                      reason: "Used alongside Figma in 4 sessions"),
            ]
            let visible = AppCategoriesView.visibleSuggestions(raw, overrides: [:],
                                                               dismissed: reloaded.dismissedAppCategorySuggestions)
            expect(visible.map(\.id) == ["com.example.keep"],
                   "persisted dismissal should hide ChatGPT and keep KeepMe, got \(visible.map(\.id))", &problems)

            persistence.removeAll()
            expect(persistence.dismissedAppCategorySuggestions.isEmpty,
                   "removeAll must clear dismissed App Category suggestions", &problems)
            return problems
        }
    }

    private static func sidebarOrderAndVisualAppearanceLayout() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            expect(SettingsSidebarGroup.app.pages.prefix(2) == [.general, .appearance],
                   "Appearance must sit immediately after General in the App sidebar group", &problems)
            expect(SettingsSidebarGroup.daybook.pages == [.permissions, .privacy, .about],
                   "Permissions must sit right beside Privacy & Data in Daybook", &problems)

            let suite = "fc-selftest-visual-appearance-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let model = SettingsModel(store: PersistenceStore(defaults: defaults), isTrackingEnabled: true,
                                      onChange: {}, onTrackingChanged: { _ in })

            for percent in [90, 100, 140] {
                InterfaceZoomChecks.withZoom(percent) {
                    let view = SettingsGroups(model: model, section: .appearance)
                        .frame(width: SettingsLayout.detailMeasure)
                    let host = NSHostingView(rootView: view)
                    let size = host.fittingSize
                    expect(size.width <= SettingsLayout.detailMeasure + 1 && size.height > 200,
                           "visual Appearance page layout failed at \(percent)% zoom: \(size)", &problems)
                }
            }
            return problems
        }
    }

    private static func settingsTypographyAndNaturalMenuWidths() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            expect(Tokens.Typography.Role.settingsHeading.baseSize >= Tokens.Typography.Role.settingsRow.baseSize,
                   "Settings section heading must not be smaller than Settings row titles", &problems)
            expect(Tokens.Typography.Role.meta.baseSize > Tokens.Typography.Role.caption.baseSize,
                   "Settings metadata text must sit above 10pt caption for clarity at 90% zoom", &problems)

            var shortSelection = "4h"
            var longSelection = "While the window is open"
            let shortMenu = RowMenu("Daily goal",
                                    selection: Binding(get: { shortSelection }, set: { shortSelection = $0 }),
                                    options: ["4h", "6h"]) { $0 }
            let longMenu = RowMenu("Dock icon",
                                   selection: Binding(get: { longSelection }, set: { longSelection = $0 }),
                                   options: ["While the window is open", "Always"]) { $0 }

            let shortWidth = NSHostingView(rootView: shortMenu).fittingSize.width
            let longWidth = NSHostingView(rootView: longMenu).fittingSize.width
            expect(shortWidth < longWidth - 20,
                   "short RowMenu (\(shortWidth)pt) should size naturally narrower than long RowMenu (\(longWidth)pt)",
                   &problems)
            return problems
        }
    }
}
