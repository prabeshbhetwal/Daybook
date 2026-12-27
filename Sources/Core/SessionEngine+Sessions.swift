import Foundation

extension SessionEngine {
    /// Writes the session's record and returns to the caller whether it is
    /// safe to go on. `rest` is a break record the same ending writes: it lands
    /// in the same edit as the stretch, so a kill leaves both or neither.
    /// Written apart, a kill between them left a stretch on record and a break
    /// that restore could not tell from one too short to be written.
    func archiveCurrentSession(endingAt endMoment: Date? = nil, alongside rest: SessionRecord? = nil) -> Bool {
        guard state != .idle else { return true }
        leaveOutTripUnderWay(until: endMoment)
        // A start immediately followed by a stop is a misclick, not a session.
        // Nine such records sit in the shipped archive inflating the day's
        // session count and the quick-start tallies.
        // A second absence past the cap behind a waiting question — or an
        // unattended pause / open absence already past `longAwayCap` (e.g.
        // overnight Step Away or Pause with the ticker stopped) — already
        // stopped the stretch where the user left; Stop, Start, or Reset must
        // not stretch it to now.
        // Likewise, a declared hand-off past its unattended limit stops at the
        // limit so overflow is never silently credited to the "You" lane.
        let held: Date? = {
            if isAwaitingCorrection { return secondAbsenceOutgrewCap() }
            if absenceOutgrewCap(), let began = pauseStartDate {
                return awayInterval.map { min(began, max(pauseFloor, $0.start)) } ?? began
            }
            if let away = awayInterval, interval(from: away.start) >= store.longAwayCap {
                let awayStart = max(pauseFloor, away.start)
                return pauseStartDate.map { min($0, awayStart) } ?? awayStart
            }
            return nil
        }()
        let handOffLimitEnd: Date? = {
            guard isHandedOff, let since = handOffSince,
                  !FocusConstants.isNever(store.agentUnattendedLimit) else { return nil }
            return since.addingTimeInterval(store.agentUnattendedLimit)
        }()
        let defaultEnd = handOffLimitEnd.map { min($0, now()) } ?? now()
        let end = min(max(endMoment ?? held ?? defaultEnd, sessionStartDate), now())
        // `elapsed(endingAt:)` and `trustedPausedSpans(until:)` already account
        // for `shadowAway` / `shadowAwaySpans` and any open `awayInterval`.
        let worked = elapsed(endingAt: end)
        let record: SessionRecord? = worked < store.minimumRecordedSession ? nil : SessionRecord(id: activeRecordID,
                                     name: sessionName,
                                     workType: activeWorkType,
                                     start: sessionStartDate,
                                     // Clamped both ways. `endingAt` comes from
                                     // the detector, which can be told a moment
                                     // that predates this session entirely; an
                                     // unclamped value writes end < start and
                                     // lands the record on the wrong day.
                                     end: end,
                                     workSeconds: worked,
                                     detectedApp: activeDetectedApp,
                                     threadID: activeThreadID,
                                     isAuto: activeIsAuto,
                                     pausedSpans: trustedPausedSpans(until: end),
                                     agentSpans: agentSpansSoFar(until: end)).stamped(activeProvenance)
        let additions = (record.map { [$0] } ?? []) + (rest.map { [$0] } ?? [])
        let owned = awayDecisions.filter { $0.threadID == activeThreadID && $0.sessionStart == sessionStartDate }
        // An unanswered question goes down with its stretch, so a kill between
        // the record and the state keeps both. A journal this build cannot
        // write must not refuse the ending for it.
        if decisionHistory.requiresTerminalCheckpoint || owned.contains(where: { $0.creditedSeconds > 0 })
            || (decisionHistory.error == nil && owned.contains(where: { !$0.isResolved }))
            || !archive.capacityRetirements(adding: additions).isEmpty {
            let before = snapshot()
            linkCreditRecords(additions)
            // End owns this idle checkpoint, including uncredited endings that
            // retire older history. The generic Away/Watching append handler
            // remains metadata-only and never assumes that work is ending.
            var after = snapshot()
            after.kind = .idle
            after.pauseStart = nil
            after.awayStart = nil
            after.awayTrigger = nil
            after.decisionStarted = nil
            after.pendingAway = nil
            after.awayReturnedAt = nil
            after.pendingDecisionID = nil
            after.workBeforePendingAway = nil
            after.shadowAway = 0
            after.shadowAwaySpans = nil
            after.isAuto = false
            after.correctionGeneration = correctionGeneration + 1
            after.liveCorrectionGeneration = after.correctionGeneration
            let result = decisionHistory.commit(before: before, after: after, adding: additions,
                archive: archive, allowsEviction: true, operation: .endStretch)
            awayDecisionError = result.error
            guard result.didCommit else {
                awayDecisions = before.awayDecisions ?? []
                return false
            }
            correctionGeneration += 1
            liveCorrectionGeneration = correctionGeneration
            synchroniseCommittedCorrectionMetadata()
        } else if !additions.isEmpty, let error = archive.edit(adding: additions, allowsEviction: true) {
            awayDecisionError = error
            return additions.allSatisfy { archive.records.contains($0) }
        }
        // A rest refused earlier is retried with each stretch archived here.
        saveRests()
        return true
    }

