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
            ("H-15: Launch 2 selective retention preserves newly discarded short-session ambient power",
             launch2SelectiveRetentionPreservesNewShortSessionPower),
            ("H-15: A restored short session keeps its power through degraded history and a refused idle write",
             restoredShortSessionPowerSurvivesRelaunch),
            ("H-15: A refused write-back of the readable sessions leaves history read-only",
             refusedWriteBackIsReadOnly),
            ("H-15: Oversized damaged sessions.json deduplicates set-aside copies via streaming SHA-256",
             oversizedDamagedArchiveDeduplicatesViaStreamingHash),
            ("H-15: Interrupted reads still count against the set-aside hash budget",
             interruptedReadsConsumeHashBudget),
            ("H-15: Set-aside scan enforces POSIX safety, bounds, and non-blocking reads",
             setAsideScanEnforcesSecurityBounds),
            ("H-15: Beat pruning defers under degraded history, set-aside copies, or read-only metadata",
             beatPruningDefersWhenIncompleteOrReadOnly),
            ("H-16: A read-only or partly read history keeps the interrupted sync receipt",
             degradedHistoryKeepsSyncReceipt),
            ("H-16: A read-only or partly read history keeps a pending correction and its owed work",
             degradedHistoryKeepsPendingCorrection),
            ("H-16: A read-only or partly read history keeps the away answer's receipt",
             degradedHistoryKeepsAwayReceipt),
            ("H-16: Restore keeps awaiting decisions and outgrown breaks intact when history is incomplete",
             incompleteHistoryDefersRestoreTeardown),
            ("H-16: Read-only standalone breaks refuse expiry and end cleanly without clearing preferences",
             readOnlyStandaloneBreakRefusesClearing),
            ("H-16: Leisure recording and category assistant settlement defer when history is incomplete",
             incompleteHistoryDefersLeisureAndAssistant),
            ("H-17: Unreadable sessions or app use never freeze a past day as missed, and it closes once both read",
             unreadableEvidenceLeavesPastDayOpen),
            ("H-17: App use recovery preserves both files on collisions and unsupported exclusive renames",
             appUsageRecoveryHandlesRenameCollisionsAndFallbacks),
            ("H-17: Settings diagnostics report recovery warnings whenever goals are paused",
             settingsDiagnosticsWarnWheneverGoalsPaused),
            ("H-18: The instance lock is owner-only, closed on exec, and never a link",
             instanceLockIsHardened),
            ("H-18: Launch fallback fails closed on unsafe locks and tie-breaks unavailable locks by lowest PID",
             launchFallbackDecisions),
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
                persistence.pendingAmbientPowerOwners = [damaged.id, orphan]
                let archive = SessionArchive(directory: directory, now: { base })
                expect(archive.records.map(\.id) == [kept.id] && archive.hadUnreadableRecords && !archive.isReadOnly,
                       "the recovery launch reads the one good session, writable and marked as partly read, got "
                       + "\(archive.records.count) records, unreadable \(archive.hadUnreadableRecords)", &found)
                let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                           schedulesDwell: false, now: { base })
                let store = SessionStore(engine: engine, schedulesTicker: false,
                                         metadataArchive: SessionMetadataArchive(directory: directory), now: { base })
                store.refreshSessionMetadataRetention()
                expect(persistence.pendingAmbientPowerOwners == [damaged.id, orphan],
                       "the recovery launch kept every pending ambient-power owner, got \(persistence.pendingAmbientPowerOwners)", &found)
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
            // again, but the intact set-aside copy still names the damaged session
            // and protects both its metadata and its pending ambient-power owner.
            problems += withDefaults("h15-next") { persistence -> [String] in
                var found: [String] = []
                persistence.pendingAmbientPowerOwners = [damaged.id, orphan]
                let archive = SessionArchive(directory: directory, now: { base.addingTimeInterval(60) })
                expect(!archive.isDegraded && archive.hasSetAsideCopies,
                       "the relaunch reads the recovered history whole while noting set-aside copies", &found)
                expect(archive.setAsideRecordIDs == .ids(Set([kept.id, damaged.id])),
                       "intact partial set-aside copy yields exact record IDs, got \(archive.setAsideRecordIDs)", &found)
                let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                           schedulesDwell: false, now: { base.addingTimeInterval(60) })
                let store = SessionStore(engine: engine, schedulesTicker: false,
                                         metadataArchive: SessionMetadataArchive(directory: directory),
                                         now: { base.addingTimeInterval(60) })
                store.refreshSessionMetadataRetention()
                expect(persistence.pendingAmbientPowerOwners.contains(damaged.id),
                       "Launch 2 kept the set-aside session's ambient-power owner", &found)
                expect(!persistence.pendingAmbientPowerOwners.contains(orphan),
                       "Launch 2 dropped the orphan ambient-power owner after intact set-aside scan", &found)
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

            // A history that is not a list at all keeps everything on Launch 1 AND Launch 2
            // (`.holdAll` prevents sidecar pruning and ambient-power owner dropping).
            let whole = SelfTest.scratchDirectory()
            let wholeMeta = SessionMetadataArchive(directory: whole)
            _ = wholeMeta.saveNote("Whole note", for: kept.id)
            _ = wholeMeta.appendPower(reading(at: 60), for: damaged.id)
            _ = wholeMeta.saveNote("Whole orphan", for: orphan)
            damage(whole, .unreadableRecords)
            problems += withDefaults("h15-whole") { persistence -> [String] in
                persistence.pendingAmbientPowerOwners = [kept.id, damaged.id, orphan]
                let archive = SessionArchive(directory: whole, now: { base })
                let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                           schedulesDwell: false, now: { base })
                let store = SessionStore(engine: engine, schedulesTicker: false,
                                         metadataArchive: SessionMetadataArchive(directory: whole), now: { base })
                store.refreshSessionMetadataRetention()
                var found: [String] = []
                expect(archive.records.isEmpty && archive.hadUnreadableRecords,
                       "an archive that is not a list reads no sessions and is marked partly read", &found)
                expect(persistence.pendingAmbientPowerOwners == [kept.id, damaged.id, orphan],
                       "Launch 1 total corruption preserved all ambient-power owners", &found)
                return found
            }
            expect(SessionMetadataArchive(directory: whole).metadata(for: kept.id)?.note == "Whole note",
                   "an archive that is not a list kept every note on its recovery launch", &problems)

            // Launch 2 over total corruption: sessions.json is now clean `[]`, but the
            // corrupt set-aside copy fails validation -> `.holdAll`.
            problems += withDefaults("h15-whole-l2") { persistence -> [String] in
                var found: [String] = []
                persistence.pendingAmbientPowerOwners = [kept.id, damaged.id, orphan]
                let archive = SessionArchive(directory: whole, now: { base.addingTimeInterval(60) })
                expect(!archive.isDegraded && archive.hasSetAsideCopies && archive.setAsideRecordIDs == .holdAll,
                       "Launch 2 over total corruption returns .holdAll, got \(archive.setAsideRecordIDs)", &found)
                let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                           schedulesDwell: false, now: { base.addingTimeInterval(60) })
                let store = SessionStore(engine: engine, schedulesTicker: false,
                                         metadataArchive: SessionMetadataArchive(directory: whole),
                                         now: { base.addingTimeInterval(60) })
                store.refreshSessionMetadataRetention()
                expect(persistence.pendingAmbientPowerOwners == [kept.id, damaged.id, orphan],
                       "Launch 2 over total corruption kept every ambient-power owner", &found)
                return found
            }
            let afterWholeL2 = SessionMetadataArchive(directory: whole)
            expect(afterWholeL2.metadata(for: kept.id)?.note == "Whole note"
                   && afterWholeL2.metadata(for: damaged.id)?.power.count == 1
                   && afterWholeL2.metadata(for: orphan)?.note == "Whole orphan",
                   "Launch 2 over total corruption kept kept, damaged, and orphan metadata", &problems)

            // Truncated JSON, non-array JSON, missing id, and invalid UUID id all return `.holdAll`
            // and hold all metadata + ambient-power owners on Launch 2.
            let malformedCases: [(String, String)] = [
                ("truncated", "[{\"id\":\"\(kept.id.uuidString)\""),
                ("non-array", #"{"version":2,"sessions":[]}"#),
                ("missing-id", #"[{"name":"Missing ID"}]"#),
                ("invalid-uuid", #"[{"id":"not-a-uuid"}]"#),
            ]
            for (label, payload) in malformedCases {
                let dir = SelfTest.scratchDirectory()
                write([kept], in: dir)
                let meta = SessionMetadataArchive(directory: dir)
                _ = meta.saveNote("Kept \(label)", for: kept.id)
                _ = meta.saveNote("Damaged \(label)", for: damaged.id)
                _ = meta.appendPower(reading(at: 120), for: damaged.id)
                _ = meta.saveNote("Orphan \(label)", for: orphan)
                try? Data(payload.utf8).write(to: dir.appendingPathComponent("\(SessionArchive.setAsidePrefix)1700000000.json"))
                expect(SessionArchive.scanSetAsideRecordIDs(in: dir) == .holdAll,
                       "\(label): scanSetAsideRecordIDs must return .holdAll", &problems)
                problems += withDefaults("h15-\(label)") { persistence -> [String] in
                    var found: [String] = []
                    persistence.pendingAmbientPowerOwners = [damaged.id, orphan]
                    let archive = SessionArchive(directory: dir, now: { base })
                    let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                               schedulesDwell: false, now: { base })
                    let store = SessionStore(engine: engine, schedulesTicker: false,
                                             metadataArchive: SessionMetadataArchive(directory: dir), now: { base })
                    store.refreshSessionMetadataRetention()
                    expect(persistence.pendingAmbientPowerOwners == [damaged.id, orphan],
                           "\(label): Launch 2 kept all pendingAmbientPowerOwners under .holdAll", &found)
                    return found
                }
                let reloadedMeta = SessionMetadataArchive(directory: dir)
                expect(reloadedMeta.metadata(for: kept.id)?.note == "Kept \(label)"
                       && reloadedMeta.metadata(for: damaged.id)?.note == "Damaged \(label)"
                       && reloadedMeta.metadata(for: damaged.id)?.power.count == 1
                       && reloadedMeta.metadata(for: orphan)?.note == "Orphan \(label)",
                       "\(label): Launch 2 preserved kept, damaged, and orphan sidecar metadata", &problems)
            }
            return problems
        }
    }

    private static func launch2SelectiveRetentionPreservesNewShortSessionPower() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let directory = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let kept = record("Kept", at: 0)
            let damaged = record("Damaged", at: 3_600)

            let setup = SessionMetadataArchive(directory: directory)
            _ = setup.saveNote("Kept note", for: kept.id)
            _ = setup.saveNote("Damaged note", for: damaged.id)
            _ = setup.appendPower(reading(at: 3_700), for: damaged.id)

            guard let encoded = try? JSONEncoder().encode([kept, damaged]),
                  var elements = (try? JSONSerialization.jsonObject(with: encoded)) as? [[String: Any]] else {
                return ["could not build partly readable archive fixture"]
            }
            elements[1]["workSeconds"] = "not a number"
            try? JSONSerialization.data(withJSONObject: elements)
                .write(to: directory.appendingPathComponent("sessions.json"))

            // Launch 1 writes clean [kept] to sessions.json and keeps [kept, damaged] in sessions-unreadable-*.json.
            let launch1 = SessionArchive(directory: directory, now: { base })
            expect(launch1.hadUnreadableRecords && !launch1.isReadOnly && launch1.records.map(\.id) == [kept.id],
                   "setup Launch 1 should recover kept session and leave intact set-aside copy", &problems)

            // Launch 2: clean sessions.json beside intact set-aside copy (`.ids([kept.id, damaged.id])`).
            problems += withDefaults("h15-l2-short-power") { persistence -> [String] in
                var found: [String] = []
                let clock = TestClock(base.addingTimeInterval(60))
                let archive2 = SessionArchive(directory: directory, now: { clock.value })
                expect(!archive2.isDegraded && archive2.hasSetAsideCopies
                       && archive2.setAsideRecordIDs == .ids(Set([kept.id, damaged.id])),
                       "Launch 2 should be non-degraded with exact set-aside IDs, got \(archive2.setAsideRecordIDs)", &found)

                let monitor = SessionMetadataChecks.FakePowerMonitor(
                    sample: PowerObservation(timestamp: clock.value, source: .battery,
                                             percentage: 75, charging: .notCharging))
                let engine = SessionEngine(store: persistence, archive: archive2, ownBundleID: "fc.wavea4",
                                           schedulesDwell: false, now: { clock.value })
                let metadata = SessionMetadataArchive(directory: directory)
                let ambient = AmbientPowerLog(directory: directory)
                let store = SessionStore(engine: engine, schedulesTicker: false,
                                         metadataArchive: metadata, ambientPower: ambient,
                                         powerMonitor: monitor, now: { clock.value })

                // Start a live short session in this launch, record a non-start power observation, then discard it.
                engine.start(workType: .deepWork, intent: "Short")
                store.refresh()
                let shortID = engine.activeRecordID
                let shortStart = clock.value
                store.togglePause()
                clock.advance(120)
                let plug = PowerObservation(timestamp: clock.value, source: .external,
                                            percentage: 75, charging: .charging, boundary: .sourceChanged)
                monitor.sample = plug
                monitor.handler?(plug)
                clock.advance(60)
                _ = engine.stop(endingAt: shortStart)
                store.reconcilePowerBoundaries()
                store.refreshSessionMetadataRetention()

                let savedAmbient = AmbientPowerLog(directory: directory).observations
                expect(savedAmbient.filter { $0.id == plug.id }.count == 1,
                       "Launch 2 selective retention must transfer discarded short-session power sample to ambientPower", &found)
                let reloadedMeta = SessionMetadataArchive(directory: directory)
                expect(reloadedMeta.metadata(for: shortID) == nil,
                       "discarded short-session sidecar is pruned once durably transferred to ambientPower", &found)
                expect(reloadedMeta.metadata(for: damaged.id)?.note == "Damaged note"
                       && reloadedMeta.metadata(for: damaged.id)?.power.count == 1,
                       "Launch 2 selective retention must still keep set-aside session's note and power", &found)
                expect(reloadedMeta.metadata(for: kept.id)?.note == "Kept note",
                       "Launch 2 selective retention must keep readable session's note", &found)

                // If ambientPower refuses to save, the short-session sidecar must stay retained instead of being wiped.
                let blockedAmbient = AmbientPowerLog(directory: directory, writeOverride: { _ in "Disk full" })
                let blockedStore = SessionStore(engine: engine, schedulesTicker: false,
                                                metadataArchive: SessionMetadataArchive(directory: directory),
                                                ambientPower: blockedAmbient, powerMonitor: monitor,
                                                now: { clock.value })
                clock.advance(60)
                engine.start(workType: .deepWork, intent: "Short blocked")
                blockedStore.refresh()
                let blockedShortID = engine.activeRecordID
                let blockedStart = clock.value
                blockedStore.togglePause()
                clock.advance(120)
                let unplug = PowerObservation(timestamp: clock.value, source: .battery,
                                              percentage: 74, charging: .notCharging, boundary: .sourceChanged)
                monitor.sample = unplug
                monitor.handler?(unplug)
                clock.advance(60)
                _ = engine.stop(endingAt: blockedStart)
                blockedStore.reconcilePowerBoundaries()
                blockedStore.refreshSessionMetadataRetention()

                let afterBlocked = SessionMetadataArchive(directory: directory)
                expect(persistence.pendingAmbientPowerOwners.contains(blockedShortID)
                       && afterBlocked.metadata(for: blockedShortID)?.power.contains(unplug) == true,
                       "when ambientPower save fails on Launch 2, short-session sidecar must remain retained", &found)
                expect(afterBlocked.metadata(for: damaged.id)?.note == "Damaged note",
                       "set-aside session metadata stays intact when ambientPower save fails", &found)
                return found
            }
            return problems
        }
    }

    private static func restoredShortSessionPowerSurvivesRelaunch() -> [String] {
        MainActor.assumeIsolated {
            withDefaults("restored-short-power") { persistence in
                var problems: [String] = []
                let directory = SelfTest.scratchDirectory()
                defer { try? FileManager.default.removeItem(at: directory) }
                let clock = TestClock(base)
                func makeEngine() -> SessionEngine {
                    SessionEngine(store: persistence, archive: SessionArchive(directory: directory, now: { clock.value }),
                                  ownBundleID: "fc.wavea4", schedulesDwell: false, now: { clock.value })
                }
                let original = makeEngine()
                original.start(workType: .deepWork, intent: "Short")
                original.transition(on: .manualPause)
                let id = original.activeRecordID
                guard let saved = persistence.loadState(), saved.kind == .paused, saved.activeRecordID == id else {
                    return ["could not persist a paused short session"]
                }

                let damaged = record("Other session", at: -3_600)
                let metadata = SessionMetadataArchive(directory: directory)
                _ = metadata.saveNote("Keep", for: damaged.id)
                _ = metadata.appendPower(reading(at: -3_500), for: damaged.id)
                guard let data = try? JSONEncoder().encode([damaged]),
                      var rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
                    return ["could not encode set-aside history"]
                }
                rows[0]["workSeconds"] = "unreadable"
                try? JSONSerialization.data(withJSONObject: rows)
                    .write(to: directory.appendingPathComponent("sessions.json"))
                clock.advance(10)
                let restored = makeEngine()
                restored.restore(from: saved)
                guard restored.state.isPaused, restored.activeRecordID == id, restored.archive.isDegraded,
                      !restored.archive.isReadOnly, restored.archive.setAsideRecordIDs == .ids([damaged.id]) else {
                    return ["expected a restored pause alongside identifiable damaged history"]
                }
                let monitor = SessionMetadataChecks.FakePowerMonitor(sample: reading(at: 10))
                let store = SessionStore(engine: restored, schedulesTicker: false, metadataArchive: metadata,
                                         ambientPower: AmbientPowerLog(directory: directory),
                                         powerMonitor: monitor, now: { clock.value })
                clock.advance(60)
                let change = PowerObservation(timestamp: clock.value, source: .external, percentage: 80,
                                              charging: .charging, boundary: .sourceChanged)
                monitor.sample = change
                monitor.handler?(change)
                expect(restored.stop(endingAt: base) && restored.archive.records.isEmpty,
                       "the restored stretch should stop below the minimum", &problems)
                store.refresh()
                expect(persistence.pendingAmbientPowerOwners.contains(id)
                       && SessionMetadataArchive(directory: directory).metadata(for: id)?.power.contains(change) == true
                       && !AmbientPowerLog(directory: directory).observations.contains(change),
                       "degraded launch must retain the sidecar with provisional ownership", &problems)

                let retry = SessionStore(engine: makeEngine(), schedulesTicker: false,
                                         metadataArchive: SessionMetadataArchive(directory: directory),
                                         ambientPower: AmbientPowerLog(directory: directory, writeOverride: { _ in "Disk full" }),
                                         now: { clock.value })
                retry.refresh()
                expect(!retry.engine.archive.isDegraded && retry.ambientPower.lastError != nil
                       && persistence.pendingAmbientPowerOwners.contains(id)
                       && SessionMetadataArchive(directory: directory).metadata(for: id)?.power.contains(change) == true,
                       "a refused ambient save must leave the owner and original reading on disk", &problems)
                let reopened = SessionStore(engine: makeEngine(), schedulesTicker: false,
                                            metadataArchive: SessionMetadataArchive(directory: directory),
                                            ambientPower: AmbientPowerLog(directory: directory), now: { clock.value })
                reopened.refresh()
                let final = SessionMetadataArchive(directory: directory)
                expect(!persistence.pendingAmbientPowerOwners.contains(id) && final.metadata(for: id) == nil
                       && AmbientPowerLog(directory: directory).observations.filter { $0.id == change.id }.count == 1
                       && final.metadata(for: damaged.id)?.note == "Keep" && final.metadata(for: damaged.id)?.power.count == 1,
                       "successful retry must move the sample once and preserve the other session's metadata", &problems)
                return problems
            }
        }
    }

    private static func refusedWriteBackIsReadOnly() -> [String] {
        var problems: [String] = []
        let directory = SelfTest.scratchDirectory()
        damage(directory, .unreadableRecords)
        let file = directory.appendingPathComponent("sessions.json")
        let original = try? Data(contentsOf: file)
        var attempts = 0
        let archive = SessionArchive(directory: directory, now: { base }, writeOverride: { _ in
            attempts += 1
            return attempts == 1 ? "refused" : nil
        })
        expect(archive.isReadOnly && archive.hadUnreadableRecords,
               "a refused write-back is read-only and partly read, got read-only \(archive.isReadOnly)", &problems)
        expect(attempts == 1, "load invoked writeOverride once, got \(attempts)", &problems)
        expect(archive.append(record("Later", at: 0)) != nil,
               "a read-only archive refuses a new session", &problems)
        expect(attempts == 1,
               "isReadOnly blocked append without invoking writeOverride a second time, got \(attempts)", &problems)
        expect((try? Data(contentsOf: file)) == original,
               "sessions.json keeps the original bytes after a refused write-back", &problems)
        return problems
    }

    private static func oversizedDamagedArchiveDeduplicatesViaStreamingHash() -> [String] {
        var problems: [String] = []
        let manager = FileManager.default
        let directory = SelfTest.scratchDirectory()
        defer { try? manager.removeItem(at: directory) }
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("sessions.json")

        func setAsideCopies() -> [String] {
            ((try? manager.contentsOfDirectory(atPath: directory.path)) ?? [])
                .filter { $0.hasPrefix(SessionArchive.setAsidePrefix) && $0.hasSuffix(".json") }
                .sorted()
        }

        // Write >16 MiB of invalid JSON so the in-memory scan cap (16 MiB) is exceeded.
        var payload = Data(repeating: UInt8(ascii: "x"), count: SafeSetAsideScanner.maxSingleFileBytes + 4_096)
        try? payload.write(to: file)

        let launch1 = SessionArchive(directory: directory, now: { base }, writeOverride: { _ in "refused" })
        expect(launch1.isReadOnly && launch1.hadUnreadableRecords,
               "Launch 1 on oversized damaged sessions.json is read-only and degraded", &problems)
        let afterLaunch1 = setAsideCopies()
        expect(afterLaunch1.count == 1,
               "Launch 1 creates one oversized set-aside copy, got \(afterLaunch1.count)", &problems)

        let launch2 = SessionArchive(directory: directory, now: { base.addingTimeInterval(60) },
                                     writeOverride: { _ in "refused" })
        expect(launch2.isReadOnly && launch2.hadUnreadableRecords,
               "Launch 2 on identical oversized damaged sessions.json stays read-only and degraded", &problems)
        let afterLaunch2 = setAsideCopies()
        expect(afterLaunch2 == afterLaunch1,
               "consecutive refused launch on identical >16 MiB sessions.json must reuse existing copy, got \(afterLaunch2)",
               &problems)
        expect(SessionArchive.scanSetAsideRecordIDs(in: directory) == .holdAll,
               "scanSetAsideRecordIDs must still fail closed to .holdAll above its 16 MiB JSON-parse cap", &problems)

        // Same byte length, different final byte -> must NOT falsely deduplicate.
        payload[payload.count - 1] = UInt8(ascii: "y")
        try? payload.write(to: file)
        _ = SessionArchive(directory: directory, now: { base.addingTimeInterval(120) },
                           writeOverride: { _ in "refused" })
        let afterSameSizeDiff = setAsideCopies()
        expect(afterSameSizeDiff.count == 2,
               "same-size >16 MiB file with different content must create a distinct set-aside copy, got \(afterSameSizeDiff.count)",
               &problems)

        // Different byte length -> must create another distinct copy.
        payload.append(UInt8(ascii: "z"))
        try? payload.write(to: file)
        _ = SessionArchive(directory: directory, now: { base.addingTimeInterval(180) },
                           writeOverride: { _ in "refused" })
        let afterDiffSize = setAsideCopies()
        expect(afterDiffSize.count == 3,
               "different-size >16 MiB file must create a distinct set-aside copy, got \(afterDiffSize.count)",
               &problems)

        return problems
    }

    private static func interruptedReadsConsumeHashBudget() -> [String] {
        let directory = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = "\(SessionArchive.setAsidePrefix)123.json"
        let size = SafeSetAsideScanner.streamChunkBytes + 1
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(repeating: 1, count: size).write(to: directory.appendingPathComponent(name))
        guard case .opened(let fd) = SafeSetAsideScanner.openDirectory(at: directory) else {
            return ["could not open the interrupted-read fixture"]
        }
        defer { close(fd) }
        var problems: [String] = []
        for earlyEOF in [false, true] {
            var budget = size
            var calls = 0
            let result = SafeSetAsideScanner.sha256SafeRegularFile(
                inDirectoryFD: fd, nameBytes: Array(name.utf8), expectedSize: size, remainingBudget: &budget
            ) { file, buffer, count in
                calls += 1
                if calls == 1 { return read(file, buffer, count) }
                if earlyEOF { return 0 }
                errno = EIO
                return -1
            }
            expect(result == (earlyEOF ? .rejected : .unreadable) && calls == 2 && budget == 1,
                   "interrupted hash must charge the first chunk, remaining \(budget)", &problems)
            let retry = SafeSetAsideScanner.sha256SafeRegularFile(
                inDirectoryFD: fd, nameBytes: Array(name.utf8), expectedSize: size, remainingBudget: &budget)
            expect(retry == .tooLarge && budget == 1, "a failed read cannot fund another full attempt", &problems)
        }
        return problems
    }

    private static func setAsideScanEnforcesSecurityBounds() -> [String] {
        var problems: [String] = []
        let manager = FileManager.default
        let sample = record("Sample", at: 0)
        let validArray = Data("[{\"id\":\"\(sample.id.uuidString)\"}]".utf8)

        // FIFO: neither scanSetAsideRecordIDs nor load()'s dedup scan blocks.
        let fifoDir = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: fifoDir, withIntermediateDirectories: true)
        let fifoFile = fifoDir.appendingPathComponent("\(SessionArchive.setAsidePrefix)1.json")
        if mkfifo(fifoFile.path, 0o600) == 0 {
            expect(SessionArchive.hasSetAsideCopies(in: fifoDir),
                   "FIFO matching set-aside pattern sets hasSetAsideCopies", &problems)
            expect(SessionArchive.scanSetAsideRecordIDs(in: fifoDir) == .holdAll,
                   "FIFO set-aside copy fails closed to .holdAll without blocking", &problems)
            damage(fifoDir, .unreadableRecords)
            let loaded = SessionArchive(directory: fifoDir, now: { base })
            expect(loaded.hadUnreadableRecords && !loaded.isReadOnly,
                   "load() dedup scan skips planted FIFO without blocking", &problems)
        } else {
            problems.append("could not create FIFO for set-aside security test")
        }

        // Symlinked candidate: scan returns .holdAll and load() dedup skips it without following.
        let symFileDir = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: symFileDir, withIntermediateDirectories: true)
        let symTarget = symFileDir.appendingPathComponent("real-target.json")
        try? validArray.write(to: symTarget)
        try? manager.createSymbolicLink(at: symFileDir.appendingPathComponent("\(SessionArchive.setAsidePrefix)2.json"),
                                        withDestinationURL: symTarget)
        expect(SessionArchive.scanSetAsideRecordIDs(in: symFileDir) == .holdAll,
               "symlinked set-aside copy returns .holdAll", &problems)
        damage(symFileDir, .unreadableRecords)
        let symLoaded = SessionArchive(directory: symFileDir, now: { base })
        expect(symLoaded.hadUnreadableRecords && !symLoaded.isReadOnly
               && (try? Data(contentsOf: symTarget)) == validArray,
               "load() dedup skips symlinked set-aside copy without touching target", &problems)

        // Hardlinked candidate (st_nlink == 2) -> .holdAll.
        let hardDir = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: hardDir, withIntermediateDirectories: true)
        let hardOrig = hardDir.appendingPathComponent("original.json")
        let hardAside = hardDir.appendingPathComponent("\(SessionArchive.setAsidePrefix)3.json")
        try? validArray.write(to: hardOrig)
        if link(hardOrig.path, hardAside.path) == 0 {
            expect(SessionArchive.scanSetAsideRecordIDs(in: hardDir) == .holdAll,
                   "hardlinked set-aside copy (st_nlink > 1) returns .holdAll", &problems)
        } else {
            problems.append("could not create hardlink for set-aside security test")
        }

        // Unreadable candidate (0o000) -> .holdAll (permissions restored in defer).
        let unreadFileDir = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: unreadFileDir, withIntermediateDirectories: true)
        let unreadAside = unreadFileDir.appendingPathComponent("\(SessionArchive.setAsidePrefix)4.json")
        try? validArray.write(to: unreadAside)
        try? manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadAside.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadAside.path) }
        expect(SessionArchive.scanSetAsideRecordIDs(in: unreadFileDir) == .holdAll,
               "unreadable (0o000) set-aside copy returns .holdAll", &problems)

        // Symlinked directory -> hasSetAsideCopies fails closed (`true`) and scan returns `.holdAll`.
        let symRoot = SelfTest.scratchDirectory()
        let realDir = symRoot.appendingPathComponent("real", isDirectory: true)
        let symDir = symRoot.appendingPathComponent("linked", isDirectory: true)
        try? manager.createDirectory(at: realDir, withIntermediateDirectories: true)
        try? manager.createSymbolicLink(at: symDir, withDestinationURL: realDir)
        expect(SessionArchive.hasSetAsideCopies(in: symDir),
               "symlinked directory fails closed for SessionArchive.hasSetAsideCopies", &problems)
        expect(SessionArchive.scanSetAsideRecordIDs(in: symDir) == .holdAll,
               "symlinked directory fails closed to .holdAll", &problems)
        expect(AppUsageArchive.hasSetAsideCopies(in: symDir),
               "symlinked directory fails closed for AppUsageArchive.hasSetAsideCopies", &problems)

        // More than 32 matching set-aside files -> .holdAll.
        let manyDir = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: manyDir, withIntermediateDirectories: true)
        for index in 0..<33 {
            try? validArray.write(to: manyDir.appendingPathComponent("\(SessionArchive.setAsidePrefix)\(index).json"))
        }
        expect(SessionArchive.scanSetAsideRecordIDs(in: manyDir) == .holdAll,
               "more than 32 matching set-aside files returns .holdAll", &problems)

        // AppUsageArchive recoverSetAsideFiles does not block on a planted FIFO either.
        let usageFifoDir = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: usageFifoDir, withIntermediateDirectories: true)
        if mkfifo(usageFifoDir.appendingPathComponent("\(AppUsageArchive.corruptSnapshotPrefix)1.json").path, 0o600) == 0 {
            let usage = AppUsageArchive(directory: usageFifoDir, now: { base })
            expect(usage.hasSetAsideCopies,
                   "AppUsageArchive does not block on FIFO set-aside copy and reports hasSetAsideCopies", &problems)
        } else {
            problems.append("could not create FIFO for AppUsageArchive test")
        }
        return problems
    }

    private static func beatPruningDefersWhenIncompleteOrReadOnly() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let calendar = Calendar.current
            guard let oldStart = calendar.date(byAdding: .day, value: -(ActivityConstants.defaultBeatRetentionDays + 5), to: base) else {
                return ["could not build an expired beat date"]
            }
            let oldBeat = Beat(start: oldStart,
                               slices: [BeatSlice(app: "test.wavea4.editor", seconds: 30, keys: 1, clicks: 0, scrolls: 0)],
                               presence: .input)
            let beatWindow = DateInterval(start: oldStart.addingTimeInterval(-3_600),
                                          end: oldStart.addingTimeInterval(3_600))

            func makeBeatDir() -> URL {
                let dir = SelfTest.scratchDirectory()
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let beats = BeatArchive(directory: dir.appendingPathComponent(BeatArchive.folderName))
                try? beats.append(oldBeat)
                return dir
            }

            func runPrune(in dir: URL, label: String, expectPruned: Bool) {
                problems += withDefaults("h15-prune-\(label)") { persistence -> [String] in
                    var found: [String] = []
                    let archive = SessionArchive(directory: dir, now: { base })
                    let metadata = SessionMetadataArchive(directory: dir)
                    let evidence = ActivityEvidence(archive: BeatArchive(directory: dir.appendingPathComponent(BeatArchive.folderName)))
                    let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                               schedulesDwell: false, now: { base })
                    let store = SessionStore(engine: engine, schedulesTicker: false,
                                             metadataArchive: metadata, activityEvidence: evidence, now: { base })
                    store.pruneBeatsOncePerDay(at: base)
                    let remaining = BeatArchive(directory: dir.appendingPathComponent(BeatArchive.folderName))
                        .beats(in: beatWindow)
                    if expectPruned {
                        expect(remaining.isEmpty, "\(label): healthy launch should prune >90-day beat", &found)
                        expect(evidence.lastPruneDay == calendar.startOfDay(for: base),
                               "\(label): healthy launch should advance lastPruneDay", &found)
                    } else {
                        expect(remaining.count == 1,
                               "\(label): expired beat must stay intact, got \(remaining.count)", &found)
                        expect(evidence.lastPruneDay == nil,
                               "\(label): lastPruneDay must not advance while deferred", &found)
                    }
                    return found
                }
            }

            // (a) Degraded sessions.json (both unreadableRecords and readOnly).
            for kind in Damage.allCases {
                let dir = makeBeatDir()
                damage(dir, kind)
                runPrune(in: dir, label: "degraded-\(kind)", expectPruned: false)
            }

            // (b) Launch 2 with clean sessions.json beside unresolved set-aside copy.
            let launch2Dir = makeBeatDir()
            write([], in: launch2Dir)
            try? Data("corrupt".utf8).write(to: launch2Dir.appendingPathComponent("\(SessionArchive.setAsidePrefix)1700000000.json"))
            runPrune(in: launch2Dir, label: "launch2-setaside", expectPruned: false)

            // (c) Read-only metadataArchive (directory in place of session-metadata.json).
            let roMetaDir = makeBeatDir()
            write([], in: roMetaDir)
            try? FileManager.default.createDirectory(at: roMetaDir.appendingPathComponent("session-metadata.json"),
                                                     withIntermediateDirectories: true)
            runPrune(in: roMetaDir, label: "readonly-metadata", expectPruned: false)

            // (d) Healthy launch prunes >90-day beat cleanly.
            let healthyDir = makeBeatDir()
            write([], in: healthyDir)
            runPrune(in: healthyDir, label: "healthy", expectPruned: true)

            return problems
        }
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
                    if kind == .unreadableRecords {
                        expect(failure?.contains("Recovery") == true && failure?.contains("Reopen Daybook") != true,
                               "set-aside sync recovery directs user to Recovery, got \(String(describing: failure))", &found)
                        // Launch 2: sessions.json now decodes cleanly (`[]`), but the set-aside copy remains.
                        let archive2 = SessionArchive(directory: directory, now: { base.addingTimeInterval(60) })
                        expect(!archive2.isDegraded && archive2.hasSetAsideCopies,
                               "Launch 2 reads sessions.json cleanly while seeing set-aside copy", &found)
                        let engine2 = SessionEngine(store: persistence, archive: archive2, ownBundleID: "fc.wavea4",
                                                    schedulesDwell: false, now: { base.addingTimeInterval(60) })
                        let store2 = SessionStore(engine: engine2, schedulesTicker: false,
                                                  metadataArchive: SessionMetadataArchive(directory: directory),
                                                  now: { base.addingTimeInterval(60) })
                        let failure2 = store2.recoverSharingIfNeeded()
                        let kept2 = (try? SharingWorkspaceFiles.loadPending(from: directory)) ?? nil
                        expect(kept2 == pending, "Launch 2 kept sharing-pending.json as it was", &found)
                        expect(failure2?.contains("Recovery") == true && failure2?.contains("Reopen Daybook") != true,
                               "Launch 2 sync recovery directs user to Recovery, got \(String(describing: failure2))", &found)
                    }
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

                    if kind == .unreadableRecords {
                        // Launch 2: clean `[]` beside `sessions-unreadable-*.json`.
                        let launch2 = SessionArchive(directory: directory, now: { base.addingTimeInterval(60) })
                        expect(!launch2.isDegraded && launch2.hasSetAsideCopies,
                               "Launch 2 reads sessions.json cleanly while seeing set-aside copy", &found)
                        let reloaded2 = DecisionHistory(directory: directory, now: base.addingTimeInterval(60))
                        expect(!reloaded2.pendingAfterIsCommitted(in: launch2),
                               "Launch 2 does not treat empty addition as committed beside set-aside copy", &found)
                        expect(reloaded2.owed(in: launch2).isEmpty,
                               "Launch 2 offers no owed work beside set-aside copy", &found)
                        let reconcile2 = reloaded2.reconcile(archive: launch2)
                        expect(reconcile2?.contains("Recovery") == true && reconcile2?.contains("Reopen Daybook") != true,
                               "Launch 2 reconcile directs user to Recovery, got \(String(describing: reconcile2))", &found)
                        expect(reloaded2.document.pending != nil,
                               "Launch 2 leaves pending correction intact", &found)
                        let engine2 = SessionEngine(store: persistence, archive: launch2, ownBundleID: "fc.wavea4",
                                                    schedulesDwell: false, now: { base.addingTimeInterval(60) })
                        let store2 = SessionStore(engine: engine2, schedulesTicker: false,
                                                  metadataArchive: SessionMetadataArchive(directory: directory),
                                                  now: { base.addingTimeInterval(60) })
                        expect(store2.settleOwedWork().contains(discarded.id),
                               "Launch 2 keeps owed record held beside set-aside copy", &found)
                        expect(SessionMetadataArchive(directory: directory).metadata(for: discarded.id)?.power.isEmpty != false,
                               "Launch 2 did not run owed step beside set-aside copy", &found)
                        let onDisk2 = DecisionHistory(directory: directory, now: base.addingTimeInterval(60)).document.pending
                        expect(onDisk2?.owed == [owed] && onDisk2?.removed.map(\.id) == [discarded.id],
                               "Launch 2 preserved correction-history.json pending correction and owed work", &found)
                    }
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
                expect(persistence.loadState()?.awayDecisions?.contains { $0.id == answered.id && $0.decision == .tookBreak } == true,
                       "\(kind): no cleared receipt was saved", &found)
                if kind == .unreadableRecords {
                    // Launch 2: clean `[]` beside `sessions-unreadable-*.json`.
                    let archive2 = SessionArchive(directory: directory, now: { clock.value.addingTimeInterval(60) })
                    expect(!archive2.isDegraded && archive2.hasSetAsideCopies,
                           "Launch 2 reads sessions.json cleanly while seeing set-aside copy", &found)
                    let restored2 = SessionEngine(store: persistence, archive: archive2,
                                                  ownBundleID: "fc.wavea4", schedulesDwell: false,
                                                  now: { clock.value.addingTimeInterval(60) })
                    restored2.restore(from: snapshot)
                    let receipt2 = restored2.lastAwayDecision
                    expect(receipt2?.decision == .tookBreak && receipt2?.insertedRecord?.id == inserted.id,
                           "Launch 2 preserved the away answer and its record beside set-aside copy", &found)
                    expect(persistence.loadState()?.awayDecisions?.contains { $0.id == answered.id && $0.decision == .tookBreak } == true,
                           "Launch 2 saved no cleared receipt", &found)
                }
                return found
            }
        }
        return problems
    }

    private static func incompleteHistoryDefersRestoreTeardown() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            enum RestoreMode: CaseIterable {
                case launch1Unreadable
                case launch1ReadOnly
                case launch2SetAside
            }

            for mode in RestoreMode.allCases {
                problems += withDefaults("h16-restore-\(mode)") { persistence -> [String] in
                    var found: [String] = []
                    persistence.longAwayCap = 3_600
                    let later = base.addingTimeInterval(20_000)

                    func preparedDirectory() -> URL {
                        let dir = SelfTest.scratchDirectory()
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        switch mode {
                        case .launch1Unreadable:
                            damage(dir, .unreadableRecords)
                        case .launch1ReadOnly:
                            damage(dir, .readOnly)
                        case .launch2SetAside:
                            write([], in: dir)
                            try? Data("corrupt".utf8).write(to: dir.appendingPathComponent("\(SessionArchive.setAsidePrefix)1700000000.json"))
                        }
                        return dir
                    }

                    // Awaiting snapshot left past longAwayCap skips endStretch and preserves .awaiting in UserDefaults.
                    let awaitingDir = preparedDirectory()
                    let pendingID = UUID()
                    var awaitingSnap = PersistedState(
                        state: .awaitingUserDecision(away: 1_200, lastApp: "Editor"),
                        name: "Deep Focus",
                        sessionStart: base,
                        totalPaused: 1_200,
                        pausedSpans: nil,
                        pauseStart: nil,
                        away: nil,
                        lastApp: "Editor",
                        lastAppBundleID: "test.wavea4.editor",
                        decisionStarted: base.addingTimeInterval(1_800),
                        savedAt: base.addingTimeInterval(1_800),
                        threadID: UUID(),
                        activeWorkType: .deepWork,
                        isAuto: false,
                        shadowAway: 0)
                    awaitingSnap.pendingDecisionID = pendingID
                    awaitingSnap.awayReturnedAt = base.addingTimeInterval(1_800)
                    persistence.saveState(awaitingSnap)

                    let awaitingArchive = SessionArchive(directory: awaitingDir, now: { later })
                    expect(awaitingArchive.isHistoryIncomplete,
                           "\(mode): archive should report isHistoryIncomplete", &found)
                    let awaitingEngine = SessionEngine(store: persistence, archive: awaitingArchive,
                                                       ownBundleID: "fc.wavea4", schedulesDwell: false, now: { later })
                    awaitingEngine.restore(from: awaitingSnap)
                    let stillAwaiting: Bool
                    if case .awaitingUserDecision = awaitingEngine.state { stillAwaiting = true } else { stillAwaiting = false }
                    expect(stillAwaiting,
                           "\(mode): restore kept .awaitingUserDecision past cap instead of ending stretch, got \(awaitingEngine.state)", &found)
                    expect(persistence.loadState()?.kind == .awaiting && persistence.loadState()?.pendingDecisionID == pendingID,
                           "\(mode): UserDefaults preserved .awaiting and pendingDecisionID", &found)
                    expect(awaitingArchive.records.isEmpty,
                           "\(mode): restore wrote no stretch record from !answerSaved", &found)

                    // Outgrown activeBreak (standalone and session break) stays protected across
                    // restore, live SessionStore timer ticks (including sustained input), and cold relaunch.
                    for onBreak in [false, true] {
                        let breakDir = preparedDirectory()
                        let brk = ActiveBreak(start: base, plannedEnd: base.addingTimeInterval(600),
                                              label: "Walk", threadID: onBreak ? UUID() : nil)
                        var breakSnap = PersistedState(
                            state: onBreak ? .paused(reason: .onBreak) : .idle,
                            name: onBreak ? "Deep Focus" : "",
                            sessionStart: base.addingTimeInterval(-1_800),
                            totalPaused: 0,
                            pausedSpans: nil,
                            pauseStart: onBreak ? base : nil,
                            away: nil,
                            lastApp: "Editor",
                            lastAppBundleID: "test.wavea4.editor",
                            decisionStarted: nil,
                            savedAt: base,
                            threadID: brk.threadID ?? UUID(),
                            activeWorkType: .deepWork,
                            isAuto: false,
                            shadowAway: 0)
                        breakSnap.activeBreak = brk
                        persistence.saveState(breakSnap)

                        let tickClock = TestClock(brk.plannedEnd.addingTimeInterval(1))
                        let breakArchive = SessionArchive(directory: breakDir, now: { tickClock.value })
                        let breakEngine = SessionEngine(store: persistence, archive: breakArchive,
                                                        ownBundleID: "fc.wavea4", schedulesDwell: false,
                                                        now: { tickClock.value })
                        breakEngine.restore(from: breakSnap)
                        expect(breakEngine.activeBreak?.id == brk.id && breakEngine.isActiveBreakProtectedByIncompleteHistory,
                               "\(mode) onBreak=\(onBreak): restore preserved and protected activeBreak", &found)
                        expect(breakArchive.records.isEmpty,
                               "\(mode) onBreak=\(onBreak): restore fabricated no break record", &found)
                        expect(persistence.loadState()?.activeBreak?.id == brk.id,
                               "\(mode) onBreak=\(onBreak): UserDefaults preserved activeBreak", &found)

                        // Exercise sustained input before the separate expiry path becomes due.
                        let breakStore = SessionStore(engine: breakEngine, schedulesTicker: false,
                                                      metadataArchive: SessionMetadataArchive(directory: breakDir),
                                                      now: { tickClock.value },
                                                      idle: IdleMonitor(idleSeconds: { 0 }),
                                                      readDisplayAwake: { true })
                        for _ in 0...SustainedActivity.required {
                            breakStore.runTick()
                            tickClock.advance(1)
                        }
                        expect(tickClock.value < brk.capEnd(longAwayCap: persistence.longAwayCap)
                               && breakEngine.activeBreak?.id == brk.id && breakArchive.records.isEmpty
                               && breakStore.correctionError == nil,
                               "\(mode) onBreak=\(onBreak): sustained input before the cap must leave the break alone", &found)
                        tickClock.value = later
                        expect(breakEngine.expireBreakIfOutgrown() == nil && breakEngine.activeBreak?.id == brk.id,
                               "\(mode) onBreak=\(onBreak): direct expireBreakIfOutgrown() defers while protected", &found)
                        for _ in 0..<65 {
                            breakStore.runTick()
                            tickClock.advance(1)
                        }
                        expect(breakEngine.activeBreak?.id == brk.id,
                               "\(mode) onBreak=\(onBreak): runTick() kept restored activeBreak intact", &found)
                        expect(breakArchive.records.isEmpty,
                               "\(mode) onBreak=\(onBreak): runTick() fabricated no break record", &found)
                        expect(breakStore.correctionError == nil,
                               "\(mode) onBreak=\(onBreak): runTick() emitted no false error, got \(String(describing: breakStore.correctionError))",
                               &found)
                        expect(persistence.loadState()?.activeBreak?.id == brk.id,
                               "\(mode) onBreak=\(onBreak): UserDefaults kept activeBreak after ticks", &found)

                        // Subsequent cold relaunch restoring from preferences under still-incomplete history.
                        if let savedAfterTicks = persistence.loadState() {
                            let coldArchive = SessionArchive(directory: breakDir, now: { tickClock.value })
                            let coldEngine = SessionEngine(store: persistence, archive: coldArchive,
                                                           ownBundleID: "fc.wavea4", schedulesDwell: false,
                                                           now: { tickClock.value })
                            coldEngine.restore(from: savedAfterTicks)
                            expect(coldEngine.activeBreak?.id == brk.id
                                   && coldEngine.isActiveBreakProtectedByIncompleteHistory,
                                   "\(mode) onBreak=\(onBreak): cold relaunch kept restored activeBreak intact", &found)
                            expect(coldArchive.records.isEmpty,
                                   "\(mode) onBreak=\(onBreak): cold relaunch fabricated no break record", &found)
                            expect(persistence.loadState()?.activeBreak?.id == brk.id,
                                   "\(mode) onBreak=\(onBreak): UserDefaults kept activeBreak across cold relaunch", &found)
                        } else {
                            found.append("\(mode) onBreak=\(onBreak): preferences snapshot missing before cold relaunch")
                        }
                    }
                    return found
                }
            }
            return problems
        }
    }

    private static func readOnlyStandaloneBreakRefusesClearing() -> [String] {
        withDefaults("h16-ro-standalone-break") { persistence -> [String] in
            var found: [String] = []
            let directory = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            damage(directory, .readOnly)

            let clock = TestClock(base)
            let archive = SessionArchive(directory: directory, now: { clock.value })
            expect(archive.isReadOnly, "setup archive must be read-only", &found)

            let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                       schedulesDwell: false, now: { clock.value })
            expect(engine.startBreak(length: 300, label: "Walk") && engine.state == .idle,
                   "setup started standalone break", &found)
            guard let brk = engine.activeBreak else {
                return found + ["setup did not set activeBreak"]
            }

            // Closing even immediately would clear the persisted break.
            expect(engine.endBreak(at: clock.value) == nil && engine.awayDecisionError != nil
                   && engine.activeBreak?.id == brk.id && persistence.loadState()?.activeBreak?.id == brk.id,
                   "read-only standalone break below the minimum must stay active", &found)
            engine.awayDecisionError = nil
            // Duration >= minimumRecordedSession: endBreak(at:) must refuse cleanly.
            clock.advance(400)
            expect(engine.endBreak(at: clock.value) == nil,
                   "read-only standalone endBreak(at:) must return nil", &found)
            expect(engine.awayDecisionError != nil,
                   "read-only standalone endBreak(at:) must set awayDecisionError", &found)
            expect(engine.activeBreak?.id == brk.id,
                   "read-only standalone endBreak(at:) must keep activeBreak intact", &found)
            expect(persistence.loadState()?.activeBreak?.id == brk.id
                   && persistence.loadState()?.pendingRests == nil,
                   "read-only standalone endBreak(at:) must keep activeBreak in UserDefaults without pendingRests", &found)

            // Past capEnd: expireBreakIfOutgrown() must also refuse cleanly.
            engine.awayDecisionError = nil
            clock.advance(persistence.longAwayCap + 60)
            expect(engine.expireBreakIfOutgrown() == nil,
                   "read-only standalone expireBreakIfOutgrown() must return nil", &found)
            expect(engine.awayDecisionError != nil,
                   "read-only standalone expireBreakIfOutgrown() must set awayDecisionError", &found)
            expect(engine.activeBreak?.id == brk.id,
                   "read-only standalone expireBreakIfOutgrown() must keep activeBreak intact", &found)
            expect(persistence.loadState()?.activeBreak?.id == brk.id
                   && persistence.loadState()?.pendingRests == nil,
                   "read-only standalone expireBreakIfOutgrown() must keep activeBreak without pendingRests", &found)

            // Cold relaunch preserves activeBreak intact without pendingRests.
            if let saved = persistence.loadState() {
                let reloadedArchive = SessionArchive(directory: directory, now: { clock.value })
                let reloadedEngine = SessionEngine(store: persistence, archive: reloadedArchive,
                                                   ownBundleID: "fc.wavea4", schedulesDwell: false,
                                                   now: { clock.value })
                reloadedEngine.restore(from: saved)
                expect(reloadedEngine.state == .idle && reloadedEngine.activeBreak?.id == brk.id,
                       "cold relaunch preserved read-only standalone activeBreak", &found)
                expect(persistence.loadState()?.activeBreak?.id == brk.id
                       && persistence.loadState()?.pendingRests == nil,
                       "UserDefaults preserved read-only standalone activeBreak across cold relaunch", &found)
            } else {
                found.append("preferences snapshot missing before read-only standalone cold relaunch")
            }
            return found
        }
    }

    private static func incompleteHistoryDefersLeisureAndAssistant() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            defer { WorkTypeCatalog.shared.apply(customisations: []) }

            let kept = record("Morning", at: -7_200)
            let damaged = record("Damaged", at: -3_600)
            guard let encoded = try? JSONEncoder().encode([kept, damaged]),
                  var elements = (try? JSONSerialization.jsonObject(with: encoded)) as? [[String: Any]] else {
                return ["could not build partly readable archive fixture"]
            }
            elements[1]["workSeconds"] = "not a number"
            guard let partlyReadable = try? JSONSerialization.data(withJSONObject: elements) else {
                return ["could not serialise partly readable archive fixture"]
            }

            // Part A: SessionStore.recordLeisure() defers under writable isDegraded AND Launch 2 hasSetAsideCopies.
            let leisureDir = SelfTest.scratchDirectory()
            try? FileManager.default.createDirectory(at: leisureDir, withIntermediateDirectories: true)
            try? partlyReadable.write(to: leisureDir.appendingPathComponent("sessions.json"))
            let watchStart = base
            let afterWatch = watchStart.addingTimeInterval(25 * 60)
            let leisureBeats = BeatArchive(directory: leisureDir.appendingPathComponent(BeatArchive.folderName))
            for beat in LeisureBlockChecks.watching(20, from: watchStart) { try? leisureBeats.append(beat) }

            problems += withDefaults("h16-leisure") { persistence -> [String] in
                var found: [String] = []
                persistence.activityRuleAutomationEnabled = true
                // Launch 1: writable partly-read archive (`!isReadOnly && hadUnreadableRecords`).
                let l1Archive = SessionArchive(directory: leisureDir, now: { afterWatch })
                expect(!l1Archive.isReadOnly && l1Archive.hadUnreadableRecords && l1Archive.isDegraded,
                       "leisure Launch 1 should be writable yet degraded", &found)
                let l1Evidence = ActivityEvidence(archive: BeatArchive(directory: leisureDir.appendingPathComponent(BeatArchive.folderName)))
                let l1Engine = SessionEngine(store: persistence, archive: l1Archive, ownBundleID: "fc.wavea4",
                                             schedulesDwell: false, now: { afterWatch })
                let l1Store = SessionStore(engine: l1Engine, schedulesTicker: false,
                                           metadataArchive: SessionMetadataArchive(directory: leisureDir),
                                           activityEvidence: l1Evidence, now: { afterWatch })
                l1Store.recordLeisure()
                expect(l1Store.leisureStore.blocks.isEmpty,
                       "recordLeisure deferred on Launch 1 writable degraded archive, got \(l1Store.leisureStore.blocks)", &found)

                // Launch 2: clean sessions.json beside set-aside copy (`!isDegraded && hasSetAsideCopies`).
                let l2Archive = SessionArchive(directory: leisureDir, now: { afterWatch.addingTimeInterval(60) })
                expect(!l2Archive.isDegraded && l2Archive.hasSetAsideCopies,
                       "leisure Launch 2 should be non-degraded with hasSetAsideCopies", &found)
                let l2Evidence = ActivityEvidence(archive: BeatArchive(directory: leisureDir.appendingPathComponent(BeatArchive.folderName)))
                let l2Engine = SessionEngine(store: persistence, archive: l2Archive, ownBundleID: "fc.wavea4",
                                             schedulesDwell: false, now: { afterWatch.addingTimeInterval(60) })
                let l2Store = SessionStore(engine: l2Engine, schedulesTicker: false,
                                           metadataArchive: SessionMetadataArchive(directory: leisureDir),
                                           activityEvidence: l2Evidence, now: { afterWatch.addingTimeInterval(60) })
                l2Store.recordLeisure()
                expect(l2Store.leisureStore.blocks.isEmpty,
                       "recordLeisure deferred on Launch 2 beside set-aside copy, got \(l2Store.leisureStore.blocks)", &found)

                // Healthy control: removing set-aside copies lets recordLeisure record the 20m block.
                let names = (try? FileManager.default.contentsOfDirectory(atPath: leisureDir.path)) ?? []
                for name in names where name.hasPrefix(SessionArchive.setAsidePrefix) {
                    try? FileManager.default.removeItem(at: leisureDir.appendingPathComponent(name))
                }
                let l3Archive = SessionArchive(directory: leisureDir, now: { afterWatch.addingTimeInterval(120) })
                expect(!l3Archive.isHistoryIncomplete, "healthy control should have complete history", &found)
                let l3Evidence = ActivityEvidence(archive: BeatArchive(directory: leisureDir.appendingPathComponent(BeatArchive.folderName)))
                let l3Engine = SessionEngine(store: persistence, archive: l3Archive, ownBundleID: "fc.wavea4",
                                             schedulesDwell: false, now: { afterWatch.addingTimeInterval(120) })
                let l3Store = SessionStore(engine: l3Engine, schedulesTicker: false,
                                           metadataArchive: SessionMetadataArchive(directory: leisureDir),
                                           activityEvidence: l3Evidence, now: { afterWatch.addingTimeInterval(120) })
                l3Store.recordLeisure()
                expect(l3Store.leisureStore.blocks.count == 1,
                       "healthy control recorded the leisure block, got \(l3Store.leisureStore.blocks.count)", &found)
                return found
            }

            // Part B: SessionStore.installCategoryAssistant(_:) defers aiLabels settlement/archival
            // under isDegraded AND Launch 2 hasSetAsideCopies.
            let aiDir = SelfTest.scratchDirectory()
            try? FileManager.default.createDirectory(at: aiDir, withIntermediateDirectories: true)
            try? partlyReadable.write(to: aiDir.appendingPathComponent("sessions.json"))
            let fingerprint = ActivityFingerprint(shares: Array(repeating: 0, count: AppPurpose.allCases.count),
                                                  topApps: ["test.wavea4.editor", ""], siteKind: "none")
            var book = AILabelBook()
            let labelID = "ai.\(UUID().uuidString)"
            guard let made = book.addUnkeptLabel(id: labelID, name: "WaveA4Defer", dominant: .coding,
                                                 fingerprint: fingerprint, now: base) else {
                return problems + ["could not create AILabel fixture"]
            }
            book.recordAnswer(.pick(WorkType.deepWork.rawValue), recordID: UUID(), fingerprint: fingerprint,
                              offered: [WorkType.deepWork.rawValue], now: base)
            _ = AILabelStore(directory: aiDir, now: base).save(book, at: base)
            let later = base.addingTimeInterval(AILabelConstants.answerExpiry + 60)

            problems += withDefaults("h16-assistant") { persistence -> [String] in
                var found: [String] = []
                var keptDef = made.hiddenDefinition
                keptDef.isUnkeptAILabel = false
                persistence.workTypeDefinitions += [keptDef]

                // Launch 1: degraded writable archive.
                let l1Archive = SessionArchive(directory: aiDir, now: { later })
                expect(l1Archive.isDegraded && !l1Archive.isReadOnly,
                       "assistant Launch 1 should be degraded and writable", &found)
                let l1Engine = SessionEngine(store: persistence, archive: l1Archive, ownBundleID: "fc.wavea4",
                                             schedulesDwell: false, now: { later })
                let l1Store = SessionStore(engine: l1Engine, schedulesTicker: false,
                                           metadataArchive: SessionMetadataArchive(directory: aiDir), now: { later })
                let l1Assistant = CategoryAssistant(store: l1Store, labels: AILabelStore(directory: aiDir, now: later),
                                                    assigns: { false })
                l1Store.installCategoryAssistant(l1Assistant)
                let afterL1 = AILabelStore(directory: aiDir, now: later).book
                expect(afterL1.labels.contains { $0.id == labelID } && afterL1.answers.count == 1,
                       "Launch 1 degraded archive deferred aiLabels settlement and stale archival", &found)

                // Launch 2: clean sessions.json beside set-aside copy.
                let l2Archive = SessionArchive(directory: aiDir, now: { later.addingTimeInterval(60) })
                expect(!l2Archive.isDegraded && l2Archive.hasSetAsideCopies,
                       "assistant Launch 2 should see hasSetAsideCopies without isDegraded", &found)
                let l2Engine = SessionEngine(store: persistence, archive: l2Archive, ownBundleID: "fc.wavea4",
                                             schedulesDwell: false, now: { later.addingTimeInterval(60) })
                let l2Store = SessionStore(engine: l2Engine, schedulesTicker: false,
                                           metadataArchive: SessionMetadataArchive(directory: aiDir),
                                           now: { later.addingTimeInterval(60) })
                let l2Assistant = CategoryAssistant(store: l2Store,
                                                    labels: AILabelStore(directory: aiDir, now: later.addingTimeInterval(60)),
                                                    assigns: { false })
                l2Store.installCategoryAssistant(l2Assistant)
                let afterL2 = AILabelStore(directory: aiDir, now: later.addingTimeInterval(60)).book
                expect(afterL2.labels.contains { $0.id == labelID } && afterL2.answers.count == 1,
                       "Launch 2 beside set-aside copy deferred aiLabels settlement and stale archival", &found)

                // Healthy control: removing set-aside copies settles the kept label and prunes stale answer.
                let names = (try? FileManager.default.contentsOfDirectory(atPath: aiDir.path)) ?? []
                for name in names where name.hasPrefix(SessionArchive.setAsidePrefix) {
                    try? FileManager.default.removeItem(at: aiDir.appendingPathComponent(name))
                }
                let l3Archive = SessionArchive(directory: aiDir, now: { later.addingTimeInterval(120) })
                let l3Engine = SessionEngine(store: persistence, archive: l3Archive, ownBundleID: "fc.wavea4",
                                             schedulesDwell: false, now: { later.addingTimeInterval(120) })
                let l3Store = SessionStore(engine: l3Engine, schedulesTicker: false,
                                           metadataArchive: SessionMetadataArchive(directory: aiDir),
                                           now: { later.addingTimeInterval(120) })
                let l3Assistant = CategoryAssistant(store: l3Store,
                                                    labels: AILabelStore(directory: aiDir, now: later.addingTimeInterval(120)),
                                                    assigns: { false })
                l3Store.installCategoryAssistant(l3Assistant)
                let afterL3 = AILabelStore(directory: aiDir, now: later.addingTimeInterval(120)).book
                expect(!afterL3.labels.contains { $0.id == labelID } && afterL3.answers.isEmpty,
                       "healthy launch settled the kept AI label and archived stale answers", &found)
                return found
            }
            return problems
        }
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
            func launch(_ directory: URL, _ persistence: PersistenceStore)
                -> (store: SessionStore, archive: SessionArchive, usage: AppUsageArchive) {
                let archive = SessionArchive(directory: directory, now: { base })
                let usage = AppUsageArchive(directory: directory, now: { base })
                let engine = SessionEngine(store: persistence, archive: archive, ownBundleID: "fc.wavea4",
                                           schedulesDwell: false, now: { base })
                let store = SessionStore(engine: engine, schedulesTicker: false,
                                         metadataArchive: SessionMetadataArchive(directory: directory), now: { base })
                store.attach(tracker: AppUsageTracker(archive: usage, ownBundleID: "fc.wavea4",
                                                      idle: .disabled, now: { base }), usage: usage)
                store.recordGoalResultsIfNewDay()
                return (store, archive, usage)
            }

            func removeFiles(in directory: URL, matching predicate: (String) -> Bool) {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
                for name in names where predicate(name) {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
                }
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
                    let launched = launch(directory, persistence)
                    expect(persistence.goalResultsByDay[yesterdayKey] == nil,
                           "\(kind) session history froze yesterday as \(String(describing: persistence.goalResultsByDay[yesterdayKey]))", &found)
                    expect(launched.store.goalResultsDayKey != todayKey,
                           "\(kind) session history marked today's closing pass as done", &found)
                    if kind == .unreadableRecords {
                        // Launch 2: clean sessions.json beside unresolved sessions-unreadable-*.json still defers.
                        let launch2 = launch(directory, persistence)
                        expect(!launch2.archive.isDegraded && launch2.archive.hasSetAsideCopies,
                               "Launch 2 reads sessions.json cleanly while seeing sessions-unreadable-*.json", &found)
                        expect(persistence.goalResultsByDay[yesterdayKey] == nil,
                               "Launch 2 with sessions-unreadable-*.json froze yesterday", &found)
                        expect(launch2.store.goalResultsDayKey != todayKey,
                               "Launch 2 with sessions-unreadable-*.json marked today's closing pass as done", &found)
                    }
                }

                // Launch 2 with clean sessions.json beside legacy sessions-corrupt-*.json also defers.
                let legacyAsideDir = SelfTest.scratchDirectory()
                write([worked], in: legacyAsideDir)
                AppUsageArchive(directory: legacyAsideDir, now: { base }).record(appUse)
                try? Data("corrupt".utf8).write(to: legacyAsideDir.appendingPathComponent("\(SessionArchive.legacySetAsidePrefix)1700000000.json"))
                let legacyAsideLaunch = launch(legacyAsideDir, persistence)
                expect(!legacyAsideLaunch.archive.isDegraded && legacyAsideLaunch.archive.hasSetAsideCopies,
                       "legacy sessions-corrupt-*.json sets hasSetAsideCopies", &found)
                expect(persistence.goalResultsByDay[yesterdayKey] == nil && legacyAsideLaunch.store.goalResultsDayKey != todayKey,
                       "legacy sessions-corrupt-*.json must keep yesterday open without advancing goalResultsDayKey", &found)

                // App use that cannot be read at all (I/O error -> isReadOnly), beside whole session history.
                let usageless = SelfTest.scratchDirectory()
                write([worked], in: usageless)
                try? FileManager.default.createDirectory(at: usageless.appendingPathComponent("app-usage.json"),
                                                         withIntermediateDirectories: true)
                let unreadUsage = launch(usageless, persistence)
                expect(persistence.goalResultsByDay[yesterdayKey] == nil,
                       "unreadable app use froze yesterday", &found)
                expect(unreadUsage.store.goalResultsDayKey != todayKey,
                       "unreadable app use marked today's closing pass as done", &found)

                // Corrupt AppUsageArchive snapshot (app-usage.json invalid JSON): Launch 1 + Launch 2 defer until resolved.
                let corruptUsageDir = SelfTest.scratchDirectory()
                write([worked], in: corruptUsageDir)
                try? Data("not valid usage json".utf8).write(to: corruptUsageDir.appendingPathComponent("app-usage.json"))
                let corruptUsageL1 = launch(corruptUsageDir, persistence)
                expect(corruptUsageL1.usage.hadUnreadableRecords && corruptUsageL1.usage.isDegraded
                       && corruptUsageL1.usage.hasSetAsideCopies && !corruptUsageL1.usage.isReadOnly,
                       "corrupt app-usage.json Launch 1 sets hadUnreadableRecords, isDegraded, and hasSetAsideCopies", &found)
                expect(persistence.goalResultsByDay[yesterdayKey] == nil && corruptUsageL1.store.goalResultsDayKey != todayKey,
                       "corrupt app-usage.json Launch 1 froze yesterday or advanced goalResultsDayKey", &found)
                let corruptUsageL2 = launch(corruptUsageDir, persistence)
                expect(!corruptUsageL2.usage.isDegraded && corruptUsageL2.usage.hasSetAsideCopies,
                       "corrupt app-usage.json Launch 2 still reports hasSetAsideCopies", &found)
                expect(persistence.goalResultsByDay[yesterdayKey] == nil && corruptUsageL2.store.goalResultsDayKey != todayKey,
                       "corrupt app-usage.json Launch 2 froze yesterday or advanced goalResultsDayKey", &found)

                // Corrupt AppUsageArchive journal (app-usage-journal.jsonl unreadable complete line): Launch 1 + Launch 2 defer.
                let corruptJournalDir = SelfTest.scratchDirectory()
                write([worked], in: corruptJournalDir)
                try? Data("not a valid journal line\n".utf8)
                    .write(to: corruptJournalDir.appendingPathComponent("app-usage-journal.jsonl"))
                let corruptJournalL1 = launch(corruptJournalDir, persistence)
                expect(corruptJournalL1.usage.hadUnreadableRecords && corruptJournalL1.usage.isDegraded
                       && corruptJournalL1.usage.hasSetAsideCopies && !corruptJournalL1.usage.isReadOnly,
                       "corrupt app-usage-journal.jsonl Launch 1 sets hadUnreadableRecords, isDegraded, and hasSetAsideCopies", &found)
                expect(persistence.goalResultsByDay[yesterdayKey] == nil && corruptJournalL1.store.goalResultsDayKey != todayKey,
                       "corrupt app-usage-journal.jsonl Launch 1 froze yesterday or advanced goalResultsDayKey", &found)
                let corruptJournalL2 = launch(corruptJournalDir, persistence)
                expect(!corruptJournalL2.usage.isDegraded && corruptJournalL2.usage.hasSetAsideCopies,
                       "corrupt app-usage-journal.jsonl Launch 2 still reports hasSetAsideCopies", &found)
                expect(persistence.goalResultsByDay[yesterdayKey] == nil && corruptJournalL2.store.goalResultsDayKey != todayKey,
                       "corrupt app-usage-journal.jsonl Launch 2 froze yesterday or advanced goalResultsDayKey", &found)

                // The first launch that reads both whole with no unresolved set-aside copies judges the day.
                removeFiles(in: directory) {
                    $0.hasPrefix(SessionArchive.setAsidePrefix) || $0.hasPrefix(SessionArchive.legacySetAsidePrefix)
                }
                write([worked], in: directory)
                let healthy = launch(directory, persistence)
                expect(!healthy.archive.isHistoryIncomplete && !healthy.usage.isHistoryIncomplete,
                       "healthy launch has complete sessions and app usage", &found)
                let result = persistence.goalResultsByDay[yesterdayKey]?.first { $0.goalID == goal.id }
                expect(result?.met == true && (result?.counted ?? 0) >= 1_800,
                       "a healthy launch judged yesterday on its work, got \(String(describing: result))", &found)
                expect(healthy.store.goalResultsDayKey == todayKey,
                       "a healthy launch marked today's closing pass as done", &found)

                // Resolving corrupt app-usage set-aside copies also allows closing yesterday cleanly.
                removeFiles(in: corruptUsageDir) { $0.hasPrefix(AppUsageArchive.corruptSnapshotPrefix) }
                AppUsageArchive(directory: corruptUsageDir, now: { base }).record(appUse)
                persistence.goalResultsByDay = [:]
                let resolvedUsage = launch(corruptUsageDir, persistence)
                expect(!resolvedUsage.usage.hasSetAsideCopies && resolvedUsage.store.goalResultsDayKey == todayKey
                       && persistence.goalResultsByDay[yesterdayKey]?.first(where: { $0.goalID == goal.id })?.met == true,
                       "resolving app-usage-corrupt-*.json allows yesterday to close cleanly", &found)

                removeFiles(in: corruptJournalDir) { $0.hasPrefix(AppUsageArchive.corruptJournalPrefix) }
                AppUsageArchive(directory: corruptJournalDir, now: { base }).record(appUse)
                persistence.goalResultsByDay = [:]
                let resolvedJournal = launch(corruptJournalDir, persistence)
                expect(!resolvedJournal.usage.hasSetAsideCopies && resolvedJournal.store.goalResultsDayKey == todayKey
                       && persistence.goalResultsByDay[yesterdayKey]?.first(where: { $0.goalID == goal.id })?.met == true,
                       "resolving app-usage-journal-corrupt-*.jsonl allows yesterday to close cleanly", &found)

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

    private static func appUsageRecoveryHandlesRenameCollisionsAndFallbacks() -> [String] {
        struct UsageEnvelope: Codable {
            let metadata: AppUsageMetadata
            let sessions: [AppUsageSession]
        }

        var problems: [String] = []
        let manager = FileManager.default

        // 1. Real EEXIST collision: pre-existing app-usage-recovered-<stem>.json stays untouched,
        //    recoverable app-usage-corrupt-<stem>.json is merged and renamed to -2.json.
        let collisionDir = SelfTest.scratchDirectory()
        defer { try? manager.removeItem(at: collisionDir) }
        try? manager.createDirectory(at: collisionDir, withIntermediateDirectories: true)
        let stem = "1788016625"
        let existingRecoveredURL = collisionDir.appendingPathComponent("app-usage-recovered-\(stem).json")
        let existingBytes = Data("existing-recovered-bytes".utf8)
        try? existingBytes.write(to: existingRecoveredURL)

        let recoveredSession = AppUsageSession(bundleID: "test.wavea4.editor", appName: "Editor",
                                               start: base.addingTimeInterval(-1_800),
                                               end: base.addingTimeInterval(-900))
        let corruptURL = collisionDir.appendingPathComponent("\(AppUsageArchive.corruptSnapshotPrefix)\(stem).json")
        if let encoded = try? JSONEncoder().encode(UsageEnvelope(
            metadata: AppUsageMetadata(accurateFrom: base), sessions: [recoveredSession])) {
            try? encoded.write(to: corruptURL)
        } else {
            return ["could not encode recoverable app-usage fixture"]
        }

        let recoveredArchive = AppUsageArchive(directory: collisionDir, now: { base })
        expect(recoveredArchive.sessions.contains(where: { $0.id == recoveredSession.id }),
               "collision recovery merged records from app-usage-corrupt-\(stem).json", &problems)
        expect((try? Data(contentsOf: existingRecoveredURL)) == existingBytes,
               "existing app-usage-recovered-\(stem).json bytes must stay untouched", &problems)
        expect(!manager.fileExists(atPath: corruptURL.path),
               "corrupt-named file must be renamed away after collision recovery", &problems)
        let suffixedURL = collisionDir.appendingPathComponent("app-usage-recovered-\(stem)-2.json")
        expect(manager.fileExists(atPath: suffixedURL.path),
               "collision recovery must rename corrupt copy to app-usage-recovered-\(stem)-2.json", &problems)
        expect(!recoveredArchive.hasSetAsideCopies && recoveredArchive.recoveryFailure == nil
               && !recoveredArchive.isDegraded && !recoveredArchive.isHistoryIncomplete,
               "collision recovery leaves archive healthy and unblocks goals", &problems)

        // 2. Exhausted maxAttempts: 1 returns an error without overwriting existing target.
        // 3. No exclusive rename support: keep the source and any existing target.
        let fallbackDir = SelfTest.scratchDirectory()
        defer { try? manager.removeItem(at: fallbackDir) }
        try? manager.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
        let fbStem = "999000"
        let fbSource = fallbackDir.appendingPathComponent("\(AppUsageArchive.corruptSnapshotPrefix)\(fbStem).json")
        let fbExisting = fallbackDir.appendingPathComponent("app-usage-recovered-\(fbStem).json")
        let fbSourceBytes = Data("source-corrupt".utf8)
        let fbExistingBytes = Data("preexisting-recovered".utf8)
        try? fbSourceBytes.write(to: fbSource)
        try? fbExistingBytes.write(to: fbExisting)

        guard case .opened(let dirFD) = SafeSetAsideScanner.openDirectory(at: fallbackDir) else {
            return problems + ["could not open fallback directory for rename check"]
        }
        defer { close(dirFD) }

        let exhausted = AppUsageArchive.renameRecoveredSetAsideFile(
            inDirectoryFD: dirFD,
            from: fbSource.lastPathComponent,
            toStem: fbStem,
            maxAttempts: 1
        )
        expect(exhausted.renamedTo == nil && exhausted.error != nil,
               "exhausted maxAttempts must return a non-nil error", &problems)
        expect((try? Data(contentsOf: fbExisting)) == fbExistingBytes
               && (try? Data(contentsOf: fbSource)) == fbSourceBytes,
               "exhausted maxAttempts must leave both existing and source files untouched", &problems)

        for unsupported in [ENOTSUP, ENOSYS] {
            let result = AppUsageArchive.renameRecoveredSetAsideFile(
                inDirectoryFD: dirFD, from: fbSource.lastPathComponent, toStem: fbStem,
                renameExclusive: { _, _, _, _, _ in
                    errno = unsupported
                    return -1
                })
            expect(result.renamedTo == nil && result.error != nil
                   && (try? Data(contentsOf: fbSource)) == fbSourceBytes
                   && (try? Data(contentsOf: fbExisting)) == fbExistingBytes,
                   "unsupported exclusive rename (\(unsupported)) must report failure and preserve both files", &problems)
        }

        return problems
    }

    private static func settingsDiagnosticsWarnWheneverGoalsPaused() -> [String] {
        struct UsageEnvelope: Codable {
            let metadata: AppUsageMetadata
            let sessions: [AppUsageSession]
        }

        var problems: [String] = []
        let manager = FileManager.default
        let revealPhrase = "Reveal Data Folder in Settings › Privacy & Data"

        func checkPausedWarning(_ diag: SettingsDiagnostics, label: String) {
            expect(diag.recoverySummary != SettingsDiagnostics.cleanRecoverySummary && diag.hasRecoveryWarning,
                   "\(label): diagnostics must report a recovery warning instead of clean/All healthy, got \(diag.recoverySummary)",
                   &problems)
            expect(diag.recoverySummary.contains(revealPhrase),
                   "\(label): diagnostics must direct user to Privacy & Data folder, got \(diag.recoverySummary)",
                   &problems)
            expect(diag.recoveryDescription.localizedCaseInsensitiveContains("goal")
                   && diag.copyReport(dataFolderName: "Fixture").contains(diag.recoveryDescription),
                   "\(label): visible and copied diagnostics must explain the goal pause, got \(diag.recoveryDescription)",
                   &problems)
        }

        // 1. Corrupt app-usage.json: Launch 1 AND Launch 2.
        let corruptUsageDir = SelfTest.scratchDirectory()
        defer { try? manager.removeItem(at: corruptUsageDir) }
        try? manager.createDirectory(at: corruptUsageDir, withIntermediateDirectories: true)
        try? Data("not valid usage json".utf8).write(to: corruptUsageDir.appendingPathComponent("app-usage.json"))
        let usageL1 = AppUsageArchive(directory: corruptUsageDir, now: { base })
        let sessionsClean1 = SessionArchive(directory: corruptUsageDir, now: { base })
        checkPausedWarning(SettingsDiagnostics.live(usage: usageL1, sessions: sessionsClean1, dataDirectory: corruptUsageDir),
                           label: "corrupt app-usage.json Launch 1")
        let usageL2 = AppUsageArchive(directory: corruptUsageDir, now: { base.addingTimeInterval(60) })
        checkPausedWarning(SettingsDiagnostics.live(usage: usageL2, sessions: sessionsClean1, dataDirectory: corruptUsageDir),
                           label: "corrupt app-usage.json Launch 2")

        // 2. Corrupt app-usage-journal.jsonl: Launch 1 AND Launch 2.
        let corruptJournalDir = SelfTest.scratchDirectory()
        defer { try? manager.removeItem(at: corruptJournalDir) }
        try? manager.createDirectory(at: corruptJournalDir, withIntermediateDirectories: true)
        try? Data("not a journal line\n".utf8)
            .write(to: corruptJournalDir.appendingPathComponent("app-usage-journal.jsonl"))
        let journalL1 = AppUsageArchive(directory: corruptJournalDir, now: { base })
        let sessionsClean2 = SessionArchive(directory: corruptJournalDir, now: { base })
        checkPausedWarning(SettingsDiagnostics.live(usage: journalL1, sessions: sessionsClean2, dataDirectory: corruptJournalDir),
                           label: "corrupt app-usage-journal.jsonl Launch 1")
        let journalL2 = AppUsageArchive(directory: corruptJournalDir, now: { base.addingTimeInterval(60) })
        checkPausedWarning(SettingsDiagnostics.live(usage: journalL2, sessions: sessionsClean2, dataDirectory: corruptJournalDir),
                           label: "corrupt app-usage-journal.jsonl Launch 2")

        // 3. Read-only AppUsageArchive (I/O error).
        let roUsageDir = SelfTest.scratchDirectory()
        defer { try? manager.removeItem(at: roUsageDir) }
        try? manager.createDirectory(at: roUsageDir.appendingPathComponent("app-usage.json"),
                                     withIntermediateDirectories: true)
        let roUsage = AppUsageArchive(directory: roUsageDir, now: { base })
        expect(roUsage.isReadOnly, "setup read-only usage archive", &problems)
        checkPausedWarning(SettingsDiagnostics.live(usage: roUsage, sessions: nil, dataDirectory: roUsageDir),
                           label: "read-only AppUsageArchive")

        // 4. Persistent rename failure (recoveryFailure != nil) when directory is read-only during recoverSetAsideFiles.
        let renameFailDir = SelfTest.scratchDirectory()
        defer {
            try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: renameFailDir.path)
            try? manager.removeItem(at: renameFailDir)
        }
        try? manager.createDirectory(at: renameFailDir, withIntermediateDirectories: true)
        let sharedUse = AppUsageSession(bundleID: "test.wavea4.editor", appName: "Editor",
                                        start: base.addingTimeInterval(-600), end: base)
        if let envData = try? JSONEncoder().encode(UsageEnvelope(
            metadata: AppUsageMetadata(accurateFrom: base), sessions: [sharedUse])) {
            try? envData.write(to: renameFailDir.appendingPathComponent("app-usage.json"))
            try? envData.write(to: renameFailDir.appendingPathComponent("\(AppUsageArchive.corruptSnapshotPrefix)1788016625.json"))
        }
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: renameFailDir.path)
        let renameFailUsage = AppUsageArchive(directory: renameFailDir, now: { base })
        expect(renameFailUsage.recoveryFailure == .rename && renameFailUsage.isDegraded && renameFailUsage.hasSetAsideCopies,
               "read-only directory rename failure must set recoveryFailure, isDegraded, and hasSetAsideCopies", &problems)
        let renameDiag = SettingsDiagnostics.live(usage: renameFailUsage, sessions: nil, dataDirectory: renameFailDir)
        checkPausedWarning(renameDiag, label: "AppUsageArchive rename failure")
        expect(renameDiag.recoverySummary.contains("renaming"), "rename failure must identify its stage", &problems)

        // A missing record requires a snapshot write before rename. Neither file
        // may change if the snapshot cannot be committed.
        let saveDir = SelfTest.scratchDirectory()
        defer {
            try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: saveDir.path)
            try? manager.removeItem(at: saveDir)
        }
        try? manager.createDirectory(at: saveDir, withIntermediateDirectories: true)
        let snapshot = saveDir.appendingPathComponent("app-usage.json")
        let aside = saveDir.appendingPathComponent("\(AppUsageArchive.corruptSnapshotPrefix)1788016625.json")
        let older = AppUsageSession(bundleID: "test.wavea4.older", appName: "Older",
                                    start: base.addingTimeInterval(-1_800), end: base.addingTimeInterval(-900))
        guard let snapshotBytes = try? JSONEncoder().encode(UsageEnvelope(
            metadata: AppUsageMetadata(accurateFrom: base), sessions: [sharedUse])),
              let asideBytes = try? JSONEncoder().encode([older]) else {
            return problems + ["could not encode the compaction fixture"]
        }
        try? snapshotBytes.write(to: snapshot)
        try? asideBytes.write(to: aside)
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: saveDir.path)
        let refused = AppUsageArchive(directory: saveDir, now: { base })
        let saveDiag = SettingsDiagnostics.live(usage: refused, dataDirectory: saveDir)
        checkPausedWarning(saveDiag, label: "AppUsageArchive compaction failure")
        expect(refused.recoveryFailure == .compaction && refused.isHistoryIncomplete
               && refused.sessions.map(\.id) == [sharedUse.id]
               && (try? Data(contentsOf: snapshot)) == snapshotBytes && (try? Data(contentsOf: aside)) == asideBytes
               && saveDiag.recoverySummary.contains("couldn't save") && !saveDiag.recoverySummary.contains("renaming"),
               "failed compaction must preserve both sources without announcing a successful merge", &problems)
        try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: saveDir.path)
        let retried = AppUsageArchive(directory: saveDir, now: { base })
        expect(!retried.isHistoryIncomplete && retried.sessions.map(\.id) == [older.id, sharedUse.id]
               && AppUsageArchive(directory: saveDir, now: { base }).sessions.map(\.id) == [older.id, sharedUse.id],
               "retry must preserve both records exactly once through another launch", &problems)

        // 5. SessionArchive with isHistoryIncomplete == true when no timestamped filename is listable
        //    (both non-timestamp name and symlinked directory).
        let oddNameDir = SelfTest.scratchDirectory()
        defer { try? manager.removeItem(at: oddNameDir) }
        write([], in: oddNameDir)
        try? Data("corrupt".utf8).write(to: oddNameDir.appendingPathComponent("\(SessionArchive.setAsidePrefix)manual.json"))
        let oddSessions = SessionArchive(directory: oddNameDir, now: { base })
        let oddUsage = AppUsageArchive(directory: oddNameDir, now: { base })
        expect(oddSessions.isHistoryIncomplete && !oddSessions.isReadOnly,
               "non-timestamped set-aside copy must mark sessions isHistoryIncomplete", &problems)
        checkPausedWarning(SettingsDiagnostics.live(usage: oddUsage, sessions: oddSessions, dataDirectory: oddNameDir),
                           label: "sessions isHistoryIncomplete (non-timestamp filename)")

        let cleanDir = SelfTest.scratchDirectory()
        defer { try? manager.removeItem(at: cleanDir) }
        try? manager.createDirectory(at: cleanDir, withIntermediateDirectories: true)
        let cleanUsage = AppUsageArchive(directory: cleanDir, now: { base })

        for kind in Damage.allCases {
            let sessionDir = SelfTest.scratchDirectory()
            defer { try? manager.removeItem(at: sessionDir) }
            damage(sessionDir, kind)
            let sessions = SessionArchive(directory: sessionDir, now: { base })
            let diag = SettingsDiagnostics.live(usage: cleanUsage, sessions: sessions, dataDirectory: sessionDir)
            checkPausedWarning(diag, label: "session recovery \(kind)")
            expect(diag.goalClosureNotice != nil && !diag.recoverySummary.contains("goal"),
                   "session goal notice must be separate from the existing diagnostic", &problems)
        }

        let symRoot = SelfTest.scratchDirectory()
        defer { try? manager.removeItem(at: symRoot) }
        let realDir = symRoot.appendingPathComponent("real", isDirectory: true)
        let symDir = symRoot.appendingPathComponent("linked", isDirectory: true)
        try? manager.createDirectory(at: realDir, withIntermediateDirectories: true)
        try? manager.createSymbolicLink(at: symDir, withDestinationURL: realDir)
        let symSessions = SessionArchive(directory: symDir, now: { base })
        expect(symSessions.isHistoryIncomplete, "symlinked directory must fail closed for sessions", &problems)
        checkPausedWarning(SettingsDiagnostics.live(usage: cleanUsage, sessions: symSessions, dataDirectory: symDir),
                           label: "sessions isHistoryIncomplete (uninspectable symlinked directory)")

        // 6. Clean control still reports cleanRecoverySummary and no warning.
        let cleanDiag = SettingsDiagnostics.live(usage: cleanUsage,
                                                 sessions: SessionArchive(directory: cleanDir, now: { base }),
                                                 dataDirectory: cleanDir)
        expect(cleanDiag.recoverySummary == SettingsDiagnostics.cleanRecoverySummary && !cleanDiag.hasRecoveryWarning,
               "clean archive must still report cleanRecoverySummary without warning, got \(cleanDiag.recoverySummary)",
               &problems)

        return problems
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

        // Concurrent read probes use LOCK_SH | LOCK_NB and never contend with each other.
        let sharedFD = open(lock.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if sharedFD >= 0, flock(sharedFD, LOCK_SH | LOCK_NB) == 0 {
            expect(!InstanceLock.isHeld(in: folder),
                   "a concurrent shared probe does not make isHeld report held", &problems)
            close(sharedFD)
        } else {
            if sharedFD >= 0 { close(sharedFD) }
            problems.append("could not hold a shared lock to verify LOCK_SH non-contention")
        }

        // A lock file an earlier build left readable by everyone is narrowed only after flock succeeds.
        let older = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: older, withIntermediateDirectories: true)
        let olderLock = older.appendingPathComponent(InstanceLock.fileName)
        try? Data().write(to: olderLock)
        try? manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: olderLock.path)
        let holderFD = open(olderLock.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if holderFD >= 0, flock(holderFD, LOCK_EX | LOCK_NB) == 0 {
            let contender = InstanceLock.acquire(in: older)
            expect(contender == .heldElsewhere,
                   "a contender sees heldElsewhere while another copy holds the lock, got \(contender)", &problems)
            expect(mode(olderLock).map { $0 & 0o777 } == 0o644,
                   "a contender does not fchmod the lock file before flock succeeds", &problems)
            close(holderFD)
        } else {
            if holderFD >= 0 { close(holderFD) }
            problems.append("could not hold the older lock file to verify fchmod ordering")
        }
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
        expect(throughLink == .unsafe, "a link at the lock's name fails closed as unsafe, got \(throughLink)", &problems)
        expect((try? Data(contentsOf: target)) == Data("keep".utf8), "the link's target is untouched", &problems)
        expect(InstanceLock.isHeld(in: linked), "a link at the lock's name never reads as free", &problems)
        let dangling = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: dangling, withIntermediateDirectories: true)
        let nowhere = dangling.appendingPathComponent("nowhere")
        try? manager.createSymbolicLink(at: dangling.appendingPathComponent(InstanceLock.fileName), withDestinationURL: nowhere)
        expect(InstanceLock.acquire(in: dangling) == .unsafe && !manager.fileExists(atPath: nowhere.path),
               "a dangling link fails closed as unsafe and creates nothing", &problems)
        expect(InstanceLock.isHeld(in: dangling), "a dangling link never reads as free", &problems)

        // Something that is not a plain file (directory, FIFO, hardlink) is unsafe.
        let notAFile = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: notAFile.appendingPathComponent(InstanceLock.fileName), withIntermediateDirectories: true)
        expect(InstanceLock.acquire(in: notAFile) == .unsafe, "a folder at the lock's name is unsafe", &problems)
        expect(InstanceLock.isHeld(in: notAFile), "a folder at the lock's name never reads as free", &problems)

        let fifoFolder = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: fifoFolder, withIntermediateDirectories: true)
        let fifoPath = fifoFolder.appendingPathComponent(InstanceLock.fileName).path
        if mkfifo(fifoPath, 0o600) == 0 {
            expect(InstanceLock.isHeld(in: fifoFolder),
                   "a FIFO at the lock's name fails closed without blocking", &problems)
            expect(InstanceLock.acquire(in: fifoFolder) == .unsafe,
                   "a FIFO at the lock's name returns unsafe without blocking", &problems)
        } else {
            problems.append("could not create a FIFO to test non-blocking lock hardening")
        }

        let hardlinkFolder = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: hardlinkFolder, withIntermediateDirectories: true)
        let hardlinkSource = hardlinkFolder.appendingPathComponent("original")
        let hardlinkLock = hardlinkFolder.appendingPathComponent(InstanceLock.fileName)
        try? Data("keep".utf8).write(to: hardlinkSource)
        if link(hardlinkSource.path, hardlinkLock.path) == 0 {
            expect(InstanceLock.acquire(in: hardlinkFolder) == .unsafe,
                   "a hardlinked lock file (st_nlink > 1) fails closed as unsafe", &problems)
            expect(InstanceLock.isHeld(in: hardlinkFolder),
                   "a hardlinked lock file never reads as free", &problems)
        } else {
            problems.append("could not create a hardlink to test st_nlink hardening")
        }

        // Symlinked directory, broken-symlink directory, and symlinked parent directory are unsafe.
        let symRoot = SelfTest.scratchDirectory()
        let realDir = symRoot.appendingPathComponent("real", isDirectory: true)
        try? manager.createDirectory(at: realDir, withIntermediateDirectories: true)
        let symDir = symRoot.appendingPathComponent("sym-dir", isDirectory: true)
        try? manager.createSymbolicLink(at: symDir, withDestinationURL: realDir)
        expect(InstanceLock.acquire(in: symDir) == .unsafe,
               "a symlinked lock directory fails closed as unsafe", &problems)
        expect(InstanceLock.isHeld(in: symDir),
               "a symlinked lock directory never reads as free", &problems)

        let brokenTarget = symRoot.appendingPathComponent("missing-target", isDirectory: true)
        let brokenDir = symRoot.appendingPathComponent("broken-dir", isDirectory: true)
        try? manager.createSymbolicLink(at: brokenDir, withDestinationURL: brokenTarget)
        expect(InstanceLock.acquire(in: brokenDir) == .unsafe && !manager.fileExists(atPath: brokenTarget.path),
               "a broken-symlink lock directory fails closed as unsafe and creates nothing", &problems)
        expect(InstanceLock.isHeld(in: brokenDir),
               "a broken-symlink lock directory never reads as free", &problems)

        let underSymParent = symDir.appendingPathComponent("Daybook", isDirectory: true)
        expect(InstanceLock.acquire(in: underSymParent) == .unsafe
               && !manager.fileExists(atPath: realDir.appendingPathComponent("Daybook").path),
               "a lock directory under a symlinked parent fails closed as unsafe without creating anything", &problems)
        expect(InstanceLock.isHeld(in: underSymParent),
               "a lock directory under a symlinked parent never reads as free", &problems)

        // M3: Intermediate ancestor symlink (depth >= 2 above target) fails closed without creating anything.
        let deepRealMid = symRoot.appendingPathComponent("real-mid", isDirectory: true)
        let deepRealNested = deepRealMid.appendingPathComponent("nested", isDirectory: true)
        try? manager.createDirectory(at: deepRealNested, withIntermediateDirectories: true)
        let deepMidLink = symRoot.appendingPathComponent("mid-link", isDirectory: true)
        try? manager.createSymbolicLink(at: deepMidLink, withDestinationURL: deepRealMid)
        let deepThroughMid = deepMidLink.appendingPathComponent("nested/Daybook", isDirectory: true)
        expect(InstanceLock.acquire(in: deepThroughMid) == .unsafe
               && !manager.fileExists(atPath: deepRealNested.appendingPathComponent("Daybook").path),
               "a lock directory under a depth>=2 symlinked ancestor fails closed as unsafe without creating anything",
               &problems)
        expect(InstanceLock.isHeld(in: deepThroughMid),
               "a lock directory under a depth>=2 symlinked ancestor never reads as free", &problems)

        // A genuinely read-only directory reports benign unavailable (not unsafe).
        let readOnlyDir = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path) }
        expect(InstanceLock.acquire(in: readOnlyDir) == .unavailable,
               "a read-only directory reports benign unavailable", &problems)

        // H3: Authoritative fallback lock cross-lock coherence as lock availability changes.
        let authFallbackRoot = SelfTest.scratchDirectory()
        let authPrimary = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: authPrimary, withIntermediateDirectories: true)
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: authPrimary.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: authPrimary.path) }
        if case .acquiredFallback(let fdA) = InstanceLock.acquireAuthoritative(in: authPrimary,
                                                                               fallbackRoot: authFallbackRoot) {
            var closedA = false
            defer { if !closedA { close(fdA) } }
            try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: authPrimary.path)
            let recoveredB = InstanceLock.acquireAuthoritative(in: authPrimary, fallbackRoot: authFallbackRoot)
            expect(recoveredB == .heldElsewhere && !InstanceLock.isHeld(in: authPrimary),
                   "recovered primary sees heldElsewhere while fallback lock is held and closes primary FD, got \(recoveredB)",
                   &problems)
            close(fdA)
            closedA = true
            let afterReleaseC = InstanceLock.acquireAuthoritative(in: authPrimary, fallbackRoot: authFallbackRoot)
            if case .acquired(let fdC) = afterReleaseC {
                close(fdC)
            } else {
                problems.append("after fallback release, primary acquires cleanly, got \(afterReleaseC)")
            }
        } else {
            problems.append("read-only primary should acquire authoritative fallback lock")
        }

        // H3: Primary held -> primary becomes read-only -> Copy B still sees heldElsewhere.
        let authPrimary2 = SelfTest.scratchDirectory()
        let authFallbackRoot2 = SelfTest.scratchDirectory()
        let authLockFile2 = authPrimary2.appendingPathComponent(InstanceLock.fileName)
        defer {
            try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: authPrimary2.path)
            try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: authLockFile2.path)
        }
        if case .acquired(let primaryFD) = InstanceLock.acquireAuthoritative(in: authPrimary2,
                                                                             fallbackRoot: authFallbackRoot2) {
            defer { close(primaryFD) }
            try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: authPrimary2.path)
            let contenderDirRO = InstanceLock.acquireAuthoritative(in: authPrimary2, fallbackRoot: authFallbackRoot2)
            expect(contenderDirRO == .heldElsewhere,
                   "second copy sees heldElsewhere when primary dir becomes 0o555, got \(contenderDirRO)", &problems)
            try? manager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: authLockFile2.path)
            let contenderFileRO = InstanceLock.acquireAuthoritative(in: authPrimary2, fallbackRoot: authFallbackRoot2)
            expect(contenderFileRO == .heldElsewhere
                   && !InstanceLock.isFallbackHeld(for: authPrimary2, fallbackRoot: authFallbackRoot2),
                   "second copy sees heldElsewhere via primary O_RDONLY cross-check and releases fallback FD, got \(contenderFileRO)",
                   &problems)
        } else {
            problems.append("writable primary should acquire primary lock")
        }

        // H3: Non-private (0o755) fallback lock directory fails closed as unsafe.
        let looseFBRoot = SelfTest.scratchDirectory()
        let looseFBDir = InstanceLock.fallbackLockDirectory(under: looseFBRoot)
        try? manager.createDirectory(at: looseFBDir, withIntermediateDirectories: true)
        try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: looseFBDir.path)
        expect(InstanceLock.acquireAuthoritative(in: readOnlyDir, fallbackRoot: looseFBRoot) == .unsafe,
               "non-private (0o755) fallback lock directory fails closed as unsafe", &problems)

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

    private static func launchFallbackDecisions() -> [String] {
        var problems: [String] = []
        let now: TimeInterval = 1_700_000_100.0
        let incumbent = InstanceLock.LivePeer(pid: 500, startTime: now - 10.0)
        let simultaneousLow = InstanceLock.LivePeer(pid: 100, startTime: now - 0.5)
        let simultaneousHigh = InstanceLock.LivePeer(pid: 200, startTime: now - 0.5)
        let unknownPeer = InstanceLock.LivePeer(pid: 500, startTime: nil)

        // Established incumbent (even with higher PID 500 vs newcomer PID 100) forces handOff on ALL outcomes.
        expect(InstanceLock.decideLaunch(outcome: .acquired(42), ownPID: 100, selfStartTime: now,
                                         livePeers: [incumbent], legacyAppIsRunning: false) == .handOff(targetPID: 500),
               "acquired hands off to an established higher-PID incumbent", &problems)
        expect(InstanceLock.decideLaunch(outcome: .acquiredFallback(42), ownPID: 100, selfStartTime: now,
                                         livePeers: [incumbent], legacyAppIsRunning: false) == .handOff(targetPID: 500),
               "acquiredFallback hands off to an established higher-PID incumbent", &problems)
        expect(InstanceLock.decideLaunch(outcome: .unavailable, ownPID: 100, selfStartTime: now,
                                         livePeers: [incumbent], legacyAppIsRunning: false) == .handOff(targetPID: 500),
               "unavailable hands off to an established higher-PID incumbent", &problems)

        // Unknown startTime (peer or self) fails closed as an established incumbent.
        expect(InstanceLock.decideLaunch(outcome: .acquired(42), ownPID: 100, selfStartTime: now,
                                         livePeers: [unknownPeer]) == .handOff(targetPID: 500),
               "unknown peer startTime fails closed as incumbent on acquired", &problems)
        expect(InstanceLock.decideLaunch(outcome: .acquired(42), ownPID: 100, selfStartTime: nil,
                                         livePeers: [simultaneousHigh]) == .handOff(targetPID: 200),
               "unknown selfStartTime fails closed as incumbent on acquired", &problems)
        expect(InstanceLock.decideLaunch(outcome: .unavailable, ownPID: 100, selfStartTime: now,
                                         livePeers: [unknownPeer]) == .handOff(targetPID: 500),
               "unknown peer startTime fails closed as incumbent on unavailable", &problems)

        // Multiple incumbents pick earliest startTime, tie-breaking by lowest PID.
        expect(InstanceLock.decideLaunch(outcome: .acquired(42), ownPID: 100, selfStartTime: now,
                                         livePeers: [
                                             InstanceLock.LivePeer(pid: 300, startTime: now - 5.0),
                                             InstanceLock.LivePeer(pid: 900, startTime: now - 20.0),
                                             InstanceLock.LivePeer(pid: 400, startTime: now - 20.0),
                                         ]) == .handOff(targetPID: 400),
               "multiple incumbents tie-break by earliest startTime then lowest PID", &problems)

        // Simultaneous contenders (within 2.0s window):
        // - .acquired proceeds with the kernel lock (and still proceeds when legacyAppIsRunning so quitLegacyApp runs).
        expect(InstanceLock.decideLaunch(outcome: .acquired(42), ownPID: 200, selfStartTime: now,
                                         livePeers: [simultaneousLow, simultaneousHigh],
                                         legacyAppIsRunning: true) == .proceedWithLock(42),
               "acquired proceeds over simultaneous contenders and legacyApp", &problems)

        // Either PID can win the verified fallback. The loser is already handing off.
        expect(InstanceLock.decideLaunch(outcome: .acquiredFallback(42), ownPID: 100, selfStartTime: now,
                                         livePeers: [simultaneousLow, simultaneousHigh],
                                         legacyAppIsRunning: false) == .proceedWithLock(42),
               "acquiredFallback proceeds for the lowest simultaneous PID", &problems)
        let winner = InstanceLock.decideLaunch(outcome: .acquiredFallback(42), ownPID: 200,
                                               selfStartTime: now, livePeers: [simultaneousLow])
        let loser = InstanceLock.decideLaunch(outcome: .heldElsewhere, ownPID: 100,
                                              selfStartTime: now, livePeers: [simultaneousHigh])
        expect(winner == .proceedWithLock(42) && loser == .handOff(targetPID: nil),
               "a higher-PID fallback winner must keep running when the lower PID lost the lock", &problems)

        // - .unavailable hands off for higher PID and FAILS CLOSED (.refuseUnavailable) for lone/lowest PID.
        expect(InstanceLock.decideLaunch(outcome: .unavailable, ownPID: 200, selfStartTime: now,
                                         livePeers: [simultaneousLow, simultaneousHigh],
                                         legacyAppIsRunning: false) == .handOff(targetPID: 100),
               "unavailable hands off to a lower-PID simultaneous contender", &problems)
        expect(InstanceLock.decideLaunch(outcome: .unavailable, ownPID: 200, selfStartTime: now,
                                         livePeers: [simultaneousLow],
                                         legacyAppIsRunning: false) == .handOff(targetPID: 100),
               "unavailable hands off to a lower-PID simultaneous contender even if ownPID is unlisted", &problems)
        expect(InstanceLock.decideLaunch(outcome: .unavailable, ownPID: 100, selfStartTime: now,
                                         livePeers: [simultaneousLow, simultaneousHigh],
                                         legacyAppIsRunning: false) == .refuseUnavailable,
               "unavailable fails closed rather than starting unguarded even for the lowest simultaneous PID", &problems)
        expect(InstanceLock.decideLaunch(outcome: .unavailable, ownPID: 100, selfStartTime: now,
                                         livePeers: [],
                                         legacyAppIsRunning: false) == .refuseUnavailable,
               "unavailable fails closed when no peers are running and no lock could be acquired", &problems)

        // Legacy app deferral, heldElsewhere, and unsafe fail-closed checks.
        expect(InstanceLock.decideLaunch(outcome: .unavailable, ownPID: 100, selfStartTime: now,
                                         livePeers: [simultaneousLow],
                                         legacyAppIsRunning: true) == .deferToLegacyApp,
               "unavailable defers when the legacy app is running (covering both launch and instance locks)", &problems)
        expect(InstanceLock.decideLaunch(outcome: .heldElsewhere, ownPID: 100, selfStartTime: now,
                                         livePeers: [simultaneousLow],
                                         legacyAppIsRunning: false) == .handOff(targetPID: nil),
               "heldElsewhere hands off without a specific tie-break PID", &problems)
        expect(InstanceLock.decideLaunch(outcome: .unsafe, ownPID: 100, selfStartTime: now,
                                         livePeers: [], legacyAppIsRunning: false) == .refuseUnsafe,
               "unsafe fails closed even when no other copy is running", &problems)
        expect(InstanceLock.decideLaunch(outcome: .unsafe, ownPID: 200, selfStartTime: now,
                                         livePeers: [incumbent], legacyAppIsRunning: true) == .refuseUnsafe,
               "unsafe fails closed ahead of any incumbent or legacy fallback", &problems)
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

        // The new folder is a link to a folder WITH history: it is never followed.
        let linkedWithHistory = folders()
        try? manager.createDirectory(at: linkedWithHistory.legacy, withIntermediateDirectories: true)
        try? history.write(to: linkedWithHistory.legacy.appendingPathComponent("sessions.json"))
        let targetWithHistory = linkedWithHistory.support.appendingPathComponent("target-history", isDirectory: true)
        try? manager.createDirectory(at: targetWithHistory, withIntermediateDirectories: true)
        let otherHistory = Data("[{\"name\":\"Other\"}]".utf8)
        try? otherHistory.write(to: targetWithHistory.appendingPathComponent("sessions.json"))
        try? manager.createSymbolicLink(at: linkedWithHistory.named, withDestinationURL: targetWithHistory)
        let toHistoryLink = NameMigration.carryFolders(support: linkedWithHistory.support,
                                                       named: linkedWithHistory.named, log: { _ in })
        expect(toHistoryLink?.standardizedFileURL == linkedWithHistory.legacy.standardizedFileURL,
               "a symlink at current pointing to history is never followed and keeps legacy, got \(String(describing: toHistoryLink))",
               &problems)
        expect(isLink(linkedWithHistory.named)
               && (try? Data(contentsOf: targetWithHistory.appendingPathComponent("sessions.json"))) == otherHistory,
               "the symlink and its target history are left untouched", &problems)
        expect((try? Data(contentsOf: linkedWithHistory.legacy.appendingPathComponent("sessions.json"))) == history,
               "the legacy history stays intact", &problems)

        // A symlinked parent directory for legacy or current refuses migration cleanly.
        let parentLinkRoot = SelfTest.scratchDirectory()
        let realSupport = parentLinkRoot.appendingPathComponent("real-support", isDirectory: true)
        let realLegacy = realSupport.appendingPathComponent(NameMigration.legacyFolderName, isDirectory: true)
        try? manager.createDirectory(at: realLegacy, withIntermediateDirectories: true)
        try? history.write(to: realLegacy.appendingPathComponent("sessions.json"))
        let symSupport = parentLinkRoot.appendingPathComponent("sym-support", isDirectory: true)
        try? manager.createSymbolicLink(at: symSupport, withDestinationURL: realSupport)
        let symSupportNamed = symSupport.appendingPathComponent("Renamed", isDirectory: true)
        let fromSymParent = NameMigration.carryFolders(support: symSupport, named: symSupportNamed, log: { _ in })
        expect(fromSymParent == nil
               && manager.fileExists(atPath: realLegacy.appendingPathComponent("sessions.json").path)
               && !manager.fileExists(atPath: realSupport.appendingPathComponent("Renamed").path),
               "a symlinked parent refuses to move legacy, got \(String(describing: fromSymParent))", &problems)

        let realCurrentParent = parentLinkRoot.appendingPathComponent("real-dest", isDirectory: true)
        try? manager.createDirectory(at: realCurrentParent, withIntermediateDirectories: true)
        let symCurrentParent = parentLinkRoot.appendingPathComponent("sym-dest", isDirectory: true)
        try? manager.createSymbolicLink(at: symCurrentParent, withDestinationURL: realCurrentParent)
        let destUnderSymParent = symCurrentParent.appendingPathComponent("Renamed", isDirectory: true)
        let usedWithSymDestParent = NameMigration.carryFolder(from: realLegacy, to: destUnderSymParent, log: { _ in })
        expect(usedWithSymDestParent.standardizedFileURL == realLegacy.standardizedFileURL
               && !manager.fileExists(atPath: realCurrentParent.appendingPathComponent("Renamed").path),
               "a symlinked destination parent keeps legacy in use, got \(usedWithSymDestParent.path)", &problems)

        // M3: Intermediate ancestor symlink (depth >= 2 above legacy/current) refuses migration cleanly.
        let midLinkRoot = SelfTest.scratchDirectory()
        let realMid = midLinkRoot.appendingPathComponent("real-mid", isDirectory: true)
        let realMidNested = realMid.appendingPathComponent("nested", isDirectory: true)
        let realMidLegacy = realMidNested.appendingPathComponent(NameMigration.legacyFolderName, isDirectory: true)
        try? manager.createDirectory(at: realMidLegacy, withIntermediateDirectories: true)
        try? history.write(to: realMidLegacy.appendingPathComponent("sessions.json"))
        let midLink = midLinkRoot.appendingPathComponent("mid-link", isDirectory: true)
        try? manager.createSymbolicLink(at: midLink, withDestinationURL: realMid)
        let midSupport = midLink.appendingPathComponent("nested", isDirectory: true)
        let midNamed = midSupport.appendingPathComponent("Renamed", isDirectory: true)
        let fromMidLink = NameMigration.carryFolders(support: midSupport, named: midNamed, log: { _ in })
        expect(fromMidLink == nil
               && (try? Data(contentsOf: realMidLegacy.appendingPathComponent("sessions.json"))) == history
               && !manager.fileExists(atPath: realMidNested.appendingPathComponent("Renamed").path),
               "a depth>=2 intermediate ancestor symlink refuses carryFolders and leaves files untouched, got \(String(describing: fromMidLink))",
               &problems)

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

        // M3: A running copy holding the authoritative fallback lock on a read-only legacy folder
        // also prevents migration from moving it.
        let liveFallback = folders()
        try? manager.createDirectory(at: liveFallback.legacy, withIntermediateDirectories: true)
        try? history.write(to: liveFallback.legacy.appendingPathComponent("sessions.json"))
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: liveFallback.legacy.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: liveFallback.legacy.path) }
        if case .acquiredFallback(let fallbackHeld) = InstanceLock.acquireAuthoritative(in: liveFallback.legacy) {
            let fromFallbackLive = NameMigration.carryFolders(support: liveFallback.support,
                                                              named: liveFallback.named, log: { _ in })
            expect(fromFallbackLive?.standardizedFileURL == liveFallback.legacy.standardizedFileURL
                   && !manager.fileExists(atPath: liveFallback.named.path),
                   "a legacy folder held via authoritative fallback lock is not moved, kept \(String(describing: fromFallbackLive))",
                   &problems)
            close(fallbackHeld)
        } else {
            problems.append("could not hold fallback lock on read-only legacy folder for the check")
        }

        // Aborted or refused NameMigration.migrate never mutates target preferences,
        // while clean descriptor-relative clearing (.DS_Store) + rename carries preferences.
        let migrateSuite = "fc-selftest-wavea4-migrate-\(UUID().uuidString)"
        if let defaults = MemoryDefaults.suite(named: migrateSuite) {
            defer { MemoryDefaults.remove(named: migrateSuite) }
            func verifyAbortedMigrate(
                _ label: String,
                legacyAppIsRunning: Bool = false,
                supportOverride: URL? = nil,
                namedOverride: URL? = nil,
                setup: (URL, URL, URL) -> (() -> Void)?
            ) {
                let caseFolders = folders()
                let support = supportOverride ?? caseFolders.support
                let legacy = support.appendingPathComponent(NameMigration.legacyFolderName, isDirectory: true)
                let named = namedOverride ?? caseFolders.named
                let legacyDom = "\(migrateSuite)-legacy-\(label)"
                let targetDom = "\(migrateSuite)-target-\(label)"
                defaults.setPersistentDomain(["fc.dailyGoal": 7_200], forName: legacyDom)
                defer {
                    defaults.removePersistentDomain(forName: legacyDom)
                    defaults.removePersistentDomain(forName: targetDom)
                }
                let cleanup = setup(support, legacy, named)
                defer { cleanup?() }
                let result = NameMigration.migrate(
                    defaults: defaults,
                    domain: targetDom,
                    support: support,
                    named: named,
                    legacyDomain: legacyDom,
                    legacyAppIsRunning: { legacyAppIsRunning },
                    log: { _ in }
                )
                let targetPrefs = defaults.persistentDomain(forName: targetDom)
                expect(!result.preferencesCarried
                       && (targetPrefs == nil || targetPrefs?.isEmpty == true)
                       && targetPrefs?[NameMigration.carriedKey] == nil,
                       "\(label): aborted migration must leave preferences untouched, got result=\(result) prefs=\(String(describing: targetPrefs))",
                       &problems)
                if legacyAppIsRunning {
                    expect(!result.canLaunch && result.keptLegacyDirectory == nil,
                           "\(label): running legacy app stops launch without keeping legacy dir", &problems)
                    expect((try? Data(contentsOf: legacy.appendingPathComponent("sessions.json"))) == history
                           && !manager.fileExists(atPath: named.path),
                           "\(label): running legacy app leaves legacy folder untouched", &problems)
                }
            }

            verifyAbortedMigrate("symlink-current-history") { support, legacy, named in
                try? manager.createDirectory(at: legacy, withIntermediateDirectories: true)
                try? history.write(to: legacy.appendingPathComponent("sessions.json"))
                let target = support.appendingPathComponent("target", isDirectory: true)
                try? manager.createDirectory(at: target, withIntermediateDirectories: true)
                try? history.write(to: target.appendingPathComponent("sessions.json"))
                try? manager.createSymbolicLink(at: named, withDestinationURL: target)
                return nil
            }
            verifyAbortedMigrate("live-lock") { _, legacy, _ in
                try? manager.createDirectory(at: legacy, withIntermediateDirectories: true)
                try? history.write(to: legacy.appendingPathComponent("sessions.json"))
                guard case .acquired(let fd) = InstanceLock.acquire(in: legacy) else { return nil }
                return { close(fd) }
            }
            verifyAbortedMigrate("live-fallback-lock") { _, legacy, _ in
                try? manager.createDirectory(at: legacy, withIntermediateDirectories: true)
                try? history.write(to: legacy.appendingPathComponent("sessions.json"))
                try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: legacy.path)
                guard case .acquiredFallback(let fd) = InstanceLock.acquireAuthoritative(in: legacy) else {
                    try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacy.path)
                    return nil
                }
                return {
                    close(fd)
                    try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacy.path)
                }
            }
            for fallback in [false, true] {
                let target = folders()
                try? manager.createDirectory(at: target.legacy, withIntermediateDirectories: true)
                try? history.write(to: target.legacy.appendingPathComponent("sessions.json"))
                try? manager.createDirectory(at: target.named, withIntermediateDirectories: true)
                if fallback {
                    try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: target.named.path)
                }
                defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.named.path) }
                let outcome = InstanceLock.acquireAuthoritative(in: target.named)
                guard let fd = outcome.acquiredDescriptor else {
                    problems.append("could not lock the migration destination, got \(outcome)")
                    continue
                }
                defer { close(fd) }
                expect(outcome == (fallback ? .acquiredFallback(fd) : .acquired(fd)),
                       "fixture must hold the expected destination lock, got \(outcome)", &problems)
                let domain = "\(migrateSuite)-held-destination-\(fallback)"
                defer { defaults.removePersistentDomain(forName: domain) }
                let result = NameMigration.migrate(defaults: defaults, domain: domain, support: target.support,
                                                   named: target.named, legacyDomain: "\(domain)-old", log: { _ in })
                expect(!result.canLaunch && !result.preferencesCarried
                       && defaults.persistentDomain(forName: domain)?[NameMigration.carriedKey] == nil
                       && (try? Data(contentsOf: target.legacy.appendingPathComponent("sessions.json"))) == history
                       && manager.fileExists(atPath: target.named.path)
                       && !manager.fileExists(atPath: target.named.appendingPathComponent("sessions.json").path),
                       "a locked destination must remain in place with preferences untouched, fallback=\(fallback)", &problems)
            }
            // Model a reported success whose destination is a different folder.
            // Only the inspected identity can authorize preferences or startup.
            let changed = folders()
            try? manager.createDirectory(at: changed.legacy, withIntermediateDirectories: true)
            try? history.write(to: changed.legacy.appendingPathComponent("sessions.json"))
            let changedDomain = "\(migrateSuite)-unverified"
            defer { defaults.removePersistentDomain(forName: changedDomain) }
            let unverified = NameMigration.migrate(
                defaults: defaults, domain: changedDomain, support: changed.support, named: changed.named,
                legacyDomain: "\(changedDomain)-old",
                renameExclusive: { _, _, parent, name, _ in mkdirat(parent, name, 0o700) }, log: { _ in })
            expect(!unverified.canLaunch && !unverified.preferencesCarried
                   && defaults.persistentDomain(forName: changedDomain)?[NameMigration.carriedKey] == nil
                   && manager.fileExists(atPath: changed.named.path)
                   && (try? Data(contentsOf: changed.legacy.appendingPathComponent("sessions.json"))) == history,
                   "a mismatched destination must stop launch before carrying preferences", &problems)
            verifyAbortedMigrate("stray-file") { _, legacy, named in
                try? manager.createDirectory(at: legacy, withIntermediateDirectories: true)
                try? history.write(to: legacy.appendingPathComponent("sessions.json"))
                try? manager.createDirectory(at: named, withIntermediateDirectories: true)
                try? Data("stray".utf8).write(to: named.appendingPathComponent("stray.tmp"))
                return nil
            }
            verifyAbortedMigrate("legacy-running", legacyAppIsRunning: true) { _, legacy, _ in
                try? manager.createDirectory(at: legacy, withIntermediateDirectories: true)
                try? history.write(to: legacy.appendingPathComponent("sessions.json"))
                return nil
            }
            verifyAbortedMigrate("symlink-parent", supportOverride: symSupport, namedOverride: symSupportNamed) { _, _, _ in
                nil
            }
            verifyAbortedMigrate("symlink-ancestor-mid", supportOverride: midSupport, namedOverride: midNamed) { _, _, _ in
                nil
            }

            // M3: Descriptor-relative clearing of empty current (.DS_Store) + rename succeeds cleanly.
            let cleanFolders = folders()
            let cleanLegacyDom = "\(migrateSuite)-legacy-clean"
            let cleanTargetDom = "\(migrateSuite)-target-clean"
            defaults.setPersistentDomain(["fc.dailyGoal": 7_200], forName: cleanLegacyDom)
            defer {
                defaults.removePersistentDomain(forName: cleanLegacyDom)
                defaults.removePersistentDomain(forName: cleanTargetDom)
            }
            try? manager.createDirectory(at: cleanFolders.legacy, withIntermediateDirectories: true)
            try? history.write(to: cleanFolders.legacy.appendingPathComponent("sessions.json"))
            try? manager.createDirectory(at: cleanFolders.named, withIntermediateDirectories: true)
            try? Data().write(to: cleanFolders.named.appendingPathComponent(".DS_Store"))
            let cleanResult = NameMigration.migrate(
                defaults: defaults,
                domain: cleanTargetDom,
                support: cleanFolders.support,
                named: cleanFolders.named,
                legacyDomain: cleanLegacyDom,
                legacyAppIsRunning: { false },
                log: { _ in }
            )
            let cleanPrefs = defaults.persistentDomain(forName: cleanTargetDom)
            expect(cleanResult == NameMigration.MigrationResult(canLaunch: true,
                                                                keptLegacyDirectory: nil,
                                                                preferencesCarried: true),
                   "descriptor-relative clear+rename should complete cleanly, got \(cleanResult)", &problems)
            expect((try? Data(contentsOf: cleanFolders.named.appendingPathComponent("sessions.json"))) == history
                   && !manager.fileExists(atPath: cleanFolders.legacy.path),
                   "descriptor-relative migration should move legacy into cleared current", &problems)
            expect(cleanPrefs?[NameMigration.carriedKey] as? Bool == true
                   && cleanPrefs?["fc.dailyGoal"] as? Int == 7_200,
                   "completed descriptor-relative migration should carry preferences", &problems)
        } else {
            problems.append("could not create isolated defaults for migration checks")
        }

        return problems
    }
    #endif
}
