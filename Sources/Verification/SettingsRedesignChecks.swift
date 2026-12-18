import AppKit
import Foundation
import SwiftUI

/// Verification suite for the Tessera-style Settings redesign:
/// grouped sidebar IA, Hybrid Dynamic Smart Search (multi-word, synonyms,
/// fuzzy typo tolerance, instant jump + highlight), and per-page Restore Defaults.
enum SettingsRedesignChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Sidebar groups partition all sixteen Settings pages cleanly with non-empty subtitles",
         sidebarGroupsAndSubtitles),
        ("SettingsSearchEngine handles multi-word, synonym, typo-tolerant and help-prose queries cleanly",
         smartSearchRankingAndFuzzy),
        ("Restore Defaults resets each configurable Settings page without touching user data, and SettingsView lays out",
         restoreDefaultsAndTesseraLayout),
        ("Product polish removes internal leaks, dev defaults, raw transport labels and stale guide terms",
         productPolishAuditInvariants),
    ]

    private static func sidebarGroupsAndSubtitles() -> [String] {
        var problems: [String] = []
        let grouped = SettingsSidebarGroup.allCases.flatMap(\.pages)
        expect(grouped == SettingsPage.allCases,
               "sidebar groups must list every SettingsPage once in order", &problems)
        expect(SettingsSidebarGroup.allCases.map(\.title) == ["App", "Focus", "Intelligence", "Daybook"],
               "four sidebar groups appear in clean industry-standard order", &problems)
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
        var naturalQueries: [(String, SettingsPage)] = [
            ("dark mode", .appearance),
            ("light theme", .appearance),
            ("font bigger", .appearance),
            ("icloud backup", .privacy),
            ("data folder", .privacy),
            ("break sound", .breaks),
            ("20-20-20", .breaks),
            ("global hotkey", .keyboard),
            ("menu bar time", .general),
            ("what's new", .about),
            ("copy diagnostics", .about),
            ("cloud handoff", .aiAgents),
        ]
        #if MAS_BUILD
        naturalQueries += [
            ("trackpad haptic", .haptics),
            ("privacy policy", .privacy),
        ]
        #else
        naturalQueries += [
            ("mouse haptic", .haptics),
            ("mx master vibration", .haptics),
            ("claude approval", .aiAgents),
            ("opencode waiting", .aiAgents),
            ("codex hooks", .aiAgents),
            ("daily update", .about),
        ]
        #endif
        for (query, expectedPage) in naturalQueries {
            let hits = SettingsSearchEngine.search(query)
            expect(hits.first?.entry.page == expectedPage,
                   "smart search \"\(query)\" should rank \(expectedPage.title) first, got \(hits.prefix(3).map { $0.entry.page.title })",
                   &problems)
        }
        expect(SettingsSearchEngine.search("browser tabs", siteSignalAvailable: false).isEmpty,
               "browser tabs search stays empty when Site signal is unavailable", &problems)
        #if !MAS_BUILD
        expect(SettingsSearchEngine.search("browser tabs", siteSignalAvailable: true).first?.entry.page == .privacy,
               "browser tabs search ranks Privacy & Data first when Site signal is available", &problems)
        #endif

        // Typo tolerance (edit distance 1 on 4+ character tokens).
        var typos: [(String, SettingsPage)] = [
            ("appearence", .appearance),
            ("haptcs", .haptics),
            ("keybord", .keyboard),
            ("pomodro", .pomodoro),
        ]
        #if !MAS_BUILD
        typos.append(("claud", .aiAgents))
        #endif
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

            // Render SettingsView in both expanded and collapsed icon-rail modes
            // across normal and Hybrid Search states, and verify unified full-size
            // titlebar chrome + centred search pill + scrollable rail in a real NSWindow.
            let nav = MainWindowModel(opening: .story)
            for collapsed in [false, true] {
                for query in ["", "dark mode"] {
                    nav.settingsQuery = query
                    let width = collapsed ? SettingsLayout.minimumWindowWidth : SettingsLayout.sheetWidth
                    let host = NSHostingView(rootView: SettingsView(model: settings,
                                                                    navigation: nav,
                                                                    scrolls: false,
                                                                    sidebarCollapsed: collapsed)
                        .frame(width: width, height: SettingsLayout.sheetHeight))
                    host.frame = NSRect(x: 0, y: 0, width: width, height: SettingsLayout.sheetHeight)
                    host.layoutSubtreeIfNeeded()
                    expect(host.fittingSize.height > 0,
                           "SettingsView failed layout for query '\(query)' (collapsed=\(collapsed))",
                           &problems)
                }
            }

            // Selecting a page through pageBinding clears active search and navigates cleanly.
            nav.settingsQuery = "dark mode"
            let bindingView = SettingsView(model: settings, navigation: nav, scrolls: false, sidebarCollapsed: true)
            let binding = bindingView.pageBinding(in: SettingsPage.allCases)
            binding.wrappedValue = .pomodoro
            expect(nav.settingsQuery.isEmpty && nav.settingsSection == .pomodoro,
                   "Selecting a page from the Settings sidebar clears search and activates that page", &problems)

            // Real NSWindow check (collapsed rail at minimum height): icon rail stays
            // mounted at sidebarRailWidth and scrolls vertically instead of hiding.
            let railWindow = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000,
                                    width: SettingsLayout.minimumWindowWidth,
                                    height: SettingsLayout.minimumWindowHeight),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false)
            railWindow.isReleasedWhenClosed = false
            defer { railWindow.close() }
            let railHost = NSHostingView(rootView: SettingsView(model: settings,
                                                                navigation: nav,
                                                                scrolls: true,
                                                                sidebarCollapsed: true))
            railHost.frame = NSRect(x: 0, y: 0,
                                    width: SettingsLayout.minimumWindowWidth,
                                    height: SettingsLayout.minimumWindowHeight)
            railWindow.contentView = railHost
            railHost.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.15)
            railHost.layoutSubtreeIfNeeded()
            let railScrolls = findScrollViews(in: railHost)
                .filter { $0.frame.width > 0 && $0.frame.width <= SettingsLayout.sidebarRailWidth + 2 }
            expect(!railScrolls.isEmpty,
                   "Collapsed Settings sidebar should keep a mounted icon-rail NSScrollView", &problems)
            if let railScroll = railScrolls.first {
                let docHeight = railScroll.documentView?.frame.height ?? 0
                expect(docHeight > railScroll.contentView.bounds.height,
                       "Collapsed icon rail should scroll at minimum window height (doc=\(docHeight), clip=\(railScroll.contentView.bounds.height))",
                       &problems)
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

    private static func productPolishAuditInvariants() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }

            // AskDaybookGuide never exposes internal framework or PR jargon.
            let privacyGuide = AskDaybookGuide.lookup(topic: "privacy updates ai", store: store)
            expect(!privacyGuide.text.contains("Sparkle") && !privacyGuide.text.contains("search rescue"),
                   "AskDaybookGuide privacy answer still leaked internal terms: \(privacyGuide.text)", &problems)
            #if MAS_BUILD
            expect(privacyGuide.text.contains("Two") || privacyGuide.text.contains("two optional"),
                   "AskDaybookGuide privacy answer should align with Two things only disclosure", &problems)
            #else
            expect(privacyGuide.text.contains("Three") || privacyGuide.text.contains("three optional"),
                   "AskDaybookGuide privacy answer should align with Three things only disclosure", &problems)
            #endif

            let sessionGuide = AskDaybookGuide.lookup(topic: "session timeline tree", store: store)
            expect(!sessionGuide.text.contains("Hybrid category filter pills"),
                   "AskDaybookGuide session answer still leaked internal PR term", &problems)

            // Agent attention strips raw transport labels and never prints "Workspace unknown".
            let cliKey = AgentSessionKey(provider: "claude", mode: .cliInteractive, sourceInstance: "t1", sessionID: "s1")
            let cliItem = AgentAttentionItem(
                id: "1", sessionKey: cliKey, adapterID: "claude-code", providerDisplayName: "Claude Code",
                mode: .cliInteractive, workspaceName: nil, workspacePath: nil,
                primaryWaitKind: .approval, pendingCount: 1, waitingSince: SelfTest.base, sessionLink: nil)
            expect(AgentAttentionPresentation.sourceCaption(for: cliItem) == nil,
                   "CLI attention item should omit raw transport caption, got \(String(describing: AgentAttentionPresentation.sourceCaption(for: cliItem)))",
                   &problems)
            let appKey = AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "t2", sessionID: "s2")
            let appItem = AgentAttentionItem(
                id: "2", sessionKey: appKey, adapterID: "codex-app-server", providerDisplayName: "Codex",
                mode: .appServer, workspaceName: "Daybook", workspacePath: nil,
                primaryWaitKind: .input, pendingCount: 1, waitingSince: SelfTest.base, sessionLink: nil)
            expect(AgentAttentionPresentation.sourceCaption(for: appItem) == "App server",
                   "Host-app mode retains calm disambiguator", &problems)

            // Diagnostics avoids dev fallback strings and detects recovery warnings accurately.
            expect(SettingsDiagnostics.unavailable.version.isEmpty
                   && SettingsDiagnostics.unavailable.build.isEmpty
                   && SettingsDiagnostics.unavailable.versionSubtitle == "Local build",
                   "SettingsDiagnostics.unavailable should not display Development/Unnumbered", &problems)
            let clean = SettingsDiagnostics(usageAccuracyEpoch: nil, legacyBackupURL: nil,
                                            recoverySummary: SettingsDiagnostics.cleanRecoverySummary,
                                            version: "1.10.0", build: "35")
            expect(!clean.hasRecoveryWarning && clean.versionSubtitle == "Version 1.10.0 (Build 35)",
                   "Clean diagnostics reports healthy status and clean version subtitle", &problems)
            let warned = SettingsDiagnostics(usageAccuracyEpoch: nil, legacyBackupURL: nil,
                                             recoverySummary: "Session history couldn't be read, so it isn't shown.",
                                             version: "1.10.0", build: "35")
            expect(warned.hasRecoveryWarning, "Unreadable history must trigger diagnostics warning", &problems)
            expect(clean.copyReport(dataFolderName: "Daybook").contains("Version 1.10.0 (Build 35)"),
                   "Copy Diagnostics report includes formatted version", &problems)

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

    private static func findScrollViews(in view: NSView) -> [NSScrollView] {
        var result: [NSScrollView] = []
        if let scroll = view as? NSScrollView { result.append(scroll) }
        for child in view.subviews {
            result.append(contentsOf: findScrollViews(in: child))
        }
        return result
    }
}
