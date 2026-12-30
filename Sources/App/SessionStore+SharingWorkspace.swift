import Foundation

/// Store boundary for opt-in personal sync and team summaries. Views never
/// read the archive; they ask these methods, and nothing is written until the
/// person confirms a preview.
extension SessionStore {
    var sharingDataDirectory: URL { engine.archive.dataDirectoryURL }

    func sharingSettings() -> (SharingWorkspace.Settings?, String?) {
        switch SharingWorkspaceFiles.loadSettings(from: sharingDataDirectory) {
        case .missing:
            let fresh = SharingWorkspace.Settings.fresh()
            if let failure = saveSharingSettings(fresh) { return (nil, failure) }
            return (fresh, nil)
        case .loaded(var settings):
            var changed = settings.belongToThisMac()
            if let data = settings.personalFolderBookmark,
               let resolved = DataBackup.resolveBookmark(data), let refreshed = resolved.refreshedData {
                settings.personalFolderBookmark = refreshed
                settings.personalFolderPath = resolved.url.path
                changed = true
            }
            if let data = settings.teamFolderBookmark,
               let resolved = DataBackup.resolveBookmark(data), let refreshed = resolved.refreshedData {
                settings.teamFolderBookmark = refreshed
                settings.teamFolderPath = resolved.url.path
                changed = true
            }
            if changed, let failure = saveSharingSettings(settings) { return (nil, failure) }
            return (settings, nil)
        case .failed(let message):
            return (nil, message)
        }
    }

