import AppKit
import Combine
import SwiftUI

/// Lifecycle and the ownership graph. Owns the engine and every system monitor;
/// the SwiftUI scenes read state through `SessionStore`.
final class AppCoordinator: NSObject, NSApplicationDelegate {

    let engine: SessionEngine
    private let monitor = EventMonitor()
    /// Why recording stopped and started again: sleep, lock, quit, crash.
    private let machineEvents = MachineEventRecorder()
    let usage = AppUsageArchive()
    private(set) lazy var tracker = AppUsageTracker(
        archive: usage,
        isEnabled: engine.store.isUsageTrackingEnabled)
    /// Readable so a surface can say why ⌃⌥Space does nothing: its `status`
    /// is published, and tells VoiceOver's claim on the chord apart from
    /// another app's.
    let hotKey = HotKeyMonitor()
    let parkHotKey = HotKeyMonitor(hotKeyID: 3, initialShortcut: nil)
    @MainActor private lazy var parkWorkPanel = ParkWorkPanel(store: store)
    #if !MAS_BUILD
    let waitingAgentHotKey = HotKeyMonitor(hotKeyID: 2, initialShortcut: nil)
    #endif
    private let powerMonitor = PowerSourceMonitor()
    /// The engine is restored here, not in `applicationDidFinishLaunching`:
    /// SwiftUI draws the menu-bar label first, which builds the store, and the
    /// store's first refresh pruned metadata against an engine that was still
    /// idle. Every launch deleted the running session's power readings.
    private(set) lazy var store: SessionStore = {
        restoreEngineOnce()
        // The real input counters too: a store built for a check or a gallery
        // keeps the plain idle timer, whatever the Mac running it is doing.
        let created = SessionStore(engine: engine, powerMonitor: powerMonitor, idle: .system)
        // The engine's own preferences, `UserDefaults.standard`: the site signal's consent and the AI switch live beside them.
        #if !MAS_BUILD
        created.installSiteSignal(defaults: .standard)
        #endif
        created.installCategoryAssistant(defaults: .standard)
        return created
    }()
    /// The Site signal panel's model, on the preferences the store's reader was installed with above.
    private(set) lazy var siteSignal = SiteSignalModel.live(defaults: .standard)
    /// Opt-in structured AI agent activity & handoff model (off by default).
    private(set) lazy var agentActivity = AgentActivityModel.live(defaults: .standard)
    /// Opt-in memory-only calendar reader for free time before meetings (off by default).
    private(set) lazy var calendarAccess = CalendarAccess.live(
        isEnabled: { [weak self] in self?.engine.store.useCalendar ?? false })
    /// Live permission status and guided repair for onboarding and Settings.
    private(set) lazy var permissions: PermissionsModel = PermissionsModel.live(
        haptics: haptics,
        isHapticsEnabled: { [weak self] in self?.engine.store.hapticsEnabled ?? false },
        enableHaptics: { [weak self] in self?.settings.hapticsEnabled = true },
        siteSignalState: { [weak self] in self?.siteSignal.state ?? .unavailable },
        calendarStatus: { [weak self] in self?.calendarAccess.permissionStatus ?? .notEnabled },
        isCalendarEnabled: { [weak self] in self?.engine.store.useCalendar ?? false })
    private var engineRestored = false
    /// The status item's view of the store: republishes only what it shows.
    private(set) lazy var menuBarLabel = MenuBarLabelModel(store: store)
    /// The Session menu's view of the store, on the same terms.
    private(set) lazy var sessionCommandState = SessionCommandState(store: store)
    /// Pulses the trackpad and an MX Master 4 with notices while the setting
    /// is on. Reads the setting at each pulse, so the switch takes effect at once.
    private(set) lazy var haptics = HapticPlayer(
        isEnabled: { [weak self] in self?.engine.store.hapticsEnabled ?? false },
        mouse: {
            #if MAS_BUILD
            return NoOpMouseHapticLink()
            #else
            return MXMaster4Link()
            #endif
        }(),
        profile: { [weak self] in self?.engine.store.hapticProfile ?? .standard })
    /// The Settings window's model. Writes go to the same preferences the
    /// engine reads; `onChange` refreshes every surface that shows them.
    private(set) lazy var settings: SettingsModel = SettingsModel(
        store: engine.store,
        isTrackingEnabled: engine.store.isUsageTrackingEnabled,
        onChange: { [weak self] in self?.store.refresh() },
        onTrackingChanged: { [weak self] in self?.store.setTrackingEnabled($0) },
        onAppearanceChanged: { [weak self] in self?.applyApplicationAppearance($0) },
        onPresenceChanged: { [weak self] in self?.applyPresence() },
        onActivityRulesChanged: { [weak self] in self?.ruleConfigurationChanged() },
        onLoginItemChanged: { [weak self] in self?.permissions.refresh() },
        // A method, not a closure that reads `mainWindow`, so the two lazy
        // properties never become each other's dependency.
        replayWelcome: { [weak self] in self?.replayWelcome() },
        resumeWelcome: { [weak self] chapter in self?.replayWelcome(from: chapter) },
        openAsk: { [weak self] in self?.openAskFromSettings() },
        diagnostics: .live(usage: usage, sessions: engine.archive),
        installedAppCatalog: InstalledAppCatalog(observed: { [weak self] in
            guard let self else { return [] }
            var names: [String: String] = [:]
            for session in self.usage.sessions { names[session.bundleID] = session.appName }
            return names.map { InstalledApplication(bundleID: $0.key, name: $0.value,
                                                      url: nil, isInstalled: false) }
        }),
        haptics: haptics)
    /// One route object for the window, menu popover, commands and deep links.
    /// It always opens on the day's story.
    @MainActor private(set) lazy var mainWindow = MainWindowModel(opening: .story, store: store, settings: settings)

    /// The welcome. Always present so the window and the menu bar can observe
    /// it; it draws nothing until `begin()`. Whatever ends it — reading it
    /// through, stepping past or skipping — is written down as answered.
    private(set) lazy var firstRun = FirstRunCoach { [weak self] in
        self?.engine.store.hasOnboarded = true
        self?.engine.store.welcomeLeftAt = nil
    }

    /// Opening the app again while it runs, from Finder, Spotlight or the
    /// Dock. The scene observes it: only SwiftUI can open its window.
    let reopenRequests = PassthroughSubject<Void, Never>()
    /// The updater starts with the first thing that asks for it (the menu's
    /// command, or launch) and only ever in the running app.
    #if !MAS_BUILD
    private(set) lazy var updater = AppUpdater()
    #endif
    private let backups = BackupScheduler()
    /// A second copy launched while this one runs asks it to come forward.
    private var secondLaunchObserver: NSObjectProtocol?
    private var sheetQuitObserver: NSObjectProtocol?
    private var appearanceObservation: NSKeyValueObservation?
    private var osThemeObserver: NSObjectProtocol?
    /// SwiftUI's window actions, handed over by the scene. They live here, not
    /// in the menu bar icon's view, so they still work with the icon hidden.
    var windowOpener: WindowOpener?
    var windowRequests: Set<AnyCancellable> = []
    /// Whether the main window is open: shown, or minimised to the Dock.
    var mainWindowOpen = false {
        didSet { if mainWindowOpen != oldValue { applyPresence() } }
    }
    /// Whether the Settings window is open: shown, or minimised to the Dock.
    var settingsWindowOpen = false {
        didSet { if settingsWindowOpen != oldValue { applyPresence() } }
    }
    /// True while either the main window or Settings is open.
    var anyWindowOpen: Bool { mainWindowOpen || settingsWindowOpen }

    /// Input density, fed only at event boundaries — app activation, lock,
    /// unlock, wake — and never on a timer. A repeating timer would be the only
    /// polling in the app and would hold the process off App Nap for a signal
    /// that is consumed just once, when a stretch ends.
    let density = InputDensity()
    private let inputCounters = InputCounters()
    private let densityIdle = IdleMonitor()

    // MARK: - Automatic sessions and rewards

