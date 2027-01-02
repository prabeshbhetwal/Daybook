import Foundation

extension SessionEngine {
    /// True when an unattended pause has outgrown `longAwayCap`. A `.manual`
    /// pause used to be exempt, as a deliberate act about a session the user
    /// was still sitting in front of. Past the cap that stops being true: a
    /// Pause left on over a quit and a night made one record of 22:46 to 11:02.
    /// Pressing Pause keeps the session only as long as any other absence.
    func absenceOutgrewCap() -> Bool {
        guard case .paused(let reason) = state, Self.pauseMeansNobodyHere(reason),
              let began = pauseStartDate else { return false }
        return interval(from: began) >= store.longAwayCap
    }

    /// Whether a pause says nobody is at the session. Three do not: a break app
    /// the user is looking at, something on screen they are watching, and a
    /// break they started. The first two end with the user's own next move,
    /// not with the cap; a break has a cap of its own, which counts from its
    /// planned end (`expireBreakIfOutgrown`).
    /// Paused for a reason that says nobody is at the Mac: an app coming to
    /// the front then is not a return until a person shows it.
    var isPausedWithNobodyHere: Bool {
        guard case .paused(let reason) = state else { return false }
        return Self.pauseMeansNobodyHere(reason)
    }

    static func pauseMeansNobodyHere(_ reason: PauseReason) -> Bool {
        switch reason {
        case .distractionApp, .watching, .onBreak: return false
        case .manual, .away, .idle, .systemSleep, .extendedBreak: return true
        }
    }

    /// Ends a session whose absence outgrew the cap, archived where the absence
    /// began — the same shape as the lock path in `resolve(away:)`. `elapsed`
    /// already subtracts the live pause, so the record's work is exactly what
    /// was done before they left. `rest` is written in the same edit.
    func endAbsentSession(alongside rest: SessionRecord? = nil) -> LongAwayTransitionOutcome {
        let began = pauseStartDate
        guard archiveCurrentSession(endingAt: began, alongside: rest) else {
            return .refused(awayDecisionError ?? "The end of this session couldn't be saved. Check free space and folder access, then try again.")
        }
        cancelDwell()
        pauseStartDate = nil
        awayInterval = nil
        shadowAway = 0
        shadowAwaySpans = []
        decisionStartDate = nil
        awayReturnedAt = nil
        activeIsAuto = false
        activeAutomaticAction = nil
        activeThreadID = UUID()
        state = .idle
        if let error = awayDecisionError { return .pendingFinalisation(error) }
        return .completed
    }

    @discardableResult
    func completeLongAway(intent: LongAwayCompletionIntent) -> LongAwayTransitionResult {
        let previousThread = activeThreadID
        let left = pauseStartDate
        let request = LongAwayTransitionRequest(threadID: previousThread, sessionStart: sessionStartDate,
            state: state, name: sessionName, workType: activeWorkType, bundleID: currentAppBundleID,
            transitionRevision: transitionRevision, intent: intent)
        let outcome = endAbsentSession()
        if outcome.applied {
            switch intent {
            case .endOnly: break
            case .resumeOnSameThread:
                activeThreadID = previousThread
                beginFreshSession(keepingIdentity: true)
            }
        }
        let result = LongAwayTransitionResult(request: request, outcome: outcome, leftAt: left)
        lastLongAwayTransition = result
        return result
    }

