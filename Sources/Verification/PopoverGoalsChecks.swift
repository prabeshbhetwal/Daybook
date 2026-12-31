import Foundation

/// The menu-bar panel's goals card and checkmark use the same daily targets:
/// nothing when no goal is set, and each goal judged met from the same
/// category credit the Story rail shows.
enum PopoverGoalsChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("The panel's goals card has no rows without goals, and marks a goal met once its credit reaches it",
         goalsCardReadModel),
        ("The menu-bar goal checkmark clears at midnight and waits for today's targets",
         menuBarCheckmarkRollsOver),
    ]

    private static func goalsCardReadModel() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.anchoredNow())
            let start = clock.value
            let suite = "fc-selftest-popover-goals-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            defer { WorkTypeCatalog.shared.apply(customisations: []) }
            let directory = SelfTest.scratchDirectory()
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: directory, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let usage = AppUsageArchive(directory: directory, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)
            engine.start(workType: .deepWork, intent: "An hour with an app in use")
            clock.advance(3_600)
            usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                         start: start, end: start.addingTimeInterval(3_600), endReason: .appSwitch))

            WorkTypeCatalog.shared.apply(customisations: [], goals: [:])
            let none = store.categoryGoals(on: clock.value)
            expect(none.isEmpty, "no goal set should give no rows, got \(none.map(\.type.rawValue))", &problems)

            WorkTypeCatalog.shared.apply(customisations: [], goals: [WorkType.deepWork.rawValue: 2 * 3_600])
            let half = store.categoryGoals(on: clock.value)
            expect(half.count == 1 && half.first?.type == .deepWork,
                   "one Deep work row expected, got \(half.map(\.type.rawValue))", &problems)
            if let row = half.first {
                SelfTest.expectClose(row.achieved, 3_600, "the row should show the hour credited", &problems)
                expect(!row.isMet && abs(row.share - 0.5) < 0.01,
                       "an hour of two should be half and unmet, got share \(row.share) met \(row.isMet)", &problems)
            }

            WorkTypeCatalog.shared.apply(customisations: [], goals: [WorkType.deepWork.rawValue: 3_600])
            let met = store.categoryGoals(on: clock.value).first
            expect(met?.isMet == true && met?.share == 1,
                   "an hour against an hour should be met and full, got \(String(describing: met))", &problems)
            return problems
        }
    }

    private static func menuBarCheckmarkRollsOver() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let midnight = Calendar.current.dateInterval(of: .day, for: SelfTest.anchoredNow())?.end else {
                return ["could not resolve midnight"]
            }
            let start = midnight.addingTimeInterval(-1_500)
            let clock = TestClock(start)
            let suite = "fc-selftest-menubar-goal-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            persistence.dailyGoal = 600
            defer { WorkTypeCatalog.shared.apply(customisations: []) }

            let directory = SelfTest.scratchDirectory()
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: directory, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let usage = AppUsageArchive(directory: directory, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)
            WorkTypeCatalog.shared.apply(customisations: [], goals: [WorkType.deepWork.rawValue: 1_200])
            let label = MenuBarLabelModel(store: store)
            engine.start(workType: .deepWork, intent: "Focus across midnight")
            expect(store.catchUpWithEngine(), "the overnight session should start", &problems)

            func advance(_ seconds: TimeInterval) {
                let begin = clock.value
                clock.advance(seconds)
                usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                             start: begin, end: clock.value, endReason: .appSwitch))
                store.updateTimeDrivenFigures()
                expect(store.catchUpWithEngine(), "the updated menu-bar label should settle", &problems)
            }

            advance(1_200)
            expect(label.display.isMet, "both goals should be met before midnight", &problems)

            advance(360)
            expect(!label.display.isMet && !label.display.isIdle,
                   "midnight should clear the checkmark during the same running session", &problems)

            advance(600)
            expect(store.goal.isMet && store.unifiedGoalRows(on: clock.value).first?.isMet == false,
                   "today's overall goal should be met while Deep Work still has time to go", &problems)
            expect(!label.display.isMet, "an incomplete daily target should keep the checkmark hidden", &problems)

            advance(540)
            expect(label.display.isMet, "reaching today's targets should bring back the checkmark", &problems)
            return problems
        }
    }
}