    private var detector = AutoSessionDetector(autoSessionPauseLimit: FocusConstants.defaultAutoSessionPauseLimit)
    private lazy var activityAutomation = ActivityAutomation(
        scheduler: MainActivityDeadlineScheduler(),
        input: { [weak self] in self?.activityRuleInput() ?? ActivityRuleInput.disabled },
        apply: { [weak self] result in
            Task { @MainActor in self?.applyActivityRuleResult(result) }
        })
    /// Lazy because `RewardHUD` is main-actor isolated and this delegate is
    /// not; every access below is already on the main thread.
    @MainActor private lazy var hud = RewardHUD()
    @MainActor private var pendingGoalMoment: (day: Date, target: TimeInterval)?
    /// Break reminders and the break-over moment, which carry buttons.
    @MainActor private lazy var breakHUD = BreakHUD()
    /// True while `breakHUD` currently shows a Pomodoro work-complete notice,
    /// so `onPomodoroHUDDismiss` never dismisses an unrelated break HUD.
    @MainActor private var showingPomodoroHUD = false
    #if DAYBOOK_VERIFICATION
    /// Holds the `--preview-away card` window so it is not released.
    @MainActor private var previewWindow: NSWindow?
    #endif
    /// Whether the screen is locked, as the notifications have told us. A
    /// display waking behind a lock — a notification, a lid opened to a
    /// password field, a dark wake — is not the user back; the unlock is.
    private var screenLocked = false
    private var machineSleeping = false
    private var lastUnlockAt: Date?
    private var lastLockAt: Date?
    private var powerOffAnnouncedAt: Date?
    private var foregroundGeneration: UInt64 = 0
    /// Puts the away question where the user is. Lazy for the same reason as
    /// the HUD: main-actor isolated, first touched on the main thread.
    @MainActor private lazy var awayPrompter = AwayPrompter(
        store: store, fullPromptAfter: { [weak self] in self?.engine.store.fullPromptAfter },
        playHaptic: { [weak self] in self?.haptics.play($0) })
    /// When the focused-app-plus-music combination began, or nil when it is not
    /// currently holding. Reset the moment either half stops being true.
    private var musicPairingSince: Date?
    /// The app whose behaviour justified the running automatic session. Kept so
    /// the outcome — kept or undone — can be credited to the right app.
    private var autoStartedFor: String?
    /// The rules were edited and a session one of them started is still to
    /// be checked against them.
    private var rulesEdited = false
    private var lastScoredApp: String?

    /// Set from the players' own distributed notifications. Both are broadcast
    /// publicly and need no permission; neither carries anything but playback
    /// state, which is all this reads.
    private var music = MusicPlayback()
    private var musicIsPlaying: Bool { music.isPlaying }

