import Foundation

extension SessionStore {
    /// Erases sessions removed longer ago than `SessionStoreCorrectionState.removalUndoPeriod`: their
    /// records, the names other receipts hold, and what was written about them. Runs on each refresh, before
    /// retention, and costs nothing when no session was removed.
    func eraseRemovalsPastUndo() {
        expireSharingRemovals()
        let removals = engine.removalsPastUndo()
        guard !removals.isEmpty else { return }
        // A change that still owes these records work reads them first.
        let ids = Set(removals.flatMap { ($0.removedRecords ?? []).map(\.id) })
        guard engine.decisionHistory.owedRecordIDs.isDisjoint(with: ids) else { return }
        // The other Mac's copy must not bring one back once the receipt that says so is gone.
        guard sharingMemory.remember(removals: removals, at: now()) else { return }
        guard let erased = engine.eraseRemovals(removals) else { return }
        metadataArchive.eraseText(of: erased)
        dropSharingUndo(naming: erased)
        publishCanUndoCorrection(!corrections.isEmpty || engine.canUndoAwayDecision)
    }
}
