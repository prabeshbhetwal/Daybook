import Foundation

extension SessionEngine {
    /// Atomically closes the established automatic owner at the new activity's
    /// qualifying boundary and transfers that qualifying interval once. The
    /// old stretch remains live if archival fails.
    @discardableResult
    func switchAutomatically(action: ActivityAutomaticAction,
                             expectedRecordID: UUID) -> Bool {
        let evidence = action.evidence
        let moment = now()
        guard state == .running, activeIsAuto, activeRecordID == expectedRecordID,
              evidence.start >= sessionStartDate, evidence.end <= moment,
              evidence.start <= evidence.end else { return false }
        guard prepareCorrection() else { onStateChanged?(state); return false }
        leaveOutTripUnderWay(until: evidence.start)
        let before = snapshot()
        let oldWork = elapsed(endingAt: evidence.start)
        let oldRecord: SessionRecord? = oldWork < store.minimumRecordedSession ? nil
            : SessionRecord(id: activeRecordID, name: sessionName,
                            workType: activeWorkType, start: sessionStartDate,
                            end: evidence.start, workSeconds: oldWork,
                            detectedApp: activeDetectedApp,
                            threadID: activeThreadID, isAuto: true,
                            pausedSpans: trustedPausedSpans(until: evidence.start),
                            agentSpans: agentSpansSoFar(until: evidence.start))
                .stamped(activeProvenance)
        activeWorkType = action.workType
        activeDetectedApp = recordableApp
        let continued = continuedThread(for: action, at: evidence.start)
        activeThreadID = continued ?? UUID()
        activeThreadWasContinued = continued != nil
        activeRecordID = UUID()
        activeIsAuto = true
        activeAutomaticAction = action
        activeProvenance = .rule(action)
        store.sessionName = action.ruleName
        sessionStartDate = evidence.start
        totalPausedDuration = max(0, moment.timeIntervalSince(evidence.end))
        pausedSpans = totalPausedDuration > 0 ? [DateInterval(start: evidence.end, end: moment)] : []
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
        state = .running
        correctionGeneration += 1
        liveCorrectionGeneration = correctionGeneration
        let after = snapshot()
        let result = decisionHistory.commit(before: before, after: after,
            adding: oldRecord.map { [$0] } ?? [], archive: archive,
            allowsEviction: true, operation: .automaticSwitch)
        if !result.didCommit {
            applyExactCorrectionState(before)
            awayDecisionError = result.error
            persist()
            onStateChanged?(state)
            return false
        }
        synchroniseCommittedCorrectionMetadata()
        awayDecisionError = result.error
        persist()
        onStateChanged?(state)
        return true
    }

    /// Ends the running session, writes its record, and returns to `.idle`.
    /// `endingAt` exists for automatic ends: the detector notices a session is
    /// over only after the break has run its course, and the record must say
    /// when the work stopped, not when the app worked it out.
    @discardableResult
    func stop(endingAt endMoment: Date? = nil, precomputedCandidate: ArchiveCandidate? = nil) -> Bool {
        guard state != .idle else { return true }
        awayDecisionError = nil
        guard archiveCurrentSession(endingAt: endMoment, precomputed: precomputedCandidate) else {
            persist(); onStateChanged?(state); return false
        }
        // Must not survive into the next session: `beginFreshSession` can start
        // one without going through `start(_:)`, and it would inherit this flag
        // and be treated as the app's own guess.
        activeIsAuto = false
        activeAutomaticAction = nil
        handOffSince = nil
        handOffScreenLocked = false
        handOffClosedAt = nil
        agentAppsSeenAt = [:]
        cancelDwell()
        pauseStartDate = nil
        awayInterval = nil
        shadowAway = 0
        shadowAwaySpans = []
        decisionStartDate = nil
        awayReturnedAt = nil
        activeThreadID = UUID()
        state = .idle
        persist()
        onStateChanged?(state)
        return true
    }

    /// Moves a running session's start earlier, crediting work that happened
    /// before the app noticed it. Only ever earlier: moving a start forward
    /// would erase real work, so a later date is refused rather than clamped
    /// silently to something the caller did not ask for.
    func backdate(to moment: Date) {
        guard state != .idle, moment < sessionStartDate else { return }
        sessionStartDate = moment
        persist()
    }

    /// Ends a session without writing a record. Used only to undo the app's own
    /// automatic start — a guess the user rejected is not history, and keeping
    /// it would put a session in the archive that never happened.
    ///
    /// A break the session was paused for goes down as a break, at the length
    /// it had; the stretch it paused is the guess being rejected and is not
    /// archived.
    @discardableResult
    func discard() -> Bool {
        guard state != .idle else { return true }
        let before = snapshot()
        let onBreak = state == .paused(reason: .onBreak) ? activeBreak : nil
        awayDecisionError = nil
        cancelDwell()
        pauseStartDate = nil
        awayInterval = nil
        shadowAway = 0
        shadowAwaySpans = []
        decisionStartDate = nil
        awayReturnedAt = nil
        totalPausedDuration = 0
        pausedSpans = []
        agentSpans = []
        agentAppsSeenAt = [:]
        activeIsAuto = false
        activeAutomaticAction = nil
        activeThreadID = UUID()
        state = .idle
        // Out of the terminal checkpoint, which a refused save rolls back.
        if onBreak != nil { activeBreak = nil }
        if decisionHistory.requiresTerminalCheckpoint,
           !commitCorrection(before: before, operation: .discardStretch), state != .idle {
            onStateChanged?(state)
            return false
        }
        if let brk = onBreak { closeBreak(brk, at: max(brk.start, now())) }
        persist()
        onStateChanged?(state)
        return true
    }

    // MARK: - Dwell guard (D6)

    func scheduleDwell(for bundleID: String) {
        guard schedulesDwell else { return }
        let item = DispatchWorkItem { [weak self] in
            self?.pendingDwell = nil
            self?.transition(on: .dwellExpired(bundleID: bundleID))
        }
        pendingDwell = item
        DispatchQueue.main.asyncAfter(deadline: .now() + FocusConstants.distractionDwell,
                                      execute: item)
    }

    func cancelDwell() {
        pendingDwell?.cancel()
        pendingDwell = nil
    }
}
