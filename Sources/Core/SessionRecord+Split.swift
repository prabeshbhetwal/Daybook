import Foundation

/// What a split writes for the tail: the name and category it begins under, and where each came from.
struct SplitTail: Equatable {
    var name: String
    var workType: WorkType
    var source: DecisionSource
    var nameByApp: Bool
    var detectedApp: String? = nil
}

/// One ended record cut in two, and two cut records joined again (spec section 4). Pure: the work is
/// divided by counted time exactly as a day's share of a record is (`workSeconds(in:)`), so the halves
/// always add up to the record: a total, goal or streak moves only when the tail's category does not count.
extension SessionRecord {
    /// Whether `moment` is a place a cut may land: work, strictly inside the record and clear of every paused
    /// span, edges included, since a cut at a pause would leave one half starting or ending on time that
    /// does not count.
    func canSplit(at moment: Date) -> Bool {
        !workType.isBreak && breakOrigin == nil && start < moment && moment < end
            && !(exactPausedSpans ?? []).contains(where: { $0.start <= moment && moment <= $0.end })
    }

    /// Ruling B11: an automatic session the person has neither renamed nor filed splits itself when it ends;
    /// any other is split only if the person says so. A session that was never named counts as renamed, so
    /// it is offered the cut rather than cut.
    var splitsItself: Bool {
        effectiveOrigin == .automatic && effectiveCategorySource != .user && nameByApp != false
    }

    /// The head, which keeps this record's id, thread, name, category and source and now ends at `moment`,
    /// and the tail, a new record from `moment` to the end under `choice` with the head's origin. Nil unless
    /// `canSplit(at:)`.
    func split(at moment: Date, tail choice: SplitTail, tailID: UUID = UUID(),
               tailThread: UUID = UUID()) -> (head: SessionRecord, tail: SessionRecord)? {
        guard canSplit(at: moment) else { return nil }
        // Held to a multiple of the work's own precision, so the two halves add back to exactly this record's
        // work (any other split of a double can round the sum one step off): Merge Back restores it bit for bit.
        let step = workSeconds.ulp
        let headWork = (max(0, min(workSeconds, workSeconds(in: (start: start, end: moment)))) / step).rounded() * step
        let preservedPauses: [DateInterval]? = {
            guard let raw = pausedSpans else { return nil }
            // If an untrusted pause straddles the cut, drop untrusted pauses so
            // neither half inherits a broken span; otherwise partition faithfully
            // so Merge Back restores the original record bit-for-bit.
            if raw.contains(where: { $0.start < moment && moment < $0.end }) { return nil }
            return raw
        }()
        var head = self
        head.end = moment
        head.workSeconds = headWork
        head.pausedSpans = preservedPauses.map { $0.filter { $0.end <= moment } }
        // An agent's run can cross the cut, unlike a pause: each half keeps its own part.
        head.agentSpans = agentSpans.map { $0.compactMap { $0.clipped(from: start, to: moment) } }
        let tail = SessionRecord(id: tailID, name: choice.name, workType: choice.workType, start: moment, end: end,
                                 workSeconds: workSeconds - headWork, detectedApp: choice.detectedApp,
                                 threadID: tailThread, isAuto: isAuto,
                                 pausedSpans: preservedPauses.map { $0.filter { $0.start >= moment } },
                                 agentSpans: agentSpans.map { $0.compactMap { $0.clipped(from: moment, to: end) } },
                                 origin: origin, originRuleID: originRuleID, originRuleName: originRuleName,
                                 categorySource: choice.source, nameByApp: choice.nameByApp)
        return (head, tail)
    }

    /// `head` and `tail` as the one record: the head's identity and fields, running to the tail's end, with
    /// both halves' work and pauses. Nil unless they touch, in that order, and are both work.
    static func merged(head: SessionRecord, tail: SessionRecord) -> SessionRecord? {
        guard head.id != tail.id, head.end == tail.start, !head.workType.isBreak, !tail.workType.isBreak,
              head.breakOrigin == nil, tail.breakOrigin == nil else { return nil }
        var joined = head
        joined.end = tail.end
        joined.workSeconds = head.workSeconds + tail.workSeconds
        if head.pausedSpans != nil || tail.pausedSpans != nil {
            joined.pausedSpans = (head.pausedSpans ?? []) + (tail.pausedSpans ?? [])
        }
        if head.agentSpans != nil || tail.agentSpans != nil {
            joined.agentSpans = AgentLane.joined(head.agentSpans ?? [], tail.agentSpans ?? [])
        }
        return joined
    }
}
