import Foundation

enum StoryAgentTimelineChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Session strips join both sources and keep the person's time out of a hand-off", participation),
        ("Connected runs split at session and day boundaries, and joined rows count only recorded time", outsideRuns),
        ("Waiting and uncertain agent work keep their place without a guessed duration", unknownEnds),
        ("Today reuses the agent projection through clock ticks and finished days refresh on agent evidence", projectionCache),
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
        expect(row?.storySpoken.contains("End unknown") == true && row?.tool.name == "Cursor"
               && row?.storySpoken.contains("private") == false && row?.id.contains("private") == false,
               "The spoken row names the tool and uncertainty without private labels, got \(row?.storySpoken ?? "")", &problems)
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
                                           socketURL: nil, startsReceiver: false, prunesOnInit: false,
                                           now: { clock.value })
            defer { model.shutdown() }
            store.attach(agentActivity: model)
            _ = store.storyDayProjection(on: today, calendar: calendar)
            model.noteWorkOutsideSession(ping: nil, t3Working: true, recording: true, at: clock.value)
            let liveOutside = store.storyDayProjection(on: today, calendar: calendar).chronology.compactMap { item -> AgentTimeline.Run? in
                if case .moment(.agent(let run)) = item { return run }
                return nil
            }
            expect(liveOutside.first?.ongoing == true && liveOutside.first?.duration == nil,
                   "An open observed run appears before a length is known, got \(liveOutside)", &problems)
            model.noteWorkOutsideSession(ping: nil, t3Working: false, recording: false, at: clock.value)
            engine.start(workType: .deepWork, intent: "Check the parser")
            clock.advance(3)
            let before = store.storyDayProjection(on: yesterday, calendar: calendar)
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
            } catch {
                return ["Could not write scratch agent history: \(error)"]
            }
            let after = store.storyDayProjection(on: yesterday, calendar: calendar)
            let ids = after.chronology.filter { if case .moment(.agent) = $0 { return true }; return false }.map(\.id)
            expect(ids.count == 1 && DayStory.expandableIDs(in: after.chronology).contains(where: { ids.contains($0) }),
                   "Finished day sees the new agent row and Expand All can open it, got \(ids)", &problems)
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
            return problems
        }
    }
}
