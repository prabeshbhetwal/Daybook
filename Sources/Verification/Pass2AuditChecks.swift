import Foundation

/// Regression checks for Pass 2 diff, Core state-machine, DST, cache, and cross-surface fixes.
enum Pass2AuditChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("SessionReport carries live note by activeRecordID, non-focus live work, and latest running stretch",
         sessionReportLiveNoteIdAndMultiStretch),
        ("Cross-midnight live session streak agrees between store.streak and streakDays",
         crossMidnightStreakMatchesStreakDays),
        ("Long-away cap clamps above banked pauses, restore keeps earlier away, and stop holds second absence",
         longAwayCapClampsAndRestoreKeepsEarlierAway),
        ("Rhythm.blocks ends at next midnight on midnight-skipping DST days",
         rhythmBlocksDoNotSpillPastMidnightDST),
        ("History Search emits stable continuation hit IDs and nil focusWorked for paused-only days",
         historySearchContinuationStabilityAndZeroWorkPausedDay),
        ("Ask dayEvents includes active timed breaks and askFirstStart ignores non-focus sessions",
         askDayEventsIncludesActiveBreakAndFirstStartExcludesNonFocus),
        ("threadElapsed clips to today across midnight and sessionsToday skips 0s overnight paused stretches",
         threadElapsedClipsAtMidnightAndSessionsTodaySkipsOvernightZero),
        ("yesterdayWasPerfect cache invalidates on archive/agent changes and SplitOffer is honest for non-focus",
         yesterdayPerfectCacheAndSplitOfferHonesty),
    ]

    private static func sessionReportLiveNoteIdAndMultiStretch() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-p2-report-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = Calendar.current
            let day = calendar.startOfDay(for: SelfTest.base)
            let clock = TestClock(day.addingTimeInterval(11 * 3_600))
            let prefs = PersistenceStore(defaults: defaults)
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.p2",
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            // Disjoint multi-stretch thread: A (9-10), B (10-10:30), A live (10:30-11:00).
            let threadA = UUID()
            archive.append(SessionRecord(name: "Alpha", workType: .deepWork,
                                         start: day.addingTimeInterval(9 * 3_600),
                                         end: day.addingTimeInterval(10 * 3_600),
                                         workSeconds: 3_600, threadID: threadA))
            archive.append(SessionRecord(name: "Beta", workType: .admin,
                                         start: day.addingTimeInterval(10 * 3_600),
                                         end: day.addingTimeInterval(10 * 3_600 + 1_800),
                                         workSeconds: 1_800))
            clock.value = day.addingTimeInterval(10 * 3_600 + 1_800)
            engine.start(workType: .deepWork, intent: "Alpha", threadID: threadA)
            clock.advance(1_800)
            let liveRecordID = engine.activeRecordID
            store.beginNoteEditing(for: liveRecordID)
            store.setNoteDraft("Live stretch note", for: liveRecordID)
            _ = store.saveNote(for: liveRecordID)

            guard let liveCard = store.storyDayProjection(on: day).sessions.compactMap({ entry -> DaySession? in
                if case .session(let s) = entry, s.isRunning { return s }
                return nil
            }).first else {
                return ["missing live DaySession"]
            }
            let resolved = store.liveReportSession(matching: liveCard)
            expect(resolved?.isRunning == true,
                   "liveReportSession must resolve to the running stretch, not morning stretch", &problems)
            let report1 = SessionReport.make(for: liveCard, store: store)
            let report2 = SessionReport.make(for: liveCard, store: store)
            let liveStretch1 = report1.stretches.first { $0.id == liveRecordID }
            let liveStretch2 = report2.stretches.first { $0.id == liveRecordID }
            expect(liveStretch1 != nil && liveStretch1?.id == liveStretch2?.id,
                   "live stretch must use stable activeRecordID", &problems)
            expect(liveStretch1?.note == "Live stretch note",
                   "live stretch note should load via activeRecordID, got \(String(describing: liveStretch1?.note))", &problems)

            // Non-focus (.unsorted) live session still reports real worked duration in SessionReport.
            _ = engine.stop()
            engine.start(workType: .unsorted, intent: "Auto")
            clock.advance(900)
            if let unsortedLive = store.storyDayProjection(on: day).sessions.compactMap({ entry -> DaySession? in
                if case .session(let s) = entry, s.isRunning { return s }
                return nil
            }).first {
                let unsortedReport = SessionReport.make(for: unsortedLive, store: store)
                SelfTest.expectClose(unsortedReport.stretches.first?.worked ?? -1, 900,
                                     "non-focus live stretch should show 15m in report", &problems)
            } else {
                problems.append("missing live unsorted session")
            }
            return problems
        }
    }

    private static func crossMidnightStreakMatchesStreakDays() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-p2-streak-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: SelfTest.base)
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else {
                return ["could not build yesterday"]
            }
            let clock = TestClock(yesterday.addingTimeInterval(23 * 3_600))
            let prefs = PersistenceStore(defaults: defaults)
            prefs.streakMinimum = 25 * 60
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.p2",
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            engine.start(workType: .deepWork, intent: "Late")
            clock.value = today.addingTimeInterval(30 * 60) // 60m yesterday + 30m today
            store.refresh()
            let dots = store.streakDays(limit: 2)
            expect(dots.count == 2 && dots[0].met && dots[1].met,
                   "streakDays should mark yesterday and today met", &problems)
            expect(store.streak == 2,
                   "store.streak should agree with streakDays across midnight (expected 2, got \(store.streak))", &problems)
            return problems
        }
    }

    private static func longAwayCapClampsAndRestoreKeepsEarlierAway() -> [String] {
        var problems: [String] = []
        // (a) idleObserved >= longAwayCap with banked pause does not double-subtract the pause.
        do {
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            engine.store.idlePauseThreshold = FocusConstants.never
            engine.store.longAwayCap = 3_600
            engine.start(workType: .deepWork, intent: "Paused")
            clock.advance(1_200)
            engine.transition(on: .manualPause)
            clock.advance(900)
            engine.transition(on: .manualResume)
            clock.advance(2_700) // total 3600s since last key before pause (if idle clock ran across pause)
            engine.transition(on: .idleObserved(seconds: 3_600))
            expect(engine.state == .idle, "session should end past longAwayCap", &problems)
            SelfTest.expectClose(engine.archive.records.last?.workSeconds ?? -1, 1_200,
                                 "banked pause must not be double-subtracted when clamping leftAt", &problems)
        }
        // (b) restore(.paused) with awayStart < pauseStart and awayAtLaunch == false keeps earlier awayStart.
        do {
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            let start = clock.value
            engine.start(workType: .deepWork, intent: "Locked")
            clock.advance(1_200)
            let lockAt = clock.value
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(900)
            let pauseAt = start.addingTimeInterval(1_800) // 10m after lockAt
            var snap = engine.snapshot()
            snap.kind = .paused
            snap.pauseReason = "idle"
            snap.pauseStart = pauseAt
            snap.awayStart = lockAt
            snap.savedAt = clock.value
            clock.advance(300)
            engine.restore(from: snap, awayAtLaunch: false)
            SelfTest.expectClose(engine.elapsed, 1_200,
                                 "restoring paused with earlier awayStart must not credit locked time", &problems)
        }
        // (c) stop() while awaitingUserDecision with open second absence past cap holds at second absence start.
        do {
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            engine.store.longAwayCap = 3_600
            let start = clock.value
            engine.start(workType: .deepWork, intent: "Awaiting")
            clock.advance(1_200)
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(1_800)
            engine.transition(on: .awayEnded) // now awaitingUserDecision
            clock.advance(600)
            let secondLock = clock.value
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(5_000) // past cap, never unlocked
            _ = engine.stop()
            guard let rec = engine.archive.records.first(where: { $0.start == start }) else {
                return problems + ["stop() while awaiting with long second absence did not archive record"]
            }
            SelfTest.expectClose(rec.end.timeIntervalSince(secondLock), 0,
                                 "record should end where the second absence began", &problems)
        }
        return problems
    }

    private static func rhythmBlocksDoNotSpillPastMidnightDST() -> [String] {
        var problems: [String] = []
        var cal = Calendar(identifier: .gregorian)
        guard let havana = TimeZone(identifier: "America/Havana") else {
            return ["America/Havana timezone unavailable"]
        }
        cal.timeZone = havana
        // 2026-03-08 skips midnight (00:00 -> 01:00) in America/Havana.
        guard let dstDay = cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)),
              let nextDay = cal.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 0)) else {
            return ["could not construct DST date"]
        }
        let blocks = Rhythm.blocks(segments: [], day: dstDay, now: dstDay, calendar: cal) { _ in 0 }
        guard let last = blocks.last else { return ["no rhythm blocks built"] }
        SelfTest.expectClose(last.end.timeIntervalSince(nextDay), 0,
                             "last rhythm block on midnight-skipping DST day must end at 00:00 next day", &problems)
        return problems
    }

    private static func historySearchContinuationStabilityAndZeroWorkPausedDay() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-p2-search-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = HistoryTreeBuilder.calendar(.current)
            let day2 = calendar.startOfDay(for: SelfTest.base)
            guard let day1 = calendar.date(byAdding: .day, value: -1, to: day2) else {
                return ["could not build day1"]
            }
            let clock = TestClock(day2.addingTimeInterval(12 * 3_600))
            let prefs = PersistenceStore(defaults: defaults)
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.p2",
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.usage = usage

            // Record spans day1 23:00 -> day2 01:00, paused completely on day2 (00:00-01:00).
            archive.append(SessionRecord(name: "StableCross", workType: .deepWork,
                                         start: day1.addingTimeInterval(23 * 3_600),
                                         end: day2.addingTimeInterval(3_600),
                                         workSeconds: 3_600,
                                         pausedSpans: [DateInterval(start: day2, end: day2.addingTimeInterval(3_600))]))
            let first = store.historySearchHits(matching: HistoryFilter(), listingAll: true)
            let second = store.historySearchHits(matching: HistoryFilter(), listingAll: true)
            expect(first == second, "historySearchHits must be Equatable-stable across repeated calls", &problems)
            let day2Hit = first.first { calendar.isDate($0.day, inSameDayAs: day2) }
            expect(day2Hit?.focusWorked == nil,
                   "paused-only continuation day must have nil focusWorked, got \(String(describing: day2Hit?.focusWorked))", &problems)
            return problems
        }
    }

    private static func askDayEventsIncludesActiveBreakAndFirstStartExcludesNonFocus() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-p2-ask-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = HistoryTreeBuilder.calendar(.current)
            let day = calendar.startOfDay(for: SelfTest.base)
            let clock = TestClock(day.addingTimeInterval(11 * 3_600))
            let prefs = PersistenceStore(defaults: defaults)
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.p2",
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.usage = usage

            // Unsorted non-focus session at 08:00, real focus session at 10:00.
            archive.append(SessionRecord(name: "Misc", workType: .unsorted,
                                         start: day.addingTimeInterval(8 * 3_600),
                                         end: day.addingTimeInterval(8 * 3_600 + 1_800),
                                         workSeconds: 1_800))
            archive.append(SessionRecord(name: "Deep", workType: .deepWork,
                                         start: day.addingTimeInterval(10 * 3_600),
                                         end: day.addingTimeInterval(10 * 3_600 + 1_800),
                                         workSeconds: 1_800))
            // Active timed break at 11:00.
            store.startBreak(length: 600)
            clock.advance(120)
            let eventsText = store.askLookup(.dayEvents(.today))
            expect(eventsText.contains("break") && eventsText.contains("so far"),
                   "dayEvents should include an active timed break, got: \(eventsText)", &problems)
            let totalsText = store.askLookup(.focusTotals(.today, words: nil))
            expect(totalsText.contains("10:00") && !totalsText.contains("8:00"),
                   "firstStart should ignore non-focus unsorted session, got: \(totalsText)", &problems)
            return problems
        }
    }

    private static func threadElapsedClipsAtMidnightAndSessionsTodaySkipsOvernightZero() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-p2-midnight-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: SelfTest.base)
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else {
                return ["could not build yesterday"]
            }
            let clock = TestClock(yesterday.addingTimeInterval(23 * 3_600))
            let prefs = PersistenceStore(defaults: defaults)
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.p2",
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            engine.start(workType: .deepWork, intent: "Night")
            clock.value = today.addingTimeInterval(20 * 60) // 1h yesterday + 20m today
            store.refresh()
            SelfTest.expectClose(store.threadElapsed, 20 * 60,
                                 "threadElapsed must clip running stretch to today (20m, not 1h 20m)", &problems)

            // Overnight session paused before midnight -> 0s today -> sessionsToday == 0.
            _ = engine.stop()
            let clock2 = TestClock(yesterday.addingTimeInterval(23 * 3_600))
            let archive2 = SessionArchive(directory: SelfTest.scratchDirectory(), calendar: calendar, now: { clock2.value })
            let engine2 = SessionEngine(store: prefs, archive: archive2, ownBundleID: "fc.selftest.p2",
                                        schedulesDwell: false, now: { clock2.value })
            engine2.start(workType: .deepWork, intent: "PausedOvernight")
            clock2.advance(1_800) // 23:30
            engine2.transition(on: .manualPause)
            clock2.value = today.addingTimeInterval(1_800) // 00:30, paused all of today
            expect(engine2.sessionsToday == 0,
                   "overnight session paused before midnight with 0s today must not count in sessionsToday, got \(engine2.sessionsToday)", &problems)
            return problems
        }
    }

    private static func yesterdayPerfectCacheAndSplitOfferHonesty() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-p2-cache-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: SelfTest.base)
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else {
                return ["could not build yesterday"]
            }
            let clock = TestClock(today.addingTimeInterval(10 * 3_600))
            let prefs = PersistenceStore(defaults: defaults)
            prefs.dailyGoal = 2 * 3_600
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.p2",
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.usage = usage

            let limit = DailyGoalItem(target: .app("com.example.video"), kind: .limit, seconds: 3_600)
            let key = DailyGoalList.dayKey(yesterday, calendar: calendar)
            prefs.goalResultsByDay = [key: [DailyGoalResult(goalID: limit.id, target: limit.target,
                                                            kind: limit.kind, amount: limit.seconds,
                                                            counted: 0, met: true)]]
            // Populate cache with false (0h focused vs 2h dailyGoal).
            expect(!store.yesterdayWasPerfect, "should start false before yesterday focus", &problems)
            // Add 2h focus + app use on yesterday -> cache must invalidate immediately without manual nil.
            archive.append(SessionRecord(name: "Added", workType: .deepWork,
                                         start: yesterday.addingTimeInterval(9 * 3_600),
                                         end: yesterday.addingTimeInterval(11 * 3_600),
                                         workSeconds: 2 * 3_600))
            usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                         start: yesterday.addingTimeInterval(9 * 3_600),
                                         end: yesterday.addingTimeInterval(11 * 3_600),
                                         endReason: .appSwitch))
            expect(store.yesterdayWasPerfect,
                   "yesterdayWasPerfect cache must invalidate when yesterday's archive/usage changes", &problems)

            // SplitOffer sentence must not claim focus totals stay the same for non-focus categories.
            let nonFocusOffer = SplitOffer(recordID: UUID(), at: clock.value,
                                           choice: .chosen(.unsorted, .builtIn),
                                           purpose: .media, topApp: nil)
            expect(!nonFocusOffer.sentence.contains("stay the same"),
                   "SplitOffer for Unsorted must not claim totals stay the same: \(nonFocusOffer.sentence)", &problems)
            return problems
        }
    }
}
