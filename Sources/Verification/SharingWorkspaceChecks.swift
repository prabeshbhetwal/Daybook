import Foundation

/// Opt-in personal sync and team summaries: preview before write, no
/// destructive overwrite, bounded untrusted files, and team exports that
/// leave notes, app use and identifiers behind.
enum SharingWorkspaceChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Personal export and import wait for a preview, and notes stay off unless included",
         personalRoundTripNeedsConfirm),
        ("A matching session is skipped, a later interval can be added, a conflict keeps this Mac, and undo restores an import",
         dedupConflictAndUndo),
        ("Team summaries omit notes, app use, names, identifiers and unapproved category names, and withdrawing removes only this Mac’s file",
         teamSharePrivacyAndWithdraw),
        ("Oversized, escaped, overlapping and symlinked paths are refused",
         boundsPathsAndSeparation),
        ("Choosing a folder does not send, and a team file cannot be read as personal sync",
         noSilentWritesAndFormatSplit),
        ("Undo refuses a later note, a stale preview cannot apply, and skipped notes stay out",
         undoNotesStalePreviewAndBoundNotes),
        ("Disagreeing folder copies, overlapping incoming sessions, corrupt settings and a replaced team folder are refused",
         incomingDisagreementSettingsAndWithdraw),
        ("Identical sessions can receive one opted-in note without duplicating history, and undo preserves the session",
         notesForExistingSessions),
        ("Interrupted sync can be set aside without deleting receipts, and disconnect rotates the team key", recoveryAndDisconnect),
        ("Import and undo report one attempt and recover on the next action without a stale preview",
         sheetRecoveryAfterWriteFailure),
        ("A blocked recovery hides Undo and export confirmation, then restores Undo in the same sheet",
         sheetRecoveryDuringExport),
        ("Team rest is only breaks, continued work counts once, and a non-focus category is not rest",
         teamTotalsMatchHistory),
    ]

    private static func personalRoundTripNeedsConfirm() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let macA = makeMac(records: [session(name: "Draft plan", detectedApp: "com.apple.dt.Xcode")],
                                     notes: [:]) else {
                return ["could not make Mac A"]
            }
            defer { macA.cleanup() }
            let personal = folder("personal-a")
            expect(macA.store.chooseSharingFolder(personal, personal: true) == nil,
                   "choosing a personal folder should succeed", &problems)
            let beforeSend = (try? FileManager.default.contentsOfDirectory(atPath: personal.path)) ?? []
            expect(beforeSend.isEmpty, "choosing a folder must not write files, got \(beforeSend)", &problems)

            let export = macA.store.previewPersonalExport(includeNotes: false)
            expect(export.1 == nil && export.0 != nil, "export preview should succeed", &problems)
            expect(((try? FileManager.default.contentsOfDirectory(atPath: personal.path)) ?? []).isEmpty,
                   "export preview must not write", &problems)
            guard let exportPreview = export.0 else { return problems + ["export preview missing"] }
            expect(exportPreview.payload.notes.isEmpty, "notes stay off unless included", &problems)
            if let failure = macA.store.sendPersonalSync(exportPreview) { problems.append("confirmed send should write. \(failure)") }

            guard let macB = makeMac(records: [], notes: [:]) else { return problems + ["could not make Mac B"] }
            defer { macB.cleanup() }
            expect(macB.store.chooseSharingFolder(personal, personal: true) == nil,
                   "Mac B should open the same personal folder", &problems)
            let preview = macB.store.previewPersonalImport(includeNotes: false)
            expect(preview.1 == nil, "preview should succeed, got \(String(describing: preview.1))", &problems)
            expect(macB.store.engine.archive.records.isEmpty, "preview must not import", &problems)
            guard let plan = preview.0 else { return problems + ["preview missing"] }
            expect(plan.items.contains { $0.kind == .add && $0.incoming?.name == "Draft plan" },
                   "preview should list the new session", &problems)
            expect(macB.store.applyPersonalImport(plan) == nil, "confirmed import should apply", &problems)
            expect(macB.store.engine.archive.records.contains { $0.name == "Draft plan" },
                   "imported session should be on Mac B", &problems)
            expect(macB.store.engine.archive.records.allSatisfy { $0.detectedApp == nil },
                   "personal import must not carry app use", &problems)
            return problems
        }
    }

    private static func dedupConflictAndUndo() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let sharedID = UUID()
            let local = session(id: sharedID, name: "Local title", detectedApp: "com.apple.dt.Xcode")
            let incomingSame = SharingWorkspace.portable(local)
            var incomingChanged = incomingSame
            incomingChanged.name = "Folder title"
            let extra = session(name: "New work", startOffset: 3_600)

            let duplicatePreview = SharingWorkspace.previewPersonalImport(
                localRecords: [local], localNotes: [:],
                payloads: [("personal-other.json", payload(sessions: [incomingSame]))],
                archiveRevision: 0, metadataRevision: 0, includeNotes: false)
            expect(duplicatePreview.items.contains { $0.kind == .duplicate },
                   "identical session should be a duplicate, got \(duplicatePreview.items.map(\.kind))", &problems)
            expect(!duplicatePreview.canApply, "a duplicate-only preview should not apply", &problems)

            var conflictPreview = SharingWorkspace.previewPersonalImport(
                localRecords: [local], localNotes: [:],
                payloads: [("personal-other.json", payload(sessions: [incomingChanged]))],
                archiveRevision: 1, metadataRevision: 0, includeNotes: false)
            expect(conflictPreview.items.contains { $0.kind == .conflict && $0.choice == .keepLocal },
                   "conflict should default to keep local", &problems)
            expect(!conflictPreview.canApply, "keeping local should not apply a write", &problems)

            let overlapPreview = SharingWorkspace.previewPersonalImport(
                localRecords: [local], localNotes: [:],
                payloads: [("personal-other.json", payload(sessions: [SharingWorkspace.portable(session(name: "Same hour"))]))],
                archiveRevision: 1, metadataRevision: 0, includeNotes: false)
            expect(overlapPreview.items.contains { $0.kind == .overlap && $0.choice == .skip },
                   "an overlapping new session should wait for a choice, got \(overlapPreview.items.map(\.kind))",
                   &problems)

            guard let mac = makeMac(records: [local], notes: [:]) else { return problems + ["could not make Mac"] }
            defer { mac.cleanup() }
            conflictPreview.archiveRevision = mac.store.engine.archive.revision
            conflictPreview.metadataRevision = mac.store.metadataArchive.revision
            conflictPreview.localRecords = mac.store.engine.archive.records
            let addPreview = mac.store.previewPersonalImport(
                payloads: [("personal-other.json", payload(sessions: [SharingWorkspace.portable(extra)]))],
                includeNotes: false)
            expect(addPreview.items.contains { $0.kind == .add },
                   "a later interval should be an addition, got \(addPreview.items.map(\.kind))", &problems)
            expect(mac.store.applyPersonalImport(addPreview) == nil, "adding a new session should apply", &problems)
            expect(mac.store.engine.archive.records.contains { $0.id == extra.id },
                   "new session should be stored", &problems)
            expect(mac.store.undoPersonalImport() == nil, "undo should succeed", &problems)
            expect(!mac.store.engine.archive.records.contains { $0.id == extra.id },
                   "undo should remove the imported session", &problems)

            if let index = conflictPreview.items.firstIndex(where: { $0.kind == .conflict }) {
                conflictPreview.items[index].choice = .takeIncoming
            }
            conflictPreview.archiveRevision = mac.store.engine.archive.revision
            conflictPreview.localRecords = mac.store.engine.archive.records
            expect(mac.store.applyPersonalImport(conflictPreview) == nil,
                   "taking the folder copy should apply after the person chooses it", &problems)
            expect(mac.store.engine.archive.records.contains {
                $0.id == sharedID && $0.name == "Folder title" && $0.detectedApp == "com.apple.dt.Xcode"
            }, "chosen conflict replacement should keep this Mac’s app attribution", &problems)
            expect(mac.store.undoPersonalImport() == nil, "undo of replacement should succeed", &problems)
            expect(mac.store.engine.archive.records.contains { $0.id == sharedID && $0.name == "Local title" },
                   "undo should restore the local title", &problems)
            return problems
        }
    }

    private static func teamSharePrivacyAndWithdraw() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let record = session(name: "Secret project", detectedApp: "com.apple.Safari")
            guard let mac = makeMac(records: [record], notes: [record.id: "raw private note"]) else {
                return ["could not make Mac"]
            }
            defer { mac.cleanup() }
            let team = folder("team-a")
            expect(mac.store.chooseSharingFolder(team, personal: false) == nil, "team folder should be chosen", &problems)
            expect(mac.store.setTeamDisplayName("Alex") == nil, "display name should save", &problems)
            let preview = mac.store.previewTeamShare(includeCategories: false)
            expect(preview.1 == nil, "team preview should succeed, got \(String(describing: preview.1))", &problems)
            guard let share = preview.0 else { return problems + ["team preview missing"] }
            let payload = share.payload
            expect(!payload.includeCategories && payload.days.allSatisfy(\.categories.isEmpty),
                   "category names stay off unless approved", &problems)
            expect(!SharingWorkspace.teamPayloadContainsPrivateFields(payload),
                   "team preview must not contain private fields", &problems)
            let encoded = String(decoding: (try? SharingWorkspace.encoder().encode(payload)) ?? Data(), as: UTF8.self)
            expect(!encoded.contains("Secret project"), "team file must not include session names", &problems)
            expect(!encoded.contains("raw private note"), "team file must not include notes", &problems)
            expect(!encoded.contains("Safari") && !encoded.contains("com.apple"),
                   "team file must not include app use", &problems)
            expect(!encoded.contains(record.id.uuidString), "team file must not include session IDs", &problems)
            expect(!encoded.contains("Deep Work") && !encoded.lowercased().contains("deep work"),
                   "default team file must not include category names, got \(encoded)", &problems)
            if let failure = mac.store.sendTeamShare(share) { problems.append("sharing the preview should write. \(failure)") }
            expect(mac.store.withdrawTeamShare() == nil, "withdraw should succeed", &problems)
            expect(mac.store.teamContributions().0.isEmpty, "withdraw should remove this Mac’s summary", &problems)
            return problems
        }
    }

    private static func boundsPathsAndSeparation() -> [String] {
        var problems: [String] = []
        let huge = Data(repeating: 0x61, count: SharingWorkspace.maxFileBytes + 1)
        switch SharingWorkspace.decodePersonal(huge) {
        case .failure(.tooLarge): break
        default: problems.append("an oversized personal file should be refused")
        }
        expect(!SharingWorkspace.isSafeFileName("../sessions.json"), "a parent path must not be a safe file name", &problems)

        let root = folder("safe-root")
        let outside = folder("outside")
        if let expected = SharingWorkspaceFiles.folderIdentity(root) {
            let testSession = SharingWorkspace.portable(session(name: "Test session"))
            do {
                try SharingWorkspaceFiles.writePersonal(payload(sessions: [testSession]),
                                                        chosenFolder: outside, expectedIdentity: expected)
                problems.append("a different folder must not receive a personal file")
            } catch SharingWorkspaceError.unsafePath(_) {
                expect(!FileManager.default.fileExists(atPath: SharingWorkspaceFiles.personalRoot(in: outside).path),
                       "a stale destination must not even receive an empty directory", &problems)
            } catch {
                problems.append("unexpected verification error on a different folder: \(error)")
            }
        } else {
            problems.append("missing destination identity for the selected scratch folder")
        }
        let secret = outside.appendingPathComponent("secret.json")
        try? Data("{\"nope\":true}".utf8).write(to: secret)
        let link = SharingWorkspaceFiles.personalRoot(in: root)
        try? FileManager.default.createDirectory(at: link, withIntermediateDirectories: true)
        do {
            let planted = link.appendingPathComponent(SharingWorkspace.personalFileName(writerID: UUID()))
            try FileManager.default.createSymbolicLink(at: planted, withDestinationURL: secret)
            do {
                _ = try SharingWorkspaceFiles.readPersonalFiles(chosenFolder: root, excludingWriter: nil)
                problems.append("a symlink out of the folder should be refused")
            } catch {}
            do {
                try SharingWorkspaceFiles.writeAtomically(Data("{}".utf8), to: planted, inside: link, chosenFolder: root)
                problems.append("writing through a symlink should be refused")
            } catch {
                let still = (try? String(contentsOf: secret, encoding: .utf8)) ?? ""
                expect(still.contains("nope"), "symlink clobber must leave the outside file unchanged, got \(still)",
                       &problems)
            }
        } catch {
            problems.append("could not plant symlink fixture: \(error)")
        }

        MainActor.assumeIsolated {
            guard let mac = makeMac(records: [], notes: [:]) else {
                problems.append("could not make Mac")
                return
            }
            defer { mac.cleanup() }
            let shared = folder("same-folder")
            expect(mac.store.chooseSharingFolder(shared, personal: false) == nil, "team folder", &problems)
            let nested = shared.appendingPathComponent("nested-personal", isDirectory: true)
            try? FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            let overlap = mac.store.chooseSharingFolder(nested, personal: true)
            expect(overlap != nil, "a personal folder inside the team folder must be refused, got \(String(describing: overlap))",
                   &problems)
            let inside = mac.store.chooseSharingFolder(mac.store.sharingDataDirectory, personal: true)
            expect(inside != nil, "Daybook’s data folder must be refused", &problems)
        }
        return problems
    }

    private static func noSilentWritesAndFormatSplit() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let mac = makeMac(records: [session(name: "Keep local")], notes: [:]) else {
                return ["could not make Mac"]
            }
            defer { mac.cleanup() }
            let personal = folder("personal-b")
            let team = folder("team-b")
            expect(mac.store.chooseSharingFolder(personal, personal: true) == nil, "personal folder", &problems)
            expect(mac.store.chooseSharingFolder(team, personal: false) == nil, "team folder", &problems)
            expect(mac.store.previewPersonalImport(includeNotes: false).0 == nil,
                   "looking for updates with no files should not invent a preview", &problems)
            expect(mac.store.engine.archive.records.count == 1, "history stays untouched", &problems)

            let teamPayload = SharingWorkspace.teamPayload(records: mac.store.completedSharingRecords(),
                                                           displayName: "Alex",
                                                           calendar: SelfTest.gregorian,
                                                           exportedAt: SelfTest.base,
                                                           includeCategories: false)
            do {
                try SharingWorkspaceFiles.writeTeam(teamPayload, shareKey: UUID(), chosenFolder: team)
            } catch {
                problems.append("could not write team fixture: \(error)")
            }
            let mixed = SharingWorkspaceFiles.personalRoot(in: personal)
            try? FileManager.default.createDirectory(at: mixed, withIntermediateDirectories: true)
            let impostor = mixed.appendingPathComponent(SharingWorkspace.personalFileName(writerID: UUID()))
            if let data = try? SharingWorkspace.encoder().encode(teamPayload) {
                try? data.write(to: impostor)
            }
            do {
                _ = try SharingWorkspaceFiles.readPersonalFiles(chosenFolder: personal, excludingWriter: nil)
                problems.append("a team file named as personal sync should be refused")
            } catch {}
            return problems
        }
    }

    private static func undoNotesStalePreviewAndBoundNotes() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let local = session(name: "Local title")
            let extra = session(name: "Imported", startOffset: 3_600)
            guard let mac = makeMac(records: [local], notes: [:]) else { return ["could not make Mac"] }
            defer { mac.cleanup() }

            let orphan = SharingWorkspace.previewPersonalImport(
                localRecords: mac.store.engine.archive.records,
                localNotes: [:],
                payloads: [("personal-other.json", payload(sessions: [SharingWorkspace.portable(extra)],
                                                           notes: [SharingWorkspace.PersonalNote(recordID: local.id, text: "orphan")]))],
                archiveRevision: mac.store.engine.archive.revision,
                metadataRevision: mac.store.metadataArchive.revision,
                includeNotes: true)
            expect(!orphan.problems.isEmpty || orphan.rejectedNotes.contains { $0.contains("does not belong") },
                   "an orphan note should be rejected, got problems \(orphan.problems) notes \(orphan.rejectedNotes)",
                   &problems)
            var preview = mac.store.previewPersonalImport(
                payloads: [("personal-other.json", payload(sessions: [SharingWorkspace.portable(extra)],
                                                           notes: [SharingWorkspace.PersonalNote(recordID: extra.id, text: "from folder")]))],
                includeNotes: true)
            expect(mac.store.applyPersonalImport(preview) == nil, "import should apply", &problems)
            _ = mac.store.metadataArchive.saveNote("later note", for: extra.id)
            let refused = mac.store.undoPersonalImport()
            expect(refused != nil, "undo must refuse after a later note, got \(String(describing: refused))", &problems)
            expect(mac.store.engine.archive.records.contains { $0.id == extra.id },
                   "refused undo must keep the imported session", &problems)
            expect(mac.store.metadataArchive.metadata(for: extra.id)?.note == "later note",
                   "refused undo must keep the later note", &problems)

            preview = mac.store.previewPersonalImport(
                payloads: [("personal-other.json", payload(sessions: [SharingWorkspace.portable(session(name: "Another", startOffset: 7_200))]))],
                includeNotes: false)
            _ = mac.store.engine.archive.edit(removing: [], adding: [session(name: "Edited later", startOffset: 10_800)])
            let stale = mac.store.applyPersonalImport(preview)
            expect(stale != nil, "a stale preview must not apply, got \(String(describing: stale))", &problems)
            return problems
        }
    }

    private static func sheetRecoveryAfterWriteFailure() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            var failures = 1
            var attempts = 0
            var lastWrite = Data()
            // The note belongs to a retained session so normal cleanup of a
            // deleted session cannot consume a simulated sync write failure.
            let entry = session(name: "Existing")
            let incoming = session(name: "Incoming", startOffset: 3_600)
            guard let mac = makeMac(records: [entry], notes: [:], writeMetadata: { data in
                attempts += 1
                lastWrite = data
                guard failures > 0 else { return nil }
                failures -= 1
                return "Test note write failed."
            }) else { return ["could not make Mac"] }
            defer { mac.cleanup() }
            let store = mac.store
            guard store.chooseSharingFolder(folder("recovery"), personal: true) == nil else {
                return ["could not choose a personal folder"]
            }
            let model = SharingWorkspaceModel(store: store)
            model.reloadSettings()
            let copy = payload(sessions: [SharingWorkspace.portable(entry), SharingWorkspace.portable(incoming)],
                               notes: [.init(recordID: entry.id, text: "Imported note")])
            model.includeNotes = true
            model.importPreview = store.previewPersonalImport(payloads: [("other.json", copy)], includeNotes: true)
            model.confirmImport()
            expect(attempts == 1 && model.recoveryIssue != nil && !model.canUndo && model.importPreview == nil,
                   "a failed note write must leave one pending import, without a second confirmation", &problems)
            expect(store.engine.archive.records.count == 2 && store.metadataArchive.metadata(for: entry.id)?.note == nil,
                   "rendering recovery must not replay an interrupted import", &problems)

            model.previewPersonalExport()
            expect(attempts == 2 && model.recoveryIssue == nil && model.canUndo && !model.statusIsError,
                   "a later export preview should recover the import and offer Undo immediately", &problems)
            expect(store.metadataArchive.metadata(for: entry.id)?.note == "Imported note" && model.exportPreview != nil,
                   "the recovered note should be available for the new preview", &problems)

            failures = 2
            model.undoImport()
            expect(attempts == 3 && model.recoveryIssue != nil && !model.canUndo && model.exportPreview == nil,
                   "an interrupted undo must hide the previous export and not silently retry", &problems)
            model.previewPersonalExport()
            expect(attempts == 4 && model.recoveryIssue != nil && !model.canUndo && model.exportPreview == nil,
                   "a continuing write failure must stay visible without a second recovery attempt", &problems)
            model.reloadSettings()
            expect(model.recoveryIssue == nil && !model.statusIsError && !model.canUndo,
                   "recovering undo must clear the obsolete failure in the same sheet", &problems)
            // One write takes the note out, and one more clears its text from the file that held it.
            expect(attempts == 6 && lastWrite.range(of: Data("Imported note".utf8)) == nil,
                   "recovering undo must take the note out once and then off the disk, got \(attempts) writes", &problems)
            expect(store.engine.archive.records == [entry] && store.metadataArchive.metadata(for: entry.id)?.note == nil,
                   "undo must remove only the imported session and note", &problems)
            return problems
        }
    }

    private static func sheetRecoveryDuringExport() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let mac = makeMac(records: [], notes: [:]) else { return ["could not make Mac"] }
            defer { mac.cleanup() }
            let store = mac.store
            let personal = folder("receipt-change")
            guard store.chooseSharingFolder(personal, personal: true) == nil else { return ["missing folder"] }
            let model = SharingWorkspaceModel(store: store)
            model.reloadSettings()
            let incoming = payload(sessions: [SharingWorkspace.portable(session(name: "Imported"))])
            model.importPreview = store.previewPersonalImport(payloads: [("other.json", incoming)], includeNotes: false)
            model.confirmImport()
            model.previewPersonalExport()
            guard model.canUndo, model.exportPreview != nil else { return ["missing undo receipt or preview"] }

            let receipt = SharingWorkspaceFiles.pendingURL(in: store.sharingDataDirectory)
            do {
                try Data("unreadable".utf8).write(to: receipt)
                model.confirmExport()
                expect(model.recoveryIssue != nil && !model.canUndo && model.exportPreview == nil,
                       "a blocked send must hide both Undo and the old confirmation", &problems)
                let contents = try FileManager.default.contentsOfDirectory(atPath: personal.path)
                expect(contents.isEmpty,
                       "a blocked send must leave the selected folder untouched", &problems)
                try FileManager.default.removeItem(at: receipt)
                model.previewPersonalExport()
                expect(model.canUndo && model.recoveryIssue == nil && !model.statusIsError,
                       "a new preview must restore the available Undo action", &problems)
                try Data("unreadable".utf8).write(to: receipt)
                model.isBusy = true
                model.lookForPersonalUpdates()
                expect(model.isBusy && model.exportPreview != nil,
                       "a second lookup interrupted the pending operation", &problems)
                model.isBusy = false
                model.lookForPersonalUpdates()
                expect(!model.canUndo && model.recoveryIssue != nil && !model.isBusy,
                       "update lookup must hide Undo when recovery is blocked", &problems)
            } catch { problems.append("could not prepare synthetic recovery receipts: \(error)") }
            return problems
        }
    }

    private static func recoveryAndDisconnect() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let value = session(name: "Kept")
            guard let mac = makeMac(records: [value], notes: [:]) else { return ["could not make Mac"] }
            defer { mac.cleanup() }
            let folder = mac.store.sharingDataDirectory
            guard let original = mac.store.sharingSettings().0 else { return ["missing initial sharing settings"] }
            let url = SharingWorkspaceFiles.pendingURL(in: folder)
            let bytes = Data("unreadable".utf8)
            do { try bytes.write(to: url) } catch { return ["could not create synthetic receipt"] }
            expect(mac.store.recoverSharingIfNeeded() != nil, "unreadable recovery should pause sync", &problems)
            expect(mac.store.disconnectTeamFolder() == nil && mac.store.sharingSettings().0?.teamShareKey != original.teamShareKey,
                   "disconnect should rotate the key even while personal sync is paused", &problems)
            expect(mac.store.setAsideInterruptedImport() == nil && mac.store.recoverSharingIfNeeded() == nil,
                   "set-aside should unblock further previews", &problems)
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            expect(files.contains { $0.lastPathComponent.hasPrefix(".daybook-recovery-") && (try? Data(contentsOf: $0)) == bytes },
                   "the original receipt must survive", &problems)
            expect(mac.store.engine.archive.records == [value], "set-aside must not change history", &problems)
            return problems
        }
    }

    private static func notesForExistingSessions() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let local = session(name: "Existing")
            guard let mac = makeMac(records: [local], notes: [:]) else { return ["could not make Mac"] }
            defer { mac.cleanup() }
            let value = SharingWorkspace.portable(local)
            func copy(_ text: String) -> SharingWorkspace.PersonalPayload {
                payload(sessions: [value], notes: [.init(recordID: local.id, text: text)])
            }
            let files = [("a.json", copy("Remember")), ("b.json", copy("Remember"))]
            let off = mac.store.previewPersonalImport(payloads: files, includeNotes: false)
            expect(!off.canApply, "an existing session must stay unchanged when notes are off", &problems)
            let different = mac.store.previewPersonalImport(
                payloads: [files[0], ("c.json", copy("Different"))], includeNotes: true)
            expect(!different.canApply && !different.rejectedNotes.isEmpty,
                   "disagreeing notes must not pick a winner", &problems)
            let preview = mac.store.previewPersonalImport(payloads: files, includeNotes: true)
            expect(preview.canApply && preview.selectedNotes().count == 1,
                   "two copies of one note must appear once", &problems)
            let failure = mac.store.applyPersonalImport(preview)
            expect(failure == nil && mac.store.metadataArchive.metadata(for: local.id)?.note == "Remember",
                   "a missing opted-in note should import. \(failure ?? "")", &problems)
            let undo = mac.store.undoPersonalImport()
            expect(undo == nil && mac.store.engine.archive.records == [local]
                   && mac.store.metadataArchive.metadata(for: local.id)?.note == nil,
                   "undo should clear only the imported note. \(undo ?? "")", &problems)
            return problems
        }
    }

    private static func incomingDisagreementSettingsAndWithdraw() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let id = UUID()
            let first = SharingWorkspace.portable(session(id: id, name: "Mac A"))
            var second = first
            second.name = "Mac B"
            let preview = SharingWorkspace.previewPersonalImport(
                localRecords: [], localNotes: [:],
                payloads: [("personal-a.json", payload(sessions: [first])),
                           ("personal-b.json", payload(sessions: [second]))],
                archiveRevision: 0, metadataRevision: 0, includeNotes: false)
            expect(preview.items.contains { $0.kind == .incomingDisagreement },
                   "disagreeing copies must be exposed, got \(preview.items.map(\.kind))", &problems)
            expect(!preview.canApply, "disagreeing copies must not apply until chosen", &problems)

            let left = SharingWorkspace.portable(session(name: "One", startOffset: 0))
            let right = SharingWorkspace.portable(session(name: "Two", startOffset: 60))
            let overlap = SharingWorkspace.previewPersonalImport(
                localRecords: [], localNotes: [:],
                payloads: [("personal-a.json", payload(sessions: [left, right]))],
                archiveRevision: 0, metadataRevision: 0, includeNotes: false)
            expect(overlap.items.contains { $0.kind == .overlap },
                   "incoming sessions that overlap each other must be exposed, got \(overlap.items.map(\.kind))",
                   &problems)

            guard let mac = makeMac(records: [], notes: [:]) else { return problems + ["could not make Mac"] }
            defer { mac.cleanup() }
            let settingsURL = SharingWorkspaceFiles.sidecarURL(in: mac.store.sharingDataDirectory)
            try? FileManager.default.createDirectory(at: mac.store.sharingDataDirectory, withIntermediateDirectories: true)
            try? Data("not-json".utf8).write(to: settingsURL)
            let loaded = mac.store.sharingSettings()
            expect(loaded.0 == nil && loaded.1 != nil, "corrupt settings must not reset identifiers", &problems)
            let kept = (try? String(contentsOf: settingsURL, encoding: .utf8)) ?? ""
            expect(kept == "not-json", "corrupt settings file must be kept, got \(kept)", &problems)

            try? FileManager.default.removeItem(at: settingsURL)
            let team = folder("team-link")
            expect(mac.store.chooseSharingFolder(team, personal: false) == nil, "team folder", &problems)
            expect(mac.store.setTeamDisplayName("Alex") == nil, "name", &problems)
            if let share = mac.store.previewTeamShare(includeCategories: false).0 {
                if let failure = mac.store.sendTeamShare(share) { problems.append("share. \(failure)") }
            }
            let outside = folder("outside-team")
            let marker = outside.appendingPathComponent("keep.txt")
            try? Data("keep".utf8).write(to: marker)
            let teamRoot = SharingWorkspaceFiles.teamRoot(in: team)
            try? FileManager.default.removeItem(at: teamRoot)
            do {
                try FileManager.default.createSymbolicLink(at: teamRoot, withDestinationURL: outside)
                let withdrawn = mac.store.withdrawTeamShare()
                expect(withdrawn != nil, "withdraw must refuse a linked team folder, got \(String(describing: withdrawn))",
                       &problems)
                expect(FileManager.default.fileExists(atPath: marker.path),
                       "withdraw must not delete outside the chosen folder", &problems)
            } catch {
                problems.append("could not replace team folder with a symlink: \(error)")
            }
            return problems
        }
    }

    private static func teamTotalsMatchHistory() -> [String] {
        var problems: [String] = []
        let thread = UUID()
        let start = SelfTest.base
        let first = SessionRecord(id: UUID(), name: "Focus", workType: .deepWork, start: start,
                                  end: start.addingTimeInterval(600), workSeconds: 600, threadID: thread)
        let second = SessionRecord(id: UUID(), name: "Focus again", workType: .deepWork,
                                   start: start.addingTimeInterval(700),
                                   end: start.addingTimeInterval(1_300), workSeconds: 600, threadID: thread)
        let rest = SessionRecord(id: UUID(), name: "Break", workType: .breakTime,
                                 start: start.addingTimeInterval(1_400),
                                 end: start.addingTimeInterval(1_700), workSeconds: 300, threadID: UUID())
        let other = SessionRecord(id: UUID(), name: "Unsorted", workType: .unsorted,
                                  start: start.addingTimeInterval(1_800),
                                  end: start.addingTimeInterval(2_100), workSeconds: 300, threadID: UUID())
        let payload = SharingWorkspace.teamPayload(records: [first, second, rest, other],
                                                   displayName: "Alex",
                                                   calendar: SelfTest.gregorian,
                                                   exportedAt: start,
                                                   includeCategories: false)
        guard let day = payload.days.first else { return ["team payload should contain the fixture day"] }
        expect(day.sessionCount == 1, "continued focus should count as one session, got \(day.sessionCount)", &problems)
        expect(abs(day.restSeconds - 300) < 0.1, "rest should be only the break, got \(day.restSeconds)", &problems)
        expect(abs(day.otherSeconds - 300) < 0.1, "non-focus work should not be counted as rest, got \(day.otherSeconds)", &problems)
        expect(day.categories.isEmpty, "category names should stay off", &problems)
        return problems
    }

    // MARK: - Fixtures

    private struct Mac {
        let store: SessionStore
        let suite: String
        func cleanup() { MemoryDefaults.remove(named: suite) }
    }

    private static func makeMac(records: [SessionRecord], notes: [UUID: String],
                                writeMetadata: ((Data) -> String?)? = nil) -> Mac? {
        let suite = "fc-selftest-sharing-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return nil }
        let clock = TestClock(SelfTest.base)
        let archive = SelfTest.makeArchive(clock, records: records, calendar: SelfTest.gregorian)
        let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                   archive: archive,
                                   ownBundleID: FocusConstants.bundleIdentifier,
                                   schedulesDwell: false,
                                   now: { clock.value })
        let metadata = SessionMetadataArchive(directory: archive.dataDirectoryURL, writeOverride: writeMetadata)
        for (id, text) in notes {
            _ = metadata.saveNote(text, for: id)
        }
        let store = SessionStore(engine: engine, schedulesTicker: false, metadataArchive: metadata,
                                 now: { clock.value })
        return Mac(store: store, suite: suite)
    }

    private static func session(id: UUID = UUID(),
                                name: String,
                                detectedApp: String? = nil,
                                startOffset: TimeInterval = 0) -> SessionRecord {
        let start = SelfTest.base.addingTimeInterval(startOffset)
        return SessionRecord(id: id,
                             name: name,
                             workType: .deepWork,
                             start: start,
                             end: start.addingTimeInterval(1_800),
                             workSeconds: 1_800,
                             detectedApp: detectedApp,
                             threadID: UUID())
    }

    private static func payload(sessions: [SharingWorkspace.PersonalSession],
                                notes: [SharingWorkspace.PersonalNote] = []) -> SharingWorkspace.PersonalPayload {
        SharingWorkspace.PersonalPayload(format: SharingWorkspace.personalFormat,
                                         version: SharingWorkspace.formatVersion,
                                         writerID: UUID(),
                                         exportedAt: SelfTest.base,
                                         sessions: sessions,
                                         notes: notes)
    }

    private static func folder(_ name: String) -> URL {
        let directory = SelfTest.scratchDirectory().appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
