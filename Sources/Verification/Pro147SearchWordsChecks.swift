import Foundation

/// What a search reads, says and lists, and the day it opens.
extension Pro147SearchSpeedChecks {
    static let wordTests: [(String, () -> [String])] = [
        ("Search reads two periods as either, and a range as all between", unionsAndRanges),
        ("Search reads since, after, before, until and quarters", openEndsAndQuarters),
        ("Search reads an hour, and a date in figures in the region's order", hoursAndFigures),
        ("A search for named periods or an hour lists only what is in them", listsNamedPeriods),
        ("A date or a time is found only from its first figure", figuresStartWhole),
        ("A session whose name holds a filter word is found by its name", namesHoldingPhrases),
        ("A search says when the session running now matches", runningSessionIsMentioned),
        ("A session on a past day can be removed and brought back", removesFromPastDay),
        ("Pieces of time split by an away answer are named without building the day again", splitHoleIsKept),
    ]

    private typealias Row = HistorySearchQueryChecks.Row

    private static func verify(_ rows: [(String, Row)], _ problems: inout [String]) {
        for (text, row) in rows { HistorySearchQueryChecks.verify(text, row, &problems) }
    }

    private static func parse(_ text: String, dayFirst: Bool = true) -> ParsedSearch {
        SearchQuery.parse(text, now: SelfTest.base, calendar: HistorySearchQueryChecks.periods,
                          apps: HistorySearchQueryChecks.apps, categories: [], dayFirst: dayFirst)
    }

    private static func span(_ m1: Int, _ d1: Int, _ m2: Int, _ d2: Int, y1: Int = 2023, y2: Int? = nil) -> DateInterval {
        HistorySearchQueryChecks.span(m1, d1, m2, d2, y1: y1, y2: y2)
    }

    // "Now" is Wednesday 15 November 2023.

    private static func unionsAndRanges() -> [String] {
        var problems: [String] = []
        verify([
            ("October and November", Row(span: span(10, 1, 12, 1), labels: ["October 2023, November 2023"])),
            ("Thesis September or November", Row(span: span(9, 1, 12, 1), leftover: "Thesis",
                                                 labels: ["September 2023, November 2023"])),
            ("3 and 5 October", Row(span: span(10, 3, 10, 6), labels: ["Tue 3 Oct 2023, Thu 5 Oct 2023"])),
            ("Tuesday and Thursday", Row(span: span(11, 9, 11, 15),
                                         labels: ["Tuesday · Tue 14 Nov, Thursday · Thu 9 Nov"])),
            ("December and January 2023", Row(span: span(12, 1, 2, 1, y1: 2022, y2: 2023),
                                              labels: ["December 2022, January 2023"])),
            ("1 to 5 October", Row(span: span(10, 1, 10, 6), labels: ["1–5 Oct"])),
            ("1–5 October", Row(span: span(10, 1, 10, 6), labels: ["1–5 Oct"])),
            ("October 1 to 5", Row(span: span(10, 1, 10, 6), labels: ["1–5 Oct"])),
            ("from March to May", Row(span: span(3, 1, 6, 1), labels: ["1 Mar – 31 May"])),
            ("between March and May", Row(span: span(3, 1, 6, 1), labels: ["1 Mar – 31 May"])),
            ("Monday to Friday", Row(span: span(11, 13, 11, 18), labels: ["13–17 Nov"])),
            // One day said twice, and two that share nothing.
            ("Tuesday, 14 November", Row(span: span(11, 14, 11, 15), labels: ["Tuesday · Tue 14 Nov", "Tue 14 Nov 2023"])),
            ("October November", Row(labels: ["October 2023", "November 2023"], noOverlap: true)),
        ], &problems)
        let pieces = parse("September and November").pieces
        expect(pieces == [span(9, 1, 10, 1), span(11, 1, 12, 1)], "\"September and November\" is \(pieces ?? [])", &problems)
        expect(parse("October and November").pieces == nil, "two months in a row left a gap", &problems)
        return problems
    }

