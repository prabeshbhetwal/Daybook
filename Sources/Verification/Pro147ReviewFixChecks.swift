import Foundation

/// What the reviews of the storage and away fixes found: an erase that was refused is tried again, one
/// session's erase leaves the others' notes, and a long absence or a changed clock loses nothing.
enum Pro147ReviewFixChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A removed session a file would not let go of is erased from it after a relaunch", eraseIsRetried),
        ("A session an import removed is erased from every file, after a relaunch too", importRemovalIsRetried),
        ("A session that came back before its erase was finished is left alone", returnedSessionIsKept),
        ("Erasing one session leaves the other sessions' notes on the same saved line", sharedLineKeepsOthers),
        ("With app use not recorded, a pause for a break app is saved without the app", pauseNamesNoApp),
        ("A backup whose session count cannot be right is counted from its sessions", wrongCountsAreRecounted),
        ("Every away question that was waiting outlives a long absence", queuedQuestionsAreKept),
        ("A changed clock leaves a session's focus time in the goal", clockKeepsCredit),
    ]

    private static let start = SelfTest.base
    private static let hour: TimeInterval = 3_600
    private static let day: TimeInterval = 86_400

    // MARK: - Fixtures

    private final class Disk { var refuses = false }

    /// One Mac's data folder and preferences, opened as often as a check relaunches.
    @MainActor
    private final class Mac {
        let folder: URL
        let clock = TestClock(Pro147ReviewFixChecks.start)
        let disk = Disk()
        let suite = "fc-selftest-review-\(UUID().uuidString)"
        private(set) var store: SessionStore

        init(_ records: [SessionRecord], notes: [UUID: String] = [:], prepare: (URL) -> Void = { _ in }) {
            let folder = Pro147ReviewFixChecks.folder()
            self.folder = folder
            Pro147ReviewFixChecks.write(records, to: folder.appendingPathComponent("sessions.json"))
            let metadata = SessionMetadataArchive(directory: folder)
            for (id, text) in notes { _ = metadata.saveNote(text, for: id) }
            prepare(folder)
            store = Mac.open(folder, suite: suite, clock: clock, disk: disk)
        }

        func relaunch() { store = Mac.open(folder, suite: suite, clock: clock, disk: disk) }

        func close() { MemoryDefaults.remove(named: suite) }

        /// The sessions still to be erased from some file.
        var erasing: Set<UUID>? { store.engine.decisionHistory.document.erasing }

        private static func open(_ folder: URL, suite: String, clock: TestClock, disk: Disk) -> SessionStore {
            let archive = SessionArchive(directory: folder, calendar: SelfTest.gregorian, now: { clock.value })
            let engine = SessionEngine(store: PersistenceStore(defaults: MemoryDefaults.suite(named: suite) ?? .standard),
                                       archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            if let saved = engine.launchSnapshot() { engine.restore(from: saved) }
            let metadata = SessionMetadataArchive(directory: folder,
                                                  writeOverride: { _ in disk.refuses ? "The disk refused it." : nil })
            return SessionStore(engine: engine, schedulesTicker: false, metadataArchive: metadata,
                                now: { clock.value })
        }
    }

    private static func folder() -> URL {
        let directory = SelfTest.scratchDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func write(_ records: [SessionRecord], to file: URL) {
        try? JSONEncoder().encode(records).write(to: file)
    }

    private static func session(_ name: String, hoursAgo: Double) -> SessionRecord {
        let began = start.addingTimeInterval(-hoursAgo * hour)
        return SessionRecord(id: UUID(), name: name, workType: .deepWork, start: began,
                             end: began.addingTimeInterval(1_800), workSeconds: 1_800, threadID: UUID())
    }

    /// The folder of set-aside copies the person has settled, with one that holds `records`.
    private static func settledCopy(of records: [SessionRecord], in folder: URL) -> URL {
        let settled = SettledCopies.folder(in: folder)
        try? FileManager.default.createDirectory(at: settled, withIntermediateDirectories: true)
        write(records, to: settled.appendingPathComponent("sessions-unreadable-1.json"))
        return settled
    }

    private static func allow(_ mode: Int, on folder: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
    }

    /// Every file under `folder` that holds `text`.
    private static func files(under folder: URL, holding text: String) -> [String] {
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return all.compactMap { $0 as? URL }.filter { url in
            (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self).contains(text) } ?? false
        }.map(\.lastPathComponent)
    }

    private static func text(_ state: PersistedState?) -> String {
        guard let state, let data = try? JSONEncoder().encode(state) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Erasing

    private static func eraseIsRetried() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for refusing in ["the copies' folder", "the notes"] {
                let gone = session("Zebra interview", hoursAgo: 5), kept = session("Kept work", hoursAgo: 3)
                let mac = Mac([gone, kept], notes: [gone.id: "Private zebra remark", kept.id: "Kept remark"])
                defer { mac.close() }
                let settled = settledCopy(of: [gone, kept], in: mac.folder)
                defer { allow(0o755, on: settled) }
                guard mac.store.removeSession(ActivitySnapshotChecks.daySession([gone])) else {
                    return ["the session was not removed: \(mac.store.correctionError ?? "no reason")"]
                }
                mac.clock.advance(8 * day)
                if refusing == "the notes" { mac.disk.refuses = true } else { allow(0, on: settled) }
                mac.store.refresh()
                expect(mac.erasing == [gone.id],
                       "\(refusing) refused, and what is left to erase is \(String(describing: mac.erasing))", &problems)
                expect(mac.store.engine.decisionHistory.document.fields.isEmpty,
                       "\(refusing) refused, and the removed session is still whole in the correction history", &problems)
                mac.disk.refuses = false
                allow(0o755, on: settled)
                mac.relaunch()
                mac.store.refresh()
                for text in ["Zebra interview", "Private zebra remark", gone.id.uuidString] {
                    let holding = files(under: mac.folder, holding: text)
                    expect(holding.isEmpty, "\(refusing) allowed it again, and “\(text)” is still in \(holding)", &problems)
                }
                expect(mac.erasing == nil, "\(refusing): the list was kept after every file was clear", &problems)
                expect(mac.store.engine.archive.records == [kept]
                       && mac.store.metadataArchive.metadata(for: kept.id)?.note == "Kept remark"
                       && files(under: settled, holding: "Kept work").count == 1,
                       "\(refusing): erasing one session touched another", &problems)
            }
            return problems
        }
    }

    private static func importRemovalIsRetried() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let gone = session("Zebra interview", hoursAgo: 5), kept = session("Kept work", hoursAgo: 3)
            let receipt = SharingWorkspace.UndoReceipt(appliedAt: start, added: [], replaced: [],
                                                       incomingReplacements: [], notes: [], notesBefore: [:],
                                                       removed: [gone])
            var unsaved: String?
            let mac = Mac([kept], notes: [gone.id: "Private zebra remark"]) { folder in
                do { try SharingWorkspaceFiles.saveUndo(receipt, to: folder) } catch { unsaved = "\(error)" }
            }
            defer { mac.close() }
            if let unsaved { return ["the import's receipt was not saved: \(unsaved)"] }
            let settled = settledCopy(of: [gone, kept], in: mac.folder)
            defer { allow(0o755, on: settled) }
            mac.clock.advance(6 * day)
            mac.store.refresh()
            expect(mac.erasing == nil && !files(under: mac.folder, holding: "Private zebra remark").isEmpty,
                   "an import six days old was let go of", &problems)
            mac.clock.advance(2 * day)
            allow(0, on: settled)
            mac.store.refresh()
            expect(mac.erasing == [gone.id],
                   "a copy refused, and what is left to erase is \(String(describing: mac.erasing))", &problems)
            allow(0o755, on: settled)
            mac.relaunch()
            mac.store.refresh()
            for text in ["Zebra interview", "Private zebra remark", gone.id.uuidString] {
                let holding = files(under: mac.folder, holding: text)
                expect(holding.isEmpty, "“\(text)” is still in \(holding)", &problems)
            }
            expect(mac.erasing == nil && mac.store.engine.archive.records == [kept],
                   "the list or the history is not as it should be", &problems)
            return problems
        }
    }

    private static func returnedSessionIsKept() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let gone = session("Zebra interview", hoursAgo: 5)
            let mac = Mac([gone])
            defer { mac.close() }
            let settled = settledCopy(of: [gone], in: mac.folder)
            defer { allow(0o755, on: settled) }
            guard mac.store.removeSession(ActivitySnapshotChecks.daySession([gone])) else {
                return ["the session was not removed: \(mac.store.correctionError ?? "no reason")"]
            }
            mac.clock.advance(8 * day)
            allow(0, on: settled)
            mac.store.refresh()
            guard mac.erasing == [gone.id] else { return ["the fixture left nothing to erase"] }
            allow(0o755, on: settled)
            // As from a backup, or from the other Mac.
            expect(mac.store.engine.archive.append(gone) == nil, "the session could not be put back", &problems)
            _ = mac.store.metadataArchive.saveNote("Written since", for: gone.id)
            mac.relaunch()
            mac.store.refresh()
            expect(mac.store.engine.archive.records == [gone]
                   && mac.store.metadataArchive.metadata(for: gone.id)?.note == "Written since"
                   && files(under: settled, holding: "Zebra interview").count == 1,
                   "a session that is back was erased again", &problems)
            expect(mac.erasing == nil, "it is still listed to be erased", &problems)
            return problems
        }
    }

    private static func sharedLineKeepsOthers() -> [String] {
        var problems: [String] = []
        let gone = UUID(), kept = UUID()
        let source = folder()
        let metadata = SessionMetadataArchive(directory: source)
        // The first save is the snapshot; what follows is a line each.
        _ = metadata.saveNote("First", for: UUID())
        let saved = metadata.applySyncNotes([
            SharingWorkspace.UndoNote(recordID: gone, previous: nil, applied: "About the zebra"),
            SharingWorkspace.UndoNote(recordID: kept, previous: nil, applied: "About the other"),
        ], reversing: false)
        guard saved == .saved,
              let line = try? Data(contentsOf: source.appendingPathComponent("session-metadata-journal.jsonl")),
              !line.isEmpty, line.filter({ $0 == UInt8(ascii: "\n") }).count == 1 else {
            return ["the two notes were not saved as one line"]
        }
        let damaged = "{\"upserts\":[{\"recordID\":\"\(gone.uuidString)\",\"note\":\"Cut zebra\n"
            + "{\"upserts\":[{\"recordID\":\"\(kept.uuidString)\",\"note\":\"Cut other\n"
        let directory = folder()
        let copy = directory.appendingPathComponent("\(SessionMetadataArchive.journalAsidePrefix)1.jsonl")
        try? (line + Data(damaged.utf8)).write(to: copy)
        let archive = SessionArchive(directory: directory, now: { start })
        expect(archive.eraseFromSetAsideCopies([gone]), "the copy could not be changed", &problems)
        guard let after = try? Data(contentsOf: copy) else { return problems + ["the copy is gone"] }
        let words = String(decoding: after, as: UTF8.self)
        expect(words.contains("About the other") && words.contains("Cut other"),
               "erasing one session took another's notes with it: \(words)", &problems)
        expect(!words.contains("zebra") && !words.contains(gone.uuidString), "the erased session is still there: \(words)", &problems)
        let first = after.split(separator: UInt8(ascii: "\n")).first.map { Data($0) } ?? Data()
        expect(SessionMetadataArchive.canDecodeJournalLine(first), "the line that is left does not read", &problems)
        return problems
    }

    // MARK: - App use off

    private static let workApp = "com.apple.dt.Xcode"
    private static let breakApp = "com.netflix.Netflix"

    private static func pauseNamesNoApp() -> [String] {
        var problems: [String] = []
        for asking in [false, true] {
            let label = asking ? "behind a question" : "running"
            let suite = "fc-selftest-review-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            let clock = TestClock(start)
            let persistence = PersistenceStore(defaults: MemoryDefaults.suite(named: suite) ?? .standard)
            var directory = folder()
            func open() -> SessionEngine {
                SessionEngine(store: persistence, archive: SessionArchive(directory: directory, now: { clock.value }),
                              ownBundleID: FocusConstants.bundleIdentifier, schedulesDwell: false, now: { clock.value })
            }
            func pause(_ engine: SessionEngine) {
                engine.start(workType: .deepWork, intent: "Coding")
                engine.transition(on: .appActivated(bundleID: workApp, name: "Xcode"))
                clock.advance(hour)
                if asking {
                    engine.transition(on: .awayBegan(trigger: .screenLock))
                    clock.advance(1_500)
                    engine.transition(on: .awayEnded)
                }
                engine.transition(on: .appActivated(bundleID: breakApp, name: "Netflix"))
                clock.advance(FocusConstants.distractionDwell)
                engine.transition(on: .dwellExpired(bundleID: breakApp))
            }
            func check(_ engine: SessionEngine, _ when: String) {
                expect(engine.snapshot().pauseReason == "distractionApp",
                       "\(label), \(when): the pause is saved as \(String(describing: engine.snapshot().pauseReason))", &problems)
                for state in [text(engine.snapshot()), text(persistence.loadState())] {
                    expect(!state.isEmpty && !state.contains(breakApp) && !state.contains(workApp),
                           "\(label), \(when): the saved state names an app", &problems)
                }
                let atPause = engine.elapsed
                clock.advance(600)
                SelfTest.expectClose(engine.elapsed, atPause, "\(label), \(when): the break app stops the clock", &problems)
                engine.transition(on: .appActivated(bundleID: workApp, name: "Xcode"))
                clock.advance(60)
                SelfTest.expectClose(engine.elapsed, atPause + 60, "\(label), \(when): a work app starts it", &problems)
            }

            persistence.isUsageTrackingEnabled = false
            let engine = open()
            pause(engine)
            check(engine, "never recorded")
            engine.stop()

            // Saved while apps were recorded, and opened after that was turned off.
            persistence.isUsageTrackingEnabled = true
            directory = folder()
            let earlier = open()
            pause(earlier)
            earlier.persist()
            guard let saved = persistence.loadState(), text(saved).contains(breakApp) else {
                return problems + ["\(label): the fixture never had an app to leave out"]
            }
            persistence.isUsageTrackingEnabled = false
            let restored = open()
            restored.restore(from: saved)
            check(restored, "recorded before")
        }
        return problems
    }

    // MARK: - Backups

    private static func wrongCountsAreRecounted() -> [String] {
        var problems: [String] = []
        for claimed in [Int.max, -3, 0, 4, 33] {
            for wrong in 0..<3 {
                let root = folder(), bin = folder()
                // A plausible overcount on the keeper would also hide the shrinkage.
                let newest = claimed == 33 ? 30 : 1
                let made = [(20, 30.0), (40, 20.0), (newest, 2.0)].compactMap { count, age -> URL? in
                    let data = folder()
                    write((0..<count).map { session("Work \($0)", hoursAgo: 100 + Double($0)) },
                          to: data.appendingPathComponent("sessions.json"))
                    return try? DataBackup.make(from: data, preferences: nil, into: root,
                                                at: start.addingTimeInterval(-age * day), automatic: true, machineID: "a")
                }
                guard made.count == 3 else { return ["no backups were made"] }
                let file = made[wrong].appendingPathComponent(BackupIntegrity.manifestFile)
                guard let data = try? Data(contentsOf: file),
                      var manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      manifest["sessionCount"] != nil else { return ["the backup has no count to change"] }
                manifest["sessionCount"] = claimed
                guard let changed = try? JSONSerialization.data(withJSONObject: manifest),
                      (try? changed.write(to: file)) != nil else { return ["the count was not changed"] }
                let moved = DataBackup.pruneAutomatic(
                    in: root, before: start.addingTimeInterval(-7 * day), machineID: "a",
                    trash: { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) })
                expect(moved.map(\.lastPathComponent) == [made[0].lastPathComponent],
                       "backup \(wrong) said \(claimed) sessions, and clean-up moved \(moved.map(\.lastPathComponent))", &problems)
            }
        }
        return problems
    }

    // MARK: - Archive recovery

    static let archiveRecoveryTests: [(String, () -> [String])] = [
        ("Missing saved history holds zero, one or two note owners across restarts", savedHistoryGoesMissing),
        ("A first running session and an intentionally empty history need no recovery", firstSessionAndEmptyHistory),
        ("Writing from before the archive marker survives a missing sessions file", missingLegacyHistory),
        ("A session copy that cannot be read stays available for a retry", retrySessionCopy),
        ("App-use copies and journals that cannot be read stay available for a retry", retryUsageCopies),
        ("Recovery settles inspected empty and damaged copies and keeps their originals", inspectedCopies),
        ("An unverified session list stops backup cleanup before any move", backupNeedsVerifiedLists),
    ]

    private static func savedHistoryGoesMissing() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for count in 0...2 {
                let mac = Mac([])
                defer { mac.close() }
                let records = [session("First", hoursAgo: 4), session("Second", hoursAgo: 2)]
                let owners = records.prefix(count)
                for record in records {
                    guard mac.store.engine.archive.append(record) == nil else { return ["could not save history"] }
                }
                for owner in owners {
                    guard mac.store.metadataArchive.saveNote("Saved", for: owner.id) == .saved else {
                        return ["could not save the note"]
                    }
                }
                let file = mac.folder.appendingPathComponent("sessions.json")
                let original = mac.folder.appendingPathComponent("original")
                do { try FileManager.default.moveItem(at: file, to: original) }
                catch { return ["could not move history aside: \(error)"] }
                for launch in 1...2 {
                    mac.relaunch()
                    mac.store.refresh()
                    let archive = mac.store.engine.archive
                    let notes = SessionMetadataArchive(directory: mac.folder)
                    expect(archive.isHistoryIncomplete && archive.hasSetAsideCopies,
                           "\(count) owners, launch \(launch): missing history read as complete", &problems)
                    expect(owners.allSatisfy { notes.metadata(for: $0.id)?.note == "Saved" },
                           "\(count) owners, launch \(launch): only \(notes.allMetadata.count) notes survived", &problems)
                }
                do { try FileManager.default.moveItem(at: original, to: file) }
                catch { return ["could not restore history: \(error)"] }
                mac.relaunch()
                let result = mac.store.bringBackSetAsideCopies()
                mac.relaunch()
                expect(!mac.store.engine.archive.isHistoryIncomplete && mac.store.engine.archive.records == records
                       && owners.allSatisfy { mac.store.sessionMetadata(for: $0.id)?.note == "Saved" },
                       "\(count) owners: restored history or writing changed after settlement: \(result)", &problems)
            }
            return problems
        }
    }

    private static func firstSessionAndEmptyHistory() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let mac = Mac([]) { try? FileManager.default.removeItem(at: $0.appendingPathComponent("sessions.json")) }
            defer { mac.close() }
            let file = mac.folder.appendingPathComponent("sessions.json")
            guard !FileManager.default.fileExists(atPath: file.path),
                  !mac.store.engine.archive.isHistoryIncomplete else { return ["fresh history was not empty and healthy"] }
            mac.store.engine.start(workType: .deepWork, intent: "First")
            let id = mac.store.engine.activeRecordID
            guard mac.store.metadataArchive.saveNote("In progress", for: id) == .saved else { return ["no live note"] }
            mac.store.engine.persist()
            for launch in 1...2 {
                mac.relaunch()
                expect(mac.store.engine.state != .idle && mac.store.engine.activeRecordID == id
                       && !mac.store.engine.archive.isHistoryIncomplete && !FileManager.default.fileExists(atPath: file.path)
                       && mac.store.sessionMetadata(for: id)?.note == "In progress",
                       "launch \(launch): the first live note was lost or treated as missing history", &problems)
            }
            let full = session("Only", hoursAgo: 2)
            let empty = Mac([full])
            defer { empty.close() }
            guard empty.store.engine.archive.edit(removing: [full]) == nil else { return ["could not empty history"] }
            for launch in 1...2 {
                empty.relaunch()
                expect(!empty.store.engine.archive.isHistoryIncomplete && empty.store.engine.archive.records.isEmpty,
                       "empty history prompted recovery on launch \(launch)", &problems)
            }
            let refused = folder()
            let archive = SessionArchive(directory: refused, now: { start }, writeOverride: { _ in "Disk full" })
            expect(archive.append(full) != nil && !SessionArchive(directory: refused, now: { start }).isHistoryIncomplete,
                   "a refused first write was mistaken for lost history", &problems)
            return problems
        }
    }

    private static func missingLegacyHistory() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for note in [true, false] {
                let record = session("Older", hoursAgo: 2)
                let mac = Mac([record]) { folder in
                    let metadata = SessionMetadataArchive(directory: folder)
                    metadata.update(record.id) {
                        if note { $0.note = "Still needed" }
                        else { $0.nextStep = SessionNextStep(text: "Continue here", savedAt: start) }
                    }
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent("sessions.json"))
                }
                defer { mac.close() }
                for launch in 1...2 {
                    mac.store.refresh()
                    let saved = SessionMetadataArchive(directory: mac.folder).metadata(for: record.id)
                    expect(mac.store.engine.archive.isHistoryIncomplete
                           && (note ? saved?.note == "Still needed" : saved?.nextStep?.text == "Continue here"),
                           "legacy writing (note \(note)), launch \(launch): incomplete history or writing went unnoticed", &problems)
                    mac.relaunch()
                }
            }
            return problems
        }
    }

    private static func retrySessionCopy() -> [String] {
        var problems: [String] = []
        let directory = folder(), lost = session("Lost", hoursAgo: 4)
        let file = directory.appendingPathComponent("\(SessionArchive.setAsidePrefix)1.json")
        write([lost], to: file)
        let archive = SessionArchive(directory: directory, now: { start })
        allow(0, on: file)
        defer { allow(0o600, on: file) }
        guard (try? Data(contentsOf: file)) == nil else { return ["the copy was still readable"] }
        var keptNotes = false
        let (done, failure) = archive.settleSetAsideCopies(leaving: []) { _ in keptNotes = true; return nil }
        expect(failure?.contains("1") == true && done.broughtBack == 0 && !keptNotes
               && archive.isHistoryIncomplete && FileManager.default.fileExists(atPath: file.path),
               "unreadable session copy was settled or went unreported: \(failure ?? "no error")", &problems)
        allow(0o600, on: file)
        let (retry, error) = archive.settleSetAsideCopies(leaving: [])
        let reopened = SessionArchive(directory: directory, now: { start })
        expect(error == nil && retry.broughtBack == 1 && !archive.isHistoryIncomplete
               && !reopened.isHistoryIncomplete && reopened.records == [lost],
               "retry brought back \(reopened.records.count) sessions: \(error ?? "no error")", &problems)
        return problems
    }

    private static func retryUsageCopies() -> [String] {
        var problems: [String] = []
        let directory = folder()
        let file = directory.appendingPathComponent("\(AppUsageArchive.corruptSnapshotPrefix)1.json")
        let journal = directory.appendingPathComponent("\(AppUsageArchive.corruptJournalPrefix)1.jsonl")
        let visit = AppUsageSession(bundleID: "test.app", appName: "Visit", start: start.addingTimeInterval(-900), end: start)
        do {
            try JSONEncoder().encode([visit, visit]).write(to: file)
            try Data().write(to: journal)
        } catch { return ["could not seed app-use copies: \(error)"] }
        // Deny access before opening the archive, which automatically recovers intact snapshots.
        for url in [file, journal] { allow(0, on: url) }
        defer { for url in [file, journal] { allow(0o600, on: url) } }
        guard (try? Data(contentsOf: file)) == nil && (try? Data(contentsOf: journal)) == nil else {
            return ["the app-use copies were still readable"]
        }
        let archive = AppUsageArchive(directory: directory, now: { start })
        let first = archive.settleSetAsideCopies()
        expect(first.error?.contains("2") == true && first.broughtBack == 0 && archive.isHistoryIncomplete
               && [file, journal].allSatisfy { FileManager.default.fileExists(atPath: $0.path) },
               "unreadable app-use copies were settled or went unreported: \(first.error ?? "no error")", &problems)
        for url in [file, journal] { allow(0o600, on: url) }
        let retry = archive.settleSetAsideCopies()
        let reopened = AppUsageArchive(directory: directory, now: { start })
        expect(retry.error == nil && retry.broughtBack == 1 && !archive.isHistoryIncomplete
               && !reopened.isHistoryIncomplete && reopened.sessions.map(\.id) == [visit.id],
               "retry brought back \(reopened.sessions.count) visits: \(retry.error ?? "no error")", &problems)
        return problems
    }

    private static func inspectedCopies() -> [String] {
        var problems: [String] = []
        let directory = folder(), lost = session("Lost", hoursAgo: 4)
        let visit = AppUsageSession(bundleID: "test.app", appName: "Visit", start: start.addingTimeInterval(-900), end: start)
        do {
            let sessions = try JSONEncoder().encode([lost])
            let usage = try JSONEncoder().encode([visit])
            let copies = ["\(SessionArchive.setAsidePrefix)1.json": Data(),
                          "\(SessionArchive.setAsidePrefix)2.json": Data("[]".utf8),
                          "\(SessionArchive.setAsidePrefix)3.json": Data(sessions.dropLast()) + Data(",{}]".utf8),
                          "\(AppUsageArchive.corruptSnapshotPrefix)1.json": Data(usage.dropLast()) + Data(",{}]".utf8)]
            for (name, data) in copies { try data.write(to: directory.appendingPathComponent(name)) }
            let history = SessionArchive(directory: directory, now: { start })
            let apps = AppUsageArchive(directory: directory, now: { start })
            let (done, failure) = history.settleSetAsideCopies(leaving: [])
            let result = apps.settleSetAsideCopies()
            expect(failure == nil && done.broughtBack == 1 && !history.isHistoryIncomplete && history.records == [lost],
                   "inspected session copies gave \(history.records.count) sessions: \(failure ?? "no error")", &problems)
            expect(result.error == nil && result.broughtBack == 1 && !apps.isHistoryIncomplete && apps.sessions.map(\.id) == [visit.id],
                   "inspected app-use copies gave \(apps.sessions.count) visits: \(result.error ?? "no error")", &problems)
            for (name, data) in copies {
                let saved = try Data(contentsOf: SettledCopies.folder(in: directory).appendingPathComponent(name))
                expect(saved == data, "\(name) changed on settlement, now \(saved.count) bytes", &problems)
            }
        } catch { problems.append("could not check the inspected copies: \(error)") }
        return problems
    }

    private static func backupNeedsVerifiedLists() -> [String] {
        var problems: [String] = []
        for damage in ["unreadable", "cut", "invalid record"] {
            for index in [0, 2] {
                let root = folder(), data = folder()
                let file = data.appendingPathComponent("sessions.json")
                do {
                    var backups: [URL] = []
                    for (position, age) in [30, 20, 2].enumerated() {
                        let list = try JSONEncoder().encode([session("Work", hoursAgo: 3)])
                        if position == index && damage == "cut" { try Data(list.dropLast()).write(to: file) }
                        else if position == index && damage == "invalid record" { try Data("[{}]".utf8).write(to: file) }
                        else { try list.write(to: file) }
                        let made = SelfTest.gregorian.date(byAdding: .day, value: -age, to: start)!
                        backups.append(try DataBackup.make(from: data, preferences: nil, into: root,
                                                           at: made, automatic: true, machineID: "a"))
                    }
                    let copy = backups[index].appendingPathComponent("sessions.json")
                    if damage == "unreadable" { allow(0, on: copy) }
                    defer { allow(0o600, on: copy) }
                    let cutoff = SelfTest.gregorian.date(byAdding: .day, value: -7, to: start)!
                    var attempts: [URL] = []
                    let moved = DataBackup.pruneAutomatic(in: root, before: cutoff, machineID: "a",
                                                          trash: { attempts.append($0) })
                    expect(moved.isEmpty && attempts.isEmpty,
                           "\(damage) in backup \(index): cleanup tried to move \(attempts.map(\.lastPathComponent))", &problems)
                } catch { problems.append("could not seed \(damage) in backup \(index): \(error)") }
            }
        }
        return problems
    }

    // MARK: - Away

    private static func queuedQuestionsAreKept() -> [String] {
        var problems: [String] = []
        for answered in [false, true] {
            let label = answered ? "answered on the return" : "never answered"
            let suite = "fc-selftest-review-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            let clock = TestClock(start)
            let persistence = PersistenceStore(defaults: MemoryDefaults.suite(named: suite) ?? .standard)
            let directory = folder()
            func open() -> SessionEngine {
                SessionEngine(store: persistence, archive: SessionArchive(directory: directory, now: { clock.value }),
                              ownBundleID: FocusConstants.bundleIdentifier, schedulesDwell: false, now: { clock.value })
            }
            let engine = open()
            engine.start(workType: .deepWork, intent: "Coding")
            var left: [DateInterval] = []
            // The first is asked about. Five minutes is too short to be, and the other two wait their turn.
            for minutes in [25.0, 5, 47, 20] {
                clock.advance(1_800)
                left.append(DateInterval(start: clock.value, duration: minutes * 60))
                engine.transition(on: .awayBegan(trigger: .screenLock))
                clock.advance(minutes * 60)
                engine.transition(on: .awayEnded)
            }
            clock.advance(1_800)
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(13 * hour)
            if answered {
                expect(engine.decide(.continueSession), "the answer was refused: \(engine.awayDecisionError ?? "no reason")", &problems)
            } else {
                engine.transition(on: .awayEnded)
            }
            expect(engine.state == .idle, "\(label): the session did not end, it is \(engine.state)", &problems)
            let should = answered ? [left[2], left[3]] : [left[0], left[2], left[3]]
            func waiting(_ engine: SessionEngine) -> [AwayDecisionReceipt] { engine.awayDecisions.filter { !$0.isResolved } }
            func check(_ engine: SessionEngine, _ when: String) {
                let ranges = waiting(engine).map(\.range)
                expect(ranges.count == should.count && zip(ranges, should).allSatisfy {
                    abs($0.start.timeIntervalSince($1.start)) < 1 && abs($0.end.timeIntervalSince($1.end)) < 1
                }, "\(label), \(when): \(ranges.map(\.duration)) are waiting, not \(should.map(\.duration))", &problems)
            }
            check(engine, "after the night")
            engine.persist()
            let again = open()
            guard let saved = again.launchSnapshot() else { return problems + ["nothing was saved"] }
            again.restore(from: saved)
            check(again, "after a relaunch")
            guard let last = waiting(again).last else { continue }
            let work = again.archive.records.filter { !$0.workType.isBreak }.reduce(0) { $0 + $1.workSeconds }
            SelfTest.expectClose(work, 5 * 1_800, "\(label): the work done is on record", &problems)
            expect(again.reviseAwayDecision(.tookBreak, label: "Lunch", expectedID: last.id),
                   "\(label): a kept question cannot be answered: \(again.awayDecisionError ?? "no reason")", &problems)
            expect(waiting(again).count == should.count - 1
                   && again.archive.records.contains { $0.workType.isBreak && $0.name == "Lunch" && $0.start == last.range.start },
                   "\(label): the answer to a kept question is not on record", &problems)
        }
        return problems
    }

    private static func clockKeepsCredit() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            /// The Mac's clock set by hand: only the wall moves.
            @MainActor func run(_ label: String, _ body: (ActivityEvidenceStoreChecks.Rig, (Int) -> Void, (TimeInterval) -> Void) -> Void) {
                guard let r = ActivityEvidenceStoreChecks.rig(session: true, tracker: true, countsInput: true) else {
                    problems.append("could not create isolated preferences")
                    return
                }
                defer { r.close() }
                var moved = 0.0
                r.store.readClocks = {
                    let steady = r.clock.value.timeIntervalSinceReferenceDate - moved
                    return ClockReading(wall: r.clock.value, steady: steady, awake: steady)
                }
                func tick(_ seconds: TimeInterval) {
                    r.clock.advance(seconds)
                    r.keys.value &+= 1
                    r.store.runTick()
                }
                r.activate(workApp)
                body(r, { minutes in for _ in 0..<minutes { tick(60) } }, { delta in
                    r.clock.advance(delta)
                    moved += delta
                    tick(1)
                })
                let worked = r.engine.archive.records.reduce(r.engine.elapsed) { $0 + $1.workSeconds }
                let credit = r.store.focusedActiveSeconds(on: r.clock.value)
                expect(abs(worked - credit) <= 10, "\(label): \(Int(worked))s worked, and the goal has \(Int(credit))s", &problems)
            }
            let changes: [(String, [TimeInterval])] = [
                ("an hour forward", [hour]), ("three hours back", [-3 * hour]), ("forward and put right", [hour, -hour])]
            for (label, deltas) in changes {
                run(label) { r, work, change in
                    work(30)
                    for delta in deltas { change(delta); work(5) }
                    let should = 1_800 + 300 * Double(deltas.count)
                    expect(abs(r.engine.elapsed - should) <= 5, "\(label): the session lasted \(r.engine.elapsed)s, not \(should)", &problems)
                }
            }
            // The next session runs at the times the saved one has, until the clock is put right.
            run("back between two sessions") { r, work, change in
                work(30)
                r.store.stop()
                change(-1_800)
                r.engine.start(workType: .deepWork, intent: "Second")
                work(30)
                change(1_800)
                work(5)
                expect(r.engine.archive.records.count == 1, "the first session is not on record", &problems)
            }
            return problems
        }
    }
}
