import Foundation

/// Launch recovery never acts on a history it could not read whole, and two
/// copies never share a data folder (Wave A4: H-15, H-16, H-17, H-18).
///
/// - H-15: a `sessions.json` with unreadable records keeps every session's
///   notes and power readings, on the recovery launch and on later ones.
/// - H-16: a read-only or partly read history leaves an interrupted sync
///   receipt, a pending correction with its owed work, and an away answer
///   exactly as they were.
/// - H-17: a past day is not frozen as missed at 0m while session history or
///   app use cannot be read, and is judged on the first launch that reads both.
/// - H-18: the instance lock is a plain owner-only file closed on exec that a
///   link cannot stand in for, and the rename migration neither follows links
///   nor moves a folder a running copy holds.
enum WaveA4RecoveryReadOnlyLockChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        var all: [(String, () -> [String])] = [
            ("H-15: Unreadable session records keep every session's notes and power readings",
             unreadableHistoryKeepsMetadata),
            ("H-15: A refused write-back of the readable sessions leaves history read-only",
             refusedWriteBackIsReadOnly),
            ("H-16: A read-only or partly read history keeps the interrupted sync receipt",
             degradedHistoryKeepsSyncReceipt),
            ("H-16: A read-only or partly read history keeps a pending correction and its owed work",
             degradedHistoryKeepsPendingCorrection),
            ("H-16: A read-only or partly read history keeps the away answer's receipt",
             degradedHistoryKeepsAwayReceipt),
            ("H-17: Unreadable sessions or app use never freeze a past day as missed, and it closes once both read",
             unreadableEvidenceLeavesPastDayOpen),
            ("H-18: The instance lock is owner-only, closed on exec, and never a link",
             instanceLockIsHardened),
        ]
        #if !MAS_BUILD
        all.append(("H-18: The rename migration never follows a link or moves a folder in use",
                    migrationRefusesLinksAndLiveFolders))
        #endif
        return all
    }

    private static let base = SelfTest.base

    // MARK: - Fixtures

    private enum Damage: CaseIterable {
        /// `sessions.json` is not JSON: set aside, and this launch reads none of it.
        case unreadableRecords
        /// `sessions.json` cannot be read at all: read-only.
        case readOnly
    }

    private static func damage(_ directory: URL, _ kind: Damage) {
        let manager = FileManager.default
        let file = directory.appendingPathComponent("sessions.json")
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try? manager.removeItem(at: file)
        switch kind {
        case .unreadableRecords:
            try? Data("not a list of sessions".utf8).write(to: file)
        case .readOnly:
            // A folder in its place reads as an I/O error, whoever runs the check.
            try? manager.createDirectory(at: file, withIntermediateDirectories: true)
        }
    }

    private static func write(_ records: [SessionRecord], in directory: URL) {
        let manager = FileManager.default
        let file = directory.appendingPathComponent("sessions.json")
        try? manager.removeItem(at: file)
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(records) { try? data.write(to: file) }
    }

    private static func record(_ name: String, at offset: TimeInterval, seconds: TimeInterval = 1_800) -> SessionRecord {
        SessionRecord(name: name, workType: .deepWork, start: base.addingTimeInterval(offset),
                      end: base.addingTimeInterval(offset + seconds), workSeconds: seconds)
    }

    private static func reading(at offset: TimeInterval) -> PowerObservation {
        PowerObservation(timestamp: base.addingTimeInterval(offset), source: .battery,
                         percentage: 80, charging: .notCharging)
    }

    private static func withDefaults(_ name: String, _ body: (PersistenceStore) -> [String]) -> [String] {
        let suite = "fc-selftest-wavea4-\(name)-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
        defer { MemoryDefaults.remove(named: suite) }
        let persistence = PersistenceStore(defaults: defaults)
        persistence.removeAll()
        return body(persistence)
    }

    // MARK: - H-15

    private static func unreadableHistoryKeepsMetadata() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let directory = SelfTest.scratchDirectory()
            let kept = record("Kept", at: 0)
            let damaged = record("Damaged", at: 3_600)
            let orphan = UUID()
            // Notes and readings for both sessions, and for one no history names.
            let setup = SessionMetadataArchive(directory: directory)
            _ = setup.saveNote("Kept note", for: kept.id)
            _ = setup.saveNote("Damaged note", for: damaged.id)
            _ = setup.appendPower(reading(at: 3_700), for: damaged.id)
            _ = setup.saveNote("Orphan note", for: orphan)

            // The second session no longer reads; its id is intact.
            guard let encoded = try? JSONEncoder().encode([kept, damaged]),
                  var elements = (try? JSONSerialization.jsonObject(with: encoded)) as? [[String: Any]] else {
                return ["could not build the fixture archive"]
            }
            elements[1]["workSeconds"] = "not a number"
            try? JSONSerialization.data(withJSONObject: elements)
                .write(to: directory.appendingPathComponent("sessions.json"))

            let recovery = withDefaults("h15") { persistence -> [String] in
                var found: [String] = []
                let archive = SessionArchive(directory: directory, now: { base })
                expect(archive.records.map(\.id) == [kept.id] && archive.hadUnreadableRecords && !archive.isReadOnly,
                       "the recovery launch reads the one good session, writable and marked as partly read, got "
                       + "\(archive.records.count) records, unreadable \(archive.hadUnreadableRecords)", &found)
                let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                           schedulesDwell: false, now: { base })
                let store = SessionStore(engine: engine, schedulesTicker: false,
                                         metadataArchive: SessionMetadataArchive(directory: directory), now: { base })
                store.refreshSessionMetadataRetention()
                return found
            }
            problems += recovery
            let afterRecovery = SessionMetadataArchive(directory: directory)
            expect(afterRecovery.metadata(for: damaged.id)?.note == "Damaged note",
                   "the recovery launch kept the unreadable session's note", &problems)
            expect(afterRecovery.metadata(for: damaged.id)?.power.count == 1,
                   "the recovery launch kept the unreadable session's power reading", &problems)
            expect(afterRecovery.metadata(for: orphan)?.note == "Orphan note",
                   "the recovery launch pruned nothing at all", &problems)

            // The next launch reads the recovered history whole. Retention runs
            // again, but the set-aside copy still names the damaged session.
            problems += withDefaults("h15-next") { persistence -> [String] in
                var found: [String] = []
                let archive = SessionArchive(directory: directory, now: { base.addingTimeInterval(60) })
                expect(!archive.isDegraded, "the relaunch reads the recovered history whole", &found)
                let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                           schedulesDwell: false, now: { base.addingTimeInterval(60) })
                let store = SessionStore(engine: engine, schedulesTicker: false,
                                         metadataArchive: SessionMetadataArchive(directory: directory),
                                         now: { base.addingTimeInterval(60) })
                store.refreshSessionMetadataRetention()
                return found
            }
            let afterRelaunch = SessionMetadataArchive(directory: directory)
            expect(afterRelaunch.metadata(for: damaged.id)?.note == "Damaged note"
                   && afterRelaunch.metadata(for: damaged.id)?.power.count == 1,
                   "a later launch kept the set-aside session's note and reading", &problems)
            expect(afterRelaunch.metadata(for: kept.id)?.note == "Kept note",
                   "a later launch kept the readable session's note", &problems)
            expect(afterRelaunch.metadata(for: orphan) == nil,
                   "a later launch still prunes a sidecar entry no history names", &problems)

            // A history that is not a list at all keeps everything on its recovery launch.
            let whole = SelfTest.scratchDirectory()
            let wholeMeta = SessionMetadataArchive(directory: whole)
            _ = wholeMeta.saveNote("Whole note", for: kept.id)
            damage(whole, .unreadableRecords)
            problems += withDefaults("h15-whole") { persistence -> [String] in
                let archive = SessionArchive(directory: whole, now: { base })
                let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                           schedulesDwell: false, now: { base })
                let store = SessionStore(engine: engine, schedulesTicker: false,
                                         metadataArchive: SessionMetadataArchive(directory: whole), now: { base })
                store.refreshSessionMetadataRetention()
                var found: [String] = []
                expect(archive.records.isEmpty && archive.hadUnreadableRecords,
                       "an archive that is not a list reads no sessions and is marked partly read", &found)
                return found
            }
            expect(SessionMetadataArchive(directory: whole).metadata(for: kept.id)?.note == "Whole note",
                   "an archive that is not a list kept every note on its recovery launch", &problems)
            return problems
        }
    }

    private static func refusedWriteBackIsReadOnly() -> [String] {
        var problems: [String] = []
        let directory = SelfTest.scratchDirectory()
        damage(directory, .unreadableRecords)
        let file = directory.appendingPathComponent("sessions.json")
        let original = try? Data(contentsOf: file)
        let archive = SessionArchive(directory: directory, now: { base }, writeOverride: { _ in "refused" })
        expect(archive.isReadOnly && archive.hadUnreadableRecords,
               "a refused write-back is read-only and partly read, got read-only \(archive.isReadOnly)", &problems)
        expect(archive.append(record("Later", at: 0)) != nil,
               "a read-only archive refuses a new session", &problems)
        expect((try? Data(contentsOf: file)) == original,
               "sessions.json keeps the original bytes after a refused write-back", &problems)
        return problems
    }

    // MARK: - H-16

    private static func degradedHistoryKeepsSyncReceipt() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for kind in Damage.allCases {
                let directory = SelfTest.scratchDirectory()
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let incoming = record("From the other Mac", at: 0)
                let pending = SharingWorkspace.PendingImport(
                    removing: [], adding: [incoming], notes: [], notesBefore: [:],
                    undo: SharingWorkspace.UndoReceipt(appliedAt: base, added: [incoming], replaced: [],
                                                       incomingReplacements: [], notes: [], notesBefore: [:]),
                    archiveApplied: false, notesApplied: false)
                do { try SharingWorkspaceFiles.savePending(pending, to: directory) } catch {
                    problems.append("\(kind): could not write the pending receipt: \(error)")
                    continue
                }
                damage(directory, kind)
                problems += withDefaults("h16-sync") { persistence -> [String] in
                    var found: [String] = []
                    let archive = SessionArchive(directory: directory, now: { base })
                    let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                               schedulesDwell: false, now: { base })
                    let store = SessionStore(engine: engine, schedulesTicker: false,
                                             metadataArchive: SessionMetadataArchive(directory: directory), now: { base })
                    let failure = store.recoverSharingIfNeeded()
                    let kept = (try? SharingWorkspaceFiles.loadPending(from: directory)) ?? nil
                    expect(kept == pending, "\(kind): the launch kept sharing-pending.json as it was", &found)
                    expect(failure != nil, "\(kind): recovery says why the sync waits", &found)
                    return found
                }
            }
            return problems
        }
    }

    private static func degradedHistoryKeepsPendingCorrection() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for kind in Damage.allCases {
                problems += withDefaults("h16-owed") { persistence -> [String] in
                    var found: [String] = []
                    let directory = SelfTest.scratchDirectory()
                    let discarded = record("Discarded", at: 0)
                    write([discarded], in: directory)
                    let archive = SessionArchive(directory: directory, now: { base })
                    let state = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                              schedulesDwell: false, now: { base }).snapshot()
                    // The discard's records are written; its journal entry is not finalised.
                    var saves = 0
                    let history = DecisionHistory(directory: directory, writeOverride: {
                        saves += 1
                        return saves >= 2 ? "refused" : nil
                    }, now: base)
                    let owed = OwedWork(steps: [.recordPower(record: discarded.id, samples: [reading(at: 60)])])
                    let result = history.commit(before: state, after: state, removing: [discarded], adding: [],
                                                archive: archive, operation: .discardStretch, owing: [owed])
                    guard case .committedAwaitingFinalisation = result else {
                        return ["\(kind): setup did not leave a pending correction, got \(result)"]
                    }
                    damage(directory, kind)

                    let degraded = SessionArchive(directory: directory, now: { base })
                    let reloaded = DecisionHistory(directory: directory, now: base)
                    expect(!reloaded.pendingAfterIsCommitted(in: degraded),
                           "\(kind): an empty addition is not taken as committed against an unread history", &found)
                    expect(reloaded.owed(in: degraded).isEmpty,
                           "\(kind): no owed work is offered while the history is unread", &found)
                    expect(reloaded.reconcile(archive: degraded) != nil && reloaded.document.pending != nil,
                           "\(kind): reconcile refuses and leaves the pending correction", &found)

                    let engine = SessionEngine(store: persistence, archive: degraded, ownBundleID: "fc.wavea4",
                                               schedulesDwell: false, now: { base })
                    let metadata = SessionMetadataArchive(directory: directory)
                    let store = SessionStore(engine: engine, schedulesTicker: false, metadataArchive: metadata,
                                             now: { base })
                    expect(store.settleOwedWork().contains(discarded.id),
                           "\(kind): the owed record stays held", &found)
                    expect(SessionMetadataArchive(directory: directory).metadata(for: discarded.id)?.power.isEmpty != false,
                           "\(kind): the owed step did not run against an unread history", &found)
                    let onDisk = DecisionHistory(directory: directory, now: base).document.pending
                    expect(onDisk?.owed == [owed] && onDisk?.removed.map(\.id) == [discarded.id],
                           "\(kind): correction-history.json still holds the pending correction and its owed work", &found)
                    return found
                }
            }
            return problems
        }
    }

    private static func degradedHistoryKeepsAwayReceipt() -> [String] {
        var problems: [String] = []
        for kind in Damage.allCases {
            problems += withDefaults("h16-away") { persistence -> [String] in
                var found: [String] = []
                persistence.breakThreshold = 15 * 60
                let clock = TestClock(base)
                let directory = SelfTest.scratchDirectory()
                let archive = SessionArchive(directory: directory, now: { clock.value })
                let first = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                          schedulesDwell: false, now: { clock.value })
                first.start(workType: .deepWork, intent: "Refactor")
                clock.advance(10 * 60)
                first.transition(on: .awayBegan(trigger: .screenLock))
                clock.advance(20 * 60)
                first.transition(on: .awayEnded)
                guard first.decide(.tookBreak, label: "Walk"), first.stop(),
                      let answered = first.lastAwayDecision, answered.decision == .tookBreak,
                      let inserted = answered.insertedRecord else {
                    return ["\(kind): setup did not record a break answer with its record"]
                }
                let snapshot = first.snapshot()
                // The legacy receipt path: no journal checkpoint to restore from.
                try? FileManager.default.removeItem(at: directory.appendingPathComponent("correction-history.json"))
                damage(directory, kind)

                let restored = SessionEngine(store: persistence,
                                             archive: SessionArchive(directory: directory, now: { clock.value }),
                                             ownBundleID: "fc.wavea4", schedulesDwell: false, now: { clock.value })
                restored.restore(from: snapshot)
                let receipt = restored.lastAwayDecision
                expect(receipt?.decision == .tookBreak && receipt?.insertedRecord?.id == inserted.id,
                       "\(kind): the away answer and its record survive the launch, got "
                       + "\(String(describing: receipt?.decision)) \(String(describing: receipt?.insertedRecord?.id))", &found)
                expect(persistence.loadState()?.awayDecisions?.contains { $0.id == answered.id && $0.decision == .tookBreak } != false,
                       "\(kind): no cleared receipt was saved", &found)
                return found
            }
        }
        return problems
    }

    // MARK: - H-17

    private static func unreadableEvidenceLeavesPastDayOpen() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            defer { WorkTypeCatalog.shared.apply(customisations: []) }
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: base)
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else {
                return ["could not build the day before"]
            }
            let todayKey = DailyGoalList.dayKey(today, calendar: calendar)
            let yesterdayKey = DailyGoalList.dayKey(yesterday, calendar: calendar)
            let goal = DailyGoalItem(target: .category(WorkType.deepWork.rawValue), kind: .target, seconds: 1_800)
            let worked = SessionRecord(name: "Yesterday's work", workType: .deepWork,
                                       start: yesterday.addingTimeInterval(10 * 3_600),
                                       end: yesterday.addingTimeInterval(11 * 3_600), workSeconds: 3_600)
            let appUse = AppUsageSession(bundleID: "test.wavea4.editor", appName: "Editor",
                                         start: yesterday.addingTimeInterval(9 * 3_600 + 1_800),
                                         end: yesterday.addingTimeInterval(11 * 3_600 + 1_800))

            /// One launch over `directory`, with this day's goals standing yesterday.
            func launch(_ directory: URL, _ persistence: PersistenceStore) -> SessionStore {
                let archive = SessionArchive(directory: directory, now: { base })
                let usage = AppUsageArchive(directory: directory, now: { base })
                let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                           schedulesDwell: false, now: { base })
                let store = SessionStore(engine: engine, schedulesTicker: false,
                                         metadataArchive: SessionMetadataArchive(directory: directory), now: { base })
                store.attach(tracker: AppUsageTracker(archive: usage, ownBundleID: "fc.wavea4",
                                                      idle: .disabled, now: { base }), usage: usage)
                store.recordGoalResultsIfNewDay()
                return store
            }

            problems += withDefaults("h17") { persistence -> [String] in
                var found: [String] = []
                persistence.dailyGoalItems = [goal]
                persistence.goalSnapshotsByDay = [yesterdayKey: [goal]]
                let directory = SelfTest.scratchDirectory()
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                AppUsageArchive(directory: directory, now: { base }).record(appUse)

                for kind in Damage.allCases {
                    damage(directory, kind)
                    let store = launch(directory, persistence)
                    expect(persistence.goalResultsByDay[yesterdayKey] == nil,
                           "\(kind) session history froze yesterday as \(String(describing: persistence.goalResultsByDay[yesterdayKey]))", &found)
                    expect(store.goalResultsDayKey != todayKey,
                           "\(kind) session history marked today's closing pass as done", &found)
                }

                // App use that cannot be read, beside whole session history.
                let usageless = SelfTest.scratchDirectory()
                write([worked], in: usageless)
                try? FileManager.default.createDirectory(at: usageless.appendingPathComponent("app-usage.json"),
                                                         withIntermediateDirectories: true)
                let unreadUsage = launch(usageless, persistence)
                expect(persistence.goalResultsByDay[yesterdayKey] == nil,
                       "unreadable app use froze yesterday", &found)
                expect(unreadUsage.goalResultsDayKey != todayKey,
                       "unreadable app use marked today's closing pass as done", &found)

                // The first launch that reads both judges the day on what it holds.
                write([worked], in: directory)
                let healthy = launch(directory, persistence)
                let result = persistence.goalResultsByDay[yesterdayKey]?.first { $0.goalID == goal.id }
                expect(result?.met == true && (result?.counted ?? 0) >= 1_800,
                       "a healthy launch judged yesterday on its work, got \(String(describing: result))", &found)
                expect(healthy.goalResultsDayKey == todayKey,
                       "a healthy launch marked today's closing pass as done", &found)

                // Closed is closed: a later unreadable launch leaves it as recorded.
                let recorded = persistence.goalResultsByDay
                damage(directory, .unreadableRecords)
                _ = launch(directory, persistence)
                expect(persistence.goalResultsByDay == recorded, "a recorded day was rewritten", &found)
                return found
            }
            return problems
        }
    }

    // MARK: - H-18

    private static func mode(_ url: URL) -> mode_t? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return info.st_mode
    }

    private static func instanceLockIsHardened() -> [String] {
        var problems: [String] = []
        let manager = FileManager.default

        let folder = SelfTest.scratchDirectory()
        guard case .acquired(let descriptor) = InstanceLock.acquire(in: folder) else {
            return ["a fresh folder did not give the lock"]
        }
        let lock = folder.appendingPathComponent(InstanceLock.fileName)
        expect(fcntl(descriptor, F_GETFD) & FD_CLOEXEC != 0,
               "the lock descriptor is closed on exec, so a helper never inherits it", &problems)
        expect(mode(lock).map { $0 & 0o777 } == 0o600,
               "the lock file is created owner-only, got \(String(describing: mode(lock).map { String($0 & 0o777, radix: 8) }))",
               &problems)
        expect(InstanceLock.isHeld(in: folder), "a held lock reads as held", &problems)
        close(descriptor)
        expect(!InstanceLock.isHeld(in: folder), "a released lock reads as free", &problems)
        expect(!InstanceLock.isHeld(in: SelfTest.scratchDirectory()), "a folder with no lock file is free", &problems)

        // A lock file an earlier build left readable by everyone is narrowed.
        let older = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: older, withIntermediateDirectories: true)
        let olderLock = older.appendingPathComponent(InstanceLock.fileName)
        try? Data().write(to: olderLock)
        try? manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: olderLock.path)
        if case .acquired(let held) = InstanceLock.acquire(in: older) { close(held) } else {
            problems.append("an existing plain lock file did not give the lock")
        }
        expect(mode(olderLock).map { $0 & 0o777 } == 0o600, "an older lock file is narrowed to owner-only", &problems)

        // A link at the lock's name is never locked, followed or created through.
        let linked = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: linked, withIntermediateDirectories: true)
        let target = linked.appendingPathComponent("someone-elses-file")
        try? Data("keep".utf8).write(to: target)
        try? manager.createSymbolicLink(at: linked.appendingPathComponent(InstanceLock.fileName), withDestinationURL: target)
        let throughLink = InstanceLock.acquire(in: linked)
        expect(throughLink == .unavailable, "a link at the lock's name is refused, got \(throughLink)", &problems)
        expect((try? Data(contentsOf: target)) == Data("keep".utf8), "the link's target is untouched", &problems)
        expect(InstanceLock.isHeld(in: linked), "a link at the lock's name never reads as free", &problems)
        let dangling = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: dangling, withIntermediateDirectories: true)
        let nowhere = dangling.appendingPathComponent("nowhere")
        try? manager.createSymbolicLink(at: dangling.appendingPathComponent(InstanceLock.fileName), withDestinationURL: nowhere)
        expect(InstanceLock.acquire(in: dangling) == .unavailable && !manager.fileExists(atPath: nowhere.path),
               "a dangling link is refused and creates nothing", &problems)

        // Something that is not a plain file is refused.
        let notAFile = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: notAFile.appendingPathComponent(InstanceLock.fileName), withIntermediateDirectories: true)
        expect(InstanceLock.acquire(in: notAFile) == .unavailable, "a folder at the lock's name is refused", &problems)

        // The launch lock and the data folder's lock never wait on each other.
        let support = SelfTest.scratchDirectory()
        let launch = InstanceLock.acquire(in: support, fileName: InstanceLock.launchFileName)
        let data = InstanceLock.acquire(in: support.appendingPathComponent("Daybook", isDirectory: true))
        if case .acquired(let a) = launch, case .acquired(let b) = data {
            close(a); close(b)
        } else {
            problems.append("the launch lock and the data lock should both be held, got \(launch) and \(data)")
            if case .acquired(let a) = launch { close(a) }
            if case .acquired(let b) = data { close(b) }
        }
        return problems
    }

    #if !MAS_BUILD
    private static func migrationRefusesLinksAndLiveFolders() -> [String] {
        var problems: [String] = []
        let manager = FileManager.default
        let history = Data("[]".utf8)
        func folders() -> (support: URL, legacy: URL, named: URL) {
            let support = SelfTest.scratchDirectory()
            try? manager.createDirectory(at: support, withIntermediateDirectories: true)
            return (support, support.appendingPathComponent(NameMigration.legacyFolderName, isDirectory: true),
                    support.appendingPathComponent("Renamed", isDirectory: true))
        }
        func isLink(_ url: URL) -> Bool { mode(url).map { $0 & S_IFMT == S_IFLNK } ?? false }

        // The old folder is a link: it is not followed or moved.
        let linkedOld = folders()
        let elsewhere = linkedOld.support.appendingPathComponent("elsewhere", isDirectory: true)
        try? manager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try? history.write(to: elsewhere.appendingPathComponent("sessions.json"))
        try? manager.createSymbolicLink(at: linkedOld.legacy, withDestinationURL: elsewhere)
        let fromLink = NameMigration.carryFolders(support: linkedOld.support, named: linkedOld.named, log: { _ in })
        expect(fromLink == nil && isLink(linkedOld.legacy) && !manager.fileExists(atPath: linkedOld.named.path),
               "an old folder that is a link is neither moved nor used, kept \(String(describing: fromLink))", &problems)
        expect((try? Data(contentsOf: elsewhere.appendingPathComponent("sessions.json"))) == history,
               "the linked folder's history is untouched", &problems)

        // The new folder is a link to an empty folder: it is never removed to make way.
        let linkedNew = folders()
        try? manager.createDirectory(at: linkedNew.legacy, withIntermediateDirectories: true)
        try? history.write(to: linkedNew.legacy.appendingPathComponent("sessions.json"))
        let empty = linkedNew.support.appendingPathComponent("empty", isDirectory: true)
        try? manager.createDirectory(at: empty, withIntermediateDirectories: true)
        try? manager.createSymbolicLink(at: linkedNew.named, withDestinationURL: empty)
        let toLink = NameMigration.carryFolders(support: linkedNew.support, named: linkedNew.named, log: { _ in })
        expect(toLink?.standardizedFileURL == linkedNew.legacy.standardizedFileURL,
               "a new folder that is a link keeps the old history in use, kept \(String(describing: toLink))", &problems)
        expect(isLink(linkedNew.named) && manager.fileExists(atPath: empty.path),
               "the link and its folder are left in place", &problems)
        expect((try? Data(contentsOf: linkedNew.legacy.appendingPathComponent("sessions.json"))) == history,
               "the old history stays where it was", &problems)

        // A running copy holds the old folder's lock: it stays where it is.
        let live = folders()
        try? manager.createDirectory(at: live.legacy, withIntermediateDirectories: true)
        try? history.write(to: live.legacy.appendingPathComponent("sessions.json"))
        if case .acquired(let held) = InstanceLock.acquire(in: live.legacy) {
            let fromLive = NameMigration.carryFolders(support: live.support, named: live.named, log: { _ in })
            expect(fromLive?.standardizedFileURL == live.legacy.standardizedFileURL
                   && !manager.fileExists(atPath: live.named.path),
                   "a folder a running copy holds is not moved, kept \(String(describing: fromLive))", &problems)
            close(held)
        } else {
            problems.append("could not hold the old folder's lock for the check")
        }

        // The app under the old name still running: nothing is moved or carried.
        let suite = "fc-selftest-wavea4-migration-\(UUID().uuidString)"
        let defaults = MemoryDefaults.suite(named: suite)
        defer { MemoryDefaults.remove(named: suite) }
        if let defaults {
            let before = NameMigration.keptLegacyDirectory
            let ran = NameMigration.run(defaults: defaults, domain: suite, legacyAppIsRunning: { true })
            expect(!ran && NameMigration.keptLegacyDirectory == before,
                   "a legacy app still running stops the migration before it moves or carries anything", &problems)
        } else {
            problems.append("could not create isolated defaults")
        }
        return problems
    }
    #endif
}