    /// Ends a stretch nobody has been at since `left`, through the one
    /// long-away ending. Used where the absence is found some other way than
    /// a pause outgrowing the cap: the app was closed across it, `resolve` is
    /// only now measuring it, or a question sat through it. Whatever the
    /// stretch was doing, it becomes what it really was, an away pause from
    /// `left`. The record then ends there with exactly the work before it, and
    /// a refused save leaves that pause standing with its Retry, the cap judged
    /// again on the next event. A live stretch with the absence banked would
    /// instead carry on, and count it as work the next time it resumed.
    /// A question still waiting is not answered for the person and not dropped:
    /// it stays on its own day as a stretch to review, and new work can start.
    /// The absence past the cap itself is asked about once the person is back
    /// (`askAboutClosedAbsence`), when the app was open to see it.
    func endStretch(leftAt left: Date) {
        keepUnansweredQuestion()
        keepQueuedQuestions(shadowAwaySpans, until: min(left, now()))
        // Second absences the card already sat through stay excluded, as any
        // answer would have excluded them.
        let clampedLeft = min(left, now())
        for span in shadowAwaySpans {
            let high = min(clampedLeft, span.end)
            if high > span.start { addPausedSpan(span.start, high) }
        }
        totalPausedDuration += shadowAway
        shadowAway = 0
        shadowAwaySpans = []
        awayInterval = nil
        decisionStartDate = nil
        awayReturnedAt = nil
        pendingDecisionID = nil
        workBeforePendingAway = nil
        departureApp = nil
        pendingAwayLabel = nil
        pendingAwayMeeting = nil
        pauseStartDate = clampedLeft
        state = .paused(reason: .away)
        completeLongAway(intent: .endOnly)
    }

    /// Remembers an absence that has just ended a session, to ask about on the
    /// return. `before` is what the session was doing: one the person stopped
    /// themselves, with Pause, Step Away or a break, already said why. A
    /// refused save leaves the session in an away pause, so what it was doing
    /// is kept for the attempt that succeeds.
    func noteClosedAbsence(after before: SessionState) {
        guard let result = lastLongAwayTransition, result.request.intent == .endOnly,
              let left = result.leftAt else { return }
        var absence = ClosedAbsence(left: left, name: result.request.name, workType: result.request.workType,
                                    threadID: result.request.threadID, sessionStart: result.request.sessionStart)
        let refused = refusedAbsence.flatMap { $0.isSame(as: absence) ? $0 : nil }
        absence.lastSeen = refused?.lastSeen
        absence.returned = refused?.returned
        let unexplained: Bool
        switch before {
        case .running, .awaitingUserDecision, .paused(.idle), .paused(.systemSleep), .paused(.watching):
            unexplained = true
        case .idle, .paused:
            unexplained = refused != nil
        }
        refusedAbsence = unexplained && !result.outcome.applied ? absence : nil
        if result.outcome.applied { closedAbsence = unexplained ? absence : nil }
    }

    /// Keeps the first input after an absence whose session's end is still to
    /// be saved, so the time from then on is not asked about.
    func noteReturnToRefusedEnd(on event: SessionEvent) {
        guard let absence = refusedAbsence, absence.returned == nil,
              case .idleObserved(let seconds) = event else { return }
        let lastInput = now().addingTimeInterval(-max(0, seconds))
        // No input since Daybook was closed: the absence simply went on.
        if let seen = absence.lastSeen, lastInput <= seen { refusedAbsence?.lastSeen = nil }
        guard awayInterval == nil, seconds < FocusConstants.awayDebounce else { return }
        if lastInput.timeIntervalSince(absence.left) >= 1 { refusedAbsence?.returned = lastInput }
    }

    /// Whether the person is still to be asked about the absence that ended
    /// their last session, or is to be seen coming back from one whose end is
    /// not saved yet. A long one will not be asked about at all.
    var awaitsReturn: Bool {
        if let refusedAbsence, refusedAbsence.returned == nil,
           interval(from: refusedAbsence.left) < FocusConstants.defaultLongAwayCap { return true }
        return closedAbsence.map { $0.returned != nil || interval(from: $0.left) < FocusConstants.defaultLongAwayCap } ?? false
    }

