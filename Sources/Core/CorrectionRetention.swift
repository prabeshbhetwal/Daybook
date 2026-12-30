import Foundation

/// Applies a proven capacity boundary to correction references. It is never
/// called for a reversible removal or merely because an original is missing.
enum CorrectionRetention {
    static func applying(_ retired: [SessionRecord], to state: PersistedState,
                         fields: [SessionStoreCorrectionState], surviving: [SessionRecord])
        -> (state: PersistedState, fields: [SessionStoreCorrectionState]) {
        guard !retired.isEmpty else { return (state, fields) }
        let ids = Set(retired.map(\.id))
        var result = state
        let receipts = state.awayDecisions ?? state.awayDecision.map { [$0] } ?? []
        let heldSources = receipts.flatMap {
            [$0.insertedRecord, $0.expectedCreditRecord, $0.legacyOriginalRecord].compactMap { $0 }
        }.filter { !ids.contains($0.id) }
        let knownSourceIDs = Set((surviving + heldSources).map(\.id))
        let boundary = surviving.map(\.start).min()
        result.awayDecisions = receipts.compactMap { original in
            var receipt = original
            if let inserted = receipt.insertedRecord, ids.contains(inserted.id) { return nil }
            if let legacy = receipt.legacyOriginalRecord, ids.contains(legacy.id) { return nil }
            if let credit = receipt.expectedCreditRecord, ids.contains(credit.id) {
                if receipt.creditedSeconds > 0 || receipt.insertedRecord == nil { return nil }
                receipt.expectedCreditRecord = nil
            }
            // An entirely record-free notice follows this proven retained
            // window, not a separate age timeout. Explicit missing records
            // and temporarily held originals remain recoverable/conflicting.
            if receipt.insertedRecord == nil, receipt.legacyOriginalRecord == nil,
               receipt.expectedCreditRecord == nil, let boundary, receipt.range.end <= boundary {
                let liveAnchor = state.kind != .idle && state.threadID == receipt.threadID
                    && (state.sessionStart == receipt.sessionStart || state.sessionStart == receipt.range.end)
                let savedAnchor = (surviving + heldSources).contains {
                    $0.threadID == receipt.threadID && ($0.start == receipt.sessionStart || $0.start == receipt.range.end)
                }
                let missingFieldAnchor = fields.contains {
                    $0.threadID == receipt.threadID
                        && !$0.archiveRecordIDs.subtracting(ids).isSubset(of: knownSourceIDs)
                }
                if !liveAnchor && !savedAnchor && !missingFieldAnchor { return nil }
            }
            return receipt
        }
        result.awayDecision = result.awayDecisions?.last
        let retainedFields = fields.compactMap { field -> SessionStoreCorrectionState? in
            let remaining = field.archiveRecordIDs.subtracting(ids)
            let originals = field.archiveSnapshot?.fields.filter { !ids.contains($0.recordID) }
            let active = state.kind != .idle && state.threadID == field.threadID
            let hasSurvivor = (surviving + heldSources).contains { $0.threadID == field.threadID }
            guard !remaining.isEmpty || originals?.isEmpty == false || active || hasSurvivor else { return nil }
            let snapshot = field.archiveSnapshot.map {
                SessionArchiveCorrectionSnapshot(threadID: $0.threadID, correction: $0.correction, fields: originals ?? [])
            }
            return SessionStoreCorrectionState(id: field.id, sequence: field.sequence, threadID: field.threadID,
                correction: field.correction, archiveSnapshot: snapshot, originalFields: field.originalFields,
                archiveRecordIDs: remaining, removedRecords: field.removedRecords, addedRecords: field.addedRecords,
                madeAt: field.madeAt, remembered: field.remembered,
                previousThreadID: field.previousThreadID, targetRecordIDs: field.targetRecordIDs,
                removedAt: field.removedAt, clearedCategoryName: field.clearedCategoryName)
        }
        return (result, retainedFields)
    }

