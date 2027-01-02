import Foundation

extension SessionEngine {
    /// Undo affects the absence classification only. The session already begun
    /// on return is kept; neither its elapsed work nor later sessions is rewound.
    var canUndoAwayDecision: Bool {
        guard lastResolvedAwayDecision != nil else { return false }
        if case .awaitingUserDecision = state { return false }
        return true
    }

    func canUndoAwayDecision(expectedID: UUID) -> Bool {
        awayDecision(id: expectedID)?.isResolved == true && !isAwaitingCorrection
    }
    var isAwaitingCorrection: Bool {
        if case .awaitingUserDecision = state { return true }; return false
    }

    /// Names a recorded break after the fact. The receipt and its record move
    /// together, so the row reads by the new name and Undo still recognises
    /// the record as the one this decision wrote.
    @discardableResult
    func nameBreak(decisionID: UUID, to name: String) -> Bool {
        guard prepareCorrection(), !isAwaitingCorrection,
              let index = awayDecisions.firstIndex(where: { $0.id == decisionID }),
              awayDecisions[index].decision == .tookBreak,
              let inserted = awayDecisions[index].insertedRecord,
              let current = archive.records.first(where: { $0.id == inserted.id }),
              current == inserted else {
            awayDecisionError = awayDecisionError ?? "This break changed since it was recorded, so it can't be renamed here. Reopen the day and try again."
            return false
        }
        var renamed = current
        renamed.name = name
        guard renamed != current else { return true }
        let before = snapshot()
        awayDecisions[index].insertedRecord = renamed
        return commitCorrection(before: before, removing: [current], adding: [renamed])
    }

    @discardableResult
    func undoAwayDecision(expectedID: UUID? = nil) -> Bool {
        guard prepareCorrection(), !isAwaitingCorrection,
              var receipt = expectedID.flatMap({ awayDecision(id: $0) }) ?? (expectedID == nil ? lastResolvedAwayDecision : nil),
              receipt.isResolved else { return false }
        let before = snapshot()
        var removals: [SessionRecord] = []
        var additions: [SessionRecord] = []
        var liveCredit: TimeInterval = 0
        if let expected = receipt.insertedRecord {
            guard let record = archive.records.first(where: { $0.id == expected.id }) else {
                awayDecisionError = "The original record is no longer available. Its correction history was kept. Reopen the day to see what is there now."
                return false
            }
            if expected.workType == .breakTime {
                // A standalone recorded break edited directly outside `nameBreak`
                // keeps its newer edit rather than being erased by Undo.
                guard record == expected else {
                    awayDecisionError = "This record changed since the action. Its newer changes were kept. Review the day, then try again."
                    return false
                }
            } else {
                // Focus stretches inserted by `.mergeTime` share a session thread;
                // independent name/type edits are not a conflict with undoing the credit.
                guard record.start == expected.start, record.end == expected.end,
                      record.workSeconds == expected.workSeconds else {
                    awayDecisionError = "This session changed since the action. Its newer changes were kept. Review the day, then try again."
                    return false
                }
            }
            removals.append(record)
        }
        if let original = receipt.legacyOriginalRecord { additions.append(original) }
        if receipt.creditedSeconds > 0 {
            if state != .idle, activeThreadID == receipt.threadID, sessionStartDate == receipt.sessionStart {
                liveCredit = receipt.creditedSeconds
                guard elapsed + 0.001 >= liveCredit else {
                    awayDecisionError = "This session no longer contains the time you counted. Reopen the day to see what is there now."
                    return false
                }
            } else {
                guard let expected = receipt.expectedCreditRecord,
                      let record = archive.records.first(where: { $0.id == expected.id }),
                      expected.workSeconds + 0.001 >= receipt.creditedSeconds else {
                    awayDecisionError = "The original session can't be checked, so Undo is not available. Its record was kept. Reopen the day to see what is there now."
                    return false
                }
                // Name/type edits are independent fields, not a conflict with
                // subtracting this exact, journalled credit from its stretch.
                guard record.id == expected.id, record.start == expected.start, record.end == expected.end,
                      record.threadID == expected.threadID, record.workSeconds == expected.workSeconds else {
                    awayDecisionError = "This session changed since the action. Its newer changes were kept. Review the day, then try again."
                    return false
                }
                var corrected = record
                corrected.workSeconds = max(0, expected.workSeconds - receipt.creditedSeconds)
                if var spans = record.exactPausedSpans {
                    spans.append(receipt.range)
                    spans.sort { $0.start < $1.start }
                    corrected.pausedSpans = PauseAllocation.isTrusted(
                        spans, start: corrected.start, end: corrected.end,
                        pausedTotal: max(0, corrected.span - corrected.workSeconds)) ? spans : nil
                } else {
                    corrected.pausedSpans = nil
                }
                removals.append(record); additions.append(corrected)
            }
        }
        if liveCredit > 0 {
            totalPausedDuration += liveCredit
            addPausedSpan(receipt.range.start, receipt.range.end)
            if !PauseAllocation.isTrusted(pausedSpans, start: sessionStartDate, end: now(),
                                          pausedTotal: totalPausedDuration) {
                pausedSpans = []
            }
        }
        receipt.decision = nil
        // This is a new review action. Old buttons/retries must not target a
        // subsequent answer to the same physical interval.
        receipt.id = UUID()
        receipt.insertedRecord = nil
        receipt.creditedSeconds = 0
        if receipt.legacyOriginalRecord != nil {
            awayDecisions.removeAll { $0.id == expectedID || ($0.range == receipt.range
                && $0.legacyOriginalRecord?.id == receipt.legacyOriginalRecord?.id) }
        } else { lastAwayDecision = receipt }
        linkCreditRecords(additions)
        guard commitCorrection(before: before, removing: removals, adding: additions) else { return false }
        awayDecisionError = nil
        persist()
        onStateChanged?(state)
        return true
    }

