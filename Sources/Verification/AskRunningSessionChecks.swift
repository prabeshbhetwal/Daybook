import Foundation

/// A search reads saved sessions, so a session still running is not in what it
/// finds, though the timer shows it. Ask says so, whenever the range holds
/// today and a session runs, on the answers that come from a search.
enum AskRunningSessionChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Ask says a running session is not counted in word searches over a range holding today",
         searchesNameTheRunningSession),
        ("A long Ask answer keeps the running-session sentence inside the byte cap", sentenceSurvivesTheCap),
    ]

    private static let sentence = " A session running now is not counted until it ends."

    private static func searchesNameTheRunningSession() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            f.engine.start(workType: .deepWork, intent: "Thesis")
            f.clock.advance(20 * 60)

            func says(_ request: AskRequest, _ text: String, _ wantSentence: Bool) {
                let got = f.store.askLookup(request)
                let want = wantSentence ? text + sentence : text
                expect(got == want, "\(request.provenance) says “\(got)”, not “\(want)”", &problems)
            }

            // The timer shows Thesis today, and the search cannot see it.
            says(.focusTotals(.today, words: "thesis"), "No sessions match “thesis” today (Wed 15 Nov).", true)
            says(.focusTotals(.thisWeek, words: "thesis"),
                 "Sessions matching “thesis” this week (13 Nov – 19 Nov): 1h over 1 session on 1 day.", true)
            // A search that finds nothing goes on to the whole record, and says once
            // that it cannot see the session running now.
            says(.findSessions(words: "thesis", .today), "No sessions match “thesis” today. In all your history:\nMon 13 Nov · Thesis · from 9:00am to 10:00am (worked 1h) · note: chapter two outline\nTue 17 Oct · Thesis · from 9:00am to 11:00am (worked 2h)", true)
            says(.findSessions(words: "thesis", .thisWeek), "Mon 13 Nov · Thesis · from 9:00am to 10:00am (worked 1h) · note: chapter two outline", true)
            // App time updates live (and counts active sessions cleanly), so it never claims a running session is uncounted.
            says(.appTime(.thisWeek, app: "safari"), "Safari this week: 1h in front (live frontmost active time; pauses after 3m idle); all during focus; used in 1 session; most in front from 2pm to 3pm (1h).", false)
            says(.appTime(.today, app: "safari"), "Safari today: 0m in front; used in 0 sessions.", false)

            // Ranges that end before today do not hold the session.
            says(.focusTotals(.lastWeek, words: "thesis"), "No sessions match “thesis” last week (6 Nov – 12 Nov).", false)
            says(.findSessions(words: "thesis", .yesterday), "No sessions match “thesis” yesterday. In all your history:\nMon 13 Nov · Thesis · from 9:00am to 10:00am (worked 1h) · note: chapter two outline\nTue 17 Oct · Thesis · from 9:00am to 11:00am (worked 2h)", true)
            says(.appTime(.lastWeek, app: "safari"), "Safari last week: 0m in front; used in 0 sessions.", false)

            // Answers that already count the running session, or take no words, are left alone.
            says(.focusTotals(.today, words: nil), "Today (Wed 15 Nov): 20m focused over 1 session on 1 day; the first session began at 9:13am. Most time went to: Thesis: 20m. By category: Deep work 20m.", false)
            says(.appTime(.today, app: nil), "No app use recorded today.", false)
            says(.bestHours(.today), "Not enough focus today to tell; it needs at least 30m.", false)

            // Once the session ends it is in the record, and the sentence goes.
            expect(f.engine.stop(), "the session did not stop", &problems)
            says(.focusTotals(.today, words: "thesis"),
                 "Sessions matching “thesis” today (Wed 15 Nov): 20m over 1 session on 1 day.", false)
        }
    }

    private static func sentenceSurvivesTheCap() -> [String] {
        var problems: [String] = []
        // The cap includes the sentence, which is kept whole after the cut.
        let cut = AskFacts.capped(String(repeating: "a", count: 2_000), keeping: sentence)
        expect(cut.utf8.count == AskFacts.maximumBytes && cut.hasSuffix("…" + sentence),
               "a cut text is \(cut.utf8.count) bytes and ends “\(cut.suffix(70))”", &problems)
        expect(AskFacts.capped("short", keeping: sentence) == "short" + sentence, "a short text lost its sentence",
               &problems)

        let note = String(repeating: "n", count: 80)
        let hits = (0..<200).map {
            AskSessionLine(day: "Tue 14 Nov", time: "9:00am", name: "Session \($0)", worked: 3_600, note: note)
        }
        let list = AskFacts.sessions(.thisWeek, words: "session", lines: hits, sessionRunning: true)
        expect(list.utf8.count <= AskFacts.maximumBytes && list.hasSuffix(" of 200." + sentence),
               "a cut list is \(list.utf8.count) bytes and ends “\(list.suffix(70))”", &problems)
        let lines = list.components(separatedBy: " Newest ")[0].components(separatedBy: "\n")
        expect(lines.allSatisfy { $0.hasSuffix("note: " + note) } && list.contains(" Newest \(lines.count) of 200."),
               "the cut left a partial line, or the wrong count: “…\(list.suffix(110))”", &problems)

        let days = (0..<100).map { (label: "Day \($0)", focused: 60.0) }
        let totals = AskFacts.focusTotals(.thisWeek, words: "session",
                                          AskTotals(focused: 24_000, sessions: 5, focusedDays: 4,
                                                    best: [AskBest(unit: "day", label: "Tue 14 Nov", focused: 7_500)],
                                                    parts: (name: "day", items: days)),
                                          sessionRunning: true)
        expect(totals.utf8.count <= AskFacts.maximumBytes && totals.hasSuffix(", Day 99 1m." + sentence),
               "a cut total is \(totals.utf8.count) bytes and ends “\(totals.suffix(70))”", &problems)
        return problems
    }
}
