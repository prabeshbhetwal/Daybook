import Foundation

/// Saved history, backups and sync: a removed session is really gone, damage costs only what is damaged,
/// and two Macs that share a folder neither lose nor bring back each other's work.
enum Pro147StorageChecks: CheckSuite {
    static let syncRecoveryTests: [(String, () -> [String])] = [
        ("A partial history or unreadable notes cannot replace a complete send", incompleteExport),
        ("Undoing Keep Both reopens the original conflict, including after a relaunch", undoConflict),
        ("A synced removal survives a refused state write and erases old names even after a later import", syncedErasure)
    ]

    static let tests: [(String, () -> [String])] = [
        ("A removed session, its name and its note are erased from every file once Undo has run out", removalIsErased),
        ("A removed session that cannot be erased yet can still be brought back, and is erased later", eraseWaitsForDisk),
        ("With app use not recorded, no session saves which app was in front", noAppWhenNotRecorded),
        ("One damaged app-use record costs that record alone, and a large set-aside file is recovered", usageSalvage),
        ("A cut sessions file keeps every session before the cut", cutHistoryIsRead),
        ("A missing sessions file is not a new install, and a link to a missing disk is not written over", missingHistory),
        ("What set-aside copies hold comes back on request, without the sessions removed since", copiesAreSettled),
        ("Set-aside copies stay where they are when what they hold cannot be kept", settlingStopsOnFailure),
        ("One damaged line of notes does not lock the notes, and a newer version's line still does", notesJournalSalvage),
        ("Damaged Pomodoro, break and power logs keep what reads and go on saving", logsSalvage),
        ("One day of goal results that does not read costs that day alone", goalDaySalvage),
        ("Backup clean-up keeps the last full backup when history has shrunk", pruneKeepsFullest),
        ("Backup clean-up leaves another Mac's backups alone", pruneKeepsOtherMacs),
        ("A history past two megabytes goes to the other Mac whole, in files earlier versions can open", largeSync),
        ("A sync folder still copying shows what has arrived and says more is coming", partialSync),
        ("A long send that fails or does not fit leaves the last one whole", failedSendKeepsLast),
        ("Sends that are too much to read at once are read whole, one after another", sendsReadInTurn),
        ("A session removed on one Mac stays removed, and is offered for removal on the other", removalTravels),
        ("Removing the last session can be sent, and takes its name out of the folder", lastRemovalIsSent),
        ("A removal from another Mac names the note it takes, and spares a session that is running again", removalAsksAboutNote),
        ("A synced category keeps its name and stays out of focus", categoryTravels),
        ("A category's dated focus rule travels, and a different one here is asked about", focusRulesTravel),
        ("A settled sync conflict does not return, and keeping both makes one copy", conflictsSettle),
        ("A preview made again after history changed keeps every choice", choicesSurvive),
        ("One bad sync file or link does not hide the good ones", badFileIsSkipped),
        ("A name or note too long to send stays behind alone", longNoteStaysBehind),
        ("A Mac set up from another takes a sync identity of its own", copiedMacGetsIdentity),
        ("Sync and team folders may share iCloud Drive, and a personal folder inside the team's is refused", iCloudFolders),
        ("Teammates can open what is saved for the team, and nobody else's personal sync", teamPermissions),
        ("A teammate's summary says which days it covers, and iCloud Drive text says who can read it", teamWords),
    ]

    // MARK: - Fixtures

    private static let clockStart = SelfTest.base

    private struct Mac {
        let store: SessionStore
        let clock: TestClock
        let suite: String
        var folder: URL { store.engine.archive.dataDirectoryURL }
        func cleanup() { MemoryDefaults.remove(named: suite) }
    }

    @MainActor
    private static func makeMac(_ records: [SessionRecord] = [], notes: [UUID: String] = [:], in directory: URL? = nil,
                                journal: (() -> String?)? = nil) -> Mac {
        let suite = "fc-selftest-storage-\(UUID().uuidString)"
        let clock = TestClock(clockStart)
        let folder = directory ?? Self.folder()
        if directory == nil { write(records, in: folder) }
        let archive = SessionArchive(directory: folder, calendar: SelfTest.gregorian, now: { clock.value })
        let engine = SessionEngine(store: PersistenceStore(defaults: MemoryDefaults.suite(named: suite) ?? .standard),
                                   archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                   schedulesDwell: false, correctionWriteOverride: journal, now: { clock.value })
        let metadata = SessionMetadataArchive(directory: folder)
        for (id, text) in notes { _ = metadata.saveNote(text, for: id) }
        let store = SessionStore(engine: engine, schedulesTicker: false, metadataArchive: metadata,
                                 now: { clock.value })
        return Mac(store: store, clock: clock, suite: suite)
    }

    private static func folder() -> URL {
        let directory = SelfTest.scratchDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func write(_ records: [SessionRecord], in folder: URL, as name: String = "sessions.json") {
        try? JSONEncoder().encode(records).write(to: folder.appendingPathComponent(name))
    }

    /// Half an hour of work, `hour` hours before the fixture's now.
    private static func session(_ name: String, hour: Double, type: WorkType = .deepWork) -> SessionRecord {
        let start = clockStart.addingTimeInterval(-hour * 3_600)
        return SessionRecord(id: UUID(), name: name, workType: type, start: start, end: start.addingTimeInterval(1_800),
                             workSeconds: 1_800, detectedApp: nil, threadID: UUID())
    }

    private static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// Every file under `folder` that holds `text`.
    private static func files(under folder: URL, holding text: String) -> [String] {
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return all.compactMap { $0 as? URL }.filter { url in
            (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self).contains(text) } ?? false
        }.map(\.lastPathComponent)
    }

    /// Adds one record nothing can read to the list `key` of the JSON object in `file`.
    private static func damage(_ file: URL, list key: String) -> Bool {
        guard let data = try? Data(contentsOf: file),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var list = object[key] as? [Any] else { return false }
        list.append(["bad": true])
        object[key] = list
        guard let changed = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return (try? changed.write(to: file)) != nil
    }

    private static func payload(_ sessions: [SharingWorkspace.PersonalSession], notes: [SharingWorkspace.PersonalNote] = [],
                                writer: UUID = UUID(), at moment: Date = clockStart) -> SharingWorkspace.PersonalPayload {
        SharingWorkspace.PersonalPayload(format: SharingWorkspace.personalFormat, version: SharingWorkspace.formatVersion,
                                         writerID: writer, exportedAt: moment, sessions: sessions, notes: notes)
    }

    /// Sends everything `mac` has to `folder`; the reason when it could not.
    @MainActor
    private static func send(_ mac: Mac, to folder: URL, notes: Bool = true) -> String? {
        if let refused = mac.store.chooseSharingFolder(folder, personal: true) { return refused }
        let (preview, failure) = mac.store.previewPersonalExport(includeNotes: notes)
        guard let preview else { return failure ?? "no preview" }
        guard preview.canSend else { return "the preview cannot be sent: \(preview.warnings)" }
        return mac.store.sendPersonalSync(preview)
    }

    @MainActor
    private static func look(_ mac: Mac, in folder: URL, notes: Bool = true) -> SharingWorkspace.ImportPreview? {
        guard mac.store.chooseSharingFolder(folder, personal: true) == nil else { return nil }
        return mac.store.previewPersonalImport(includeNotes: notes).0
    }

    // MARK: - Removed sessions

    private static func removalIsErased() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let gone = session("Zebra interview", hour: 5), kept = session("Kept work", hour: 3)
            let mac = makeMac([gone, kept], notes: [gone.id: "Private zebra remark", kept.id: "Kept remark"])
            defer { mac.cleanup() }
            // An older damaged copy the person already settled holds both sessions too.
            let settled = mac.folder.appendingPathComponent("Set-aside copies", isDirectory: true)
            try? FileManager.default.createDirectory(at: settled, withIntermediateDirectories: true)
            write([gone, kept], in: settled, as: "sessions-unreadable-1.json")

