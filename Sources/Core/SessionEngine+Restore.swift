import Foundation

extension SessionEngine {
    /// What a cold launch restores: the preference snapshot, or — when
    /// preferences hold none, set aside as unreadable or out of reach of a
    /// process launched from a sandboxed shell — the correction journal's own
    /// checkpoint. Reconciled first, so a journal whose only transaction is
    /// still pending yields that transaction's state. A reconcile that fails
    /// leaves the last committed checkpoint, which `restore` treats like any
    /// preference snapshot older than the archive, and `restore`'s own
    /// reconcile reports the failure. Starting blank instead left the engine
    /// generations behind the journal, and the next answer swapped the
    /// journal's checkpoint in under the live stretch.
    func launchSnapshot() -> PersistedState? {
        if let saved = store.loadState() { return saved }
        _ = decisionHistory.reconcile(archive: archive)
        return decisionHistory.document.checkpoint
    }

    /// Restores a snapshot and resolves the gap since it was written through the
    /// same away path a live lock/wake would take (D14).
    /// - Parameter awayAtLaunch: whether nobody is here *now*, at launch — the
    ///   screen is locked or the display is asleep. Relaunched like that — a
    ///   crash, an update, a kill while the user is away — nobody has come back
    ///   yet: the absence stays open from where the snapshot puts it and the
    ///   unlock or wake resolves all of it. Resolving the gap at launch measured
    ///   only up to the launch and then forgot the lock, which is how a
    ///   40-minute absence was recorded as a 6-minute break.
    func restore(from original: PersistedState, awayAtLaunch: Bool = false) {
        var snapshot = original
        snapshot.liveCorrectionGeneration = liveGeneration(of: original)
        if let error = decisionHistory.reconcile(archive: archive) { awayDecisionError = error }
        if let saved = decisionHistory.document.checkpoint,
           liveGeneration(of: saved) > liveGeneration(of: snapshot) {
            let receipts = decisionHistory.metadata?.awayDecisions ?? saved.awayDecisions ?? []
            let matchingReceipt = receipts.last(where: {
                $0.id == original.pendingDecisionID && $0.isResolved && $0.decision != .mergeTime
            })
            // Only keep the stale awaiting snapshot for single-step recovery
            // replay when the committed checkpoint is still that immediate
            // running successor (not a later Stop/End, later live edit, or
            // overnight gap past longAwayCap).
            let replaySavedInitial = original.kind == .awaiting
                && saved.kind == .running
                && matchingReceipt.map({ liveGeneration(of: saved) <= ($0.sequence ?? Int.max) }) == true
                && interval(from: saved.savedAt) < store.longAwayCap
            if saved.savedAt >= snapshot.savedAt && !replaySavedInitial { snapshot = saved }
            else {
                // A newer ordinary snapshot owns its live transition. It has
                // already superseded this earlier correction authority.
                snapshot.liveCorrectionGeneration = liveGeneration(of: saved)
            }
        }
        if let metadata = decisionHistory.metadata, metadata.generation >= (snapshot.correctionGeneration ?? 0) {
            snapshot = metadata.applying(to: snapshot)
        }
        // A state saved while apps were recorded, by an earlier version or before the setting was turned off,
        // is written again without them.
        let namesApp = !store.isUsageTrackingEnabled && (snapshot.lastApp != "—"
            || snapshot.pauseBundleID != nil || snapshot.lastAppBundleID != nil
            || snapshot.activeDetectedApp != nil || snapshot.departureAppBundleID != nil)
        if namesApp {
            snapshot.pauseBundleID = nil
            snapshot.lastApp = "—"
            snapshot.lastAppBundleID = nil
            snapshot.departureAppBundleID = nil
        }
        store.sessionName = snapshot.name
        sessionStartDate = snapshot.sessionStart
        totalPausedDuration = snapshot.totalPaused
        pausedSpans = snapshot.pausedSpans ?? []
        agentAppsSeenAt = [:]
        let declaredApp = snapshot.agentSpans?.last(where: \.isDeclared)?.app
        restoreAgentSpans(snapshot.agentSpans, savedAt: snapshot.savedAt)
        restoreHandOff(snapshot.kind == .running ? snapshot.handOffSince : nil,
                       savedAt: snapshot.savedAt,
                       awayAtLaunch: awayAtLaunch,
                       declaredApp: declaredApp,
                       survivingLock: snapshot.handOffScreenLocked == true,
                       refuseUnverifiedLockRestore: true)
        pauseStartDate = snapshot.pauseStart
        currentAppName = snapshot.lastApp
        currentAppBundleID = snapshot.lastAppBundleID
        // If the gap began with the quit, the last foreground app is the
        // departure. A pending question's last app may already be the return.
        departureApp = snapshot.departureAppBundleID ?? (snapshot.kind == .awaiting ? nil : recordableApp)
        decisionStartDate = snapshot.decisionStarted
        activeThreadID = snapshot.threadID ?? UUID()
        activeRecordID = snapshot.activeRecordID ?? legacyActiveRecordID(for: snapshot,
            pendingDecisionID: original.pendingDecisionID)
        activeWorkType = snapshot.activeWorkType ?? .deepWork
        activeDetectedApp = store.isUsageTrackingEnabled ? snapshot.activeDetectedApp : nil
        activeIsAuto = snapshot.isAuto ?? false
        activeAutomaticAction = snapshot.automaticActivityAction
        activeProvenance = snapshot.provenance ?? .legacy(isAuto: activeIsAuto, action: activeAutomaticAction)
        // A break keeps its start and planned end across a relaunch. Whatever
        // way this returns, one that outgrew its cap while the app was closed
        // ends there, as it would have ended had the app been running. One
        // already on record was ended: only the write of the state that said
        // so was lost, or this is the journal's checkpoint, taken while it
        // ended. It is not live again. Cleared on the snapshot too, which is
        // where its pause reason is read from.
        let breakAlreadyRecorded = snapshot.activeBreak.map { brk in
            archive.records.contains { $0.id == brk.id }
        } ?? false
        snapshot.activeBreak = restorableBreak(in: snapshot)
        activeBreak = snapshot.activeBreak
        deferredRestoredBreakID = archive.isHistoryIncomplete ? activeBreak?.id : nil
        // Do not auto-expire a restored break when the archive is degraded or
        // has unresolved set-aside copies: the break may already be recorded in
        // missing history, and expiring it would fabricate a duplicate record
        // or wipe `activeBreak` from preferences.
        defer { if !archive.isHistoryIncomplete, expireBreakIfOutgrown() != nil { onStateChanged?(state) } }
        awayDecisions = snapshot.awayDecisions ?? snapshot.awayDecision.map { [$0] } ?? []
        correctionGeneration = snapshot.correctionGeneration ?? 0
        liveCorrectionGeneration = liveGeneration(of: snapshot)
        // From the preference snapshot itself: a correction checkpoint is not
        // where refused rests are kept, and one already saved is skipped by id.
        pendingRests = original.pendingRests ?? []
        // From the preference snapshot too: a checkpoint can be older than it.
        closedAbsence = original.closedAbsence
        closedAbsence?.lastSeen = original.closedAbsence?.lastSeen ?? original.savedAt
        refusedAbsence = original.kind == .paused && original.threadID == original.refusedAbsence?.threadID
            && original.sessionStart == original.refusedAbsence?.sessionStart ? original.refusedAbsence : nil
        refusedAbsence?.lastSeen = original.refusedAbsence?.lastSeen ?? original.savedAt
        // The end that could not be saved before the quit may be saved by now,
        // or in this launch.
        defer {
            if state == .idle, let absence = refusedAbsence {
                closedAbsence = absence
                refusedAbsence = nil
                persist()
            }
        }
        pendingDecisionID = nil
        workBeforePendingAway = nil
        awayInterval = nil
        shadowAway = 0
        shadowAwaySpans = []
        let receiptReconciled = decisionHistory.metadata == nil ? reconcileAwayReceipt() : false

        // Stop saves the record first and the idle state second. Killed
        // between the two, the snapshot still said running, and every later
        // Stop, Reset or Start failed on the record it had already saved, so
        // the session could never end. The saved record is the ending: finish it.
        if snapshot.kind == .running || snapshot.kind == .paused,
           archive.records.contains(where: { $0.id == activeRecordID })
            || (snapshot.kind == .paused && snapshot.pauseReason == "onBreak" && breakAlreadyRecorded) {
            // A break's stretch goes down in one edit with the break's own
            // record, so a stretch on record under a break pause with no
            // record of its own means the break ended too soon to be written.
            // It is not live again, whatever its cap: that would record a
            // twenty-second break as hours of rest.
            if snapshot.kind == .paused, snapshot.restoredPauseReason == .onBreak {
                activeBreak = nil
                deferredRestoredBreakID = nil
            }
            activeIsAuto = false
            activeAutomaticAction = nil
            pauseStartDate = nil
            decisionStartDate = nil
            awayReturnedAt = nil
            state = .idle
            persist()
            onStateChanged?(state)
            return
        }

        // Closed past the cap, the stretch ended where it was left, whatever
        // the snapshot says it was doing. Only a running one used to be
        // measured, through `resolve`. A pause or a question left up carried
        // the whole gap into a stretch that stayed open, and one resume or
        // answer the next morning made a record of the night. Nobody has been
        // here since the earliest of the pause, an absence still open at the
        // write, and the write, except that a break app or a video the user
        // was present for says nothing about when they left. The work stopped
        // where any pause began.
        // A question's own pause is a break app's when it says so; without a
        // reason it is an absence past the cap that an earlier version held.
        let questionInBreakApp = snapshot.kind == .awaiting && snapshot.pauseReason == "distractionApp"
        let presentWhilePaused = questionInBreakApp || snapshot.kind == .paused
            && !Self.pauseMeansNobodyHere(snapshot.restoredPauseReason)
        let absentSince = [presentWhilePaused ? nil : snapshot.pauseStart, snapshot.awayStart, snapshot.savedAt]
            .compactMap { $0 }.min() ?? snapshot.savedAt
        let left = min(snapshot.pauseStart ?? absentSince, absentSince)
        // A break is not measured from the last save: it is judged by its own
        // cap, from its planned end, once this returns.
        let onBreak = snapshot.kind == .paused && snapshot.restoredPauseReason == .onBreak
        let leftPastCap = snapshot.kind != .idle && !onBreak
            && interval(from: absentSince) >= store.longAwayCap
        // A saved answer to the question is replayed below first, so its
        // records stand, and its successor is ended after it. Under an
        // incomplete history, `!answerSaved` cannot prove the answer wasn't
        // already recorded, so keep `.awaiting` intact in preferences rather
        // than tearing it down via `endStretch`. A question ended here stays
        // on its own day, unanswered, as it would have with the app open.
        let answerSaved = snapshot.kind == .awaiting && archive.records.contains {
            $0.id == snapshot.pendingDecisionID || $0.id == activeRecordID
        }
        if leftPastCap, !answerSaved, !(snapshot.kind == .awaiting && archive.isHistoryIncomplete) {
            shadowAway = snapshot.shadowAway ?? 0
            shadowAwaySpans = snapshot.shadowAwaySpans ?? []
            if snapshot.kind == .awaiting {
                state = .awaitingUserDecision(away: snapshot.pendingAway ?? 0, lastApp: snapshot.lastApp)
                awayReturnedAt = snapshot.awayReturnedAt ?? snapshot.decisionStarted
                pendingDecisionID = snapshot.pendingDecisionID ?? UUID()
            }
            endStretch(leftAt: left)
            persist()
            onStateChanged?(state)
            return
        }

        switch snapshot.kind {
        case .idle:
            state = .idle
            if receiptReconciled || namesApp { persist() }
            return
        case .paused:
            let restoredReason = snapshot.restoredPauseReason
            if restoredReason == .watching,
               awayAtLaunch || interval(from: snapshot.savedAt) >= FocusConstants.awayDebounce {
                // The app was closed after `savedAt`, so watching stopped no
                // later than the last checkpoint — never fabricate a multi-hour
                // "Watching" rest across closed-app time.
                endWatchingPause(endingAt: snapshot.savedAt)
                let gapStart = snapshot.awayStart ?? snapshot.savedAt
                if awayAtLaunch {
                    awayInterval = (start: gapStart, trigger: snapshot.awayTrigger ?? .screenLock)
                } else {
                    resolve(away: interval(from: gapStart), startedAt: gapStart)
                }
                break
            }
            if let began = snapshot.awayStart {
                if awayAtLaunch {
                    awayInterval = (start: began, trigger: snapshot.awayTrigger ?? .screenLock)
                } else if let pauseBegan = pauseStartDate, began < pauseBegan {
                    // An earlier lock/sleep predates the backdated idle pause:
                    // keep the earlier absence boundary so locked time is never
                    // credited as work on resume.
                    pauseStartDate = max(sessionStartDate, began)
                }
            } else if awayAtLaunch {
                awayInterval = (start: snapshot.savedAt, trigger: snapshot.awayTrigger ?? .screenLock)
            }
            state = .paused(reason: restoredReason)
            automaticPauseDeadline = snapshot.automaticPauseDeadline
            if receiptReconciled || awayAtLaunch || namesApp { persist() }
            return
        case .awaiting:
            // The app was not running, so none of this gap was observed work.
            // Nothing else subtracts it: deliberation is ordinary time now, and
            // without this a card left up over a weekend would come back as two
            // days of focus. Measured from the start of any second absence that
            // was still open when the snapshot was written, not from the
            // write: a lock the card sat through and a quit while locked are
            // one absence. Shadow already banked for closed second absences is
            // settled here too, onto the session that lived through them —
            // `apply` would otherwise hand it to a successor that starts after
            // they happened and whose span cannot contain them.
            // An earlier version held a second absence past the cap in
            // `pauseStart`; the gap runs from there instead.
            let gapStart = [snapshot.pauseStart, snapshot.awayStart].compactMap { $0 }.min() ?? snapshot.savedAt
            let priorShadow = snapshot.shadowAway ?? 0
            // A break app had already stopped the clock, so its pause goes on
            // across the gap until a work app is in front.
            let staysInBreakApp = questionInBreakApp && !leftPastCap
            // A launch behind the same lock is not a return. Keep the whole
            // interval open so the cap sees the original departure, and only
            // bank it once, when the person returns. A saved answer below
            // already ended that question and starts its own locked tail.
            let ongoingLock = awayAtLaunch && !answerSaved ? snapshot.awayStart : nil
            if staysInBreakApp || ongoingLock != nil {
                shadowAway = priorShadow
                shadowAwaySpans = snapshot.shadowAwaySpans ?? []
            } else if snapshot.awayStart != nil || snapshot.pauseStart != nil {
                if let savedSpans = snapshot.shadowAwaySpans {
                    shadowAway = priorShadow
                    shadowAwaySpans = savedSpans
                    bankShadowAbsence(start: gapStart, end: now())
                } else if priorShadow == 0 {
                    bankShadowAbsence(start: gapStart, end: now())
                } else {
                    // Legacy snapshot with scalar shadowAway only (no exact spans).
                    shadowAway = priorShadow + interval(from: gapStart)
                    shadowAwaySpans = []
                }
            } else {
                // Closed-app time with no open absence is excluded as pause,
                // not promoted as a second away question; any real absences
                // banked before quit stay in `shadowAwaySpans`.
                shadowAway = priorShadow
                shadowAwaySpans = snapshot.shadowAwaySpans ?? []
                totalPausedDuration += interval(from: gapStart)
                addPausedSpan(gapStart, now())
            }
            pauseStartDate = staysInBreakApp ? gapStart : nil
            // `?? 0`, never the threshold: `.mergeTime` subtracts this from the
            // paused total, and a fabricated value would subtract time that was
            // never added — inventing work out of a missing field.
            state = .awaitingUserDecision(away: snapshot.pendingAway ?? 0,
                                          lastApp: snapshot.lastApp)
            // Re-stamped so the gap just excluded is not excluded a second time
            // when the decision lands. The range keeps the real return moment.
            awayReturnedAt = snapshot.awayReturnedAt ?? snapshot.decisionStarted ?? now()
            decisionStartDate = now()
            pendingDecisionID = snapshot.pendingDecisionID ?? UUID()
            let beforeSpan = max(0, (awayReturnedAt ?? now())
                .addingTimeInterval(-(snapshot.pendingAway ?? 0)).timeIntervalSince(snapshot.sessionStart))
            let totalAtSnapshot = max(0, snapshot.savedAt.timeIntervalSince(snapshot.sessionStart)
                - snapshot.totalPaused - priorShadow)
            let afterReturnAtSnapshot = max(0, snapshot.savedAt.timeIntervalSince(awayReturnedAt ?? snapshot.savedAt))
            workBeforePendingAway = snapshot.workBeforePendingAway
                ?? min(beforeSpan, max(0, totalAtSnapshot - afterReturnAtSnapshot))
            // A completed initial break may already be in the archive while
            // the last preference snapshot still describes its pending card.
            // Replay only that proven answer; stable effect IDs prevent inserts.
            let queued = shadowAwaySpans
            if let id = pendingDecisionID, let range = pendingAwayRange,
               let recordedBreak = archive.records.first(where: { $0.id == id }),
               recordedBreak.workType == .breakTime, recordedBreak.threadID == id,
               recordedBreak.start == range.start, recordedBreak.end == range.end {
                pendingAwayLabel = recordedBreak.name
                apply(.tookBreak, promoteQueuedAbsence: false)
            } else if let id = pendingDecisionID, let range = pendingAwayRange,
                      let meeting = archive.records.first(where: { $0.id == id }),
                      !meeting.workType.isBreak, meeting.threadID == id,
                      meeting.start >= range.start, meeting.end <= range.end {
                pendingAwayMeeting = AwayMeeting(name: meeting.name, workType: meeting.workType,
                                                 start: meeting.start, end: meeting.end)
                apply(.continueSession, promoteQueuedAbsence: false)
            }
            if awayAtLaunch {
                awayInterval = (start: ongoingLock ?? now(), trigger: snapshot.awayTrigger ?? .screenLock)
            }
            if leftPastCap, state == .running {
                // The replayed successor began at the return and was left with
                // the app. Its gap, banked above, becomes the closing pause.
                totalPausedDuration = max(0, totalPausedDuration - interval(from: left))
                keepQueuedQuestions(queued, until: left)
                endStretch(leftAt: left)
            }
        case .running:
            state = .running
            let began = snapshot.awayStart ?? snapshot.savedAt
            if original.kind == .awaiting && snapshot.kind != original.kind {
                // A committed initial live answer is proof of the answer, not
                // proof of presence while the app was closed afterwards.
                let restoredAt = now()
                totalPausedDuration += max(0, restoredAt.timeIntervalSince(began))
                addPausedSpan(began, restoredAt)
                if awayAtLaunch { awayInterval = (start: restoredAt, trigger: snapshot.awayTrigger ?? .screenLock) }
                break
            }
            if awayAtLaunch {
                awayInterval = (start: began, trigger: snapshot.awayTrigger ?? .screenLock)
            } else if isHandedOff {
                // Short restart gap during an active hand-off: bank the unobserved
                // gap as a pause rather than raising an away prompt mid-hand-off.
                let gap = interval(from: began)
                if gap > 0 {
                    totalPausedDuration += gap
                    addPausedSpan(began, now())
                }
            } else {
                // With its start, so the gap is kept as a pause span. Without
                // it the spans no longer added up to the paused total, and the
                // record lost every exact pause it had, not just this one.
                resolve(away: interval(from: began), startedAt: began)
            }
        }

        persist()
        onStateChanged?(state)
        if case .awaitingUserDecision(let away, let app) = state {
            onNeedsDecision?(away, app)
        }
    }

