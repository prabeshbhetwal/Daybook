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
                    let view = HistoryTree(store: store, navigation: navigation)
                    // Tall enough that all closed roots are fully visible from initial mount.
                    withOffscreenHost(view, size: CGSize(width: 1_000, height: 1_600)) { host in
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

                        HistoryPerformance.counts.removeAll()
                        navigation.revealHistory(target: roots[1].id, focus: .row(roots[1].place))
                        HistoryPerformance.settle(host)
                        let forward = HistoryPerformance.counts["row.closed.body", default: 0]
                        expect(forward == 2,
                               "moving focus between two visible closed roots drew \(forward) closed rows (expected 2 of \(roots.count))",
                               &problems)
                        expect(navigation.historyFocus == .row(roots[1].place)
                               && link.focusedSpan == roots[1].place.span,
                               "forward focus transition did not update navigation and grid link", &problems)

                        HistoryPerformance.counts.removeAll()
                        navigation.revealHistory(target: roots[0].id, focus: .row(roots[0].place))
                        HistoryPerformance.settle(host)
                        let backward = HistoryPerformance.counts["row.closed.body", default: 0]
                        expect(backward == 2,
                               "moving focus back drew \(backward) closed rows (expected 2 of \(roots.count))",
                               &problems)
                        expect(navigation.historyFocus == .row(roots[0].place)
                               && link.focusedSpan == roots[0].place.span,
                               "backward focus transition did not update navigation and grid link", &problems)
                    }
                }
            }
        }
    }

    @MainActor
    private static func withPerformanceCounts(for store: SessionStore, _ body: () -> Void) {
        let priorStore = HistoryPerformance.measuredStore
        HistoryPerformance.measuredStore = store
        let priorEnabled = HistoryPerformance.enabled
        let priorLink = HistoryPerformance.hoverLink
        let priorCounts = HistoryPerformance.counts
        HistoryPerformance.enabled = true
        HistoryPerformance.hoverLink = nil
        HistoryPerformance.counts.removeAll()
        defer {
            HistoryPerformance.measuredStore = priorStore
            HistoryPerformance.enabled = priorEnabled
            HistoryPerformance.hoverLink = priorLink
            HistoryPerformance.counts = priorCounts
        }
        body()
    }

    @MainActor
    private static func withOffscreenHost<V: View>(_ view: V, size: CGSize, _ body: (NSView) -> Void) {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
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
        window.orderFront(nil)
        HistoryPerformance.settle(host)
        body(host)
    }
}
