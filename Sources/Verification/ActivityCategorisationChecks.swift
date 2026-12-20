import Foundation

/// Regression checks for automatic session detection during reading/AI flows,
/// user-configurable automation & Story grouping options, overnight gap
/// labelling, noise-floor filtering, and reversible retroactive session logging.
enum ActivityCategorisationChecks: CheckSuite {
    static let coverageTests: [(String, () -> [String])] = [
        ("Rules and guessing preserve separate choices, coverage notices and Undo", ruleCoverage),
        ("Unassigned work qualifies only from continuous, present, unowned app use", unassignedStarts),
        ("A short focus session keeps the day's recorded and outside time visible", appUseFacts),
        ("A working agent holds a guess but an old detector pause cannot end a manual pause", detectorOwnership),
        ("Disabled assignments cannot resume a guess through scores or activation", excludedResume),
    ]

    static let tests: [(String, () -> [String])] = [
        ("Quiet reading in fixed focused apps qualifies while confirmed browser video still vetoes",
         quietFocusedAppsAndBrowserVeto),
        ("AutoSessionDetector honours custom dwell, agent hold and 30s ticker heartbeat",
         autoSessionDwellAgentHoldAndHeartbeat),
        ("StoryChronology drops sub-5s slivers, bridges short idle pauses honestly, and names overnight locks",
         storyChronologyBridgesShortIdleDropsSliversAndNamesOvernightLock),
        ("Logging outside-session app use preserves exact active time and pauses with full Undo",
         logLooseAppUseAndUndoRestoresCleanly),
        ("New automation and Story grouping options persist, invalidate Story cache, and restore defaults",
         newSettingsOptionsPersistAndRestoreDefaults),
    ]