    private func observeMusicPlayback() {
        let center = DistributedNotificationCenter.default()
        for name in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            center.addObserver(forName: Notification.Name(name), object: nil,
                               queue: .main) { [weak self] note in
                guard let self else { return }
                self.music.update(player: name, state: note.userInfo?["Player State"] as? String)
                if !self.music.isPlaying { self.musicPairingSince = nil }
            }
        }
    }

    /// Runs after every input sample, on the same event boundaries. No timer:
    /// the app's only repeating timer remains the one-second session ticker.
    /// The workspace notifications that drive this already arrive on the main
    /// thread, but their closures are not actor-isolated, so the hop is what
    /// tells the compiler what is already true.
    private func scheduleAutomation() {
        Task { @MainActor [weak self] in self?.evaluateAutomation() }
    }

    @MainActor private func evaluateAutomation() {
        // While a decision is pending the app has asked the user a question, and
        // must not answer it on their behalf by starting or ending sessions.
        // Everything else still runs: returning here outright also skipped the
        // flush below, so background recording stopped dead for as long as the
        // card went unanswered — the app reported "at the Mac 0m" through five
        // minutes of real use.
        let decisionPending: Bool
        if case .awaitingUserDecision = engine.state { decisionPending = true }
        else { decisionPending = false }

        tracker.flush()
        let moment = Date()
        // The store's view, not a second one: it is keyed on the revision the
        // flush just moved, so it is rebuilt now, once, and shared.
        let usageSnapshot = store.effectiveUsageSnapshot ?? AppUsageSnapshot(archive: usage, tracker: tracker)
        let window = (start: moment.addingTimeInterval(-FocusConstants.focusWindow),
                      end: moment)
        let scorer = FocusScorer(
            purposeOverrides: engine.store.purposeOverrides,
            allowQuietFocusedApps: engine.store.autoSessionsIncludeQuietReading,
            watchedApps: store.currentWatchedApps)
        let score = scorer.score(segments: usageSnapshot.sessions, activity: density.activity, window: window,
                                 endOrdered: usageSnapshot.isEndOrdered)

        // Read the current allowance for the next pause. A pause already in
        // progress keeps the deadline it was given.
        detector.autoSessionPauseLimit = engine.store.autoSessionPauseLimit
        detector.startDwell = engine.store.autoStartDwell
        // Learned per app: sessions the user keeps make the app quicker to
        // start for that app, sessions they undo make it slower.
        let learner = PurposeLearner(signals: engine.store.autoStartLearning)
        detector.startThreshold = learner.startThreshold(for: score.signals.dominantApp)

        let rules = engine.store.automationMode == .activityRules ? activityRuleInput(at: moment) : nil
        if let rules {
            activityAutomation.observe(rules)
        } else {
            activityAutomation.cancel()
            store.presentActivityChoice(nil)
        }

        // Nor does it evaluate on a break, while locked/sleeping/awaiting
        // presence, during Step Away, or while handed off to an agent: the
        // heuristic must never send `.manualPause` behind a lock or kill a
        // declared Hand-Off.
        let absentFromDesk = screenLocked || machineSleeping || store.isAwaitingPresence
            || store.isAway || engine.isHandedOff
        endSessionOfDeletedRuleIfNeeded(absent: absentFromDesk)
        let held = engine.state == .idle
            && Self.automaticStartsHeld(store: store, at: moment, usage: usageSnapshot)
        let mayEvaluate = engine.store.usesFocusDetector && !decisionPending && !store.isOnBreak && !absentFromDesk
            && !held
        if mayEvaluate, let rules, engine.state == .idle {
            lastScoredApp = rules.foregroundBundleID
            let decision = detector.evaluateUnassigned(
                rules, visit: tracker.usageOverlaySessions().last, scorer: scorer,
                activity: density.activity, learner: learner, holdQualifyingRun: store.isAgentActivelyWorking)
            apply(decision)
        } else if mayEvaluate && (engine.state == .idle || engine.activeProvenance.origin != .rule) {
            // A paused session is still open. Only a pause the detector
            // owns can qualify for an automatic resume or timeout.
            var decisionScore = score
            // A start or a resume is decided on the current stretch of work
            // alone; the app before it would dilute it for ten minutes.
            let resuming = engine.automaticPause != nil
            if engine.state == .idle || resuming {
                decisionScore = scorer.startScore(
                    segments: usageSnapshot.sessions, activity: density.activity, at: moment,
                    lookBack: detector.startDwell + FocusConstants.focusWindow,
                    notBefore: resuming ? nil : store.recordedUntil(moment),
                    resumingUnder: resuming ? rules : nil, endOrdered: usageSnapshot.isEndOrdered)
                detector.startThreshold = learner.startThreshold(for: decisionScore.signals.dominantApp)
            }
            lastScoredApp = decisionScore.signals.dominantApp
            let working = store.isAgentActivelyWorking
            let decision = detector.evaluate(score: decisionScore, at: moment,
                                             sessionRunning: engine.state != .idle,
                                             sessionWasAutoStarted: engine.activeIsAuto,
                                             enginePaused: engine.state.isPaused,
                                             automaticPause: engine.automaticPause,
                                             holdQualifyingRun: working,
                                             agentKeepsRunning: working && engine.store.agentQuietPolicy.keepsSessionRunning)
            apply(decision)
        } else if !absentFromDesk || engine.state == .idle || !engine.store.usesFocusDetector
                    || store.isOnBreak || decisionPending {
            // Never let the score detector manage a rule-owned session.
            // An interruption discards pending time but preserves Undo.
            detector.suspend()
        }
        evaluateRewards(score: score, at: moment, usageSnapshot: usageSnapshot)
    }

    /// The detector's own answer to whether a trip to another app is too long
    /// to be saved with the session it is running, for a Stop, a lock or a quit
    /// that comes before its next look.
    private func tripUnderWay(at moment: Date) -> Date? {
        guard engine.store.usesFocusDetector, engine.activeProvenance.origin != .rule,
              !(store.isAgentActivelyWorking && engine.store.agentQuietPolicy.keepsSessionRunning) else { return nil }
        tracker.flush()
        guard let usageSnapshot = store.effectiveUsageSnapshot else { return nil }
        let scorer = FocusScorer(
            purposeOverrides: engine.store.purposeOverrides,
            allowQuietFocusedApps: engine.store.autoSessionsIncludeQuietReading,
            watchedApps: store.currentWatchedApps)
        let score = scorer.score(segments: usageSnapshot.sessions, activity: density.activity,
                                 window: (moment.addingTimeInterval(-FocusConstants.focusWindow), moment),
                                 endOrdered: usageSnapshot.isEndOrdered)
        return detector.tripUnderWay(score: score, at: moment)
    }

    /// Ends the session of a rule the person has just deleted, once there is
    /// someone to tell. Asked only after an edit to the rules.
    @MainActor private func endSessionOfDeletedRuleIfNeeded(absent: Bool) {
        guard rulesEdited, !absent, !store.automationWaits else { return }
        rulesEdited = false
        guard let name = store.endSessionOfDeletedRule() else { return }
        hud.show(title: name.isEmpty ? "Session ended" : "\(name) session ended",
                 detail: "You deleted the rule that started it.",
                 symbolName: "stop.circle.fill", undo: nil)
    }

    private func ruleConfigurationChanged() {
        rulesEdited = true
        if engine.store.usesFocusDetector { detector.cancelQualification() }
        else { detector.suspend() }
        activityAutomation.cancel()
        store.presentActivityChoice(nil)
        scheduleAutomation()
    }

    /// The unbroken recorded run ending now. Only the last day is merged: a
    /// record that ends before it can join the run only if the run reaches
    /// back that far, and then the whole history is merged instead. Merging
    /// all of it on every automation pass grew with uncapped history.
    static func recentCoverage(_ sessions: [AppUsageSession], endingAt moment: Date,
                               endOrdered: Bool = false) -> DateInterval? {
        let horizon = moment.addingTimeInterval(-24 * 3_600)
        func intervals(_ from: [AppUsageSession]) -> [DateInterval] {
            from.compactMap { session in
                guard session.end >= session.start,
                      session.end.timeIntervalSince(session.start).isFinite else { return nil }
                return DateInterval(start: session.start, end: session.end)
            }
        }
        let recentSessions: [AppUsageSession]
        if endOrdered {
            var tail: [AppUsageSession] = []
            for session in sessions.reversed() {
                if session.end < horizon { break }
                tail.append(session)
            }
            recentSessions = tail.reversed()
        } else {
            recentSessions = sessions.filter { $0.end >= horizon }
        }
        let recent = ActivityAccounting.contiguousCoverage(
            intervals(recentSessions), endingAt: moment)
        guard let recent, recent.start <= horizon.addingTimeInterval(1) else { return recent }
        return ActivityAccounting.contiguousCoverage(intervals(sessions), endingAt: moment)
    }

    /// Shared hold gate for both focus-detector and activity-rule automatic
    /// starts. Crossing the finish line does not hold automatic sessions.
    static func automaticStartsHeld(store: SessionStore, at moment: Date,
                                    usage: AppUsageSnapshot) -> Bool {
        store.automaticStartsHeld(at: moment, usage: usage)
    }

    static func makeActivityRuleInput(store: SessionStore,
                                      tracker: AppUsageTracker,
                                      usage: AppUsageArchive,
                                      at moment: Date,
                                      presence: ActivityPresence,
                                      frontmost: String?,
                                      foregroundGeneration: UInt64,
                                      decisionPending: Bool) -> ActivityRuleInput {
        let engine = store.engine
        let snapshot = store.effectiveUsageSnapshot ?? AppUsageSnapshot(archive: usage, tracker: tracker)
        let coverage = Self.recentCoverage(snapshot.sessions, endingAt: moment, endOrdered: snapshot.isEndOrdered)
        let controlsAreForeground = frontmost == FocusConstants.bundleIdentifier
        let held = Self.automaticStartsHeld(store: store, at: moment, usage: snapshot)
        return ActivityRuleInput(timestamp: moment,
            foregroundBundleID: tracker.currentBundleID,
            foregroundIsActive: frontmost == tracker.currentBundleID,
            controlsAreForeground: controlsAreForeground,
            foregroundGeneration: foregroundGeneration,
            presence: presence, trackingEnabled: tracker.isEnabled,
            automationEnabled: engine.store.automationMode == .activityRules && !held,
            ruleVersion: engine.store.activityRuleVersion,
            rules: engine.store.activityRules, ownership: store.activityOwnership,
            pendingManualState: decisionPending || store.hasPendingManualActivityState,
            recordingCoverage: coverage)
    }

    private func activityRuleInput(at moment: Date = Date()) -> ActivityRuleInput {
        let presence: ActivityPresence
        if screenLocked { presence = .locked }
        else if machineSleeping { presence = .sleeping }
        else if case .paused(reason: .away) = engine.state { presence = .away }
        // A break is stepping away: no rule starts or switches anything under it.
        else if store.isOnBreak { presence = .away }
        else { presence = .present }
        return Self.makeActivityRuleInput(
            store: store,
            tracker: tracker,
            usage: usage,
            at: moment,
            presence: presence,
            frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            foregroundGeneration: foregroundGeneration,
            decisionPending: decisionPending)
    }

    private var decisionPending: Bool {
        if case .awaitingUserDecision = engine.state { return true }
        return false
    }

    @MainActor private func applyActivityRuleResult(_ result: ActivityRuleResult) {
        switch result {
        case .ambiguous(let choice):
            store.presentActivityChoice(choice)
        case .start(let action):
            guard let record = store.applyAutomaticActivity(action) else { return }
            let verb = engine.activeThreadWasContinued ? "continued" : "started"
            hud.show(title: "\(action.ruleName) session \(verb)", detail: action.reason,
                     symbolName: "play.circle.fill",
                     undo: { [weak self] in
                        _ = self?.store.undoAutomaticActivity(
                            expectedRecordID: record.resultingRecordID)
                     })
            haptics.play(.notice)
        case .none, .deadline:
            if activityAutomation.pendingChoice == nil && store.pendingActivityChoice != nil {
                store.presentActivityChoice(nil)
            }
        }
    }

    @MainActor private func apply(_ decision: AutoDecision) {
        switch decision {
        case .none:
            break
        case .start(let guessedType, let name, let backdatedTo, let because):
            // What the user filed this app under lately beats the purpose
            // table's guess.
            let workType = engine.categories.learnedWorkType(for: lastScoredApp) ?? guessedType
            // Nothing started, nothing to announce or learn from.
            guard store.canApplyGuess(from: backdatedTo),
                  store.startAutomatically(workType: workType, name: name,
                                           backdatedTo: backdatedTo, because: because) else { return }
            autoStartedFor = lastScoredApp
            // Deliberately not gated on `rewardsEnabled`: this is a notice about
            // something the app did to the user's history, and the HUD carries
            // the only Undo. Silently inventing sessions with no way back is
            // worse than an unwanted congratulation.
            hud.show(title: name.isEmpty ? "Focus session started"
                                          : "\(name) session started",
                     detail: because,
                     symbolName: "play.circle.fill",
                     undo: { [weak self] in self?.store.undoAutoSession() })
            haptics.play(.notice)
        case .pause(let pause, let because):
            store.pauseAutomatically(pause)
            Diagnostics.log("auto-paused: \(because)", level: .info)
        case .resume(let began):
            store.resumeAutomatically(from: began)
        case .end(let stopped, let because):
            // The engine already clamped the cutoff when accepting the pause.
            // A refused save keeps the same pause for the next observation.
            guard store.stopAutomatically(endingAt: stopped) else {
                Diagnostics.log("auto-end refused: \(because)", level: .info)
                return
            }
            // Ending naturally is the user having let it stand.
            engine.store.autoStartLearning = PurposeLearner(
                signals: engine.store.autoStartLearning).recordingKept(autoStartedFor)
            autoStartedFor = nil
            detector.reset()
            // `stop()` fires `onStateChanged`, which already refreshes; a second
            // pass re-runs the month-long rollup for nothing.
            Diagnostics.log("auto-ended: \(because)", level: .info)
        }
    }

    @MainActor private func evaluateRewards(score: FocusScore, at moment: Date,
                                            usageSnapshot: AppUsageSnapshot) {
        if engine.store.rewardsEnabled { updateMusicPairing(score: score, at: moment) }
        guard let rewards = evaluateEarnedMoments(at: moment), !rewards.isRateLimited else { return }

        let context = RewardContext(
            focusedToday: engine.todayTotal,
            sameWeekdayLastWeek: engine.archive.focusedSameWeekdayLastWeek(),
            streak: engine.currentStreak(),
            // The record before this session, the one it has to beat. The best
            // the screens show counts the running session, so it is never below
            // the streak and could never be passed.
            bestStreak: engine.archive.bestStreak(),
            // Reuse the store's live GoalProgress (same evidence, pace window,
            // and cached typical) instead of rescanning 14 days on every app switch.
            goal: store.goal,
            endedMedia: recentlyEndedMedia(before: moment,
                                           usage: usageSnapshot.sessions),
            musicPairing: musicPairingSince.map { moment.timeIntervalSince($0) })

        guard let reward = rewards.next(for: context), reward.kind != .goalReached else { return }
        engine.store.rewardLog = rewards.recording(reward)
        hud.show(title: reward.title, detail: reward.detail,
                 symbolName: reward.symbolName, undo: nil)
        haptics.play(HapticMoment(reward: reward.kind))
    }

    /// The one HUD also carries Undo and break notices. The regular automation
    /// events and the manual-session heartbeat use the same delivery gate.
    @MainActor @discardableResult private func evaluateEarnedMoments(at moment: Date) -> RewardEngine? {
        let present = !screenLocked && !machineSleeping && !store.isAway && !store.isAwaitingPresence
        let displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        return Self.evaluateEarnedMoments(
            store: store,
            hud: hud,
            hasBreakHUD: breakHUD.isVisible,
            present: present,
            displayAsleep: displayAsleep,
            idleSeconds: densityIdle.idleSeconds(),
            at: moment,
            pendingGoalMoment: &pendingGoalMoment,
            openDayReview: { [weak self] day in
                guard let self else { return }
                self.mainWindow.openDayReview(day)
                self.windowOpener?.reopen()
            },
            playHaptic: { [weak self] in self?.haptics.play($0) })
    }

    @MainActor @discardableResult
    static func evaluateEarnedMoments(store: SessionStore,
                                      hud: RewardHUD,
                                      hasBreakHUD: Bool,
                                      present: Bool,
                                      displayAsleep: Bool,
                                      idleSeconds: TimeInterval,
                                      at moment: Date,
                                      pendingGoalMoment: inout (day: Date, target: TimeInterval)?,
                                      openDayReview: @escaping (Date) -> Void,
                                      playHaptic: (HapticMoment) -> Void = { _ in }) -> RewardEngine? {
        let engine = store.engine
        hud.dismissOutdatedStory(resolving: store.resolveAwardStory)
        // An automatic stop can reach the engine before the store has excluded
        // the backdated tail from its published goal figure.
        let active = engine.state != .idle || store.state != .idle
        let enabled = engine.store.rewardsEnabled
        if !active || !enabled { store.observeEarnedAwards() }
        let rewards = RewardEngine(log: engine.store.rewardLog, now: { moment })
        let goal = rewards.goalMoment(store.goal)
        let inCall = !active && present && store.isInCall
        if active || inCall || !present { hud.dismissCelebration() }

        guard enabled else {
            if let goal { engine.store.rewardLog = rewards.recording(goal) }
            pendingGoalMoment = nil
            hud.dismissCelebration(includingFinishLine: false)
            evaluateFinishLine(store: store, hud: hud, hasBreakHUD: hasBreakHUD,
                               at: moment, active: active, present: present,
                               displayAsleep: displayAsleep, idleSeconds: idleSeconds,
                               inCall: inCall, openDayReview: openDayReview, playHaptic: playHaptic)
            return nil
        }

        let calendar = store.periodCalendar
        let today = calendar.startOfDay(for: moment)
        if goal != nil, pendingGoalMoment == nil { pendingGoalMoment = (today, store.goal.goal) }
        guard RewardEngine.permitsCelebration(isSessionActive: active, isInCall: inCall,
                                              hasHUD: hud.isVisible || hud.offersUndo, isPresent: present) else { return nil }

        if rewards.canShowEarning {
            // A session or call can run past midnight. Confirm that the finished
            // record still proves the earlier goal before showing its moment.
            if let pending = pendingGoalMoment, pending.day < today {
                pendingGoalMoment = nil
                let credit = store.focusedActiveSeconds(on: pending.day)
                if let earlier = rewards.goalMoment(on: pending.day, goal: pending.target, credit: credit) {
                    engine.store.rewardLog = rewards.recording(earlier, earnedOn: pending.day)
                    hud.showCelebration(earlier)
                    playHaptic(.awardEarned)
                    return nil
                }
            }
            if let goal {
                pendingGoalMoment = nil
                engine.store.rewardLog = rewards.recording(goal)
                hud.showCelebration(goal)
                playHaptic(.awardEarned)
                return nil
            }
            if pendingGoalMoment?.day == today { pendingGoalMoment = nil }

            if let award = store.nextAwardCelebration(), store.settleAwardCelebration(award) {
                var log = engine.store.rewardLog
                log[RewardEngine.awardLogKey] = moment
                engine.store.rewardLog = log
                hud.showCelebration(Reward(kind: .milestone, title: award.title,
                                           detail: award.earningLine(asOf: moment),
                                           symbolName: award.symbolName, award: award))
                playHaptic(.awardEarned)
                return nil
            }
        }

        if store.isAfterFinishLine(at: moment) {
            evaluateFinishLine(store: store, hud: hud, hasBreakHUD: hasBreakHUD,
                               at: moment, active: active, present: present,
                               displayAsleep: displayAsleep, idleSeconds: idleSeconds,
                               inCall: inCall, openDayReview: openDayReview, playHaptic: playHaptic)
            return nil
        }
        return rewards.canShowEarning ? rewards : nil
    }

    @MainActor private static func evaluateFinishLine(store: SessionStore,
                                                      hud: RewardHUD,
                                                      hasBreakHUD: Bool,
                                                      at moment: Date,
                                                      active: Bool,
                                                      present: Bool,
                                                      displayAsleep: Bool,
                                                      idleSeconds: TimeInterval,
                                                      inCall: Bool,
                                                      openDayReview: @escaping (Date) -> Void,
                                                      playHaptic: (HapticMoment) -> Void) {
        let reachesPerson = finishLineReachesPerson(
            reachesScreen: present && !displayAsleep,
            idleSeconds: idleSeconds)
        let decision = store.finishLineMomentDecision(
            at: moment,
            isSessionActive: active,
            isInCall: inCall,
            hasBreakHUD: hasBreakHUD,
            hasHUD: hud.isVisible || hud.offersUndo,
            isAbsent: !reachesPerson)
        guard decision == .show,
              let content = store.finishLineMomentContent(at: moment) else { return }
        store.settleFinishLineMoment(on: moment)
        hud.showFinishLine(title: content.title, detail: content.detail) {
            openDayReview(content.day)
        }
        playHaptic(.awardEarned)
    }

    /// Music counts only while a focused app is actually frontmost — a playlist
    /// running behind a film is not "focused work with music".
    ///
    /// `musicIsPlaying` is set by the players' own broadcast notifications, not
    /// inferred from the app being open: Spotify launching at login and sitting
    /// paused all day is not music playing, and claiming otherwise would be the
    /// fabrication this app refuses everywhere else. With no notification ever
    /// received the flag stays false and the reward simply never fires.
    private func updateMusicPairing(score: FocusScore, at moment: Date) {
        if musicIsPlaying && score.signals.dominantPurpose.isFocused {
            if musicPairingSince == nil { musicPairingSince = moment }
        } else {
            musicPairingSince = nil
        }
    }

    /// A media stretch that closed in the last minute. Anything older has
    /// already been reported or missed; re-reporting it would be a lie about
    /// when it happened.
    private func recentlyEndedMedia(before moment: Date,
                                    usage: [AppUsageSession]) -> (appName: String,
                                                                  seconds: TimeInterval)? {
        let overrides = engine.store.purposeOverrides
        // `endReason == .stillOpen` means the tracker split an ongoing stretch
        // for bookkeeping, not that the user stopped watching. Without this the
        // HUD says "hope you enjoyed it" while the film is still playing.
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let recent = usage.last {
            moment.timeIntervalSince($0.end) < 60 && moment >= $0.end
                && $0.endReason != .stillOpen
                && $0.bundleID != frontmost
                && PurposeMap.purpose(for: $0.bundleID, activity: .passive,
                                      overrides: overrides) == .media
        }
        guard let recent else { return nil }
        return (recent.appName, recent.seconds)
    }

    /// Reads three integers. Called only from handlers that were going to run
    /// anyway, so it adds no wakeups.
    private func sampleInput(absent: Bool = false) {
        density.record(InputSample(at: Date(),
                                   keys: inputCounters.keys(),
                                   clicks: inputCounters.clicks(),
                                   scrolls: inputCounters.scrolls(),
                                   // Whatever the counters do behind a locked
                                   // screen, it was not this person working.
                                   idleSeconds: absent ? .greatestFiniteMagnitude
                                                       : densityIdle.idleSeconds()))
    }

    /// macOS 13 exposes no API to open a `MenuBarExtra` window programmatically.
    /// Ordinary states therefore keep the zero-friction start/stop route, while
    /// an unresolved Away question is re-presented through the existing prompt
    /// owner. The shortcut never archives or clears unclassified evidence.
    private func toggleSessionFromHotKey() {
        let result = store.performSessionHotKeyAction()
        if let title = result.failureTitle {
            // No success haptic: the store holds the error and its Retry.
            let detail = store.correctionError ?? "Try again."
            Task { @MainActor [weak self] in
                self?.hud.show(title: title, detail: detail,
                               symbolName: "exclamationmark.triangle.fill", undo: nil)
            }
        } else if result != .showAwayDecision {
            haptics.play(.sessionToggled)
        }
        if result == .showAwayDecision {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.mainWindow.open(tab: .focus)
                _ = self.awayPrompter.presentPendingDecision()
            }
        }
    }

    private func parkFromHotKey() {
        if store.hasUnresolvedAwayDecision {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.mainWindow.open(tab: .focus)
                _ = self.awayPrompter.presentPendingDecision()
            }
            return
        }
        let result = store.parkRunningWork(on: .panel)
        if case .parked = result {
            haptics.play(.sessionToggled)
        }
        if store.showsParkCapture(on: .panel) {
            Task { @MainActor [weak self] in
                self?.parkWorkPanel.show()
            }
        } else if case .tooShort(let message) = result {
            Task { @MainActor [weak self] in
                self?.hud.show(title: "Session not parked", detail: message,
                               symbolName: "exclamationmark.triangle.fill", undo: nil)
            }
        } else if case .failed(let message) = result, store.correctionError != nil {
            Task { @MainActor [weak self] in
                self?.hud.show(title: "Session couldn't be stopped", detail: message,
                               symbolName: "exclamationmark.triangle.fill", undo: nil)
            }
        }
    }

    override init() {
        self.engine = SessionEngine()
        super.init()
    }

    private var welcomeEffects: AnyCancellable?
    private var activeWelcomeEffect: FirstRunEffect?

    /// A card can declare one thing for the app to do while it shows. The
    /// coach only reports where the reader is; this applies the effect on
    /// the way in and reverses it on the way out — including when the tour
    /// is skipped with the sample away card still up.
    private var welcomePlace: AnyCancellable?

    /// Where a running tour is, written down as it moves, so a quit or a crash
    /// mid-tour leaves something Settings can pick up from. The tour's end
    /// clears it.
    private func rememberWelcomePlace() {
        welcomePlace = firstRun.$progress
            .compactMap { $0?.chapter }
            .removeDuplicates()
            .sink { [weak self] chapter in self?.engine.store.welcomeLeftAt = chapter }
    }

    private func observeWelcomeEffects() {
        welcomeEffects = firstRun.$progress
            .map { $0?.current.effect }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] next in
                guard let self else { return }
                Task { @MainActor in
                    if let previous = self.activeWelcomeEffect { self.undo(previous) }
                    if let next { self.apply(next) }
                    self.activeWelcomeEffect = next
                }
            }
    }

    @MainActor private func apply(_ effect: FirstRunEffect) {
        switch effect {
        case .openSessionControls:
            mainWindow.focusSessionControls()
        case .previewAwayCard:
            // The real card with sample figures; answers dismiss it and
            // resolve nothing, because there is no absence behind it.
            awayPrompter.preview(.quick)
        case .showHistory:
            mainWindow.open(tab: .review)
        }
    }

    @MainActor private func undo(_ effect: FirstRunEffect) {
        switch effect {
        case .openSessionControls:
            break
        case .previewAwayCard:
            awayPrompter.dismiss()
        case .showHistory:
            mainWindow.returnToStory()
        }
    }

    /// Settings has its own window, so opening Ask from Settings must also
    /// bring the main window forward (or reopen it if closed).
    private func openAskFromSettings() {
        Task { @MainActor in
            self.mainWindow.openAsk(toggle: false)
            self.windowOpener?.reopen()
        }
    }

    /// Settings is its own window and the welcome points at the story, so
    /// replaying or continuing the tour closes Settings, returns to Story and
    /// brings the main window forward.
    func replayWelcome(from chapter: FirstRunChapter? = nil) {
        Task { @MainActor in
            self.presentWelcomeTour(from: chapter)
        }
    }

    /// A Mac with history has plainly met the app before, whatever the flag
    /// says, so the build that first ships a welcome does not ambush anybody
    /// already using it. `--onboarding` forces it for inspection in verification builds.
    private func presentWelcomeIfNew() {
        #if DAYBOOK_VERIFICATION
        let forced = CommandLine.arguments.contains("--onboarding")
        #else
        let forced = false
        #endif
        guard FirstRunGate.shouldWelcome(
            onboarded: engine.store.hasOnboarded,
            hasSessionHistory: !engine.archive.records.isEmpty,
            hasUsageHistory: usage.hasSessions,
            forced: forced) else {
            return
        }
        firstRun.begin()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Determine unattended launch state and restore the engine before any
        // lazy SessionStore/prompt/monitor owner can materialise and refresh.
        // Building the store restores the engine first, if the menu-bar label
        // has not already built it. From here the store's refreshes see the
        // restored active record and never prune its metadata.
        let store = self.store
        let displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        store.screenLocked = screenLocked
        applyApplicationAppearance(settings.appearancePreference)
        observeOSAppearanceForAppIcon()
        ZoomModel.shared.apply(percent: InterfaceZoom.nearestPercent(toScale: settings.interfaceZoom))
        machineEvents.start(evidence: LaunchEvidence.gather(now: Date()))
        store.machineEventLog = machineEvents.log
        sheetQuitObserver = SheetQuitPolicy.observe()
        wireMonitor()
        monitor.start()

        store.readWatching = { [weak engine] in
            WatchDetector.read(overrides: engine?.store.purposeOverrides ?? [:])
        }
        store.readCall = { [weak engine] in
            CallDetector.read(overrides: engine?.store.purposeOverrides ?? [:])
        }
        #if !MAS_BUILD
        store.readWorkTraffic = WorkTrafficReader.read
        #endif
        AgentPings.listen { [weak store] in store?.lastAgentPing = Date() }
        store.attach(agentActivity: agentActivity)
        calendarAccess.onUpdated = { [weak self] in
            self?.store.handleCalendarUpdate()
            self?.permissions.refresh()
        }
        store.attach(calendar: calendarAccess)
        // Apps the purpose rules do not know fall back to what they declare
        // about themselves.
        PurposeMap.declaredCategory = { AppCategoryReader.shared.category(for: $0) }
        PurposeMap.opensWebLinks = { AppCategoryReader.shared.isBrowser($0) }
        store.attach(tracker: tracker, usage: usage)
        store.observeEarnedAwards(force: true, backfill: true)

        engine.tripUnderWay = { [weak self] in self?.tripUnderWay(at: $0) }

        // Restore still precedes frontmost activation, so the app in front
        // is told to the session that was running rather than to none.
        // Launched behind a lock, asleep, on a break, during Step Away, or in
        // an idle pause, launch-time frontmost state is not proof of presence:
        // never record usage during Step Away or bypass the unattended guard.
        let frontmost = NSWorkspace.shared.frontmostApplication.map {
            (bundleID: $0.bundleIdentifier, name: $0.localizedName ?? "Unknown")
        }
        if AppCoordinator.seedInitialLaunchState(store: store,
                                                 engine: engine,
                                                 tracker: tracker,
                                                 screenLocked: screenLocked,
                                                 displayAsleep: displayAsleep,
                                                 onBreak: store.isOnBreak,
                                                 isAway: store.isAway,
                                                 frontmost: frontmost) {
            foregroundGeneration &+= 1
        }
        // A break or Step Away restored at launch still records nothing until it ends.
        if store.isOnBreak || store.isAway { tracker.suspend() }
        store.onDeferredAutomationReady = { [weak self] in
            self?.sampleInput()
            self?.scheduleAutomation()
        }
        store.onAutomationStateChanged = { [weak self] in self?.scheduleAutomation() }
        store.onAutomationHeartbeat = { [weak self] in
            guard let self, !self.screenLocked, !self.machineSleeping, !self.store.isAwaitingPresence else { return }
            self.sampleInput()
            self.scheduleAutomation()
        }
        store.onRewardHeartbeat = { [weak self] in
            Task { @MainActor in _ = self?.evaluateEarnedMoments(at: Date()) }
        }
        store.onActivityChoiceSelected = { [weak self] ruleID in
            guard let self else { return }
            if self.activityAutomation.choose(ruleID: ruleID, using: self.activityRuleInput()) == nil {
                self.store.presentActivityChoice(nil)
            }
        }
        siteSignal.onSignalConfigurationChanged = { [weak self] in
            self?.store.clearOpenSiteSignal()
            self?.permissions.refresh()
        }
        settings.onCalendarChanged = { [weak self] enabled in
            self?.calendarAccess.setEnabled(enabled)
            self?.store.handleCalendarUpdate()
            self?.permissions.refresh()
        }
        store.refresh()
        observeWindowRequests()
        applyPresence()
        #if !MAS_BUILD
        updater.isBusy = { [weak self] in
            self.map { AppUpdater.wouldLoseWork(store: $0.store, settings: $0.settings) } ?? false
        }
        updater.onRelaunch = { [weak self] in self?.machineEvents.markUpdateRelaunch() }
        settings.updater = updater
        settings.onShowWhatsNew = { [weak self] in self?.showWhatsNew() }
        #endif
        settings.aiCategories = AICategorySource(setting: AIAssignSetting(defaults: .standard), labels: store.aiLabelStore)
        settings.readDiagnostics = { [weak self] in
            guard let self else { return .unavailable }
            return .live(usage: self.usage, sessions: self.engine.archive, troubles: self.store.recordTroubles)
        }
        settings.bringBackSetAside = { [weak self] in self?.store.bringBackSetAsideCopies() ?? "" }
        settings.readAppCategorySuggestions = { [weak self] in self?.store.appCategorySuggestions() ?? [] }
        // New or not by the welcome's own rule: recorded app use alone makes
        // an install an existing one, so its history is not uploaded unasked.
        let isExistingInstall = !FirstRunGate.shouldWelcome(
            onboarded: engine.store.hasOnboarded,
            hasSessionHistory: !engine.archive.records.isEmpty,
            hasUsageHistory: usage.hasSessions,
            forced: false)
        engine.store.settleBackupSchedule(isExistingInstall: isExistingInstall)
        engine.store.settleLoginOffer()
        engine.store.settleAgentQuietPolicy(isExistingInstall: isExistingInstall)
        backups.start { [weak self] in self?.settings.backUpIfDue() }
        secondLaunchObserver = DistributedNotificationCenter.default().addObserver(
            forName: InstanceLock.reopenNotification, object: nil, queue: .main) { [weak self] _ in
            NSApp.activate()
            self?.reopenRequests.send()
        }
        observeWelcomeEffects()
        rememberWelcomePlace()
        Task { @MainActor in
            #if !MAS_BUILD
            self.offerWhatsNew(isExistingInstall: isExistingInstall)
            #endif
            self.presentWelcomeIfNew()
            self.awayPrompter.start()
            #if DAYBOOK_VERIFICATION
            self.openRequestedPreview()
            #endif
        }
        engine.onAwayQuestionNeedsAttention = { [weak self] in
            Task { @MainActor in self?.awayPrompter.reopenIfPending() }
        }
        engine.onClosedAbsenceEnded = { [weak self] receipt in
            Task { @MainActor in self?.awayPrompter.presentFiled(receipt) }
        }

        // A nudge, never a block: it does not pause the session or take focus.
        observeMusicPlayback()
        wireSessionCallbacks()

        hotKey.register(engine.store.globalShortcut) { [weak self] in
            self?.toggleSessionFromHotKey()
        }
        parkHotKey.register(engine.store.parkGlobalShortcut) { [weak self] in
            self?.parkFromHotKey()
        }
        settings.applyGlobalShortcut = { [weak self] chord in self?.hotKey.apply(chord) ?? false }
        settings.applyParkGlobalShortcut = { [weak self] chord in self?.parkHotKey.apply(chord) ?? false }
        ShortcutRecordingCoordinator.shared.onRecordingChanged = { [weak self] recording in
            self?.hotKey.setSuspended(recording)
            self?.parkHotKey.setSuspended(recording)
            #if !MAS_BUILD
            self?.waitingAgentHotKey.setSuspended(recording)
            #endif
        }
        hotKey.$status
            .receive(on: DispatchQueue.main)
            .assign(to: &settings.$globalShortcutStatus)
        parkHotKey.$status
            .receive(on: DispatchQueue.main)
            .assign(to: &settings.$parkGlobalShortcutStatus)
        #if !MAS_BUILD
        wireWaitingAgentShortcut()
        #endif
    }

    @MainActor func showBriefNotice(title: String, detail: String, symbolName: String, duration: TimeInterval) {
        hud.show(title: title, detail: detail, symbolName: symbolName, duration: duration, undo: nil)
    }

    /// What the store reports back once a session is running: undone automatic
    /// sessions, declared absence and due breaks.
    private func wireSessionCallbacks() {
        // A session the user rejected must not reappear a few minutes later:
        // the conditions that justified it are still true.
        store.onAutoSessionUndone = { [weak self] in
            guard let self else { return }
            self.engine.store.autoStartLearning = PurposeLearner(
                signals: self.engine.store.autoStartLearning)
                .recordingUndone(self.autoStartedFor)
            self.autoStartedFor = nil
            self.detector.cancelQualification()
        }
        store.onAnnounce = { Announcement.post($0) }
        // Declaring yourself away stops background recording too. Nothing should
        // accrue while nobody is there, and saying so is more reliable than the
        // idle trim, which only notices three minutes after the fact.
        store.onAwayBegan = { [weak self] in self?.tracker.suspend() }
        store.onAwayEnded = { [weak self] in self?.resumeTracking() }
        // Like an away, a break stops background recording: nothing should
        // accrue as app use while the person is on one.
        store.onBreakBegan = { [weak self] in
            self?.tracker.suspend()
            MainActor.assumeIsolated {
                self?.showingPomodoroHUD = false
                self?.breakHUD.dismiss()
            }
        }
        // The store has already started recording again, or left the app
        // waiting for the person if no one ended the break.
        store.onBreakEnded = { [weak self] in
            self?.store.refresh()
            MainActor.assumeIsolated {
                self?.showingPomodoroHUD = false
                self?.breakHUD.dismiss()
            }
        }
        store.onBreakPromptAnswered = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.showingPomodoroHUD else { return }
                self.breakHUD.dismiss()
            }
        }
        // Shown only where it would be seen. Away from the screen nothing is
        // shown and the store asks again: the log keeps what reached it, and
        // a reminder that waited is not stale when the person is back.
        store.onBreakDue = { [weak self] prompt in
            guard let self else { return false }
            return MainActor.assumeIsolated {
                AppCoordinator.deliverBreakReminder(
                    prompt, reachesScreen: self.breakReachesScreen, hud: self.hud) {
                    self.showingPomodoroHUD = false
                    self.showBreakReminder(prompt)
                }
            }
        }
        // The person must also be back at the keys: a break is over while they
        // may be across the room, and a prompt nobody saw is not delivered.
        store.onBreakOver = { [weak self] brk in
            guard let self, AppCoordinator.breakOverReachesPerson(
                reachesScreen: self.breakOverScreenReachable,
                idleSeconds: self.densityIdle.idleSeconds()) else { return false }
            MainActor.assumeIsolated {
                self.showingPomodoroHUD = false
                self.showBreakOver(brk)
            }
            return true
        }
        store.onPomodoroWorkDone = { [weak self] pomo in
            guard let self, self.breakReachesScreen else { return false }
            MainActor.assumeIsolated { self.showPomodoroWorkDone(pomo) }
            return true
        }
        store.onPomodoroWorkDoneAutoBreak = { [weak self] in
            guard let self, self.breakReachesScreen else { return }
            MainActor.assumeIsolated {
                if self.engine.store.pomodoroWorkEndSound {
                    NSSound(named: FocusConstants.pomodoroWorkEndSoundName)?.play()
                }
                self.haptics.play(.breakDue)
            }
        }
        store.onPomodoroHUDDismiss = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.showingPomodoroHUD else { return }
                self.showingPomodoroHUD = false
                self.breakHUD.dismiss()
            }
        }
        store.onPomodoroPreferenceChanged = { [weak self] in
            self?.settings.objectWillChange.send()
        }
        store.readClocks = { ClockReading.current(wall: Date()) }
        store.onInputWhileLocked = { [weak self] in
            guard let self, AppCoordinator.missedUnlock(
                lockedAt: self.lastLockAt, now: Date(),
                session: CGSessionCopyCurrentDictionary() as? [String: Any]) else { return }
            self.monitor.onScreenUnlocked?()
            self.monitor.onMachineEvent?(.unlock)
        }
    }

    private var breakOverScreenReachable: Bool {
        AppCoordinator.breakOverReachesScreen(
            store: store, screenLocked: screenLocked,
            displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
            machineSleeping: machineSleeping)
    }

    private var breakReachesScreen: Bool {
        AppCoordinator.breakReminderReachesScreen(
            store: store, screenLocked: screenLocked,
            displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
            machineSleeping: machineSleeping)
    }

    /// What a button does. `prompt` is the reminder it answers, if it is one.
    private func answerBreak(_ action: BreakHUDAction, prompt: BreakPrompt?) {
        switch action {
        case .start: store.startBreak(from: prompt)
        case .later: if let prompt { store.laterBreak(prompt) }
        case .skip: if let prompt { store.skipBreak(prompt) }
        case .resume, .done: store.endBreak()
        case .extend: store.extendBreak()
        }
    }

    /// The eyes tier stays the buttonless reward HUD; the others answer with
    /// buttons.
    @MainActor private func showBreakReminder(_ prompt: BreakPrompt) {
        if prompt.tier == .micro {
            let copy = BreakHUDCopy.reminder(prompt)
            hud.show(title: copy.title, detail: copy.detail + " " + prompt.tier.reason,
                     symbolName: prompt.tier.symbolName,
                     duration: FocusConstants.breakHUDSeconds, undo: nil)
        } else {
            breakHUD.show(AppCoordinator.breakReminderContent(prompt, store: store) { [weak self] action in
                self?.answerBreak(action, prompt: prompt)
            })
        }
        haptics.play(.breakDue)
    }

    /// Names the session the break paused, if one is paused on it; otherwise
    /// the person has nothing to go back to and the button says Done.
    @MainActor private func showBreakOver(_ brk: ActiveBreak) {
        let pausedOnIt = brk.threadID != nil && brk.threadID == engine.activeThreadID
            && engine.state == .paused(reason: .onBreak)
        let copy = BreakHUDCopy.breakOver(threadName: pausedOnIt ? store.activeIntent : nil)
        let buttons = copy.buttons.enumerated().map { index, choice in
            BreakHUDButton(title: choice.title, isPrimary: index == 0) { [weak self] in
                self?.answerBreak(choice.action, prompt: nil)
            }
        }
        breakHUD.show(BreakHUDContent(
            title: copy.title, detail: copy.detail, symbolName: "cup.and.saucer.fill",
            buttons: buttons, duration: FocusConstants.breakHUDSeconds, onTimeout: nil))
        if engine.store.breakOverSound { NSSound(named: FocusConstants.breakOverSoundName)?.play() }
        haptics.play(.breakOver)
    }

    @MainActor private func showPomodoroWorkDone(_ pomo: ActivePomodoro) {
        breakHUD.show(AppCoordinator.pomodoroWorkDoneContent(pomo, store: store) { [weak self] in
            MainActor.assumeIsolated { self?.showingPomodoroHUD = false }
        })
        showingPomodoroHUD = true
        if engine.store.pomodoroWorkEndSound {
            NSSound(named: FocusConstants.pomodoroWorkEndSoundName)?.play()
        }
        haptics.play(.breakDue)
    }

    #if DAYBOOK_VERIFICATION
    /// `--preview-away quick|full|card|past`: shows the away prompt, or the main
    /// window at a pending card or a past day, without clicking through the
    /// menu-bar extra first.
    @MainActor private func openRequestedPreview() {
        guard let index = CommandLine.arguments.firstIndex(of: "--preview-away") else { return }
        let which = CommandLine.arguments.count > index + 1 ? CommandLine.arguments[index + 1] : "quick"
        guard which == "card" || which == "past" else {
            awayPrompter.preview(which == "full" ? .full : .quick)
            return
        }
        if which == "card" { store.previewPendingAway(6 * 60) }
        // The real main shell in a plain preview window, so the requested card
        // or historical day can be inspected without first clicking through
        // the menu-bar extra.
        mainWindow.open(tab: .today)
        let window = NSWindow(contentRect: NSRect(x: 200, y: 120, width: 1_160.zoomed, height: 780.zoomed),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Daybook (preview)"
        window.contentMinSize = ZoomWindowFit.minimum(base: MainWindowView.minimumBase)
        window.contentView = NSHostingView(rootView: MainWindowView(
            store: store, settings: settings, navigation: mainWindow))
        window.isReleasedWhenClosed = false
        previewWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    #endif

    /// Saves open note drafts and flushes pending usage before quitting. First
    /// it reads the quit's Apple event while it is still current: only that
    /// event says restart, shut down or log out, and who asked. If saving a
    /// note or recorded usage fails during an interactive quit, the user can
    /// cancel, retry or quit anyway; cancelling leaves the app running without
    /// recording an exit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let quit = MachineEventRecorder.currentQuit()
        let powerOffAnnounced = QuitTerminationGuard.isPowerOffAnnounced(
            since: powerOffAnnouncedAt, at: Date())
        let reply = store.prepareForTermination(
            quit: quit,
            powerOffAnnounced: powerOffAnnounced,
            tracker: tracker)
        guard reply == .terminateNow else { return reply }
        machineEvents.recordExit(quit)
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        machineEvents.recordExit(nil)
        // A note being written lives only in memory; the quit saves it, as
        // Save would, rather than drop it.
        store.saveNoteDraftsBeforeQuit()
        // The beat in progress is written, not dropped with up to 29 seconds.
        store.endBeatRecording(at: store.now())
        store.heartbeatPomodoro()
        Self.checkpointBeforeQuit(engine)
        tracker.suspend()
        agentActivity.shutdown()
        monitor.stop()
        hotKey.unregister()
        parkHotKey.unregister()
        #if !MAS_BUILD
        waitingAgentHotKey.unregister()
        #endif
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        if let osThemeObserver {
            DistributedNotificationCenter.default().removeObserver(osThemeObserver)
            self.osThemeObserver = nil
        }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    /// Closing the window never ends the app: it records all day from the
    /// menu bar. While the window is open the app is a regular one (see
    /// `applyPresence`), and SwiftUI quits a regular app when its last window
    /// closes unless told not to.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// A menu-bar app has no Dock icon to click, so opening it again is how a
    /// reader asks for its window. The window comes back the way the menu
    /// bar's Open does; false, because that already answered the request.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        reopenRequests.send()
        return false
    }

    /// SwiftUI's optional preferred scheme controls only its rendered tree.
    /// The application-level override is what must be removed when the user
    /// selects System, otherwise a prior explicit Light or Dark choice can
    /// remain pinned for the running macOS app.
    private func applyApplicationAppearance(_ preference: AppearancePreference) {
        preference.apply(to: NSApp)
        DaybookAppIcon.syncApplicationIcon(for: NSApp)
    }

    /// Keeps the running app icon (`NSApp.applicationIconImage`) aligned with
    /// macOS Appearance changes on macOS 14–15. On macOS 26+, the OS renders
    /// the compiled `Assets.car` icon natively across Light, Dark, Clear, and
    /// Tinted Liquid Glass modes.
    private func observeOSAppearanceForAppIcon() {
        guard !DaybookAppIcon.usesNativeAssetCatalogIcon else { return }
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { _, _ in
            DispatchQueue.main.async {
                DaybookAppIcon.syncApplicationIcon(for: NSApp)
            }
        }
        osThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { _ in
            DaybookAppIcon.syncApplicationIcon(for: NSApp)
        }
    }

    /// Captures the frontmost app without recording it. The candidate becomes
    /// active only when the presence gate confirms a return.
    private func prepareTrackingResume() {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return }
        store.prepareTrackingResume(bundleID: frontmost.bundleIdentifier,
                                    name: frontmost.localizedName ?? "Unknown")
    }

    /// Unlock and explicit return are human actions, so they can activate the
    /// prepared app immediately rather than waiting for a HID sample.
    @discardableResult
    private func resumeTracking(at moment: Date = Date()) -> Bool {
        prepareTrackingResume()
        let releasedDeferredAutomation = store.confirmPresence(at: moment)
        // Returning to a paused session changes no state — `.awayEnded` on `.paused`
        // deliberately drops the interval, because the pause already accounts
        // for it — so nothing else refreshes here. Without this the one-second
        // ticker, stopped when the machine slept, never restarts, and an
        // idle-paused session stays paused forever with no way back.
        store.refresh()
        return releasedDeferredAutomation
    }

    /// The session dictionary says whether the screen is locked right now —
    /// the one fact the notifications cannot tell a process that was not
    /// running when the lock happened.
    private static func screenIsLockedNow() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    /// Whether input behind a lock means its unlock was never announced: this
    /// person's own session is in front and says it is not locked. A lock just
    /// told of is given a moment, because the session may still say otherwise.
    static func missedUnlock(lockedAt: Date?, now: Date, session: [String: Any]?) -> Bool {
        guard let session, session["kCGSSessionOnConsoleKey"] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { return false }
        return lockedAt.map { abs(now.timeIntervalSince($0)) >= 5 } ?? true
    }

    /// Pure launch policy kept at the lifecycle seam so sleep/lock/break/away
    /// combinations can be verified without manipulating the real display in a
    /// headless run. A break or Step Away restored at launch seeds nothing
    /// either: no one is working.
    static func permitsInitialUsageSeed(screenLocked: Bool,
                                        displayAsleep: Bool,
                                        onBreak: Bool = false,
                                        isAway: Bool = false) -> Bool {
        !screenLocked && !displayAsleep && !onBreak && !isAway
    }

    /// Whether cold launch may deliver an initial `.appActivated` transition to
    /// the engine. During Step Away or an idle pause, a foreground work app on
    /// relaunch must not bypass `SessionStore.handleApplicationActivation`'s
    /// unattended guard and silently exit the pause.
    static func permitsInitialEngineActivation(screenLocked: Bool,
                                               displayAsleep: Bool,
                                               onBreak: Bool = false,
                                               state: SessionState) -> Bool {
        let isAway: Bool
        let isIdlePaused: Bool
        if case .paused(let reason) = state {
            isAway = reason == .away
            isIdlePaused = reason == .idle
        } else {
            isAway = false
            isIdlePaused = false
        }
        return permitsInitialUsageSeed(screenLocked: screenLocked,
                                       displayAsleep: displayAsleep,
                                       onBreak: onBreak,
                                       isAway: isAway) && !isIdlePaused
    }

    /// Applies cold-launch frontmost-app seeding, initial tracker suspension,
    /// and unattended-pause presence gating after engine restore. Kept static
    /// so headless checks verify the exact launch seam used by
    /// `applicationDidFinishLaunching`.
    @discardableResult
    static func seedInitialLaunchState(store: SessionStore? = nil,
                                       engine: SessionEngine,
                                       tracker: AppUsageTracker,
                                       screenLocked: Bool,
                                       displayAsleep: Bool,
                                       onBreak: Bool,
                                       isAway: Bool,
                                       frontmost: (bundleID: String?, name: String)?) -> Bool {
        let effectiveAway = isAway || engine.state == .paused(reason: .away)
        let isIdlePaused = engine.state == .paused(reason: .idle)
        if effectiveAway {
            store?.prepareRestoredUnattendedPause(frontmost: nil)
            if store?.tracker !== tracker { tracker.suspend() }
            return false
        }
        if onBreak {
            tracker.suspend()
            return false
        }
        if isIdlePaused {
            let candidate = permitsInitialUsageSeed(screenLocked: screenLocked,
                                                    displayAsleep: displayAsleep,
                                                    onBreak: onBreak,
                                                    isAway: false) ? frontmost : nil
            store?.prepareRestoredUnattendedPause(frontmost: candidate)
            if let candidate, store?.tracker !== tracker {
                tracker.prepareToResume(bundleID: candidate.bundleID,
                                        name: candidate.name)
            }
            return false
        }
        guard permitsInitialUsageSeed(screenLocked: screenLocked,
                                      displayAsleep: displayAsleep,
                                      onBreak: onBreak,
                                      isAway: false),
              let frontmost else {
            return false
        }
        if permitsInitialEngineActivation(screenLocked: screenLocked,
                                          displayAsleep: displayAsleep,
                                          onBreak: onBreak,
                                          state: engine.state) {
            engine.transition(on: .appActivated(bundleID: frontmost.bundleID,
                                                name: frontmost.name))
            tracker.appActivated(bundleID: frontmost.bundleID,
                                 name: frontmost.name)
            return true
        }
        tracker.prepareToResume(bundleID: frontmost.bundleID,
                                name: frontmost.name)
        return false
    }

    /// Whether a break reminder shown on this display would be seen. When it
    /// would not, nothing is shown and the store asks again later. After a
    /// wake nobody has yet shown they are back, so it waits for them too. Pure
    /// so the five absences can be verified headless.
    static func breakReminderReachesScreen(screenLocked: Bool,
                                           displayAsleep: Bool,
                                           machineSleeping: Bool,
                                           away: Bool,
                                           awaitingPresence: Bool) -> Bool {
        !screenLocked && !displayAsleep && !machineSleeping && !away && !awaitingPresence
    }

    /// Whether the break-over prompt would be seen by someone: the screen is
    /// reachable and a hand has touched the keys or pointer in the last 10 s.
    /// Otherwise it waits, and is shown when the person is back.
    static func breakOverReachesPerson(reachesScreen: Bool, idleSeconds: TimeInterval) -> Bool {
        reachesScreen && idleSeconds <= 10
    }

    /// Whether the finish-line card would be seen: the screen is reachable and
    /// input occurred within the last 2 minutes (wide enough for 30 s sampling
    /// without missing someone reading at their desk).
    static func finishLineReachesPerson(reachesScreen: Bool, idleSeconds: TimeInterval) -> Bool {
        reachesScreen && idleSeconds <= 120
    }

    /// Once per process, before the store exists: locked or asleep at launch
    /// means the person was away while the app was closed.
    private func restoreEngineOnce() {
        guard !engineRestored else { return }
        engineRestored = true
        screenLocked = AppCoordinator.screenIsLockedNow()
        let displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        _ = AppCoordinator.restorePersistedEngine(
            engine, awayAtLaunch: screenLocked || displayAsleep)
    }

    /// Save the last observed work and any pending automatic pause together.
    static func checkpointBeforeQuit(_ engine: SessionEngine) {
        engine.leaveOutTripUnderWay()
        engine.persist()
    }

    /// Cold-launch restoration boundary. Implemented separately from monitor
    /// wiring so tests can prove ordering without constructing application UI.
    @discardableResult
    static func restorePersistedEngine(_ engine: SessionEngine,
                                       awayAtLaunch: Bool) -> Bool {
        guard let snapshot = engine.launchSnapshot() else { return false }
        engine.restore(from: snapshot, awayAtLaunch: awayAtLaunch)
        return true
    }

    private func wireMonitor() {
        monitor.onScreenLocked = { [weak self] in
            self?.screenLocked = true
            self?.lastLockAt = Date()
            self?.store.screenLocked = true
            self?.store.beginSystemAway(trigger: .screenLock)
            self?.tracker.suspend()
            self?.sampleInput(absent: true)
            self?.scheduleAutomation()
        }
        monitor.onSystemWillSleep = { [weak self] in
            self?.machineSleeping = true
            self?.store.beginSystemAway(trigger: .systemSleep)
            self?.tracker.suspend()
            self?.sampleInput(absent: true)
            self?.scheduleAutomation()
        }
        monitor.onDisplayDidSleep = { [weak self] in
            guard let self else { return }
            self.store.beginSystemAway(trigger: .displaySleep)
            if !self.engine.isHandedOff {
                self.tracker.suspend()
            }
            self.sampleInput(absent: true)
            self.scheduleAutomation()
        }
        monitor.onScreenUnlocked = { [weak self] in
            guard let self else { return }
            let moment = Date()
            self.lastUnlockAt = moment
            self.screenLocked = false
            self.machineSleeping = false
            self.store.screenLocked = false
            self.store.machineSleeping = false
            let wasAwaiting = self.store.hasUnresolvedAwayDecision
            self.engine.transition(on: .awayEnded)
            _ = self.store.applyLongAwayResult()
            let releasedDeferredAutomation = self.resumeTracking(at: moment)
            self.calendarAccess.invalidateAndRefreshIfEnabled()
            if wasAwaiting && self.store.pendingAway != nil {
                Task { @MainActor in self.awayPrompter.reopenIfPending() }
            }
            self.sampleInput()
            if !releasedDeferredAutomation { self.scheduleAutomation() }
        }
        monitor.onSystemDidWake = { [weak self] in
            // A wake is the machine's, not the person's. One closed-lid
            // evening delivered this twenty-five times — maintenance dark
            // wakes, notification flashes — and treating each as a return
            // chopped a six-hour absence into silently excluded slivers. The
            // absence ends at the unlock, or at the first input the ticker
            // confirms; never here. The refresh restarts the ticker so that
            // confirmation can happen.
            guard let self else { return }
            self.machineSleeping = false
            self.store.noteMachineWake()
            self.prepareTrackingResume()
            self.calendarAccess.invalidateAndRefreshIfEnabled()
            self.store.refresh()
            self.sampleInput()
        }
        monitor.onDisplayDidWake = { [weak self] in
            guard let self else { return }
            // Ignore a trailing screensDidWakeNotification arriving right after
            // an explicit screen unlock so it does not re-arm wake suppression.
            if !self.screenLocked, !self.store.isAwaitingPresence,
               let unlocked = self.lastUnlockAt, Date().timeIntervalSince(unlocked) < 5 {
                return
            }
            self.store.noteDisplayWake()
            self.prepareTrackingResume()
            self.calendarAccess.invalidateAndRefreshIfEnabled()
            self.store.refresh()
            self.sampleInput()
        }
        monitor.onAppActivated = { [weak self] app in
            guard let self else { return }
            if app.bundleIdentifier == FocusConstants.bundleIdentifier {
                let moment = Date()
                let frozen = self.activityAutomation.freezeChoiceForControls(
                    at: moment, input: self.activityRuleInput(at: moment))
                self.store.presentActivityChoice(frozen)
            } else {
                self.foregroundGeneration &+= 1
            }
            let delivered = self.store.handleApplicationActivation(
                bundleID: app.bundleIdentifier,
                name: app.localizedName ?? "Unknown")
            self.sampleInput()
            if delivered { self.scheduleAutomation() }
        }
        monitor.onMachineEvent = { [weak self] in self?.machineEvents.record($0) }
        monitor.onWillPowerOff = { [weak self] in
            guard let self else { return }
            self.powerOffAnnouncedAt = Date()
            self.store.heartbeatPomodoro()
            Self.checkpointBeforeQuit(self.engine)
            self.tracker.suspend()
        }

    }
}

/// Which players are playing. Music and Spotify report separately, so pausing
/// one must not silence the other.
struct MusicPlayback {
    private var playing: Set<String> = []
    var isPlaying: Bool { !playing.isEmpty }

    mutating func update(player: String, state: String?) {
        if state == "Playing" { playing.insert(player) } else { playing.remove(player) }
    }
}
