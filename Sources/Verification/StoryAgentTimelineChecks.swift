import Foundation

enum StoryAgentTimelineChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Session strips join both sources and keep the person's time out of a hand-off", participation),
        ("Connected runs split at session and day boundaries, and joined rows count only recorded time", outsideRuns),
        ("Consecutive Claude Code runs share a Coding card without absorbing gaps or other events", codingCard),
        ("Waiting and uncertain agent work keep their place without a guessed duration", unknownEnds),
        ("Today reuses the agent projection through clock ticks and finished days refresh on agent evidence", projectionCache),
        ("Nearby tools share a row and only confirmed working intervals add to its length", mixedTools),
        ("Agent observations do not add gaps to the Mac timeline", gapCount),
        ("Installed agent apps show their own icon and missing apps show the tool symbol", iconFallback),
        ("A live second on a busy agent day reuses the agent timeline", busyDayTiming),
    ]

    private static let anchor = SelfTest.base
    private static func at(_ seconds: TimeInterval) -> Date { anchor.addingTimeInterval(seconds) }
    private static func interval(_ start: TimeInterval, _ end: TimeInterval) -> DateInterval {
        DateInterval(start: at(start), end: at(end))
    }

    private static func work(_ start: TimeInterval, _ end: TimeInterval,
                             tool: String = "claude-code") -> AgentTimeline.Activity {
        .init(tool: .init(adapterID: tool), kind: .working, start: at(start), end: at(end))
    }

    private static func participation() -> [String] {
        var problems: [String] = []
        let together = AgentSpan(start: at(40), end: at(100), since: at(38), app: "com.apple.Terminal", alongside: true)
        let handedOff = AgentSpan(start: at(210), end: at(300), since: at(210), app: nil, declared: true)
        let first = AgentTimeline.Session(id: UUID(), bounds: interval(0, 200), humanRanges: [interval(0, 200)],
                                          worked: 200, lane: [together])
        let second = AgentTimeline.Session(id: UUID(), bounds: interval(210, 300), humanRanges: [interval(210, 300)],
                                           worked: 90, lane: [handedOff])
        let result = AgentTimeline.day(in: interval(0, 400), sessions: [first, second],
                                      activity: [work(40, 110), work(100, 125, tool: "gemini-cli"), work(210, 300)])
        let one = result.sessions[first.id], two = result.sessions[second.id]
        expect(one?.participant == .both && one?.you == [interval(0, 200)],
               "Alongside work leaves the person's track intact, got \(String(describing: one))", &problems)
        expect(one?.agent == [interval(40, 125)],
               "The agent track unions lane and connected work across tools, got \(one?.agent ?? [])", &problems)
        expect(two?.participant == .agent && two?.you.isEmpty == true && two?.hasDeclaredWork == true,
               "The hand-off belongs to the agent, got \(String(describing: two))", &problems)
        expect(two?.agent == [interval(210, 300)] && result.outside.isEmpty,
               "Hand-off appears once inside its session, got \(String(describing: two)), \(result.outside)", &problems)
        return problems
    }

    private static func outsideRuns() -> [String] {
        var problems: [String] = []
        let session = AgentTimeline.Session(id: UUID(), bounds: interval(70, 130), humanRanges: [interval(70, 130)],
                                            worked: 60, lane: [])
        let result = AgentTimeline.day(in: interval(0, 300), sessions: [session],
                                      activity: [work(-20, 25), work(30, 155), work(150, 170), work(190, 350)])
        let outside = result.outside
        expect(result.sessions[session.id]?.agent == [interval(70, 130)],
               "Connected work inside the session appears on its strip, got \(result.sessions[session.id]?.agent ?? [])", &problems)
        expect(outside.map(\.ranges) == [[interval(0, 25), interval(30, 70)], [interval(130, 170), interval(190, 300)]],
               "Close runs merge without crossing the session and without filling gaps, got \(outside.map(\.ranges))", &problems)
        expect(outside.compactMap(\.duration) == [65, 150],
               "Day-clipped, overlapping and adjacent work only contributes its union, got \(outside.compactMap(\.duration))", &problems)
        return problems
    }

    private static func codingCard() -> [String] {
        var problems: [String] = []
        let activities = [work(0, 60), work(30, 90), work(900, 944), work(2_000, 2_060)]
        let groups = AgentTimeline.day(in: interval(0, 3_000), sessions: [], activity: activities).outside
        let items = groups.reversed().map { StoryTimelineItem.moment(.agent($0)) }
        let folded = items.groupingCodingRuns()
        guard items.count == 3, folded.count == 1, case .moment(.agent(let card)) = folded[0] else {
            return ["Expected three separated Claude Code rows to produce one card"]
        }
        expect(card.storyPurpose == .coding && card.duration == 194
               && card.ranges == [interval(0, 90), interval(900, 944), interval(2_000, 2_060)],
               "The card should show Coding and just the observed ranges, got \(card)", &problems)
        expect(DayStory.expandableIDs(in: folded) == [card.id],
               "Expand All should reach the combined card once", &problems)
        let wait = AgentTimeline.Activity(tool: .init(adapterID: "claude-code"), kind: .waiting(.approval),
                                          start: at(500), end: at(520))
        let unknown = AgentTimeline.Activity(tool: wait.tool, kind: .working, start: at(500), end: nil)
        for activity in [wait, unknown, work(500, 520, tool: "custom"), work(500, 520, tool: "cursor")] {
            let separate = AgentTimeline.Group(runs: AgentTimeline.runs([activity]))
            let split = [items[1], .moment(.agent(separate)), items[2]].groupingCodingRuns()
            expect(split.count == 3 && (separate.storyPurpose == .coding) == (activity.tool == wait.tool),
                   "A wait, uncertain start or different tool should keep its own row", &problems)
        }
        let app = StoryTimelineItem.moment(.appUse(interval(500, 520), seconds: 20))
        expect([items[1], app, items[2]].groupingCodingRuns().count == 3,
               "Folding crossed an intervening app row", &problems)
        return problems
    }

    private static func unknownEnds() -> [String] {
        var problems: [String] = []
        let session = AgentTimeline.Session(id: UUID(), bounds: interval(0, 90), humanRanges: [interval(0, 90)],
                                            worked: 90, lane: [])
        let wait = AgentTimeline.Activity(tool: .init(adapterID: "claude-code"), kind: .waiting(.approval),
                                          start: at(20), end: nil, ongoing: true)
        let tool = "cursor"
        let key = AgentSessionKey(adapterID: tool, provider: tool, mode: .unknown, sourceInstance: "test",
                                  sessionID: "private-session")
        let uncertain = AgentActivityInterval(sessionKey: key, providerDisplayName: "/private/tool",
                                              adapterID: tool, kind: .working, certainty: .uncertainEnded,
                                              start: at(120), end: at(190), workspace: nil)
        let unknown = AgentTimeline.Activity.recorded(uncertain)
        let day = AgentTimeline.day(in: interval(0, 250), sessions: [session], activity: [wait, unknown, unknown])
        let waits = day.sessions[session.id]?.tools ?? []
        expect(day.sessions[session.id]?.participant == .you && waits.first?.start == at(20)
               && waits.first?.ongoing == true && waits.first?.duration == nil,
               "The person's strip pins the pending wait without reporting agent work, got \(waits)", &problems)
        let row = day.outside.first
        expect(day.outside.count == 1 && row?.start == at(120) && row?.end == at(120) && row?.duration == nil,
               "An uncertain end leaves one start mark with no duration, got \(day.outside)", &problems)
        let spoken = row?.runs.first?.storySpoken ?? ""
        expect(spoken.contains("did not observe the end") && row?.tools.first?.name == "Cursor"
               && !spoken.contains("private") && row?.id.contains("private") == false,
               "The spoken row names the tool and uncertainty without private labels, got \(spoken)", &problems)
        let parallel = AgentTimeline.runs([unknown, work(120, 160, tool: tool)])
        expect(parallel.count == 2 && parallel.compactMap(\.duration) == [40],
               "A confirmed parallel run cannot give an uncertain run an end, got \(parallel)", &problems)
        let live = AgentTimeline.Activity(tool: .init(adapterID: tool), kind: .working,
                                          start: at(160), end: nil, ongoing: true)
        let liveGroup = AgentTimeline.runs([work(120, 150, tool: tool), work(160, 170, tool: tool), live],
                                           bridge: 30)
        expect(liveGroup.count == 1 && liveGroup.first?.ongoing == true && liveGroup.first?.duration == 40,
               "A live marker joins its observed work without filling the gap, got \(liveGroup)", &problems)
        return problems
    }

    private static func projectionCache() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-story-agent-timeline-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["No preferences suite"] }
            defer { MemoryDefaults.remove(named: suite) }
            let directory = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let calendar = Calendar.current
            let now = SelfTest.anchoredNow()
            let today = calendar.startOfDay(for: now)
            let clock = TestClock(today.addingTimeInterval(600))
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return ["No yesterday"] }
            let sessions = SessionArchive(directory: directory, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults), archive: sessions,
                                       ownBundleID: FocusConstants.bundleIdentifier, schedulesDwell: false,
                                       now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let archive = AgentActivityArchive(directory: directory.appendingPathComponent(AgentActivityArchive.folderName))
            let model = AgentActivityModel(preferences: AgentActivityPreferences(defaults: defaults), archive: archive,
                                           socketURL: nil, startsReceiver: false, now: { clock.value })
            defer { model.shutdown() }
            store.attach(agentActivity: model)
            _ = store.storyDayProjection(on: today, calendar: calendar)
            model.noteWorkOutsideSession(ping: nil, t3Working: true, recording: true, at: clock.value)
            let liveOutside = store.storyDayProjection(on: today, calendar: calendar).chronology.compactMap { item -> AgentTimeline.Group? in
                if case .moment(.agent(let run)) = item { return run }
                return nil
            }
            expect(liveOutside.first?.runs.first?.ongoing == true && liveOutside.first?.duration == nil,
                   "An open observed run appears before a length is known, got \(liveOutside)", &problems)
            model.noteWorkOutsideSession(ping: nil, t3Working: false, recording: false, at: clock.value)
            engine.start(workType: .deepWork, intent: "Check the parser")
            clock.advance(3)
            let before = store.storyDayProjection(on: yesterday, calendar: calendar)
            expect(store.mastheadRibbon(for: before) == nil, "An empty day has no ribbon", &problems)
            _ = store.storyDayProjection(on: today, calendar: calendar)
            let builds = store.storyAgentTimelineBuildCount
            clock.advance(1)
            _ = store.storyDayProjection(on: today, calendar: calendar)
            expect(store.storyAgentTimelineBuildCount == builds,
                   "The running second reuses agent work, got \(store.storyAgentTimelineBuildCount) builds after \(builds)", &problems)

            let key = AgentSessionKey(adapterID: "codex-cli", provider: "codex", mode: .unknown,
                                      sourceInstance: "test", sessionID: "test")
            do {
                try archive.append(AgentActivityInterval(sessionKey: key, providerDisplayName: "Codex",
                                                          adapterID: "codex-cli", kind: .working, certainty: .confirmed,
                                                          start: yesterday.addingTimeInterval(600),
                                                          end: yesterday.addingTimeInterval(1_200), workspace: nil))
                let other = AgentSessionKey(adapterID: "cursor", provider: "cursor", mode: .unknown,
                                            sourceInstance: "test", sessionID: "parallel")
                try archive.append(AgentActivityInterval(sessionKey: other, providerDisplayName: "Cursor",
                    adapterID: "cursor", kind: .working, certainty: .confirmed,
                    start: yesterday.addingTimeInterval(900), end: yesterday.addingTimeInterval(1_200), workspace: nil))
            } catch {
                return ["Could not write scratch agent history: \(error)"]
            }
            let after = store.storyDayProjection(on: yesterday, calendar: calendar)
            let ids = after.chronology.filter { if case .moment(.agent) = $0 { return true }; return false }.map(\.id)
            expect(ids.count == 1 && DayStory.expandableIDs(in: after.chronology).contains(where: { ids.contains($0) }),
                   "Finished day sees the new agent row and Expand All can open it, got \(ids)", &problems)
            let ribbon = store.mastheadRibbon(for: after)
            let workSpan = DateInterval(start: yesterday.addingTimeInterval(600), duration: 600)
            let marks = ribbon?.segments.filter { $0.kind == .agent } ?? []
            expect(ribbon?.span == workSpan && marks.map(\.span) == [workSpan] && marks.compactMap(\.target) == ids,
                   "The confirmed agent-only day should draw its interval linked to the timeline row, got \(marks)", &problems)
            let reviewAgents = store.dailyReviewSnapshot(on: yesterday).agents
            expect(reviewAgents == DailyReviewAgents(yours: 0, agents: 600, together: 0),
                   "Day Review should count parallel agent-only work once, got \(reviewAgents)", &problems)
            var branch: HistoryPlace?
            var agentDay: HistoryRow?
            for _ in HistoryLevel.allCases {
                guard let row = store.historyRows(under: branch).first(where: { $0.place.span.holds(yesterday) }),
                      !row.isEmpty else { break }
                if row.place.level == .day {
                    agentDay = row
                    break
                }
                branch = row.place
            }
            expect(agentDay?.place.start == yesterday && store.hasHistoryTimelineEvidence,
                   "History can open a day with agent evidence alone, got \(String(describing: agentDay))", &problems)
            expect(after.focused == before.focused && after.goalCredit == before.goalCredit
                   && after.tracked == before.tracked && after.focusSessionCount == before.focusSessionCount,
                   "Agent evidence leaves the day's measured figures intact, got \(after.focused), \(after.goalCredit), \(after.tracked)", &problems)
            do { _ = try archive.clearAll() } catch { return problems + ["Could not clear scratch history: \(error)"] }
            let cleared = store.storyDayProjection(on: yesterday, calendar: calendar)
            expect(cleared.chronology.isEmpty && store.historyTop().firstDay == today,
                   "Clearing agent evidence removes its cached row and day, got \(cleared.chronology.count) rows", &problems)
            expect(store.mastheadRibbon(for: cleared) == nil, "Cleared work should leave no ribbon", &problems)
            let claude = AgentSessionKey(adapterID: "claude-code", provider: "claude", mode: .unknown,
                                         sourceInstance: "test", sessionID: "coding")
            let spans = [workSpan, DateInterval(start: workSpan.end.addingTimeInterval(900), duration: 60)]
            do {
                for span in spans {
                    try archive.append(AgentActivityInterval(sessionKey: claude, providerDisplayName: "Claude Code",
                        adapterID: "claude-code", kind: .working, certainty: .confirmed,
                        start: span.start, end: span.end, workspace: nil))
                }
                let coding = store.storyDayProjection(on: yesterday, calendar: calendar)
                let pieces = store.mastheadRibbon(for: coding)?.segments.filter { $0.kind == .agent } ?? []
                expect(coding.chronology.count == 1 && pieces.map(\.span) == spans
                       && pieces.allSatisfy { $0.target == coding.chronology.first?.id }
                       && coding.focused == before.focused && coding.goalCredit == before.goalCredit
                       && coding.tracked == before.tracked && coding.focusSessionCount == before.focusSessionCount,
                       "Both ribbon marks should open one Coding card without changing the day's totals", &problems)
                _ = try archive.clearAll()
            } catch { return problems + ["Could not check the Coding card: \(error)"] }
            do {
                try archive.append(AgentActivityInterval(sessionKey: key, providerDisplayName: "Codex",
                    adapterID: "codex-cli", kind: .waiting(.approval), certainty: .confirmed,
                    start: workSpan.start, end: workSpan.end, workspace: nil))
                try archive.append(AgentActivityInterval(sessionKey: key, providerDisplayName: "Codex",
                    adapterID: "codex-cli", kind: .working, certainty: .uncertainEnded,
                    start: workSpan.end, end: workSpan.end.addingTimeInterval(600), workspace: nil))
            } catch { return problems + ["Could not write scratch wait and uncertain end: \(error)"] }
            let unknown = store.storyDayProjection(on: yesterday, calendar: calendar)
            expect(unknown.chronology.contains { if case .moment(.agent) = $0 { return true }; return false }
                   && store.mastheadRibbon(for: unknown) == nil
                   && store.dailyReviewSnapshot(on: yesterday).agents.agents == 0,
                   "Waits and unknown ends can have timeline rows without drawing work", &problems)
            problems += connectedRibbon(store: store, sessions: sessions, archive: archive, key: key, day: yesterday)
            return problems
        }
    }

    @MainActor private static func connectedRibbon(store: SessionStore, sessions: SessionArchive,
                                                   archive: AgentActivityArchive, key: AgentSessionKey,
                                                   day: Date) -> [String] {
        var problems: [String] = []
        let start = day.addingTimeInterval(7_200)
        let end = start.addingTimeInterval(1_800)
        let observed = start.addingTimeInterval(360)
        let lane = AgentSpan(start: observed, end: start.addingTimeInterval(720), since: observed,
                             app: nil, alongside: true)
        let record = SessionRecord(name: "Check the map", workType: .deepWork, start: start, end: end,
                                   workSeconds: 1_800, pausedSpans: [], agentSpans: [lane])
        _ = sessions.append(record)
        let connectedEnd = end.addingTimeInterval(600)
        do {
            try archive.append(AgentActivityInterval(sessionKey: key, providerDisplayName: "Codex",
                adapterID: "codex-cli", kind: .working, certainty: .confirmed,
                start: start.addingTimeInterval(540), end: connectedEnd, workspace: nil))
        } catch { return ["Could not record the connected run: \(error)"] }
        let review = store.dailyReviewSnapshot(on: day)
        let marks = review.ribbon?.segments.filter { $0.kind == .agent } ?? []
        let row = "session-\(record.id.uuidString)"
        expect(marks.map(\.span) == [DateInterval(start: observed, end: end), DateInterval(start: end, end: connectedEnd)]
               && marks.first?.target == row && marks.last?.target?.hasPrefix("agent-group-") == true,
               "The run should draw once across the session boundary, with both row targets, got \(marks)", &problems)
        expect(review.agents == DailyReviewAgents(yours: 1_800, agents: 2_040, together: 1_440),
               "Day Review should count the run once and separate shared and independent work, got \(review.agents)", &problems)
        return problems
    }

    private static func mixedTools() -> [String] {
        var problems: [String] = []
        let unknown = AgentTimeline.Activity(tool: .init(adapterID: "antigravity"), kind: .working,
                                             start: at(32), end: nil)
        let wait = AgentTimeline.Activity(tool: .init(adapterID: "claude-code"), kind: .waiting(.approval),
                                          start: at(40), end: at(44))
        let activities = [work(10, 20), work(15, 25, tool: "cursor"),
                          work(36, 41, tool: "gemini-cli"), wait, unknown, work(46, 50, tool: "codex-cli")]
        let groups = AgentTimeline.groups(AgentTimeline.runs(activities), bridge: 12)
        expect(groups.count == 1 && groups.first?.tools.count == 5,
               "Three nearby ranges and their marks put all five tools in one row, got \(groups)", &problems)
        expect(groups.first?.ranges == [interval(10, 25), interval(36, 41), interval(46, 50)]
               && groups.first?.duration == 24,
               "Overlap, unrecorded gaps, waits and the unknown end add no work, got \(groups.first?.ranges ?? [])", &problems)
        let marks = groups.first?.lanes.flatMap(\.marks) ?? []
        expect(marks.count == 2 && marks.first(where: { $0.kind.isWait })?.ranges == [interval(40, 44)],
               "The wait keeps its observed range and the uncertain start remains a point, got \(marks)", &problems)
        let separated = AgentTimeline.groups(AgentTimeline.runs(activities), bridge: 12, avoiding: [interval(29, 31)])
        expect(separated.count == 2 && separated.first?.end == at(25),
               "A session keeps the groups on its two sides apart, got \(separated)", &problems)
        return problems
    }

    private static func gapCount() -> [String] {
        var problems: [String] = []
        let records = [
            SessionRecord(name: "Read", workType: .deepWork, start: at(100), end: at(200), workSeconds: 100),
            SessionRecord(name: "Write", workType: .deepWork, start: at(900), end: at(1_000), workSeconds: 100),
        ]
        let groups = AgentTimeline.groups(AgentTimeline.runs([work(310, 390), work(470, 560, tool: "cursor")]))
        func gaps(with groups: [AgentTimeline.Group]) -> [DateInterval] {
            StoryChronology.build(records: records, running: nil, usage: [], day: anchor,
                                  now: at(1_100), agentRuns: groups).compactMap {
                if case .unrecorded(let gap, _) = $0 { return gap }
                return nil
            }
        }
        let before = gaps(with: []), after = gaps(with: groups)
        expect(before == [interval(200, 900)] && after == before,
               "The same Mac recording has one gap regardless of agent activity, got \(before) and \(after)", &problems)
        let first = interval(200, 400), last = interval(500, 900)
        let tool = AgentTimeline.Tool(adapterID: "claude-code")
        let evidence = AgentTimeline.groups(AgentTimeline.runs([
            // Clip to 40s and 30s, with 20s shared. Summing would display 1m.
            work(180, 240), work(220, 250, tool: "cursor"), work(400, 480), work(800, 960),
            .init(tool: tool, kind: .waiting(.approval), start: at(260), end: at(390)),
            .init(tool: tool, kind: .working, start: at(730), end: nil)
        ]))
        let notes = SessionStore.gapAgentNotes(in: [.moment(.unrecorded(last)), .moment(.unrecorded(first))],
                                               outside: evidence)
        expect(notes[first] == "Agents worked for 50s during this gap."
               && notes[last] == "Claude Code worked for 1m during this gap.",
               "Count only the union inside each fragment, excluding waits and unknown ends, got \(notes)", &problems)
        expect(StoryGapReason.unknown.macActivityTitle == "No Mac activity recorded"
               && StoryGapReason.recordingStopped.macActivityTitle == StoryGapReason.unknown.macActivityTitle
               && StoryGapReason.locked.macActivityTitle == "Mac locked",
               "Name Mac coverage without hiding the cause of a known lock", &problems)
        MainActor.assumeIsolated {
            let store = FixtureFactory.storyAgentTimelineStore()
            defer { FixtureFactory.cleanUp() }
            let projection = store.storyDayProjection(on: store.now())
            let review = store.dailyReviewSnapshot(on: projection.date, includingCorrectionOffers: false)
            let facts = store.storyMeasurementFacts(for: projection).joined(separator: " ")
            expect(projection.gapAgentNotes.values.contains("Claude Code worked for 7m during this gap."),
                   "The grouped Claude Code runs should explain seven minutes, got \(projection.gapAgentNotes)", &problems)
            expect(facts.contains("You alone \(Tokens.preciseDuration(review.agents.yours - review.agents.together))")
                   && facts.contains("Both at once \(Tokens.preciseDuration(review.agents.together))")
                   && facts.contains("Agents alone \(Tokens.preciseDuration(review.agents.agents - review.agents.together))")
                   && facts.contains("26m of recorded app use") && facts.contains("10m outside focus sessions")
                   && projection.tracked == 36 * 60 && projection.goalCredit == 26 * 60,
                   "Explain the two totals and the Day Review split without adding agent credit, got \(facts)", &problems)
        }
        return problems
    }

    private static func iconFallback() -> [String] {
        var problems: [String] = []
        let codex = AgentTimeline.Tool(adapterID: "codex-cli")
        let cursor = AgentTimeline.Tool(adapterID: "cursor")
        let claude = AgentTimeline.Tool(adapterID: "claude-code")
        expect(StoryAgentToolIcon.source(for: codex, available: { $0 == "com.openai.codex" }) == .app("com.openai.codex"),
               "Codex uses its installed app icon", &problems)
        expect(StoryAgentToolIcon.source(for: cursor, available: { _ in false }) == .symbol(cursor.symbol),
               "A missing Cursor app uses its tool symbol", &problems)
        expect(StoryAgentToolIcon.source(for: claude, available: { _ in true }) == .symbol(claude.symbol),
               "Claude Code in a terminal keeps its own symbol", &problems)
        expect(AgentTimeline.Tool.observed(in: "com.apple.Terminal") == nil,
               "The terminal app cannot identify the tool being run in it", &problems)
        return problems
    }

    private static func busyDayTiming() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let fixture = FixtureFactory.busyAgentTimeline(live: true)
            let store = fixture.store
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let day = Calendar.current.startOfDay(for: fixture.clock.value)
            // Start from the same quiet input reading the next tick will see.
            store.runTick()
            let initial = store.storyAgentTimelineBuildCount
            let start = ProcessInfo.processInfo.systemUptime
            let projection = store.storyDayProjection(on: day)
            let initialMS = (ProcessInfo.processInfo.systemUptime - start) * 1_000
            let builds = store.storyAgentTimelineBuildCount
            fixture.clock.advance(1)
            let tick = ProcessInfo.processInfo.systemUptime
            store.runTick()
            _ = store.storyDayProjection(on: day)
            let tickMS = (ProcessInfo.processInfo.systemUptime - tick) * 1_000
            let rebuilds = store.storyAgentTimelineBuildCount - builds
            print("STORY_AGENT_TIMING day_ms=\(initialMS) live_second_ms=\(tickMS) agent_builds=\(builds - initial) live_agent_builds=\(rebuilds)")
            expect(projection.focusSessionCount == 4 && projection.chronology.contains(where: \.isLive)
                   && store.agentWorkingItems.count == 2,
                   "The measurement has four sessions and two working agents, got \(projection.focusSessionCount) and \(store.agentWorkingItems.count)",
                   &problems)
            expect(builds - initial == 1 && rebuilds == 0,
                   "The first day builds once and the next live second reuses it, got \(builds - initial) and \(rebuilds)", &problems)
            return problems
        }
    }
}
