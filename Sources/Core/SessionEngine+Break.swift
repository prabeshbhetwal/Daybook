import Foundation

extension SessionEngine {
    // MARK: - Timed breaks

    /// Whether a break may begin now: none is under way, the away question is
    /// not waiting, and the session is not paused because nobody was here.
    /// The popover and the Session menu ask this to offer Take a break only
    /// where `startBreak` would accept it.
    var canStartBreak: Bool {
        guard activeBreak == nil else { return false }
        switch state {
        case .awaitingUserDecision, .paused(.away), .paused(.idle), .paused(.systemSleep): return false
        case .paused, .idle, .running: return true
        }
    }

    /// Begins a break of `length` seconds. Refused (false) while one is
    /// already under way, while the away question waits, and while the session
    /// is paused because nobody was here (away, idle, asleep): those are
    /// absences with their own accounting, not a break anyone started.
    ///
    /// A running session pauses as `.onBreak`; the pause it was already in
    /// (Pause, a break app, a film) is left first, the way Resume leaves it,
    /// unless it outgrew `longAwayCap`: that session ends where the person left.
    /// With no session the break stands alone and nothing starts. It does
    /// not emit `onStateChanged`: the caller refreshes, as for a transition.
    @discardableResult
    func startBreak(length: TimeInterval, label: String? = nil) -> Bool {
        guard canStartBreak, length.isFinite, length > 0 else { return false }
        // Resolve or fold any open lock/sleep away interval first so starting a
        // break right after wake never archives unattended sleep as work or
        // double-subtracts an overlap with an already-active pause.
        var lockedFor: TimeInterval = 0
        if awayInterval != nil {
            if case .paused(.watching) = state, let interval = awayInterval {
                awayInterval = nil
                let absent = self.interval(from: interval.start)
                endWatchingPause(endingAt: interval.start)
                resolve(away: absent, startedAt: interval.start)
                guard canStartBreak else {
                    persist()
                    onStateChanged?(state)
                    if case .awaitingUserDecision(let away, let app) = state {
                        onNeedsDecision?(away, app)
                    }
                    return false
                }
            } else if case .paused = state {
                lockedFor = awayInterval.map { self.interval(from: $0.start) } ?? 0
                foldOpenAwayIntoPause()
            } else {
                resolveAway()
                guard canStartBreak else {
                    persist()
                    onStateChanged?(state)
                    if case .awaitingUserDecision(let away, let app) = state {
                        onNeedsDecision?(away, app)
                    }
                    return false
                }
            }
        }
        let planned = min(length, BreakLength.maximum)
        // A pause nobody has been at since before the cap is no stretch to
        // resume: that session ended where the person left, as any long
        // absence ends it, and the break stands alone. Resuming it would start
        // a new session for the break to pause. The result of that ending
        // stays, for the store to show.
        let outgrown = absenceOutgrewCap() || (lockedFor >= store.longAwayCap && pauseStartDate != nil)
        if outgrown {
            // A refusal from an earlier try must not outlive a retry that works.
            awayDecisionError = nil
            if absenceOutgrewCap() {
                guard completeLongAway(intent: .endOnly).outcome.applied else { return false }
            } else if let began = pauseStartDate {
                endStretch(leftAt: began)
                guard state == .idle else { return false }
            }
        } else if case .paused = state {
            // Not `transition(on:)`: that would announce a running state that
            // lasts no time. A refused save leaves the pause standing.
            _ = transitionFromPaused(on: .manualResume)
            guard state == .running else { return false }
        }
        // What `transition(on:)` does before any event: a new moment, so the
        // result of an earlier long absence is not shown again beside the break.
        transitionRevision &+= 1
        if !outgrown { lastLongAwayTransition = nil }
        let began = now()
        let typed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        deferredRestoredBreakID = nil
        activeBreak = ActiveBreak(start: began, plannedEnd: began.addingTimeInterval(planned),
                                  label: typed?.isEmpty == false ? typed : nil,
                                  threadID: state == .running ? activeThreadID : nil)
        if state == .running {
            if handOffSince != nil { endHandOff(at: began) }
            enterPause(reason: .onBreak)
        }
        persist()
        return true
    }

    /// Adds time to the break, up to `BreakLength.maximum` in all. The
    /// break-over prompt is due again at the new end, so it is no longer
    /// noticed.
    func extendBreak(by seconds: TimeInterval) {
        guard var brk = activeBreak, seconds.isFinite, seconds > 0 else { return }
        // The sum is clamped, not just the input: two huge extensions would
        // add up to infinity, which no snapshot can store.
        let length = min(brk.plannedLength + seconds, BreakLength.maximum)
        guard length > brk.plannedLength else { return }
        brk.plannedEnd = brk.start.addingTimeInterval(length)
        brk.overNoticed = false
        activeBreak = brk
        persist()
    }

