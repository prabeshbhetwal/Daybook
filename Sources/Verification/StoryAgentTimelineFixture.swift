import Foundation

extension FixtureFactory {
    static func storyAgentTimelineStore() -> SessionStore {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let start = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: today) ?? today
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        let moment = at(62)
        let defaults = fixtureDefaults("story-agents")
        let preferences = PersistenceStore(defaults: defaults)
        let directory = scratchDirectory()
        let archive = SessionArchive(directory: directory, calendar: calendar, now: { moment })
        let engine = SessionEngine(store: preferences, archive: archive,
                                   ownBundleID: FocusConstants.bundleIdentifier, schedulesDwell: false, now: { moment })
        let usage = AppUsageArchive(directory: directory, calendar: calendar, now: { moment })
        let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                      idle: .disabled, now: { moment })
        let agentArchive = AgentActivityArchive(directory: directory.appendingPathComponent(AgentActivityArchive.folderName))
        let model = AgentActivityModel(preferences: AgentActivityPreferences(defaults: defaults),
                                       archive: agentArchive, socketURL: nil, startsReceiver: false,
                                       prunesOnInit: false, now: { moment })
        let store = SessionStore(engine: engine, schedulesTicker: false, now: { moment })
        store.attach(tracker: tracker, usage: usage)
        store.attach(agentActivity: model)

        let alongside = AgentSpan(start: at(37), end: at(49), since: at(36),
                                  app: "com.apple.Terminal", alongside: true)
        archive.append(SessionRecord(name: "Review the parser", workType: .deepWork,
                                     start: at(34), end: at(60), workSeconds: 26 * 60, agentSpans: [alongside]))
        usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                     start: at(34), end: at(60)))
        let handoff = AgentSpan(start: at(22), end: at(34), since: at(22),
                                app: "com.openai.codex", declared: true)
        archive.append(SessionRecord(name: "Run the regression suite", workType: .deepWork,
                                     start: at(22), end: at(34), workSeconds: 12 * 60, agentSpans: [handoff]))

        func add(_ tool: String, _ from: Double, _ to: Double,
                 kind: AgentActivityIntervalKind = .working, certainty: AgentIntervalCertainty = .confirmed) {
            let key = AgentSessionKey(adapterID: tool, provider: tool, mode: .unknown,
                                      sourceInstance: "fixture", sessionID: "demo")
            try? agentArchive.append(AgentActivityInterval(sessionKey: key, providerDisplayName: tool,
                                                          adapterID: tool, kind: kind, certainty: certainty,
                                                          start: at(from), end: at(to), workspace: nil))
        }
        add("claude-code", 37, 50)
        add("claude-code", 50, 54, kind: .waiting(.approval))
        add("codex-cli", 22, 34)
        add("gemini-cli", 10, 14)
        add("gemini-cli", 15, 22)
        add("cursor", 18, 22, certainty: .uncertainEnded)
        store.setDashboardVisible(true)
        store.refresh()
        return store
    }
}