    private static func openEndsAndQuarters() -> [String] {
        var problems: [String] = []
        let start = Date(timeIntervalSinceReferenceDate: 0)
        func midnight(_ month: Int, _ day: Int) -> Date { HistorySearchQueryChecks.midnight(2023, month, day) }
        verify([
            ("since October", Row(span: span(10, 1, 11, 16), labels: ["Since Sun 1 Oct"])),
            ("Parser since Monday", Row(span: span(11, 13, 11, 16), leftover: "Parser", labels: ["Since Mon 13 Nov"])),
            ("after October", Row(span: span(11, 1, 11, 16), labels: ["After Tue 31 Oct"])),
            ("before September", Row(span: DateInterval(start: start, end: midnight(9, 1)), labels: ["Before Fri 1 Sep"])),
            ("until September", Row(span: DateInterval(start: start, end: midnight(10, 1)), labels: ["Until Sat 30 Sep"])),
            ("Q3", Row(span: span(7, 1, 10, 1), labels: ["Q3 · 1 Jul – 30 Sep"])),
            ("Q4 2022", Row(span: span(10, 1, 1, 1, y1: 2022, y2: 2023), labels: ["Q4 · 1 Oct – 31 Dec 2022"])),
            ("last quarter", Row(span: span(7, 1, 10, 1), labels: ["Last quarter · 1 Jul – 30 Sep"])),
            ("this quarter", Row(span: span(10, 1, 1, 1, y1: 2023, y2: 2024), labels: ["This quarter · 1 Oct – 31 Dec"])),
            ("the day before yesterday", Row(span: span(11, 13, 11, 14), labels: ["Day before yesterday · Mon 13 Nov"])),
            ("since lunch", Row(leftover: "since lunch")),
        ], &problems)
        return problems
    }

    private static func hoursAndFigures() -> [String] {
        var problems: [String] = []
        let nine = ["\(DateFormats.wholeHour(9)) – \(DateFormats.wholeHour(10))"]
        verify([
            ("9am", Row(labels: nine)),
            ("Thesis at 9 am", Row(leftover: "Thesis", labels: nine)),
            ("9:13am", Row(leftover: "9:13am")),
            ("13am", Row(leftover: "13am")),
            ("12/10/26", Row(span: span(10, 12, 10, 13, y1: 2026), labels: ["Mon 12 Oct 2026"])),
            ("12.10.2026", Row(span: span(10, 12, 10, 13, y1: 2026), labels: ["Mon 12 Oct 2026"])),
            ("1/9", Row(span: span(9, 1, 9, 2), labels: ["Fri 1 Sep 2023"])),
            ("31/12", Row(span: span(12, 31, 1, 1, y1: 2022, y2: 2023), labels: ["Sat 31 Dec 2022"])),
            ("score 3-4", Row(leftover: "score 3-4")),
            ("version 1.5", Row(leftover: "version 1.5")),
        ], &problems)
        expect(parse("9am").hours == [9] && parse("12am").hours == [0] && parse("12pm").hours == [12]
               && parse("3pm").hours == [15], "the hours read as \(["9am", "12am", "12pm", "3pm"].map { parse($0).hours })", &problems)
        let monthFirst = ["10/12/26": span(10, 12, 10, 13, y1: 2026), "9/1": span(9, 1, 9, 2),
                          "31/8/2023": span(8, 31, 9, 1)]
        for (text, want) in monthFirst {
            let got = parse(text, dayFirst: false).span
            expect(got == want, "\"\(text)\" with the month first is \(String(describing: got))", &problems)
        }
        expect(DateFormats.dayComesFirst(Locale(identifier: "en_AU")) && !DateFormats.dayComesFirst(Locale(identifier: "en_US")),
               "the region's order is misread", &problems)
        return problems
    }

    private static func names(_ f: AskLookupChecks.Fixture, _ text: String) -> [String] {
        f.store.setHistoryQuery(text)
        return f.store.historySearchHits(limit: .max).map(\.name)
    }

