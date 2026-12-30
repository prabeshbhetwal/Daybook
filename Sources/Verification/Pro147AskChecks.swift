import Foundation

/// The questions of the October 2026 review of Ask Daybook that can be asked
/// without Apple's model: the period a question names, what each lookup says,
/// and what an answer may show. The model's own wording and its choice of
/// lookup cannot run here; `responder` stands in for it.
enum Pro147AskChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Ask reads last tuesday, last 7 days, the week before last and other everyday periods", readsEverydayPeriods),
        ("Ask answers a question about the last 7 days or last tuesday, and says why it cannot read a period",
         answersEverydayPeriods),
        ("Asking Ask the same thing later looks the figure up again", askingAgainLooksUpAgain),
        ("An Ask answer with a figure its lookups did not return shows their own words instead", unheldFigureIsNotShown),
        ("Ask's check of an answer knows durations, dates, times, counts and weekdays by meaning", evidenceReadsMeaning),
        ("An app compared between two periods gives the app's own time first", comparesAppTime),
        ("Two weeks are also compared up to the same day and time", comparesSamePoint),
        ("A word search finds words, not letters inside other words", searchFindsWords),
        ("Ask names the sessions that took most time", namesTopSessions),
        ("Ask is told the locale and to give its lookups English periods", instructionsNameLocale),
        ("Ask finds a project's sessions whatever they are called", findsProjectSessions),
        ("A busy day's list keeps its morning and counts only what it shows", busyDayKeepsMorning),
        ("A busy day's events keep the evening", busyEventsKeepEvening),
        ("Filing an app under email offers Communication", emailIsCommunication),
        ("Apply and Undo on an old Ask card leave a newer setting alone", oldCardLeavesNewerSetting),
        ("Ask's setting cards say what else they change, and name Settings pages as Settings does", cardsSaySideEffects),
        ("Ask's goals give a past day's time, the time still to go and the other goals", goalsGiveAmounts),
        ("Ask finds Visual Studio Code by VS Code, and says when it knows no such app", findsAppsByOtherNames),
        ("A written note with one session's time on another, or more for less, is not shown", noteKeepsFiguresOnNames),
    ]

    private typealias Chat = AskChatChecks

    // MARK: - Periods (07-03)

    private static func readsEverydayPeriods() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current.forPeriods
        // Wednesday 15 November 2023. First and last day, as month * 100 + day.
        let cases: [(String, Int, Int)] = [
            ("last tuesday", 1114, 1114), ("Last Tuesday", 1114, 1114), ("last wednesday", 1108, 1108),
            ("this past monday", 1113, 1113), ("tuesday before last", 1107, 1107), ("the day before yesterday", 1113, 1113),
            ("last 7 days", 1109, 1115), ("the last 7 days", 1109, 1115), ("past 7 days", 1109, 1115),
            ("in the past seven days", 1109, 1115), ("the past week", 1109, 1115), ("last 2 weeks", 1102, 1115),
            ("last couple of weeks", 1102, 1115), ("last fortnight", 1102, 1115), ("last 3 months", 816, 1115),
            ("the past month", 1017, 1115), ("the week before last", 1030, 1105), ("the month before last", 901, 930),
            ("two weeks ago", 1030, 1105), ("3 days ago", 1112, 1112), ("this weekend", 1118, 1119),
            ("last weekend", 1111, 1112), ("last week", 1106, 1112), ("previous week", 1106, 1112),
            ("this week so far", 1113, 1119), ("last month", 1001, 1031), ("during september", 901, 930),
            ("tomorrow", 1116, 1116), ("next week", 1120, 1126), ("next friday", 1117, 1117),
            ("3 october", 1003, 1003), ("monday", 1113, 1113),
        ]
        for (text, first, last) in cases {
            guard let range = AskRange.asked(text, now: SelfTest.base, calendar: calendar) else {
                problems.append("“\(text)” was not read as a period")
                continue
            }
            let interval = range.interval(now: SelfTest.base, firstDay: SelfTest.base, calendar: calendar)
            func number(_ date: Date) -> Int {
                calendar.component(.month, from: date) * 100 + calendar.component(.day, from: date)
            }
            let got = (number(interval.start), number(interval.end.addingTimeInterval(-1)))
            expect(got == (first, last), "“\(text)” was read as \(got.0) to \(got.1), not \(first) to \(last)", &problems)
        }
        // A calendar period keeps its own case, so it is worded and opened as one.
        for (text, want) in [("the previous month", AskRange.lastMonth), ("last 30 days", .last30Days),
                             ("this week so far", .thisWeek)] {
            let got = AskRange.asked(text, now: SelfTest.base, calendar: calendar)
            let same = got?.interval(now: SelfTest.base, firstDay: SelfTest.base, calendar: calendar)
                == want.interval(now: SelfTest.base, firstDay: SelfTest.base, calendar: calendar)
            expect(same && got?.level == want.level, "“\(text)” was read as \(String(describing: got))", &problems)
        }
        for text in ["mondays", "nonsense", "31 february", "last tuesday thesis", "", "letzte woche",
                     "august and october", "september and december 2022"] {
            let got = AskRange.asked(text, now: SelfTest.base, calendar: calendar)
            expect(got == nil, "“\(text)” was read as \(String(describing: got))", &problems)
        }
        return problems
    }

    private static func answersEverydayPeriods() -> [String] {
        Chat.with { f, model, problems in
            guard #available(macOS 26, *) else { return }
            let calls: [(String, [String: String])] = [
                ("focusTotals", ["range": "last 7 days"]), ("focusTotals", ["range": "last tuesday"]),
                ("compareFocus", ["first": "this week", "second": "the week before last"]),
                ("focusTotals", ["range": "31 february"]), ("focusTotals", ["range": "whenever"]),
            ]
            let texts = AskThreadChecks.answer(lookingUp: calls, on: model).texts
            guard texts.count == calls.count else { return problems.append("the lookups gave \(texts)") }
            expect(texts[0].hasPrefix("In the last 7 days (9 Nov – 15 Nov): 2h 30m focused over 2 sessions on 2 days")
                   && !texts[0].contains("so far"), "the last 7 days say “\(texts[0])”", &problems)
            expect(texts[1].hasPrefix("On Tue 14 Nov 2023: 1h 30m focused over 1 session on 1 day"),
                   "last tuesday says “\(texts[1])”", &problems)
            expect(texts[2].contains("the week before last (30 Oct – 5 Nov): 0m."),
                   "the week before last is compared as “\(texts[2])”", &problems)
            expect(texts[3] == "There is no such date as “31 february”.", "31 february says “\(texts[3])”", &problems)
            expect(texts[4].hasPrefix("Daybook could not read “whenever” as a period. Name one such as today"),
                   "an unreadable period says “\(texts[4])”", &problems)
        }
    }

    // MARK: - Figures come from lookups (07-01, 07-02, 07-15)

    /// Asks the store for today's total, as the model does when it obeys.
    @MainActor
    private static func lookUpToday(_ model: AskModel) -> String {
        model.lookup(name: "focusTotals", arguments: ["range": "today"], generation: model.generation)
    }

    private static func askingAgainLooksUpAgain() -> [String] {
        Chat.with { f, model, problems in
            f.engine.start(workType: .deepWork, intent: "Thesis")
            f.clock.advance(20 * 60)
            // A model that repeats what its session was told, and looks up only when that is nothing.
            var known: [Int: String] = [:]
            var sessions: [Int] = []
            model.responder = { [unowned model] _, show in
                sessions.append(model.generation)
                if known[model.generation] == nil { known[model.generation] = lookUpToday(model) }
                show(known[model.generation] ?? "")
            }
            Chat.ask(model, "How long today?")
            f.clock.advance(21 * 60)
            Chat.ask(model, "How long today?")
            guard model.turns.count == 2 else { return problems.append("two questions left \(model.turns)") }
            expect(model.turns[0].answer.contains(": 20m focused"), "first, today says “\(model.turns[0].answer)”", &problems)
            expect(model.turns[1].answer.contains(": 41m focused"),
                   "21 minutes later, today says “\(model.turns[1].answer)”", &problems)
            expect(Set(sessions).count == 2, "both questions went to one session: \(sessions)", &problems)
            expect(model.turns[1].provenance == ["focus totals (today)"],
                   "the second answer rests on \(model.turns[1].provenance)", &problems)

            // The next session is told the earlier answer without its figures.
            let told = AskModel.instructions(today: "Wednesday 15 November 2023", carrying: model.carried, locale: "en_AU")
            expect(model.carried.count == 2 && !told.contains("20m") && !told.contains("41m"),
                   "a new session is told the old figures: “\(told.suffix(400))”", &problems)

            // One that answers from memory, without a lookup, is asked once more and then refused.
            for words in ["You focused for 41m.", "The same as before."] {
                var tries = 0
                model.responder = { _, show in
                    tries += 1
                    show(words)
                }
                Chat.ask(model, "how long today")
                expect(tries == 2 && model.turns.last?.state == .failed(AskModel.notLookedUp) && model.turns.last?.answer == "",
                       "“\(words)” from memory, tried \(tries) times, left \(String(describing: model.turns.last))", &problems)
            }
        }
    }

    private static func unheldFigureIsNotShown() -> [String] {
        Chat.with { _, model, problems in
            var seen: [String] = []
            for wrong in ["You focused for 4h 10m this week.", "Your best day was Thu 9 Nov.", "You had 7 sessions.",
                          "You focused from 9:15am.", "That is 63% of your goal."] {
                var fact = ""
                model.responder = { [unowned model] _, show in
                    fact = model.lookup(name: "focusTotals", arguments: Chat.weekTotals, generation: model.generation)
                    show(wrong)
                    seen.append(model.turns.last?.answer ?? "")
                }
                Chat.ask(model, "How was my week? \(seen.count)")
                expect(model.turns.last?.answer == fact && model.turns.last?.state == .answered,
                       "“\(wrong)” was shown as “\(model.turns.last?.answer ?? "")”", &problems)
            }
            expect(seen.allSatisfy(\.isEmpty), "a wrong figure was on screen while it was written: \(seen)", &problems)

            let right = "You focused for two hours thirty minutes this week; your best day was Tuesday 14 November."
            model.responder = { [unowned model] _, show in
                _ = model.lookup(name: "focusTotals", arguments: Chat.weekTotals, generation: model.generation)
                show(right)
            }
            Chat.ask(model, "How was the week?")
            expect(model.turns.last?.answer == right, "a right answer became “\(model.turns.last?.answer ?? "")”", &problems)

            // With no lookup and no figure, there is nothing to hold back.
            model.responder = { _, show in show("I can only help with Daybook.") }
            Chat.ask(model, "Write me a poem")
            expect(model.turns.last?.state == .answered && model.turns.last?.answer == "I can only help with Daybook.",
                   "a plain reply left \(String(describing: model.turns.last))", &problems)
        }
    }

    private static func evidenceReadsMeaning() -> [String] {
        var problems: [String] = []
        var evidence = AskEvidence(question: "How was Tuesday against my 5h plan for Q4?", today: "Wednesday 15 November 2023")
        evidence.add("Tue 14 Nov · Parser · from 9:00am to 11:30am (worked 1h 30m)\n"
                     + "Mon 13 Nov · Thesis · from 9:00am to 10:00am (worked 1h)")
        for fine in ["Parser took 90 minutes.", "On November 14 you worked 1h 30m.", "You had two sessions.",
                     "Parser ran 9–11:30 am on Tuesday.", "Q4 is going well.", "Those were your best hours.",
                     "Today is Wednesday."] {
            expect(evidence.unheld(in: fine).isEmpty, "“\(fine)” is held to stray: \(evidence.unheld(in: fine))", &problems)
        }
        for wrong in ["Parser took 2h.", "You reached 5h.", "On 12 November you rested.", "You had three sessions.",
                      "It began at 9:30am.", "Friday was better.", "You spent half an hour on it."] {
            expect(!evidence.unheld(in: wrong).isEmpty, "“\(wrong)” passed", &problems)
        }
        let told = AskEvidence.withoutFigures("Thesis on Mon 13 Nov took 1h 30m from 9:00am, 40% of 3 sessions.")
        expect(told == "Thesis on Mon 13 Nov took … from …, … of … sessions.", "an earlier answer is told as “\(told)”", &problems)
        return problems
    }

    // MARK: - Comparisons (07-04, 07-17)

    private static func comparesAppTime() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let got = f.store.askLookup(.compare(.thisWeek, with: .lastWeek, words: "safari"))
            // Parser counts 1h 30m of focus; Safari was in front for an hour of it.
            expect(got.hasPrefix("Safari in front this week so far (13 Nov – 19 Nov): 1h; last week (6 Nov – 12 Nov): 0m. ")
                   && got.contains("has 1h more than last week")
                   && got.contains(" Sessions matching “safari” this week so far (13 Nov – 19 Nov): 1h 30m;"),
                   "Safari between two weeks says “\(got)”", &problems)
        }
    }

    private static func comparesSamePoint() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            func at(_ back: Int, _ hour: Int) -> Date {
                let day = f.calendar.date(byAdding: .day, value: -back, to: f.calendar.startOfDay(for: f.clock.value))!
                return f.calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
            }
            // Last week: an hour on Monday, before this point of the week, and three on Friday, after it.
            for (back, hours) in [(9, 1), (5, 3)] {
                let record = SessionRecord(name: "Reading", workType: .deepWork, start: at(back, 10), end: at(back, 10 + hours),
                                           workSeconds: TimeInterval(hours * 3_600))
                expect(f.engine.archive.append(record) == nil, "could not save a session", &problems)
            }
            let got = f.store.askLookup(.compare(.thisWeek, with: .lastWeek, words: nil))
            expect(got == "Focus this week so far (13 Nov – 19 Nov): 2h 30m; last week (6 Nov – 12 Nov): 4h. "
                   + "This week so far (13 Nov – 19 Nov) has 1h 30m less than last week (6 Nov – 12 Nov). "
                   + "Up to the same point last week (Wed 8 Nov, 9:13am): 1h, so this week so far has 1h 30m more.",
                   "two weeks compare as “\(got)”", &problems)
        }
    }

    // MARK: - Searching (07-05, 07-06, 07-08, 07-14)

    private static func searchFindsWords() -> [String] {
        var problems: [String] = []
        func holds(_ term: String, _ text: String) -> Bool { AskWords.all(AskWords.terms(in: term), in: AskWords.text([text])) }
        for (term, text) in [("art", "Art history"), ("thes", "Thesis"), ("go", "Go tutorial"), ("pr", "Two PRs"),
                             ("café", "Cafe plan"), ("論文", "卒業論文"), ("vs code", "Visual Studio Code")] {
            expect(holds(term, text), "“\(term)” does not find “\(text)”", &problems)
        }
        for (term, text) in [("art", "Automatic auto-started"), ("go", "Google Chrome"), ("art", "Article"), ("pr", "Print")] {
            expect(!holds(term, text), "“\(term)” finds “\(text)”", &problems)
        }
        return problems + AskLookupChecks.withFixture { f, problems in
            for words in ["ari", "sis", "art", "arse"] {
                let got = f.store.askLookup(.focusTotals(.allTime, words: words))
                expect(got.hasPrefix("No sessions match “\(words)”"), "“\(words)” finds “\(got)”", &problems)
            }
            let found = f.store.askLookup(.focusTotals(.allTime, words: "thes"))
            expect(found.hasPrefix("Sessions matching “thes” in all your history: 3h"), "“thes” says “\(found)”", &problems)
            let day = f.calendar.date(byAdding: .day, value: -5, to: f.calendar.startOfDay(for: f.clock.value))!
            let start = f.calendar.date(bySettingHour: 10, minute: 0, second: 0, of: day)!
            let byItself = SessionRecord(name: "Reading", workType: .deepWork, start: start, end: start.addingTimeInterval(3_600),
                                         workSeconds: 3_600, isAuto: true)
            expect(f.engine.archive.append(byItself) == nil, "could not save a session", &problems)
            for words in ["automatic", "auto-started"] {
                let got = f.store.askLookup(.focusTotals(.allTime, words: words))
                expect(got.hasPrefix("Sessions matching “\(words)” in all your history: 1h over 1 session"),
                       "“\(words)” says “\(got)”", &problems)
            }
            let started = f.store.askLookup(.focusTotals(.allTime, words: "started"))
            expect(started.hasPrefix("No sessions match “started”"), "“started” finds “\(started)”", &problems)
        }
    }

    private static func namesTopSessions() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let month = f.store.askLookup(.focusTotals(.thisMonth, words: nil))
            expect(month.contains(" Most time went to: Parser: 1h 30m; Thesis: 1h."), "this month says “\(month)”", &problems)
            // Thesis's two sessions are added up, which the longest single one never told.
            let all = f.store.askLookup(.focusTotals(.allTime, words: nil))
            expect(all.contains(" Most time went to: Thesis: 3h; Parser: 1h 30m."), "all time says “\(all)”", &problems)
        }
    }

    private static func findsProjectSessions() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            guard let parser = f.engine.archive.records.first(where: { $0.name == "Parser" }),
                  let project = f.store.createProject(named: "Website"),
                  f.store.assignSession(threadID: parser.threadID, to: project.id) else {
                return problems.append("could not make a project with a session")
            }
            for words in ["Website", "the website project"] {
                let got = f.store.askLookup(.focusTotals(.thisMonth, words: words))
                expect(got.hasPrefix("Sessions assigned to the project “Website” this month (November 2023): 1h 30m over 1 session"),
                       "“\(words)” says “\(got)”", &problems)
            }
            let list = f.store.askLookup(.findSessions(words: "website", .thisWeek))
            expect(list == "Tue 14 Nov · Parser · from 2:00pm to 3:30pm (worked 1h 30m)", "the project's list says “\(list)”",
                   &problems)
            let none = f.store.askLookup(.focusTotals(.lastMonth, words: "website"))
            expect(none.hasPrefix("No focus in the sessions assigned to the project “Website” last month"),
                   "a month without it says “\(none)”", &problems)
            let compared = f.store.askLookup(.compare(.thisWeek, with: .lastWeek, words: "website"))
            expect(compared.hasPrefix("Sessions assigned to the project “Website” this week so far (13 Nov – 19 Nov): 1h 30m;"),
                   "the project compares as “\(compared)”", &problems)
        }
    }

    private static func findsAppsByOtherNames() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let today = f.calendar.startOfDay(for: f.clock.value)
            func use(_ id: String, _ name: String, _ hour: Int, _ minutes: Double) {
                let start = f.calendar.date(bySettingHour: hour, minute: 0, second: 0, of: today)!
                let stretch = AppUsageSession(bundleID: id, appName: name, start: start,
                                              end: start.addingTimeInterval(minutes * 60))
                expect(f.store.usage?.record(stretch) == true, "could not save \(name)", &problems)
            }
            use("com.microsoft.VSCode", "Code", 6, 30)
            use("com.google.Chrome", "Google Chrome", 7, 20)
            f.store.refreshReview(rebuildingHistory: true)
            for (query, want) in [("VS Code", "30m in front"), ("Visual Studio Code", "30m in front"), ("vscode", "30m in front"),
                                  ("Chrome", "20m in front"), ("the Chrome browser", "20m in front")] {
                let got = f.store.askLookup(.appTime(.today, app: query))
                expect(got.contains(want), "“\(query)” says “\(got)”", &problems)
            }
            // Known, but not used in the period; and never heard of.
            let known = f.store.askLookup(.appTime(.lastWeek, app: "VS Code"))
            expect(known == "Code last week: 0m in front; used in 0 sessions.", "last week says “\(known)”", &problems)
            let unknown = f.store.askLookup(.appTime(.today, app: "YouTube"))
            expect(unknown.hasPrefix("No app called “YouTube” was used today. Daybook has never recorded an app by that name")
                   && unknown.contains("Most-used apps today: "), "an unknown app says “\(unknown)”", &problems)
        }
    }

    // MARK: - Other languages (07-07)

    private static func instructionsNameLocale() -> [String] {
        let text = MainActor.assumeIsolated {
            AskModel.instructions(today: "Wednesday 15 November 2023", locale: "de_DE")
        }
        var problems: [String] = []
        expect(text.contains("The person's locale is de_DE.") && text.contains("value in English"),
               "the instructions say “\(text)”", &problems)
        return problems
    }

    // MARK: - Busy days (07-09)

    private static func busyDayKeepsMorning() -> [String] {
        var problems: [String] = []
        func lines(_ count: Int) -> [AskSessionLine] {
            (0..<count).reversed().map {
                AskSessionLine(day: "Tue 14 Nov", time: "\($0 + 1):00pm", endTime: "\($0 + 1):40pm", name: "Session \($0)",
                               worked: 2_400, note: String(repeating: "n", count: 90))
            }
        }
        // Twelve sessions with long notes: the notes give way, the first session of the day does not.
        let day = AskFacts.sessions(.yesterday, words: "", lines: lines(12), matched: 12)
        expect(day.components(separatedBy: "\n").count == 12 && day.contains("Session 0 ") && !day.contains("Newest")
               && day.utf8.count <= AskFacts.maximumBytes, "a day of twelve sessions says “\(day)”", &problems)
        // Too many even so: the count given is of the lines really there.
        let packed = AskFacts.sessions(.yesterday, words: "", lines: lines(60), matched: 60)
        let shown = packed.components(separatedBy: "\n").count
        expect(shown < 60 && packed.hasSuffix(" Newest \(shown) of 60.") && packed.utf8.count <= AskFacts.maximumBytes,
               "a day of sixty sessions ends “\(packed.suffix(80))” after \(shown) lines", &problems)
        return problems
    }

    private static func busyEventsKeepEvening() -> [String] {
        var problems: [String] = []
        func mac(_ index: Int, _ length: TimeInterval) -> AskEventItem {
            AskEventItem(kind: .mac(title: "Screen locked and unlocked, number \(index)", uncertain: false, found: nil),
                         from: "9:\(10 + index)am", to: "9:\(11 + index)am", length: length)
        }
        let evening = AskEventItem(kind: .breakTaken(name: "Dinner", running: false), from: "7:00pm", to: "8:00pm", length: 3_600)
        let day = AskEventDay(label: "Tue 14 Nov", items: (0..<40).map { mac($0, TimeInterval(30 + $0)) } + [evening],
                              breaks: 1, breakTime: 3_600, answers: 0, pending: 0, macSummary: nil)
        let text = AskFacts.dayEvents(.yesterday, days: [day], total: 1, logFrom: nil, beforeLog: false, absences: [])
        let left = 41 - (text.components(separatedBy: "\n").count - 2)
        expect(text.utf8.count <= AskFacts.maximumBytes && text.contains("Dinner") && text.contains("number 39")
               && !text.contains("number 0") && text.hasSuffix("\n\(left) shorter Mac events left out."),
               "a busy day's events say “\(text)”", &problems)
        return problems
    }

    // MARK: - Setting cards (07-10, 07-11, 07-12, 06-02)

    private static func emailIsCommunication() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            for (value, want) in [("email", AppPurpose.communication), ("mail", .communication), ("e-mail", .communication),
                                  ("chat", .communication), ("AI", .writingAI), ("writing", .writingAI),
                                  ("coding", .coding), ("entertainment", .media), ("video", .media)] {
                let result = f.store.askLookupResult(.proposeSetting(setting: "app category safari", value: value))
                let raw: String?
                if case let .change(_, proposed, _)? = result.offers.first?.kind { raw = proposed } else { raw = nil }
                expect(raw == want.rawValue, "“\(value)” offers \(raw ?? "nothing"): “\(result.text)”", &problems)
            }
        }
    }

    private static func oldCardLeavesNewerSetting() -> [String] {
        AskModelChecks.withFixture { f, problems in
            let prefs = f.engine.store
            let settings = SettingsModel(store: prefs, isTrackingEnabled: true, onChange: {}, onTrackingChanged: { _ in })
            let model = AskModel(store: f.store, settings: settings)
            @MainActor func card(_ setting: String, _ value: String) -> (turn: UUID, offer: AskSettingOffer)? {
                let offers = f.store.askLookupResult(.proposeSetting(setting: setting, value: value)).offers
                guard let offer = offers.first else {
                    problems.append("no card for \(setting) \(value)")
                    return nil
                }
                let turn = AskTurn(question: "Set it", answer: "Ready.", state: .answered, provenance: [], offers: offers)
                model.present(turns: [turn])
                return (turn.id, offer)
            }
            prefs.dailyGoal = 4 * 3_600
            guard let first = card("daily goal", "5h") else { return }
            prefs.dailyGoal = 6 * 3_600
            expect(!model.applyOffer(first.offer.id, in: first.turn) && prefs.dailyGoal == 6 * 3_600
                   && model.turns[0].offers[0].error != nil, "an old card changed a goal set since to \(prefs.dailyGoal)", &problems)

            guard let second = card("daily goal", "5h") else { return }
            expect(model.applyOffer(second.offer.id, in: second.turn), "a fresh card was not applied", &problems)
            prefs.dailyGoal = 7 * 3_600
            expect(!model.undoOffer(second.offer.id, in: second.turn) && prefs.dailyGoal == 7 * 3_600,
                   "Undo on an old card put back \(prefs.dailyGoal)", &problems)

            // Every card still applies and undoes while its setting stands.
            for (setting, value) in [("daily goal", "3h"), ("appearance", "dark"), ("working hours", "on"),
                                     ("menu bar icon", "off"), ("streak minimum", "30m"), ("idle pause", "5m"),
                                     ("celebrate milestones", "off"), ("reminders", "off"), ("break rhythm", "pomodoro"),
                                     ("app category safari", "research"), ("zoom", "120%"), ("density", "compact")] {
                let result = f.store.askLookupResult(.proposeSetting(setting: setting, value: value))
                guard case .change? = result.offers.first?.kind, let made = card(setting, value) else { continue }
                expect(model.applyOffer(made.offer.id, in: made.turn),
                       "\(setting) \(value) was not applied: \(model.turns[0].offers[0].error ?? "")", &problems)
                expect(model.undoOffer(made.offer.id, in: made.turn),
                       "\(setting) \(value) was not undone: \(model.turns[0].offers[0].error ?? "")", &problems)
            }
        }
    }

    private static func cardsSaySideEffects() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            func offer(_ setting: String, _ value: String) -> AskSettingOffer? {
                f.store.askLookupResult(.proposeSetting(setting: setting, value: value)).offers.first
            }
            func clock(_ hour: Int) -> Date { Date(timeIntervalSinceReferenceDate: TimeInterval(hour * 3_600)) }
            let hours = offer("working hours", "on")
            expect(hours?.currentLabel == "Off"
                   && hours?.proposedLabel == "On, " + DateFormats.clockRange(clock(8), clock(18), in: .gmt),
                   "working hours offer \(String(describing: hours?.proposedLabel))", &problems)
            let icon = offer("menu bar icon", "off")
            expect(icon?.proposedLabel == "Off, with the Dock icon always shown",
                   "hiding the menu bar icon offers \(String(describing: icon?.proposedLabel))", &problems)
            expect(offer("app category safari", "research")?.sectionTitle == "App Categories",
                   "an app's category card names \(String(describing: offer("app category safari", "research")?.sectionTitle))",
                   &problems)
            expect(offer("daily goal", "5h")?.sectionTitle == "Sessions & Goals",
                   "the goal card names \(String(describing: offer("daily goal", "5h")?.sectionTitle))", &problems)
        }
    }

    // MARK: - Goals (07-13)

    private static func goalsGiveAmounts() -> [String] {
        var problems = AskDataFixture.with { f, problems in
            let past = f.store.askLookup(.goals(.day(year: 2023, month: 10, day: 5)))
            expect(past.hasPrefix("Thu 5 Oct 2023: 1h of focus during recorded app use, 25% of today's goal of 4h, not met.\n"),
                   "a past day's goal says “\(past)”", &problems)
            let now = f.store.askLookup(.goals(.today))
            expect(now.contains("Today so far: 0m, 0%, not met yet, 4h to go."), "today's goal says “\(now)”", &problems)

            // A goal on a category, as yesterday closed with it.
            let yesterday = f.moment(1, 0)
            f.engine.store.goalResultsByDay = [
                DailyGoalList.dayKey(yesterday, calendar: .current): [
                    DailyGoalResult(goalID: UUID(), target: .category(WorkType.deepWork.rawValue), kind: .target,
                                    amount: 7_200, counted: 3_600, met: false, paused: false)]]
            let text = f.store.askLookup(.goals(.yesterday))
            expect(text.contains("Its other goals: \(WorkType.deepWork.displayName) 1h of 2h, not met"),
                   "yesterday's category goal is missing: “\(text)”", &problems)
        }
        let goals = AskGoals(goal: 14_400, today: 14_400, todayPercent: "100%", period: nil, streakDays: 0, streakSince: nil,
                             streakMinimum: 3_600, bestStreak: 0, earned: [], toEarn: [],
                             others: [AskGoalLine(name: "Coding", achieved: 3_600, goal: 7_200, isTarget: true, isMet: false),
                                      AskGoalLine(name: "Safari", achieved: 2_400, goal: 1_800, isTarget: false, isMet: false)])
        let text = AskFacts.goals(goals)
        expect(text.contains("\nToday's other goals: Coding 1h of 2h, not met yet; Safari 40m of a 30m limit, over it.\n"),
               "other goals read “\(text)”", &problems)
        return problems
    }

    // MARK: - Written notes (07-16)

    private static func noteKeepsFiguresOnNames() -> [String] {
        var problems: [String] = []
        let facts = NoteFacts(kind: .day,
                              lines: ["Day: Wednesday 15 November 2023", "Focus: 3h over 4 sessions",
                                      "Most time went to: Thesis: 1h 40m; Email: 50m; Email review: 30m"],
                              observations: ["1h more focus than your typical day of 2h (the median of 9 days with focus in your last 28)",
                                             "Longest stretch: 45m in Thesis, from 9:13 am"])
        func passes(_ text: String) -> Bool { NoteAudit.passes(WrittenNote(story: text, pattern: "Nothing else."), facts: facts) }
        for fine in ["Thesis took 1h 40m and Email 50m.", "You gave Thesis one hour forty minutes.", "Email review took 30m.",
                     "Thesis led, with a 45m stretch.", "You focused for 3h, mostly on Thesis.", "That was 1h more than your typical day."] {
            expect(passes(fine), "“\(fine)” was refused", &problems)
        }
        for wrong in ["Email took 1h 40m and Thesis 50m.", "You gave Email one hour forty minutes.", "Email took 45m.",
                      "Email review took 50m.", "That was 1h less than your typical day.", "You had less focus than usual."] {
            expect(!passes(wrong), "“\(wrong)” passed", &problems)
        }
        return problems
    }
}
