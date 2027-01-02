import Foundation
#if !MAS_BUILD
import SQLite3
#endif

/// Regression coverage for background agent observation across screen lock,
/// display sleep, running sessions, multi-project T3 Code turns, Darwin pings,
/// and cascading split notices/undo.
enum BackgroundAgentAndSplitChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        var checks: [(String, () -> [String])] = [
            ("Locked and idle agent pings wake the ticker, record through lock black holes, and label as Agent",
             lockedAndIdleAgentPingsRecordedAndNamed),
            ("Cascading splits show only the undoable split at its cut moment and refuse out-of-order Undo cleanly",
             cascadingSplitNoticesAndUndo),
            ("A midnight split shows its receipt and Undo on the tail's day", midnightSplitNotice),
            ("Uncertain working intervals never inflate per-workspace confirmed working totals",
             uncertainWorkExcludedFromWorkspaceTotals),
        ]
        #if !MAS_BUILD
        checks += [
            ("T3 Code reader tracks parallel running turns across multiple projects without reading content",
             t3MultiProjectSQLiteRead),
            ("T3 Code keeps recording across screen lock, display sleep, and focus session start without crediting locked focus",
             lockedMacT3BackgroundWorkRecorded),
            ("True system sleep closes T3 runs and stops the ticker; clear discards pre-clear T3 time",
             sleepAndClearBoundT3Runs),
            ("Fresh T3 work holds unlocked auto-session qualification while staying off behind a lock",
             t3HoldsUnlockedAutoQualification),
        ]
        #endif
        return checks
    }

    private static func at(_ minutes: Double) -> Date {
        SelfTest.base.addingTimeInterval(minutes * 60)
    }

    private static func uncertainWorkExcludedFromWorkspaceTotals() -> [String] {
        var problems: [String] = []
        let ws = AgentWorkspace(path: "/tmp/projects/daybook")
        let key = AgentSessionKey(adapterID: "t3-code", provider: "t3-code", mode: .appServer,
                                  sourceInstance: "t3-local", sessionID: "thread-1")
        let confirmed = AgentActivityInterval(
            sessionKey: key, providerDisplayName: "T3 Code", adapterID: "t3-code",
            kind: .working, certainty: .confirmed, start: at(0), end: at(10), workspace: ws)
        let uncertain = AgentActivityInterval(
            sessionKey: key, providerDisplayName: "T3 Code", adapterID: "t3-code",
            kind: .working, certainty: .uncertainEnded, start: at(15), end: at(30), workspace: ws)
        let summary = AgentAttribution.summarize(
            in: DateInterval(start: at(0), end: at(40)),
            humanSpans: [],
            agentIntervals: [confirmed, uncertain])
        SelfTest.expectClose(summary.agentWorkingSeconds, 600, "top-level confirmed work is 10m", &problems)
        SelfTest.expectClose(summary.uncertainWorkingSeconds, 900, "top-level uncertain work is 15m", &problems)
        SelfTest.expectClose(summary.workspace(ws).agentWorkingSeconds, 600,
                             "workspace confirmed work excludes uncertain intervals, got \(summary.workspace(ws).agentWorkingSeconds)",
                             &problems)
        return problems
    }

    private static func lockedAndIdleAgentPingsRecordedAndNamed() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            expect(AgentHistoryChart.toolTitle(AgentActivityModel.pingAdapterID) == "Agent",
                   "agent-ping should label as Agent, got \(AgentHistoryChart.toolTitle(AgentActivityModel.pingAdapterID))",
                   &problems)

            let suite = "fc-selftest-bg-ping-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }

            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            prefs.isUsageTrackingEnabled = false
            let engine = SessionEngine(store: prefs, archive: SessionArchive(directory: dir, now: { clock.value }),
                                       ownBundleID: FocusConstants.bundleIdentifier, schedulesDwell: false,
                                       now: { clock.value })
            var displayAwake = false
            let store = SessionStore(engine: engine, schedulesTicker: true, now: { clock.value },
                                     idle: .disabled, readDisplayAwake: { displayAwake },
                                     frontmostApplication: { nil })
            let model = AgentActivityModel(
                preferences: AgentActivityPreferences(defaults: defaults),
                archive: AgentActivityArchive(directory: dir.appendingPathComponent(AgentActivityArchive.folderName)),
                socketURL: nil, startsReceiver: false, now: { clock.value })
            defer { model.shutdown() }
            store.attach(agentActivity: model)

            // Locked, idle, recording off: ticker starts asleep.
            store.screenLocked = true
            store.beginSystemAway(trigger: .screenLock)
            expect(!store.hasScheduledTicker, "idle locked store without T3 should not tick before a ping", &problems)

            // Pings arrive while locked: must wake ticker, advance liveMinuteTick, and record work.
            let initialMinuteTick = store.liveMinuteTick
            store.lastAgentPing = clock.value
            expect(store.hasScheduledTicker && model.hasOpenOutsideAgentWork,
                   "an agent ping while locked should wake the ticker and open an outside run", &problems)
            for _ in 1...6 {
                clock.advance(60)
                store.lastAgentPing = clock.value
                store.runTick()
            }
            expect(store.liveMinuteTick > initialMinuteTick,
                   "liveMinuteTick should advance while background agent work runs outside a session", &problems)
            SelfTest.expectClose(model.accounting(on: clock.value).agentWorkingSeconds, 360,
                                 "6 minutes of locked pings should be recorded, got \(model.accounting(on: clock.value).agentWorkingSeconds)",
                                 &problems)

            // Silence past the presence window closes the run and lets the ticker sleep again.
            clock.advance(AgentPresence.window + 10)
            store.runTick()
            expect(!model.hasOpenOutsideAgentWork && !store.hasScheduledTicker,
                   "silence past the presence window should close the ping run and stop the ticker", &problems)

            // Running session that gets locked (engine.state stays .running with awayInterval open):
            // pings during that locked awayInterval must still record into Agent History.
            displayAwake = true
            store.screenLocked = false
            store.confirmPresence(at: clock.value)
            engine.start(workType: .deepWork, intent: "Coding")
            clock.advance(60)
            let beforeLock = model.accounting(on: clock.value).agentWorkingSeconds
            store.screenLocked = true
            displayAwake = false
            store.beginSystemAway(trigger: .screenLock)
            expect(engine.state == .running, "setup: session stays running with awayInterval open", &problems)
            for _ in 0..<4 {
                store.lastAgentPing = clock.value
                store.runTick()
                clock.advance(60)
            }
            store.lastAgentPing = clock.value
            store.runTick()
            let addedWhileLocked = model.accounting(on: clock.value).agentWorkingSeconds - beforeLock
            SelfTest.expectClose(addedWhileLocked, 240,
                                 "locked pings during an open session awayInterval should record 4m, got \(addedWhileLocked)",
                                 &problems)
            return problems
        }
    }

    private static func cascadingSplitNoticesAndUndo() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let rig = SplitStoreChecks.rig()
            defer { MemoryDefaults.remove(named: rig.suite) }
            let store = rig.store
            let record = SplitStoreChecks.ended(rig)
            SplitStoreChecks.seed(rig, [record])

            let cut1 = record.start.addingTimeInterval(2_400)
            let cut2 = record.start.addingTimeInterval(3_000)
            // Run the split after the session ends, as can happen during a screen lock.
            rig.clock.value = record.end.addingTimeInterval(53 * 60)

            guard store.splitSession(recordID: record.id, at: cut1, tail: SplitStoreChecks.choice()),
                  let (_, middle) = SplitStoreChecks.halves(of: record, in: store),
                  let split1ID = store.lastCorrection?.id,
                  store.splitSession(recordID: middle.id, at: cut2, tail: SplitStoreChecks.choice()),
                  let (_, last) = SplitStoreChecks.halves(of: middle, in: store),
                  let split2ID = store.lastCorrection?.id else {
                return ["the two cascading splits were refused: \(store.correctionError ?? "no reason")"]
            }

            @MainActor func splitNotices() -> [(id: UUID, title: String, start: Date)] {
                store.storyTimelineItems(on: record.start).compactMap { item in
                    if case .correction(let id, let title, let range) = item, title == "Session split" {
                        return (id, title, range.start)
                    }
                    return nil
                }
            }

            let shown = splitNotices()
            expect(shown.count == 1 && shown.first?.id == split2ID,
                   "only the latest undoable split notice should appear, got \(shown)", &problems)
            expect(shown.first?.start == cut2,
                   "split notice should stand at its cut moment (\(cut2)), not madeAt, got \(String(describing: shown.first?.start))",
                   &problems)

            // Direct out-of-order Undo on split1 must fail clearly without touching archive records.
            let beforeOutOfOrder = store.engine.archive.records
            expect(!store.undoCorrection(expectedID: split1ID)
                   && store.engine.archive.records == beforeOutOfOrder
                   && store.correctionError?.contains("split again") == true,
                   "out-of-order Undo on superseded split must refuse cleanly, got err=\(store.correctionError ?? "nil")",
                   &problems)

            // Undoing split2 restores `middle` and reveals split1's notice at cut1.
            expect(store.undoLastCorrection(), "undoing split2 failed: \(store.correctionError ?? "")", &problems)
            let afterFirstUndo = splitNotices()
            expect(afterFirstUndo.count == 1 && afterFirstUndo.first?.id == split1ID && afterFirstUndo.first?.start == cut1,
                   "after undoing split2, split1 notice should appear at cut1, got \(afterFirstUndo)", &problems)

            // Renaming the tail hides split1's superseded notice until the rename is undone.
            expect(store.renameSession(SplitStoreChecks.row(middle), to: "Renamed tail"),
                   "renaming tail failed", &problems)
            expect(splitNotices().isEmpty,
                   "a split whose tail was renamed should not show a broken split Undo banner", &problems)
            expect(store.undoLastCorrection(), "undoing tail rename failed", &problems)
            expect(splitNotices().map(\.id) == [split1ID],
                   "undoing tail rename should restore split1's notice", &problems)

            // Finally undoing split1 gives back the single original record cleanly.
            expect(store.undoLastCorrection() && store.engine.archive.records == [record],
                   "undoing split1 should restore original record, got \(store.engine.archive.records.count) records",
                   &problems)
            expect(!store.engine.archive.records.contains(last), "last tail should be gone after both undos", &problems)
            return problems
        }
    }

    private static func midnightSplitNotice() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let rig = SplitStoreChecks.rig()
            defer { MemoryDefaults.remove(named: rig.suite) }
            let store = rig.store
            let calendar = Calendar.current
            let cut = calendar.startOfDay(for: rig.clock.value)
            let record = SessionRecord(name: "Night shift", workType: .deepWork,
                                       start: cut.addingTimeInterval(-1_800), end: cut.addingTimeInterval(1_800),
                                       workSeconds: 3_600, threadID: UUID(),
                                       isAuto: false, pausedSpans: [], origin: .manual, categorySource: .user)
            SplitStoreChecks.seed(rig, [record])
            guard store.splitSession(recordID: record.id, at: cut, tail: SplitStoreChecks.choice()),
                  let splitID = store.lastCorrection?.id else { return ["the midnight split was refused"] }
            let headDay = store.storyTimelineItems(on: record.start, calendar: calendar)
            let tailDay = store.storyTimelineItems(on: cut, calendar: calendar)
            func splitDates(_ items: [StoryTimelineItem]) -> [Date] {
                items.compactMap { item in
                    guard case .correction(let id, _, let range) = item, id == splitID else { return nil }
                    return range.start
                }
            }
            expect(splitDates(headDay).isEmpty && splitDates(tailDay) == [cut],
                   "the split receipt should appear once, at the start of the tail's day", &problems)
            expect(store.undoCorrection(expectedID: splitID) && store.engine.archive.records == [record],
                   "Undo from the midnight receipt should restore the original session", &problems)
            return problems
        }
    }

    #if !MAS_BUILD
    private static func t3MultiProjectSQLiteRead() -> [String] {
        var problems: [String] = []
        let root = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            return ["could not create scratch dir: \(error)"]
        }
        let database = root.appendingPathComponent("statev2.sqlite")
        guard let startedAt = AgentTimestampParser.parse("2026-12-31T08:00:00Z") else {
            return ["could not parse server start"]
        }
        var writer: OpaquePointer?
        guard sqlite3_open(database.path, &writer) == SQLITE_OK else {
            sqlite3_close(writer)
            return ["could not open synthetic T3 DB"]
        }
        defer { sqlite3_close(writer) }
        func exec(_ sql: String) {
            expect(sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK,
                   "SQL fixture failed: \(sql.prefix(60))", &problems)
        }
        exec("""
            CREATE TABLE projection_projects (project_id TEXT, title TEXT, workspace_root TEXT);
            CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, project_id TEXT, title TEXT);
            CREATE TABLE orchestration_v2_projection_runs (run_id TEXT, thread_id TEXT, status TEXT, completed_at TEXT);
            CREATE TABLE orchestration_v2_projection_run_attempts (attempt_id TEXT, thread_id TEXT, run_id TEXT, status TEXT);
            CREATE TABLE orchestration_v2_projection_provider_turns
                (provider_turn_id TEXT, thread_id TEXT, run_attempt_id TEXT, status TEXT, started_at TEXT, completed_at TEXT);
            CREATE TABLE orchestration_v2_projection_runtime_requests
                (runtime_request_id TEXT, provider_turn_id TEXT, status TEXT, resolved_at TEXT);

            INSERT INTO projection_projects VALUES ('p1', 'Secret Title 1', '/tmp/private-org/daybook');
            INSERT INTO projection_projects VALUES ('p2', 'Secret Title 2', '/tmp/private-org/api-service');
            INSERT INTO orchestration_v2_projection_threads VALUES ('t-daybook', 'p1', 'Private prompt');
            INSERT INTO orchestration_v2_projection_threads VALUES ('t-api', 'p2', 'Another prompt');
            INSERT INTO orchestration_v2_projection_threads VALUES ('t-waiting', 'p1', 'Waiting prompt');

            INSERT INTO orchestration_v2_projection_runs VALUES ('r1', 't-daybook', 'running', NULL);
            INSERT INTO orchestration_v2_projection_run_attempts VALUES ('a1', 't-daybook', 'r1', 'running');
            INSERT INTO orchestration_v2_projection_provider_turns
                VALUES ('pt1', 't-daybook', 'a1', 'running', '2026-12-31T08:05:00Z', NULL);

            INSERT INTO orchestration_v2_projection_runs VALUES ('r2', 't-api', 'running', NULL);
            INSERT INTO orchestration_v2_projection_run_attempts VALUES ('a2', 't-api', 'r2', 'running');
            INSERT INTO orchestration_v2_projection_provider_turns
                VALUES ('pt2', 't-api', 'a2', 'running', '2026-12-31T08:06:00Z', NULL);

            INSERT INTO orchestration_v2_projection_runs VALUES ('r3', 't-waiting', 'waiting', NULL);
            INSERT INTO orchestration_v2_projection_run_attempts VALUES ('a3', 't-waiting', 'r3', 'waiting');
            INSERT INTO orchestration_v2_projection_provider_turns
                VALUES ('pt3', 't-waiting', 'a3', 'running', '2026-12-31T08:07:00Z', NULL);
            INSERT INTO orchestration_v2_projection_runtime_requests
                VALUES ('req1', 'pt3', 'pending', NULL);

            INSERT INTO orchestration_v2_projection_provider_turns
                VALUES ('pt-stale', 't-daybook', 'a1', 'running', '2026-12-31T07:59:59Z', NULL);
            """)

        // Real nested provider turn IDs can be longer than hook protocol IDs.
        let nestedTurnID = String(repeating: "nested-turn:", count: 26)
        exec("""
            INSERT INTO orchestration_v2_projection_provider_turns
            VALUES ('\(nestedTurnID)', 't-daybook', 'a1', 'running', '2026-12-31T08:05:02Z', NULL)
            """)
        let first = T3AgentPresenceReader.readActiveTurns(in: database, serverStartedAt: startedAt)
        func turn(_ id: String, _ project: String, _ start: String, driver: String? = nil) -> T3AgentPresenceReader.ActiveTurn {
            .init(id: id, workspacePath: "/tmp/private-org/" + project, driver: driver,
                  startedAt: AgentTimestampParser.parse("2026-12-31T\(start)Z"))
        }
        let expected = [turn(nestedTurnID, "daybook", "08:05:02"), turn("pt1", "daybook", "08:05:00"),
                        turn("pt2", "api-service", "08:06:00")]
        expect(first == .active(expected),
               "expected both running projects and the nested turn without the waiting or stale turn, got \(first)", &problems)
        expect(T3AgentPresenceReader.readTurn(in: database, serverStartedAt: startedAt) == .working,
               "readTurn should agree it is working", &problems)

        exec("UPDATE orchestration_v2_projection_provider_turns SET status = 'completed', completed_at = '2026-12-31T08:10:00Z' WHERE provider_turn_id IN ('pt2', '\(nestedTurnID)')")
        let second = T3AgentPresenceReader.readActiveTurns(in: database, serverStartedAt: startedAt)
        expect(second == .active([turn("pt1", "daybook", "08:05:00")]),
               "completing api turn leaves only daybook active, got \(second)", &problems)

        // Later versions say which tool runs the turn.
        exec("""
            CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, driver TEXT);
            INSERT INTO orchestration_v2_projection_provider_threads VALUES ('agent-1', 'claudeAgent');
            ALTER TABLE orchestration_v2_projection_provider_turns ADD COLUMN provider_thread_id TEXT;
            UPDATE orchestration_v2_projection_provider_turns SET provider_thread_id = 'agent-1' WHERE provider_turn_id = 'pt1';
            """)
        let named = T3AgentPresenceReader.readActiveTurns(in: database, serverStartedAt: startedAt)
        expect(named == .active([turn("pt1", "daybook", "08:05:00", driver: "claudeAgent")]),
               "the turn names the tool that runs it, got \(named)", &problems)

        exec("UPDATE orchestration_v2_projection_provider_turns SET status = 'completed', completed_at = '2026-12-31T08:15:00Z' WHERE provider_turn_id = 'pt1'")
        let third = T3AgentPresenceReader.readActiveTurns(in: database, serverStartedAt: startedAt)
        expect(third == .idle, "completing both turns becomes idle, got \(third)", &problems)
        return problems
    }

    private static func lockedMacT3BackgroundWorkRecorded() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-t3-locked-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }

            let calendar = Calendar.current
            let dayStart = calendar.startOfDay(for: SelfTest.anchoredNow())
            let clock = TestClock(dayStart.addingTimeInterval(20 * 3_600)) // 8:00 pm
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            prefs.isUsageTrackingEnabled = true
            prefs.idlePauseThreshold = 600
            prefs.breakThreshold = 600
            prefs.longAwayCap = 3_600

            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                          idle: .disabled, now: { clock.value })
            var rawIdle: TimeInterval = 0
            var inputCount: UInt64 = 10
            var displayAwake = true
            let store = SessionStore(engine: engine, schedulesTicker: true, now: { clock.value },
                                     idle: IdleMonitor(idleSeconds: { rawIdle }, inputCount: { inputCount }),
                                     readDisplayAwake: { displayAwake },
                                     frontmostApplication: { (AgentPresence.t3CodeBundleID, "T3 Code") })
            store.attach(tracker: tracker, usage: usage)

            let machineLog = MachineEventLog(directory: dir)
            store.machineEventLog = machineLog

            let agentDir = dir.appendingPathComponent(AgentActivityArchive.folderName, isDirectory: true)
            let agentPrefs = AgentActivityPreferences(defaults: defaults)
            agentPrefs.setEnabled(true, for: AgentAdapterRegistry.t3CodeID)
            let model = AgentActivityModel(
                preferences: agentPrefs,
                archive: AgentActivityArchive(directory: agentDir, calendar: calendar),
                socketURL: nil, startsReceiver: false, now: { clock.value })
            defer { model.shutdown() }
            store.attach(agentActivity: model)

            // 8:00 pm - 8:20 pm: user works in T3 Code, then locks the Mac at 8:20 pm.
            engine.start(workType: .deepWork, intent: "Coding")
            tracker.appActivated(bundleID: AgentPresence.t3CodeBundleID, name: "T3 Code")
            clock.advance(20 * 60)
            let lockAt = clock.value
            expect(engine.stop(), "setup session stop before lock", &problems)
            tracker.suspend()
            _ = machineLog.append([MachineEvent(kind: .lock, at: lockAt)])
            store.screenLocked = true
            displayAwake = false
            store.beginSystemAway(trigger: .screenLock)

            // Even with no running session and suspended tracker, T3 keeps the ticker alive while awake & locked.
            expect(store.hasScheduledTicker,
                   "locked awake Mac with T3 Code connected must keep ticker running", &problems)
            expect(!store.isAgentActivelyWorking,
                   "locked screen must never report live focus presence", &problems)

            // 8:20 pm - 8:40 pm: T3 Code runs two projects in parallel behind the lock,
            // surviving display sleep/wake and a transient 15s SQLite lock (.unavailable).
            let daybookTurn = T3AgentPresenceReader.ActiveTurn(
                id: "secret-turn-daybook", workspacePath: "/Users/private/work/daybook")
            let apiTurn = T3AgentPresenceReader.ActiveTurn(
                id: "secret-turn-api", workspacePath: "/Users/private/work/api")

            model.applyT3Snapshot(.active([daybookTurn, apiTurn]), at: clock.value)
            expect(model.workingItems.count == 2,
                   "live workingItems should list both active T3 turns, got \(model.workingItems.count)", &problems)
            expect(model.plainStatusText(for: AgentAdapterRegistry.t3CodeID, at: clock.value) == "2 working",
                   "Settings status should report '2 working', got \(model.plainStatusText(for: AgentAdapterRegistry.t3CodeID, at: clock.value))",
                   &problems)

            // Legacy signals arriving during this run must not open a second tool.
            store.lastAgentPing = clock.value

            // Advance 10m with periodic 5s confirmations; verify 5m checkpoint wrote to archive!
            for step in 1...120 {
                clock.advance(5)
                if step == 30 {
                    // Display sleep + display wake mid-lock must NOT wipe T3 runs.
                    store.beginSystemAway(trigger: .displaySleep)
                    store.noteDisplayWake()
                }
                if (60...62).contains(step) {
                    // 15s of SQLite WAL contention (.unavailable) must NOT drop active turns!
                    model.applyT3Snapshot(.unavailable, at: clock.value)
                    expect(model.hasFreshT3Work(at: clock.value),
                           "15s of transient .unavailable should stay fresh inside 30s grace", &problems)
                } else {
                    model.applyT3Snapshot(.active([daybookTurn, apiTurn]), at: clock.value)
                }
                store.lastAgentPing = clock.value
            }
            let archivedMidRun = model.archive.intervals(in: DateInterval(start: lockAt, end: clock.value))
            expect(!archivedMidRun.isEmpty, "long T3 run should checkpoint to archive before completion", &problems)
            expect(!archivedMidRun.contains { $0.adapterID == AgentActivityModel.pingAdapterID },
                   "legacy pings during a fresh T3 run should not archive a second tool", &problems)

            // At 8:30 pm api finishes, daybook keeps running until 8:40 pm.
            for _ in 1...120 {
                clock.advance(5)
                model.applyT3Snapshot(.active([daybookTurn]), at: clock.value)
            }
            expect(model.workingItems.count == 1,
                   "after api turn ends, only daybook should remain working, got \(model.workingItems.count)", &problems)

            // 8:40 pm: user unlocks and starts a new Coding session in T3 Code while daybook is STILL running!
            let unlockAt = clock.value
            _ = machineLog.append([MachineEvent(kind: .unlock, at: unlockAt)])
            store.screenLocked = false
            displayAwake = true
            inputCount += 1
            rawIdle = 0
            _ = store.confirmPresence(at: unlockAt)
            tracker.appActivated(bundleID: AgentPresence.t3CodeBundleID, name: "T3 Code")
            engine.start(workType: .deepWork, intent: "Coding")

            // 8:40 pm - 8:50 pm: T3 Code keeps working while the focus session runs with T3 Code in front!
            for _ in 1...120 {
                clock.advance(5)
                rawIdle = 0
                inputCount += 1
                model.applyT3Snapshot(.active([daybookTurn]), at: clock.value)
                store.runTick()
            }

            // 8:50 pm: T3 Code finishes -> closes immediately on .idle (no 5m linger!).
            let idleAt = clock.value
            model.applyT3Snapshot(.idle, at: idleAt)
            expect(model.workingItems.isEmpty && !model.hasFreshT3Work(at: idleAt),
                   "confirmed .idle should clear live T3 working state immediately", &problems)

            // Check Today Story projection:
            // 1. Mac locked gap (8:20 - 8:40) has T3 Code gap agent note and outside agent card.
            // 2. Running Coding session (8:40 - 8:50) has continuous Agent strip all the way to 8:50 (no cutoff!).
            // 3. Locked time adds ZERO seconds to personal focused/goalCredit.
            let projection = store.storyDayProjection(on: clock.value, calendar: calendar)
            expect(projection.gapAgentNotes.values.contains { $0.contains("T3 Code worked for 20m") },
                   "Mac locked gap should report 20m of T3 Code work, got \(projection.gapAgentNotes)", &problems)
            let outsideT3 = projection.chronology.contains { item in
                if case .moment(.agent(let group)) = item {
                    return group.tools.contains { $0.adapterID == AgentAdapterRegistry.t3CodeID }
                        && (group.duration ?? 0) >= 1_190
                }
                return false
            }
            expect(outsideT3, "Story timeline should include the 20m T3 Code card during the lock", &problems)
            let runningParticipation = projection.agentSessions[engine.activeRecordID]
            let runningAgentSeconds = (runningParticipation?.agent ?? []).reduce(0) { $0 + $1.duration }
            SelfTest.expectClose(runningAgentSeconds, 600,
                                 "running Coding session Agent strip should cover the full 10m with T3 in front, got \(runningAgentSeconds)",
                                 &problems)
            // Focus total is strictly the 20m before lock + 10m after unlock = 30m (never the 20m locked!).
            SelfTest.expectClose(projection.focused, 30 * 60,
                                 "locked T3 work must never add to personal focus, got \(projection.focused)", &problems)

            // Check Agent History: By tool, By project (both daybook & api), Since screen locked, and privacy!
            guard let history = store.agentHistory(scope: .today) else {
                return problems + ["Agent History should build for today"]
            }
            expect(history.chart?.tools.first?.id == AgentAdapterRegistry.t3CodeID,
                   "By tool should include T3 Code, got \(history.chart?.tools ?? [])", &problems)
            SelfTest.expectClose(history.chart?.tools.first?.work ?? 0, 30 * 60,
                                 "T3 Code total unioned work should be 30m, got \(history.chart?.tools.first?.work ?? 0)", &problems)
            expect(history.projects.map(\.name) == ["daybook", "api"],
                   "By project should list daybook (30m) then api (10m), got \(history.projects)", &problems)
            SelfTest.expectClose(history.projects.first?.seconds ?? 0, 30 * 60, "daybook project should have 30m", &problems)
            SelfTest.expectClose(history.projects.last?.seconds ?? 0, 10 * 60, "api project should have 10m", &problems)
            SelfTest.expectClose(history.returning.adapter.confirmedWorkingSeconds, 30 * 60,
                                 "Since screen locked should include the 30m of T3 Code work, got \(history.returning.adapter.confirmedWorkingSeconds)",
                                 &problems)

            // Privacy: zero raw paths or raw thread IDs on disk.
            let files = (try? FileManager.default.contentsOfDirectory(atPath: agentDir.path)) ?? []
            let diskText = files.compactMap {
                try? String(contentsOf: agentDir.appendingPathComponent($0), encoding: .utf8)
            }.joined(separator: "\n")
            for secret in ["secret-turn-daybook", "secret-turn-api", "/Users/private"] {
                expect(!diskText.contains(secret), "sensitive T3 metadata leaked to disk: \(secret)", &problems)
            }
            return problems
        }
    }

    private static func sleepAndClearBoundT3Runs() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-t3-sleep-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }

            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            prefs.isUsageTrackingEnabled = false
            let engine = SessionEngine(store: prefs, archive: SessionArchive(directory: dir, now: { clock.value }),
                                       ownBundleID: FocusConstants.bundleIdentifier, schedulesDwell: false,
                                       now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: true, now: { clock.value },
                                     idle: .disabled, frontmostApplication: { nil })
            let agentPrefs = AgentActivityPreferences(defaults: defaults)
            agentPrefs.setEnabled(true, for: AgentAdapterRegistry.t3CodeID)
            let model = AgentActivityModel(
                preferences: agentPrefs,
                archive: AgentActivityArchive(directory: dir.appendingPathComponent(AgentActivityArchive.folderName)),
                socketURL: nil, startsReceiver: false, now: { clock.value })
            defer { model.shutdown() }
            store.attach(agentActivity: model)

            let turn = T3AgentPresenceReader.ActiveTurn(id: "t-sleep", workspacePath: "/tmp/proj/app")
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            clock.advance(120)
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            expect(store.hasScheduledTicker, "awake idle store with T3 enabled should tick", &problems)

            // True system sleep: closes open T3 run at the last confirmed sample and stops ticker.
            clock.advance(60)
            store.beginSystemAway(trigger: .systemSleep)
            expect(store.machineSleeping && !store.hasScheduledTicker && model.workingItems.isEmpty,
                   "system sleep should stop ticker and clear live T3 working state", &problems)
            let sleptSaved = model.archive.intervals(in: DateInterval(start: SelfTest.base, end: clock.value))
            expect(sleptSaved.count == 1 && sleptSaved.first?.certainty == .confirmed,
                   "system sleep should preserve the confirmed part of the run, got \(sleptSaved)", &problems)
            SelfTest.expectClose(sleptSaved.first?.duration ?? 0, 120,
                                 "system sleep must stop at lastConfirmed (120s), never counting sleep", &problems)

            // Display wake alone cannot end a machine sleep.
            store.noteDisplayWake()
            expect(store.machineSleeping && !store.hasScheduledTicker, "display wake must keep machine sleep in effect", &problems)

            // Machine wake resumes polling capability.
            clock.advance(3_600)
            store.noteMachineWake()
            expect(!store.machineSleeping && store.hasScheduledTicker,
                   "machine wake should clear machineSleeping and resume T3 polling ticker", &problems)

            // Clear history while T3 is actively running discards pre-clear time and re-anchors cleanly.
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            clock.advance(180)
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            expect(model.clearRecordedActivity(), "clearRecordedActivity should succeed", &problems)
            SelfTest.expectClose(model.accounting(on: clock.value).agentWorkingSeconds, 0,
                                 "pre-clear T3 time must be discarded immediately", &problems)
            expect(!model.hasStoredHistory, "hasStoredHistory should be false immediately after clear", &problems)
            for _ in 0..<3 {
                clock.advance(15)
                model.applyT3Snapshot(.active([turn]), at: clock.value)
            }
            store.lastAgentPing = clock.value
            model.applyT3Snapshot(.idle, at: clock.value)
            store.runTick()
            expect(!model.hasOpenOutsideAgentWork, "a suppressed ping should stay closed after T3 becomes idle", &problems)
            SelfTest.expectClose(model.accounting(on: clock.value).agentWorkingSeconds, 45,
                                 "only post-clear 45s should survive after idle, got \(model.accounting(on: clock.value).agentWorkingSeconds)",
                                 &problems)
            return problems
        }
    }

    private static func t3HoldsUnlockedAutoQualification() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-t3-qualify-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }

            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            let engine = SessionEngine(store: prefs, archive: SessionArchive(directory: dir, now: { clock.value }),
                                       ownBundleID: FocusConstants.bundleIdentifier, schedulesDwell: false,
                                       now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value },
                                     idle: .disabled, readDisplayAwake: { true }, frontmostApplication: { nil })
            let agentPrefs = AgentActivityPreferences(defaults: defaults)
            agentPrefs.setEnabled(true, for: AgentAdapterRegistry.t3CodeID)
            let model = AgentActivityModel(
                preferences: agentPrefs,
                archive: AgentActivityArchive(directory: dir.appendingPathComponent(AgentActivityArchive.folderName)),
                socketURL: nil, startsReceiver: false, now: { clock.value })
            defer { model.shutdown() }
            store.attach(agentActivity: model)

            expect(engine.state == .idle, "setup: engine starts idle", &problems)
            model.applyT3Snapshot(.active([.init(id: "t1", workspacePath: "/tmp/proj/app")]), at: clock.value)
            expect(store.isAgentActivelyWorking,
                   "fresh T3 work on an unlocked screen must reach idle auto-session qualification", &problems)
            store.screenLocked = true
            expect(!store.isAgentActivelyWorking,
                   "locking the screen must still turn isAgentActivelyWorking off", &problems)
            return problems
        }
    }
    #endif
}
