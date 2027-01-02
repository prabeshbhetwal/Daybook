import Foundation

enum SessionCorrectionRetry {
    /// `filing`: what a category change teaches (`fileSession`), kept here while the change is refused before
    /// its write, so Retry teaches it when it lands. Held in memory, not a `SessionCorrection` case (B26).
    case correction(threadID: UUID, targetRecordIDs: Set<UUID>? = nil, correction: SessionCorrection, claims: Bool = false, filing: CategoryFiling? = nil)
    case tidy(threadID: UUID, target: WorkType)
    /// A cut or a join refused before its records changed: Retry does it again with the same arguments, the
    /// same tail id included. Held in memory like every retry, so a relaunch drops it and the person cuts or
    /// joins again. Not a `SessionCorrection` case: the journal keeps them as removals (ruling B26).
    case split(threadID: UUID, recordID: UUID, at: Date, tail: SplitTail, tailID: UUID)
    case merge(threadID: UUID, tailID: UUID)
    case undo(SessionStoreCorrectionState)
    case awayUndo(UUID)
    case awayDecision(UserDecision, label: String?, reviewing: Bool, expectedID: UUID, meeting: AwayMeeting? = nil)
    case legacy(record: SessionRecord, decision: UserDecision, target: SessionRecord?)
    case ending(threadID: UUID, sessionStart: Date)
    /// A Park whose session could not be saved: Retry parks it, it does not only stop it.
    case parking(threadID: UUID, sessionStart: Date, surface: ParkCaptureSurface)
    case discarding(threadID: UUID, sessionStart: Date, resumeTracking: Bool)
    case longAway(LongAwayTransitionRequest, resumeTracking: Bool)

    func matches(_ transaction: DecisionHistory.Transaction) -> Bool {
        let before = transaction.before.awayDecisions ?? []
        let after = transaction.after.awayDecisions ?? []
        switch self {
        case .awayUndo(let id):
            return before.contains { $0.id == id && $0.isResolved }
                && !after.contains { $0.id == id && $0.isResolved }
        case .awayDecision(let decision, _, let reviewing, let id, _):
            return (reviewing ? before.contains { $0.id == id && !$0.isResolved }
                : transaction.before.pendingDecisionID == id)
                && after.contains { $0.id == id && $0.decision == decision }
        case .undo(let correction):
            return transaction.fieldsBefore.contains { $0.id == correction.id }
                && !transaction.fieldsAfter.contains { $0.id == correction.id }
        case .correction(let thread, _, let correction, _, _):
            return transaction.fieldsAfter.contains { receipt in
                (receipt.threadID == thread || receipt.previousThreadID == thread)
                    && receipt.correction == correction
                    && receipt.clearedCategoryName != true
                    && !transaction.fieldsBefore.contains { $0.id == receipt.id }
            }
        case .tidy(let thread, let target):
            return transaction.fieldsAfter.contains { receipt in
                receipt.threadID == thread && receipt.correction == .workType(target)
                    && receipt.clearedCategoryName == true
                    && !transaction.fieldsBefore.contains { $0.id == receipt.id }
            }
        case .split(let thread, _, _, _, _):
            return transaction.wrote(.split, for: thread)
        case .merge(let thread, _):
            return transaction.wrote(.merge, for: thread)
        case .legacy(let record, let decision, _):
            return transaction.removed.contains(record) && after.contains {
                $0.legacyOriginalRecord == record && $0.decision == decision
            }
        case .ending(let thread, let start), .parking(let thread, let start, _):
            return transaction.before.threadID == thread && transaction.before.sessionStart == start
                && transaction.before.kind != .idle && transaction.after.kind == .idle
                && (transaction.operation == .endStretch || (transaction.operation == nil
                    && transaction.added.contains { $0.threadID == thread && $0.start == start }))
        case .discarding(let thread, let start, _):
            return transaction.operation == .discardStretch && transaction.before.threadID == thread
                && transaction.before.sessionStart == start && transaction.before.kind != .idle
                && transaction.after.kind == .idle
        case .longAway(let request, _):
            return transaction.operation == .endStretch && transaction.before.threadID == request.threadID
                && transaction.before.sessionStart == request.sessionStart && transaction.after.kind == .idle
        }
    }
}

private extension DecisionHistory.Transaction {
    /// Whether this transaction wrote a new receipt of `kind` for `thread`.
    func wrote(_ kind: SessionStoreCorrectionState.Restructure, for thread: UUID) -> Bool {
        fieldsAfter.contains { receipt in
            receipt.threadID == thread && receipt.restructure == kind
                && !fieldsBefore.contains { $0.id == receipt.id }
        }
    }
}