    /// Re-answer an undone historical interval without replaying its original
    /// state transition or ending the work happening now.
    @discardableResult
    func reviseAwayDecision(_ decision: UserDecision, label: String? = nil, meeting: AwayMeeting? = nil,
                            expectedID: UUID? = nil) -> Bool {
        guard prepareCorrection(),
              var receipt = expectedID.flatMap({ awayDecision(id: $0) }) ?? (expectedID == nil ? lastAwayDecision : nil),
              !receipt.isResolved else { return false }
        if case .awaitingUserDecision = state { return false }
        let before = snapshot()
        var record: SessionRecord?
        if decision == .mergeTime || decision == .tookBreak {
            let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let answered = SessionRecord(id: receipt.id,
                name: decision == .mergeTime ? receipt.name : trimmed.isEmpty ? "Break" : trimmed,
                workType: decision == .mergeTime ? receipt.workType : .breakTime,
                start: receipt.range.start, end: receipt.range.end, workSeconds: receipt.range.duration,
                threadID: decision == .mergeTime ? receipt.threadID : receipt.id,
                breakOrigin: decision == .tookBreak ? .answered : nil)
            record = decision == .mergeTime ? beginningAsSession(of: receipt, answered) : answered
        } else if decision == .continueSession {
            record = meeting?.record(id: receipt.id, within: receipt.range)
        }
        if let error = validateDecisionEffects(record.map { [$0] } ?? []) {
            awayDecisionError = error; return false
        }
        if let record, isRecordedElsewhere(record, besides: receipt) {
            awayDecisionError = "Part of this time already has its own record, so it can't be counted again. Leave it uncounted, or change that record first."
            return false
        }
        receipt.decision = decision
        receipt.insertedRecord = record
        lastAwayDecision = receipt
        let additions = record.map { archive.records.contains($0) ? [] : [$0] } ?? []
        guard commitCorrection(before: before, adding: additions) else { return false }
        awayDecisionError = nil
        persist()
        onStateChanged?(state)
        return true
    }

