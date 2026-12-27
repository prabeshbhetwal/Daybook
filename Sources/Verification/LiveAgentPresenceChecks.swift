import Foundation
#if !MAS_BUILD
import SQLite3
#endif

enum LiveAgentPresenceChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        var checks = [
            ("A connected working turn keeps focus and records Agent time past 18 minutes", workingThroughQuiet),
        ]
        #if !MAS_BUILD
        checks.append(("T3 focus evidence requires a current running turn with no pending request", t3Status))
        #endif
        return checks
    }

    private static func workingThroughQuiet() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let rig = ActivityEvidenceStoreChecks.rig(sessionAge: 120, countsInput: true),
                  let defaults = MemoryDefaults.suite(named: rig.suite) else {
                return ["could not create isolated preferences"]
            }
            defer { rig.close() }
            rig.persistence.idlePauseThreshold = 300
            rig.persistence.breakThreshold = 300
            rig.persistence.longAwayCap = 3_600
            rig.persistence.agentQuietPolicy = .trackSeparately
            rig.persistence.noticesAppsAtWork = false
            let prefs = AgentActivityPreferences(defaults: defaults)
            prefs.setEnabled(true, for: "codex-app-server")
            let model = AgentActivityModel(
                preferences: prefs, archive: AgentActivityArchive(directory: SelfTest.scratchDirectory()),
                socketURL: nil, startsReceiver: false, now: { rig.clock.value })
            rig.store.attach(agentActivity: model)
            rig.activate(AgentPresence.t3CodeBundleID)
            let lastInput = rig.clock.value
            func send(_ type: AgentEventType, request: String? = nil) {
                model.ingest(AgentActivityEvent(
                    schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
                    adapterID: "codex-app-server", mode: .appServer, sourceInstance: "fixture",
                    sessionID: "session", turnID: "turn", requestID: request, eventType: type,
                    waitKind: request == nil ? nil : .approval, resolution: nil, endReason: nil,
                    timestamp: rig.clock.value, eventID: nil, workspace: nil, sessionLink: nil,
                    capabilities: AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: true)))
            }

            send(.working)
            rig.run(1_080) { second in
                rig.idle.value = Double(second)
                if second > 0 && (second.isMultiple(of: 60) || second == 1_079) { send(.heartbeat) }
            }
            expect(rig.engine.state == .running && rig.engine.pendingAwayRange == nil,
                   "current turn keeps the focus session running at 18m, got \(rig.engine.state)", &problems)
            expect(rig.store.isAgentActivelyWorking, "a fresh hook must also reach automation", &problems)
            SelfTest.expectClose(rig.store.agentElapsed, 899, "Agent lane starts after 3m of quiet once a hook says the agent works", &problems)

            send(.waitOpened, request: "approval")
            expect(!rig.store.isAgentActivelyWorking, "a pending approval cannot keep a guess running", &problems)
            rig.run(360) { second in rig.idle.value = 1_080 + Double(second) }
            rig.idle.value = 0
            rig.keys.value += 1
            rig.store.runTick()
            let range = rig.engine.pendingAwayRange
            expect(range?.start == lastInput.addingTimeInterval(1_079) && range?.end == rig.clock.value,
                   "return asks only about the time after confirmed work, got \(String(describing: range))", &problems)
            return problems
        }
    }

    #if !MAS_BUILD
    private static func t3Status() -> [String] {
        var problems: [String] = []
        let root = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            return ["could not create the isolated T3 fixture directory: \(error)"]
        }
        let database = root.appendingPathComponent("statev2.sqlite")
        guard let startedAt = AgentTimestampParser.parse("2026-12-20T00:00:00Z") else {
            return ["could not parse the fixture server start"]
        }
        func read() -> T3AgentPresenceReader.Reading {
            T3AgentPresenceReader.readTurn(in: database, serverStartedAt: startedAt)
        }
        expect(read() == .unavailable && !FileManager.default.fileExists(atPath: database.path),
               "a missing database produces no evidence and creates no file", &problems)
        var writer: OpaquePointer?
        guard sqlite3_open(database.path, &writer) == SQLITE_OK else {
            sqlite3_close(writer)
            return problems + ["could not create the isolated T3 projection"]
        }
        defer { sqlite3_close(writer) }
        func exec(_ sql: String) {
            expect(sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK,
                   "synthetic projection update should succeed", &problems)
        }
        exec("""
            CREATE TABLE orchestration_v2_projection_runs (run_id, status, completed_at);
            CREATE TABLE orchestration_v2_projection_run_attempts (run_id, attempt_id, status);
            CREATE TABLE orchestration_v2_projection_provider_turns
                (run_attempt_id, provider_turn_id, status, started_at, completed_at);
            CREATE TABLE orchestration_v2_projection_runtime_requests (provider_turn_id, status, resolved_at);
            INSERT INTO orchestration_v2_projection_runs VALUES ('r', 'running', NULL);
            INSERT INTO orchestration_v2_projection_run_attempts VALUES ('r', 'a', 'running');
            INSERT INTO orchestration_v2_projection_provider_turns
                VALUES ('a', 'old', 'running', '2026-12-19T23:59:59.999Z', NULL);
            """)
        expect(read() == .idle, "a run left over from a prior server instance is ignored", &problems)
        exec("""
            INSERT INTO orchestration_v2_projection_provider_turns
                VALUES ('a', 'current', 'running', '2026-12-20T01:00:01+01:00', NULL);
            """)
        expect(read() == .working, "a current turn proves work even with a different timestamp offset", &problems)
        exec("BEGIN EXCLUSIVE")
        expect(read() == .unavailable, "a locked projection is unavailable, rather than idle", &problems)
        exec("COMMIT")
        expect(read() == .working, "the same turn remains working when the lock clears", &problems)
        exec("INSERT INTO orchestration_v2_projection_runtime_requests VALUES ('current', 'pending', NULL)")
        expect(read() == .idle, "a turn waiting on a person provides no agent activity", &problems)
        exec("""
            INSERT INTO orchestration_v2_projection_provider_turns
                VALUES ('a', 'parallel', 'running', '2026-12-20T00:00:02.000Z', NULL);
            """)
        expect(read() == .working, "another current turn can work while the first awaits a reply", &problems)
        exec("UPDATE orchestration_v2_projection_run_attempts SET status = 'superseded'")
        expect(read() == .idle, "superseded work is rejected even if turns still say running", &problems)
        exec("DROP TABLE orchestration_v2_projection_provider_turns")
        expect(read() == .unavailable, "an incompatible projection is treated as unavailable", &problems)
        return problems
    }
    #endif
}
