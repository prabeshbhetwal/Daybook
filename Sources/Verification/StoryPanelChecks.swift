import Foundation

/// The evidence and layout arithmetic behind the Story rail’s charts and card moves.
enum StoryPanelChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A held card crosses the measured midpoints of uneven neighbours", unevenLanding),
        ("Landing follows the latest frames when a card grows or appears during a drag", changingLanding),
        ("The goal detail puts the most credited sources first", goalsByCredit),
        ("The app strip clips visits to its day and counts overlapping focus once", appDayEvidence),
        ("Only an established window marks the Time of day chart", bestHoursBand),
        ("The streak day’s readout distinguishes today still open from earned", streakMark),
        ("The goal ring and card show the same total with a reconciled minute legend", goalMinutes),
        ("The app strip fits recorded hours and keeps repeated clock hours separate", appStripHours),
    ]

    private static func frames(_ heights: [CGFloat]) -> [CGRect] {
        var top: CGFloat = 0
        return heights.map { height in
            defer { top += height + 12 }
            return CGRect(x: 0, y: top, width: 250, height: height)
        }
    }

    private static func unevenLanding() -> [String] {
        var problems: [String] = []
        let measured = frames([160, 48, 260, 90])
        // The short second card's bottom passes the tall third card’s midpoint
        // (362) at a top of 314. The top passes the first midpoint at 80.
        for (top, expected) in [(80, 1), (79, 0), (250, 1), (314, 1), (315, 2), (1_200, 3)] {
            let actual = StoryTileKind.landing(from: 1, top: CGFloat(top), frames: measured)
            expect(actual == expected, "top \(top) should land at \(expected), got \(actual)", &problems)
        }
        let long = StoryTileKind.landing(from: 2, top: 80, frames: measured)
        expect(long == 1, "a tall held card should stay just below a midpoint it touches, got \(long)", &problems)
        return problems
    }

    private static func changingLanding() -> [String] {
        var problems: [String] = []
        let before = StoryTileKind.landing(from: 1, top: 320, frames: frames([160, 48, 260, 90]))
        let after = StoryTileKind.landing(from: 1, top: 320, frames: frames([160, 48, 300, 90]))
        let inserted = StoryTileKind.landing(from: 2, top: 320, frames: frames([160, 60, 48, 260, 90]))
        let heldGrew = StoryTileKind.landing(from: 2, top: 398, frames: frames([160, 60, 100, 260, 90]))
        expect(before == 2 && after == 1 && inserted == 2 && heldGrew == 3,
               "the current measured heights should govern each landing, got \([before, after, inserted, heldGrew])", &problems)
        return problems
    }

    private static func goalsByCredit() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.storyInteractionStore(for: .storyGoalDetail)
            guard let reading = store.goalReading(on: store.selectedDay, includeSources: true) else {
                return ["the fixture should have a goal reading"]
            }
            let amounts = reading.sourcesByCredit.map(\.credited)
            expect(reading.hasUsageArchive && amounts.count >= 3 && Set(amounts).count > 1,
                   "the goal detail should have multiple sources with differing credit, got \(amounts)", &problems)
            expect(amounts == reading.sources.map(\.credited).sorted(by: >),
                   "the highest credit should come first, got \(amounts)", &problems)
            return problems
        }
    }

    private static func appDayEvidence() -> [String] {
        var problems: [String] = []
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        guard let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)),
              let day = calendar.dateInterval(of: .day, for: date) else { return ["missing fixture day"] }
        func time(_ minute: Int) -> Date { day.start.addingTimeInterval(Double(minute * 60)) }
        let visits = [(-20, 20), (10, 30), (40, 50), (1_370, 1_400)].map { start, end in
            AppUsageSession(bundleID: "test.app", appName: "Sample", start: time(start), end: time(end))
        }
        let focus = [(0, 15), (5, 20), (45, 50)].map { start, end in
            DateInterval(start: time(start), end: time(end))
        }
        let evidence = StoryAppEvidence.clipped(visits, bundleID: "test.app", to: day)
        let reading = StoryAppDay(bounds: day, evidence: evidence, focus: focus)
        expect(reading.visits.map(\.seconds) == [600, 600, 1_200, 1_200],
               "the 23-hour day should clip both ends, got \(reading.visits.map(\.seconds))", &problems)
        expect(reading.focus.count == 2, "overlapping focus spans should merge, got \(reading.focus.count)", &problems)
        expect(reading.longestVisit == 1_200 && reading.shareInFocus == 0.5,
               "25 of 50 recorded minutes should be in focus, got \(String(describing: reading.shareInFocus))", &problems)
        expect(reading.fraction(at: day.end) == 1 && reading.fraction(at: time(690)) == 0.5,
               "the day strip should track elapsed time across the short day", &problems)
        return problems
    }

    private static func bestHoursBand() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let window = WorkPatterns.FocusWindow(startHour: 22, endHour: 24, focusSeconds: 7_200,
                                                  spanFocusSeconds: 18_000, workingDaysWithFocusInWindow: 5,
                                                  workingDaysWithFocus: 7, hourFocusSeconds: [])
            let band = TimeOfDayChart.bestHoursBand(window)
            expect(band == (CGFloat(22) / 24 ..< 1), "the window ends at midnight, got \(String(describing: band))", &problems)
            expect(TimeOfDayChart.bestHoursBand(nil) == nil, "no Insights window should draw no band", &problems)
            return problems
        }
    }

    private static func streakMark() -> [String] {
        var problems: [String] = []
        let date = SelfTest.anchoredNow()
        let open = StoryRailFigures.streakDayLabel(date, met: false, minimum: 1_500, currentFocus: 300)
        let earned = StoryRailFigures.streakDayLabel(date, met: true, minimum: 1_500, currentFocus: 1_500)
        let past = StoryRailFigures.streakDayLabel(date, met: false, minimum: 1_500)
        expect(open.contains("Still open") && earned.contains("Earned") && past.contains("Under"),
               "each state should be distinct on hover and when spoken, got \([open, earned, past])", &problems)
        expect([open, earned, past].allSatisfy { $0.contains(Tokens.dayLabel(date)) },
               "all three marks should name their date", &problems)
        return problems
    }

    private static func goalMinutes() -> [String] {
        var problems: [String] = []
        let twoParts = GoalAttribution(logged: 300, credited: 238, handsOn: 119)
        let split = twoParts.panelCredits
        expect(GoalAttribution.panelDuration(twoParts.counted) == "3m" && split.personal == "2m" && split.agent == "1m",
               "two 119-second credits should share three displayed minutes, got \(split)", &problems)
        let shortAgent = GoalAttribution(logged: 300, credited: 190, handsOn: 170)
        expect(shortAgent.panelCredits.personal == "3m" && shortAgent.panelCredits.agent == "<1m",
               "short agent credit should keep its under-a-minute label, got \(shortAgent.panelCredits)", &problems)
        let underMinute = GoalAttribution(logged: 300, credited: 45, handsOn: 30)
        expect(GoalAttribution.panelDuration(underMinute.counted) == "45s"
               && underMinute.panelCredits.personal == "30s" && underMinute.panelCredits.agent == "15s",
               "sub-minute totals should keep their exact seconds, got \(underMinute.panelCredits)", &problems)
        return problems
    }

    private static func appStripHours() -> [String] {
        var problems: [String] = []
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        guard let sample = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15)),
              let fallback = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)),
              let ordinaryDay = calendar.dateInterval(of: .day, for: sample),
              let longerDay = calendar.dateInterval(of: .day, for: fallback) else {
            return ["missing clock fixtures"]
        }

        let app = "test.app"
        let visitStart = sample.addingTimeInterval(7 * 3_600 + 35 * 60)
        let visit = AppUsageSession(bundleID: app, appName: "Sample", start: visitStart,
                                    end: visitStart.addingTimeInterval(20 * 60))
        let focusEnd = sample.addingTimeInterval(15 * 3_600 + 32 * 60)
        let evidence = StoryAppEvidence.clipped([visit], bundleID: app, to: ordinaryDay)
        let focus = DateInterval(start: focusEnd.addingTimeInterval(-3_600), end: focusEnd)
        let reading = StoryAppDay(bounds: ordinaryDay, evidence: evidence,
                                  focus: [focus], calendar: calendar)
        expect(reading.strip.start == sample.addingTimeInterval(7 * 3_600)
               && reading.strip.end == sample.addingTimeInterval(16 * 3_600),
               "both lanes should set the whole-hour extent, got \(reading.strip)", &problems)
        expect((3...5).contains(reading.ticks.count) && reading.total == 20 * 60,
               "the strip should have 3–5 labels and retain total app use, got \(reading.ticks.count) and \(reading.total)", &problems)

        let late = AppUsageSession(bundleID: app, appName: "Sample",
                                   start: ordinaryDay.end.addingTimeInterval(-10 * 60),
                                   end: ordinaryDay.end.addingTimeInterval(10 * 60))
        let lateEvidence = StoryAppEvidence.clipped([late], bundleID: app, to: ordinaryDay)
        let lateReading = StoryAppDay(bounds: ordinaryDay, evidence: lateEvidence, focus: [], calendar: calendar)
        expect(lateReading.strip.end == ordinaryDay.end && lateReading.strip.duration == 4 * 3_600
               && lateReading.total == 10 * 60 && lateReading.ticks.last == ordinaryDay.end,
               "a brief visit across midnight should fill a four-hour strip ending at that day’s midnight", &problems)

        let first = longerDay.start.addingTimeInterval(75 * 60)
        let second = first.addingTimeInterval(3_600)
        let repeated = [first, second].map {
            AppUsageSession(bundleID: app, appName: "Sample", start: $0, end: $0.addingTimeInterval(600))
        }
        let repeatedEvidence = StoryAppEvidence.clipped(repeated, bundleID: app, to: longerDay)
        let repeatedReading = StoryAppDay(bounds: longerDay, evidence: repeatedEvidence, focus: [], calendar: calendar)
        let gap = repeatedReading.fraction(at: second) - repeatedReading.fraction(at: first)
        expect(calendar.component(.hour, from: first) == calendar.component(.hour, from: second)
               && repeatedReading.strip.duration >= 4 * 3_600 && gap > 0
               && abs(Double(gap) * repeatedReading.strip.duration - 3_600) < 1,
               "the two 1:15 am visits should stay an elapsed hour apart on a strip at least four hours wide",
               &problems)
        return problems
    }
}