    /// Whether other work or rest was recorded inside `record` since its
    /// question was filed. The stretch the absence belongs to ends at it or
    /// surrounds it, and does not count as other. Another stretch of the same
    /// session does; one that cannot say where its pauses were, by the work
    /// that cannot all have been outside.
    private func isRecordedElsewhere(_ record: SessionRecord, besides receipt: AwayDecisionReceipt) -> Bool {
        let wanted = [DateInterval(start: record.start, end: max(record.start, record.end))]
        func overlaps(_ start: Date, _ end: Date, without pauses: [DateInterval]) -> Bool {
            guard end > start, start < record.end, end > record.start else { return false }
            let worked = AgentLane.subtracting(AgentLane.merged(pauses), from: [DateInterval(start: start, end: end)])
            let free = AgentLane.subtracting(worked, from: wanted).reduce(0) { $0 + $1.duration }
            return wanted[0].duration - free >= 1
        }
        func isItsOwn(_ thread: UUID, _ start: Date) -> Bool {
            thread == receipt.threadID && start == receipt.sessionStart
        }
        if state != .idle, !isItsOwn(activeThreadID, sessionStartDate),
           overlaps(sessionStartDate, now(), without: pausedSpans) { return true }
        return archive.records.contains {
            guard $0.id != record.id, !isItsOwn($0.threadID, $0.start) else { return false }
            if $0.threadID == receipt.threadID, $0.exactPausedSpans == nil {
                let shared = min($0.end, record.end).timeIntervalSince(max($0.start, record.start))
                return shared > 0 && $0.workSeconds - ($0.span - shared) >= 1
            }
            return overlaps($0.start, $0.end, without: $0.exactPausedSpans ?? [])
        }
    }

    /// Time counted back into the session behind `receipt` began as that session
    /// did: its own saved stretch, else the stretch running on its thread now.
    /// A stretch that neither can vouch for keeps no provenance, as before.
    private func beginningAsSession(of receipt: AwayDecisionReceipt, _ counted: SessionRecord) -> SessionRecord {
        if let saved = archive.records.first(where: { $0.threadID == receipt.threadID && $0.start == receipt.sessionStart }) {
            return counted.carryingProvenance(of: saved)
        }
        return state != .idle && activeThreadID == receipt.threadID ? counted.stamped(activeProvenance) : counted
    }

    /// A legacy break has no original away receipt. Reclassifying it records
    /// the real break as the reversible before-state, never invented work.
    @discardableResult
    func reclassifyLegacyBreak(recordID: UUID, decision: UserDecision, focusTargetID: UUID? = nil) -> Bool {
        guard prepareCorrection(), !isAwaitingCorrection,
              decision == .continueSession || decision == .mergeTime,
              let original = archive.records.first(where: { $0.id == recordID && $0.workType == .breakTime }),
              original.end > original.start,
              !awayDecisions.contains(where: { $0.insertedRecord?.id == recordID || $0.legacyOriginalRecord?.id == recordID })
        else { return false }
        let target = focusTargetID.flatMap { id in archive.records.first { $0.id == id && !$0.workType.isBreak } }
        if decision == .mergeTime && target == nil {
            awayDecisionError = "Choose a valid recorded focus session before counting this stretch. Leave Uncounted is still available."
            return false
        }
        let before = snapshot()
        let id = UUID()
        let focus: SessionRecord? = target.map {
            SessionRecord(id: id, name: $0.name, workType: $0.workType,
                start: original.start, end: original.end, workSeconds: original.end.timeIntervalSince(original.start),
                threadID: $0.threadID).carryingProvenance(of: $0)
        }
        lastAwayDecision = AwayDecisionReceipt(id: id, range: DateInterval(start: original.start, end: original.end),
            name: target?.name ?? original.name, workType: target?.workType ?? original.workType,
            threadID: original.threadID, sessionStart: original.start, decision: decision,
            insertedRecord: decision == .mergeTime ? focus : nil, creditedSeconds: 0,
            legacyOriginalRecord: original)
        guard commitCorrection(before: before, removing: [original], adding: decision == .mergeTime ? focus.map { [$0] } ?? [] : []) else {
            return false
        }
        onStateChanged?(state)
        return true
    }

