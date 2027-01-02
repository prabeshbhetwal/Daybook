import Foundation

extension SessionStore {
    // MARK: - Pomodoro read models

    var isPomodoroActive: Bool { activePomodoro != nil }

    var isPomodoroWorkingOrOvertime: Bool {
        guard let pomo = activePomodoro else { return false }
        return pomo.phase == .working || pomo.phase == .workOvertime
    }

    var isPomodoroOnBreak: Bool {
        guard let pomo = activePomodoro, case .onBreak = pomo.phase else { return false }
        return true
    }

    /// True when the active break was linked to an active Pomodoro cycle.
    var activeBreakIsPomodoro: Bool {
        guard let pomo = activePomodoro,
              case .onBreak = pomo.phase,
              let linked = pomo.linkedBreakID,
              let brk = engine.activeBreak else { return false }
        return brk.id == linked
    }

    /// Whether Start Pomodoro is currently enabled under the user's preferences.
    var canStartPomodoro: Bool {
        guard !isOnBreak, !hasUnresolvedAwayDecision else { return false }
        if let pomo = activePomodoro, pomo.phase != .awaitingNextRound { return false }
        if engine.state == .idle && engine.store.pomodoroIdleStartBehavior == .requireRunningSession {
            return false
        }
        return true
    }

    /// Whether starting a standalone Pomodoro explicitly from the quick dropdown is allowed.
    var canStartStandalonePomodoro: Bool {
        guard !isOnBreak, !hasUnresolvedAwayDecision else { return false }
        if let pomo = activePomodoro, pomo.phase != .awaitingNextRound { return false }
        return true
    }

    var pomodoroStartDisabledReason: String? {
        if isOnBreak { return "Finish your current break before starting Pomodoro." }
        if hasUnresolvedAwayDecision { return "Answer the away question before starting Pomodoro." }
        if engine.state == .idle && engine.store.pomodoroIdleStartBehavior == .requireRunningSession {
            return "Start a focus session first, or change this in Settings › Pomodoro."
        }
        return nil
    }

    /// True when Pomodoro's own Pause/Resume control may act.
    /// While frozen solely because the underlying session is paused (under
    /// `pauseWithSession`), Resume stays disabled so it cannot briefly unpause
    /// and rewind on the next refresh.
    var canTogglePausePomodoro: Bool {
        guard let pomo = activePomodoro,
              pomo.phase == .working || pomo.phase == .workOvertime else { return false }
        if !pomo.isPaused { return true }
        return canResumePomodoro
    }

    var canResumePomodoro: Bool {
        guard let pomo = activePomodoro, pomo.isPaused else { return false }
        if pomo.pauseReason == .manual { return true }
        guard engine.store.pomodoroPauseBehavior == .pauseWithSession else { return true }
        if pomo.isStandalone {
            return !screenLocked && readDisplayAwake() && !presenceGate.isAwaitingConfirmation
        }
        return !attachedSessionRequiresPause(state: engine.state, handedOff: engine.isHandedOff)
    }

    /// Current effective Pomodoro configuration resolved from preferences.
    var currentPomodoroConfig: PomodoroConfig {
        engine.store.pomodoroConfig
    }

    /// How many whole Pomodoro rounds fit before the next meeting using the
    /// currently chosen work and break lengths, or nil when no next meeting is
    /// in sight.
    var pomodoroRoundsBeforeNextMeeting: Int? {
        let config = currentPomodoroConfig
        return CalendarPlan.roundsThatFit(
            before: calendarGlance?.next,
            from: now(),
            work: config.workLength,
            rest: config.shortBreakLength,
            longRest: config.longBreakLength, every: config.longBreakEvery
        )
    }

    /// Quiet line naming how many rounds fit before the next meeting, or nil
    /// when there is no next meeting.
    var pomodoroBeforeMeetingLine: String? {
        guard let rounds = pomodoroRoundsBeforeNextMeeting else { return nil }
        switch rounds {
        case ...0: return "No full round fits before your next meeting"
        case 1: return "1 round fits before your next meeting"
        default: return "\(rounds) rounds fit before your next meeting"
        }
    }

    /// Human-readable status line for the popover & chrome controls.
    var pomodoroStatusText: String? {
        guard let pomo = activePomodoro else { return nil }
        switch pomo.phase {
        case .working:
            if let reason = pomo.pauseReason {
                switch reason {
                case .manual: return "Paused"
                case .sessionPaused: return engine.isHandedOff ? "Paused during hand-off" : "Paused with session"
                case .systemAbsent: return "Paused while away"
                }
            }
            return nil
        case .workOvertime:
            if pomo.isPaused { return "Paused in overtime" }
            return pomo.isNextBreakLong ? "Long break ready" : "Break ready"
        case .onBreak(let isLong):
            return isLong ? "Long break" : "Short break"
        case .awaitingNextRound:
            return "Ready for round \(pomo.round)"
        }
    }

