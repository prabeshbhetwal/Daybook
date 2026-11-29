import Foundation

/// Regression checks for cross-surface numerical alignment and UX-promise fixes.
enum CrossSurfaceAlignmentChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Stop session after still ends an unlocked session when idle pause is Never",
         longAwayCapWorksWhenIdlePauseIsNever),
        ("Activating a work app after an expired pause stays idle when automation is off",
         expiredPauseDoesNotAutoStartWhenAutomationOff),
        ("Step Away stops recording beats and browser-tab reads; breaks suppress tab reads",
         stepAwayStopsBeatsAndBreakSuppressesSiteReads),
        ("Awards and streak bars stay accurate before History is opened and during live sessions",
         awardsAndStreakBarsWorkWithoutOpeningHistory),
        ("SessionReport clips cross-midnight stretches to the day and tracks live running stretches",
         sessionReportLiveAndCrossMidnightClipped),
        ("Focus session counts and summary facts exclude non-focus categories",
         focusSessionCountsExcludeNonFocus),
        ("Perfect day requires the main daily focus goal when set",
         perfectDayRequiresDailyFocusGoal),
        ("Multi-day threads count once across periods and History Search clips cross-midnight days",
         multiDayThreadCountAndHistorySearchClipped),
    ]

    private static func longAwayCapWorksWhenIdlePauseIsNever() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        engine.store.idlePauseThreshold = FocusConstants.never
        engine.store.longAwayCap = 3_600
        engine.start(workType: .deepWork, intent: "Reading")
        clock.advance(1_200)
        let left = clock.value
        clock.advance(4_000)
        engine.transition(on: .idleObserved(seconds: 4_000))
        expect(engine.state == .idle, "session should end past longAwayCap even when idlePauseThreshold is Never, got \(engine.state)", &problems)
        guard let record = engine.archive.records.last else {
            return problems + ["expected archived record when longAwayCap fired"]
        }
        SelfTest.expectClose(record.workSeconds, 1_200, "archived work before leaving", &problems)
        SelfTest.expectClose(record.end.timeIntervalSince(left), 0, "record ends where input stopped", &problems)
        return problems
    }

    private static func expiredPauseDoesNotAutoStartWhenAutomationOff() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        engine.store.autoSessionsEnabled = false
        engine.store.activityRuleAutomationEnabled = false
        engine.store.longAwayCap = 3_600
        engine.start(workType: .deepWork, intent: "Coding")
        clock.advance(900)
        engine.transition(on: .manualPause)
        clock.advance(4_000)
        engine.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
        expect(engine.state == .idle,
               "activating a work app past longAwayCap with automation off must stay idle, got \(engine.state)", &problems)
        expect(engine.archive.records.count == 1,
               "expired session should still be archived, got \(engine.archive.records.count)", &problems)
        return problems
    }

    private static func stepAwayStopsBeatsAndBreakSuppressesSiteReads() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let w = SiteSignalWiringChecks.wired() else {
                return ["could not create isolated site-signal rig"]
            }
            defer { w.close() }
            w.r.activate(SiteSignalWiringChecks.chrome)
            w.r.run(31)
            expect(w.r.beats.count == 1, "expected initial beat before Step Away, got \(w.r.beats.count)", &problems)

            w.r.store.markAway()
            expect(!w.r.store.recordsBeats, "recordsBeats must be false during Step Away", &problems)
            // `markAway()` closes any partial pre-away beat immediately; nothing
            // further may be recorded or read while Away lasts.
            let beatsAtAwayStart = w.r.beats.count
            let readsAtAwayStart = w.fake.asked.count
            w.r.run(95)
            expect(w.r.beats.count == beatsAtAwayStart,
                   "Step Away must not record new beats, got \(w.r.beats.count) vs \(beatsAtAwayStart)", &problems)
            expect(w.fake.asked.count == readsAtAwayStart,
                   "Step Away must not poll browser tabs, got \(w.fake.asked.count) vs \(readsAtAwayStart)", &problems)

            w.r.store.endAway()
            w.r.store.startBreak(length: 300)
            let readsBeforeBreak = w.fake.asked.count
            w.r.run(65)
            expect(w.fake.asked.count == readsBeforeBreak,
                   "Take a Break must not poll browser tabs, got \(w.fake.asked.count) vs \(readsBeforeBreak)", &problems)
            return problems
        }
    }

    private static func awardsAndStreakBarsWorkWithoutOpeningHistory() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-cross-awards-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["could not create isolated preferences"]
            }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = Calendar.current
            let day = calendar.startOfDay(for: SelfTest.base)
            let clock = TestClock(day.addingTimeInterval(10 * 3_600))
            let prefs = PersistenceStore(defaults: defaults)
            prefs.streakMinimum = 25 * 60
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.cross",
                                       schedulesDwell: false, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.selftest.cross",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            // Yesterday archived session + app use, without ever opening History (`reviewVisible == false`).
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day) else {
                return ["could not build yesterday"]
            }
            archive.append(SessionRecord(name: "Yesterday", workType: .deepWork,
                                         start: yesterday.addingTimeInterval(9 * 3_600),
                                         end: yesterday.addingTimeInterval(10 * 3_600),
                                         workSeconds: 3_600))
            usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                         start: yesterday.addingTimeInterval(9 * 3_600),
                                         end: yesterday.addingTimeInterval(10 * 3_600),
                                         endReason: .appSwitch))
            // Today live running session >= streakMinimum.
            engine.start(workType: .deepWork, intent: "Live")
            clock.advance(30 * 60)

            let facts = store.awardFacts
            expect(facts.activeDays >= 1,
                   "awardFacts should report activeDays before History is opened, got \(facts.activeDays)", &problems)
            SelfTest.expectClose(facts.totalFocused, 5_400, "awardFacts.totalFocused includes yesterday and live today", &problems)

            let streakDays = store.streakDays(limit: 2)
            expect(streakDays.count == 2 && streakDays[0].met && streakDays[1].met,
                   "streakDays should mark both yesterday and live today met, got \(streakDays.map(\.met))", &problems)
            return problems
        }
    }

    private static func sessionReportLiveAndCrossMidnightClipped() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-cross-report-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["could not create isolated preferences"]
            }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = Calendar.current
            let day2 = calendar.startOfDay(for: SelfTest.base)
            guard let day1 = calendar.date(byAdding: .day, value: -1, to: day2) else {
                return ["could not build day1"]
            }
            let clock = TestClock(day2.addingTimeInterval(10 * 3_600))
            let prefs = PersistenceStore(defaults: defaults)
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.cross",
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.usage = usage

            // Cross-midnight record: 2h on day1 (22:00-24:00) + 1h on day2 (00:00-01:00) = 3h total.
            let overnight = SessionRecord(name: "Overnight", workType: .deepWork,
                                          start: day1.addingTimeInterval(22 * 3_600),
                                          end: day2.addingTimeInterval(3_600),
                                          workSeconds: 3 * 3_600)
            archive.append(overnight)
            let day2Session = store.storyDayProjection(on: day2).sessions.compactMap { entry -> DaySession? in
                if case .session(let s) = entry, s.threadID == overnight.threadID { return s }
                return nil
            }.first
            guard let day2Session else {
                return ["day2 projection missing cross-midnight session"]
            }
            let report = SessionReport.make(for: day2Session, store: store)
            SelfTest.expectClose(report.stretches.first?.worked ?? -1, 3_600,
                                 "Tuesday report stretch worked should clip to 1h, matching header", &problems)

            // Live running session: report includes the live stretch and resolves live updates.
            engine.start(workType: .deepWork, intent: "Live")
            clock.advance(600)
            guard let initialLive = store.storyDayProjection(on: day2).sessions.compactMap({ entry -> DaySession? in
                if case .session(let s) = entry, s.isRunning { return s }
                return nil
            }).first else {
                return problems + ["missing live DaySession"]
            }
            let liveReport = SessionReport.make(for: initialLive, store: store)
            expect(liveReport.stretches.count == 1,
                   "live session report should include the running stretch, got \(liveReport.stretches.count)", &problems)
            SelfTest.expectClose(liveReport.stretches.first?.worked ?? -1, 600, "live stretch worked at 10m", &problems)
            clock.advance(300)
            let updatedLive = store.liveReportSession(matching: initialLive)
            SelfTest.expectClose(updatedLive?.worked ?? -1, 900, "liveReportSession should advance to 15m", &problems)
            return problems
        }
    }

    private static func focusSessionCountsExcludeNonFocus() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-cross-nonfocus-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["could not create isolated preferences"]
            }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = Calendar.current
            let day = calendar.startOfDay(for: SelfTest.base)
            let clock = TestClock(day.addingTimeInterval(14 * 3_600))
            let prefs = PersistenceStore(defaults: defaults)
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.cross",
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            archive.append(SessionRecord(name: "Work", workType: .deepWork,
                                         start: day.addingTimeInterval(9 * 3_600),
                                         end: day.addingTimeInterval(10 * 3_600),
                                         workSeconds: 3_600))
            archive.append(SessionRecord(name: "Misc", workType: .unsorted,
                                         start: day.addingTimeInterval(11 * 3_600),
                                         end: day.addingTimeInterval(12 * 3_600),
                                         workSeconds: 3_600))
            let projection = store.storyDayProjection(on: day)
            expect(projection.focusSessionCount == 1,
                   "focusSessionCount should exclude unsorted non-focus sessions, got \(projection.focusSessionCount)", &problems)
            let unsortedOnly: [DayEntry] = projection.sessions.filter { entry in
                if case .session(let s) = entry { return !s.workType.countsAsFocus }
                return false
            }
            let facts = SessionStore.storyDaySummaryFacts(entries: unsortedOnly, apps: [])
            expect(facts.isEmpty,
                   "storyDaySummaryFacts should not claim focus facts for unsorted-only entries, got \(facts)", &problems)
            return problems
        }
    }

    private static func perfectDayRequiresDailyFocusGoal() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-cross-perfect-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["could not create isolated preferences"]
            }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: SelfTest.base)
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else {
                return ["could not build yesterday"]
            }
            let clock = TestClock(today.addingTimeInterval(10 * 3_600))
            let prefs = PersistenceStore(defaults: defaults)
            prefs.dailyGoal = 4 * 3_600
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.cross",
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.usage = usage

            let limit = DailyGoalItem(target: .app("com.example.video"), kind: .limit, seconds: 3_600)
            let key = DailyGoalList.dayKey(yesterday, calendar: calendar)
            prefs.goalResultsByDay = [key: [DailyGoalResult(goalID: limit.id, target: limit.target,
                                                            kind: limit.kind, amount: limit.seconds,
                                                            counted: 600, met: true)]]
            // Only 1h focused yesterday vs 4h dailyGoal -> NOT perfect.
            archive.append(SessionRecord(name: "Short", workType: .deepWork,
                                         start: yesterday.addingTimeInterval(9 * 3_600),
                                         end: yesterday.addingTimeInterval(10 * 3_600),
                                         workSeconds: 3_600))
            usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                         start: yesterday.addingTimeInterval(9 * 3_600),
                                         end: yesterday.addingTimeInterval(10 * 3_600),
                                         endReason: .appSwitch))
            expect(!store.wasPerfectDay(on: yesterday),
                   "a day that missed the 4h daily focus goal must not be perfect", &problems)

            // Add 3 more hours of focus + app use -> 4h total -> perfect!
            archive.append(SessionRecord(name: "Afternoon", workType: .deepWork,
                                         start: yesterday.addingTimeInterval(13 * 3_600),
                                         end: yesterday.addingTimeInterval(16 * 3_600),
                                         workSeconds: 3 * 3_600))
            usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                         start: yesterday.addingTimeInterval(13 * 3_600),
                                         end: yesterday.addingTimeInterval(16 * 3_600),
                                         endReason: .appSwitch))
            expect(store.wasPerfectDay(on: yesterday),
                   "a day meeting both the 4h daily focus goal and its goal items should be perfect", &problems)
            return problems
        }
    }

    private static func multiDayThreadCountAndHistorySearchClipped() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-cross-multiday-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["could not create isolated preferences"]
            }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = HistoryTreeBuilder.calendar(.current)
            // Pick a Monday and Tuesday in the same week.
            let monday = HistoryTreeBuilder.period(.week, containing: SelfTest.base, calendar: calendar).start
            guard let tuesday = calendar.date(byAdding: .day, value: 1, to: monday),
                  let wednesday = calendar.date(byAdding: .day, value: 2, to: monday) else {
                return ["could not build week days"]
            }
            let clock = TestClock(wednesday.addingTimeInterval(12 * 3_600))
            let prefs = PersistenceStore(defaults: defaults)
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.cross",
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.usage = usage

            // One thread crossing midnight: Mon 23:00 - Tue 02:00 (1h Mon, 2h Tue = 3h total).
            let threadID = UUID()
            archive.append(SessionRecord(name: "MidnightSprint", workType: .deepWork,
                                         start: monday.addingTimeInterval(23 * 3_600),
                                         end: tuesday.addingTimeInterval(2 * 3_600),
                                         workSeconds: 3 * 3_600, threadID: threadID))

            // 1. HistoryTree week row deduplicates threadID -> 1 session (not 2).
            let built = HistoryStats.build(sessionRecords: archive.records, usage: [], calendar: calendar)
            let byDate = HistoryTreeBuilder.index(built.days, calendar: calendar)
            let weekSpan = HistoryTreeBuilder.period(.week, containing: monday, calendar: calendar)
            let weekRow = HistoryTreeBuilder.row(HistoryPlace(level: .week, span: weekSpan),
                                                 byDate: byDate, calendar: calendar)
            expect(weekRow.sessions == 1,
                   "a single cross-midnight thread should count as 1 session in its week, got \(weekRow.sessions)", &problems)
            SelfTest.expectClose(weekRow.focused, 3 * 3_600, "week focused total", &problems)

            // 2. History Search clips per day: 1h Mon, 2h Tue; searching Tuesday finds the 2h hit.
            let allHits = store.historySearchHits(matching: HistoryFilter(query: "MidnightSprint"))
            expect(allHits.count == 2,
                   "cross-midnight session should produce 2 day-clipped hits, got \(allHits.count)", &problems)
            let tueHit = allHits.first { calendar.isDate($0.day, inSameDayAs: tuesday) }
            let monHit = allHits.first { calendar.isDate($0.day, inSameDayAs: monday) }
            SelfTest.expectClose(monHit?.worked ?? -1, 3_600, "Monday search hit worked", &problems)
            SelfTest.expectClose(tueHit?.worked ?? -1, 2 * 3_600, "Tuesday search hit worked", &problems)

            let tueQueryHits = store.historySearchHits(matching: HistoryFilter(query: "tuesday MidnightSprint"))
            expect(tueQueryHits.count == 1 && calendar.isDate(tueQueryHits[0].day, inSameDayAs: tuesday),
                   "searching 'tuesday MidnightSprint' should find Tuesday's clipped hit, got \(tueQueryHits.count)", &problems)

            // 3. Ask clips over the week do not double-count the cross-midnight record.
            store.ensureHistoryIndexUpToDate()
            let weekClips = store.askHits(matching: HistoryFilter(query: "MidnightSprint"), in: .thisWeek)
            let totalAskWorked = weekClips.reduce(0) { $0 + $1.focusWorked }
            SelfTest.expectClose(totalAskWorked, 3 * 3_600,
                                 "askHits over the week should sum to 3h without double-counting", &problems)
            return problems
        }
    }
}
