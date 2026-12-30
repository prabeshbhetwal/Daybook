import Foundation

extension SessionEngine {
    // MARK: - Side effects

    /// `carryingOn`: the stretch is the same session to the person (a break or
    /// a declared away ended, an away answer that keeps the thread), so it keeps
    /// how it began. `keepingIdentity`: explicit `start(workType:intent:threadID:)`
    /// already set the target thread and name before calling `.launch`. Every
    /// other fresh start gets a brand-new thread and clears any stale name so it
    /// can never glue itself onto an earlier session or another day.
    func beginFreshSession(carryingOn: Bool = false, keepingIdentity: Bool = false) {
        // Every start from idle comes through here: Start, a quick start,
        // History's Continue. A retired category is
        // offered nowhere new, so none of them may begin one. A stretch that
        // carries on after a break keeps the category it was running under.
        // Unsorted is only how automatic mode files what it cannot place: a fresh session, Reset or Start
        // Fresh, is the person's and begins under a category they can start.
        if state == .idle || (!carryingOn && activeWorkType == .unsorted) {
            activeWorkType = activeWorkType.startableOrFallback
        }
        // Fresh starts are not managed by the score detector. A stretch that
        // carries on keeps whoever managed it, as it keeps how it began.
        if !carryingOn {
            activeIsAuto = false
            activeAutomaticAction = nil
            activeProvenance = .manual
            if !keepingIdentity {
                activeThreadID = UUID()
                store.sessionName = ""
            }
        }
        cancelDwell()
        sessionStartDate = now()
        totalPausedDuration = 0
        pausedSpans = []
        agentSpans = []
        agentAppsSeenAt = [:]
        pauseStartDate = nil
        awayInterval = nil
        shadowAway = 0
        shadowAwaySpans = []
        decisionStartDate = nil
        awayReturnedAt = nil
        pendingDecisionID = nil
        workBeforePendingAway = nil
        activeRecordID = UUID()
        state = .running
    }

    /// - Parameter moment: when the pause really began. Idle pauses are
    ///   backdated to the last keypress, so the interval that proves the user is
    ///   gone is excluded along with the rest of the absence. Clamped forward to
    ///   `now()` so a bad sample can never place a pause in the future, and
    ///   back no further than the session's start or the end of its last
    ///   pause: the last keypress can be older than both. A film that stopped
    ///   for a moment and went on re-paused back to the keypress before it,
    ///   and the minutes already banked came off a second time — 20 minutes
    ///   of work read as 5. A session started after a quiet half hour asked
    ///   about 32 minutes away two minutes in.
    func enterPause(reason: PauseReason, at moment: Date? = nil) {
        cancelDwell()
        if reason == .idle, awayInterval == nil, state != .paused(reason: .idle) {
            departureApp = recordableApp
        }
        pauseStartDate = min(max(moment ?? now(), pauseFloor), now())
        state = .paused(reason: reason)
    }

    /// Pauses a session the app started from when its work stopped, not from
    /// when that became clear: the minutes in between went to something else.
    func pauseAutomatically(_ pause: AutomaticPause) {
        guard state == .running, activeIsAuto, activeProvenance.origin != .rule, !isHandedOff else { return }
        transitionRevision &+= 1
        lastLongAwayTransition = nil
        enterPause(reason: .manual, at: pause.cutoff)
        automaticPauseDeadline = pause.deadline
        persist()
        onStateChanged?(state)
    }

    /// Leaves a longer trip to another app out of a session the app started,
    /// up to `moment`. The detector looks every half minute; whatever saves
    /// the session or stops its clock in between asks here first. The session
    /// stays running, with the trip a pause that is over, so what comes next
    /// goes on as it would have. A session the person started is never asked about.
    func leaveOutTripUnderWay(until moment: Date? = nil) {
        guard let trip = tripUnderWaySpan(until: moment) else { return }
        totalPausedDuration += trip.duration
        addPausedSpan(trip.start, trip.end)
    }