    // MARK: - User actions

    /// Starts Pomodoro on top of the running session, or follows `pomodoroIdleStartBehavior`
    /// (unless `standaloneOverride` explicitly chooses standalone or with-session).
    @discardableResult
    func startPomodoro(presetOverride: PomodoroPreset? = nil,
                       cycleModeOverride: PomodoroCycleMode? = nil,
                       standaloneOverride: Bool? = nil) -> Bool {
        guard !isOnBreak, !hasUnresolvedAwayDecision else { return false }
        if let existing = activePomodoro, existing.phase != .awaitingNextRound { return false }

        let preset = presetOverride ?? engine.store.pomodoroPreset
        let cycleMode = cycleModeOverride ?? engine.store.pomodoroCycleMode
        let config = PomodoroConfig(preset: preset,
                                    custom: engine.store.pomodoroCustom,
                                    cycleMode: cycleMode)

        var standalone = false
        var attachedThreadID: UUID?
        var initialPause: PomodoroPauseReason?
        var initialPauseAt: Date?

        if engine.state == .idle {
            if let standaloneOverride {
                standalone = standaloneOverride
            } else {
                switch engine.store.pomodoroIdleStartBehavior {
                case .startFocusSession:
                    standalone = false
                case .standalone:
                    standalone = true
                case .requireRunningSession:
                    return false
                }
            }
            if !standalone {
                start()
                guard engine.state != .idle else { return false }
                attachedThreadID = engine.activeThreadID
            }
        } else {
            standalone = false
            attachedThreadID = engine.activeThreadID
            if engine.store.pomodoroPauseBehavior == .pauseWithSession {
                if engine.state.isPaused {
                    initialPause = .sessionPaused
                    initialPauseAt = now()
                } else if engine.isHandedOff && engine.store.pomodoroHandOffBehavior == .pauseWhileHandedOff {
                    initialPause = .sessionPaused
                    initialPauseAt = now()
                }
            }
        }

        guard pomodoroEngine.start(config: config,
                                   attachedThreadID: attachedThreadID,
                                   isStandalone: standalone,
                                   initiallyPausedReason: initialPause,
                                   initiallyPausedAt: initialPauseAt) else {
            return false
        }
        onPomodoroHUDDismiss?()
        publishPomodoroState(at: now())
        refreshBreak()
        updateTicker()
        return true
    }

    func togglePausePomodoro() {
        guard let pomo = pomodoroEngine.active,
              pomo.phase == .working || pomo.phase == .workOvertime else { return }
        if pomo.isPaused {
            guard canResumePomodoro else { return }
            pomodoroEngine.resume(for: .manual)
        } else {
            pomodoroEngine.pause(reason: .manual)
        }
        publishPomodoroState(at: now())
    }

    func pausePomodoro() {
        pomodoroEngine.pause(reason: .manual)
        publishPomodoroState(at: now())
    }

    func resumePomodoro() {
        guard canResumePomodoro else { return }
        pomodoroEngine.resume(for: .manual)
        publishPomodoroState(at: now())
    }

    func extendPomodoro(by seconds: TimeInterval = PomodoroConfig.extensionStep) {
        guard pomodoroEngine.extendWork(by: seconds) else { return }
        onPomodoroHUDDismiss?()
        publishPomodoroState(at: now())
    }

    /// Starts the Pomodoro break through Daybook's real `ActiveBreak` system so
    /// the break pauses the session honestly and records at its actual length.
    func startPomodoroBreak(length: TimeInterval? = nil, label: String? = nil) {
        guard let pomo = pomodoroEngine.active,
              pomo.phase == .working || pomo.phase == .workOvertime else { return }
        let planned = length ?? pomo.nextBreakLength
        let breakLabel = label ?? pomo.breakLabel
        startBreak(length: planned, label: breakLabel)
    }

    func skipPomodoroBreak() {
        guard let pomo = pomodoroEngine.active, pomo.phase != .awaitingNextRound else { return }
        onPomodoroHUDDismiss?()
        if case .onBreak = pomo.phase, activeBreakIsPomodoro {
            // End the Daybook break FIRST: if disk save fails, Pomodoro stays cleanly in `.onBreak`.
            skipAdvancingBreakToNextRound = true
            let ended = endBreakIfNeeded()
            skipAdvancingBreakToNextRound = false
            guard ended else { return }
        } else {
            pomodoroEngine.skipBreakAndStartNextRound()
            alignNewWorkRoundPauseIfNeeded()
        }
        publishPomodoroState(at: now())
        refreshBreak()
        updateTicker()
    }