    /// What the journal keeps once the removals in `expired` can no longer be undone.
    struct Erasure {
        var fields: [SessionStoreCorrectionState]
        var awayDecisions: [AwayDecisionReceipt]
        /// Records no part of the app can bring back any more.
        var erasedIDs: Set<UUID>
    }

    /// Takes out the removals in `expired` and everything else that still copies their records: an earlier
    /// split or join of the same session holds it whole, and a rename or an away answer holds its name. A
    /// record that is in the archive, or that a newer removal can still bring back, keeps all of its own.
    static func erasing(_ expired: Set<UUID>, fields: [SessionStoreCorrectionState],
                        awayDecisions: [AwayDecisionReceipt], archive: [SessionRecord],
                        activeRecordID: UUID?, activeThreadID: UUID?,
                        synced: [SharingMemory.Cleanup] = []) -> Erasure {
        func records(_ field: SessionStoreCorrectionState) -> [SessionRecord] {
            (field.removedRecords ?? []) + (field.addedRecords ?? [])
        }
        var kept = fields.filter { !expired.contains($0.id) }
        let undoable = kept.filter { $0.restructure == .removal }.flatMap { $0.removedRecords ?? [] }
        var alive = Set((archive + undoable).map(\.id))
        if let activeRecordID { alive.insert(activeRecordID) }
        var aliveThreads = Set((archive + undoable).map(\.threadID))
        if let activeThreadID { aliveThreads.insert(activeThreadID) }

        var gone = fields.filter { expired.contains($0.id) }.flatMap(records)
        var erased = Set(gone.map(\.id)).union(synced.map(\.id)).subtracting(alive)
        while true {
            let touched = kept.filter { field in
                field.restructure != nil && records(field).contains { erased.contains($0.id) }
            }
            guard !touched.isEmpty else { break }
            let ids = Set(touched.map(\.id))
            kept.removeAll { ids.contains($0.id) }
            let more = touched.flatMap(records)
            gone += more
            erased.formUnion(Set(more.map(\.id)).subtracting(alive))
        }
        let removedThreads = synced.compactMap { erased.contains($0.id) ? $0.threadID : nil }
        let erasedThreads = Set(gone.map(\.threadID)).union(removedThreads).subtracting(aliveThreads)

        let remaining = kept.compactMap { field -> SessionStoreCorrectionState? in
            guard field.restructure == nil,
                  !field.archiveRecordIDs.isDisjoint(with: erased) || erasedThreads.contains(field.threadID)
            else { return field }
            guard !erasedThreads.contains(field.threadID) else { return nil }
            let snapshot = field.archiveSnapshot.map { old in
                SessionArchiveCorrectionSnapshot(threadID: old.threadID, correction: old.correction,
                                                 fields: old.fields.filter { !erased.contains($0.recordID) })
            }
            return SessionStoreCorrectionState(id: field.id, sequence: field.sequence, threadID: field.threadID,
                correction: field.correction, archiveSnapshot: snapshot, originalFields: field.originalFields,
                archiveRecordIDs: field.archiveRecordIDs.subtracting(erased), removedRecords: field.removedRecords,
                addedRecords: field.addedRecords, madeAt: field.madeAt, remembered: field.remembered,
                previousThreadID: field.previousThreadID, targetRecordIDs: field.targetRecordIDs,
                removedAt: field.removedAt, clearedCategoryName: field.clearedCategoryName)
        }
        let answers = awayDecisions.compactMap { original -> AwayDecisionReceipt? in
            // A question still waiting for its answer is never dropped.
            guard original.isResolved else { return original }
            var receipt = original
            if erasedThreads.contains(receipt.threadID) { return nil }
            if let inserted = receipt.insertedRecord, erased.contains(inserted.id) { return nil }
            if let legacy = receipt.legacyOriginalRecord, erased.contains(legacy.id) { return nil }
            if let credit = receipt.expectedCreditRecord, erased.contains(credit.id) {
                if receipt.creditedSeconds > 0 || receipt.insertedRecord == nil { return nil }
                receipt.expectedCreditRecord = nil
            }
            return receipt
        }
        return Erasure(fields: remaining, awayDecisions: answers, erasedIDs: erased)
    }
}