    // MARK: - Discrete sessions

    /// Begins a session. Any running session is stopped and archived first, so
    /// starting is always safe and never silently discards work.
    /// True when pressing Start would continue what is already running rather
    /// than replace it: same kind of work, already in progress.
    func wouldAdopt(workType: WorkType) -> Bool {
        state != .idle && activeWorkType == workType
    }

    /// An explicit different name is a different activity even where the work
    /// type happens to match. An empty intent is the existing deliberate
    /// "continue what is running" affordance, so it keeps its prior behaviour.
    func wouldAdopt(workType: WorkType, intent: String) -> Bool {
        guard wouldAdopt(workType: workType) else { return false }
        let trimmed = intent.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || ContinuationPolicy.activityKey(name: trimmed, workType: workType)
            == ContinuationPolicy.activityKey(name: sessionName, workType: activeWorkType)
    }

    /// Claims the running session as the user's own without disturbing its
    /// clock. Pressing Start while already doing this kind of work should name
    /// the work, not chop the afternoon into two records with a seam where the
    /// user happened to reach for the menu bar.
    func adopt(intent: String) {
        guard state != .idle else { return }
        let trimmed = intent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            store.sessionName = trimmed
            activeProvenance.nameByApp = false
        }
        // A deliberate act. From here the app must not end this session itself.
        activeIsAuto = false
        activeAutomaticAction = nil
        activeProvenance.categorySource = .user
        if state.isPaused { transition(on: .manualResume) }
        persist()
    }

    /// Claims the running automatic session as it stands: no rename, no
    /// resume. The person confirmed its name or category in its card.
    func claim() {
        guard state != .idle, activeIsAuto else { return }
        activeIsAuto = false
        activeAutomaticAction = nil
        // The origin stays; the category is the person's from here.
        activeProvenance.categorySource = .user
        persist()
    }

    @discardableResult
    func start(workType: WorkType, intent: String, threadID: UUID = UUID(),
               isAuto: Bool = false, nameByApp: Bool = false) -> Bool {
        if state != .idle, !stop() { return false }
        activeWorkType = workType
        activeDetectedApp = recordableApp
        activeThreadID = threadID
        activeIsAuto = isAuto
        activeAutomaticAction = nil
        store.sessionName = intent.trimmingCharacters(in: .whitespacesAndNewlines)
        transition(on: .launch)
        // The launch offers only startable categories; Unsorted is how automatic mode files what it cannot place.
        if isAuto, workType == .unsorted { activeWorkType = .unsorted }
        // After the launch transition, whose fresh session resets both ownership and provenance to manual.
        // A learned category is still the app's guess (B5): `.builtIn`.
        activeIsAuto = isAuto
        activeProvenance = isAuto ? .automatic(nameByApp: nameByApp) : .manual
        persist()
        return true
    }

    /// The thread an automatic session for `action` should continue, if any.
    ///
    /// A rule switching back to its app resumes the stretch it left — Coding,
    /// then a few minutes in the browser, then Coding again is one piece of
    /// work, not two records with a seam where the reader happened to check
    /// something. Eligibility is the Continue affordance's own rule: the
    /// latest stretch of that activity, ended within its window. Only threads
    /// the app itself made qualify. A stretch the user started, or adopted as
    /// their own, is theirs, and a rule never extends it.
    func continuedThread(for action: ActivityAutomaticAction, at moment: Date) -> UUID? {
        let index = ContinuationPolicy.Index(records: archive.records)
        let key = ContinuationPolicy.activityKey(name: action.ruleName, workType: action.workType)
        guard let latest = index.latestByActivity[key], latest.isAuto,
              index.isEligible(latest, active: nil, now: moment) else { return nil }
        return latest.threadID
    }

    @discardableResult
    func startAutomatically(action: ActivityAutomaticAction) -> Bool {
        let evidence = action.evidence
        let moment = now()
        guard state == .idle, evidence.duration.isFinite, evidence.duration >= 0,
              evidence.start <= evidence.end, evidence.end <= moment else { return false }
        // Time already written to a record is owned. An evidence window that
        // begins inside archived work would credit those seconds twice, so it
        // is refused outright rather than trimmed — a trimmed window would
        // claim a dwell the app never observed.
        if let lastEnd = archive.records.map(\.end).max(), evidence.start < lastEnd {
            return false
        }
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
        pauseStartDate = nil
        awayInterval = nil
        shadowAway = 0
        shadowAwaySpans = []
        decisionStartDate = nil
        awayReturnedAt = nil
        pendingDecisionID = nil
        workBeforePendingAway = nil
        state = .running
        persist()
        onStateChanged?(state)
        return true
    }
}
