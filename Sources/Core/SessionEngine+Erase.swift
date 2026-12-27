import Foundation

/// Letting go of removed sessions. A removal keeps the whole records so Undo can put them back; once that
/// has run out nothing needs them, and they are erased from every file this app wrote on its own.
extension SessionEngine {
    /// The removals whose Undo has run out, with the records they still hold. Dates the ones an earlier
    /// version made first, so those get the whole period too. Empty while the history or its journal could
    /// not be read whole, or while a change is unfinished: what may go is then not known.
    func removalsPastUndo() -> [SessionStoreCorrectionState] {
        guard decisionHistory.error == nil, decisionHistory.document.pending == nil,
              !archive.isDegraded else { return [] }
        let moment = now()
        if let failed = lastEraseFailure, moment >= failed, moment.timeIntervalSince(failed) < 3600 { return [] }
        var fields = decisionHistory.document.fields
        var dated = false
        for index in fields.indices where fields[index].restructure == .removal
            // A date after now came from a clock that has since been put right.
            && fields[index].removedAt.map({ $0 > moment }) ?? true {
            fields[index].removedAt = moment
            dated = true
        }
        if dated, let failure = decisionHistory.replaceReceipts(fields: fields) {
            noteEraseFailure(failure)
            return []
        }
        return fields.filter { field in
            field.restructure == .removal && field.removedAt.map {
                moment.timeIntervalSince($0) >= SessionStoreCorrectionState.removalUndoPeriod
            } ?? false
        }
    }

    /// Sessions the person removed, joined away or replaced, and has not put back: a file that still holds
    /// one must not bring it back.
    var removedSessionIDs: Set<UUID> {
        var removed = Set<UUID>()
        for field in decisionHistory.document.fields.sorted(by: { $0.sequence < $1.sequence }) {
            removed.formUnion((field.removedRecords ?? []).map(\.id))
            removed.subtract((field.addedRecords ?? []).map(\.id))
        }
        return removed
    }

    /// Erases `removals` from the journal and the saved state, and their records from set-aside copies of
    /// the history. Returns the records that are gone for good; nil when it could not be saved, and nothing
    /// was erased from the journal.
    func eraseRemovals(_ removals: [SessionStoreCorrectionState]) -> Set<UUID>? {
        guard !removals.isEmpty else { return [] }
        let running = state != .idle
        let result = CorrectionRetention.erasing(
            Set(removals.map(\.id)), fields: decisionHistory.document.fields, awayDecisions: awayDecisions,
            archive: archive.records + pendingRests,
            activeRecordID: running ? activeRecordID : nil, activeThreadID: running ? activeThreadID : nil)
        archive.eraseFromSetAsideCopies(result.erasedIDs)
        if let failure = decisionHistory.replaceReceipts(fields: result.fields, awayDecisions: result.awayDecisions) {
            noteEraseFailure(failure)
            return nil
        }
        awayDecisions = result.awayDecisions
        persist()
        lastEraseFailure = nil
        return result.erasedIDs
    }

    /// Held for an hour, so a disk that refuses is not asked again on every refresh.
    private func noteEraseFailure(_ why: String) {
        lastEraseFailure = now()
        Diagnostics.log("removed sessions could not be erased yet: \(why)")
    }
}
