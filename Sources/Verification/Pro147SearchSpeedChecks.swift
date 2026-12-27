import Foundation

/// Years of history stay quick, and a search reads what people type. The
/// speed checks count work done, never seconds, so a slow Mac cannot fail them.
enum Pro147SearchSpeedChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A search over three years does no work for each second of a session", searchHoldsWhileTicking),
        ("Typing in a three-year search reads each session once", typingReadsOnce),
        ("App use today leaves an earlier day's story and search as they were", finishedDaysHold),
        ("History's open day moves with the minute, not the second", historyMovesByTheMinute),
        ("Building History asks the calendar about each day once", buildAsksOncePerDay),
        ("Awards work out finished days again only when one changes", awardsKeepFinishedDays),
        ("A launch leaves a short app-use journal and the saved history alone", launchLeavesHistory),
        ("Any day's app use is found from one reading of the history", usageFoundByDay),
        ("Insights' focus quality matches a plain count of the same days", qualityMatchesPlainCount),
    ] + wordTests

    /// About three years, one session and one visit a day.
    private static let years = 1_000

    private static func useApp(_ f: AskLookupChecks.Fixture, minutesAgo: Double, seconds: TimeInterval) -> Bool {
        let start = f.clock.value.addingTimeInterval(-minutesAgo * 60)
        return f.store.usage?.record(AppUsageSession(bundleID: "com.apple.Safari", appName: "Safari", start: start,
                                                     end: start.addingTimeInterval(seconds))) ?? false
    }

    private static func searchHoldsWhileTicking() -> [String] {
        AskLookupChecks.withFixture(extraThesisDays: years) { f, problems in
            let store = f.store
            store.setReviewVisible(true)
            f.engine.start(workType: .deepWork, intent: "Running")
            store.catchUpWithEngine()
            store.setHistoryQuery("safari")
            /// All a search page asks for when it draws.
            func draw() -> Int {
                _ = store.historySearchApps()
                return store.historyJournal().count
            }
            let rows = draw()
            expect(rows > years, "the search lists \(rows) rows of \(years) days", &problems)
            expect(useApp(f, minutesAgo: 5, seconds: 50), "app use was not saved", &problems)
            store.updateTimeDrivenFigures()
            _ = draw()
            let index = store.historySearchIndexBuildCount, text = store.historySearchTextBuildCount
            let apps = store.historySearchAppReadCount, matches = store.historySearchMatchCount
            for second in 1...120 {
                f.clock.advance(1)
                if second % 60 == 0 { expect(useApp(f, minutesAgo: 1, seconds: 50), "app use was not saved", &problems) }
                store.updateTimeDrivenFigures()
                expect(draw() == rows, "second \(second) lists other rows", &problems)
            }
            expect(store.historySearchIndexBuildCount == index, "sessions were gathered again "
                   + "\(store.historySearchIndexBuildCount - index) times in two minutes", &problems)
            expect(store.historySearchTextBuildCount == text, "words were read again "
                   + "\(store.historySearchTextBuildCount - text) times in two minutes", &problems)
            expect(store.historySearchAppReadCount == apps, "apps were read again "
                   + "\(store.historySearchAppReadCount - apps) times in two minutes", &problems)
            // Two new minutes and two saved visits may each ask for the list again.
            expect(store.historySearchMatchCount - matches <= 5, "the search ran "
                   + "\(store.historySearchMatchCount - matches) times in two minutes", &problems)
        }
    }

    private static func typingReadsOnce() -> [String] {
        AskLookupChecks.withFixture(extraThesisDays: years) { f, problems in
            let store = f.store
            let sessions = years + 3
            // No session holds "zq", so each one's apps are read too.
            store.setHistoryQuery("z")
            expect(store.historyJournal().isEmpty, "\"z\" was found", &problems)
            expect(store.historySearchIndexBuildCount == 1 && store.historySearchTextBuildCount == sessions
                   && store.historySearchAppReadCount == sessions,
                   "the first letter gathered \(store.historySearchIndexBuildCount) times and read "
                   + "\(store.historySearchTextBuildCount) texts and \(store.historySearchAppReadCount) apps", &problems)
            var found: [String: Int] = [:]
            for text in ["zq", "", "t", "th", "the", "thes", "thesi", "thesis", "thesis s", "thesis safari", "parser"] {
                store.setHistoryQuery(text)
                found[text] = store.historySearchHits(limit: .max).count
                _ = store.historyJournal()
            }
            expect(found["thesis"] == years + 2 && found["thesis safari"] == years && found["parser"] == 1
                   && found["zq"] == 0 && found[""] == 0, "the searches found \(found)", &problems)
            expect(store.historySearchIndexBuildCount == 1 && store.historySearchTextBuildCount == sessions
                   && store.historySearchAppReadCount == sessions,
                   "more letters gathered \(store.historySearchIndexBuildCount) times and read "
                   + "\(store.historySearchTextBuildCount) texts and \(store.historySearchAppReadCount) apps", &problems)
            // A change to the record is seen at once.
            let start = f.clock.value.addingTimeInterval(-7_200)
            expect(f.engine.archive.append(SessionRecord(name: "Parser", workType: .deepWork, start: start,
                                                         end: start.addingTimeInterval(1_800), workSeconds: 1_800)) == nil,
                   "the new session was not saved", &problems)
            expect(store.historySearchHits(limit: .max).count == 2, "a new session is not found", &problems)
        }
    }

    private static func finishedDaysHold() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let store = f.store
            let monday = f.calendar.date(byAdding: .day, value: -2, to: f.clock.value)!
            _ = store.storyDayProjection(on: monday)
            let held = store.storyProjectionCache.count
            expect(held > 0, "a finished day's story was not kept", &problems)
            expect(useApp(f, minutesAgo: 30, seconds: 600), "today's app use was not saved", &problems)
            _ = store.storyDayProjection(on: monday)
            expect(store.storyProjectionCache.count == held, "app use today built an earlier day's story again", &problems)

            // Use that reaches back into the day is not missed.
            let before = store.storyDayProjection(on: monday).tracked
            let start = f.calendar.date(bySettingHour: 12, minute: 0, second: 0, of: monday)!
            expect(store.usage?.record(AppUsageSession(bundleID: "com.apple.Notes", appName: "Notes", start: start,
                                                       end: start.addingTimeInterval(600))) == true,
                   "the earlier app use was not saved", &problems)
            let after = store.storyDayProjection(on: monday).tracked
            SelfTest.expectClose(after - before, 600, "the earlier day's app time", &problems)
        }
    }

    private static func historyMovesByTheMinute() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let store = f.store
            store.setReviewVisible(true)
            f.engine.start(workType: .deepWork, intent: "Running")
            store.catchUpWithEngine()
            store.updateTimeDrivenFigures()
            // 9:13:20 to 9:13:50.
            let still = store.reviewReadModelGeneration
            for _ in 0..<30 {
                f.clock.advance(1)
                store.updateTimeDrivenFigures()
            }
            expect(store.reviewReadModelGeneration == still,
                   "thirty seconds published History \(store.reviewReadModelGeneration - still) times", &problems)
            f.clock.advance(15)
            store.updateTimeDrivenFigures()
            expect(store.reviewReadModelGeneration > still, "a new minute did not move History", &problems)
        }
    }

    private static func buildAsksOncePerDay() -> [String] {
        var problems: [String] = []
        let calendar = SelfTest.gregorian
        let days = 1_095, visits = 12
        let today = calendar.startOfDay(for: SelfTest.base)
        var usage: [AppUsageSession] = []
        var records: [SessionRecord] = []
        for back in stride(from: days, to: 0, by: -1) {
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0,
                                     of: calendar.date(byAdding: .day, value: -back, to: today)!)!
            for visit in 0..<visits {
                let start = noon.addingTimeInterval(Double(visit) * 600)
                usage.append(AppUsageSession(bundleID: "app.\(visit % 3)", appName: "App", start: start,
                                             end: start.addingTimeInterval(300)))
            }
            records.append(SessionRecord(name: "Work", workType: .deepWork, start: noon,
                                         end: noon.addingTimeInterval(3_600), workSeconds: 3_600))
        }
        // One visit over a midnight belongs to both days.
        let midnight = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -20, to: today)!)
        usage.append(AppUsageSession(bundleID: "app.late", appName: "Late", start: midnight.addingTimeInterval(-600),
                                     end: midnight.addingTimeInterval(900)))
        let built = HistoryStats.build(sessionRecords: records, usage: usage, calendar: calendar)
        expect(built.days.count == days, "\(built.days.count) days came from \(days)", &problems)
        expect(built.calendarLookups <= days * 2 + 10,
               "the calendar was asked \(built.calendarLookups) times about \(days) days", &problems)
        for day in built.days {
            let bounds = SessionRecord.dayBounds(day.date, calendar: calendar)!
            var tracked: TimeInterval = Double(visits) * 300
            if bounds.end == midnight { tracked += 600 }
            if bounds.start == midnight { tracked += 900 }
            if abs(day.tracked - tracked) > 0.01 || abs(day.focused - 3_600) > 0.01 || day.sessions != 1 {
                problems.append("\(day.date) holds \(day.tracked) s of apps, \(day.focused) s of focus "
                                + "and \(day.sessions) sessions, not \(tracked), 3600 and 1")
                break
            }
        }
        return problems
    }

    private static func awardsKeepFinishedDays() -> [String] {
        AskLookupChecks.withFixture(extraThesisDays: years) { f, problems in
            let store = f.store
            let first = store.awardFacts
            SelfTest.expectClose(first.totalFocused, Double(years) * 60 + 16_200, "all focus on record", &problems)
            SelfTest.expectClose(first.longestStretch?.seconds ?? 0, 7_200, "the longest session", &problems)
            expect(store.awardPastComputeCount == 1, "finished days were worked out \(store.awardPastComputeCount) times", &problems)

            expect(useApp(f, minutesAgo: 30, seconds: 600), "today's app use was not saved", &problems)
            let second = store.awardFacts
            expect(second.activeDays == first.activeDays + 1, "today's app use took active days from "
                   + "\(first.activeDays) to \(second.activeDays)", &problems)
            expect(store.awardPastComputeCount == 1, "app use today worked out the finished days again", &problems)

            let yesterday = f.calendar.date(byAdding: .day, value: -1, to: f.calendar.startOfDay(for: f.clock.value))!
            let start = f.calendar.date(bySettingHour: 9, minute: 0, second: 0, of: yesterday)!
            expect(f.engine.archive.append(SessionRecord(name: "Late entry", workType: .deepWork, start: start,
                                                         end: start.addingTimeInterval(10_800), workSeconds: 10_800)) == nil,
                   "the late session was not saved", &problems)
            let third = store.awardFacts
            SelfTest.expectClose(third.totalFocused - second.totalFocused, 10_800, "a session added to yesterday", &problems)
            SelfTest.expectClose(third.longestStretch?.seconds ?? 0, 10_800, "the new longest session", &problems)
            expect(store.awardPastComputeCount == 2, "a new session worked out the finished days "
                   + "\(store.awardPastComputeCount - 1) times", &problems)
        }
    }

    private static func launchLeavesHistory() -> [String] {
        var problems: [String] = []
        let base = SelfTest.base
        let directory = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        func visit(_ minutesAgo: Double) -> AppUsageSession {
            let start = base.addingTimeInterval(-minutesAgo * 60)
            return AppUsageSession(bundleID: "com.example.editor", appName: "Editor", start: start,
                                   end: start.addingTimeInterval(120))
        }
        let snapshot = directory.appendingPathComponent("app-usage.json")
        let envelope = SelfTest.UsageEnvelopeFixture(
            metadata: AppUsageMetadata(accurateFrom: base.addingTimeInterval(-86_400)),
            sessions: (0..<50).map { visit(600 - Double($0) * 5) })
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(envelope).write(to: snapshot)
        } catch { return ["could not write the fixture: \(error)"] }
        let running = AppUsageArchive(directory: directory, now: { base })
        for minutes in [30.0, 20, 10] { expect(running.record(visit(minutes)), "a visit was not saved", &problems) }
        let saved = try? Data(contentsOf: snapshot)
        for launch in 1...2 {
            let archive = AppUsageArchive(directory: directory, now: { base })
            expect(archive.sessions == running.sessions && archive.sessions.count == 53,
                   "launch \(launch) reads \(archive.sessions.count) visits, not 53", &problems)
            expect((try? Data(contentsOf: snapshot)) == saved, "launch \(launch) rewrote the whole history", &problems)
        }
        return problems
    }

    private static func usageFoundByDay() -> [String] {
        AskLookupChecks.withFixture(extraThesisDays: 60) { f, problems in
            guard let usage = f.store.usage else { problems.append("no app use"); return }
            let today = f.calendar.startOfDay(for: f.clock.value)
            func add(_ from: Date, _ to: Date) {
                expect(usage.record(AppUsageSession(bundleID: "com.apple.Notes", appName: "Notes", start: from, end: to)),
                       "a visit was not saved", &problems)
            }
            // Saved out of order, one of them two days long.
            let back = { (days: Int) in f.calendar.date(byAdding: .day, value: -days, to: today)! }
            add(back(50).addingTimeInterval(3_600), back(48).addingTimeInterval(3_600))
            add(back(70).addingTimeInterval(7_200), back(70).addingTimeInterval(9_000))
            let snapshot = AppUsageSnapshot(archive: usage)
            for days in 0..<110 {
                let day = back(days)
                let bounds = SessionRecord.dayBounds(day, calendar: f.calendar)!
                let plain = usage.sessions.filter { $0.end > bounds.start && $0.start < bounds.end }
                let found = snapshot.sessions(touching: day, calendar: f.calendar)
                expect(found == plain, "\(days) days back finds \(found.count) visits, not \(plain.count)", &problems)
            }
            expect(snapshot.spanIndexBuildCount == 1, "110 days read the history "
                   + "\(snapshot.spanIndexBuildCount) times", &problems)
        }
    }

    private static func qualityMatchesPlainCount() -> [String] {
        AskDataFixture.with { f, problems in
            guard let usage = f.store.usage else { problems.append("no app use"); return }
            // Some use outside every session, and some half in one.
            for (back, hour, minutes) in [(3, 12, 45.0), (2, 13, 90), (1, 7, 90)] {
                let start = f.moment(back, hour, 30)
                expect(usage.record(AppUsageSession(bundleID: "com.apple.Notes", appName: "Notes", start: start,
                                                    end: start.addingTimeInterval(minutes * 60))),
                       "a visit was not saved", &problems)
            }
            let snapshot = AppUsageSnapshot(archive: usage)
            let stats = DashboardStats(sessions: f.engine.archive, usage: usage, usageSnapshot: snapshot,
                                       calendar: f.calendar, now: { f.clock.value })
            let days = (1...5).map { f.moment($0, 12) }
            let from = f.moment(5, 0), to = f.moment(0, 0)
            let visits = usage.sessions.filter { $0.end > from && $0.start < to }
            let focus = f.engine.archive.records.filter { $0.workType.countsAsFocus && $0.end > from && $0.start < to }
            let tracked = visits.reduce(0) { $0 + $1.seconds }
            var inside: TimeInterval = 0
            for visit in visits {
                for record in focus {
                    inside += max(0, min(visit.end, record.end).timeIntervalSince(max(visit.start, record.start)))
                }
            }
            let quality = stats.focusQuality(for: days)
            expect(tracked > inside && inside > 0, "the days hold \(inside) s of \(tracked) s in sessions", &problems)
            expect(abs(quality.insideSessionShare - inside / tracked) < 0.000_1,
                   "the share in sessions is \(quality.insideSessionShare), not \(inside / tracked)", &problems)
            expect(quality.sessionCount == Set(focus.map(\.threadID)).count,
                   "\(quality.sessionCount) sessions, not \(Set(focus.map(\.threadID)).count)", &problems)
            expect(snapshot.spanIndexBuildCount == 1, "five days read the history "
                   + "\(snapshot.spanIndexBuildCount) times", &problems)
        }
    }
}