    /// Records that the break-over prompt has been shown.
    func markBreakOverNoticed() {
        guard var brk = activeBreak, !brk.overNoticed else { return }
        brk.overNoticed = true
        activeBreak = brk
        persist()
    }

    /// Ends the break at `end` (default now), clamped to the break's own span,
    /// and returns the end used. Nil, with the break kept, when there is none
    /// or the stretch it paused could not be saved.
    ///
    /// The stretch closes where the break began and, like `endDeclaredAway`,
    /// work goes on as a new stretch on the same thread, its clock starting at
    /// `end`. With no session behind the break nothing resumes. Emits nothing:
    /// the caller refreshes, as for a transition.
    @discardableResult
    func endBreak(at end: Date? = nil) -> Date? {
        guard let brk = activeBreak else { return nil }
        let moment = max(brk.start, min(end ?? now(), now()))
        if case .paused(.onBreak) = state {
            let thread = activeThreadID
            // A refusal from an earlier try must not outlive a retry that works.
            awayDecisionError = nil
            // The break goes down with the stretch it paused, in one write.
            guard archiveCurrentSession(endingAt: brk.start,
                                        alongside: startedBreakRecord(brk, endingAt: moment)) else { return nil }
            closeBreak(brk, at: moment)
            beginFreshSession(carryingOn: true)
            activeThreadID = thread
            sessionStartDate = moment
        } else {
            if archive.isReadOnly, let rest = startedBreakRecord(brk, endingAt: moment) {
                awayDecisionError = archive.validateEdit(adding: [rest])
                    ?? "Session history is read-only right now. Nothing was changed. Reopen Daybook to try again."
                return nil
            }
            awayDecisionError = nil
            closeBreak(brk, at: moment)
        }
        persist()
        return moment
    }

    /// Ends a break nobody came back to: `longAwayCap` after its planned end,
    /// not at the moment this notices. Returns that end; nil when the break is
    /// not yet due. The session it paused ends as any long absence ends it,
    /// archived where the break began, and the engine goes idle. A refused
    /// save keeps the break and tries again on the next call.
    @discardableResult
    func expireBreakIfOutgrown() -> Date? {
        guard let brk = activeBreak else { return nil }
        guard !isActiveBreakProtectedByIncompleteHistory else { return nil }
        let capEnd = brk.capEnd(longAwayCap: store.longAwayCap)
        guard now() >= capEnd else { return nil }
        if case .paused(.onBreak) = state {
            awayDecisionError = nil
            guard endAbsentSession(alongside: startedBreakRecord(brk, endingAt: capEnd)).applied else { return nil }
        } else if archive.isReadOnly, let rest = startedBreakRecord(brk, endingAt: capEnd) {
            awayDecisionError = archive.validateEdit(adding: [rest])
                ?? "Session history is read-only right now. Nothing was changed. Reopen Daybook to try again."
            return nil
        }
        closeBreak(brk, at: capEnd, byPerson: false)
        persist()
        return capEnd
    }

    /// Writes the break down and marks it over. Every end goes through here,
    /// including a discard of the session it paused, so `lastEndedBreak` hears
    /// of each. `byPerson` is false for the end nobody made: the cap.
    func closeBreak(_ brk: ActiveBreak, at end: Date, byPerson: Bool = true) {
        recordStartedBreak(brk, endingAt: end)
        activeBreak = nil
        deferredRestoredBreakID = nil
        lastEndedBreak = EndedBreak(id: brk.id, start: brk.start, end: end, byPerson: byPerson)
    }

    /// Writes a started break down at the length it really had, if that is at
    /// least the shortest recorded session. Under the break's own id, so a
    /// break written twice is one record, and one that went down with its
    /// stretch (`archiveCurrentSession(alongside:)`) is skipped here.
    func recordStartedBreak(_ brk: ActiveBreak, endingAt end: Date) {
        if let record = startedBreakRecord(brk, endingAt: end) { saveRests(adding: record) }
    }

    /// The record a break ending at `end` leaves: nil when it was shorter than
    /// the shortest recorded session, which is how restore knows a break with
    /// its stretch on record and none of its own ended too soon to be written.
    func startedBreakRecord(_ brk: ActiveBreak, endingAt end: Date) -> SessionRecord? {
        let length = end.timeIntervalSince(brk.start)
        guard length >= store.minimumRecordedSession else { return nil }
        return SessionRecord(id: brk.id, name: brk.label ?? "Break", workType: .breakTime,
                             start: brk.start, end: end, workSeconds: length,
                             threadID: UUID(), breakOrigin: .started,
                             plannedLength: brk.plannedLength)
    }
}
