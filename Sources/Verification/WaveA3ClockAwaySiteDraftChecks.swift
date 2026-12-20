import AppKit
import Foundation

/// Regression checks for Wave A3 fixes:
/// - C-01: Backwards wall-clock step safety in `ActivityAutomation.freezeChoiceForControls`
/// - H-11: Cold relaunch during Step Away or `.paused(.idle)` neither seeds usage nor auto-resumes
/// - H-13: Site Signal consent withdrawal during a break and `startBreak` clear carried `SiteKind`
/// - H-20: Project draft holds, note delete confirmation, and quit-time note & usage protection
enum WaveA3ClockAwaySiteDraftChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("C-01: Backwards wall-clock jump in freezeChoiceForControls drops choice safely without trapping",
         c01FreezeChoiceBackwardsClockIsSafe),
        ("H-11: Relaunch during Step Away or idle pause neither seeds usage nor auto-resumes the session",
         h11RelaunchDuringStepAwayOrIdlePause),
        ("H-13: Site Signal withdrawal during a break and startBreak clear carried SiteKind while keeping paused beats",
         h13SiteSignalWithdrawalAndBreakClearOpenSite),
        ("H-20: Unsaved project edits hold updates across projects and clear on save, deletion, clear and disappear",
         h20ProjectDraftsHoldUpdatesAndClearCleanly),
        ("H-20: Deleting a saved session note requires explicit confirmation and preserves draft on cancel or write failure",
         h20SessionNoteDeleteRequiresConfirmation),
        ("H-20: Quit pre-flight flushes pending usage, protects failed note saves with cancel/retry/quit-anyway, and stays safe headless or on system shutdown",
         h20QuitProtectionGuardsFailedNotesAndFlushesUsage),
    ]

    // MARK: - C-01

    private static func c01FreezeChoiceBackwardsClockIsSafe() -> [String] {
        var problems: [String] = []
        let base = SelfTest.base
        let codingID = UUID(uuidString: "30000000-0000-0000-0000-000000000001")!
        let researchID = UUID(uuidString: "30000000-0000-0000-0000-000000000002")!
        let rules = [
            ActivityRule(id: codingID, name: "Coding", workType: .deepWork,
                         bundleIDs: ["com.example.shared"], isEnabled: true, startAfter: 60),
            ActivityRule(id: researchID, name: "Research", workType: .learning,
                         bundleIDs: ["com.example.shared"], isEnabled: true, startAfter: 180),
        ]

        func makeInput(at offset: TimeInterval,
                       app: String? = "com.example.shared",
                       coverageStart: TimeInterval = 0,
                       controlsAreForeground: Bool = false) -> ActivityRuleInput {
            let timestamp = base.addingTimeInterval(offset)
            let start = min(base.addingTimeInterval(coverageStart), timestamp)
            return ActivityRuleInput(
                timestamp: timestamp,
                foregroundBundleID: app,
                foregroundIsActive: true,
                controlsAreForeground: controlsAreForeground,
                foregroundGeneration: 1,
                presence: .present,
                trackingEnabled: true,
                automationEnabled: true,
                ruleVersion: 1,
                rules: rules,
                ownership: .none,
                pendingManualState: false,
                recordingCoverage: DateInterval(start: start, end: timestamp))
        }

        // 1. Backwards clock jump before `choice.evidence.start` (without input).
        do {
            let scheduler = ActivityRuleChecks.TestScheduler()
            var current = makeInput(at: 0)
            var results: [ActivityRuleResult] = []
            let automation = ActivityAutomation(
                scheduler: scheduler,
                input: { current },
                apply: { results.append($0) })
            automation.observe(current)
            current = makeInput(at: 180)
            scheduler.fireLatest()
            expect(automation.pendingChoice != nil,
                   "C-01 setup: ambiguous choice should be pending", &problems)

            let backwards = base.addingTimeInterval(-30)
            let frozen = automation.freezeChoiceForControls(at: backwards)
            expect(frozen == nil,
                   "C-01: backwards wall-clock date must return nil instead of trapping", &problems)
            expect(automation.pendingChoice == nil,
                   "C-01: backwards wall-clock freeze must clear pendingChoice", &problems)
            expect(results.last == ActivityRuleResult.none,
                   "C-01: backwards wall-clock freeze must notify applyResult(.none), got \(String(describing: results.last))",
                   &problems)
            expect(automation.choose(ruleID: codingID, using: makeInput(at: -25, controlsAreForeground: true)) == nil,
                   "C-01: cleared choice must not be selectable afterwards", &problems)

            // Detector should also recover cleanly on subsequent observations at the corrected clock.
            let beforeScheduled = scheduler.scheduled.count
            current = makeInput(at: -20, coverageStart: -20)
            automation.observe(current)
            expect(scheduler.scheduled.count == beforeScheduled + 1,
                   "C-01: detector must schedule a fresh deadline after backwards-clock invalidation",
                   &problems)
        }

        // 2. Backwards clock jump with a matching `input` passed in (as `AppCoordinator.onAppActivated` does).
        do {
            let scheduler = ActivityRuleChecks.TestScheduler()
            var current = makeInput(at: 0)
            var results: [ActivityRuleResult] = []
            let automation = ActivityAutomation(
                scheduler: scheduler,
                input: { current },
                apply: { results.append($0) })
            automation.observe(current)
            current = makeInput(at: 180)
            scheduler.fireLatest()

            let backwards = base.addingTimeInterval(-5)
            let frozen = automation.freezeChoiceForControls(
                at: backwards,
                input: makeInput(at: -5, app: FocusConstants.bundleIdentifier,
                                 coverageStart: -5, controlsAreForeground: true))
            expect(frozen == nil && automation.pendingChoice == nil && results.last == ActivityRuleResult.none,
                   "C-01: backwards clock with valid input must drop pending choice cleanly", &problems)
        }

        // 3. Normal `date >= choice.evidence.start` boundaries still freeze cleanly.
        for (offset, expectedEndOffset, label) in [
            (0.0, 0.0, "at exact evidence start"),
            (120.0, 120.0, "mid-evidence"),
            (240.0, 180.0, "after evidence end"),
        ] {
            let scheduler = ActivityRuleChecks.TestScheduler()
            var current = makeInput(at: 0)
            let automation = ActivityAutomation(
                scheduler: scheduler,
                input: { current },
                apply: { _ in })
            automation.observe(current)
            current = makeInput(at: 180)
            scheduler.fireLatest()
            let frozen = automation.freezeChoiceForControls(at: base.addingTimeInterval(offset))
            expect(frozen?.evidence.start == base
                   && frozen?.evidence.end == base.addingTimeInterval(expectedEndOffset),
                   "C-01 (\(label)): expected end +\(expectedEndOffset)s, got \(String(describing: frozen?.evidence))",
                   &problems)
        }

        // 4. AppCoordinator.recentCoverage skips any inverted AppUsageSession without trapping.
        do {
            let inverted = AppUsageSession(bundleID: "com.example.bad", appName: "Bad",
                                           start: base.addingTimeInterval(60),
                                           end: base.addingTimeInterval(10))
            let valid = AppUsageSession(bundleID: "com.example.good", appName: "Good",
                                        start: base,
                                        end: base.addingTimeInterval(120))
            let coverage = AppCoordinator.recentCoverage([inverted, valid],
                                                         endingAt: base.addingTimeInterval(120))
            expect(coverage == DateInterval(start: base, end: base.addingTimeInterval(120)),
                   "C-01: recentCoverage must ignore inverted usage sessions safely, got \(String(describing: coverage))",
                   &problems)
        }

        return problems
    }

    // MARK: - H-11

    private static func h11RelaunchDuringStepAwayOrIdlePause() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // 1. Pure launch policy helpers.
            expect(!AppCoordinator.permitsInitialUsageSeed(screenLocked: false, displayAsleep: false,
                                                           onBreak: false, isAway: true),
                   "H-11: Step Away at launch must deny initial usage seed", &problems)
            expect(AppCoordinator.permitsInitialUsageSeed(screenLocked: false, displayAsleep: false,
                                                          onBreak: false, isAway: false),
                   "H-11: ordinary unlocked awake launch must permit initial usage seed", &problems)
            expect(!AppCoordinator.permitsInitialEngineActivation(screenLocked: false, displayAsleep: false,
                                                                  onBreak: false, state: .paused(reason: .away)),
                   "H-11: Step Away must suppress initial engine .appActivated", &problems)
            expect(!AppCoordinator.permitsInitialEngineActivation(screenLocked: false, displayAsleep: false,
                                                                  onBreak: false, state: .paused(reason: .idle)),
                   "H-11: idle pause must suppress initial engine .appActivated", &problems)
            expect(AppCoordinator.permitsInitialEngineActivation(screenLocked: false, displayAsleep: false,
                                                                 onBreak: false, state: .running),
                   "H-11: running session still allows initial engine .appActivated", &problems)
            expect(AppCoordinator.permitsInitialEngineActivation(screenLocked: false, displayAsleep: false,
                                                                 onBreak: false, state: .idle),
                   "H-11: idle engine still allows initial engine .appActivated", &problems)
            expect(AppCoordinator.permitsInitialEngineActivation(screenLocked: false, displayAsleep: false,
                                                                 onBreak: false, state: .paused(reason: .manual)),
                   "H-11: manual pause preserves existing initial activation behaviour", &problems)
            expect(!AppCoordinator.permitsInitialEngineActivation(screenLocked: false, displayAsleep: false,
                                                                  onBreak: true, state: .running),
                   "H-11: active break must suppress initial engine .appActivated", &problems)

            // 2. End-to-end relaunch during Step Away with a work app frontmost.
            do {
                let suite = "fc-selftest-h11-away-\(UUID().uuidString)"
                defer { MemoryDefaults.remove(named: suite) }
                guard let defaults = MemoryDefaults.suite(named: suite) else {
                    return problems + ["H-11: could not create isolated preferences"]
                }
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let clock = TestClock(SelfTest.base)
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                let archive1 = SessionArchive(directory: dir, now: { clock.value })
                let firstEngine = SessionEngine(store: prefs, archive: archive1, ownBundleID: "com.test.self",
                                                schedulesDwell: false, now: { clock.value })
                firstEngine.start(workType: .deepWork, intent: "Coding")
                firstEngine.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                clock.advance(600)
                firstEngine.transition(on: .markedAway)
                expect(firstEngine.state == .paused(reason: .away),
                       "H-11(away) setup: expected Step Away, got \(firstEngine.state)", &problems)

                // Cold relaunch 5m later while Xcode is still frontmost.
                clock.advance(300)
                let archive2 = SessionArchive(directory: dir, now: { clock.value })
                let restoredEngine = SessionEngine(store: prefs, archive: archive2, ownBundleID: "com.test.self",
                                                   schedulesDwell: false, now: { clock.value })
                expect(AppCoordinator.restorePersistedEngine(restoredEngine, awayAtLaunch: false),
                       "H-11(away): relaunch should restore persisted snapshot", &problems)
                let usage = AppUsageArchive(directory: dir, now: { clock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.test.self",
                                              idle: .disabled, now: { clock.value })
                let restoredStore = SessionStore(engine: restoredEngine, schedulesTicker: false,
                                                 now: { clock.value })
                let seeded = AppCoordinator.seedInitialLaunchState(
                    engine: restoredEngine,
                    tracker: tracker,
                    screenLocked: false,
                    displayAsleep: false,
                    onBreak: restoredStore.isOnBreak,
                    isAway: restoredStore.isAway,
                    frontmost: (bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                restoredStore.attach(tracker: tracker, usage: usage)
                if restoredStore.isOnBreak || restoredStore.isAway { tracker.suspend() }

                expect(!seeded, "H-11(away): relaunch during Step Away must not seed frontmost app", &problems)
                expect(restoredEngine.state == .paused(reason: .away) && restoredStore.isAway,
                       "H-11(away): relaunch must remain in Step Away, got \(restoredEngine.state)", &problems)
                expect(tracker.currentBundleID == nil && !tracker.isObserving,
                       "H-11(away): tracker must stay suspended after relaunch during Step Away", &problems)

                clock.advance(120)
                tracker.flush()
                expect(usage.sessions.isEmpty,
                       "H-11(away): no app usage may be recorded during Step Away after relaunch, got \(usage.sessions)",
                       &problems)
            }

            // 3. End-to-end relaunch during `.paused(.idle)` with a work app frontmost.
            do {
                let suite = "fc-selftest-h11-idle-\(UUID().uuidString)"
                defer { MemoryDefaults.remove(named: suite) }
                guard let defaults = MemoryDefaults.suite(named: suite) else {
                    return problems + ["H-11: could not create isolated preferences"]
                }
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let clock = TestClock(SelfTest.base)
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                prefs.idlePauseThreshold = 600
                let archive1 = SessionArchive(directory: dir, now: { clock.value })
                let firstEngine = SessionEngine(store: prefs, archive: archive1, ownBundleID: "com.test.self",
                                                schedulesDwell: false, now: { clock.value })
                firstEngine.start(workType: .deepWork, intent: "Coding")
                firstEngine.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                clock.advance(600)
                firstEngine.transition(on: .idleObserved(seconds: 600))
                expect(firstEngine.state == .paused(reason: .idle),
                       "H-11(idle) setup: expected idle pause, got \(firstEngine.state)", &problems)

                // Cold relaunch 2m later while Xcode is still frontmost.
                clock.advance(120)
                let archive2 = SessionArchive(directory: dir, now: { clock.value })
                let restoredEngine = SessionEngine(store: prefs, archive: archive2, ownBundleID: "com.test.self",
                                                   schedulesDwell: false, now: { clock.value })
                expect(AppCoordinator.restorePersistedEngine(restoredEngine, awayAtLaunch: false),
                       "H-11(idle): relaunch should restore persisted snapshot", &problems)
                let usage = AppUsageArchive(directory: dir, now: { clock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.test.self",
                                              idle: .disabled, now: { clock.value })
                let restoredStore = SessionStore(engine: restoredEngine, schedulesTicker: false,
                                                 now: { clock.value })
                let seeded = AppCoordinator.seedInitialLaunchState(
                    engine: restoredEngine,
                    tracker: tracker,
                    screenLocked: false,
                    displayAsleep: false,
                    onBreak: restoredStore.isOnBreak,
                    isAway: restoredStore.isAway,
                    frontmost: (bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                restoredStore.attach(tracker: tracker, usage: usage)

                expect(!seeded, "H-11(idle): relaunch during idle pause must not deliver initial activation", &problems)
                expect(restoredEngine.state == .paused(reason: .idle),
                       "H-11(idle): relaunch must not silently exit idle pause, got \(restoredEngine.state)", &problems)
                expect(tracker.currentBundleID == nil,
                       "H-11(idle): tracker must not record active usage before presence confirmation", &problems)

                clock.advance(120)
                tracker.flush()
                expect(usage.sessions.isEmpty,
                       "H-11(idle): no usage may accrue before human presence is confirmed, got \(usage.sessions)",
                       &problems)

                // Genuine presence confirmation starts recording the prepared frontmost app.
                _ = restoredStore.confirmPresence(at: clock.value)
                expect(tracker.currentBundleID == "com.apple.dt.Xcode",
                       "H-11(idle): confirming presence should resume tracking the prepared app, got \(String(describing: tracker.currentBundleID))",
                       &problems)
            }

            return problems
        }
    }

    // MARK: - H-13

    private static func h13SiteSignalWithdrawalAndBreakClearOpenSite() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // 1. Withdrawing Site Signal consent DURING an active break clears carried openSite
            //    and cancels in-flight reads, even though `isOnBreak` is true.
            do {
                guard let rig = ActivityEvidenceStoreChecks.rig(session: true, sessionAge: 1_200) else {
                    return problems + ["H-13: could not create isolated evidence rig"]
                }
                let w = SiteSignalWiringChecks.Wiring(rig, consented: true)
                defer { w.close() }
                w.fake.answer = SiteSignalWiringChecks.video
                w.r.run(3)
                w.r.activate(SiteSignalWiringChecks.chrome)
                w.r.run(10)
                expect(w.r.evidence.recorder.openSite == .video,
                       "H-13(withdraw) setup: expected openSite == .video before break", &problems)

                // Simulate break already active while openSite is carried (e.g. engine break),
                // plus an in-flight site read queued on the worker.
                expect(w.r.engine.startBreak(length: 300),
                       "H-13(withdraw) setup: engine.startBreak should succeed", &problems)
                w.deferred = []
                _ = w.r.evidence.siteReader?.request(app: SiteSignalWiringChecks.chrome,
                                                     pid: SiteSignalChecks.chromePID,
                                                     at: w.r.clock.value)
                let askedBeforeClear = w.fake.asked.count

                // Withdraw Site Signal consent during the break.
                w.settings.turnOff()
                w.r.store.clearOpenSiteSignal(at: w.r.clock.value)
                expect(w.r.store.isOnBreak, "H-13(withdraw): store must still be on break", &problems)
                expect(w.r.evidence.recorder.openSite == nil,
                       "H-13(withdraw): clearOpenSiteSignal during a break must clear openSite immediately", &problems)
                w.runJobs()
                w.deliver()
                expect(w.fake.asked.count == askedBeforeClear,
                       "H-13(withdraw): clearOpenSiteSignal must cancel pending siteReader work", &problems)

                // Subsequent 30s break beats continue with `.paused` presence and zero SiteKind.
                w.r.run(85)
                let beats = w.r.beats
                expect(beats.count >= 3,
                       "H-13(withdraw): break beats must continue every 30s, got \(beats.count)", &problems)
                let breakBeats = Array(beats.dropFirst())
                expect(breakBeats.allSatisfy { $0.presence == .paused },
                       "H-13(withdraw): subsequent break beats must preserve .paused presence, got \(breakBeats.map(\.presence))",
                       &problems)
                expect(breakBeats.flatMap(\.slices).allSatisfy { $0.site == nil },
                       "H-13(withdraw): no subsequent break beat may carry a revoked SiteKind, got \(breakBeats.map(\.slices))",
                       &problems)
            }

            // 2. Starting a break via `SessionStore.startBreak` clears carried openSite and
            //    cancels pending reads immediately while keeping `.paused` break beats intact.
            do {
                guard let rig = ActivityEvidenceStoreChecks.rig(session: true, sessionAge: 1_200) else {
                    return problems + ["H-13: could not create isolated evidence rig"]
                }
                let w = SiteSignalWiringChecks.Wiring(rig, consented: true)
                defer { w.close() }
                w.fake.answer = SiteSignalWiringChecks.video
                w.r.run(3)
                w.r.activate(SiteSignalWiringChecks.chrome)
                w.r.run(12)
                expect(w.r.evidence.recorder.openSite == .video,
                       "H-13(startBreak) setup: expected openSite == .video before startBreak", &problems)

                // Queue an in-flight read right before taking a break.
                w.deferred = []
                _ = w.r.evidence.siteReader?.request(app: SiteSignalWiringChecks.chrome,
                                                     pid: SiteSignalChecks.chromePID,
                                                     at: w.r.clock.value)
                let askedBeforeBreak = w.fake.asked.count

                w.r.store.startBreak(length: 300)
                expect(w.r.store.isOnBreak, "H-13(startBreak): break should be active", &problems)
                expect(w.r.evidence.recorder.openSite == nil,
                       "H-13(startBreak): startBreak must clear openSite immediately", &problems)
                w.runJobs()
                w.deliver()
                expect(w.fake.asked.count == askedBeforeBreak,
                       "H-13(startBreak): startBreak must cancel pending siteReader reads", &problems)

                w.r.run(80)
                let beats = w.r.beats
                expect(beats.count >= 3,
                       "H-13(startBreak): 30s break beats must continue during a break, got \(beats.count)", &problems)
                expect(w.fake.asked.count == askedBeforeBreak,
                       "H-13(startBreak): no browser site reads may run during a break", &problems)
                // First beat split at 15s keeps the pre-break video slice and clears the break half.
                let firstSlices = beats.first?.slices ?? []
                expect(firstSlices.map(\.site) == [.video, nil],
                       "H-13(startBreak): first beat should preserve pre-break video then nil during break, got \(firstSlices)",
                       &problems)
                let breakBeats = Array(beats.dropFirst())
                expect(breakBeats.allSatisfy { $0.presence == .paused },
                       "H-13(startBreak): break beats must keep .paused presence, got \(breakBeats.map(\.presence))",
                       &problems)
                expect(breakBeats.flatMap(\.slices).allSatisfy { $0.site == nil },
                       "H-13(startBreak): break beats must not carry stale SiteKind, got \(breakBeats.map(\.slices))",
                       &problems)
            }

            // 3. `BeatRecorder.clearOpenSite` clears reliably at/past beat edge and after tickGap.
            do {
                let edgeRig = BeatRecorderChecks.Rig()
                let browser = "com.example.browser"
                edgeRig.activate(browser)
                edgeRig.tick(1)
                edgeRig.recorder.site(.video, app: browser, requestedAt: edgeRig.at(0),
                                      at: edgeRig.clock.value, counters: edgeRig.counts,
                                      idleSeconds: edgeRig.idle)
                edgeRig.tick(29) // clock is now at exact beat edge (+30s); lastTick was +29s.
                expect(edgeRig.recorder.openSite == .video,
                       "H-13(edge) setup: expected openSite == .video at edge", &problems)
                edgeRig.recorder.clearOpenSite(at: edgeRig.clock.value, counters: edgeRig.counts,
                                               idleSeconds: edgeRig.idle)
                expect(edgeRig.recorder.openSite == nil,
                       "H-13(edge): clearOpenSite at beat edge must clear openSite immediately", &problems)
                edgeRig.tick(31, .paused)
                expect(edgeRig.beats.count == 2,
                       "H-13(edge): expected 2 closed beats, got \(edgeRig.beats.count)", &problems)
                expect(edgeRig.beats.first?.slices == [BeatSlice(app: browser, seconds: 30, keys: 0,
                                                                 clicks: 0, scrolls: 0, site: .video)],
                       "H-13(edge): pre-clear beat should close cleanly at 30s, got \(String(describing: edgeRig.beats.first?.slices))",
                       &problems)
                expect(edgeRig.beats.last?.slices == [BeatSlice(app: browser, seconds: 30, keys: 0,
                                                                clicks: 0, scrolls: 0, site: nil)],
                       "H-13(edge): post-edge beat must carry nil site, got \(String(describing: edgeRig.beats.last?.slices))",
                       &problems)

                let gapRig = BeatRecorderChecks.Rig()
                gapRig.activate(browser)
                gapRig.tick(1)
                gapRig.recorder.site(.video, app: browser, requestedAt: gapRig.at(0),
                                     at: gapRig.clock.value, counters: gapRig.counts,
                                     idleSeconds: gapRig.idle)
                gapRig.tick(9)
                gapRig.clock.advance(5) // > tickGap (2s)
                gapRig.recorder.clearOpenSite(at: gapRig.clock.value, counters: gapRig.counts,
                                              idleSeconds: gapRig.idle)
                expect(gapRig.recorder.openSite == nil,
                       "H-13(gap): clearOpenSite past tickGap must clear openSite immediately", &problems)
                gapRig.tick(20, .paused)
                expect(gapRig.beats.count >= 2 && gapRig.beats.last?.slices.allSatisfy { $0.site == nil } == true,
                       "H-13(gap): beat after tickGap clear must carry nil site, got \(gapRig.beats.map(\.slices))",
                       &problems)
            }

            return problems
        }
    }

    // MARK: - H-20

    private static func h20ProjectDraftsHoldUpdatesAndClearCleanly() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h20-projects-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["H-20(projects): could not create isolated preferences"]
            }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            let archive = SessionArchive(directory: dir, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test.self",
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            #if !MAS_BUILD
            let settings = SettingsModel(store: prefs, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            func wouldLoseWork() -> Bool { AppUpdater.wouldLoseWork(store: store, settings: settings) }
            #else
            func wouldLoseWork() -> Bool { store.holdsUnsavedWork }
            #endif

            guard let alpha = store.createProject(named: "Alpha"),
                  let beta = store.createProject(named: "Beta") else {
                return ["H-20(projects): failed to seed projects"]
            }
            let form = ProjectHistoryFormDraft()
            form.attach(to: store)
            form.select(alpha.id, projects: store.projectHistoryArchive.projects, now: clock.value)
            expect(!store.holdsUnsavedWork && !wouldLoseWork(),
                   "H-20(projects): clean selection with seeded rename matching saved name must not hold updates",
                   &problems)

            // 1. newProjectName
            form.newProjectName = "Gamma"
            expect(store.holdsUnsavedWork && wouldLoseWork(),
                   "H-20(projects): dirty newProjectName must hold updates", &problems)
            if let created = store.createProject(named: form.newProjectName) {
                form.newProjectName = ""
                form.select(created.id, projects: store.projectHistoryArchive.projects, now: clock.value)
            }
            expect(!store.holdsUnsavedWork && !wouldLoseWork(),
                   "H-20(projects): saving newProjectName and clearing it must release hold", &problems)

            // 2. Dirty rename compared against saved name, then saved
            form.select(alpha.id, projects: store.projectHistoryArchive.projects, now: clock.value)
            form.updateDraft { $0.rename = "Alpha Revised" }
            expect(store.holdsUnsavedWork,
                   "H-20(projects): dirty rename differing from saved project name must hold updates", &problems)
            expect(store.renameProject(id: alpha.id, to: form.draft.rename),
                   "H-20(projects): renameProject should succeed", &problems)
            form.markRenamed(projectID: alpha.id, to: "Alpha Revised")
            expect(!store.holdsUnsavedWork,
                   "H-20(projects): saving rename must clear dirty state", &problems)

            // 3. workTitle, workDetail, note, accomplishment — including while viewing another project
            form.updateDraft { $0.workTitle = "Built quit guard" }
            expect(store.holdsUnsavedWork, "H-20(projects): dirty workTitle must hold updates", &problems)
            form.select(beta.id, projects: store.projectHistoryArchive.projects, now: clock.value)
            expect(store.holdsUnsavedWork,
                   "H-20(projects): switching to a clean project must preserve dirty hold from another project",
                   &problems)
            form.select(alpha.id, projects: store.projectHistoryArchive.projects, now: clock.value)
            expect(store.addProjectWork(projectID: alpha.id, date: clock.value,
                                        title: form.draft.workTitle, detail: form.draft.workDetail),
                   "H-20(projects): adding dated work should succeed", &problems)
            form.updateDraft { $0.workTitle = ""; $0.workDetail = "" }
            expect(!store.holdsUnsavedWork,
                   "H-20(projects): clearing saved work draft must release hold", &problems)

            form.updateDraft { $0.workDetail = "Detail without title yet" }
            expect(store.holdsUnsavedWork, "H-20(projects): dirty workDetail alone must hold updates", &problems)
            form.updateDraft { $0.workDetail = "" }
            expect(!store.holdsUnsavedWork, "H-20(projects): clearing workDetail must release hold", &problems)

            form.updateDraft { $0.note = "Unsaved project note" }
            expect(store.holdsUnsavedWork, "H-20(projects): dirty note must hold updates", &problems)
            expect(store.addProjectNote(projectID: alpha.id, date: clock.value, text: form.draft.note),
                   "H-20(projects): saving project note should succeed", &problems)
            form.updateDraft { $0.note = "" }
            expect(!store.holdsUnsavedWork, "H-20(projects): clearing saved note must release hold", &problems)

            form.updateDraft { $0.accomplishment = "Shipped checks" }
            expect(store.holdsUnsavedWork, "H-20(projects): dirty accomplishment must hold updates", &problems)
            form.clear()
            expect(!store.holdsUnsavedWork, "H-20(projects): explicit clear() must release hold", &problems)

            // 4. Project deletion removes that project's dirty draft
            form.select(beta.id, projects: store.projectHistoryArchive.projects, now: clock.value)
            form.updateDraft { $0.note = "Beta unsaved note" }
            expect(store.holdsUnsavedWork, "H-20(projects): Beta dirty note must hold updates", &problems)
            expect(store.deleteProject(id: beta.id), "H-20(projects): deleting Beta should succeed", &problems)
            form.remove(beta.id)
            expect(!store.holdsUnsavedWork,
                   "H-20(projects): deleting a project must clear its dirty draft hold", &problems)

            // 5. onDisappear deregisters cleanly even while dirty text exists
            form.select(alpha.id, projects: store.projectHistoryArchive.projects, now: clock.value)
            form.updateDraft { $0.note = "Leaving sheet with text" }
            expect(store.holdsUnsavedWork && wouldLoseWork(),
                   "H-20(projects): dirty note before disappear must hold updates", &problems)
            form.disappear()
            expect(!store.holdsUnsavedWork && !wouldLoseWork(),
                   "H-20(projects): disappear() must deregister form and clear holdsUnsavedWork", &problems)

            return problems
        }
    }

    private static func h20SessionNoteDeleteRequiresConfirmation() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h20-note-delete-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["H-20(note-delete): could not create isolated preferences"]
            }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            let archive = SessionArchive(directory: dir, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test.self",
                                       schedulesDwell: false, now: { clock.value })
            var refuseWrites = false
            let metadata = SessionMetadataArchive(
                directory: dir,
                writeOverride: { _ in refuseWrites ? "Disk full." : nil })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     metadataArchive: metadata, now: { clock.value })

            let recordID = UUID()
            _ = metadata.saveNote("Saved summary", for: recordID)
            store.beginNoteEditing(for: recordID)
            store.setNoteDraft("Saved summary + unsaved edits", for: recordID)

            let state = SessionNoteEditorState()
            // Direct confirm without requesting delete must not bypass the guard.
            expect(!state.confirmDelete(for: recordID, in: store),
                   "H-20(note-delete): confirmDelete without prior requestDelete must be refused", &problems)
            expect(metadata.metadata(for: recordID)?.note == "Saved summary",
                   "H-20(note-delete): refused confirmDelete must leave saved note intact", &problems)

            // 1. Clicking Delete requests confirmation without deleting.
            state.requestDelete(for: recordID, in: store)
            expect(state.confirmsDelete,
                   "H-20(note-delete): requestDelete must arm confirmation state", &problems)
            expect(metadata.metadata(for: recordID)?.note == "Saved summary",
                   "H-20(note-delete): single click on Delete must NOT delete the saved note", &problems)
            expect(store.noteDraft(for: recordID) == "Saved summary + unsaved edits",
                   "H-20(note-delete): single click on Delete must preserve draft text", &problems)

            // 2. Cancelling preserves saved note and draft untouched.
            state.cancelDelete()
            expect(!state.confirmsDelete,
                   "H-20(note-delete): cancelDelete must clear confirmation state", &problems)
            expect(metadata.metadata(for: recordID)?.note == "Saved summary",
                   "H-20(note-delete): cancelling delete must preserve saved note", &problems)
            expect(store.noteDraft(for: recordID) == "Saved summary + unsaved edits",
                   "H-20(note-delete): cancelling delete must preserve unsaved draft", &problems)

            // 3. Confirmed delete when storage refuses restores the draft and keeps saved note.
            refuseWrites = true
            state.requestDelete(for: recordID, in: store)
            expect(!state.confirmDelete(for: recordID, in: store),
                   "H-20(note-delete): confirmed delete on refused write must report false", &problems)
            expect(metadata.metadata(for: recordID)?.note == "Saved summary",
                   "H-20(note-delete): refused delete must leave saved note intact", &problems)
            expect(store.noteDraft(for: recordID) == "Saved summary + unsaved edits"
                   && store.noteError(for: recordID) != nil,
                   "H-20(note-delete): refused delete must restore draft and expose error", &problems)

            // 4. Confirmed delete on writable storage deletes the note cleanly.
            refuseWrites = false
            state.requestDelete(for: recordID, in: store)
            expect(state.confirmDelete(for: recordID, in: store),
                   "H-20(note-delete): confirmed delete should succeed once writable", &problems)
            expect(!state.confirmsDelete,
                   "H-20(note-delete): confirmsDelete should reset after deletion", &problems)
            expect(metadata.metadata(for: recordID)?.note == nil,
                   "H-20(note-delete): confirmed delete must remove the saved note", &problems)
            expect(store.noteDraft(for: recordID).isEmpty
                   && !store.expandedNoteEditorIDs.contains(recordID),
                   "H-20(note-delete): confirmed delete must close the note draft", &problems)

            // 5. Requesting delete when no saved note exists does not arm confirmation.
            let unsavedID = UUID()
            store.beginNoteEditing(for: unsavedID)
            store.setNoteDraft("Unsaved only", for: unsavedID)
            state.requestDelete(for: unsavedID, in: store)
            expect(!state.confirmsDelete && store.noteDraft(for: unsavedID) == "Unsaved only",
                   "H-20(note-delete): requestDelete without a saved note must stay unarmed", &problems)

            return problems
        }
    }

    private static func h20QuitProtectionGuardsFailedNotesAndFlushesUsage() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h20-quit-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["H-20(quit): could not create isolated preferences"]
            }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            let archive = SessionArchive(directory: dir, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test.self",
                                       schedulesDwell: false, now: { clock.value })
            var refuseNotes = false
            let metadata = SessionMetadataArchive(
                directory: dir,
                writeOverride: { _ in refuseNotes ? "Read-only volume." : nil })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     metadataArchive: metadata, now: { clock.value })

            let usage = AppUsageArchive(directory: dir, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.test.self",
                                          idle: .disabled, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            // 1. Pending usage close + active stretch + note draft all persist before `.terminateNow`.
            let journalURL = dir.appendingPathComponent("app-usage-journal.jsonl")
            tracker.appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode")
            clock.advance(60)
            // Block journal writes to force a pending close on app switch.
            try? FileManager.default.createDirectory(at: journalURL, withIntermediateDirectories: true)
            tracker.appActivated(bundleID: "com.apple.Safari", name: "Safari")
            clock.advance(45)
            expect(usage.sessions.isEmpty,
                   "H-20(quit) setup: blocked journal should keep usage pending before quit, got \(usage.sessions)",
                   &problems)
            // Restore writability before termination pre-flight.
            try? FileManager.default.removeItem(at: journalURL)

            let happyNote = UUID()
            store.beginNoteEditing(for: happyNote)
            store.setNoteDraft("Saved on clean quit", for: happyNote)
            var promptCalls = 0
            let cleanReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { _ in promptCalls += 1; return .cancelQuit })
            expect(cleanReply == .terminateNow && promptCalls == 0,
                   "H-20(quit): clean note save must return .terminateNow without prompting", &problems)
            expect(metadata.metadata(for: happyNote)?.note == "Saved on clean quit",
                   "H-20(quit): note draft must be saved before .terminateNow", &problems)
            let savedBundles = Set(usage.sessions.map(\.bundleID))
            expect(savedBundles.contains("com.apple.dt.Xcode") && savedBundles.contains("com.apple.Safari"),
                   "H-20(quit): pending usage close and active stretch must flush before .terminateNow, got \(savedBundles)",
                   &problems)

            // 2. Interactive failure -> Cancel Quit returns `.terminateCancel` and preserves draft + error.
            refuseNotes = true
            let protectedNote = UUID()
            store.beginNoteEditing(for: protectedNote)
            store.setNoteDraft("Must not be dropped", for: protectedNote)
            var observedFailure: QuitNoteSaveFailure?
            let cancelReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { failure in
                    observedFailure = failure
                    return .cancelQuit
                })
            expect(cancelReply == .terminateCancel,
                   "H-20(quit): Cancel Quit must return .terminateCancel", &problems)
            expect(observedFailure?.failedCount == 1 && observedFailure?.firstError == "Read-only volume.",
                   "H-20(quit): prompt must receive failure count and error, got \(String(describing: observedFailure))",
                   &problems)
            expect(store.noteDraft(for: protectedNote) == "Must not be dropped"
                   && store.noteError(for: protectedNote) != nil,
                   "H-20(quit): Cancel Quit must leave note draft and error intact", &problems)

            // 3. Interactive failure -> Retry fails once (re-prompts), then succeeds -> `.terminateNow`.
            var retryAttempts = 0
            let retryReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { _ in
                    retryAttempts += 1
                    if retryAttempts == 2 { refuseNotes = false }
                    return .retrySave
                })
            expect(retryReply == .terminateNow && retryAttempts == 2,
                   "H-20(quit): Retry must re-prompt while failing and terminate once save succeeds (attempts: \(retryAttempts))",
                   &problems)
            expect(metadata.metadata(for: protectedNote)?.note == "Must not be dropped"
                   && store.noteDraft(for: protectedNote).isEmpty,
                   "H-20(quit): successful Retry must save and close the note draft", &problems)

            // 4. Interactive failure -> Quit Anyway proceeds to `.terminateNow`.
            refuseNotes = true
            let forcedNote = UUID()
            store.beginNoteEditing(for: forcedNote)
            store.setNoteDraft("Discard on explicit choice", for: forcedNote)
            let quitAnywayReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { _ in .quitAnyway })
            expect(quitAnywayReply == .terminateNow,
                   "H-20(quit): Quit Anyway must return .terminateNow", &problems)

            // 5. Headless / non-interactive safety (default in --selftest) never invokes modal prompt.
            expect(!QuitTerminationGuard.isInteractiveSession,
                   "H-20(quit): --selftest must report isInteractiveSession == false", &problems)
            var headlessPrompted = false
            let headlessReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                prompt: { _ in headlessPrompted = true; return .cancelQuit })
            expect(headlessReply == .terminateNow && !headlessPrompted,
                   "H-20(quit): headless run must never prompt or block termination", &problems)

            // 6. System shutdown / restart / logout / loginwindow Apple events never prompt or block.
            let systemQuits: [(String, MachineEventRecorder.QuitRequest)] = [
                ("shutdown", .init(reason: OSType(kAEShutDown), sender: "com.apple.loginwindow", senderName: "loginwindow")),
                ("restart", .init(reason: OSType(kAERestart), sender: "com.apple.loginwindow", senderName: "loginwindow")),
                ("logout", .init(reason: OSType(kAEReallyLogOut), sender: nil, senderName: nil)),
                ("loginwindow", .init(reason: nil, sender: "com.apple.loginwindow", senderName: "loginwindow")),
            ]
            for (label, quitRequest) in systemQuits {
                var systemPrompted = false
                let reply = store.prepareForTermination(
                    quit: quitRequest,
                    tracker: tracker,
                    isInteractive: true,
                    prompt: { _ in systemPrompted = true; return .cancelQuit })
                expect(QuitTerminationGuard.isSystemQuit(quitRequest),
                       "H-20(quit): \(label) must classify as a system quit", &problems)
                expect(reply == .terminateNow && !systemPrompted,
                       "H-20(quit): \(label) must never block with a modal alert", &problems)
            }
            expect(!QuitTerminationGuard.isSystemQuit(nil)
                   && !QuitTerminationGuard.isSystemQuit(.init(reason: nil, sender: "com.apple.dock", senderName: "Dock")),
                   "H-20(quit): manual ⌘Q and Dock quit must remain interactive", &problems)

            // 7. Alert button mapping & copy stay safe (default/unknown -> cancelQuit).
            expect(QuitTerminationGuard.choice(for: .alertFirstButtonReturn) == .retrySave
                   && QuitTerminationGuard.choice(for: .alertSecondButtonReturn) == .cancelQuit
                   && QuitTerminationGuard.choice(for: .alertThirdButtonReturn) == .quitAnyway
                   && QuitTerminationGuard.choice(for: .abort) == .cancelQuit,
                   "H-20(quit): alert modal response mapping mismatch", &problems)
            let copy = QuitTerminationGuard.alertCopy(for: QuitNoteSaveFailure(failedCount: 2, firstError: "Disk full."))
            expect(copy.title.contains("2") && copy.message.contains("Disk full."),
                   "H-20(quit): alert copy should include count and error, got \(copy)", &problems)

            return problems
        }
    }
}