    /// Files the question about an absence that ended its session, at the
    /// first input after it. Shorter than the away question's own threshold
    /// there is nothing to ask, and one as long as a night explains itself.
    /// Whatever has been recorded since keeps its time.
    func askAboutClosedAbsence(on event: SessionEvent) -> AwayDecisionReceipt? {
        guard var absence = closedAbsence, case .idleObserved(let seconds) = event else { return nil }
        let lastInput = now().addingTimeInterval(-max(0, seconds))
        // No input since Daybook was closed: the absence simply went on.
        if let seen = absence.lastSeen, lastInput <= seen {
            absence.lastSeen = nil
            closedAbsence = absence
        }
        guard seconds < FocusConstants.awayDebounce, awayInterval == nil else { return nil }
        closedAbsence = nil
        let returned = absence.returned ?? lastInput
        guard returned.timeIntervalSince(absence.left) < FocusConstants.defaultLongAwayCap else { return nil }
        // Input while Daybook was closed: when they came back is not known, so
        // only the part it saw is asked about.
        var back = min(returned, absence.lastSeen ?? returned)
        if state != .idle { back = min(back, sessionStartDate) }
        if let next = archive.records.filter({ $0.end > absence.left && $0.start < back }).map(\.start).min() {
            back = min(back, next)
        }
        guard back.timeIntervalSince(absence.left) >= breakThreshold else { return nil }
        let receipt = AwayDecisionReceipt(id: UUID(), range: DateInterval(start: absence.left, end: back),
            name: absence.name, workType: absence.workType, threadID: absence.threadID,
            sessionStart: absence.sessionStart, decision: nil, insertedRecord: nil, creditedSeconds: 0)
        lastAwayDecision = receipt
        return receipt
    }

    /// Files the pending question as an unanswered receipt, the same thing an
    /// undone answer leaves: the day's story and its review ask it from there.
    private func keepUnansweredQuestion() {
        guard case .awaitingUserDecision = state, let id = pendingDecisionID,
              let range = pendingAwayRange, range.end > range.start else { return }
        lastAwayDecision = AwayDecisionReceipt(id: id,
            range: DateInterval(start: range.start, end: range.end), name: sessionName,
            workType: activeWorkType, threadID: activeThreadID, sessionStart: sessionStartDate,
            decision: nil, insertedRecord: nil, creditedSeconds: 0)
    }

    /// Files the further absences a question sat through the same way, each long enough to be asked about: they
    /// waited behind it, and the stretch that would have asked them in turn is over. One that runs into the
    /// absence from `left` is part of it, and that one has its own question.
    func keepQueuedQuestions(_ spans: [DateInterval], until left: Date) {
        for span in AgentLane.merged(spans) {
            let began = max(span.start, sessionStartDate)
            guard span.end.timeIntervalSince(began) >= breakThreshold,
                  left.timeIntervalSince(span.end) >= 1 else { continue }
            lastAwayDecision = AwayDecisionReceipt(id: UUID(),
                range: DateInterval(start: began, end: span.end), name: sessionName,
                workType: activeWorkType, threadID: activeThreadID, sessionStart: sessionStartDate,
                decision: nil, insertedRecord: nil, creditedSeconds: 0)
        }
    }

    /// Where a second absence the question sat through began, once it has
    /// outgrown the cap. Past that it is no longer a pause inside the question
    /// but the end of the session, as it would have been with no question up.
    /// An answer given afterwards must not continue a stretch across it. In a
    /// break app the work had already stopped where that pause began.
    func secondAbsenceOutgrewCap() -> Date? {
        guard case .awaitingUserDecision = state, let left = awayInterval?.start,
              interval(from: left) >= store.longAwayCap else { return nil }
        return pauseStartDate.map { min($0, left) } ?? left
    }

    /// Ends the stretch where a second absence past the cap began. Holding it
    /// open behind its question instead stopped the next morning's work from
    /// counting until someone noticed the card.
    /// False when there is no such absence.
    func endAtSecondAbsence() -> Bool {
        guard let left = secondAbsenceOutgrewCap() else { return false }
        endStretch(leftAt: left)
        return true
    }

    /// Earliest instant an absence noticed while a question waits may reach
    /// back to: never into the absence it asks about, nor into anything
    /// already excluded since.
    private var secondAbsenceFloor: Date {
        min(max(awayReturnedAt ?? .distantPast,
                decisionStartDate ?? .distantPast,
                shadowAwaySpans.map(\.end).max() ?? .distantPast,
                pausedSpans.map(\.end).max() ?? .distantPast),
            now())
    }

