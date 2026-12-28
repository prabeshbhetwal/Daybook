import Foundation

extension Snapshotter {
    private static func historyPictureStore() -> (SessionStore, Date, Calendar) {
        let calendar = Calendar.current.forPeriods
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: 16)) ?? Date()
        let directory = FixtureFactory.scratchDirectory()
        let archive = SessionArchive(directory: directory, calendar: calendar, now: { now })
        let engine = SessionEngine(store: PersistenceStore(defaults: FixtureFactory.fixtureDefaults("history-pictures")),
                                   archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                   schedulesDwell: false, now: { now })
        let store = SessionStore(engine: engine, schedulesTicker: false, now: { now })
        store.usage = AppUsageArchive(directory: directory, calendar: calendar, now: { now })
        return (store, now, calendar)
    }

    static func projectSnapshotStore(suggestions: Bool) -> SessionStore {
        let (store, now, calendar) = historyPictureStore()
        let projectNames = ["Field Guide", "Studio Site", "Design Library", "Trail Survey", "Reading Notes"]
        let scheduling = [[0, 2, 8, 11, 16, 27, 39, 42], [1, 6, 7, 17, 22, 27, 31],
                          [0, 4, 9, 19, 28, 37], [3, 10, 18, 21], [6, 7, 11, 14, 29, 34]]
        for (index, name) in projectNames.enumerated() {
            let project = suggestions ? nil : store.createProject(named: name)
            for (session, offset) in scheduling[index].enumerated() {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: now),
                      let start = calendar.date(bySettingHour: 8 + index, minute: 10 * (session % 4),
                                                second: 0, of: day) else { continue }
                let end = start.addingTimeInterval(Double(25 + (index * 13 + session * 19) % 115) * 60)
                let agentStart = end.addingTimeInterval(-12 * 60)
                let span = AgentSpan(start: agentStart, end: end, since: agentStart, app: "com.apple.Terminal")
                let record = SessionRecord(name: name, workType: .deepWork, start: start, end: end,
                                           workSeconds: end.timeIntervalSince(start), pausedSpans: [],
                                           agentSpans: (index + session).isMultiple(of: 3) ? [span] : [])
                _ = store.engine.archive.append(record)
                if let project { _ = store.assignSession(threadID: record.threadID, to: project.id) }
            }
            if index == 0, let project {
                _ = store.addProjectWork(projectID: project.id, date: now, title: "Checked the trail descriptions",
                                         detail: "Matched the route names to the revised maps.")
                _ = store.addProjectAccomplishment(projectID: project.id, date: now,
                                                   title: "Finished the first map layout")
                _ = store.addProjectNote(projectID: project.id, date: now,
                                         text: "Review the trail maps before the next draft.")
            }
        }
        if suggestions { seedCodingTools(in: store, now: now, calendar: calendar, days: [0]) }
        return store
    }

    static func agentSnapshotStore() -> SessionStore {
        let (store, now, calendar) = historyPictureStore()
        let activeDays = (0..<90).filter { $0 < 4 || (($0 * 13) % 17) < 10 }
        seedCodingTools(in: store, now: now, calendar: calendar, days: activeDays)
        let log = MachineEventLog(directory: FixtureFactory.scratchDirectory())
        _ = log.append([MachineEvent(kind: .lock, at: now.addingTimeInterval(-3 * 3_600)),
                        MachineEvent(kind: .unlock, at: now.addingTimeInterval(-90 * 60))])
        store.machineEventLog = log
        return store
    }

    private static func seedCodingTools(in store: SessionStore, now: Date, calendar: Calendar, days: [Int]) {
        let archive = AgentActivityArchive(directory: FixtureFactory.scratchDirectory())
        let preferences = AgentActivityPreferences(defaults: FixtureFactory.fixtureDefaults("history-agents"))
        let model = AgentActivityModel(preferences: preferences, archive: archive, socketURL: nil,
                                       startsReceiver: false, now: { now })
        let tools = ["claude-code", "codex-cli", "cursor"]
        for tool in tools { model.setAdapterEnabled(true, id: tool) }
        let workspaces = [
            AgentWorkspace(path: "/fixture/map-layout", displayName: "Map Layout"),
            AgentWorkspace(path: "/fixture/trail-index", displayName: "Trail Index"),
            AgentWorkspace(path: "/fixture/studio-site", displayName: "Studio Site")
        ]
        for offset in days {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: now),
                  let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: date) else { continue }
            func at(_ minutes: Int) -> Date { morning.addingTimeInterval(Double(minutes) * 60) }
            for (start, end) in [(15, 90 + offset % 32), (120, 170 + offset % 26),
                                 (240, 310 + offset % 62), (375, 443)] {
                _ = store.usage?.record(AppUsageSession(bundleID: "com.apple.Safari", appName: "Safari",
                                                        start: at(start), end: at(end)))
            }
            for (index, tool) in tools.enumerated() where offset == 0 || (index + offset).isMultiple(of: 3) == false {
                let key = AgentSessionKey(adapterID: tool, provider: tool, mode: .cliInteractive,
                                          sourceInstance: "fixture", sessionID: "day-\(offset)-\(index)")
                let start = 35 + index * 35 + offset % 38
                let end = start + 83 + offset % 80
                func record(_ kind: AgentActivityIntervalKind, _ from: Int, _ to: Int,
                            certainty: AgentIntervalCertainty = .confirmed) {
                    try? archive.append(AgentActivityInterval(
                        sessionKey: key, providerDisplayName: AgentHistoryChart.toolTitle(tool),
                        adapterID: tool, kind: kind, certainty: certainty,
                        start: at(from), end: at(to),
                        workspace: days.count == 1 ? workspaces[0] : workspaces[(index + offset / 3) % workspaces.count]))
                }
                record(.working, start, end)
                record(.waiting(.approval), end, end + 25 - index * 4)
                record(.working, 272 + index * 38, 340 + index * 29 + offset % 32)
                if offset == 0, index == 1 { record(.working, 425, 442, certainty: .uncertainEnded) }
            }
        }
        store.attach(agentActivity: model)
    }
}