    func startNextPomodoroRound() {
        guard pomodoroEngine.active?.phase == .awaitingNextRound else { return }
        onPomodoroHUDDismiss?()
        pomodoroEngine.startNextRound()
        alignNewWorkRoundPauseIfNeeded()
        publishPomodoroState(at: now())
        refreshBreak()
        updateTicker()
    }

    /// Ends the Pomodoro layer cleanly without touching the underlying focus session.
    /// If Pomodoro is currently in `.onBreak`, the Pomodoro cycle clears while
    /// the active break finishes naturally via its own End Break control.
    func stopPomodoro() {
        guard pomodoroEngine.active != nil else { return }
        pomodoroEngine.stop()
        onPomodoroHUDDismiss?()
        publishPomodoroState(at: now())
        refreshBreak()
        updateTicker()
    }

    /// Quick menu bar layout change directly from the popover or chrome dropdown.
    func setPomodoroMenuBarMode(_ mode: PomodoroMenuBarMode) {
        guard engine.store.pomodoroMenuBarMode != mode else { return }
        engine.store.pomodoroMenuBarMode = mode
        publishPomodoroPreferences()
        onPomodoroPreferenceChanged?()
    }

    // MARK: - Session & break coordination (internal to SessionStore)

    /// Called during `SessionStore.init` right after `SessionEngine` is restored.
    func restorePomodoroOnInit() {
        let pauseClosed = engine.store.pomodoroPauseBehavior == .pauseWithSession
        pomodoroEngine.restore(pauseClosedGap: pauseClosed, cap: engine.store.longAwayCap)

        if let restored = pomodoroEngine.active {
            if case .onBreak = restored.phase {
                let stillSameBreak = restored.linkedBreakID != nil && engine.activeBreak?.id == restored.linkedBreakID
                if !stillSameBreak {
                    if let linked = restored.linkedBreakID {
                        pomodoroEngine.handleBreakEnded(breakID: linked, byPerson: false, autoStartNext: false)
                    } else {
                        pomodoroEngine.stop()
                    }
                }
            } else if !restored.isStandalone {
                if engine.state == .idle {
                    if pomodoroEngine.expireIfStale(cap: engine.store.longAwayCap) {
                        onPomodoroHUDDismiss?()
                    } else {
                        switch engine.store.pomodoroOnSessionStop {
                        case .endPomodoro:
                            pomodoroEngine.stop()
                        case .continueStandalone:
                            let unattended = screenLocked || !readDisplayAwake()
                                || presenceGate.isAwaitingConfirmation
                                || engine.lastLongAwayTransition?.outcome.applied == true
                            pomodoroEngine.detachFromSession(cap: engine.store.longAwayCap,
                                                             preservePauseAsSystemAbsent: unattended)
                        }
                    }
                } else {
                    pomodoroEngine.rebindAttachedSession(threadID: engine.activeThreadID)
                    if pauseClosed {
                        if engine.state == .running, let openAway = engine.currentNonCountingStart {
                            // `awayAtLaunch == true`: lock/sleep leaves `state == .running` with open `awayInterval`.
                            pomodoroEngine.pause(reason: .systemAbsent, at: openAway)
                        } else if attachedSessionRequiresPause(state: engine.state, handedOff: engine.isHandedOff) {
                            pomodoroEngine.pause(reason: .sessionPaused, at: engine.currentNonCountingStart ?? now())
                        }
                    }
                }
            } else if pauseClosed, screenLocked || !readDisplayAwake() {
                pomodoroEngine.pause(reason: .systemAbsent, at: now())
            }
        }

        previousSessionStateForPomodoro = engine.state
        previousHandedOffForPomodoro = engine.isHandedOff
        previousSessionThreadForPomodoro = engine.state == .idle ? nil : engine.activeThreadID
        publishPomodoroState(at: now())
    }

    /// Called when `startBreak` successfully creates an `ActiveBreak`.
    /// Any break started while Pomodoro is in `.working` or `.workOvertime`
    /// links seamlessly into the Pomodoro cycle so there are never two competing breaks.
    func linkStartedBreakToPomodoroIfActive(breakID: UUID) {
        guard let pomo = pomodoroEngine.active,
              pomo.phase == .working || pomo.phase == .workOvertime else { return }
        onPomodoroHUDDismiss?()
        pomodoroEngine.enterBreak(breakID: breakID, isLong: pomo.isNextBreakLong)
        publishPomodoroState(at: now())
    }

    /// Default label for `startBreak` when Pomodoro is active and caller passed nil.
    var activePomodoroBreakLabelIfLinking: String? {
        guard let pomo = pomodoroEngine.active,
              pomo.phase == .working || pomo.phase == .workOvertime else { return nil }
        return pomo.breakLabel
    }

