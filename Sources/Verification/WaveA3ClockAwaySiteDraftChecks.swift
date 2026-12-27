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
        ("H-11: Step Away relaunch blocks unattended work-app activation until genuine human input confirms presence",
         h11StepAwayRelaunchGuardsUnattendedActivation),
        ("H-11: Idle-pause relaunch aligns engine, tracker and beats with frontmost app on return",
         h11IdlePauseRelaunchAlignsFrontmostAttribution),
        ("H-13: Short post-withdrawal intervals stay unattributed instead of folding into revoked site kind",
         h13ShortPostWithdrawalDoesNotFoldIntoRevokedSite),
        ("H-13: Break start and signal clear cancel pending reads without resetting per-browser timeout breaker",
         h13ClearOpenSiteSignalPreservesTimeoutBreaker),
        ("H-20: Persistent usage write failures guard interactive quit across pending closes, active stretches, retries and read-only archives",
         h20UsageWriteFailureGuardsInteractiveQuit),
        ("H-20: Quit alerts ignore stale earlier note failures and honour willPowerOffNotification fallback within grace",
         h20QuitIgnoresStaleNoteErrorsAndHonoursPowerOffFallback),
        ("H-13: Post-withdrawal nil-site intervals never fold into an earlier non-nil site in the same beat",
         h13PostWithdrawalNilSiteNeverFoldsIntoEarlierSite),
        ("H-11: Daybook self-activation and system processes before human return preserve shared resume candidate",
         h11SelfActivationPreservesResumeCandidate),
        ("C-01: SessionEngine automatic start and switch capture one timestamp safely across clock rollback",
         c01SessionEngineAutomaticSingleTimestampIsSafe),
        ("H-20: Saving a blank or whitespace-only draft on a saved note routes through delete confirmation",
         h20BlankSaveRoutesThroughDeleteConfirmation),
        ("H-20: Short app switches and idle on a read-only usage archive do not block quit while real closes and persisted rollbacks still do",
         h20ReadOnlyShortAppSwitchDoesNotBlockQuit),
        ("H-20: Quit verification-flag exemption matches DAYBOOK_VERIFICATION gating",
         h20QuitVerificationExemptionGatedToVerificationBuilds),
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
                restoredStore.attach(tracker: tracker, usage: usage)
                let seeded = AppCoordinator.seedInitialLaunchState(
                    store: restoredStore,
                    engine: restoredEngine,
                    tracker: tracker,
                    screenLocked: false,
                    displayAsleep: false,
                    onBreak: restoredStore.isOnBreak,
                    isAway: restoredStore.isAway,
                    frontmost: (bundleID: "com.apple.dt.Xcode", name: "Xcode"))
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
                restoredStore.attach(tracker: tracker, usage: usage)
                let seeded = AppCoordinator.seedInitialLaunchState(
                    store: restoredStore,
                    engine: restoredEngine,
                    tracker: tracker,
                    screenLocked: false,
                    displayAsleep: false,
                    onBreak: restoredStore.isOnBreak,
                    isAway: restoredStore.isAway,
                    frontmost: (bundleID: "com.apple.dt.Xcode", name: "Xcode"))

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
                let requested = w.r.evidence.siteReader?.request(app: SiteSignalWiringChecks.chrome,
                                                                 pid: SiteSignalChecks.chromePID,
                                                                 at: w.r.clock.value) == true
                expect(requested && (w.deferred?.count ?? 0) == 1,
                       "H-13(withdraw) setup: deferred site read should be queued before clear", &problems)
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
                let requested = w.r.evidence.siteReader?.request(app: SiteSignalWiringChecks.chrome,
                                                                 pid: SiteSignalChecks.chromePID,
                                                                 at: w.r.clock.value) == true
                expect(requested && (w.deferred?.count ?? 0) == 1,
                       "H-13(startBreak) setup: deferred site read should be queued before startBreak", &problems)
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

            // 5. Closing the sheet keeps unsaved text, and it still holds an
            // update; a form with nothing left to save lets go.
            form.select(alpha.id, projects: store.projectHistoryArchive.projects, now: clock.value)
            form.updateDraft { $0.note = "Leaving sheet with text" }
            expect(store.holdsUnsavedWork && wouldLoseWork(),
                   "H-20(projects): dirty note before disappear must hold updates", &problems)
            form.disappear()
            expect(store.holdsUnsavedWork && wouldLoseWork(),
                   "H-20(projects): a draft kept after closing must still hold updates", &problems)
            clock.advance(3 * 86_400)
            form.attach(to: store)
            form.select(form.selectedProjectID, projects: store.projectHistoryArchive.projects, now: clock.value)
            expect(form.unsavedPlaces == ["Alpha Revised"],
                   "H-20(projects): the kept draft must be named, got \(form.unsavedPlaces)", &problems)
            expect(form.draft.workDate == clock.value && form.draft.noteDate < clock.value,
                   "H-20(projects): an empty section starts today and the kept note keeps its day", &problems)
            expect(form.draft.note == "Leaving sheet with text",
                   "H-20(projects): reopening must bring the draft back, got \(form.draft.note)", &problems)
            form.updateDraft { $0.note = "" }
            form.disappear()
            expect(!store.holdsUnsavedWork && !wouldLoseWork(),
                   "H-20(projects): closing with nothing unsaved must release the hold", &problems)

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
            expect(!state.confirmDelete(state.pendingDelete, in: store),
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
            guard let cancelled = state.pendingDelete else { return problems + ["Missing delete request"] }
            state.confirmsDelete = false
            state.cancelDelete()
            expect(!state.confirmsDelete && !state.confirmDelete(cancelled, in: store),
                   "H-20(note-delete): cancelled requests cannot be replayed", &problems)
            expect(metadata.metadata(for: recordID)?.note == "Saved summary",
                   "H-20(note-delete): cancelling delete must preserve saved note", &problems)
            expect(store.noteDraft(for: recordID) == "Saved summary + unsaved edits",
                   "H-20(note-delete): cancelling delete must preserve unsaved draft", &problems)

            // A replaced dialog cannot consume the new request or delete later edits.
            state.requestDelete(for: recordID, in: store)
            let replaced = state.pendingDelete
            state.requestDelete(for: recordID, in: store)
            expect(replaced != nil && !state.confirmDelete(replaced, in: store) && state.confirmsDelete,
                   "H-20(note-delete): superseded dialog affected its replacement", &problems)
            let outdated = state.pendingDelete
            store.setNoteDraft("New draft", for: recordID)
            expect(outdated != nil && !state.confirmDelete(outdated, in: store)
                   && store.noteDraft(for: recordID) == "New draft"
                   && metadata.metadata(for: recordID)?.note == "Saved summary",
                   "H-20(note-delete): stale dialog erased a newer draft", &problems)
            store.setNoteDraft("Saved summary + unsaved edits", for: recordID)

            state.requestDelete(for: recordID, in: store)
            let oldVersion = state.pendingDelete
            _ = metadata.saveNote("Updated elsewhere", for: recordID)
            expect(oldVersion != nil && !state.confirmDelete(oldVersion, in: store)
                   && metadata.metadata(for: recordID)?.note == "Updated elsewhere",
                   "H-20(note-delete): stale dialog erased a newer saved note", &problems)
            _ = metadata.saveNote("Saved summary", for: recordID)

            // 3. SwiftUI dismisses first, then the captured button action encounters a write failure.
            refuseWrites = true
            state.requestDelete(for: recordID, in: store)
            let refused = state.pendingDelete
            state.confirmsDelete = false
            expect(refused != nil && !state.confirmDelete(refused, in: store) && state.pendingDelete == nil,
                   "H-20(note-delete): confirmed delete on refused write must report false", &problems)
            expect(metadata.metadata(for: recordID)?.note == "Saved summary",
                   "H-20(note-delete): refused delete must leave saved note intact", &problems)
            expect(store.noteDraft(for: recordID) == "Saved summary + unsaved edits"
                   && store.noteError(for: recordID) != nil,
                   "H-20(note-delete): refused delete must restore draft and expose error", &problems)

            // 4. Confirmed delete on writable storage deletes the note cleanly.
            refuseWrites = false
            state.requestDelete(for: recordID, in: store)
            let accepted = state.pendingDelete
            state.confirmsDelete = false
            expect(state.confirmDelete(accepted, in: store) && !state.confirmDelete(accepted, in: store),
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
                    guard retryAttempts <= 2 else { return .cancelQuit }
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

    // MARK: - Correction Round 1 Regressions (Defects #1, #4, #2, #5)

    private static func h11StepAwayRelaunchGuardsUnattendedActivation() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // 1. Core PresenceGate: restored unattended pause arms baseline and confirmation.
            do {
                let clock = TestClock(SelfTest.base)
                var gate = PresenceGate()
                gate.noteRestoredUnattendedPause(inputCount: 50, at: clock.value)
                expect(gate.isAwaitingConfirmation,
                       "H-11(gate): restored unattended pause must await confirmation", &problems)
                expect(gate.isQuietWithoutInput,
                       "H-11(gate): unmoved baseline must report isQuietWithoutInput", &problems)
                expect(gate.isQuietWithoutInput(rawIdleSeconds: 0.2, inputCount: 50, at: clock.value),
                       "H-11(gate): live check must stay quiet when baseline counter has not moved", &problems)
                expect(!gate.isQuietWithoutInput(rawIdleSeconds: 0.2, inputCount: 51, at: clock.value),
                       "H-11(gate): live check must clear once counted input increments", &problems)

                clock.advance(1)
                let tick1 = gate.observe(rawIdleSeconds: 0.2, at: clock.value, displayAwake: true,
                                         screenLocked: false, inputCount: 50)
                if case .quiet = tick1 {} else {
                    problems.append("H-11(gate): unmoved counter on tick 1 must stay quiet, got \(tick1)")
                }
                clock.advance(1)
                let phantom = gate.observe(rawIdleSeconds: 0.1, at: clock.value, displayAwake: true,
                                           screenLocked: false, inputCount: 50)
                if case .quiet = phantom {} else {
                    problems.append("H-11(gate): phantom HID reset with unmoved counter must stay quiet, got \(phantom)")
                }
                clock.advance(1)
                let synthetic = gate.observe(rawIdleSeconds: 600, at: clock.value, displayAwake: true,
                                             screenLocked: false, inputCount: 51)
                if case .quiet = synthetic {} else {
                    problems.append("H-11(gate): synthetic counter bump with stale HID idle must stay quiet, got \(synthetic)")
                }
                expect(gate.isAwaitingConfirmation,
                       "H-11(gate): gate must still await confirmation before genuine input", &problems)

                clock.advance(1)
                let human = gate.observe(rawIdleSeconds: 0.2, at: clock.value, displayAwake: true,
                                         screenLocked: false, inputCount: 52)
                if case .active = human {} else {
                    problems.append("H-11(gate): genuine human input must confirm presence, got \(human)")
                }
                expect(!gate.isAwaitingConfirmation && !gate.isQuietWithoutInput,
                       "H-11(gate): confirmed human input must clear awaiting and quiet flags", &problems)

                // Counterless baseline still requires an idle drop after the first post-relaunch sample.
                var counterless = PresenceGate()
                counterless.noteRestoredUnattendedPause(inputCount: nil, at: clock.value)
                expect(counterless.isAwaitingConfirmation,
                       "H-11(gate): counterless restored pause must await confirmation", &problems)
                clock.advance(1)
                if case .quiet = counterless.observe(rawIdleSeconds: 10, at: clock.value,
                                                     displayAwake: true, screenLocked: false, inputCount: nil) {} else {
                    problems.append("H-11(gate): counterless first sample must stay quiet")
                }
                clock.advance(1)
                if case .quiet = counterless.observe(rawIdleSeconds: 11, at: clock.value,
                                                     displayAwake: true, screenLocked: false, inputCount: nil) {} else {
                    problems.append("H-11(gate): counterless rising idle must stay quiet")
                }
                clock.advance(1)
                if case .active = counterless.observe(rawIdleSeconds: 0.2, at: clock.value,
                                                      displayAwake: true, screenLocked: false, inputCount: nil) {} else {
                    problems.append("H-11(gate): counterless genuine idle drop must confirm presence")
                }
            }

            // 2. End-to-end Step Away relaunch -> machine-generated Xcode activation -> quiet ticks -> human input.
            do {
                let suite = "fc-selftest-h11-away-machine-\(UUID().uuidString)"
                defer { MemoryDefaults.remove(named: suite) }
                guard let defaults = MemoryDefaults.suite(named: suite) else {
                    return problems + ["H-11(machine): could not create isolated preferences"]
                }
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let clock = TestClock(Beat.gridStart(for: SelfTest.base))
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                let firstEngine = SessionEngine(store: prefs,
                                                archive: SessionArchive(directory: dir, now: { clock.value }),
                                                ownBundleID: "com.test.self", schedulesDwell: false,
                                                now: { clock.value })
                firstEngine.start(workType: .deepWork, intent: "Coding")
                firstEngine.transition(on: .appActivated(bundleID: "com.microsoft.VSCode", name: "VS Code"))
                clock.advance(600)
                firstEngine.transition(on: .markedAway)

                // Relaunch 5m later while unlocked with zero human input.
                clock.advance(300)
                let restoredEngine = SessionEngine(store: prefs,
                                                   archive: SessionArchive(directory: dir, now: { clock.value }),
                                                   ownBundleID: "com.test.self", schedulesDwell: false,
                                                   now: { clock.value })
                expect(AppCoordinator.restorePersistedEngine(restoredEngine, awayAtLaunch: false),
                       "H-11(machine): relaunch should restore Step Away", &problems)
                let usage = AppUsageArchive(directory: dir, now: { clock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.test.self",
                                              idle: .disabled, now: { clock.value })
                var rawIdle: TimeInterval = 0.2
                var inputCount: UInt64 = 50
                let beatsDir = dir.appendingPathComponent("beats")
                let evidence = ActivityEvidence(
                    archive: BeatArchive(directory: beatsDir),
                    counters: InputCounters(keys: { UInt32(truncatingIfNeeded: inputCount) },
                                            clicks: { 0 }, scrolls: { 0 }))
                let restoredStore = SessionStore(
                    engine: restoredEngine,
                    schedulesTicker: true,
                    activityEvidence: evidence,
                    now: { clock.value },
                    idle: IdleMonitor(idleSeconds: { rawIdle }, inputCount: { inputCount }),
                    readDisplayAwake: { true })
                restoredStore.attach(tracker: tracker, usage: usage)
                let seeded = AppCoordinator.seedInitialLaunchState(
                    store: restoredStore,
                    engine: restoredEngine,
                    tracker: tracker,
                    screenLocked: false,
                    displayAsleep: false,
                    onBreak: restoredStore.isOnBreak,
                    isAway: restoredStore.isAway,
                    frontmost: (bundleID: "com.apple.dt.Xcode", name: "Xcode"))

                expect(!seeded && restoredStore.isAwaitingPresence,
                       "H-11(machine): Step Away relaunch must arm awaiting-presence without seeding", &problems)
                expect(restoredEngine.state == .paused(reason: .away) && restoredStore.isAway,
                       "H-11(machine): relaunch must remain in Step Away, got \(restoredEngine.state)", &problems)
                expect(tracker.currentBundleID == nil && !tracker.isObserving && !restoredStore.hasScheduledTicker,
                       "H-11(machine): tracker and ticker must stay stopped immediately after Step Away relaunch",
                       &problems)

                // Machine-generated work-app activation with zero human input must be deferred.
                let delivered = restoredStore.handleApplicationActivation(
                    bundleID: "com.apple.dt.Xcode", name: "Xcode")
                expect(!delivered,
                       "H-11(machine): machine-generated Xcode activation must be deferred during Step Away", &problems)
                expect(restoredStore.hasScheduledTicker,
                       "H-11(machine): deferred activation must start the ticker so real input can be observed",
                       &problems)
                expect(restoredEngine.state == .paused(reason: .away) && restoredStore.isAway,
                       "H-11(machine): deferred Xcode activation must not exit Step Away", &problems)

                // Run 60 quiet ticks (including phantom HID reset) with unmoved input counter.
                for step in 0..<60 {
                    rawIdle = step == 30 ? 0.1 : TimeInterval(step + 1)
                    restoredStore.runTick()
                    clock.advance(1)
                }
                tracker.flush()
                expect(restoredEngine.state == .paused(reason: .away) && restoredStore.isAway,
                       "H-11(machine): quiet ticks with zero input must keep Step Away active, got \(restoredEngine.state)",
                       &problems)
                expect(tracker.currentBundleID == nil && usage.sessions.isEmpty,
                       "H-11(machine): zero usage may accrue while Step Away holds, got \(usage.sessions)", &problems)
                let quietBeats = evidence.archive.beats(in: DateInterval(
                    start: clock.value.addingTimeInterval(-3_600),
                    end: clock.value.addingTimeInterval(3_600)))
                expect(quietBeats.isEmpty,
                       "H-11(machine): no beats may record during Step Away, got \(quietBeats.count)", &problems)

                // Genuine human input confirms presence, delivers deferred Xcode, and D5 resumes Step Away.
                inputCount = 51
                rawIdle = 0.2
                restoredStore.runTick()
                clock.advance(1)
                expect(!restoredStore.isAwaitingPresence,
                       "H-11(machine): genuine human input must confirm presence", &problems)
                expect(restoredEngine.state == .running && !restoredStore.isAway,
                       "H-11(machine): confirmed human input must deliver deferred work app and end Step Away, got \(restoredEngine.state)",
                       &problems)
                expect(restoredEngine.currentAppBundleID == "com.apple.dt.Xcode",
                       "H-11(machine): engine should attribute to Xcode, got \(String(describing: restoredEngine.currentAppBundleID))",
                       &problems)
                expect(tracker.currentBundleID == "com.apple.dt.Xcode",
                       "H-11(machine): tracker must start recording Xcode on D5 resume, got \(String(describing: tracker.currentBundleID))",
                       &problems)

                for _ in 0..<35 {
                    inputCount += 1
                    rawIdle = 0.2
                    restoredStore.runTick()
                    clock.advance(1)
                }
                tracker.flush()
                expect(usage.sessions.contains { $0.bundleID == "com.apple.dt.Xcode" && $0.seconds >= 30 },
                       "H-11(machine): post-resume usage must record Xcode, got \(usage.sessions)", &problems)
            }

            // 3. Step Away relaunch with NO machine activation: human activates neutral Finder (stays away),
            //    then switches to Xcode (D5 resumes AND tracker starts recording).
            do {
                let suite = "fc-selftest-h11-away-human-\(UUID().uuidString)"
                defer { MemoryDefaults.remove(named: suite) }
                guard let defaults = MemoryDefaults.suite(named: suite) else {
                    return problems + ["H-11(human): could not create isolated preferences"]
                }
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let clock = TestClock(Beat.gridStart(for: SelfTest.base))
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                let firstEngine = SessionEngine(store: prefs,
                                                archive: SessionArchive(directory: dir, now: { clock.value }),
                                                ownBundleID: "com.test.self", schedulesDwell: false,
                                                now: { clock.value })
                firstEngine.start(workType: .deepWork, intent: "Coding")
                firstEngine.transition(on: .appActivated(bundleID: "com.microsoft.VSCode", name: "VS Code"))
                clock.advance(600)
                firstEngine.transition(on: .markedAway)

                clock.advance(300)
                let restoredEngine = SessionEngine(store: prefs,
                                                   archive: SessionArchive(directory: dir, now: { clock.value }),
                                                   ownBundleID: "com.test.self", schedulesDwell: false,
                                                   now: { clock.value })
                _ = AppCoordinator.restorePersistedEngine(restoredEngine, awayAtLaunch: false)
                let usage = AppUsageArchive(directory: dir, now: { clock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.test.self",
                                              idle: .disabled, now: { clock.value })
                var rawIdle: TimeInterval = 120
                var inputCount: UInt64 = 100
                let restoredStore = SessionStore(
                    engine: restoredEngine,
                    schedulesTicker: false,
                    now: { clock.value },
                    idle: IdleMonitor(idleSeconds: { rawIdle }, inputCount: { inputCount }),
                    readDisplayAwake: { true })
                restoredStore.attach(tracker: tracker, usage: usage)
                _ = AppCoordinator.seedInitialLaunchState(
                    store: restoredStore,
                    engine: restoredEngine,
                    tracker: tracker,
                    screenLocked: false,
                    displayAsleep: false,
                    onBreak: restoredStore.isOnBreak,
                    isAway: restoredStore.isAway,
                    frontmost: (bundleID: "com.apple.dt.Xcode", name: "Xcode"))

                // Human returns and activates neutral Finder: confirms presence but keeps Step Away.
                inputCount = 101
                rawIdle = 0.1
                _ = restoredStore.handleApplicationActivation(bundleID: "com.apple.finder", name: "Finder")
                restoredStore.runTick()
                clock.advance(1)
                tracker.flush()
                expect(!restoredStore.isAwaitingPresence,
                       "H-11(human): real input on Finder switch should confirm presence", &problems)
                expect(restoredEngine.state == .paused(reason: .away) && restoredStore.isAway,
                       "H-11(human): neutral Finder activation must keep Step Away active", &problems)
                expect(tracker.currentBundleID == nil && usage.sessions.isEmpty,
                       "H-11(human): neutral Finder while in Step Away must record zero usage", &problems)

                // Human then switches to work app Xcode -> immediate D5 resume and tracker starts recording.
                inputCount = 102
                rawIdle = 0.1
                let delivered = restoredStore.handleApplicationActivation(
                    bundleID: "com.apple.dt.Xcode", name: "Xcode")
                expect(delivered,
                       "H-11(human): post-confirmation Xcode activation must deliver immediately", &problems)
                expect(restoredEngine.state == .running && !restoredStore.isAway,
                       "H-11(human): Xcode activation must end Step Away via D5, got \(restoredEngine.state)",
                       &problems)
                expect(tracker.currentBundleID == "com.apple.dt.Xcode",
                       "H-11(human): tracker must resume recording Xcode immediately, got \(String(describing: tracker.currentBundleID))",
                       &problems)
            }

            return problems
        }
    }

    private static func h11IdlePauseRelaunchAlignsFrontmostAttribution() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // 1. Unlocked relaunch during `.paused(.idle)` with saved app Xcode and frontmost app Safari.
            do {
                let suite = "fc-selftest-h11-idle-align-\(UUID().uuidString)"
                defer { MemoryDefaults.remove(named: suite) }
                guard let defaults = MemoryDefaults.suite(named: suite) else {
                    return problems + ["H-11(align): could not create isolated preferences"]
                }
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let clock = TestClock(Beat.gridStart(for: SelfTest.base))
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                prefs.idlePauseThreshold = 600
                let firstEngine = SessionEngine(store: prefs,
                                                archive: SessionArchive(directory: dir, now: { clock.value }),
                                                ownBundleID: "com.test.self", schedulesDwell: false,
                                                now: { clock.value })
                firstEngine.start(workType: .deepWork, intent: "Coding")
                firstEngine.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                clock.advance(600)
                firstEngine.transition(on: .idleObserved(seconds: 600))
                expect(firstEngine.state == .paused(reason: .idle),
                       "H-11(align) setup: expected idle pause, got \(firstEngine.state)", &problems)

                // Cold relaunch 2m later while Safari (different from saved Xcode) is frontmost.
                clock.advance(120)
                let restoredEngine = SessionEngine(store: prefs,
                                                   archive: SessionArchive(directory: dir, now: { clock.value }),
                                                   ownBundleID: "com.test.self", schedulesDwell: false,
                                                   now: { clock.value })
                expect(AppCoordinator.restorePersistedEngine(restoredEngine, awayAtLaunch: false),
                       "H-11(align): relaunch should restore idle pause", &problems)
                let usage = AppUsageArchive(directory: dir, now: { clock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.test.self",
                                              idle: .disabled, now: { clock.value })
                var rawIdle: TimeInterval = 120
                var inputCount: UInt64 = 50
                let beatsDir = dir.appendingPathComponent("beats")
                let evidence = ActivityEvidence(
                    archive: BeatArchive(directory: beatsDir),
                    counters: InputCounters(keys: { UInt32(truncatingIfNeeded: inputCount) },
                                            clicks: { 0 }, scrolls: { 0 }))
                let restoredStore = SessionStore(
                    engine: restoredEngine,
                    schedulesTicker: false,
                    activityEvidence: evidence,
                    now: { clock.value },
                    idle: IdleMonitor(idleSeconds: { rawIdle }, inputCount: { inputCount }),
                    readDisplayAwake: { true })
                restoredStore.attach(tracker: tracker, usage: usage)
                let seeded = AppCoordinator.seedInitialLaunchState(
                    store: restoredStore,
                    engine: restoredEngine,
                    tracker: tracker,
                    screenLocked: false,
                    displayAsleep: false,
                    onBreak: restoredStore.isOnBreak,
                    isAway: restoredStore.isAway,
                    frontmost: (bundleID: "com.apple.Safari", name: "Safari"))

                expect(!seeded && restoredStore.isAwaitingPresence,
                       "H-11(align): idle-pause relaunch must arm presence gate without seeding", &problems)
                expect(restoredEngine.state == .paused(reason: .idle)
                       && restoredEngine.currentAppBundleID == "com.apple.dt.Xcode",
                       "H-11(align): before input, engine must remain idle-paused on saved Xcode", &problems)
                expect(tracker.currentBundleID == nil,
                       "H-11(align): before input, tracker must record no usage", &problems)

                // Advance across quiet ticks (including phantom reset) with zero human input.
                for step in 0..<10 {
                    rawIdle = step == 5 ? 0.2 : TimeInterval(121 + step)
                    restoredStore.runTick()
                    clock.advance(1)
                }
                tracker.flush()
                expect(restoredEngine.state == .paused(reason: .idle)
                       && tracker.currentBundleID == nil
                       && usage.sessions.isEmpty,
                       "H-11(align): zero usage and idle pause must hold across quiet ticks", &problems)

                // Genuine human input arrives WITHOUT switching apps: engine, tracker, and beats all align to Safari.
                for _ in 0..<65 {
                    inputCount += 1
                    rawIdle = 0.2
                    restoredStore.runTick()
                    clock.advance(1)
                }
                tracker.flush()

                expect(!restoredStore.isAwaitingPresence && restoredEngine.state == .running,
                       "H-11(align): genuine human input must confirm presence and resume idle pause, got \(restoredEngine.state)",
                       &problems)
                expect(restoredEngine.currentAppBundleID == "com.apple.Safari",
                       "H-11(align): engine must attribute to frontmost Safari, got \(String(describing: restoredEngine.currentAppBundleID))",
                       &problems)
                expect(tracker.currentBundleID == "com.apple.Safari",
                       "H-11(align): tracker must attribute to Safari, got \(String(describing: tracker.currentBundleID))",
                       &problems)
                expect(!usage.sessions.isEmpty && usage.sessions.allSatisfy { $0.bundleID == "com.apple.Safari" },
                       "H-11(align): recorded usage must belong exclusively to Safari, got \(usage.sessions)",
                       &problems)
                let beats = evidence.archive.beats(in: DateInterval(
                    start: clock.value.addingTimeInterval(-3_600),
                    end: clock.value.addingTimeInterval(3_600)))
                expect(beats.count >= 2,
                       "H-11(align): expected at least 2 closed beats, got \(beats.count)", &problems)
                let firstSlices = beats.first?.slices ?? []
                expect(firstSlices.map(\.app) == ["com.apple.dt.Xcode", "com.apple.Safari"]
                       && firstSlices.map(\.seconds) == [10, 20],
                       "H-11(align): first beat must transition immediately from 10s pre-return Xcode to 20s Safari, got \(firstSlices)",
                       &problems)
                let postReturnBeats = Array(beats.dropFirst())
                expect(!postReturnBeats.isEmpty
                       && postReturnBeats.flatMap(\.slices).allSatisfy { $0.app == "com.apple.Safari" },
                       "H-11(align): BeatRecorder beats after return must attribute to Safari, got \(postReturnBeats.map(\.slices))",
                       &problems)
            }

            // 2. First-tick human input (no prior quiet ticks) produces beat 1 attributed solely to Safari.
            do {
                let suite = "fc-selftest-h11-idle-firsttick-\(UUID().uuidString)"
                defer { MemoryDefaults.remove(named: suite) }
                guard let defaults = MemoryDefaults.suite(named: suite) else {
                    return problems + ["H-11(align-first): could not create isolated preferences"]
                }
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let clock = TestClock(Beat.gridStart(for: SelfTest.base))
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                prefs.idlePauseThreshold = 600
                let firstEngine = SessionEngine(store: prefs,
                                                archive: SessionArchive(directory: dir, now: { clock.value }),
                                                ownBundleID: "com.test.self", schedulesDwell: false,
                                                now: { clock.value })
                firstEngine.start(workType: .deepWork, intent: "Coding")
                firstEngine.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                clock.advance(600)
                firstEngine.transition(on: .idleObserved(seconds: 600))
                clock.advance(120)

                let restoredEngine = SessionEngine(store: prefs,
                                                   archive: SessionArchive(directory: dir, now: { clock.value }),
                                                   ownBundleID: "com.test.self", schedulesDwell: false,
                                                   now: { clock.value })
                _ = AppCoordinator.restorePersistedEngine(restoredEngine, awayAtLaunch: false)
                let usage = AppUsageArchive(directory: dir, now: { clock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.test.self",
                                              idle: .disabled, now: { clock.value })
                var rawIdle: TimeInterval = 0.2
                var inputCount: UInt64 = 10
                let evidence = ActivityEvidence(
                    archive: BeatArchive(directory: dir.appendingPathComponent("beats")),
                    counters: InputCounters(keys: { UInt32(truncatingIfNeeded: inputCount) },
                                            clicks: { 0 }, scrolls: { 0 }))
                let restoredStore = SessionStore(
                    engine: restoredEngine,
                    schedulesTicker: false,
                    activityEvidence: evidence,
                    now: { clock.value },
                    idle: IdleMonitor(idleSeconds: { rawIdle }, inputCount: { inputCount }),
                    readDisplayAwake: { true })
                restoredStore.attach(tracker: tracker, usage: usage)
                _ = AppCoordinator.seedInitialLaunchState(
                    store: restoredStore,
                    engine: restoredEngine,
                    tracker: tracker,
                    screenLocked: false,
                    displayAsleep: false,
                    onBreak: restoredStore.isOnBreak,
                    isAway: restoredStore.isAway,
                    frontmost: (bundleID: "com.apple.Safari", name: "Safari"))

                for _ in 0..<31 {
                    inputCount += 1
                    rawIdle = 0.2
                    restoredStore.runTick()
                    clock.advance(1)
                }
                let beats = evidence.archive.beats(in: DateInterval(
                    start: clock.value.addingTimeInterval(-3_600),
                    end: clock.value.addingTimeInterval(3_600)))
                expect(beats.count == 1
                       && beats[0].slices.allSatisfy { $0.app == "com.apple.Safari" },
                       "H-11(align-first): first beat on immediate human return must be Safari only, got \(beats.map(\.slices))",
                       &problems)
            }

            return problems
        }
    }

    private static func h13ShortPostWithdrawalDoesNotFoldIntoRevokedSite() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let chrome = SiteSignalWiringChecks.chrome
            let safari = SiteSignalChecks.safari

            // 1. BeatRecorder Core: clearOpenSite at seconds 26, 27, 28, 29 of a 30s .video beat
            //    keeps post-withdrawal seconds as `site: nil` instead of folding back into .video.
            for cutSecond in [26, 27, 28, 29] {
                let rig = BeatRecorderChecks.Rig()
                rig.activate(chrome)
                rig.tick(1)
                rig.recorder.site(.video, app: chrome, requestedAt: rig.at(0),
                                  at: rig.clock.value, counters: rig.counts, idleSeconds: rig.idle)
                rig.tick(cutSecond - 1)
                rig.recorder.clearOpenSite(at: rig.clock.value, counters: rig.counts, idleSeconds: rig.idle)
                rig.tick(30 - cutSecond + 1)
                let slices = rig.beats.first?.slices ?? []
                let expected = [
                    BeatSlice(app: chrome, seconds: cutSecond, keys: 0, clicks: 0, scrolls: 0, site: .video),
                    BeatSlice(app: chrome, seconds: 30 - cutSecond, keys: 0, clicks: 0, scrolls: 0, site: nil),
                ]
                expect(slices == expected,
                       "H-13(fold @\(cutSecond)s): expected \(expected), got \(slices)", &problems)
                expect(slices.allSatisfy { $0.seconds > 0 },
                       "H-13(fold @\(cutSecond)s): must not emit 0s BeatSlice", &problems)
            }

            // 2. BeatRecorder Core: clearOpenSite and site(nil, ...) 1-3s before stop(at:) preserve nil site,
            //    0s trailing post-clear slice is never emitted, leading nil boundary never folds forward,
            //    and ordinary <=4s app-switch flicks still fold as before.
            do {
                let stopRig = BeatRecorderChecks.Rig()
                stopRig.activate(chrome)
                stopRig.tick(1)
                stopRig.recorder.site(.video, app: chrome, requestedAt: stopRig.at(0),
                                      at: stopRig.clock.value, counters: stopRig.counts, idleSeconds: stopRig.idle)
                stopRig.tick(14) // at +15s
                stopRig.recorder.clearOpenSite(at: stopRig.clock.value, counters: stopRig.counts,
                                               idleSeconds: stopRig.idle)
                stopRig.tick(2) // at +17s
                let partial = stopRig.recorder.stop(at: stopRig.clock.value, counters: stopRig.counts,
                                                    idleSeconds: stopRig.idle)
                expect(partial?.slices == [
                    BeatSlice(app: chrome, seconds: 15, keys: 0, clicks: 0, scrolls: 0, site: .video),
                    BeatSlice(app: chrome, seconds: 2, keys: 0, clicks: 0, scrolls: 0, site: nil),
                ], "H-13(stop-clear): 2s before stop must preserve nil site, got \(String(describing: partial?.slices))",
                   &problems)

                let siteNilRig = BeatRecorderChecks.Rig()
                siteNilRig.activate(chrome)
                siteNilRig.tick(1)
                siteNilRig.recorder.site(.video, app: chrome, requestedAt: siteNilRig.at(0),
                                         at: siteNilRig.clock.value, counters: siteNilRig.counts,
                                         idleSeconds: siteNilRig.idle)
                siteNilRig.tick(14) // at +15s
                siteNilRig.recorder.site(nil, app: chrome, requestedAt: siteNilRig.at(15),
                                         at: siteNilRig.clock.value, counters: siteNilRig.counts,
                                         idleSeconds: siteNilRig.idle)
                siteNilRig.tick(3) // at +18s
                let partialNil = siteNilRig.recorder.stop(at: siteNilRig.clock.value, counters: siteNilRig.counts,
                                                          idleSeconds: siteNilRig.idle)
                expect(partialNil?.slices == [
                    BeatSlice(app: chrome, seconds: 15, keys: 0, clicks: 0, scrolls: 0, site: .video),
                    BeatSlice(app: chrome, seconds: 3, keys: 0, clicks: 0, scrolls: 0, site: nil),
                ], "H-13(stop-site-nil): 3s site(nil) before stop must preserve nil site, got \(String(describing: partialNil?.slices))",
                   &problems)

                // Zero-second trailing boundary slice (29.8s rounds to 30s) must never emit a 0s BeatSlice.
                let zeroRig = BeatRecorderChecks.Rig()
                zeroRig.activate(chrome)
                zeroRig.tick(1)
                zeroRig.recorder.site(.video, app: chrome, requestedAt: zeroRig.at(0),
                                      at: zeroRig.clock.value, counters: zeroRig.counts, idleSeconds: zeroRig.idle)
                zeroRig.tick(28) // clock is +29s
                zeroRig.clock.value = zeroRig.at(29.8)
                zeroRig.recorder.clearOpenSite(at: zeroRig.clock.value, counters: zeroRig.counts,
                                               idleSeconds: zeroRig.idle)
                zeroRig.clock.value = zeroRig.at(30.0)
                zeroRig.tick(1)
                expect(zeroRig.beats.first?.slices == [
                    BeatSlice(app: chrome, seconds: 30, keys: 0, clicks: 0, scrolls: 0, site: .video),
                ], "H-13(0s-clear): 0s trailing clear slice must not emit a 0s slice, got \(String(describing: zeroRig.beats.first?.slices))",
                   &problems)

                // Leading cleared boundary (3s nil) must never fold forward into a following non-nil site.
                let leadRig = BeatRecorderChecks.Rig()
                leadRig.activate(chrome)
                leadRig.tick(1) // +0s opened, clock +1s
                leadRig.recorder.site(.video, app: chrome, requestedAt: leadRig.at(0),
                                      at: leadRig.clock.value, counters: leadRig.counts, idleSeconds: leadRig.idle)
                leadRig.recorder.clearOpenSite(at: leadRig.at(0), counters: leadRig.counts, idleSeconds: leadRig.idle)
                leadRig.tick(2) // +3s
                leadRig.recorder.site(.documentation, app: chrome, requestedAt: leadRig.at(3),
                                      at: leadRig.clock.value, counters: leadRig.counts, idleSeconds: leadRig.idle)
                leadRig.tick(28) // closes at +30s
                expect(leadRig.beats.first?.slices == [
                    BeatSlice(app: chrome, seconds: 3, keys: 0, clicks: 0, scrolls: 0, site: nil),
                    BeatSlice(app: chrome, seconds: 27, keys: 0, clicks: 0, scrolls: 0, site: .documentation),
                ], "H-13(leading-clear): leading nil boundary must not fold forward into .documentation, got \(String(describing: leadRig.beats.first?.slices))",
                   &problems)

                // Ordinary <=4s app-switch flick still folds into its neighbour unchanged.
                let flickRig = BeatRecorderChecks.Rig()
                flickRig.activate(chrome)
                flickRig.tick(1)
                flickRig.recorder.site(.video, app: chrome, requestedAt: flickRig.at(0),
                                       at: flickRig.clock.value, counters: flickRig.counts,
                                       idleSeconds: flickRig.idle)
                flickRig.tick(11) // +12s
                flickRig.activate("com.apple.finder")
                flickRig.tick(3) // +15s
                flickRig.activate(chrome)
                flickRig.recorder.site(.video, app: chrome, requestedAt: flickRig.at(15),
                                       at: flickRig.clock.value, counters: flickRig.counts,
                                       idleSeconds: flickRig.idle)
                flickRig.tick(16) // closes at +30s
                expect(flickRig.beats.first?.slices == [
                    BeatSlice(app: chrome, seconds: 30, keys: 0, clicks: 0, scrolls: 0, site: .video),
                ], "H-13(ordinary-flick): ordinary 3s app flick must still fold into neighbour, got \(String(describing: flickRig.beats.first?.slices))",
                   &problems)
            }

            // 3. End-to-end Store: startBreak at second 27 of a 30s .video beat keeps 3s nil slice.
            do {
                guard let rig = ActivityEvidenceStoreChecks.rig(session: true, sessionAge: 1_200) else {
                    return problems + ["H-13(late-break): could not create isolated rig"]
                }
                let w = SiteSignalWiringChecks.Wiring(rig, consented: true)
                defer { w.close() }
                w.fake.answer = SiteSignalWiringChecks.video
                w.r.run(3)
                w.r.activate(chrome)
                w.r.run(24) // clock is now +27s (3s before beat edge)
                w.r.store.startBreak(length: 300)
                expect(w.r.store.isOnBreak,
                       "H-13(late-break) setup: break should start at second 27", &problems)
                w.r.run(4) // ticks at +27, +28, +29, +30 (closes beat 0)
                let slices = w.r.beats.first?.slices ?? []
                expect(slices.map(\.site) == [.video, nil]
                       && slices.map(\.seconds) == [27, 3],
                       "H-13(late-break): break at 27s must keep [27s .video, 3s nil], got \(slices)", &problems)
            }

            // 4. End-to-end Store + SiteSignalModel: removing Chrome at second 28 triggers
            //    onSignalConfigurationChanged -> clearOpenSiteSignal and keeps 2s nil slice.
            do {
                guard let rig = ActivityEvidenceStoreChecks.rig(session: true, sessionAge: 1_200) else {
                    return problems + ["H-13(browser-remove): could not create isolated rig"]
                }
                let w = SiteSignalWiringChecks.Wiring(rig, consented: true)
                defer { w.close() }
                w.settings.turnOn(apps: [chrome, safari])
                let model = SiteSignalModel(
                    settings: w.settings,
                    gateOn: true,
                    isTrusted: { true },
                    promptForTrust: {},
                    open: { _ in },
                    webLinkApps: { [(chrome, "Chrome"), (safari, "Safari")] })
                model.onSignalConfigurationChanged = { w.r.store.clearOpenSiteSignal(at: w.r.clock.value) }

                w.fake.answer = SiteSignalWiringChecks.video
                w.r.run(3)
                w.r.activate(chrome)
                w.r.run(25) // clock is now +28s (2s before beat edge)
                expect(w.r.evidence.recorder.openSite == .video,
                       "H-13(browser-remove) setup: expected openSite == .video", &problems)

                model.changeApps()
                model.setTicked(chrome, false)
                model.confirmApps()
                expect(w.r.evidence.recorder.openSite == nil,
                       "H-13(browser-remove): removing Chrome via SiteSignalModel must clear openSite immediately",
                       &problems)

                w.r.run(3) // ticks at +28, +29, +30 (closes beat 0)
                let firstSlices = w.r.beats.first?.slices ?? []
                expect(firstSlices.map(\.site) == [.video, nil]
                       && firstSlices.map(\.seconds) == [28, 2],
                       "H-13(browser-remove): removing Chrome at 28s must keep [28s .video, 2s nil], got \(firstSlices)",
                       &problems)

                let askedAfterRemove = w.fake.asked.count
                w.r.run(31) // closes beat 1
                expect(w.fake.asked.count == askedAfterRemove,
                       "H-13(browser-remove): removed browser must not be read on subsequent beat edges",
                       &problems)
                expect(w.r.beats.dropFirst().flatMap(\.slices).allSatisfy { $0.site == nil },
                       "H-13(browser-remove): subsequent beats must stay site == nil", &problems)
            }

            return problems
        }
    }

    private static func h13ClearOpenSiteSignalPreservesTimeoutBreaker() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let chrome = SiteSignalChecks.chrome
            let safari = SiteSignalChecks.safari
            let chromePID = SiteSignalChecks.chromePID
            let safariPID: pid_t = 4243

            // 1. Unit check on SiteSignalReader.cancelPending() vs reset().
            do {
                let rig = SiteSignalChecks.Rig("cancel-pending-breaker")
                defer { rig.close() }
                rig.settings.turnOn(apps: [chrome, safari])
                rig.frontApps[safariPID] = safari
                rig.fake.answer = .timedOut

                expect(rig.reader.request(app: chrome, pid: chromePID, at: SelfTest.base),
                       "H-13(breaker-unit): first Chrome request should run", &problems)
                expect(rig.reader.request(app: chrome, pid: chromePID, at: SelfTest.base.addingTimeInterval(30)),
                       "H-13(breaker-unit): second Chrome request should run", &problems)
                expect(!rig.reader.request(app: chrome, pid: chromePID, at: SelfTest.base.addingTimeInterval(60)),
                       "H-13(breaker-unit): third Chrome request must be skipped by breaker", &problems)
                expect(rig.fake.asked == [chromePID, chromePID],
                       "H-13(breaker-unit): expected exactly 2 Chrome reads, got \(rig.fake.asked)", &problems)

                // Queue a deferred Safari read, then cancelPending() — cancels pending job without resetting Chrome's breaker.
                rig.deferred = []
                rig.fake.answer = SiteSignalWiringChecks.video
                expect(rig.reader.request(app: safari, pid: safariPID, at: SelfTest.base.addingTimeInterval(65)),
                       "H-13(breaker-unit): Safari read should queue", &problems)
                rig.reader.cancelPending()
                rig.runDeferred()
                expect(rig.fake.asked == [chromePID, chromePID],
                       "H-13(breaker-unit): cancelPending must drop pending Safari job without calling reader",
                       &problems)
                expect(!rig.reader.request(app: chrome, pid: chromePID, at: SelfTest.base.addingTimeInterval(70)),
                       "H-13(breaker-unit): cancelPending must NOT reset Chrome's tripped timeout breaker",
                       &problems)

                // Safari (untripped) still reads normally after cancelPending().
                rig.deferred = nil
                expect(rig.reader.request(app: safari, pid: safariPID, at: SelfTest.base.addingTimeInterval(75)),
                       "H-13(breaker-unit): untripped Safari should still read after cancelPending", &problems)
                expect(rig.fake.asked == [chromePID, chromePID, safariPID],
                       "H-13(breaker-unit): Safari read should execute normally, got \(rig.fake.asked)", &problems)

                // Full reset() clears Chrome's breaker for a new recording.
                rig.reader.reset()
                expect(rig.reader.request(app: chrome, pid: chromePID, at: SelfTest.base.addingTimeInterval(90)),
                       "H-13(breaker-unit): reset() must still clear Chrome's breaker on new recording", &problems)
            }

            // 2. End-to-end Store: 2 timeouts -> startBreak + clearOpenSiteSignal -> endBreak ->
            //    Chrome remains skipped until recording resets on stop + new session.
            do {
                guard let rig = ActivityEvidenceStoreChecks.rig(session: true, sessionAge: 1_200) else {
                    return problems + ["H-13(breaker-store): could not create isolated rig"]
                }
                let w = SiteSignalWiringChecks.Wiring(rig, consented: true)
                defer { w.close() }
                w.fake.answer = .timedOut
                w.r.front.value = (chrome, "Chrome")
                w.r.activate(chrome)
                w.r.run(61)
                expect(w.fake.asked.count == 2,
                       "H-13(breaker-store) setup: two timeouts must trip breaker, got \(w.fake.asked.count)",
                       &problems)

                // Start a break and also invoke clearOpenSiteSignal explicitly.
                w.r.store.startBreak(length: 300)
                expect(w.r.store.isOnBreak,
                       "H-13(breaker-store) setup: break should be active", &problems)
                w.r.store.clearOpenSiteSignal(at: w.r.clock.value)
                w.r.run(5)

                // End the break: Chrome is frontmost again, and its breaker must STILL skip it.
                w.r.store.endBreak()
                expect(!w.r.store.isOnBreak,
                       "H-13(breaker-store) setup: break should end before post-break reads", &problems)
                w.r.run(61)
                expect(w.fake.asked.count == 2,
                       "H-13(breaker-store): startBreak/clearOpenSiteSignal must NOT reset breaker across break, got \(w.fake.asked.count)",
                       &problems)

                // Ending the recording (stop) and starting a fresh session resets the breaker.
                w.r.store.stop()
                w.r.run(2)
                w.r.engine.start(workType: .deepWork, intent: "Next")
                w.r.activate(chrome)
                w.r.run(2)
                expect(w.fake.asked.count == 3,
                       "H-13(breaker-store): new recording after stop must reset breaker, got \(w.fake.asked.count)",
                       &problems)
            }

            return problems
        }
    }

    // MARK: - H-20 Correction Round 1 (Defects #3 and #6)

    private static func h20UsageWriteFailureGuardsInteractiveQuit() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h20-usage-quit-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["H-20(usage-quit): could not create isolated preferences"]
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

            let journalURL = dir.appendingPathComponent("app-usage-journal.jsonl")
            func blockUsageJournal() {
                try? FileManager.default.removeItem(at: journalURL)
                try? FileManager.default.createDirectory(at: journalURL, withIntermediateDirectories: true)
            }
            func unblockUsageJournal() {
                try? FileManager.default.removeItem(at: journalURL)
            }

            // 1. Pending close in `.pendingPersistence` fails flush -> interactive quit prompts instead of dropping usage.
            tracker.appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode")
            clock.advance(60)
            blockUsageJournal()
            tracker.appActivated(bundleID: "com.apple.Safari", name: "Safari")
            clock.advance(45)
            expect(tracker.hasPendingCloses && usage.sessions.isEmpty,
                   "H-20(usage-quit) setup: blocked journal should leave pending close unpersisted", &problems)
            expect(!tracker.flush(),
                   "H-20(usage-quit): flush() must return false when pending close write fails", &problems)

            var pendingFailure: QuitNoteSaveFailure?
            let pendingCancelReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { failure in
                    pendingFailure = failure
                    return .cancelQuit
                })
            expect(pendingCancelReply == .terminateCancel,
                   "H-20(usage-quit): Cancel Quit on pending-close failure must return .terminateCancel", &problems)
            expect(pendingFailure == QuitNoteSaveFailure(failedCount: 0, firstError: nil, usageSaveFailed: true),
                   "H-20(usage-quit): pending-close failure summary mismatch, got \(String(describing: pendingFailure))",
                   &problems)
            expect(tracker.hasPendingCloses && tracker.currentBundleID == "com.apple.Safari"
                   && tracker.unpersistedSeconds() >= 105 && usage.sessions.isEmpty,
                   "H-20(usage-quit): Cancel Quit must keep pending closes and live stretch intact", &problems)
            if let pendingFailure {
                let copy = QuitTerminationGuard.alertCopy(for: pendingFailure)
                expect(copy.title.contains("app usage") && !copy.title.contains("0 session"),
                       "H-20(usage-quit): usage-only alert copy should name app usage cleanly, got \(copy)", &problems)
            }

            // Retry while blocked re-prompts; unblocking lets both pending close + active stretch persist.
            var usageRetryAttempts = 0
            let pendingRetryReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { _ in
                    usageRetryAttempts += 1
                    guard usageRetryAttempts <= 2 else { return .cancelQuit }
                    if usageRetryAttempts == 2 { unblockUsageJournal() }
                    return .retrySave
                })
            expect(pendingRetryReply == .terminateNow && usageRetryAttempts == 2,
                   "H-20(usage-quit): Retry must keep prompting until usage flush succeeds (attempts: \(usageRetryAttempts))",
                   &problems)
            let persistedAfterRetry = Set(usage.sessions.map(\.bundleID))
            expect(!tracker.hasPendingCloses
                   && persistedAfterRetry.contains("com.apple.dt.Xcode")
                   && persistedAfterRetry.contains("com.apple.Safari"),
                   "H-20(usage-quit): successful Retry must persist both pending close and active stretch, got \(persistedAfterRetry)",
                   &problems)

            // 2. Active stretch >= 5s failing checkpoint (no pending close yet) also guards interactive quit.
            blockUsageJournal()
            clock.advance(30)
            expect(!tracker.hasPendingCloses && !tracker.flush(),
                   "H-20(usage-quit): active stretch checkpoint failure must return false from flush()", &problems)
            var activeFailure: QuitNoteSaveFailure?
            let activeCancelReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { failure in
                    activeFailure = failure
                    return .cancelQuit
                })
            expect(activeCancelReply == .terminateCancel
                   && activeFailure?.usageSaveFailed == true
                   && activeFailure?.failedCount == 0,
                   "H-20(usage-quit): active checkpoint failure must prompt and cancel cleanly, got \(String(describing: activeFailure))",
                   &problems)
            expect(tracker.currentBundleID == "com.apple.Safari" && tracker.unpersistedSeconds() >= 30,
                   "H-20(usage-quit): Cancel Quit on active checkpoint failure must preserve live unpersisted tail", &problems)

            // Non-interactive and system quits still bypass modal prompts when usage fails.
            var nonInteractivePrompted = false
            let headlessReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: false,
                prompt: { _ in nonInteractivePrompted = true; return .cancelQuit })
            expect(headlessReply == .terminateNow && !nonInteractivePrompted,
                   "H-20(usage-quit): non-interactive quit must never block on usage failure", &problems)

            let activeQuitAnywayReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { _ in .quitAnyway })
            expect(activeQuitAnywayReply == .terminateNow,
                   "H-20(usage-quit): Quit Anyway on usage failure must return .terminateNow", &problems)

            // 3. Combined note + usage failure requires BOTH to succeed on Retry.
            refuseNotes = true
            let combinedNoteID = UUID()
            store.beginNoteEditing(for: combinedNoteID)
            store.setNoteDraft("Combined quit protection note", for: combinedNoteID)
            var combinedFailures: [QuitNoteSaveFailure] = []
            let combinedReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { failure in
                    combinedFailures.append(failure)
                    guard combinedFailures.count <= 2 else { return .cancelQuit }
                    if combinedFailures.count == 1 {
                        // First retry fixes notes only; usage is still blocked so quit must still wait.
                        refuseNotes = false
                    } else {
                        // Second retry fixes usage too so both succeed.
                        unblockUsageJournal()
                    }
                    return .retrySave
                })
            expect(combinedReply == .terminateNow && combinedFailures.count == 2,
                   "H-20(usage-quit): Retry must require BOTH notes and usage to succeed, observed \(combinedFailures)",
                   &problems)
            expect(combinedFailures.first == QuitNoteSaveFailure(failedCount: 1,
                                                                 firstError: "Read-only volume.",
                                                                 usageSaveFailed: true),
                   "H-20(usage-quit): first prompt should report both note and usage failure, got \(String(describing: combinedFailures.first))",
                   &problems)
            expect(combinedFailures.last == QuitNoteSaveFailure(failedCount: 0,
                                                                firstError: nil,
                                                                usageSaveFailed: true),
                   "H-20(usage-quit): after notes recover, second prompt should report usage-only failure, got \(String(describing: combinedFailures.last))",
                   &problems)
            if let bothFailure = combinedFailures.first {
                let bothCopy = QuitTerminationGuard.alertCopy(for: bothFailure)
                expect(bothCopy.title.contains("session note") && bothCopy.title.contains("app usage")
                       && bothCopy.message.contains("Read-only volume."),
                       "H-20(usage-quit): combined alert copy should name both notes and usage, got \(bothCopy)", &problems)
            }
            expect(metadata.metadata(for: combinedNoteID)?.note == "Combined quit protection note"
                   && tracker.unpersistedSeconds() == 0,
                   "H-20(usage-quit): final combined Retry must persist both note and active usage", &problems)

            // 4. Read-only archive: sub-5s unsaved noise does not fail quit, while >= 5s real usage does.
            do {
                struct FutureEnvelope: Codable {
                    let metadata: AppUsageMetadata
                    let sessions: [AppUsageSession]
                }
                let roDir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: roDir) }
                try? FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
                let roFile = roDir.appendingPathComponent("app-usage.json")
                let roData = (try? JSONEncoder().encode(FutureEnvelope(
                    metadata: AppUsageMetadata(schemaVersion: 99, accurateFrom: clock.value),
                    sessions: []))) ?? Data()
                try? roData.write(to: roFile)

                let roArchive = AppUsageArchive(directory: roDir, now: { clock.value })
                let roTracker = AppUsageTracker(archive: roArchive, ownBundleID: "com.test.self",
                                                idle: .disabled, now: { clock.value })
                expect(roArchive.isReadOnly && roTracker.isArchiveReadOnly && roTracker.flush(),
                       "H-20(usage-quit): stopped tracker on read-only archive should flush cleanly", &problems)

                roTracker.appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode")
                clock.advance(2)
                var noisePrompted = false
                let noiseReply = store.prepareForTermination(
                    quit: nil,
                    tracker: roTracker,
                    isInteractive: true,
                    prompt: { _ in noisePrompted = true; return .cancelQuit })
                expect(roTracker.flush() && noiseReply == .terminateNow && !noisePrompted,
                       "H-20(usage-quit): < 5s unsaved noise on read-only archive must not falsely block quit", &problems)

                // Switching away from a < 5s never-persisted stretch on a read-only archive
                // must not queue a pending close that falsely blocks quit.
                roTracker.appActivated(bundleID: "com.apple.Safari", name: "Safari")
                clock.advance(2)
                var switchNoisePrompted = false
                let switchNoiseReply = store.prepareForTermination(
                    quit: nil,
                    tracker: roTracker,
                    isInteractive: true,
                    prompt: { _ in switchNoisePrompted = true; return .cancelQuit })
                expect(!roTracker.hasPendingCloses && roTracker.flush()
                       && switchNoiseReply == .terminateNow && !switchNoisePrompted,
                       "H-20(usage-quit): switched-away < 5s stretch on read-only archive must not queue pending close or block quit",
                       &problems)

                clock.advance(10)
                var roFailure: QuitNoteSaveFailure?
                let roReply = store.prepareForTermination(
                    quit: nil,
                    tracker: roTracker,
                    isInteractive: true,
                    prompt: { failure in
                        roFailure = failure
                        return .cancelQuit
                    })
                expect(!roTracker.flush() && roReply == .terminateCancel,
                       "H-20(usage-quit): >= 5s usage on read-only archive must fail flush and guard quit", &problems)
                expect(roFailure?.usageSaveFailed == true && roFailure?.failedCount == 0
                       && roFailure?.firstError?.contains("read-only") == true,
                       "H-20(usage-quit): read-only usage failure should surface read-only reason, got \(String(describing: roFailure))",
                       &problems)
            }

            return problems
        }
    }

    private static func h20QuitIgnoresStaleNoteErrorsAndHonoursPowerOffFallback() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h20-stale-poweroff-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["H-20(stale-poweroff): could not create isolated preferences"]
            }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            let archive = SessionArchive(directory: dir, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test.self",
                                       schedulesDwell: false, now: { clock.value })
            var noteWriteError: String? = nil
            let metadata = SessionMetadataArchive(
                directory: dir,
                writeOverride: { _ in noteWriteError })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     metadataArchive: metadata, now: { clock.value })

            let usage = AppUsageArchive(directory: dir, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.test.self",
                                          idle: .disabled, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            // 1. Defect #6A: Stale earlier errors on reverted or blank drafts must never leak into quit alerts.
            let staleID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
            let blankID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
            let activeID = UUID(uuidString: "ffffffff-ffff-ffff-ffff-ffffffffffff")!

            _ = metadata.saveNote("Original A", for: staleID)
            _ = metadata.saveNote("Original B", for: blankID)

            // Cause earlier failures on both low-sorting UUIDs, then revert one and blank the other.
            noteWriteError = "Stale earlier disk error."
            store.beginNoteEditing(for: staleID)
            store.setNoteDraft("Unsaved edit A", for: staleID)
            expect(!store.saveNote(for: staleID),
                   "H-20(stale) setup: staleID initial save should fail", &problems)
            store.setNoteDraft("Original A", for: staleID)

            store.beginNoteEditing(for: blankID)
            store.setNoteDraft("Unsaved edit B", for: blankID)
            expect(!store.saveNote(for: blankID),
                   "H-20(stale) setup: blankID initial save should fail", &problems)
            store.setNoteDraft("   ", for: blankID)
            expect(store.noteError(for: staleID) == "Stale earlier disk error."
                   && store.noteError(for: blankID) == "Stale earlier disk error.",
                   "H-20(stale) setup: stale errors should remain present on store before quit", &problems)

            // 1a. With no dirty non-blank drafts remaining, quit succeeds cleanly without prompting.
            var cleanPrompted = false
            let cleanReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { _ in cleanPrompted = true; return .cancelQuit })
            expect(cleanReply == .terminateNow && !cleanPrompted,
                   "H-20(stale): reverted and blank drafts with stale errors must not trigger quit alert", &problems)

            // 1b. When a different dirty note fails during quit, only that note and its error are reported.
            noteWriteError = "Current read-only failure."
            store.beginNoteEditing(for: activeID)
            store.setNoteDraft("Fresh unsaved note", for: activeID)
            var currentFailure: QuitNoteSaveFailure?
            let currentReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { failure in
                    currentFailure = failure
                    return .cancelQuit
                })
            expect(currentReply == .terminateCancel,
                   "H-20(stale): failing active note must prompt and cancel cleanly", &problems)
            expect(currentFailure == QuitNoteSaveFailure(failedCount: 1,
                                                         firstError: "Current read-only failure.",
                                                         usageSaveFailed: false),
                   "H-20(stale): alert must report only the 1 note failing in this quit pass (not stale errors), got \(String(describing: currentFailure))",
                   &problems)

            // 1c. When usage fails while only stale note errors exist, alert must report usage-only failure.
            expect(store.cancelNoteEditing(for: activeID, discardingChanges: true),
                   "H-20(stale) setup: cancelling activeID draft should succeed", &problems)
            let journalURL = dir.appendingPathComponent("app-usage-journal.jsonl")
            try? FileManager.default.removeItem(at: journalURL)
            try? FileManager.default.createDirectory(at: journalURL, withIntermediateDirectories: true)
            tracker.appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode")
            clock.advance(30)
            var usageOnlyFailure: QuitNoteSaveFailure?
            let usageOnlyReply = store.prepareForTermination(
                quit: nil,
                tracker: tracker,
                isInteractive: true,
                prompt: { failure in
                    usageOnlyFailure = failure
                    return .cancelQuit
                })
            expect(usageOnlyReply == .terminateCancel
                   && usageOnlyFailure == QuitNoteSaveFailure(failedCount: 0,
                                                              firstError: nil,
                                                              usageSaveFailed: true),
                   "H-20(stale): stale note errors must not leak into usage-only quit failure, got \(String(describing: usageOnlyFailure))",
                   &problems)

            // 2. Defect #6B: `willPowerOffNotification` fallback suppresses interactive quit prompts within grace.
            let base = SelfTest.base
            expect(!QuitTerminationGuard.isPowerOffAnnounced(since: nil, at: base),
                   "H-20(powerOff): nil announcement must be false", &problems)
            expect(QuitTerminationGuard.isPowerOffAnnounced(since: base, at: base)
                   && QuitTerminationGuard.isPowerOffAnnounced(since: base,
                                                               at: base.addingTimeInterval(MachineEventRecorder.powerOffGrace)),
                   "H-20(powerOff): announcement within powerOffGrace must be true", &problems)
            expect(!QuitTerminationGuard.isPowerOffAnnounced(since: base,
                                                             at: base.addingTimeInterval(MachineEventRecorder.powerOffGrace + 1)),
                   "H-20(powerOff): expired announcement past powerOffGrace must be false", &problems)
            expect(!QuitTerminationGuard.isPowerOffAnnounced(since: base,
                                                             at: base.addingTimeInterval(-5)),
                   "H-20(powerOff): backwards wall-clock step must not treat future announcement as active", &problems)

            expect(!QuitTerminationGuard.isSystemQuit(nil, powerOffAnnounced: false)
                   && QuitTerminationGuard.isSystemQuit(nil, powerOffAnnounced: true),
                   "H-20(powerOff): nil quit with powerOffAnnounced must classify as system quit", &problems)
            let systemSettingsQuit = MachineEventRecorder.QuitRequest(
                reason: OSType(kAEReallyLogOut),
                sender: "com.apple.systempreferences",
                senderName: "System Settings")
            expect(!QuitTerminationGuard.isSystemQuit(systemSettingsQuit, powerOffAnnounced: true),
                   "H-20(powerOff): System Settings Quit & Reopen must still classify as app quit, not power-off", &problems)

            // Re-arm a failing dirty note alongside the failing usage journal and verify powerOffAnnounced bypasses alert.
            store.beginNoteEditing(for: activeID)
            store.setNoteDraft("Unsaved during power-off", for: activeID)
            var powerOffPrompted = false
            let powerOffReply = store.prepareForTermination(
                quit: nil,
                powerOffAnnounced: true,
                tracker: tracker,
                isInteractive: true,
                prompt: { _ in powerOffPrompted = true; return .cancelQuit })
            expect(powerOffReply == .terminateNow && !powerOffPrompted,
                   "H-20(powerOff): active willPowerOffNotification fallback must never block with a modal alert", &problems)

            var interactivePrompted = false
            let interactiveReply = store.prepareForTermination(
                quit: nil,
                powerOffAnnounced: false,
                tracker: tracker,
                isInteractive: true,
                prompt: { _ in interactivePrompted = true; return .cancelQuit })
            expect(interactiveReply == .terminateCancel && interactivePrompted,
                   "H-20(powerOff): without powerOffAnnounced, interactive quit must still prompt and allow Cancel Quit", &problems)

            try? FileManager.default.removeItem(at: journalURL)
            return problems
        }
    }

    // MARK: - Correction Round 2 Regressions (Defects A, B, and Adjacent C-01)

    private static func h13PostWithdrawalNilSiteNeverFoldsIntoEarlierSite() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let chrome = SiteSignalWiringChecks.chrome
            let finder = "com.apple.finder"
            let notes = "com.apple.Notes"
            let xcode = "com.apple.dt.Xcode"

            // 1. BeatRecorder Core: Chrome .video 0..26s -> Finder at 26s (openSite == nil) ->
            //    clearOpenSite at 26s, 27s, and 29s -> zero post-withdrawal seconds fold into .video.
            for (clearAt, expectedChrome, expectedFinder) in [
                (26, 26, 4),
                (27, 27, 3),
                (29, 29, 1),
            ] {
                let rig = BeatRecorderChecks.Rig()
                rig.activate(chrome)
                rig.tick(1)
                rig.recorder.site(.video, app: chrome, requestedAt: rig.at(0),
                                  at: rig.clock.value, counters: rig.counts, idleSeconds: rig.idle)
                rig.tick(25) // clock is +26s
                rig.activate(finder)
                expect(rig.recorder.openSite == nil,
                       "H-13(nil-open @\(clearAt)s) setup: Finder activation must make openSite nil", &problems)
                if clearAt > 26 { rig.tick(clearAt - 26) }
                rig.recorder.clearOpenSite(at: rig.clock.value, counters: rig.counts, idleSeconds: rig.idle)
                rig.tick(30 - clearAt + 1)
                let slices = rig.beats.first?.slices ?? []
                let expected = [
                    BeatSlice(app: chrome, seconds: expectedChrome, keys: 0, clicks: 0, scrolls: 0, site: .video),
                    BeatSlice(app: finder, seconds: expectedFinder, keys: 0, clicks: 0, scrolls: 0, site: nil),
                ]
                expect(slices == expected,
                       "H-13(nil-open @\(clearAt)s): expected \(expected), got \(slices)", &problems)
            }

            // 2. BeatRecorder Core: clearOpenSite while openSite == nil immediately before stop(at:),
            //    and 0s app switch right after clearOpenSite preserves the boundary.
            do {
                let stopRig = BeatRecorderChecks.Rig()
                stopRig.activate(chrome)
                stopRig.tick(1)
                stopRig.recorder.site(.video, app: chrome, requestedAt: stopRig.at(0),
                                      at: stopRig.clock.value, counters: stopRig.counts, idleSeconds: stopRig.idle)
                stopRig.tick(19) // +20s
                stopRig.activate(finder)
                stopRig.tick(1) // +21s
                stopRig.recorder.clearOpenSite(at: stopRig.clock.value, counters: stopRig.counts,
                                               idleSeconds: stopRig.idle)
                stopRig.tick(2) // +23s
                let partial = stopRig.recorder.stop(at: stopRig.clock.value, counters: stopRig.counts,
                                                    idleSeconds: stopRig.idle)
                expect(partial?.slices == [
                    BeatSlice(app: chrome, seconds: 21, keys: 0, clicks: 0, scrolls: 0, site: .video),
                    BeatSlice(app: finder, seconds: 2, keys: 0, clicks: 0, scrolls: 0, site: nil),
                ], "H-13(nil-open-stop): post-withdrawal seconds before stop must stay nil, got \(String(describing: partial?.slices))",
                   &problems)

                // Clearing at the exact stop instant must not emit a 0s BeatSlice.
                let sameStopRig = BeatRecorderChecks.Rig()
                sameStopRig.activate(chrome)
                sameStopRig.tick(1)
                sameStopRig.recorder.site(.video, app: chrome, requestedAt: sameStopRig.at(0),
                                          at: sameStopRig.clock.value, counters: sameStopRig.counts,
                                          idleSeconds: sameStopRig.idle)
                sameStopRig.tick(19) // +20s
                sameStopRig.activate(finder)
                sameStopRig.tick(3) // +23s
                sameStopRig.recorder.clearOpenSite(at: sameStopRig.clock.value, counters: sameStopRig.counts,
                                                   idleSeconds: sameStopRig.idle)
                let samePartial = sameStopRig.recorder.stop(at: sameStopRig.clock.value, counters: sameStopRig.counts,
                                                            idleSeconds: sameStopRig.idle)
                expect(samePartial?.slices == [
                    BeatSlice(app: chrome, seconds: 23, keys: 0, clicks: 0, scrolls: 0, site: .video),
                ], "H-13(nil-open-stop-0s): 0s post-clear trailing slice must not be emitted, got \(String(describing: samePartial?.slices))",
                   &problems)

                // 0s transition into Notes right at withdrawal timestamp carries preserveSiteBoundary.
                let zeroSwitchRig = BeatRecorderChecks.Rig()
                zeroSwitchRig.activate(chrome)
                zeroSwitchRig.tick(1)
                zeroSwitchRig.recorder.site(.video, app: chrome, requestedAt: zeroSwitchRig.at(0),
                                            at: zeroSwitchRig.clock.value, counters: zeroSwitchRig.counts,
                                            idleSeconds: zeroSwitchRig.idle)
                zeroSwitchRig.tick(25) // +26s
                zeroSwitchRig.activate(finder)
                zeroSwitchRig.tick(1) // +27s
                zeroSwitchRig.recorder.clearOpenSite(at: zeroSwitchRig.clock.value, counters: zeroSwitchRig.counts,
                                                     idleSeconds: zeroSwitchRig.idle)
                zeroSwitchRig.activate(notes) // same second +27s (0s post-clear Finder slice)
                zeroSwitchRig.tick(4) // closes at +30s
                expect(zeroSwitchRig.beats.first?.slices == [
                    BeatSlice(app: chrome, seconds: 27, keys: 0, clicks: 0, scrolls: 0, site: .video),
                    BeatSlice(app: notes, seconds: 3, keys: 0, clicks: 0, scrolls: 0, site: nil),
                ], "H-13(nil-open-0s-switch): 0s switch at withdrawal must carry boundary to Notes, got \(String(describing: zeroSwitchRig.beats.first?.slices))",
                   &problems)

                // Ordinary <=4s flick WITHOUT withdrawal still folds into Chrome .video.
                let ordinarySiteRig = BeatRecorderChecks.Rig()
                ordinarySiteRig.activate(chrome)
                ordinarySiteRig.tick(1)
                ordinarySiteRig.recorder.site(.video, app: chrome, requestedAt: ordinarySiteRig.at(0),
                                              at: ordinarySiteRig.clock.value, counters: ordinarySiteRig.counts,
                                              idleSeconds: ordinarySiteRig.idle)
                ordinarySiteRig.tick(25) // +26s
                ordinarySiteRig.activate(finder)
                ordinarySiteRig.tick(5) // closes at +30s with no withdrawal
                expect(ordinarySiteRig.beats.first?.slices == [
                    BeatSlice(app: chrome, seconds: 30, keys: 0, clicks: 0, scrolls: 0, site: .video),
                ], "H-13(ordinary-tail-flick): <=4s Finder tail without withdrawal must still fold, got \(String(describing: ordinarySiteRig.beats.first?.slices))",
                   &problems)

                // Clear in a beat that never carried any site kind leaves ordinary <=4s flick folding untouched.
                let noSiteRig = BeatRecorderChecks.Rig()
                noSiteRig.activate(xcode)
                noSiteRig.tick(26) // +26s
                noSiteRig.activate(finder)
                noSiteRig.tick(1) // +27s
                noSiteRig.recorder.clearOpenSite(at: noSiteRig.clock.value, counters: noSiteRig.counts,
                                                 idleSeconds: noSiteRig.idle)
                noSiteRig.tick(4) // closes at +30s
                expect(noSiteRig.beats.first?.slices == [
                    BeatSlice(app: xcode, seconds: 30, keys: 0, clicks: 0, scrolls: 0, site: nil),
                ], "H-13(no-site-beat): clearOpenSite in a site-free beat must not inhibit ordinary flick folding, got \(String(describing: noSiteRig.beats.first?.slices))",
                   &problems)
            }

            // 3. End-to-end Store: consent withdrawal AND startBreak at 27s after Finder activated at 26s.
            for mode in ["withdraw", "startBreak"] {
                guard let rig = ActivityEvidenceStoreChecks.rig(session: true, sessionAge: 1_200) else {
                    return problems + ["H-13(store-\(mode)): could not create isolated rig"]
                }
                let w = SiteSignalWiringChecks.Wiring(rig, consented: true)
                defer { w.close() }
                w.fake.answer = SiteSignalWiringChecks.video
                w.r.run(3)
                w.r.activate(chrome)
                w.r.run(23) // clock is +26s
                expect(w.r.evidence.recorder.openSite == .video,
                       "H-13(store-\(mode)) setup: expected Chrome openSite == .video at 26s", &problems)

                w.r.activate(finder)
                expect(w.r.evidence.recorder.openSite == nil,
                       "H-13(store-\(mode)) setup: Finder activation must clear openSite to nil", &problems)
                w.r.run(1) // clock is +27s

                if mode == "withdraw" {
                    w.settings.turnOff()
                    w.r.store.clearOpenSiteSignal(at: w.r.clock.value)
                } else {
                    w.r.store.startBreak(length: 300)
                }

                w.r.run(4) // ticks at +27, +28, +29, +30 -> closes beat 0
                let slices = w.r.beats.first?.slices ?? []
                expect(slices.map(\.app) == [chrome, finder]
                       && slices.map(\.site) == [.video, nil]
                       && slices.map(\.seconds) == [27, 3],
                       "H-13(store-\(mode)): [27..30] post-withdrawal Finder seconds must stay site: nil, got \(slices)",
                       &problems)
            }

            return problems
        }
    }

    private static func h11SelfActivationPreservesResumeCandidate() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // 1. Idle-pause relaunch saved on Xcode with Safari frontmost -> Daybook self-activates
            //    (and system processes / nil bundleID arrive) before human input -> on confirmation,
            //    engine, tracker, and BeatRecorder ALL attribute to Safari (not Xcode).
            do {
                let suite = "fc-selftest-h11-self-act-\(UUID().uuidString)"
                defer { MemoryDefaults.remove(named: suite) }
                guard let defaults = MemoryDefaults.suite(named: suite) else {
                    return problems + ["H-11(self-act): could not create isolated preferences"]
                }
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let clock = TestClock(Beat.gridStart(for: SelfTest.base))
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                prefs.idlePauseThreshold = 600
                let firstEngine = SessionEngine(store: prefs,
                                                archive: SessionArchive(directory: dir, now: { clock.value }),
                                                ownBundleID: FocusConstants.bundleIdentifier,
                                                schedulesDwell: false, now: { clock.value })
                firstEngine.start(workType: .deepWork, intent: "Coding")
                firstEngine.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                clock.advance(600)
                firstEngine.transition(on: .idleObserved(seconds: 600))
                expect(firstEngine.state == .paused(reason: .idle),
                       "H-11(self-act) setup: expected idle pause, got \(firstEngine.state)", &problems)

                // Cold relaunch 2m later with Safari frontmost.
                clock.advance(120)
                let restoredEngine = SessionEngine(store: prefs,
                                                   archive: SessionArchive(directory: dir, now: { clock.value }),
                                                   ownBundleID: FocusConstants.bundleIdentifier,
                                                   schedulesDwell: false, now: { clock.value })
                expect(AppCoordinator.restorePersistedEngine(restoredEngine, awayAtLaunch: false),
                       "H-11(self-act): relaunch should restore idle pause", &problems)
                let usage = AppUsageArchive(directory: dir, now: { clock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                              idle: .disabled, now: { clock.value })
                var rawIdle: TimeInterval = 120
                var inputCount: UInt64 = 50
                let evidence = ActivityEvidence(
                    archive: BeatArchive(directory: dir.appendingPathComponent("beats")),
                    counters: InputCounters(keys: { UInt32(truncatingIfNeeded: inputCount) },
                                            clicks: { 0 }, scrolls: { 0 }))
                let restoredStore = SessionStore(
                    engine: restoredEngine,
                    schedulesTicker: false,
                    activityEvidence: evidence,
                    now: { clock.value },
                    idle: IdleMonitor(idleSeconds: { rawIdle }, inputCount: { inputCount }),
                    readDisplayAwake: { true })
                restoredStore.attach(tracker: tracker, usage: usage)

                let seeded = AppCoordinator.seedInitialLaunchState(
                    store: restoredStore,
                    engine: restoredEngine,
                    tracker: tracker,
                    screenLocked: false,
                    displayAsleep: false,
                    onBreak: restoredStore.isOnBreak,
                    isAway: restoredStore.isAway,
                    frontmost: (bundleID: "com.apple.Safari", name: "Safari"))
                expect(!seeded && restoredStore.isAwaitingPresence,
                       "H-11(self-act) setup: idle-pause relaunch must await presence without seeding", &problems)

                // Daybook itself, system processes, and nil bundleIDs activate/prepare before human input.
                let selfDelivered = restoredStore.handleApplicationActivation(
                    bundleID: FocusConstants.bundleIdentifier, name: "Daybook")
                restoredStore.prepareTrackingResume(
                    bundleID: FocusConstants.bundleIdentifier, name: "Daybook")
                let lockDelivered = restoredStore.handleApplicationActivation(
                    bundleID: "com.apple.loginwindow", name: "loginwindow")
                restoredStore.prepareTrackingResume(bundleID: "com.apple.Spotlight", name: "Spotlight")
                restoredStore.prepareTrackingResume(bundleID: nil, name: "")
                expect(!selfDelivered && !lockDelivered,
                       "H-11(self-act): self and system activations before input must stay deferred", &problems)
                expect(restoredEngine.state == .paused(reason: .idle)
                       && restoredEngine.currentAppBundleID == "com.apple.dt.Xcode"
                       && tracker.currentBundleID == nil,
                       "H-11(self-act): pre-input state must stay idle-paused with zero recording", &problems)

                // Genuine human input arrives: engine, tracker, and BeatRecorder must ALL attribute to Safari.
                for _ in 0..<35 {
                    inputCount += 1
                    rawIdle = 0.2
                    restoredStore.runTick()
                    clock.advance(1)
                }
                tracker.flush()

                expect(!restoredStore.isAwaitingPresence && restoredEngine.state == .running,
                       "H-11(self-act): genuine human input must confirm presence and resume, got \(restoredEngine.state)",
                       &problems)
                expect(restoredEngine.currentAppBundleID == "com.apple.Safari",
                       "H-11(self-act): engine must attribute to Safari (not Xcode), got \(String(describing: restoredEngine.currentAppBundleID))",
                       &problems)
                expect(tracker.currentBundleID == "com.apple.Safari",
                       "H-11(self-act): tracker must attribute to Safari, got \(String(describing: tracker.currentBundleID))",
                       &problems)
                expect(!usage.sessions.isEmpty && usage.sessions.allSatisfy { $0.bundleID == "com.apple.Safari" },
                       "H-11(self-act): recorded usage must belong exclusively to Safari, got \(usage.sessions)",
                       &problems)
                let beats = evidence.archive.beats(in: DateInterval(
                    start: clock.value.addingTimeInterval(-3_600),
                    end: clock.value.addingTimeInterval(3_600)))
                expect(!beats.isEmpty && beats.flatMap(\.slices).allSatisfy { $0.app == "com.apple.Safari" },
                       "H-11(self-act): BeatRecorder beats must attribute to Safari (not Xcode), got \(beats.map(\.slices))",
                       &problems)
            }

            // 2. A newer eligible external app still supersedes the candidate while Daybook self-activations do not.
            do {
                let suite = "fc-selftest-h11-self-ext-\(UUID().uuidString)"
                defer { MemoryDefaults.remove(named: suite) }
                guard let defaults = MemoryDefaults.suite(named: suite) else {
                    return problems + ["H-11(self-ext): could not create isolated preferences"]
                }
                let dir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let clock = TestClock(Beat.gridStart(for: SelfTest.base))
                let prefs = PersistenceStore(defaults: defaults)
                prefs.removeAll()
                let engine = SessionEngine(store: prefs,
                                           archive: SessionArchive(directory: dir, now: { clock.value }),
                                           ownBundleID: FocusConstants.bundleIdentifier,
                                           schedulesDwell: false, now: { clock.value })
                engine.start(workType: .deepWork, intent: "Work")
                engine.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
                let usage = AppUsageArchive(directory: dir, now: { clock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                              idle: .disabled, now: { clock.value })
                let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
                store.attach(tracker: tracker, usage: usage)

                store.noteMachineWake()
                store.prepareTrackingResume(bundleID: "com.apple.Safari", name: "Safari")
                _ = store.handleApplicationActivation(bundleID: FocusConstants.bundleIdentifier, name: "Daybook")
                _ = store.handleApplicationActivation(bundleID: "com.microsoft.VSCode", name: "VS Code")
                store.prepareTrackingResume(bundleID: FocusConstants.bundleIdentifier, name: "Daybook")
                _ = store.confirmPresence(at: clock.value)

                expect(engine.currentAppBundleID == "com.microsoft.VSCode"
                       && tracker.currentBundleID == "com.microsoft.VSCode",
                       "H-11(self-ext): external VS Code must supersede Safari while Daybook self-activations do not, got engine=\(String(describing: engine.currentAppBundleID)) tracker=\(String(describing: tracker.currentBundleID))",
                       &problems)
            }

            return problems
        }
    }

    private static func c01SessionEngineAutomaticSingleTimestampIsSafe() -> [String] {
        var problems: [String] = []
        let base = SelfTest.base
        let codingRuleID = UUID(uuidString: "30000000-0000-0000-0000-000000000011")!
        let docsRuleID = UUID(uuidString: "30000000-0000-0000-0000-000000000012")!

        // 1. `startAutomatically(action:)` captures `now()` once so a backwards wall-clock step
        //    between sequential clock reads cannot trap in `DateInterval(start:end:)`.
        do {
            let suite = "fc-selftest-c01-start-auto-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return problems + ["C-01(startAuto): could not create isolated preferences"]
            }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()

            // Arm the stepping readings only after SessionEngine.init finishes its own clock reads:
            // Call 1 (+210s) passes evidence.end (+180s) <= moment;
            // Call 2 (+200s) would produce positive totalPausedDuration on old code;
            // Call 3 (+100s) rolls back before evidence.end (+180s), trapping unhardened DateInterval(start:end:).
            let fallbackNow = base.addingTimeInterval(180)
            var scripted: [Date] = []
            var scriptedIndex = 0
            let steppingNow: () -> Date = {
                guard !scripted.isEmpty else { return fallbackNow }
                let value = scripted[min(scriptedIndex, scripted.count - 1)]
                scriptedIndex += 1
                return value
            }

            let archive = SessionArchive(directory: dir, now: steppingNow)
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test.self",
                                       schedulesDwell: false, now: steppingNow)
            let evidence = DateInterval(start: base, end: base.addingTimeInterval(180))
            let action = ActivityAutomaticAction(
                ruleID: codingRuleID, ruleName: "Coding", workType: .deepWork,
                evidence: evidence, reason: "Stepping clock check",
                ruleVersion: 1, generation: 1, expectedRecordID: nil)

            scripted = [
                base.addingTimeInterval(210),
                base.addingTimeInterval(200),
                base.addingTimeInterval(100),
            ]
            scriptedIndex = 0
            let started = engine.startAutomatically(action: action)
            expect(started && engine.state == .running,
                   "C-01(startAuto): startAutomatically must succeed safely despite clock rollback", &problems)
            SelfTest.expectClose(engine.totalPausedDuration, 30,
                                 "C-01(startAuto): totalPausedDuration must reflect single captured moment (+210s - +180s)",
                                 &problems)
            let savedSpans = prefs.loadState()?.pausedSpans ?? []
            expect(savedSpans == [DateInterval(start: base.addingTimeInterval(180),
                                               end: base.addingTimeInterval(210))],
                   "C-01(startAuto): pausedSpans must match single captured moment, got \(savedSpans)", &problems)
        }

        // 2. `switchAutomatically(action:expectedRecordID:)` captures `now()` once so a backwards
        //    wall-clock step across sequential clock reads cannot trap in `DateInterval(start:end:)`.
        do {
            let suite = "fc-selftest-c01-switch-auto-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return problems + ["C-01(switchAuto): could not create isolated preferences"]
            }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()

            let initialNow = base.addingTimeInterval(180)
            var scripted: [Date] = []
            var scriptedIndex = 0
            let clockClosure: () -> Date = {
                guard !scripted.isEmpty else { return initialNow }
                let value = scripted[min(scriptedIndex, scripted.count - 1)]
                scriptedIndex += 1
                return value
            }

            let archive = SessionArchive(directory: dir, now: clockClosure)
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test.self",
                                       schedulesDwell: false, now: clockClosure)
            let firstAction = ActivityAutomaticAction(
                ruleID: codingRuleID, ruleName: "Coding", workType: .deepWork,
                evidence: DateInterval(start: base, end: base.addingTimeInterval(180)),
                reason: "Initial auto stretch", ruleVersion: 1, generation: 1, expectedRecordID: nil)
            expect(engine.startAutomatically(action: firstAction),
                   "C-01(switchAuto) setup: initial automatic stretch should start", &problems)

            // Switch at evidence [300s..480s] with a clock rolling back before 480s on subsequent reads:
            // Call 1 (+510s) -> guard; Call 2 (+505s) -> before snapshot;
            // Call 3 (+500s) -> would give positive totalPausedDuration on old code;
            // Call 4 (+400s) -> rolls back before evidence.end (+480s), trapping old DateInterval(start:end:).
            scripted = [
                base.addingTimeInterval(510),
                base.addingTimeInterval(505),
                base.addingTimeInterval(500),
                base.addingTimeInterval(400),
            ]
            scriptedIndex = 0
            let expectedRecordID = engine.activeRecordID
            let secondAction = ActivityAutomaticAction(
                ruleID: docsRuleID, ruleName: "Docs", workType: .learning,
                evidence: DateInterval(start: base.addingTimeInterval(300),
                                       end: base.addingTimeInterval(480)),
                reason: "Switched auto stretch", ruleVersion: 1, generation: 2,
                expectedRecordID: expectedRecordID)

            let switched = engine.switchAutomatically(action: secondAction, expectedRecordID: expectedRecordID)
            expect(switched && engine.state == .running && engine.sessionName == "Docs",
                   "C-01(switchAuto): switchAutomatically must succeed safely despite clock rollback", &problems)
            SelfTest.expectClose(engine.totalPausedDuration, 30,
                                 "C-01(switchAuto): totalPausedDuration must reflect single captured moment (+510s - +480s)",
                                 &problems)
            let savedSpans = prefs.loadState()?.pausedSpans ?? []
            expect(savedSpans == [DateInterval(start: base.addingTimeInterval(480),
                                               end: base.addingTimeInterval(510))],
                   "C-01(switchAuto): pausedSpans must match single captured moment, got \(savedSpans)", &problems)
            expect(archive.records.count == 1 && archive.records[0].end == base.addingTimeInterval(300),
                   "C-01(switchAuto): previous stretch must be archived cleanly at evidence.start, got \(archive.records)",
                   &problems)
        }

        return problems
    }

    // MARK: - H-20 Correction Round 2 (Defects C, D, and E)

    private static func h20BlankSaveRoutesThroughDeleteConfirmation() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h20-blank-save-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["H-20(blank-save): could not create isolated preferences"]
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

            // 1. Clearing an existing saved note and requesting Save routes to delete confirmation.
            let clearedID = UUID()
            _ = metadata.saveNote("Saved summary", for: clearedID)
            store.beginNoteEditing(for: clearedID)
            store.setNoteDraft("", for: clearedID)

            let state = SessionNoteEditorState()
            expect(!state.requestSave(for: clearedID, in: store),
                   "H-20(blank-save): blank Save on saved note must return false instead of deleting immediately",
                   &problems)
            expect(state.confirmsDelete && !state.confirmsDiscard,
                   "H-20(blank-save): blank Save on saved note must arm delete confirmation", &problems)
            expect(metadata.metadata(for: clearedID)?.note == "Saved summary"
                   && store.expandedNoteEditorIDs.contains(clearedID),
                   "H-20(blank-save): blank Save must keep saved note intact and editor open until confirmed",
                   &problems)

            // Cancelling preserves both saved note and blank draft.
            state.cancelDelete()
            expect(!state.confirmsDelete && metadata.metadata(for: clearedID)?.note == "Saved summary"
                   && store.noteDraft(for: clearedID).isEmpty,
                   "H-20(blank-save): cancelling delete confirmation must preserve saved note", &problems)

            // Confirming delete after re-requesting Save deletes cleanly (and restores draft on write refusal).
            expect(!state.requestSave(for: clearedID, in: store) && state.confirmsDelete,
                   "H-20(blank-save): repeated blank Save should re-arm delete confirmation", &problems)
            refuseWrites = true
            expect(!state.confirmDelete(state.pendingDelete, in: store)
                   && metadata.metadata(for: clearedID)?.note == "Saved summary"
                   && store.noteError(for: clearedID) != nil,
                   "H-20(blank-save): refused confirmed delete must preserve saved note and surface error",
                   &problems)
            refuseWrites = false
            expect(!state.requestSave(for: clearedID, in: store) && state.confirmsDelete,
                   "H-20(blank-save): blank Save after write error should still arm delete confirmation",
                   &problems)
            let clearedRequest = state.pendingDelete
            state.confirmsDelete = false
            expect(state.confirmDelete(clearedRequest, in: store)
                   && metadata.metadata(for: clearedID)?.note == nil
                   && !store.expandedNoteEditorIDs.contains(clearedID),
                   "H-20(blank-save): confirmed delete after blank Save must remove saved note and close editor",
                   &problems)

            // 2. Whitespace-only draft on an existing saved note also routes to delete confirmation.
            let wsID = UUID()
            _ = metadata.saveNote("Keep until confirmed", for: wsID)
            store.beginNoteEditing(for: wsID)
            store.setNoteDraft("  \n\t  ", for: wsID)
            expect(!state.requestSave(for: wsID, in: store) && state.confirmsDelete,
                   "H-20(blank-save): whitespace-only Save on saved note must arm delete confirmation",
                   &problems)
            expect(metadata.metadata(for: wsID)?.note == "Keep until confirmed"
                   && store.noteDraft(for: wsID) == "  \n\t  ",
                   "H-20(blank-save): whitespace-only Save must preserve saved note and draft before confirmation",
                   &problems)
            refuseWrites = true
            expect(!state.confirmDelete(state.pendingDelete, in: store)
                   && store.noteDraft(for: wsID) == "  \n\t  ",
                   "H-20(blank-save): refused confirmed delete must restore whitespace draft", &problems)
            refuseWrites = false
            expect(!state.requestSave(for: wsID, in: store) && state.confirmDelete(state.pendingDelete, in: store)
                   && metadata.metadata(for: wsID)?.note == nil,
                   "H-20(blank-save): confirmed delete of whitespace-only draft must remove saved note",
                   &problems)

            // 3. Non-blank edit on an existing saved note saves normally without delete confirmation.
            let editID = UUID()
            _ = metadata.saveNote("Original text", for: editID)
            store.beginNoteEditing(for: editID)
            store.setNoteDraft("Revised text", for: editID)
            expect(state.requestSave(for: editID, in: store) && !state.confirmsDelete,
                   "H-20(blank-save): non-blank edit Save must succeed without delete confirmation",
                   &problems)
            expect(metadata.metadata(for: editID)?.note == "Revised text"
                   && !store.expandedNoteEditorIDs.contains(editID),
                   "H-20(blank-save): non-blank edit Save must persist updated note and close editor",
                   &problems)

            // 4. Brand-new empty or whitespace-only note (no saved note yet) saves normally without confirmation.
            for draft in ["", "   \n\t "] {
                let freshID = UUID()
                store.beginNoteEditing(for: freshID)
                store.setNoteDraft(draft, for: freshID)
                expect(state.requestSave(for: freshID, in: store) && !state.confirmsDelete,
                       "H-20(blank-save): empty Save on brand-new note must close cleanly without delete confirmation",
                       &problems)
                expect(metadata.metadata(for: freshID)?.note == nil
                       && !store.expandedNoteEditorIDs.contains(freshID),
                       "H-20(blank-save): brand-new empty Save must leave no note and close editor",
                       &problems)
            }

            // 5. Two open editors stay isolated: blank focused save arms delete only on the focused editor.
            let firstID = UUID()
            let secondID = UUID()
            _ = metadata.saveNote("First saved", for: firstID)
            _ = metadata.saveNote("Second saved", for: secondID)
            store.beginNoteEditing(for: firstID)
            store.setNoteDraft("   ", for: firstID)
            store.beginNoteEditing(for: secondID)
            store.setNoteDraft("Second updated", for: secondID)
            store.focusedNoteEditorID = firstID

            let firstState = SessionNoteEditorState()
            let secondState = SessionNoteEditorState()
            expect(!firstState.requestSave(for: firstID, in: store)
                   && firstState.confirmsDelete && !secondState.confirmsDelete,
                   "H-20(blank-save): blank focused save must arm delete confirmation only on the focused editor",
                   &problems)
            expect(metadata.metadata(for: firstID)?.note == "First saved"
                   && metadata.metadata(for: secondID)?.note == "Second saved",
                   "H-20(blank-save): blank focused save must not alter either saved note", &problems)
            expect(secondState.requestSave(for: secondID, in: store) && !secondState.confirmsDelete
                   && metadata.metadata(for: secondID)?.note == "Second updated"
                   && metadata.metadata(for: firstID)?.note == "First saved"
                   && firstState.confirmsDelete,
                   "H-20(blank-save): saving the second editor must not affect the first editor's pending confirmation",
                   &problems)

            return problems
        }
    }

    private static func h20ReadOnlyShortAppSwitchDoesNotBlockQuit() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h20-ro-short-switch-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["H-20(ro-short-switch): could not create isolated preferences"]
            }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            let archive = SessionArchive(directory: dir, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test.self",
                                       schedulesDwell: false, now: { clock.value })
            let metadata = SessionMetadataArchive(directory: dir)
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     metadataArchive: metadata, now: { clock.value })

            // 1. Read-only archive: short (< 5s) app switches, suspend, and idle never queue pending closes or block quit.
            do {
                struct FutureEnvelope: Codable {
                    let metadata: AppUsageMetadata
                    let sessions: [AppUsageSession]
                }
                let roDir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: roDir) }
                try? FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
                let roData = (try? JSONEncoder().encode(FutureEnvelope(
                    metadata: AppUsageMetadata(schemaVersion: 99, accurateFrom: clock.value),
                    sessions: []))) ?? Data()
                try? roData.write(to: roDir.appendingPathComponent("app-usage.json"))

                let roArchive = AppUsageArchive(directory: roDir, now: { clock.value })
                let roTracker = AppUsageTracker(archive: roArchive, ownBundleID: "com.test.self",
                                                idle: .disabled, now: { clock.value })
                expect(roArchive.isReadOnly && roTracker.isArchiveReadOnly,
                       "H-20(ro-short-switch) setup: archive must open read-only", &problems)

                roTracker.appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode")
                clock.advance(2)
                roTracker.appActivated(bundleID: "com.apple.Safari", name: "Safari")
                clock.advance(2)
                roTracker.appActivated(bundleID: "com.apple.Notes", name: "Notes")
                clock.advance(2)
                var prompted = false
                let reply = store.prepareForTermination(
                    quit: nil,
                    tracker: roTracker,
                    isInteractive: true,
                    prompt: { _ in prompted = true; return .cancelQuit })
                expect(!roTracker.hasPendingCloses && roTracker.flush()
                       && reply == .terminateNow && !prompted,
                       "H-20(ro-short-switch): short app switches on read-only archive must not block quit",
                       &problems)

                // Short suspend clears without queuing pending closes.
                roTracker.suspend()
                expect(!roTracker.hasPendingCloses && roTracker.flush(),
                       "H-20(ro-short-switch): < 5s suspend on read-only archive must not queue pending close",
                       &problems)

                // Short stretch trimmed by idle clears cleanly to waitingForPresence without blocking quit.
                roTracker.appActivated(bundleID: "com.apple.mail", name: "Mail")
                clock.advance(182)
                roTracker.observeIdle(seconds: 180)
                var idlePrompted = false
                let idleReply = store.prepareForTermination(
                    quit: nil,
                    tracker: roTracker,
                    isInteractive: true,
                    prompt: { _ in idlePrompted = true; return .cancelQuit })
                expect(!roTracker.hasPendingCloses && roTracker.flush()
                       && idleReply == .terminateNow && !idlePrompted,
                       "H-20(ro-short-switch): < 5s idle trim on read-only archive must not queue pending close or block quit",
                       &problems)

                // Genuine >= 5s stretch switched away on read-only archive MUST queue pending close and guard quit.
                roTracker.appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode")
                roTracker.confirmPresence(at: clock.value)
                clock.advance(6)
                roTracker.appActivated(bundleID: "com.apple.Safari", name: "Safari")
                clock.advance(2)
                var realFailure: QuitNoteSaveFailure?
                let realReply = store.prepareForTermination(
                    quit: nil,
                    tracker: roTracker,
                    isInteractive: true,
                    prompt: { failure in
                        realFailure = failure
                        return .cancelQuit
                    })
                expect(roTracker.hasPendingCloses && !roTracker.flush() && realReply == .terminateCancel,
                       "H-20(ro-short-switch): >= 5s switched-away stretch on read-only archive must block quit",
                       &problems)
                expect(realFailure?.usageSaveFailed == true
                       && realFailure?.firstError?.contains("read-only") == true,
                       "H-20(ro-short-switch): read-only pending-close quit alert must surface read-only error, got \(String(describing: realFailure))",
                       &problems)

                // While pending, switching away from a 2s continuation must not append sub-5s noise to pending closes.
                roTracker.appActivated(bundleID: "com.apple.Notes", name: "Notes")
                let overlayBundles = Set(roTracker.usageOverlaySessions().map(\.bundleID))
                expect(overlayBundles.contains("com.apple.dt.Xcode")
                       && !overlayBundles.contains("com.apple.Safari"),
                       "H-20(ro-short-switch): sub-5s continuation switch while pending must not append noise close, got \(overlayBundles)",
                       &problems)
            }

            // 2. Rollback of an already-persisted checkpoint below 5s MUST still queue pending close and retry.
            do {
                let rwDir = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: rwDir) }
                let usage = AppUsageArchive(directory: rwDir, now: { clock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.test.self",
                                              idle: .disabled, now: { clock.value })

                tracker.appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode")
                clock.advance(600)
                expect(tracker.flush() && usage.sessions.count == 1,
                       "H-20(ro-short-switch) setup: initial 10m checkpoint must persist", &problems)

                let journalURL = rwDir.appendingPathComponent("app-usage-journal.jsonl")
                try? FileManager.default.removeItem(at: journalURL)
                try? FileManager.default.createDirectory(at: journalURL, withIntermediateDirectories: true)

                // Idle trims the already-persisted stretch down to 2s (< minimumSegment): must still pend.
                clock.advance(120)
                tracker.observeIdle(seconds: 718)
                var rollbackFailure: QuitNoteSaveFailure?
                let rollbackCancel = store.prepareForTermination(
                    quit: nil,
                    tracker: tracker,
                    isInteractive: true,
                    prompt: { failure in
                        rollbackFailure = failure
                        return .cancelQuit
                    })
                expect(tracker.hasPendingCloses && !tracker.flush()
                       && rollbackCancel == .terminateCancel
                       && rollbackFailure?.usageSaveFailed == true,
                       "H-20(ro-short-switch): sub-5s rollback of a persisted checkpoint must still pend and guard quit",
                       &problems)

                // Unblocking storage lets Retry persist the removal cleanly.
                var retried = false
                let retryReply = store.prepareForTermination(
                    quit: nil,
                    tracker: tracker,
                    isInteractive: true,
                    prompt: { _ in
                        guard !retried else { return .cancelQuit }
                        retried = true
                        try? FileManager.default.removeItem(at: journalURL)
                        return .retrySave
                    })
                expect(retried && retryReply == .terminateNow && !tracker.hasPendingCloses && usage.sessions.isEmpty,
                       "H-20(ro-short-switch): unblocked Retry must durably remove rolled-back checkpoint",
                       &problems)
            }

            return problems
        }
    }

    private static func h20QuitVerificationExemptionGatedToVerificationBuilds() -> [String] {
        var problems: [String] = []
        let verificationFlags = ["--selftest", "--snapshot", "--gallery", "--fixture-window"]
        #if DAYBOOK_VERIFICATION
        for flag in verificationFlags {
            expect(QuitTerminationGuard.suppressesInteractivePrompt(forArguments: ["Daybook", flag]),
                   "H-20(quit-flags): DAYBOOK_VERIFICATION build must suppress quit prompts for \(flag)",
                   &problems)
        }
        expect(!QuitTerminationGuard.suppressesInteractivePrompt(forArguments: []),
               "H-20(quit-flags): empty arguments must not suppress interactive quit prompts", &problems)
        expect(!QuitTerminationGuard.suppressesInteractivePrompt(
            forArguments: ["/Applications/Daybook.app/Contents/MacOS/Daybook"]),
               "H-20(quit-flags): ordinary desktop launch arguments must not suppress interactive quit prompts",
               &problems)
        expect(!QuitTerminationGuard.suppressesInteractivePrompt(forArguments: ["Daybook", "--other-flag"]),
               "H-20(quit-flags): unrelated flags must not suppress interactive quit prompts", &problems)
        expect(QuitTerminationGuard.suppressesInteractivePrompt(forArguments: CommandLine.arguments)
               && !QuitTerminationGuard.isInteractiveSession,
               "H-20(quit-flags): active --selftest run must remain non-interactive", &problems)
        #else
        for flag in verificationFlags {
            expect(!QuitTerminationGuard.suppressesInteractivePrompt(forArguments: ["Daybook", flag]),
                   "H-20(quit-flags): release build must not exempt \(flag) from interactive quit prompts",
                   &problems)
        }
        #endif
        return problems
    }
}
