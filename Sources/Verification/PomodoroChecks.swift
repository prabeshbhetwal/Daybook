import Foundation

/// Headless verification of Daybook's Pomodoro layer: pure state machine,
/// span-based pause/away/hand-off handling, session-switch rebinding, unified
/// Take a Break linking, all four menu bar layouts/formats/icons, relaunch
/// recovery, indefinite `PomodoroLog`, Story/History/Ask integration, and Settings.
enum PomodoroChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Pomodoro core state machine: countdown, overtime, +5m extension without double-logging, and 4-round long break wrap",
         coreStateMachineAndExtension),
        ("Pomodoro pause precedence, .mergeTime away crediting, away break reset, and manual-resume hold",
         pausesAwayAndHandOff),
        ("Pomodoro layers on sessions, follows switches seamlessly, and obeys idle/stop coupling",
         sessionCouplingAndSwitches),
        ("Take a Break links seamlessly into active Pomodoro and break-end auto-start/manual-next works cleanly",
         unifiedBreaksAndNextRound),
        ("Pomodoro menu bar display covers all four layouts, two formats, two icon rings, overtime, and VoiceOver",
         menuBarModesFormatsAndGlyph),
        ("Pomodoro suppresses passive break reminders according to policy without losing break logs",
         breakReminderSuppression),
        ("Pomodoro relaunch banks closed-app gaps under pauseWithSession and runs wall-clock when independent",
         relaunchAndStandaloneIdle),
        ("PomodoroLog persists indefinitely, guards corrupt files, matches session cards across renames/splits, and integrates with Ask & Settings",
         logStoryAskAndSettings),
        ("Pomodoro boundary hardening: NaN/1e300/Int.max rejection, v2 log read-only guard, max-length extend guard, projection cache, and Ask edge copy",
         boundarySafetyVersionGuardAndCacheInvalidation),
        ("Pomodoro ordering & recovery hardening: mergeTime+autoStartBreak, cap-before-resume, awayAtLaunch lock, 48h wall-clock cap, hand-off display sleep, and session-pause resume guard",
         hardeningOrderAwayAtLaunchCapAndSkipSafety),
    ]

    // MARK: - Helpers

    private struct Harness {
        let dir: URL
        let defaults: UserDefaults
        let persistence: PersistenceStore
        let archive: SessionArchive
        let engine: SessionEngine
        let pomodoroLog: PomodoroLog
        let store: SessionStore
        let clock: TestClock
        let calendar: Calendar

        func cleanUp() {
            persistence.removeAll()
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private static func makeHarness(suite: String,
                                    idleSeconds: @escaping () -> TimeInterval = { 0 },
                                    displayAwake: @escaping () -> Bool = { true }) -> Harness {
        let dir = SelfTest.scratchDirectory()
        let defaults = MemoryDefaults.suite(named: suite) ?? .standard
        let persistence = PersistenceStore(defaults: defaults)
        persistence.removeAll()
        let calendar = SelfTest.gregorian
        let clock = TestClock(SelfTest.base)
        let now: () -> Date = { clock.value }
        let archive = SessionArchive(directory: dir, calendar: calendar, now: now)
        let engine = SessionEngine(store: persistence, archive: archive, now: now)
        let pomodoroLog = PomodoroLog(directory: dir)
        let store = SessionStore(
            engine: engine,
            schedulesTicker: false,
            pomodoroLog: pomodoroLog,
            now: now,
            idle: IdleMonitor(idleSeconds: idleSeconds),
            readDisplayAwake: displayAwake,
            frontmostApplication: { ("com.apple.dt.Xcode", "Xcode") }
        )
        store.periodCalendarBase = calendar
        return Harness(dir: dir, defaults: defaults, persistence: persistence, archive: archive,
                       engine: engine, pomodoroLog: pomodoroLog, store: store, clock: clock, calendar: calendar)
    }

    // MARK: - 1. Core state machine

    private static func coreStateMachineAndExtension() -> [String] {
        var problems: [String] = []
        let h = makeHarness(suite: "fc-selftest-pomo-core")
        defer { h.cleanUp() }

        let custom = PomodoroCustomConfig(workMinutes: 0, shortBreakMinutes: 50, longBreakEvery: 99, longBreakMinutes: 2).clamped()
        expect(custom.workMinutes == 1 && custom.shortBreakMinutes == 30
               && custom.longBreakEvery == 8 && custom.longBreakMinutes == 30,
               "custom clamping bounds every field cleanly, got \(custom)", &problems)

        let config = PomodoroConfig(preset: .classic, cycleMode: .repeating)
        expect(h.store.pomodoroEngine.start(config: config, attachedThreadID: nil, isStandalone: true),
               "starting round 1 succeeds", &problems)
        expect(h.store.pomodoroEngine.active?.round == 1 && h.store.pomodoroEngine.active?.phase == .working,
               "round 1 starts in working phase", &problems)

        // Advance 24m 59s -> 1s left.
        h.clock.advance(1_499)
        expect(!h.store.pomodoroEngine.tick(), "1s left does not complete early", &problems)
        expect(abs((h.store.pomodoroEngine.active?.remaining(at: h.clock.value) ?? -1) - 1) < 0.01,
               "1s remaining at 1499s", &problems)

        // Advance 1s -> hits 0:00 and enters overtime, logging 1 completed round.
        h.clock.advance(1)
        expect(h.store.pomodoroEngine.tick(), "reaching 0:00 transitions to workOvertime", &problems)
        expect(h.store.pomodoroEngine.active?.phase == .workOvertime, "phase is workOvertime", &problems)
        expect(h.pomodoroLog.entries.count == 1 && h.pomodoroLog.entries[0].outcome == .completed,
               "round 1 logged once as completed", &problems)

        // Wait 2m in overtime, then +5 min extends work back to .working without double-logging.
        h.clock.advance(120)
        expect(abs((h.store.pomodoroEngine.active?.overtime(at: h.clock.value) ?? 0) - 120) < 0.01,
               "overtime counts 120s past target", &problems)
        expect(h.store.pomodoroEngine.extendWork(by: 300), "+5m from overtime succeeds", &problems)
        expect(h.store.pomodoroEngine.active?.phase == .working
               && abs((h.store.pomodoroEngine.active?.remaining(at: h.clock.value) ?? 0) - 300) < 0.01,
               "+5m from overtime grants 5 full minutes from now", &problems)

        h.clock.advance(300)
        expect(h.store.pomodoroEngine.tick(), "extended block finishes cleanly", &problems)
        expect(h.pomodoroLog.entries.count == 1,
               "extending an already-completed round updates in place rather than double-logging", &problems)
        expect(abs(h.pomodoroLog.entries[0].actualWorkSeconds - 1_920) < 1,
               "logged actualWorkSeconds reflects 25m + 2m overtime + 5m extension = 32m, got \(h.pomodoroLog.entries[0].actualWorkSeconds)",
               &problems)

        // Walk through rounds 2, 3, 4 -> round 4 offers 15m long break, then wraps back to round 1.
        for expectedRound in 2...4 {
            h.store.pomodoroEngine.skipBreakAndStartNextRound()
            expect(h.store.pomodoroEngine.active?.round == expectedRound,
                   "round advances to \(expectedRound)", &problems)
            h.clock.advance(1_500)
            _ = h.store.pomodoroEngine.tick()
        }
        expect(h.store.pomodoroEngine.active?.isNextBreakLong == true
               && h.store.pomodoroEngine.active?.nextBreakLength == 900,
               "round 4 offers the 15-minute long break", &problems)

        let longBreakID = UUID()
        h.store.pomodoroEngine.enterBreak(breakID: longBreakID, isLong: true)
        h.store.pomodoroEngine.handleBreakEnded(breakID: longBreakID, byPerson: true, autoStartNext: true)
        expect(h.store.pomodoroEngine.active?.round == 1 && h.store.pomodoroEngine.active?.phase == .working,
               "long break wraps round counter back to 1", &problems)

        // Single-block mode finishes after its break instead of starting round 2.
        h.store.pomodoroEngine.stop()
        let single = PomodoroConfig(preset: .sprint, cycleMode: .singleBlock)
        h.store.pomodoroEngine.start(config: single, attachedThreadID: nil, isStandalone: true)
        h.clock.advance(900)
        _ = h.store.pomodoroEngine.tick()
        let sbID = UUID()
        h.store.pomodoroEngine.enterBreak(breakID: sbID, isLong: false)
        h.store.pomodoroEngine.handleBreakEnded(breakID: sbID, byPerson: true, autoStartNext: true)
        expect(h.store.pomodoroEngine.active == nil,
               "single block ends cleanly after its break even when autoStartNext is true", &problems)

        return problems
    }

    // MARK: - 2. Pauses, away decisions & Agent Hand-Off

    private static func pausesAwayAndHandOff() -> [String] {
        var problems: [String] = []
        let h = makeHarness(suite: "fc-selftest-pomo-away")
        defer { h.cleanUp() }

        h.store.start()
        expect(h.store.startPomodoro(presetOverride: .sprint), "starts 15m Pomodoro over session", &problems)

        // Work 5m, manually pause Pomodoro, pause & resume session -> manual pause stays held.
        h.clock.advance(300)
        h.store.pausePomodoro()
        h.store.togglePause()
        h.clock.advance(120)
        h.store.togglePause()
        expect(h.store.activePomodoro?.pauseReason == .manual,
               "resuming session never overrides an explicit manual Pomodoro pause", &problems)
        h.store.resumePomodoro()
        expect(h.store.activePomodoro?.isPaused == false, "manual resume lifts manual pause", &problems)
        expect(abs((h.store.activePomodoro?.remaining(at: h.clock.value) ?? 0) - 600) < 1,
               "10m left after 5m worked and 2m paused", &problems)

        // Screen lock (beginSystemAway) pauses Pomodoro immediately while engine.state stays .running.
        h.store.beginSystemAway(trigger: .screenLock)
        expect(h.store.activePomodoro?.pauseReason == .systemAbsent,
               "lock pauses Pomodoro via beginSystemAway", &problems)

        // 20m lock -> unlock triggers away decision -> answering .mergeTime ("I was working")
        // under .followSessionHonestly credits those 20m and completes the remaining 10m block.
        h.clock.advance(1_200)
        h.engine.transition(on: .awayEnded)
        _ = h.store.confirmPresence(at: h.clock.value)
        expect(h.store.catchUpWithEngine(), "store catches up after 20m absence", &problems)
        expect(h.store.pendingAway != nil, "20m absence opens away decision", &problems)
        expect(h.store.resolve(.mergeTime), "mergeTime resolves", &problems)
        expect(h.store.activePomodoro?.phase == .workOvertime,
               "honest away mode credits .mergeTime and completes the 10m remaining block", &problems)

        // Away answer "It was a break" (>= shortBreakLength) resets a fresh round under .followSessionHonestly.
        h.store.skipPomodoroBreak()
        h.clock.advance(300)
        h.store.beginSystemAway(trigger: .screenLock)
        h.clock.advance(1_200)
        h.engine.transition(on: .awayEnded)
        _ = h.store.catchUpWithEngine()
        expect(h.store.resolve(.tookBreak), "tookBreak resolves", &problems)
        expect(abs((h.store.activePomodoro?.remaining(at: h.clock.value) ?? 0) - 900) < 1,
               "away break >= shortBreak resets to full 15m round", &problems)

        // .requireManualResume holds Pomodoro paused after answering an away prompt.
        h.persistence.pomodoroAwayBehavior = .requireManualResume
        h.store.refresh()
        h.clock.advance(180)
        h.store.beginSystemAway(trigger: .screenLock)
        h.clock.advance(1_200)
        h.engine.transition(on: .awayEnded)
        _ = h.store.catchUpWithEngine()
        expect(h.store.resolve(.continueSession), "continueSession resolves", &problems)
        expect(h.store.activePomodoro?.pauseReason == .manual,
               "requireManualResume holds Pomodoro manually paused after away answer", &problems)
        h.store.resumePomodoro()

        // Agent Hand-Off pauses Pomodoro by default, and keeps ticking when configured to .keepTicking.
        h.persistence.offersHandOff = true
        h.store.refresh()
        h.store.handOffToAgent()
        expect(h.store.activePomodoro?.pauseReason == .sessionPaused,
               "Agent Hand-Off pauses Pomodoro under default pauseWhileHandedOff", &problems)
        h.persistence.pomodoroHandOffBehavior = .keepTicking
        h.store.refresh()
        expect(h.store.activePomodoro?.isPaused == false,
               "switching hand-off behaviour to keepTicking unpauses Pomodoro immediately", &problems)
        h.store.takeBackFromAgent()

        return problems
    }

    // MARK: - 3. Session coupling & switches

    private static func sessionCouplingAndSwitches() -> [String] {
        var problems: [String] = []
        let h = makeHarness(suite: "fc-selftest-pomo-coupling")
        defer { h.cleanUp() }

        // requireRunningSession blocks start when idle.
        h.persistence.pomodoroIdleStartBehavior = .requireRunningSession
        h.store.refresh()
        expect(!h.store.canStartPomodoro && !h.store.startPomodoro(),
               "requireRunningSession refuses start while idle", &problems)

        // startFocusSession starts a session underneath and attaches Pomodoro.
        h.persistence.pomodoroIdleStartBehavior = .startFocusSession
        h.store.refresh()
        expect(h.store.startPomodoro(), "startFocusSession starts session + Pomodoro", &problems)
        expect(h.engine.state == .running && h.store.activePomodoro?.attachedThreadID == h.engine.activeThreadID,
               "Pomodoro attaches to newly started session", &problems)

        // Switching to another activity via replaceSession keeps Pomodoro running and rebinds threadID.
        h.clock.advance(120)
        let firstThread = h.engine.activeThreadID
        expect(h.store.replaceSession(workType: .meetings, intent: "Design review"),
               "replaceSession switches activity", &problems)
        _ = h.store.catchUpWithEngine()
        expect(h.store.isPomodoroActive
               && h.store.activePomodoro?.attachedThreadID == h.engine.activeThreadID
               && h.engine.activeThreadID != firstThread,
               "Pomodoro seamlessly follows session switch without stopping", &problems)
        expect(abs((h.store.activePomodoro?.remaining(at: h.clock.value) ?? 0) - 1_380) < 1,
               "countdown preserves elapsed progress across session switch", &problems)

        // Stopping Pomodoro leaves the underlying session running untouched.
        h.store.stopPomodoro()
        expect(!h.store.isPomodoroActive && h.engine.state == .running,
               "stopping Pomodoro leaves focus session running", &problems)

        // Session stop obeys continueStandalone vs endPomodoro.
        h.persistence.pomodoroOnSessionStop = .continueStandalone
        h.store.refresh()
        expect(h.store.startPomodoro(), "restarts Pomodoro on running session", &problems)
        h.store.stop()
        expect(h.engine.state == .idle && h.store.activePomodoro?.isStandalone == true,
               "continueStandalone detaches Pomodoro cleanly when session stops", &problems)

        h.store.stopPomodoro()
        h.persistence.pomodoroOnSessionStop = .endPomodoro
        h.store.refresh()
        h.store.start()
        expect(h.store.startPomodoro(), "starts attached Pomodoro", &problems)
        h.store.stop()
        expect(!h.store.isPomodoroActive, "endPomodoro clears Pomodoro when session stops", &problems)

        return problems
    }

    // MARK: - 4. Unified breaks & next round

    private static func unifiedBreaksAndNextRound() -> [String] {
        var problems: [String] = []
        let h = makeHarness(suite: "fc-selftest-pomo-breaks")
        defer { h.cleanUp() }

        h.store.start()
        expect(h.store.startPomodoro(presetOverride: .classic), "starts 25/5 Pomodoro", &problems)
        expect(h.store.suggestedBreakLength == 300, "suggested break length follows Pomodoro 5m", &problems)

        // Triggering Take a Break links into Pomodoro with factual label.
        h.store.startBreak()
        expect(h.store.isOnBreak && h.store.activeBreakIsPomodoro,
               "Take a Break links seamlessly into active Pomodoro", &problems)
        expect(h.engine.activeBreak?.label == "Pomodoro break",
               "linked break carries factual Pomodoro break label", &problems)

        // Ending break with autoStartNextRound == false enters awaitingNextRound.
        h.clock.advance(300)
        h.store.endBreak()
        expect(h.store.activePomodoro?.phase == .awaitingNextRound
               && h.store.activePomodoro?.round == 2,
               "ending Pomodoro break with autoStartNext off waits for Round 2", &problems)

        // Starting next round + autoStartBreak + autoStartNextRound.
        h.persistence.pomodoroAutoStartBreak = true
        h.persistence.pomodoroAutoStartNextRound = true
        h.store.refresh()
        h.store.startNextPomodoroRound()
        expect(h.store.activePomodoro?.phase == .working && h.store.activePomodoro?.round == 2,
               "Round 2 begins", &problems)

        h.clock.advance(1_500)
        h.store.runTick()
        expect(h.store.isOnBreak && h.store.activeBreakIsPomodoro,
               "autoStartBreak transitions straight into real ActiveBreak at 0:00", &problems)

        h.clock.advance(300)
        h.store.endBreak()
        expect(h.store.activePomodoro?.phase == .working && h.store.activePomodoro?.round == 3,
               "autoStartNextRound immediately begins Round 3 after break", &problems)

        return problems
    }

    // MARK: - 5. Menu bar modes, formats, icons & glyph

    private static func menuBarModesFormatsAndGlyph() -> [String] {
        var problems: [String] = []
        let goal = GoalProgress(goal: 3_600, achieved: 1_800, typical: nil)

        func makeDisplay(mode: PomodoroMenuBarMode,
                         format: PomodoroMenuBarFormat = .minutesAndSeconds,
                         icon: PomodoroMenuBarIcon = .goalRingAndTimerMark,
                         overtimeDisplay: PomodoroOvertimeDisplay = .countUp,
                         phase: PomodoroPhase = .working,
                         remaining: TimeInterval = 1_475,
                         overtime: TimeInterval = 0,
                         breakRemaining: TimeInterval? = nil,
                         isBreakPomodoro: Bool = false) -> MenuBarDisplay {
            let snap = MenuBarPomodoroSnapshot(
                phase: phase, isPaused: false, remaining: remaining, overtime: overtime,
                remainingShare: remaining / 1_500, mode: mode, format: format,
                icon: icon, overtimeDisplay: overtimeDisplay, isBreakPomodoro: isBreakPomodoro
            )
            return MenuBarDisplay(state: .running, elapsed: 4_320, needsAttention: false,
                                  goal: goal, showsTime: true, breakRemaining: breakRemaining,
                                  showsBreakCountdown: true, pomodoro: snap)
        }

        let pomoOnly = makeDisplay(mode: .pomodoroOnly)
        expect(pomoOnly.pomodoroText == "24:35" && pomoOnly.time == nil && pomoOnly.pomodoroShowsTimerMark,
               "pomodoroOnly shows 24:35 and hides elapsed session time, got \(pomoOnly)", &problems)

        let pomoLeft = makeDisplay(mode: .pomodoroLeftSessionRight)
        expect(pomoLeft.pomodoroText == "24:35" && pomoLeft.time == "1h 12m"
               && pomoLeft.pomodoroPlacement == .pomodoroLeftSessionRight,
               "pomodoroLeftSessionRight keeps both timers with Pomodoro first", &problems)

        let sessionLeft = makeDisplay(mode: .sessionLeftPomodoroRight)
        expect(sessionLeft.pomodoroText == "24:35" && sessionLeft.time == "1h 12m"
               && sessionLeft.pomodoroPlacement == .sessionLeftPomodoroRight,
               "sessionLeftPomodoroRight keeps both timers with session first", &problems)

        let sessionOnly = makeDisplay(mode: .sessionOnly)
        expect(sessionOnly.pomodoroText == nil && sessionOnly.time == "1h 12m",
               "sessionOnly hides Pomodoro in menu bar while keeping elapsed time", &problems)

        let calm = makeDisplay(mode: .pomodoroOnly, format: .calmMinutes, remaining: 1_475)
        expect(calm.pomodoroText == "25m", "calmMinutes rounds up whole minutes, got \(calm.pomodoroText ?? "nil")", &problems)
        let calmLast = makeDisplay(mode: .pomodoroOnly, format: .calmMinutes, remaining: 45)
        expect(calmLast.pomodoroText == "45s", "calmMinutes shows seconds in last minute", &problems)

        let depleting = makeDisplay(mode: .pomodoroOnly, icon: .depletingPomodoroRing)
        expect(depleting.pomodoroUsesDepletingRing && !depleting.pomodoroShowsTimerMark,
               "depletingPomodoroRing swaps ring and drops redundant timer mark", &problems)

        let overtimeCount = makeDisplay(mode: .pomodoroOnly, overtimeDisplay: .countUp,
                                        phase: .workOvertime, remaining: 0, overtime: 130)
        expect(overtimeCount.pomodoroText == "+2m", "overtime countUp formats +2m", &problems)

        let overtimeHold = makeDisplay(mode: .pomodoroOnly, overtimeDisplay: .holdAtZero,
                                       phase: .workOvertime, remaining: 0, overtime: 130)
        expect(overtimeHold.pomodoroText == "00:00", "overtime holdAtZero shows 00:00", &problems)

        let pomoBreak = makeDisplay(mode: .pomodoroOnly, format: .minutesAndSeconds,
                                    phase: .onBreak(isLong: false), remaining: 0,
                                    breakRemaining: 282, isBreakPomodoro: true)
        expect(pomoBreak.isOnBreak && pomoBreak.breakText == "04:42",
               "Pomodoro break formats MM:SS when minutesAndSeconds is selected", &problems)

        expect(pomoOnly.accessibilityLabel.contains("25 minutes left")
               && !pomoOnly.accessibilityLabel.contains("24:35"),
               "VoiceOver speaks whole minutes instead of per-second ticks", &problems)

        MainActor.assumeIsolated {
            let ringA = MenuBarGlyph.image(progress: 0.75, paused: false, attention: false,
                                           isMet: false, isPomodoroRing: true, isPomodoroComplete: false)
            let ringB = MenuBarGlyph.image(progress: 0.75, paused: false, attention: false,
                                           isMet: false, isPomodoroRing: true, isPomodoroComplete: false)
            expect(ringA != nil && ringA === ringB && ringA?.isTemplate == true,
                   "depleting Pomodoro ring renders a cached template NSImage", &problems)
        }

        return problems
    }

    // MARK: - 6. Break reminder suppression

    private static func breakReminderSuppression() -> [String] {
        var problems: [String] = []
        let h = makeHarness(suite: "fc-selftest-pomo-mute")
        defer { h.cleanUp() }

        let plan = BreakPlan(rhythm: BreakRhythm(.steady), eyes: true, guardLength: 5_400, override: nil)
        h.store.start()
        h.store.startPomodoro()

        h.persistence.pomodoroBreakReminderPolicy = .muteMainRhythm
        if let effective = h.store.resolvedBreakPlanForActivePomodoro(plan) {
            expect(effective.rhythm == nil && effective.eyes && effective.guardLength == 5_400,
                   "muteMainRhythm drops main rhythm while keeping Eyes and long-stretch guard", &problems)
        } else {
            problems.append("muteMainRhythm should return a plan with rhythm == nil")
        }

        h.persistence.pomodoroBreakReminderPolicy = .muteAll
        expect(h.store.resolvedBreakPlanForActivePomodoro(plan) == nil,
               "muteAll silences every break reminder tier", &problems)

        h.persistence.pomodoroBreakReminderPolicy = .keepRunning
        expect(h.store.resolvedBreakPlanForActivePomodoro(plan) == plan,
               "keepRunning leaves the break plan untouched", &problems)

        return problems
    }

    // MARK: - 7. Relaunch closed-app gap & standalone idle

    private static func relaunchAndStandaloneIdle() -> [String] {
        var problems: [String] = []
        var fakeIdle: TimeInterval = 0
        let h = makeHarness(suite: "fc-selftest-pomo-relaunch", idleSeconds: { fakeIdle })
        defer { h.cleanUp() }
        let now: () -> Date = { h.clock.value }

        // Start standalone Pomodoro under pauseWithSession and simulate 30m closed-app gap.
        h.persistence.pomodoroIdleStartBehavior = .standalone
        h.persistence.pomodoroPauseBehavior = .pauseWithSession
        h.store.refresh()
        expect(h.store.startPomodoro(presetOverride: .sprint), "starts 15m standalone Pomodoro", &problems)
        h.clock.advance(300) // 5m worked
        h.store.heartbeatPomodoro()

        // Relaunch 30 minutes later: closed-app time must be banked as paused (never a fake completed round!).
        h.clock.advance(1_800)
        let engine2 = SessionEngine(store: h.persistence, archive: h.archive, now: now)
        let store2 = SessionStore(engine: engine2, schedulesTicker: false, pomodoroLog: h.pomodoroLog,
                                  now: now,
                                  idle: IdleMonitor(idleSeconds: { fakeIdle }),
                                  readDisplayAwake: { true })
        expect(store2.activePomodoro?.phase == .working,
               "relaunch under pauseWithSession does not complete a round across closed-app time", &problems)
        expect(abs((store2.activePomodoro?.remaining(at: h.clock.value) ?? 0) - 600) < 1,
               "relaunch preserves 10m remaining after banking closed-app gap", &problems)
        expect(h.pomodoroLog.entries.isEmpty, "no phantom completed round written during app closure", &problems)

        // Standalone HID idle past threshold pauses Pomodoro, and input resumes it.
        fakeIdle = h.persistence.idlePauseThreshold + 30
        store2.runTick()
        expect(store2.activePomodoro?.pauseReason == .systemAbsent,
               "standalone Pomodoro pauses on HID idle under pauseWithSession", &problems)
        fakeIdle = 0
        store2.runTick()
        expect(store2.activePomodoro?.isPaused == false,
               "returning input resumes standalone Pomodoro", &problems)

        // Independent wall-clock relaunch past target lands cleanly in overtime.
        h.persistence.pomodoroPauseBehavior = .independentWallClock
        store2.heartbeatPomodoro()
        h.clock.advance(1_200)
        let engine3 = SessionEngine(store: h.persistence, archive: h.archive, now: now)
        let store3 = SessionStore(engine: engine3, schedulesTicker: false, pomodoroLog: h.pomodoroLog,
                                  now: now)
        expect(store3.activePomodoro?.phase == .workOvertime,
               "independentWallClock relaunch past target enters overtime", &problems)

        return problems
    }

    // MARK: - 8. Log persistence, corruption safety, Story/Ask/Settings

    private static func logStoryAskAndSettings() -> [String] {
        var problems: [String] = []
        let h = makeHarness(suite: "fc-selftest-pomo-log")
        defer { h.cleanUp() }

        // Corrupt file protection: refuses writes instead of overwriting.
        let badDir = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: badDir) }
        try? FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        let badURL = badDir.appendingPathComponent(PomodoroLog.fileName)
        try? Data("{corrupt".utf8).write(to: badURL)
        let corruptLog = PomodoroLog(directory: badDir)
        expect(corruptLog.loadFailure != nil, "corrupt pomodoro-log.json sets loadFailure", &problems)
        let dummyEntry = PomodoroRoundEntry(
            id: UUID(), start: h.clock.value, end: h.clock.value.addingTimeInterval(1_500),
            plannedDuration: 1_500, actualWorkSeconds: 1_500, outcome: .completed,
            roundInCycle: 1, cycleMode: .repeating, preset: .classic, threadID: nil, isStandalone: false
        )
        expect(!corruptLog.record(dummyEntry), "corrupt PomodoroLog refuses overwrites", &problems)

        // Indefinite retention (> 400 days old survives writes!).
        let oldStart = h.calendar.date(byAdding: .day, value: -500, to: h.clock.value)!
        let oldEntry = PomodoroRoundEntry(
            id: UUID(), start: oldStart, end: oldStart.addingTimeInterval(1_500),
            plannedDuration: 1_500, actualWorkSeconds: 1_500, outcome: .completed,
            roundInCycle: 1, cycleMode: .repeating, preset: .classic, threadID: nil, isStandalone: false
        )
        expect(h.pomodoroLog.record(oldEntry), "records 500-day-old entry", &problems)
        let todayStart = h.clock.value
        let todayEnd = todayStart.addingTimeInterval(1_500)
        let todayEntry = PomodoroRoundEntry(
            id: UUID(), start: todayStart, end: todayEnd,
            plannedDuration: 1_500, actualWorkSeconds: 1_500, outcome: .completed,
            roundInCycle: 1, cycleMode: .repeating, preset: .classic, threadID: UUID(), isStandalone: false
        )
        expect(h.pomodoroLog.record(todayEntry), "records today entry", &problems)
        let reloaded = PomodoroLog(directory: h.dir)
        expect(reloaded.entries.count == 2,
               "indefinite retention keeps 500-day-old entry across reloads", &problems)

        // Time-overlap session card badge survives stretch rename / threadID detach.
        let cardSpan = DateInterval(start: todayStart.addingTimeInterval(-60), end: todayEnd.addingTimeInterval(60))
        expect(h.store.pomodoroSummary(for: [cardSpan]) == "1 Pomodoro round",
               "session card joins Pomodoro rounds by stretch time overlap", &problems)

        // Ask Daybook guide & setting proposals.
        let guide = AskDaybookGuide.lookup(topic: "how does pomodoro work", store: h.store)
        expect(guide.text.contains("Pomodoro") && guide.links.contains(where: { $0.target == .settings(SettingsSection.pomodoro.rawValue) }),
               "AskDaybookGuide answers Pomodoro questions and links Settings · Pomodoro", &problems)

        let proposal = AskSettingCatalog.evaluate(setting: "pomodoro menu bar", value: "pomodoro left", store: h.store)
        expect(proposal.offers.count == 1, "AskSettingCatalog proposes Pomodoro menu bar change", &problems)
        if let offer = proposal.offers.first,
           case .change(let key, let proposed, _) = offer.kind {
            let applied = MainActor.assumeIsolated {
                AskSettingCatalog.applyValue(proposed, forKey: key, store: h.store, settings: nil)
            }
            expect(applied, "applying offer succeeds", &problems)
            expect(h.persistence.pomodoroMenuBarMode == .pomodoroLeftSessionRight,
                   "applied Pomodoro menu bar mode persisted", &problems)
        }

        // Settings Restore Defaults restores every Pomodoro setting.
        let settings = SettingsModel(store: h.persistence, isTrackingEnabled: true,
                                     onChange: {}, onTrackingChanged: { _ in })
        settings.pomodoroPreset = .extended
        settings.pomodoroMenuBarMode = .sessionLeftPomodoroRight
        settings.pomodoroAutoStartBreak = true
        settings.pomodoroPauseBehavior = .independentWallClock
        settings.restoreDefaults(for: .pomodoro)
        expect(settings.pomodoroPreset == .classic
               && settings.pomodoroMenuBarMode == .pomodoroOnly
               && !settings.pomodoroAutoStartBreak
               && settings.pomodoroPauseBehavior == .pauseWithSession,
               "Restore Defaults resets every Pomodoro setting cleanly", &problems)

        return problems
    }

    // MARK: - 9. Boundary safety, v2 read-only guard, projection cache & Ask copy

    private static func boundarySafetyVersionGuardAndCacheInvalidation() -> [String] {
        var problems: [String] = []
        let h = makeHarness(suite: "fc-selftest-pomo-bounds")
        defer { h.cleanUp() }

        // NaN passed into PomodoroConfig.init is sanitized rather than leaking through max().
        let nanConfig = PomodoroConfig(preset: .custom, workLength: .nan, shortBreakLength: .infinity,
                                       longBreakEvery: 4, longBreakLength: .nan)
        expect(nanConfig.isCredible && nanConfig.workLength == 1_500 && nanConfig.shortBreakLength == 300,
               "NaN/Infinity durations sanitize cleanly in PomodoroConfig.init", &problems)

        // Damaged snapshot with 1e300 config or Int.max round is rejected by isCredible & discarded on restore.
        let badJSON = """
        {"id":"\(UUID().uuidString)","config":{"preset":"custom","workLength":1e300,"shortBreakLength":300,"cycleMode":"repeating"},"round":1,"completedRounds":0,"phase":{"working":{}},"phaseStartedAt":0,"targetDuration":1500,"pausedSpans":[],"workDoneNoticed":false,"isStandalone":true,"savedAt":0}
        """
        h.defaults.set(Data(badJSON.utf8), forKey: "fc.activePomodoro")
        let restoredBad = PomodoroEngine(store: h.persistence, log: h.pomodoroLog, now: { h.clock.value })
        restoredBad.restore(pauseClosedGap: true, cap: h.persistence.longAwayCap)
        expect(restoredBad.active == nil, "1e300 config snapshot is rejected on restore", &problems)

        let overflowSnap = ActivePomodoro(
            id: UUID(), config: PomodoroConfig(preset: .classic), round: Int.max, completedRounds: 0,
            phase: .working, phaseStartedAt: h.clock.value, targetDuration: 1_500, pausedSpans: [],
            pauseStart: nil, pauseReason: nil, workReachedZeroAt: nil, workDoneNoticed: false,
            attachedThreadID: nil, linkedBreakID: nil, isStandalone: true, currentRoundEntryID: nil,
            savedAt: h.clock.value
        )
        expect(!overflowSnap.isCredible, "Int.max round snapshot fails isCredible", &problems)

        // Version 2 pomodoro-log.json stays strictly read-only.
        let v2Dir = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: v2Dir) }
        try? FileManager.default.createDirectory(at: v2Dir, withIntermediateDirectories: true)
        let v2URL = v2Dir.appendingPathComponent(PomodoroLog.fileName)
        let v2Raw = Data("{\"version\":2,\"entries\":[]}".utf8)
        try? v2Raw.write(to: v2URL)
        let v2Log = PomodoroLog(directory: v2Dir)
        expect(v2Log.loadFailure != nil, "version 2 pomodoro-log.json sets loadFailure", &problems)
        let entry = PomodoroRoundEntry(
            id: UUID(), start: h.clock.value, end: h.clock.value.addingTimeInterval(1_500),
            plannedDuration: 1_500, actualWorkSeconds: 1_500, outcome: .completed,
            roundInCycle: 1, cycleMode: .repeating, preset: .classic, threadID: nil, isStandalone: false
        )
        expect(!v2Log.record(entry), "version 2 pomodoro-log.json refuses writes", &problems)
        expect((try? Data(contentsOf: v2URL)) == v2Raw, "version 2 bytes remain untouched", &problems)

        // Negative clock skew cannot shrink a completed round's recorded work in PomodoroLog.update.
        expect(h.pomodoroLog.record(entry), "records initial 25m completed round", &problems)
        expect(h.pomodoroLog.update(id: entry.id, end: h.clock.value, actualWorkSeconds: 0, outcome: .completed),
               "update runs cleanly", &problems)
        expect(h.pomodoroLog.entry(id: entry.id)?.actualWorkSeconds == 1_500,
               "completed round actualWorkSeconds is never shrunk to 0 on clock skew", &problems)

        // extendWork at BreakLength.maximum refuses instead of re-arming completion alert in a loop.
        let maxEngine = PomodoroEngine(store: h.persistence, log: nil, now: { h.clock.value })
        maxEngine.start(config: PomodoroConfig(preset: .classic), attachedThreadID: nil, isStandalone: true)
        h.clock.advance(BreakLength.maximum)
        _ = maxEngine.tick()
        expect(!maxEngine.extendWork(by: 300),
               "extendWork refuses when worked already reached BreakLength.maximum", &problems)

        // StoryDayProjectionCacheKey invalidates when pomodoroLog.revision increments.
        // Pick a day 3 days back so it never collides with `entry` recorded at `SelfTest.base`.
        let pastDay = h.calendar.date(byAdding: .day, value: -3, to: h.clock.value)!
        let sStart = pastDay
        let sEnd = pastDay.addingTimeInterval(1_800)
        let rec = SessionRecord(id: UUID(), name: "Past coding", workType: .deepWork,
                                start: sStart, end: sEnd, workSeconds: 1_800, threadID: UUID())
        h.archive.append(rec)
        let beforeProj = h.store.storyDayProjection(on: pastDay, calendar: h.calendar)
        let beforeSummary = beforeProj.sessionDetails.values.compactMap(\.pomodoroSummary).first
        expect(beforeSummary == nil, "cached past day initially has no Pomodoro badge", &problems)
        h.pomodoroLog.record(PomodoroRoundEntry(
            id: UUID(), start: sStart, end: sStart.addingTimeInterval(1_500),
            plannedDuration: 1_500, actualWorkSeconds: 1_500, outcome: .completed,
            roundInCycle: 1, cycleMode: .repeating, preset: .classic, threadID: rec.threadID, isStandalone: false
        ))
        let afterProj = h.store.storyDayProjection(on: pastDay, calendar: h.calendar)
        let afterSummary = afterProj.sessionDetails.values.compactMap(\.pomodoroSummary).first
        expect(afterSummary == "1 Pomodoro round",
               "storyDayProjection cache invalidates on pomodoroLog.revision and surfaces badge", &problems)

        // AskFacts includes standalone-only days and early-stopped-only days cleanly.
        let earlyOnly = PomodoroStats(completedCount: 0, stoppedEarlyCount: 1, skippedCount: 0,
                                      totalWorkSeconds: 600, daysWithPomodoro: 1)
        var totals = AskTotals()
        totals.pomodoro = earlyOnly
        let askLine = AskFacts.focusTotals(.today, words: nil, totals)
        expect(askLine.contains("1 Pomodoro round ended early (10m)") && !askLine.contains("0 Pomodoro"),
               "AskFacts formats standalone early-stopped-only day without saying 0 completed, got: \(askLine)",
               &problems)

        return problems
    }

    // MARK: - 10. Ordering, awayAtLaunch, cap-before-resume, 48h wall-clock & session-pause guard

    private static func hardeningOrderAwayAtLaunchCapAndSkipSafety() -> [String] {
        var problems: [String] = []
        let h = makeHarness(suite: "fc-selftest-pomo-hardening")
        defer { h.cleanUp() }
        let now: () -> Date = { h.clock.value }

        // 1. .mergeTime completing a round with autoStartBreak == true starts the break cleanly
        // because pendingAway is cleared by apply(engine.state) before triggering work-reached-zero.
        h.persistence.pomodoroAutoStartBreak = true
        h.persistence.pomodoroAwayBehavior = .followSessionHonestly
        h.store.refresh()
        h.store.start()
        expect(h.store.startPomodoro(presetOverride: .sprint), "starts 15m Pomodoro", &problems)
        h.clock.advance(300) // 5m worked
        h.store.beginSystemAway(trigger: .screenLock)
        h.clock.advance(1_200) // 20m away
        h.engine.transition(on: .awayEnded)
        expect(h.store.catchUpWithEngine(), "store catches up before mergeTime", &problems)
        expect(h.store.pendingAway != nil, "away question is pending", &problems)
        expect(h.store.resolve(.mergeTime), "mergeTime succeeds", &problems)
        expect(h.store.pendingAway == nil && h.store.isOnBreak && h.store.activeBreakIsPomodoro,
               "mergeTime + autoStartBreak clears pendingAway first and auto-starts Pomodoro break", &problems)
        h.store.endBreak()
        h.store.stopPomodoro()

        // 2. While paused by session, canResumePomodoro is false and togglePausePomodoro does not rewind.
        h.persistence.pomodoroAutoStartBreak = false
        h.store.refresh()
        expect(h.store.startPomodoro(presetOverride: .classic), "starts 25m Pomodoro", &problems)
        h.clock.advance(120)
        h.store.togglePause()
        expect(h.store.activePomodoro?.pauseReason == .sessionPaused && !h.store.canResumePomodoro,
               "session-paused Pomodoro disables Resume", &problems)
        h.clock.advance(180)
        h.store.togglePausePomodoro()
        expect(h.store.activePomodoro?.pauseReason == .sessionPaused,
               "togglePausePomodoro stays paused while session is paused", &problems)
        h.store.togglePause()
        expect(h.store.activePomodoro?.isPaused == false
               && abs((h.store.activePomodoro?.remaining(at: h.clock.value) ?? 0) - 1_380) < 1,
               "resuming session resumes Pomodoro at 23m without rewind", &problems)

        // 3. Display sleep during Agent Hand-Off respects pomodoroHandOffBehavior == .keepTicking.
        h.persistence.offersHandOff = true
        h.persistence.pomodoroHandOffBehavior = .keepTicking
        h.store.refresh()
        h.store.handOffToAgent()
        h.store.beginSystemAway(trigger: .displaySleep)
        expect(h.store.activePomodoro?.isPaused == false,
               "displaySleep during hand-off keeps ticking when pomodoroHandOffBehavior == .keepTicking", &problems)
        h.store.takeBackFromAgent()

        // 4. Cap-before-resume: unlocking after >= longAwayCap expires stale .systemAbsent pause.
        h.store.stopPomodoro()
        h.store.stop()
        h.persistence.pomodoroIdleStartBehavior = .standalone
        h.store.refresh()
        expect(h.store.startPomodoro(presetOverride: .sprint), "starts standalone Pomodoro", &problems)
        h.store.beginSystemAway(trigger: .screenLock)
        h.clock.advance(h.persistence.longAwayCap + 60)
        _ = h.store.confirmPresence(at: h.clock.value)
        expect(h.store.activePomodoro == nil,
               "presence confirmation after >= longAwayCap expires stale pause instead of resuming", &problems)

        // 5. Switching to independentWallClock lifts a standalone .systemAbsent pause immediately.
        expect(h.store.startPomodoro(presetOverride: .sprint), "starts standalone Pomodoro", &problems)
        h.store.beginSystemAway(trigger: .screenLock)
        expect(h.store.activePomodoro?.pauseReason == .systemAbsent, "paused by lock", &problems)
        h.persistence.pomodoroPauseBehavior = .independentWallClock
        h.store.refresh()
        expect(h.store.activePomodoro?.isPaused == false,
               "switching to independentWallClock lifts standalone .systemAbsent pause", &problems)

        // 6. Independent wall-clock relaunch after 48 hours expires cleanly with capped 15m work (never 48h).
        let beforeEntries = h.pomodoroLog.entries.count
        h.clock.advance(300) // 5m worked
        h.store.heartbeatPomodoro()
        h.clock.advance(48 * 3_600)
        let engineWall = SessionEngine(store: h.persistence, archive: h.archive, now: now)
        let storeWall = SessionStore(engine: engineWall, schedulesTicker: false, pomodoroLog: h.pomodoroLog, now: now)
        expect(storeWall.activePomodoro == nil, "48h closed wall-clock Pomodoro expires past cap on relaunch", &problems)
        expect(h.pomodoroLog.entries.count == beforeEntries + 1
               && abs((h.pomodoroLog.entries.last?.actualWorkSeconds ?? 0) - 900) < 1,
               "48h closed wall-clock round logs honest 15m targetDuration instead of 48h", &problems)

        // 7. Relaunch behind locked screen (awayAtLaunch == true) freezes Pomodoro as .systemAbsent.
        // Use the freshly relaunched `storeWall` (which mirrors disk after step 6 expired the old timer).
        h.persistence.pomodoroPauseBehavior = .pauseWithSession
        h.persistence.pomodoroIdleStartBehavior = .startFocusSession
        storeWall.refresh()
        storeWall.start()
        expect(storeWall.startPomodoro(presetOverride: .sprint), "starts attached Pomodoro before lock relaunch", &problems)
        h.clock.advance(300)
        storeWall.heartbeatPomodoro()
        engineWall.persist()
        h.clock.advance(60)
        let lockedEngine = SessionEngine(store: h.persistence, archive: h.archive, now: now)
        if let savedState = h.persistence.loadState() {
            lockedEngine.restore(from: savedState, awayAtLaunch: true)
        }
        let lockedStore = SessionStore(engine: lockedEngine, schedulesTicker: false, pomodoroLog: h.pomodoroLog,
                                       now: now, readDisplayAwake: { false })
        expect(lockedStore.activePomodoro?.pauseReason == .systemAbsent,
               "relaunch behind lock screen (awayAtLaunch) keeps Pomodoro frozen as .systemAbsent", &problems)

        // 8. Quick menu bar switch notifies Settings observer hook.
        var notified = false
        h.store.onPomodoroPreferenceChanged = { notified = true }
        h.store.setPomodoroMenuBarMode(.sessionLeftPomodoroRight)
        expect(notified && h.persistence.pomodoroMenuBarMode == .sessionLeftPomodoroRight,
               "setPomodoroMenuBarMode fires onPomodoroPreferenceChanged for open Settings windows", &problems)

        return problems
    }
}