    /// Suggested break length when Pomodoro is active in `.working` or `.workOvertime`.
    var activePomodoroSuggestedBreakLength: TimeInterval? {
        guard let pomo = pomodoroEngine.active,
              pomo.phase == .working || pomo.phase == .workOvertime else { return nil }
        return recordableBreakLength(pomo.nextBreakLength)
    }

    /// Called from `afterBreakEnded(_:)`.
    func handlePomodoroBreakEnded(_ ended: EndedBreak) {
        guard let pomo = pomodoroEngine.active,
              case .onBreak = pomo.phase,
              pomo.linkedBreakID == ended.id else { return }
        let autoStart = skipAdvancingBreakToNextRound || engine.store.pomodoroAutoStartNextRound
        skipAdvancingBreakToNextRound = false
        pomodoroEngine.handleBreakEnded(
            breakID: ended.id,
            byPerson: ended.byPerson,
            autoStartNext: autoStart
        )
        alignNewWorkRoundPauseIfNeeded()
        publishPomodoroState(at: now())
    }

    /// Called whenever `SessionEngine` state, thread, or hand-off changes.
    func syncPomodoroWithSessionState() {
        let currentState = engine.state
        let currentHandedOff = engine.isHandedOff
        let currentThread: UUID? = currentState == .idle ? nil : engine.activeThreadID
        defer {
            previousSessionStateForPomodoro = currentState
            previousHandedOffForPomodoro = currentHandedOff
            previousSessionThreadForPomodoro = currentThread
        }

        guard let pomo = pomodoroEngine.active else { return }

        // Switching to independent wall clock lifts both `.sessionPaused` and `.systemAbsent`
        // for attached AND standalone Pomodoros, while leaving explicit `.manual` pauses intact.
        if engine.store.pomodoroPauseBehavior == .independentWallClock {
            if pomo.pauseReason == .sessionPaused {
                pomodoroEngine.resume(for: .sessionPaused)
            } else if pomo.pauseReason == .systemAbsent {
                pomodoroEngine.resume(for: .systemAbsent)
            }
        }

        if pomo.isStandalone {
            publishPomodoroState(at: now())
            return
        }

        // Handle session stop (only genuine transition to `.idle`, never across `replaceSession`).
        if currentState == .idle {
            if !isReplacingSessionForPomodoro {
                if pomodoroEngine.expireIfStale(cap: engine.store.longAwayCap) {
                    onPomodoroHUDDismiss?()
                } else {
                    switch engine.store.pomodoroOnSessionStop {
                    case .endPomodoro:
                        pomodoroEngine.stop()
                        onPomodoroHUDDismiss?()
                    case .continueStandalone:
                        let wasUnattendedPause: Bool
                        switch previousSessionStateForPomodoro {
                        case .paused(.idle), .paused(.away), .paused(.systemSleep):
                            wasUnattendedPause = true
                        default:
                            wasUnattendedPause = false
                        }
                        let unattended = wasUnattendedPause
                            || screenLocked || !readDisplayAwake()
                            || presenceGate.isAwaitingConfirmation
                            || engine.lastLongAwayTransition?.outcome.applied == true
                        pomodoroEngine.detachFromSession(cap: engine.store.longAwayCap,
                                                         preservePauseAsSystemAbsent: unattended)
                        if pomodoroEngine.active == nil {
                            onPomodoroHUDDismiss?()
                        }
                    }
                }
            }
            publishPomodoroState(at: now())
            return
        }

        // Seamlessly follow session switches (manual switch, Activity Rule switch,
        // "Start Fresh", live stretch rename/recategorise).
        if let currentThread, pomo.attachedThreadID != currentThread {
            pomodoroEngine.rebindAttachedSession(threadID: currentThread)
        }

        guard pomo.phase == .working || pomo.phase == .workOvertime else {
            publishPomodoroState(at: now())
            return
        }

        guard engine.store.pomodoroPauseBehavior == .pauseWithSession else {
            publishPomodoroState(at: now())
            return
        }

        // Open lock/sleep away interval while `state == .running` (e.g. `awayAtLaunch`).
        if currentState == .running, let openAway = engine.currentNonCountingStart {
            pomodoroEngine.pause(reason: .systemAbsent, at: openAway)
            publishPomodoroState(at: now())
            return
        }

        if attachedSessionRequiresPause(state: currentState, handedOff: currentHandedOff) {
            let pauseAt = engine.currentNonCountingStart ?? now()
            pomodoroEngine.pause(reason: .sessionPaused, at: pauseAt)
        } else if pomo.pauseReason == .sessionPaused {
            pomodoroEngine.resume(for: .sessionPaused)
        } else if pomo.pauseReason == .systemAbsent,
                  !screenLocked, readDisplayAwake(), !presenceGate.isAwaitingConfirmation {
            if pomodoroEngine.expireIfStale(cap: engine.store.longAwayCap) {
                onPomodoroHUDDismiss?()
            } else {
                pomodoroEngine.resume(for: .systemAbsent)
            }
        }
        publishPomodoroState(at: now())
    }

