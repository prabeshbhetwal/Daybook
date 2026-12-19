import Foundation

/// Opt-in lock survival for a declared cloud hand-off (PRO-18). Default stays
/// lock-ends-hand-off. Sleep and an unverified relaunch never carry it on.
/// Locked time is declared Agent time, never personal time, and the store
/// collects nothing while the screen is locked.
enum LockHandOffChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Lock survival stays off until the person opts in", defaultUnchanged),
        ("An opted-in hand-off survives a screen lock up to the unattended cap", survivesLock),
        ("Sleep still ends an opted-in hand-off, and a lock with no finite cap still ends it", sleepAndUnbounded),
        ("Lock-screen quiet is not a return; the unattended limit still ends the hand-off", lockedLimit),
        ("A relaunch never carries on a lock-surviving hand-off", unverifiedRelaunch),
        ("A short relaunch during an ordinary hand-off still banks the gap instead of asking (PRO-25)", ordinaryRelaunch),
        ("Locked hand-off time stays on the Agent lane and is never counted as yours", lockedTimeIsAgent),
        ("While locked, Daybook does not treat the session as collectable presence", noCollectionWhileLocked),
    ]

    private static let editor = "com.microsoft.VSCode"

    private static func handedOffEngine(_ clock: TestClock, surviveLock: Bool) -> SessionEngine {
        let engine = SelfTest.makeEngine(clock)
        engine.store.idlePauseThreshold = 5 * 60
        engine.store.agentUnattendedLimit = 30 * 60
        engine.store.offersHandOff = true
        engine.store.handOffSurvivesScreenLock = surviveLock
        engine.start(workType: .deepWork, intent: "Lock hand-off")
        clock.advance(60)
        engine.handOff(app: editor)
        return engine
    }

    private static func defaultUnchanged() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let fresh = SelfTest.makeEngine(clock)
        expect(!fresh.store.handOffSurvivesScreenLock,
               "lock survival is off on a fresh store, got \(fresh.store.handOffSurvivesScreenLock)", &problems)
        expect(!fresh.store.handOffMaySurviveScreenLock,
               "lock survival is unavailable until Hand off and the opt-in are both on", &problems)

        let engine = handedOffEngine(clock, surviveLock: false)
        clock.advance(5 * 60)
        engine.transition(on: .awayBegan(trigger: .screenLock))
        expect(!engine.isHandedOff, "without the opt-in a screen lock still ends the hand-off", &problems)
        expect(engine.snapshot().awayStart != nil, "without the opt-in a lock still opens an away interval", &problems)
        SelfTest.expectClose(AgentLane.seconds(engine.runningAgentSpans ?? []), 5 * 60,
                             "the declared span still closes at the lock", &problems)
        return problems
    }

    private static func survivesLock() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = handedOffEngine(clock, surviveLock: true)
        let since = clock.value
        clock.advance(5 * 60)
        engine.transition(on: .awayBegan(trigger: .screenLock))
        expect(engine.isHandedOff, "an opted-in hand-off stays running through a screen lock", &problems)
        expect(engine.state == .running, "the session stays running through the lock, got \(engine.state)", &problems)
        expect(engine.snapshot().awayStart == nil, "a surviving lock opens no away interval", &problems)
        expect(engine.snapshot().handOffScreenLocked == true, "the snapshot records the lock-surviving hand-off", &problems)

        for _ in 0..<10 {
            clock.advance(60)
            engine.observeHandOff(lastInput: nil)
            engine.transition(on: .idleObserved(seconds: clock.value.timeIntervalSince(since)))
        }
        expect(engine.isHandedOff, "ten locked minutes keep the hand-off, got handedOff=\(engine.isHandedOff)", &problems)
        SelfTest.expectClose(AgentLane.seconds(engine.runningAgentSpans ?? []), 15 * 60,
                             "the declared span includes the locked minutes", &problems)

        engine.transition(on: .awayEnded)
        expect(engine.isHandedOff, "unlock alone does not end the hand-off; input does", &problems)
        expect(engine.snapshot().handOffScreenLocked != true, "unlock clears the lock-surviving flag", &problems)
        clock.advance(40)
        engine.observeHandOff(lastInput: clock.value.addingTimeInterval(-10))
        expect(!engine.isHandedOff && engine.state == .running,
               "input after unlock ends the hand-off and the session runs on as yours", &problems)
        return problems
    }

    private static func sleepAndUnbounded() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let slept = handedOffEngine(clock, surviveLock: true)
        clock.advance(5 * 60)
        slept.transition(on: .awayBegan(trigger: .screenLock))
        expect(slept.isHandedOff, "the lock itself left the opted-in hand-off running", &problems)
        clock.advance(30)
        slept.transition(on: .awayBegan(trigger: .systemSleep))
        expect(!slept.isHandedOff, "machine sleep still ends an opted-in hand-off", &problems)
        expect(slept.snapshot().awayStart != nil, "sleep still opens an away interval", &problems)

        let unbounded = handedOffEngine(clock, surviveLock: true)
        unbounded.store.agentUnattendedLimit = FocusConstants.never
        clock.advance(5 * 60)
        unbounded.transition(on: .awayBegan(trigger: .screenLock))
        expect(!unbounded.isHandedOff, "with no finite unattended cap a lock still ends the hand-off", &problems)

        let display = handedOffEngine(clock, surviveLock: false)
        clock.advance(5 * 60)
        display.transition(on: .awayBegan(trigger: .displaySleep))
        expect(display.isHandedOff, "display sleep still leaves a declared hand-off running", &problems)
        return problems
    }

    private static func lockedLimit() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = handedOffEngine(clock, surviveLock: true)
        let since = clock.value
        clock.advance(5 * 60)
        engine.transition(on: .awayBegan(trigger: .screenLock))
        // A lock-screen keypress would look like recent input; nil keeps it from ending the hand-off.
        clock.advance(60)
        engine.observeHandOff(lastInput: nil)
        expect(engine.isHandedOff, "nil last input while locked is not a return", &problems)

        for _ in 0..<30 {
            clock.advance(60)
            engine.observeHandOff(lastInput: nil)
        }
        expect(!engine.isHandedOff, "the unattended limit still ends a lock-surviving hand-off", &problems)
        expect(engine.state == .paused(reason: .idle),
               "past the limit the session pauses, got \(engine.state)", &problems)
        SelfTest.expectClose(engine.snapshot().pauseStart?.timeIntervalSince(since) ?? -1, 30 * 60,
                             "the pause is back-dated to the limit", &problems)
        SelfTest.expectClose(AgentLane.seconds(engine.runningAgentSpans ?? []), 30 * 60,
                             "the lane stops at the limit", &problems)
        return problems
    }

    private static func unverifiedRelaunch() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = handedOffEngine(clock, surviveLock: true)
        clock.advance(5 * 60)
        engine.transition(on: .awayBegan(trigger: .screenLock))
        clock.advance(60)
        engine.observeHandOff(lastInput: nil)
        let snapshot = engine.snapshot()

        clock.advance(60)
        let unlockedLaunch = SelfTest.makeEngine(clock)
        unlockedLaunch.store.offersHandOff = true
        unlockedLaunch.store.handOffSurvivesScreenLock = true
        unlockedLaunch.store.agentUnattendedLimit = 30 * 60
        unlockedLaunch.restore(from: snapshot)
        expect(!unlockedLaunch.isHandedOff,
               "a relaunch after a lock-surviving snapshot does not carry the hand-off on", &problems)

        let lockedLaunch = SelfTest.makeEngine(clock)
        lockedLaunch.store.offersHandOff = true
        lockedLaunch.store.handOffSurvivesScreenLock = true
        lockedLaunch.store.agentUnattendedLimit = 30 * 60
        lockedLaunch.restore(from: snapshot, awayAtLaunch: true)
        expect(!lockedLaunch.isHandedOff,
               "a relaunch still behind the lock does not keep the hand-off running", &problems)
        expect(lockedLaunch.snapshot().awayStart != nil,
               "a relaunch behind the lock leaves an away interval to resolve", &problems)
        return problems
    }

    private static func ordinaryRelaunch() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = handedOffEngine(clock, surviveLock: false)
        let snapshot = engine.snapshot()
        clock.advance(30)
        let relaunched = SelfTest.makeEngine(clock)
        relaunched.store.offersHandOff = true
        relaunched.store.agentUnattendedLimit = 30 * 60
        relaunched.store.breakThreshold = 20
        relaunched.restore(from: snapshot)
        expect(relaunched.isHandedOff, "a short unlocked relaunch still keeps an ordinary hand-off", &problems)
        expect(relaunched.state == .running,
               "a short restart gap during hand-off banks a pause instead of asking, got \(relaunched.state)",
               &problems)
        return problems
    }

    private static func lockedTimeIsAgent() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = handedOffEngine(clock, surviveLock: true)
        let began = clock.value
        clock.advance(2 * 60)
        engine.transition(on: .awayBegan(trigger: .screenLock))
        for _ in 0..<8 {
            clock.advance(60)
            engine.observeHandOff(lastInput: nil)
        }
        let lane = engine.runningAgentSpans ?? []
        expect(lane.contains(where: \.isDeclared), "the locked stretch stays a declared Agent span, got \(lane)", &problems)
        SelfTest.expectClose(AgentLane.seconds(lane), 10 * 60, "the Agent lane holds the declared minutes", &problems)
        let replacing = AgentLane.replacing(lane) ?? []
        SelfTest.expectClose(AgentLane.seconds(replacing), 10 * 60,
                             "declared locked time replaces the You lane", &problems)
        let yours = FocusedActiveTime.seconds(in: DateInterval(start: began, end: clock.value),
                                              records: [], usage: [],
                                              running: (began, clock.value), runningWork: 10 * 60,
                                              runningPaused: [], runningAgent: lane, agent: .youOnly)
        SelfTest.expectClose(yours, 0, "with no hands-on use, locked hand-off time is not personal focus, got \(yours)",
                             &problems)
        return problems
    }

    private static func noCollectionWhileLocked() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let suite = "fc-selftest-lock-handoff-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                problems.append("Could not create isolated hand-off preferences.")
                return
            }
            defer { MemoryDefaults.remove(named: suite) }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            persistence.offersHandOff = true
            persistence.handOffSurvivesScreenLock = true
            persistence.agentUnattendedLimit = 30 * 60
            let clock = TestClock(SelfTest.base)
            let engine = SessionEngine(store: persistence, archive: SelfTest.makeArchive(clock),
                                       now: { clock.value })
            var idle: TimeInterval = 0
            var inputs: UInt64 = 1
            let evidence = ActivityEvidence(
                archive: BeatArchive(directory: SelfTest.scratchDirectory().appendingPathComponent("beats")),
                counters: InputCounters(keys: { 0 }, clicks: { 0 }, scrolls: { 0 }))
            let store = SessionStore(engine: engine, schedulesTicker: false, activityEvidence: evidence,
                                     now: { clock.value },
                                     idle: IdleMonitor(idleSeconds: { idle }, inputCount: { inputs }),
                                     readDisplayAwake: { true }, frontmostApplication: { nil })
            store.start()
            clock.advance(60)
            persistence.pomodoroHandOffBehavior = .keepTicking
            store.refresh()
            store.handOffToAgent()
            expect(store.isHandedOff, "the store hands off while unlocked", &problems)
            expect(store.startPomodoro(), "Pomodoro starts during the opted-in hand-off", &problems)
            expect(store.activePomodoro?.isPaused == false,
                   "keepTicking leaves Pomodoro running during hand-off", &problems)

            store.screenLocked = true
            store.beginSystemAway(trigger: .screenLock)
            expect(store.isHandedOff, "beginSystemAway keeps an opted-in hand-off through the lock", &problems)
            expect(!store.isAgentActivelyWorking, "agent activity is not treated as live while locked", &problems)
            expect(store.activePomodoro?.pauseReason == .systemAbsent,
                   "a screen lock still pauses Pomodoro while the hand-off survives, got \(String(describing: store.activePomodoro?.pauseReason))",
                   &problems)

            idle = 0
            inputs = 2
            clock.advance(35)
            store.runTick()
            expect(!evidence.recording, "a locked hand-off must not start a beat", &problems)
            expect(store.isHandedOff, "lock-screen input on a tick does not end the hand-off", &problems)
            expect(!store.isAgentActivelyWorking, "a locked tick still reports no live agent presence", &problems)

            store.handOffToAgent()
            expect(store.isHandedOff, "Hand Off while already handed off stays handed off", &problems)
            store.takeBackFromAgent()
            store.handOffToAgent()
            expect(!store.isHandedOff, "Hand Off is refused while the screen is locked", &problems)
        }
        return problems
    }
}
