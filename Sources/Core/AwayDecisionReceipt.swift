import Foundation

/// A calendar meeting the person said an absence was, with what it is saved
/// under. Made only when they choose it.
struct AwayMeeting: Equatable {
    let name: String
    let workType: WorkType
    let start: Date
    let end: Date

    /// The session it becomes, cut to the absence. Its own thread: a meeting
    /// is neither a break nor more of the work it interrupted.
    func record(id: UUID, within absence: DateInterval) -> SessionRecord? {
        let from = max(start, absence.start), to = min(end, absence.end)
        guard to > from else { return nil }
        return SessionRecord(id: id, name: name, workType: workType, start: from, end: to,
                             workSeconds: to.timeIntervalSince(from), threadID: id,
                             origin: .manual, categorySource: .user, nameByApp: false)
    }
}

/// One reversible classification of an absence. It does not snapshot or rewind
/// the archive: later stretches, names and timing remain independent evidence.
struct AwayDecisionReceipt: Codable, Equatable, Identifiable {
    var id: UUID
    let range: DateInterval
    let name: String
    let workType: WorkType
    var threadID: UUID
    let sessionStart: Date
    var decision: UserDecision?
    /// A separate break/focus record created for this interval, if any.
    var insertedRecord: SessionRecord?
    /// The original "I was working" path credits the open stretch in place.
    /// Undo removes only that credit, even after that stretch is archived.
    var creditedSeconds: TimeInterval
    /// Captured when the originally credited live stretch is closed. This
    /// exact before/after pair makes archived Undo safe across an interrupted
    /// archive write followed by stale preference restoration.
    var expectedCreditRecord: SessionRecord? = nil
    var sequence: Int? = nil
    /// Legacy reclassification can restore the actual saved break, not an
    /// imagined prior focus credit which was never recorded.
    var legacyOriginalRecord: SessionRecord? = nil

    var isResolved: Bool { decision != nil }

    /// The meeting this answer saved. The rest of the absence stays uncounted,
    /// so unlike a break the record does not stand for the whole interval and
    /// the day shows it as the session it is.
    var filedMeeting: SessionRecord? { decision == .continueSession ? insertedRecord : nil }

    /// Two effect identities are reserved for an initial decision. Neither
    /// changes when the same persisted pending decision is replayed.
    static func precedingRecordID(for decisionID: UUID) -> UUID {
        var bytes = decisionID.uuid
        bytes.0 ^= 0x80
        return UUID(uuid: bytes)
    }

    var title: String {
        switch decision {
        case .continueSession where filedMeeting != nil: return "Recorded as a meeting"
        case .tookBreak: return "Recorded as a break"
        case .mergeTime: return "Counted as focus"
        case .continueSession, .resetTimer: return "Left uncounted"
        case nil: return "Review this stretch"
        }
    }
}
