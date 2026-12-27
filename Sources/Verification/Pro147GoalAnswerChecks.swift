import Foundation

/// Goals and focus rules where a day ends with something still open: a question
/// answered after the day closed, a session running through midnight, and one
/// ending exactly on it.
enum Pro147GoalAnswerChecks: CheckSuite {
    private typealias Goals = Pro147GoalsChecks

    static let tests: [(String, () -> [String])] = [
        ("An answer about time away given after its day closed fills that day's goal, and Undo takes it back",
         lateAnswerFillsTheGoal),
        ("Only the focus goals an answer moved are judged again", onlyMovedGoalsChange),
        ("A session running past midnight counts the same before and after Stop once its category is turned off",
         liveAndSavedFocusAgree),
        ("A session ending at midnight leaves the next day a day off", midnightEndIsNotWork),
    ]

    private static func lateAnswerFillsTheGoal() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let harness = Goals.makeHarness() else { return ["could not create isolated defaults"] }
            defer { harness.cleanUp() }
            let engine = harness.store.engine
            harness.persistence.longAwayCap = 3_600
            harness.persistence.dailyGoalItems = [
                DailyGoalItem(target: .category(WorkType.deepWork.rawValue), kind: .target, seconds: 3_600)]
            harness.store.recordGoalResultsIfNewDay()

            // 58 minutes of work, an absence asked about on return, then an hour and more away with the
            // question unanswered: the session ends and the question waits on its day.
            let start = Goals.day(0).addingTimeInterval(10 * 3_600)
            harness.clock.value = start
            engine.start(workType: .deepWork, intent: "Coding")
            engine.transition(on: .appActivated(bundleID: "com.microsoft.VSCode", name: "Code"))
            harness.clock.advance(4_180)
            engine.transition(on: .idleObserved(seconds: 700))
            harness.clock.advance(300)
            engine.transition(on: .appActivated(bundleID: "com.anthropic.claudefordesktop", name: "Claude"))
            harness.clock.advance(700)
            engine.transition(on: .idleObserved(seconds: 1_700))
            harness.clock.advance(3_000)
            engine.transition(on: .idleObserved(seconds: 4_700))
            guard engine.state == .idle, let question = engine.lastAwayDecision, !question.isResolved else {
                return ["the fixture left \(engine.state), not an ended session with its question waiting"]
            }
            // App use ran on for two minutes past the last key.
            harness.usage.record(Goals.use("com.microsoft.VSCode", "Code", start, minutes: 60))

            harness.clock.value = Goals.day(1).addingTimeInterval(3_600)
            harness.store.recordGoalResultsIfNewDay()
            func closed() -> DailyGoalResult? { harness.persistence.goalResultsByDay[Goals.key(0)]?.first }
            expect(closed()?.met == false && abs((closed()?.counted ?? 0) - 3_480) < 1,
                   "58m of a 60m goal closed as \(String(describing: closed()))", &problems)

            expect(harness.store.applyAwayDecision(.mergeTime, reviewing: true, expectedID: question.id),
                   "the late answer was refused: \(engine.awayDecisionError ?? "no reason")", &problems)
            expect(closed()?.met == true && abs((closed()?.counted ?? 0) - 3_600) < 1,
                   "with the two minutes counted the goal reads \(String(describing: closed()))", &problems)

            expect(harness.store.undoAwayDecision(expectedID: engine.lastAwayDecision?.id), "Undo was refused", &problems)
            expect(closed()?.met == false && abs((closed()?.counted ?? 0) - 3_480) < 1,
                   "after Undo the goal reads \(String(describing: closed()))", &problems)

