import Foundation

extension FixtureFactory {
    static func busyAgentTimeline(live: Bool = false) -> (store: SessionStore, clock: TestClock, directory: URL) {
        let calendar = Calendar.current
        let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? SelfTest.base
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        let clock = TestClock(at(live ? 389 : 409).addingTimeInterval(6))
        let defaults = fixtureDefaults("story-agents-busy")
        let directory = scratchDirectory()
        let archive = SessionArchive(directory: directory, calendar: calendar, now: { clock.value })
        let engine = SessionEngine(store: PersistenceStore(defaults: defaults), archive: archive,
                                   ownBundleID: FocusConstants.bundleIdentifier, schedulesDwell: false, now: { clock.value })
        let agentArchive = AgentActivityArchive(directory: directory.appendingPathComponent(AgentActivityArchive.folderName))
        let model = AgentActivityModel(preferences: AgentActivityPreferences(defaults: defaults),
                                       archive: agentArchive, socketURL: nil, startsReceiver: false, now: { clock.value })
        let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value }, idle: .disabled)
        store.attach(agentActivity: model)
        let usage = AppUsageArchive(directory: directory, calendar: calendar, now: { clock.value })
        let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                      idle: .disabled, now: { clock.value })
        store.attach(tracker: tracker, usage: usage)

        let tools = ["claude-code", "codex-cli", "cursor", "gemini-cli", "antigravity"]
        func add(_ tool: String, _ start: Double, _ end: Double,
                 kind: AgentActivityIntervalKind = .working, certainty: AgentIntervalCertainty = .confirmed) {
            let key = AgentSessionKey(adapterID: tool, provider: tool, mode: .unknown,
                                      sourceInstance: "fixture", sessionID: "busy")
            try? agentArchive.append(AgentActivityInterval(sessionKey: key, providerDisplayName: tool,
                                                          adapterID: tool, kind: kind, certainty: certainty,
                                                          start: at(start), end: at(end), workspace: nil))
        }
        for group in [0.0, 85, 170, 255, 345] {
            for (index, tool) in tools.enumerated() {
                let offset = Double(index * 3)
                add(tool, group + offset, group + offset + 10)
            }
        }
        add("claude-code", 355, 361, kind: .waiting(.approval))
        add("cursor", 361, 368, kind: .waiting(.review))
        add("gemini-cli", 366, 371, certainty: .uncertainEnded)
        for (index, start) in [35.0, 120, 205, 375].enumerated() {
            let name = ["Plan the release", "Review the changes", "Check the build", "Triage the results"][index]
            if live && index == 3 {
                let moment = clock.value
                clock.value = at(start)
                engine.start(workType: .deepWork, intent: name)
                clock.value = moment
            } else {
                archive.append(SessionRecord(name: name, workType: .deepWork,
                                             start: at(start), end: at(start + 25), workSeconds: 25 * 60))
            }
            let appEnd = live && index == 3 ? clock.value : at(start + 25)
            usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                         start: at(start), end: appEnd))
            add(tools[index], start + 1, start + 8)
        }
        if live {
            model.setAdapterEnabled(true, id: "codex-app-server")
            for session in ["one", "two"] {
                _ = model.ingest(AgentActivityEvent(
                    schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
                    adapterID: "codex-app-server", mode: .appServer, sourceInstance: "fixture",
                    sessionID: session, turnID: "turn", requestID: nil, eventType: .working,
                    waitKind: nil, resolution: nil, endReason: nil, timestamp: clock.value.addingTimeInterval(-1),
                    eventID: nil, workspace: nil, sessionLink: nil, capabilities: .init()))
            }
        }
        store.setDashboardVisible(true)
        store.refresh()
        return (store, clock, directory)
    }

    static func storyAgentTimelineStore() -> SessionStore {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let start = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: today) ?? today
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        let moment = at(92)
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
                                       now: { moment })
        let power = AmbientPowerLog(directory: directory)
        power.append(PowerObservation(timestamp: at(82), source: .external, percentage: 100,
                                      charging: .notCharging, adapterWatts: 94), now: moment)
        let store = SessionStore(engine: engine, schedulesTicker: false, ambientPower: power, now: { moment })
        store.attach(tracker: tracker, usage: usage)
        store.attach(agentActivity: model)

        let alongside = AgentSpan(start: at(37), end: at(49), since: at(36),
                                  app: "com.apple.Terminal", alongside: true)
        archive.append(SessionRecord(name: "Review the parser", workType: .deepWork,
                                     start: at(34), end: at(60), workSeconds: 26 * 60, agentSpans: [alongside]))
        usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                     start: at(34), end: at(60), endReason: .idle))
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
        add("claude-code", 61, 65)
        add("claude-code", 74, 77)
        usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                     start: at(82), end: moment))
        store.setDashboardVisible(true)
        store.refresh()
        return store
    }
}