    /// Closes a second absence that ended inside the cap. In a break app the
    /// pause already covers it and there is nothing to ask, as when no question
    /// waits. Otherwise it is banked so `apply` can exclude it and ask about it
    /// once the first question is answered.
    func closeSecondAbsence() {
        guard let interval = awayInterval else { return }
        if pauseStartDate != nil {
            foldOpenAwayIntoPause()
            if categories.category(for: currentAppBundleID) == .work { endBreakAppPauseWhileAwaiting() }
            persist()
            return
        }
        let duration = self.interval(from: interval.start)
        bankShadowAbsence(start: interval.start, end: now())
        awayInterval = nil
        scheduleBreakDwellIfNeeded()
        persist()
        if duration >= breakThreshold { onAwayQuestionNeedsAttention?() }
    }

    /// A break app stops the clock while a question waits, as it does while a
    /// session runs. The question stays up; only the time after it is paused.
    func startBreakAppPauseWhileAwaiting(in bundleID: String) -> Bool {
        guard case .awaitingUserDecision = state, pauseStartDate == nil, awayInterval == nil,
              currentAppBundleID == bundleID,
              categories.category(for: bundleID) == .breakTime else { return false }
        cancelDwell()
        pauseStartDate = now()
        return true
    }

    /// Back in a work app with the question still up: the pause is banked and
    /// the clock goes on.
    func endBreakAppPauseWhileAwaiting() {
        guard case .awaitingUserDecision = state, awayInterval == nil,
              let began = pauseStartDate else { return }
        totalPausedDuration += interval(from: began)
        addPausedSpan(began, now())
        pauseStartDate = nil
    }

    @discardableResult
    func retryLongAwayTransition(_ request: LongAwayTransitionRequest) -> LongAwayTransitionResult {
        guard transitionRevision == request.transitionRevision, state == request.state,
              activeThreadID == request.threadID, sessionStartDate == request.sessionStart,
              sessionName == request.name, activeWorkType == request.workType,
              currentAppBundleID == request.bundleID, absenceOutgrewCap() else {
            let error = "That retry belongs to an earlier paused stretch. Current work was kept. Choose the answer again."
            awayDecisionError = error
            let result = LongAwayTransitionResult(request: request, outcome: .refused(error))
            lastLongAwayTransition = result
            return result
        }
        let before = state
        let result = completeLongAway(intent: request.intent)
        noteClosedAbsence(after: before)
        persist()
        onStateChanged?(state)
        return result
    }

    func isSelf(_ bundleID: String?) -> Bool {
        guard let bundleID, let ownBundleID else { return false }
        return bundleID == ownBundleID
    }

    func recordApp(bundleID: String?, name: String) {
        if isSelf(bundleID) { return }
        if let agentApp = activeDetectedApp,
           currentAppBundleID == agentApp || bundleID == agentApp {
            noteInAgentApp(agentApp, at: now())
        }
        currentAppBundleID = bundleID
        currentAppName = name.isEmpty ? "—" : name
        // Neither field changes `state`, so the emit block will not persist for
        // us — write through here or the snapshot goes stale between transitions.
        persist()
    }

    /// The card blocks nothing, so the minutes it sits there are ordinary
    /// minutes — unless nobody is here. Quiet past the idle threshold while a
    /// question is pending is a second absence the card sat through, opened
    /// back-dated to the last input and banked like a lock would be, so that
    /// whichever session the answer continues cannot count it. Input closes
    /// it. Without this, a question left up over a forty-minute errand handed
    /// the errand to the session that started when the user came back.
    /// Records a closed second absence while awaiting a decision, keeping both
    /// the scalar total (for snapshot compatibility) and exact span boundaries.
    func bankShadowAbsence(start: Date, end: Date) {
        let clampedStart = max(sessionStartDate, start)
        let clampedEnd = max(clampedStart, end)
        let duration = clampedEnd.timeIntervalSince(clampedStart)
        guard duration > 0 else { return }
        shadowAway += duration
        shadowAwaySpans.append(DateInterval(start: clampedStart, end: clampedEnd))
    }