            // Calling it a break adds no focus, so the day keeps its verdict.
            let before = harness.persistence.goalResultsByDay
            expect(harness.store.applyAwayDecision(.tookBreak, reviewing: true, expectedID: engine.lastAwayDecision?.id),
                   "calling it a break was refused", &problems)
            expect(harness.persistence.goalResultsByDay == before, "a break changed a closed day", &problems)
            return problems
        }
    }

    private static func onlyMovedGoalsChange() -> [String] {
        var problems: [String] = []
        func result(_ target: DailyGoalTarget, _ kind: DailyGoalKind, paused: Bool? = nil) -> DailyGoalResult {
            DailyGoalResult(goalID: UUID(), target: target, kind: kind, amount: 600, counted: 540, met: false, paused: paused)
        }
        let coding = DailyGoalTarget.activity("coding"), reading = DailyGoalTarget.category("custom.reading")
        let day = [result(coding, .target), result(reading, .target), result(coding, .limit),
                   result(coding, .target, paused: true)]
        let moved = GoalDayResults.movingFocus(in: day, from: [coding: 100, reading: 50], to: [coding: 160, reading: 50])
        expect(moved?.first?.counted == 600 && moved?.first?.met == true,
               "a minute more read \(String(describing: moved?.first))", &problems)
        expect(moved.map { Array($0.dropFirst()) } == Array(day.dropFirst()), "a goal the answer did not move changed", &problems)
        expect(GoalDayResults.movingFocus(in: day, from: [coding: 100], to: [coding: 100]) == nil,
               "an answer that moved nothing rewrote the day", &problems)
        return problems
    }

    private static func liveAndSavedFocusAgree() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let harness = Goals.makeHarness() else { return ["could not create isolated defaults"] }
            defer { harness.cleanUp() }
            let engine = harness.store.engine
            let on = WorkTypeDefinition(id: "custom.reading", name: "Reading list", symbolName: "book", hue: .blue)
            var off = on
            off.countsTowardFocus = false
            func use(_ definition: WorkTypeDefinition) {
                harness.persistence.workTypeDefinitions = [definition]
                WorkTypeCatalog.shared.apply(customisations: [definition])
            }
            use(on)
            harness.clock.value = Goals.day(0).addingTimeInterval(-3_600)
            engine.start(workType: WorkType(rawValue: on.id), intent: "Novel")
            harness.clock.value = Goals.day(0).addingTimeInterval(1_800)
            use(off.keepingFocusRule(of: on, changedOn: Goals.day(0)))
            guard engine.state != .idle, engine.activeWorkType.rawValue == on.id else {
                return ["the fixture has no session running in the category"]
            }

            let bothDays = DateInterval(start: Goals.day(-1), end: Goals.day(1))
            let live = harness.store.storyFocusedSeconds(in: bothDays)
            let liveYesterday = harness.store.storyRunningFocusSeconds(on: Goals.day(-1))
            expect(abs(live - 5_400) < 1 && abs(liveYesterday - 3_600) < 1,
                   "running, it counts \(live)s, \(liveYesterday)s of it yesterday", &problems)
            _ = engine.stop()
            let saved = harness.store.storyFocusedSeconds(in: bothDays)
            expect(abs(saved - live) < 1, "Stop moved the focus from \(live)s to \(saved)s", &problems)

            // One begun after the change does not count, running or saved.
            engine.start(workType: WorkType(rawValue: on.id), intent: "Novel")
            harness.clock.advance(1_800)
            expect(abs(harness.store.storyFocusedSeconds(in: bothDays) - saved) < 1, "a session begun today counts", &problems)
            _ = engine.stop()
            expect(abs(harness.store.storyFocusedSeconds(in: bothDays) - saved) < 1, "a session saved today counts", &problems)
            return problems
        }
    }

    private static func midnightEndIsNotWork() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let toMidnight = Goals.focus(Goals.day(-1).addingTimeInterval(-3_600), minutes: 60)
        expect(GoalDayResults.focusDays([toMidnight], calendar: calendar) == [Goals.day(-2)],
               "an hour ending at midnight marks \(GoalDayResults.focusDays([toMidnight], calendar: calendar))", &problems)
        let through = Goals.focus(Goals.day(-1).addingTimeInterval(-3_600), minutes: 90)
        expect(GoalDayResults.focusDays([through], calendar: calendar) == [Goals.day(-2), Goals.day(-1)],
               "half an hour past midnight was missed", &problems)
        // Paused from midnight on, so nothing was worked on the second day.
        let midnight = Goals.day(-1)
        let paused = SessionRecord(name: "", workType: .deepWork, start: midnight.addingTimeInterval(-3_600),
                                   end: midnight.addingTimeInterval(3_600), workSeconds: 3_600,
                                   pausedSpans: [DateInterval(start: midnight, duration: 3_600)])
        expect(GoalDayResults.focusDays([paused], calendar: calendar) == [Goals.day(-2)], "a paused hour marks a day", &problems)
        // Every day of a longer record counts, not only its first and last.
        let long = Goals.focus(Goals.day(-5).addingTimeInterval(-3_600), minutes: 50 * 60)
        expect(GoalDayResults.focusDays([long], calendar: calendar).isSuperset(of: (-6 ... -4).map { Goals.day($0) }),
               "a day inside a long record was missed", &problems)
        return problems
    }
}
