import Combine
import Foundation

/// Regression checks for the lean-architecture & clock-isolation pass:
/// verifies 1 Hz ticking updates `SessionClockModel` without invalidating
/// `SessionStore`, advances `liveMinuteTick` on minute rollovers, and keeps
/// `MenuBarLabelModel` in sync with `store.clock`.
enum LeanArchitectureChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("1 Hz session and break ticks notify SessionClockModel without invalidating SessionStore",
         clockTicksDoNotInvalidateStore),
        ("MenuBarLabelModel updates when SessionClockModel ticks without SessionStore changing",
         menuBarFollowsClockModel),
    ]

    private static func clockTicksDoNotInvalidateStore() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            // Start cleanly at :05 past the minute so 5 seconds of ticks stay inside the same minute.
            let baseMinute = Calendar.current.dateInterval(of: .minute, for: SelfTest.base)?.start ?? SelfTest.base
            let clock = TestClock(baseMinute.addingTimeInterval(5))
            let engine = SelfTest.makeEngine(clock)
            let usageDir = SelfTest.scratchDirectory()
            let usage = AppUsageArchive(directory: usageDir, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: AppUsageTracker(archive: usage, ownBundleID: "fc.clock.test",
                                                  idle: .disabled, now: { clock.value }), usage: usage)
            store.setDashboardVisible(true)
            engine.start(workType: .deepWork, intent: "Clock isolation")
            store.refresh()
            // Settle initial minute state before counting 1 Hz ticks.
            store.updateTimeDrivenFigures()

            var storeChanges = 0
            var clockChanges = 0
            let storeSub = store.objectWillChange.sink { _ in storeChanges += 1 }
            let clockSub = store.clock.objectWillChange.sink { _ in clockChanges += 1 }
            defer { storeSub.cancel(); clockSub.cancel() }

            let startMinuteTick = store.liveMinuteTick
            for _ in 0..<5 {
                clock.advance(1)
                store.updateTimeDrivenFigures()
            }
            expect(clockChanges > 0,
                   "SessionClockModel should publish on 1 Hz ticks, got \(clockChanges)", &problems)
            expect(storeChanges == 0,
                   "SessionStore must not publish on intra-minute 1 Hz ticks, got \(storeChanges)", &problems)
            SelfTest.expectClose(store.clock.elapsed, 5, "clock.elapsed advances to 5s", &problems)
            SelfTest.expectClose(store.clock.stretchToday, 5, "clock.stretchToday advances to 5s", &problems)
            expect(store.liveMinuteTick == startMinuteTick,
                   "liveMinuteTick should not advance inside the same minute", &problems)

            // Crossing a minute boundary advances `liveMinuteTick` once.
            clock.advance(60)
            store.updateTimeDrivenFigures()
            expect(store.liveMinuteTick == startMinuteTick + 1,
                   "liveMinuteTick should advance once across a minute boundary, got \(store.liveMinuteTick)",
                   &problems)

            // Break countdown ticking also notifies only `store.clock`.
            expect(engine.startBreak(length: 5 * 60), "startBreak should succeed", &problems)
            store.refresh()
            storeChanges = 0
            clockChanges = 0
            clock.advance(1)
            store.runTick()
            expect(clockChanges > 0,
                   "SessionClockModel should publish on break countdown ticks", &problems)
            expect(storeChanges == 0,
                   "SessionStore must not publish on 1 Hz break countdown ticks, got \(storeChanges)", &problems)
            return problems
        }
    }

    private static func menuBarFollowsClockModel() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            engine.store.menuBarShowsTime = true
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            engine.start(workType: .deepWork, intent: "Menu bar clock")
            store.refresh()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            let model = MenuBarLabelModel(store: store)
            let initialTime = model.display.time

            // Advance by 2 minutes and update only clock figures (no store.objectWillChange).
            clock.advance(120)
            store.clock.elapsed = 120
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            expect(model.display.time == "2m" && model.display.time != initialTime,
                   "MenuBarLabelModel should update to 2m when SessionClockModel ticks (initial=\(String(describing: initialTime)), now=\(String(describing: model.display.time)))",
                   &problems)
            return problems
        }
    }
}
