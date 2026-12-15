import AppKit
import Foundation
import SwiftUI

/// Regression checks for the 12 confirmed Breaks, Pomodoro & Haptics audit bugs
/// (C2, H1–H5, M1–M4, L1–L2). All fixtures use `TestClock`, `MemoryDefaults`,
/// and explicit calendars so every check passes in any time zone.
enum BreaksPomodoroAuditFixChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("C2: Pomodoro Auto-start breaks never fires behind lock, sleeping display, or Agent Hand-Off",
         c2AutoStartBreakBlockedWhenLockedAsleepOrHandedOff),
        ("H1: After Eyes fires at 20m, break status advances cleanly to the next countdown instead of sticking on Break due",
         h1EyesAfterFiringAdvancesToNextCountdown),
        ("H2: Attached Pomodoro lifts systemAbsent after non-locked wake and after Step Away return",
         h2AttachedPomodoroLiftsSystemAbsentAfterNonLockedWakeAndStepAway),
        ("H3: Pomodoro work-complete HUD wraps action buttons cleanly inside popoverWidth from 100% to 160% zoom",
         h3PomodoroWorkDoneHUDWrapsWithinPopoverWidthAcrossZooms),
        ("H4: Session expiring at longAwayCap under continueStandalone does not unpause a stale Pomodoro or clamp pauseStart to 8h",
         h4LongAwayExpiryUnderContinueStandaloneDoesNotUnpauseAbandonedPomodoro),
        ("H5: Answering It was a break from Pomodoro workOvertime ends the round at pauseStart, advances round, respects autoStartNext, and finishes Single Block",
         h5AwayBreakFromWorkOvertimeHonestsEndRoundAndSingleBlock),
        ("M1: Starting Pomodoro under muteMainRhythm preserves active Later snoozes and Deep Work / Flow guard timing",
         m1PomodoroMuteMainRhythmPreservesSnoozeAndGuardTiming),
        ("M2: Settings Haptics Restore Defaults turns Haptics off without opening the mouse link",
         m2HapticsRestoreDefaultsDisablesHapticsWithoutOpeningMouse),
        ("M3: A future lastBreakNotice from backward clock skew never silences break reminders",
         m3FutureLastBreakNoticeDoesNotSilenceReminders),
        ("M4: Queued second absence preserves Absence 1 Pomodoro credit and Undo rolls back credit and log entries cleanly",
         m4QueuedSecondAbsenceAndUndoKeepPomodoroCreditHonest),
        ("L1: Settings Pomodoro keeps Countdown format and When work finishes enabled when hidden from the menu bar",
         l1PomodoroSettingsKeepFormatAndOvertimeEnabledWhenHiddenFromMenuBar),
        ("L2: Replacing a Pomodoro work-done HUD keeps showingPomodoroHUD true for the replacement HUD",
         l2ReplacingPomodoroHUDKeepsShowingFlagTrue),
    ]

    // MARK: - Helpers

    private struct Harness {
        let dir: URL
        let suite: String
        let defaults: UserDefaults
        let persistence: PersistenceStore
        let archive: SessionArchive
        let usage: AppUsageArchive
        let engine: SessionEngine
        let pomodoroLog: PomodoroLog
        let store: SessionStore
        let clock: TestClock
        let calendar: Calendar

        func cleanUp() {
            persistence.removeAll()
            MemoryDefaults.remove(named: suite)
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private static func makeHarness(
        tag: String,
        idleSeconds: @escaping () -> TimeInterval = { 0 },
        inputCount: @escaping () -> UInt64? = { 1 },
        displayAwake: @escaping () -> Bool = { true }
    ) -> Harness {
        let dir = SelfTest.scratchDirectory()
        let suite = "fc-selftest-bp-audit-\(tag)-\(UUID().uuidString)"
        let defaults = MemoryDefaults.suite(named: suite) ?? .standard
        let persistence = PersistenceStore(defaults: defaults)
        persistence.removeAll()
        let calendar = SelfTest.gregorian
        let clock = TestClock(SelfTest.base)
        let now: () -> Date = { clock.value }
        let archive = SessionArchive(directory: dir, calendar: calendar, now: now)
        let usage = AppUsageArchive(directory: dir, now: now)
        let engine = SessionEngine(store: persistence, archive: archive, now: now)
        let pomodoroLog = PomodoroLog(directory: dir)
        let store = SessionStore(
            engine: engine,
            schedulesTicker: false,
            pomodoroLog: pomodoroLog,
            now: now,
            idle: IdleMonitor(idleSeconds: idleSeconds, inputCount: inputCount),
            readDisplayAwake: displayAwake,
            frontmostApplication: { ("com.apple.dt.Xcode", "Xcode") }
        )
        store.usage = usage
        store.periodCalendarBase = calendar
        return Harness(dir: dir, suite: suite, defaults: defaults, persistence: persistence,
                       archive: archive, usage: usage, engine: engine, pomodoroLog: pomodoroLog,
                       store: store, clock: clock, calendar: calendar)
    }

    private static let base = SelfTest.base
    private static func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }
    private static func stretch(_ from: Double, _ to: Double) -> AppUsageSession {
        AppUsageSession(bundleID: "com.a", appName: "Alpha", start: at(from), end: at(to))
    }

    // MARK: - C2

    private static func c2AutoStartBreakBlockedWhenLockedAsleepOrHandedOff() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // Case A: Auto-start breaks ON + independentWallClock, locked 5m before 0:00, left 1h.
            do {
                let h = makeHarness(tag: "c2-a")
                defer { h.cleanUp() }
                h.persistence.pomodoroAutoStartBreak = true
                h.persistence.pomodoroPauseBehavior = .independentWallClock
                h.store.refresh()

                var autoBreakCue = 0
                h.store.onPomodoroWorkDoneAutoBreak = { autoBreakCue += 1 }
                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .classic), "C2-A starts 25m Pomodoro", &problems)

                // Manual pause while present and unlocked still allows Take a Break even after 60s.
                h.store.togglePause()
                h.clock.advance(60)
                expect(h.store.canTakeBreak, "manual pause at desk still permits Take a Break after 60s", &problems)
                h.store.togglePause()

                // Work 20m, then lock Mac.
                h.clock.advance(20 * 60)
                h.store.screenLocked = true
                h.store.beginSystemAway(trigger: .screenLock)

                // 5m into lock -> Pomodoro reaches 0:00.
                h.clock.advance(5 * 60)
                h.store.runTick()
                expect(!h.store.canTakeBreak, "C2-A: canTakeBreak is false while locked", &problems)
                expect(!h.store.isOnBreak && h.engine.state == .running && h.engine.currentNonCountingStart != nil,
                       "C2-A: auto-start break must not fire behind lock or close awayInterval", &problems)
                expect(autoBreakCue == 0 && h.store.activePomodoro?.phase == .workOvertime,
                       "C2-A: Pomodoro enters workOvertime quietly without starting a fake break", &problems)

                // Remain locked 55m more (total 60m), then unlock -> full 60m away question opens.
                h.clock.advance(55 * 60)
                h.store.screenLocked = false
                h.engine.transition(on: .awayEnded)
                _ = h.store.confirmPresence(at: h.clock.value)
                _ = h.store.catchUpWithEngine()
                if case .awaitingUserDecision(let away, _) = h.engine.state {
                    expect(abs(away - 3_600) < 1, "C2-A: unlock preserves full 60m absence, got \(away)", &problems)
                } else {
                    problems.append("C2-A: expected awaitingUserDecision after 60m lock, got \(h.engine.state)")
                }
            }

            // Case B: Locked 20m (>= breakThreshold) before 0:00 must not fire onNeedsDecision behind lock.
            do {
                var idleSec: TimeInterval = 0
                let h = makeHarness(tag: "c2-b", idleSeconds: { idleSec })
                defer { h.cleanUp() }
                h.persistence.pomodoroAutoStartBreak = true
                h.persistence.pomodoroPauseBehavior = .independentWallClock
                h.persistence.idlePauseThreshold = FocusConstants.never
                h.store.refresh()

                var needsDecisionBehindLock = 0
                h.engine.onNeedsDecision = { _, _ in needsDecisionBehindLock += 1 }
                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .classic), "C2-B starts 25m Pomodoro", &problems)
                h.clock.advance(5 * 60)
                // Even if screenLocked wasn't set, open awayInterval guards canTakeBreak while nobody types.
                h.store.beginSystemAway(trigger: .screenLock)
                h.clock.advance(20 * 60)
                idleSec = 20 * 60
                h.store.runTick()
                expect(!h.store.isOnBreak && h.engine.state == .running && needsDecisionBehindLock == 0,
                       "C2-B: open awayInterval blocks auto-start break and prevents premature away prompt behind lock (state=\(h.engine.state), onBreak=\(h.store.isOnBreak), decisions=\(needsDecisionBehindLock))",
                       &problems)
            }

            // Case C: Agent Hand-Off + keepTicking + Auto-start breaks (display asleep and display awake).
            for awake in [false, true] {
                var displayAwake = true
                var idleSec: TimeInterval = 0
                let inputs: UInt64 = 1
                let h = makeHarness(tag: "c2-c-\(awake)",
                                    idleSeconds: { idleSec },
                                    inputCount: { inputs },
                                    displayAwake: { displayAwake })
                defer { h.cleanUp() }
                h.persistence.offersHandOff = true
                h.persistence.pomodoroPauseBehavior = .pauseWithSession
                h.persistence.pomodoroHandOffBehavior = .keepTicking
                h.persistence.pomodoroAutoStartBreak = true
                h.store.refresh()

                var autoBreakCue = 0
                h.store.onPomodoroWorkDoneAutoBreak = { autoBreakCue += 1 }
                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .sprint), "C2-C starts 15m Pomodoro", &problems)
                h.clock.advance(10 * 60)
                h.store.runTick()
                h.store.handOffToAgent()
                if !awake {
                    displayAwake = false
                    h.store.beginSystemAway(trigger: .displaySleep)
                }
                h.clock.advance(5 * 60)
                idleSec = 5 * 60
                h.store.runTick()
                expect(h.engine.isHandedOff && !h.store.isOnBreak && autoBreakCue == 0,
                       "C2-C (awake=\(awake)): Auto-start breaks must not kill active Agent Hand-Off (handedOff=\(h.engine.isHandedOff), onBreak=\(h.store.isOnBreak), cue=\(autoBreakCue))",
                       &problems)
            }

            return problems
        }
    }

    // MARK: - H1

    private static func h1EyesAfterFiringAdvancesToNextCountdown() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // Steady (50m main, 20m Eyes, 90m guard) end-to-end through SessionStore.
            do {
                let h = makeHarness(tag: "h1-steady")
                defer { h.cleanUp() }
                var shown: [BreakPrompt] = []
                h.store.onBreakDue = { shown.append($0); return true }

                h.usage.record(stretch(0, 20))
                h.clock.value = at(20)
                h.store.refresh()
                expect(shown.count == 1 && shown[0].tier == .micro, "H1: Eyes fires at 20m", &problems)
                expect(!h.store.isBreakDue && h.store.breakLabel == "Look away in 20m",
                       "H1: immediately after Eyes fires at 20m, popover advances to Look away in 20m, got isBreakDue=\(h.store.isBreakDue) label=\(h.store.breakLabel)",
                       &problems)

                h.usage.record(stretch(20, 25))
                h.clock.value = at(25)
                h.store.refresh()
                expect(!h.store.isBreakDue && h.store.nextBreakTier == .micro && h.store.breakLabel == "Look away in 15m",
                       "H1: at 25m Steady shows Look away in 15m (not stuck Break due), got isBreakDue=\(h.store.isBreakDue) label=\(h.store.breakLabel)",
                       &problems)

                // At 40m Eyes fires a second time, then advances to main Break in 10m (since next Eyes at 60m > 50m).
                h.usage.record(stretch(25, 40))
                h.clock.value = at(40)
                h.store.refresh()
                expect(shown.count == 2 && shown[1].tier == .micro, "H1: Eyes repeats at 40m", &problems)
                expect(!h.store.isBreakDue && h.store.nextBreakTier == .cognitive && h.store.breakLabel == "Break in 10m",
                       "H1: after 40m Eyes fires, popover advances to Break in 10m, got isBreakDue=\(h.store.isBreakDue) label=\(h.store.breakLabel)",
                       &problems)

                h.usage.record(stretch(40, 41))
                h.clock.value = at(41)
                h.store.refresh()
                expect(!h.store.isBreakDue && h.store.breakLabel == "Break in 9m",
                       "H1: at 41m Steady reads Break in 9m, got \(h.store.breakLabel)", &problems)

                // At 50m main break is genuinely due and stays amber Break due.
                h.usage.record(stretch(41, 50))
                h.clock.value = at(50)
                h.store.refresh()
                expect(shown.last?.tier == .cognitive && h.store.isBreakDue && h.store.breakLabel == "Break due",
                       "H1: at 50m cognitive main break is due and shows Break due, got \(h.store.breakLabel)", &problems)
            }

            // Deep work (90m) & Custom 35m & Eyes-only Core evaluations.
            let deep = BreakPlan(rhythm: BreakRhythm(.deepWork), eyes: true, guardLength: 5_400, override: nil)
            let deep21 = BreakReminder.evaluate([stretch(0, 21)], now: at(21),
                                                last: BreakNotice(tier: .micro, at: at(20), work: 1_200),
                                                plan: deep)
            expect(deep21.due == nil && deep21.next?.tier == .micro && deep21.next?.seconds == 19 * 60,
                   "H1: Deep work at 21m advances to Look away in 19m, got due=\(String(describing: deep21.due)) next=\(String(describing: deep21.next))",
                   &problems)
            let deep81 = BreakReminder.evaluate([stretch(0, 81)], now: at(81),
                                                last: BreakNotice(tier: .micro, at: at(80), work: 1_200),
                                                plan: deep)
            expect(deep81.due == nil && deep81.next?.tier == .cognitive && deep81.next?.seconds == 9 * 60,
                   "H1: Deep work at 81m after 80m Eyes advances to cognitive (9m), got due=\(String(describing: deep81.due)) next=\(String(describing: deep81.next))",
                   &problems)

            let custom35 = BreakPlan(rhythm: BreakRhythm(.custom, custom: CustomRhythm(workMinutes: 35, breakMinutes: 5)),
                                     eyes: true, guardLength: 5_400, override: nil)
            let c21 = BreakReminder.evaluate([stretch(0, 21)], now: at(21),
                                             last: BreakNotice(tier: .micro, at: at(20), work: 1_200),
                                             plan: custom35)
            expect(c21.due == nil && c21.next?.tier == .cognitive && c21.next?.seconds == 14 * 60,
                   "H1: Custom 35m at 21m after 20m Eyes advances to cognitive (14m), got due=\(String(describing: c21.due)) next=\(String(describing: c21.next))",
                   &problems)

            let eyesOnly = BreakPlan(rhythm: nil, eyes: true, guardLength: nil, override: nil)
            let eo21 = BreakReminder.evaluate([stretch(0, 21)], now: at(21),
                                              last: BreakNotice(tier: .micro, at: at(20), work: 1_200),
                                              plan: eyesOnly)
            expect(eo21.due == nil && eo21.next?.tier == .micro && eo21.next?.seconds == 19 * 60,
                   "H1: Eyes-only at 21m advances to next Eyes in 19m, got due=\(String(describing: eo21.due)) next=\(String(describing: eo21.next))",
                   &problems)

            return problems
        }
    }

    // MARK: - H2

    private static func h2AttachedPomodoroLiftsSystemAbsentAfterNonLockedWakeAndStepAway() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // Trigger A: Non-locked display sleep (< breakThreshold) -> wake -> single keystroke -> tick.
            do {
                var idleSec: TimeInterval = 0
                var inputs: UInt64 = 1
                var awake = true
                let h = makeHarness(tag: "h2-a",
                                    idleSeconds: { idleSec },
                                    inputCount: { inputs },
                                    displayAwake: { awake })
                defer { h.cleanUp() }

                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .classic), "H2-A starts Pomodoro", &problems)
                h.clock.advance(120)
                h.store.runTick()

                // Display sleeps for 5m (< 10m breakThreshold).
                awake = false
                h.store.beginSystemAway(trigger: .displaySleep)
                expect(h.store.activePomodoro?.pauseReason == .systemAbsent,
                       "H2-A: display sleep pauses attached Pomodoro as systemAbsent", &problems)

                h.clock.advance(5 * 60)
                // Display wakes without lock, single keypress confirms presence.
                awake = true
                h.store.noteMachineWake()
                idleSec = 0
                inputs += 1
                h.store.runTick()

                expect(h.engine.state == .running && h.engine.currentNonCountingStart == nil,
                       "H2-A: session resolved short non-locked sleep cleanly", &problems)
                expect(h.store.activePomodoro?.isPaused == false,
                       "H2-A: attached Pomodoro must resume from systemAbsent after non-locked wake, got \(String(describing: h.store.activePomodoro?.pauseReason))",
                       &problems)
            }

            // Trigger B: Lock -> unlock after 20m (awaitingUserDecision) -> Step Away -> switch to work app.
            do {
                var inputs: UInt64 = 1
                let h = makeHarness(tag: "h2-b", idleSeconds: { 0 }, inputCount: { inputs })
                defer { h.cleanUp() }

                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .classic), "H2-B starts Pomodoro", &problems)
                h.clock.advance(120)

                h.store.screenLocked = true
                h.store.beginSystemAway(trigger: .screenLock)
                expect(h.store.activePomodoro?.pauseReason == .systemAbsent, "H2-B locked -> systemAbsent", &problems)

                h.clock.advance(20 * 60)
                h.store.screenLocked = false
                h.engine.transition(on: .awayEnded)
                _ = h.store.confirmPresence(at: h.clock.value)
                _ = h.store.catchUpWithEngine()
                expect(h.store.pendingAway != nil && h.store.activePomodoro?.pauseReason == .systemAbsent,
                       "H2-B: away prompt holds systemAbsent", &problems)

                // User clicks Step Away -> .paused(.away), then returns via a work app activation.
                h.store.markAway()
                expect(h.store.isAway, "H2-B: Step Away entered paused(.away)", &problems)
                h.clock.advance(60)
                inputs += 1
                _ = h.store.handleApplicationActivation(bundleID: "com.apple.dt.Xcode", name: "Xcode")
                _ = h.store.catchUpWithEngine()
                expect(h.engine.state == .running, "H2-B: work app activation resumed session from Step Away", &problems)
                expect(h.store.activePomodoro?.isPaused == false,
                       "H2-B: attached Pomodoro must resume from systemAbsent after Step Away -> work app, got \(String(describing: h.store.activePomodoro?.pauseReason))",
                       &problems)
            }

            return problems
        }
    }

    // MARK: - H3

    private static func h3PomodoroWorkDoneHUDWrapsWithinPopoverWidthAcrossZooms() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let savedZoom = ZoomModel.shared.percent
            defer { ZoomModel.shared.apply(percent: savedZoom) }

            let h = makeHarness(tag: "h3")
            defer { h.cleanUp() }
            h.store.start()
            expect(h.store.startPomodoro(presetOverride: .classic, cycleModeOverride: .repeating),
                   "H3 starts repeating Pomodoro", &problems)
            h.clock.advance(1_500)
            _ = h.store.pomodoroEngine.tick()
            guard let pomo = h.store.pomodoroEngine.active else {
                return problems + ["H3: expected active Pomodoro in workOvertime"]
            }

            let fourButtonContent = AppCoordinator.pomodoroWorkDoneContent(pomo, store: h.store)
            expect(fourButtonContent.buttons.count == 4,
                   "H3: repeating work-done HUD has 4 buttons, got \(fourButtonContent.buttons.count)", &problems)

            let twoButtonCopy = BreakHUDCopy.breakOver(threadName: "Coding")
            let twoButtonContent = BreakHUDContent(
                title: fourButtonContent.title,
                detail: fourButtonContent.detail,
                symbolName: fourButtonContent.symbolName,
                buttons: twoButtonCopy.buttons.enumerated().map { idx, choice in
                    BreakHUDButton(title: choice.title, isPrimary: idx == 0) {}
                },
                duration: FocusConstants.breakHUDSeconds,
                onTimeout: nil
            )

            for zoom in [100, 120, 140, 160] {
                ZoomModel.shared.apply(percent: zoom)
                let fourSize = BreakHUD.measuredFittingSize(for: fourButtonContent)
                let twoSize = BreakHUD.measuredFittingSize(for: twoButtonContent)
                expect(fourSize.width <= Tokens.popoverWidth + 0.5,
                       "H3 (\(zoom)%): 4-button HUD width \(fourSize.width) exceeds popoverWidth \(Tokens.popoverWidth)",
                       &problems)
                expect(fourSize.height > twoSize.height + 10,
                       "H3 (\(zoom)%): 4-button HUD height \(fourSize.height) must wrap onto 2 rows beyond 1-row height \(twoSize.height)",
                       &problems)
            }

            return problems
        }
    }

    // MARK: - H4

    private static func h4LongAwayExpiryUnderContinueStandaloneDoesNotUnpauseAbandonedPomodoro() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // 1. Core expireIfStale expires .sessionPaused past cap (no unpausing).
            do {
                let h = makeHarness(tag: "h4-core")
                defer { h.cleanUp() }
                let config = PomodoroConfig(preset: .classic, cycleMode: .repeating)
                h.store.pomodoroEngine.start(config: config, attachedThreadID: UUID(), isStandalone: false)
                h.clock.advance(5 * 60)
                h.store.pomodoroEngine.pause(reason: .sessionPaused)
                h.clock.advance(h.persistence.longAwayCap)
                expect(h.store.pomodoroEngine.expireIfStale(cap: h.persistence.longAwayCap),
                       "H4-core: expireIfStale expires .sessionPaused Pomodoro at longAwayCap", &problems)
                expect(h.store.pomodoroEngine.active == nil, "H4-core: active cleared", &problems)
                expect(h.pomodoroLog.entries.count == 1 && h.pomodoroLog.entries[0].outcome == .stoppedEarly,
                       "H4-core: logs honest 5m stoppedEarly at pauseStart", &problems)
            }

            // 2. Full store Case A: session expires at longAwayCap under continueStandalone -> no phantom round.
            do {
                var idleSec: TimeInterval = 0
                let h = makeHarness(tag: "h4-store-a", idleSeconds: { idleSec })
                defer { h.cleanUp() }
                h.persistence.pomodoroOnSessionStop = .continueStandalone
                h.persistence.idlePauseThreshold = FocusConstants.never
                h.store.refresh()

                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .classic), "H4-A starts Pomodoro", &problems)
                h.clock.advance(5 * 60)
                h.store.togglePause() // manual pause -> .sessionPaused at 5m
                expect(h.store.activePomodoro?.pauseReason == .sessionPaused, "H4-A paused with session", &problems)

                // Stay away for longAwayCap (4h) -> session expires to .idle.
                h.clock.advance(h.persistence.longAwayCap)
                idleSec = h.persistence.longAwayCap
                h.store.runTick()
                _ = h.store.catchUpWithEngine()
                expect(h.engine.state == .idle && h.store.activePomodoro == nil,
                       "H4-A: 4h-abandoned Pomodoro expires instead of detaching and unpausing, got \(String(describing: h.store.activePomodoro))",
                       &problems)

                // Advance 25m more: zero phantom completed rounds.
                h.clock.advance(25 * 60)
                h.store.runTick()
                expect(h.pomodoroLog.entries.allSatisfy { $0.outcome != .completed },
                       "H4-A: no phantom completed round logged after 4h abandonment", &problems)
            }

            // 3. Case B: detaching while still unattended (< cap) preserves original pauseStart as systemAbsent
            // instead of clamping forward and doubling stale expiry to 8h.
            do {
                let h = makeHarness(tag: "h4-store-b")
                defer { h.cleanUp() }
                let config = PomodoroConfig(preset: .classic, cycleMode: .repeating)
                h.store.pomodoroEngine.start(config: config, attachedThreadID: UUID(), isStandalone: false)
                h.clock.advance(5 * 60)
                let originalPauseStart = h.clock.value
                h.store.pomodoroEngine.pause(reason: .sessionPaused)
                h.clock.advance(3 * 3_600) // 3h paused (< 4h cap)
                h.store.pomodoroEngine.detachFromSession(cap: h.persistence.longAwayCap,
                                                         preservePauseAsSystemAbsent: true)
                expect(h.store.pomodoroEngine.active?.isStandalone == true
                       && h.store.pomodoroEngine.active?.pauseReason == .systemAbsent
                       && h.store.pomodoroEngine.active?.pauseStart == originalPauseStart,
                       "H4-B: unattended detach preserves original pauseStart as systemAbsent", &problems)
                // Only 1h more reaches the true 4h cap (not 4h more = 7h/8h!).
                h.clock.advance(3_600)
                expect(h.store.pomodoroEngine.expireIfStale(cap: h.persistence.longAwayCap),
                       "H4-B: expires at true 4h mark from original pauseStart", &problems)
            }

            // 4. Normal manual stop while present & manually paused (< cap) still detaches and runs standalone.
            do {
                let h = makeHarness(tag: "h4-manual-stop")
                defer { h.cleanUp() }
                h.persistence.pomodoroOnSessionStop = .continueStandalone
                h.store.refresh()
                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .classic), "H4-manual starts Pomodoro", &problems)
                h.clock.advance(60)
                h.store.togglePause()
                h.clock.advance(60)
                h.store.stop()
                expect(h.engine.state == .idle
                       && h.store.activePomodoro?.isStandalone == true
                       && h.store.activePomodoro?.isPaused == false,
                       "H4-manual: deliberate Stop at desk detaches cleanly into running standalone mode", &problems)
            }

            return problems
        }
    }

    // MARK: - H5

    private static func h5AwayBreakFromWorkOvertimeHonestsEndRoundAndSingleBlock() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // 1. Repeating Pomodoro: complete Round 1 -> 1m overtime -> 10m away break -> answer tookBreak.
            do {
                var inputs: UInt64 = 1
                let h = makeHarness(tag: "h5-repeat", inputCount: { inputs })
                defer { h.cleanUp() }
                h.persistence.pomodoroAutoStartNextRound = false
                h.persistence.breakThreshold = 5 * 60
                h.store.refresh()

                let s1Start = h.clock.value
                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .classic, cycleModeOverride: .repeating),
                       "H5 starts repeating 25/5 Pomodoro", &problems)
                h.clock.advance(25 * 60)
                inputs += 1
                h.store.runTick()
                expect(h.store.activePomodoro?.phase == .workOvertime, "H5 entered workOvertime at 25m", &problems)

                // Work 1m overtime with live input, then walk away for 10m (short break, < 15m long break).
                h.clock.advance(60)
                inputs += 1
                h.store.runTick()
                let departedAt = h.clock.value
                h.store.beginSystemAway(trigger: .screenLock)
                h.clock.advance(10 * 60)
                let returnedAt = h.clock.value
                h.engine.transition(on: .awayEnded)
                _ = h.store.catchUpWithEngine()
                h.clock.advance(60) // deliberation before answering
                expect(h.store.resolve(.tookBreak), "H5 tookBreak resolves", &problems)

                let entry = h.pomodoroLog.entries.first
                expect(entry?.end == departedAt,
                       "H5: Round 1 entry ends at departure (\(departedAt)), not answer time (\(h.clock.value)), got \(String(describing: entry?.end))",
                       &problems)
                let stretch1 = DateInterval(start: s1Start, end: departedAt)
                let stretch2 = DateInterval(start: returnedAt, end: h.clock.value)
                expect(h.pomodoroLog.entries(overlapping: [stretch1]).count == 1
                       && h.pomodoroLog.entries(overlapping: [stretch2]).isEmpty,
                       "H5: Round 1 overlaps Stretch 1 only, never Stretch 2", &problems)
                expect(h.store.activePomodoro?.round == 2
                       && h.store.activePomodoro?.phase == .awaitingNextRound,
                       "H5: advances to Round 2 in awaitingNextRound when autoStartNextRound is off, got round=\(String(describing: h.store.activePomodoro?.round)) phase=\(String(describing: h.store.activePomodoro?.phase))",
                       &problems)
            }

            // 2. Repeating with autoStartNextRound == true advances to Round 2 in .working.
            do {
                let h = makeHarness(tag: "h5-autonext")
                defer { h.cleanUp() }
                h.persistence.pomodoroAutoStartNextRound = true
                h.persistence.breakThreshold = 5 * 60
                h.store.refresh()

                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .classic, cycleModeOverride: .repeating),
                       "H5-auto starts Pomodoro", &problems)
                h.clock.advance(25 * 60)
                h.store.runTick()
                h.store.beginSystemAway(trigger: .screenLock)
                h.clock.advance(6 * 60) // >= 5m shortBreak, < 15m longBreak
                h.engine.transition(on: .awayEnded)
                _ = h.store.catchUpWithEngine()
                expect(h.store.resolve(.tookBreak), "H5-auto tookBreak resolves", &problems)
                expect(h.store.activePomodoro?.round == 2 && h.store.activePomodoro?.phase == .working,
                       "H5-auto: advances to Round 2 in .working when autoStartNextRound is on", &problems)
            }

            // 3. Single Block: answering tookBreak from workOvertime finishes cleanly (never restarts a 2nd block).
            do {
                var inputs: UInt64 = 1
                let h = makeHarness(tag: "h5-single", inputCount: { inputs })
                defer { h.cleanUp() }
                h.persistence.pomodoroAutoStartNextRound = true
                h.persistence.breakThreshold = 5 * 60
                h.store.refresh()

                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .classic, cycleModeOverride: .singleBlock),
                       "H5-single starts Single Block", &problems)
                h.clock.advance(25 * 60)
                inputs += 1
                h.store.runTick()
                h.clock.advance(60)
                inputs += 1
                h.store.runTick()
                let departedAt = h.clock.value
                h.store.beginSystemAway(trigger: .screenLock)
                h.clock.advance(10 * 60)
                h.engine.transition(on: .awayEnded)
                _ = h.store.catchUpWithEngine()
                h.clock.advance(60)
                expect(h.store.resolve(.tookBreak), "H5-single tookBreak resolves", &problems)
                expect(h.store.activePomodoro == nil,
                       "H5-single: completed Single Block finishes cleanly after away break instead of restarting", &problems)
                expect(h.pomodoroLog.entries.first?.end == departedAt,
                       "H5-single: logged end stays at departure", &problems)
            }

            return problems
        }
    }

    // MARK: - M1

    private static func m1PomodoroMuteMainRhythmPreservesSnoozeAndGuardTiming() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // 1. Active Later snooze is NOT wiped or mislogged .credited when Pomodoro starts under muteMainRhythm.
            do {
                let h = makeHarness(tag: "m1-snooze")
                defer { h.cleanUp() }
                var shown: [BreakPrompt] = []
                h.store.onBreakDue = { shown.append($0); return true }

                h.usage.record(stretch(0, 55))
                h.clock.value = at(55)
                h.store.refresh()
                guard let prompt = shown.last, prompt.tier == .cognitive else {
                    return problems + ["M1: expected cognitive prompt at 55m"]
                }
                h.store.laterBreak(prompt)
                expect(h.persistence.breakClock.snooze?.tier == .cognitive
                       && h.persistence.breakClock.snooze?.count == 1,
                       "M1: Later snooze stored before Pomodoro", &problems)

                h.store.start()
                h.persistence.pomodoroBreakReminderPolicy = .muteMainRhythm
                expect(h.store.startPomodoro(presetOverride: .classic), "M1 starts Pomodoro", &problems)
                h.usage.record(stretch(55, 56))
                h.clock.value = at(56)
                h.store.refresh()

                expect(h.persistence.breakClock.snooze?.tier == .cognitive
                       && h.persistence.breakClock.snooze?.count == 1,
                       "M1: starting Pomodoro under muteMainRhythm must preserve Later snooze, got \(String(describing: h.persistence.breakClock.snooze))",
                       &problems)
                expect(h.store.breakLog.prompts.last?.outcome == .later,
                       "M1: Later prompt must stay .later, not mislogged .credited, got \(String(describing: h.store.breakLog.prompts.last?.outcome))",
                       &problems)
            }

            // 2. Deep work (90m/15m, guard 90m) and Flow preserve guard timing and rest gap under muteMainRhythm.
            do {
                let h = makeHarness(tag: "m1-guards")
                defer { h.cleanUp() }
                h.store.start()
                h.persistence.pomodoroBreakReminderPolicy = .muteMainRhythm
                expect(h.store.startPomodoro(presetOverride: .classic), "M1-guards starts Pomodoro", &problems)

                let deep = BreakPlan(rhythm: BreakRhythm(.deepWork), eyes: true, guardLength: 5_400, override: nil)
                if let effDeep = h.store.resolvedBreakPlanForActivePomodoro(deep) {
                    expect(effDeep.workLength(.cognitive) == nil,
                           "M1: Deep work main tier is muted during Pomodoro", &problems)
                    expect(effDeep.workLength(.ultradian) == 6_300 && effDeep.rest(.ultradian) == 900,
                           "M1: Deep work guard keeps 105m spacing and 15m rest gap, got work=\(String(describing: effDeep.workLength(.ultradian))) rest=\(effDeep.rest(.ultradian))",
                           &problems)
                } else {
                    problems.append("M1: expected non-nil effective plan for Deep work")
                }

                let flow = BreakPlan(rhythm: BreakRhythm(.flow), eyes: true, guardLength: 5_400, override: nil)
                if let effFlow = h.store.resolvedBreakPlanForActivePomodoro(flow) {
                    expect(effFlow.isFlow && effFlow.creditGap == nil,
                           "M1: Flow guard keeps Flow's dynamic rest rule during Pomodoro", &problems)
                } else {
                    problems.append("M1: expected non-nil effective plan for Flow")
                }
            }

            return problems
        }
    }

    // MARK: - M2

    private final class SpyMouseLink: MouseHapticLink {
        var opened = 0
        var closed = 0
        func open() { opened += 1 }
        func close() { closed += 1 }
        func play(_ waveform: UInt8) {}
        func rediscover(completion: @escaping (MouseLinkStatus) -> Void) { completion(.noMouse) }
    }

    private static func m2HapticsRestoreDefaultsDisablesHapticsWithoutOpeningMouse() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-bp-audit-m2-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["M2: no memory defaults"] }

            let persistence = PersistenceStore(defaults: defaults)
            let mouse = SpyMouseLink()
            let player = HapticPlayer(isEnabled: { persistence.hapticsEnabled }, mouse: mouse, trackpad: { _ in })
            let apps = InstalledAppCatalog(discoverStandard: { [] }, discoverSpotlight: { [] }, observed: { [] })
            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in },
                                         installedAppCatalog: apps, haptics: player)

            // Restore Defaults while already off must stay false and never open the HID link.
            settings.hapticStrength = .strong
            settings.hapticStyle = .longRoll
            settings.restoreDefaults(for: .haptics)
            expect(!settings.hapticsEnabled && !persistence.hapticsEnabled && mouse.opened == 0,
                   "M2: Restore Defaults keeps haptics off without opening MX Master 4 link (enabled=\(settings.hapticsEnabled), opened=\(mouse.opened))",
                   &problems)
            expect(settings.hapticStrength == HapticProfile.standard.strength
                   && settings.hapticStyle == HapticProfile.standard.style
                   && settings.hapticDuration == HapticProfile.standard.duration,
                   "M2: Restore Defaults resets strength, style and duration to standard", &problems)

            // Restore Defaults while turned on disables haptics and closes the link.
            settings.hapticsEnabled = true
            expect(mouse.opened == 1, "M2: enabling haptics opens link once", &problems)
            let closedBefore = mouse.closed
            settings.restoreDefaults(for: .haptics)
            expect(!settings.hapticsEnabled && !persistence.hapticsEnabled && mouse.closed == closedBefore + 1,
                   "M2: Restore Defaults turns haptics back off and closes link (enabled=\(settings.hapticsEnabled), closed=\(mouse.closed), before=\(closedBefore))",
                   &problems)

            return problems
        }
    }

    // MARK: - M3

    private static func m3FutureLastBreakNoticeDoesNotSilenceReminders() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let futureNotice = BreakNotice(tier: .ultradian, at: at(200), work: 5_400)
            let eval = BreakReminder.evaluate([stretch(0, 95)], now: at(95), last: futureNotice)
            expect(eval.due == .ultradian && eval.prompt?.tier == .ultradian,
                   "M3: future lastBreakNotice must not silence ultradian break reminder, got due=\(String(describing: eval.due)) prompt=\(String(describing: eval.prompt?.tier))",
                   &problems)

            let direct = BreakReminder.prompt([stretch(0, 95)], now: at(95), last: futureNotice)
            expect(direct?.tier == .ultradian, "M3: direct prompt ignores future lastBreakNotice", &problems)

            // SessionStore clears future lastBreakNotice and delivers the prompt.
            let h = makeHarness(tag: "m3-store")
            defer { h.cleanUp() }
            var shown: [BreakPrompt] = []
            h.store.onBreakDue = { shown.append($0); return true }
            h.persistence.lastBreakNotice = futureNotice
            h.usage.record(stretch(0, 95))
            h.clock.value = at(95)
            h.store.refresh()
            expect(shown.last?.tier == .ultradian, "M3-store: prompt delivered despite prior future notice", &problems)
            expect(h.persistence.lastBreakNotice?.at == at(95),
                   "M3-store: saved lastBreakNotice replaced with current timestamp", &problems)

            return problems
        }
    }

    // MARK: - M4

    private static func m4QueuedSecondAbsenceAndUndoKeepPomodoroCreditHonest() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // Part A: Queued second absence promoted when answering Absence 1 (.mergeTime).
            do {
                let h = makeHarness(tag: "m4-queued")
                defer { h.cleanUp() }
                h.persistence.breakThreshold = 5 * 60
                h.store.refresh()

                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .classic), "M4-A starts 25m Pomodoro", &problems)
                h.clock.advance(5 * 60) // 5m worked

                // Absence 1: 10m
                h.store.beginSystemAway(trigger: .screenLock)
                h.clock.advance(10 * 60)
                h.engine.transition(on: .awayEnded)
                _ = h.store.catchUpWithEngine()
                expect(h.store.pendingAway != nil, "M4-A: Absence 1 awaits decision", &problems)

                // Wait 1m, then Absence 2: 10m while Absence 1 is still unanswered.
                h.clock.advance(60)
                h.store.beginSystemAway(trigger: .screenLock)
                h.clock.advance(10 * 60)
                h.engine.transition(on: .awayEnded)
                _ = h.store.catchUpWithEngine()

                // Answer "I was working" on Absence 1 -> Absence 2 is promoted immediately.
                h.clock.advance(60)
                expect(h.store.resolve(.mergeTime), "M4-A: Absence 1 mergeTime resolves", &problems)
                expect(h.store.pendingAway != nil, "M4-A: Absence 2 promoted immediately", &problems)

                // Answer "I was away" on Absence 2 -> session resumes with Absence 1 credited.
                h.clock.advance(60)
                expect(h.store.resolve(.continueSession), "M4-A: Absence 2 continueSession resolves", &problems)
                let remaining = h.store.activePomodoro?.remaining(at: h.clock.value) ?? -1
                expect(abs(remaining - 600) < 2,
                       "M4-A: Absence 1 (10m) + initial 5m credited -> 10m (600s) left, got \(remaining)s", &problems)
            }

            // Part B: Undo of a .mergeTime away decision rolls back Pomodoro credit and completed round log.
            do {
                let h = makeHarness(tag: "m4-undo")
                defer { h.cleanUp() }
                h.persistence.breakThreshold = 5 * 60
                h.store.refresh()

                h.store.start()
                expect(h.store.startPomodoro(presetOverride: .classic), "M4-B starts 25m Pomodoro", &problems)
                h.clock.advance(10 * 60) // 10m worked -> 15m left

                // 20m away -> answering "I was working" pushes 10m + 20m = 30m -> .workOvertime + 1 logged round.
                h.store.beginSystemAway(trigger: .screenLock)
                h.clock.advance(20 * 60)
                h.engine.transition(on: .awayEnded)
                _ = h.store.catchUpWithEngine()
                expect(h.store.resolve(.mergeTime), "M4-B: mergeTime resolves", &problems)
                expect(h.store.activePomodoro?.phase == .workOvertime && h.pomodoroLog.entries.count == 1,
                       "M4-B: mergeTime completed round and logged entry", &problems)

                // Undo the away decision -> Pomodoro rolls back to .working with 15m remaining and empty log.
                expect(h.store.undoAwayDecision(), "M4-B: undoAwayDecision succeeds", &problems)
                expect(h.store.activePomodoro?.phase == .working,
                       "M4-B: Undo returns Pomodoro from workOvertime to .working, got \(String(describing: h.store.activePomodoro?.phase))",
                       &problems)
                let remAfterUndo = h.store.activePomodoro?.remaining(at: h.clock.value) ?? -1
                expect(abs(remAfterUndo - 900) < 2,
                       "M4-B: Undo restores 15m (900s) remaining, got \(remAfterUndo)s", &problems)
                expect(h.store.activePomodoro?.completedRounds == 0 && h.pomodoroLog.entries.isEmpty,
                       "M4-B: Undo removes phantom completed round from PomodoroLog, got \(h.pomodoroLog.entries.count)",
                       &problems)
            }

            return problems
        }
    }

    // MARK: - L1

    private static func l1PomodoroSettingsKeepFormatAndOvertimeEnabledWhenHiddenFromMenuBar() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-bp-audit-l1-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["L1: no memory defaults"] }

            let persistence = PersistenceStore(defaults: defaults)
            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })

            let scenarios: [(String, Bool, PomodoroMenuBarMode)] = [
                ("menu bar icon off", false, .pomodoroOnly),
                ("Session only mode", true, .sessionOnly),
            ]
            for (label, iconOn, mode) in scenarios {
                settings.showsMenuBarIcon = iconOn
                settings.pomodoroMenuBarMode = mode
                let host = NSHostingView(rootView: SettingsGroups(model: settings, section: .pomodoro)
                    .frame(width: SettingsLayout.sheetWidth))
                host.frame = NSRect(x: 0, y: 0, width: SettingsLayout.sheetWidth, height: 1_200)
                host.layoutSubtreeIfNeeded()

                let controls = SettingsGroups.PomodoroMenuBarControlsState(showsMenuBarIcon: iconOn, mode: mode)
                expect(controls.showInMenuBarEnabled == iconOn
                       && controls.countdownFormatEnabled
                       && !controls.menuBarIconEnabled
                       && controls.whenWorkFinishesEnabled,
                       "L1 (\(label)): PomodoroMenuBarControlsState keeps format and overtime enabled while gating menu-bar-only controls, got \(controls)",
                       &problems)

                var segmented: [NSSegmentedControl] = []
                func walk(_ view: NSView) {
                    if let seg = view as? NSSegmentedControl { segmented.append(seg) }
                    for child in view.subviews { walk(child) }
                }
                walk(host)

                let formatControl = segmented.first { seg in
                    (0..<seg.segmentCount).contains { seg.label(forSegment: $0) == PomodoroMenuBarFormat.minutesAndSeconds.title }
                }
                let iconControl = segmented.first { seg in
                    (0..<seg.segmentCount).contains { seg.label(forSegment: $0) == PomodoroMenuBarIcon.goalRingAndTimerMark.title }
                }

                expect(formatControl?.isEnabled == true,
                       "L1 (\(label)): Countdown format segmented control stays enabled in live view, got \(String(describing: formatControl?.isEnabled))",
                       &problems)
                expect(iconControl?.isEnabled == false,
                       "L1 (\(label)): Menu bar icon segmented control stays disabled in live view, got \(String(describing: iconControl?.isEnabled))",
                       &problems)
            }

            return problems
        }
    }

    // MARK: - L2

    private static func l2ReplacingPomodoroHUDKeepsShowingFlagTrue() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let hud = BreakHUD()
            defer { hud.dismiss() }

            var showingPomodoroHUD = false
            var timeouts = 0
            @MainActor func showWorkDone(title: String) {
                hud.show(BreakHUDContent(
                    title: title, detail: "Round 1 · 25m focused.", symbolName: "timer",
                    buttons: [BreakHUDButton(title: "End Pomodoro", isPrimary: false) { showingPomodoroHUD = false }],
                    duration: FocusConstants.breakHUDSeconds,
                    onTimeout: {
                        timeouts += 1
                        showingPomodoroHUD = false
                    }
                ))
                showingPomodoroHUD = true
            }

            showWorkDone(title: "Pomodoro 1")
            expect(showingPomodoroHUD && timeouts == 0, "L2: first HUD sets showingPomodoroHUD = true", &problems)

            // Showing a second Pomodoro HUD within 12s fires the replaced HUD's onTimeout synchronously
            // inside `hud.show`, then sets showingPomodoroHUD = true for the replacement HUD.
            showWorkDone(title: "Pomodoro 2")
            expect(timeouts == 1 && showingPomodoroHUD,
                   "L2: replaced HUD timed out synchronously while showingPomodoroHUD stays true for HUD 2 (timeouts=\(timeouts), showing=\(showingPomodoroHUD))",
                   &problems)

            // Replacing with a non-Pomodoro HUD clears showingPomodoroHUD cleanly via HUD 2's onTimeout.
            hud.show(BreakHUDContent(
                title: "Break's over", detail: "", symbolName: "cup.and.saucer.fill",
                buttons: [BreakHUDButton(title: "Done", isPrimary: true) {}],
                duration: FocusConstants.breakHUDSeconds, onTimeout: nil
            ))
            expect(timeouts == 2 && !showingPomodoroHUD,
                   "L2: replacing Pomodoro HUD with Break's over clears showingPomodoroHUD", &problems)

            return problems
        }
    }
}