    /// The saved break worth bringing back, from a launch or a correction's
    /// checkpoint alike. One no one could have taken (dates that are not
    /// dates, a plan past a day) is dropped: kept, it would never end on its
    /// own. So is one already on record, which ended: only the write of the
    /// state that said so was lost, or the checkpoint was taken while it ended.
    func restorableBreak(_ saved: ActiveBreak?) -> ActiveBreak? {
        guard let saved, saved.isCredible,
              !archive.records.contains(where: { $0.id == saved.id }) else { return nil }
        return saved
    }

    /// The break a saved state brings back. The idle checkpoint an ending
    /// journals is taken with the break still in it, and its pause reason says
    /// the pause that ended was a break's: that break ended with it, recorded
    /// or too short to be.
    func restorableBreak(in saved: PersistedState) -> ActiveBreak? {
        if saved.kind == .idle, saved.restoredPauseReason == .onBreak { return nil }
        return restorableBreak(saved.activeBreak)
    }

    /// Stable migration for snapshots written before `activeRecordID`. A
    /// pending answer already reserved the predecessor effect identity; every
    /// other legacy live stretch derives one from persisted, repeatable fields.
    func legacyActiveRecordID(for snapshot: PersistedState,
                                      pendingDecisionID: UUID? = nil) -> UUID {
        if snapshot.kind == .awaiting,
           let decisionID = snapshot.pendingDecisionID ?? pendingDecisionID {
            return AwayDecisionReceipt.precedingRecordID(for: decisionID)
        }
        var input = Array((snapshot.threadID?.uuidString ?? "legacy").utf8)
        input.append(contentsOf: String(snapshot.sessionStart.timeIntervalSinceReferenceDate.bitPattern).utf8)
        func digest(seed: UInt64) -> UInt64 {
            input.reduce(seed) { value, byte in (value ^ UInt64(byte)) &* 1_099_511_628_211 }
        }
        let high = digest(seed: 14_695_981_039_346_656_037)
        let low = digest(seed: 10_995_116_282_11) ^ 0x9e3779b97f4a7c15
        let bytes = (0..<16).map { index -> UInt8 in
            let value = index < 8 ? high : low
            return UInt8(truncatingIfNeeded: value >> UInt64((index % 8) * 8))
        }
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3],
                           bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11],
                           bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
