import Foundation

extension Snapshotter {
    static func openWorkspace(for scenario: SnapshotScenario, on navigation: MainWindowModel) {
        switch scenario {
        case .workPatterns, .workPatternsDetails, .workPatternsSparse, .workPatternsEmpty: navigation.openSheet(.patterns)
        case .dailyReview, .dailyReviewSparse, .dailyReviewNarrow: navigation.openSheet(.dailyReview)
        case .dailyReviewPast:
            if let day = navigation.store?.selectedDay { navigation.openDayReview(day) }
        case .projects: navigation.openSheet(.projects)
        case .agentHistory: navigation.openSheet(.agents)
        case .syncAndSharing: navigation.jumpToSettingsPanel(section: .data, panelTitle: "Sync and Sharing")
        default: break
        }
    }

    static func workspaceStore(for scenario: SnapshotScenario) -> SessionStore {
        switch scenario {
        case .workPatterns, .workPatternsDetails, .workPatternsSparse:
            return workPatternsStore(sparse: scenario == .workPatternsSparse)
        case .workPatternsEmpty:
            return FixtureFactory.store(for: .firstRun)
        case .storyArrangeCards:
            let store = FixtureFactory.storyInteractionStore(for: .storyLive)
            seedWorkPatterns(in: store, sparse: false)
            seedOpenStreak(in: store)
            return store
        case .storyArrangeHeld:
            let store = FixtureFactory.storyInteractionStore(for: .storyLive)
            _ = store.startPomodoro()
            return store
        case .storyGoalDetail, .storyAppDetail:
            let store = FixtureFactory.storyInteractionStore(for: scenario)
            if scenario == .storyGoalDetail { seedAgentCredit(in: store) }
            return store
        case .storyBriefing, .storyDayMidday, .storyDayEvening, .dailyReview, .dailyReviewPast, .dailyReviewSparse,
             .dailyReviewNarrow:
            return dayReadingStore(for: scenario)
        case .projects:
            let store = FixtureFactory.store(for: .idleWithHistory, accurateUsage: true)
            if let project = store.createProject(named: "Field Guide") {
                let facts = store.projectHistorySnapshot(selectedProjectID: project.id).unassigned
                for fact in facts.prefix(2) {
                    _ = store.assignSession(threadID: fact.threadID, to: project.id)
                }
                let date = store.engine.snapshot().savedAt
                _ = store.addProjectNote(projectID: project.id, date: date, text: "Review the trail maps before the next draft.")
                _ = store.addProjectAccomplishment(projectID: project.id, date: date, title: "Finished the first map layout")
            }
            return store
        case .agentHistory:
            let store = FixtureFactory.store(for: .idleWithHistory, accurateUsage: true)
            let end = store.periodCalendar.date(bySettingHour: 8, minute: 30, second: 0,
                                                of: store.now()) ?? store.now()
            let start = end.addingTimeInterval(-45 * 60)
            let span = AgentSpan(start: start.addingTimeInterval(15 * 60), end: end,
                                 since: start.addingTimeInterval(15 * 60), app: "com.apple.Terminal")
            store.engine.archive.append(SessionRecord(name: "Check the sample parser", workType: .deepWork,
                start: start, end: end, workSeconds: 15 * 60, pausedSpans: [], agentSpans: [span]))
            return store
        default:
            let store = FixtureFactory.store(for: .idleWithHistory, accurateUsage: true)
            store.setDashboardVisible(true)
            return store
        }
    }

    private static func seedOpenStreak(in store: SessionStore) {
        let calendar = store.periodCalendar
        let today = calendar.startOfDay(for: store.now())
        guard let previous = calendar.date(byAdding: .day, value: -1, to: today),
              let start = calendar.date(bySettingHour: 15, minute: 30, second: 0, of: previous),
              let end = calendar.date(bySettingHour: 21, minute: 0, second: 0, of: previous) else { return }
        store.engine.store.streakMinimum = 5 * 3_600
        store.engine.archive.append(SessionRecord(name: "Prepare the first map proof", workType: .deepWork,
                                                  start: start, end: end, workSeconds: end.timeIntervalSince(start)))
        store.refresh()
    }

    private static func seedAgentCredit(in store: SessionStore) {
        let calendar = store.periodCalendar
        guard let start = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: store.now()) else { return }
        let end = start.addingTimeInterval(9 * 60)
        store.engine.store.agentQuietPolicy = .countAsWork
        let agent = AgentSpan(start: start, end: end, since: start, app: "com.apple.Terminal")
        store.engine.archive.append(SessionRecord(name: "Run the parser checks", workType: .deepWork,
                                                  start: start, end: end, workSeconds: end.timeIntervalSince(start),
                                                  pausedSpans: [], agentSpans: [agent]))
        store.refresh()
    }

    private static func workPatternsStore(sparse: Bool) -> SessionStore {
        let calendar = Calendar.current.forPeriods
        let today = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
        var clock = today
        let archive = SessionArchive(directory: FixtureFactory.scratchDirectory(),
                                     calendar: calendar, now: { clock })
        let engine = SessionEngine(store: PersistenceStore(defaults: FixtureFactory.fixtureDefaults("work-patterns")),
                                   archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                   schedulesDwell: false, now: { clock })
        let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock })
        seedWorkPatterns(in: store, sparse: sparse)
        if !sparse, let start = calendar.date(byAdding: .day, value: -9, to: today) {
            clock = start
            store.startWorkPatternsExperiment()
            clock = today
        }
        return store
    }

    private static func seedWorkPatterns(in store: SessionStore, sparse: Bool) {
        let calendar = store.periodCalendar
        let today = calendar.startOfDay(for: store.engine.snapshot().savedAt)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let days = WorkPatterns.workingDays(endingOn: sparse ? yesterday : today,
                                           count: sparse ? 1 : 20, calendar: calendar)
        let archive = store.engine.archive
        for (index, day) in days.enumerated() {
            guard let morning = calendar.date(bySettingHour: 8 + index % 3, minute: index % 4 * 10,
                                              second: 0, of: day) else { continue }
            let pauseStart = morning.addingTimeInterval(Double(30 + index % 4 * 5) * 60)
            let pauseEnd = pauseStart.addingTimeInterval(Double(3 + index % 5) * 60)
            let end = morning.addingTimeInterval(Double(65 + index % 5 * 7) * 60)
            archive.append(SessionRecord(name: "Draft the field guide", workType: .deepWork,
                start: morning, end: end, workSeconds: end.timeIntervalSince(morning) - pauseEnd.timeIntervalSince(pauseStart),
                pausedSpans: [DateInterval(start: pauseStart, end: pauseEnd)]))
            if sparse { continue }
            let breakStart = end.addingTimeInterval(60)
            archive.append(SessionRecord(name: "Walk", workType: .breakTime, start: breakStart,
                end: breakStart.addingTimeInterval(Double(5 + index % 7) * 60), workSeconds: 0))
            if day < today, let afternoon = calendar.date(bySettingHour: 13 + index % 4, minute: 15,
                                                          second: 0, of: day) {
                let duration = Double(25 + index % 6 * 8) * 60
                archive.append(SessionRecord(name: "Study the sample maps",
                    workType: index.isMultiple(of: 3) ? .admin : .learning,
                    start: afternoon, end: afternoon.addingTimeInterval(duration),
                    workSeconds: duration, pausedSpans: []))
            }
        }
    }
}