    private static func listsNamedPeriods() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            for (text, want) in [("October and November", ["Parser", "Thesis", "Thesis"]),
                                 // Monday's Thesis is between the two days, and in neither.
                                 ("17 October and 14 November", ["Parser", "Thesis"]),
                                 ("since Monday", ["Parser", "Thesis"]), ("before November", ["Thesis"]),
                                 ("Q4 thesis", ["Thesis", "Thesis"]), ("17/10/23", ["Thesis"]),
                                 // One Thesis ran 9 to 10, the other 9 to 11.
                                 ("9am", ["Thesis", "Thesis"]), ("10am", ["Thesis"]), ("3 pm", ["Parser"]),
                                 ("4pm", [])] {
                let got = names(f, text)
                expect(got == want, "\"\(text)\" lists \(got), not \(want)", &problems)
            }
        }
    }

    private static func figuresStartWhole() -> [String] {
        var problems: [String] = []
        for (word, text, want) in [("1/9", "11/9/2026", false), ("1/9", "11/9/2026 1/9/2026", true),
                                   ("1:30", SearchWords.clockText(hour: 11, minute: 30), false),
                                   ("1:30", SearchWords.clockText(hour: 13, minute: 30), true),
                                   ("9:13am", SearchWords.clockText(hour: 9, minute: 13), true),
                                   ("09:13", SearchWords.clockText(hour: 9, minute: 13), true),
                                   ("21:05", SearchWords.clockText(hour: 21, minute: 5), true),
                                   ("hes", "thesis", true), ("2", "chapter 12", true)] {
            let got = SearchWords.all([word], in: text)
            expect(got == want, "\"\(word)\" in \"\(text)\" is \(got)", &problems)
        }
        return problems
    }

    private static func namesHoldingPhrases() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let store = f.store
            let start = f.clock.value.addingTimeInterval(-86_400)
            for (index, name) in ["October planning", "Monday"].enumerated() {
                let from = start.addingTimeInterval(Double(index) * 600)
                expect(f.engine.archive.append(SessionRecord(name: name, workType: .deepWork, start: from,
                                                             end: from.addingTimeInterval(300), workSeconds: 300)) == nil,
                       "\(name) was not saved", &problems)
            }
            for (text, isName, want) in [
                ("October planning", true, ["October planning"]), ("october  plan", true, ["October planning"]),
                ("monday", true, ["Monday"]), ("planning October", true, ["October planning"]),
                // The month still lists its sessions, and other words beside it stay a filter.
                ("October", false, ["Thesis"]), ("Thesis October", false, ["Thesis"]),
                ("Parser over 1h", false, ["Parser"]),
            ] {
                let got = names(f, text)
                // A Monday also finds the session that ran on one.
                expect(isName ? got.contains(want[0]) : got == want, "\"\(text)\" lists \(got), not \(want)", &problems)
                expect(store.historyParsedSearch.isName == isName && store.historyParsedSearch.phrases.isEmpty == isName,
                       "\"\(text)\" is\(store.historyParsedSearch.isName ? "" : " not") read as a name, with chips "
                       + "\(store.historyParsedSearch.phrases.map(\.label))", &problems)
            }
            let hint = HistorySearchChips.emptyDetail(parse("banana over 1h"))
            expect(hint.contains("quotes"), "the empty search does not mention quotes: \(hint)", &problems)
        }
    }

    private static func runningSessionIsMentioned() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let store = f.store
            func says(_ text: String) -> Bool {
                store.setHistoryQuery(text)
                return store.runningSessionMatchesSearch
            }
            expect(!says("today"), "nothing runs, yet it matches", &problems)
            f.engine.start(workType: .deepWork, intent: "Quartz")
            store.catchUpWithEngine()
            f.clock.advance(600)
            for (text, want) in [("quartz", true), ("quartz today", true), ("9am", true), ("under 1h", true),
                                 ("over 1h", false), ("quartz yesterday", false), ("parser", false), ("3pm", false),
                                 ("", false)] {
                expect(says(text) == want, "\"\(text)\" is\(want ? "" : " not") meant to match the running session", &problems)
            }
            store.setHistoryQuery("quartz")
            expect(store.historySearchHits().isEmpty, "a running session is listed before it is saved", &problems)
            let detail = HistorySearchChips.emptyDetail(store.historyParsedSearch,
                                                        runningMatches: store.runningSessionMatchesSearch)
            expect(detail.contains("running now"), "the empty search says \"\(detail)\"", &problems)
            expect(HistorySearchText.searchFacts([], runningMatches: true).last?.contains("running now") == true
                   && HistorySearchText.searchFacts([]).isEmpty, "the results do not mention it", &problems)
        }
    }

    private static func removesFromPastDay() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let store = f.store
            let day = f.calendar.date(byAdding: .day, value: -29, to: f.clock.value)!
            func thesis() -> DaySession? {
                store.storyDayProjection(on: day).sessions.lazy.compactMap { entry -> DaySession? in
                    if case .session(let session) = entry { return session } else { return nil }
                }.first
            }
            guard let session = thesis() else { problems.append("the past session is not in its story"); return }
            expect(store.recordedDayCount(of: session) == 1, "one day counts as \(store.recordedDayCount(of: session))", &problems)
            // Carried on the next day: Remove takes both, and says so.
            let next = session.start.addingTimeInterval(86_400)
            expect(f.engine.archive.append(SessionRecord(name: "Thesis", workType: .deepWork, start: next,
                                                         end: next.addingTimeInterval(1_800), workSeconds: 1_800,
                                                         threadID: session.threadID)) == nil,
                   "the second day was not saved", &problems)
            expect(store.recordedDayCount(of: session) == 2, "two days count as \(store.recordedDayCount(of: session))", &problems)
            let two = SessionEntryCard.removalMessage(title: "Thesis", days: 2)
            let one = SessionEntryCard.removalMessage(title: "Thesis", days: 1)
            expect(two.contains("all 2 days") && !one.contains("days"), "Remove asks \"\(two)\" and \"\(one)\"", &problems)

            let before = f.engine.archive.records
            expect(store.canRemoveSession(session) && store.removeSession(session), "it was not removed", &problems)
            expect(f.engine.archive.records.count == before.count - 2 && thesis() == nil,
                   "\(f.engine.archive.records.count) of \(before.count) records are left", &problems)
            expect(store.undoLastCorrection() && Set(f.engine.archive.records.map(\.id)) == Set(before.map(\.id)),
                   "Undo did not bring it back", &problems)
        }
    }

    private static func splitHoleIsKept() -> [String] {
        AskDataFixture.with { f, problems in
            // Lunch ends at 1:10pm and Parser starts at 2pm; an answer sits between them.
            guard let receipt = AskDataFixture.answer(.mergeTime, "Thesis", .deepWork, begun: f.moment(2, 12),
                                                      away: f.moment(2, 13, 20), back: f.moment(2, 13, 45)),
                  f.add(receipt) else { problems.append("the answer was not kept"); return }
            let before = f.store.storyHoleSearchCount
            var pieces: [DateInterval] = []
            for item in f.store.storyTimelineItems(on: f.moment(2, 12)) {
                if case .moment(.unrecorded(let gap, _)) = item { pieces.append(gap) }
            }
            let split = [DateInterval(start: f.moment(2, 13, 10), end: f.moment(2, 13, 20)),
                         DateInterval(start: f.moment(2, 13, 45), end: f.moment(2, 14))]
            expect(split.allSatisfy(pieces.contains), "the day's pieces are \(pieces)", &problems)
            for piece in pieces { _ = f.store.gapAnatomy(of: piece) }
            expect(f.store.storyHoleSearchCount == before, "\(pieces.count) pieces built the day again "
                   + "\(f.store.storyHoleSearchCount - before) times", &problems)
        }
    }
}