    func rebindPomodoroToActiveSession() {
        guard let pomo = pomodoroEngine.active, !pomo.isStandalone, engine.state != .idle else { return }
        pomodoroEngine.rebindAttachedSession(threadID: engine.activeThreadID)
        publishPomodoroState(at: now())
    }

    /// Called from `beginSystemAway(trigger:)` since lock/sleep leaves `engine.state == .running`.
    func notePomodoroSystemAwayBegan(trigger: AwayTrigger, at startedAt: Date) {
        guard let pomo = pomodoroEngine.active,
              pomo.phase == .working || pomo.phase == .workOvertime,
              engine.store.pomodoroPauseBehavior == .pauseWithSession else { return }
        // Display sleep during Agent Hand-Off is intentionally ignored by SessionEngine;
        // respect `pomodoroHandOffBehavior == .keepTicking` too.
        if trigger == .displaySleep, !pomo.isStandalone, engine.isHandedOff,
           engine.store.pomodoroHandOffBehavior == .keepTicking {
            return
        }
        pomodoroEngine.pause(reason: .systemAbsent, at: startedAt)
        publishPomodoroState(at: now())
    }

    /// Called from `confirmPresence(at:)` when the user unlocks or returns with confirmed input.
    func notePomodoroSystemPresenceConfirmed(at moment: Date) {
        guard let pomo = pomodoroEngine.active,
              pomo.phase == .working || pomo.phase == .workOvertime else { return }
        // Expire stale absences BEFORE resuming so a 4h absence cannot bypass `longAwayCap`.
        if pomodoroEngine.expireIfStale(cap: engine.store.longAwayCap) {
            onPomodoroHUDDismiss?()
            publishPomodoroState(at: moment)
            return
        }
        guard pomo.pauseReason == .systemAbsent else { return }
        // If an away question or unresolved away interval is still open on the
        // attached session, keep Pomodoro frozen until the engine settles it.
        if !pomo.isStandalone && (isAwaitingUserDecision(engine.state) || engine.currentNonCountingStart != nil) {
            return
        }
        pomodoroEngine.resume(for: .systemAbsent, at: moment)
        publishPomodoroState(at: moment)
    }

