import AppKit
import Foundation

/// An accepted automatic pause belongs to the live stretch across fresh
/// observations, a quit, and a refused archive write.
enum AutomaticPauseChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Replacing the detector leaves the original automatic cutoff and timeout intact", replacingDetector),
        ("A quit and relaunch retry an expired automatic pause until its work is saved once", relaunchAndRetry),
        ("Manual and legacy pauses never inherit an automatic timeout", manualAndLegacy),
    ]

    private static let xcode = "com.apple.dt.Xcode"
    private static let mail = "com.apple.mail"

    @MainActor private static func pausedDesk() -> Pro147AutomaticChecks.Desk? {
        guard let desk = Pro147AutomaticChecks.Desk() else { return nil }
        desk.use(xcode, minutes: 20)
        desk.use(mail, minutes: 12)
        return desk
    }

    private static func replacingDetector() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = pausedDesk() else { return ["could not create the automatic desk"] }
            defer { desk.f.close() }
            guard let pause = desk.f.engine.automaticPause else {
                return ["expected an automatic pause in Mail, got \(desk.f.engine.state)"]
            }
            let cutoff = SelfTest.base.addingTimeInterval(1_200)
            expect(pause.cutoff == cutoff && pause.deadline > desk.f.clock.value,
                   "the work ended at \(cutoff) and the allowance is still open, got \(pause)", &problems)
            desk.replaceDetector()
            desk.use(mail, minutes: 28)
            expect(desk.f.engine.state == .idle && desk.work.count == 1 && desk.work.first?.end == cutoff,
                   "expected one session ending at \(cutoff), got \(desk.f.engine.state), \(desk.work.map(\.end))", &problems)
            SelfTest.expectClose(desk.work.first?.workSeconds ?? -1, 1_200, "work before Mail", &problems)
            return problems
        }
    }

    private static func relaunchAndRetry() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = pausedDesk() else { return ["could not create the automatic desk"] }
            let f = desk.f, clock = f.clock
            defer { f.close() }
            guard let pause = f.engine.automaticPause, let defaults = MemoryDefaults.suite(named: f.suite) else {
                return ["expected a live automatic pause before quitting, got \(f.engine.state)"]
            }
            let id = f.engine.activeRecordID
            guard f.store.catchUpWithEngine(),
                  f.store.prepareForTermination(quit: nil, isInteractive: false) == .terminateNow else {
                return ["could not complete the quit preflight"]
            }
            AppCoordinator.checkpointBeforeQuit(f.engine)
            clock.value = pause.deadline.addingTimeInterval(1)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.autoSessionPauseLimit = FocusConstants.never
            let directory = f.engine.archive.dataDirectoryURL
            let gate = BreakStoreChecks.Gate()
            let archive = SessionArchive(directory: directory, now: { clock.value }, writeOverride: { _ in gate.answer() })
            let engine = SessionEngine(store: prefs, archive: archive, schedulesDwell: false, now: { clock.value })
            guard AppCoordinator.restorePersistedEngine(engine, awayAtLaunch: false) else {
                return ["a fresh engine found no saved session"]
            }
            let store = SessionStore(engine: engine, schedulesTicker: true, now: { clock.value },
                                     idle: .disabled, readDisplayAwake: { true }, frontmostApplication: { nil })
            expect(store.hasScheduledTicker, "a restored pause with no tracker must keep its heartbeat", &problems)
            let tracker = AppUsageTracker(archive: f.usage, ownBundleID: "com.test", idle: .disabled, now: { clock.value })
            AppCoordinator.seedInitialLaunchState(store: store, engine: engine, tracker: tracker,
                screenLocked: false, displayAsleep: false, onBreak: false, isAway: false, frontmost: (xcode, "Xcode"))
            expect(engine.automaticPause == pause, "the initial activation lost \(pause), got \(engine.state)", &problems)

            var detector = AutoSessionDetector(autoSessionPauseLimit: prefs.autoSessionPauseLimit)
            var announcements: [String] = []
            var immediateEvaluations = 0
            store.onAutomationStateChanged = { immediateEvaluations += 1 }
            store.onAnnounce = { announcements.append($0) }
            store.onAutomationHeartbeat = { [weak store] in
                let decision = detector.evaluate(score: SelfTest.makeFocusScore(0.9), at: clock.value,
                    sessionRunning: engine.state != .idle, sessionWasAutoStarted: engine.activeIsAuto,
                    enginePaused: engine.state.isPaused, automaticPause: engine.automaticPause)
                if case .end(let at, _) = decision { store?.stopAutomatically(endingAt: at) }
            }
            func heartbeat() {
                for _ in 0..<SessionStore.automationHeartbeatSeconds {
                    clock.advance(1)
                    store.runTick()
                }
            }
            gate.refuseNext = 1
            heartbeat()
            expect(store.catchUpWithEngine() && immediateEvaluations == 0,
                   "a refusal triggered \(immediateEvaluations) immediate evaluations", &problems)
            expect(gate.attempts == 1 && archive.records.isEmpty && engine.automaticPause == pause
                   && prefs.loadState()?.automaticPauseDeadline == pause.deadline && announcements.isEmpty,
                   "a refused end must stay pending, got \(gate.attempts) refusals, \(engine.state), \(announcements)", &problems)
            heartbeat()
            expect(store.catchUpWithEngine() && !store.hasScheduledTicker,
                   "ending the session left its ticker scheduled, got \(store.hasScheduledTicker)", &problems)
            heartbeat()
            let saved = SessionArchive(directory: directory, now: { clock.value }).records
            expect(engine.state == .idle && prefs.loadState()?.kind == .idle
                   && prefs.loadState()?.automaticPauseDeadline == nil && announcements == ["Session ended."],
                   "the confirmed end clears the pause once, got \(engine.state), \(announcements)", &problems)
            expect(saved.count == 1 && saved.first?.id == id && saved.first?.end == pause.cutoff,
                   "expected one record under \(id) at \(pause.cutoff), got \(saved.map(\.end))", &problems)
            SelfTest.expectClose(saved.first?.workSeconds ?? -1, 1_200, "retried work before Mail", &problems)
            return problems
        }
    }

    private static func manualAndLegacy() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for legacy in [false, true] {
                guard let desk = pausedDesk() else { return ["could not create the automatic desk"] }
                let f = desk.f
                defer { f.close() }
                if legacy {
                    var old = f.engine.snapshot()
                    old.automaticPauseDeadline = nil
                    f.persistence.saveState(old)
                    AppCoordinator.restorePersistedEngine(f.engine, awayAtLaunch: false)
                    desk.replaceDetector()
                } else {
                    // The same detector misses both transitions between readings.
                    f.engine.transition(on: .manualResume)
                    f.engine.transition(on: .manualPause)
                }
                desk.use(mail, minutes: 28)
                f.store.resumeAutomatically()
                expect(f.engine.state == .paused(reason: .manual) && f.engine.automaticPause == nil && desk.work.isEmpty,
                       "legacy=\(legacy) should remain paused, got \(f.engine.state), \(desk.work.count) records", &problems)
                f.engine.transition(on: .manualResume)
                expect(f.engine.state == .running, "explicit Resume should work, got \(f.engine.state)", &problems)
            }
            return problems
        }
    }
}
