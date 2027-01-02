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
        ("Agent time T3 Code cannot vouch for is left out, and other agents keep theirs", unsupportedTime),
    ]
    #endif

    static let tests: [(String, () -> [String])] = connectionTests + [
        ("Agent work across one absence reads as one Agent session", oneAgentSession),
        ("A session says when an agent already at work had started", startedBeforeSession),
        ("The day so far counts agent work done while away once", dayLine),
        ("An absence that ended its session is asked about on the return", askedOnReturn),
        ("A long absence that explains itself is not asked about", explainedAbsences),
        ("The late question stops where new work began and can be answered", answeredLate),
        ("The late question survives a quit and a save that failed at first", askedAfterSetbacks),
        ("Time Daybook was not recording is not time away", unrecordedIsNotAway),
        ("Agent work in an absence inside a session is not the session's", absenceInsideSession),
        ("A lock ends at its unlock even when app use is not recorded", timeAwayFromEvents),
        ("A lock inside a gap or a session is time away only while it lasts", lockedPartsOnly),
        ("Folded coding runs keep the part done while away", foldedRunsKeepAwayWork),
        ("The agent lane names every agent that worked in a stretch", laneNamesEveryAgent),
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

    /// A minute at a time with T3 Code unreadable, as the ticker sees it.
    @MainActor private static func failReads(_ model: AgentActivityModel, _ clock: TestClock, minutes: Int) {
        for minute in 1...minutes {
            clock.advance(60)
            model.applyT3Snapshot(.unavailable, at: clock.value)
            model.tick(step: minute * 60)
        }
    }

    private static func unsupportedTime() -> [String] {
        var problems: [String] = []
        let turn = T3AgentPresenceReader.ActiveTurn(id: "one", workspacePath: nil, driver: "codex",
                                                    startedAt: base.addingTimeInterval(-60))
        let long = saved { model, clock in
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            clock.advance(5)
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            failReads(model, clock, minutes: 31)
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            clock.advance(5)
            model.applyT3Snapshot(.idle, at: clock.value)
        }
        SelfTest.expectClose(seconds(long), 5, "past half an hour the gap is not filled", &problems)
        let waited = saved { model, clock in
            // Waiting for an approval, so not at work in the last answer.
            model.applyT3Snapshot(.idle, at: clock.value)
            failReads(model, clock, minutes: 20)
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            clock.advance(5)
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            model.applyT3Snapshot(.idle, at: clock.value)
        }
        SelfTest.expectClose(seconds(waited), 5, "a turn that was waiting is not given the wait", &problems)
        let unseen = saved { model, clock in
            model.applyT3Snapshot(.idle, at: clock.value)
            failReads(model, clock, minutes: 20)
            let new = T3AgentPresenceReader.ActiveTurn(id: "new", workspacePath: nil, driver: "codex",
                                                       startedAt: clock.value.addingTimeInterval(-1_140))
            model.applyT3Snapshot(.active([new]), at: clock.value)
            clock.advance(5)
            model.applyT3Snapshot(.active([new]), at: clock.value)
            model.applyT3Snapshot(.idle, at: clock.value)
        }
        SelfTest.expectClose(seconds(unseen), 5, "nor is one first seen after an outage given the outage", &problems)
        let blink = saved { model, clock in
            model.applyT3Snapshot(.idle, at: clock.value)
            clock.advance(5)
            model.applyT3Snapshot(.unavailable, at: clock.value)
            clock.advance(15)
            let new = T3AgentPresenceReader.ActiveTurn(id: "new", workspacePath: nil, driver: "codex",
                                                       startedAt: clock.value.addingTimeInterval(-18))
            model.applyT3Snapshot(.active([new]), at: clock.value)
            clock.advance(5)
            model.applyT3Snapshot(.active([new]), at: clock.value)
            model.applyT3Snapshot(.idle, at: clock.value)
        }
        SelfTest.expectClose(seconds(blink), 5, "however short the outage", &problems)
        let other = saved { model, clock in
            model.noteWorkOutsideSession(ping: nil, t3Working: false, recording: true, at: clock.value)
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            failReads(model, clock, minutes: 40)
            for _ in 1...4 {
                clock.advance(60)
                model.noteWorkOutsideSession(ping: clock.value, t3Working: false, recording: true, at: clock.value)
            }
            model.applyT3Snapshot(.active([turn]), at: clock.value)
        }
        SelfTest.expectClose(seconds(other.filter { $0.adapterID == AgentActivityModel.pingAdapterID }), 180,
                             "a terminal agent at work meanwhile keeps its time", &problems)
        let bridged = saved { model, clock in
            model.noteWorkOutsideSession(ping: nil, t3Working: false, recording: true, at: clock.value)
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            failReads(model, clock, minutes: 10)
            for _ in 1...4 {
                clock.advance(60)
                model.noteWorkOutsideSession(ping: clock.value, t3Working: false, recording: true, at: clock.value)
            }
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            clock.advance(5)
            model.applyT3Snapshot(.idle, at: clock.value)
        }
        SelfTest.expectClose(seconds(bridged), 14 * 60,
                             "pings during a bridged read are inside the run's own time", &problems)
        return problems
    }

    private static func failedReadsKeepTime() -> [String] {
        var problems: [String] = []
        let intervals = saved { model, clock in
            model.applyT3Snapshot(.idle, at: clock.value)
            clock.advance(25)
            // Began twenty seconds ago, since the last answer.
            let turn = T3AgentPresenceReader.ActiveTurn(id: "one", workspacePath: nil, driver: "claudeAgent",
                                                        startedAt: clock.value.addingTimeInterval(-20))
            model.applyT3Snapshot(.active([turn]), at: clock.value)
            failReads(model, clock, minutes: 20)
            expect(model.storyOutsideStarts.isEmpty && !model.hasOpenOutsideAgentWork,
                   "the run is set aside once it cannot be confirmed", &problems)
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
            failReads(model, clock, minutes: 20)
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
        let partly = AgentTimeline.gathering(AgentTimeline.groups(AgentTimeline.runs([
            work("codex-cli", 0, 60), work("claude-code", 100, 200),
        ])), whileAway: [span(10, 50), span(180, 220)])
        expect(partly.map(\.ranges) == [[span(0, 10)], [span(10, 50)], [span(50, 60)], [span(100, 180)], [span(180, 200)]]
               && partly.map(\.whileAway) == [false, true, false, false, true],
               "a run is cut where the person left and came back, got \(partly.map(\.ranges))", &problems)
        let two = AgentTimeline.gathering(AgentTimeline.groups(AgentTimeline.runs([
            work("codex-cli", 0, 180), work("claude-code", 70, 110),
        ])), whileAway: [span(60, 120)])
        expect(two.map(\.whileAway) == [false, true, false] && two.map(\.tools.count) == [1, 2, 1]
               && two.map(\.awayWork) == [[], [span(60, 120)], []],
               "an absence inside a long run has its own Agent session, got \(two.map(\.ranges))", &problems)
        let edges = AgentTimeline.gathering(AgentTimeline.groups(AgentTimeline.runs([work("codex-cli", 8, 53)])),
                                            whileAway: [span(10, 50)])
        expect(edges.map(\.ranges) == [[span(8, 53)]] && edges.map(\.awayWork) == [[span(10, 50)]],
               "minutes at either end make no rows of their own, got \(edges.map(\.ranges))", &problems)
        let midnight = AgentTimeline.gathering(AgentTimeline.groups(AgentTimeline.runs([work("codex-cli", 0, 60)])),
                                               whileAway: [span(57, 60)])
        expect(midnight.map(\.whileAway) == [false] && midnight.map(\.awayWork) == [[span(57, 60)]],
               "a few minutes away before midnight still count, got \(midnight.map(\.awayWork))", &problems)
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
        let codex = AgentTimeline.Tool(adapterID: "codex-cli")
        expect(day.sessions[carried.id]?.startedBefore == [codex: at(10)],
               "a run saved in pieces began at its first, got \(String(describing: day.sessions[carried.id]?.startedBefore))",
               &problems)
        expect(day.sessions[fresh.id]?.startedBefore.isEmpty == true,
               "work that began inside the session says nothing", &problems)
        let early = session(0, 40)
        let next = AgentTimeline.day(in: span(0, 200), sessions: [early], activity: [work("codex-cli", -5, 20)],
                                     earlier: [work("codex-cli", -30, -5)])
        expect(next.sessions[early.id]?.startedBefore == [codex: at(-30)],
               "a run from before midnight keeps its start, got \(String(describing: next.sessions[early.id]?.startedBefore))",
               &problems)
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
        let other = TestClock(base)
        let (later, again) = working(other)
        goQuiet(later, other, for: 2 * 3_600)
        expect(later.awaitsReturn, "the return is still watched for after the session ends", &problems)
        later.transition(on: .idleObserved(seconds: 0))
        expect(!later.awaitsReturn, "and no longer once it is asked about", &problems)
        guard let question = again.receipts.first else { return problems + ["the second absence was not asked about"] }
        let logged = SessionRecord(name: "Call", workType: .deepWork, start: question.range.start.addingTimeInterval(600),
                                   end: question.range.start.addingTimeInterval(1_200), workSeconds: 600)
        expect(later.archive.append(logged) == nil, "the fixture could not log a call", &problems)
        expect(!later.reviseAwayDecision(.mergeTime, expectedID: question.id)
               && later.archive.records.count == 2,
               "time recorded since is not counted twice, got \(later.archive.records.map(\.name))", &problems)
        expect(later.reviseAwayDecision(.continueSession, expectedID: question.id),
               "the absence can still be left uncounted", &problems)
        // The stretch itself, replaced by a version that went on into the absence.
        let fourth = TestClock(base)
        let (replaced, questions) = working(fourth)
        goQuiet(replaced, fourth, for: 2 * 3_600)
        replaced.transition(on: .idleObserved(seconds: 0))
        guard let about = questions.receipts.first else { return problems + ["the fourth absence was not asked about"] }
        let longer = SessionRecord(name: about.name, workType: .deepWork, start: about.sessionStart,
                                   end: about.range.start.addingTimeInterval(1_200),
                                   workSeconds: about.range.start.timeIntervalSince(about.sessionStart) + 1_200,
                                   threadID: about.threadID)
        expect(replaced.archive.append(longer) == nil, "the fixture could not log a longer stretch", &problems)
        expect(!replaced.reviseAwayDecision(.mergeTime, expectedID: about.id),
               "the stretch's own later work is not counted twice", &problems)
        // Ten exact minutes, and fifteen somewhere inside twenty.
        for (length, worked) in [(600.0, 600.0), (1_200, 900)] {
            let third = TestClock(base)
            let (resumed, more) = working(third)
            goQuiet(resumed, third, for: 2 * 3_600)
            resumed.transition(on: .idleObserved(seconds: 0))
            guard let asked = more.receipts.first else { return problems + ["the third absence was not asked about"] }
            let part = SessionRecord(name: asked.name, workType: .deepWork, start: asked.range.start.addingTimeInterval(600),
                                     end: asked.range.start.addingTimeInterval(600 + length), workSeconds: worked,
                                     threadID: asked.threadID)
            expect(resumed.archive.append(part) == nil, "the fixture could not log a later stretch", &problems)
            expect(!resumed.reviseAwayDecision(.mergeTime, expectedID: asked.id),
                   "another stretch of the same session, \(worked)s of \(length)s, is not counted twice", &problems)
        }
        return problems
    }

    /// Daybook closed and opened again, on the same saved state.
    private static func reopened(_ engine: SessionEngine, _ clock: TestClock, _ asked: Asked) -> SessionEngine? {
        let next = SessionEngine(store: engine.store, archive: engine.archive,
                                 ownBundleID: FocusConstants.bundleIdentifier, schedulesDwell: false,
                                 now: { clock.value })
        guard let saved = next.launchSnapshot() else { return nil }
        next.restore(from: saved)
        next.onClosedAbsenceEnded = { asked.receipts.append($0) }
        return next
    }

    private static func askedAfterSetbacks() -> [String] {
        var problems: [String] = []
        // Input an hour after the quit, with Daybook closed, or only now.
        for cameBackEarly in [false, true] {
            let clock = TestClock(base)
            let (engine, asked) = working(clock)
            let left = clock.value
            goQuiet(engine, clock, for: 3_600)
            let seen = clock.value
            clock.advance(3_600)
            guard let next = reopened(engine, clock, asked) else { return problems + ["nothing was saved"] }
            next.transition(on: .idleObserved(seconds: cameBackEarly ? 1_800 : 7_200))
            expect(asked.receipts.isEmpty, "nobody is asked while away", &problems)
            clock.advance(60)
            next.transition(on: .idleObserved(seconds: 0))
            let end = cameBackEarly ? seen : clock.value
            expect(asked.receipts.map(\.range) == [DateInterval(start: left, end: end)],
                   "early \(cameBackEarly): asked up to what is known, got \(asked.receipts.map(\.range))", &problems)
            guard let again = reopened(next, clock, asked) else { return problems + ["nothing was saved again"] }
            again.transition(on: .idleObserved(seconds: 0))
            expect(asked.receipts.count == 1, "early \(cameBackEarly): a second launch does not ask again", &problems)
        }
        // A night is not asked about in the morning, however early Daybook closed.
        let clock = TestClock(base)
        let (engine, asked) = working(clock)
        goQuiet(engine, clock, for: 3_600)
        clock.advance(9 * 3_600)
        let morning = reopened(engine, clock, asked)
        morning?.transition(on: .idleObserved(seconds: 0))
        expect(morning != nil && asked.receipts.isEmpty, "a night explains itself after a quit too", &problems)
        return problems
    }

    private static func absenceInsideSession() -> [String] {
        var problems: [String] = []
        let session = AgentTimeline.Session(id: UUID(), bounds: span(0, 100), humanRanges: [span(0, 30), span(60, 100)],
                                            worked: 70 * 60, lane: [])
        let day = AgentTimeline.day(in: span(0, 200), sessions: [session], activity: [work("codex-cli", 10, 90)],
                                    absences: [span(30, 60)])
        expect(day.sessions[session.id]?.agent == [span(10, 30), span(60, 90)],
               "the session keeps the work beside the absence, got \(String(describing: day.sessions[session.id]?.agent))",
               &problems)
        let gathered = AgentTimeline.gathering(day.outside, whileAway: [span(30, 60)])
        expect(gathered.map(\.whileAway) == [true] && gathered.map(\.awayWork) == [[span(30, 60)]],
               "the absence has its own Agent session, got \(gathered.map(\.ranges))", &problems)
        return problems
    }

    private static func timeAwayFromEvents() -> [String] {
        var problems: [String] = []
        func event(_ kind: MachineEvent.Kind, _ minute: Double) -> MachineEvent { MachineEvent(kind: kind, at: at(minute)) }
        let locks = SessionStore.timeAway(from: at(0), to: at(90), wentQuiet: false, events: [
            event(.lock, 10), event(.systemSleep, 12), event(.wake, 20), event(.unlock, 30), event(.lock, 60),
        ])
        expect(locks == [span(10, 30), span(60, 90)], "an unlock ends a lock and a wake does not, got \(locks)", &problems)
        let quiet = SessionStore.timeAway(from: at(0), to: at(90), wentQuiet: true, events: [
            event(.displaySleep, 10), event(.displayWake, 40),
        ])
        expect(quiet == [span(0, 40)], "a display woken without a lock is a return, got \(quiet)", &problems)
        let closed = SessionStore.timeAway(from: at(0), to: at(90), wentQuiet: false, events: [
            event(.lock, 10), event(.quit, 20), event(.daybookStarted, 40),
        ])
        expect(closed == [span(10, 20)], "a lock is not known to last past a quit, got \(closed)", &problems)
        let reopened = SessionStore.timeAway(from: at(0), to: at(90), wentQuiet: false, events: [
            event(.lock, 10), event(.updateRelaunch, 20), event(.daybookStarted, 21), event(.unlock, 60),
        ])
        expect(reopened == [span(10, 20), span(21, 60)], "a lock Daybook opened to counts from then, got \(reopened)",
               &problems)
        let overnight = SessionStore.timeAway(from: at(0), to: at(50), wentQuiet: false, events: [
            event(.daybookStarted, 21), event(.unlock, 60), event(.lock, 70),
        ])
        expect(overnight == [span(21, 50)], "even when the unlock is the next day, got \(overnight)", &problems)
        let none = SessionStore.timeAway(from: at(0), to: at(90), wentQuiet: false, events: [])
        expect(none.isEmpty, "nothing says anybody left, got \(none)", &problems)
        return problems
    }

    /// A gap with a lock in it is time away only while the lock lasted, and a
    /// pause inside a session is when the Mac was locked through it.
    private static func lockedPartsOnly() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            defer { FixtureFactory.cleanUp() }
            var line: String?
            func away(_ lock: Double, _ unlock: Double, pause: Bool = false) -> [DateInterval] {
                let fixture = FixtureFactory.busyAgentTimeline()
                let start = fixture.clock.value.addingTimeInterval(-(409 * 60 + 6))
                let log = MachineEventLog(directory: FixtureFactory.scratchDirectory())
                _ = log.append([MachineEvent(kind: .lock, at: start.addingTimeInterval(lock * 60)),
                                MachineEvent(kind: .unlock, at: start.addingTimeInterval(unlock * 60))])
                fixture.store.machineEventLog = log
                if pause {
                    let rest = DateInterval(start: start.addingTimeInterval(lock * 60), end: start.addingTimeInterval(unlock * 60))
                    _ = fixture.store.engine.archive.append(SessionRecord(
                        name: "Long stretch", workType: .deepWork, start: start.addingTimeInterval(61 * 60),
                        end: start.addingTimeInterval(119 * 60), workSeconds: 58 * 60 - rest.duration, pausedSpans: [rest]))
                }
                fixture.store.refresh()
                let day = fixture.store.storyDayProjection(on: fixture.store.now())
                line = SessionStore.agentsAwayLine(day)
                return day.chronology.flatMap { item -> [DateInterval] in
                    if case .moment(.agent(let group)) = item { return group.awayWork }
                    return []
                }.map { DateInterval(start: base.addingTimeInterval($0.start.timeIntervalSince(start)), duration: $0.duration) }
            }
            let before = away(62, 72)
            expect(before.isEmpty, "work after the unlock is not time away, got \(before)", &problems)
            let during = away(80, 110)
            expect(during == [span(85, 107)], "work behind the lock is, got \(during)", &problems)
            let night = away(-600, 12)
            expect(night == [span(0, 12)], "a lock from the night before ends at its unlock, got \(night)", &problems)
            let inside = away(80, 110, pause: true)
            expect(inside == [span(85, 107)], "and so is work behind a lock inside a session, got \(inside)", &problems)
            let short = away(90, 94, pause: true)
            expect(short.isEmpty && line?.hasSuffix(" 4m of it while you were away.") == true,
                   "a lock too short for a card still counts as away, got \(short), \(line ?? "no line")", &problems)
            return problems
        }
    }

    private static func foldedRunsKeepAwayWork() -> [String] {
        let groups = AgentTimeline.gathering(AgentTimeline.groups(AgentTimeline.runs([
            work("claude-code", 0, 30), work("claude-code", 60, 90),
        ])), whileAway: [span(27, 40), span(87, 100)])
        let rows = groups.reversed().map { StoryTimelineItem.moment(.agent($0)) }.groupingCodingRuns()
        guard rows.count == 1, case .moment(.agent(let folded)) = rows[0] else {
            return ["expected one folded row, got \(rows.map(\.id))"]
        }
        return folded.awayWork == [span(27, 30), span(87, 90)] ? []
            : ["the folded row lost its time away, got \(folded.awayWork)"]
    }

    private static func laneNamesEveryAgent() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let session = AgentTimeline.Session(id: UUID(), bounds: span(10, 60), humanRanges: [span(10, 60)],
                                                worked: 50 * 60, lane: [])
            let day = AgentTimeline.day(in: span(0, 200), sessions: [session], activity: [
                work("claude-code", 0, 30), work("codex-cli", 20, 60),
            ])
            guard let detail = day.sessions[session.id], let range = detail.agent.first else { return ["no agent lane"] }
            let label = StoryAgentStrip(detail: detail).agentLabel(for: range)
            expect(label.contains("Claude Code, at work since") && label.hasSuffix("; Codex"),
                   "both agents are named and only the first was already at work, got \(label)", &problems)
            return problems
        }
    }

    private static func unrecordedIsNotAway() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let fixture = FixtureFactory.busyAgentTimeline()
            defer { FixtureFactory.cleanUp() }
            let day = fixture.store.storyDayProjection(on: fixture.store.now())
            let groups = day.chronology.compactMap { item -> AgentTimeline.Group? in
                if case .moment(.agent(let group)) = item { return group }
                return nil
            }
            expect(!groups.isEmpty && !groups.contains(where: \.whileAway),
                   "agent work in unrecorded time is not called time away", &problems)
            expect(SessionStore.agentsAwayLine(day) == nil, "and the day does not say it was", &problems)
            return problems
        }
    }
}
