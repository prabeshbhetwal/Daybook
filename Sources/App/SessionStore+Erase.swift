import Foundation

extension SessionStore {
    /// Erases sessions removed longer ago than `SessionStoreCorrectionState.removalUndoPeriod`: their
    /// records, the names other receipts hold, and what was written about them. Runs on each refresh, before
    /// retention, and costs nothing when no session was removed.
    func eraseRemovalsPastUndo() {
        expireSharingRemovals()
        dropExpiredReceipts()
        finishErasing()
    }

    private func dropExpiredReceipts() {
        let removals = engine.removalsPastUndo()
        guard !removals.isEmpty else { return }
        // A change that still owes these records work reads them first.
        let ids = Set(removals.flatMap { ($0.removedRecords ?? []).map(\.id) })
        guard engine.decisionHistory.owedRecordIDs.isDisjoint(with: ids) else { return }
        // The other Mac's copy must not bring one back once the receipt that says so is gone.
        guard sharingMemory.remember(removals: removals, at: now()) else { return }
        guard engine.eraseRemovals(removals) else { return }
        publishCanUndoCorrection(!corrections.isEmpty || engine.canUndoAwayDecision)
    }

    /// Clears every other file of the sessions being erased. They stay listed in the journal until each file
    /// has confirmed it, so one that refuses is asked again, after a relaunch too.
    private func finishErasing() {
        guard engine.decisionHistory.document.erasing != nil, engine.mayErase else { return }
        // One another import took out since can still be undone, and is erased when that runs out.
        let ids = engine.sessionsBeingErased.subtracting(sharingRemovals?.ids ?? [])
        guard engine.decisionHistory.owedRecordIDs.isDisjoint(with: ids) else { return }
        // Each is asked, whatever the one before it said.
        let copies = engine.archive.eraseFromSetAsideCopies(ids)
        let notes = metadataArchive.eraseFromEveryFile(textOf: ids)
        let receipts = dropSharingUndo(naming: ids)
        let awards = ids.isEmpty || earnedAwardArchive.eraseStories(of: ids)
        engine.finishErasing(cleared: copies && notes && receipts && awards)
    }
}
