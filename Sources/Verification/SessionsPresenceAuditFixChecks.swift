import Foundation

/// Regression checks for the 10 confirmed Sessions, Presence, Away & Agent
/// audit fixes (C1, H6, H7, H8, H17, M5, M6, M7, M8, L3).
enum SessionsPresenceAuditFixChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("C1: Paused exit paths fold and clear open awayInterval without double-subtraction, spurious prompts, or stuck Pomodoro",
         c1PausedExitPathsFoldAwayInterval),
        ("H6: PresenceGate wake suppression survives pre-sleep input clicks and rejects synthetic-counter backdating",
         h6PresenceGatePreSleepClickAndSyntheticGuard),
        ("H7: Exiting Step Away via Stop, shortcut, Start, Quick Start, Continue, togglePause, or queued activation resumes tracking",
         h7StepAwayExitPathsResumeTracking),
        ("H8: QuietSampler keeps longAwayCap and idleAnchoredToAgent active when an explicit agent overlaps a film ending",
         h8QuietSamplerExplicitAgentOverlappingFilm),
        ("H17: Renaming or recategorizing an inserted away-correction record keeps undoAwayDecision working",
         h17UndoAwayDecisionAfterInsertedRecordRename),
        ("M5: AgentEventValidator rejects out-of-range timestamps and deduplicationFingerprint never traps",
         m5AgentEventTimestampBoundsAndSafeFingerprint),
        ("M6: WatchDetector matches lowercased PurposeMap overrides for mixed-case Electron/Chromium bundle IDs",
         m6WatchDetectorCaseInsensitiveOverrides),
        ("M7: Display-only wake arms presence gate without wiping live AI Agent Activity alerts or lapsing power coverage",
         m7DisplayWakePreservesAgentsAndPowerCoverage),
        ("M8: Stopping or replacing a session paused past longAwayCap pins record.end to pauseStartDate",
         m8StopPastLongAwayCapPinsRecordEnd),
        ("L3: Legacy reconcileAwayReceipt recognises committed credit Undo on records with updated pausedSpans",
         l3ReconcileAwayReceiptMatchesUpdatedPausedSpans),
    ]

    // MARK: - C1

    private static func c1PausedExitPathsFoldAwayInterval() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // 1A: Idle-paused (< breakThreshold) with open .displaySleep awayInterval.
            // Wake delivers pending app activation + .idleObserved(0) in the same tick.
            do {
                let clock = TestClock(SelfTest.base)
                let eng = SelfTest.makeEngine(clock)
                eng.store.idlePauseThreshold = 10 * 60
                eng.store.breakThreshold = 15 * 60
                eng.store.longAwayCap = 4 * 3_600
                eng.start(workType: .deepWork, intent: "Coding")
                eng.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                clock.advance(10 * 60)
                eng.transition(on: .awayBegan(trigger: .displaySleep))
                clock.advance(10 * 60)
                eng.transition(on: .idleObserved(seconds: 10 * 60))
                expect(eng.state == .paused(reason: .idle), "C1-1A setup: expected idle pause, got \(eng.state)", &problems)

                clock.advance(2 * 60) // total 12m absent (< 15m breakThreshold)
                eng.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                expect(eng.currentNonCountingStart == nil,
                       "C1-1A: .appActivated exiting idle pause must clear open awayInterval", &problems)
                eng.transition(on: .idleObserved(seconds: 0))
                expect(eng.state == .running, "C1-1A: expected .running after idle(0), got \(eng.state)", &problems)
                SelfTest.expectClose(eng.elapsed, 600, "C1-1A: must preserve full 10m work (got \(eng.elapsed))", &problems)
                SelfTest.expectClose(eng.totalPausedDuration, 720,
                                     "C1-1A: must subtract 12m once, not twice (got \(eng.totalPausedDuration))", &problems)
                expect(eng.runningPausedSpans?.count == 1,
                       "C1-1A: pausedSpans must stay trusted with 1 span, got \(String(describing: eng.runningPausedSpans))",
                       &problems)
            }

            // 1B: Idle-paused (>= breakThreshold = 20m) with open .displaySleep awayInterval.
            // Both "It was a break" and "I was working" must preserve work and not bank shadow away.
            for answer in [UserDecision.tookBreak, UserDecision.mergeTime] {
                let clock = TestClock(SelfTest.base)
                let eng = SelfTest.makeEngine(clock)
                eng.store.idlePauseThreshold = 10 * 60
                eng.store.breakThreshold = 15 * 60
                eng.store.longAwayCap = 4 * 3_600
                eng.start(workType: .deepWork, intent: "Coding")
                eng.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                clock.advance(10 * 60)
                eng.transition(on: .awayBegan(trigger: .displaySleep))
                clock.advance(10 * 60)
                eng.transition(on: .idleObserved(seconds: 10 * 60))
                clock.advance(10 * 60) // total 20m absent (>= 15m breakThreshold)

                eng.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                if case .awaitingUserDecision(let away, _) = eng.state {
                    SelfTest.expectClose(away, 1_200, "C1-1B(\(answer)): prompt should report 20m away", &problems)
                } else {
                    problems.append("C1-1B(\(answer)): expected awaitingUserDecision, got \(eng.state)")
                }
                expect(!eng.isAwaitingUnattended,
                       "C1-1B(\(answer)): awayInterval must already be cleared upon entering awaitingUserDecision", &problems)
                // Same-tick idleObserved(0) must NOT bank shadowAway on the same 20m.
                eng.transition(on: .idleObserved(seconds: 0))
                SelfTest.expectClose(eng.elapsed, 600,
                                     "C1-1B(\(answer)): elapsed before decision must stay 10m, got \(eng.elapsed)", &problems)

                expect(eng.decide(answer), "C1-1B(\(answer)): decide should succeed", &problems)
                expect(eng.state == .running,
                       "C1-1B(\(answer)): state after decision must be .running (no duplicate prompt), got \(eng.state)",
                       &problems)
                if answer == .tookBreak {
                    let archivedWork = eng.archive.records.filter { $0.workType == .deepWork }
                    expect(archivedWork.count == 1,
                           "C1-1B(break): pre-absence 10m work must be archived, got \(archivedWork.count)", &problems)
                    SelfTest.expectClose(archivedWork.first?.workSeconds ?? 0, 600,
                                         "C1-1B(break): archived work must be 600s", &problems)
                } else {
                    SelfTest.expectClose(eng.elapsed, 1_800,
                                         "C1-1B(merge): 'I was working' must credit all 20m -> 30m total, got \(eng.elapsed)",
                                         &problems)
                    SelfTest.expectClose(eng.totalPausedDuration, 0,
                                         "C1-1B(merge): totalPausedDuration must be 0 after merge, got \(eng.totalPausedDuration)",
                                         &problems)
                }
            }

            // 1C: Manual pause + display sleep 20m + return to work app -> no double subtraction or Away Prompt.
            do {
                let clock = TestClock(SelfTest.base)
                let eng = SelfTest.makeEngine(clock)
                eng.store.breakThreshold = 15 * 60
                eng.start(workType: .deepWork, intent: "Manual")
                eng.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                clock.advance(20 * 60)
                eng.transition(on: .manualPause)
                clock.advance(5 * 60)
                eng.transition(on: .awayBegan(trigger: .displaySleep))
                clock.advance(20 * 60)
                eng.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                eng.transition(on: .idleObserved(seconds: 0))
                expect(eng.state == .running,
                       "C1-1C: manual pause + display sleep must resume to .running without Away Prompt, got \(eng.state)",
                       &problems)
                SelfTest.expectClose(eng.elapsed, 1_200,
                                     "C1-1C: manual pause work must stay 20m, got \(eng.elapsed)", &problems)
                SelfTest.expectClose(eng.totalPausedDuration, 1_500,
                                     "C1-1C: manual pause total must be 25m once, got \(eng.totalPausedDuration)", &problems)
                expect(eng.runningPausedSpans?.count == 1,
                       "C1-1C: pausedSpans must remain trusted (1 span)", &problems)
            }

            // 1D: startBreak while .paused(.manual) with open awayInterval must not double-subtract or prompt.
            do {
                let clock = TestClock(SelfTest.base)
                let eng = SelfTest.makeEngine(clock)
                eng.store.breakThreshold = 15 * 60
                eng.start(workType: .deepWork, intent: "Design")
                clock.advance(20 * 60)
                eng.transition(on: .manualPause)
                eng.transition(on: .awayBegan(trigger: .displaySleep))
                clock.advance(20 * 60)
                let started = eng.startBreak(length: 5 * 60, label: "Coffee")
                expect(started, "C1-1D: startBreak from manual pause with open awayInterval must succeed", &problems)
                expect(eng.state == .paused(reason: .onBreak),
                       "C1-1D: state must enter .paused(.onBreak), got \(eng.state)", &problems)
                SelfTest.expectClose(eng.elapsed, 1_200,
                                     "C1-1D: pre-break work must stay 20m (not 0m), got \(eng.elapsed)", &problems)
                SelfTest.expectClose(eng.totalPausedDuration, 1_200,
                                     "C1-1D: manual+sleep pause must be counted once (1200s), got \(eng.totalPausedDuration)",
                                     &problems)
                expect(eng.runningPausedSpans?.count == 1,
                       "C1-1D: pausedSpans must stay trusted with 1 span, got \(String(describing: eng.runningPausedSpans))",
                       &problems)
            }

            // 1E: Attached Pomodoro resumes from .systemAbsent after unlocked display sleep (< breakThreshold)
            // when observeIdle() resolves awayInterval via .idleObserved(0).
            do {
                let clock = TestClock(SelfTest.base)
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaults = MemoryDefaults.suite(named: "fc-selftest-c1-pomo-\(UUID().uuidString)") ?? .standard
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                prefs.breakThreshold = 15 * 60
                prefs.idlePauseThreshold = 30 * 60
                prefs.pomodoroPauseBehavior = .pauseWithSession
                let archive = SessionArchive(directory: dir, now: { clock.value })
                let eng = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test",
                                        schedulesDwell: false, now: { clock.value })
                var rawIdle: TimeInterval = 0
                var counter: UInt64 = 10
                var displayAwake = true
                let idleMon = IdleMonitor(idleSeconds: { rawIdle }, inputCount: { counter })
                let pomoLog = PomodoroLog(directory: dir)
                let st = SessionStore(engine: eng, schedulesTicker: false,
                                      pomodoroLog: pomoLog, now: { clock.value },
                                      idle: idleMon, readDisplayAwake: { displayAwake })
                eng.start(workType: .deepWork, intent: "Focus")
                st.refresh()
                expect(st.startPomodoro(presetOverride: .classic), "C1-1E: start attached Pomodoro", &problems)
                st.runTick()

                // Display sleeps for 5m (< breakThreshold); Pomodoro pauses as .systemAbsent while engine stays .running.
                clock.advance(60)
                displayAwake = false
                st.beginSystemAway(trigger: .displaySleep)
                expect(st.activePomodoro?.pauseReason == .systemAbsent,
                       "C1-1E: display sleep pauses attached Pomodoro as .systemAbsent", &problems)

                // Display wakes without lock, then user presses a key.
                clock.advance(5 * 60)
                displayAwake = true
                st.noteDisplayWake()
                clock.advance(1)
                counter += 1
                rawIdle = 0.2
                st.runTick()
                expect(eng.state == .running && eng.currentNonCountingStart == nil,
                       "C1-1E: real post-wake input resolves open display-sleep awayInterval", &problems)
                expect(st.activePomodoro?.isPaused == false,
                       "C1-1E: attached Pomodoro must resume from .systemAbsent after observeIdle resolves awayInterval, got \(String(describing: st.activePomodoro?.pauseReason))",
                       &problems)
            }

            return problems
        }
    }

    // MARK: - H6

    private static func h6PresenceGatePreSleepClickAndSyntheticGuard() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // 2A (Core): Click Apple -> Sleep moves counter 100 -> 101 before sleep;
            // hours later dark wake Tick 1 with zero post-wake input must stay quiet.
            do {
                let clock = TestClock(SelfTest.base)
                var gate = PresenceGate()
                _ = gate.observe(rawIdleSeconds: 0.2, at: clock.value, displayAwake: true,
                                 screenLocked: false, inputCount: 100)
                clock.advance(0.5)
                gate.noteSystemAwayBegan(inputCount: 101, at: clock.value)
                clock.advance(4 * 3_600)
                gate.noteMachineWake(inputCount: 101)
                clock.advance(1)
                let tick1 = gate.observe(rawIdleSeconds: 0.4, at: clock.value, displayAwake: true,
                                         screenLocked: false, inputCount: 101)
                if case .quiet = tick1 {} else {
                    problems.append("H6-2A(Core): pre-sleep Sleep click must not confirm presence on post-wake Tick 1, got \(tick1)")
                }
                expect(gate.isAwaitingConfirmation,
                       "H6-2A(Core): gate must remain awaiting confirmation after dark wake Tick 1", &problems)
                // Real human keystroke after wake confirms immediately.
                clock.advance(1)
                let human = gate.observe(rawIdleSeconds: 0.1, at: clock.value, displayAwake: true,
                                         screenLocked: false, inputCount: 102)
                if case .active = human {} else {
                    problems.append("H6-2A(Core): genuine post-wake input must confirm, got \(human)")
                }
            }

            // 2A (Store): End-to-end beginSystemAway + noteMachineWake + runTick keeps wake suppressed.
            do {
                let clock = TestClock(SelfTest.base)
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaults = MemoryDefaults.suite(named: "fc-selftest-h6-store-\(UUID().uuidString)") ?? .standard
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                let eng = SessionEngine(store: prefs, archive: SessionArchive(directory: dir, now: { clock.value }),
                                        ownBundleID: "com.test", schedulesDwell: false, now: { clock.value })
                var rawIdle: TimeInterval = 0.2
                var counter: UInt64 = 100
                var displayAwake = true
                let idleMon = IdleMonitor(idleSeconds: { rawIdle }, inputCount: { counter })
                let st = SessionStore(engine: eng, schedulesTicker: false,
                                      now: { clock.value }, idle: idleMon,
                                      readDisplayAwake: { displayAwake })
                eng.start(workType: .deepWork, intent: "Work")
                st.runTick()
                // Sleep click bumps counter between ticks before system sleep notice.
                counter = 101
                displayAwake = false
                st.beginSystemAway(trigger: .systemSleep)
                clock.advance(2 * 3_600)
                displayAwake = true
                st.noteMachineWake()
                clock.advance(1)
                rawIdle = 0.4
                st.runTick()
                expect(st.isAwaitingPresence,
                       "H6-2A(Store): dark wake Tick 1 after Sleep click must stay awaiting presence", &problems)
                expect(eng.currentNonCountingStart != nil,
                       "H6-2A(Store): overnight awayInterval must remain open on dark wake Tick 1", &problems)
            }

            // 2B: Synthetic event incrementing inputCount without resetting HID idle (3600s)
            // must NOT confirm presence or backdate into sleep.
            do {
                let clock = TestClock(SelfTest.base)
                var gate = PresenceGate()
                _ = gate.observe(rawIdleSeconds: 0.1, at: clock.value, displayAwake: true,
                                 screenLocked: false, inputCount: 200)
                clock.advance(3_600)
                gate.noteMachineWake(inputCount: 200)
                clock.advance(1)
                let synthetic1 = gate.observe(rawIdleSeconds: 3_600, at: clock.value, displayAwake: true,
                                              screenLocked: false, inputCount: 201)
                if case .quiet(let secs) = synthetic1 {
                    expect(secs >= 3_600, "H6-2B: synthetic tick 1 quiet should stay >= 3600s, got \(secs)", &problems)
                } else {
                    problems.append("H6-2B: synthetic counter bump with 3600s HID idle must stay quiet, got \(synthetic1)")
                }
                expect(gate.isAwaitingConfirmation, "H6-2B: gate must stay suppressed after synthetic bump", &problems)

                // Even after an earlier uncounted drop, a synthetic count bump an hour later must stay quiet.
                clock.advance(1)
                _ = gate.observe(rawIdleSeconds: 0.2, at: clock.value, displayAwake: true,
                                 screenLocked: false, inputCount: 201)
                clock.advance(3_600)
                let syntheticLate = gate.observe(rawIdleSeconds: 3_600, at: clock.value, displayAwake: true,
                                                 screenLocked: false, inputCount: 202)
                if case .quiet = syntheticLate {} else {
                    problems.append("H6-2B: synthetic counter bump 1h after uncounted drop must stay quiet, got \(syntheticLate)")
                }
                expect(gate.isAwaitingConfirmation, "H6-2B: gate must still await real human input", &problems)
            }

            return problems
        }
    }

    // MARK: - H7

    private static func h7StepAwayExitPathsResumeTracking() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            func makeRig() -> (clock: TestClock, eng: SessionEngine, st: SessionStore,
                               tracker: AppUsageTracker, dir: URL, resumed: () -> Int) {
                let clock = TestClock(SelfTest.base)
                let dir = SelfTest.scratchDirectory()
                let defaults = MemoryDefaults.suite(named: "fc-selftest-h7-\(UUID().uuidString)") ?? .standard
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                let archive = SessionArchive(directory: dir, now: { clock.value })
                let eng = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test",
                                        schedulesDwell: false, now: { clock.value })
                let usage = AppUsageArchive(directory: dir, now: { clock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.test",
                                              idle: .disabled, now: { clock.value })
                let st = SessionStore(engine: eng, schedulesTicker: false,
                                      applicationIsRunning: { _ in true },
                                      activateApplication: { _, _ in },
                                      now: { clock.value })
                st.attach(tracker: tracker, usage: usage)
                var resumeCount = 0
                st.onAwayBegan = { tracker.suspend() }
                st.onAwayEnded = {
                    resumeCount += 1
                    st.prepareTrackingResume(bundleID: "com.apple.dt.Xcode", name: "Xcode")
                    _ = st.confirmPresence(at: clock.value)
                }
                // Start session and begin active usage, then step away.
                eng.start(workType: .deepWork, intent: "Coding")
                tracker.appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode")
                clock.advance(120)
                st.markAway()
                clock.advance(120)
                return (clock, eng, st, tracker, dir, { resumeCount })
            }

            let routes: [(String, (SessionStore, SessionEngine, TestClock) -> Void)] = [
                ("stop()", { st, _, _ in st.stop() }),
                ("performSessionHotKeyAction()", { st, _, _ in _ = st.performSessionHotKeyAction() }),
                ("start() adopting", { st, _, _ in
                    st.workType = .deepWork; st.intent = "Coding"; st.start()
                }),
                ("start() replacing", { st, _, _ in
                    st.workType = .learning; st.intent = "Docs"; st.start()
                }),
                ("startQuick() adopting", { st, _, _ in
                    st.startQuick(QuickStart(id: "q1", name: "Coding", workType: .deepWork))
                }),
                ("startQuick() replacing", { st, _, _ in
                    st.startQuick(QuickStart(id: "q2", name: "Docs", workType: .learning))
                }),
                ("replaceSession()", { st, _, _ in
                    _ = st.replaceSession(workType: .admin, intent: "Admin")
                }),
                ("togglePause()", { st, _, _ in st.togglePause() }),
                ("continueThread()", { st, eng, clock in
                    let earlier = SessionRecord(name: "Earlier", workType: .learning,
                                                start: clock.value.addingTimeInterval(-900),
                                                end: clock.value.addingTimeInterval(-300),
                                                workSeconds: 600)
                    _ = eng.archive.append(earlier)
                    st.refresh()
                    if let summary = st.continuableThreads.first {
                        st.continueThread(summary)
                    }
                }),
                ("continueApp()", { st, _, _ in
                    st.continueApp(AppUsageSummary(bundleID: "com.apple.dt.Xcode",
                                                   appName: "Xcode", totalSeconds: 120,
                                                   longestSeconds: 120, recent: []))
                }),
            ]

            for (label, action) in routes {
                let r = makeRig()
                defer { try? FileManager.default.removeItem(at: r.dir) }
                expect(r.st.isAway && r.tracker.currentBundleID == nil,
                       "H7(\(label)) setup: Step Away must suspend tracker", &problems)
                action(r.st, r.eng, r.clock)
                expect(!r.st.isAway, "H7(\(label)): action must leave Step Away", &problems)
                expect(r.resumed() == 1,
                       "H7(\(label)): exiting Step Away must call onAwayEnded exactly once, got \(r.resumed())", &problems)
                expect(r.tracker.currentBundleID == "com.apple.dt.Xcode",
                       "H7(\(label)): AppUsageTracker must resume recording, got \(String(describing: r.tracker.currentBundleID))",
                       &problems)
            }

            // Ordinary (non-away) manual pause exits must NOT fire onAwayEnded.
            do {
                let clock = TestClock(SelfTest.base)
                let eng = SelfTest.makeEngine(clock)
                let st = SessionStore(engine: eng, schedulesTicker: false, now: { clock.value })
                var resumes = 0
                st.onAwayEnded = { resumes += 1 }
                eng.start(workType: .deepWork, intent: "Work")
                st.togglePause() // manual pause
                st.togglePause() // resume manual pause
                st.togglePause() // manual pause again
                st.stop()
                expect(resumes == 0, "H7: non-away pause exits must not invoke onAwayEnded, got \(resumes)", &problems)
            }

            // Queued work-app activation arriving while quiet during Step Away must start
            // recording when confirmPresence() delivers it (not stay stuck in waitingForPresence).
            do {
                let r = makeRig()
                defer { try? FileManager.default.removeItem(at: r.dir) }
                r.st.noteDisplayWake()
                _ = r.st.handleApplicationActivation(bundleID: "com.apple.dt.Xcode", name: "Xcode")
                expect(r.st.isAway && r.tracker.currentBundleID == nil,
                       "H7(queued): wake-suppressed activation during Step Away stays waiting", &problems)
                _ = r.st.confirmPresence(at: r.clock.value)
                expect(!r.st.isAway && r.tracker.currentBundleID == "com.apple.dt.Xcode",
                       "H7(queued): confirmPresence ending Step Away must transition waiting tracker to active, got \(String(describing: r.tracker.currentBundleID))",
                       &problems)
            }

            return problems
        }
    }

    // MARK: - H8

    private static func h8QuietSamplerExplicitAgentOverlappingFilm() -> [String] {
        var problems: [String] = []
        var sampler = QuietSampler()
        let t0 = SelfTest.base

        // T+60: both film and explicit agent hook ping active simultaneously.
        let r1 = sampler.read(now: t0.addingTimeInterval(60), quiet: 60, film: true,
                              agentSeen: t0.addingTimeInterval(60), agentIsExplicit: true,
                              idlePaused: false)
        if case .watchingObserved(_, true) = r1.event {} else {
            problems.append("H8: overlapping film + explicit agent should emit watchingObserved(byAgent: true)")
        }

        // T+120: film ends while explicit agent keeps pinging.
        let filmEnd = t0.addingTimeInterval(120)
        _ = sampler.read(now: filmEnd, quiet: 120, film: false,
                         agentSeen: filmEnd, agentIsExplicit: true, idlePaused: false)

        // T+240: explicit agent keeps running after film ended -> idleAnchoredToAgent must be true.
        let t240 = t0.addingTimeInterval(240)
        _ = sampler.read(now: t240, quiet: 240, film: false,
                         agentSeen: t240, agentIsExplicit: true, idlePaused: false)
        expect(sampler.idleAnchoredToAgent,
               "H8: idleAnchoredToAgent must be true when explicit agent continues after film ended", &problems)
        SelfTest.expectClose(sampler.backdateFloor(lastInput: t0).timeIntervalSince(filmEnd), 0,
                             "H8: backdateFloor must anchor to filmEndedAt (T+120)", &problems)

        // T+120 + 4h (14520s): longAwayCap reached after filmEndedAt -> must emit full 14400s idleObserved!
        let cap: TimeInterval = 4 * 3_600
        let atCap = filmEnd.addingTimeInterval(cap)
        let rCap = sampler.read(now: atCap, quiet: atCap.timeIntervalSince(t0), film: false,
                                agentSeen: atCap.addingTimeInterval(-100), agentIsExplicit: true,
                                idlePaused: false, pastCap: true, cap: cap)
        if case .idleObserved(let seconds) = rCap.event {
            SelfTest.expectClose(seconds, cap,
                                 "H8: at longAwayCap after filmEndedAt must return 14400s idleObserved, got \(seconds)s",
                                 &problems)
        } else {
            problems.append("H8: expected idleObserved at longAwayCap, got \(rCap.event)")
        }
        return problems
    }

    // MARK: - H17

    private static func h17UndoAwayDecisionAfterInsertedRecordRename() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // Path A: reviseAwayDecision(.mergeTime) -> rename & recategorize insertedRecord -> undoAwayDecision.
            do {
                let clock = TestClock(SelfTest.base)
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaults = MemoryDefaults.suite(named: "fc-selftest-h17a-\(UUID().uuidString)") ?? .standard
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                prefs.breakThreshold = 15 * 60
                let archive = SessionArchive(directory: dir, now: { clock.value })
                let eng = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test",
                                        schedulesDwell: false, now: { clock.value })
                let st = SessionStore(engine: eng, schedulesTicker: false, now: { clock.value })

                eng.start(workType: .deepWork, intent: "Coding")
                clock.advance(10 * 60)
                eng.transition(on: .awayBegan(trigger: .screenLock))
                clock.advance(20 * 60)
                eng.transition(on: .awayEnded)
                expect(eng.decide(.tookBreak, label: "Walk"), "H17-A: initial break decision", &problems)
                guard let firstID = eng.lastAwayDecision?.id, eng.undoAwayDecision(expectedID: firstID),
                      let undoneID = eng.lastAwayDecision?.id else {
                    return problems + ["H17-A: setup undo failed"]
                }
                expect(eng.reviseAwayDecision(.mergeTime, expectedID: undoneID),
                       "H17-A: reviseAwayDecision(.mergeTime) should create insertedRecord", &problems)
                guard let revised = eng.lastAwayDecision, let inserted = revised.insertedRecord else {
                    return problems + ["H17-A: missing insertedRecord"]
                }

                // Rename and recategorize the inserted record in History.
                let row = DaySession(id: inserted.id, threadID: inserted.threadID, name: inserted.name,
                                     workType: inserted.workType, start: inserted.start, end: inserted.end,
                                     worked: inserted.workSeconds, stretches: 1,
                                     spans: [DateInterval(start: inserted.start, end: inserted.end)],
                                     recordIDs: [inserted.id], isRunning: false)
                expect(st.renameSession(row, to: "Renamed deep dive"),
                       "H17-A: rename insertedRecord should succeed", &problems)
                let renamedRec = archive.records.first { $0.id == inserted.id }!
                let row2 = DaySession(id: renamedRec.id, threadID: renamedRec.threadID, name: renamedRec.name,
                                      workType: renamedRec.workType, start: renamedRec.start, end: renamedRec.end,
                                      worked: renamedRec.workSeconds, stretches: 1,
                                      spans: [DateInterval(start: renamedRec.start, end: renamedRec.end)],
                                      recordIDs: [renamedRec.id], isRunning: false)
                expect(st.setWorkType(.learning, for: row2),
                       "H17-A: recategorize insertedRecord should succeed", &problems)

                // Now Undo the away decision — must succeed and remove the edited record.
                expect(eng.undoAwayDecision(expectedID: revised.id),
                       "H17-A: undoAwayDecision must succeed after renaming/recategorizing insertedRecord, err=\(eng.awayDecisionError ?? "nil")",
                       &problems)
                expect(!archive.records.contains { $0.id == inserted.id },
                       "H17-A: edited insertedRecord must be removed by Undo", &problems)
            }

            // Path B: reclassifyLegacyBreak(.mergeTime) -> rename insertedRecord -> undoAwayDecision restores break.
            do {
                let clock = TestClock(SelfTest.base)
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaults = MemoryDefaults.suite(named: "fc-selftest-h17b-\(UUID().uuidString)") ?? .standard
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                let archive = SessionArchive(directory: dir, now: { clock.value })
                let eng = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test",
                                        schedulesDwell: false, now: { clock.value })
                let st = SessionStore(engine: eng, schedulesTicker: false, now: { clock.value })

                let focus = SessionRecord(name: "Spec", workType: .deepWork,
                                          start: clock.value.addingTimeInterval(-3_600),
                                          end: clock.value.addingTimeInterval(-2_400), workSeconds: 1_200)
                let legacyBreak = SessionRecord(name: "Break", workType: .breakTime,
                                                start: clock.value.addingTimeInterval(-2_400),
                                                end: clock.value.addingTimeInterval(-1_200), workSeconds: 1_200)
                _ = archive.append(focus)
                _ = archive.append(legacyBreak)
                expect(eng.reclassifyLegacyBreak(recordID: legacyBreak.id, decision: .mergeTime, focusTargetID: focus.id),
                       "H17-B: reclassifyLegacyBreak(.mergeTime) should succeed", &problems)
                guard let receipt = eng.lastAwayDecision, let inserted = receipt.insertedRecord else {
                    return problems + ["H17-B: missing legacy insertedRecord"]
                }
                let row = DaySession(id: inserted.id, threadID: inserted.threadID, name: inserted.name,
                                     workType: inserted.workType, start: inserted.start, end: inserted.end,
                                     worked: inserted.workSeconds, stretches: 1,
                                     spans: [DateInterval(start: inserted.start, end: inserted.end)],
                                     recordIDs: [inserted.id], isRunning: false)
                expect(st.renameSession(row, to: "Edited legacy focus"), "H17-B: rename should succeed", &problems)
                expect(eng.undoAwayDecision(expectedID: receipt.id),
                       "H17-B: undoAwayDecision after renaming legacy insertedRecord must succeed, err=\(eng.awayDecisionError ?? "nil")",
                       &problems)
                expect(archive.records.contains { $0.id == legacyBreak.id }
                       && !archive.records.contains { $0.id == inserted.id },
                       "H17-B: Undo must remove edited insertedRecord and restore original legacy break", &problems)
            }

            return problems
        }
    }

    // MARK: - M5

    private static func m5AgentEventTimestampBoundsAndSafeFingerprint() -> [String] {
        var problems: [String] = []

        // Validator must reject wildly out-of-range finite numeric timestamps non-fatally.
        for badTS in ["1e20", "1e16", "99999999999999999999"] {
            let json = #"{"schemaVersion":1,"provider":"codex","mode":"cli_interactive","sourceInstance":"s","sessionID":"1","eventType":"working","timestamp":"# + badTS + #"}"#
            let result = AgentEventValidator.decodeAndValidate(Data(json.utf8))
            if case .failure = result {} else {
                problems.append("M5: AgentEventValidator must reject out-of-range timestamp \(badTS)")
            }
        }

        // Valid Unix seconds and Unix milliseconds must still decode cleanly.
        let validSec = Data(#"{"schemaVersion":1,"provider":"codex","mode":"cli_interactive","sourceInstance":"s","sessionID":"1","eventType":"working","timestamp":1797300000}"#.utf8)
        let validMs = Data(#"{"schemaVersion":1,"provider":"codex","mode":"cli_interactive","sourceInstance":"s","sessionID":"1","eventType":"working","timestamp":1797300000500}"#.utf8)
        if case .success(let ev) = AgentEventValidator.decodeAndValidate(validSec) {
            expect(ev.deduplicationFingerprint.hasSuffix("|1797300000000"),
                   "M5: valid seconds fingerprint mismatch: \(ev.deduplicationFingerprint)", &problems)
        } else {
            problems.append("M5: valid Unix seconds timestamp should pass validation")
        }
        if case .success(let ev) = AgentEventValidator.decodeAndValidate(validMs) {
            expect(ev.deduplicationFingerprint.hasSuffix("|1797300000500"),
                   "M5: valid milliseconds fingerprint mismatch: \(ev.deduplicationFingerprint)", &problems)
        } else {
            problems.append("M5: valid Unix ms timestamp should pass validation")
        }

        // Directly constructed events with extreme timestamps must never trap in deduplicationFingerprint.
        let extremeDates: [Date] = [
            Date(timeIntervalSince1970: 1e20),
            Date(timeIntervalSince1970: -1e20),
            Date(timeIntervalSince1970: Double(Int64.max) / 1000.0),
            Date(timeIntervalSince1970: .nan),
            Date.distantFuture,
            Date.distantPast,
        ]
        for date in extremeDates {
            let ev = AgentActivityEvent(
                schemaVersion: 1, provider: "codex", providerDisplayName: nil, adapterID: nil,
                mode: .cliInteractive, sourceInstance: "s", sessionID: "1",
                turnID: nil, requestID: nil, eventType: .working,
                waitKind: nil, resolution: nil, endReason: nil,
                timestamp: date, eventID: nil, workspace: nil, sessionLink: nil, capabilities: nil)
            expect(ev.deduplicationFingerprint.hasPrefix("fp|"),
                   "M5: deduplicationFingerprint must return safe string for extreme timestamp", &problems)
        }

        // Raw adapter ingress with 1e20 numeric timestamp falls back safely without trapping.
        let fallback = SelfTest.base
        let rawEnvelope = Data(#"{"adapter":"claude-code","timestamp":1e20,"payload":{"hook_event_name":"PreToolUse","session_id":"s1"}}"#.utf8)
        if case .success(let events) = AgentAdapterRawEnvelope.normalizeIncoming(rawEnvelope, fallbackTimestamp: fallback),
           let first = events.first {
            SelfTest.expectClose(first.timestamp.timeIntervalSince(fallback), 0,
                                 "M5: raw adapter ingress should reject 1e20 timestamp and use fallback", &problems)
            expect(first.deduplicationFingerprint.hasPrefix("fp|"),
                   "M5: normalized event fingerprint must be safe", &problems)
        }
        return problems
    }

    // MARK: - M6

    private static func m6WatchDetectorCaseInsensitiveOverrides() -> [String] {
        var problems: [String] = []
        let discordOverrides = PurposeMap.settingOverride(.media, for: "com.hnc.Discord", in: [:])
        expect(WatchDetector.classifiesAsWatching(bundleID: "com.hnc.Discord",
                                                  assertNames: ["Electron"],
                                                  overrides: discordOverrides),
               "M6: mixed-case com.hnc.Discord with lowercased Media override must classify as watching",
               &problems)

        let chromeOverrides = PurposeMap.settingOverride(.communication, for: "com.google.Chrome", in: [:])
        expect(WatchDetector.classifiesAsWatching(bundleID: "com.google.Chrome",
                                                  assertNames: ["powerSaveBlocker"],
                                                  overrides: chromeOverrides),
               "M6: mixed-case com.google.Chrome with lowercased Communication override must classify as watching",
               &problems)

        let codingOverrides = PurposeMap.settingOverride(.coding, for: "com.hnc.Discord", in: [:])
        expect(!WatchDetector.classifiesAsWatching(bundleID: "com.hnc.Discord",
                                                   assertNames: ["Electron"],
                                                   overrides: codingOverrides),
               "M6: mixed-case com.hnc.Discord overridden to Coding must NOT classify as watching",
               &problems)
        expect(!WatchDetector.classifiesAsWatching(bundleID: "com.hnc.Discord",
                                                   assertNames: ["Electron"],
                                                   overrides: [:]),
               "M6: mixed-case com.hnc.Discord with no override must NOT classify as watching",
               &problems)
        return problems
    }

    // MARK: - M7

    private final class StubPowerMonitor: PowerSourceMonitoring {
        let now: () -> Date
        init(now: @escaping () -> Date) { self.now = now }
        func observation(at timestamp: Date, boundary: PowerCoverageBoundary?) -> PowerObservation {
            PowerObservation(timestamp: timestamp, source: .battery, percentage: 75,
                             charging: .notCharging, boundary: boundary)
        }
        func start(_ handler: @escaping (PowerObservation) -> Void) {}
        func stop() {}
    }

    private static func m7DisplayWakePreservesAgentsAndPowerCoverage() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-m7-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            let defaults = MemoryDefaults.suite(named: suite) ?? .standard
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            let archive = SessionArchive(directory: dir, now: { clock.value })
            let metadata = SessionMetadataArchive(directory: dir)
            let eng = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test",
                                    schedulesDwell: false, now: { clock.value })
            let powerMonitor = StubPowerMonitor(now: { clock.value })
            let st = SessionStore(engine: eng, schedulesTicker: false,
                                  metadataArchive: metadata,
                                  powerMonitor: powerMonitor,
                                  now: { clock.value })

            // Attach an AgentActivityModel with one waiting approval and one active worker.
            let agentDir = dir.appendingPathComponent("agents", isDirectory: true)
            let agentPrefs = AgentActivityPreferences(defaults: defaults)
            let agentArchive = AgentActivityArchive(directory: agentDir)
            let agentModel = AgentActivityModel(preferences: agentPrefs, archive: agentArchive,
                                                socketURL: agentDir.appendingPathComponent("a.sock"),
                                                startsReceiver: false, now: { clock.value })
            agentModel.setAdapterEnabled(true, id: "codex-app-server")
            let caps = AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: true)
            _ = agentModel.ingest(AgentActivityEvent(
                schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
                adapterID: "codex-app-server", mode: .appServer, sourceInstance: "s1",
                sessionID: "wait-1", turnID: "t1", requestID: "r1", eventType: .waitOpened,
                waitKind: .approval, resolution: nil, endReason: nil,
                timestamp: clock.value, eventID: "e1", workspace: nil, sessionLink: nil, capabilities: caps))
            _ = agentModel.ingest(AgentActivityEvent(
                schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
                adapterID: "codex-app-server", mode: .appServer, sourceInstance: "s1",
                sessionID: "work-1", turnID: "t1", requestID: nil, eventType: .working,
                waitKind: nil, resolution: nil, endReason: nil,
                timestamp: clock.value, eventID: "e2", workspace: nil, sessionLink: nil, capabilities: caps))
            st.attach(agentActivity: agentModel)

            eng.start(workType: .deepWork, intent: "Coding")
            st.refresh()
            let recID = eng.activeRecordID
            expect(st.agentAttentionItems.count == 1 && st.agentWorkingItems.count == 1,
                   "M7 setup: expected 1 waiting + 1 working agent", &problems)

            // Display-only sleep & wake must arm presence suppression WITHOUT wiping agents or lapsing power.
            clock.advance(5 * 60)
            st.togglePause()
            st.refresh()
            clock.advance(5 * 60)
            st.noteDisplayWake()
            expect(st.isAwaitingPresence, "M7: noteDisplayWake must arm wake presence suppression", &problems)
            expect(st.agentAttentionItems.count == 1 && st.agentWorkingItems.count == 1,
                   "M7: display wake must preserve live AI Agent Activity items, got wait=\(st.agentAttentionItems.count) work=\(st.agentWorkingItems.count)",
                   &problems)
            st.togglePause()
            st.refresh()
            let powerAfterDisplayWake = metadata.metadata(for: recID)?.power ?? []
            expect(!powerAfterDisplayWake.contains { $0.boundary == .coverageResumed },
                   "M7: display wake must not write a false .coverageResumed power gap", &problems)

            // True machine wake MUST still clear live agents to unknown(.sleepWake) and mark power coverage resumed.
            clock.advance(5 * 60)
            st.togglePause()
            st.refresh()
            clock.advance(30 * 60)
            st.noteMachineWake()
            expect(st.agentAttentionItems.isEmpty && st.agentWorkingItems.isEmpty,
                   "M7: true machine wake must still transition live agents to unknown(.sleepWake)", &problems)
            st.togglePause()
            st.refresh()
            let powerAfterMachineWake = metadata.metadata(for: recID)?.power ?? []
            expect(powerAfterMachineWake.last?.boundary == .coverageResumed,
                   "M7: true machine wake must mark .coverageResumed on power resume", &problems)
            return problems
        }
    }

    // MARK: - M8

    private static func m8StopPastLongAwayCapPinsRecordEnd() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let eveningStart = calendar.startOfDay(for: SelfTest.base).addingTimeInterval(22 * 3_600)

        for mode in ["Step Away + stop()", "Manual Pause + stop()", "Step Away + start()"] {
            let clock = TestClock(eveningStart)
            let eng = SelfTest.makeEngine(clock)
            eng.store.longAwayCap = 4 * 3_600
            eng.start(workType: .deepWork, intent: "Night work")
            clock.advance(30 * 60) // 22:30
            let leftAt = clock.value
            if mode.hasPrefix("Step Away") {
                eng.transition(on: .markedAway)
            } else {
                eng.transition(on: .manualPause)
            }
            clock.advance(10 * 3_600) // 08:30 next morning (> 4h longAwayCap)
            if mode.hasSuffix("start()") {
                expect(eng.start(workType: .learning, intent: "Morning"),
                       "M8(\(mode)): start() should succeed", &problems)
            } else {
                expect(eng.stop(), "M8(\(mode)): stop() should succeed", &problems)
            }
            guard let record = eng.archive.records.first(where: { $0.name == "Night work" }) else {
                problems.append("M8(\(mode)): archived record missing")
                continue
            }
            SelfTest.expectClose(record.end.timeIntervalSince(leftAt), 0,
                                 "M8(\(mode)): record.end must be pinned to pauseStartDate (22:30), got offset \(record.end.timeIntervalSince(leftAt))s",
                                 &problems)
            SelfTest.expectClose(record.workSeconds, 1_800,
                                 "M8(\(mode)): workSeconds must be 1800s, got \(record.workSeconds)", &problems)
            expect(record.pausedSpans == [],
                   "M8(\(mode)): pausedSpans before 22:30 should be empty trusted array, got \(String(describing: record.pausedSpans))",
                   &problems)
            let policy = ContinuationPolicy.Index(records: eng.archive.records)
            expect(!policy.isEligible(record, active: nil, now: clock.value),
                   "M8(\(mode)): yesterday 22:30 session must not be falsely eligible for continuation at 08:30",
                   &problems)
        }
        return problems
    }

    // MARK: - L3

    private static func l3ReconcileAwayReceiptMatchesUpdatedPausedSpans() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let dir = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = MemoryDefaults.suite(named: "fc-selftest-l3-\(UUID().uuidString)") ?? .standard
        let prefs = PersistenceStore(defaults: defaults)
        prefs.removeAll()
        prefs.breakThreshold = 15 * 60
        let archive = SessionArchive(directory: dir, now: { clock.value })
        let eng = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test",
                                schedulesDwell: false, now: { clock.value })

        // Work 10m, lock 20m, unlock, answer "I was working" (credits 20m -> 30m work, pausedSpans == []).
        eng.start(workType: .deepWork, intent: "Refactor")
        clock.advance(10 * 60)
        eng.transition(on: .awayBegan(trigger: .screenLock))
        clock.advance(20 * 60)
        eng.transition(on: .awayEnded)
        expect(eng.decide(.mergeTime), "L3 setup: mergeTime should succeed", &problems)
        expect(eng.stop(), "L3 setup: stop should archive credited record", &problems)
        guard let receiptBeforeUndo = eng.lastAwayDecision,
              receiptBeforeUndo.creditedSeconds > 0,
              receiptBeforeUndo.expectedCreditRecord?.pausedSpans != nil else {
            return problems + ["L3 setup: expected modern credited receipt with non-nil pausedSpans"]
        }

        // Capture snapshot BEFORE Undo (simulating fc.state not saved after Undo landed in sessions.json).
        let staleSnapshot = eng.snapshot()

        // Perform credit Undo (updates sessions.json with workSeconds=600 AND pausedSpans=[awayRange]).
        expect(eng.undoAwayDecision(expectedID: receiptBeforeUndo.id),
               "L3 setup: undoAwayDecision should commit to sessions.json", &problems)

        // Remove correction-history.json so restore takes the legacy reconcileAwayReceipt() path.
        let journalURL = dir.appendingPathComponent("correction-history.json")
        try? FileManager.default.removeItem(at: journalURL)

        let restoredArchive = SessionArchive(directory: dir, now: { clock.value })
        let restored = SessionEngine(store: prefs, archive: restoredArchive, ownBundleID: "com.test",
                                     schedulesDwell: false, now: { clock.value })
        restored.restore(from: staleSnapshot)

        expect(restored.lastAwayDecision?.isResolved == false,
               "L3: legacy reconcileAwayReceipt must recognise committed credit Undo with updated pausedSpans",
               &problems)
        expect(restored.lastAwayDecision?.creditedSeconds == 0,
               "L3: reconciled credit receipt must clear creditedSeconds to 0", &problems)
        return problems
    }
}
