import Foundation

/// A tool that falls silent leaves only observed history behind. Neither an
/// open focus session nor app recording is needed to retire its live status.
enum AgentLifecycleChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        var checks: [(String, () -> [String])] = [
            ("Disconnecting a tool or quitting saves observed work once through restart", interruptedWork),
            ("Turning off one tool preserves another tool's live approval and the clear boundary", separateTools),
            ("An idle store expires silent work and approvals and stops its ticker", idleExpiry),
        ]
        #if !MAS_BUILD
        checks.append(("OpenCode's flat and nested approvals resolve independently through shutdown", openCode))
        #endif
        return checks
    }

    private static func event(_ type: AgentEventType, at time: Date, tool: String = "claude-code") -> AgentActivityEvent {
        AgentActivityEvent(
            schemaVersion: 1, provider: tool, providerDisplayName: nil,
            adapterID: tool, mode: .cliInteractive, sourceInstance: "fixture",
            sessionID: "session-private", turnID: nil, requestID: type == .waitOpened ? "request" : nil,
            eventType: type, waitKind: type == .waitOpened ? .approval : nil,
            resolution: nil, endReason: nil, timestamp: time, eventID: nil,
            workspace: AgentWorkspace(path: "/tmp/private-project/repo"), sessionLink: nil, capabilities: nil)
    }

    private static func model(_ clock: TestClock, defaults: UserDefaults, directory: URL) -> AgentActivityModel {
        AgentActivityModel(preferences: AgentActivityPreferences(defaults: defaults),
                           archive: AgentActivityArchive(directory: directory),
                           socketURL: nil, startsReceiver: false, now: { clock.value })
    }

    private static func interruptedWork() -> [String] {
        var problems: [String] = []
        var endings: [(String, (AgentActivityModel, Date) -> Void)] = [
            ("disable", { model, _ in model.setAdapterEnabled(false, id: "claude-code") }),
            ("quit", { model, _ in model.shutdown() }),
            ("source loss", { model, time in model.ingest(event(.sourceDisconnected, at: time)) }),
            ("normal idle", { model, time in model.ingest(event(.turnIdle, at: time)) }),
        ]
        #if !MAS_BUILD
        endings.append(("disconnect", { model, _ in model.disconnect("claude-code") }))
        endings.append(("all off", { model, _ in model.turnOffAll() }))
        #endif
        for (name, end) in endings {
            let suite = "fc-selftest-agent-end-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return problems + ["no preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let clock = TestClock(SelfTest.base)
            let directory = SelfTest.scratchDirectory()
            let live = model(clock, defaults: defaults, directory: directory)
            live.setAdapterEnabled(true, id: "claude-code")
            for _ in 0..<20 {
                live.ingest(event(.working, at: clock.value))
                clock.advance(30)
            }
            end(live, clock.value)
            let normal = name == "normal idle"
            let seconds: TimeInterval = normal ? 600 : 570
            let saved = live.archive.intervals(in: DateInterval(start: SelfTest.base, end: clock.value))
            expect(live.workingItems.isEmpty && saved.count == 1 && saved.first?.start == SelfTest.base
                   && saved.first?.certainty == (normal ? .confirmed : .uncertainEnded),
                   "\(name) should close one run, got \(live.workingItems.count) live and \(saved.count) saved", &problems)
            SelfTest.expectClose(saved.first?.duration ?? -1, seconds, "\(name) ends at the last reliable event", &problems)
            live.shutdown()
            clock.advance(60)
            let late = live.ingest(event(.working, at: clock.value))
            expect(late == .adapterDisabledIgnored, "\(name) accepted a delivery after shutdown, got \(late)", &problems)

            let reopened = model(clock, defaults: defaults, directory: directory)
            defer { reopened.shutdown() }
            if name == "quit" {
                expect(reopened.isAdapterEnabled("claude-code"), "quitting erased the saved opt-in", &problems)
            }
            reopened.setAdapterEnabled(true, id: "claude-code")
            reopened.ingest(event(.turnIdle, at: clock.value))
            reopened.ingest(event(.sessionEnded, at: clock.value))
            let read = reopened.archive.intervals(in: DateInterval(start: SelfTest.base, end: clock.value))
            expect(read.count == 1 && read.first?.id == saved.first?.id && read.first?.sessionKey.sessionID != "session-private"
                   && read.first?.workspace?.path.contains("private-project") == false,
                   "\(name) should reopen one anonymized interval after late completion, got \(read.count)", &problems)
            let today = reopened.todayAccounting
            SelfTest.expectClose(today.uncertainWorkingSeconds, normal ? 0 : seconds, "\(name) uncertain work", &problems)
            SelfTest.expectClose(today.agentWorkingSeconds, normal ? seconds : 0, "\(name) confirmed work", &problems)
        }
        return problems
    }

    private static func separateTools() -> [String] {
        var problems: [String] = []
        let suite = "fc-selftest-agent-separate-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no preferences"] }
        defer { MemoryDefaults.remove(named: suite) }
        let clock = TestClock(SelfTest.base)
        let live = model(clock, defaults: defaults, directory: SelfTest.scratchDirectory())
        live.setAdapterEnabled(true, id: "claude-code")
        live.setAdapterEnabled(true, id: "opencode")
        live.ingest(event(.working, at: clock.value))
        live.ingest(event(.waitOpened, at: clock.value, tool: "opencode"))
        clock.advance(120)
        expect(live.clearRecordedActivity(), "clearing the scratch archive failed", &problems)
        clock.advance(45)
        live.ingest(event(.heartbeat, at: clock.value, tool: "opencode"))
        clock.advance(15)
        live.setAdapterEnabled(false, id: "claude-code")
        expect(live.workingItems.isEmpty && live.attentionItems.map(\.adapterID) == ["opencode"],
               "only the waiting tool should remain, got \(live.attentionItems.count) approvals", &problems)
        live.shutdown()
        let read = live.archive.intervals(in: DateInterval(start: SelfTest.base, end: clock.value))
        expect(read.count == 1 && read.first?.kind == .waiting(.approval) && read.first?.certainty == .uncertainEnded,
               "only the observed wait since clearing should survive, got \(read.count) records", &problems)
        SelfTest.expectClose(read.first?.duration ?? -1, 45, "the wait stops at its heartbeat", &problems)
        return problems
    }

    private static func idleExpiry() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-agent-expiry-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            engine.store.isUsageTrackingEnabled = false
            let store = SessionStore(engine: engine, schedulesTicker: true, now: { clock.value },
                                     idle: .disabled, frontmostApplication: { nil })
            let live = model(clock, defaults: defaults, directory: SelfTest.scratchDirectory())
            defer { live.shutdown() }
            live.setAdapterEnabled(true, id: "claude-code")
            expect(!store.hasScheduledTicker, "idle store already scheduled a tick", &problems)
            live.ingest(event(.working, at: clock.value))
            store.attach(agentActivity: live)
            expect(store.hasScheduledTicker, "attaching a working tool should start the ticker", &problems)
            clock.advance(30)
            live.ingest(event(.working, at: clock.value))
            clock.advance(16 * 60)
            for _ in 0..<5 where store.hasScheduledTicker { store.runTick() }
            expect(!store.hasScheduledTicker && store.agentWorkingCount == 0,
                   "work should expire and let the ticker sleep, got \(store.agentWorkingCount) working", &problems)

            live.ingest(event(.waitOpened, at: clock.value))
            expect(store.hasScheduledTicker && MenuBarDisplay(store).needsAttention,
                   "an approval should wake the idle ticker and menu bar, got \(store.agentWaitingCount) waiting", &problems)
            clock.advance(60)
            live.ingest(event(.heartbeat, at: clock.value))
            clock.advance(31 * 60)
            for _ in 0..<5 where store.hasScheduledTicker { store.runTick() }
            expect(!store.hasScheduledTicker && !MenuBarDisplay(store).needsAttention && store.agentWaitingCount == 0,
                   "the silent approval still has \(store.agentWaitingCount) alerts, ticking \(store.hasScheduledTicker)", &problems)
            guard let history = store.agentHistory(scope: .today) else { return problems + ["no agent history"] }
            expect(history.waits.count == 1 && history.waits.first?.outstanding == false
                   && history.waits.first?.durationSeconds == nil && history.returning.outstandingWaitCount == 0,
                   "expired wait should have an unknown end, got \(history.waits)", &problems)
            SelfTest.expectClose(history.adapter.uncertainWorkingSeconds, 30, "only observed work remains", &problems)
            SelfTest.expectClose(history.adapter.uncertainWaitSeconds, 60, "only the observed wait remains", &problems)

            live.ingest(event(.waitOpened, at: clock.value))
            clock.advance(-120)
            for _ in 0..<5 where store.hasScheduledTicker { store.runTick() }
            expect(!store.hasScheduledTicker && !MenuBarDisplay(store).needsAttention,
                   "a clock rollback left \(store.agentWaitingCount) visible alerts", &problems)
            return problems
        }
    }

    #if !MAS_BUILD
    /// The Node test compares the real plugin's frames to this same stream.
    private static func openCode() -> [String] {
        var problems: [String] = []
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("adapters/examples/opencode-v2-fixture.jsonl")
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return ["missing OpenCode fixture"] }
        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value }, enabledAdapterIDs: ["opencode"])
        var requests: [[String]] = []
        var replies: [AgentWaitResolution] = []
        for line in raw.split(whereSeparator: \.isNewline) {
            guard case .success(let events) = AgentAdapterRawEnvelope.normalizeIncoming(Data(line.utf8)),
                  events.count == 1, let received = events.first else { return ["OpenCode event failed validation"] }
            clock.value = received.timestamp
            let outcome = engine.ingest(received)
            expect(outcome == .applied, "OpenCode event failed, got \(outcome)", &problems)
            if let reply = received.resolution { replies.append(reply) }
            let pending = engine.allSessions.flatMap { session in
                session.state.pendingWaits.map { "\(session.key.sessionID)/\($0.requestID)" }
            }
            requests.append(pending.sorted())
        }
        expect(requests == [["A/first"], ["A/first", "B/second"], ["A/22", "A/first", "B/second"],
                            ["A/first", "B/second"], ["B/second"], ["B/second"], []],
               "wrong requests after an OpenCode event, got \(requests)", &problems)
        expect(replies == [.approved, .rejected], "wrong OpenCode decisions, got \(replies)", &problems)
        let lost = engine.allSessions.filter {
            if case .unknown(_, .sourceDisconnected) = $0.state { return true }
            return false
        }
        expect(lost.count == 2 && engine.attentionItems.isEmpty && engine.workingItems.isEmpty,
               "shutdown should disconnect both sessions, got \(lost.count)", &problems)
        return problems
    }
    #endif
}