    /// Called from `applyAwayDecision` after `engine.decide(...)` succeeds and BEFORE
    /// `apply(engine.state)`. Returns `true` when `.mergeTime` completed the work block
    /// so the caller triggers `completePomodoroWorkReachedZeroIfNeeded()` *after*
    /// `apply(engine.state)` clears `pendingAway`.
    @discardableResult
    func notePomodoroAwayDecision(_ decision: UserDecision, decisionID: UUID? = nil, range: DateInterval?) -> Bool {
        guard let pomo = pomodoroEngine.active,
              !pomo.isStandalone,
              pomo.phase == .working || pomo.phase == .workOvertime,
              engine.store.pomodoroPauseBehavior == .pauseWithSession else { return false }

        // Handle both normal resolution (`.running`) and a promoted queued second
        // absence (`.awaitingUserDecision`) so Absence 1's credit or break reset
        // is never silently dropped when Absence 2 takes its place.
        // So is a session an answer given inside a break app leaves paused.
        var awaitingAnother = isAwaitingUserDecision(engine.state)
        if case .paused(.distractionApp) = engine.state { awaitingAnother = true }
        guard engine.state == .running || awaitingAnother else { return false }

        let moment = now()
        let activeBefore = pomo
        let logEntryBefore = pomo.currentRoundEntryID.flatMap { pomodoroLog.entry(id: $0) }
        let logIDsBefore = Set(pomodoroLog.entries.map(\.id))

        var completed = false
        let awayBehavior = engine.store.pomodoroAwayBehavior
        switch awayBehavior {
        case .followSessionHonestly:
            switch decision {
            case .mergeTime:
                if let range {
                    completed = pomodoroEngine.creditAwayRange(range)
                    if awaitingAnother {
                        pomodoroEngine.pause(reason: .sessionPaused, at: moment)
                    } else if let current = pomodoroEngine.active,
                              let reason = current.pauseReason, reason != .manual {
                        pomodoroEngine.resume(for: reason)
                    }
                } else if !awaitingAnother, let reason = pomo.pauseReason, reason != .manual {
                    pomodoroEngine.resume(for: reason)
                }
            case .tookBreak:
                if let range, range.duration >= pomo.config.shortBreakLength {
                    onPomodoroHUDDismiss?()
                    pomodoroEngine.resetCurrentRoundAfterAwayBreak(
                        awayDuration: range.duration,
                        awayStart: range.start,
                        autoStartNext: engine.store.pomodoroAutoStartNextRound
                    )
                    if awaitingAnother {
                        pomodoroEngine.pause(reason: .sessionPaused, at: moment)
                    }
                } else if !awaitingAnother, let reason = pomo.pauseReason, reason != .manual {
                    pomodoroEngine.resume(for: reason, awayRange: range)
                }
            case .continueSession, .resetTimer:
                if !awaitingAnother, let reason = pomo.pauseReason, reason != .manual {
                    pomodoroEngine.resume(for: reason, awayRange: range)
                }
            }
        case .excludeAwayAutoResume:
            if !awaitingAnother, let reason = pomo.pauseReason, reason != .manual {
                pomodoroEngine.resume(for: reason, awayRange: range)
            }
        case .requireManualResume:
            if pomo.pauseStart != nil {
                pomodoroEngine.upgradePauseToManual()
            } else {
                pomodoroEngine.pause(reason: .manual, at: moment)
            }
        }

        if let decisionID {
            let createdLogIDs = pomodoroLog.entries
                .filter { !logIDsBefore.contains($0.id) }
                .map(\.id)
            let after = pomodoroEngine.active
            let mutatedLog = !createdLogIDs.isEmpty
                || (logEntryBefore != nil && logEntryBefore != pomodoroLog.entry(id: logEntryBefore!.id))
            if after != activeBefore || mutatedLog {
                recordPomodoroAwayUndoSnapshot(PomodoroAwayUndoSnapshot(
                    decisionID: decisionID,
                    awayRange: range,
                    appliedAt: moment,
                    activeBefore: activeBefore,
                    endedActiveOnDecision: after == nil,
                    activeAfterRound: after?.round,
                    logEntryBefore: logEntryBefore,
                    createdLogEntryIDs: createdLogIDs
                ))
            }
        }

        publishPomodoroState(at: now())
        return completed
    }

    /// Rolls back Pomodoro credit, overtime completion, round resets, and log
    /// entries produced by an away decision when the user clicks Undo.
    func rollbackPomodoroAwayDecision(id: UUID) {
        guard let snapshot = pomodoroAwayUndoSnapshots.removeValue(forKey: id) else { return }
        pomodoroAwayUndoOrder.removeAll { $0 == id }
        pomodoroEngine.rollbackAwayDecision(snapshot, restoreActive: !isOnBreak)
        if pomodoroEngine.active?.phase != .workOvertime {
            onPomodoroHUDDismiss?()
        }
        publishPomodoroState(at: now())
        refreshBreak()
        updateTicker()
    }

    private func recordPomodoroAwayUndoSnapshot(_ snapshot: PomodoroAwayUndoSnapshot) {
        pomodoroAwayUndoSnapshots[snapshot.decisionID] = snapshot
        pomodoroAwayUndoOrder.removeAll { $0 == snapshot.decisionID }
        pomodoroAwayUndoOrder.append(snapshot.decisionID)
        while pomodoroAwayUndoOrder.count > 16 {
            let evicted = pomodoroAwayUndoOrder.removeFirst()
            pomodoroAwayUndoSnapshots.removeValue(forKey: evicted)
        }
    }

    /// Invoked right after `apply(engine.state)` clears `pendingAway` when `.mergeTime`
    /// pushed a Pomodoro round past 0:00.
    func completePomodoroWorkReachedZeroIfNeeded() {
        guard let pomo = pomodoroEngine.active, pomo.phase == .workOvertime else { return }
        handlePomodoroWorkReachedZero()
        publishPomodoroState(at: now())
    }

    /// Standalone HID idle pause/resume under `pauseWithSession`.
    func observeStandalonePomodoroIdle(quiet: TimeInterval, now moment: Date) {
        guard let pomo = pomodoroEngine.active,
              pomo.isStandalone,
              pomo.phase == .working || pomo.phase == .workOvertime,
              engine.store.pomodoroPauseBehavior == .pauseWithSession else { return }
        // Expire stale idle pauses before allowing input to resume past `longAwayCap`.
        if pomodoroEngine.expireIfStale(cap: engine.store.longAwayCap) {
            onPomodoroHUDDismiss?()
            publishPomodoroState(at: moment)
            return
        }
        let threshold = engine.store.idlePauseThreshold
        guard !FocusConstants.isNever(threshold) else { return }
        if quiet >= threshold {
            let lastInput = moment.addingTimeInterval(-quiet)
            pomodoroEngine.pause(reason: .systemAbsent, at: lastInput)
            publishPomodoroState(at: moment)
        } else if quiet < FocusConstants.awayDebounce, pomo.pauseReason == .systemAbsent,
                  !screenLocked, readDisplayAwake(), !presenceGate.isAwaitingConfirmation {
            pomodoroEngine.resume(for: .systemAbsent, at: moment)
            publishPomodoroState(at: moment)
        }
    }

