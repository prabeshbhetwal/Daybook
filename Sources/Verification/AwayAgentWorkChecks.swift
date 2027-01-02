import Foundation

/// Agents that work on while nobody is at the Mac: their time survives reads
/// that fail, reads as one Agent session under the real tool names, and the
/// person is asked about the absence even when it ended their session.
enum AwayAgentWorkChecks: CheckSuite {
    #if MAS_BUILD
    private static let connectionTests: [(String, () -> [String])] = []
    #else
    private static let connectionTests: [(String, () -> [String])] = [
        ("T3 Code work keeps its time across failed reads, under the tool that did it", failedReadsKeepTime),
        ("A T3 Code run that stopped during failed reads adds only confirmed time", stoppedRunAddsNothing),
    ]
    #endif

    static let tests: [(String, () -> [String])] = connectionTests + [
        ("Agent work across one absence reads as one Agent session", oneAgentSession),
        ("A session says when an agent already at work had started", startedBeforeSession),
        ("The day so far counts agent work done while away once", dayLine),
        ("An absence that ended its session is asked about on the return", askedOnReturn),
        ("A long absence that explains itself is not asked about", explainedAbsences),
        ("The late question stops where new work began and can be answered", answeredLate),
    ]

    private static let base = SelfTest.base
    private static func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }
    private static func span(_ from: Double, _ to: Double) -> DateInterval {
        DateInterval(start: at(from), end: at(to))
    }
    private static func work(_ tool: String, _ from: Double, _ to: Double) -> AgentTimeline.Activity {
        .init(tool: .init(adapterID: tool), kind: .working, start: at(from), end: at(to))
    }

    #if !MAS_BUILD
    /// Runs `body` with a model that reads T3 Code, and returns what it saved.
    private static func saved(_ body: @MainActor (AgentActivityModel, TestClock) -> Void) -> [AgentActivityInterval] {
        MainActor.assumeIsolated {
            let suite = "fc-selftest-away-agents-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return [] }
            defer { MemoryDefaults.remove(named: suite) }
            let directory = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let clock = TestClock(base)
            let preferences = AgentActivityPreferences(defaults: defaults)
            preferences.setEnabled(true, for: AgentAdapterRegistry.t3CodeID)
            let model = AgentActivityModel(preferences: preferences, archive: AgentActivityArchive(directory: directory),
                                           socketURL: nil, startsReceiver: false, now: { clock.value })
            defer { model.shutdown() }
            body(model, clock)
            return model.archive.intervals(in: DateInterval(start: base.addingTimeInterval(-3_600), duration: 86_400))
        }
    }

    private static func seconds(_ intervals: [AgentActivityInterval]) -> TimeInterval {
        AgentLane.merged(intervals.map { DateInterval(start: $0.start, end: $0.end) }).reduce(0) { $0 + $1.duration }
    }

    private static func failedReadsKeepTime() -> [String] {
        var problems: [String] = []
        let intervals = saved { model, clock in
            model.applyT3Snapshot(.idle, at: clock.value)
            clock.advance(60)
            // Began twenty seconds ago, since the last answer.
            let turn = T3AgentPresenceReader.ActiveTurn(id: "one", workspacePath: nil, driver: "claudeAgent",
                                                        startedAt: clock.value.addingTimeInterval(-20))
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            for _ in 1...20 {
                clock.advance(60)
                model.applyT3Snapshot(.unavailable, at: clock.value)
            }
            expect(model.workingItems.isEmpty, "a run nobody can confirm is not shown as live", &problems)
            clock.advance(60)
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            clock.advance(10)
            model.applyT3Snapshot(.idle, at: clock.value)
        }
        SelfTest.expectClose(seconds(intervals), 20 + 21 * 60, "the run keeps the time no read could confirm", &problems)
        expect(!intervals.isEmpty && intervals.allSatisfy { $0.adapterID == "claude-code" },
               "the run belongs to Claude Code, got \(intervals.map(\.adapterID))", &problems)
        return problems
    }

    private static func stoppedRunAddsNothing() -> [String] {
        var problems: [String] = []
        let intervals = saved { model, clock in
            let turn = T3AgentPresenceReader.ActiveTurn(id: "one", workspacePath: nil, driver: "codex")
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            clock.advance(5)
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            for _ in 1...20 {
                clock.advance(60)
                model.applyT3Snapshot(.unavailable, at: clock.value)
            }
            model.applyT3Snapshot(.idle, at: clock.value)
        }
        SelfTest.expectClose(seconds(intervals), 5, "only the confirmed seconds are saved", &problems)
        return problems
    }
    #endif

    private static func oneAgentSession() -> [String] {
        var problems: [String] = []
        let groups = AgentTimeline.groups(AgentTimeline.runs([
            work("codex-cli", 5, 20), work("claude-code", 15, 30), work("antigravity", 60, 70), work("claude-code", 200, 210),
        ]))
        let gathered = AgentTimeline.gathering(groups, whileAway: [span(0, 100), span(198, 200)])
        guard gathered.count == 2, let session = gathered.first, let other = gathered.last else {
            return ["expected the absence's session and the later run, got \(gathered.map(\.ranges))"]
        }
        expect(session.whileAway && session.ranges == [span(5, 30), span(60, 70)] && session.duration == 35 * 60,
               "the session holds only real work, counted once, got \(session.ranges)", &problems)
        expect(session.tools.map(\.adapterID).sorted() == ["antigravity", "claude-code", "codex-cli"],
               "each tool keeps its lane, got \(session.tools)", &problems)
        expect(!other.whileAway && other.storyPurpose == .coding, "work beside the absence keeps its own row", &problems)
        let alone = AgentTimeline.gathering([other], whileAway: [span(190, 220)])
        expect(alone.first?.whileAway == true && alone.first?.storyPurpose == nil,
               "one tool on its own is an Agent session too", &problems)
        MainActor.assumeIsolated {
            let store = FixtureFactory.storyAgentTimelineStore()
            defer { FixtureFactory.cleanUp() }
            let projection = store.storyDayProjection(on: store.now())
            let sessions = projection.chronology.filter {
                if case .moment(.agent(let group)) = $0 { return group.whileAway }
                return false
            }
            expect(sessions.count == 1, "the day shows one Agent session for its gap, got \(sessions.count)", &problems)
            expect(projection.goalCredit == 26 * 60, "agent work away adds nothing to the goal", &problems)
        }
        return problems
    }

    private static func startedBeforeSession() -> [String] {
        var problems: [String] = []
        func session(_ from: Double, _ to: Double) -> AgentTimeline.Session {
            .init(id: UUID(), bounds: span(from, to), humanRanges: [span(from, to)], worked: (to - from) * 60, lane: [])
        }
        let carried = session(50, 80), fresh = session(100, 130)
        let day = AgentTimeline.day(in: span(0, 200), sessions: [carried, fresh], activity: [
            work("codex-cli", 10, 30), work("codex-cli", 30, 60), work("claude-code", 105, 110),
        ])
        expect(day.sessions[carried.id]?.startedBefore == at(10),
               "a run saved in pieces began at its first, got \(String(describing: day.sessions[carried.id]?.startedBefore))",
               &problems)
        expect(day.sessions[fresh.id] != nil && day.sessions[fresh.id]?.startedBefore == nil,
               "work that began inside the session says nothing", &problems)
        return problems
    }

    private static func dayLine() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.storyAgentTimelineStore()
            defer { FixtureFactory.cleanUp() }
            let line = SessionStore.agentsAwayLine(store.storyDayProjection(on: store.now())) ?? ""
            expect(line.hasPrefix("Agents worked for ") && line.hasSuffix(" today, 7m of it while you were away."),
                   "the line gives the day's total and the part while away, got \(line)", &problems)
            return problems
        }
    }

    private final class Asked { var receipts: [AwayDecisionReceipt] = [] }

    private static func working(_ clock: TestClock) -> (SessionEngine, Asked) {
        let engine = SelfTest.makeEngine(clock), asked = Asked()
        engine.store.idlePauseThreshold = 300
        engine.store.breakThreshold = 300
        engine.store.longAwayCap = 3_600
        engine.onClosedAbsenceEnded = { asked.receipts.append($0) }
        engine.start(workType: .deepWork, intent: "Film")
        clock.advance(20 * 60)
        engine.transition(on: .idleObserved(seconds: 0))
        return (engine, asked)
    }

    /// Quiet, a sample a minute, as the ticker sends it.
    private static func goQuiet(_ engine: SessionEngine, _ clock: TestClock, for seconds: TimeInterval) {
        let left = clock.value
        while clock.value.timeIntervalSince(left) < seconds {
            clock.advance(60)
            engine.transition(on: .idleObserved(seconds: clock.value.timeIntervalSince(left)))
        }
    }

    private static func askedOnReturn() -> [String] {
        var problems: [String] = []
        for locked in [false, true] {
            let clock = TestClock(base)
            let (engine, asked) = working(clock)
            let left = clock.value
            if locked {
                engine.transition(on: .awayBegan(trigger: .screenLock))
                clock.advance(2 * 3_600)
                engine.transition(on: .awayEnded)
            } else {
                goQuiet(engine, clock, for: 2 * 3_600)
                expect(engine.state == .idle && asked.receipts.isEmpty,
                       "the session ends at the cap and nobody is asked while away, got \(engine.state)", &problems)
            }
            engine.transition(on: .idleObserved(seconds: 0))
            expect(asked.receipts.map(\.range) == [DateInterval(start: left, duration: 2 * 3_600)],
                   "locked \(locked): the whole absence is asked about, got \(asked.receipts.map(\.range))", &problems)
            expect(engine.awayDecisions.contains { $0.id == asked.receipts.first?.id && !$0.isResolved },
                   "locked \(locked): the question also waits on its day", &problems)
            clock.advance(60)
            engine.transition(on: .idleObserved(seconds: 0))
            expect(asked.receipts.count == 1, "locked \(locked): it is asked once", &problems)
            SelfTest.expectClose(engine.archive.records.reduce(0) { $0 + $1.workSeconds }, 20 * 60,
                                 "locked \(locked): none of the absence is counted", &problems)
        }
        return problems
    }

    private static func explainedAbsences() -> [String] {
        var problems: [String] = []
        for (label, event, hours) in [("Step Away", SessionEvent.markedAway, 2.0), ("Pause", .manualPause, 2),
                                      ("a night", .idleObserved(seconds: 0), 9)] {
            let clock = TestClock(base)
            let (engine, asked) = working(clock)
            engine.transition(on: event)
            goQuiet(engine, clock, for: hours * 3_600)
            engine.transition(on: .idleObserved(seconds: 0))
            expect(engine.state == .idle && asked.receipts.isEmpty,
                   "\(label): ended without a question, got \(engine.state), \(asked.receipts.count)", &problems)
        }
        return problems
    }

    private static func answeredLate() -> [String] {
        var problems: [String] = []
        let clock = TestClock(base)
        let (engine, asked) = working(clock)
        let left = clock.value
        goQuiet(engine, clock, for: 2 * 3_600)
        let back = clock.value
        engine.start(workType: .deepWork, intent: "Next")
        clock.advance(120)
        engine.transition(on: .idleObserved(seconds: 0))
        guard let receipt = asked.receipts.first else { return problems + ["the absence was not asked about"] }
        expect(receipt.range == DateInterval(start: left, end: back),
               "the question stops where the new session began, got \(receipt.range)", &problems)
        expect(engine.reviseAwayDecision(.tookBreak, label: "Dinner", expectedID: receipt.id),
               "the answer was refused: \(engine.awayDecisionError ?? "no reason")", &problems)
        let dinner = engine.archive.records.first { $0.name == "Dinner" }
        expect(dinner?.workType.isBreak == true && dinner?.start == left && dinner?.end == back,
               "the answer is recorded as a break over the absence, got \(String(describing: dinner))", &problems)
        expect(engine.state == .running, "the new session goes on, got \(engine.state)", &problems)
        SelfTest.expectClose(engine.elapsed, 120, "the new session keeps its own time", &problems)
        return problems
    }
}
