import AppKit
import Foundation
import SwiftUI

/// Verification suite for the Tessera-style Settings redesign:
/// grouped sidebar IA, Hybrid Dynamic Smart Search (multi-word, synonyms,
/// fuzzy typo tolerance, instant jump + highlight), and per-page Restore Defaults.
enum SettingsRedesignChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Sidebar groups partition all seventeen Settings pages cleanly with non-empty subtitles",
         sidebarGroupsAndSubtitles),
        ("SettingsSearchEngine handles multi-word, synonym, typo-tolerant and help-prose queries cleanly",
         smartSearchRankingAndFuzzy),
        ("Restore Defaults resets each configurable Settings page without touching user data, and SettingsView lays out",
         restoreDefaultsAndTesseraLayout),
    ]

    private static func sidebarGroupsAndSubtitles() -> [String] {
        var problems: [String] = []
        let grouped = SettingsSidebarGroup.allCases.flatMap(\.pages)
        expect(grouped == SettingsPage.allCases,
               "sidebar groups must list every SettingsPage once in order", &problems)
        expect(SettingsSidebarGroup.allCases.map(\.title) == ["App", "Focus", "Intelligence", "Presentation", "Daybook"],
               "five sidebar groups appear in clean order", &problems)
        for page in SettingsPage.allCases {
            expect(!page.title.isEmpty && !page.subtitle.isEmpty && !page.symbol.isEmpty,
                   "\(page.rawValue) must declare title, subtitle and symbol", &problems)
            expect(!page.sections.isEmpty, "\(page.title) must own at least one section", &problems)
            for section in page.sections {
                expect(SettingsPage(section: section) == page,
                       "\(section) round-trips back to \(page.title)", &problems)
            }
        }
        return problems
    }

    private static func smartSearchRankingAndFuzzy() -> [String] {
        var problems: [String] = []

        // Multi-word & synonym queries in natural language order.
        let naturalQueries: [(String, SettingsPage)] = [
            ("dark mode", .appearance),
            ("light theme", .appearance),
            ("font bigger", .appearance),
            ("mouse haptic", .haptics),
            ("mx master vibration", .haptics),
            ("claude approval", .aiAgents),
            ("opencode waiting", .aiAgents),
            ("codex hooks", .aiAgents),
            ("icloud backup", .privacy),
            ("browser tabs", .privacy),
            ("break sound", .breaks),
            ("20-20-20", .breaks),
            ("global hotkey", .keyboard),
            ("menu bar time", .general),
            ("daily update", .updates),
            ("cloud handoff", .labs),
        ]
        for (query, expectedPage) in naturalQueries {
            let hits = SettingsSearchEngine.search(query)
            expect(hits.first?.entry.page == expectedPage,
                   "smart search \"\(query)\" should rank \(expectedPage.title) first, got \(hits.prefix(3).map { $0.entry.page.title })",
                   &problems)
        }

        // Typo tolerance (edit distance 1 on 4+ character tokens).
        let typos: [(String, SettingsPage)] = [
            ("appearence", .appearance),
            ("haptcs", .haptics),
            ("keybord", .keyboard),
            ("pomodro", .pomodoro),
            ("claud", .aiAgents),
        ]
        for (query, expectedPage) in typos {
            let hits = SettingsSearchEngine.search(query)
            expect(hits.first?.entry.page == expectedPage,
                   "typo query \"\(query)\" should still find \(expectedPage.title), got \(hits.prefix(3).map { $0.entry.page.title })",
                   &problems)
        }

        // Unmatched gibberish returns empty cleanly.
        expect(SettingsSearchEngine.search("zzzzqxjkl").isEmpty,
               "nonsense query returns no matches", &problems)

        // Exact jump sets section, clears query, and populates highlightedSettingsPanel.
        MainActor.assumeIsolated {
            let nav = MainWindowModel(opening: .story)
            nav.settingsQuery = "dark mode"
            if let hit = SettingsSearchEngine.search("dark mode").first {
                nav.jumpToSettingsPanel(section: hit.entry.section, panelTitle: hit.entry.panelTitle)
                expect(nav.settingsSection == .appearance
                       && nav.settingsQuery.isEmpty
                       && nav.highlightedSettingsPanel == "Interface",
                       "jumping from search opens Appearance, clears query and highlights Interface", &problems)
            }
        }
        return problems
    }

    private static func restoreDefaultsAndTesseraLayout() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-settings-redesign-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let store = PersistenceStore(defaults: defaults)
            let settings = SettingsModel(store: store, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })

            // Mutate across pages and verify targeted per-page Restore Defaults.
            settings.appearancePreference = .dark
            settings.interfaceDensity = .compact
            settings.interfaceZoom = 1.4
            settings.dailyGoal = 8 * 3_600
            settings.hapticStrength = .strong
            settings.hapticStyle = .longRoll
            settings.idlePauseThreshold = 1_800
            settings.showsTimelineLabels = false
            settings.quietFold = 8
            settings.agentQuietPolicy = .ignore
            settings.askPlacement = .panel
            settings.offersHandOff = true
            let customRule = ActivityRule(name: "Design", workType: .deepWork,
                                          bundleIDs: ["com.figma.Desktop"], startAfter: 180)
            settings.saveActivityRule(customRule)
            settings.activityRuleAutomationEnabled = true

            // Restoring Appearance resets Appearance only — leaves Daily goal untouched!
            settings.restoreDefaults(for: SettingsPage.appearance.sections)
            expect(settings.appearancePreference == .system
                   && settings.interfaceDensity == .comfortable
                   && abs(settings.interfaceZoom - 1.0) < 0.01
                   && settings.dailyGoal == 8 * 3_600,
                   "Restore Defaults on Appearance resets theme/density/zoom without touching Sessions", &problems)

            // Restoring Automation resets switches without deleting saved rules.
            settings.restoreDefaults(for: SettingsPage.automation.sections)
            expect(!settings.activityRuleAutomationEnabled && settings.activityRules.count == 1,
                   "Restore Defaults on Automation preserves user-created activity rules", &problems)

            // Restoring remaining configurable pages returns exact canonical defaults.
            for page in SettingsPage.allCases where page.supportsRestoreDefaults {
                settings.restoreDefaults(for: page.sections)
            }
            expect(settings.dailyGoal == FocusConstants.defaultDailyGoal
                   && settings.hapticStrength == HapticProfile.standard.strength
                   && settings.hapticStyle == HapticProfile.standard.style
                   && settings.idlePauseThreshold == FocusConstants.idlePauseThreshold
                   && settings.showsTimelineLabels
                   && settings.quietFold == FocusConstants.defaultQuietFold
                   && settings.agentQuietPolicy == .trackSeparately
                   && settings.askPlacement == .sheet
                   && !settings.offersHandOff,
                   "Restore Defaults resets every configurable page cleanly", &problems)

            // Render Tessera SettingsView in both normal and Hybrid Search modes,
            // and verify unified full-size titlebar chrome + centred search pill in a real NSWindow.
            let nav = MainWindowModel(opening: .story)
            for query in ["", "dark mode"] {
                nav.settingsQuery = query
                let host = NSHostingView(rootView: SettingsView(model: settings, navigation: nav, scrolls: false)
                    .frame(width: SettingsLayout.sheetWidth, height: SettingsLayout.sheetHeight))
                host.frame = NSRect(x: 0, y: 0, width: SettingsLayout.sheetWidth, height: SettingsLayout.sheetHeight)
                host.layoutSubtreeIfNeeded()
                expect(host.fittingSize.height > 0, "SettingsView failed layout for query '\(query)'", &problems)
            }

            // Real NSWindow check: Settings chrome must enable fullSizeContentView,
            // align the search field horizontally dead-centre and on the same top row
            // as the traffic lights (never pushed down to a second bar).
            let fixtureStore = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }
            let winNav = MainWindowModel(store: fixtureStore)
            let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 1_020, height: 720),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsWindowContent(
                settings: settings, navigation: winNav, store: fixtureStore))
            window.contentView?.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.15)
            expect(window.styleMask.contains(.fullSizeContentView)
                   && window.titleVisibility == .hidden
                   && window.titlebarAppearsTransparent,
                   "Settings window uses fullSizeContentView hidden transparent titlebar", &problems)
            if let root = window.contentView,
               let field = findTextField(in: root) {
                let frameInWindow = field.convert(field.bounds, to: nil)
                let windowMidX = window.frame.width / 2
                let fieldMidX = frameInWindow.midX
                expect(abs(fieldMidX - windowMidX) <= 24,
                       "Search field should be centred horizontally (midX=\(fieldMidX), windowMidX=\(windowMidX))",
                       &problems)
                let distanceFromTop = window.frame.height - frameInWindow.midY
                expect(distanceFromTop <= 30,
                       "Search field should sit in the unified top titlebar row (distanceFromTop=\(distanceFromTop))",
                       &problems)
            } else {
                problems.append("Could not find Settings search NSTextField in window hierarchy")
            }
            return problems
        }
    }

    private static func findTextField(in view: NSView) -> NSTextField? {
        if let tf = view as? NSTextField, tf.isEditable { return tf }
        for child in view.subviews {
            if let found = findTextField(in: child) { return found }
        }
        return nil
    }
}