    /// Called once per second from `runTick()` right after `tickBreak()`.
    func tickPomodoro() {
        guard let currentPomo = pomodoroEngine.active else {
            syncPomodoroClock(at: now())
            return
        }
        // Sync synchronously if `engine.state` or `isHandedOff` moved on this tick
        // before the async `onStateChanged` hop arrives (e.g. idle expiry or away prompt),
        // or if an attached `.systemAbsent` pause can now lift after `resolveAway()`
        // cleared `currentNonCountingStart` while keeping `engine.state == .running`.
        let needsAbsentSync = !currentPomo.isStandalone
            && currentPomo.pauseReason == .systemAbsent
            && engine.state == .running
            && engine.currentNonCountingStart == nil
            && !screenLocked && readDisplayAwake() && !presenceGate.isAwaitingConfirmation
        if engine.state != previousSessionStateForPomodoro
            || engine.isHandedOff != previousHandedOffForPomodoro
            || needsAbsentSync {
            syncPomodoroWithSessionState()
        }
        if pomodoroEngine.expireIfStale(cap: engine.store.longAwayCap) {
            onPomodoroHUDDismiss?()
            publishPomodoroState(at: now())
            return
        }
        if pomodoroEngine.tick() {
            handlePomodoroWorkReachedZero()
        } else if let pomo = pomodoroEngine.active,
                  pomo.phase == .workOvertime,
                  !pomo.workDoneNoticed,
                  !pomo.isPaused {
            // Try again if nobody was here, the screen was locked or a call was on at 0:00.
            if pomodoroAutoBreakHeld { handlePomodoroWorkReachedZero() } else { deliverPomodoroWorkDonePrompt(pomo) }
        }
        publishPomodoroState(at: now())
    }

    /// Called on the 60 s heartbeat and before app termination.
    func heartbeatPomodoro() {
        pomodoroEngine.heartbeat()
    }

    /// Applies preference updates from `SettingsModel` immediately.
    func applyPomodoroPreferences() {
        publishPomodoroPreferences()
        syncPomodoroWithSessionState()
        syncPomodoroClock(at: now())
    }

    // MARK: - Story, History & Ask read models

    func pomodoroStats(on day: Date) -> PomodoroStats {
        pomodoroLog.stats(on: day, calendar: periodCalendar)
    }

    func pomodoroStats(in interval: DateInterval) -> PomodoroStats {
        pomodoroLog.stats(in: interval, calendar: periodCalendar)
    }

    func pomodoroStats(in interval: DateInterval, calendar: Calendar) -> PomodoroStats {
        pomodoroLog.stats(in: interval, calendar: calendar)
    }

    /// Factual round summary for a Story session card or Session Report,
    /// matched by stretch time overlap so renames/splits never orphan counts.
    func pomodoroSummary(for intervals: [DateInterval]) -> String? {
        let rounds = pomodoroLog.entries(overlapping: intervals, nonStandaloneOnly: true, completedOnly: true)
        guard !rounds.isEmpty else { return nil }
        return PomodoroStats.roundsPhrase(rounds.count)
    }

    /// Public read-only query of how the active Pomodoro transforms `plan`.
    func resolvedBreakPlanForActivePomodoro(_ plan: BreakPlan) -> BreakPlan? {
        effectiveBreakPlanForPomodoro(plan)
    }

    /// Effective break plan for `refreshBreak()`, applying `pomodoroBreakReminderPolicy`.
    func effectiveBreakPlanForPomodoro(_ plan: BreakPlan) -> BreakPlan? {
        guard let pomo = pomodoroEngine.active, pomo.phase != .awaitingNextRound else {
            return plan
        }
        switch engine.store.pomodoroBreakReminderPolicy {
        case .muteMainRhythm:
            var adjusted = plan
            adjusted.mainRhythmMuted = true
            return adjusted
        case .muteAll:
            return nil
        case .keepRunning:
            return plan
        }
    }

    // MARK: - Private helpers

