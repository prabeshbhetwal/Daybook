import Foundation

/// Comprehensive regression suite for the Dec 2026 forensic incident and
/// full 46-bug logic/state-machine/accounting/restore/UI audit.
enum FullLogicAuditChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Dec 5-6 incident: live clocks stay honest across shadow absences and queued gaps are asked",
         dec5IncidentAndQueuedSecondAbsence),
        ("PresenceGate enforces 5s floor behind lock, confirms post-wake input, and catches <10s phantoms",
         presenceGateLockWakeAndPhantomResets),
        ("WatchDetector, QuietSampler, and Hand-Off handle Electron keep-awakes, post-film caps, and display sleep",
         watchDetectorQuietSamplerAndHandOffEdges),
        ("AutoSessionDetector, dwell guard, and handleApplicationActivation respect locks, pauses, and Step Away",
         autoSessionDwellAndStepAwayGuards),
        ("Breaks resolve open away intervals, respect idle pauses, and ActivityAutomation handles early deadlines",
         breakAndActivityAutomationIntegrity),
        ("Read-only safety, restore checkpoints, undo spans/chains, Remove retry, AppUsage, and MachineEvent exit",
         readOnlyMetadataRestoreAndRemoveRetry),
        ("Category credit deduplication, midnight thread apps, deferred goal closing, digest, appsOnly, and HistoryTree",
         midnightAccountingGoalsAndCaches),
        ("AskSettingCatalog Never encoding, substring precedence, and overnight Story pending away card",
         askSettingsCatalogAndNeverEncoding),
    ]

    // MARK: - 1. Dec 5–6 incident & queued second absences (#1, #2, #4, #6, #13, #46a)

    private static func dec5IncidentAndQueuedSecondAbsence() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        // Start at 22:29 local time so midnight sits squarely inside the test.
        let dayStart = calendar.startOfDay(for: SelfTest.base)
        let start = dayStart.addingTimeInterval(22 * 3_600 + 29 * 60)
        let clock = TestClock(start)
        let engine = SelfTest.makeEngine(clock)
        engine.store.idlePauseThreshold = 5 * 60
        engine.store.breakThreshold = 15 * 60
        engine.store.longAwayCap = 4 * 3_600

        var attentionCalls = 0
        engine.onAwayQuestionNeedsAttention = { attentionCalls += 1 }

        engine.start(workType: .deepWork, intent: "Focus session")
        clock.advance(98) // 22:30:38
        engine.transition(on: .awayBegan(trigger: .screenLock))
        clock.advance(18 * 60 + 13) // 22:48:51
        engine.transition(on: .awayEnded)
        guard case .awaitingUserDecision = engine.state else {
            return ["expected awaitingUserDecision after 18m absence, got \(engine.state)"]
        }

        // Work 7m (22:48:51 -> 22:55:51), then lock for 46m.
        clock.advance(7 * 60)
        engine.transition(on: .awayBegan(trigger: .screenLock))
        // Locked tick (5s < idlePauseThreshold) must NOT close the open away interval (#4).
        clock.advance(5)
        engine.transition(on: .idleObserved(seconds: 5))
        clock.advance(46 * 60 - 5) // 23:41:51
        engine.transition(on: .awayEnded)
        expect(attentionCalls == 1, "closing 46m second absence should request attention, got \(attentionCalls)", &problems)

        // Work 41m crossing midnight (23:41:51 -> 00:22:51: ~18m Sat + ~23m Sun).
        clock.advance(41 * 60)
        let realAbsenceStart = clock.value
        engine.transition(on: .awayBegan(trigger: .screenLock))
        clock.advance(2 * 3_600 + 48 * 60) // 03:10:51 (2h 48m < 4h cap)
        let realReturn = clock.value
        engine.transition(on: .awayEnded)
        expect(attentionCalls == 2, "closing 2h 48m real absence should request attention, got \(attentionCalls)", &problems)

        // Work 2m after returning (03:10:51 -> 03:12:51).
        clock.advance(2 * 60)

        // Live clocks MUST exclude all shadow absences (#2).
        let expectedTotal: TimeInterval = 98 + 7 * 60 + 41 * 60 + 2 * 60 // 51m 38s
        SelfTest.expectClose(engine.elapsed, expectedTotal,
                             "elapsed must exclude 46m + 2h 48m shadow absences (expected ~51m38s), got \(engine.elapsed)",
                             &problems)
        let expectedToday: TimeInterval = realAbsenceStart.timeIntervalSince(dayStart.addingTimeInterval(24 * 3_600)) + 2 * 60
        SelfTest.expectClose(engine.elapsedToday(calendar: calendar), expectedToday,
                             "elapsedToday must reflect only post-midnight work (~25m), not 3h 11m, got \(engine.elapsedToday(calendar: calendar))",
                             &problems)
        expect(engine.runningPausedSpans != nil,
               "runningPausedSpans must remain trusted when shadow absences are recorded", &problems)

        // Answer Question #1 ("Dinner"): predecessor keeps trusted pausedSpans (#6) and Question #2 promotes (#1).
        expect(engine.decide(.tookBreak, label: "Dinner"), "answering Q1 should succeed", &problems)
        let predecessor = engine.archive.records.first { $0.workType == .deepWork }
        expect(predecessor?.exactPausedSpans != nil,
               "predecessor record must preserve trusted exactPausedSpans", &problems)
        guard case .awaitingUserDecision(let away2, _) = engine.state else {
            return problems + ["Q2 (46m absence) should promote immediately after answering Q1, got \(engine.state)"]
        }
        SelfTest.expectClose(away2, 46 * 60, "Q2 should ask about the 46m absence", &problems)

        // Answer Question #2 -> promotes Question #3 (2h 48m real absence).
        expect(engine.decide(.continueSession), "answering Q2 should succeed", &problems)
        guard case .awaitingUserDecision(let away3, _) = engine.state else {
            return problems + ["Q3 (2h 48m absence) should promote after answering Q2, got \(engine.state)"]
        }
        SelfTest.expectClose(away3, 2 * 3_600 + 48 * 60, "Q3 should ask about the 2h 48m absence", &problems)

        // Answer Question #3 -> running session starts cleanly at 03:10:51 with 2m elapsed (not 50m+!).
        expect(engine.decide(.continueSession), "answering Q3 should succeed", &problems)
        expect(engine.state == .running, "engine should be running after answering all absences, got \(engine.state)", &problems)
        SelfTest.expectClose(engine.sessionStartDate.timeIntervalSince(realReturn), 0,
                             "final running session should start at the 3:10 return", &problems)
        SelfTest.expectClose(engine.elapsed, 2 * 60,
                             "final running timer should read 2m since return, not 50m+, got \(engine.elapsed)", &problems)

        // A second absence past the cap ends the stretch where it began, with
        // idlePauseThreshold == Never too (#4), keeps its question, and leaves
        // Start free to begin a clean session (#13).
        let clock2 = TestClock(SelfTest.base)
        let heldEngine = SelfTest.makeEngine(clock2)
        heldEngine.store.idlePauseThreshold = FocusConstants.never
        heldEngine.store.breakThreshold = 10 * 60
        heldEngine.store.longAwayCap = 3_600
        heldEngine.start(workType: .deepWork, intent: "Evening")
        clock2.advance(10 * 60)
        heldEngine.transition(on: .awayBegan(trigger: .screenLock))
        clock2.advance(15 * 60)
        heldEngine.transition(on: .awayEnded)
        clock2.advance(5 * 60)
        clock2.advance(3_700)
        heldEngine.transition(on: .idleObserved(seconds: 3_700))
        expect(heldEngine.state == .idle,
               "unlocked absence >= longAwayCap with idlePauseThreshold == Never must end the stretch, got \(heldEngine.state)", &problems)
        SelfTest.expectClose(heldEngine.archive.records.first?.workSeconds ?? 0, 15 * 60,
                             "the ended stretch keeps the work on both sides of the question", &problems)
        expect(heldEngine.awayDecisions.last.map { !$0.isResolved } == true, "the question waits, unanswered", &problems)
        heldEngine.start(workType: .deepWork, intent: "Fresh")
        expect(heldEngine.state == .running,
               "Start after an ended second absence should start a fresh running session, got \(heldEngine.state)", &problems)
        SelfTest.expectClose(heldEngine.elapsed, 0, "fresh session starts at 0s", &problems)
        return problems
    }

    // MARK: - 2. PresenceGate lock floor, post-wake input, <10s phantoms & quietStart (#3, #15, #38, #9b)

    private static func presenceGateLockWakeAndPhantomResets() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        var gate = PresenceGate()

        // Confirm active, lock 1s later -> quietSeconds must be >= 5s (never wipes awayInterval, #3).
        _ = gate.observe(rawIdleSeconds: 0, at: clock.value, displayAwake: true, screenLocked: false, inputCount: 10)
        clock.advance(1)
        let lockedSample = gate.observe(rawIdleSeconds: 1, at: clock.value, displayAwake: true, screenLocked: true, inputCount: 10)
        if case .quiet(let seconds) = lockedSample {
            expect(seconds >= FocusConstants.awayDebounce,
                   "locked sample 1s after input must stay >= 5s, got \(seconds)s", &problems)
        } else {
            problems.append("locked sample must be quiet")
        }

        // Post-wake Tick 1 with counterMoved confirms immediately (#15a).
        clock.advance(600)
        gate.noteMachineWake()
        clock.advance(1)
        let tick1Confirm = gate.observe(rawIdleSeconds: 0.4, at: clock.value, displayAwake: true, screenLocked: false, inputCount: 11)
        if case .active = tick1Confirm {} else {
            problems.append("post-wake Tick 1 with moved input counter should confirm immediately")
        }

        // Post-wake Tick 2 with idle >= previous and counterMoved also confirms (#15a).
        clock.advance(600)
        gate.noteMachineWake()
        clock.advance(1)
        _ = gate.observe(rawIdleSeconds: 0.2, at: clock.value, displayAwake: true, screenLocked: false, inputCount: 11)
        clock.advance(1)
        let tick2Confirm = gate.observe(rawIdleSeconds: 0.6, at: clock.value, displayAwake: true, screenLocked: false, inputCount: 12)
        if case .active = tick2Confirm {} else {
            problems.append("post-wake Tick 2 with moved counter should confirm even when idle >= previous")
        }

        // Periodic 7s uncounted HID resets must NOT defeat idle forever (#15b).
        for _ in 0..<4 {
            clock.advance(7)
            _ = gate.observe(rawIdleSeconds: 7, at: clock.value, displayAwake: true, screenLocked: false, inputCount: 12)
            clock.advance(1)
            _ = gate.observe(rawIdleSeconds: 0.3, at: clock.value, displayAwake: true, screenLocked: false, inputCount: 12)
        }
        clock.advance(1)
        let afterPhantoms = gate.observe(rawIdleSeconds: 0.4, at: clock.value, displayAwake: true, screenLocked: false, inputCount: 12)
        if case .quiet(let secs) = afterPhantoms {
            expect(secs >= 20, "periodic <10s uncounted resets must accumulate quiet, got \(secs)s", &problems)
        } else {
            problems.append("periodic <10s uncounted HID resets falsely returned .active")
        }

        // quietStartBeforeSystemAway uses lastInputMovedAt when HID reset to 0 before sleep (#38).
        clock.advance(120)
        let sleepStart = gate.quietStartBeforeSystemAway(rawIdleSeconds: 0.1, inputCount: 12, at: clock.value)
        expect(sleepStart != nil && clock.value.timeIntervalSince(sleepStart!) >= 120,
               "quietStartBeforeSystemAway should backdate when counters did not move despite raw=0.1", &problems)

        // Live isQuietWithoutInput check works when ticker was stopped (#9b).
        var awayGate = PresenceGate()
        let t0 = SelfTest.base
        _ = awayGate.observe(rawIdleSeconds: 0, at: t0, displayAwake: true, screenLocked: false, inputCount: 50)
        let tLater = t0.addingTimeInterval(300)
        expect(awayGate.isQuietWithoutInput(rawIdleSeconds: 300, inputCount: 50, at: tLater),
               "stopped-ticker check should report quiet when counters did not move", &problems)
        expect(!awayGate.isQuietWithoutInput(rawIdleSeconds: 0.2, inputCount: 51, at: tLater),
               "stopped-ticker check should clear once input counter increments", &problems)
        return problems
    }

    // MARK: - 3. WatchDetector, QuietSampler & Hand-Off (#5, #14, #16, #35, #36, #37, #39)

    private static func watchDetectorQuietSamplerAndHandOffEdges() -> [String] {
        var problems: [String] = []
        // Idle chat/browser Electron keep-awakes are not watching (#16).
        expect(!WatchDetector.classifiesAsWatching(bundleID: "com.tinyspeck.slackmacgap", assertNames: ["Electron"]),
               "Slack generic Electron assertion must not classify as Watching", &problems)
        expect(!WatchDetector.classifiesAsWatching(bundleID: "company.thebrowser.dia", assertNames: ["powerSaveBlocker"]),
               "Dia generic powerSaveBlocker must not classify as Watching", &problems)
        // Explicit Video Wake Lock still watches even if browser overridden to coding (#16).
        expect(WatchDetector.classifiesAsWatching(bundleID: "company.thebrowser.dia",
                                                  assertNames: ["Video Wake Lock"],
                                                  overrides: ["company.thebrowser.dia": AppPurpose.coding.rawValue]),
               "Explicit Video Wake Lock should still classify as Watching despite coding override", &problems)

        // QuietSampler: simultaneous film + passive traffic emits byAgent: false (#36b).
        var sampler = QuietSampler()
        let t0 = SelfTest.base
        let combo = sampler.read(now: t0, quiet: 120, film: true, agentSeen: t0,
                                 agentIsExplicit: false, idlePaused: false)
        if case .watchingObserved(_, let byAgent) = combo.event {
            expect(!byAgent, "film + passive traffic must emit byAgent: false", &problems)
        } else {
            problems.append("expected watchingObserved, got \(combo.event)")
        }

        // QuietSampler: short film clip ending does NOT disable passiveCap afterwards (#36a).
        _ = sampler.read(now: t0.addingTimeInterval(60), quiet: 180, film: false, agentSeen: t0.addingTimeInterval(60),
                         agentIsExplicit: false, idlePaused: false)
        let afterCap = sampler.read(now: t0.addingTimeInterval(60 + 16 * 60), quiet: 180 + 16 * 60,
                                    film: false, agentSeen: t0.addingTimeInterval(60 + 16 * 60),
                                    agentIsExplicit: false, idlePaused: false,
                                    pastPassiveCap: true, passiveLimit: 15 * 60)
        if case .idleObserved(let secs) = afterCap.event {
            SelfTest.expectClose(secs, 16 * 60, "post-film passiveCap should emit idle since filmEndedAt", &problems)
        } else {
            problems.append("short earlier film clip disabled passiveCap, got \(afterCap.event)")
        }

        // Hand-Off: agentUnattendedLimit == longAwayCap pauses instead of killing session (#14),
        // display sleep leaves declared Hand-Off running (#37), and stop() caps overflow at limitEnd (#39).
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        engine.store.offersHandOff = true
        engine.store.agentUnattendedLimit = 3_600
        engine.store.longAwayCap = 3_600
        engine.start(workType: .deepWork, intent: "Cloud build")
        clock.advance(60)
        engine.handOff(app: "com.microsoft.VSCode")
        let since = clock.value

        // Display dimming must NOT end declared cloud Hand-Off (#37).
        clock.advance(10 * 60)
        engine.transition(on: .awayBegan(trigger: .displaySleep))
        expect(engine.isHandedOff, "display sleep must leave declared Hand-Off running", &problems)

        // Reaching 1h limit enters .paused(.idle), and an immediate idleObserved(1h) must NOT kill it (#14).
        clock.advance(50 * 60)
        engine.observeHandOff(lastInput: since)
        expect(engine.state == .paused(reason: .idle), "hand-off limit should pause as idle, got \(engine.state)", &problems)
        engine.transition(on: .idleObserved(seconds: 3_600))
        expect(engine.state == .paused(reason: .idle),
               "idleObserved(3600) right after 1h hand-off expiry must not immediately end the session, got \(engine.state)",
               &problems)

        // stop() past unattended limit without an intervening observeHandOff caps work at limitEnd (#39).
        let stopClock = TestClock(SelfTest.base)
        let stopEngine = SelfTest.makeEngine(stopClock)
        stopEngine.store.offersHandOff = true
        stopEngine.store.agentUnattendedLimit = 3_600
        stopEngine.start(workType: .deepWork, intent: "Overflow check")
        stopClock.advance(60)
        stopEngine.handOff(app: "com.microsoft.VSCode")
        stopClock.advance(2 * 3_600)
        expect(stopEngine.stop(), "stop should succeed", &problems)
        SelfTest.expectClose(stopEngine.archive.records.last?.workSeconds ?? -1, 3_660,
                             "stop past unattended limit must cap work at pre-handoff + 1h limit", &problems)
        return problems
    }

    // MARK: - 4. AutoSessionDetector, dwell guard & Step Away (#7, #8, #9)

    private static func autoSessionDwellAndStepAwayGuards() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            // AutoSessionDetector never overrides a pause it did not create (#7).
            var detector = AutoSessionDetector(autoSessionPauseLimit: 600)
            let t0 = SelfTest.base
            let highScore = FocusScore(
                value: 0.9,
                signals: FocusSignals(focusedShare: 1, mediaShare: 0, activity: .active,
                                      switchesPerMinute: 0, attended: 300,
                                      dominantPurpose: .coding, dominantApp: "com.apple.dt.Xcode",
                                      dominantAppName: "Xcode"),
                explanation: "coding")
            let lowScore = FocusScore(
                value: 0.0,
                signals: FocusSignals(focusedShare: 0, mediaShare: 0, activity: .absent,
                                      switchesPerMinute: 0, attended: 0,
                                      dominantPurpose: .utility, dominantApp: nil,
                                      dominantAppName: ""),
                explanation: "idle")
            _ = detector.evaluate(score: highScore, at: t0, sessionRunning: false, sessionWasAutoStarted: false, enginePaused: false)
            _ = detector.evaluate(score: highScore, at: t0.addingTimeInterval(FocusConstants.autoStartDwell + 1),
                                  sessionRunning: false, sessionWasAutoStarted: false, enginePaused: false)
            // Engine is paused by user/Step Away (not by detector) -> detector must return .none even past minRunDwell.
            let decision = detector.evaluate(score: lowScore, at: t0.addingTimeInterval(20 * 60),
                                             sessionRunning: true, sessionWasAutoStarted: true, enginePaused: true)
            expect(decision == .none, "detector must not touch a pause it did not create, got \(decision)", &problems)

            // Dwell cannot fire while awayInterval is open (#8).
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            engine.categories.setOverride(.breakTime, for: "com.example.distraction")
            engine.start(workType: .deepWork, intent: "Dwell guard")
            clock.advance(60)
            engine.transition(on: .appActivated(bundleID: "com.example.distraction", name: "Distraction"))
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(25)
            engine.transition(on: .dwellExpired(bundleID: "com.example.distraction"))
            expect(engine.state == .running,
                   "dwellExpired behind screen lock must not enter distraction pause, got \(engine.state)", &problems)

            // handleApplicationActivation defers behind screenLocked / sleeping display and neutral Step Away (#9).
            let usageDir = SelfTest.scratchDirectory()
            let usage = AppUsageArchive(directory: usageDir, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                          idle: .disabled, now: { clock.value })
            var displayAwake = true
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value },
                                     readDisplayAwake: { displayAwake })
            store.attach(tracker: tracker, usage: usage)
            store.screenLocked = true
            let deliveredLocked = store.handleApplicationActivation(bundleID: "com.apple.dt.Xcode", name: "Xcode")
            expect(!deliveredLocked, "activation behind screenLocked must be deferred", &problems)
            store.screenLocked = false
            displayAwake = false
            let deliveredAsleep = store.handleApplicationActivation(bundleID: "com.apple.dt.Xcode", name: "Xcode")
            expect(!deliveredAsleep, "activation behind sleeping display must be deferred", &problems)
            displayAwake = true

            // Activating a neutral app during Step Away must NOT resume tracker (#9c).
            engine.transition(on: .awayEnded)
            engine.categories.setOverride(.neutral, for: "com.apple.finder")
            store.markAway()
            tracker.suspend()
            _ = store.handleApplicationActivation(bundleID: "com.apple.finder", name: "Finder")
            expect(store.isAway && tracker.currentBundleID == nil,
                   "neutral app activation during Step Away must keep tracker suspended", &problems)
            return problems
        }
    }

    // MARK: - 5. Breaks, Beats & ActivityAutomation (#18, #19, #21, #22, #44a)

    private static func breakAndActivityAutomationIntegrity() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            // startBreak resolves open awayInterval >= breakThreshold first (#19).
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            engine.store.breakThreshold = 10 * 60
            engine.start(workType: .deepWork, intent: "Work")
            clock.advance(10 * 60)
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(20 * 60)
            let started = engine.startBreak(length: 5 * 60)
            expect(!started, "startBreak with open 20m awayInterval must refuse and ask first", &problems)
            if case .awaitingUserDecision = engine.state {} else {
                problems.append("startBreak should resolve open away into awaitingUserDecision, got \(engine.state)")
            }

            // breakReminderReachesScreen returns false during .paused(.idle) (#44a).
            let idleClock = TestClock(SelfTest.base)
            let idleEngine = SelfTest.makeEngine(idleClock)
            idleEngine.store.idlePauseThreshold = 120
            idleEngine.start(workType: .deepWork, intent: "Idle test")
            idleClock.advance(300)
            idleEngine.transition(on: .idleObserved(seconds: 200))
            let idleStore = SessionStore(engine: idleEngine, schedulesTicker: false, now: { idleClock.value })
            expect(!AppCoordinator.breakReminderReachesScreen(store: idleStore, screenLocked: false,
                                                              displayAsleep: false, machineSleeping: false),
                   "break reminder must not fire to an empty room during .paused(.idle)", &problems)

            // ActivityAutomation early timer firing reschedules .deadline (#21) and invalidation clears choice (#22).
            final class ProbeScheduler: ActivityDeadlineScheduling {
                final class Token: ActivityDeadlineCancellation {
                    var cancelled = false
                    func cancel() { cancelled = true }
                }
                var scheduled: [(date: Date, action: () -> Void, token: Token)] = []
                func schedule(at date: Date, _ action: @escaping () -> Void) -> ActivityDeadlineCancellation {
                    let token = Token()
                    scheduled.append((date, action, token))
                    return token
                }
                func fireLast() {
                    guard let last = scheduled.last, !last.token.cancelled else { return }
                    last.action()
                }
            }
            let ruleA = ActivityRule(name: "Coding", workType: .deepWork, bundleIDs: ["com.example.shared"], startAfter: 60)
            let ruleB = ActivityRule(name: "Writing", workType: .admin, bundleIDs: ["com.example.shared"], startAfter: 60)
            let t0 = SelfTest.base
            func makeInput(at date: Date, presence: ActivityPresence = .present) -> ActivityRuleInput {
                ActivityRuleInput(
                    timestamp: date, foregroundBundleID: "com.example.shared", foregroundIsActive: true,
                    controlsAreForeground: false, foregroundGeneration: 1, presence: presence,
                    trackingEnabled: true, automationEnabled: true, ruleVersion: 1,
                    rules: [ruleA, ruleB], ownership: .none, pendingManualState: false,
                    recordingCoverage: DateInterval(start: t0, end: t0.addingTimeInterval(300)))
            }
            var current = makeInput(at: t0)
            let scheduler = ProbeScheduler()
            let automation = ActivityAutomation(scheduler: scheduler, input: { current }, apply: { _ in })
            automation.observe(current)
            // Fire 10s early -> must reschedule a second deadline instead of stranding (#21).
            current = makeInput(at: t0.addingTimeInterval(50))
            scheduler.fireLast()
            expect(scheduler.scheduled.count == 2,
                   "early timer wakeup must reschedule .deadline, got \(scheduler.scheduled.count) schedules", &problems)
            // Now fire at 60s -> sets pendingChoice; then lock -> clears pendingChoice (#22).
            current = makeInput(at: t0.addingTimeInterval(60))
            scheduler.fireLast()
            expect(automation.pendingChoice != nil, "ambiguous rules should set pendingChoice", &problems)
            current = makeInput(at: t0.addingTimeInterval(65), presence: .locked)
            automation.observe(current)
            expect(automation.pendingChoice == nil, "invalidation must clear pendingChoice", &problems)

            // Active beats during .awaitingUserDecision record .input instead of .paused (#18).
            guard let r = ActivityEvidenceStoreChecks.rig(session: true, countsInput: true) else {
                return problems + ["could not build evidence rig"]
            }
            defer { r.close() }
            r.persistence.breakThreshold = 60
            r.clock.advance(120)
            r.engine.transition(on: .awayBegan(trigger: .screenLock))
            r.clock.advance(120)
            r.engine.transition(on: .awayEnded)
            r.run(35) { _ in
                r.idle.value = 0
                r.keys.value &+= 2
            }
            expect(r.beats.contains { $0.presence == .input },
                   "active typing during .awaitingUserDecision must record .input beats, got \(r.beats.map(\.presence))",
                   &problems)
            return problems
        }
    }

    // MARK: - 6. Read-only safety, restore, undo, Remove retry, AppUsage & MachineEvent (#11, #12, #28-#33, #46b)

    private static func readOnlyMetadataRestoreAndRemoveRetry() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            // Read-only SessionArchive refuses validateEdit and DecisionHistory.reconcile, and preserves metadata (#11).
            let roDir = SelfTest.scratchDirectory()
            try? FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
            let sessionsURL = roDir.appendingPathComponent("sessions.json")
            try? Data("[]".utf8).write(to: sessionsURL)
            try? FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: sessionsURL.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sessionsURL.path) }
            if (try? Data(contentsOf: sessionsURL)) == nil {
                let roArchive = SessionArchive(directory: roDir, now: { SelfTest.base })
                expect(roArchive.isReadOnly, "unreadable sessions.json must open read-only", &problems)
                expect(roArchive.validateEdit(removing: [], adding: []) != nil,
                       "validateEdit must refuse while archive is read-only", &problems)
                let dh = DecisionHistory(directory: roDir, now: SelfTest.base)
                expect(dh.reconcile(archive: roArchive) != nil,
                       "DecisionHistory.reconcile must refuse while archive is read-only", &problems)
                let metaDir = SelfTest.scratchDirectory()
                let meta = SessionMetadataArchive(directory: metaDir)
                let noteID = UUID()
                _ = meta.saveNote("Important note", for: noteID)
                let roStore = SessionStore(engine: SessionEngine(store: PersistenceStore(defaults: MemoryDefaults.suite(named: "ro-\(UUID().uuidString)") ?? .standard),
                                                                 archive: roArchive, ownBundleID: "fc.ro", schedulesDwell: false, now: { SelfTest.base }),
                                           schedulesTicker: false, metadataArchive: meta, now: { SelfTest.base })
                roStore.refreshSessionMetadataRetention()
                expect(meta.metadata(for: noteID)?.note == "Important note",
                       "read-only archive must not wipe session-metadata.json on refresh", &problems)
            }

            // replaySavedInitial adopts committed .idle checkpoint without duplicating records (#12).
            let clock = TestClock(SelfTest.base)
            let dir = SelfTest.scratchDirectory()
            let suite = "fc-audit-restore-\(UUID().uuidString)"
            let defaults = MemoryDefaults.suite(named: suite) ?? .standard
            defer { MemoryDefaults.remove(named: suite) }
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            prefs.breakThreshold = 600
            let archive = SessionArchive(directory: dir, now: { clock.value })
            let eng = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.test", schedulesDwell: false, now: { clock.value })
            eng.start(workType: .deepWork, intent: "Work")
            clock.advance(600)
            eng.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(900)
            eng.transition(on: .awayEnded)
            let staleAwaiting = eng.snapshot()
            expect(eng.decide(.tookBreak, label: "Walk"), "first answer should succeed", &problems)
            clock.advance(300)
            expect(eng.stop(), "stop should succeed", &problems)
            let countBeforeRestore = eng.archive.records.count
            let eng2 = SessionEngine(store: PersistenceStore(defaults: defaults),
                                     archive: SessionArchive(directory: dir, now: { clock.value }),
                                     ownBundleID: "fc.test", schedulesDwell: false, now: { clock.value })
            eng2.restore(from: staleAwaiting)
            expect(eng2.state == .idle && eng2.archive.records.count == countBeforeRestore,
                   "stale awaiting snapshot must adopt committed .idle checkpoint without duplicating records", &problems)

            // undoAwayDecision keeps unrelated running session's pausedSpans (#28) and keeps chain undoable (#29).
            let uClock = TestClock(SelfTest.base)
            let uEng = SelfTest.makeEngine(uClock)
            uEng.store.breakThreshold = 600
            uEng.start(workType: .deepWork, intent: "Morning")
            uClock.advance(600)
            uEng.transition(on: .awayBegan(trigger: .screenLock))
            uClock.advance(900)
            uEng.transition(on: .awayEnded)
            expect(uEng.decide(.tookBreak, label: "Coffee"), "morning break should save", &problems)
            guard let firstID = uEng.lastResolvedAwayDecision?.id else { return problems + ["missing first receipt"] }
            uClock.advance(600)
            uEng.transition(on: .awayBegan(trigger: .screenLock))
            uClock.advance(900)
            uEng.transition(on: .awayEnded)
            expect(uEng.decide(.tookBreak, label: "Lunch"), "lunch break should save", &problems)
            uClock.advance(300)
            uEng.transition(on: .manualPause)
            uClock.advance(120)
            uEng.transition(on: .manualResume)
            uClock.advance(60)
            expect(uEng.undoAwayDecision(expectedID: firstID), "undoing earlier decision should succeed", &problems)
            expect(uEng.runningPausedSpans?.count == 1,
                   "undoing an earlier decision must not wipe unrelated running session pausedSpans", &problems)
            expect(uEng.canUndoAwayDecision && uEng.lastResolvedAwayDecision != nil,
                   "remaining resolved decision must stay undoable after undoing an older one", &problems)

            // AppUsageArchive writes app-usage.json immediately on first record (#30).
            let usageDir = SelfTest.scratchDirectory()
            let freshUsage = AppUsageArchive(directory: usageDir, now: { SelfTest.base })
            freshUsage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                              start: SelfTest.base, end: SelfTest.base.addingTimeInterval(120)))
            expect(FileManager.default.fileExists(atPath: usageDir.appendingPathComponent("app-usage.json").path),
                   "app-usage.json should exist immediately after the first recorded session", &problems)

            // Retrying a refused Remove Session actually deletes the records (#31).
            let rClock = TestClock(SelfTest.base)
            var failWrite = false
            let rDir = SelfTest.scratchDirectory()
            let rEng = SessionEngine(store: PersistenceStore(defaults: MemoryDefaults.suite(named: "rm-\(UUID().uuidString)") ?? .standard),
                                     archive: SessionArchive(directory: rDir, now: { rClock.value }),
                                     ownBundleID: "fc.rm", schedulesDwell: false,
                                     correctionWriteOverride: { failWrite ? "Disk full" : nil },
                                     now: { rClock.value })
            let rStore = SessionStore(engine: rEng, schedulesTicker: false, now: { rClock.value })
            rEng.start(workType: .deepWork, intent: "To remove")
            rClock.advance(600)
            rEng.stop()
            rStore.refresh()
            if case .session(let target)? = SessionDigest.entries(records: rEng.archive.records, running: nil,
                                                                   now: rClock.value, day: rClock.value).first {
                failWrite = true
                expect(!rStore.removeSession(target), "removeSession should fail while write fails", &problems)
                failWrite = false
                expect(rStore.retryLastCorrection(), "retrying Remove Session should succeed", &problems)
                expect(rEng.archive.records.isEmpty, "retried Remove Session must actually delete the records", &problems)
            } else {
                problems.append("could not build session to test remove retry")
            }

            // Watching restore closes watching at savedAt instead of fabricating a multi-hour Watching rest (#32b).
            let wClock = TestClock(SelfTest.base)
            let wEng = SelfTest.makeEngine(wClock)
            wEng.store.breakThreshold = 600
            wEng.start(workType: .deepWork, intent: "Watch")
            wClock.advance(600)
            wEng.transition(on: .watchingObserved(seconds: 600))
            let watchSnap = wEng.snapshot()
            wClock.advance(2 * 3_600)
            let wRestored = SelfTest.makeEngine(wClock)
            wRestored.store.breakThreshold = 600
            wRestored.restore(from: watchSnap)
            let fabricated = wRestored.archive.records.filter { $0.breakOrigin == .watching && $0.workSeconds > 900 }
            expect(fabricated.isEmpty, "closed-app time must not become a multi-hour Watching rest", &problems)

            // MachineEventRecorder.recordExit ignores nil follow-up after loginwindow quit (#33).
            let mDir = SelfTest.scratchDirectory()
            let recorder = MachineEventRecorder(directory: mDir, now: { SelfTest.base })
            recorder.start(evidence: LaunchEvidence(bootSessionID: "boot-1", bootTime: SelfTest.base.addingTimeInterval(-300),
                                                    crashReports: [], panicReports: [],
                                                    now: SelfTest.base, osVersion: "15.0"))
            recorder.recordExit(MachineEventRecorder.QuitRequest(reason: nil, sender: "com.apple.loginwindow", senderName: "loginwindow"))
            recorder.recordExit(nil)
            let marker = RunMarker.load(from: mDir)
            expect(marker?.exit == .powerOffUnknown,
                   "applicationWillTerminate nil follow-up must not overwrite loginwindow .powerOffUnknown with .quit, got \(String(describing: marker?.exit))",
                   &problems)

            // SessionRecord.split ignores untrusted pausedSpans (#46b).
            let corrupt = SessionRecord(name: "Corrupt", workType: .deepWork,
                                        start: SelfTest.base, end: SelfTest.base.addingTimeInterval(1_200),
                                        workSeconds: 1_200,
                                        pausedSpans: [DateInterval(start: SelfTest.base.addingTimeInterval(300), duration: 600)])
            expect(corrupt.canSplit(at: SelfTest.base.addingTimeInterval(600)),
                   "canSplit should ignore untrusted pausedSpans", &problems)
            return problems
        }
    }

    // MARK: - 7. Accounting, midnight threadApps, goals, digest, appsOnly & HistoryTree (#24-#27, #41, #43)

    private static func midnightAccountingGoalsAndCaches() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            // GoalDayResults.close marks limits unjudged when appUse is empty (#26b).
            let limit = DailyGoalItem(target: .app("com.example.video"), kind: .limit, seconds: 1_800)
            let closed = GoalDayResults.close(goals: [limit], credit: ["deepWork": 3_600], appUse: [:]) ?? []
            expect(closed.first?.unjudged == true && closed.first?.met == false,
                   "app limit with no app-use evidence must be unjudged and not met, got \(closed)", &problems)

            // StoryChronology omits phantom 0m Day 2 card and preserves loose app usage
            // when a stretch is 100% paused across midnight; running paused across midnight
            // also omits a phantom 0m digest row on Day 2 (#27).
            let cal = Calendar.current
            let day1 = cal.startOfDay(for: SelfTest.base)
            let day2 = cal.date(byAdding: .day, value: 1, to: day1)!
            let pausedOverMidnight = SessionRecord(
                name: "Overnight", workType: .deepWork,
                start: day2.addingTimeInterval(-3_600), end: day2.addingTimeInterval(1_800),
                workSeconds: 3_600,
                pausedSpans: [DateInterval(start: day2, end: day2.addingTimeInterval(1_800))])
            let looseDay2Use = AppUsageSession(bundleID: "com.apple.Safari", appName: "Safari",
                                               start: day2.addingTimeInterval(300),
                                               end: day2.addingTimeInterval(900))
            let day2Moments = StoryChronology.build(records: [pausedOverMidnight], running: nil,
                                                    usage: [looseDay2Use], day: day2,
                                                    now: day2.addingTimeInterval(3_600), calendar: cal)
            let hasPhantomSession = day2Moments.contains {
                if case .entry(.session) = $0 { return true }
                return false
            }
            let keptLooseAppUse = day2Moments.contains {
                if case .appUse(_, let seconds) = $0 { return seconds >= 599 }
                return false
            }
            expect(!hasPhantomSession && keptLooseAppUse,
                   "100% paused Day 2 tail must omit phantom 0m Story card and preserve loose app usage, got \(day2Moments)",
                   &problems)
            let runningOverMidnight = RunningThread(
                threadID: UUID(), name: "Overnight live", workType: .deepWork,
                start: day2.addingTimeInterval(-3_600),
                worked: 3_600,
                pausedSpans: [DateInterval(start: day2, end: day2.addingTimeInterval(1_800))])
            let runningDay2Entries = SessionDigest.entries(records: [], running: runningOverMidnight,
                                                           now: day2.addingTimeInterval(1_800),
                                                           day: day2, calendar: cal)
            expect(runningDay2Entries.isEmpty,
                   "running session 100% paused across midnight must not emit phantom 0m row on Day 2", &problems)

            // threadApps right after midnight keeps apps from pre-midnight continuable thread (#25).
            let postMidnight = day2.addingTimeInterval(5 * 60)
            let tClock = TestClock(postMidnight)
            let tDir = SelfTest.scratchDirectory()
            let tUsage = AppUsageArchive(directory: tDir, now: { tClock.value })
            let tEng = SelfTest.makeEngine(tClock)
            let threadID = UUID()
            let preStart = day2.addingTimeInterval(-35 * 60)
            let preEnd = day2.addingTimeInterval(-5 * 60)
            tEng.archive.append(SessionRecord(name: "Late work", workType: .deepWork,
                                              start: preStart, end: preEnd, workSeconds: 1_800, threadID: threadID))
            tUsage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                          start: preStart, end: preEnd))
            let tStore = SessionStore(engine: tEng, schedulesTicker: false, now: { tClock.value })
            tStore.attach(tracker: AppUsageTracker(archive: tUsage, ownBundleID: "fc.test", idle: .disabled, now: { tClock.value }),
                          usage: tUsage)
            tStore.refreshContinuations()
            if let summary = tStore.continuableThreads.first(where: { $0.threadID == threadID }) {
                expect(tStore.threadApps(summary).primary?.bundleID == "com.apple.dt.Xcode",
                       "continuable thread right after midnight must preserve pre-midnight primary app", &problems)
            } else {
                problems.append("expected pre-midnight thread in continuableThreads")
            }

            // ActivityDerivation.appsOnly subtracts replacing agent spans (#41).
            let span = DateInterval(start: SelfTest.base, end: SelfTest.base.addingTimeInterval(600))
            let recorded = RecordedActivity(
                segments: [TimelineSegment(id: UUID(), bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                           start: span.start, end: span.end)],
                spans: [span])
            let agentSpan = AgentSpan(start: span.start.addingTimeInterval(300), end: span.end,
                                      since: span.start.addingTimeInterval(300), app: "com.apple.dt.Xcode", declared: true)
            let shape = ActivityDerivation.appsOnly(recorded, bounds: span, purposeOverrides: [:],
                                                    counted: [span], agent: [agentSpan])
            SelfTest.expectClose(shape.credited["coding"] ?? 0, 300,
                                 "appsOnly must exclude replacing agent spans from human credit", &problems)

            // HistoryTreeBuilder.patching re-scans best when live focus drops (#43).
            let dayA = day1
            let dayB = day2
            let histA = HistoryDay(date: dayA, tracked: 3_600, focused: 1_800, sessions: 1,
                                   appBundleIDs: [], workTypes: [.deepWork])
            let histBHigh = HistoryDay(date: dayB, tracked: 3_600, focused: 3_600, sessions: 1,
                                       appBundleIDs: [], workTypes: [.deepWork])
            let histBLow = HistoryDay(date: dayB, tracked: 3_600, focused: 600, sessions: 1,
                                      appBundleIDs: [], workTypes: [.deepWork])
            let weekSpan = DateInterval(start: dayA, end: cal.date(byAdding: .day, value: 2, to: day1)!)
            let top = HistoryTop(place: HistoryPlace(level: .week, span: weekSpan),
                                 firstDay: dayA, today: dayB, calendar: cal)
            let byDate = [dayA: histA, dayB: histBHigh]
            let initial = HistoryTreeBuilder.summary(top: top, byDate: byDate, live: histBHigh, calendar: cal)
            let patched = HistoryTreeBuilder.patching(initial, top: top, byDate: byDate,
                                                      cachedToday: histBHigh, live: histBLow, calendar: cal)
            SelfTest.expectClose(patched.best?.focused ?? 0, 1_800,
                                 "patching must re-select dayA (1800s) when live dayB drops to 600s", &problems)
            return problems
        }
    }

    // MARK: - 8. AskSettingCatalog Never/Precedence & Overnight Story Pending Card (#10, #13b, #34)

    private static func askSettingsCatalogAndNeverEncoding() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            // Setting breakThreshold to Never proposes FocusConstants.never (NOT 0!) and applies cleanly (#10).
            let neverOffer = AskSettingCatalog.evaluate(setting: "away prompt", value: "never", store: store)
            if case .change(let key, let raw, _)? = neverOffer.offers.first?.kind {
                expect(key == "breakThreshold", "expected breakThreshold, got \(key)", &problems)
                expect(Double(raw).map(FocusConstants.isNever) == true,
                       "Never must encode FocusConstants.never, not 0, got \(raw)", &problems)
                expect(AskSettingCatalog.applyValue(raw, forKey: key, store: store, settings: nil),
                       "applying Never should succeed", &problems)
                expect(FocusConstants.isNever(engine.store.breakThreshold),
                       "applying Never must persist FocusConstants.never instead of resetting to 15m default", &problems)
            } else {
                problems.append("expected setting change offer for away prompt -> never")
            }
            expect(AskDaybookGuide.durationOrNever(FocusConstants.never) == "Never",
                   "durationOrNever must format FocusConstants.never as Never, not 9,600h", &problems)

            // "2m" for away prompt snaps to 5m (300s), NEVER 0 (#10).
            let shortOffer = AskSettingCatalog.evaluate(setting: "away prompt", value: "2m", store: store)
            if case .change(_, let raw, _)? = shortOffer.offers.first?.kind {
                expect(raw == "300", "2m away prompt should snap to 300s (5m), got \(raw)", &problems)
            } else {
                problems.append("expected setting change offer for away prompt -> 2m")
            }

            // Substring precedence collisions (#34).
            let eyes = AskSettingCatalog.evaluate(setting: "20-minute eye reminders", value: "off", store: store)
            if case .change(let key, _, _)? = eyes.offers.first?.kind {
                expect(key == "breakEyes", "20-minute eye reminders must match breakEyes, got \(key)", &problems)
            } else {
                problems.append("expected breakEyes change offer")
            }
            let autoPause = AskSettingCatalog.evaluate(setting: "Stop paused automatic session after", value: "20m", store: store)
            if case .change(let key, _, _)? = autoPause.offers.first?.kind {
                expect(key == "autoSessionPauseLimit",
                       "Stop paused automatic session after must match autoSessionPauseLimit, got \(key)", &problems)
            } else {
                problems.append("expected autoSessionPauseLimit change offer")
            }
            let fullAway = AskSettingCatalog.evaluate(setting: "full-screen away prompt", value: "45m", store: store)
            if case .change(let key, _, _)? = fullAway.offers.first?.kind {
                expect(key == "fullPromptAfter",
                       "full-screen away prompt must match fullPromptAfter, got \(key)", &problems)
            } else {
                problems.append("expected fullPromptAfter change offer")
            }

            // Overnight pending away card appears on Day 1's Story timeline (#13b).
            let cal = Calendar.current
            let day1 = cal.startOfDay(for: SelfTest.base)
            let lateClock = TestClock(day1.addingTimeInterval(23 * 3_600 + 30 * 60))
            let lateEng = SelfTest.makeEngine(lateClock)
            lateEng.store.breakThreshold = 600
            let lateStore = SessionStore(engine: lateEng, schedulesTicker: false, now: { lateClock.value })
            lateEng.start(workType: .deepWork, intent: "Night")
            lateClock.advance(10 * 60)
            lateEng.transition(on: .awayBegan(trigger: .screenLock))
            lateClock.advance(15 * 60) // 23:55
            lateEng.transition(on: .awayEnded)
            lateClock.advance(20 * 60) // 00:15 Day 2!
            lateStore.selectDay(offset: -1)
            lateStore.refresh()
            let hasPendingOnDay1 = lateStore.storyTimelineItems(on: day1).contains {
                if case .pending = $0 { return true }
                return false
            }
            expect(hasPendingOnDay1, "overnight pending away card from 23:40-23:55 must still appear on Day 1 Story", &problems)
            return problems
        }
    }
}
