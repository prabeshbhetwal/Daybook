import Foundation

extension Snapshotter {
    static func dayReadingStore(for scenario: SnapshotScenario) -> SessionStore {
        let calendar = Calendar.current.forPeriods
        let today = calendar.startOfDay(for: Date())
        func at(_ hour: Int, _ minute: Int = 0, on day: Date) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        }
        let hour = scenario == .storyBriefing ? 5 : scenario == .storyDayMidday ? 12 : 19
        let moment = at(hour, on: today)
        let scratch = FixtureFactory.scratchDirectory()
        let archive = SessionArchive(directory: scratch, calendar: calendar, now: { moment })
        let epoch = calendar.date(byAdding: .day, value: -20, to: today) ?? today
        let usage = AppUsageArchive(directory: scratch, calendar: calendar, now: { epoch })
        let prefs = PersistenceStore(defaults: FixtureFactory.fixtureDefaults("day-reading"))
        prefs.dailyGoal = 3 * 3_600
        let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                   schedulesDwell: false, now: { moment })

        @discardableResult
        func focus(_ title: String, _ type: WorkType, from start: Date, to end: Date,
                   withAgent: Bool = false, switchesApps: Bool = true) -> SessionRecord {
            let middle = start.addingTimeInterval(end.timeIntervalSince(start) / 2)
            let agentStart = start.addingTimeInterval(15 * 60)
            let agent = AgentSpan(start: agentStart, end: agentStart.addingTimeInterval(20 * 60),
                                  since: agentStart, app: "com.apple.Terminal", alongside: true)
            let record = SessionRecord(name: title, workType: type, start: start, end: end,
                                       workSeconds: end.timeIntervalSince(start), pausedSpans: [],
                                       agentSpans: withAgent ? [agent] : [])
            archive.append(record)
            _ = usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                              start: start, end: switchesApps ? middle : end))
            if switchesApps {
                _ = usage.record(AppUsageSession(bundleID: "com.apple.Notes", appName: "Notes", start: middle, end: end))
            }
            return record
        }

        let count = scenario == .dailyReviewSparse ? 1 : 10
        for offset in (1...count).reversed() {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let yesterday = offset == 1
            focus("Draft the field guide", .deepWork, from: at(yesterday ? 8 : 9, on: day),
                  to: at(10, yesterday ? 15 : 0, on: day), withAgent: yesterday)
            if yesterday {
                archive.append(SessionRecord(name: "Walk", workType: .breakTime, start: at(10, 15, on: day),
                                             end: at(10, 35, on: day), workSeconds: 0))
            }
            focus("Read the survey notes", .learning, from: at(14, on: day),
                  to: at(16, yesterday ? 30 : 0, on: day))
        }
        var openStep: SessionRecord?
        var finishedStep: SessionRecord?
        if scenario != .storyBriefing {
            finishedStep = focus("Trace the walkers’ route", .deepWork, from: at(8, on: today),
                                 to: at(10, 30, on: today), withAgent: true, switchesApps: false)
            archive.append(SessionRecord(name: "Coffee", workType: .breakTime, start: at(10, 30, on: today),
                                         end: at(10, 50, on: today), workSeconds: 0))
            if hour > 12 {
                openStep = focus("Compare trail markers", .admin, from: at(13, on: today), to: at(14, on: today))
                focus("", .learning, from: at(15, 20, on: today), to: at(16, on: today))
            }
        }
        let store = SessionStore(engine: engine, schedulesTicker: false, now: { moment })
        store.attach(tracker: AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                              idle: .disabled, now: { moment }), usage: usage)
        if let openStep {
            _ = store.changeNextStep(.save("Ask for the revised elevation notes"), for: openStep.id, expecting: nil)
            store.beginNoteEditing(for: openStep.id)
            store.setNoteDraft("The north entrance is the easiest place to start.", for: openStep.id)
            _ = store.saveNote(for: openStep.id)
        }
        if let finishedStep {
            _ = store.changeNextStep(.save("Check the distance markers"), for: finishedStep.id, expecting: nil)
            if let step = store.sessionMetadata(for: finishedStep.id)?.nextStep {
                _ = store.changeNextStep(.complete, for: finishedStep.id, expecting: step)
            }
        }
        if scenario == .dailyReviewPast {
            store.selectDay(offset: 1)
            _ = store.saveDayReviewAccomplishment("Mapped the first section of the trail",
                                                 on: store.selectedDay, id: UUID())
            if let project = store.createProject(named: "Field guide") {
                _ = store.addProjectWork(projectID: project.id, date: store.selectedDay,
                                         title: "Checked the route distances", detail: "")
            }
        }
        store.setDashboardVisible(true)
        store.refresh()
        return store
    }
}
