import Foundation

/// Hand off to agent (Labs): the person says their agent is at work and steps
/// back. The session runs on in the Agent lane, marked declared, with no
/// local signal needed (an agent's cloud task shows none); the You lane stops
/// and no away question is asked. Input brings the person back, and the
/// unattended limit ends it on its own, back-dated to the limit.
extension SessionEngine {
    /// Whether the running session is handed off now.
    var isHandedOff: Bool { state == .running && handOffSince != nil }

    /// Hands the running session to the agent working in `app`.
    func handOff(app: String?) {
        guard state == .running, store.offersHandOff, handOffSince == nil, agentSpans != nil else { return }
        cancelDwell()
        let moment = now()
        leaveOutTripUnderWay(until: moment)
        handOffSince = moment
        handOffScreenLocked = false
        handOffUnlockedAt = nil
        agentSpans?.append(AgentSpan(start: moment, end: moment, since: moment,
                                     app: store.isUsageTrackingEnabled ? app : nil, declared: true))
        persist()
        onStateChanged?(state)
    }

    /// One presence sample while handed off, with the person's real last
    /// input. The quiet seconds the sampler sends the transition table are
    /// not that: after an agent's signal or a film stops they count from
    /// there, and read as input they ended a hand-off at the agent's last
    /// local step, the very case it is for.
    ///
    /// `lastInput` is nil while the screen is locked: typing on the lock
    /// screen is not a return. The unattended limit still ends the hand-off.
    func observeHandOff(lastInput: Date?) {
        guard isHandedOff, let since = handOffSince else { return }
        let moment = now()
        if !store.offersHandOff || (handOffScreenLocked && !store.handOffMaySurviveScreenLock) {
            takeBackFromAgent()
            return
        }
        let lastInput = lastInput.flatMap { input -> Date? in
            if handOffScreenLocked || input <= (handOffUnlockedAt ?? .distantPast) { return nil }
            return input
        }
        let limit = store.agentUnattendedLimit
        let limitEnd = FocusConstants.isNever(limit) ? nil : since.addingTimeInterval(limit)
        let graceEnd = since.addingTimeInterval(FocusConstants.handOffGrace)
        // Check the unattended limit before input when no input landed before the limit,
        // so a delayed tick never credits time past the cap.
        if let limitEnd, moment >= limitEnd {
            let noReturnBeforeLimit = lastInput.map { $0 >= limitEnd || $0 <= graceEnd } ?? true
            if noReturnBeforeLimit {
                endHandOff(at: limitEnd)
                enterPause(reason: .idle, at: limitEnd)
                persist()
                onStateChanged?(state)
                return
            }
        }
        if let lastInput, lastInput > graceEnd {
            endHandOff(at: lastInput)
            scheduleBreakDwellIfNeeded()
            persist()
            onStateChanged?(state)
            return
        }
        if var spans = agentSpans, let last = spans.indices.last, spans[last].isDeclared {
            let before = spans[last].end
            spans[last].end = max(before, moment)
            agentSpans = spans
            // A checkpoint a minute, so a crash loses no more of the hand-off.
            if Int(moment.timeIntervalSinceReferenceDate / 60) != Int(before.timeIntervalSinceReferenceDate / 60) {
                persist()
            }
        }
    }

    /// The person ends the hand-off by hand: their own time runs from now.
    func takeBackFromAgent() {
        guard isHandedOff else { return }
        let locked = handOffScreenLocked
        endHandOff(at: now())
        if locked {
            enterPause(reason: .idle, at: handOffClosedAt)
        } else {
            scheduleBreakDwellIfNeeded()
        }
        persist()
        onStateChanged?(state)
    }

    /// Starts the break-app dwell for the app already in front, where no
    /// activation will: after a hand-off, an away answer or a second absence.
    func scheduleBreakDwellIfNeeded() {
        guard state == .running || isAwaitingCorrection, !isHandedOff,
              awayInterval == nil, pauseStartDate == nil, let bundleID = currentAppBundleID,
              categories.category(for: bundleID) == .breakTime else { return }
        cancelDwell()
        scheduleDwell(for: bundleID)
    }

    /// Ends the hand-off at `moment`: its declared span closes there, never
    /// exceeding the configured unattended limit.
    func endHandOff(at moment: Date) {
        guard let since = handOffSince else { return }
        let limit = store.agentUnattendedLimit
        let cappedMoment: Date
        if !FocusConstants.isNever(limit) {
            cappedMoment = min(moment, now(), since.addingTimeInterval(limit))
        } else {
            cappedMoment = min(moment, now())
        }
        handOffSince = nil
        handOffScreenLocked = false
        handOffClosedAt = cappedMoment
        guard var spans = agentSpans, let last = spans.indices.last, spans[last].isDeclared else { return }
        spans[last].end = max(spans[last].start, cappedMoment)
        agentSpans = spans
    }

    /// A relaunch within the presence window carries the hand-off on, with a
    /// new declared span from now (the gap was not seen); anything longer was
    /// a crash or a shutdown, and the hand-off closed at the checkpoint,
    /// where `restoreAgentSpans` has already cut its span. A correction's
    /// rollback comes through here too, and loses the seconds since its
    /// checkpoint from the lane: never more than a minute, by the checkpoints.
    ///
    /// A launch never carries on a hand-off that was surviving a screen lock:
    /// that gap is unverified, and sleep cannot be told from a lock after the
    /// fact. `awayAtLaunch` already covers a relaunch still behind the lock.
    func restoreHandOff(_ since: Date?, savedAt: Date,
                        awayAtLaunch: Bool = false,
                        declaredApp: String? = nil,
                        survivingLock: Bool = false,
                        refuseUnverifiedLockRestore: Bool = false) {
        handOffSince = nil
        handOffScreenLocked = false
        handOffUnlockedAt = nil
        guard let since, var spans = agentSpans else { return }
        let limit = store.agentUnattendedLimit
        let boundary = FocusConstants.isNever(limit) ? savedAt : min(savedAt, since.addingTimeInterval(limit))
        // The hand-off ran to the checkpoint whatever happens next.
        if let last = spans.indices.last, spans[last].isDeclared {
            spans[last].end = max(spans[last].start, boundary)
            agentSpans = spans
        }
        let moment = now()
        let unverifiedLock = refuseUnverifiedLockRestore && survivingLock
        guard !awayAtLaunch, !unverifiedLock, store.offersHandOff,
              moment.timeIntervalSince(savedAt) <= AgentPresence.window,
              FocusConstants.isNever(limit) || moment < since.addingTimeInterval(limit) else {
            handOffClosedAt = boundary
            return
        }
        handOffSince = since
        handOffScreenLocked = survivingLock
        let app = store.isUsageTrackingEnabled ? declaredApp ?? agentSpans?.last(where: \.isDeclared)?.app : nil
        agentSpans?.append(AgentSpan(start: moment, end: moment, since: since, app: app, declared: true))
    }
}
