import Foundation

extension SessionEngine {

    // MARK: - Transition table (§3.1)

    func transition(on event: SessionEvent) {
        if handOffScreenLocked, isHandedOff {
            // A delayed wake/lock callback can arrive before the next timer tick.
            observeHandOff(lastInput: nil)
        }
        transitionRevision &+= 1
        lastLongAwayTransition = nil
        let previous = state
        let previousDecisionID = pendingDecisionID
        var forceEmit = false

        // Each handler returns whether to emit without a state change, or nil
        // when it has already reported and the transition stops there.
        let emits: Bool?
        switch state {
        case .idle: emits = transitionFromIdle(on: event)
        case .running: emits = transitionFromRunning(on: event)
        case .paused: emits = transitionFromPaused(on: event)
        case .awaitingUserDecision: emits = transitionFromAwaitingDecision(on: event)
        }
        let closedBefore = closedAbsence, refusedBefore = refusedAbsence
        noteClosedAbsence(after: previous)
        noteReturnToRefusedEnd(on: event)
        guard let emits else {
            if closedAbsence != closedBefore || refusedAbsence != refusedBefore { persist() }
            return
        }
        let closedAbsenceQuestion = askAboutClosedAbsence(on: event)
        // A relaunch must not ask again, or forget to.
        forceEmit = emits || closedAbsence != closedBefore || refusedAbsence != refusedBefore
        // Anything that stops the clock, or takes the person from the Mac
        // (a lock, a real machine sleep), ends a hand-off where it happened.
        // Display dimming alone leaves a declared cloud hand-off running.
        // An opt-in lock survival also leaves a declared hand-off running
        // through a screen lock, never through sleep.
        if handOffSince != nil {
            var leaves = state != .running
            if case .awayBegan(let trigger, _) = event {
                if trigger == .displaySleep {
                    // Display dimming is not leaving the Mac.
                } else if trigger == .screenLock, store.handOffMaySurviveScreenLock {
                    // Opt-in: the declared cloud hand-off continues while locked.
                } else {
                    leaves = true
                }
            }
            if leaves {
                endHandOff(at: now())
                forceEmit = true
            }
        }

        if case .refused = lastLongAwayTransition?.outcome { forceEmit = true }
        if state != previous || pendingDecisionID != previousDecisionID || forceEmit {
            persist()
            onStateChanged?(state)
        }
        if case .awaitingUserDecision(let away, let app) = state,
           state != previous || pendingDecisionID != previousDecisionID {
            onNeedsDecision?(away, app)
        }
        if let closedAbsenceQuestion { onClosedAbsenceEnded?(closedAbsenceQuestion) }
    }

    /// §3.1 rows for `.idle`.
    func transitionFromIdle(on event: SessionEvent) -> Bool? {
        var forceEmit = false
        switch (state, event) {

        // .idle
        case (.idle, .launch):
            beginFreshSession(keepingIdentity: true)
        case (.idle, .appActivated(let bundleID, let name)):
            // An app in front is not a session. Automatic starts wait for
            // sustained work (`AutoSessionDetector`, `ActivityRuleDetector`),
            // so a glance at a work app records app use and nothing else.
            recordApp(bundleID: bundleID, name: name)
        case (.idle, .resetSession):
            beginFreshSession()
            forceEmit = true
        case (.idle, .markedAway), (.idle, .idleObserved):
            break // nothing to pause; the coordinator still stops recording
        case (.idle, _):
            break // documented no-op: nothing runs before the session starts
        default:
            break // unreachable: every row for this state is listed above
        }
        return forceEmit
    }

    /// §3.1 rows for `.running`.
    func transitionFromRunning(on event: SessionEvent) -> Bool? {
        var forceEmit = false
        switch event {
        case .awayBegan(_, let startedAt): leaveOutTripUnderWay(until: startedAt)
        case .manualPause, .markedAway: leaveOutTripUnderWay()
        default: break
        }
        switch (state, event) {

        // .running
        case (.running, .awayBegan(let trigger, let startedAt)):
            if isHandedOff, trigger == .displaySleep { break }
            if isHandedOff, trigger == .screenLock, store.handOffMaySurviveScreenLock {
                // No away interval: an away would bank a pause that clips the
                // declared Agent span and ask the away question on unlock.
                handOffScreenLocked = true
                persist()
                break
            }
            recordAway(trigger, startedAt: startedAt)
        case (.running, .awayEnded):
            // Unlock after an opt-in lock-surviving hand-off: the person is
            // back at an unlocked screen. The hand-off continues until input
            // or the unattended limit, as after display wake.
            if handOffScreenLocked {
                handOffUnlockedAt = now()
                handOffScreenLocked = false
                persist()
                forceEmit = true
            }
            resolveAway()
        case (.running, .appActivated(let bundleID, let name)):
            if isSelf(bundleID) { break }   // our own alert must not cancel a dwell
            recordApp(bundleID: bundleID, name: name)
            cancelDwell()
            if !isHandedOff, awayInterval == nil, categories.category(for: bundleID) == .breakTime, let bundleID {
                scheduleDwell(for: bundleID)
            }
        case (.running, .dwellExpired(let bundleID)):
            if !isHandedOff, awayInterval == nil, currentAppBundleID == bundleID,
               categories.category(for: bundleID) == .breakTime {
                enterPause(reason: .distractionApp(bundleID: bundleID))
            }
        case (.running, .overrideApplied(let bundleID)):
            if currentAppBundleID == bundleID,
               categories.category(for: bundleID) == .breakTime {
                cancelDwell()
                enterPause(reason: .distractionApp(bundleID: bundleID))
            }
        case (.running, .manualPause):
            enterPause(reason: .manual)
        case (.running, .markedAway):
            enterPause(reason: .away)
        case (.running, .idleObserved(let seconds)):
            // Handed off, quiet is the agent's: `observeHandOff` decides.
            if isHandedOff { break }
            if seconds < FocusConstants.awayDebounce, awayInterval != nil {
                // Confirmed input with an absence open: the person is back.
                // This is the only trustworthy end an unlocked absence has —
                // wakes are the machine's.
                resolveAway()
            } else if seconds >= store.idlePauseThreshold {
                enterPause(reason: .idle, at: now().addingTimeInterval(-seconds))
            } else if seconds >= store.longAwayCap {
                // When idle-pause is Never or above `Stop session after`, an
                // absence past the cap still ends the stretch where input stopped,
                // clamped above `pauseFloor` so earlier pauses and declared
                // hand-off work are never double-subtracted or erased.
                let leftAt = min(max(now().addingTimeInterval(-seconds), pauseFloor), now())
                endStretch(leftAt: leftAt)
            }
        case (.running, .watchingObserved(let seconds, let byAgent)):
            if isHandedOff { break }
            // Quiet, but watched: something on screen is keeping the display
            // awake, or an agent is at work. Nobody left, so this is never an
            // absence to ask about. In a session whose work is attending —
            // Meetings, Learning — or an agent's run the user counts as work,
            // it is the work; anywhere else the clock stops quietly,
            // back-dated to the last input like an idle pause.
            if seconds >= store.idlePauseThreshold, !watchingCounts(byAgent: byAgent) {
                enterPause(reason: .watching, at: now().addingTimeInterval(-seconds))
            }
        case (.running, .resetSession):
            guard archiveCurrentSession() else { onStateChanged?(state); return nil }
            beginFreshSession()
            forceEmit = true
        case (.running, .launch), (.running, .manualResume), (.running, .decision):
            break // documented no-op: already running
        default:
            break // unreachable: every row for this state is listed above
        }
        return forceEmit
    }

