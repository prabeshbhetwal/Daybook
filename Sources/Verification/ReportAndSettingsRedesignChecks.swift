import Foundation
import SwiftUI
import AppKit

/// Regression checks for the redesigned Full Session Report (simple-by-default,
/// collapsed visit-by-visit timeline, zero inline category pills) and Settings
/// App Categories (observed + installed + overridden app merge, segmented
/// filters, above-the-fold placement, and deep-link pre-filled search).
enum ReportAndSettingsRedesignChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("SessionReportView hides the raw timeline behind a Go deeper toggle and lays out cleanly",
         reportProgressiveDisclosure),
        ("AppCategoriesView merges installed, observed non-/Applications, recent, and overridden apps",
         appCategoriesMergeIncludesObserved),
        ("AppCategoriesView filters Recently used, Changed by you, All apps, and searches across all apps",
         appCategoriesFilteringAndSearch),
        ("MainWindowModel deep-links to Settings App categories with pre-filled search and recent apps",
         deepLinkNavigationAndRecentApps),
    ]

    private static func reportProgressiveDisclosure() -> [String] {
        var problems: [String] = []

        let collapsedOne = SessionReportView.timelineToggleLabel(entryCount: 1, isExpanded: false)
        expect(collapsedOne == "Go deeper · Visit-by-visit timeline (1 entry)",
               "singular collapsed toggle read '\(collapsedOne)'", &problems)
        let collapsedMany = SessionReportView.timelineToggleLabel(entryCount: 14, isExpanded: false)
        expect(collapsedMany == "Go deeper · Visit-by-visit timeline (14 entries)",
               "plural collapsed toggle read '\(collapsedMany)'", &problems)
        let expanded = SessionReportView.timelineToggleLabel(entryCount: 14, isExpanded: true)
        expect(expanded == "Hide visit-by-visit timeline",
               "expanded toggle read '\(expanded)'", &problems)

        MainActor.assumeIsolated {
            let store = FixtureFactory.store(for: .idleWithHistory, accurateUsage: true)
            defer { FixtureFactory.cleanUp() }
            store.setDashboardVisible(true)
            store.refresh()
            let sessions = store.daySessions.compactMap { entry -> DaySession? in
                if case .session(let session) = entry { return session }
                return nil
            }
            guard let session = sessions.max(by: { $0.recordIDs.count < $1.recordIDs.count }) else {
                problems.append("fixture produced no session for report check")
                return
            }
            let report = SessionReport.make(for: session, store: store)
            let list = ReportActivityList.make(
                listed: report.listedIntervals,
                power: report.power(for:),
                gapTitle: { report.gapReasons[$0.id]?.title ?? "Not recorded" })
            var openedQuery: String?
            var openCalls = 0
            let view = SessionReportView(report: report, activityList: list, purposeStore: store)
                .environment(\.openAppCategories) { query in
                    openCalls += 1
                    openedQuery = query
                }
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 700, height: 700)
            host.layoutSubtreeIfNeeded()
            expect(host.fittingSize.height > 0, "redesigned SessionReportView failed to lay out", &problems)
            expect(openCalls == 0 && openedQuery == nil,
                   "rendering SessionReportView must not eagerly trigger openAppCategories", &problems)
        }
        return problems
    }

    private static func appCategoriesMergeIncludesObserved() -> [String] {
        var problems: [String] = []
        let installedXcode = InstalledApplication(bundleID: "com.apple.dt.Xcode", name: "Xcode",
                                                  url: URL(fileURLWithPath: "/Applications/Xcode.app"),
                                                  isInstalled: true)
        // Observed dev/Electron app outside /Applications: AppCoordinator marks isInstalled == false.
        let observedAntigravity = InstalledApplication(bundleID: "com.google.antigravity",
                                                       name: "Antigravity",
                                                       url: nil,
                                                       isInstalled: false)
        // Duplicate observed copy of Xcode (different case, isInstalled: false) should keep installed metadata.
        let recentXcode = InstalledApplication(bundleID: "COM.APPLE.DT.XCODE", name: "Xcode",
                                               url: nil, isInstalled: false)
        let recentDia = InstalledApplication(bundleID: "company.thebrowser.dia", name: "Dia",
                                             url: nil, isInstalled: false)
        // Overrides: one active orphaned override + one cleared empty tombstone "".
        let overrides: [String: String] = [
            "com.example.customtool": AppPurpose.coding.rawValue,
            "com.example.cleared": "",
        ]

        let merged = AppCategoriesView.mergedApplications(
            catalog: [installedXcode, observedAntigravity],
            recent: [recentXcode, recentDia],
            overrides: overrides)

        let ids = Set(merged.map(\.bundleID))
        expect(ids.contains("com.apple.dt.xcode"), "installed Xcode must be present", &problems)
        expect(ids.contains("com.google.antigravity"),
               "observed non-/Applications app (isInstalled == false) must not be dropped", &problems)
        expect(ids.contains("company.thebrowser.dia"),
               "recently used app not yet in catalog must be present", &problems)
        expect(ids.contains("com.example.customtool"),
               "orphaned active user override must be present so it can be edited or reset", &problems)
        expect(!ids.contains("com.example.cleared"),
               "cleared tombstone override ('') must not fabricate a phantom app row", &problems)

        let xcodeEntries = merged.filter { $0.bundleID == "com.apple.dt.xcode" }
        expect(xcodeEntries.count == 1 && xcodeEntries[0].isInstalled && xcodeEntries[0].url != nil,
               "deduplicating installed + recent copy must keep installed URL and single row", &problems)
        return problems
    }

    private static func appCategoriesFilteringAndSearch() -> [String] {
        var problems: [String] = []
        let xcode = InstalledApplication(bundleID: "com.apple.dt.xcode", name: "Xcode", url: nil, isInstalled: true)
        let chatgpt = InstalledApplication(bundleID: "com.openai.chat", name: "ChatGPT", url: nil, isInstalled: false)
        let dia = InstalledApplication(bundleID: "company.thebrowser.dia", name: "Dia", url: nil, isInstalled: true)
        let finder = InstalledApplication(bundleID: "com.apple.finder", name: "Finder", url: nil, isInstalled: true)

        let merged = [chatgpt, dia, finder, xcode]
        let recent = [dia, chatgpt] // Dia most recent, then ChatGPT.
        let overrides = ["com.openai.chat": AppPurpose.coding.rawValue]

        let recentList = AppCategoriesView.filteredApplications(
            merged: merged, recentApps: recent, overrides: overrides, filter: .recentlyUsed, query: "")
        expect(recentList.map(\.bundleID) == ["company.thebrowser.dia", "com.openai.chat"],
               "Recently used filter should show recent apps newest-first, got \(recentList.map(\.bundleID))",
               &problems)

        let changedList = AppCategoriesView.filteredApplications(
            merged: merged, recentApps: recent, overrides: overrides, filter: .changedByYou, query: "")
        expect(changedList.map(\.bundleID) == ["com.openai.chat"],
               "Changed by you filter should show only overridden apps, got \(changedList.map(\.bundleID))",
               &problems)

        let allList = AppCategoriesView.filteredApplications(
            merged: merged, recentApps: recent, overrides: overrides, filter: .allApps, query: "")
        expect(allList.count == 4, "All apps filter should return every merged app, got \(allList.count)", &problems)

        // Searching while on Changed by you must still find non-overridden apps by name or bundle ID.
        let searchByName = AppCategoriesView.filteredApplications(
            merged: merged, recentApps: recent, overrides: overrides, filter: .changedByYou, query: "Xcode")
        expect(searchByName.map(\.bundleID) == ["com.apple.dt.xcode"],
               "search must scan all merged apps regardless of active tab, got \(searchByName.map(\.bundleID))",
               &problems)

        let searchByBundle = AppCategoriesView.filteredApplications(
            merged: merged, recentApps: recent, overrides: overrides, filter: .recentlyUsed, query: "thebrowser")
        expect(searchByBundle.map(\.bundleID) == ["company.thebrowser.dia"],
               "search should also match bundle ID, got \(searchByBundle.map(\.bundleID))", &problems)

        let rawSuggestions = [
            AppCategorySuggestion(bundleID: "com.openai.chat", appName: "ChatGPT",
                                  currentPurpose: .writingAI, suggestedPurpose: .coding,
                                  source: .coUsagePattern, confidence: 0.9, sessionCount: 4,
                                  reason: "Used alongside Xcode in 4 sessions"),
            AppCategorySuggestion(bundleID: "company.thebrowser.dia", appName: "Dia",
                                  currentPurpose: .writingAI, suggestedPurpose: .coding,
                                  source: .coUsagePattern, confidence: 0.85, sessionCount: 3,
                                  reason: "Used alongside Terminal in 3 sessions"),
        ]
        // ChatGPT is already overridden in `overrides`; dismissing Dia hides both.
        let unDismissed = AppCategoriesView.visibleSuggestions(rawSuggestions, overrides: overrides, dismissed: [])
        expect(unDismissed.map(\.id) == ["company.thebrowser.dia"],
               "visibleSuggestions must hide already-overridden apps, got \(unDismissed.map(\.id))", &problems)
        let afterDismiss = AppCategoriesView.visibleSuggestions(
            rawSuggestions, overrides: overrides, dismissed: ["company.thebrowser.dia"])
        expect(afterDismiss.isEmpty,
               "visibleSuggestions must hide dismissed apps in-session, got \(afterDismiss.map(\.id))", &problems)

        return problems
    }

    private static func deepLinkNavigationAndRecentApps() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let navigation = MainWindowModel(opening: .story)
            navigation.settingsQuery = "something"

            expect(SettingsPage.activities.sections == [.appCategories, .activities],
                   "App categories must sit first (above the fold) on Settings › Activities", &problems)

            navigation.openAppCategories(search: "  ChatGPT  ")
            expect(navigation.sheet == .settings, "openAppCategories must open Settings", &problems)
            expect(navigation.settingsSection == .appCategories,
                   "openAppCategories must target .appCategories", &problems)
            expect(navigation.settingsQuery.isEmpty,
                   "openAppCategories must clear the sidebar search query", &problems)
            expect(navigation.appCategorySearch == "ChatGPT",
                   "openAppCategories must trim and store search query, got '\(navigation.appCategorySearch)'",
                   &problems)
            let firstRequest = navigation.appCategorySearchRequest
            expect(firstRequest == 1, "first deep-link should bump request counter to 1", &problems)

            // Re-clicking the same app bumps the ticket so an already-open Settings window still responds.
            navigation.openAppCategories(search: "ChatGPT")
            expect(navigation.appCategorySearchRequest == firstRequest + 1,
                   "repeated deep-link must bump request counter", &problems)

            // Opening with nil clears the app search query.
            navigation.openAppCategories(search: nil)
            expect(navigation.appCategorySearch.isEmpty,
                   "openAppCategories(search: nil) must clear pre-filled search", &problems)
        }

        // Pure recency helper: includes last 14 days newest-first, excludes stale >14d apps.
        let now = SelfTest.base
        let sessions = [
            AppUsageSession(bundleID: "com.old.app", appName: "OldApp",
                            start: now.addingTimeInterval(-20 * 86_400),
                            end: now.addingTimeInterval(-20 * 86_400 + 600),
                            endReason: .appSwitch),
            AppUsageSession(bundleID: "com.openai.chat", appName: "ChatGPT",
                            start: now.addingTimeInterval(-3_600),
                            end: now.addingTimeInterval(-3_000),
                            endReason: .appSwitch),
            AppUsageSession(bundleID: "com.google.antigravity", appName: "Antigravity",
                            start: now.addingTimeInterval(-600),
                            end: now.addingTimeInterval(-60),
                            endReason: .appSwitch),
            AppUsageSession(bundleID: "com.openai.chat", appName: "ChatGPT",
                            start: now.addingTimeInterval(-30),
                            end: now,
                            endReason: .stillOpen),
        ]
        let recent = MainWindowModel.recentObservedApps(from: sessions, now: now)
        expect(recent.map(\.bundleID) == ["com.openai.chat", "com.google.antigravity"],
               "recentObservedApps should order by latest end time within 14d and exclude older apps, got \(recent.map(\.bundleID))",
               &problems)

        return problems
    }
}
