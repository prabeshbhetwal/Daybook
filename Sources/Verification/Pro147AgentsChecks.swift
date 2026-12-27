import Foundation

/// PRO-147, agent time: what an agent's own signals prove is recorded, in the
/// right lane, under the right app, and stored with no more than it needs.
enum Pro147AgentsChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        var checks: [(String, () -> [String])] = [
            ("A connected tool at work in another app counts as time at once with you", connectedToolAlongside),
            ("A second agent still counts while another's app is in front", twoAgentsAtOnce),
            ("A resumed coding session is followed again; late events still are not", resumedSession),
            ("Once a hook says the agent works, only three quiet minutes stay yours", shortQuietIsYours),
            ("Count with my time leaves no minute of an agent run to nobody", countedQuietIsWhole),
            ("Only inferred work still waits for the idle threshold", inferredWorkWaits),
            ("A long silent step counts whole once it finishes", longSilentStep),
            ("Sleep during a silent step is not counted as work", sleptStepStaysOpen),
            ("Interrupting Claude Code ends the working turn", interruptEndsTurn),
            ("Agent work outside a session or on a break reaches Agent History", outsideSessionIsKept),
            ("Agent time carries the app its run began in", laneTakesHostApp),
            ("You, Agent and at once hold for a period without a session", periodSplit),
            ("Agent time adds up by project, longest first", projectTotals),
            ("Agent History reaches last week and 90 days, and caps the rows it draws", historyScopes),
            ("Stored agent work holds no folder path and no session ID", storedMarkers),
            ("Earlier agent files lose paths and IDs and nothing else", tidiedDays),
            ("An unlocked Mac is back when its display wakes", displayWakeIsReturn),
            ("The session row names agent time once there is a minute of it", sessionRowLine),
        ]
        #if !MAS_BUILD
        checks += [
            ("A failed disconnect says so and can be tried again", failedDisconnect),
            ("A hook whose helper is gone answers quietly and succeeds", missingHelper),
            ("Hooks from an earlier version are renewed in place", earlierHooks),
            ("Renewing a hook keeps an edited matcher and the hooks beside it", narrowedHooks),
        ]
        #endif
        return checks
    }

    private static let editor = "com.microsoft.VSCode"
    private static let browser = "com.google.Chrome"
    private static let terminal = "com.apple.Terminal"
    private static func at(_ minutes: Double) -> Date { SelfTest.base.addingTimeInterval(minutes * 60) }

    // MARK: - Lanes

    private struct Desk {
        let rig: ActivityEvidenceStoreChecks.Rig
        let model: AgentActivityModel

        /// One hook event from a connected tool, stamped now.
        func hook(_ type: AgentEventType, session: String = "session-1") {
            model.ingest(Pro147AgentsChecks.event(type, at: rig.clock.value, session: session))
        }
    }

    @MainActor
    private static func makeDesk(session: Bool = true) -> Desk? {
        guard let rig = ActivityEvidenceStoreChecks.rig(session: session, sessionAge: session ? 120 : 0,
                                                        countsInput: true),
              let defaults = MemoryDefaults.suite(named: rig.suite) else { return nil }
        rig.persistence.idlePauseThreshold = 600
        rig.persistence.breakThreshold = 600
        rig.persistence.longAwayCap = 3_600
        rig.persistence.agentQuietPolicy = .trackSeparately
        rig.persistence.noticesAppsAtWork = false
        let preferences = AgentActivityPreferences(defaults: defaults)
        preferences.setEnabled(true, for: "claude-code")
        let model = AgentActivityModel(
            preferences: preferences, archive: AgentActivityArchive(directory: SelfTest.scratchDirectory()),
            socketURL: nil, startsReceiver: false, now: { rig.clock.value })
        rig.store.attach(agentActivity: model)
        return Desk(rig: rig, model: model)
    }

    fileprivate static func event(_ type: AgentEventType, at moment: Date, session: String = "session-1",
                                  step: AgentStepPhase? = nil) -> AgentActivityEvent {
        AgentActivityEvent(
            schemaVersion: 1, provider: "claude-code", providerDisplayName: "Claude Code",
            adapterID: "claude-code", mode: .cliInteractive, sourceInstance: "fixture",
            sessionID: session, turnID: nil, requestID: nil, eventType: type,
            waitKind: nil, resolution: nil, endReason: nil, timestamp: moment, eventID: nil,
            workspace: nil, sessionLink: nil, capabilities: .lifecycleOnly, step: step)
    }

    private static func connectedToolAlongside() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = makeDesk() else { return ["could not create isolated preferences"] }
            let rig = desk.rig
            defer { rig.close() }
            rig.activate(editor)
            desk.hook(.working)
            rig.run(10)
            rig.activate(browser)
            rig.run(600) { second in
                if second.isMultiple(of: 30) { desk.hook(.working) }
            }
            let spans = rig.engine.runningAgentSpans ?? []
            let together = AgentLane.together(spans)
            expect((540...600).contains(together),
                   "ten minutes beside a connected tool is about ten minutes at once, got \(together) s", &problems)
            expect(spans.allSatisfy { $0.app == editor }, "and it is filed under the tool's own app, got \(spans.map(\.app))",
                   &problems)

            rig.activate(editor)
            rig.run(120) { second in
                if second.isMultiple(of: 30) { desk.hook(.working) }
            }
            let inside = AgentLane.together(rig.engine.runningAgentSpans ?? [])
            expect(inside == together, "time inside the agent's own app stays yours, got \(inside - together) s more",
                   &problems)
            return problems
        }
    }

    /// Two connected tools at once: only the one whose app is in front is yours.
    private static func twoAgentsAtOnce() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = makeDesk() else { return ["could not create isolated preferences"] }
            let rig = desk.rig
            defer { rig.close() }
            rig.activate(terminal)
            desk.hook(.working, session: "terminal-run")
            rig.run(10)
            rig.activate(editor)
            desk.hook(.working, session: "editor-run")
            // The editor's own tool nearly always has the newest event.
            rig.run(600) { second in
                if second % 30 == 0 { desk.hook(.working, session: "terminal-run") }
                if second % 30 == 1 { desk.hook(.working, session: "editor-run") }
            }
            let first = AgentLane.together(rig.engine.runningAgentSpans ?? [])
            expect((510...600).contains(first),
                   "ten minutes in one tool's app with another at work is about ten minutes at once, got \(first) s", &problems)

            // Both in the background now, taking turns.
            rig.activate(browser)
            rig.run(300) { second in
                if second.isMultiple(of: 60) { desk.hook(.working, session: "terminal-run") }
                if second % 60 == 30 { desk.hook(.working, session: "editor-run") }
            }
            let spans = rig.engine.runningAgentSpans ?? []
            let more = AgentLane.together(spans) - first
            expect((240...340).contains(more), "agents taking turns leave no gaps, got \(more) s of 300 more", &problems)
            expect(Set(spans.map(\.app)) == [terminal], "one run stays under the app it began in, got \(spans.map(\.app))",
                   &problems)
            return problems
        }
    }

    /// The lane after `minutes` hands off, with a ping every 30 seconds from the start.
    @MainActor
    private static func laneAfterQuiet(minutes: Int, policy: AgentQuietPolicy) -> TimeInterval? {
        guard let desk = makeDesk() else { return nil }
        let rig = desk.rig
        defer { rig.close() }
        rig.persistence.agentQuietPolicy = policy
        rig.activate(terminal)
        rig.run(minutes * 60) { second in
            rig.idle.value = Double(second)
            if second.isMultiple(of: 30) { rig.store.lastAgentPing = rig.clock.value }
        }
        return AgentLane.seconds(rig.engine.runningAgentSpans ?? [])
    }

    private static func shortQuietIsYours() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let lane = laneAfterQuiet(minutes: 25, policy: .trackSeparately) else {
                return ["could not create isolated preferences"]
            }
            expect((1_260...1_320).contains(lane),
                   "25 quiet minutes with an agent give it all but the first three, got \(lane) s", &problems)
            return problems
        }
    }

    private static func countedQuietIsWhole() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let lane = laneAfterQuiet(minutes: 25, policy: .countAsWork) else {
                return ["could not create isolated preferences"]
            }
            expect((1_430...1_500).contains(lane),
                   "the agent holds the run from your last input, got \(lane) s of 1500", &problems)
            return problems
        }
    }

    private static func inferredWorkWaits() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        engine.store.idlePauseThreshold = 600
        engine.start(workType: .deepWork, intent: "Parser")
        let lastInput = clock.value
        clock.advance(20 * 60)
        engine.noteAgentAtWork(first: lastInput.addingTimeInterval(30), signal: clock.value,
                               lastInput: lastInput, app: editor)
        let lane = AgentLane.seconds(engine.runningAgentSpans ?? [])
        SelfTest.expectClose(lane, 600, "work only inferred starts after the idle threshold", &problems)
        return problems
    }

    private static func laneTakesHostApp() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = makeDesk() else { return ["could not create isolated preferences"] }
            let rig = desk.rig
            defer { rig.close() }
            rig.activate(editor)
            rig.run(30)
            rig.activate(terminal)
            rig.store.lastAgentPing = rig.clock.value
            rig.run(5)
            rig.activate(editor)
            rig.run(900) { second in
                rig.idle.value = Double(second)
                if second.isMultiple(of: 30) { rig.store.lastAgentPing = rig.clock.value }
            }
            let apps = Set((rig.engine.runningAgentSpans ?? []).map(\.app))
            expect(apps == [terminal], "an agent started in Terminal is filed there, got \(apps)", &problems)
            return problems
        }
    }

    private static func outsideSessionIsKept() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = makeDesk(session: false) else { return ["could not create isolated preferences"] }
            let rig = desk.rig
            defer { rig.close() }
            func pinged(_ seconds: Int) {
                rig.run(seconds) { second in
                    if second.isMultiple(of: 30) { rig.store.lastAgentPing = rig.clock.value }
                }
            }
            func kept() -> TimeInterval { desk.model.accounting(on: rig.clock.value).agentWorkingSeconds }
            pinged(600)
            expect((540...600).contains(kept()), "ten minutes with no session are kept as they run, got \(kept()) s",
                   &problems)
            let outside = rig.store.agentHistory(scope: .today)?.adapter.confirmedWorkingSeconds ?? 0
            expect(outside == kept(), "and Agent History shows them, got \(outside) s", &problems)

            rig.engine.start(workType: .deepWork, intent: "Parser")
            rig.run(2)
            let before = kept()
            pinged(600)
            expect(kept() == before, "a session keeps its own lane instead, got \(kept() - before) s more", &problems)

            expect(rig.engine.startBreak(length: 900), "a break should start", &problems)
            pinged(600)
            expect((500...600).contains(kept() - before), "agent work on a break is kept, got \(kept() - before) s",
                   &problems)

            desk.model.clearRecordedActivity()
            expect(kept() == 0, "clearing agent history drops the open stretch too, got \(kept()) s", &problems)
            return problems
        }
    }

    // MARK: - Connected tool events

    private static func resumedSession() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value })
        func send(_ type: AgentEventType, _ minute: Double) -> AgentActivityEngine.IngestOutcome {
            clock.value = max(clock.value, at(minute))
            return engine.ingest(event(type, at: at(minute)))
        }
        _ = send(.sessionStarted, 0)
        _ = send(.working, 1)
        _ = send(.sessionEnded, 5)
        expect(send(.working, 6) == .endedSessionIgnored, "late work never reopens an ended session", &problems)
        expect(send(.sessionStarted, 4) == .endedSessionIgnored, "nor does a start from before its end", &problems)
        expect(send(.sessionStarted, 20) == .applied, "a newer start reopens it", &problems)
        expect(send(.working, 21) == .applied, "and its work is accepted", &problems)
        expect(send(.turnIdle, 31) == .applied, "to the end of the turn", &problems)
        let total = engine.closedIntervals.filter { $0.kind == .working }.reduce(0) { $0 + $1.duration }
        SelfTest.expectClose(total, 14 * 60, "4 minutes before the end and 10 after the resume", &problems)
        return problems
    }

    private static func confirmedWork(_ engine: AgentActivityEngine) -> TimeInterval {
        AgentHistory.adapterTotals(engine.closedIntervals,
                                   in: DateInterval(start: at(0), end: at(600))).confirmedWorkingSeconds
    }

    private static func longSilentStep() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value })
        engine.ingest(event(.working, at: at(0)))
        clock.value = at(1)
        engine.ingest(event(.working, at: at(1), step: .began))
        for minute in stride(from: 2.0, through: 40, by: 1) {
            clock.value = at(minute)
            engine.expireStale(at: clock.value)
        }
        expect(engine.latestWorkingSession == nil, "forty silent minutes stop reading as working", &problems)
        clock.value = at(41)
        engine.ingest(event(.working, at: at(41), step: .finished))
        clock.value = at(42)
        engine.ingest(event(.turnIdle, at: at(42)))
        expect(confirmedWork(engine) >= 41 * 60 - 1, "the finished step proves its forty minutes, got \(confirmedWork(engine)) s",
               &problems)
        return problems
    }

    private static func sleptStepStaysOpen() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value })
        engine.ingest(event(.working, at: at(0), step: .began))
        clock.value = at(1)
        engine.handleSleepWake(at: clock.value)
        clock.value = at(121)
        engine.handleSleepWake(at: clock.value)
        engine.ingest(event(.working, at: at(121), step: .finished))
        clock.value = at(122)
        engine.ingest(event(.turnIdle, at: at(122)))
        expect(confirmedWork(engine) <= 120, "two hours asleep are not work, got \(confirmedWork(engine)) s", &problems)
        return problems
    }

    private static func interruptEndsTurn() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value })
        for (name, minute) in [("UserPromptSubmit", 0.0), ("PreToolUse", 1), ("Interrupt", 2)] {
            clock.value = at(minute)
            let hook: [String: Any] = ["adapter": "claude-code", "mode": "cli_interactive", "sourceInstance": "c",
                                       "payload": ["hook_event_name": name, "session_id": "s", "cwd": "/tmp/r"]]
            guard let data = try? JSONSerialization.data(withJSONObject: hook),
                  case .success(let events) = AgentAdapterRawEnvelope.normalizeIncoming(data, fallbackTimestamp: at(minute))
            else { problems.append("\(name) was not understood"); continue }
            for event in events { engine.ingest(event) }
            expect((engine.latestWorkingSession != nil) == (name != "Interrupt"), "working after \(name) is wrong", &problems)
        }
        return problems
    }

    // MARK: - Agent History

    private static func interval(_ start: Date, minutes: Double, path: String? = nil, session: String = "s",
                                 certainty: AgentIntervalCertainty = .confirmed) -> AgentActivityInterval {
        AgentActivityInterval(
            sessionKey: AgentSessionKey(adapterID: "claude-code", provider: "claude-code", mode: .cliInteractive,
                                        sourceInstance: "fixture", sessionID: session),
            providerDisplayName: "Claude Code", adapterID: "claude-code", kind: .working, certainty: certainty,
            start: start, end: start.addingTimeInterval(minutes * 60), workspace: AgentWorkspace(path: path))
    }

    private static func periodSplit() -> [String] {
        var problems: [String] = []
        let bounds = DateInterval(start: at(0), end: at(120))
        let split = AgentHistory.split(
            appUse: [DateInterval(start: at(-10), end: at(20)), DateInterval(start: at(40), end: at(50))],
            laneSpans: [AgentSpan(start: at(10), end: at(30), since: at(0), app: editor)],
            intervals: [interval(at(20), minutes: 25), interval(at(60), minutes: 9, certainty: .uncertainEnded)],
            in: bounds)
        expect(split == AgentHistorySplit(youSeconds: 30 * 60, agentSeconds: 35 * 60, togetherSeconds: 15 * 60),
               "each side counts once and an unknown end not at all, got \(String(describing: split))", &problems)
        expect(AgentHistory.split(appUse: nil, laneSpans: [], intervals: [], in: bounds) == nil,
               "no app-use record means no split", &problems)
        return problems
    }

    private static func projectTotals() -> [String] {
        var problems: [String] = []
        let work = [interval(at(0), minutes: 10, path: "/tmp/one/site"), interval(at(5), minutes: 10, path: "/tmp/one/site"),
                    interval(at(0), minutes: 40, path: "/tmp/api"), interval(at(0), minutes: 5, path: "/tmp/two/site"),
                    interval(at(0), minutes: 60), interval(at(60), minutes: 9, path: "/tmp/api", certainty: .uncertainEnded)]
        let projects = AgentHistory.projects(work, in: DateInterval(start: at(0), end: at(120)))
        expect(projects.map(\.name) == ["api", "site", "site (2)"], "longest first and told apart, got \(projects.map(\.name))",
               &problems)
        expect(projects.map(\.seconds) == [2_400, 900, 300], "overlap counts once, got \(projects.map(\.seconds))", &problems)
        return problems
    }

    private static func historyScopes() -> [String] {
        var problems: [String] = []
        let calendar = SelfTest.gregorian.forPeriods
        let now = SelfTest.base
        guard let week = AgentHistory.bounds(scope: .week, now: now, calendar: calendar),
              let last = AgentHistory.bounds(scope: .lastWeek, now: now, calendar: calendar),
              let long = AgentHistory.bounds(scope: .quarter, now: now, calendar: calendar) else {
            return ["every period needs its bounds"]
        }
        expect(last.end == week.start && calendar.dateComponents([.day], from: last.start, to: last.end).day == 7,
               "last week is the seven days before this one, got \(last)", &problems)
        expect(long.end == now && calendar.dateComponents([.day], from: long.start, to: calendar.startOfDay(for: now)).day == 89,
               "90 days end now, got \(long)", &problems)

        let work = (0..<250).map { interval(last.start.addingTimeInterval(Double($0) * 600), minutes: 5) }
        let shown = AgentHistory.snapshot(
            scope: .lastWeek, now: now, calendar: calendar, laneRecords: [], runningLane: nil, intervals: work,
            outstanding: [], events: [], pendingAwayStart: nil, adaptersEnabled: true)
        SelfTest.expectClose(shown?.adapter.confirmedWorkingSeconds ?? 0, 250 * 300, "last week's work is all counted", &problems)
        expect(shown?.rowCount == 250 && shown?.rows.count == AgentHistory.shownRows,
               "and only the latest rows are drawn, got \(shown?.rows.count ?? -1) of \(shown?.rowCount ?? -1)", &problems)
        expect(shown?.rows.first?.start == work.last?.start, "newest first", &problems)
        return problems
    }

    private static func displayWakeIsReturn() -> [String] {
        var problems: [String] = []
        func away(_ events: [(Double, MachineEvent.Kind)], _ minute: Double) -> AgentHistoryAwayAnchor? {
            AgentHistory.lastAway(events: events.map { MachineEvent(kind: $0.1, at: at($0.0)) },
                                  pendingAwayStart: nil, now: at(minute))
        }
        let open = away([(0, .displaySleep), (30, .displayWake), (100, .displaySleep), (110, .displayWake)], 200)
        expect(open?.at == at(100) && open?.returnedAt == at(110),
               "with no lock, each display sleep is its own absence, got \(String(describing: open))", &problems)
        let locked = away([(0, .displaySleep), (1, .lock), (30, .displayWake)], 60)
        expect(locked?.at == at(0) && locked?.returnedAt == nil, "a locked Mac waits for its unlock", &problems)
        let dark = away([(0, .displaySleep), (1, .systemSleep), (30, .wake)], 60)
        expect(dark?.at == at(0) && dark?.returnedAt == nil, "a wake with the display off is nobody", &problems)
        return problems
    }

    private static func sessionRowLine() -> [String] {
        var problems: [String] = []
        let clock = SessionClockModel()
        clock.elapsed = 3_600
        clock.agentElapsed = 30
        clock.showsAgentLane = true
        expect(LiveRowSubtitle.line("Coding", clock: clock) == "Coding", "under a minute stays out", &problems)
        clock.agentElapsed = 1_200
        let line = LiveRowSubtitle.line("Coding", clock: clock)
        expect(line.hasPrefix("Coding · You ") && line.contains(" · Agent "), "got \(line)", &problems)
        return problems
    }

    // MARK: - What is stored

    private static func files(in directory: URL) -> String {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { try? String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
    }

    private static func storedMarkers() -> [String] {
        var problems: [String] = []
        let directory = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let day = DateInterval(start: at(-600), end: at(600))
        let first = interval(at(0), minutes: 5, path: "/tmp/hidden-folder/site", session: "raw-session-id")
        let second = interval(at(10), minutes: 5, path: "/tmp/hidden-folder/site", session: "raw-session-id")
        do {
            let archive = AgentActivityArchive(directory: directory, calendar: SelfTest.gregorian)
            try archive.append(first)
            let later = AgentActivityArchive(directory: directory, calendar: SelfTest.gregorian)
            try later.append(second)
            let text = files(in: directory)
            for secret in ["hidden-folder", "raw-session-id"] {
                expect(!text.contains(secret), "\(secret) reached the disk", &problems)
            }
            let read = AgentActivityArchive(directory: directory, calendar: SelfTest.gregorian).intervals(in: day)
            expect(read.count == 2 && Set(read.map(\.sessionKey)).count == 1
                   && Set(read.compactMap { $0.workspace?.canonicalKey }).count == 1,
                   "one session in one project stays one across launches, got \(read.count) records", &problems)
            expect(read.first?.workspace?.displayName == "site" && read.map(\.start) == [first.start, second.start],
                   "the project's name and the times stay", &problems)
            expect(later.anonymized([first]).first?.sessionKey == read.first?.sessionKey,
                   "live work is marked the same way", &problems)
        } catch {
            problems.append("archive fixture failed: \(error)")
        }
        return problems
    }

    private static func tidiedDays() -> [String] {
        var problems: [String] = []
        let directory = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = interval(at(0), minutes: 5, path: "/tmp/hidden-folder/site", session: "raw-session-id")
        let plain = interval(at(-30 * 1_440), minutes: 5)
        do {
            // The archive names the day file; an earlier version's line then replaces its content.
            try AgentActivityArchive(directory: directory, calendar: SelfTest.gregorian).append(old)
            guard let name = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .first(where: { $0.hasSuffix(".jsonl") }) else { return ["no day file was written"] }
            let file = directory.appendingPathComponent(name)
            guard var line = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any] else {
                return ["an interval should encode as an object"]
            }
            line["laterField"] = "kept"
            var bytes = try JSONSerialization.data(withJSONObject: line)
            bytes.append(Data("\n{\"unreadable\":true}\n".utf8))
            try bytes.write(to: file)

            let archive = AgentActivityArchive(directory: directory, calendar: SelfTest.gregorian)
            try archive.append(plain)
            let outcome = archive.prune(now: at(60))
            expect(outcome.error == nil && outcome.removed == 0, "nothing expires here, got \(outcome)", &problems)
            let text = files(in: directory)
            for secret in ["hidden-folder", "raw-session-id"] {
                expect(!text.contains(secret), "\(secret) is still on disk", &problems)
            }
            expect(text.contains("laterField") && text.contains("unreadable"),
                   "unknown fields and unreadable lines are kept", &problems)
            let read = archive.intervals(in: DateInterval(start: at(-600), end: at(600)))
            expect(read.map(\.id) == [old.id] && abs((read.first?.duration ?? 0) - old.duration) < 0.001,
                   "the record itself is unchanged, got \(read.count)", &problems)
            let once = files(in: directory)
            _ = archive.prune(now: at(60))
            expect(files(in: directory) == once, "a second pass changes nothing", &problems)
        } catch {
            problems.append("archive fixture failed: \(error)")
        }
        return problems
    }

    // MARK: - Hooks

    #if !MAS_BUILD
    private static func installed(_ check: (AgentAdapterInstaller, URL, inout [String]) throws -> Void) -> [String] {
        let scratch = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        var problems: [String] = []
        do {
            let resources = scratch.appendingPathComponent("resources", isDirectory: true)
            try FileManager.default.createDirectory(at: resources.appendingPathComponent("opencode"),
                                                    withIntermediateDirectories: true)
            for name in [AgentAdapterInstaller.hookScriptName, AgentAdapterInstaller.codexBridgeName,
                         "opencode/package.json", "opencode/server.mjs"] {
                try Data("#!/bin/sh\necho helper \"$@\"\n".utf8).write(to: resources.appendingPathComponent(name))
            }
            let installer = AgentAdapterInstaller(
                homeDirectory: scratch.appendingPathComponent("home", isDirectory: true),
                adaptersRoot: scratch.appendingPathComponent("data folder/adapters", isDirectory: true),
                bundledResourcesRoot: resources, searchPaths: [])
            guard let config = installer.configURL(for: "claude-code") else { return ["Claude Code has no settings file"] }
            try check(installer, config, &problems)
        } catch {
            problems.append("installer fixture failed: \(error)")
        }
        return problems
    }

    private static func connectedModel(_ installer: AgentAdapterInstaller, enabled: String, suite: String) -> AgentActivityModel? {
        guard let defaults = MemoryDefaults.suite(named: suite) else { return nil }
        let preferences = AgentActivityPreferences(defaults: defaults)
        preferences.setEnabled(true, for: enabled)
        return AgentActivityModel(
            preferences: preferences, archive: AgentActivityArchive(directory: SelfTest.scratchDirectory()),
            socketURL: nil, installer: installer, startsReceiver: false, now: { SelfTest.base })
    }

    private static func failedDisconnect() -> [String] {
        installed { installer, config, problems in
            let suite = "fc-selftest-agents-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            try installer.install(adapterID: "claude-code").get()
            let working = try Data(contentsOf: config)
            let commented = Data("// mine\n".utf8) + working
            let turnOffs: [(String, (AgentActivityModel) -> Void)] = [
                ("one tool", { $0.disconnect("claude-code") }),
                ("every tool", { $0.turnOffAll() }),
                ("the sheet", { model in
                    model.beginSetup(purpose: .chooseTools)
                    model.setCandidateTicked("claude-code", false)
                    model.confirmSetup()
                }),
            ]
            for (name, turnOff) in turnOffs {
                try commented.write(to: config)
                guard let model = connectedModel(installer, enabled: "claude-code", suite: suite) else {
                    problems.append("could not create isolated preferences")
                    continue
                }
                turnOff(model)
                expect(!model.isAdapterEnabled("claude-code"), "\(name): the tool is off either way", &problems)
                expect(model.installErrors["claude-code"]?.contains(config.lastPathComponent) == true
                       && model.failedDisconnects.map(\.id) == ["claude-code"],
                       "\(name): a refused disconnect names the file, got \(model.installErrors)", &problems)
                let after = try Data(contentsOf: config)
                expect(after == commented, "\(name): the file is left alone", &problems)
                model.beginSetup(purpose: .chooseTools)
                model.confirmSetup()
                expect(!model.installErrors.isEmpty, "\(name): saving the sheet again keeps the message", &problems)
                try working.write(to: config)
                model.disconnect("claude-code")
                expect(model.installErrors.isEmpty && !installer.isConfigured(adapterID: "claude-code"),
                       "\(name): trying again succeeds and says no more", &problems)
            }
            try Data("// mine\n{}".utf8).write(to: config)
            guard let model = connectedModel(installer, enabled: "claude-code", suite: suite) else { return }
            model.disconnect("claude-code")
            expect(model.installErrors.isEmpty, "a file without Daybook's entry has nothing left to remove", &problems)
        }
    }

    private static func run(_ command: String) throws -> (status: Int32, output: String, errors: String) {
        let shell = Process(), output = Pipe(), errors = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", command]
        shell.standardInput = FileHandle.nullDevice
        shell.standardOutput = output
        shell.standardError = errors
        try shell.run()
        let text = output.fileHandleForReading.readDataToEndOfFile()
        let complaints = errors.fileHandleForReading.readDataToEndOfFile()
        shell.waitUntilExit()
        return (shell.terminationStatus, String(decoding: text, as: UTF8.self), String(decoding: complaints, as: UTF8.self))
    }

    private static func missingHelper() -> [String] {
        installed { installer, config, problems in
            try installer.install(adapterID: "claude-code").get()
            let written = try String(contentsOf: config, encoding: .utf8)
            expect(written.contains("[ -x ") && written.contains("Interrupt"),
                   "the installed hooks look for their helper first", &problems)
            let live = try run(installer.guardedHookCommand(for: "claude-code"))
            expect(live.status == 0 && live.output == "helper --adapter claude-code\n",
                   "a helper that is there runs, got \(live)", &problems)
            try FileManager.default.removeItem(at: installer.adaptersRoot)
            for (tool, event, reply) in [("claude-code", nil, ""), ("cursor", nil, ""), ("gemini-cli", nil, "{}\n"),
                                         ("codex-cli", nil, "{}\n"),
                                         ("antigravity", "PreToolUse", "{\"decision\":\"allow\"}\n")] as [(String, String?, String)] {
                let gone = try run(installer.guardedHookCommand(for: tool, event: event))
                expect(gone.status == 0 && gone.output == reply && gone.errors.isEmpty,
                       "\(tool) without its helper should carry on quietly, got \(gone)", &problems)
            }
        }
    }

    private static func earlierHooks() -> [String] {
        installed { installer, config, problems in
            let suite = "fc-selftest-agents-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            let mine: [String: Any] = ["hooks": [["type": "command", "command": "echo mine"]]]
            let earlier: [String: Any] = ["hooks": [["type": "command", "command": installer.hookCommand(for: "claude-code"),
                                                     "timeout": 5]]]
            try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["theme": "dark", "hooks": ["Stop": [mine, earlier]]]).write(to: config)
            expect(installer.isConfigured(adapterID: "claude-code"), "an earlier entry is still recognised", &problems)
            guard connectedModel(installer, enabled: "claude-code", suite: suite) != nil,
                  let root = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any],
                  let hooks = root["hooks"] as? [String: Any], let stop = hooks["Stop"] as? [[String: Any]] else {
                problems.append("the settings file did not survive")
                return
            }
            let commands = stop.compactMap { ($0["hooks"] as? [[String: Any]])?.first?["command"] as? String }
            expect(commands == ["echo mine", installer.guardedHookCommand(for: "claude-code")] && root["theme"] as? String == "dark",
                   "only Daybook's entry is renewed, got \(commands)", &problems)
            expect(hooks["Interrupt"] != nil, "and the new event is added", &problems)
            try installer.uninstall(adapterID: "claude-code").get()
            expect(!installer.mentionsHelper("claude-code"), "disconnecting then removes every entry", &problems)
        }
    }

    /// Every tool whose hooks sit in groups. Codex is renewed only when the
    /// person connects it again.
    private static func narrowedHooks() -> [String] {
        installed { installer, _, problems in
            let own = AgentAdapterInstaller.antigravityHookKey
            for (tool, event) in [("claude-code", "PreToolUse"), ("codex-cli", "PreToolUse"),
                                  ("gemini-cli", "BeforeTool"), ("antigravity", "PreToolUse")] {
                guard let config = installer.configURL(for: tool) else {
                    problems.append("\(tool) has no settings file")
                    continue
                }
                let named: String? = tool == "antigravity" ? event : nil
                let command = installer.hookCommand(for: tool) + (named.map { " --event \($0)" } ?? "")
                var handler: [String: Any] = ["type": "command", "command": command, "timeout": 5]
                if tool == "gemini-cli" {
                    handler["timeout"] = 5_000
                    handler["name"] = own
                }
                let before: [String: Any] = ["type": "command", "command": "echo before"]
                let after: [String: Any] = ["type": "command", "command": "echo after"]
                let group: [String: Any] = ["matcher": "only_this_tool", "note": "mine", "hooks": [before, handler, after]]
                let key = tool == "antigravity" ? own : "hooks"
                try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: [key: [event: [group]]]).write(to: config)
                if tool == "codex-cli" {
                    try installer.install(adapterID: tool).get()
                } else {
                    try installer.upgradeEarlierHooks(adapterID: tool).get()
                }
                let root = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any]
                let groups = (root?[key] as? [String: Any])?[event] as? [[String: Any]] ?? []
                expect(groups.count == 1, "\(tool): no second group is added, got \(groups.count)", &problems)
                expect(groups.first?["matcher"] as? String == "only_this_tool" && groups.first?["note"] as? String == "mine",
                       "\(tool): the group keeps its matcher and other fields", &problems)
                let commands = (groups.first?["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
                expect(commands == ["echo before", installer.guardedHookCommand(for: tool, event: named), "echo after"],
                       "\(tool): only Daybook's hook changes, in its place, got \(commands)", &problems)
            }
        }
    }
    #endif
}
