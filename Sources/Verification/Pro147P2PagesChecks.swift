import Foundation

/// The figures and words of the History, Insights and Awards pages.
enum Pro147P2PagesChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A History day whose session came in parts says its total", dayTotal),
        ("A search's chart ends at the last day searched and says what its highest bar stands for", chartEnd),
        ("The search field shows each example once, then rests on the general prompt", promptRests),
        ("Counts of a thousand sessions or more are grouped", groupedCounts),
        ("An award not yet earned says how far there is to go", awardTargets),
        ("The focus path begins and ends each step at its tier thresholds", awardPath),
        ("Insights draws an average from two focus days on", averageLine),
        ("The first day bar has a date unless a week's own date would touch it", firstDate),
        ("Focus and break lengths are written with their names", lengthWords),
    ]

    private static func dayTotal() -> [String] {
        let start = SelfTest.base
        func shows(stretches: Int) -> Bool {
            let session = DaySession(id: UUID(), threadID: UUID(), name: "Refactor", workType: .deepWork, start: start,
                                     end: start.addingTimeInterval(9_000), worked: 7_500, stretches: stretches,
                                     spans: [], isRunning: false)
            return HistoryDayHeader.showsTotal(day: JournalDay(date: start, focused: 7_500, tracked: 0, sessions: 1),
                                               rows: [.session(session)])
        }
        var problems: [String] = []
        expect(shows(stretches: 2), "a session in two parts leaves its day without a total", &problems)
        expect(!shows(stretches: 1), "a session in one part has its figure said twice", &problems)
        return problems
    }

    private static func chartEnd() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let day: TimeInterval = 86_400
            let today = SelfTest.base, first = today.addingTimeInterval(-30 * day)
            let past = DateInterval(start: today.addingTimeInterval(-14 * day), duration: 7 * day)
            expect(HistoryResultChart.lastDay(firstDay: first, today: today, searched: nil) == today,
                   "a search with no period does not end today", &problems)
            expect(HistoryResultChart.lastDay(firstDay: first, today: today, searched: past)
                       == past.end.addingTimeInterval(-1), "a past period's chart does not end with it", &problems)
            let ahead = DateInterval(start: today.addingTimeInterval(-day), duration: 7 * day)
            expect(HistoryResultChart.lastDay(firstDay: first, today: today, searched: ahead) == today,
                   "a period still running draws days to come", &problems)
            let values = [first: HistoryResultChart.Value(primary: 5_400, secondary: 300),
                          today: HistoryResultChart.Value(primary: 600, secondary: 0)]
            expect(HistoryResultChart.scaleLabel(values) == "Most \(Tokens.duration(5_700))",
                   "the scale reads \(HistoryResultChart.scaleLabel(values) ?? "nothing")", &problems)
            expect(HistoryResultChart.scaleLabel([:]) == nil, "an empty chart has a scale", &problems)
            return problems
        }
    }

    private static func promptRests() -> [String] {
        MainActor.assumeIsolated {
            let step = HistoryFindBar.exampleSeconds
            let shown = [0, 1, 2, 3, 4, 500].map { HistoryFindBar.promptIndex(after: Double($0) * step, of: 3) }
            return shown == [0, 1, 2, 0, 0, 0] ? [] : ["the prompts ran \(shown)"]
        }
    }

    private static func groupedCounts() -> [String] {
        let count = 1_052, grouped = count.formatted(.number.locale(.current))
        let line = NoteFacts.figuresLine(focused: 3_600, sessions: count, goal: 0, goalCredit: 0)
        return line.hasSuffix("\(grouped) sessions") ? [] : ["the line reads “\(line)”"]
    }

    private static func awardTargets() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: SelfTest.base)
        var credit: [Date: TimeInterval] = [:]
        for index in 0..<7 { credit[calendar.date(byAdding: .day, value: index, to: day) ?? day] = 1_800 }
        let facts = AwardFacts(goal: 0, goalCreditByDay: credit, longestStretch: nil, activeDays: 7,
                               totalFocused: 51_600, currentStreak: 0, bestStreak: 0)
        let details = Dictionary(uniqueKeysWithValues: Awards.all(from: facts, calendar: calendar).map { ($0.id, $0.detail) })
        for (id, wanted) in [("active-days", "7 of 30 days"), ("focused-hours", "14h 20m of 100h"),
                             ("steady-focus", "7 of 10 days with 30m or more"),
                             ("credited-day", "3h 30m of 24h credit")] {
            expect(details[id] == wanted, "\(id) reads “\(details[id] ?? "nothing")”, not “\(wanted)”", &problems)
        }
        return problems
    }

    private static func awardPath() -> [String] {
        var problems: [String] = []
        let before = Awards.tierProgress(total: 50 * 3_600 - 1, tier: 100, previous: 50)
        let at = Awards.tierProgress(total: 100 * 3_600, tier: 100, previous: 50)
        let after = Awards.tierProgress(total: 100 * 3_600 + 1, tier: 100, previous: 50)
        expect(before == 0 && at == 1 && after == 1, "the step should stay within its bounds, got \(before), \(at), \(after)", &problems)
        return problems
    }

    private static func averageLine() -> [String] {
        func line(_ hours: [Double]) -> TimeInterval? {
            let days = hours.enumerated().map { index, worked in
                WorkPatterns.Charts.Day(date: SelfTest.base.addingTimeInterval(Double(index) * 86_400),
                                        seconds: worked * 3_600, isToday: index == hours.count - 1)
            }
            return WorkPatterns.Charts(days: days, categories: [], weekdayHours: [], stretches: []).averageLine
        }
        var problems: [String] = []
        expect(line([2, 0, 5]) == nil, "one finished focus day has an average line", &problems)
        expect(line([2, 4, 5]) == 3 * 3_600, "two focus days average \(String(describing: line([2, 4, 5])))", &problems)
        return problems
    }

    private static func firstDate() -> [String] {
        MainActor.assumeIsolated {
            let calendar = SelfTest.gregorian
            guard let monday = calendar.nextDate(after: SelfTest.base, matching: DateComponents(hour: 12, weekday: 2),
                                                 matchingPolicy: .nextTime) else { return ["no Monday"] }
            func dated(_ offsets: [Int]) -> Bool {
                let days = offsets.compactMap { calendar.date(byAdding: .day, value: $0, to: monday) }
                    .map { WorkPatterns.Charts.Day(date: $0, seconds: 3_600, isToday: false) }
                return DayFocusBars.datesFirstDay(days, calendar: calendar)
            }
            var problems: [String] = []
            expect(dated([0, 1, 2, 3, 4, 7, 8]), "a Monday at the start has no date", &problems)
            expect(!dated([3, 4, 7, 8, 9, 10, 11]), "a Thursday's date runs into Monday's", &problems)
            expect(dated([0]), "a single day has no date", &problems)
            expect(!dated([]), "no days have a date", &problems)
            return problems
        }
    }

    private static func lengthWords() -> [String] {
        MainActor.assumeIsolated {
            let text = WorkPatternsView.lengthText(focus: 50, rest: 5)
            return text == "50m focus · 5m break" ? [] : ["a pair of lengths reads “\(text)”"]
        }
    }
}