    /// Resumes a session the app paused from when work began again, not from
    /// when that became clear. A pause that is also an absence ends as an
    /// ordinary resume ends it.
    func resumeAutomatically(from moment: Date) {
        guard let pause = automaticPause, !pause.expired(at: now()) else { return }
        guard awayInterval == nil, !absenceOutgrewCap() else {
            transition(on: .manualResume)
            return
        }
        transitionRevision &+= 1
        lastLongAwayTransition = nil
        let paused = pause.cutoff
        let resumed = min(max(moment, paused), now())
        totalPausedDuration += max(0, resumed.timeIntervalSince(paused))
        addPausedSpan(paused, resumed)
        pauseStartDate = nil
        state = .running
        persist()
        onStateChanged?(state)
    }

    /// Folds any open lock/sleep `awayInterval` into `pauseStartDate` and clears
    /// `awayInterval` so exiting a pause never leaves a dangling away interval
    /// that a subsequent `.idleObserved` or `resolveAway` would subtract again.
    func foldOpenAwayIntoPause() {
        guard let interval = awayInterval else { return }
        let awayStart = min(max(interval.start, pauseFloor), now())
        if let began = pauseStartDate {
            if awayStart < began { pauseStartDate = awayStart }
        } else {
            pauseStartDate = awayStart
        }
        awayInterval = nil
    }

    func leavePause() {
        foldOpenAwayIntoPause()
        if let start = pauseStartDate {
            let end = now()
            totalPausedDuration += interval(from: start)
            addPausedSpan(start, end)
        }
        pauseStartDate = nil
        state = .running
    }

    func addPausedSpan(_ start: Date, _ end: Date) {
        guard end > start else { return }
        pausedSpans.append(DateInterval(start: start, end: end))
    }

    func trustedPausedSpans(until end: Date) -> [DateInterval]? {
        let clampedEnd = min(max(end, sessionStartDate), now())
        let spans = allNonCountingSpans(until: clampedEnd).compactMap { span -> DateInterval? in
            let low = max(sessionStartDate, span.start)
            let high = min(clampedEnd, span.end)
            return high > low ? DateInterval(start: low, end: high) : nil
        }.sorted { $0.start < $1.start }
        let paused = max(0, clampedEnd.timeIntervalSince(sessionStartDate) - elapsed(endingAt: clampedEnd))
        return PauseAllocation.isTrusted(spans, start: sessionStartDate, end: clampedEnd, pausedTotal: paused)
            ? spans : nil
    }

    /// The running record's pauses so far, the open one included; nil when the engine does not
    /// trust its own spans. A public name for `trustedPausedSpans(until:)`, which `keep_internals`
    /// keeps private to the engine's files. Read-only.
    func pausedSpansSoFar(until end: Date) -> [DateInterval]? {
        trustedPausedSpans(until: end)
    }

    /// Ends a declared away. The user said they were leaving, so there is
    /// nothing to ask — but an absence long enough to have been asked about is
    /// a break, and a break ends a stretch: the stretch closes where they left,
    /// the gap is written down as "Away", and the work resumes as a new stretch
    /// on the same thread with its clock at zero — exactly what answering "It
    /// was a break" does. Resuming the same stretch instead read "45 minutes"
    /// to someone who had been back for four. A shorter away stays a pause.
    func endDeclaredAway() {
        foldOpenAwayIntoPause()
        guard let began = pauseStartDate else {
            state = .running
            return
        }
        let absence = interval(from: began)
        if absence < breakThreshold {
            leavePause()
            return
        }
        let thread = activeThreadID
        // `elapsed` already subtracts the live pause, so the record carries
        // exactly the work done before they left.
        guard archiveCurrentSession(endingAt: began) else { return }
        if absence >= store.minimumRecordedSession {
            saveRests(adding: SessionRecord(name: "Away", workType: .breakTime,
                                            start: began, end: now(), workSeconds: absence,
                                            threadID: UUID(), breakOrigin: .away))
        }
        beginFreshSession(carryingOn: true)
        activeThreadID = thread
    }

