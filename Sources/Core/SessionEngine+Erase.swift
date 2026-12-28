import Foundation

/// Letting go of removed sessions. A removal keeps the whole records so Undo can put them back; once that
/// has run out nothing needs them, and they are erased from every file this app wrote on its own.
extension SessionEngine {
    /// The removals whose Undo has run out, with the records they still hold. Dates the ones an earlier
    /// version made first, so those get the whole period too. Empty while the history or its journal could
    /// not be read whole, or while a change is unfinished: what may go is then not known.
    func removalsPastUndo() -> [SessionStoreCorrectionState] {
        guard mayErase else { return [] }
        let moment = now()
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

    /// Whether erasing can be tried now: the history and its journal are whole, no change is unfinished, and
    /// the last refusal is an hour old.
    var mayErase: Bool {
        guard decisionHistory.error == nil, decisionHistory.document.pending == nil,
              !archive.isDegraded else { return false }
        guard let failed = lastEraseFailure else { return true }
        let moment = now()
        return moment < failed || moment.timeIntervalSince(failed) >= 3600
    }

    /// Sessions the person removed, joined away or replaced, and has not put back: a file that still holds
    /// one must not bring it back.
    var removedSessionIDs: Set<UUID> {
        var removed = decisionHistory.document.erasing ?? []
        for field in decisionHistory.document.fields.sorted(by: { $0.sequence < $1.sequence }) {
            removed.formUnion((field.removedRecords ?? []).map(\.id))
            removed.subtract((field.addedRecords ?? []).map(\.id))
        }
        return removed
    }

    /// Erases `removals` from the journal and the saved state, and leaves in their place which sessions every
    /// other file must still be cleared of (`sessionsBeingErased`). False when it could not be saved, and
    /// nothing was erased.
    func eraseRemovals(_ removals: [SessionStoreCorrectionState]) -> Bool {
        guard !removals.isEmpty else { return true }
        let running = state != .idle
        let result = CorrectionRetention.erasing(
            Set(removals.map(\.id)), fields: decisionHistory.document.fields, awayDecisions: awayDecisions,
            archive: archive.records + pendingRests,
            activeRecordID: running ? activeRecordID : nil, activeThreadID: running ? activeThreadID : nil)
        if let failure = decisionHistory.replaceReceipts(fields: result.fields, awayDecisions: result.awayDecisions,
                                                         erasing: result.erasedIDs) {
            noteEraseFailure(failure)
            return false
        }
        awayDecisions = result.awayDecisions
        persist()
        lastEraseFailure = nil
        return true
    }

    /// Takes on erasing sessions whose receipt is kept elsewhere. False when that could not be saved.
    func beginErasing(_ ids: Set<UUID>) -> Bool {
        guard let failure = decisionHistory.replaceReceipts(fields: decisionHistory.document.fields,
                                                            erasing: ids) else { return true }
        noteEraseFailure(failure)
        return false
    }

    /// The sessions every file must still be cleared of. One that is in the history again, or that a newer
    /// removal can bring back, is somebody's session and is left alone.
    var sessionsBeingErased: Set<UUID> {
        guard var ids = decisionHistory.document.erasing else { return [] }
        ids.subtract(archive.records.map(\.id))
        ids.subtract(pendingRests.map(\.id))
        for field in decisionHistory.document.fields { ids.subtract((field.removedRecords ?? []).map(\.id)) }
        if state != .idle { ids.remove(activeRecordID) }
        return ids
    }

    /// Lets go of the list once every file is `cleared`. Until then it stays, across a relaunch too, and is
    /// tried again after an hour.
    func finishErasing(cleared: Bool) {
        guard cleared else { return noteEraseFailure("a file that holds one could not be changed") }
        if let failure = decisionHistory.finishErasing() { noteEraseFailure(failure) }
    }

    /// Held for an hour, so a disk that refuses is not asked again on every refresh.
    private func noteEraseFailure(_ why: String) {
        lastEraseFailure = now()
        Diagnostics.log("removed sessions could not be erased yet: \(why)")
    }
}
