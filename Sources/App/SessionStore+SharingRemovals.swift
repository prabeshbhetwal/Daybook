import Foundation

/// A cached union of pending, undoable and earlier removals. An older version
/// kept the last batch only on its Undo receipt, so read that as well.
struct SharingRemovals: Equatable {
    let entries: [SharingMemory.Cleanup]
    let ids: Set<UUID>
    let earliest: Date

    init?(_ previous: [SharingMemory.Cleanup], including receipts: [SharingWorkspace.UndoReceipt]) {
        var byID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for receipt in receipts {
            for record in receipt.removed ?? [] {
                byID[record.id] = .init(id: record.id, threadID: record.threadID, removedAt: receipt.appliedAt)
            }
        }
        guard let first = byID.values.map(\.removedAt).min() else { return nil }
        entries = byID.values.sorted { $0.id.uuidString < $1.id.uuidString }
        ids = Set(byID.keys)
        earliest = first
    }
}

extension SessionStore {
    /// Every session removed here that is not in the history now, with the version that was removed.
    var sharingTombstones: [UUID: SharingWorkspace.RemovedSession] {
        var gone = Dictionary(sharingMemory.removed.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for field in engine.decisionHistory.document.fields.sorted(by: { $0.sequence < $1.sequence }) {
            let when = field.removedAt ?? field.madeAt ?? now()
            for record in field.removedRecords ?? [] {
                gone[record.id] = SharingWorkspace.RemovedSession(record, removedAt: when)
            }
            for record in field.addedRecords ?? [] { gone[record.id] = nil }
        }
        for record in engine.archive.records { gone[record.id] = nil }
        return gone
    }

    /// When the person last changed each session, as far as the correction journal still says.
    var sharingEdits: [UUID: Date] {
        var edits: [UUID: Date] = [:]
        for field in engine.decisionHistory.document.fields {
            guard let made = field.madeAt else { continue }
            let ids = (field.addedRecords ?? []).map(\.id)
                + (field.archiveSnapshot?.fields.map(\.recordID).filter { field.targetRecordIDs?.contains($0) ?? true } ?? [])
            for id in ids { edits[id] = max(edits[id] ?? made, made) }
        }
        return edits
    }

    func readSharingRemovals() -> SharingRemovals? {
        let folder = sharingDataDirectory
        let receipts = [try? SharingWorkspaceFiles.loadUndo(from: folder),
                        try? SharingWorkspaceFiles.loadPending(from: folder)?.undo]
        return SharingRemovals(sharingMemory.cleanup, including: receipts.compactMap { $0 })
    }

    /// Lets go of an import's removed sessions, and of its Undo with them, once their time is up.
    func expireSharingRemovals() {
        guard let held = sharingRemovals else { return }
        let cutoff = now().addingTimeInterval(-SessionStoreCorrectionState.removalUndoPeriod)
        guard held.earliest <= cutoff, !hasPendingImport, engine.mayErase else { return }
        let due = held.entries.filter { $0.removedAt <= cutoff }
        let ids = Set(due.map(\.id))
        guard engine.decisionHistory.owedRecordIDs.isDisjoint(with: ids),
              engine.eraseRemovals([], synced: due) else { return }
        publishCanUndoCorrection(!corrections.isEmpty || engine.canUndoAwayDecision)
        // Only retire the current Undo if its own removals are due. The
        // correction journal has durably taken over cleanup at this point.
        do {
            if let undo = try SharingWorkspaceFiles.loadUndo(from: sharingDataDirectory),
               undo.removed?.contains(where: { ids.contains($0.id) }) == true {
                try SharingWorkspaceFiles.saveUndo(nil, to: sharingDataDirectory)
            }
        } catch {
            Diagnostics.log("an import's removed sessions could not be erased yet: \(error)")
            return
        }
        guard sharingMemory.finishCleanup(ids) else { return }
        sharingRemovals = SharingRemovals(sharingMemory.cleanup, including: [])
    }

    /// Takes erased sessions out of the import receipts: the last import's Undo, which could no longer be
    /// applied, goes whole, and a receipt that was set aside keeps the rest of what it holds. Returns whether
    /// no receipt names them now.
    func dropSharingUndo(naming erased: Set<UUID>) -> Bool {
        guard !erased.isEmpty else { return true }
        let folder = sharingDataDirectory
        // An import that has not finished keeps its receipt whole until it does.
        if hasPendingImport {
            let pending = try? SharingWorkspaceFiles.loadPending(from: folder)
            guard let pending, pending.without(erased) == pending else { return false }
        }
        do {
            if let undo = try SharingWorkspaceFiles.loadUndo(from: folder), undo.without(erased) != undo {
                try SharingWorkspaceFiles.saveUndo(nil, to: folder)
                sharingRemovals = readSharingRemovals()
            }
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
            where name.hasPrefix(SharingWorkspaceFiles.setAsideReceiptPrefix) {
                let file = folder.appendingPathComponent(name)
                let data = try Data(contentsOf: file)
                if let pending = try? JSONDecoder().decode(SharingWorkspace.PendingImport.self, from: data) {
                    let kept = pending.without(erased)
                    if kept != pending { try JSONEncoder().encode(kept).write(to: file, options: .atomic) }
                } else if let undo = try? JSONDecoder().decode(SharingWorkspace.UndoReceipt.self, from: data) {
                    let kept = undo.without(erased)
                    if kept != undo { try JSONEncoder().encode(kept).write(to: file, options: .atomic) }
                }
            }
            return true
        } catch {
            Diagnostics.log("an import receipt still names an erased session: \(error)")
            return false
        }
    }
}

extension SharingWorkspace.UndoReceipt {
    func without(_ ids: Set<UUID>) -> SharingWorkspace.UndoReceipt {
        var kept = self
        // The two lists are read side by side, so a pair goes together.
        let pairs = zip(replaced, incomingReplacements).filter { !ids.contains($0.id) && !ids.contains($1.id) }
        kept.added = added.filter { !ids.contains($0.id) }
        kept.replaced = pairs.map(\.0)
        kept.incomingReplacements = pairs.map(\.1)
        kept.notes = notes.filter { !ids.contains($0.recordID) }
        kept.notesBefore = notesBefore.filter { !ids.contains($0.key) }
        kept.removed = removed?.filter { !ids.contains($0.id) }
        return kept
    }
}

extension SharingWorkspace.PendingImport {
    func without(_ ids: Set<UUID>) -> SharingWorkspace.PendingImport {
        var kept = self
        kept.removing = removing.filter { !ids.contains($0.id) }
        kept.adding = adding.filter { !ids.contains($0.id) }
        kept.notes = notes.filter { !ids.contains($0.recordID) }
        kept.notesBefore = notesBefore.filter { !ids.contains($0.key) }
        kept.undo = undo.without(ids)
        return kept
    }
}