    /// An archive commit can outlive its preference receipt. Repeated writes
    /// recognise their stable effect IDs and exact accounting values; mixed or
    /// incompatible evidence is never overwritten as part of recovery.
    func validateDecisionEffects(_ records: [SessionRecord]) -> String? {
        let existing = records.compactMap { wanted in archive.records.first { $0.id == wanted.id } }
        guard !existing.isEmpty else { return nil }
        guard existing.count == records.count else {
            return "This stretch changed since you opened it. No records were replaced. Reopen the day and try again."
        }
        for (saved, wanted) in zip(existing, records) {
            // Detected-app metadata can be unavailable on restore. Preserve
            // it verbatim, while requiring every identity and accounting field.
            guard saved.id == wanted.id, saved.name == wanted.name, saved.workType == wanted.workType,
                  saved.start == wanted.start, saved.end == wanted.end,
                  abs(saved.workSeconds - wanted.workSeconds) < 0.000_001,
                  saved.threadID == wanted.threadID, saved.isAuto == wanted.isAuto else {
                return "A different answer is already saved for this stretch. Its record was kept. Reopen the day to see it."
            }
        }
        return nil
    }

    /// Reconcile only a demonstrable committed result. This updates the
    /// preference-side receipt; it never repairs or rewrites archive evidence.
    func reconcileAwayReceipt() -> Bool {
        guard var receipt = lastAwayDecision else { return false }
        // A meeting covers its own part of the absence, not all of it.
        if !receipt.isResolved,
           let record = archive.records.first(where: { $0.id == receipt.id }),
           !record.workType.isBreak, record.threadID == receipt.id,
           record.start >= receipt.range.start, record.end <= receipt.range.end {
            receipt.decision = .continueSession
            receipt.insertedRecord = record
            lastAwayDecision = receipt
            return true
        }
        if !receipt.isResolved,
           let record = archive.records.first(where: { $0.id == receipt.id }),
           record.start == receipt.range.start, record.end == receipt.range.end,
           record.workSeconds == receipt.range.duration {
            if record.workType == .breakTime, record.threadID == receipt.id {
                receipt.decision = .tookBreak
            } else if record.workType == receipt.workType, record.threadID == receipt.threadID {
                receipt.decision = .mergeTime
            } else { return false }
            receipt.insertedRecord = record
            lastAwayDecision = receipt
            return true
        }
        // Everything below concludes an Undo from what the archive no longer
        // holds, or holds changed. A history this launch could not read, read
        // only in part, or left beside an unresolved set-aside copy proves
        // neither, and a cleared receipt would be saved over the answer it
        // records.
        guard !archive.isHistoryIncomplete else { return false }
        var completedUndo = false
        // A meeting is an ordinary session in the day, and removing it there is
        // not taking the answer back.
        if receipt.isResolved, receipt.filedMeeting == nil, let record = receipt.insertedRecord,
           !archive.records.contains(where: { $0.id == record.id }) {
            completedUndo = true
        }
        if receipt.creditedSeconds > 0, let expected = receipt.expectedCreditRecord {
            let expectedAfterWork = max(0, expected.workSeconds - receipt.creditedSeconds)
            completedUndo = archive.records.contains { saved in
                guard saved.id == expected.id,
                      saved.start == expected.start,
                      saved.end == expected.end,
                      saved.threadID == expected.threadID,
                      abs(saved.workSeconds - expectedAfterWork) < 0.000_001 else { return false }
                if var expectedSpans = expected.exactPausedSpans {
                    expectedSpans.append(receipt.range)
                    expectedSpans.sort { $0.start < $1.start }
                    let trusted = PauseAllocation.isTrusted(
                        expectedSpans, start: saved.start, end: saved.end,
                        pausedTotal: max(0, saved.span - saved.workSeconds))
                    let expectedAfterSpans: [DateInterval]? = trusted ? expectedSpans : nil
                    return saved.pausedSpans == expectedAfterSpans || saved.pausedSpans == expected.pausedSpans
                }
                return saved.pausedSpans == nil
            }
        }
        if completedUndo {
            receipt.id = UUID()
            receipt.decision = nil
            receipt.insertedRecord = nil
            receipt.creditedSeconds = 0
            lastAwayDecision = receipt
        }
        return completedUndo
    }
}
