import Foundation

extension SessionEngine {
    /// The Mac's clock was set `delta` ahead, or back when negative. The running
    /// stretch moves with it, so every figure of it stays what it was: an hour
    /// skipped is not an hour worked, and an hour repeated takes none away.
    /// Saved records keep the times they were written with.
    func clockMoved(by delta: TimeInterval) {
        guard delta.isFinite, delta != 0 else { return }
        func moved(_ date: Date) -> Date { date.addingTimeInterval(delta) }
        func movedSpan(_ span: DateInterval) -> DateInterval {
            DateInterval(start: moved(span.start), duration: span.duration)
        }
        if let brk = activeBreak {
            activeBreak = ActiveBreak(id: brk.id, start: moved(brk.start), plannedEnd: moved(brk.plannedEnd),
                                      label: brk.label, threadID: brk.threadID, overNoticed: brk.overNoticed)
        }
        // The record it follows keeps the old clock's times, so its length is
        // no longer known.
        if abs(delta) >= 60 {
            closedAbsence = nil
            refusedAbsence = nil
        }
        guard state != .idle else {
            persist()
            return
        }
        let start = sessionStartDate
        awayDecisions = awayDecisions.map { receipt in
            guard receipt.threadID == activeThreadID, receipt.sessionStart == start else { return receipt }
            return AwayDecisionReceipt(id: receipt.id, range: movedSpan(receipt.range), name: receipt.name,
                                       workType: receipt.workType, threadID: receipt.threadID,
                                       sessionStart: moved(start), decision: receipt.decision,
                                       insertedRecord: receipt.insertedRecord,
                                       creditedSeconds: receipt.creditedSeconds,
                                       expectedCreditRecord: receipt.expectedCreditRecord,
                                       sequence: receipt.sequence,
                                       legacyOriginalRecord: receipt.legacyOriginalRecord)
        }
        sessionStartDate = moved(start)
        pausedSpans = pausedSpans.map(movedSpan)
        shadowAwaySpans = shadowAwaySpans.map(movedSpan)
        pauseStartDate = pauseStartDate.map(moved)
        automaticPauseDeadline = automaticPauseDeadline.map(moved)
        awayInterval = awayInterval.map { (start: moved($0.start), trigger: $0.trigger) }
        decisionStartDate = decisionStartDate.map(moved)
        awayReturnedAt = awayReturnedAt.map(moved)
        // Setting an empty lane would clear a hand-off that has just begun.
        if let spans = agentSpans, !spans.isEmpty {
            agentSpans = spans.map { span in
                var span = span
                span.start = moved(span.start)
                span.end = moved(span.end)
                span.since = moved(span.since)
                return span
            }
        }
        handOffSince = handOffSince.map(moved)
        handOffClosedAt = handOffClosedAt.map(moved)
        handOffUnlockedAt = handOffUnlockedAt.map(moved)
        agentAppsSeenAt = agentAppsSeenAt.mapValues(moved)
        persist()
    }
}
