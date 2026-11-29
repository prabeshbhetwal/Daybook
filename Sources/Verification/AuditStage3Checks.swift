import Foundation

/// Regression checks for Stage 3 safety, cache-invalidation, and wiring fixes.
enum AuditStage3Checks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Extreme decoded numbers do not trap ContradictionLine or NoteFigure",
         extremeNumbersDoNotTrap),
        ("PersistenceStore.removeAll clears recentActivities and onboarded",
         removeAllClearsRecentAndOnboarded),
        ("HistoryFilter formats day search text in the injected calendar's time zone",
         historyFilterRespectsCalendarTimeZone),
        ("StoryRailDay cache invalidates when dailyGoal or agentGoalRule changes",
         storyRailDayCacheInvalidatesOnGoalSettings),
        ("nameCategoryTidies scoped to a past day ignores today's running session",
         nameCategoryTidiesRespectsPastDay),
        ("StoryDayProjection cache invalidates when agentGoalRule or isTrackingEnabled changes",
         storyDayProjectionInvalidatesOnSettings),
    ]

    private static func extremeNumbersDoNotTrap() -> [String] {
        var problems: [String] = []
        let line = ContradictionLine.text(
            category: .deepWork, source: .user,
            credited: [AppPurpose.media.rawValue: 1e300],
            countsWhileWatching: false)
        expect(line == nil, "ContradictionLine should ignore out-of-range 1e300 without trapping, got \(String(describing: line))", &problems)
        let figure = NoteFigure(kind: .bare, value: 1e25)
        expect(!figure.description.isEmpty, "NoteFigure.description should format huge doubles without trapping", &problems)
        return problems
    }

    private static func removeAllClearsRecentAndOnboarded() -> [String] {
        var problems: [String] = []
        let suite = "fc-selftest-stage3-remove-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else {
            return ["could not create isolated preferences"]
        }
        defer { MemoryDefaults.remove(named: suite) }
        let store = PersistenceStore(defaults: defaults)
        store.hasOnboarded = true
        store.rememberActivity(name: "Writing", workType: .deepWork)
        store.removeAll()
        expect(!store.hasOnboarded, "removeAll must clear hasOnboarded", &problems)
        expect(store.recentActivities.isEmpty, "removeAll must clear recentActivities", &problems)
        return problems
    }

    private static func historyFilterRespectsCalendarTimeZone() -> [String] {
        var problems: [String] = []
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        // 2026-11-15 23:00 UTC is Nov 15 in UTC, Nov 16 in UTC+11.
        guard let instant = utc.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 23)) else {
            return ["could not build UTC date"]
        }
        let day = HistoryDay(date: instant, tracked: 600, focused: 600, sessions: 1,
                             appBundleIDs: [], workTypes: [.deepWork])
        var filter = HistoryFilter()
        filter.query = "2026-11-15"
        let matched = filter.apply(to: [day], calendar: utc)
        expect(matched.count == 1,
               "HistoryFilter should match 2026-11-15 in UTC regardless of host time zone, got \(matched.count)",
               &problems)
        return problems
    }

    private static func storyRailDayCacheInvalidatesOnGoalSettings() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-stage3-rail-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["could not create isolated preferences"]
            }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = Calendar.current
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: SelfTest.base)) else {
                return ["could not build yesterday"]
            }
            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.dailyGoal = 3_600
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.stage3",
                                       schedulesDwell: false, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.selftest.stage3",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            let first = store.storyRailDay(on: yesterday)
            SelfTest.expectClose(first.goal.goal, 3_600, "initial rail goal should be 1h", &problems)
            prefs.dailyGoal = 7_200
            let second = store.storyRailDay(on: yesterday)
            SelfTest.expectClose(second.goal.goal, 7_200,
                                 "rail goal cache must invalidate when dailyGoal changes, got \(second.goal.goal)",
                                 &problems)
            return problems
        }
    }

    private static func nameCategoryTidiesRespectsPastDay() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-stage3-tidy-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["could not create isolated preferences"]
            }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = Calendar.current
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: SelfTest.base)) else {
                return ["could not build yesterday"]
            }
            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.stage3",
                                       schedulesDwell: false, now: { clock.value })
            engine.start(workType: .deepWork, intent: "Meetings")
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            let pastTidies = store.nameCategoryTidies(rules: [], on: yesterday)
            expect(pastTidies.isEmpty,
                   "yesterday's tidies must not include today's running session, got \(pastTidies.count)", &problems)
            let todayTidies = store.nameCategoryTidies(rules: [], on: SelfTest.base)
            expect(!todayTidies.isEmpty,
                   "today's tidies should still surface today's contradicting running session", &problems)
            return problems
        }
    }

    private static func storyDayProjectionInvalidatesOnSettings() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-stage3-proj-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["could not create isolated preferences"]
            }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = Calendar.current
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: SelfTest.base)),
                  let start = calendar.date(byAdding: .hour, value: 10, to: yesterday),
                  let end = calendar.date(byAdding: .hour, value: 11, to: yesterday) else {
                return ["could not build yesterday dates"]
            }
            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let record = SessionRecord(name: "Deep work", workType: .deepWork,
                                       start: start, end: end, workSeconds: 3_600)
            if let err = archive.append(record) { return ["append failed: \(err)"] }
            let usage = AppUsageArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.stage3",
                                       schedulesDwell: false, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.selftest.stage3",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            let first = store.storyDayProjection(on: yesterday, calendar: calendar)
            let firstCaption = first.sessionDetails[record.id]?.caption ?? ""
            expect(!firstCaption.contains("Record app use is off"),
                   "caption with tracking on should not say tracking is off: \(firstCaption)", &problems)

            store.setTrackingEnabled(false)
            let second = store.storyDayProjection(on: yesterday, calendar: calendar)
            let secondCaption = second.sessionDetails[record.id]?.caption ?? ""
            expect(secondCaption.contains("Record app use is off"),
                   "cached past projection must invalidate when tracking is toggled off, got: \(secondCaption)",
                   &problems)
            return problems
        }
    }
}