    private static func ruleCoverage() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(at(90))
            let engine = SelfTest.makeEngine(clock)
            let prefs = engine.store
            let settings = SettingsModel(store: prefs, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            let id = "com.t3tools.t3code"
            let usage = SelfTest.makeUsageArchive(clock, sessions: [
                AppUsageSession(bundleID: id, appName: "Example IDE", start: at(0), end: at(80))
            ], accurateFrom: at(0))
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.test.own",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value },
                                     idle: .disabled, readDisplayAwake: { true })
            store.attach(tracker: tracker, usage: usage)
            prefs.activityRules = ActivityRuleChecks.rules
            prefs.activityRuleAutomationEnabled = true
            let today = store.storyDayProjection(on: clock.value)
            expect(!prefs.usesFocusDetector && prefs.autoSessionsEnabled,
                   "upgrading a rules-only setup must not opt into guessing", &problems)
            expect(store.ruleCoverageNotice(for: today)?.contains("Example IDE") == true,
                   "unassigned focused use needs a visible explanation", &problems)
            var beats = 0
            var detector = AutoSessionDetector(autoSessionPauseLimit: 600)
            var decision = AutoDecision.none
            store.onAutomationHeartbeat = { [weak store] in
                guard let store, let snapshot = store.effectiveUsageSnapshot else { return }
                beats += 1
                let input = ActivityRuleInput(timestamp: clock.value, foregroundBundleID: tracker.currentBundleID,
                    foregroundIsActive: true, controlsAreForeground: false, foregroundGeneration: 1,
                    presence: .present, trackingEnabled: tracker.isEnabled, automationEnabled: true,
                    ruleVersion: prefs.activityRuleVersion, rules: prefs.activityRules,
                    ownership: store.activityOwnership, pendingManualState: store.hasPendingManualActivityState,
                    recordingCoverage: AppCoordinator.recentCoverage(snapshot.sessions, endingAt: clock.value))
                decision = detector.evaluateUnassigned(input, visit: tracker.usageOverlaySessions().last,
                    scorer: FocusScorer(allowQuietFocusedApps: true), activity: .passive,
                    learner: PurposeLearner(signals: [:]))
            }
            tracker.appActivated(bundleID: id, name: "Example IDE")
            for _ in 0..<30 { clock.advance(1); store.runTick() }
            expect(beats == 0 && engine.state == .idle, "rules alone must not guess", &problems)
            settings.enableActivityRules(guessOtherApps: true)
            for _ in 0..<30 { clock.advance(1); store.runTick() }
            expect(beats == 1 && prefs.usesFocusDetector && store.ruleCoverageNotice(for: today) == nil,
                   "guessing works in one uninterrupted app without a further activation", &problems)
            let firstBeat = clock.value
            for second in 1...300 {
                clock.advance(1)
                if second.isMultiple(of: 60) { tracker.flush() }
                store.runTick()
                if second < 300 && decision != .none { return ["started before the full wait"] }
            }
            if case .start(let type, let name, let back, let reason) = decision {
                expect(back == firstBeat && name == "Coding", "credit the first qualifying beat", &problems)
                guard store.canApplyGuess(from: back),
                      store.startAutomatically(workType: type, name: name, backdatedTo: back, because: reason)
                else { return problems + ["the qualifying start was refused"] }
                // Let the main queue deliver the engine's state to the store
                // before testing the controls a person can use on the next turn.
                expect(store.catchUpWithEngine(), "the store must receive the engine transition", &problems)
                expect(engine.sessionStartDate == firstBeat && store.isAutoSession,
                       "a single foreground visit across checkpoints should start once", &problems)
                expect(!store.canApplyGuess(from: back), "never replace a running session", &problems)
                guard store.undoAutoSession() else { return problems + ["Undo was refused"] }
                expect(store.catchUpWithEngine(), "the store must receive the engine transition", &problems)
                expect(engine.state == .idle && engine.archive.records.isEmpty,
                       "Undo should restore the recorded app use without a session", &problems)
                let error = engine.archive.append(SessionRecord(name: "Earlier", workType: .deepWork,
                    start: back, end: clock.value, workSeconds: 300))
                expect(error == nil, "the adjacent fixture must be saved", &problems)
                expect(!store.canApplyGuess(from: back) && store.canApplyGuess(from: clock.value),
                       "refuse overlap while allowing adjacent sessions", &problems)
            } else { problems.append("no session after a full wait in one app across checkpoints") }
            let reloaded = PersistenceStore(defaults: MemoryDefaults.suite(named: SelfTest.suiteName)!)
            expect(reloaded.usesFocusDetector && reloaded.automationMode == .activityRules,
                   "the combined choice must survive a relaunch", &problems)
            var excluded = ActivityRule(name: "Coding", workType: .deepWork, bundleIDs: [id], isEnabled: false)
            prefs.activityRules = [excluded]
            expect(store.ruleCoverageNotice(for: today)?.contains("disabled") == true,
                   "a disabled assignment must be explained", &problems)
            excluded.isEnabled = true
            prefs.activityRules = [excluded]
            expect(store.ruleCoverageNotice(for: today) == nil, "covered apps need no warning", &problems)
            let retired = ActivityRule(name: "Other", workType: .admin, bundleIDs: [id])
            prefs.activityRules = [retired]
            settings.setCategoryRetired(id: WorkType.admin.rawValue, true)
            expect(store.ruleCoverageNotice(for: today)?.contains("category") == true,
                   "an enabled rule with a retired category cannot start", &problems)
            prefs.activityRules = [retired, excluded]
            expect(store.ruleCoverageNotice(for: today) == nil, "a usable second rule covers the app", &problems)
            prefs.activityRules = [retired]
            settings.setCategoryRetired(id: WorkType.admin.rawValue, false)
            expect(store.ruleCoverageNotice(for: today) == nil, "restoring a category restores coverage", &problems)
            settings.activityRuleAutomationEnabled = false
            expect(prefs.automationMode == .legacyHeuristic, "turning off rules restores guessing", &problems)
            settings.autoSessionsEnabled = false
            settings.activityRuleAutomationEnabled = true
            expect(prefs.guessUnassignedApps && prefs.usesFocusDetector && !prefs.autoSessionsEnabled,
                   "re-enabling rules preserves the separate opt-in for unassigned apps", &problems)
            settings.enableActivityRules(guessOtherApps: false)
            settings.activityRuleAutomationEnabled = false
            expect(prefs.automationMode == .off && !prefs.usesFocusDetector, "preserve a manual-only choice", &problems)
            settings.restoreDefaults(for: SettingsPage.automation.sections)
            expect(prefs.automationMode == .legacyHeuristic && !prefs.guessUnassignedApps,
                   "Restore Defaults must match a clean install", &problems)
            return problems
        }
    }

    private static func unassignedStarts() -> [String] {
        var problems: [String] = []
        let id = "com.t3tools.t3code"
        let start = ActivityRuleChecks.t0
        let visitID = UUID()
        var scorer = FocusScorer(allowQuietFocusedApps: true)
        let learner = PurposeLearner(signals: [:])
        var detector = AutoSessionDetector(autoSessionPauseLimit: 600)
        func observe(_ seconds: Double, visit: UUID? = nil, activity: InputActivity = .passive,
                     rules: [ActivityRule] = [], owner: ActivityOwnership = .none,
                     presence: ActivityPresence = .present, tracking: Bool = true,
                     coverageStart: Double = 0, pending: Bool = false, working: Bool = false) -> AutoDecision {
            let input = ActivityRuleChecks.input(at: seconds, app: id, presence: presence, tracking: tracking,
                                                 ownership: owner, pending: pending, coverageStart: coverageStart,
                                                 customRules: rules)
            let segment = AppUsageSession(id: visit ?? visitID, bundleID: id, appName: "Example IDE",
                                          start: start, end: input.timestamp)
            return detector.evaluateUnassigned(input, visit: segment, scorer: scorer,
                                               activity: activity, learner: learner, holdQualifyingRun: working)
        }
        let rule = ActivityRule(name: "Assigned", workType: .deepWork, bundleIDs: [id.uppercased()])
        var disabled = rule
        disabled.isEnabled = false
        for event: () -> AutoDecision in [
            { observe(301, rules: [rule]) }, { observe(301, rules: [disabled]) },
            { observe(301, owner: .manual(activityName: "Mine", workType: .deepWork)) },
            { observe(301, owner: .automatic(ruleID: rule.id, recordID: UUID())) },
            { observe(301, activity: .absent) }, { observe(301, presence: .locked) },
            { observe(301, presence: .away) }, { observe(301, presence: .sleeping) },
            { observe(301, tracking: false) }, { observe(301, pending: true) },
            { observe(301, visit: UUID()) }, { observe(301, coverageStart: 250) }
        ] {
            detector.reset()
            expect(observe(1) == .none && event() == .none && observe(302) == .none,
                   "an excluded boundary must interrupt qualification", &problems)
        }
        detector.reset()
        expect(observe(30) == .none && observe(329) == .none, "never start early", &problems)
        guard case .start(_, "Coding", let back, _) = observe(330) else {
            return problems + ["quiet continuous coding did not start with rules enabled"]
        }
        expect(back == start.addingTimeInterval(30), "credit only the qualifying run", &problems)
        detector.suppressStarts(until: start.addingTimeInterval(1200))
        detector.suspend()
        expect(observe(360) == .none && observe(930) == .none, "Undo must survive app changes", &problems)
        detector.reset()
        scorer = FocusScorer(allowQuietFocusedApps: false)
        expect(observe(1, activity: .active) == .none && observe(181, working: true) == .none,
               "a quiet agent turn cannot start a session by itself", &problems)
        guard case .start(_, _, let held, _) = observe(301, activity: .active),
              held == start.addingTimeInterval(1) else {
            return problems + ["a short passive reading with a confirmed agent lost the unassigned dwell"]
        }
        return problems
    }

    private static func detectorOwnership() -> [String] {
        var problems: [String] = []
        var detector = AutoSessionDetector(autoSessionPauseLimit: 600)
        func read(_ seconds: Double, paused: Bool = false, working: Bool = false) -> AutoDecision {
            detector.evaluate(score: .zero, at: at(0).addingTimeInterval(seconds),
                              sessionRunning: true, sessionWasAutoStarted: true,
                              enginePaused: paused, agentKeepsRunning: working)
        }
        expect(read(0) == .none && read(1_080, working: true) == .none,
               "confirmed agent work must survive a quiet keyboard", &problems)
        guard case .pause = read(1_110) else { return problems + ["no pause after the agent finished"] }
        detector.suspend()
        expect(read(3_600, paused: true) == .none,
               "disabling detection must forget the old pause before a later manual pause", &problems)
        return problems
    }

    private static func excludedResume() -> [String] {
        var problems: [String] = []
        let id = AgentPresence.t3CodeBundleID
        let disabled = ActivityRule(name: "Excluded", workType: .deepWork, bundleIDs: [id], isEnabled: false)
        let start = ActivityRuleChecks.t0
        let end = start.addingTimeInterval(600)
        let usage = [AppUsageSession(bundleID: id, appName: "Example IDE", start: start, end: end)]
        func score(_ app: String, rules: [ActivityRule]) -> Double {
            FocusScorer().score(segments: usage, activity: .active, window: (start, end),
                resumingUnder: ActivityRuleChecks.input(at: 600, app: app, customRules: rules)).value
        }
        expect(score(id, rules: [disabled]) == 0 && score("com.apple.Notes", rules: [disabled]) == 0,
               "a disabled app cannot resume directly or lend its earlier work to a resume", &problems)
        let allowed = ActivityRule(name: "Allowed", workType: .deepWork, bundleIDs: [id])
        expect(score(id, rules: [disabled, allowed]) > 0, "a valid second assignment still counts", &problems)

        let clock = TestClock(start)
        let engine = SelfTest.makeEngine(clock)
        engine.store.activityRuleAutomationEnabled = true
        engine.store.guessUnassignedApps = true
        engine.store.activityRules = [disabled]
        engine.start(workType: .deepWork, intent: "Code", isAuto: true)
        clock.advance(600)
        engine.transition(on: .manualPause)
        engine.transition(on: .appActivated(bundleID: id, name: "Example IDE"))
        expect(engine.state == .paused(reason: .manual), "a work-app activation bypassed the exclusion", &problems)
        engine.transition(on: .manualResume)
        expect(engine.state == .running, "the person can always resume directly", &problems)
        let music = "com.spotify.client"
        engine.transition(on: .appActivated(bundleID: music, name: "Music"))
        engine.transition(on: .dwellExpired(bundleID: music))
        let distracted = SessionState.paused(reason: .distractionApp(bundleID: music))
        expect(engine.state == distracted, "a break-app dwell should pause the guess", &problems)
        engine.transition(on: .appActivated(bundleID: id, name: "Example IDE"))
        engine.transition(on: .overrideApplied(bundleID: id))
        expect(engine.state == distracted, "a disabled app must not end a distraction pause", &problems)
        engine.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
        expect(engine.state == .running, "an eligible work app can still end the pause", &problems)
        return problems
    }

    private static func appUseFacts() -> [String] {
        var problems: [String] = []
        let usage = StoryUsageBreakdown(focused: 170, tracked: 5620, insideSessions: 170,
                                         outsideSessions: 5450, uncoveredFocus: 0)
        let facts = StoryRailFigures.appUseFacts(usage, handsOn: 170)
        expect(facts == ["1h 32m recorded app use", "1h 30m outside sessions"],
               "match the individual sidebar buckets, got \(facts)", &problems)
        let paused = StoryUsageBreakdown(focused: 300, tracked: 300, insideSessions: 300,
                                         outsideSessions: 0, uncoveredFocus: 120)
        expect(StoryRailFigures.appUseFacts(paused, handsOn: 180) == ["5m recorded app use"],
               "a pause within a session is not outside it", &problems)
        return problems
    }

    private static func at(_ minutes: Double) -> Date { SelfTest.base.addingTimeInterval(minutes * 60) }

    private static func quietFocusedAppsAndBrowserVeto() -> [String] {
        var problems: [String] = []
        let window = (start: SelfTest.base, end: SelfTest.base.addingTimeInterval(900))

        // Fixed focused app (Gemini) with light typing (.passive) qualifies when option is on,
        // while .absent still scores 0.
        let gemini = [AppUsageSession(bundleID: "com.google.GeminiMacOS", appName: "Gemini",
                                      start: window.start, end: window.end)]
        let quietScorer = FocusScorer(allowQuietFocusedApps: true)
        let passiveGemini = quietScorer.score(segments: gemini, activity: .passive, window: window)
        SelfTest.expectClose(passiveGemini.value, 1.0,
                             "passive reading in a fixed focused app keeps full weight when option is on", &problems)
        let absentGemini = quietScorer.score(segments: gemini, activity: .absent, window: window)
        expect(absentGemini.value == 0, "absence never scores focus, got \(absentGemini.value)", &problems)

        // Default scorer keeps legacy 0.4 passive weight.
        let legacyPassive = FocusScorer().score(segments: gemini, activity: .passive, window: window)
        SelfTest.expectClose(legacyPassive.value, 0.4, "default FocusScorer retains 0.4 passive weight", &problems)

        // Passive Dia without video playback does not trigger media veto; with watchedApps it does.
        let diaAndCode = [
            AppUsageSession(bundleID: "company.thebrowser.dia", appName: "Dia",
                            start: window.start, end: window.start.addingTimeInterval(300)),
            AppUsageSession(bundleID: "com.example.t3code", appName: "T3 Code",
                            start: window.start.addingTimeInterval(300), end: window.end),
        ]
        let overrides = ["com.example.t3code": AppPurpose.coding.rawValue]
        let noVideo = FocusScorer(purposeOverrides: overrides, allowQuietFocusedApps: true, watchedApps: [])
            .score(segments: diaAndCode, activity: .passive, window: window)
        expect(noVideo.signals.mediaShare == 0 && noVideo.value >= FocusConstants.autoStartThreshold,
               "passive Dia without playback must not veto user-coded app, got value=\(noVideo.value) media=\(noVideo.signals.mediaShare)",
               &problems)
        let withVideo = FocusScorer(purposeOverrides: overrides, allowQuietFocusedApps: true,
                                    watchedApps: ["company.thebrowser.dia"])
            .score(segments: diaAndCode, activity: .passive, window: window)
        expect(withVideo.value == 0 && withVideo.signals.mediaShare > FocusConstants.mediaVetoShare,
               "confirmed watched browser still triggers media veto, got value=\(withVideo.value)", &problems)

        // User Coding overrides flow through AgentPresence and WorkTraffic.
        expect(AgentPresence.isWorkApp("com.example.t3code", overrides: overrides),
               "user Coding override makes app a work app for AgentPresence", &problems)
        expect(WorkTraffic.counts("com.example.t3code", used: [], watched: [], own: FocusConstants.bundleIdentifier,
                                  sending: true, overrides: overrides),
               "WorkTraffic counts network sending from a user-overridden Coding app", &problems)
        for builtIn in ["com.mitchellh.ghostty", "com.github.wez.wezterm", "net.kovidgoyal.kitty",
                        "com.openai.codex", "com.t3tools.t3code"] {
            expect(PurposeMap.purpose(for: builtIn, activity: .active) == .coding,
                   "\(builtIn) maps to coding by default", &problems)
            expect(CategoryManager.builtInMap[builtIn] == .work,
                   "\(builtIn) is work in CategoryManager", &problems)
            expect(AgentPresence.isWorkApp(builtIn),
                   "\(builtIn) is a work app in AgentPresence", &problems)
        }
        return problems
    }

    private static func autoSessionDwellAgentHoldAndHeartbeat() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let t0 = SelfTest.base
            let high = FocusScore(
                value: 0.9,
                signals: FocusSignals(focusedShare: 1.0, mediaShare: 0, activity: .active,
                                      switchesPerMinute: 0, attended: 300,
                                      dominantPurpose: .coding, dominantApp: "com.apple.dt.Xcode",
                                      dominantAppName: "Xcode"),
                explanation: "Xcode 5m")
            let low = FocusScore.zero

            // Custom 2-minute start dwell starts at 120s and backdates to t0.
            var detector = AutoSessionDetector(autoSessionPauseLimit: 600)
            detector.startDwell = 120
            expect(detector.evaluate(score: high, at: t0, sessionRunning: false,
                                     sessionWasAutoStarted: false, enginePaused: false) == .none,
                   "first reading anchors qualifying run", &problems)
            // Temporary dip while an agent works holds the run instead of discarding it.
            expect(detector.evaluate(score: low, at: t0.addingTimeInterval(60), sessionRunning: false,
                                     sessionWasAutoStarted: false, enginePaused: false,
                                     holdQualifyingRun: true) == .none,
                   "agent-held dip does not start early", &problems)
            let started = detector.evaluate(score: high, at: t0.addingTimeInterval(120), sessionRunning: false,
                                            sessionWasAutoStarted: false, enginePaused: false)
            if case .start(_, _, let backdatedTo, _) = started {
                expect(backdatedTo == t0, "held run preserved original t0 start, got \(backdatedTo)", &problems)
            } else {
                problems.append("expected .start at custom 120s dwell after agent-held pause, got \(started)")
            }

            // 1 Hz ticker fires automation heartbeat every 30s while observing a single app.
            let clock = TestClock(t0)
            let engine = SelfTest.makeEngine(clock)
            engine.store.autoSessionsEnabled = true
            let usage = AppUsageArchive(directory: SelfTest.scratchDirectory(), now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.test.own",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     now: { clock.value }, idle: .disabled, readDisplayAwake: { true })
            store.attach(tracker: tracker, usage: usage)
            tracker.appActivated(bundleID: "com.google.GeminiMacOS", name: "Gemini")
            var heartbeats = 0
            store.onAutomationHeartbeat = { heartbeats += 1 }
            for _ in 0..<60 {
                clock.advance(1)
                store.runTick()
            }
            expect(heartbeats == 2, "60 seconds in one app should fire 2 automation heartbeats, got \(heartbeats)",
                   &problems)
            return problems
        }
    }

    private static func storyChronologyBridgesShortIdleDropsSliversAndNamesOvernightLock() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: SelfTest.base)
        let start = day.addingTimeInterval(12 * 3_600) // 12:00 pm local

        // 1. Sub-5s residual sliver beside a session boundary is dropped.
        let session = SessionRecord(name: "Morning", workType: .deepWork,
                                    start: day.addingTimeInterval(1 * 3_600),
                                    end: day.addingTimeInterval(2 * 3_600),
                                    workSeconds: 3_600)
        let sliverUsage = [
            AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                            start: day.addingTimeInterval(1 * 3_600),
                            end: day.addingTimeInterval(2 * 3_600 + 0.4),
                            endReason: .idle),
            AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                            start: start, end: start.addingTimeInterval(600),
                            endReason: .appSwitch),
        ]
        let overnightEvents = [
            MachineEvent(kind: .lock, at: day.addingTimeInterval(2 * 3_600 + 240)),
            MachineEvent(kind: .displaySleep, at: day.addingTimeInterval(2 * 3_600 + 300)),
        ]
        let overnightMoments = StoryChronology.build(
            records: [session], running: nil, usage: sliverUsage,
            machineEvents: overnightEvents, day: day, now: start.addingTimeInterval(3_600))
        let hasTinyAppUse = overnightMoments.contains {
            if case .appUse(_, let s) = $0 { return s < AppUsageConstants.minimumSegment }
            return false
        }
        expect(!hasTinyAppUse, "sub-5s boundary slivers must not emit <1s loose app-use cards", &problems)

        // 2. Overnight (>1h) idle gap with lock/displaySleep is named "Mac locked", not "No input".
        let gapReasons = overnightMoments.compactMap { moment -> StoryGapReason? in
            if case .unrecorded(_, let reason) = moment { return reason }
            return nil
        }
        expect(gapReasons == [.machine(.lock)],
               "overnight idle gap with lock must read Mac locked, got \(gapReasons)", &problems)

        // 3. Short idle pauses (3m, 5m, 3m) bridge into one card with exact active seconds;
        //    a 90m pause stays separate, and 1m bridge keeps each 3m pause separate.
        let fragmented = [
            AppUsageSession(bundleID: "com.example.t3code", appName: "T3 Code",
                            start: start, end: start.addingTimeInterval(60), endReason: .idle),
            AppUsageSession(bundleID: "com.example.t3code", appName: "T3 Code",
                            start: start.addingTimeInterval(240), end: start.addingTimeInterval(360), endReason: .idle),
            AppUsageSession(bundleID: "com.example.t3code", appName: "T3 Code",
                            start: start.addingTimeInterval(660), end: start.addingTimeInterval(840), endReason: .idle),
            AppUsageSession(bundleID: "com.example.t3code", appName: "T3 Code",
                            start: start.addingTimeInterval(6_240), end: start.addingTimeInterval(6_840), endReason: .appSwitch),
        ]
        let bridged = StoryChronology.build(records: [], running: nil, usage: fragmented,
                                            day: day, now: start.addingTimeInterval(7_200),
                                            looseGapBridge: 300)
        let bridgedAppUses = bridged.compactMap { moment -> (DateInterval, TimeInterval)? in
            if case .appUse(let span, let seconds) = moment { return (span, seconds) }
            return nil
        }
        let bridgedGaps = bridged.compactMap { moment -> DateInterval? in
            if case .unrecorded(let span, _) = moment { return span }
            return nil
        }
        expect(bridgedAppUses.count == 2, "three short-idle stretches merge into one plus the later stretch, got \(bridgedAppUses.count)", &problems)
        if let first = bridgedAppUses.first {
            SelfTest.expectClose(first.1, 60 + 120 + 180, "bridged card preserves exact active seconds (360s)", &problems)
            SelfTest.expectClose(first.0.duration, 840, "bridged card spans from first start to last end", &problems)
        }
        expect(bridgedGaps.count == 1 && abs(bridgedGaps[0].duration - 5_400) < 1,
               "only the 90m pause emits a standalone gap, got \(bridgedGaps.count)", &problems)

        // Setting looseGapBridge to 60s disables bridging 3m pauses.
        let unbridged = StoryChronology.build(records: [], running: nil, usage: fragmented,
                                              day: day, now: start.addingTimeInterval(7_200),
                                              looseGapBridge: 60)
        let unbridgedCount = unbridged.filter { if case .appUse = $0 { return true }; return false }.count
        expect(unbridgedCount == 4, "1m loose bridge keeps all four stretches separate, got \(unbridgedCount)", &problems)

        // A systemLock or non-idle gap inside a 3m window must never bridge.
        let lockedBetween = [
            AppUsageSession(bundleID: "com.example.t3code", appName: "T3 Code",
                            start: start, end: start.addingTimeInterval(120), endReason: .systemLock),
            AppUsageSession(bundleID: "com.example.t3code", appName: "T3 Code",
                            start: start.addingTimeInterval(300), end: start.addingTimeInterval(480), endReason: .appSwitch),
        ]
        let splitOnLock = StoryChronology.build(records: [], running: nil, usage: lockedBetween,
                                                day: day, now: start.addingTimeInterval(600),
                                                looseGapBridge: 300)
        let lockedAppUses = splitOnLock.filter { if case .appUse = $0 { return true }; return false }.count
        expect(lockedAppUses == 2, "a systemLock boundary must never bridge, got \(lockedAppUses)", &problems)

        let unrecordedBetween = [
            AppUsageSession(bundleID: "com.example.t3code", appName: "T3 Code",
                            start: start, end: start.addingTimeInterval(120), endReason: .appSwitch),
            AppUsageSession(bundleID: "com.example.t3code", appName: "T3 Code",
                            start: start.addingTimeInterval(300), end: start.addingTimeInterval(480), endReason: .appSwitch),
        ]
        let splitOnUnknown = StoryChronology.build(records: [], running: nil, usage: unrecordedBetween,
                                                   day: day, now: start.addingTimeInterval(600),
                                                   looseGapBridge: 300)
        let unknownAppUses = splitOnUnknown.filter { if case .appUse = $0 { return true }; return false }.count
        expect(unknownAppUses == 2, "a non-idle unrecorded gap must never bridge, got \(unknownAppUses)", &problems)

        return problems
    }

    private static func logLooseAppUseAndUndoRestoresCleanly() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(at(120))
            let engine = SelfTest.makeEngine(clock)
            let usage = AppUsageArchive(directory: SelfTest.scratchDirectory(), now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.test.own",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     now: { clock.value }, idle: .disabled, readDisplayAwake: { true })
            store.attach(tracker: tracker, usage: usage)

            // Two stretches separated by a 3-minute idle pause (bridged into one 11m span with 8m active).
            _ = usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                             start: at(0), end: at(5), endReason: .idle))
            _ = usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                             start: at(8), end: at(11), endReason: .appSwitch))
            store.refresh()

            let span = DateInterval(start: at(0), end: at(11))
            let suggested = store.suggestedLogTarget(for: span)
            expect(suggested.workType == .deepWork && suggested.name == "Coding",
                   "Xcode stretch suggests Deep work / Coding, got \(suggested)", &problems)

            let reading = PowerObservation(timestamp: at(3), source: .external, percentage: 79,
                                           charging: .charging, boundary: .sourceChanged)
            store.ambientPower.append(reading, now: clock.value)
            let logged = store.logLooseAppUse(span: span, workType: suggested.workType, name: suggested.name)
            expect(logged, "logging loose app use should succeed", &problems)
            expect(engine.archive.records.count == 1, "archive holds one logged record", &problems)
            if let record = engine.archive.records.first {
                expect(store.sessionMetadata(for: record.id)?.power == [reading],
                       "logging outside use lost the recorded charger reading", &problems)
                SelfTest.expectClose(record.workSeconds, 8 * 60,
                                     "logged record counts exact 8m active time, not 11m wall span", &problems)
                expect(record.pausedSpans == [DateInterval(start: at(5), end: at(8))],
                       "internal 3m pause stored in pausedSpans, got \(String(describing: record.pausedSpans))",
                       &problems)
            }
            // Duplicate/overlapping log is refused cleanly.
            expect(!store.logLooseAppUse(span: span, workType: .deepWork),
                   "overlapping loose log must be refused", &problems)
            expect(store.editUndoKind == .addition("Coding"),
                   "Edit > Undo advertises Undo Log Session, got \(String(describing: store.editUndoKind))", &problems)

            // Undo removes the logged record and restores the loose outside-session card.
            expect(store.undoLastCorrection(), "Undo of logged session should succeed", &problems)
            expect(engine.archive.records.isEmpty, "Undo removes the logged record from archive", &problems)
            expect(store.ambientPower.observations(in: span) == [reading],
                   "Undo lost or duplicated an idle reading", &problems)
            let momentsAfterUndo = store.storyMoments(on: SelfTest.base)
            let hasLooseAgain = momentsAfterUndo.contains {
                if case .appUse(_, let s) = $0 { return abs(s - 8 * 60) < 1 }
                return false
            }
            expect(hasLooseAgain, "Undo restores the original outside-session card", &problems)
            guard store.logLooseAppUse(span: span, workType: .deepWork), let old = engine.archive.records.first,
                  store.removeSession(ActivitySnapshotChecks.daySession([old])),
                  store.logLooseAppUse(span: span, workType: .deepWork), let replacement = engine.archive.records.first
            else { problems.append("Could not remove and log the interval a second time"); return problems }
            let metadata = SessionMetadataArchive(directory: engine.archive.dataDirectoryURL)
            let copied = metadata.metadata(for: replacement.id)?.power ?? []
            expect(old.id != replacement.id && copied.count == 1 && copied.first?.sameReading(as: reading) == true
                   && metadata.metadata(for: old.id)?.power.first?.sameReading(as: reading) == true,
                   "removal and re-logging lost a power reading or damaged Undo", &problems)
            expect(metadata.recordAmbientPower([reading], for: replacement.id) == .saved
                   && metadata.metadata(for: replacement.id)?.power == copied,
                   "a repeated import duplicated an ambient sample", &problems)
            return problems
        }
    }

    private static func newSettingsOptionsPersistAndRestoreDefaults() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-cat-options-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let prefs = PersistenceStore(defaults: defaults)
            let model = SettingsModel(store: prefs, isTrackingEnabled: true,
                                      onChange: {}, onTrackingChanged: { _ in })
            expect(model.autoStartDwell == FocusConstants.autoStartDwell
                   && model.autoSessionsIncludeQuietReading
                   && model.looseGapBridge == FocusConstants.defaultLooseGapBridge,
                   "defaults match documented baselines", &problems)

            model.autoStartDwell = 120
            model.autoSessionsIncludeQuietReading = false
            model.looseGapBridge = 60

            let reloaded = SettingsModel(store: PersistenceStore(defaults: defaults), isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            expect(reloaded.autoStartDwell == 120
                   && !reloaded.autoSessionsIncludeQuietReading
                   && reloaded.looseGapBridge == 60,
                   "new automation and Story options survive reload", &problems)

            reloaded.restoreDefaults(for: [.automatic, .story])
            expect(reloaded.autoStartDwell == FocusConstants.autoStartDwell
                   && reloaded.autoSessionsIncludeQuietReading
                   && reloaded.looseGapBridge == FocusConstants.defaultLooseGapBridge,
                   "Restore Defaults resets new automation and Story options cleanly", &problems)

            // Verify Settings search finds the new options on the right pages.
            expect(SettingsSearchEngine.search("Start automatic session after").first?.entry.page == .automation,
                   "search finds Start automatic session after on Automation", &problems)
            expect(SettingsSearchEngine.search("Group loose app use across pauses").first?.entry.page == .story,
                   "search finds Group loose app use across pauses on Story & History", &problems)
            return problems
        }
    }
}
