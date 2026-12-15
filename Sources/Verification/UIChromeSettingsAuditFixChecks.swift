import AppKit
import Foundation
import SwiftUI

/// Regression checks for all 12 UI, Chrome, Settings & Shortcuts audit fixes
/// (H20–H24, M22–M27, L9).
enum UIChromeSettingsAuditFixChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        var list: [(String, () -> [String])] = [
            ("Shortcut recorders stop on click outside, window/app focus loss, and enforce mutual exclusion (H20)",
             shortcutRecorderFocusAndMutualExclusion),
            ("Cmd-F routes to Settings search when Settings is key and to History otherwise (H21)",
             contextualCmdFInSettingsVsHistory),
            ("Session report Escape monitor only handles Escape in its own key window outside text editing (H22)",
             escapeKeyMonitorScopedToReportWindowAndNonEditing),
            ("Settings Smart Search jumps auto-expand collapsed disclosure panels and scroll to targets (H23)",
             settingsSmartSearchAutoExpandsAndScrolls),
            ("Replaying or continuing the tour closes Settings, returns to Story, and surfaces the window (H24)",
             welcomeTourReplayClosesSettingsAndReturnsToStory),
            ("Find in History from Story focuses on mount once without stealing later normal visits (M22)",
             findInHistoryFromStoryFocusesOnceWithoutStealingLaterVisits),
            ("SessionReportCache re-measures visit-timeline column widths when interface zoom changes (M23)",
             sessionReportCacheRebuildsWidthsOnZoomChange),
            ("Tooltips, keycaps, hints and tab labels follow customised and cleared shortcuts cleanly (M24)",
             shortcutTooltipsAndLabelsFollowCustomAndClearedBindings),
            ("Floating Activity and Category editor panels scroll vertically at 160% zoom (M25)",
             floatingEditorPanelsScrollAtHighZoom),
            ("Clear Agent History waits for explicit confirmation before deleting recorded activity (M26)",
             clearAgentHistoryRequiresConfirmation),
        ]
        #if !MAS_BUILD
        list.append(
            ("AgentToolsSetupSheet tracks presenting host so Settings and Main Window never open duplicates (M27)",
             agentToolsSetupSheetTracksPresentingHost)
        )
        #endif
        list.append(
            ("Cmd-7 focusSessionControls from History defers focus until Story controls mount (L9)",
             cmd7FocusSessionControlsFromHistoryHandsOffFocus)
        )
        return list
    }

    // MARK: - H20

    private static func shortcutRecorderFocusAndMutualExclusion() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let coordinator = ShortcutRecordingCoordinator()
            let first = ShortcutRecorderSession(coordinator: coordinator)
            let second = ShortcutRecorderSession(coordinator: coordinator)
            defer {
                first.stop()
                second.stop()
            }

            let settingsWindow = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 300),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false)
            settingsWindow.isReleasedWhenClosed = false
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            let recorderBox = NSView(frame: NSRect(x: 40, y: 40, width: 120, height: 30))
            content.addSubview(recorderBox)
            settingsWindow.contentView = content

            let otherWindow = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 200),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false)
            otherWindow.isReleasedWhenClosed = false
            defer {
                settingsWindow.close()
                otherWindow.close()
            }

            first.hostView = recorderBox
            second.hostView = recorderBox

            var firstCancelled = 0
            var secondCancelled = 0
            first.start(onCancel: { firstCancelled += 1 }, onKeyDown: { _ in nil })
            expect(first.isActive && coordinator.activeID == first.id,
                   "starting first recorder activates it", &problems)

            // Mutual exclusion: starting second immediately cancels first.
            second.start(onCancel: { secondCancelled += 1 }, onKeyDown: { _ in nil })
            expect(!first.isActive && firstCancelled == 1 && second.isActive && coordinator.activeID == second.id,
                   "starting a second recorder cancels the first cleanly", &problems)

            // Clicking inside the active recorder pill leaves it active for the Button toggle.
            let cancelledInside = second.handleMouseDown(
                window: settingsWindow,
                locationInWindow: NSPoint(x: 80, y: 55))
            expect(!cancelledInside && second.isActive && secondCancelled == 0,
                   "clicking inside the active recorder pill does not prematurely cancel it", &problems)

            // Clicking outside the pill in the same window cancels recording.
            let cancelledOutsideSameWindow = second.handleMouseDown(
                window: settingsWindow,
                locationInWindow: NSPoint(x: 5, y: 5))
            expect(cancelledOutsideSameWindow && !second.isActive && secondCancelled == 1 && coordinator.activeID == nil,
                   "clicking outside the pill in the same window cancels recording", &problems)

            // Clicking in another window cancels recording.
            second.start(onCancel: { secondCancelled += 1 }, onKeyDown: { _ in nil })
            let cancelledOtherWindow = second.handleMouseDown(
                window: otherWindow,
                locationInWindow: NSPoint(x: 80, y: 55))
            expect(cancelledOtherWindow && !second.isActive && secondCancelled == 2,
                   "clicking in another window cancels recording", &problems)

            // Window losing key status cancels recording.
            second.start(onCancel: { secondCancelled += 1 }, onKeyDown: { _ in nil })
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: settingsWindow)
            expect(!second.isActive && secondCancelled == 3,
                   "NSWindow.didResignKeyNotification cancels recording", &problems)

            // Application deactivating cancels recording.
            second.start(onCancel: { secondCancelled += 1 }, onKeyDown: { _ in nil })
            NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            expect(!second.isActive && secondCancelled == 4,
                   "NSApplication.didResignActiveNotification cancels recording", &problems)

            return problems
        }
    }

    // MARK: - H21

    private static func contextualCmdFInSettingsVsHistory() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h21-cmdf-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let fixtureStore = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }
            let settings = SettingsModel(store: PersistenceStore(defaults: defaults),
                                         isTrackingEnabled: true,
                                         onChange: {},
                                         onTrackingChanged: { _ in })
            let nav = MainWindowModel(opening: .story, store: fixtureStore)

            let settingsWin = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 640),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false)
            settingsWin.isReleasedWhenClosed = false
            settingsWin.contentView = NSHostingView(rootView: SettingsWindowContent(
                settings: settings, navigation: nav, store: fixtureStore))
            settingsWin.contentView?.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.05)

            let mainWin = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 640),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false)
            mainWin.isReleasedWhenClosed = false
            defer {
                settingsWin.close()
                mainWin.close()
            }

            expect(SettingsWindow.isKeyWindow(settingsWin),
                   "SettingsWindow.isKeyWindow recognises the registered Settings window", &problems)
            expect(!SettingsWindow.isKeyWindow(mainWin) && !SettingsWindow.isKeyWindow(nil),
                   "SettingsWindow.isKeyWindow returns false for non-Settings windows and nil", &problems)

            let beforeSettingsSearch = nav.settingsSearchFocusRequest
            let beforeHistorySearch = nav.historySearchFocusRequest
            let shouldRevealForSettings = nav.performFindCommand(settingsWindowIsKey: true)
            expect(!shouldRevealForSettings
                   && nav.settingsSearchFocusRequest == beforeSettingsSearch + 1
                   && nav.historySearchFocusRequest == beforeHistorySearch
                   && nav.workspace == .story,
                   "Cmd-F with Settings key focuses Settings search without jumping to History", &problems)

            let shouldRevealForMain = nav.performFindCommand(settingsWindowIsKey: false)
            expect(shouldRevealForMain
                   && nav.workspace == .history
                   && nav.historySearchFocusRequest == beforeHistorySearch + 1
                   && nav.hasPendingHistorySearchFocus
                   && nav.settingsSearchFocusRequest == beforeSettingsSearch + 1,
                   "Cmd-F outside Settings opens History and marks pending History search focus", &problems)

            return problems
        }
    }

    // MARK: - H22

    private static func escapeKeyMonitorScopedToReportWindowAndNonEditing() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let reportWin = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 600),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false)
            reportWin.isReleasedWhenClosed = false
            let settingsWin = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 600),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false)
            settingsWin.isReleasedWhenClosed = false
            defer {
                reportWin.close()
                settingsWin.close()
            }

            let fieldEditor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
            fieldEditor.isEditable = true
            fieldEditor.isFieldEditor = true

            let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))

            expect(EscapeKeyMonitor.shouldHandleEscape(
                keyCode: 53, modifierFlags: [], eventWindow: reportWin, hostWindow: reportWin,
                hostIsKeyWindow: true, firstResponder: reportWin,
                hasAttachedSheet: false, hasVisibleKeyableChildWindow: false, hasModalWindow: false),
                "plain Escape in key report window with non-text responder closes the report", &problems)

            expect(!EscapeKeyMonitor.shouldHandleEscape(
                keyCode: 36, modifierFlags: [], eventWindow: reportWin, hostWindow: reportWin,
                hostIsKeyWindow: true, firstResponder: reportWin,
                hasAttachedSheet: false, hasVisibleKeyableChildWindow: false, hasModalWindow: false),
                "non-Escape key is ignored", &problems)

            expect(!EscapeKeyMonitor.shouldHandleEscape(
                keyCode: 53, modifierFlags: [.option], eventWindow: reportWin, hostWindow: reportWin,
                hostIsKeyWindow: true, firstResponder: reportWin,
                hasAttachedSheet: false, hasVisibleKeyableChildWindow: false, hasModalWindow: false),
                "modified Escape (Option-Escape) is ignored", &problems)

            expect(!EscapeKeyMonitor.shouldHandleEscape(
                keyCode: 53, modifierFlags: [], eventWindow: settingsWin, hostWindow: reportWin,
                hostIsKeyWindow: true, firstResponder: settingsWin,
                hasAttachedSheet: false, hasVisibleKeyableChildWindow: false, hasModalWindow: false),
                "Escape in Settings window is never intercepted by the report monitor", &problems)

            expect(!EscapeKeyMonitor.shouldHandleEscape(
                keyCode: 53, modifierFlags: [], eventWindow: reportWin, hostWindow: reportWin,
                hostIsKeyWindow: false, firstResponder: reportWin,
                hasAttachedSheet: false, hasVisibleKeyableChildWindow: false, hasModalWindow: false),
                "Escape when report window is not key is ignored", &problems)

            expect(!EscapeKeyMonitor.shouldHandleEscape(
                keyCode: 53, modifierFlags: [], eventWindow: reportWin, hostWindow: reportWin,
                hostIsKeyWindow: true, firstResponder: fieldEditor,
                hasAttachedSheet: false, hasVisibleKeyableChildWindow: false, hasModalWindow: false),
                "Escape while editing an inline NSTextView/field editor (AI label rename) is passed through", &problems)

            expect(!EscapeKeyMonitor.shouldHandleEscape(
                keyCode: 53, modifierFlags: [], eventWindow: reportWin, hostWindow: reportWin,
                hostIsKeyWindow: true, firstResponder: textField,
                hasAttachedSheet: false, hasVisibleKeyableChildWindow: false, hasModalWindow: false),
                "Escape while focused on an NSTextField is passed through", &problems)

            expect(!EscapeKeyMonitor.shouldHandleEscape(
                keyCode: 53, modifierFlags: [], eventWindow: reportWin, hostWindow: reportWin,
                hostIsKeyWindow: true, firstResponder: reportWin,
                hasAttachedSheet: true, hasVisibleKeyableChildWindow: false, hasModalWindow: false),
                "Escape while a sheet is attached to the host window is passed through", &problems)

            expect(!EscapeKeyMonitor.shouldHandleEscape(
                keyCode: 53, modifierFlags: [], eventWindow: reportWin, hostWindow: reportWin,
                hostIsKeyWindow: true, firstResponder: reportWin,
                hasAttachedSheet: false, hasVisibleKeyableChildWindow: true, hasModalWindow: false),
                "Escape while a keyable child popover/panel is open is passed through", &problems)

            expect(!EscapeKeyMonitor.shouldHandleEscape(
                keyCode: 53, modifierFlags: [], eventWindow: reportWin, hostWindow: nil,
                hostIsKeyWindow: true, firstResponder: reportWin,
                hasAttachedSheet: false, hasVisibleKeyableChildWindow: false, hasModalWindow: false),
                "Escape with no attached hostWindow never fires globally", &problems)

            return problems
        }
    }

    // MARK: - H23

    private static func settingsSmartSearchAutoExpandsAndScrolls() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h23-search-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let settings = SettingsModel(store: PersistenceStore(defaults: defaults),
                                         isTrackingEnabled: true,
                                         onChange: {},
                                         onTrackingChanged: { _ in })
            settings.remindersEnabled = true
            settings.offersHandOff = false

            let window = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 1_020, height: 460),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.orderFront(nil)
            defer {
                window.orderOut(nil)
                window.close()
            }

            // Measure each page in a fresh SettingsView so SwiftUI's page-swap
            // transition never leaves an earlier page's NSScrollView behind.
            @MainActor func measurePage(
                section: SettingsSection,
                searchQuery: String? = nil,
                jumpPanelTitle: String? = nil
            ) -> (docHeight: CGFloat, visibleOriginY: CGFloat) {
                let nav = MainWindowModel(opening: .story)
                nav.settingsSection = section
                nav.settingsQuery = searchQuery ?? ""
                let host = NSHostingView(rootView: SettingsView(model: settings, navigation: nav, scrolls: true))
                host.frame = NSRect(x: 0, y: 0, width: 1_020, height: 460)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.2)
                host.layoutSubtreeIfNeeded()

                if let jumpPanelTitle {
                    nav.jumpToSettingsPanel(section: section, panelTitle: jumpPanelTitle)
                    host.layoutSubtreeIfNeeded()
                    _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.25)
                    host.layoutSubtreeIfNeeded()
                }

                let detailScroll = descendants(of: host, matching: NSScrollView.self)
                    .last(where: { $0.frame.width > 300 })
                return (
                    docHeight: detailScroll?.documentView?.frame.height ?? 0,
                    visibleOriginY: detailScroll?.documentVisibleRect.origin.y ?? 0
                )
            }

            // 1. Diagnostics (About page): expands collapsed DiagnosticsDisclosurePanel AND scrolls to it.
            let aboutCollapsed = measurePage(section: .advanced)
            let aboutJumped = measurePage(section: .advanced, searchQuery: "diagnostics", jumpPanelTitle: "Diagnostics")
            expect(aboutJumped.docHeight > aboutCollapsed.docHeight + 80,
                   "jumping from search to Diagnostics auto-expands DiagnosticsDisclosurePanel (expanded=\(aboutJumped.docHeight), collapsed=\(aboutCollapsed.docHeight))",
                   &problems)
            expect(aboutJumped.visibleOriginY > 50,
                   "jumping from search to Diagnostics scrolls the About detail ScrollView (origin.y=\(aboutJumped.visibleOriginY))",
                   &problems)

            // 2. Hand off to agent (AI & Agents page): expands collapsed LabsDisclosurePanel AND scrolls to it.
            let labsCollapsed = measurePage(section: .labs)
            let labsJumped = measurePage(section: .labs, searchQuery: "hand off", jumpPanelTitle: "Hand off to agent")
            expect(labsJumped.docHeight > labsCollapsed.docHeight + 80,
                   "jumping from search to Hand off to agent auto-expands LabsDisclosurePanel (expanded=\(labsJumped.docHeight), collapsed=\(labsCollapsed.docHeight))",
                   &problems)
            expect(labsJumped.visibleOriginY > 50,
                   "jumping from search to Hand off to agent scrolls the AI & Agents detail ScrollView (origin.y=\(labsJumped.visibleOriginY))",
                   &problems)

            // 3. Weekday plan (Breaks page): expands collapsed WeekdayPlanDisclosurePanel.
            let breaksCollapsed = measurePage(section: .breaks)
            let breaksWeekdayJumped = measurePage(section: .breaks, searchQuery: "weekday plan", jumpPanelTitle: "Weekday plan")
            expect(breaksWeekdayJumped.docHeight > breaksCollapsed.docHeight + 150,
                   "jumping from search to Weekday plan auto-expands WeekdayPlanDisclosurePanel (expanded=\(breaksWeekdayJumped.docHeight), collapsed=\(breaksCollapsed.docHeight))",
                   &problems)

            // 4. Overrides (Breaks page): expands collapsed BreakOverridesDisclosurePanel.
            let breaksOverridesJumped = measurePage(section: .breaks, searchQuery: "overrides", jumpPanelTitle: "Overrides")
            expect(breaksOverridesJumped.docHeight > breaksCollapsed.docHeight + 100,
                   "jumping from search to Overrides auto-expands BreakOverridesDisclosurePanel (expanded=\(breaksOverridesJumped.docHeight), collapsed=\(breaksCollapsed.docHeight))",
                   &problems)

            // 5. Below-the-fold non-disclosure panel on Breaks ("When a break ends") scrolls the detail ScrollView.
            let breaksBottomJumped = measurePage(section: .breaks, searchQuery: "break sound", jumpPanelTitle: "When a break ends")
            expect(breaksBottomJumped.visibleOriginY > 50,
                   "jumping from search to below-the-fold panel scrolls the detail ScrollView (origin.y=\(breaksBottomJumped.visibleOriginY))",
                   &problems)

            return problems
        }
    }

    // MARK: - H24

    private static func welcomeTourReplayClosesSettingsAndReturnsToStory() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h24-tour-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let fixtureStore = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }
            let settings = SettingsModel(store: PersistenceStore(defaults: defaults),
                                         isTrackingEnabled: true,
                                         onChange: {},
                                         onTrackingChanged: { _ in })
            let nav = MainWindowModel(opening: .review, store: fixtureStore)
            nav.openSettings()

            let settingsWin = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 640),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false)
            settingsWin.isReleasedWhenClosed = false
            settingsWin.contentView = NSHostingView(rootView: SettingsWindowContent(
                settings: settings, navigation: nav, store: fixtureStore))
            settingsWin.orderFront(nil)
            settingsWin.contentView?.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.05)
            defer { settingsWin.close() }

            expect(settingsWin.isVisible, "Settings window starts visible before tour replay", &problems)
            expect(nav.workspace == .history, "MainWindow starts on History", &problems)

            let coach = FirstRunCoach()
            var openCalls = 0
            let opener = WindowOpener(open: { _ in openCalls += 1 }, reopen: {})

            // Replaying from History closes Settings, returns to Story, starts tour, surfaces window.
            AppCoordinator.presentWelcomeTour(
                from: nil,
                mainWindow: nav,
                firstRun: coach,
                windowOpener: opener)
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.05)

            expect(!settingsWin.isVisible,
                   "replaying the tour closes the Settings window", &problems)
            expect(nav.workspace == .story && nav.sheet == nil,
                   "replaying the tour returns the main window to Story and clears sheet", &problems)
            expect(coach.isActive && coach.progress?.chapter == .welcome,
                   "replaying the tour starts at chapter 1 (Welcome)", &problems)
            expect(openCalls == 1,
                   "replaying the tour surfaces the main window", &problems)

            // When the tour is ALREADY active and user re-opens Settings and clicks Continue at a chapter:
            nav.open(tab: .review)
            nav.openSettings()
            settingsWin.orderFront(nil)
            AppCoordinator.presentWelcomeTour(
                from: .macSaw,
                mainWindow: nav,
                firstRun: coach,
                windowOpener: opener)
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.05)

            expect(!settingsWin.isVisible,
                   "continuing an already-active tour still closes Settings", &problems)
            expect(nav.workspace == .story && coach.progress?.chapter == .macSaw && openCalls == 2,
                   "continuing an already-active tour jumps to the requested chapter, returns to Story, and surfaces main window",
                   &problems)

            return problems
        }
    }

    // MARK: - M22

    private static func findInHistoryFromStoryFocusesOnceWithoutStealingLaterVisits() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }
            let nav = MainWindowModel(opening: .story, store: store)

            expect(!nav.hasPendingHistorySearchFocus,
                   "initial Story state has no pending History search focus", &problems)

            // Simulate the real Main Window swap: Story -> Cmd-F -> History -> Story -> Cmd-2 History.
            struct WorkspaceSwapHost: View {
                @ObservedObject var store: SessionStore
                @ObservedObject var navigation: MainWindowModel
                let onConsume: () -> Void
                var body: some View {
                    Group {
                        if navigation.workspace == .history {
                            HistoryFindBar(
                                store: store,
                                focusRequest: navigation.historySearchFocusRequest,
                                hasPendingFocus: navigation.hasPendingHistorySearchFocus,
                                onConsumeFocusRequest: onConsume)
                                .frame(width: 640)
                        } else {
                            Text("Story").frame(width: 640, height: 40)
                        }
                    }
                    .frame(width: 700, height: 200)
                }
            }

            var consumeCount = 0
            let window = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 700, height: 200),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: WorkspaceSwapHost(store: store, navigation: nav) {
                consumeCount += 1
                nav.consumeHistorySearchFocus()
            })
            host.frame = NSRect(x: 0, y: 0, width: 700, height: 200)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            host.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.08)
            defer {
                window.orderOut(nil)
                window.close()
            }

            // Cmd-F from Story switches to History, consumes the pending focus request once,
            // and focuses the History search field editor on the very first press.
            nav.findInHistory()
            expect(nav.workspace == .history && nav.hasPendingHistorySearchFocus,
                   "findInHistory() from Story marks pending History search focus", &problems)
            host.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.15)
            host.layoutSubtreeIfNeeded()

            expect(consumeCount == 1 && !nav.hasPendingHistorySearchFocus,
                   "HistoryFindBar claims and consumes the pending Cmd-F request on mount (consumeCount=\(consumeCount))",
                   &problems)
            expect(window.firstResponder is NSTextView,
                   "HistoryFindBar puts keyboard focus into the search field editor on first Cmd-F from Story (firstResponder=\(String(describing: window.firstResponder)))",
                   &problems)

            // Returning to Story and visiting History normally must NOT re-trigger focus.
            window.makeFirstResponder(nil)
            nav.returnToStory()
            host.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.08)

            nav.open(tab: .review)
            expect(!nav.hasPendingHistorySearchFocus,
                   "normal History visit does not mark pending search focus", &problems)
            host.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.15)
            host.layoutSubtreeIfNeeded()

            expect(consumeCount == 1,
                   "later normal History visit does not steal search focus (consumeCount=\(consumeCount))",
                   &problems)
            expect(!(window.firstResponder is NSTextView),
                   "later normal History visit leaves search field unfocused", &problems)

            // Returning to Story before an unconsumed request mounts clears it cleanly.
            nav.findInHistory()
            expect(nav.hasPendingHistorySearchFocus, "second findInHistory sets pending flag", &problems)
            nav.returnToStory()
            expect(!nav.hasPendingHistorySearchFocus,
                   "returning to Story clears any unconsumed History search focus request", &problems)

            // Cold mount (e.g. Reduce Motion or menu-triggered Cmd-F before History mounts):
            // HistoryFindBar mounts with focusRequest already incremented and must claim focus once.
            let coldNav = MainWindowModel(opening: .story, store: store)
            coldNav.findInHistory()
            var coldConsumeCount = 0
            window.makeFirstResponder(nil)
            let coldHost = NSHostingView(rootView: WorkspaceSwapHost(store: store, navigation: coldNav) {
                coldConsumeCount += 1
                coldNav.consumeHistorySearchFocus()
            })
            coldHost.frame = NSRect(x: 0, y: 0, width: 700, height: 200)
            window.contentView = coldHost
            coldHost.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.15)
            coldHost.layoutSubtreeIfNeeded()

            expect(coldConsumeCount == 1 && !coldNav.hasPendingHistorySearchFocus,
                   "freshly mounted HistoryFindBar consumes pending Cmd-F request on initial mount (coldConsumeCount=\(coldConsumeCount))",
                   &problems)
            expect(window.firstResponder is NSTextView,
                   "freshly mounted HistoryFindBar focuses the search field editor on initial mount",
                   &problems)

            return problems
        }
    }

    // MARK: - M23

    private static func sessionReportCacheRebuildsWidthsOnZoomChange() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let previousZoom = ZoomModel.shared.percent
            defer { ZoomModel.shared.apply(percent: previousZoom) }

            let store = FixtureFactory.store(for: .idleWithHistory, accurateUsage: true)
            defer { FixtureFactory.cleanUp() }
            let navigation = MainWindowModel(opening: .story, store: store)
            _ = navigation
            store.setDashboardVisible(true)
            store.refresh()
            _ = InstalledAppCatalog.turnRunLoop(until: { !store.daySessions.isEmpty }, timeout: 2)

            let finished = store.daySessions.compactMap { entry -> DaySession? in
                if case .session(let session) = entry, !session.isRunning { return session }
                return nil
            }.max(by: { $0.recordIDs.count < $1.recordIDs.count })

            guard let finished else {
                return ["expected a finished DaySession for zoom cache check"]
            }

            let cache = SessionReportCache()
            ZoomModel.shared.apply(percent: 100)
            let (_, list100) = cache.build(for: finished, store: store)

            ZoomModel.shared.apply(percent: 160)
            let (_, list160) = cache.build(for: finished, store: store)

            expect(!list100.rows.isEmpty && list160.rows.count == list100.rows.count,
                   "session report builds activity rows at both zoom levels", &problems)
            expect(list160.widths.time > list100.widths.time + 10,
                   "time column width grows at 160% zoom (100%=\(list100.widths.time), 160%=\(list160.widths.time))",
                   &problems)
            expect(list160.widths.level > list100.widths.level + 5,
                   "battery level column width grows at 160% zoom (100%=\(list100.widths.level), 160%=\(list160.widths.level))",
                   &problems)
            expect(list160.widths.duration > list100.widths.duration + 5,
                   "duration column width grows at 160% zoom (100%=\(list100.widths.duration), 160%=\(list160.widths.duration))",
                   &problems)

            // Zooming back down re-measures down to 100% widths.
            ZoomModel.shared.apply(percent: 100)
            let (_, listBack100) = cache.build(for: finished, store: store)
            expect(listBack100.widths == list100.widths,
                   "zooming back to 100% restores 100% column widths", &problems)

            return problems
        }
    }

    // MARK: - M24

    private static func shortcutTooltipsAndLabelsFollowCustomAndClearedBindings() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let catalog = AppShortcutCatalog.shared
            defer { catalog.apply(overrides: [:]) }

            catalog.apply(overrides: [:])
            expect(catalog.tooltip("Starts a focus session", for: .startFocus) == "Starts a focus session (⌥⌘N)",
                   "default tooltip includes default shortcut glyphs", &problems)
            expect(catalog.tooltip("Ends this session. Short runs are not kept.", for: .stopSession)
                   == "Ends this session. Short runs are not kept (⌥⌘S).",
                   "sentence tooltip places glyphs cleanly before trailing full stop", &problems)
            expect(catalog.tooltip("Open Settings", for: .openSettings) == "Open Settings (⌘,)",
                   "Settings tooltip reads default shortcut", &problems)
            expect(catalog.tooltip("Actual Size", for: .actualSize) == "Actual Size (⌘0)",
                   "Actual Size tooltip reads default shortcut", &problems)

            // Custom bindings propagate immediately to tooltips, keycaps, hints and tab labels.
            let customStart = AppShortcut(key: "r", modifiers: GlobalShortcut.option | GlobalShortcut.command)
            let customFind = AppShortcut(key: "f", modifiers: GlobalShortcut.option | GlobalShortcut.command)
            let customHistory = AppShortcut(key: "h", modifiers: GlobalShortcut.option | GlobalShortcut.command)
            let customAsk = AppShortcut(key: "l", modifiers: GlobalShortcut.command)
            catalog.apply(overrides: [
                AppShortcutAction.startFocus.rawValue: .custom(customStart),
                AppShortcutAction.findInHistory.rawValue: .custom(customFind),
                AppShortcutAction.showHistory.rawValue: .custom(customHistory),
                AppShortcutAction.askDaybook.rawValue: .custom(customAsk),
            ])

            expect(catalog.tooltip("Starts a focus session", for: .startFocus) == "Starts a focus session (⌥⌘R)",
                   "custom shortcut updates tooltip glyphs", &problems)
            expect(catalog.tooltip("Close Ask", for: .askDaybook) == "Close Ask (⌘L)",
                   "custom Ask shortcut updates Ask tooltip", &problems)
            expect(catalog.glyphs(for: .findInHistory) == "⌥⌘F",
                   "custom Find in History updates keycap glyphs", &problems)
            expect(HistoryFindBar.searchableHint.contains("Option-Command-F"),
                   "HistoryFindBar.searchableHint speaks the customised shortcut", &problems)
            expect(AppTab.review.accessibilityLabel(isSelected: true) == "Review, selected, Option-Command-H",
                   "AppTab accessibility label follows customised shortcut", &problems)

            // Cleared bindings omit parentheses cleanly everywhere (never "()").
            catalog.apply(overrides: [
                AppShortcutAction.startFocus.rawValue: .disabled,
                AppShortcutAction.stopSession.rawValue: .disabled,
                AppShortcutAction.findInHistory.rawValue: .disabled,
                AppShortcutAction.showHistory.rawValue: .disabled,
                AppShortcutAction.togglePomodoro.rawValue: .disabled,
                AppShortcutAction.actualSize.rawValue: .disabled,
            ])

            let clearedStart = catalog.tooltip("Starts a focus session", for: .startFocus)
            let clearedStop = catalog.tooltip("Ends this session. Short runs are not kept.", for: .stopSession)
            let clearedPomo = catalog.tooltip("Start Pomodoro", for: .togglePomodoro)
            let clearedZoom = catalog.tooltip("Actual Size", for: .actualSize)
            expect(clearedStart == "Starts a focus session" && !clearedStart.contains("()"),
                   "cleared shortcut omits empty parens: \(clearedStart)", &problems)
            expect(clearedStop == "Ends this session. Short runs are not kept." && !clearedStop.contains("()") && !clearedStop.contains(" ."),
                   "cleared sentence tooltip omits empty parens and stray space: \(clearedStop)", &problems)
            expect(clearedPomo == "Start Pomodoro" && clearedZoom == "Actual Size",
                   "cleared Pomodoro and Zoom tooltips stay clean", &problems)
            expect(catalog.glyphs(for: .findInHistory) == nil,
                   "cleared Find in History hides keycap pill", &problems)
            expect(!HistoryFindBar.searchableHint.contains("Command") && !HistoryFindBar.searchableHint.contains("puts the cursor here"),
                   "cleared Find in History omits stale shortcut from accessibility hint", &problems)
            expect(AppTab.review.accessibilityLabel(isSelected: true) == "Review, selected",
                   "cleared tab shortcut omits trailing command from accessibility label", &problems)

            return problems
        }
    }

    // MARK: - M25

    private static func floatingEditorPanelsScrollAtHighZoom() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let previousZoom = ZoomModel.shared.percent
            defer { ZoomModel.shared.apply(percent: previousZoom) }
            ZoomModel.shared.apply(percent: 160)

            let suite = "fc-selftest-m25-panels-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let store = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }
            for i in 1...6 {
                _ = store.saveActivity(SavedActivity(id: UUID(), name: "Pinned Task \(i)", workType: .deepWork))
            }

            let activityModel = ActivityEditorPanelModel()
            let activityState = ActivityEditorState()
            activityState.beginNew()
            let activityHost = NSHostingView(rootView: ActivityEditorPanelView(
                store: store, model: activityModel, editor: activityState, onClose: {}))
            let activityWindow = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: ActivityEditorPanel.width, height: 500),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false)
            activityWindow.isReleasedWhenClosed = false
            activityWindow.contentView = activityHost
            activityHost.frame = NSRect(x: 0, y: 0, width: ActivityEditorPanel.width, height: 500)
            activityHost.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.08)
            defer { activityWindow.close() }

            let activityScrolls = descendants(of: activityHost, matching: NSScrollView.self)
            expect(!activityScrolls.isEmpty,
                   "ActivityEditorPanelView wraps its body in a ScrollView at 160% zoom", &problems)
            if let scroll = activityScrolls.first, let docHeight = scroll.documentView?.frame.height {
                expect(docHeight > scroll.contentView.bounds.height,
                       "ActivityEditorPanelView ScrollView overflows and scrolls inside a compact 500pt panel at 160% zoom (doc=\(docHeight), clip=\(scroll.contentView.bounds.height))",
                       &problems)
            }

            let settings = SettingsModel(store: PersistenceStore(defaults: defaults),
                                         isTrackingEnabled: true,
                                         onChange: {},
                                         onTrackingChanged: { _ in })
            let categoryModel = CategoryEditorPanelModel()
            let categoryState = CategoryEditorState()
            categoryState.beginNew()
            let categoryHost = NSHostingView(rootView: CategoryEditorPanelView(
                model: settings, panelModel: categoryModel, editor: categoryState,
                onClose: {}, onSaved: { _, _ in }))
            let categoryWindow = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: CategoryEditorPanel.width, height: 500),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false)
            categoryWindow.isReleasedWhenClosed = false
            categoryWindow.contentView = categoryHost
            categoryHost.frame = NSRect(x: 0, y: 0, width: CategoryEditorPanel.width, height: 500)
            categoryHost.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.08)
            defer { categoryWindow.close() }

            let categoryScrolls = descendants(of: categoryHost, matching: NSScrollView.self)
            expect(!categoryScrolls.isEmpty,
                   "CategoryEditorPanelView wraps its body in a ScrollView at 160% zoom", &problems)
            if let scroll = categoryScrolls.first, let docHeight = scroll.documentView?.frame.height {
                expect(docHeight > scroll.contentView.bounds.height,
                       "CategoryEditorPanelView ScrollView overflows and scrolls inside a compact 500pt panel at 160% zoom (doc=\(docHeight), clip=\(scroll.contentView.bounds.height))",
                       &problems)
            }

            return problems
        }
    }

    // MARK: - M26

    private static func clearAgentHistoryRequiresConfirmation() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-m26-agent-clear-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let dir = SelfTest.scratchDirectory()
            let clock = TestClock(SelfTest.base)
            let prefs = AgentActivityPreferences(defaults: defaults)
            let archive = AgentActivityArchive(directory: dir)
            let model = AgentActivityModel(
                preferences: prefs,
                archive: archive,
                socketURL: nil,
                startsReceiver: false,
                now: { clock.value })

            model.setAdapterEnabled(true, id: "claude-code")
            let caps = AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: true)
            _ = model.ingest(AgentActivityEvent(
                schemaVersion: 1,
                provider: "claude",
                providerDisplayName: "Claude Code",
                adapterID: "claude-code",
                mode: .cliInteractive,
                sourceInstance: "term-1",
                sessionID: "sess-1",
                turnID: "turn-1",
                requestID: nil,
                eventType: .sessionStarted,
                waitKind: nil,
                resolution: nil,
                endReason: nil,
                timestamp: clock.value,
                eventID: nil,
                workspace: nil,
                sessionLink: nil,
                capabilities: caps))
            _ = model.ingest(AgentActivityEvent(
                schemaVersion: 1,
                provider: "claude",
                providerDisplayName: "Claude Code",
                adapterID: "claude-code",
                mode: .cliInteractive,
                sourceInstance: "term-1",
                sessionID: "sess-1",
                turnID: "turn-1",
                requestID: nil,
                eventType: .working,
                waitKind: nil,
                resolution: nil,
                endReason: nil,
                timestamp: clock.value,
                eventID: nil,
                workspace: nil,
                sessionLink: nil,
                capabilities: caps))
            clock.advance(180)
            _ = model.ingest(AgentActivityEvent(
                schemaVersion: 1,
                provider: "claude",
                providerDisplayName: "Claude Code",
                adapterID: "claude-code",
                mode: .cliInteractive,
                sourceInstance: "term-1",
                sessionID: "sess-1",
                turnID: "turn-1",
                requestID: nil,
                eventType: .turnIdle,
                waitKind: nil,
                resolution: nil,
                endReason: nil,
                timestamp: clock.value,
                eventID: nil,
                workspace: nil,
                sessionLink: nil,
                capabilities: caps))

            expect(model.todayAccounting.agentWorkingSeconds >= 179,
                   "recorded agent work exists before clear request (got \(model.todayAccounting.agentWorkingSeconds)s)",
                   &problems)

            // Requesting clear opens confirmation without deleting history.
            model.requestClearRecordedActivity()
            expect(model.pendingClearHistoryConfirmation && model.todayAccounting.agentWorkingSeconds >= 179,
                   "requestClearRecordedActivity opens confirmation without deleting recorded agent history",
                   &problems)

            // Cancelling keeps history intact.
            model.cancelClearRecordedActivity()
            expect(!model.pendingClearHistoryConfirmation && model.todayAccounting.agentWorkingSeconds >= 179,
                   "cancelling Clear Agent History preserves recorded agent history",
                   &problems)

            // Confirming clears history and closes the dialog flag.
            model.requestClearRecordedActivity()
            model.confirmClearRecordedActivity()
            expect(!model.pendingClearHistoryConfirmation && model.todayAccounting.agentWorkingSeconds == 0,
                   "confirming Clear Agent History deletes recorded agent history",
                   &problems)

            return problems
        }
    }

    // MARK: - M27

    #if !MAS_BUILD
    private static func agentToolsSetupSheetTracksPresentingHost() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-m27-agent-host-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let dir = SelfTest.scratchDirectory()
            let model = AgentActivityModel(
                preferences: AgentActivityPreferences(defaults: defaults),
                archive: AgentActivityArchive(directory: dir),
                socketURL: nil,
                startsReceiver: false)

            expect(!model.isPresentingSheet(on: .settings) && !model.isPresentingSheet(on: .mainWindow),
                   "neither host presents setup sheet initially", &problems)

            model.beginSetup(purpose: .turnOn, from: .settings)
            expect(model.isPresentingSheet(on: .settings) && !model.isPresentingSheet(on: .mainWindow),
                   "starting setup from Settings presents sheet only in Settings", &problems)

            // Dismiss callback from non-owning host must not tear down Settings' sheet.
            model.cancelSetup(from: .mainWindow)
            expect(model.isPresentingSheet(on: .settings),
                   "cancel from non-owning host leaves active sheet intact", &problems)

            model.cancelSetup(from: .settings)
            expect(!model.isPresentingSheet(on: .settings) && model.setupSession == nil,
                   "cancel from owning host dismisses Settings sheet", &problems)

            model.beginSetup(purpose: .turnOn, from: .mainWindow)
            expect(model.isPresentingSheet(on: .mainWindow) && !model.isPresentingSheet(on: .settings),
                   "starting setup from Main Window presents sheet only in Main Window", &problems)

            model.cancelSetup(from: .settings)
            expect(model.isPresentingSheet(on: .mainWindow),
                   "cancel from Settings does not tear down Main Window's sheet", &problems)

            model.cancelSetup(from: .mainWindow)
            expect(model.setupSession == nil,
                   "cancel from Main Window dismisses sheet cleanly", &problems)

            return problems
        }
    }
    #endif

    // MARK: - L9

    private static func cmd7FocusSessionControlsFromHistoryHandsOffFocus() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.store(for: .firstRun)
            defer { FixtureFactory.cleanUp() }
            let nav = MainWindowModel(opening: .review, store: store)

            let window = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 1_000, height: 120),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: StoryChromeBar(store: store, navigation: nav)
                .frame(width: 1_000))
            host.frame = NSRect(x: 0, y: 0, width: 1_000, height: 120)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            host.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.1)
            defer {
                window.orderOut(nil)
                window.close()
            }

            // While on History, Story's activity NSTextField is not mounted.
            let fieldsOnHistory = descendants(of: host, matching: NSTextField.self).filter(\.isEditable)
            expect(fieldsOnHistory.isEmpty,
                   "History chrome bar has no editable activity text field before Cmd-7", &problems)

            // Invoke Cmd-7 (`focusSessionControls`) from History.
            nav.focusSessionControls()
            host.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.15)
            host.layoutSubtreeIfNeeded()

            let fieldsOnStory = descendants(of: host, matching: NSTextField.self).filter(\.isEditable)
            expect(nav.workspace == .story && nav.focusRestorationRequest == nil,
                   "Cmd-7 switches to Story and consumes focusRestorationRequest", &problems)
            expect(!fieldsOnStory.isEmpty,
                   "Story chrome bar mounts FocusHero's editable activity text field after Cmd-7", &problems)
            expect(nav.activityFieldEngaged && (window.firstResponder is NSTextView),
                   "Cmd-7 from History lands keyboard focus in the mounted Story activity field (engaged=\(nav.activityFieldEngaged), firstResponder=\(String(describing: window.firstResponder)))",
                   &problems)

            // Also verify cold mount (e.g., Cmd-7 when the main window was closed and mounts with a pending request).
            let coldNav = MainWindowModel(opening: .review, store: store)
            coldNav.focusSessionControls()
            window.makeFirstResponder(nil)
            let coldHost = NSHostingView(rootView: StoryChromeBar(store: store, navigation: coldNav)
                .frame(width: 1_000))
            coldHost.frame = NSRect(x: 0, y: 0, width: 1_000, height: 120)
            window.contentView = coldHost
            coldHost.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.15)
            coldHost.layoutSubtreeIfNeeded()

            expect(coldNav.focusRestorationRequest == nil && coldNav.activityFieldEngaged && (window.firstResponder is NSTextView),
                   "Cmd-7 into a freshly mounted StoryChromeBar consumes the pending focus request and focuses the activity field (pending=\(String(describing: coldNav.focusRestorationRequest)), engaged=\(coldNav.activityFieldEngaged))",
                   &problems)

            return problems
        }
    }

    // MARK: - View hierarchy helpers

    private static func descendants<T: NSView>(of root: NSView, matching type: T.Type) -> [T] {
        var result: [T] = []
        if let matched = root as? T {
            result.append(matched)
        }
        for child in root.subviews {
            result.append(contentsOf: descendants(of: child, matching: type))
        }
        return result
    }
}