    private func handlePomodoroWorkReachedZero() {
        guard let pomo = pomodoroEngine.active, pomo.phase == .workOvertime else { return }
        pomodoroAutoBreakHeld = false
        if engine.store.pomodoroAutoStartBreak && canTakeBreak && !engine.isHandedOff {
            // Nor does it start during a call: it would pause the session and
            // speak over it. Take a break still works there.
            guard hasRecentInput, !isInCall else {
                pomodoroAutoBreakHeld = true
                return
            }
            onPomodoroWorkDoneAutoBreak?()
            startPomodoroBreak()
            // Nothing is shown for this one, so it is said.
            if isOnBreak { onAnnounce?("Pomodoro complete. Your break has started.") }
            return
        }
        deliverPomodoroWorkDonePrompt(pomo)
    }

    /// Someone used the Mac in the last minute. Until then the end of a round
    /// waits: a card shown to an empty chair is used up unseen, and a pause
    /// dated back to before 0:00 may still show the round was not finished.
    private var hasRecentInput: Bool { presenceGate.latestQuiet < 60 }

    private func deliverPomodoroWorkDonePrompt(_ pomo: ActivePomodoro) {
        guard hasRecentInput, !screenLocked, readDisplayAwake(), !isAwaitingPresence,
              !(engine.state == .running && engine.currentNonCountingStart != nil) else { return }
        if onPomodoroWorkDone?(pomo) == true {
            pomodoroEngine.markWorkDoneNoticed()
        }
    }

    func syncPomodoroClock(at moment: Date) {
        guard let pomo = pomodoroEngine.active else {
            if pomodoroRemaining != 0 { pomodoroRemaining = 0 }
            if pomodoroOvertime != 0 { pomodoroOvertime = 0 }
            if pomodoroRemainingShare != 0 { pomodoroRemainingShare = 0 }
            if pomodoroProgress != 0 { pomodoroProgress = 0 }
            return
        }
        let rem = pomo.remaining(at: moment)
        let ot = pomo.overtime(at: moment)
        let remShare = pomo.remainingShare(at: moment)
        let prog = pomo.progressShare(at: moment)
        if pomodoroRemaining != rem { pomodoroRemaining = rem }
        if pomodoroOvertime != ot { pomodoroOvertime = ot }
        if pomodoroRemainingShare != remShare { pomodoroRemainingShare = remShare }
        if pomodoroProgress != prog { pomodoroProgress = prog }
    }

    private func publishPomodoroState(at moment: Date) {
        let current = pomodoroEngine.active
        if activePomodoro?.phase == .workOvertime, current?.phase == .working { onPomodoroHUDDismiss?() }
        if activePomodoro != current {
            activePomodoro = current
        }
        syncPomodoroClock(at: moment)
    }

    private func publishPomodoroPreferences() {
        let prefs = engine.store
        if pomodoroMenuBarMode != prefs.pomodoroMenuBarMode { pomodoroMenuBarMode = prefs.pomodoroMenuBarMode }
        if pomodoroMenuBarFormat != prefs.pomodoroMenuBarFormat { pomodoroMenuBarFormat = prefs.pomodoroMenuBarFormat }
        if pomodoroMenuBarIcon != prefs.pomodoroMenuBarIcon { pomodoroMenuBarIcon = prefs.pomodoroMenuBarIcon }
        if pomodoroOvertimeDisplay != prefs.pomodoroOvertimeDisplay { pomodoroOvertimeDisplay = prefs.pomodoroOvertimeDisplay }
        if pomodoroPreset != prefs.pomodoroPreset { pomodoroPreset = prefs.pomodoroPreset }
        if pomodoroCycleMode != prefs.pomodoroCycleMode { pomodoroCycleMode = prefs.pomodoroCycleMode }
        if pomodoroIdleStartBehavior != prefs.pomodoroIdleStartBehavior { pomodoroIdleStartBehavior = prefs.pomodoroIdleStartBehavior }
    }

    private func attachedSessionRequiresPause(state: SessionState, handedOff: Bool) -> Bool {
        switch state {
        case .running:
            return handedOff && engine.store.pomodoroHandOffBehavior == .pauseWhileHandedOff
        case .paused, .awaitingUserDecision:
            return true
        case .idle:
            return false
        }
    }

    private func alignNewWorkRoundPauseIfNeeded() {
        guard let next = pomodoroEngine.active, next.phase == .working, !next.isStandalone,
              engine.store.pomodoroPauseBehavior == .pauseWithSession else { return }
        if attachedSessionRequiresPause(state: engine.state, handedOff: engine.isHandedOff) {
            pomodoroEngine.pause(reason: .sessionPaused, at: now())
        }
    }

    private func isAwaitingUserDecision(_ sessionState: SessionState) -> Bool {
        if case .awaitingUserDecision = sessionState { return true }
        return false
    }
}
