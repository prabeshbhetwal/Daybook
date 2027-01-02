import Foundation

extension SessionEngine {
    // MARK: - Persistence (D14)

    func persist() {
        var saved = snapshot()
        // This is written at every transition, so it carries the recent away
        // answers and any the journal has not yet. The journal keeps them all,
        // and `restore` reads them from there.
        if awayDecisions.count > Self.recentAnswers,
           let journal = decisionHistory.metadata, journal.generation >= correctionGeneration {
            let filed = Dictionary(journal.awayDecisions.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            let recentFrom = awayDecisions.count - Self.recentAnswers
            saved.awayDecisions = awayDecisions.enumerated()
                .filter { $0.offset >= recentFrom || filed[$0.element.id] != $0.element }
                .map(\.element)
        }
        store.saveState(saved)
    }

    /// How many away answers the saved state repeats from the journal.
    static let recentAnswers = 100

    /// Reconcile before accepting another correction. A newer committed
    /// generation owns correction identity even when preferences are stale.
    ///
    /// Adopting it replaces the live state the user was looking at, so it is
    /// published and this correction is refused, never applied to a state
    /// nobody saw. Adopted silently, it took a pending question away mid-answer:
    /// the answer failed with no reason given, and the card stayed up with a
    /// Retry that could only fail.
    @discardableResult
    func prepareCorrection() -> Bool {
        if let error = decisionHistory.reconcile(archive: archive) {
            awayDecisionError = error; return false
        }
        if let saved = decisionHistory.document.checkpoint,
           liveGeneration(of: saved) > liveCorrectionGeneration {
            applyExactCorrectionState(saved)
            synchroniseCommittedCorrectionMetadata()
            persist()
            onStateChanged?(state)
            awayDecisionError = "Newer saved history was found and loaded. Nothing was changed; check the day and try again."
            return false
        }
        synchroniseCommittedCorrectionMetadata()
        return true
    }

    /// `claims`: the person named or reclassified the running work in its
    /// card, which claims it as Save in the automatic row does: Name no longer
    /// asks for a name it already has, and no rule ends or switches it. A
    /// tidy-up changes the field and leaves ownership alone. An Undo puts back
    /// the provenance it saved (`restoring`), or leaves it where an older
    /// correction saved none.
    func stageActiveCorrection(_ correction: SessionCorrection, threadID: UUID,
                               newThreadID: UUID? = nil, claims: Bool = false,
                               fromUndo: Bool = false,
                               restoring: SessionArchiveCorrectionSnapshot.Fields.Provenance? = nil) {
        guard state != .idle, activeThreadID == threadID else { return }
        if let newThreadID, newThreadID != threadID {
            activeThreadID = newThreadID
            for index in awayDecisions.indices
            where awayDecisions[index].threadID == threadID
               && awayDecisions[index].sessionStart == sessionStartDate {
                awayDecisions[index].threadID = newThreadID
            }
        }
        switch correction {
        case .rename(let name):
            store.sessionName = name
            // The person's own name or category.
            if !fromUndo { activeProvenance.nameByApp = false }
            else if let kept = restoring?.nameByApp { activeProvenance.nameByApp = kept }
        case .workType(let type):
            if fromUndo, let kept = restoring?.categorySource { activeProvenance.categorySource = kept }
            else if !fromUndo, type != activeWorkType { activeProvenance.categorySource = .user }
            activeWorkType = type
        case .removed: return   // never staged on a live stretch
        }
        if claims {
            activeIsAuto = false
            activeAutomaticAction = nil
            activeProvenance.categorySource = .user
        }
    }

    /// Moves away-decision receipts owned by archived stretches whose `threadID`
    /// changed (detaching a stretch on edit, or re-attaching on Undo). Keeps
    /// `threadID` and `expectedCreditRecord.threadID` aligned with the moved
    /// record so away-credit Undo, multi-credit linking, re-answering, and
    /// origin notes follow that stretch instead of staying on the old group.
    func stageAwayDecisionThreadMove(for moved: [SessionRecord],
                                     from oldThreadID: UUID,
                                     to newThreadID: UUID) {
        guard oldThreadID != newThreadID, !moved.isEmpty else { return }
        let movedIDs = Set(moved.map(\.id))
        let movedStarts = Set(moved.map(\.start))
        for index in awayDecisions.indices {
            if let credit = awayDecisions[index].expectedCreditRecord, movedIDs.contains(credit.id) {
                awayDecisions[index].threadID = newThreadID
                awayDecisions[index].expectedCreditRecord?.threadID = newThreadID
            } else if awayDecisions[index].expectedCreditRecord == nil,
                      awayDecisions[index].legacyOriginalRecord == nil,
                      awayDecisions[index].insertedRecord.map({ !movedIDs.contains($0.id) }) ?? true,
                      awayDecisions[index].threadID == oldThreadID,
                      movedStarts.contains(awayDecisions[index].sessionStart) {
                awayDecisions[index].threadID = newThreadID
            }
        }
    }

    @discardableResult
    func commitCorrection(before: PersistedState, removing: [SessionRecord] = [],
                          adding: [SessionRecord] = [], allowsEviction: Bool = false,
                          fields: [SessionStoreCorrectionState]? = nil,
                          operation: DecisionHistory.Operation = .correction,
                          owing: [OwedWork] = []) -> Bool {
        correctionGeneration += 1
        if operation.updatesLiveState { liveCorrectionGeneration = correctionGeneration }
        let after = snapshot()
        let result = decisionHistory.commit(before: before, after: after, removing: removing,
            adding: adding, fields: fields, archive: archive, allowsEviction: allowsEviction, operation: operation,
            owing: owing)
        if let error = result.error {
            // Once the scoped archive effects landed, retain the live after
            // state too. The pending journal completes finalisation on retry.
            // Before archive commit, restore only our staged in-memory state.
            if !result.didCommit { applyExactCorrectionState(before) }
            else { synchroniseCommittedCorrectionMetadata() }
            awayDecisionError = error
            if operation.updatesLiveState { persist() }
            return false
        }
        synchroniseCommittedCorrectionMetadata()
        awayDecisionError = nil
        if operation.updatesLiveState { persist() }
        return true
    }

    func synchroniseCommittedCorrectionMetadata() {
        guard let saved = decisionHistory.committedMetadata(in: archive), saved.generation >= correctionGeneration else { return }
        correctionGeneration = saved.generation
        awayDecisions = saved.keepingUnfiled(awayDecisions)
    }

    func liveGeneration(of snapshot: PersistedState) -> Int {
        snapshot.liveCorrectionGeneration ?? snapshot.correctionGeneration ?? 0
    }

    func linkCreditRecords(_ records: [SessionRecord]) {
        for index in awayDecisions.indices where awayDecisions[index].creditedSeconds > 0 {
            if let record = records.first(where: { $0.threadID == awayDecisions[index].threadID
                && $0.start == awayDecisions[index].sessionStart }) {
                awayDecisions[index].expectedCreditRecord = record
            }
        }
    }

    /// Restore a transaction checkpoint without inventing a new presence event
    /// or replaying the ordinary launch/away transition.
    func applyExactCorrectionState(_ checkpoint: PersistedState) {
        // The break restore would drop is not brought back by a checkpoint, and
        // the pause it paused follows, as at launch.
        cancelDwell()
        var saved = checkpoint
        saved.activeBreak = restorableBreak(in: saved)
        switch saved.kind {
        case .idle: state = .idle
        case .running: state = .running
        case .paused: state = .paused(reason: saved.restoredPauseReason)
        case .awaiting: state = .awaitingUserDecision(away: saved.pendingAway ?? 0, lastApp: saved.lastApp)
        }
        store.sessionName = saved.name
        sessionStartDate = saved.sessionStart
        totalPausedDuration = saved.totalPaused
        pausedSpans = saved.pausedSpans ?? []
        agentAppsSeenAt = [:]
        let declaredApp = saved.agentSpans?.last(where: \.isDeclared)?.app
        restoreAgentSpans(saved.agentSpans, savedAt: saved.savedAt)
        restoreHandOff(saved.kind == .running ? saved.handOffSince : nil,
                       savedAt: saved.savedAt,
                       declaredApp: declaredApp,
                       survivingLock: saved.handOffScreenLocked == true)
        pauseStartDate = saved.pauseStart
        automaticPauseDeadline = saved.automaticPauseDeadline
        awayInterval = saved.awayStart.map { (start: $0, trigger: saved.awayTrigger ?? .screenLock) }
        shadowAway = saved.shadowAway ?? 0
        shadowAwaySpans = saved.shadowAwaySpans ?? []
        decisionStartDate = saved.decisionStarted
        departureApp = store.isUsageTrackingEnabled ? saved.departureAppBundleID : nil
        awayReturnedAt = saved.awayReturnedAt
        pendingDecisionID = saved.pendingDecisionID
        workBeforePendingAway = saved.workBeforePendingAway
        activeThreadID = saved.threadID ?? activeThreadID
        activeRecordID = saved.activeRecordID ?? legacyActiveRecordID(for: saved)
        activeWorkType = saved.activeWorkType ?? .deepWork
        activeDetectedApp = store.isUsageTrackingEnabled ? saved.activeDetectedApp : nil
        activeIsAuto = saved.isAuto ?? false
        activeAutomaticAction = saved.automaticActivityAction
        activeProvenance = saved.provenance ?? .legacy(isAuto: activeIsAuto, action: activeAutomaticAction)
        activeBreak = saved.activeBreak
        awayDecisions = saved.awayDecisions ?? saved.awayDecision.map { [$0] } ?? []
        correctionGeneration = saved.correctionGeneration ?? 0
        liveCorrectionGeneration = liveGeneration(of: saved)
    }

    func snapshot() -> PersistedState {
        var result = PersistedState(state: state,
                       name: sessionName,
                       sessionStart: sessionStartDate,
                       totalPaused: totalPausedDuration,
                       pausedSpans: pausedSpans.isEmpty ? nil : pausedSpans,
                       pauseStart: pauseStartDate,
                       away: awayInterval,
                       lastApp: store.isUsageTrackingEnabled ? currentAppName : "—",
                       lastAppBundleID: recordableApp,
                       decisionStarted: decisionStartDate,
                       savedAt: now(),
                       threadID: activeThreadID,
                       activeWorkType: activeWorkType,
                       isAuto: activeIsAuto,
                       shadowAway: shadowAway)
        result.automaticPauseDeadline = automaticPause?.deadline
        result.agentSpans = agentSpans
        result.handOffSince = isHandedOff ? handOffSince : nil
        result.handOffScreenLocked = isHandedOff && handOffScreenLocked ? true : nil
        if isHandedOff, var spans = result.agentSpans, let last = spans.indices.last, spans[last].isDeclared {
            let cap = store.agentUnattendedLimit
            let until = FocusConstants.isNever(cap) ? now() : min(now(), (handOffSince ?? now()).addingTimeInterval(cap))
            spans[last].end = max(spans[last].start, until)
            result.agentSpans = spans
        }
        // A break app's pause behind a waiting question says so, which tells it
        // from the held absence that earlier versions kept in the same field.
        if isAwaitingCorrection, pauseStartDate != nil {
            result.pauseReason = "distractionApp"
            result.pauseBundleID = currentAppBundleID
        }
        // The reason stays, which is what the pause goes by. The app does not.
        if !store.isUsageTrackingEnabled { result.pauseBundleID = nil }
        result.awayDecision = lastAwayDecision
        result.shadowAwaySpans = shadowAwaySpans.isEmpty ? nil : shadowAwaySpans
        result.awayDecisions = awayDecisions
        result.correctionGeneration = correctionGeneration
        result.liveCorrectionGeneration = liveCorrectionGeneration
        result.pendingDecisionID = pendingDecisionID
        if store.isUsageTrackingEnabled,
           isAwaitingCorrection || state == .paused(reason: .idle) || (state == .running && awayInterval != nil) {
            result.departureAppBundleID = departureApp
        }
        result.awayReturnedAt = awayReturnedAt
        result.closedAbsence = closedAbsence
        result.refusedAbsence = refusedAbsence
        result.workBeforePendingAway = workBeforePendingAway
        result.activeRecordID = activeRecordID
        result.activeDetectedApp = store.isUsageTrackingEnabled ? activeDetectedApp : nil
        result.automaticActivityAction = activeAutomaticAction
        result.provenance = activeProvenance
        result.pendingRests = pendingRests.isEmpty ? nil : pendingRests
        result.activeBreak = activeBreak
        return result
    }
}
