import Foundation

/// Pause-aware day clipping in `SessionDigest` / `runningThread(on:)` and
/// per-stretch detail isolation when one thread has multiple stretches on a day.
enum StretchAccountingChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A multi-day session with pauses credits each day its unpaused work in the digest and recap",
         archivedPausedSpanClipping),
        ("A running session paused overnight credits only its unpaused minutes to today",
         runningPausedSpanClipping),
        ("Opening an ended stretch on a multi-stretch thread shows only that stretch's apps",
         multiStretchDetailIsolation),
    ]

    private static func archivedPausedSpanClipping() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: SelfTest.base)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
              let start = calendar.date(byAdding: .hour, value: 16, to: yesterday),
              let pauseStart = calendar.date(byAdding: .hour, value: 17, to: yesterday),
              let pauseEnd = calendar.date(byAdding: .minute, value: 51, to: today),
              let end = calendar.date(byAdding: .minute, value: 52, to: today) else {
            return ["could not build calendar dates"]
        }
        let pause = DateInterval(start: pauseStart, end: pauseEnd)
        let worked = pauseStart.timeIntervalSince(start) + end.timeIntervalSince(pauseEnd)
        let record = SessionRecord(name: "Deep work", workType: .deepWork,
                                   start: start, end: end, workSeconds: worked,
                                   pausedSpans: [pause])

        let yesterdayRows = SessionDigest.entries(records: [record], running: nil,
                                                  now: end, day: yesterday, calendar: calendar)
            .compactMap { entry -> DaySession? in
                if case .session(let session) = entry { return session }
                return nil
            }
        let todayRows = SessionDigest.entries(records: [record], running: nil,
                                              now: end, day: today, calendar: calendar)
            .compactMap { entry -> DaySession? in
                if case .session(let session) = entry { return session }
                return nil
            }

        SelfTest.expectClose(yesterdayRows.first?.worked ?? -1, 3_600,
                             "yesterday's digest row should carry 1h, got \(yesterdayRows.first?.worked ?? -1)",
                             &problems)
        SelfTest.expectClose(todayRows.first?.worked ?? -1, 60,
                             "today's digest row should carry 1m (not a prorated share), got \(todayRows.first?.worked ?? -1)",
                             &problems)
        SelfTest.expectClose(todayRows.first?.worked ?? -1, record.workSeconds(on: today, calendar: calendar),
                             "digest and SessionRecord.workSeconds(on:) should agree", &problems)

        let recap = DayRecap(NoteDayInput(date: today, isCurrent: false, sessions: todayRows,
                                          sessionCount: 1, apps: [], focused: 60, goal: 14_400,
                                          goalCredit: 60, typicalFocused: 0, typicalStretch: 0,
                                          typicalDays: 0, longestStretch: nil, focusByPart: [:]))
        SelfTest.expectClose(recap.sessions.first?.worked ?? -1, 60,
                             "DayRecap should carry the pause-aware figure", &problems)

        // A day covered entirely by a pause contributes 0s and must not add a 0m recap row.
        guard let twoDaysAgo = calendar.date(byAdding: .day, value: -2, to: today),
              let earlierStart = calendar.date(byAdding: .hour, value: 22, to: twoDaysAgo),
              let earlierPauseStart = calendar.date(byAdding: .hour, value: 23, to: twoDaysAgo) else {
            return problems + ["could not build three-day span"]
        }
        let spanningThreeDays = SessionRecord(name: "Paused all day", workType: .deepWork,
                                              start: earlierStart, end: end,
                                              workSeconds: earlierPauseStart.timeIntervalSince(earlierStart) + 60,
                                              pausedSpans: [DateInterval(start: earlierPauseStart, end: pauseEnd)])
        let middleDayRows = SessionDigest.entries(records: [spanningThreeDays], running: nil,
                                                  now: end, day: yesterday, calendar: calendar)
            .compactMap { entry -> DaySession? in
                if case .session(let session) = entry { return session }
                return nil
            }
        SelfTest.expectClose(middleDayRows.first?.worked ?? -1, 0,
                             "a day paused from midnight to midnight carries 0s", &problems)
        let middleRecap = DayRecap(NoteDayInput(date: yesterday, isCurrent: false, sessions: middleDayRows,
                                                sessionCount: 0, apps: [], focused: 0, goal: 14_400,
                                                goalCredit: 0, typicalFocused: 0, typicalStretch: 0,
                                                typicalDays: 0, longestStretch: nil, focusByPart: [:]))
        expect(middleRecap.sessions.isEmpty,
               "DayRecap should omit sessions with 0s on that day, got \(middleRecap.sessions)", &problems)
        return problems
    }

    private static func runningPausedSpanClipping() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: SelfTest.base)
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
                  let start = calendar.date(byAdding: .hour, value: 23, to: yesterday),
                  let pauseStart = calendar.date(byAdding: .minute, value: 30, to: start),
                  let resumeAt = calendar.date(byAdding: .hour, value: 8, to: today),
                  let now = calendar.date(byAdding: .minute, value: 10, to: resumeAt) else {
                return ["could not build overnight running dates"]
            }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-stretch-run-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["could not create isolated preferences"]
            }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(start)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.longAwayCap = FocusConstants.never
            prefs.breakThreshold = FocusConstants.never
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.stretch",
                                       schedulesDwell: false, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, calendar: calendar, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.selftest.stretch",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            engine.start(workType: .deepWork, intent: "Overnight")
            clock.value = pauseStart
            engine.transition(on: .manualPause)
            clock.value = resumeAt
            engine.transition(on: .manualResume)
            clock.value = now

            let todayRunning = store.runningThread(on: today, now: now, calendar: calendar)
            SelfTest.expectClose(todayRunning?.worked ?? -1, 600,
                                 "runningThread(on: today) should count 10m today, got \(todayRunning?.worked ?? -1)",
                                 &problems)
            let yesterdayRunning = store.runningThread(on: yesterday, now: now, calendar: calendar)
            SelfTest.expectClose(yesterdayRunning?.worked ?? -1, 1_800,
                                 "runningThread(on: yesterday) should count 30m yesterday, got \(yesterdayRunning?.worked ?? -1)",
                                 &problems)

            let digestToday = SessionDigest.entries(records: [], running: store.runningThread(),
                                                    now: now, day: today, calendar: calendar)
                .compactMap { entry -> DaySession? in
                    if case .session(let session) = entry { return session }
                    return nil
                }
            SelfTest.expectClose(digestToday.first?.worked ?? -1, 600,
                                 "SessionDigest for today should match the 10m unpaused work, got \(digestToday.first?.worked ?? -1)",
                                 &problems)
            return problems
        }
    }

    private static func multiStretchDetailIsolation() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let calendar = Calendar.current
            let day = calendar.startOfDay(for: SelfTest.base)
            guard let stretchAStart = calendar.date(byAdding: .hour, value: 9, to: day),
                  let stretchAEnd = calendar.date(byAdding: .minute, value: 20, to: stretchAStart),
                  let stretchBStart = calendar.date(byAdding: .hour, value: 10, to: day),
                  let now = calendar.date(byAdding: .hour, value: 11, to: day) else {
                return ["could not build multi-stretch dates"]
            }
            let dir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let suite = "fc-selftest-stretch-detail-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["could not create isolated preferences"]
            }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(stretchBStart)
            let prefs = PersistenceStore(defaults: defaults)
            let archive = SessionArchive(directory: dir, calendar: calendar, now: { clock.value })
            let threadID = UUID()
            let ended = SessionRecord(name: "Deep work", workType: .deepWork,
                                      start: stretchAStart, end: stretchAEnd,
                                      workSeconds: 1_200, threadID: threadID)
            if let error = archive.append(ended) {
                return ["could not archive first stretch: \(error)"]
            }
            let usage = AppUsageArchive(directory: dir, calendar: calendar, now: { clock.value })
            usage.record(AppUsageSession(bundleID: "com.apple.Terminal", appName: "Terminal",
                                         start: stretchAStart, end: stretchAEnd))
            usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                         start: stretchBStart, end: now))

            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "fc.selftest.stretch",
                                       schedulesDwell: false, now: { clock.value })
            engine.start(workType: .deepWork, intent: "Deep work", threadID: threadID)
            clock.value = now
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.selftest.stretch",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            let projection = store.storyDayProjection(on: day, calendar: calendar)
            let mergedSessions = projection.sessions.compactMap { entry -> DaySession? in
                if case .session(let session) = entry { return session }
                return nil
            }
            expect(mergedSessions.count == 1 && mergedSessions[0].stretches == 2,
                   "projection.sessions should fold both stretches into one thread row", &problems)
            if let merged = mergedSessions.first, let mergedDetail = projection.sessionDetails[merged.id] {
                let mergedApps = Set(mergedDetail.apps.map(\.appName))
                expect(mergedApps == ["Terminal", "Xcode"],
                       "History's merged sessionDetails should keep both stretches' apps, got \(mergedApps)",
                       &problems)
            } else {
                problems.append("projection.sessionDetails did not contain the merged session")
            }

            let chronologySessions = projection.chronology.compactMap { item -> DaySession? in
                if case .moment(.entry(.session(let session))) = item { return session }
                return nil
            }
            guard let firstStretch = chronologySessions.first(where: { $0.id == ended.id }),
                  let runningStretch = chronologySessions.first(where: { $0.isRunning }) else {
                return problems + ["chronology did not expose both stretches separately"]
            }

            let firstDetail = store.openSessionDetail(firstStretch, in: projection)
            expect(firstDetail.apps.map(\.appName) == ["Terminal"],
                   "opening the ended stretch must only include its own apps, got \(firstDetail.apps.map(\.appName))",
                   &problems)
            SelfTest.expectClose(firstDetail.activity.coverage, 1_200,
                                 "ended stretch coverage should be 20m, got \(firstDetail.activity.coverage)",
                                 &problems)
            SelfTest.expectClose(firstDetail.activity.elapsed, 1_200,
                                 "ended stretch elapsed should be 20m, got \(firstDetail.activity.elapsed)",
                                 &problems)

            let runningDetail = store.openSessionDetail(runningStretch, in: projection)
            expect(runningDetail.apps.map(\.appName) == ["Xcode"],
                   "opening the running stretch must only include its own apps, got \(runningDetail.apps.map(\.appName))",
                   &problems)
            SelfTest.expectClose(runningDetail.activity.coverage, 3_600,
                                 "running stretch coverage should be 1h, got \(runningDetail.activity.coverage)",
                                 &problems)
            return problems
        }
    }
}
