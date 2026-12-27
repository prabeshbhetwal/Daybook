import Foundation

/// A search asks when work happened, follows the record while History is open,
/// and reads the record before the first letter is typed. Work is counted,
/// never timed. "Now" is Wednesday 15 November 2023, 9:13am
/// (`AskLookupChecks.withFixture`).
enum Pro147SearchReviewChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("An hour a session was paused all through does not find it", pausedHourIsNotWork),
        ("A typed month is read again when a session with its name arrives", typedTextFollowsTheRecord),
        ("Opening History reads the record for search a few sessions at a time", recordIsReadAhead),
        ("New app use has only the days it reached searched again", onlyChangedDaysAreSearched),
    ]

    private typealias Fixture = AskLookupChecks.Fixture

    /// A time of day, `back` days before today.
    private static func moment(_ f: Fixture, _ back: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        let day = f.calendar.date(byAdding: .day, value: -back, to: f.calendar.startOfDay(for: f.clock.value))!
        return f.calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

    private static func use(_ f: Fixture, from start: Date, minutes: Double) -> Bool {
        f.store.usage?.record(AppUsageSession(bundleID: "com.apple.Safari", appName: "Safari", start: start,
                                              end: start.addingTimeInterval(minutes * 60))) ?? false
    }

    private static func pausedHourIsNotWork() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let store = f.store
            // 8:30 to 10:30 with 8:50 to 10:05 paused; the older kind of record has no times for its pause.
            for (name, back, pauses) in [("Split", 3, [DateInterval(start: moment(f, 3, 8, 50), end: moment(f, 3, 10, 5))]),
                                         ("Older", 4, nil)] as [(String, Int, [DateInterval]?)] {
                let record = SessionRecord(name: name, workType: .deepWork, start: moment(f, back, 8, 30),
                                           end: moment(f, back, 10, 30), workSeconds: 2_700, pausedSpans: pauses)
                expect(f.engine.archive.append(record) == nil, "\(name) was not saved", &problems)
            }
            func finds(_ text: String) -> Set<String> {
                store.setHistoryQuery(text)
                return Set(store.historySearchHits(limit: .max).map(\.name)).intersection(["Split", "Older"])
            }
            for (text, want) in [("8am", ["Split", "Older"]), ("9am", ["Older"]), ("10am", ["Split", "Older"])] {
                let got = finds(text)
                expect(got == Set(want), "\"\(text)\" finds \(got.sorted()), not \(want.sorted())", &problems)
            }

            // The session running now, paused from 10:50 to 12:05.
            // Longer than the pause, so it does not end the stretch.
            f.engine.store.longAwayCap = 4 * 3_600
            f.engine.start(workType: .deepWork, intent: "Quartz")
            store.catchUpWithEngine()
            f.clock.advance(moment(f, 0, 10, 50).timeIntervalSince(f.clock.value))
            store.togglePause()
            store.catchUpWithEngine()
            f.clock.advance(75 * 60)
            store.togglePause()
            store.catchUpWithEngine()
            f.clock.advance(300)
            for (text, want) in [("10am", true), ("11am", false), ("12pm", true)] {
                store.setHistoryQuery(text)
                expect(store.runningSessionMatchesSearch == want,
                       "the running session \(want ? "does not match" : "matches") \"\(text)\"", &problems)
            }
        }
    }

    private static func typedTextFollowsTheRecord() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let store = f.store
            store.setReviewVisible(true)
            store.setHistoryQuery("October")
            expect(!store.historyParsedSearch.isName && store.historySearchHits(limit: .max).map(\.name) == ["Thesis"],
                   "October is not the month to begin with", &problems)
            let start = moment(f, 3, 9)
            expect(f.engine.archive.append(SessionRecord(name: "October", workType: .deepWork, start: start,
                                                         end: start.addingTimeInterval(600), workSeconds: 600)) == nil,
                   "the session was not saved", &problems)
            store.updateTimeDrivenFigures()
            expect(store.historyParsedSearch.isName, "the text is still read as it was before the session came", &problems)
            // As words it lists the session of that name, and the month's sessions still.
            let names = store.historySearchHits(limit: .max).map(\.name)
            expect(names == ["October", "Thesis"], "October lists \(names)", &problems)
        }
    }

    private static func recordIsReadAhead() -> [String] {
        AskLookupChecks.withFixture(extraThesisDays: 100) { f, problems in
            let store = f.store
            var next: Int? = 0
            var slices = 0
            while let index = next, slices < 100 {
                let before = store.historySearchTextBuildCount
                next = store.warmHistorySearchSlice(from: index)
                slices += 1
                let read = store.historySearchTextBuildCount - before
                expect(read <= SessionStore.historySearchWarmSlice, "one slice read \(read) sessions", &problems)
            }
            expect(next == nil && store.historySearchTextBuildCount == 103,
                   "\(slices) slices read \(store.historySearchTextBuildCount) sessions of 103", &problems)
            let index = store.historySearchIndexBuildCount, text = store.historySearchTextBuildCount
            let apps = store.historySearchAppReadCount
            store.setHistoryQuery("zq")
            expect(store.historyJournal().isEmpty, "\"zq\" was found", &problems)
            expect(store.historySearchIndexBuildCount == index && store.historySearchTextBuildCount == text
                   && store.historySearchAppReadCount == apps, "the first search read the record again", &problems)
        }
        + AskLookupChecks.withFixture { f, problems in
            // Opening History begins it, with nothing typed.
            let store = f.store
            store.setReviewVisible(true)
            let isRead = InstalledAppCatalog.turnRunLoop(until: { store.historySearchTextBuildCount == 3 }, timeout: 10)
            expect(isRead, "opening History read \(store.historySearchTextBuildCount) sessions of 3", &problems)
        }
    }

    private static func onlyChangedDaysAreSearched() -> [String] {
        AskLookupChecks.withFixture(extraThesisDays: 300) { f, problems in
            let store = f.store
            let early = moment(f, 0, 8)
            expect(f.engine.archive.append(SessionRecord(name: "Early", workType: .deepWork, start: early,
                                                         end: early.addingTimeInterval(3_600), workSeconds: 3_600)) == nil,
                   "today's session was not saved", &problems)
            store.setHistoryQuery("safari")
            func total() -> TimeInterval { store.historySearchApps().reduce(0) { $0 + $1.total } }
            let before = total()
            let listed = store.historySearchMatches().count
            expect(listed == 301, "Safari was in \(listed) sessions, not 301", &problems)

            // Today first, then Monday, two days back, which also has today and yesterday read again.
            for (visit, sessions, days) in [(early.addingTimeInterval(600), 1, 1), (moment(f, 2, 9, 10), 3, 3)] {
                let looks = store.historySearchLookCount, added = store.historySearchDayUseCount
                let found = store.historySearchMatches().count
                expect(use(f, from: visit, minutes: 20), "app use was not saved", &problems)
                _ = total()
                let matches = store.historySearchMatches().map(\.hit)
                expect(matches.count == found + 1, "new app use found \(matches.count - found) more sessions", &problems)
                expect(store.historySearchLookCount - looks <= sessions && store.historySearchDayUseCount - added <= days,
                       "one visit looked at \(store.historySearchLookCount - looks) sessions and added up "
                       + "\(store.historySearchDayUseCount - added) days", &problems)
                expect(matches == store.historySearchHits(limit: .max), "the list differs from a whole search", &problems)
            }
            SelfTest.expectClose(total() - before, 2_400, "Safari's time in the sessions found", &problems)
        }
    }
}