    /// §3.1 rows for `.awaitingUserDecision`: record, never transition (D10).
    func transitionFromAwaitingDecision(on event: SessionEvent) -> Bool? {
        var forceEmit = false
        switch (state, event) {

        // .awaitingUserDecision — record, never transition (D10)
        case (.awaitingUserDecision, .decision(let decision)):
            apply(decision)
        case (.awaitingUserDecision, .resetSession):
            guard archiveCurrentSession() else { onStateChanged?(state); return nil }
            beginFreshSession()
            forceEmit = true
        case (.awaitingUserDecision, .appActivated(let bundleID, let name)):
            if isSelf(bundleID) { break }
            recordApp(bundleID: bundleID, name: name)
            // The clock follows the app as in a running session: a work app
            // ends a break app's pause, a break app starts its dwell.
            cancelDwell()
            if categories.category(for: bundleID) == .work { endBreakAppPauseWhileAwaiting() }
            else { scheduleBreakDwellIfNeeded() }
            // Switching apps can flip `returnKeepsThread` while the prompt is open.
            forceEmit = true
        case (.awaitingUserDecision, .awayBegan(let trigger, let startedAt)):
            recordAway(trigger, startedAt: startedAt)
        case (.awaitingUserDecision, .awayEnded):
            // The card owns the pending question, but a second absence that
            // ends while it is up is a fact about time, not about the question
            // — bank it so `apply` can exclude it (and promote it as a follow-up
            // question once the first is answered). Past the cap there is no
            // session left to continue: it ended there, and the question waits
            // on its own day.
            if !endAtSecondAbsence() { closeSecondAbsence() }
        case (.awaitingUserDecision, .markedAway):
            // Saying "I am away" answers the pending question in the same breath:
            // the gap was a break, and this one is too.
            apply(.continueSession, promoteQueuedAbsence: false)
            if state == .running { enterPause(reason: .away) }
            else if case .paused(.distractionApp) = state { state = .paused(reason: .away) }
        case (.awaitingUserDecision, .manualResume):
            // Manual escape hatch: if the alert was suppressed (D10) or dismissed
            // without an answer, the menu must still be able to free the session.
            // Resuming by hand is the conservative reading — the break is discarded.
            apply(.continueSession, promoteQueuedAbsence: false)
            if case .paused(.distractionApp) = state { leavePause() }
        case (.awaitingUserDecision, .idleObserved(let seconds)):
            noteQuietWhileAwaiting(seconds)
        case (.awaitingUserDecision, .watchingObserved(let seconds, let byAgent)):
            // Watched in a break app is what its pause is for.
            if pauseStartDate == nil, !watchingCounts(byAgent: byAgent) { noteQuietWhileAwaiting(seconds) }
        case (.awaitingUserDecision, .dwellExpired(let bundleID)):
            forceEmit = startBreakAppPauseWhileAwaiting(in: bundleID)
        case (.awaitingUserDecision, .overrideApplied(let bundleID)):
            guard currentAppBundleID == bundleID else { break }
            if categories.category(for: bundleID) == .work {
                cancelDwell()
                endBreakAppPauseWhileAwaiting()
                forceEmit = true
            } else {
                forceEmit = startBreakAppPauseWhileAwaiting(in: bundleID)
            }
        case (.awaitingUserDecision, .launch), (.awaitingUserDecision, .manualPause):
            break // documented no-op: the alert owns the next transition
        default:
            break // unreachable: every row for this state is listed above
        }
        return forceEmit
    }

    /// Whether quiet while something is watched is still session time: the
    /// work type's own rule, or the user's word on agents.
    func watchingCounts(byAgent: Bool) -> Bool {
        activeWorkType.countsWhileWatching || (byAgent && store.agentQuietPolicy.keepsSessionRunning)
    }
}