    func saveSharingSettings(_ settings: SharingWorkspace.Settings) -> String? {
        do {
            try SharingWorkspaceFiles.saveSettings(settings, to: sharingDataDirectory)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func chooseSharingFolder(_ url: URL, personal: Bool) -> String? {
        let loaded = sharingSettings()
        guard var settings = loaded.0 else { return loaded.1 }
        if !personal, settings.hasPublishedTeamShare == true, url.path != settings.teamFolderPath {
            return "Withdraw the existing team summary before changing the shared folder."
        }
        let other = personal
            ? SharingWorkspaceFiles.resolvedFolder(bookmark: settings.teamFolderBookmark, path: settings.teamFolderPath)
            : SharingWorkspaceFiles.resolvedFolder(bookmark: settings.personalFolderBookmark, path: settings.personalFolderPath)
        if let problem = SharingWorkspaceFiles.validateChosenFolder(url, personal: personal,
                                                                    dataDirectory: sharingDataDirectory, otherFolder: other) {
            return problem.localizedDescription
        }
        let bookmark = try? DataBackup.createBookmark(for: url)
        if personal {
            settings.personalFolderBookmark = bookmark
            settings.personalFolderPath = url.path
        } else {
            settings.teamFolderBookmark = bookmark
            settings.teamFolderPath = url.path
        }
        return saveSharingSettings(settings)
    }

    func setTeamDisplayName(_ name: String) -> String? {
        let loaded = sharingSettings()
        guard var settings = loaded.0 else { return loaded.1 }
        settings.teamDisplayName = SharingWorkspace.clipped(
            name.trimmingCharacters(in: .whitespacesAndNewlines),
            SharingWorkspace.maxDisplayNameLength)
        return saveSharingSettings(settings)
    }

    func completedSharingRecords() -> [SessionRecord] {
        engine.archive.records.filter { $0.end >= $0.start }
    }

    func sharingNotes() -> [UUID: String] {
        var notes: [UUID: String] = [:]
        for record in engine.archive.records {
            if let text = metadataArchive.metadata(for: record.id)?.note, !text.isEmpty {
                notes[record.id] = text
            }
        }
        return notes
    }

    /// Sending replaces this Mac's last complete copy. A preview made from a
    /// salvaged subset can still match that subset perfectly at confirmation.
    private func personalExportFailure(includeNotes: Bool) -> String? {
        if let failure = recoverSharingIfNeeded() { return failure }
        if engine.archive.isHistoryIncomplete {
            return "History is incomplete. Check Recovery in Settings › Privacy & Data before replacing your last send."
        }
        if includeNotes, metadataArchive.isReadOnly {
            return "Notes could not be read in full. Reopen Daybook and check your notes before sending them."
        }
        if includeNotes, metadataArchive.hasUnsettledJournal {
            return "Some notes may be missing. Check Recovery in Settings › Privacy & Data before sending them."
        }
        if sharingMemory.isReadOnly {
            return "Sync decisions could not be read. Reopen Daybook before replacing your last send."
        }
        return nil
    }

    func previewPersonalExport(includeNotes: Bool) -> (SharingWorkspace.PersonalExportPreview?, String?) {
        if let failure = personalExportFailure(includeNotes: includeNotes) { return (nil, failure) }
        let loaded = sharingSettings()
        guard var settings = loaded.0 else { return (nil, loaded.1) }
        guard let folder = SharingWorkspaceFiles.resolvedFolder(bookmark: settings.personalFolderBookmark,
                                                                path: settings.personalFolderPath) else {
            return (nil, "Choose a personal sync folder first.")
        }
        if let failure = revalidateSharingFolders(settings) { return (nil, failure) }
        guard let identity = SharingWorkspaceFiles.folderIdentity(folder) else {
            return (nil, "The private folder could not be verified. Choose it again.")
        }
        // Two Macs that share one identity would write over each other, so this one takes its own.
        if SharingWorkspaceFiles.belongsToAnotherMac(settings.personalWriterID, chosenFolder: folder) {
            settings.personalWriterID = UUID()
            if let failure = saveSharingSettings(settings) { return (nil, failure) }
        }
        let preview = SharingWorkspace.personalExportPreview(
            records: completedSharingRecords(),
            notes: sharingNotes(),
            writerID: settings.personalWriterID,
            exportedAt: now(),
            includeNotes: includeNotes,
            destinationPath: folder.path,
            destinationIdentity: identity,
            edits: sharingEdits,
            removed: Array(sharingTombstones.values),
            machine: settings.machine)
        return (preview, nil)
    }

    func sendPersonalSync(_ preview: SharingWorkspace.PersonalExportPreview) -> String? {
        var left: [String] = []
        return sendPersonalSync(preview, leaving: &left)
    }

    /// The same. `left` names the files of earlier sends that could not be removed after this one went out.
    func sendPersonalSync(_ preview: SharingWorkspace.PersonalExportPreview, leaving left: inout [String]) -> String? {
        if let failure = personalExportFailure(includeNotes: preview.includeNotes) { return failure }
        let loaded = sharingSettings()
        guard let settings = loaded.0 else { return loaded.1 }
        guard let folder = SharingWorkspaceFiles.resolvedFolder(bookmark: settings.personalFolderBookmark,
                                                                path: settings.personalFolderPath) else {
            return "Choose a personal sync folder first."
        }
        if let failure = revalidateSharingFolders(settings) { return failure }
        guard preview.destinationIdentity == SharingWorkspaceFiles.folderIdentity(folder),
              preview.destinationPath == folder.path else {
            return "The personal folder changed. Preview the export again before sending."
        }
        guard preview.canSend else {
            return preview.warnings.first ?? preview.excluded.first ?? "Nothing is ready to send."
        }
        let current = SharingWorkspace.personalExportPreview(
            records: completedSharingRecords(),
            notes: sharingNotes(),
            writerID: settings.personalWriterID,
            exportedAt: preview.payload.exportedAt,
            includeNotes: preview.includeNotes,
            destinationPath: folder.path,
            destinationIdentity: preview.destinationIdentity,
            edits: sharingEdits,
            removed: Array(sharingTombstones.values),
            machine: settings.machine)
        guard current.payload.sessions == preview.payload.sessions,
              current.payload.notes == preview.payload.notes,
              current.payload.removed == preview.payload.removed,
              current.payload.writerID == preview.payload.writerID else {
            return "History or notes changed after this preview. Preview the export again."
        }
        guard current.payload.categories == preview.payload.categories else {
            return "A category changed after this preview. Preview the export again."
        }
        do {
            left = try SharingWorkspaceFiles.writePersonal(preview.payload, chosenFolder: folder, expectedIdentity: preview.destinationIdentity)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func readPersonalImportFiles() -> (SharingWorkspaceFiles.Found<SharingWorkspace.PersonalPayload>?, String?) {
        let loaded = sharingSettings()
        guard let settings = loaded.0 else { return (nil, loaded.1) }
        guard let folder = SharingWorkspaceFiles.resolvedFolder(bookmark: settings.personalFolderBookmark,
                                                                path: settings.personalFolderPath) else {
            return (nil, "Choose a personal sync folder first.")
        }
        if let failure = revalidateSharingFolders(settings) { return (nil, failure) }
        do {
            let files = try SharingWorkspaceFiles.readPersonalFiles(chosenFolder: folder,
                                                                    excludingWriter: settings.personalWriterID)
            if files.files.isEmpty {
                return (nil, "No other Mac’s personal sync file is in that folder yet.")
            }
            return (files, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    func previewPersonalImport(includeNotes: Bool) -> (SharingWorkspace.ImportPreview?, String?) {
        let files = readPersonalImportFiles()
        guard let found = files.0 else { return (nil, files.1) }
        return (previewPersonalImport(payloads: found.files, includeNotes: includeNotes, skippedFiles: found.skipped), nil)
    }

    func previewPersonalImport(payloads: [(file: String, payload: SharingWorkspace.PersonalPayload)],
                               includeNotes: Bool, skippedFiles: [String] = []) -> SharingWorkspace.ImportPreview {
        SharingWorkspace.previewPersonalImport(
            localRecords: engine.archive.records,
            localNotes: sharingNotes(),
            payloads: payloads,
            archiveRevision: engine.archive.revision,
            metadataRevision: metadataArchive.revision,
            includeNotes: includeNotes,
            edits: sharingEdits,
            removedHere: sharingTombstones,
            settled: sharingMemory.settled,
            runningThread: engine.state == .idle ? nil : engine.activeThreadID,
            nextSteps: Set(engine.archive.records.map(\.id).filter { id in
                guard let details = metadataArchive.metadata(for: id) else { return false }
                return details.hasUnreadableNextStep || details.nextStep?.dismissed == false
            }),
            skippedFiles: skippedFiles)
    }

    /// Why `preview` can no longer be applied as it is; nil while history and notes are as they were.
    func whyStale(_ preview: SharingWorkspace.ImportPreview) -> String? {
        // Continuing a session changes neither until it ends, and its earlier stretches are part of it.
        if engine.state != .idle, let continued = preview.items.first(where: {
            $0.kind == .removeLocal && $0.choice != .skip && $0.local?.threadID == engine.activeThreadID
        }) {
            return "“\(continued.local?.name ?? "")” is running again, so it stays. Look for updates again."
        }
        // An accepted rule replaces the one it was shown against, and no other.
        if let changed = preview.focusRules.first(where: {
            $0.isAccepted && SharingWorkspace.FocusRule(WorkTypeCatalog.shared.definition(for: WorkType(rawValue: $0.id))) != $0.here
        }) {
            return "Whether \(changed.name) counts as focus changed after this preview. Look for updates again."
        }
        return SharingWorkspace.previewStillCurrent(preview,
                                             records: engine.archive.records,
                                             notes: sharingNotes(),
                                             archiveRevision: engine.archive.revision,
                                             metadataRevision: metadataArchive.revision)
    }

    /// Remembers every disagreement this preview answered without taking the folder's version, so the same
    /// two versions are not asked about again.
    @discardableResult
    func settleConflicts(in preview: SharingWorkspace.ImportPreview) -> Bool {
        sharingMemory.settle(conflictsKept(in: preview))
    }

    private func conflictsKept(in preview: SharingWorkspace.ImportPreview) -> [String] {
        preview.items.compactMap { item in
            guard item.kind == .conflict, item.choice == .keepLocal || item.choice == .keepBoth,
                  let local = item.local, let incoming = item.incoming else { return nil }
            return SharingWorkspace.disagreement(local, incoming)
        }
    }

    /// Adds the categories the sessions now here use and this Mac did not have, under the names and settings
    /// they have on the Mac that sent them.
    private func addSharedCategories(_ categories: [SharingWorkspace.PersonalCategory], usedBy records: [SessionRecord]) {
        let used = Set(records.map(\.workType.rawValue))
        let wanted = categories.filter { used.contains($0.id) }
        guard !wanted.isEmpty else { return }
        var all = engine.store.workTypeDefinitions
        for category in wanted where !all.contains(where: { $0.id == category.id }) {
            all.append(category.definition(among: WorkTypeCatalog.shared.allDefinitions + all))
        }
        engine.store.workTypeDefinitions = all
    }

    /// Gives the categories whose other rule was accepted that rule, for the days before today too.
    private func takeFocusRules(_ offers: [SharingWorkspace.FocusRuleOffer]) {
        let accepted = offers.filter(\.isAccepted)
        guard !accepted.isEmpty else { return }
        var all = engine.store.workTypeDefinitions
        for offer in accepted {
            let shipped = WorkTypeCatalog.builtInDefinitions.first { $0.id == offer.id }
            if let index = all.firstIndex(where: { $0.id == offer.id }) {
                all[index] = offer.category.givingFocusRule(to: all[index])
                // A built-in category back as it shipped is not an edited one.
                if all[index] == shipped { all.remove(at: index) }
            } else if let shipped {
                all.append(offer.category.givingFocusRule(to: shipped))
            }
        }
        engine.store.workTypeDefinitions = all
    }

    func applyPersonalImport(_ preview: SharingWorkspace.ImportPreview) -> String? {
        if let failure = recoverSharingIfNeeded() { return failure }
        if let stale = whyStale(preview) { return stale }
        switch SharingWorkspace.applyPlan(preview: preview, localRecords: engine.archive.records,
                                          localNotes: sharingNotes(), now: now()) {
        case .failure(let error):
            return error.localizedDescription
        case .success(let plan):
            if engine.archive.isReadOnly {
                return "Session history is read-only right now. Nothing was imported."
            }
            if metadataArchive.isReadOnly {
                return "Session notes are read-only right now. Nothing was imported."
            }
            let removing = plan.removing
            let adding = plan.replacements + plan.adding
            if let failure = engine.archive.validateEdit(removing: removing, adding: adding) {
                return failure
            }
            for record in plan.adding {
                guard metadataArchive.metadata(for: record.id) == nil, noteDraft(for: record.id).isEmpty,
                      engine.activeRecordID != record.id else {
                    return "“\(record.name)” was removed on this Mac and Undo still keeps its details. Untick it, or bring it back with Undo instead. Nothing was imported."
                }
            }
            for change in plan.undo.notes {
                guard noteDraft(for: change.recordID).isEmpty,
                      metadataArchive.metadata(for: change.recordID)?.note == change.previous else {
                    return "A note has changed. Save it and preview again."
                }
            }
            // Before the sessions, so no total counts them under a category it does not know.
            addSharedCategories(preview.newCategories, usedBy: engine.archive.records + adding)
            let decisions = conflictsKept(in: preview)
            if !removing.isEmpty || !adding.isEmpty || !plan.notes.isEmpty {
                var undo = plan.undo
                let known = sharingMemory.settled
                let newKeys = decisions.filter { !known.contains($0) }
                if !newKeys.isEmpty { undo.settledConflicts = newKeys }
                let returning = Set(undo.added.map(\.id))
                let prior = sharingMemory.removed.filter { returning.contains($0.id) }
                if !prior.isEmpty { undo.priorRemovals = prior }
                if let failure = performSharingChange(SharingWorkspace.PendingImport(
                    removing: removing, adding: adding, notes: plan.notes, notesBefore: plan.notesBefore,
                    undo: undo, archiveApplied: false, notesApplied: false)) {
                    return failure
                }
            } else if !sharingMemory.settle(decisions) {
                return "Your sync choices could not be saved. Check folder access and free space, then try again."
            }
            takeFocusRules(preview.focusRules)
            refresh()
            return nil
        }
    }

    func undoPersonalImport() -> String? {
        if let failure = recoverSharingIfNeeded() { return failure }
        let undo: SharingWorkspace.UndoReceipt
        do {
            guard let receipt = try SharingWorkspaceFiles.loadUndo(from: sharingDataDirectory) else {
                return "There is no import to undo."
            }
            undo = receipt
        } catch {
            return error.localizedDescription
        }
        let current = Dictionary(engine.archive.records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard current.count == engine.archive.records.count,
              undo.replaced.count == undo.incomingReplacements.count else {
            return "The session identities do not match the receipt. Undo was cancelled."
        }
        var removing: [SessionRecord] = []
        var adding: [SessionRecord] = []

        for session in undo.added {
            guard let record = current[session.id] else {
                return "An imported session is no longer on this Mac, so this import cannot be undone."
            }
            guard record == session else {
                return "A session imported earlier has changed, so this import cannot be undone."
            }
            var metadata = metadataArchive.metadata(for: session.id)
            let note = metadata?.note
            metadata?.note = nil
            guard metadata?.isEmpty != false, noteDraft(for: session.id).isEmpty else {
                return "This imported session now has local details. Undo would remove them."
            }
            let expected = undo.notes.first(where: { $0.recordID == session.id })?.applied
            if note != expected {
                return "A note was added or changed after the import, so this import cannot be undone."
            }
            removing.append(record)
        }
        for (old, incoming) in zip(undo.replaced, undo.incomingReplacements) {
            guard let record = current[incoming.id] else {
                return "A replaced session is no longer on this Mac, so this import cannot be undone."
            }
            guard record == incoming else {
                return "A replaced session has changed, so this import cannot be undone."
            }
            removing.append(record)
            adding.append(old)
        }
        for session in undo.removed ?? [] {
            guard current[session.id] == nil else {
                return "A session this import removed is back on this Mac, so this import cannot be undone."
            }
            adding.append(session)
        }
        for note in undo.notes {
            let currentNote = metadataArchive.metadata(for: note.recordID)?.note
            if currentNote != note.applied || !noteDraft(for: note.recordID).isEmpty {
                return "A note changed after the import, so this import cannot be undone."
            }
        }
        if let failure = engine.archive.validateEdit(removing: removing, adding: adding) {
            return failure
        }
        return performSharingChange(SharingWorkspace.PendingImport(
            removing: removing, adding: adding, notes: [], notesBefore: [:], undo: undo,
            archiveApplied: false, notesApplied: false, isUndo: true))
    }

    func previewTeamShare(includeCategories: Bool) -> (SharingWorkspace.TeamSharePreview?, String?) {
        let loaded = sharingSettings()
        guard let settings = loaded.0 else { return (nil, loaded.1) }
        let name = settings.teamDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return (nil, "Enter the name teammates should see.") }
        guard let folder = SharingWorkspaceFiles.resolvedFolder(bookmark: settings.teamFolderBookmark,
                                                                path: settings.teamFolderPath) else {
            return (nil, "Choose a team folder first.")
        }
        if let failure = revalidateSharingFolders(settings) { return (nil, failure) }
        let payload = SharingWorkspace.teamPayload(records: completedSharingRecords(),
                                                   displayName: name,
                                                   calendar: periodCalendar,
                                                   exportedAt: now(),
                                                   includeCategories: includeCategories)
        if let problem = SharingWorkspace.validateTeam(payload) { return (nil, problem) }
        if SharingWorkspace.teamPayloadContainsPrivateFields(payload) {
            return (nil, "The team summary still contained personal fields, so nothing was prepared.")
        }
        guard let identity = SharingWorkspaceFiles.folderIdentity(folder) else {
            return (nil, "The team folder could not be verified. Choose it again.")
        }
        return (SharingWorkspace.TeamSharePreview(destinationPath: folder.path,
                                                  destinationIdentity: identity,
                                                  displayName: name,
                                                  includeCategories: includeCategories,
                                                  payload: payload), nil)
    }

    func sendTeamShare(_ preview: SharingWorkspace.TeamSharePreview) -> String? {
        let loaded = sharingSettings()
        guard let settings = loaded.0 else { return loaded.1 }
        guard let folder = SharingWorkspaceFiles.resolvedFolder(bookmark: settings.teamFolderBookmark,
                                                                path: settings.teamFolderPath) else {
            return "Choose a team folder first."
        }
        if let failure = revalidateSharingFolders(settings) { return failure }
        let name = settings.teamDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard preview.displayName == name else {
            return "The display name changed. Preview the summary again before sharing."
        }
        guard preview.destinationIdentity == SharingWorkspaceFiles.folderIdentity(folder),
              preview.destinationPath == folder.path else {
            return "The team folder changed. Preview the summary again before sharing."
        }
        let current = SharingWorkspace.teamPayload(records: completedSharingRecords(),
                                                   displayName: name,
                                                   calendar: periodCalendar,
                                                   exportedAt: preview.payload.exportedAt,
                                                   includeCategories: preview.includeCategories)
        guard current.days == preview.payload.days, current.includeCategories == preview.payload.includeCategories else {
            return "History changed after this preview. Preview the summary again."
        }
        do {
            var marked = settings
            marked.hasPublishedTeamShare = true
            if let failure = saveSharingSettings(marked) { return failure }
            do {
                try SharingWorkspaceFiles.writeTeam(preview.payload, shareKey: settings.teamShareKey, chosenFolder: folder, expectedIdentity: preview.destinationIdentity)
            } catch {
                if let failure = saveSharingSettings(settings) { return failure }
                throw error
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// What was read, with what to say about any file that was not.
    func teamContributions() -> ([(file: String, payload: SharingWorkspace.TeamPayload)], String?) {
        let loaded = sharingSettings()
        guard let settings = loaded.0 else { return ([], loaded.1) }
        guard let folder = SharingWorkspaceFiles.resolvedFolder(bookmark: settings.teamFolderBookmark,
                                                                path: settings.teamFolderPath) else {
            return ([], "Choose a team folder first.")
        }
        if let failure = revalidateSharingFolders(settings) { return ([], failure) }
        do {
            let found = try SharingWorkspaceFiles.readTeamFiles(chosenFolder: folder)
            return (found.files, found.skipped.isEmpty ? nil : found.skipped.joined(separator: " "))
        } catch {
            return ([], error.localizedDescription)
        }
    }

    func withdrawTeamShare() -> String? {
        let loaded = sharingSettings()
        guard let settings = loaded.0 else { return loaded.1 }
        guard let folder = SharingWorkspaceFiles.resolvedFolder(bookmark: settings.teamFolderBookmark,
                                                                path: settings.teamFolderPath) else {
            return "Choose a team folder first."
        }
        if let problem = SharingWorkspaceFiles.validateChosenFolder(folder, personal: false,
                                                                    dataDirectory: sharingDataDirectory, otherFolder: nil) {
            return problem.localizedDescription
        }
        do {
            try SharingWorkspaceFiles.withdrawTeamShare(shareKey: settings.teamShareKey, chosenFolder: folder)
            var withdrawn = settings
            withdrawn.hasPublishedTeamShare = false
            return saveSharingSettings(withdrawn)
        } catch {
            return error.localizedDescription
        }
    }

    func disconnectTeamFolder() -> String? {
        let loaded = sharingSettings()
        guard var settings = loaded.0 else { return loaded.1 }
        settings.teamFolderBookmark = nil
        settings.teamFolderPath = nil
        settings.hasPublishedTeamShare = false
        settings.teamShareKey = UUID()
        return saveSharingSettings(settings)
    }

    func setAsideInterruptedImport() -> String? {
        guard hasPendingImport else { return "There is no interrupted import to set aside." }
        do {
            try SharingWorkspaceFiles.setAsideRecovery(in: sharingDataDirectory)
            sharingRemovals = readSharingRemovals()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    enum PersonalImportState: Equatable {
        case idle
        case undoAvailable
        case interrupted(String)
    }

    var hasPendingImport: Bool {
        FileManager.default.fileExists(atPath: SharingWorkspaceFiles.pendingURL(in: sharingDataDirectory).path)
    }

    /// Inspect receipts without replaying the transaction. A pending change
    /// takes precedence over any previous undo receipt, even if unreadable.
    func personalImportState(after failure: String?) -> PersonalImportState {
        if hasPendingImport {
            return .interrupted(failure ?? "An interrupted import needs recovery before syncing again.")
        }
        guard (try? SharingWorkspaceFiles.loadUndo(from: sharingDataDirectory)) != nil else { return .idle }
        return .undoAvailable
    }

    func revalidateSharingFolders(_ settings: SharingWorkspace.Settings) -> String? {
        let personal = SharingWorkspaceFiles.resolvedFolder(bookmark: settings.personalFolderBookmark,
                                                            path: settings.personalFolderPath)
        let team = SharingWorkspaceFiles.resolvedFolder(bookmark: settings.teamFolderBookmark,
                                                        path: settings.teamFolderPath)
        do {
            try SharingWorkspaceFiles.revalidateDestinations(personal: personal, team: team,
                                                             dataDirectory: sharingDataDirectory)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The intent is persisted before either archive changes. A relaunch may
    /// replay only the exact transaction whose before or after images match.
    private func performSharingChange(_ pending: SharingWorkspace.PendingImport) -> String? {
        guard !metadataArchive.isReadOnly, !engine.archive.isReadOnly else {
            return "History or notes are read-only. The changes were not applied."
        }
        guard !sharingMemory.isReadOnly else {
            return "Sync decisions could not be read. Reopen Daybook before importing."
        }
        do {
            let size = try JSONEncoder().encode(pending.undo).count
            guard size <= SharingWorkspace.maxUndoBytes else { throw SharingWorkspaceError.importTooLarge }
            try SharingWorkspaceFiles.savePending(pending, to: sharingDataDirectory)
            // Set before the sessions go, so nothing kept about them is let go of with them.
            sharingRemovals = SharingRemovals(sharingRemovals?.entries ?? [], including: [pending.undo])
            if let failure = engine.archive.edit(removing: pending.removing, adding: pending.adding) {
                try SharingWorkspaceFiles.savePending(nil, to: sharingDataDirectory)
                sharingRemovals = readSharingRemovals()
                return failure
            }
            refresh()
            return finishSharingChange(pending)
        } catch {
            return error.localizedDescription
        }
    }

    private func finishSharingChange(_ pending: SharingWorkspace.PendingImport) -> String? {
        let undoing = pending.isUndo == true
        for change in pending.undo.notes where !noteDraft(for: change.recordID).isEmpty {
            return "Save or discard the open note before completing sync."
        }
        if case .failed(let message) = metadataArchive.applySyncNotes(pending.undo.notes, reversing: undoing) {
            return message
        }
        do {
            // Until all three writes succeed, a relaunch can replay this
            // exact forward or reverse change from the pending receipt.
            guard sharingMemory.apply(pending.undo, reversing: undoing, cleanup: sharingRemovals?.entries ?? []) else {
                return "Sync decisions could not be saved. Check free space and folder access, then reopen Sync and Sharing to retry."
            }
            try SharingWorkspaceFiles.saveUndo(undoing ? nil : pending.undo, to: sharingDataDirectory)
            try SharingWorkspaceFiles.savePending(nil, to: sharingDataDirectory)
            sharingRemovals = SharingRemovals(sharingMemory.cleanup, including: [])
            refresh()
            return nil
        } catch {
            return "The copy is on disk. Reopen Sync and Sharing to finish saving the receipt."
        }
    }

    @discardableResult func recoverSharingIfNeeded() -> String? {
        do {
            guard let pending = try SharingWorkspaceFiles.loadPending(from: sharingDataDirectory) else { return nil }
            // Recovery decides from which records are present. A history that
            // could not be read, read only in part, or still has unresolved
            // set-aside copies is missing records it cannot vouch for: an empty
            // removal list would match it and the receipt would be deleted, or
            // the import's notes finished or reversed, on no evidence. The
            // receipt waits for a whole history.
            if engine.archive.isHistoryIncomplete {
                if engine.archive.hasSetAsideCopies {
                    return "Session history has a set-aside recovery copy, so the interrupted sync was kept as it is. "
                        + "Check Recovery in Settings › Privacy & Data before finishing sync."
                }
                return "Session history couldn't be read in full, so the interrupted sync was kept as it is. "
                    + "Reopen Daybook to finish it."
            }
            let touched = Set((pending.adding + pending.removing).map(\.id))
            let present = engine.archive.records.filter { touched.contains($0.id) }
            func matches(_ records: [SessionRecord]) -> Bool {
                guard present.count == records.count else { return false }
                let indexed = Dictionary(grouping: present, by: \.id)
                return indexed.count == records.count && records.allSatisfy { indexed[$0.id] == [$0] }
            }
            if matches(pending.adding) { return finishSharingChange(pending) }
            if matches(pending.removing) {
                try SharingWorkspaceFiles.savePending(nil, to: sharingDataDirectory)
                sharingRemovals = readSharingRemovals()
                return nil
            }
            return "Sessions changed during sync. The pending receipt was preserved. Review your local history before syncing again."
        } catch {
            return "The pending receipt cannot be read. Sync is paused to protect your changes."
        }
    }
}
