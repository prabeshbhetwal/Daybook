import AppKit
import Foundation
import SwiftUI

/// Work and selection must follow the visible rows, even across deferred scrolls.
enum HistoryRowsPerformanceChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("ScrollTicket rejects filter switches before onChange, stale sessions, requests, lifetimes and pages", scrollTicketGuards),
        ("Search skips projecting empty-session appUse days and reuses one projection per displayed day", searchProjectionWork),
        ("Mounted HistoryTree seeds saved highlight and updates only the two closed roots on focus change", mountedTreeFocusAndSeed),
    ]

    static let keyboardTests: [(String, () -> [String])] = [
        ("Arrow keys preserve the open History day without refreshing its Story or rail", mountedOpenDayKeyboard),
        ("Go to Date accepts arrow keys and Return without a mouse click", datePickerKeyboard)
    ]

    private static func scrollTicketGuards() -> [String] {
        AskLookupChecks.withFixture { fixture, problems in
            MainActor.assumeIsolated {
                let store = fixture.store
                store.refreshReview()
                guard let record = fixture.engine.archive.records.first(where: { $0.name == "Parser" })
                else { problems.append("missing search target"); return }
                let day = store.periodCalendar.startOfDay(for: record.start)
                let sessionA = HistorySessionPick(thread: record.threadID, day: day)
                let sessionB = HistorySessionPick(thread: UUID(), day: day)
                let navigation = MainWindowModel(store: store)
                navigation.open(tab: .review)
                navigation.openHistory(day: day)
                navigation.selectHistory(session: sessionA.thread, on: day)

                // Issue scroll under Filter A, then switch to Filter B before onChange runs.
                store.setHistoryWorkType(.deepWork)
                store.setHistoryQuery("parser")
                navigation.revealHistory(target: sessionA.scrollID, focus: nil)
                let filterA = navigation.historyScrollFilter
                let ticket = HistoryTree.ScrollTicket(
                    generation: 1,
                    request: navigation.historyScrollRequest,
                    target: sessionA.scrollID,
                    filter: filterA,
                    session: sessionA
                )
                expect(ticket.takesKeyboardFocus && filterA.query == "parser"
                       && ticket.isCurrent(generation: 1, navigation: navigation, store: store),
                       "scroll ticket should capture and validate Filter A", &problems)
                let chartJump = HistoryTree.ScrollTicket(generation: 1, request: ticket.request,
                                                         target: JournalEntry.dayID(day), filter: filterA, session: nil)
                expect(!chartJump.takesKeyboardFocus, "chart jump redirected Return to the selected result", &problems)

                store.setHistoryQuery("thesis")
                expect(!ticket.isCurrent(generation: 1, navigation: navigation, store: store),
                       "changing store filter from A to B before onChange must invalidate Filter A ticket", &problems)
                let stampedWithB = HistoryTree.ScrollTicket(
                    generation: 1,
                    request: navigation.historyScrollRequest,
                    target: sessionA.scrollID,
                    filter: store.historyFilter,
                    session: sessionA
                )
                expect(!stampedWithB.isCurrent(generation: 1, navigation: navigation, store: store),
                       "stale request issued under Filter A must not validate when checked as Filter B", &problems)
                store.setHistoryQuery("parser")

                expect(!ticket.isCurrent(generation: 2, navigation: navigation, store: store),
                       "disappeared mount generation should invalidate ticket", &problems)

                navigation.selectHistory(session: sessionB.thread, on: day)
                let replaced = HistoryTree.ScrollTicket(generation: 1, request: navigation.historyScrollRequest,
                                                        target: sessionA.scrollID, filter: filterA,
                                                        session: navigation.historySession)
                expect(!replaced.isCurrent(generation: 1, navigation: navigation, store: store),
                       "a ticket for the previous target accepted the new selection", &problems)
                expect(!ticket.isCurrent(generation: 1, navigation: navigation, store: store),
                       "changed selected session should invalidate ticket", &problems)
                navigation.selectHistory(session: sessionA.thread, on: day)

                navigation.revealHistory(target: sessionA.scrollID, focus: nil)
                expect(!ticket.isCurrent(generation: 1, navigation: navigation, store: store),
                       "newer scroll request should invalidate ticket", &problems)

                let fresh = HistoryTree.ScrollTicket(
                    generation: 1,
                    request: navigation.historyScrollRequest,
                    target: sessionA.scrollID,
                    filter: navigation.historyScrollFilter,
                    session: sessionA
                )
                expect(fresh.isCurrent(generation: 1, navigation: navigation, store: store),
                       "the restored result was not visible", &problems)
                expect(store.setWorkType(.admin, threadID: sessionA.thread) &&
                       !fresh.isCurrent(generation: 1, navigation: navigation, store: store),
                       "a correction removed the result but left a pending scroll", &problems)
                expect(store.undoLastCorrection() && fresh.isCurrent(generation: 1, navigation: navigation, store: store),
                       "Undo did not restore the search target", &problems)
                navigation.showHistory(.projects)
                expect(!fresh.isCurrent(generation: 1, navigation: navigation, store: store),
                       "switching History page should invalidate ticket", &problems)
            }
        }
    }

    private static func searchProjectionWork() -> [String] {
        AskLookupChecks.withFixture { fixture, problems in
            MainActor.assumeIsolated {
                let store = fixture.store
                let calendar = store.periodCalendar
                let sessionDay = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: store.now()))!
                let extraStart = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: sessionDay)!
                let extraEnd = calendar.date(bySettingHour: 11, minute: 0, second: 0, of: sessionDay)!
                let extra = SessionRecord(name: "Notes", workType: .deepWork,
                                          start: extraStart, end: extraEnd, workSeconds: 3_600)
                if let error = fixture.engine.archive.append(extra) {
                    problems.append("could not append fixture session: \(error)")
                    return
                }
                store.refreshReview()
                let baseProjection = store.storyDayProjection(on: sessionDay, calendar: calendar)
                let daySessions = baseProjection.sessions.compactMap { entry -> DaySession? in
                    if case .session(let session) = entry { return session }
                    return nil
                }
                guard daySessions.count >= 2 else {
                    problems.append("fixture needs at least 2 sessions on \(sessionDay), got \(daySessions.count)")
                    return
                }
                let newerEmpty = calendar.startOfDay(for: store.now())
                let olderEmpty = calendar.date(byAdding: .day, value: -2, to: sessionDay)!
                let sessionUses = daySessions.prefix(2).map { session in
                    HistoryAppLens.SessionUse(
                        threadID: session.threadID,
                        day: sessionDay,
                        workType: session.workType,
                        span: DateInterval(start: session.start, end: max(session.end, session.start)),
                        seconds: 60,
                        recorded: max(session.worked, 60),
                        moments: []
                    )
                }
                let outsideUses = [newerEmpty, olderEmpty].map { day in
                    HistoryAppLens.OutsideUse(
                        day: day,
                        span: DateInterval(start: day.addingTimeInterval(3_600), duration: 120),
                        seconds: 120
                    )
                }
                let lens = HistoryAppLens(
                    bundleID: "com.apple.Safari",
                    sessions: sessionUses,
                    passing: [],
                    outside: outsideUses,
                    days: [
                        .init(day: olderEmpty, outside: 120),
                        .init(day: sessionDay, inSession: 120),
                        .init(day: newerEmpty, outside: 120),
                    ],
                    usedByDay: [:],
                    inSessionByType: [:],
                    hoursInSession: Array(repeating: 0, count: 24),
                    hoursOutside: Array(repeating: 0, count: 24),
                    alongside: [],
                    lastUsed: nil,
                    legacy: 0,
                    accurateFrom: nil
                )

                let orderedThreads = daySessions.prefix(2).sorted { $0.start > $1.start }.map(\.threadID)
                withPerformanceCounts(for: store) {
                    // Keyboard pick must skip outside-only days in both directions.
                    let firstPick = HistorySearchList.pick(after: nil, by: 1, store: store, entries: [], lens: lens)
                    expect(firstPick?.day == sessionDay && firstPick?.thread == orderedThreads[0],
                           "forward pick did not land on the first session: \(String(describing: firstPick))", &problems)
                    let forwardCalls = HistoryPerformance.counts["story.projection", default: 0]
                    expect(forwardCalls == 1,
                           "forward pick projected \(forwardCalls) days instead of 1", &problems)

                    HistoryPerformance.counts.removeAll()
                    let lastPick = HistorySearchList.pick(after: nil, by: -1, store: store, entries: [], lens: lens)
                    expect(lastPick?.day == sessionDay && lastPick?.thread == orderedThreads[1],
                           "backward pick did not land on the last session: \(String(describing: lastPick))", &problems)
                    let backwardCalls = HistoryPerformance.counts["story.projection", default: 0]
                    expect(backwardCalls == 1,
                           "backward pick projected \(backwardCalls) days instead of 1", &problems)

                    // Rendering a displayed appUse day with 2 sessions must reuse one projection.
                    let navigation = MainWindowModel(store: store)
                    navigation.open(tab: .review)
                    let singleDayLens = HistoryAppLens(
                        bundleID: lens.bundleID,
                        sessions: sessionUses,
                        passing: [],
                        outside: [],
                        days: [.init(day: sessionDay, inSession: 120)],
                        usedByDay: [:],
                        inSessionByType: [:],
                        hoursInSession: lens.hoursInSession,
                        hoursOutside: lens.hoursOutside,
                        alongside: [],
                        lastUsed: nil,
                        legacy: 0,
                        accurateFrom: nil
                    )
                    let view = HistorySearchList(store: store, navigation: navigation, entries: [],
                                                 lens: singleDayLens, appName: "Safari")
                    HistoryPerformance.counts.removeAll()
                    withOffscreenHost(view, size: CGSize(width: 900, height: 800)) { _ in
                        let renderCalls = HistoryPerformance.counts["story.projection", default: 0]
                        let renders = HistoryPerformance.counts["search.day.body", default: 0]
                        expect(renders > 0 && renderCalls == renders,
                               "a two-session result took \(renderCalls) day projections for \(renders) renders",
                               &problems)
                    }
                }
            }
        }
    }

    private static func mountedTreeFocusAndSeed() -> [String] {
        AskLookupChecks.withFixture(extraThesisDays: 90) { fixture, problems in
            MainActor.assumeIsolated {
                let store = fixture.store
                store.refreshReview()
                let roots = store.historyRows(under: nil)
                guard roots.count >= 4 else {
                    problems.append("fixture needs at least 4 root rows, got \(roots.count)")
                    return
                }
                let navigation = MainWindowModel(store: store)
                navigation.open(tab: .review)
                navigation.navigateHistory(to: nil)
                navigation.revealHistory(target: roots[0].id, focus: .row(roots[0].place))

                withPerformanceCounts(for: store) {
                    let settings = SettingsModel(store: fixture.engine.store, isTrackingEnabled: true,
                                                 onChange: {}, onTrackingChanged: { _ in },
                                                 dataDirectory: fixture.directories[0], backupRoot: fixture.directories[0])
                    let view = HistoryPages(store: store, navigation: navigation, settings: settings)
                    // Tall enough that all closed roots are fully visible from initial mount.
                    withOffscreenHost(view, size: CGSize(width: 1_400, height: 1_600)) { host in
                        guard let link = HistoryPerformance.hoverLink else {
                            problems.append("HistoryTree did not attach a HistoryGridLink to the mounted grid")
                            return
                        }
                        expect(link.focusedSpan == roots[0].place.span,
                               "mounted HistoryTree did not seed link.focusedSpan from saved focus", &problems)
                        expect(link.initialFocus == roots[0].place.span,
                               "the grid drew before the saved highlight was available", &problems)

                        // Engage keyboard focus once during setup before measuring transitions.
                        navigation.revealHistory(target: roots[0].id, focus: .row(roots[0].place))
                        guard HistoryGridPerformanceChecks.settledOverview(host, afterSelection: true) else {
                            problems.append("the initial History scroll did not settle")
                            return
                        }

                        var highlights: [HistoryPlace: Bool] = [:]
                        link.recordFocus = { highlights[$0] = $1 }
                        defer { link.recordFocus = nil }
                        HistoryPerformance.counts.removeAll()
                        navigation.revealHistory(target: roots[1].id, focus: .row(roots[1].place))
                        HistoryPerformance.settle(host)
                        let forward = HistoryPerformance.counts["row.closed.body", default: 0]
                        expect(forward == 2,
                               "moving focus between two visible closed roots drew \(forward) closed rows (expected 2 of \(roots.count))",
                               &problems)
                        expect(highlights == [roots[0].place: false, roots[1].place: true],
                               "unexpected highlight updates moving forward", &problems)
                        expect(navigation.historyFocus == .row(roots[1].place)
                               && link.focusedSpan == roots[1].place.span,
                               "forward focus transition did not update navigation and grid link", &problems)

                        highlights.removeAll()
                        HistoryPerformance.counts.removeAll()
                        navigation.revealHistory(target: roots[0].id, focus: .row(roots[0].place))
                        HistoryPerformance.settle(host)
                        let backward = HistoryPerformance.counts["row.closed.body", default: 0]
                        expect(backward == 2,
                               "moving focus back drew \(backward) closed rows (expected 2 of \(roots.count))",
                               &problems)
                        expect(highlights == [roots[1].place: false, roots[0].place: true],
                               "unexpected highlight updates moving back", &problems)
                        expect(navigation.historyFocus == .row(roots[0].place)
                               && link.focusedSpan == roots[0].place.span,
                               "backward focus transition did not update navigation and grid link", &problems)

                        store.setHistoryQuery("Parser")
                        HistoryPerformance.settle(host)
                        var firstHighlight: Bool?
                        link.recordFocus = { place, focused in
                            if place == roots[0].place, firstHighlight == nil { firstHighlight = focused }
                        }
                        store.clearHistoryFilters()
                        HistoryPerformance.settle(host)
                        expect(firstHighlight == true, "the saved row lost its first highlight on return", &problems)
                    }
                }
            }
        }
    }

    private static func mountedOpenDayKeyboard() -> [String] {
        AskLookupChecks.withFixture { fixture, problems in
            MainActor.assumeIsolated {
                let store = fixture.store
                let day = fixture.calendar.startOfDay(for: fixture.clock.value)
                fixture.clock.value = day.addingTimeInterval(43_200)
                let record = SessionRecord(name: "Open day", workType: .deepWork,
                                           start: day.addingTimeInterval(3_600), end: day.addingTimeInterval(4_200),
                                           workSeconds: 600)
                guard fixture.engine.archive.append(record) == nil else {
                    problems.append("could not add the open-day fixture session")
                    return
                }
                store.refreshReview()
                let navigation = MainWindowModel(store: store)
                navigation.open(tab: .review)
                navigation.openHistory(day: day)
                let open = navigation.historyOpen
                guard let place = open.last, place.level == .day,
                      let parent = open.dropLast().last,
                      store.historyRows(under: parent).first?.place == place else {
                    problems.append("fixture needs the open day immediately after its parent")
                    return
                }
                let settings = SettingsModel(store: fixture.engine.store, isTrackingEnabled: true,
                                             onChange: {}, onTrackingChanged: { _ in },
                                             dataDirectory: fixture.directories[0], backupRoot: fixture.directories[0])
                withPerformanceCounts(for: store) {
                    let view = HistoryPages(store: store, navigation: navigation, settings: settings)
                    withOffscreenHost(view, size: CGSize(width: 1_200, height: 1_600), takesKeyFocus: true) { host in
                        guard let window = host.window else {
                            problems.append("the History workspace has no keyboard host")
                            return
                        }
                        navigation.revealHistory(target: place.id, focus: .row(place))
                        HistoryPerformance.settle(host)
                        let before = store.historyStripEntries(on: day)
                        guard !before.isEmpty, HistoryPerformance.openDayEntries == before,
                              HistoryPerformance.counts["story.rail.body", default: 0] > 0 else {
                            problems.append("the mounted Story and rail did not read the open day's evidence")
                            return
                        }

                        for _ in 0..<2 {
                            for (key, character, expected) in [(126, "\u{F700}", parent), (125, "\u{F701}", place)] {
                                HistoryPerformance.counts.removeAll()
                                guard sendKey(UInt16(key), character, to: window) else {
                                    problems.append("could not construct an arrow-key event")
                                    return
                                }
                                HistoryPerformance.settle(host)
                                expect(navigation.historyOpen == open && navigation.historyFocus == .row(expected)
                                       && navigation.historySession == nil,
                                       "key \(key) changed the open day or missed its expected focus", &problems)
                                let projections = HistoryPerformance.counts["story.projection", default: 0]
                                let journalRailBodies = HistoryPerformance.counts["rail.body", default: 0]
                                let dayRailBodies = HistoryPerformance.counts["story.rail.body", default: 0]
                                expect(projections == 0 && journalRailBodies == 0 && dayRailBodies == 0,
                                       "key \(key) triggered \(projections) Story projections, "
                                       + "\(journalRailBodies) journal rail renders and \(dayRailBodies) day rail renders",
                                       &problems)
                            }
                        }

                        HistoryPerformance.counts.removeAll()
                        guard store.setWorkType(.learning, threadID: record.threadID) else {
                            problems.append("could not edit the open-day fixture session")
                            return
                        }
                        HistoryPerformance.settle(host)
                        let updated = store.historyStripEntries(on: day)
                        expect(updated != before && HistoryPerformance.openDayEntries == updated
                               && HistoryPerformance.counts["story.rail.body", default: 0] > 0
                               && navigation.historyOpen == open && navigation.historyFocus == .row(place),
                               "the open Story or rail missed the session edit, or navigation changed", &problems)

                        HistoryPerformance.counts.removeAll()
                        expect(store.undoLastCorrection(), "could not undo the open-day correction", &problems)
                        HistoryPerformance.settle(host)
                        expect(HistoryPerformance.openDayEntries == before
                               && HistoryPerformance.counts["story.rail.body", default: 0] > 0,
                               "Undo left the Story or rail showing a stale category", &problems)

                        HistoryPerformance.counts.removeAll()
                        let pick = HistorySessionPick(thread: record.threadID, day: day)
                        navigation.selectHistory(session: pick.thread, on: pick.day)
                        HistoryPerformance.settle(host)
                        expect(navigation.historyOpen == open && navigation.historySession == pick
                               && HistoryPerformance.counts["sessionRail.body", default: 0] > 0,
                               "selecting a session on the open day did not mount its rail", &problems)

                        HistoryPerformance.counts.removeAll()
                        navigation.navigateHistory(to: place)
                        HistoryPerformance.settle(host)
                        expect(navigation.historyOpen == open && navigation.historySession == nil
                               && HistoryPerformance.counts["story.rail.body", default: 0] > 0,
                               "clearing the session on the open day did not restore the day rail", &problems)

                        navigation.navigateHistory(to: parent)
                        HistoryPerformance.settle(host)
                        expect(HistoryPerformance.counts["periodRail.body", default: 0] > 0,
                               "folding the day did not show the period summary", &problems)
                        HistoryPerformance.counts.removeAll()
                        navigation.openHistory(day: day)
                        HistoryPerformance.settle(host)
                        expect(HistoryPerformance.counts["story.rail.body", default: 0] > 0,
                               "reopening the day did not restore its summary", &problems)

                        navigation.findInHistory()
                        HistoryPerformance.settle(host)
                        expect(!navigation.hasPendingHistorySearchFocus,
                               "the mounted tree missed the Find command", &problems)
                        store.setHistoryQuery("Open day")
                        HistoryPerformance.settle(host)
                        HistoryPerformance.counts.removeAll()
                        navigation.selectHistory(session: pick.thread, on: day)
                        HistoryPerformance.settle(host)
                        expect(HistoryPerformance.counts["sessionRail.body", default: 0] > 0,
                               "the selected search result did not show its session", &problems)
                        HistoryPerformance.counts.removeAll()
                        navigation.navigateHistory(to: place)
                        HistoryPerformance.settle(host)
                        expect(store.historyFilter.isActive && HistoryPerformance.counts["searchRail.body", default: 0] > 0,
                               "clearing the picked result did not restore the search summary", &problems)

                        // Find on another page must take precedence over restoring the saved pick.
                        navigation.selectHistory(session: pick.thread, on: day)
                        HistoryPerformance.settle(host)
                        navigation.showHistory(.projects)
                        HistoryPerformance.settle(host)
                        let previousScroll = navigation.historyScrollRequest
                        navigation.findInHistory()
                        HistoryPerformance.settle(host)
                        expect(navigation.historyPage == .timeline && !navigation.hasPendingHistorySearchFocus
                               && navigation.historyScrollRequest == previousScroll && window.firstResponder is NSTextView,
                               "Find from Projects lost the editor to a saved result", &problems)
                    }
                }
            }
        }
    }

    @MainActor
    private static func sendKey(_ code: UInt16, _ character: String, to window: NSWindow) -> Bool {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                           modifierFlags: code == 36 ? [] : [.function, .numericPad],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: character,
                                           charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)
        else { return false }
        window.sendEvent(event)
        return true
    }

    private static func datePickerKeyboard() -> [String] {
        MainActor.assumeIsolated {
            let calendar = Calendar.current.forPeriods
            let day = calendar.startOfDay(for: SelfTest.base)
            let previous = calendar.date(byAdding: .day, value: -1, to: day)!
            for withField in [false, true] {
                var picks: [Date] = []
                let picker = DayPickerCalendar(selected: day, earliest: nil, goal: 3_600, calendar: calendar,
                                               facts: { _ in [:] }, onPick: { picks.append($0) })
                // A default button can forward both keys even if the grid never took focus.
                let content = VStack {
                    if withField { TextField("Find", text: .constant("")) }
                    picker
                }
                withOffscreenHost(content, size: CGSize(width: 720, height: 840), takesKeyFocus: true) { host in
                    guard let window = host.window, sendKey(123, "\u{F702}", to: window) else { return }
                    HistoryPerformance.settle(host)
                    _ = sendKey(36, "\r", to: window)
                    HistoryPerformance.settle(host)
                }
                if picks != [previous] {
                    return ["Arrow Left and Return missed the previous day (competing field: \(withField))"]
                }
            }
            return []
        }
    }

    @MainActor
    private static func withPerformanceCounts(for store: SessionStore, _ body: () -> Void) {
        let priorStore = HistoryPerformance.measuredStore
        HistoryPerformance.measuredStore = store
        let priorEnabled = HistoryPerformance.enabled
        let priorLink = HistoryPerformance.hoverLink
        let priorCounts = HistoryPerformance.counts
        let priorEntries = HistoryPerformance.openDayEntries
        HistoryPerformance.enabled = true
        HistoryPerformance.hoverLink = nil
        HistoryPerformance.counts.removeAll()
        HistoryPerformance.openDayEntries = nil
        defer {
            HistoryPerformance.measuredStore = priorStore
            HistoryPerformance.enabled = priorEnabled
            HistoryPerformance.hoverLink = priorLink
            HistoryPerformance.counts = priorCounts
            HistoryPerformance.openDayEntries = priorEntries
        }
        body()
    }

    @MainActor
    private static func withOffscreenHost<V: View>(_ view: V, size: CGSize, takesKeyFocus: Bool = false,
                                                  _ body: (NSView) -> Void) {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                              styleMask: takesKeyFocus ? .titled : .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.close()
        }
        let host = NSHostingView(rootView: view.transaction {
            $0.disablesAnimations = true
            $0.animation = nil
        })
        window.contentView = host
        if takesKeyFocus { window.makeKeyAndOrderFront(nil) }
        else { window.orderFront(nil) }
        HistoryPerformance.settle(host)
        body(host)
    }
}
