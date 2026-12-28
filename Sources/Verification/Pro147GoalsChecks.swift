import Foundation

/// Goals, limits, categories, awards and Insights: figures that read wrong on
/// a real record.
enum Pro147GoalsChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("An app limit counts its app however the app spells its own identifier", limitIgnoresCase),
        ("Closed days that missed a limit over its spelling are judged again, once, and what they held is kept",
         closedLimitsAreJudgedAgainOnce),
        ("A film nobody touched counts towards a limit, and no minute counts twice", watchedTimeCountsTowardsLimits),
        ("A renamed category keeps the apps that fill its goal", renameKeepsApps),
        ("Turning a category off for focus leaves earlier days as they were", focusRuleStartsToday),
        ("Saving a category in Settings keeps its earlier rule and its apps", settingsKeepsRuleAndApps),
        ("A goal added today is not shown on past days", newGoalStaysOffPastDays),
        ("An unlisted browser is read by how it is used", unlistedBrowser),
        ("A goal says when app recording is off", recordingOffIsNamed),
        ("Stretches under five minutes do not shorten the typical stretch", shortStretchesAreLeftOut),
        ("Best hours are the ones a typical day holds", bestHoursAreAHabit),
        ("Insights learns which weekdays are worked", workingWeekIsLearned),
        ("An experiment compares five whole working days with five", experimentCountsWholeDays),
        ("An experiment already running keeps the days it started with", olderExperimentIsUnchanged),
        ("The focus comparison gives both averages", comparisonGivesBothFigures),
        ("Time away and films are not counted as breaks taken", awayIsNotABreak),
        ("The time-of-day headline names the app used during focus", headlineNamesTheFocusApp),
        ("A weekday is named for most of the best hours only when it holds over half", mostMeansOverHalf),
        ("A perfect week passes over days off and nothing else", perfectWeekPassesDaysOff),
        ("The longest award is named for the session it measures", longestAwardIsASession),
    ]

    // MARK: - Fixtures

    struct Harness {
        let suite: String
        let clock: TestClock
        let persistence: PersistenceStore
        let archive: SessionArchive
        let usage: AppUsageArchive
        let store: SessionStore
        let settings: SettingsModel

        func cleanUp() {
            MemoryDefaults.remove(named: suite)
            WorkTypeCatalog.shared.apply(customisations: [])
        }
    }

    /// Refuses what it is told to, for a store made over it.
    final class Disk {
        var refusesSessions = false
        var refusesMetadata = false
    }

    /// A store whose app recording began `daysAgo` days before now, and held `recorded` when it opened. With
    /// `setAside`, a damaged copy of older history or app use by that name waits beside it.
    static func makeHarness(recordingSince daysAgo: Int = 0,
                            persistence existing: PersistenceStore? = nil,
                            recorded: [AppUsageSession] = [], disk: Disk? = nil,
                            setAside: String? = nil) -> Harness? {
        let suite = "fc-selftest-pro147-goals-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return nil }
        let persistence = existing ?? PersistenceStore(defaults: defaults)
        let now = SelfTest.anchoredNow()
        let clock = TestClock(day(-daysAgo).addingTimeInterval(9 * 3_600))
        let directory = SelfTest.scratchDirectory()
        if let setAside {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? Data("{".utf8).write(to: directory.appendingPathComponent(setAside))
        }
        let refusal: (([SessionRecord]) -> String?)? = disk.map { disk in
            return { (_: [SessionRecord]) -> String? in disk.refusesSessions ? "The disk refused it." : nil }
        }
        let archive = SessionArchive(directory: directory, now: { clock.value }, writeOverride: refusal)
        let metadata = disk.map { disk in
            SessionMetadataArchive(directory: directory,
                                   writeOverride: { _ in disk.refusesMetadata ? "The disk refused it." : nil })
        }
        let usage = AppUsageArchive(directory: directory, now: { clock.value })
        clock.value = now
        for session in recorded { _ = usage.record(session) }
        let engine = SessionEngine(store: persistence, archive: archive,
                                   ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
        let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.example.self",
                                      idle: .disabled, now: { clock.value })
        let store = SessionStore(engine: engine, schedulesTicker: false, metadataArchive: metadata, now: { clock.value })
        store.attach(tracker: tracker, usage: usage)
        let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                     onChange: {}, onTrackingChanged: { _ in },
                                     dataDirectory: directory, backupRoot: directory,
                                     now: { clock.value })
        return Harness(suite: suite, clock: clock, persistence: persistence, archive: archive,
                       usage: usage, store: store, settings: settings)
    }

    /// The start of the day `offset` days from today.
    static func day(_ offset: Int) -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: SelfTest.anchoredNow())
        return calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: today) ?? today)
    }

    static func key(_ offset: Int) -> String {
        DailyGoalList.dayKey(day(offset), calendar: Calendar.current)
    }

    static func use(_ bundleID: String, _ name: String, _ start: Date, minutes: Double) -> AppUsageSession {
        AppUsageSession(bundleID: bundleID, appName: name, start: start,
                        end: start.addingTimeInterval(minutes * 60), endReason: .appSwitch)
    }

    static func focus(_ start: Date, minutes: Double, type: WorkType = .deepWork) -> SessionRecord {
        SessionRecord(name: "", workType: type, start: start, end: start.addingTimeInterval(minutes * 60),
                      workSeconds: minutes * 60, pausedSpans: [])
    }

    /// Insights reads the calendar it is given: Sydney, with Saturday and
    /// Sunday its weekend, wherever the check runs.
    private static let sydney: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_AU")
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney") ?? .current
        return calendar
    }()

    /// `hour` on a day of November 2023, whose 13th was a Monday.
    private static func november(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        sydney.date(from: DateComponents(year: 2023, month: 11, day: day, hour: hour, minute: minute)) ?? SelfTest.base
    }

    private static func snapshot(_ records: [SessionRecord], now: Date,
                                 experiment: WorkPatterns.ExperimentRecord? = nil) -> WorkPatterns.Snapshot {
        WorkPatterns.snapshot(records: records, liveFocus: nil, now: now, calendar: sydney,
                              rhythm: WorkPatterns.CurrentRhythm(focusMinutes: nil, breakMinutes: nil, note: ""),
                              experiment: experiment, keptFixedDurations: false, sidecarNote: nil, mutationError: nil)
    }

    // MARK: - Limits

    private static func limitIgnoresCase() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let harness = makeHarness() else { return ["could not create isolated defaults"] }
            defer { harness.cleanUp() }
            let limit = DailyGoalItem(target: .app("com.example.video"), kind: .limit, seconds: 600)
            harness.persistence.dailyGoalItems = [limit]
            let ranked = [AppRank(bundleID: "com.Example.Video", appName: "Video", total: 5_400, share: 1, longest: 5_400)]
            let row = harness.store.appLimits(ranked: ranked).first
            expect(row?.used == 5_400 && row?.name == "Video",
                   "today's limit read \(row.map { "\($0.name) \($0.used)" } ?? "nothing"), not Video at 90m", &problems)

            // The same day, once it closes.
            harness.usage.record(use("com.Example.Video", "Video", day(0).addingTimeInterval(8 * 3_600), minutes: 60))
            harness.store.recordGoalResultsIfNewDay()
            harness.clock.value = day(1).addingTimeInterval(3_600)
            harness.store.recordGoalResultsIfNewDay()
            let result = harness.persistence.goalResultsByDay[key(0)]?.first
            expect(result?.counted == 3_600 && result?.met == false,
                   "an hour against a 10m limit closed as \(String(describing: result))", &problems)
            expect(!GoalDayResults.isPerfect(harness.persistence.goalResultsByDay[key(0)] ?? []),
                   "a day over its limit was perfect", &problems)
            return problems
        }
    }

    private static func closedLimitsAreJudgedAgainOnce() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-pro147-limits-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let persistence = PersistenceStore(defaults: defaults)
            func stored(_ target: DailyGoalTarget, _ kind: DailyGoalKind, _ met: Bool) -> DailyGoalResult {
                DailyGoalResult(goalID: UUID(), target: target, kind: kind, amount: 600, counted: 0, met: met)
            }
            let wrong = [stored(.app("com.example.video"), .limit, true),
                         stored(.app("com.example.unused"), .limit, true),
                         stored(.category("deepWork"), .target, false)]
            // Two days recorded whole, and the day recording began, which is not.
            let recorded = [-2, -3, -5].map {
                use("com.Example.Video", "Video", day($0).addingTimeInterval(10 * 3_600), minutes: 45)
            }
            let before = [key(-2): wrong, key(-3): Array(wrong.dropFirst()), key(-5): wrong]
            // All of it is there before the store opens, as it is on the first launch after an update:
            // opening is when the days are judged again.
            persistence.goalResultsByDay = before
            guard let harness = makeHarness(recordingSince: 5, persistence: persistence, recorded: recorded) else {
                return ["could not open the store"]
            }
            defer { harness.cleanUp() }
            harness.store.recordGoalResultsIfNewDay()

            let after = harness.persistence.goalResultsByDay
            expect(after[key(-2)]?.first?.counted == 2_700 && after[key(-2)]?.first?.met == false,
                   "45m against 10m was judged \(String(describing: after[key(-2)]?.first))", &problems)
            expect(after[key(-2)].map { Array($0.dropFirst()) } == Array(wrong.dropFirst()),
                   "the unused limit or the focus goal changed too", &problems)
            expect(after[key(-3)] == before[key(-3)], "a day without the affected limit changed", &problems)
            expect(after[key(-5)] == before[key(-5)], "a day not recorded from its start was judged again", &problems)
            expect(harness.persistence.goalResultsBeforeCorrection == [key(-2): wrong],
                   "what the day held before was not kept", &problems)

            // A relaunch never looks again, whatever the days hold by then.
            harness.persistence.goalResultsByDay = before
            guard let relaunched = makeHarness(recordingSince: 5, persistence: persistence, recorded: recorded) else {
                return problems + ["could not relaunch"]
            }
            defer { MemoryDefaults.remove(named: relaunched.suite) }
            relaunched.store.recordGoalResultsIfNewDay()
            expect(harness.persistence.goalResultsByDay == before, "closed days were judged a second time", &problems)
            expect(harness.persistence.goalResultsBeforeCorrection == [key(-2): wrong],
                   "a relaunch replaced what was kept", &problems)
            return problems
        }
    }

    private static func watchedTimeCountsTowardsLimits() -> [String] {
        var problems: [String] = []
        let start = SelfTest.base
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        func span(_ from: Double, _ to: Double) -> DateInterval { DateInterval(start: at(from), end: at(to)) }
        // Five minutes at the keyboard, then a film to the hundredth minute with Notes over it for ten.
        let total = DailyGoalList.useByApp(DailyGoalList.adding(
            watched: [WatchedStretch(app: "com.Example.Player", interval: span(2, 100))],
            to: [("com.example.player", 300), ("com.example.notes", 600)],
            recorded: [span(0, 5), span(40, 50)], in: span(0, 90)))
        expect(total["com.example.player"] == 80 * 60,
               "85 minutes less 10 in Notes, inside the day, came to \(total["com.example.player"] ?? 0)", &problems)
        expect(total["com.example.notes"] == 600, "another app's use changed", &problems)

        // From the recorded activity itself: a player holding the screen on, nobody touching the Mac.
        let grid = Beat.gridStart(for: start)
        let beats = (0..<20).map { index in
            Beat(start: grid.addingTimeInterval(Double(index) * 30),
                 slices: [BeatSlice(app: "org.videolan.vlc", seconds: 30, keys: 0, clicks: 0, scrolls: 0)],
                 presence: .watched, watchedApps: ["org.videolan.vlc"])
        }
        let watched = BrowserBeatClassification.from(beats: beats, overrides: [:]).watched
        let seconds = watched.reduce(TimeInterval(0)) { $0 + $1.interval.duration }
        expect(watched.count == 1 && watched.first?.app == "org.videolan.vlc" && abs(seconds - 600) < 1,
               "ten minutes watched read as \(watched)", &problems)
        return problems
    }

    // MARK: - Categories

    private static func renameKeepsApps() -> [String] {
        var problems: [String] = []
        defer { WorkTypeCatalog.shared.apply(customisations: []) }
        let coding = WorkTypeDefinition(id: "custom.coding", name: "Coding", symbolName: "hammer", hue: .blue)
        var renamed = coding
        renamed.name = "Programming"
        let kept = renamed.keepingLinkedPurpose(of: coding)
        WorkTypeCatalog.shared.apply(customisations: [kept])
        let type = WorkType(rawValue: coding.id)
        expect(AppPurpose.matching(workType: type) == .coding,
               "the renamed category matches \(String(describing: AppPurpose.matching(workType: type)))", &problems)
        // Again, and through the stored form: the link does not hang on the last name.
        var again = kept
        again.name = "Building"
        again = again.keepingLinkedPurpose(of: kept)
        let decoded = try? JSONDecoder().decode(WorkTypeDefinition.self, from: JSONEncoder().encode(again))
        expect(decoded == again && decoded?.linkedPurpose == AppPurpose.coding.rawValue,
               "the link was lost on the second rename: \(String(describing: decoded))", &problems)
        // A list written before the link, or holding one it cannot read, still loads.
        let older = Data(#"{"id":"custom.a","name":"A","symbolName":"star","hue":"blue","linkedPurpose":7,"focusRuleChanges":"x"}"#.utf8)
        let read = try? JSONDecoder().decode(WorkTypeDefinition.self, from: older)
        expect(read?.name == "A" && read?.linkedPurpose == nil && read?.countsTowardFocus == true,
               "a category with an unreadable link was dropped", &problems)
        return problems
    }

    private static func focusRuleStartsToday() -> [String] {
        var problems: [String] = []
        defer { WorkTypeCatalog.shared.apply(customisations: []) }
        let on = WorkTypeDefinition(id: "custom.reading", name: "Reading list", symbolName: "book", hue: .blue)
        var off = on
        off.countsTowardFocus = false
        WorkTypeCatalog.shared.apply(customisations: [off.keepingFocusRule(of: on, changedOn: day(0))])
        let type = WorkType(rawValue: on.id)
        let yesterday = focus(day(-1).addingTimeInterval(10 * 3_600), minutes: 60, type: type)
        let today = focus(day(0).addingTimeInterval(3_600), minutes: 60, type: type)
        expect(yesterday.countsAsFocus && !today.countsAsFocus && !type.countsAsFocus,
               "yesterday counts \(yesterday.countsAsFocus), today \(today.countsAsFocus)", &problems)
        // Changed back the same day, nothing is left to remember; a week later, both rules are.
        let same = on.keepingFocusRule(of: off.keepingFocusRule(of: on, changedOn: day(0)), changedOn: day(0))
        expect(same.focusRuleChanges == nil, "a change undone the same day was kept", &problems)
        let later = on.keepingFocusRule(of: off.keepingFocusRule(of: on, changedOn: day(-7)), changedOn: day(0))
        expect(later.countsTowardFocus(on: day(-8)) && !later.countsTowardFocus(on: day(-3))
               && later.countsTowardFocus(on: day(0)), "a rule turned off for a week was not kept", &problems)
        return problems
    }

    private static func settingsKeepsRuleAndApps() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let harness = makeHarness() else { return ["could not create isolated defaults"] }
            defer { harness.cleanUp() }
            let id = WorkType.deepWork.rawValue
            var edited = WorkType.deepWork.definition
            edited.countsTowardFocus = false
            _ = harness.settings.saveCategory(edited)
            WorkTypeCatalog.shared.apply(customisations: harness.persistence.workTypeDefinitions)
            expect(WorkType.deepWork.countsAsFocus(on: day(-1)) && !WorkType.deepWork.countsAsFocus,
                   "turning a category off in Settings reached back", &problems)
            expect(harness.settings.isEditedBuiltIn(id), "an edited built-in was not marked", &problems)
            harness.settings.resetCategory(id: id)
            WorkTypeCatalog.shared.apply(customisations: harness.persistence.workTypeDefinitions)
            expect(WorkType.deepWork.countsAsFocus && !harness.settings.isEditedBuiltIn(id),
                   "a reset built-in is still edited: \(harness.persistence.workTypeDefinitions)", &problems)
            return problems
        }
    }

    private static func newGoalStaysOffPastDays() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let harness = makeHarness() else { return ["could not create isolated defaults"] }
            defer { harness.cleanUp() }
            let old = DailyGoalItem(target: .category(WorkType.deepWork.rawValue), kind: .target, seconds: 3_600)
            let new = DailyGoalItem(target: .category(WorkType.learning.rawValue), kind: .target, seconds: 1_800)
            harness.persistence.dailyGoalItems = [old, new]
            harness.persistence.goalResultsByDay = [key(-2): [
                DailyGoalResult(goalID: old.id, target: old.target, kind: .target, amount: 3_600, counted: 1_200, met: false)]]
            harness.persistence.goalSnapshotsByDay = [key(-1): [old]]
            expect(harness.store.categoryGoals(on: day(0)).count == 2, "today lost a goal", &problems)
            for offset in [-1, -2] {
                expect(harness.store.categoryGoals(on: day(offset)).map(\.type) == [.deepWork],
                       "\(-offset) days ago shows \(harness.store.categoryGoals(on: day(offset)).map(\.type.rawValue))", &problems)
            }
            expect(harness.store.categoryGoals(on: day(-3)).isEmpty, "a day before any goal shows one", &problems)
            return problems
        }
    }

    private static func unlistedBrowser() -> [String] {
        var problems: [String] = []
        let previous = PurposeMap.opensWebLinks
        defer { PurposeMap.opensWebLinks = previous }
        let id = "com.example.newbrowser"
        PurposeMap.opensWebLinks = { _ in false }
        expect(!PurposeMap.isAmbiguous(id), "an unknown app read as a browser", &problems)
        PurposeMap.opensWebLinks = { $0.lowercased() == id }
        expect(PurposeMap.isAmbiguous(id), "a browser the rules do not list was not read by behaviour", &problems)
        expect(PurposeMap.purpose(for: id, activity: .passive) == .media
               && PurposeMap.purpose(for: id, activity: .active) == .research,
               "it read as \(PurposeMap.purpose(for: id, activity: .passive)) when watched", &problems)
        expect(DailyGoalList.unreadUse(apps: [(id, 3_600)], overrides: [:], browserBeats: .empty) == 3_600,
               "an hour nothing could read was not left as unread", &problems)
        return problems
    }

    private static func recordingOffIsNamed() -> [String] {
        var problems: [String] = []
        expect(DailyGoalList.targetDetail(achieved: 0, goal: 3_600, isRecording: false) == "App recording is off",
               "a goal that cannot move does not say why", &problems)
        expect(DailyGoalList.targetDetail(achieved: 0, goal: 3_600, isRecording: true)
               == DailyGoalList.targetStatus(achieved: 0, goal: 3_600).detail, "a recorded goal changed", &problems)
        expect(DailyGoalList.targetDetail(achieved: 3_600, goal: 3_600, isRecording: false) != "App recording is off",
               "a goal already met was called unrecorded", &problems)
        return problems
    }

    // MARK: - Insights

    private static func shortStretchesAreLeftOut() -> [String] {
        var problems: [String] = []
        var records: [SessionRecord] = []
        for date in 6...10 {
            records += [focus(november(date, 9), minutes: 90), focus(november(date, 13), minutes: 90)]
            for minute in [0, 10, 20, 30] { records.append(focus(november(date, 16, minute), minutes: 1)) }
            records.append(SessionRecord(name: "Break", workType: .breakTime, start: november(date, 11),
                                         end: november(date, 11, 10), workSeconds: 0, breakOrigin: .started))
        }
        let reading = snapshot(records, now: november(13, 9))
        expect(reading.suggestions.medianStretchSeconds == 90 * 60 && reading.suggestions.stretchCount == 10
               && reading.suggestions.focusMinutes == 90,
               "ten 90-minute stretches among false starts read \(reading.suggestions)", &problems)
        expect(reading.charts.stretches.map(\.count).reduce(0, +) == 10, "the chart counts the false starts", &problems)
        let metrics = WorkPatterns.metrics(records: records, days: [sydney.startOfDay(for: november(6, 0))], calendar: sydney)
        expect(metrics.medianStretchSeconds == 90 * 60,
               "an experiment's typical stretch read \(String(describing: metrics.medianStretchSeconds))", &problems)
        return problems
    }

    private static func bestHoursAreAHabit() -> [String] {
        var problems: [String] = []
        var records = (6...9).map { focus(november($0, 9), minutes: 28) }
        records.append(focus(november(6, 19), minutes: 120))
        records += [focus(november(7, 19), minutes: 1), focus(november(8, 19), minutes: 1)]
        let window = snapshot(records, now: november(10, 9)).windows.strongest
        expect(window.map { ($0.startHour..<$0.endHour).contains(9) } == true && window?.workingDaysWithFocusInWindow == 4,
               "four mornings lost to one evening: \(window?.sentence ?? "none")", &problems)
        return problems
    }

    private static func workingWeekIsLearned() -> [String] {
        var problems: [String] = []
        let now = november(27, 9)
        func weeks(_ offsets: [Int]) -> [SessionRecord] {
            // Weeks beginning on Mondays 30 October and 6, 13 and 20 November.
            [-1, 6, 13, 20].flatMap { monday in offsets.map { focus(november(monday + $0, 9), minutes: 60) } }
        }
        let shift = weeks([1, 2, 3, 4, 5])
        expect(WorkPatterns.workingWeekdays(records: shift, now: now, calendar: sydney) == [3, 4, 5, 6, 7],
               "Tuesday to Saturday read as \(WorkPatterns.workingWeekdays(records: shift, now: now, calendar: sydney).sorted())", &problems)
        let reading = snapshot(shift, now: now)
        expect(reading.coverage.focusSeconds == 20 * 3_600 && reading.coverage.workingDaysWithFocus == 20,
               "Saturdays were left out: \(reading.coverage.workingDaysWithFocus) days", &problems)
        expect(reading.charts.weekdays == [3, 4, 5, 6, 7] && reading.charts.weekdayHours.count == 5
               && reading.charts.weekdayHours.allSatisfy { $0[9] == 4 * 3_600 },
               "the week chart covers \(reading.charts.weekdays)", &problems)
        let starts = zip(reading.charts.days.dropFirst(), reading.charts.days)
            .filter { DayFocusBars.startsWeek($0, after: $1, in: reading.charts.days, calendar: sydney) }
        expect(starts.map { sydney.component(.weekday, from: $0.0.date) } == [3, 3, 3],
               "the day chart's weeks start on \(starts.map { sydney.component(.weekday, from: $0.0.date) })", &problems)
        // One Saturday is not a habit, and a few days say nothing yet.
        let once = weeks([0, 1, 2, 3, 4]) + [focus(november(18, 9), minutes: 60)]
        expect(WorkPatterns.workingWeekdays(records: once, now: now, calendar: sydney) == [2, 3, 4, 5, 6],
               "one Saturday became a working day", &problems)
        expect(WorkPatterns.workingWeekdays(records: [focus(november(18, 9), minutes: 60)], now: now, calendar: sydney)
               == [2, 3, 4, 5, 6], "a new record did not use the calendar's week", &problems)
        expect(WorkPatterns.weekOrder([1, 2, 3, 4, 5]) == [1, 2, 3, 4, 5] && WorkPatterns.weekOrder([1, 2, 7]) == [2, 7, 1],
               "the week starts on the wrong day", &problems)
        return problems
    }

    private static func experimentCountsWholeDays() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let harness = makeHarness() else { return ["could not create isolated defaults"] }
            defer { harness.cleanUp() }
            // Six hours every weekday; started at half past three on Monday 13 November.
            for date in [6, 7, 8, 9, 10, 13, 14, 15, 16, 17, 20] {
                _ = harness.archive.append(focus(november(date, 10), minutes: 360))
            }
            harness.clock.value = november(13, 15, 30)
            let started = harness.store.startWorkPatternsExperiment(calendar: sydney).experiment
            let tuesday = DateFormats.localized("EEEE", in: sydney.timeZone).string(from: november(14, 12))
            expect(started.phase == .running && started.workingDaysElapsed == 0 && started.startNote?.contains(tuesday) == true,
                   "on its first afternoon it read \(started.workingDaysElapsed), \(started.startNote ?? "no note")", &problems)
            harness.clock.value = november(14, 9)
            expect(harness.store.workPatternsSnapshot(calendar: sydney).experiment.workingDaysElapsed == 1,
                   "Tuesday is not day one", &problems)
            harness.clock.value = november(21, 9)
            let ready = harness.store.workPatternsSnapshot(calendar: sydney).experiment
            expect(ready.phase == .readyToReview && ready.review?.baseline.focusSeconds == 30 * 3_600
                   && ready.review?.current.focusSeconds == 30 * 3_600,
                   "30h before read against \((ready.review?.current.focusSeconds ?? 0) / 3_600)h, \(ready.phase)", &problems)
            return problems
        }
    }

    private static func olderExperimentIsUnchanged() -> [String] {
        var problems: [String] = []
        let metrics = #"{"workingDaysWithFocus":5,"focusSeconds":108000,"trustedPauseCount":0,"trustedFocusSeconds":108000,"recordedBreakCount":5}"#
        let settings = #"{"breakPreset":"steady","pomodoroPreset":"classic","pomodoroFocusMinutes":25,"pomodoroBreakMinutes":5}"#
        let started = november(13, 15, 30).timeIntervalSinceReferenceDate
        let stored = Data(#"{"version":1,"status":"running","startedAt":\#(started),"baselineSettings":\#(settings),"baselineMetrics":\#(metrics),"keptFixedDurations":false}"#.utf8)
        guard let record = try? JSONDecoder().decode(WorkPatterns.ExperimentRecord.self, from: stored) else {
            return ["an experiment saved by an earlier version was not read"]
        }
        let away = SessionRecord(name: "Away", workType: .breakTime, start: november(14, 12), end: november(14, 13),
                                 workSeconds: 0, breakOrigin: .away)
        let state = WorkPatterns.experimentState(record: record, now: november(18, 9), calendar: sydney,
                                                 records: [focus(november(14, 9), minutes: 60), away])
        expect(state.phase == .readyToReview && state.review?.current.recordedBreakCount == 1,
               "an older experiment ran \(state.phase) with \(String(describing: state.review?.current.recordedBreakCount)) breaks", &problems)
        return problems
    }

    private static func comparisonGivesBothFigures() -> [String] {
        var problems: [String] = []
        let days = (0..<20).map { index in
            WorkPatterns.Charts.Day(date: SelfTest.base.addingTimeInterval(Double(index) * 86_400),
                                    seconds: index < 10 ? 36_000 : index < 15 ? 7_200 : 10_800, isToday: false)
        }
        let charts = WorkPatterns.Charts(days: days, categories: [], weekdayHours: [], stretches: [])
        expect(charts.focusPerDayCompared?.recent == 10_800 && charts.focusPerDayCompared?.before == 7_200
               && charts.focusPerDayChange == 3_600, "read \(String(describing: charts.focusPerDayCompared))", &problems)
        return problems
    }

    private static func awayIsNotABreak() -> [String] {
        var problems: [String] = []
        let origins: [BreakOrigin?] = [.away, .watching, .started, .answered, nil]
        var records = [focus(november(8, 9), minutes: 60)]
        for (index, origin) in origins.enumerated() {
            records.append(SessionRecord(name: "Break", workType: .breakTime, start: november(8, 11 + index),
                                         end: november(8, 11 + index, 10), workSeconds: 0, breakOrigin: origin))
        }
        let reading = snapshot(records, now: november(9, 9))
        expect(reading.coverage.recordedBreakCount == 3 && reading.interruptions.recordedBreaksRecent == 3,
               "three breaks read as \(reading.coverage.recordedBreakCount) and \(reading.interruptions.recordedBreaksRecent)", &problems)
        let metrics = WorkPatterns.metrics(records: records, days: [sydney.startOfDay(for: november(8, 0))], calendar: sydney)
        expect(metrics.recordedBreakCount == 3, "an experiment counts \(metrics.recordedBreakCount) breaks", &problems)
        return problems
    }

    // MARK: - Words beside figures

    private static func headlineNamesTheFocusApp() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: SelfTest.base)
        func at(_ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: midnight) ?? midnight
        }
        let segments = [TimelineSegment(id: UUID(), bundleID: "a.player", appName: "Player", start: at(12), end: at(13, 30)),
                        TimelineSegment(id: UUID(), bundleID: "a.editor", appName: "Editor", start: at(13, 30), end: at(14, 30))]
        func blocks(_ spans: [DateInterval]) -> [RhythmBlock] {
            Rhythm.blocks(segments: segments, day: midnight, now: at(23), calendar: calendar, focusSpans: spans) { block in
                spans.reduce(0) { $0 + ($1.intersection(with: block)?.duration ?? 0) }
            }
        }
        let focused = blocks([DateInterval(start: at(13, 30), end: at(14, 30))])
        expect(TimeOfDayChart.headline(focused)?.hasPrefix("Most focus") == true
               && TimeOfDayChart.topApp(focused) == "Top app: Editor",
               "the headline read \(TimeOfDayChart.headline(focused) ?? "nothing"), \(TimeOfDayChart.topApp(focused) ?? "no app")", &problems)
        expect(TimeOfDayChart.topApp(blocks([])) == "Top app: Player", "with no focus the busiest app is not named", &problems)
        return problems
    }

    private static func mostMeansOverHalf() -> [String] {
        var problems: [String] = []
        func facts(_ minutes: [Double]) -> InsightRangeFacts {
            let grid = minutes.map { value -> [TimeInterval] in
                var hours = Array(repeating: TimeInterval(0), count: 24)
                hours[9] = value * 60
                return hours
            }
            return InsightRangeFacts(grid: grid, rowLabels: ["Mon", "Tue", "Wed"],
                                     rowPhrases: ["on Mondays", "on Tuesdays", "on Wednesdays"],
                                     categories: [], apps: [], goalRates: [])
        }
        expect(facts([50, 60, 50]).bestWindowPhrase == nil, "60 of 160 minutes was most of it", &problems)
        expect(facts([50, 60, 50]).strongestRow?.phrase == "on Tuesdays", "the strongest day was lost", &problems)
        expect(facts([10, 60, 10]).bestWindowPhrase == "on Tuesdays", "60 of 80 minutes was not most of it", &problems)
        return problems
    }

    // MARK: - Awards

    private static func perfectWeekPassesDaysOff() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let limit = DailyGoalItem(target: .app("com.example.video"), kind: .limit, seconds: 600)
        // Three weeks of five days on, two off, counted from the oldest day.
        let working = (0..<21).filter { $0 % 7 < 5 }.map { day($0 - 30) }
        func award(_ perfect: [Date], broken: Date? = nil, focusDays: [Date]) -> Award? {
            func result(_ met: Bool) -> [DailyGoalResult] {
                [DailyGoalResult(goalID: limit.id, target: limit.target, kind: .limit, amount: 600,
                                 counted: met ? 0 : 900, met: met)]
            }
            var results: [String: [DailyGoalResult]] = [:]
            for date in perfect { results[DailyGoalList.dayKey(date, calendar: calendar)] = result(true) }
            if let broken { results[DailyGoalList.dayKey(broken, calendar: calendar)] = result(false) }
            let days = Set(focusDays)
            return GoalDayResults.awards(results: results, items: [limit],
                                         isDayOff: { GoalDayResults.isDayOff($0, focusDays: days, calendar: calendar) },
                                         name: { _ in "Video" }, calendar: calendar).first { $0.id == "perfect-week" }
        }
        let lastTwoWeeks = Array(working.suffix(10))
        expect(award(lastTwoWeeks, focusDays: working)?.isEarned == true,
               "ten perfect working days read \(award(lastTwoWeeks, focusDays: working)?.detail ?? "nothing")", &problems)
        // A working day missed breaks the run, focused on or not.
        var missed = lastTwoWeeks
        let gone = missed.remove(at: 6)
        expect(award(missed, focusDays: working)?.isEarned == false, "a working day without its goals was passed over", &problems)
        expect(award(missed, focusDays: working.filter { $0 != gone })?.isEarned == false,
               "a working day taken off once was passed over", &problems)
        // So does a limit broken on a day off.
        expect(award(lastTwoWeeks, broken: day(5 - 30 + 7), focusDays: working)?.isEarned == false,
               "a limit broken on a day off was passed over", &problems)
        // Seven days in a row still earn it with no days off known.
        expect(award((1...7).map { day(-$0) }, focusDays: [])?.isEarned == true, "seven days in a row no longer earn it", &problems)
        return problems
    }

    private static func longestAwardIsASession() -> [String] {
        var problems: [String] = []
        for facts in [AwardFacts(), AwardFacts(longestStretch: (3_600, SelfTest.base))] {
            let award = Awards.all(from: facts, calendar: Calendar.current).first { $0.id == "longest-stretch" }
            expect(award?.title == "Longest session", "it is titled \(award?.title ?? "nothing")", &problems)
        }
        return problems
    }
}
