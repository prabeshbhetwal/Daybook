import Foundation

/// A return after idle, lock, a timed break or a relaunch must preserve
/// the same work, activity and absence boundaries as an uninterrupted run.
enum SessionReturnChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A break app on return arms one real dwell, including a deferred activation", returnDwell),
        ("A second lock keeps its original cap and work across repeated locked launches", secondLock),
        ("A fractional break end preserves its recording and reminder credit through retry", preciseBreakEnd),
        ("Away answers follow the same app context before and after relaunch", returnContext),
        ("Turning off recording forgets the pending absence's app", privateReturn),
        ("An interrupted work credit preserves exact days through a clock change and Stop", interruptedCredit),
    ]

    private final class Fixture {
        let clock = TestClock(SelfTest.base)
        let directory = SelfTest.scratchDirectory()
        let suite = "fc-selftest-return-\(UUID().uuidString)"
        let persistence: PersistenceStore
        var scheduled: [(deadline: Date, item: DispatchWorkItem)] = []

        init?() {
            guard let defaults = MemoryDefaults.suite(named: suite) else { return nil }
            persistence = PersistenceStore(defaults: defaults)
            persistence.isUsageTrackingEnabled = true
            persistence.idlePauseThreshold = 600
            persistence.breakThreshold = 900
            persistence.longAwayCap = 3_600
        }

        func close() { MemoryDefaults.remove(named: suite) }

        func launch(journal: (() -> String?)? = nil) -> SessionEngine {
            let time = clock
            let archive = SessionArchive(directory: directory, now: { time.value })
            return SessionEngine(store: persistence, archive: archive, ownBundleID: "test.daybook",
                enqueueDwell: { [weak self] delay, item in
                    self?.scheduled.append((time.value.addingTimeInterval(delay), item))
                }, correctionWriteOverride: journal, now: { time.value })
        }

        func advance(_ seconds: TimeInterval) {
            clock.advance(seconds)
            while let next = scheduled.first, next.deadline <= clock.value {
                scheduled.removeFirst()
                if !next.item.isCancelled { next.item.perform() }
            }
        }

        func leave(_ engine: SessionEngine, for duration: TimeInterval) {
            engine.transition(on: .awayBegan(trigger: .screenLock))
            advance(duration)
            engine.transition(on: .awayEnded)
        }

        func pendingAnswer(returningTo app: String) -> SessionEngine {
            let engine = launch()
            engine.transition(on: .appActivated(bundleID: "com.ide", name: "IDE"))
            engine.start(workType: .deepWork, intent: "Refactor")
            advance(600)
            leave(engine, for: 1_200)
            engine.transition(on: .appActivated(bundleID: app, name: app))
            return engine
        }
    }

    private static func returnDwell() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let app = "com.netflix.Netflix"
            for path in ["active", "direct", "deferred", "watching", "lock"] {
                guard let f = Fixture() else { return ["Could not create isolated preferences"] }
                defer { f.close() }
                let engine = f.launch()
                engine.start(workType: .deepWork, intent: "Coding")
                engine.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                f.advance(1_200)
                if path == "active" {
                    engine.transition(on: .appActivated(bundleID: app, name: "Netflix"))
                } else if path == "lock" {
                    engine.transition(on: .awayBegan(trigger: .screenLock))
                    f.advance(660)
                    engine.transition(on: .appActivated(bundleID: app, name: "Netflix"))
                    engine.transition(on: .awayEnded)
                } else {
                    f.advance(660)
                    engine.transition(on: path == "watching"
                        ? .watchingObserved(seconds: 660) : .idleObserved(seconds: 660))
                    expect(engine.state.isPaused, "\(path) expected an observed pause, got \(engine.state)", &problems)
                    if path == "deferred" {
                        var keys: UInt64 = 1
                        let store = SessionStore(engine: engine, schedulesTicker: false, now: { f.clock.value },
                            idle: IdleMonitor(idleSeconds: { 0 }, inputCount: { keys }),
                            readDisplayAwake: { true }, frontmostApplication: { nil })
                        store.prepareRestoredUnattendedPause()
                        let delivered = store.handleApplicationActivation(bundleID: app, name: "Netflix")
                        expect(!delivered && f.scheduled.isEmpty && engine.state.isPaused,
                               "An unconfirmed activation advanced \(engine.state), queued \(f.scheduled.count)", &problems)
                        keys += 1
                        store.runTick()
                    } else {
                        engine.transition(on: .appActivated(bundleID: app, name: "Netflix"))
                    }
                }
                engine.transition(on: .idleObserved(seconds: 0))
                expect(f.scheduled.count == 1 && f.scheduled.first?.deadline == f.clock.value.addingTimeInterval(20),
                       "\(path) expected one 20-second dwell, got \(f.scheduled.map { $0.deadline })", &problems)
                f.advance(19)
                expect(engine.state == .running, "\(path) stopped early at \(engine.state)", &problems)
                f.advance(1)
                f.advance(120)
                expect(engine.state == .paused(reason: .distractionApp(bundleID: app)) && f.scheduled.isEmpty,
                       "\(path) expected one expiry, got \(engine.state), queued \(f.scheduled.count)", &problems)
                SelfTest.expectClose(engine.elapsed, 1_220, "\(path) only the dwell counts on return", &problems)
            }
            return problems
        }
    }

    private static func secondLock() -> [String] {
        var problems: [String] = []
        for duration: TimeInterval in [3_599, 3_600, 3_601, 4_800] {
            for restarts in [0, 2] {
                guard let f = Fixture() else { return ["Could not create isolated preferences"] }
                defer { f.close() }
                let label = "\(duration)s with \(restarts) restarts"
                var engine = f.launch()
                engine.start(workType: .deepWork, intent: "Coding")
                f.advance(3_600)
                f.leave(engine, for: 1_500)
                guard let first = engine.pendingDecisionID else { return problems + ["\(label) missing first question"] }
                f.advance(1_800)
                let left = f.clock.value
                engine.transition(on: .awayBegan(trigger: .screenLock))
                for _ in 0..<restarts {
                    f.advance(1_200)
                    guard let saved = f.persistence.loadState() else { return problems + ["\(label) no snapshot"] }
                    engine = f.launch()
                    engine.restore(from: saved, awayAtLaunch: true)
                    let restored = engine.snapshot()
                    expect(restored.awayStart == left && restored.shadowAway == 0,
                           "\(label) split the open lock at \(String(describing: restored.awayStart))", &problems)
                    SelfTest.expectClose(engine.elapsed, 5_400, "\(label) while locked", &problems)
                }
                f.advance(duration - f.clock.value.timeIntervalSince(left))
                engine.transition(on: .awayEnded)
                if duration < f.persistence.longAwayCap {
                    expect(engine.pendingDecisionID == first && engine.decide(.continueSession),
                           "\(label) lost the first question in \(engine.state)", &problems)
                    let range = engine.pendingAwayRange
                    expect(range?.start == left && range?.end == f.clock.value,
                           "\(label) expected a single follow-up, got \(String(describing: range))", &problems)
                    expect(engine.decide(.continueSession) && engine.pendingAwayRange == nil,
                           "\(label) duplicate or refused follow-up in \(engine.state)", &problems)
                } else {
                    expect(engine.state == .idle && engine.archive.records.first?.end == left,
                           "\(label) should end at departure, got \(engine.state)", &problems)
                    expect(engine.awayDecisions.map(\.id) == [first]
                           && engine.awayDecisions.first?.isResolved == false,
                           "\(label) expected just the unanswered first gap, got \(engine.awayDecisions.map(\.range))",
                           &problems)
                }
                let work = engine.archive.records.reduce(0.0) { $0 + $1.workSeconds }
                SelfTest.expectClose(work, 5_400, "\(label) archived work", &problems)
            }
        }
        return problems
    }

    private static func preciseBreakEnd() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for offset in [0.0, 0.2, 0.8] {
                guard let f = BreakStoreChecks.make(prepare: BreakStoreChecks.running) else {
                    return ["Could not create isolated preferences"]
                }
                defer { f.close() }
                f.persistence.minimumRecordedSession = 300
                f.clock.advance(offset)
                f.store.startBreak(length: 300)
                f.clock.advance(300.1)
                let first = f.clock.value
                f.idle.value = 0
                if offset == 0.8 {
                    f.gate.refuses = true
                    for _ in 0..<100 { f.store.runTick(); f.clock.advance(1) }
                    expect(f.gate.attempts > 0 && f.store.isOnBreak && f.breaks.isEmpty
                           && f.persistence.breakClock.credits.isEmpty,
                           "A refused end should stay live and uncredited, got \(f.breaks.count) breaks", &problems)
                    f.gate.refuses = false
                }
                for _ in 0..<62 { f.store.runTick(); f.clock.advance(1) }
                expect(f.breaks.count == 1 && f.breaks.first?.end == first && f.engine.sessionStartDate == first,
                       "Offset \(offset) expected a single break ending at input, got \(f.breaks.map(\.end))", &problems)
                SelfTest.expectClose(f.breaks.first?.workSeconds ?? -1, 300.1, "Offset \(offset) duration", &problems)
                let reminders = f.persistence.breakClock
                expect(reminders.credits == [first] && reminders.floors.count == BreakTier.allCases.count
                       && reminders.floors.values.allSatisfy { $0 == first },
                       "Offset \(offset) should restart every reminder once, got \(reminders)", &problems)
                f.store.startBreak(length: 300)
                expect(f.store.isOnBreak, "Offset \(offset) could not begin the early-end check", &problems)
                f.clock.advance(299.9)
                f.store.endBreak()
                expect(!f.store.isOnBreak && f.breaks.count == 1 && f.persistence.breakClock == reminders,
                       "An explicit early end earned an extra break or credit at offset \(offset)", &problems)
            }
            return problems
        }
    }

    private static func returnContext() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for app in ["com.ide", "com.tools", "com.browser"] {
                for decision in [UserDecision.continueSession, .tookBreak, .mergeTime] {
                    for relaunch in [false, true] {
                        guard let f = Fixture() else { return ["Could not create isolated preferences"] }
                        defer { f.close() }
                        let label = "\(app) \(decision), relaunch \(relaunch)"
                        var engine = f.pendingAnswer(returningTo: app)
                        let thread = engine.activeThreadID
                        if relaunch {
                            guard let saved = f.persistence.loadState() else { return problems + ["\(label) no snapshot"] }
                            engine = f.launch()
                            engine.restore(from: saved)
                        }
                        let store = SessionStore(engine: engine, schedulesTicker: false, now: { f.clock.value },
                                                 frontmostApplication: { nil })
                        // Only the side app needs a match. The original app
                        // must be recognised even with no usage evidence yet.
                        engine.threadContextMatcher = { $0 == "com.tools" }
                        let related = app != "com.browser"
                        let note = store.continuationNote ?? ""
                        expect(engine.returnKeepsThread == related && note.contains(related ? "continues" : app),
                               "\(label) wrong predicted action in \(note)", &problems)
                        expect(store.resolve(decision), "\(label) refused in \(engine.state)", &problems)
                        let continues = related || decision == .mergeTime
                        expect((engine.activeThreadID == thread) == continues
                               && engine.sessionName == (continues ? "Refactor" : ""),
                               "\(label) saved thread \(engine.activeThreadID), name \(engine.sessionName)", &problems)
                        let successor = f.persistence.loadState()
                        expect(successor?.threadID == engine.activeThreadID && successor?.departureAppBundleID == nil
                               && successor?.activeDetectedApp == (continues ? "com.ide" : app),
                               "\(label) did not persist the successor cleanly", &problems)
                    }
                }
            }
            // The foreground notification can itself be the first input
            // after an idle pause. A refused answer must keep this context.
            guard let f = Fixture() else { return ["Could not create isolated preferences"] }
            defer { f.close() }
            let original = f.launch()
            original.transition(on: .appActivated(bundleID: "com.ide", name: "IDE"))
            original.start(workType: .deepWork, intent: "Refactor")
            f.advance(1_800)
            original.transition(on: .idleObserved(seconds: 1_200))
            var attempts = 0
            let restored = f.launch {
                attempts += 1
                return attempts == 1 ? "Simulated journal refusal" : nil
            }
            restored.restore(from: original.snapshot())
            restored.threadContextMatcher = { $0 == "com.ide" }
            restored.transition(on: .appActivated(bundleID: "com.browser", name: "Browser"))
            expect(!restored.returnKeepsThread && !restored.decide(.tookBreak) && !restored.returnKeepsThread,
                   "An idle return or refused answer lost its departure in \(restored.state)", &problems)
            expect(restored.decide(.tookBreak) && restored.activeThreadID != original.activeThreadID,
                   "The retried answer continued the wrong task in \(restored.state)", &problems)
            return problems
        }
    }

    private static func privateReturn() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for path in ["off", "disabled while pending", "disabled before restore"] {
                guard let f = Fixture() else { return ["Could not create isolated preferences"] }
                defer { f.close() }
                f.persistence.isUsageTrackingEnabled = path != "off"
                var engine = f.pendingAnswer(returningTo: "com.browser")
                if path == "disabled while pending" {
                    let store = SessionStore(engine: engine, schedulesTicker: false, now: { f.clock.value },
                                             frontmostApplication: { nil })
                    store.setTrackingEnabled(false)
                } else if path == "disabled before restore" {
                    guard let saved = f.persistence.loadState(), saved.departureAppBundleID == "com.ide" else {
                        return problems + ["Expected the recorded departure before disabling app use"]
                    }
                    f.persistence.isUsageTrackingEnabled = false
                    engine = f.launch()
                    engine.restore(from: saved)
                }
                guard let saved = f.persistence.loadState() else { return problems + ["\(path) no private snapshot"] }
                expect(saved.kind == .awaiting && saved.departureAppBundleID == nil && saved.lastAppBundleID == nil
                       && saved.activeDetectedApp == nil && saved.lastApp == "—",
                       "\(path) the saved question retained app information", &problems)
                f.persistence.isUsageTrackingEnabled = true
                engine.transition(on: .appActivated(bundleID: "com.browser", name: "Browser"))
                engine.threadContextMatcher = { _ in false }
                expect(engine.returnKeepsThread && engine.snapshot().departureAppBundleID == nil,
                       "\(path) enabling app use revived forgotten context", &problems)
            }
            return problems
        }
    }

    private static func interruptedCredit() -> [String] {
        var problems: [String] = []
        let midnight = Calendar.current.startOfDay(for: SelfTest.base)
        for failWrite in [1, 2, 0] {
            for shift: TimeInterval in [0, -300, 1_200] {
                guard let f = Fixture() else { return ["Could not create isolated preferences"] }
                defer { f.close() }
                let label = "Write \(failWrite), clock shift \(shift)"
                var calls = 0
                let original = f.launch {
                    calls += 1
                    return calls == failWrite ? "Simulated journal interruption" : nil
                }
                f.clock.value = midnight.addingTimeInterval(-3_600)
                original.start(workType: .deepWork, intent: "Parser")
                // The clock-change cases also keep an earlier exact pause.
                f.advance(300)
                if shift != 0 { original.transition(on: .manualPause) }
                f.advance(300)
                if shift != 0 { original.transition(on: .manualResume) }
                f.advance(1_200)
                f.leave(original, for: 1_200)
                let stale = original.snapshot()
                let applied = original.decide(.mergeTime)
                expect(applied == (failWrite == 0) && calls == (failWrite == 1 ? 1 : 2),
                       "\(label) unexpected result \(applied) after \(calls) writes", &problems)
                f.advance(1_200)
                let recovered = f.launch()
                recovered.restore(from: stale)
                if failWrite == 1 {
                    SelfTest.expectClose(recovered.elapsedToday(), 0, "\(label) before retry", &problems)
                    expect(recovered.decide(.mergeTime), "\(label) could not retry the uncommitted answer", &problems)
                }
                expect(recovered.state == .running && recovered.awayDecisions.count == 1,
                       "\(label) expected one committed answer, got \(recovered.state)", &problems)
                f.clock.advance(shift)
                recovered.clockMoved(by: shift)
                let total: TimeInterval = shift == 0 ? 3_000 : 2_700
                let today = max(0, shift - 600)
                let before = (start: recovered.sessionStartDate, end: midnight)
                let after = (start: midnight, end: f.clock.value)
                let gap = DateInterval(start: stale.savedAt.addingTimeInterval(shift), duration: 1_200)
                expect(recovered.runningPausedSpans?.last == gap,
                       "\(label) lost the closed gap in \(String(describing: recovered.runningPausedSpans))", &problems)
                SelfTest.expectClose(recovered.elapsed, total, "\(label) live total", &problems)
                SelfTest.expectClose(recovered.elapsed(in: before), total - today, "\(label) live yesterday", &problems)
                SelfTest.expectClose(recovered.elapsedToday(), today, "\(label) live today", &problems)
                guard recovered.stop(), let saved = recovered.archive.records.first else {
                    return problems + ["\(label) could not stop the recovered session"]
                }
                expect(recovered.archive.records.count == 1 && saved.exactPausedSpans?.last == gap,
                       "\(label) expected one record with the closed gap, got \(recovered.archive.records.count)",
                       &problems)
                SelfTest.expectClose(saved.workSeconds, total, "\(label) archived total", &problems)
                SelfTest.expectClose(saved.workSeconds(in: before), total - today, "\(label) archived yesterday", &problems)
                SelfTest.expectClose(saved.workSeconds(in: after), today, "\(label) archived today", &problems)
            }
        }
        return problems
    }
}
