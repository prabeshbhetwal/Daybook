import Foundation

/// Ask Daybook's lookups, end to end through a real store: each answer is
/// History's or Insights' own figure for the same period, read the way the
/// app reads it with the Ask sheet open over the story (the dashboard shown,
/// History not), and a lookup writes nothing.
enum AskLookupChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Ask's focus totals are History's own figures for the same period", focusTotalsMatchHistory),
        ("Ask counts the session still running today", liveSessionCountsToday),
        ("Words narrow Ask's totals to the sessions that match", wordsNarrowTotals),
        ("Ask lists matching sessions inside the range only", findSessionsStaysInRange),
        ("Ask names the two-hour window and the weekday it sits on", bestHoursNamesWindow),
        ("Ask finds an app by a loose name and says so when none matches", appTimeResolvesLooseNames),
        ("Ask's all-time figures start at the first record", allTimeStartsAtRecord),
        ("Ask lookups write nothing and leave History's filter alone", lookupsOnlyRead),
        ("Ask reads History's figures when History has never been open, and rebuilds nothing twice",
         lookupsWorkWithHistoryHidden),
    ]

    private static func focusTotalsMatchHistory() -> [String] {
        withFixture { f, problems in
            let text = f.store.askLookup(.focusTotals(.thisWeek, words: nil))
            let lead = "This week (13 Nov – 19 Nov): 2h 30m focused over 2 sessions on 2 days, an average of 1h 15m on each day with focus; "
                + "the most focused day was Tue 14 Nov, with 1h 30m; "
                + "the longest finished session was Parser on Tue 14 Nov, 1h 30m."
            expect(text.hasPrefix(lead), "this week's totals say “\(text)”, not “\(lead)…”", &problems)

            let week = AskRange.thisWeek.interval(now: f.clock.value, firstDay: f.store.historyTop().firstDay,
                                                  calendar: f.calendar)
            let summary = f.store.historySummary(for: HistoryPlace(level: .week, span: week))
            expect(summary.focused == 9_000, "History reads \(summary.focused)s for the week, not 9000s", &problems)
            expect(text.hasPrefix("This week (13 Nov – 19 Nov): \(DurationText.compact(summary.focused)) focused over "
                                  + "\(summary.sessions) sessions on \(summary.focusedDays) days"),
                   "Ask's week differs from History's: “\(text)”", &problems)

            let days = text.components(separatedBy: " By day: ").dropFirst().first ?? ""
            for day in ["Mon 13 Nov", "Tue 14 Nov", "Wed 15 Nov"] {
                expect(days.contains(day), "the by-day list omits \(day): “\(days)”", &problems)
            }
            for day in ["Thu 16 Nov", "Fri 17 Nov", "Sat 18 Nov", "Sun 19 Nov"] {
                expect(!text.contains(day), "the answer names \(day), a day that has not come: “\(text)”", &problems)
            }

            // One day is its own best and has no breakdown: neither is said,
            // but when its first session began is.
            let yesterday = f.store.askLookup(.focusTotals(.yesterday, words: nil))
            expect(yesterday == "Yesterday (Tue 14 Nov): 1h 30m focused over 1 session on 1 day; the first session began at 2:00pm. Most time went to: Parser: 1h 30m. By category: Deep work 1h 30m.",
                   "yesterday says “\(yesterday)”", &problems)
        }
    }

    private static func liveSessionCountsToday() -> [String] {
        withFixture { f, problems in
            f.engine.start(workType: .deepWork, intent: "Thesis")
            f.clock.advance(20 * 60)
            let text = f.store.askLookup(.focusTotals(.today, words: nil))
            expect(text == "Today (Wed 15 Nov): 20m focused over 1 session on 1 day; the first session began at 9:13am. Most time went to: Thesis: 20m. By category: Deep work 20m.",
                   "the running session's 20m, alone, reads “\(text)”", &problems)
        }
    }

    private static func wordsNarrowTotals() -> [String] {
        withFixture { f, problems in
            let week = f.store.askLookup(.focusTotals(.thisWeek, words: "thesis"))
            expect(week == "Sessions matching “thesis” this week (13 Nov – 19 Nov): 1h over 1 session on 1 day.",
                   "thesis this week says “\(week)”", &problems)
            let month = f.store.askLookup(.focusTotals(.lastMonth, words: "thesis"))
            expect(month.contains("2h"), "thesis last month says “\(month)”, not 2h", &problems)
        }
    }

    private static func findSessionsStaysInRange() -> [String] {
        withFixture { f, problems in
            let cases: [(AskRequest, String)] = [
                // Every listed session shows its note, whether or not the words matched it.
                (.findSessions(words: "thesis", .thisWeek), "Mon 13 Nov · Thesis · from 9:00am to 10:00am (worked 1h) · note: chapter two outline"),
                (.findSessions(words: "outline", .thisWeek), "Mon 13 Nov · Thesis · from 9:00am to 10:00am (worked 1h) · note: chapter two outline"),
                (.findSessions(words: "thesis", .lastMonth), "Tue 17 Oct · Thesis · from 9:00am to 11:00am (worked 2h)"),
                (.findSessions(words: "zebra", .thisWeek), "No sessions match “zebra” this week."),
                // Monday's session sits on the day the last week ends at midnight.
                (.findSessions(words: "thesis", .lastWeek),
                 "No sessions match “thesis” last week. In all your history:\nMon 13 Nov · Thesis · from 9:00am to 10:00am (worked 1h) · note: chapter two outline\nTue 17 Oct · Thesis · from 9:00am to 11:00am (worked 2h)"),
            ]
            for (request, want) in cases {
                let got = f.store.askLookup(request)
                expect(got == want, "\(request.provenance) says “\(got)”, not “\(want)”", &problems)
            }
        }
    }

    private static func bestHoursNamesWindow() -> [String] {
        withFixture { f, problems in
            let text = f.store.askLookup(.bestHours(.last30Days))
            expect(text.hasPrefix("Over the 5 weeks to 15 Nov: most focus \(DateFormats.wholeHour(9, locale: Locale(identifier: "en_AU"))) – \(DateFormats.wholeHour(11, locale: Locale(identifier: "en_AU")))"),
                   "the best hours say “\(text)”", &problems)
            expect(text.contains("on Tuesdays"), "the strongest weekday is missing from “\(text)”", &problems)
            let today = f.store.askLookup(.bestHours(.today))
            expect(today == "Not enough focus today to tell; it needs at least 30m.",
                   "a day without focus says “\(today)”", &problems)
        }
    }

    private static func appTimeResolvesLooseNames() -> [String] {
        withFixture { f, problems in
            let cases: [(AskRequest, String)] = [
                (.appTime(.thisWeek, app: "safari."), "Safari this week: 1h in front (live frontmost active time; pauses after 3m idle); all during focus; used in 1 session; most in front from 2pm to 3pm (1h)."),
                (.appTime(.thisWeek, app: "Figma"), "No app called “Figma” was used this week. Daybook has never recorded an app by that name, so it may know it by another. Most-used apps this week: Safari 1h."),
                (.appTime(.lastWeek, app: "Safari"), "Safari last week: 0m in front; used in 0 sessions."),
            ]
            for (request, want) in cases {
                let got = f.store.askLookup(request)
                expect(got == want, "\(request.provenance) says “\(got)”, not “\(want)”", &problems)
            }
            let top = f.store.askLookup(.appTime(.thisWeek, app: nil))
            expect(top.hasPrefix("Most-used apps this week: Safari 1h"), "the top apps say “\(top)”", &problems)
        }
    }

    private static func allTimeStartsAtRecord() -> [String] {
        withFixture { f, problems in
            let text = f.store.askLookup(.focusTotals(.allTime, words: nil))
            expect(text.contains("4h 30m"), "all time is not 4h 30m: “\(text)”", &problems)
            expect(text.contains("October 2023"), "all time leaves out October: “\(text)”", &problems)
            for month in f.calendar.monthSymbols.prefix(9) {
                expect(!text.contains("\(month) 2023"), "all time names \(month) 2023, before the record: “\(text)”",
                       &problems)
            }
        }
    }

    private static func lookupsOnlyRead() -> [String] {
        withFixture { f, problems in
            func bytes() -> [String: Data] {
                var files: [String: Data] = [:]
                for directory in f.directories {
                    let paths = FileManager.default.enumerator(atPath: directory.path)?.allObjects as? [String] ?? []
                    for path in paths {
                        let url = directory.appendingPathComponent(path)
                        if let data = try? Data(contentsOf: url) { files[url.path] = data }
                    }
                }
                return files
            }
            let before = bytes()
            let settings = NSDictionary(dictionary: f.defaults.dictionaryRepresentation())
            for name in ["sessions.json", "app-usage.json", "session-metadata.json"] {
                expect(before.keys.contains { $0.hasSuffix("/" + name) },
                       "the fixture wrote no \(name), so nothing was compared", &problems)
            }

            var requests: [AskRequest] = [
                .focusTotals(.thisWeek, words: "thesis"), .focusTotals(.lastMonth, words: "thesis"),
                .findSessions(words: "thesis", .thisWeek), .findSessions(words: "outline", .thisWeek),
                .findSessions(words: "zebra", .thisWeek), .appTime(.thisWeek, app: "safari."),
                .appTime(.thisWeek, app: "Figma"), .sessionDetail(.thisWeek, words: "thesis"), .goals(nil),
                .guide(topic: "app time"), .guide(topic: "all settings"),
                .proposeSetting(setting: "daily goal", value: "5h"),
                .proposeSetting(setting: "appearance", value: "dark"),
                .proposeSetting(setting: "open at login", value: "on"),
            ]
            for range in AskRange.allCases {
                requests += [.focusTotals(range, words: nil), .bestHours(range), .appTime(range, app: nil),
                             .dayEvents(range), .sessionDetail(range, words: nil), .goals(range)]
            }
            for request in requests where f.store.askLookup(request).isEmpty {
                problems.append("\(request.provenance) answered with nothing")
            }

            expect(bytes() == before, "a lookup changed a file in the session, usage or metadata folders",
                   &problems)
            expect(settings.isEqual(to: f.defaults.dictionaryRepresentation()),
                   "a lookup changed the preferences", &problems)
            expect(f.store.historyFilter == HistoryFilter(),
                   "a lookup left History filtered: \(f.store.historyFilter)", &problems)
        }
    }

    /// The sheet opens over the story, where History's day index is never
    /// built or kept current. A lookup brings it up to date itself, once,
    /// and leaves History hidden.
    private static func lookupsWorkWithHistoryHidden() -> [String] {
        withFixture { f, problems in
            expect(!f.store.reviewVisible, "the fixture shows History", &problems)
            expect(f.store.historyDays.isEmpty, "History's index was built before any lookup", &problems)

            let first = f.store.askLookup(.focusTotals(.thisWeek, words: nil))
            expect(first.hasPrefix("This week (13 Nov – 19 Nov): 2h 30m focused over 2 sessions"),
                   "with History hidden, this week says “\(first)”", &problems)
            expect(!f.store.reviewVisible, "a lookup left History showing", &problems)

            // Already current: the same question again rebuilds nothing.
            func builds() -> [Int] {
                [f.store.historyIndexGeneration, f.store.reviewReadModelGeneration, f.store.historyTreeComputeCount]
            }
            let built = builds()
            let second = f.store.askLookup(.focusTotals(.thisWeek, words: nil))
            expect(second == first, "the same question answered “\(second)” the second time", &problems)
            expect(builds() == built, "a second lookup rebuilt History: \(built) became \(builds())", &problems)

            // Behind again once a session is saved: the next lookup sees it.
            f.engine.start(workType: .deepWork, intent: "Thesis")
            f.clock.advance(20 * 60)
            expect(f.engine.stop(), "the session did not stop", &problems)
            let later = f.store.askLookup(.focusTotals(.today, words: nil))
            expect(later == "Today (Wed 15 Nov): 20m focused over 1 session on 1 day; the first session began at 9:13am. Most time went to: Thesis: 20m. By category: Deep work 20m.",
                   "after a saved session, today says “\(later)”", &problems)
            expect(!f.store.reviewVisible, "a lookup left History showing", &problems)
        }
    }
}
