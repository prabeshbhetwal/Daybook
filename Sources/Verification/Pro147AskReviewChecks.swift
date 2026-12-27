import Foundation

/// The second review of Ask Daybook's October 2026 fixes: limits of a past
/// day, a project's list beside its totals, figures swapped between names,
/// and a repeated question answered from an unrelated lookup.
enum Pro147AskReviewChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Ask gives a past day's app limits, and says when a limit cannot be judged", pastLimitsAreGiven),
        ("Ask lists the sessions a project's totals count and no others", projectListsItsOwnSessions),
        ("An Ask answer that swaps two names' times shows the looked-up times instead", swappedTimesAreNotShown),
        ("Ask pairs a time with the name it touches and leaves unclear ones alone", pairsTouchingNames),
        ("Asking Ask again needs a lookup of the same facts", repeatNeedsRelatedLookup),
        ("A written note with the duration before the name is kept when it is right", noteReadsEitherOrder),
    ]

    private typealias Chat = AskChatChecks

    // MARK: - Limits

    private static func pastLimitsAreGiven() -> [String] {
        var problems = AskDataFixture.with { f, problems in
            func limit(_ target: DailyGoalTarget, counted: TimeInterval, met: Bool, paused: Bool? = nil,
                       unjudged: Bool? = nil) -> DailyGoalResult {
                DailyGoalResult(goalID: UUID(), target: target, kind: .limit, amount: 1_800, counted: counted, met: met,
                                paused: paused, unjudged: unjudged)
            }
            f.engine.store.goalResultsByDay = [
                DailyGoalList.dayKey(f.moment(1, 0), calendar: .current): [
                    limit(.app("com.apple.Safari"), counted: 3_000, met: false),
                    limit(.app("com.example.Kept"), counted: 600, met: true),
                    limit(.app("com.example.Resting"), counted: 0, met: false, paused: true),
                    limit(.activity(AppPurpose.media.rawValue), counted: 0, met: false, unjudged: true)]]
            let text = f.store.askLookup(.goals(.yesterday))
            expect(text.contains("Safari 50m of a 30m limit, over it") && text.contains("Kept 10m of a 30m limit, within it")
                   && !text.contains("Resting"), "yesterday's app limits read “\(text)”", &problems)
            expect(text.contains("\(AppPurpose.media.displayName) 0m known of a 30m limit, and Daybook cannot tell whether it was kept"),
                   "yesterday's unjudged limit reads “\(text)”", &problems)
        }
        let goals = AskGoals(goal: 14_400, today: 14_400, todayPercent: "100%", period: nil, streakDays: 0, streakSince: nil,
                             streakMinimum: 3_600, bestStreak: 0, earned: [], toEarn: [],
                             others: [AskGoalLine(name: "Media", achieved: 0, goal: 1_800, isTarget: false, isMet: true, isUnjudged: true),
                                      AskGoalLine(name: "Safari", achieved: 0, goal: 1_800, isTarget: false, isMet: false, isWaiting: true)])
        let text = AskFacts.goals(goals)
        expect(text.contains("cannot tell whether it is kept") && text.contains("Safari has a 30m limit, not worked out yet")
               && !text.contains("within it") && !text.contains("over it"), "unknown limits read “\(text)”", &problems)
        return problems
    }

    // MARK: - Projects

    private static func projectListsItsOwnSessions() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            guard let parser = f.engine.archive.records.first(where: { $0.name == "Parser" }),
                  let project = f.store.createProject(named: "Website"),
                  f.store.assignSession(threadID: parser.threadID, to: project.id) else {
                return problems.append("could not make a project with a session")
            }
            let start = parser.start.addingTimeInterval(-4 * 3_600)
            let ideas = SessionRecord(name: "Website ideas", workType: .deepWork, start: start,
                                      end: start.addingTimeInterval(3_600), workSeconds: 3_600)
            expect(f.engine.archive.append(ideas) == nil, "could not save a session", &problems)
            let totals = f.store.askLookup(.focusTotals(.thisWeek, words: "website"))
            expect(totals.contains(": 1h 30m over 1 session"), "the project's totals say “\(totals)”", &problems)
            let list = f.store.askLookup(.findSessions(words: "website", .thisWeek))
            expect(list.contains("Parser") && !list.contains("Website ideas"), "the project's list says “\(list)”", &problems)
            let detail = f.store.askLookup(.sessionDetail(.thisWeek, words: "website"))
            expect(detail.contains("Parser") && !detail.contains("Website ideas"), "the project's detail says “\(detail)”",
                   &problems)
            let before = f.store.askLookup(.findSessions(words: "website", .lastWeek))
            expect(before.hasPrefix("No sessions assigned to the project “Website” last week. In all your history:\n")
                   && before.contains("Parser") && !before.contains("Website ideas"), "a week without it lists “\(before)”",
                   &problems)
            // Words that name no project still find sessions by their text.
            let ideasList = f.store.askLookup(.findSessions(words: "website ideas", .thisWeek))
            expect(ideasList.contains("Website ideas") && !ideasList.contains("Parser"),
                   "“website ideas” lists “\(ideasList)”", &problems)
        }
    }

    // MARK: - Whose time it is

    private static func swappedTimesAreNotShown() -> [String] {
        Chat.with { _, model, problems in
            @MainActor func answer(_ words: String, _ name: String, _ arguments: [String: String]) -> (shown: String?, fact: String) {
                var fact = ""
                model.responder = { [unowned model] _, show in
                    fact = model.lookup(name: name, arguments: arguments, generation: model.generation)
                    show(words)
                }
                Chat.ask(model, words)
                expect(model.turns.last?.state == .answered && model.turns.last?.question == words,
                       "“\(words)” ended as \(String(describing: model.turns.last?.state))", &problems)
                return (model.turns.last?.answer, fact)
            }
            let month = ["range": "this month"]
            let weeks = ["first": "this week", "second": "last week"]
            for (words, name, arguments) in [("Parser took 1h and Thesis 1h 30m.", "focusTotals", month),
                                             ("You spent 1h on Parser.", "focusTotals", month),
                                             ("- Parser: 60 minutes\n- Thesis: 90 minutes", "focusTotals", month),
                                             ("Last week you focused for 2h 30m.", "compareFocus", weeks)] {
                let got = answer(words, name, arguments)
                expect(got.shown == got.fact && !got.fact.isEmpty, "“\(words)” was shown as “\(got.shown ?? "")”", &problems)
            }
            for (words, name, arguments) in [("Parser took 1h 30m and Thesis 1h.", "focusTotals", month),
                                             ("You spent 90 minutes on Parser, then 1h on Thesis.", "focusTotals", month),
                                             ("This week you focused for 2h 30m, last week 0m.", "compareFocus", weeks)] {
                let got = answer(words, name, arguments)
                expect(got.shown == words, "“\(words)” was replaced by “\(got.shown ?? "")”", &problems)
            }
        }
    }

    private static func pairsTouchingNames() -> [String] {
        var problems: [String] = []
        let cases: [(String, [String])] = [
            ("Xcode 10 minutes and Safari 30 minutes.", ["xcode 10", "safari 30"]),
            ("10m in Xcode, 30m in Safari", ["xcode 10", "safari 30"]),
            ("**Safari**: 1h 5m", ["safari 65"]),
            ("Safari was in front for one hour twenty minutes.", ["safari 80"]),
            ("Xcode took longer than Safari's 30 minutes, at 45 minutes.", ["safari 30"]),
            ("You spent 30m in Safari and Xcode 10m.", ["safari 30", "xcode 10"]),
            // Nothing here says whose the time is by where it stands.
            ("Xcode and Safari took 10m and 30m.", []),
            ("You spent 10m and 30m on Xcode and Safari.", []),
            ("You spent 40m on Xcode and Safari.", []),
            ("Safari took 20m more than Xcode.", []),
            ("Safari beat Xcode by more than 20m.", []),
            ("Xcode, with a 45m stretch.", []),
        ]
        for (text, want) in cases {
            let got = NamedFigures.sentences(text).flatMap { NamedFigures.pairs(of: ["xcode", "safari"], in: $0) }
                .map { "\($0.name) \(Int($0.seconds / 60))" }
            expect(got == want, "“\(text)” gives \(got), not \(want)", &problems)
        }
        let day = AskNamedTime.period("Tue 14 Nov", [60]).spellings
        expect(day.isSuperset(of: ["tuesday", "14 november", "tue 14 nov"]), "a day is written \(day)", &problems)
        let month = AskNamedTime.period("last month (October 2023)", [60]).spellings
        expect(month == ["last month", "october 2023", "october"], "a month is written \(month)", &problems)
        return problems
    }

    private static func repeatNeedsRelatedLookup() -> [String] {
        Chat.with { _, model, problems in
            var tries = 0
            @MainActor func ask(_ words: String, _ name: String, _ arguments: [String: String]) -> String {
                var fact = ""
                tries = 0
                model.responder = { [unowned model] _, show in
                    tries += 1
                    fact = model.lookup(name: name, arguments: arguments, generation: model.generation)
                    show(words)
                }
                Chat.ask(model, "Did I focus this week?")
                return fact
            }
            _ = ask("You focused for 2h 30m.", "focusTotals", Chat.weekTotals)
            expect(model.turns.last?.state == .answered, "the first answer is \(String(describing: model.turns.last))", &problems)
            _ = ask("I found no focus.", "daybookGuide", ["topic": "counting"])
            expect(tries == 2 && model.turns.last?.state == .failed(AskModel.notLookedUp),
                   "after a guide alone, tried \(tries) times, the turn is \(String(describing: model.turns.last))", &problems)
            let other = ask("I found no focus.", "focusTotals", ["range": "last week"])
            expect(!other.isEmpty && model.turns.last?.answer == other,
                   "after another week's lookup the answer is “\(model.turns.last?.answer ?? "")”", &problems)
            let again = ask("I found no focus.", "focusTotals", ["range": "last week"])
            expect(!again.isEmpty && model.turns.last?.answer == again,
                   "asked once more, the other week is taken as proof: “\(model.turns.last?.answer ?? "")”", &problems)
            _ = ask("You did well.", "focusTotals", Chat.weekTotals)
            expect(tries == 1 && model.turns.last?.answer == "You did well.",
                   "after the same lookup the answer is “\(model.turns.last?.answer ?? "")”", &problems)
        }
    }

    // MARK: - Written notes

    private static func noteReadsEitherOrder() -> [String] {
        var problems: [String] = []
        let facts = NoteFacts(kind: .day, lines: ["Day: Wednesday 15 November 2023", "Focus: 1h 15m over 2 sessions",
                                                  "Most time went to: Thesis: 45m; Editing: 30m"], observations: [])
        func passes(_ text: String) -> Bool { NoteAudit.passes(WrittenNote(story: text, pattern: "Nothing else."), facts: facts) }
        for fine in ["Thesis took longer than Editing's 30 minutes, at 45 minutes.", "You gave 45 minutes to Thesis and 30m to Editing.",
                     "Thesis and Editing took 45m and 30m."] {
            expect(passes(fine), "“\(fine)” was refused", &problems)
        }
        for wrong in ["Thesis took longer than Editing's 45 minutes.", "You gave 30 minutes to Thesis and 45m to Editing.",
                      "Of two sessions, Editing took 45m, ahead of Thesis."] {
            expect(!passes(wrong), "“\(wrong)” passed", &problems)
        }
        return problems
    }
}