            expect(mac.store.removeSession(ActivitySnapshotChecks.daySession([gone])),
                   "the session was not removed: \(mac.store.correctionError ?? "no reason")", &problems)
            mac.clock.advance(6 * 86_400)
            mac.store.refresh()
            expect(mac.store.canUndoCorrection && !files(under: mac.folder, holding: "Zebra interview").isEmpty,
                   "a removal six days old can no longer be undone", &problems)
            mac.clock.advance(2 * 86_400)
            mac.store.refresh()
            for text in ["Zebra interview", "Private zebra remark", gone.id.uuidString] {
                let holding = files(under: mac.folder, holding: text)
                expect(holding.isEmpty, "“\(text)” is still in \(holding) after Undo ran out", &problems)
            }
            let state = (try? JSONEncoder().encode(mac.store.engine.snapshot())).map { String(decoding: $0, as: UTF8.self) }
            expect(state?.contains("Zebra interview") == false, "the saved state still names the removed session", &problems)
            expect(!mac.store.undoLastCorrection(), "an erased session was still offered for Undo", &problems)
            expect(mac.store.engine.archive.records == [kept]
                   && mac.store.metadataArchive.metadata(for: kept.id)?.note == "Kept remark"
                   && files(under: settled, holding: "Kept work") == ["sessions-unreadable-1.json"],
                   "erasing one session touched another", &problems)
            return problems
        }
    }

    private final class Disk { var refuses = false }

    private static func eraseWaitsForDisk() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let disk = Disk()
            let gone = session("Zebra interview", hour: 5)
            let mac = makeMac([gone], notes: [gone.id: "Private zebra remark"],
                              journal: { disk.refuses ? "The disk refused it." : nil })
            defer { mac.cleanup() }
            guard mac.store.removeSession(ActivitySnapshotChecks.daySession([gone])) else {
                return ["the session was not removed: \(mac.store.correctionError ?? "no reason")"]
            }
            disk.refuses = true
            mac.clock.advance(8 * 86_400)
            mac.store.refresh()
            expect(mac.store.metadataArchive.metadata(for: gone.id)?.note == "Private zebra remark"
                   && mac.store.engine.decisionHistory.document.fields.contains { $0.removedRecords == [gone] },
                   "an erase that was refused took part of the session with it", &problems)
            disk.refuses = false
            mac.clock.advance(7_200)
            mac.store.refresh()
            expect(mac.store.engine.decisionHistory.document.fields.isEmpty
                   && mac.store.metadataArchive.metadata(for: gone.id)?.note == nil,
                   "the session was not erased once the disk was well", &problems)
            return problems
        }
    }

    // MARK: - App use off

    private static func noAppWhenNotRecorded() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let mac = makeMac()
            defer { mac.cleanup() }
            let engine = mac.store.engine
            func saved() -> String {
                let state = (try? JSONEncoder().encode(engine.snapshot())) ?? Data()
                let records = (try? JSONEncoder().encode(engine.archive.records)) ?? Data()
                return String(decoding: state + records, as: UTF8.self)
            }
            engine.store.isUsageTrackingEnabled = true
            engine.transition(on: .appActivated(bundleID: "com.example.diary", name: "Diary"))
            engine.start(workType: .deepWork, intent: "First")
            expect(saved().contains("com.example.diary"), "the fixture never had an app to leave out", &problems)
            mac.store.setTrackingEnabled(false)
            mac.clock.advance(1_200)
            expect(!saved().contains("com.example.diary"), "turning the setting off left the app on the running session", &problems)
            engine.stop()
            engine.transition(on: .appActivated(bundleID: "com.example.journal", name: "Journal"))
            engine.start(workType: .deepWork, intent: "Second")
            mac.clock.advance(1_200)
            engine.transition(on: .manualPause)
            mac.clock.advance(60)
            engine.transition(on: .manualResume)
            mac.clock.advance(1_200)
            engine.stop()
            expect(engine.archive.records.count == 2 && engine.archive.records.allSatisfy { $0.detectedApp == nil },
                   "sessions saved \(engine.archive.records.map(\.detectedApp)) with app use not recorded", &problems)
            expect(!saved().contains("com.example."), "the saved state still names an app", &problems)
            return problems
        }
    }

    // MARK: - Damaged files

    private struct UsageFile: Codable {
        let metadata: AppUsageMetadata
        let sessions: [AppUsageSession]
    }

    private static func usage(_ app: String, hour: Double) -> AppUsageSession {
        let start = clockStart.addingTimeInterval(-hour * 3_600)
        return AppUsageSession(bundleID: "com.example.\(app)", appName: app, start: start, end: start.addingTimeInterval(600))
    }

    private static func usageSalvage() -> [String] {
        var problems: [String] = []
        let directory = folder()
        let file = directory.appendingPathComponent("app-usage.json")
        let good = [usage("a", hour: 5), usage("b", hour: 4)], older = usage("c", hour: 9)
        let metadata = AppUsageMetadata(accurateFrom: clockStart.addingTimeInterval(-40_000))
        try? JSONEncoder().encode(UsageFile(metadata: metadata, sessions: good)).write(to: file)
        guard damage(file, list: "sessions") else { return ["could not damage the fixture"] }
        let archive = AppUsageArchive(directory: directory, now: { clockStart })
        expect(archive.sessions.map(\.id) == good.map(\.id) && !archive.isReadOnly,
               "one bad record left \(archive.sessions.count) of 2 app-use records", &problems)
        expect(archive.metadata.accurateFrom == metadata.accurateFrom, "the day app use began moved", &problems)
        let copies = names(in: directory).filter { $0.hasPrefix(AppUsageArchive.corruptSnapshotPrefix) }
        expect(copies.count == 1 && files(under: directory, holding: "\"bad\"") == copies,
               "the damaged file was not kept whole, there are \(names(in: directory))", &problems)
        expect(AppUsageArchive(directory: directory, now: { clockStart }).sessions.count == 2,
               "the records that read were not saved again", &problems)

        // Seventeen megabytes, past what used to be looked at.
        let large = folder()
        try? JSONEncoder().encode(UsageFile(metadata: metadata, sessions: good)).write(to: large.appendingPathComponent("app-usage.json"))
        if var data = try? JSONEncoder().encode(UsageFile(metadata: metadata, sessions: [older])) {
            data.append(Data(repeating: UInt8(ascii: " "), count: 17 * 1_024 * 1_024))
            try? data.write(to: large.appendingPathComponent("\(AppUsageArchive.corruptSnapshotPrefix)1.json"))
        }
        expect(AppUsageArchive(directory: large, now: { clockStart }).sessions.contains { $0.id == older.id },
               "a set-aside app-use file past 16 MB was not recovered", &problems)
        return problems
    }

    private static func cutHistoryIsRead() -> [String] {
        var problems: [String] = []
        let directory = folder()
        let records = [session("One", hour: 9), session("Two \"quoted\" ] }", hour: 7), session("Three", hour: 5)]
        guard let whole = try? JSONEncoder().encode(records) else { return ["could not encode the fixture"] }
        let file = directory.appendingPathComponent("sessions.json")
        try? whole.prefix(whole.count - 40).write(to: file)
        let archive = SessionArchive(directory: directory, now: { clockStart })
        expect(archive.records == Array(records.prefix(2)), "a cut file gave \(archive.records.map(\.name))", &problems)
        expect(!archive.isReadOnly && archive.hasSetAsideCopies, "the cut file was not kept beside a new one", &problems)
        let copies = names(in: directory).filter { $0.hasPrefix(SessionArchive.setAsidePrefix) }
        expect(copies.count == 1 && (try? Data(contentsOf: directory.appendingPathComponent(copies[0]))) == whole.prefix(whole.count - 40),
               "the kept copy is not the file as it was", &problems)
        expect(archive.append(session("Four", hour: 2)) == nil
               && SessionArchive(directory: directory, now: { clockStart }).records.count == 3,
               "work after the damage was not saved", &problems)
        return problems
    }

    private static func missingHistory() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let fresh = folder()
            expect(!SessionArchive(directory: fresh, now: { clockStart }).isHistoryIncomplete, "a new install reads as a loss", &problems)

            let directory = folder()
            let metadata = SessionMetadataArchive(directory: directory)
            let owners = [UUID(), UUID()]
            for id in owners { _ = metadata.saveNote("Still wanted", for: id) }
            let mac = makeMac(in: directory)
            defer { mac.cleanup() }
            mac.store.refresh()
            expect(mac.store.engine.archive.isHistoryIncomplete, "a sessions file that is gone reads as a new install", &problems)
            expect(owners.allSatisfy { mac.store.metadataArchive.metadata(for: $0)?.note == "Still wanted" },
                   "the notes of the missing sessions were let go of", &problems)
            let report = SettingsDiagnostics.live(usage: AppUsageArchive(directory: directory, now: { clockStart }),
                                                  sessions: mac.store.engine.archive, dataDirectory: directory)
            expect(report.recoverySummary.contains("missing when Daybook opened") && report.canBringBack,
                   "Settings says “\(report.recoverySummary)”", &problems)
            _ = mac.store.bringBackSetAsideCopies()
            expect(!SessionArchive(directory: directory, now: { clockStart }).isHistoryIncomplete,
                   "going on without the missing file did not last", &problems)
            expect(files(under: directory.appendingPathComponent("Set-aside copies"), holding: "Still wanted").count == 1,
                   "the notes of the missing sessions were not kept", &problems)

            let linked = folder()
            let link = linked.appendingPathComponent("sessions.json")
            let target = linked.appendingPathComponent("disk/sessions.json")
            try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            let away = SessionArchive(directory: linked, now: { clockStart })
            expect(away.isLinkBroken && away.append(session("Lost", hour: 2)) != nil,
                   "a session was saved in place of a link to a disk that is not there", &problems)
            expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil, "the link was replaced", &problems)
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let there = session("On the disk", hour: 4)
            write([there], in: target.deletingLastPathComponent())
            let back = SessionArchive(directory: linked, now: { clockStart })
            expect(back.append(session("New", hour: 2)) == nil && back.records.count == 2
                   && (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil,
                   "a save with the disk back replaced the link", &problems)

            let whole = (try? JSONEncoder().encode([there, session("Cut", hour: 1)])) ?? Data()
            let damaged = whole.dropLast(20)
            try? Data(damaged).write(to: target)
            let read = SessionArchive(directory: linked, now: { clockStart })
            let copies = names(in: linked).filter { $0.hasPrefix(SessionArchive.setAsidePrefix) }
            expect(read.records.map(\.id) == [there.id] && copies.count == 1,
                   "a damaged file behind a link gave \(read.records.map(\.name)) and \(copies)", &problems)
            expect(copies.first.flatMap { try? Data(contentsOf: linked.appendingPathComponent($0)) } == Data(damaged),
                   "the copy set aside from behind a link is not the damaged file", &problems)
            return problems
        }
    }

    private static func copiesAreSettled() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let kept = session("Kept", hour: 3), removed = session("Removed", hour: 5), lost = session("Lost", hour: 9)
            let directory = folder()
            write([kept, removed], in: directory)
            write([lost, removed], in: directory, as: "\(SessionArchive.setAsidePrefix)1.json")
            let oldUse = usage("a", hour: 8)
            try? JSONEncoder().encode([oldUse]).write(to: directory.appendingPathComponent("\(AppUsageArchive.corruptJournalPrefix)1.jsonl"))
            let mac = makeMac(in: directory)
            defer { mac.cleanup() }
            _ = mac.store.metadataArchive.saveNote("Lost remark", for: lost.id)
            mac.store.usage = AppUsageArchive(directory: directory, now: { clockStart })
            guard mac.store.removeSession(ActivitySnapshotChecks.daySession([removed])) else {
                return ["the session was not removed: \(mac.store.correctionError ?? "no reason")"]
            }
            expect(mac.store.engine.archive.isHistoryIncomplete, "the fixture has no copy waiting", &problems)
            let said = mac.store.bringBackSetAsideCopies()
            expect(mac.store.engine.archive.records.map(\.id) == [lost.id, kept.id],
                   "bringing back gave \(mac.store.engine.archive.records.map(\.name)): \(said)", &problems)
            expect(!mac.store.engine.archive.isHistoryIncomplete && mac.store.usage?.isHistoryIncomplete == false,
                   "a settled copy still holds up closing goal days and sync: \(said)", &problems)
            expect(mac.store.metadataArchive.metadata(for: lost.id)?.note == "Lost remark", "the note went", &problems)
            expect(names(in: directory.appendingPathComponent("Set-aside copies")).count == 2,
                   "the original files were not kept", &problems)
            return problems
        }
    }

    private static func settlingStopsOnFailure() -> [String] {
        var problems: [String] = []
        let kept = session("Kept", hour: 3), lost = session("Lost", hour: 9)
        for step in ["the notes", "the history"] {
            let directory = folder()
            write([kept], in: directory)
            write([lost], in: directory, as: "\(SessionArchive.setAsidePrefix)1.json")
            let archive = SessionArchive(directory: directory, now: { clockStart },
                                         writeOverride: { _ in step == "the history" ? "The disk is full." : nil })
            let (done, failure) = archive.settleSetAsideCopies(leaving: []) { _ in step == "the notes" ? "The disk is full." : nil }
            expect(failure != nil && done.broughtBack == 0 && archive.records == [kept] && archive.hasSetAsideCopies
                   && names(in: directory).contains("\(SessionArchive.setAsidePrefix)1.json"),
                   "\(step) could not be saved, and the copy was moved or its sessions shown anyway", &problems)
        }
        return problems
    }

    private static func notesJournalSalvage() -> [String] {
        var problems: [String] = []
        for (label, line, locks) in [("damaged", "{\"upserts\":[{\"rec\n", false), ("newer", "{\"future\":true}\n", true)] {
            let directory = folder()
            let ids = (0..<3).map { _ in UUID() }
            let first = SessionMetadataArchive(directory: directory)
            for (index, id) in ids.enumerated() { _ = first.saveNote("Note \(index)", for: id) }
            let journal = directory.appendingPathComponent("session-metadata-journal.jsonl")
            guard let lines = try? Data(contentsOf: journal), let last = lines.split(separator: UInt8(ascii: "\n")).last else {
                return problems + ["the fixture wrote no journal"]
            }
            // Between the second note and the third.
            var changed = Data(lines.prefix(lines.count - last.count - 1))
            changed.append(Data(line.utf8))
            changed.append(last)
            changed.append(UInt8(ascii: "\n"))
            try? changed.write(to: journal)
            let opened = SessionMetadataArchive(directory: directory)
            expect(opened.metadata(for: ids[0])?.note == "Note 0", "\(label): an earlier note is gone", &problems)
            expect(opened.isReadOnly == locks, "\(label): notes locked is \(opened.isReadOnly)", &problems)
            let asides = names(in: directory).filter { $0.hasPrefix(SessionMetadataArchive.journalAsidePrefix) }
            if locks {
                expect(asides.isEmpty && (try? Data(contentsOf: journal)) == changed, "a newer version's notes were changed", &problems)
            } else {
                expect(asides.count == 1 && (try? Data(contentsOf: directory.appendingPathComponent(asides[0]))) == changed,
                       "the damaged notes were not kept whole", &problems)
                expect(opened.saveNote("Again", for: ids[2]) == .saved
                       && SessionMetadataArchive(directory: directory).metadata(for: ids[2])?.note == "Again",
                       "a note after the damage was not kept", &problems)
            }
        }
        return problems
    }

    private static func logsSalvage() -> [String] {
        var problems: [String] = []
        let directory = folder()
        let prompt = BreakPromptEntry(id: UUID(), kind: .main, due: clockStart, shown: clockStart)
        let round = PomodoroRoundEntry(id: UUID(), start: clockStart, end: clockStart.addingTimeInterval(1_500),
                                       plannedDuration: 1_500, actualWorkSeconds: 1_500, outcome: .completed, roundInCycle: 1,
                                       cycleMode: .repeating, preset: .classic, threadID: nil, isStandalone: false)
        let reading = PowerObservation(timestamp: clockStart, source: .battery, percentage: 60, charging: .notCharging)
        _ = BreakLog(directory: directory).recordShown(prompt)
        _ = PomodoroLog(directory: directory).record(round)
        _ = AmbientPowerLog(directory: directory).append(reading, now: clockStart)
        let power = directory.appendingPathComponent("ambient-power.json")
        guard damage(directory.appendingPathComponent(BreakLog.fileName), list: "prompts"),
              damage(directory.appendingPathComponent(PomodoroLog.fileName), list: "entries"),
              damage(power, list: "observations") else { return ["could not damage the fixtures"] }

        let breaks = BreakLog(directory: directory), rounds = PomodoroLog(directory: directory)
        let readings = AmbientPowerLog(directory: directory)
        expect(breaks.prompts.map(\.id) == [prompt.id] && breaks.trouble == nil, "break reminders: \(breaks.trouble ?? "lost")", &problems)
        expect(rounds.entry(id: round.id) != nil && rounds.trouble == nil, "Pomodoro rounds: \(rounds.trouble ?? "lost")", &problems)
        let span = DateInterval(start: clockStart.addingTimeInterval(-60), duration: 3_600)
        expect(readings.observations(in: span).count == 1 && readings.trouble == nil, "power readings: \(readings.trouble ?? "lost")", &problems)

        let later = clockStart.addingTimeInterval(1_800)
        expect(breaks.recordShown(BreakPromptEntry(id: UUID(), kind: .main, due: later, shown: later)) == nil
               && BreakLog(directory: directory).prompts.count == 2, "a break reminder after the damage was not saved", &problems)
        expect(readings.append(PowerObservation(timestamp: later, source: .battery, percentage: 50, charging: .notCharging), now: later) == .saved
               && AmbientPowerLog(directory: directory).observations(in: span).count == 2, "a reading after the damage was not saved", &problems)
        let kept = names(in: directory)
        for prefix in [BreakLog.setAsidePrefix, PomodoroLog.setAsidePrefix, AmbientPowerLog.setAsidePrefix] {
            expect(kept.contains { $0.hasPrefix(prefix) }, "no \(prefix) copy was kept: \(kept)", &problems)
        }

        // A save that is refused says so.
        let refused = PomodoroLog(directory: folder(), writeOverride: { _ in "The disk is full." })
        expect(!refused.record(round) && refused.trouble != nil, "Pomodoro rounds stopped saving without a word", &problems)
        return problems
    }

    private static func goalDaySalvage() -> [String] {
        var problems: [String] = []
        let suite = "fc-selftest-storage-goals-\(UUID().uuidString)"
        defer { MemoryDefaults.remove(named: suite) }
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no preferences"] }
        let store = PersistenceStore(defaults: defaults)
        let result = DailyGoalResult(goalID: UUID(), target: .category("deepWork"), kind: .target, amount: 3_600, counted: 4_000, met: true)
        store.goalResultsByDay = ["2026-08-03": [result], "2026-08-04": [result]]
        let key = "fc.goalResultsByDay"
        guard let data = defaults.data(forKey: key),
              var days = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ["no results saved"] }
        days["2026-08-05"] = [["bad": true]]
        guard let changed = try? JSONSerialization.data(withJSONObject: days) else { return ["could not damage the fixture"] }
        defaults.set(changed, forKey: key)
        let opened = PersistenceStore(defaults: defaults)
        expect(opened.goalResultsByDay == ["2026-08-03": [result], "2026-08-04": [result]],
               "one bad day left \(opened.goalResultsByDay.keys.sorted())", &problems)
        expect(defaults.dictionaryRepresentation().contains { $0.key.hasPrefix(key + ".unreadable.") && ($0.value as? Data) == changed },
               "the bad day was not kept aside", &problems)
        return problems
    }

    // MARK: - Backups

    private static func backup(_ count: Int, age: Double, into root: URL, machine: String?) -> URL? {
        let data = folder()
        write((0..<count).map { session("Work \($0)", hour: 100 + Double($0)) }, in: data)
        return try? DataBackup.make(from: data, preferences: nil, into: root, at: clockStart.addingTimeInterval(-age * 86_400),
                                    automatic: true, machineID: machine)
    }

    private static func prune(_ root: URL, as machine: String?) -> [String] {
        let bin = folder()
        return DataBackup.pruneAutomatic(in: root, before: clockStart.addingTimeInterval(-7 * 86_400), machineID: machine,
                                         trash: { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) })
            .map(\.lastPathComponent)
    }

    private static func pruneKeepsFullest() -> [String] {
        var problems: [String] = []
        let root = folder()
        let older = backup(20, age: 30, into: root, machine: "a"), full = backup(40, age: 20, into: root, machine: "a")
        let empty = backup(1, age: 2, into: root, machine: "a")
        guard let older, let full, let empty else { return ["no backups were made"] }
        let moved = prune(root, as: "a")
        expect(moved == [older.lastPathComponent] && FileManager.default.fileExists(atPath: full.path)
               && FileManager.default.fileExists(atPath: empty.path),
               "after the history shrank, clean-up moved \(moved)", &problems)
        let healthy = folder()
        guard let old = backup(40, age: 20, into: healthy, machine: "a"),
              backup(38, age: 2, into: healthy, machine: "a") != nil else { return problems + ["no backups were made"] }
        expect(prune(healthy, as: "a") == [old.lastPathComponent], "an ordinary expired backup was kept", &problems)
        return problems
    }

    private static func pruneKeepsOtherMacs() -> [String] {
        var problems: [String] = []
        let root = folder()
        let mine = backup(5, age: 30, into: root, machine: "a"), theirs = backup(5, age: 25, into: root, machine: "b")
        let unnamed = backup(5, age: 20, into: root, machine: nil)
        _ = backup(5, age: 2, into: root, machine: "a")
        guard let mine, let theirs, let unnamed else { return ["no backups were made"] }
        let moved = prune(root, as: "a")
        expect(moved == [mine.lastPathComponent] && FileManager.default.fileExists(atPath: theirs.path)
               && FileManager.default.fileExists(atPath: unnamed.path),
               "clean-up on one of two Macs moved \(moved)", &problems)
        return problems
    }

    // MARK: - Sync

    /// Six thousand sessions with notes, about four and a half megabytes.
    private static func longHistory() -> (records: [SessionRecord], notes: [UUID: String]) {
        let records = (0..<6_000).map { index -> SessionRecord in
            let start = clockStart.addingTimeInterval(-Double(index + 1) * 900)
            return SessionRecord(id: UUID(), name: "Work \(index)", workType: .deepWork, start: start,
                                 end: start.addingTimeInterval(600), workSeconds: 600, detectedApp: nil, threadID: UUID())
        }
        let text = String(repeating: "What was done and what is next. ", count: 14)
        return (records, Dictionary(uniqueKeysWithValues: records.map { ($0.id, text + $0.name) }))
    }

    /// The shape 1.17.0 reads: whatever it does not know is passed over.
    private struct EarlierPayload: Decodable {
        let format: String
        let version: Int
        let sessions: [SharingWorkspace.PersonalSession]
        let notes: [SharingWorkspace.PersonalNote]
    }

    private static func largeSync() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let (records, notes) = longHistory()
            let shared = folder(), sender = folder()
            write(records, in: sender)
            let a = makeMac(in: sender)
            defer { a.cleanup() }
            let seed = notes.map { SharingWorkspace.UndoNote(recordID: $0.key, previous: nil, applied: $0.value) }
            expect(a.store.metadataArchive.applySyncNotes(seed, reversing: false) == .saved, "the fixture has no notes", &problems)
            if let failure = send(a, to: shared) { return ["a long history was not sent: \(failure)"] }
            let root = SharingWorkspaceFiles.personalRoot(in: shared)
            let files = names(in: root)
            expect(files.count > 1, "the fixture fits one file", &problems)
            var seen = 0
            for name in files {
                guard let data = try? Data(contentsOf: root.appendingPathComponent(name)),
                      let part = try? SharingWorkspace.decoder().decode(EarlierPayload.self, from: data) else {
                    problems.append("\(name) does not open as an earlier version opens it"); continue
                }
                seen += part.sessions.count
                let ids = Set(part.sessions.map(\.id))
                expect(data.count <= 2_000_000 && part.version == 1 && part.notes.allSatisfy { ids.contains($0.recordID) },
                       "\(name) is not whole by itself: \(data.count) bytes, version \(part.version)", &problems)
            }
            expect(seen == records.count, "\(seen) of \(records.count) sessions were written", &problems)

            let b = makeMac()
            defer { b.cleanup() }
            guard let preview = look(b, in: shared) else { return problems + ["the other Mac could not read it"] }
            expect(preview.items.count == records.count && preview.notices.isEmpty, "the other Mac saw \(preview.items.count) sessions, \(preview.notices)", &problems)
            if let failure = b.store.applyPersonalImport(preview) { problems.append("a long history was not imported: \(failure)") }
            expect(b.store.engine.archive.records.count == records.count
                   && records.allSatisfy { b.store.metadataArchive.metadata(for: $0.id)?.note == notes[$0.id] },
                   "sessions or notes were lost on the way", &problems)
            expect(b.store.undoPersonalImport() == nil && b.store.engine.archive.records.isEmpty, "a long import cannot be undone", &problems)

            // An old part that cannot be removed is named beside the send that went out, and goes with a later one.
            _ = a.store.engine.archive.edit(removing: Array(records.dropFirst(10)))
            let locked = files.first(where: { $0.hasPrefix(SharingWorkspace.extraFilePrefix) }) ?? ""
            let lockedPath = root.appendingPathComponent(locked).path
            try? FileManager.default.setAttributes([.immutable: true], ofItemAtPath: lockedPath)
            defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: lockedPath) }
            guard let out = a.store.previewPersonalExport(includeNotes: true).0 else { return problems + ["no preview of the shorter history"] }
            var left: [String] = []
            let refused = a.store.sendPersonalSync(out, leaving: &left)
            expect(refused == nil && left == [locked] && SharingWorkspaceModel.leftBehind(left)?.contains(locked) == true
                   && SharingWorkspaceModel.leftBehind([]) == nil,
                   "a part that stayed was reported as \(left), the send as \(refused ?? "sent")", &problems)
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: lockedPath)

            // A shorter history later leaves none of the old parts behind.
            expect(send(a, to: shared) == nil && names(in: root).count == 1, "old parts stayed: \(names(in: root))", &problems)
            return problems
        }
    }

    private static func partialSync() -> [String] {
        var problems: [String] = []
        let (records, notes) = longHistory()
        let writer = UUID(), shared = folder()
        let root = SharingWorkspaceFiles.personalRoot(in: shared)
        func full(_ at: Date) -> SharingWorkspace.PersonalPayload {
            payload(records.map(SharingWorkspace.portable), notes: records.map { .init(recordID: $0.id, text: notes[$0.id] ?? "") },
                    writer: writer, at: at)
        }
        do {
            try SharingWorkspaceFiles.writePersonal(full(clockStart), chosenFolder: shared)
            let parts = names(in: root)
            guard parts.count > 2 else { return ["the fixture takes \(parts.count) files"] }
            // Daybook 1.17 reads what this filter lets through as other Macs' history, all but its own first file.
            let read = parts.filter { $0.hasPrefix("personal-") && $0.hasSuffix(".json") }
            expect(read == [SharingWorkspace.personalFileName(writerID: writer)] && parts.count <= 40,
                   "an earlier version would read \(read) of \(parts.count) files", &problems)
            func look() throws -> SharingWorkspace.ImportPreview {
                SharingWorkspace.previewPersonalImport(
                    localRecords: [], localNotes: [:],
                    payloads: try SharingWorkspaceFiles.readPersonalFiles(chosenFolder: shared, excludingWriter: nil).files,
                    archiveRevision: 0, metadataRevision: 0, includeNotes: false)
            }
            let next = try SharingWorkspace.files(for: full(clockStart.addingTimeInterval(60)))
            // A Mac's first send whose first file is not there yet: it may still fail, so nothing of it is offered.
            let early = folder(), earlyRoot = SharingWorkspaceFiles.personalRoot(in: early)
            try FileManager.default.createDirectory(at: earlyRoot, withIntermediateDirectories: true)
            for file in next.dropFirst() { try file.data.write(to: earlyRoot.appendingPathComponent(file.name)) }
            do {
                let found = try SharingWorkspaceFiles.readPersonalFiles(chosenFolder: early, excludingWriter: nil)
                problems.append("\(found.files.count) files of a send without its first were read")
            } catch {
                expect(error.localizedDescription.contains("still arriving"), "a send on its way reads “\(error.localizedDescription)”", &problems)
            }
            let loose = try next.dropFirst().map { (file: $0.name, payload: try SharingWorkspace.decodePersonal($0.data).get()) }
            let offered = SharingWorkspace.previewPersonalImport(localRecords: [], localNotes: [:], payloads: loose, archiveRevision: 0,
                                                                 metadataRevision: 0, includeNotes: true)
            expect(offered.items.isEmpty && !offered.canApply && offered.notices.count == 1,
                   "a send without its first file offered \(offered.items.count) sessions, \(offered.notices)", &problems)
            // The next send has got as far as its second file: the send before still counts, whole.
            try next[1].data.write(to: root.appendingPathComponent(next[1].name))
            let before = try look()
            expect(before.items.count == records.count && before.problems.isEmpty && before.notices.isEmpty,
                   "a send not finished gave \(before.items.count) sessions, \(before.problems), \(before.notices)", &problems)
            // Its first file is here, and its last is not.
            try next[0].data.write(to: root.appendingPathComponent(next[0].name))
            let short = try look()
            expect(!short.items.isEmpty && short.items.count < records.count && short.problems.isEmpty && short.notices.count == 1,
                   "a missing part gave \(short.items.count) sessions, \(short.problems), \(short.notices)", &problems)
            for file in next.dropFirst(2) { try file.data.write(to: root.appendingPathComponent(file.name)) }
            let after = try look()
            expect(after.items.count == records.count && after.problems.isEmpty && after.notices.isEmpty,
                   "a finished send gave \(after.items.count) sessions, \(after.problems), \(after.notices)", &problems)
        } catch { problems.append("the fixture failed: \(error)") }
        return problems
    }

    private static func failedSendKeepsLast() -> [String] {
        var problems: [String] = []
        let (records, notes) = longHistory()
        let writer = UUID(), shared = folder()
        let root = SharingWorkspaceFiles.personalRoot(in: shared)
        let sessions = records.map(SharingWorkspace.portable)
        let first = payload(sessions, notes: records.map { .init(recordID: $0.id, text: notes[$0.id] ?? "") }, writer: writer)
        // Without the newest half of its notes the next send moves sessions from one file to another.
        let second = payload(sessions, notes: Array(first.notes.suffix(3_000)), writer: writer, at: clockStart.addingTimeInterval(60))
        func state() -> [String: Data] {
            Dictionary(uniqueKeysWithValues: names(in: root).map { ($0, (try? Data(contentsOf: root.appendingPathComponent($0))) ?? Data()) })
        }
        do {
            try SharingWorkspaceFiles.writePersonal(first, chosenFolder: shared)
            let sent = state()
            guard sent.count > 2 else { return ["the fixture takes \(sent.count) files"] }

            // A second name for the first file makes the last write of the next send refuse.
            let lead = root.appendingPathComponent(SharingWorkspace.personalFileName(writerID: writer))
            let link = folder().appendingPathComponent("held.json")
            try FileManager.default.linkItem(at: lead, to: link)
            let failed = (try? SharingWorkspaceFiles.writePersonal(second, chosenFolder: shared)) == nil
            try FileManager.default.removeItem(at: link)
            expect(failed && state() == sent, "a send that failed changed the folder: \(names(in: root))", &problems)
            let found = try SharingWorkspaceFiles.readPersonalFiles(chosenFolder: shared, excludingWriter: nil)
            let preview = SharingWorkspace.previewPersonalImport(localRecords: [], localNotes: [:], payloads: found.files,
                                                                 archiveRevision: 0, metadataRevision: 0, includeNotes: true)
            expect(preview.items.count == records.count && preview.notes.count == records.count && preview.notices.isEmpty,
                   "after a failed send \(preview.items.count) sessions and \(preview.notes.count) notes read, \(preview.notices)", &problems)

            // More than another Mac reads at once is refused before a file is touched.
            do {
                try SharingWorkspaceFiles.writePersonal(second, chosenFolder: shared, budget: 2_500_000)
                problems.append("a send past the limit went out")
            } catch {
                expect(error.localizedDescription.contains("Nothing was sent") && error.localizedDescription.contains("without notes"),
                       "the refusal reads “\(error.localizedDescription)”", &problems)
            }
            expect(state() == sent, "a refused send changed the folder: \(names(in: root))", &problems)

            try SharingWorkspaceFiles.writePersonal(second, chosenFolder: shared)
            let left = Set(names(in: root)).intersection(sent.keys)
            expect(left == [lead.lastPathComponent], "files of the send before stayed: \(left)", &problems)
        } catch { problems.append("the fixture failed: \(error)") }
        return problems
    }

    private static func sendsReadInTurn() -> [String] {
        var problems: [String] = []
        let (records, notes) = longHistory()
        let shared = folder()
        // Two Macs that had not seen each other's files: each send fits a reading, and both together do not.
        do {
            for half in [records.prefix(3_000), records.suffix(3_000)] {
                try SharingWorkspaceFiles.writePersonal(
                    payload(half.map(SharingWorkspace.portable), notes: half.map { .init(recordID: $0.id, text: notes[$0.id] ?? "") }),
                    chosenFolder: shared, budget: 3_000_000)
            }
            expect(names(in: SharingWorkspaceFiles.personalRoot(in: shared)).count == 4, "the fixture is not two sends of two files", &problems)
            var skipping: Set<String> = []
            var read = Set<UUID>()
            for turn in 1...2 {
                let found = try SharingWorkspaceFiles.readPersonalFiles(chosenFolder: shared, excludingWriter: nil, skipping: skipping,
                                                                        budget: 3_000_000)
                let preview = SharingWorkspace.previewPersonalImport(
                    localRecords: [], localNotes: [:], payloads: found.files, archiveRevision: 0, metadataRevision: 0,
                    includeNotes: true, skippedFiles: found.skipped)
                expect(preview.items.count == 3_000 && preview.notes.count == 3_000 && preview.canApply,
                       "reading \(turn) gave \(preview.items.count) sessions and \(preview.notes.count) notes", &problems)
                expect(found.next.isEmpty == (turn == 2) && preview.notices.count == (turn == 1 ? 1 : 0)
                       && preview.notices.allSatisfy { $0.contains("Look for Updates again") },
                       "reading \(turn) says \(preview.notices), \(found.next.count) to pass over", &problems)
                read.formUnion(preview.items.map(\.sessionID))
                skipping = found.next
            }
            expect(read == Set(records.map(\.id)), "\(read.count) of \(records.count) sessions were ever offered", &problems)
            let whole = try SharingWorkspaceFiles.readPersonalFiles(chosenFolder: shared, excludingWriter: nil)
            expect(whole.files.count == 4 && whole.next.isEmpty && whole.skipped.isEmpty, "a folder that fits was read in turns", &problems)
        } catch { problems.append("the fixture failed: \(error)") }
        return problems
    }

    private static func lastRemovalIsSent() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let only = session("Zebra interview", hour: 5)
            let a = makeMac([only], notes: [only.id: "Private zebra remark"]), b = makeMac([only])
            defer { a.cleanup(); b.cleanup() }
            let shared = folder()
            expect(!SharingWorkspace.PersonalExportPreview(destinationPath: "", destinationIdentity: "", includeNotes: false, payload: payload([]),
                                                           sessionLines: [], noteCount: 0, excluded: [], warnings: []).canSend,
                   "a history with nothing in it can be sent", &problems)
            if let failure = send(a, to: shared) { return ["the first send failed: \(failure)"] }
            expect(a.store.removeSession(ActivitySnapshotChecks.daySession([only])), "not removed: \(a.store.correctionError ?? "")", &problems)
            if let failure = send(a, to: shared) { problems.append("removing the last session could not be sent: \(failure)") }
            for text in ["Zebra interview", "Private zebra remark"] {
                expect(files(under: shared, holding: text).isEmpty, "“\(text)” is still in the folder", &problems)
            }
            let rows = look(b, in: shared)?.items.map(\.kind)
            expect(rows == [.removeLocal], "the other Mac was offered \(String(describing: rows))", &problems)
            return problems
        }
    }

    private static func removalAsksAboutNote() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let gone = session("Zebra interview", hour: 0.75), kept = session("Kept", hour: 5)
            let a = makeMac([gone, kept]), b = makeMac([gone, kept])
            defer { a.cleanup(); b.cleanup() }
            let shared = folder()
            expect(a.store.removeSession(ActivitySnapshotChecks.daySession([gone])), "not removed: \(a.store.correctionError ?? "")", &problems)
            if let failure = send(a, to: shared) { return ["the send failed: \(failure)"] }
            guard var ticked = look(b, in: shared), let index = ticked.items.firstIndex(where: { $0.kind == .removeLocal }) else {
                return problems + ["the removal was not offered"]
            }
            expect(ticked.items[index].alsoRemoves == nil, "a note nobody wrote was named", &problems)
            ticked.items[index].choice = .keepBoth

            // A note written here since is named, and has to be agreed to.
            _ = b.store.metadataArchive.saveNote("Written on B later", for: gone.id)
            expect(b.store.whyStale(ticked) != nil, "a note added since left the preview as it was", &problems)
            guard let fresh = look(b, in: shared) else { return problems + ["B could not look again"] }
            var asked = SharingWorkspace.carryingChoices(from: ticked, to: fresh)
            guard let row = asked.items.firstIndex(where: { $0.kind == .removeLocal }) else { return problems + ["the removal went away"] }
            expect(asked.items[row].choice == .skip && asked.items[row].alsoRemoves == "its note" && asked.items[row].reason.contains("the note it has on this Mac"),
                   "a removal that takes a note reads “\(asked.items[row].reason)”, \(asked.items[row].choice)", &problems)

            // Continued since the preview: the session is one again with the stretch being removed.
            asked.items[row].choice = .keepBoth
            expect(b.store.whyStale(asked) == nil, "the preview was stale before anything changed", &problems)
            b.store.continueSession(ActivitySnapshotChecks.daySession([gone]))
            expect(b.store.engine.state != .idle && b.store.engine.activeThreadID == gone.threadID, "the fixture could not continue the session", &problems)
            expect(b.store.applyPersonalImport(asked) != nil && b.store.engine.archive.records.contains(gone),
                   "an open preview removed a stretch of the running session", &problems)
            expect(look(b, in: shared)?.items.contains { $0.kind == .removeLocal } == false, "a running session was offered for removal", &problems)
            return problems
        }
    }

    private static func removalTravels() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let gone = session("Zebra interview", hour: 5), edited = session("Report", hour: 3), kept = session("Kept", hour: 1)
            let a = makeMac([gone, edited, kept]), b = makeMac([gone, edited, kept], notes: [gone.id: "Remark on B"])
            defer { a.cleanup(); b.cleanup() }
            let shared = folder()
            if let failure = send(a, to: shared) ?? send(b, to: shared) { return ["the first sends failed: \(failure)"] }
            for record in [gone, edited] {
                expect(a.store.removeSession(ActivitySnapshotChecks.daySession([record])), "not removed: \(a.store.correctionError ?? "")", &problems)
            }
            @MainActor func row(_ id: UUID, on mac: Mac) -> SharingWorkspace.ImportItem? { look(mac, in: shared)?.items.first { $0.sessionID == id } }

            // B's older copy must not put it back, now or once A has let go of the session itself.
            expect(row(gone.id, on: a)?.choice == .skip, "a removed session came back ticked", &problems)
            a.clock.advance(8 * 86_400)
            a.store.refresh()
            expect(files(under: a.folder, holding: "Zebra interview").isEmpty, "the removed session was not erased", &problems)
            let later = row(gone.id, on: a)
            expect(later?.choice == .skip && later?.reason.contains("You removed this session") == true,
                   "eight days later the removed session was \(String(describing: later?.choice)): \(later?.reason ?? "no row")", &problems)

            // B changed the other one since, which is newer than the removal.
            var changed = edited
            changed.name = "Report, second draft"
            expect(b.store.engine.archive.edit(removing: [edited], adding: [changed]) == nil, "the fixture could not edit", &problems)
            if let failure = send(a, to: shared) { problems.append("sending after a removal failed: \(failure)") }
            let holding = files(under: SharingWorkspaceFiles.personalRoot(in: shared), holding: "Zebra interview")
            expect(holding.count == 1, "the Mac that removed the session still sends its name: \(holding)", &problems)
            guard var preview = look(b, in: shared) else { return problems + ["B could not look"] }
            expect(!preview.items.contains { $0.kind == .removeLocal && $0.sessionID == edited.id },
                   "a removal elsewhere was offered against a newer edit", &problems)
            guard let index = preview.items.firstIndex(where: { $0.sessionID == gone.id }), preview.items[index].kind == .removeLocal else {
                return problems + ["the removal was not offered on the other Mac: \(preview.items.map(\.kind))"]
            }
            expect(preview.items[index].choice == .skip && !preview.canApply, "a removal was ticked without being asked for", &problems)
            preview.items[index].choice = .keepBoth
            if let failure = b.store.applyPersonalImport(preview) { problems.append("the removal was refused: \(failure)") }
            expect(Set(b.store.engine.archive.records.map(\.id)) == [edited.id, kept.id], "the removal left \(b.store.engine.archive.records.map(\.name))", &problems)
            if let failure = b.store.undoPersonalImport() { problems.append("the removal could not be undone: \(failure)") }
            expect(b.store.engine.archive.records.contains(gone) && b.store.metadataArchive.metadata(for: gone.id)?.note == "Remark on B",
                   "undoing a synced removal lost the session or its note", &problems)

            // Taken again, it goes for good a week later.
            guard var again = look(b, in: shared), let at = again.items.firstIndex(where: { $0.kind == .removeLocal }) else {
                return problems + ["the removal was not offered again after Undo"]
            }
            again.items[at].choice = .keepBoth
            expect(b.store.applyPersonalImport(again) == nil, "the removal was refused the second time", &problems)
            b.clock.advance(8 * 86_400)
            b.store.refresh()
            for text in ["Zebra interview", "Remark on B"] {
                expect(files(under: b.folder, holding: text).isEmpty,
                       "“\(text)” is still in \(files(under: b.folder, holding: text)) on the other Mac", &problems)
            }
            return problems
        }
    }

    private static func categoryTravels() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            defer { WorkTypeCatalog.shared.apply(customisations: []) }
            let errands = WorkTypeDefinition(id: "custom-\(UUID().uuidString)", name: "Errands", symbolName: "cart", hue: .teal,
                                             remindsBreaks: false, countsTowardFocus: false)
            let type = WorkType(rawValue: errands.id)
            let a = makeMac([session("Shopping", hour: 5, type: type), session("Design", hour: 3)])
            defer { a.cleanup() }
            a.store.engine.store.workTypeDefinitions = [errands]
            let shared = folder()
            if let failure = send(a, to: shared) { return ["the send failed: \(failure)"] }

            // The catalogue is one for the process: the second Mac starts with its own, where the name is taken.
            let b = makeMac()
            defer { b.cleanup() }
            let own = WorkTypeDefinition(id: "custom-own", name: "Errands", symbolName: "house", hue: .red)
            b.store.engine.store.workTypeDefinitions = [own]
            expect(type.countsAsFocus, "the fixture already knows the category", &problems)
            guard let preview = look(b, in: shared) else { return problems + ["B could not look"] }
            expect(preview.newCategories.map(\.name) == ["Errands"], "the preview names \(preview.newCategories.map(\.name))", &problems)
            if let failure = b.store.applyPersonalImport(preview) { problems.append("the import failed: \(failure)") }
            let definitions = b.store.engine.store.workTypeDefinitions
            let arrived = definitions.first { $0.id == errands.id }
            expect(arrived?.name == "Errands 2" && arrived?.countsTowardFocus == false && arrived?.remindsBreaks == false
                   && definitions.contains(own), "the category arrived as \(String(describing: arrived))", &problems)
            let focused = b.store.engine.archive.records.filter(\.workType.countsAsFocus)
            expect(focused.map(\.name) == ["Design"], "counted as focus: \(focused.map(\.name))", &problems)
            return problems
        }
    }

    private static func focusRulesTravel() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            defer { WorkTypeCatalog.shared.apply(customisations: []) }
            // Both stopped counting this morning, so what was done yesterday still counts.
            let today = Calendar.current.startOfDay(for: clockStart)
            let change = [FocusRuleChange(from: today, countedBefore: true)]
            var errands = WorkTypeDefinition(id: "custom-\(UUID().uuidString)", name: "Errands", symbolName: "cart", hue: .teal,
                                             countsTowardFocus: false)
            errands.focusRuleChanges = change
            guard var learning = WorkTypeCatalog.builtInDefinitions.first(where: { $0.id == WorkType.learning.rawValue }) else { return ["no Learning"] }
            learning.countsTowardFocus = false
            learning.focusRuleChanges = change
            let type = WorkType(rawValue: errands.id)
            let a = makeMac([session("Yesterday", hour: 30, type: type), session("Course", hour: 3, type: .learning),
                             session("Today", hour: 1, type: type)])
            let b = makeMac()
            defer { a.cleanup(); b.cleanup() }
            @MainActor func focused() -> [String] { b.store.engine.archive.records.filter(\.countsAsFocus).map(\.name).sorted() }
            let shared = folder()
            a.store.engine.store.workTypeDefinitions = [errands, learning]
            if let failure = send(a, to: shared) { return ["the send failed: \(failure)"] }

            // The catalogue is one for the process: each Mac's own goes in before that Mac is asked.
            b.store.engine.store.workTypeDefinitions = []
            guard let preview = look(b, in: shared) else { return problems + ["B could not look"] }
            expect(preview.newCategories.map(\.name) == ["Errands"] && preview.focusRules.map(\.name) == ["Learning"]
                   && !preview.focusRules.contains(where: \.isAccepted),
                   "the first import asks about \(preview.focusRules.map(\.name)), adds \(preview.newCategories.map(\.name))", &problems)
            if let failure = b.store.applyPersonalImport(preview) { problems.append("the import failed: \(failure)") }
            expect(focused() == ["Course", "Yesterday"], "after the first import these count: \(focused())", &problems)

            // Errands counts every day again on the first Mac; the other one knows it by now.
            let mine = b.store.engine.store.workTypeDefinitions
            errands.countsTowardFocus = true
            errands.focusRuleChanges = nil
            a.clock.advance(60)
            a.store.engine.store.workTypeDefinitions = [errands, learning]
            if let failure = send(a, to: shared) { problems.append("the second send failed: \(failure)") }
            b.store.engine.store.workTypeDefinitions = mine
            guard var second = look(b, in: shared) else { return problems + ["B could not look again"] }
            expect(Set(second.focusRules.map(\.name)) == ["Errands", "Learning"] && !second.canApply,
                   "the second import asks about \(second.focusRules.map(\.name))", &problems)
            for index in second.focusRules.indices { second.focusRules[index].isAccepted = true }
            expect(SharingWorkspace.carryingChoices(from: second, to: second).focusRules == second.focusRules && second.canApply,
                   "an accepted rule was not kept", &problems)
            // Learning is changed here after that was accepted: it counts now as it did, and yesterday's days do not.
            var edited = learning
            edited.countsTowardFocus = true
            edited.focusRuleChanges = [FocusRuleChange(from: today, countedBefore: false)]
            b.store.engine.store.workTypeDefinitions = mine.filter { $0.id != learning.id } + [edited]
            expect(b.store.applyPersonalImport(second)?.contains("Learning") == true
                   && b.store.engine.store.workTypeDefinitions.contains(edited),
                   "an old acceptance replaced a newer rule on this Mac", &problems)
            if let fresh = look(b, in: shared) {
                let kept = SharingWorkspace.carryingChoices(from: second, to: fresh).focusRules.filter(\.isAccepted).map(\.name)
                expect(kept == ["Errands"], "accepted rules carried on: \(kept)", &problems)
            }
            b.store.engine.store.workTypeDefinitions = mine
            if let failure = b.store.applyPersonalImport(second) { problems.append("the rules were not taken: \(failure)") }
            expect(focused() == ["Today", "Yesterday"], "after taking the rules these count: \(focused())", &problems)
            expect(look(b, in: shared)?.focusRules.isEmpty == true, "a rule both Macs have was asked about again", &problems)

            // A category changed after the preview is not sent as it was.
            guard let out = b.store.previewPersonalExport(includeNotes: false).0 else { return problems + ["B has no export preview"] }
            b.store.engine.store.workTypeDefinitions = mine
            expect(b.store.sendPersonalSync(out)?.contains("category changed") == true, "an old category rule was sent", &problems)
            return problems
        }
    }

    private static func incompleteExport() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let records = [session("First", hour: 9), session("Second", hour: 7), session("Third", hour: 5)]
            enum Damage { case history, notes, journal }
            for damage in [Damage.history, .notes, .journal] {
                let shared = folder()
                let mac = makeMac(records, notes: [records[0].id: "Saved remark"])
                defer { mac.cleanup() }
                guard send(mac, to: shared) == nil,
                      let preview = mac.store.previewPersonalExport(includeNotes: true).0 else {
                    return ["could not seed the full export"]
                }
                let root = SharingWorkspaceFiles.personalRoot(in: shared)
                let original = names(in: root).compactMap { try? Data(contentsOf: root.appendingPathComponent($0)) }
                guard !original.isEmpty else { return ["the fixture did not send any files"] }
                do {
                    switch damage {
                    case .notes:
                        try Data("unreadable".utf8).write(to: mac.folder.appendingPathComponent("session-metadata.json"))
                    case .journal:
                        let file = mac.folder.appendingPathComponent("session-metadata-journal.jsonl")
                        try Data("broken line\n".utf8).write(to: file)
                    case .history:
                        let data = try JSONEncoder().encode(records)
                        try data.dropLast(40).write(to: mac.folder.appendingPathComponent("sessions.json"))
                    }
                } catch { return ["could not prepare the damaged copy: \(error)"] }
                let next = makeMac(in: mac.folder)
                defer { next.cleanup() }
                let refused = next.store.previewPersonalExport(includeNotes: true)
                expect(refused.0 == nil && refused.1 != nil, "incomplete export offered after damage to \(damage)", &problems)
                expect(next.store.sendPersonalSync(preview) != nil, "old preview replaced the complete export", &problems)
                if let partial = refused.0 { _ = next.store.sendPersonalSync(partial) }
                let after = names(in: root).compactMap { try? Data(contentsOf: root.appendingPathComponent($0)) }
                expect(original == after, "the prior send changed after a read failure", &problems)
                if damage == .journal {
                    expect(!next.store.metadataArchive.isReadOnly && next.store.metadataArchive.hasUnsettledJournal,
                           "damaged journal did not produce a writable partial recovery", &problems)
                    expect(next.store.previewPersonalExport(includeNotes: false).0 != nil,
                           "omitting notes should not depend on the journal", &problems)
                    _ = next.store.bringBackSetAsideCopies()
                    expect(next.store.previewPersonalExport(includeNotes: true).0 != nil,
                           "the settled note journal still blocked Send", &problems)
                }
            }
            return problems
        }
    }

    private static func undoConflict() -> [String] {
        MainActor.assumeIsolated {
            let local = session("Plan", hour: 4), mac = makeMac([local])
            defer { mac.cleanup() }
            var other = SharingWorkspace.portable(local)
            other.name = "Another plan"
            let source = [("other.json", payload([other]))]
            var preview = mac.store.previewPersonalImport(payloads: source, includeNotes: false)
            guard preview.items.first?.kind == .conflict else { return ["expected an initial conflict"] }
            preview.items[0].choice = .keepBoth
            if let failure = mac.store.applyPersonalImport(preview) { return [failure] }
            let reopened = makeMac(in: mac.folder)
            defer { reopened.cleanup() }
            // Refuse only the decision write. Restore its original bytes so
            // recovery must actually reverse Keep Both on the next launch.
            let state = mac.folder.appendingPathComponent(SharingMemory.fileName)
            let manager = FileManager.default
            do {
                let before = try Data(contentsOf: state)
                let settled = reopened.store.previewPersonalImport(payloads: source, includeNotes: false)
                guard settled.items.first?.kind == .duplicate else { return ["missing Keep Both choice"] }
                try manager.removeItem(at: state)
                try manager.createDirectory(at: state, withIntermediateDirectories: false)
                guard reopened.store.undoPersonalImport() != nil, reopened.store.hasPendingImport else {
                    return ["Undo reported success or lost its pending receipt after a refused decision write"]
                }
                try manager.removeItem(at: state)
                try before.write(to: state)
            } catch { return ["could not interrupt the Undo fixture: \(error)"] }
            let retry = makeMac(in: mac.folder)
            defer { retry.cleanup() }
            if let failure = retry.store.recoverSharingIfNeeded() { return [failure] }
            guard !retry.store.hasPendingImport else { return ["Undo still pending after recovery"] }
            let again = makeMac(in: mac.folder)
            defer { again.cleanup() }
            let result = again.store.previewPersonalImport(payloads: source, includeNotes: false)
            return result.items.first?.kind == .conflict && again.store.engine.archive.records == [local]
                ? [] : ["Undo left \(result.items.map(\.kind)) and \(again.store.engine.archive.records.count) sessions"]
        }
    }

    private static func syncedErasure() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for subsequent in [false, true] {
                let original = session("Original title", hour: 5), kept = session("Still here", hour: 3)
                let mac = makeMac([original, kept], notes: [original.id: "Private entry"])
                defer { mac.cleanup() }
                guard mac.store.renameSession(ActivitySnapshotChecks.daySession([original]), to: "Changed title"),
                      let changed = mac.store.engine.archive.records.first(where: { $0.id == original.id })
                else { return ["the rename failed"] }
                var deletion = payload([])
                deletion.removed = [.init(changed, removedAt: mac.clock.value)]
                var preview = mac.store.previewPersonalImport(payloads: [("other.json", deletion)], includeNotes: false)
                guard let i = preview.items.firstIndex(where: { $0.kind == .removeLocal }) else {
                    return ["no removal in \(preview.items.map(\.kind))"]
                }
                preview.items[i].choice = .keepBoth
                let state = mac.folder.appendingPathComponent(SharingMemory.fileName)
                if !subsequent {
                    do { try FileManager.default.createDirectory(at: state, withIntermediateDirectories: false) }
                    catch { return ["could not simulate refusal: \(error)"] }
                }
                let error = mac.store.applyPersonalImport(preview)
                if subsequent {
                    if let error { return [error] }
                } else {
                    expect(error != nil && mac.store.hasPendingImport, "sync forgot the refused state write", &problems)
                    do { try FileManager.default.removeItem(at: state) }
                    catch { return ["could not restore writes: \(error)"] }
                    if let failure = mac.store.recoverSharingIfNeeded() { return [failure] }
                }
                expect(!mac.store.hasPendingImport && SharingMemory(directory: mac.folder).removedIDs.contains(original.id),
                       "recovery did not durably remember the removal", &problems)
                if subsequent {
                    let next = payload([SharingWorkspace.portable(session("Fresh work", hour: 1))])
                    let more = mac.store.previewPersonalImport(payloads: [("next.json", next)], includeNotes: false)
                    if let failure = mac.store.applyPersonalImport(more) { return [failure] }
                }
                let reopened = makeMac(in: mac.folder)
                defer { reopened.cleanup() }
                reopened.clock.advance(SessionStoreCorrectionState.removalUndoPeriod + 60)
                reopened.store.refresh()
                for title in ["Original title", "Changed title", "Private entry"] {
                    let files = files(under: mac.folder, holding: title)
                    expect(files.isEmpty, "\(title) survived expiry in \(files), later import \(subsequent)", &problems)
                }
                if subsequent {
                    expect(reopened.store.undoPersonalImport() == nil && reopened.store.engine.archive.records == [kept],
                           "expiry invalidated the unrelated newer import", &problems)
                }
            }
            return problems
        }
    }

    private static func conflictsSettle() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let first = session("Plan", hour: 5), second = session("Draft", hour: 3)
            let mac = makeMac([first, second])
            defer { mac.cleanup() }
            _ = mac.store.chooseSharingFolder(folder(), personal: true)
            var theirs = [first, second].map(SharingWorkspace.portable)
            theirs[0].name = "Plan B"
            theirs[1].name = "Draft B"
            @MainActor func preview() -> SharingWorkspace.ImportPreview {
                mac.store.previewPersonalImport(payloads: [("other.json", payload(theirs))], includeNotes: false)
            }
            var asked = preview()
            expect(asked.items.map(\.kind) == [.conflict, .conflict] && !asked.canApply && asked.settlesConflict,
                   "the fixture gave \(asked.items.map(\.kind))", &problems)
            guard let both = asked.items.firstIndex(where: { $0.sessionID == second.id }) else { return problems + ["no second row"] }
            asked.items[both].choice = .keepBoth
            if let failure = mac.store.applyPersonalImport(asked) { problems.append("keeping both failed: \(failure)") }
            expect(mac.store.engine.archive.records.count == 3, "keeping both made \(mac.store.engine.archive.records.count) sessions of 2", &problems)
            var again = preview()
            expect(!again.items.contains { $0.kind == .conflict }, "a settled conflict returned: \(again.items.map(\.reason))", &problems)
            for index in again.items.indices { again.items[index].choice = .keepBoth }
            _ = mac.store.applyPersonalImport(again)
            expect(mac.store.engine.archive.records.count == 3, "keeping both again added another copy", &problems)

            // A change on either side asks again, and says which is newer when both are known.
            theirs[0].name = "Plan C"
            theirs[0].editedAt = clockStart
            expect(preview().items.first { $0.sessionID == first.id }?.kind == .conflict, "a newer version was never shown", &problems)
            expect(SharingMemory(directory: mac.folder).settled.count == 2, "the choices would not outlive a relaunch", &problems)
            return problems
        }
    }

    private static func choicesSurvive() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let ours = session("Plan", hour: 5), mac = makeMac([ours])
            defer { mac.cleanup() }
            let shared = folder()
            var theirs = SharingWorkspace.portable(ours)
            theirs.name = "Plan, theirs"
            let extra = session("Extra", hour: 9)
            do {
                try SharingWorkspaceFiles.writePersonal(payload([SharingWorkspace.portable(extra), theirs]), chosenFolder: shared)
            } catch { return ["the fixture failed: \(error)"] }
            guard mac.store.chooseSharingFolder(shared, personal: true) == nil else { return ["no folder"] }
            let model = SharingWorkspaceModel(store: mac.store)
            model.reloadSettings()
            guard mainQueueReady(&problems) else { return problems }
            model.lookForPersonalUpdates()
            let deadline = Date().addingTimeInterval(10)
            while model.isBusy, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            guard model.importPreview?.items.count == 2 else { return ["no preview: \(model.status ?? "no reason")"] }
            model.choiceBinding(for: ours.id).wrappedValue = .takeIncoming
            model.includeBinding(for: extra.id).wrappedValue = false

            // A session ends while the preview is open.
            expect(mac.store.engine.archive.append(session("Just ended", hour: 1)) == nil, "the fixture could not add", &problems)
            model.confirmImport()
            let choices = Dictionary(uniqueKeysWithValues: (model.importPreview?.items ?? []).map { ($0.sessionID, $0.choice) })
            expect(choices == [ours.id: .takeIncoming, extra.id: .skip] && !model.statusIsError,
                   "the choices became \(choices): \(model.status ?? "")", &problems)
            expect(mac.store.engine.archive.records.contains(ours), "a preview that was out of date was applied", &problems)
            model.confirmImport()
            expect(mac.store.engine.archive.records.first { $0.id == ours.id }?.name == "Plan, theirs"
                   && mac.store.engine.archive.records.count == 2,
                   "the second press did not apply it: \(model.status ?? "")", &problems)
            return problems
        }
    }

    private static func badFileIsSkipped() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let shared = folder(), outside = folder()
            let root = SharingWorkspaceFiles.personalRoot(in: shared)
            do {
                try SharingWorkspaceFiles.writePersonal(payload([SharingWorkspace.portable(session("Good", hour: 3))]), chosenFolder: shared)
                try Data("[[[[ not a payload".utf8).write(to: root.appendingPathComponent("personal-0.json"))
                try Data(repeating: UInt8(ascii: " "), count: SharingWorkspace.maxFileBytes + 1).write(to: root.appendingPathComponent("personal-1.json"))
                try Data(#"{"format":"daybook-personal-sync","version":1,"writerID":"x","exportedAt":1e400,"sessions":[],"notes":[]}"#.utf8)
                    .write(to: root.appendingPathComponent("personal-2.json"))
                let secret = outside.appendingPathComponent("secret.json")
                let planted = payload([SharingWorkspace.portable(session("From outside", hour: 4))])
                try SharingWorkspace.encoder().encode(planted).write(to: secret)
                try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("personal-3.json"), withDestinationURL: secret)
                let found = try SharingWorkspaceFiles.readPersonalFiles(chosenFolder: shared, excludingWriter: nil)
                expect(found.files.flatMap(\.payload.sessions).map(\.name) == ["Good"], "the good file was lost, or a link was followed: \(found.files.count)", &problems)
                expect(found.skipped.count == 4 && zip(found.skipped, 0..<4).allSatisfy { $0.contains("personal-\($1).json") },
                       "the message does not name the files: \(found.skipped)", &problems)
            } catch { problems.append("a bad file stopped the good one: \(error.localizedDescription)") }
            let mac = makeMac()
            defer { mac.cleanup() }
            let preview = look(mac, in: shared)
            expect(preview?.items.map(\.kind) == [.add] && preview?.notices.count == 4 && preview?.canApply == true,
                   "the preview shows \(preview?.items.count ?? 0) sessions, \(preview?.notices ?? [])", &problems)
            return problems
        }
    }

    private static func longNoteStaysBehind() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let talker = session("Talker", hour: 5), named = session(String(repeating: "n", count: 300), hour: 3), plain = session("Plain", hour: 1)
            let mac = makeMac([talker, named, plain], notes: [talker.id: String(repeating: "word ", count: 2_000), plain.id: "Short"])
            defer { mac.cleanup() }
            let shared = folder()
            guard mac.store.chooseSharingFolder(shared, personal: true) == nil,
                  let preview = mac.store.previewPersonalExport(includeNotes: true).0 else { return ["no preview"] }
            expect(preview.canSend, "one long note stops the whole send: \(preview.excluded)", &problems)
            expect(preview.excluded.count == 2 && preview.excluded.contains { $0.contains("“Talker”") },
                   "the preview does not say which: \(preview.excluded)", &problems)
            expect(Set(preview.payload.sessions.map(\.id)) == [talker.id, plain.id] && preview.payload.notes.map(\.recordID) == [plain.id],
                   "sent \(preview.payload.sessions.map(\.name)) with \(preview.payload.notes.count) notes", &problems)
            if let failure = mac.store.sendPersonalSync(preview) { problems.append("the rest was not sent: \(failure)") }
            return problems
        }
    }

    private static func copiedMacGetsIdentity() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let mac = makeMac([session("Here", hour: 3)])
            defer { mac.cleanup() }
            guard var settings = mac.store.sharingSettings().0, let machine = settings.machine else { return ["no sync settings, or no machine"] }
            expect(mac.store.sharingSettings().0?.personalWriterID == settings.personalWriterID, "the identity does not last", &problems)
            let copied = settings.personalWriterID
            settings.machine = "0123456789abcdef"
            expect(mac.store.saveSharingSettings(settings) == nil, "the fixture could not save", &problems)
            let own = mac.store.sharingSettings().0
            expect(own?.personalWriterID != copied && own?.machine == machine, "a copied data folder kept the other Mac's identity", &problems)

            // From before Macs were named: the other one's file is under this one's name.
            settings.machine = nil
            expect(mac.store.saveSharingSettings(settings) == nil, "the fixture could not save", &problems)
            let shared = folder()
            var theirs = payload([SharingWorkspace.portable(session("There", hour: 6))], writer: copied)
            theirs.machine = "0123456789abcdef"
            do { try SharingWorkspaceFiles.writePersonal(theirs, chosenFolder: shared) } catch { return problems + ["\(error)"] }
            expect(look(mac, in: shared)?.items.map(\.incoming?.name) == ["There"], "the other Mac's file was passed over as this one's own", &problems)
            expect(send(mac, to: shared) == nil, "the send failed", &problems)
            expect(names(in: SharingWorkspaceFiles.personalRoot(in: shared)).count == 2, "one Mac wrote over the other's file", &problems)
            return problems
        }
    }

    /// `folder` as this build knows iCloud Drive: the App Store app sees only its own container's Documents.
    private static func iCloudDrive(at folder: URL) -> URL {
        #if MAS_BUILD
        let container = DataBackup.iCloudContainerIdentifier.replacingOccurrences(of: ".", with: "~")
        return folder.appendingPathComponent(container, isDirectory: true).appendingPathComponent("Documents", isDirectory: true)
        #else
        return folder
        #endif
    }

    private static func iCloudFolders() -> [String] {
        var problems: [String] = []
        let cloud = iCloudDrive(at: folder()), data = folder()
        let other = cloud.appendingPathComponent("Office", isDirectory: true)
        let inTeam = cloud.appendingPathComponent(SharingWorkspace.teamFolderName, isDirectory: true)
        for url in [other, inTeam] { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        func refused(_ url: URL, personal: Bool, beside: URL) -> SharingWorkspaceError? {
            SharingWorkspaceFiles.validateChosenFolder(url, personal: personal, dataDirectory: data, otherFolder: beside, iCloudRoot: cloud)
        }
        expect(refused(other, personal: false, beside: cloud) == nil, "personal sync in iCloud Drive blocks a team folder in it", &problems)
        expect(refused(other, personal: true, beside: cloud) == nil, "team sharing in iCloud Drive blocks a personal folder in it", &problems)
        expect(refused(cloud, personal: true, beside: cloud) == nil, "both cannot use iCloud Drive itself", &problems)
        expect(refused(inTeam, personal: true, beside: cloud) != nil, "personal sync may sit inside the folder the team sees", &problems)
        expect(refused(other, personal: true, beside: other) == .sameFolder, "both may use one shared folder", &problems)
        return problems
    }

    private static func teamPermissions() -> [String] {
        var problems: [String] = []
        let shared = folder()
        func mode(_ url: URL) -> Int {
            ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? 0
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o775], ofItemAtPath: shared.path)
        let team = SharingWorkspace.teamPayload(records: [session("Work", hour: 3)], displayName: "Alex", calendar: SelfTest.gregorian,
                                                exportedAt: clockStart, includeCategories: false)
        do {
            let key = UUID()
            try SharingWorkspaceFiles.writeTeam(team, shareKey: key, chosenFolder: shared)
            try SharingWorkspaceFiles.writePersonal(payload([SharingWorkspace.portable(session("Mine", hour: 3))]), chosenFolder: shared)
            let root = SharingWorkspaceFiles.teamRoot(in: shared)
            expect(mode(root) == 0o775, "the team folder is \(String(mode(root), radix: 8))", &problems)
            let file = root.appendingPathComponent(SharingWorkspace.teamFileName(shareKey: key))
            expect(mode(file) & 0o644 == 0o644, "the team file is \(String(mode(file), radix: 8))", &problems)
            let personal = SharingWorkspaceFiles.personalRoot(in: shared)
            expect(mode(personal) == 0o700 && names(in: personal).allSatisfy { mode(personal.appendingPathComponent($0)) == 0o600 },
                   "personal sync is open to others", &problems)
        } catch { problems.append("the fixture failed: \(error)") }
        return problems
    }

    private static func teamWords() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let calendar = SelfTest.gregorian
            func summary(_ days: [String]) -> SharingWorkspace.TeamPayload {
                SharingWorkspace.TeamPayload(format: SharingWorkspace.teamFormat, version: 1, displayName: "Alex", exportedAt: clockStart,
                                             includeCategories: false, days: days.map {
                    SharingWorkspace.TeamDaySummary(day: $0, focusedSeconds: 3_600, restSeconds: 0, otherSeconds: 0, sessionCount: 1, categories: [])
                })
            }
            guard let now = SharingWorkspace.day("2026-10-20", calendar: calendar) else { return ["a day did not read"] }
            @MainActor func detail(_ days: [String]) -> String {
                SharingWorkspaceModel.contributionDetail(summary(days), now: now, calendar: calendar, locale: Locale(identifier: "en_AU"))
            }
            let three = detail(["2026-10-09", "2026-10-05", "2026-10-07"])
            expect(three.hasPrefix("3 days, 5 – 9 Oct, "), "a summary reads “\(three)”", &problems)
            let one = detail(["2026-10-05"])
            expect(one.contains("5 October") && !one.contains("–"), "one day reads “\(one)”", &problems)
            // The folder may be shared already, and Daybook cannot see that.
            let cloud = SharingWorkspaceModel.whoCanRead(iCloudDrive(at: DataBackup.iCloudDriveRoot).path)
            expect(cloud.contains("already shared with") && !cloud.contains("Only you")
                   && !SharingWorkspaceModel.whoCanRead(folder().path).contains("iCloud"), "the text on who can read a summary is wrong", &problems)
            return problems
        }
    }
}
