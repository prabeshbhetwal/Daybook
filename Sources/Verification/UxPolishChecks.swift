import AppKit
import Foundation
import SwiftUI

/// Regression checks for inline activity pinning and cross-surface UX polish:
/// direct pin/unpin toggling, pinnable draft rules, shortcut tooltips without
/// empty parens, live-session draft isolation, modal navigation dismissal,
/// first-mount History search focus, Ask sheet toggle/draft retention, and
/// SiteSignal enabled browser names.
enum UxPolishChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Inline pinning moves recents to pinned and back, and offers pinning only for new drafts",
         inlineActivityPinning),
        ("Shortcut tooltips omit empty parentheses when a binding is cleared",
         shortcutTooltips),
        ("Draft starts and automatic naming keep activeWorkType truthful while a session runs",
         draftIsolationWhileRunning),
        ("Navigation dismisses open reports, tracks first-mount History search focus, and toggles Ask sheet",
         navigationAndAskState),
        ("SiteSignalModel lists enabled app names inline and automation notices can be dismissed",
         siteSignalAndAutomationDismiss),
    ]

    private static func inlineActivityPinning() -> [String] {
        var problems: [String] = []
        let saved = [SavedActivity(name: "Deep Coding", workType: .deepWork)]
        let recent = [QuickStart(id: "job apply", name: "Job Apply", workType: .admin)]

        expect(SavedActivities.pinnableDraft("   ", saved: saved, recent: recent) == nil,
               "blank draft offered pinning", &problems)
        expect(SavedActivities.pinnableDraft("deep coding", saved: saved, recent: recent) == nil,
               "already-pinned draft offered duplicate pinning", &problems)
        expect(SavedActivities.pinnableDraft("  job   apply ", saved: saved, recent: recent) == nil,
               "already-listed recent offered duplicate pinning", &problems)
        expect(SavedActivities.pinnableDraft("  Client  Sync ", saved: saved, recent: recent) == "Client Sync",
               "brand-new draft did not normalise to Client Sync", &problems)

        let full = (1...SavedActivities.limit).map { SavedActivity(name: "Pin \($0)", workType: .deepWork) }
        expect(SavedActivities.pinnableDraft("Brand New", saved: full, recent: []) == nil,
               "draft offered pinning at the 8-pin limit", &problems)

        MainActor.assumeIsolated {
            let store = FixtureFactory.store(for: .firstRun)
            defer { FixtureFactory.cleanUp() }
            store.engine.store.rememberActivity(name: "Job Apply", workType: .admin)
            store.refresh()
            guard let recentItem = store.recentActivities.first(where: { $0.name == "Job Apply" }) else {
                problems.append("remembered activity did not appear in recentActivities")
                return
            }
            expect(store.pinActivity(recentItem), "inline pin of recent failed", &problems)
            expect(store.savedActivities.map(\.name) == ["Job Apply"],
                   "pinned activity did not move into savedActivities", &problems)
            expect(!store.recentActivities.contains(where: { $0.name == "Job Apply" }),
                   "pinned activity stayed duplicated in recentActivities", &problems)

            if let pinnedID = store.savedActivities.first?.id {
                store.removeSavedActivity(id: pinnedID)
            }
            expect(store.savedActivities.isEmpty, "inline unpin did not clear savedActivities", &problems)
            expect(store.recentActivities.contains(where: { $0.name == "Job Apply" }),
                   "unpinned recent activity did not return to recentActivities", &problems)
        }
        return problems
    }

    private static func shortcutTooltips() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let catalog = AppShortcutCatalog.shared
            var savedOverrides: [String: AppShortcutBinding] = [:]
            for action in AppShortcutAction.allCases where catalog.isCustomized(action) {
                if let custom = catalog.shortcut(for: action) {
                    savedOverrides[action.rawValue] = .custom(custom)
                } else {
                    savedOverrides[action.rawValue] = .disabled
                }
            }
            defer { catalog.apply(overrides: savedOverrides) }

            catalog.apply(overrides: [
                AppShortcutAction.askDaybook.rawValue: .disabled,
                AppShortcutAction.startFocus.rawValue: .disabled,
            ])
            expect(catalog.tooltip("Ask Daybook", for: .askDaybook) == "Ask Daybook",
                   "cleared app shortcut produced \(catalog.tooltip("Ask Daybook", for: .askDaybook))", &problems)
            expect(SessionShortcut.start.tooltipSuffix.isEmpty,
                   "cleared session shortcut suffix was not empty: \(SessionShortcut.start.tooltipSuffix)", &problems)

            catalog.apply(overrides: [:])
            let bound = catalog.tooltip("Ask Daybook", for: .askDaybook)
            expect(bound.contains("Ask Daybook (") && bound.hasSuffix(")"),
                   "bound app shortcut tooltip malformed: \(bound)", &problems)
            expect(SessionShortcut.start.tooltipSuffix.hasPrefix(" (")
                   && SessionShortcut.start.tooltipSuffix.hasSuffix(")"),
                   "bound session shortcut suffix malformed: \(SessionShortcut.start.tooltipSuffix)", &problems)
            return problems
        }
    }

    private static func draftIsolationWhileRunning() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.store(for: .firstRun)
            defer { FixtureFactory.cleanUp() }
            store.start(intent: "Coding", workType: .deepWork)
            expect(store.activeWorkType == .deepWork,
                   "activeWorkType did not match running session", &problems)
            store.workType = .meetings
            expect(store.activeWorkType == .deepWork,
                   "editing draft workType mutated activeWorkType", &problems)
            store.start(intent: "Standup", workType: .meetings)
            expect(store.activeWorkType == .meetings && store.activeIntent == "Standup",
                   "start(intent:workType:) did not start the draft session", &problems)

            store.intent = "Existing draft"
            store.workType = .deepWork
            store.pendingAway = 900
            store.start(intent: "Blocked draft", workType: .admin)
            expect(store.intent == "Existing draft" && store.workType == .deepWork,
                   "blocked start(intent:workType:) mutated live draft intent or workType", &problems)
            store.pendingAway = nil
            return problems
        }
    }

    private static func navigationAndAskState() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.insightsStore(withEvidence: true)
            defer { FixtureFactory.cleanUp() }
            let navigation = MainWindowModel(store: store)
            store.engine.store.askPlacement = .sheet

            let span = DateInterval(start: SelfTest.base, end: SelfTest.base.addingTimeInterval(1_800))
            let dummySession = DaySession(
                id: UUID(),
                threadID: UUID(),
                name: "Deep work",
                workType: .deepWork,
                start: span.start,
                end: span.end,
                worked: 1_800,
                stretches: 1,
                spans: [span],
                recordIDs: [UUID()],
                isRunning: false
            )
            navigation.openReport(for: dummySession)
            expect(navigation.reportSession != nil, "openReport did not mount reportSession", &problems)
            navigation.findInHistory()
            expect(navigation.reportSession == nil,
                   "findInHistory left reportSession mounted behind History", &problems)
            expect(navigation.hasPendingHistorySearchFocus,
                   "findInHistory did not set hasPendingHistorySearchFocus for first mount", &problems)
            navigation.consumeHistorySearchFocus()
            expect(!navigation.hasPendingHistorySearchFocus,
                   "consumeHistorySearchFocus did not clear pending flag", &problems)

            navigation.openReport(for: dummySession)
            navigation.openAsk()
            expect(navigation.reportSession == nil && navigation.sheet == .ask && navigation.isAskVisible,
                   "openAsk did not dismiss report and open Ask sheet", &problems)
            let builtModel = navigation.askModel
            builtModel?.draftText = "How much coding today?"
            navigation.openAsk()
            expect(navigation.sheet == nil && !navigation.isAskVisible,
                   "repeat openAsk did not toggle Ask sheet closed", &problems)
            expect(navigation.askModel === builtModel && navigation.askModel?.draftText == "How much coding today?",
                   "toggling Ask lost model or draftText", &problems)
            navigation.openAsk(toggle: false)
            expect(navigation.sheet == .ask, "openAsk(toggle: false) did not open Ask", &problems)
            navigation.openAsk(toggle: false)
            expect(navigation.sheet == .ask, "repeat openAsk(toggle: false) unexpectedly closed Ask", &problems)
            navigation.askModel?.newChat()
            expect(navigation.askModel?.draftText.isEmpty == true,
                   "newChat did not clear draftText", &problems)

            let reportWin = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 300),
                                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
            reportWin.isReleasedWhenClosed = false
            defer { reportWin.close() }
            expect(EscapeKeyMonitor.shouldHandleEscape(
                keyCode: 53, modifierFlags: [.capsLock], eventWindow: reportWin, hostWindow: reportWin,
                hostIsKeyWindow: true, firstResponder: reportWin,
                hasAttachedSheet: false, hasVisibleKeyableChildWindow: false, hasModalWindow: false),
                "Escape with Caps Lock active did not close session report", &problems)
            return problems
        }
    }

    private static func siteSignalAndAutomationDismiss() -> [String] {
        var problems: [String] = []
        let suite = "fc-selftest-uxpolish-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults suite"] }
        defer { MemoryDefaults.remove(named: suite) }

        let settings = SiteSignalSettings(defaults: defaults)
        settings.turnOn(apps: ["com.apple.Safari", "com.google.Chrome"])
        let siteModel = SiteSignalModel(
            settings: settings,
            gateOn: true,
            isTrusted: { true },
            promptForTrust: {},
            open: { _ in },
            webLinkApps: { [("com.apple.Safari", "Safari"), ("com.google.Chrome", "Google Chrome")] }
        )
        expect(siteModel.enabledAppNames == ["Google Chrome", "Safari"],
               "enabledAppNames did not sort resolved browser names: \(siteModel.enabledAppNames)", &problems)

        MainActor.assumeIsolated {
            let store = FixtureFactory.store(for: .firstRun)
            defer { FixtureFactory.cleanUp() }
            let choice = ActivityQuietChoice(
                id: UUID(),
                candidates: [
                    ActivityCandidate(ruleID: UUID(), name: "Research", workType: .learning),
                    ActivityCandidate(ruleID: UUID(), name: "Browsing", workType: .admin),
                ],
                evidence: DateInterval(start: SelfTest.base, end: SelfTest.base.addingTimeInterval(180)),
                ruleVersion: 1,
                generation: 1,
                foregroundGeneration: 1
            )
            store.presentActivityChoice(choice)
            expect(store.pendingActivityChoice != nil, "presentActivityChoice did not set choice", &problems)
            store.dismissPendingActivityChoice()
            expect(store.pendingActivityChoice == nil, "dismissPendingActivityChoice did not clear choice", &problems)

            store.activityAutomationError = "Could not record automatic session"
            expect(store.activityAutomationError != nil, "activityAutomationError was not set", &problems)
            store.dismissActivityAutomationError()
            expect(store.activityAutomationError == nil, "dismissActivityAutomationError did not clear error", &problems)
        }
        return problems
    }
}