    func noteQuietWhileAwaiting(_ seconds: TimeInterval) {
        // Judged first, whatever this sample says, as for a paused stretch.
        if endAtSecondAbsence() { return }
        // Never before the return the card asks about (or anything banked
        // since): the quiet can be measured from inside the first absence,
        // which is already banked.
        let quietSince = max(now().addingTimeInterval(-seconds), secondAbsenceFloor)
        if seconds < FocusConstants.awayDebounce {
            // Confirmed input (< awayDebounce) closes whatever absence the card
            // sat through — idle-opened or a sleep whose wake was only ever the
            // machine's. Locked/idle ticks above awayDebounce never close it.
            closeSecondAbsence()
        } else if let began = pauseStartDate {
            // A break app in front already stopped the clock, so quiet in it is
            // no second absence, until nobody has been here for the whole cap.
            if awayInterval == nil, interval(from: quietSince) >= store.longAwayCap { endStretch(leftAt: began) }
        } else if awayInterval == nil, seconds >= min(store.idlePauseThreshold, store.longAwayCap) {
            // At the cap whatever the idle setting, as `transitionFromRunning`.
            cancelDwell()
            awayInterval = (start: quietSince, trigger: .idle)
            if !endAtSecondAbsence() { persist() }
        }
    }

    /// D8 — the first away event wins; later ones are ignored while one is open.
    /// `startedAt` backdates an automatic sleep/lock to the last confirmed input
    /// when the person had already stepped away before the Mac went to sleep.
    func recordAway(_ trigger: AwayTrigger, startedAt: Date? = nil) {
        guard awayInterval == nil else { return }
        cancelDwell()
        // The return activation may be delivered before the unlock or input
        // that resolves this absence. A second lock keeps the first card's app.
        if state == .running { departureApp = recordableApp }
        let current = now()
        let start: Date
        if let startedAt {
            start = min(max(startedAt, isAwaitingCorrection ? secondAbsenceFloor : pauseFloor), current)
        } else {
            start = current
        }
        awayInterval = (start: start, trigger: trigger)
        // Persist immediately so a power loss while locked still knows when the
        // away interval began, rather than falling back to the last transition.
        persist()
    }

    /// D7/D8/D9 — idempotent resolution of a single away interval.
    func resolveAway() {
        guard let interval = awayInterval else { return }
        awayInterval = nil
        resolve(away: self.interval(from: interval.start), startedAt: interval.start)
    }

    func resolve(away: TimeInterval, startedAt: Date? = nil) {
        // Returning can be the only activation we see. Short absences also
        // cancelled the old dwell and need a full one from the return.
        defer { scheduleBreakDwellIfNeeded() }
        if away < FocusConstants.awayDebounce { return }
        // An absence this long was not a break inside a session, it was the end
        // of one. Keeping the session open across it is what produced records
        // spanning thirty-two hours, and a record that covers two nights has to
        // guess which day its work belongs to no matter how the guess is made.
        // There is also nothing to ask: nobody answers "was that a break?" about
        // a night's sleep with "I was working". Judged before the absence is
        // banked, so a refused save leaves it the pause the session ends in,
        // with its Retry, not a running session that said nothing. Judged on
        // its own: tied to the ask threshold, "Ask me after: Never" kept a
        // session open across a night.
        if away >= store.longAwayCap {
            endStretch(leftAt: now().addingTimeInterval(-away))
            return
        }
        // Excluded the instant it is noticed, whether or not anyone answers.
        // Leaving it in the total until the card was dismissed meant an
        // overnight sleep read as nine hours of work on the goal bar — the
        // flattering direction, and the one an unanswered question must never
        // drift towards. `.mergeTime` is what adds it back.
        totalPausedDuration += away
        if let startedAt { addPausedSpan(startedAt, startedAt.addingTimeInterval(away)) }
        if away < breakThreshold {
            persist()
            return
        }
        cancelDwell()

        decisionStartDate = now()
        awayReturnedAt = decisionStartDate
        pendingDecisionID = UUID()
        workBeforePendingAway = elapsed
        state = .awaitingUserDecision(away: away, lastApp: currentAppName)
    }
}
