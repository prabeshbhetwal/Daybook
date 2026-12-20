import Foundation

extension SessionEngine {
    /// A work-app activation can resume directly, without a score reading.
    /// Apply the same exclusions to a guessed session on this path.
    private func excludesGuessResume(in bundleID: String?) -> Bool {
        guard case .paused(let reason) = state, activeIsAuto, activeProvenance.origin == .automatic,
              store.activityRuleAutomationEnabled, let id = bundleID.flatMap(ActivityRule.normalisedBundleID)
        else { return false }
        switch reason {
        case .manual, .distractionApp:
            return ActivityRule.excludedApps(in: store.activityRules).contains(id)
        default:
            return false
        }
    }

    /// §3.1 rows for `.paused`. The `.watching` rows come first and win.
    func transitionFromPaused(on event: SessionEvent) -> Bool? {
        // A break the person started ends only by their say-so (or its own
        // cap, judged by `expireBreakIfOutgrown`). A work app in front,
        // input, a lock, a film, Pause and the rest leave it as it is, so
        // glancing at Slack is still a break and no row below can resume it.
        // A break pause with no break to go with it is a plain pause.
        if case .paused(.onBreak) = state, activeBreak != nil {
            guard event == .manualResume else { return false }
            guard endBreak() != nil else { onStateChanged?(state); return nil }
            return false
        }
        var forceEmit = false
        switch (state, event) {

        // .paused(.watching) — presence without input; input ends it quietly
        case (.paused(.watching), .appActivated(let bundleID, let name)):
            if isSelf(bundleID) { break }
            recordApp(bundleID: bundleID, name: name)
            endWatchingPause()
        case (.paused(.watching), .watchingObserved):
            break // still watching
        case (.paused(.watching), .idleObserved(let seconds)):
            if seconds < store.idlePauseThreshold && seconds < store.longAwayCap {
                // Input is back, or the watching has just ended. Close the
                // watched stretch where it ended so a later idle pause can
                // back-date cleanly without leaking post-film seconds.
                let endAt = seconds < FocusConstants.awayDebounce ? now() : now().addingTimeInterval(-seconds)
                endWatchingPause(endingAt: endAt)
            } else if seconds >= store.idlePauseThreshold {
                // The watching ended a while ago and nobody has touched the
                // machine since. From here it is an ordinary idle pause,
                // measured from when the watching ended — not from the last
                // keypress before the film, which would put the film into the
                // question asked on return.
                let ended = now().addingTimeInterval(-seconds)
                endWatchingPause(endingAt: ended)
                enterPause(reason: .idle, at: ended)
            } else {
                // `idlePauseThreshold` is Never or above `longAwayCap`, and the
                // quiet since watching ended has already reached the cap.
                let ended = now().addingTimeInterval(-seconds)
                endWatchingPause(endingAt: ended)
                endStretch(leftAt: max(ended, pauseFloor))
            }
        case (.paused(.watching), .awayBegan(let trigger, _)):
            // A lock or sleep during the watching: the watched stretch closes
            // here and the absence begins now, so the question on return is
            // about the time away, not the film before it.
            endWatchingPause()
            recordAway(trigger)
        case (.paused(.watching), .awayEnded):
            if let interval = awayInterval {
                awayInterval = nil
                let absent = self.interval(from: interval.start)
                endWatchingPause(endingAt: interval.start)
                resolve(away: absent, startedAt: interval.start)
            } else {
                // A display waking mid-film with no open away says the user was there all along.
                endWatchingPause()
            }
        case (.paused(.watching), .manualResume):
            endWatchingPause()

        // .paused
        case (.paused(let reason), .appActivated(let bundleID, let name)):
            if isSelf(bundleID) { break }
            recordApp(bundleID: bundleID, name: name)
            cancelDwell()
            if reason == .idle {
                // Any activation is input, and input is the user back. An idle
                // pause is the app's own observation rather than the user's
                // act, so its end is resolved like any absence the app
                // observed: ended past the cap, asked about past the
                // threshold, resumed quietly below it. Touching a work app
                // after the cap starts a fresh one only when legacy
                // auto-sessions are enabled, matching `.idle`.
                foldOpenAwayIntoPause()
                if absenceOutgrewCap() {
                    let startsFresh = store.automationMode == .legacyHeuristic
                        && categories.category(for: bundleID) == .work
                    _ = completeLongAway(intent: startsFresh ? .beginFreshSession : .endOnly)
                } else {
                    endIdlePause()
                }
            } else if categories.category(for: bundleID) == .work {
                let lockedFor = awayInterval.map { self.interval(from: $0.start) } ?? 0
                foldOpenAwayIntoPause()
                if absenceOutgrewCap() {
                    // Coming back to work after an absence past the cap: the
                    // old session ended where they left. Only the explicitly
                    // enabled legacy heuristic auto-starts a fresh session from
                    // an app activation; otherwise the expired stretch closes
                    // cleanly to `.idle`.
                    let startsFresh = store.automationMode == .legacyHeuristic
                    _ = completeLongAway(intent: startsFresh ? .beginFreshSession : .endOnly)
                } else if lockedFor >= store.longAwayCap, let began = pauseStartDate {
                    endStretch(leftAt: began)
                    if store.automationMode == .legacyHeuristic, state == .idle {
                        beginWorkAppSession()
                    }
                } else if reason == .away {
                    endDeclaredAway()
                } else if !excludesGuessResume(in: bundleID) {
                    leavePause()
                }
            }
            // .neutral and .breakTime leave a deliberate pause untouched (D5)
        case (.paused(let reason), .overrideApplied(let bundleID)):
            if currentAppBundleID == bundleID,
               categories.category(for: bundleID) == .work {
                let lockedFor = awayInterval.map { self.interval(from: $0.start) } ?? 0
                foldOpenAwayIntoPause()
                if absenceOutgrewCap() {
                    let startsFresh = store.automationMode == .legacyHeuristic
                    _ = completeLongAway(intent: startsFresh ? .beginFreshSession : .endOnly)
                } else if lockedFor >= store.longAwayCap, let began = pauseStartDate {
                    endStretch(leftAt: began)
                    if store.automationMode == .legacyHeuristic, state == .idle {
                        beginWorkAppSession()
                    }
                } else if !excludesGuessResume(in: bundleID) {
                    switch reason {
                    case .away: endDeclaredAway()
                    case .idle: endIdlePause()
                    case .watching: endWatchingPause()
                    default: leavePause()
                    }
                }
            }
        case (.paused(let reason), .manualResume):
            let lockedFor = awayInterval.map { self.interval(from: $0.start) } ?? 0
            foldOpenAwayIntoPause()
            if absenceOutgrewCap() {
                _ = completeLongAway(intent: .resumeOnSameThread)
            } else if lockedFor >= store.longAwayCap, let began = pauseStartDate {
                let previousThread = activeThreadID
                endStretch(leftAt: began)
                if state == .idle {
                    activeThreadID = previousThread
                    beginFreshSession(keepingIdentity: true)
                }
            } else if reason == .away {
                endDeclaredAway()
            } else {
                leavePause()
            }
        case (.paused, .awayBegan(let trigger, let startedAt)):
            recordAway(trigger, startedAt: startedAt)
        case (.paused(let reason), .awayEnded):
            // Already paused, so the pause accounts for the away time — unless
            // the absence began *before* the pause did. A lid closed at 15:50
            // opens an away; the idle sampler, which cannot see through sleep
            // (HID idle does not advance while the machine is off), may
            // back-date its pause only to 17:19; the absence is still the
            // earlier of the two. Dropping the interval here left 89 minutes
            // of closed lid standing as work.
            let lockedFor = awayInterval.map { self.interval(from: $0.start) } ?? 0
            foldOpenAwayIntoPause()
            // Unless the pause is an unattended one that the lock has now run
            // past the cap. That is the ordinary overnight: input stops, the
            // session pauses itself, the display sleeps and locks, and the
            // next event is this unlock in the morning. Left to the ticker,
            // the first sample after waking already sees fresh input — the
            // unlock itself — and would merge the whole night back into a
            // surviving session. Same rule as the lock path in `resolve`:
            // ended where input stopped.
            if absenceOutgrewCap() {
                _ = completeLongAway(intent: .endOnly)
            } else if lockedFor >= store.longAwayCap, let began = pauseStartDate {
                // A break-app pause is the user present, so the cap leaves it
                // alone. A lock past the cap is the user gone: Netflix, then
                // the night, must not resume from the evening when Xcode comes
                // up in the morning. Ended where the pause began.
                endStretch(leftAt: began)
            } else if reason == .idle {
                // Unlocking is the user back. The idle pause ends the way an
                // observed absence does — asked about past the threshold.
                endIdlePause()
            }
        case (.paused, .resetSession):
            guard archiveCurrentSession() else { onStateChanged?(state); return nil }
            beginFreshSession()
            forceEmit = true
        case (.paused, .markedAway):
            // Already stopped, but the reason matters: it changes what the menu
            // bar says and, through the coordinator, whether the background
            // recorder keeps running. Restamping `pauseStartDate` via
            // `enterPause` would silently turn the pause so far back into work.
            cancelDwell()
            state = .paused(reason: .away)
        case (.paused(let reason), .idleObserved(let seconds)):
            // An absence opened by a lock or a sleep and never closed by a
            // wake folds in first, so the cap and the question measure from
            // where it truly began.
            // Raw idle seconds from before a declared Hand-Off must never reach
            // across `handOffClosedAt` to kill the post-limit idle pause early.
            let declaredEnd = [handOffClosedAt,
                               agentSpans?.filter(\.isDeclared).map(\.end).max()].compactMap { $0 }.max()
            let boundedSeconds = declaredEnd.map { min(seconds, max(0, now().timeIntervalSince($0))) } ?? seconds
            let unattended = max(boundedSeconds, awayInterval.map { self.interval(from: $0.start) } ?? 0)
            if seconds < FocusConstants.awayDebounce, awayInterval != nil {
                foldOpenAwayIntoPause()
            }
            if absenceOutgrewCap() {
                _ = completeLongAway(intent: .endOnly)
            } else if unattended >= store.longAwayCap, let began = pauseStartDate {
                // A break-app pause with nobody touching the machine, a lock
                // never closed by a wake, or a restored idle pause whose raw
                // quiet passed the cap: the user left.
                let leftAt = awayInterval.map { min(began, max(pauseFloor, $0.start)) } ?? began
                endStretch(leftAt: leftAt)
            } else if reason == .idle, seconds < FocusConstants.awayDebounce {
                // Only an idle pause lifts itself on real input (under the away debounce).
                // A pause the user pressed stays pressed until they say otherwise — the
                // app must not overrule a deliberate act just because a key was struck.
                endIdlePause()
            }
        case (.paused, .launch), (.paused, .manualPause),
             (.paused, .dwellExpired), (.paused, .decision), (.paused, .watchingObserved):
            break // documented no-op
        default:
            break // unreachable: every row for this state is listed above
        }
        return forceEmit
    }
}
