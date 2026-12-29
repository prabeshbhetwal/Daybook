import Foundation

enum HistoryPagesChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Projects keep unfinished text across History pages, Today, window reopening and cancelled quit", draftsFollowPages),
        ("Project suggestions are read-only until accepted, assign only matching sessions and undo together", suggestionUndo),
        ("Weekly project bars clip a stretch at the week boundary", weeklyProjectBars),
        ("Agent charts union overlapping tools, split the day and exclude unknown waits from totals", agentChartIntervals),
        ("Opening a project session reveals its exact row in Timeline even after a filtered search", projectSessionOpensTimeline),
        ("Both week scopes draw seven slots and only future days stay empty", weekSlots),
        ("Agent breakdowns merge within each tool and project while parallel work can exceed the headline", breakdownAccounting),
        ("Finished work combines both saved types in date order without replacing either identity", finishedWorkOrder),
        ("Project cards advance to the new calendar week without a saved edit", projectWeekRollover),
    ]

    private static func draftsFollowPages() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let store = SessionStore(engine: SelfTest.makeEngine(clock), schedulesTicker: false, now: { clock.value })
            let navigation = MainWindowModel(store: store)
            let form = store.projectHistoryForm
            guard let project = store.createProject(named: "Field Guide") else { return ["project creation failed"] }
            navigation.showHistory(.projects)
            form.attach(to: store)
            form.select(project.id, projects: [project], now: clock.value)
            form.updateDraft { $0.note = "Check the next set of proof pages." }
            form.newProjectName = "Trail maps"
            form.disappear()
            navigation.showHistory(.agents)
            expect(navigation.sheet == nil && navigation.historyPage == .agents,
                   "Agents should fill History, sheet \(String(describing: navigation.sheet))", &problems)
            navigation.findInHistory()
            expect(navigation.historyPage == .timeline && navigation.hasPendingHistorySearchFocus,
                   "Find should open Timeline and request the search field, got \(navigation.historyPage)", &problems)
            navigation.open(tab: .today)
            navigation.revealApplication()
            navigation.showHistory(.projects)
            expect(navigation.workspace == .history && navigation.sheet == nil
                   && form.draft.note == "Check the next set of proof pages." && form.newProjectName == "Trail maps",
                   "Reopening Projects should keep both drafts, got \(form.unsavedPlaces)", &problems)
            let reply = store.prepareForTermination(quit: nil, isInteractive: true,
                                                    confirmLosingProjectDrafts: { false })
            expect(reply == .terminateCancel && store.holdsUnsavedWork,
                   "Cancel Quit should retain the project drafts and hold updates, got \(reply)", &problems)
            return problems
        }
    }

    private static func suggestionUndo() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            for (index, name) in ["Field Guide", "field guide", "Trail Survey"].enumerated() {
                let end = clock.value.addingTimeInterval(Double(index - 4) * 180)
                _ = engine.archive.append(SessionRecord(name: name, workType: .deepWork,
                    start: end.addingTimeInterval(-120), end: end, workSeconds: 120, pausedSpans: []))
            }
            let prior = store.projectHistorySnapshot(selectedProjectID: nil)
            guard let offer = prior.offers.first else { return ["no offer for the repeated session name"] }
            expect(prior.projects.isEmpty && prior.unassigned.count == 3 && offer.sessionCount == 2,
                   "Reading suggestions should leave all sessions unassigned, got \(prior.projects) and \(prior.unassigned.count)", &problems)
            expect(store.addSuggestedProject(offer), "One click should create the project and assign its sessions", &problems)
            let added = store.projectHistorySnapshot(selectedProjectID: nil)
            guard let project = added.projects.first else { return problems + ["suggested project was not created"] }
            let detail = store.projectHistorySnapshot(selectedProjectID: project.id)
            expect(detail.assigned.count == 2 && detail.unassigned.map(\.name) == ["Trail Survey"],
                   "Only the two matching sessions should be assigned, got \(detail.assigned.map(\.name))", &problems)
            expect(store.undoProjectHistory(), "Undo should remove the new project and its assignments", &problems)
            let undone = store.projectHistorySnapshot(selectedProjectID: nil)
            expect(undone.projects.isEmpty && undone.unassigned.count == 3 && undone.offers == prior.offers,
                   "Undo should restore the original suggestion and sessions, got \(undone.offers)", &problems)

            let bounds = DateInterval(start: clock.value.addingTimeInterval(-300), end: clock.value)
            let names = ProjectHistoryOffer.toolNames(in: [
                interval("codex-cli", .working, bounds, workspace: "/fixture/map-layout", label: "Map Layout"),
                interval("cursor", .working, bounds, workspace: "/fixture/private", label: "/fixture/private"),
                interval("claude-code", .working, bounds, workspace: "/fixture/private", label: "fixture-run-token")
            ])
            expect(names == ["Map Layout"], "Only a display name should become a project offer, got \(names)", &problems)
            return problems
        }
    }

    private static func weeklyProjectBars() -> [String] {
        var problems: [String] = []
        let calendar = SelfTest.gregorian.forPeriods
        guard let week = calendar.dateInterval(of: .weekOfYear, for: SelfTest.base) else {
            return ["the fixture has no calendar week"]
        }
        let start = week.start.addingTimeInterval(-30 * 60)
        let end = week.start.addingTimeInterval(30 * 60)
        let agent = AgentSpan(start: week.start, end: end, since: week.start, app: "com.apple.Terminal")
        let record = SessionRecord(name: "Field Guide", workType: .deepWork,
            start: start, end: end, workSeconds: 60 * 60, pausedSpans: [], agentSpans: [agent])
        let card = ProjectHistoryCard(records: [record], now: end, calendar: calendar)
        expect(card.weeks.count == 8, "the picture should show eight weeks, got \(card.weeks.count)", &problems)
        SelfTest.expectClose(card.weeks.dropLast().last?.focus ?? -1, 30 * 60,
                             "The prior week should keep its 30 minutes of human focus", &problems)
        SelfTest.expectClose(card.weeks.last?.focus ?? -1, 0,
                             "The current week's 30 minutes were agent-only", &problems)
        SelfTest.expectClose(card.agent, 30 * 60, "The card should show all 30 agent minutes", &problems)
        return problems
    }

    private static func projectWeekRollover() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.periodCalendarBase = SelfTest.gregorian
            let calendar = store.periodCalendar
            guard let boundary = calendar.dateInterval(of: .weekOfYear, for: clock.value)?.end else {
                return ["Could not find the start of the next week"]
            }
            clock.value = boundary.addingTimeInterval(-60)
            let record = SessionRecord(name: "Field Guide", workType: .deepWork,
                start: clock.value.addingTimeInterval(-1_800), end: clock.value, workSeconds: 1_800, pausedSpans: [])
            _ = engine.archive.append(record)
            guard let project = store.createProject(named: "Field Guide"),
                  store.assignSession(threadID: record.threadID, to: project.id) else {
                return ["Could not file the fixture session"]
            }
            let before = store.projectHistorySnapshot(selectedProjectID: nil)
            let revisions = store.projectHistoryRevisions
            clock.advance(120)
            expect(before.weekStart != store.projectHistoryWeekStart && revisions == store.projectHistoryRevisions,
                   "Crossing into the next week should invalidate only the calendar part of the snapshot", &problems)
            let after = store.projectHistorySnapshot(selectedProjectID: nil)
            let weeks = after.cards[project.id]?.weeks ?? []
            expect(after.weekStart == boundary && weeks.last?.start == boundary && weeks.last?.focus == 0
                   && weeks.dropLast().last?.focus == 1_800 && before.cards[project.id]?.weeks.last?.focus == 1_800,
                   "The card should move the recorded focus into last week, got \(weeks)", &problems)
            return problems
        }
    }

    private static func agentChartIntervals() -> [String] {
        var problems: [String] = []
        let calendar = SelfTest.gregorian.forPeriods
        let dayStart = calendar.startOfDay(for: SelfTest.base)
        func at(_ minute: Int) -> Date { dayStart.addingTimeInterval(Double(480 + minute) * 60) }
        func span(_ start: Int, _ end: Int) -> DateInterval { DateInterval(start: at(start), end: at(end)) }
        let events = [
            interval("codex-cli", .working, span(10, 50)),
            interval("claude-code", .working, span(25, 55)),
            interval("cursor", .working, span(40, 65)),
            interval("codex-cli", .waiting(.approval), span(50, 60)),
            interval("cursor", .waiting(.approval), span(55, 70)),
            interval("claude-code", .waiting(.approval), span(55, 80), certainty: .uncertainEnded),
        ]
        let bounds = DateInterval(start: dayStart, end: at(100))
        let clock = AgentHistoryChart(scope: .today, bounds: bounds, calendar: calendar,
                                      appUse: [span(0, 35)], laneSpans: [], intervals: events,
                                      outstanding: [], adaptersEnabled: true)
        expect(clock.lanes.first?.title == "You" && clock.lanes.count == 4,
               "Your lane should be followed by three tool lanes, got \(clock.lanes.map(\.title))", &problems)
        let unknown = clock.lanes.flatMap(\.tracks).flatMap { $0 }.filter { $0.kind == .unknown }
        expect(unknown.count == 1 && unknown.first?.bounds.duration == 0,
               "An unconfirmed wait should show a point with no duration, got \(unknown)", &problems)
        SelfTest.expectClose(clock.agent, 55 * 60, "The three tools' time should be unioned", &problems)
        SelfTest.expectClose(clock.both ?? -1, 25 * 60, "Shared time should be the intersection with app use", &problems)
        SelfTest.expectClose(clock.waited ?? -1, 20 * 60, "Overlapping confirmed waits should count once", &problems)
        let week = AgentHistoryChart(scope: .week, bounds: bounds, calendar: calendar,
                                     appUse: [span(0, 35)], laneSpans: [], intervals: events,
                                     outstanding: [], adaptersEnabled: true)
        if let column = week.days.first {
            SelfTest.expectClose(column.you, 10 * 60, "Only you should contribute 10 minutes", &problems)
            SelfTest.expectClose(column.both, 25 * 60, "Both should contribute 25 minutes", &problems)
            SelfTest.expectClose(column.agent, 30 * 60, "Only agents should contribute 30 minutes", &problems)
        } else {
            problems.append("Expected a day column")
        }
        return problems
    }

    private static func projectSessionOpensTimeline() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let start = clock.value.addingTimeInterval(-30 * 60)
            let record = SessionRecord(name: "Compare the trail maps", workType: .deepWork,
                                       start: start, end: clock.value, workSeconds: 30 * 60, pausedSpans: [])
            _ = engine.archive.append(record)
            guard let project = store.createProject(named: "Trail Survey"),
                  store.assignSession(threadID: record.threadID, to: project.id),
                  let session = store.projectHistorySnapshot(selectedProjectID: project.id).assigned.first else {
                return ["Could not assign the fixture session to its project"]
            }
            let navigation = MainWindowModel(store: store)
            navigation.showHistory(.timeline)
            store.setHistoryQuery("An unrelated activity")
            navigation.showHistory(.projects)
            navigation.showProjectSession(session)
            let pick = navigation.historySession
            expect(navigation.historyPage == .timeline && !store.historyFilter.isActive,
                   "Opening a project session should reveal Timeline without an unrelated filter", &problems)
            expect(pick?.thread == record.threadID && pick?.scrollID == navigation.historyScrollTarget,
                   "The exact assigned session should be selected and requested for scrolling, got \(String(describing: pick))",
                   &problems)
            return problems
        }
    }

    private static func weekSlots() -> [String] {
        var problems: [String] = []
        let calendar = SelfTest.gregorian.forPeriods
        guard let start = calendar.dateInterval(of: .weekOfYear, for: SelfTest.base)?.start,
              let wednesday = calendar.date(byAdding: .day, value: 2, to: start) else {
            return ["Could not build the fixture week"]
        }
        let now = wednesday.addingTimeInterval(12 * 3_600)
        for scope in [AgentHistoryScope.week, .lastWeek, .quarter] {
            guard let bounds = AgentHistory.bounds(scope: scope, now: now, calendar: calendar) else {
                return ["Could not build chart bounds"]
            }
            let chart = AgentHistoryChart(scope: scope, bounds: bounds, calendar: calendar, appUse: nil,
                                          laneSpans: [], intervals: [], outstanding: [], adaptersEnabled: false)
            let expected = scope == .quarter ? 90 : 7
            expect(chart.days.count == expected, "\(scope) needs \(expected) slots, got \(chart.days.count)", &problems)
            let blank = chart.days.filter(\.isFuture)
            expect(blank.count == (scope == .week ? 4 : 0) && blank.allSatisfy { $0.total == 0 },
                   "Only Thursday to Sunday are in the future, got \(blank.map(\.start))", &problems)
        }
        return problems
    }

    private static func breakdownAccounting() -> [String] {
        var problems: [String] = []
        let calendar = SelfTest.gregorian.forPeriods
        let start = calendar.startOfDay(for: SelfTest.base).addingTimeInterval(6 * 3_600)
        func span(_ lower: Int, _ upper: Int) -> DateInterval {
            DateInterval(start: start.addingTimeInterval(Double(lower) * 60),
                         end: start.addingTimeInterval(Double(upper) * 60))
        }
        let events = [
            interval("cursor", .working, span(0, 30), workspace: "/fixture/maps", label: "Maps"),
            interval("cursor", .working, span(10, 35), workspace: "/fixture/maps", label: "Maps"),
            interval("codex-cli", .working, span(15, 45), workspace: "/fixture/index", label: "Index"),
            interval("codex-cli", .working, span(0, 50), certainty: .uncertainEnded,
                     workspace: "/fixture/index", label: "Index"),
            interval("cursor", .waiting(.approval), span(35, 50)),
            interval("codex-cli", .waiting(.approval), span(45, 55)),
        ]
        let bounds = span(0, 60)
        let chart = AgentHistoryChart(scope: .today, bounds: bounds, calendar: calendar, appUse: nil,
                                      laneSpans: [], intervals: events, outstanding: [], adaptersEnabled: true)
        let projects = AgentHistory.projects(events, in: bounds)
        expect(chart.tools.map(\.id) == ["cursor", "codex-cli"], "The longest tool should lead, got \(chart.tools)", &problems)
        expect(chart.tools.map(\.work) == [35 * 60, 30 * 60], "Work within each tool should merge, got \(chart.tools)", &problems)
        expect(chart.tools.map(\.wait) == [15 * 60, 10 * 60], "Only confirmed waits count, got \(chart.tools)", &problems)
        expect(projects.map(\.name) == ["Maps", "Index"] && projects.map(\.seconds) == chart.tools.map(\.work),
               "These named projects should have the same scoped work as their tools, got \(projects)", &problems)
        SelfTest.expectClose(chart.agent, 45 * 60, "The headline unions parallel work between tools", &problems)
        SelfTest.expectClose(chart.waited ?? -1, 20 * 60, "The headline unions parallel waits between tools", &problems)
        return problems
    }

    private static func finishedWorkOrder() -> [String] {
        var problems: [String] = []
        let project = UUID()
        let sharedID = UUID()
        let older = ProjectHistoryWorkItem(id: sharedID, projectID: project, date: SelfTest.base,
                                           title: "Checked the route", detail: "Compared the printed map")
        let later = ProjectHistoryAccomplishment(id: sharedID, projectID: project,
                                                  date: SelfTest.base.addingTimeInterval(600), title: "Published the route")
        let entries = ProjectFinishedWork.ordered(work: [older], accomplishments: [later])
        expect(entries == [.accomplishment(later), .work(older)] && Set(entries.map(\.id)).count == 2,
               "The merged list should sort across types and keep both records, got \(entries)", &problems)
        return problems
    }

    private static func interval(_ tool: String, _ kind: AgentActivityIntervalKind, _ bounds: DateInterval,
                                 certainty: AgentIntervalCertainty = .confirmed,
                                 workspace: String? = nil, label: String? = nil) -> AgentActivityInterval {
        AgentActivityInterval(sessionKey: AgentSessionKey(provider: tool, mode: .cliInteractive,
                              sourceInstance: "fixture-host", sessionID: "fixture-run-token"),
                              providerDisplayName: tool, adapterID: tool, kind: kind, certainty: certainty,
                              start: bounds.start, end: bounds.end,
                              workspace: AgentWorkspace(path: workspace, displayName: label))
    }
}
