import Foundation

/// An app limit: what it prints, how it is added, paused and removed, and that
/// it counts the app's whole day, in a session or out of one.
enum AppLimitChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A limit stays quiet under 80%, cues from 80%, notes time past limit, and is never met",
         limitFigures),
        ("A focus target prints remaining minutes that add up until met, then stays quiet",
         targetFigures),
        ("An app limit is added once, changed, paused out of use and removed from the settings",
         settingsActions),
        ("An app limit counts all of the app's recorded day, in a session or not",
         limitCountsTheWholeDay),
    ]

    private static func limitFigures() -> [String] {
        var problems: [String] = []
        let under = DailyGoalList.limitStatus(used: 45 * 60 + 40, limit: 2 * 3_600)
        if under.figure != "45m of 2h limit" || under.detail != nil || under.isNearLimit || under.isOver {
            problems.append("under read \(under.figure) / \(under.detail ?? "nil")")
        }
        if under.used + under.remaining != under.limit { problems.append("the printed minutes did not add up") }
        let belowThreshold = DailyGoalList.limitStatus(used: 47 * 60, limit: 3_600)
        if belowThreshold.isNearLimit || belowThreshold.detail != nil {
            problems.append("below 80% read \(belowThreshold.detail ?? "nil")")
        }
        let near = DailyGoalList.limitStatus(used: 48 * 60, limit: 3_600)
        if !near.isNearLimit || near.isOver || near.detail != "12m remaining" {
            problems.append("80% read \(near.detail ?? "nil")")
        }
        if near.used + near.remaining != near.limit { problems.append("near-limit printed minutes did not add up") }
        let over = DailyGoalList.limitStatus(used: 2 * 3_600 + 15 * 60 + 30, limit: 2 * 3_600)
        if !over.isOver || over.isNearLimit || over.detail != "15m past limit" {
            problems.append("over read \(over.detail ?? "nil")")
        }
        let zero = DailyGoalList.limitStatus(used: 0, limit: 2 * 3_600)
        if zero.figure != "0m of 2h limit" || zero.detail != nil {
            problems.append("no use printed as \(zero.figure) / \(zero.detail ?? "nil")")
        }
        // Seconds past the limit that print as the same minute are at the cap, not past it.
        let edge = DailyGoalList.limitStatus(used: 2 * 3_600 + 30, limit: 2 * 3_600)
        if edge.isOver || edge.detail != "Limit reached" {
            problems.append("30 seconds past the limit read isOver=\(edge.isOver), detail=\(edge.detail ?? "nil")")
        }
        return problems
    }

    private static func targetFigures() -> [String] {
        var problems: [String] = []
        let untouched = DailyGoalList.targetStatus(achieved: 0, goal: 2 * 3_600)
        if untouched.isMet || untouched.detail != "2h to go" {
            problems.append("untouched target read \(untouched.detail ?? "nil")")
        }
        let partial = DailyGoalList.targetStatus(achieved: 48 * 60 + 40, goal: 2 * 3_600)
        if partial.isMet || partial.detail != "1h 12m to go" {
            problems.append("partial target read \(partial.detail ?? "nil")")
        }
        if partial.achieved + partial.remaining != partial.goal {
            problems.append("target printed minutes did not add up")
        }
        let almost = DailyGoalList.targetStatus(achieved: 2 * 3_600 - 10, goal: 2 * 3_600)
        if almost.isMet || almost.detail != "1m to go" {
            problems.append("almost-met target read \(almost.detail ?? "nil")")
        }
        let exact = DailyGoalList.targetStatus(achieved: 2 * 3_600, goal: 2 * 3_600)
        if !exact.isMet || exact.detail != nil {
            problems.append("exact target read \(exact.detail ?? "nil")")
        }
        let exceeded = DailyGoalList.targetStatus(achieved: 2 * 3_600 + 39 * 60, goal: 2 * 3_600)
        if !exceeded.isMet || exceeded.detail != nil {
            problems.append("exceeded target read \(exceeded.detail ?? "nil")")
        }
        let none = DailyGoalList.targetStatus(achieved: 10 * 60, goal: 0)
        if none.isMet || none.detail != nil {
            problems.append("zero target read \(none.detail ?? "nil")")
        }
        return problems
    }

    private static func settingsActions() -> [String] {
        var problems: [String] = []
        let name = "fc-selftest-app-limit"
        guard let defaults = MemoryDefaults.suite(named: name) else { return ["could not create isolated defaults"] }
        defer {
            MemoryDefaults.remove(named: name)
            WorkTypeCatalog.shared.apply(customisations: [])
        }
        let settings = SettingsModel(store: PersistenceStore(defaults: defaults), isTrackingEnabled: true,
                                     onChange: {}, onTrackingChanged: { _ in })
        let video = DailyGoalItem(target: .app("com.example.video"), kind: .limit, seconds: 7_200)
        if !settings.addGoal(video) { problems.append("a valid app limit was refused") }
        if settings.addGoal(video) { problems.append("the same goal was added twice") }
        if settings.addGoal(DailyGoalItem(target: .app("com.example.other"), kind: .target, seconds: 600)) {
            problems.append("an app goal of the wrong kind was added")
        }
        if settings.addGoal(DailyGoalItem(target: .app("com.example.video"), kind: .limit, seconds: 600)) {
            problems.append("a second limit on the same app was added")
        }
        settings.setGoalSeconds(video.id, 3_600)
        if settings.dailyGoalItems.first?.seconds != 3_600 { problems.append("a changed amount was not kept") }
        settings.setGoalPaused(video.id, true)
        if !DailyGoalList.active(settings.dailyGoalItems).isEmpty { problems.append("a paused limit still counted") }
        settings.removeGoal(video.id)
        if !settings.dailyGoalItems.isEmpty { problems.append("a removed limit stayed") }
        // A paused category goal survives an unrelated edit in the Categories editor.
        let coding = DailyGoalItem(target: .category(WorkType.deepWork.rawValue), kind: .target, seconds: 7_200)
        settings.addGoal(coding)
        settings.setGoalPaused(coding.id, true)
        settings.saveCategory(WorkTypeDefinition(id: WorkType.deepWork.rawValue, name: "Focus work",
                                                 symbolName: WorkType.deepWork.symbolName, hue: .indigo))
        if settings.dailyGoalItems.first?.target != coding.target { problems.append("a rename removed a paused goal") }
        // Setting a goal on a paused category brings it back into use.
        settings.saveCategory(WorkTypeDefinition(id: WorkType.deepWork.rawValue, name: "Focus work",
                                                 symbolName: WorkType.deepWork.symbolName, hue: .indigo,
                                                 dailyGoal: 3 * 3_600))
        if DailyGoalList.active(settings.dailyGoalItems).first?.seconds != 3 * 3_600 { problems.append("a goal set on a paused category stayed paused") }
        return problems
    }

    private static func limitCountsTheWholeDay() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.anchoredNow())
            let suite = "fc-selftest-limit-day-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite); WorkTypeCatalog.shared.apply(customisations: []) }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.dailyGoalItems = [DailyGoalItem(target: .app("com.example.video"), kind: .limit, seconds: 7_200),
                                          DailyGoalItem(target: .app("com.example.paused"), kind: .limit, seconds: 600,
                                                        isPaused: true)]
            let directory = SelfTest.scratchDirectory()
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: directory, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            // No session is running: the app's time is outside any session and still counts.
            let ranked = [AppRank(bundleID: "com.example.video", appName: "Video", total: 45 * 60, share: 0.5, longest: 45 * 60),
                          AppRank(bundleID: "com.example.paused", appName: "Paused", total: 60, share: 0.1, longest: 60)]
            let limits = store.appLimits(ranked: ranked)
            if limits.count != 1 || limits[0].bundleID != "com.example.video" || limits[0].used != 45 * 60
                || limits[0].limit != 7_200 {
                problems.append("limits read \(limits.map { ($0.bundleID, $0.used) })")
            }
            if !store.appLimits(ranked: []).allSatisfy({ $0.used == 0 }) {
                problems.append("an app with no recorded use was not at zero")
            }
            return problems
        }
    }
}
