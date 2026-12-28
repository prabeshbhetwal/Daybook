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
}