    /// Saves `rest`, after any rest an earlier write could not. One the
    /// archive refuses waits, under the same id, for the next stretch to be
    /// archived (Stop among them) or the next rest, so a rest whose write
    /// landed after all, or a relaunch from an older snapshot, never saves it
    /// twice. A refusal is logged, not put in awayDecisionError: that field
    /// means an ending awaits finalisation, and a stale value would start a
    /// false retry.
    func saveRests(adding rest: SessionRecord? = nil) {
        if let rest { pendingRests.append(rest) }
        var waiting: [SessionRecord] = []
        for rest in pendingRests where !archive.records.contains(where: { $0.id == rest.id }) {
            if let error = archive.append(rest) {
                Diagnostics.log("the \(rest.name) rest could not be saved yet: \(error)")
                waiting.append(rest)
            }
        }
        pendingRests = waiting
    }

    /// Ends a watching pause. Quiet — nobody left, nothing to ask. The stretch
    /// is banked like any pause and, when it lasted at least `breakThreshold`,
    /// written down as a rest named "Watching", so the timeline and the
    /// Sessions card can say where the evening went instead of showing a gap.
    /// `endingAt` closes it earlier than now when the watching stopped a while
    /// ago and the seconds since belong to whatever pause follows.
    func endWatchingPause(endingAt moment: Date? = nil) {
        cancelDwell()
        foldOpenAwayIntoPause()
        let end = min(moment ?? now(), now())
        if let began = pauseStartDate {
            let watched = max(0, end.timeIntervalSince(began))
            totalPausedDuration += watched
            addPausedSpan(began, end)
            if watched >= store.breakThreshold, watched >= store.minimumRecordedSession {
                saveRests(adding: SessionRecord(name: "Watching", workType: .breakTime,
                                                start: began, end: end, workSeconds: watched,
                                                threadID: UUID(), breakOrigin: .watching))
            }
        }
        pauseStartDate = nil
        state = .running
    }

    /// Moves an idle pause that began at an agent's last step back to the last
    /// input, once the long-away cap shows nobody was here. Only the store's
    /// live sampler knows where a pause began: a pause restored at launch, or
    /// one that began when a film ended, keeps its saved start, or a relaunch
    /// after a long film took the film's credited time back.
    func backdateAgentIdlePause(toLastInput lastInput: Date, convertPassiveWatching: Bool = false) {
        if state == .paused(reason: .idle), let began = pauseStartDate, lastInput < began {
            enterPause(reason: .idle, at: lastInput)
        } else if convertPassiveWatching, state == .paused(reason: .watching),
                  let began = pauseStartDate, lastInput <= began.addingTimeInterval(2) {
            // Passive-only traffic under `.pauseQuietly` never commits a
            // synthetic "Watching" rest once the passive cap falls back to idle.
            enterPause(reason: .idle, at: min(lastInput, began))
        }
    }

    /// Ends an idle pause because input has returned.
    ///
    /// An idle pause is the app's own observation, not the user's act, so its
    /// end is resolved the way any observed absence is — through
    /// `resolve(away:)`: excluded either way, asked about past `breakThreshold`,
    /// ended past the cap (callers judge the cap first). It used to resume
    /// silently at any length, so a forty-minute absence with the screen never
    /// locked was never asked about while the same forty minutes behind a lock
    /// was — and the settings explainer promised the question for both. The
    /// live pause is lifted *without* banking it: `resolve` banks the same
    /// seconds itself.
    func endIdlePause() {
        foldOpenAwayIntoPause()
        guard let began = pauseStartDate else {
            state = .running
            return
        }
        let absence = interval(from: began)
        pauseStartDate = nil
        state = .running
        resolve(away: absence, startedAt: began)
    }
}
