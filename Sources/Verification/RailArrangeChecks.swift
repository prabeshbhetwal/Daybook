import Foundation

/// Putting the rail's cards in order: where a card lands, which cards move,
/// and what happens to the ones that are hidden.
enum RailArrangeChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A card let go over a place lands in that place", landingFollowsTheCard),
        ("A card moved one place down moves", oneDownMoves),
        ("A hidden card keeps its place while the others are arranged", hiddenCardsStay),
        ("Cards move only while they are being arranged", movesNeedArranging),
        ("A category chart groups its small shares and loses none", slicesAddUp),
        ("The week map draws whole three-hour groups around the hours used", weekMapHours),
    ]

    private static func landingFollowsTheCard() -> [String] {
        var problems: [String] = []
        let frames = (0..<5).map { CGRect(x: 0, y: $0 * 50, width: 220, height: 46) }
        func landing(_ start: Int, _ offset: Double) -> Int {
            StoryTileKind.landing(from: start, top: frames[start].minY + offset, frames: frames)
        }
        expect(landing(1, 26) == 1, "before the next midpoint the card stays, got \(landing(1, 26))", &problems)
        expect(landing(1, 28) == 2, "past the next midpoint the card moves down, got \(landing(1, 28))", &problems)
        expect(landing(3, -78) == 1, "past two midpoints the card moves two up, got \(landing(3, -78))", &problems)
        expect(landing(0, -900) == 0, "above the first card is first, got \(landing(0, -900))", &problems)
        expect(landing(1, 9_000) == 4, "below the last card is last, got \(landing(1, 9_000))", &problems)
        expect(landing(2, .nan) == 2, "an offset that is not a number moves nothing", &problems)
        expect(landing(2, .infinity) == 2, "an endless offset moves nothing", &problems)
        return problems
    }

    /// Dropping a card on the one below used to give back the same order.
    private static func oneDownMoves() -> [String] {
        var problems: [String] = []
        let order = StoryTileKind.allCases
        let moved = StoryTileKind.placing(.focus, at: 1, among: order, in: order)
        expect(moved == [.pomodoro, .focus, .mac, .apps, .rhythm, .streak],
               "one place down should swap the first two, got \(moved)", &problems)
        let last = StoryTileKind.placing(.focus, at: 5, among: order, in: order)
        expect(last.last == .focus, "the last place should be reachable, got \(last)", &problems)
        for kind in order {
            for index in order.indices {
                let result = StoryTileKind.placing(kind, at: index, among: order, in: order)
                expect(result.firstIndex(of: kind) == index && Set(result) == Set(order) && result.count == order.count,
                       "\(kind) at \(index) gave \(result)", &problems)
            }
        }
        return problems
    }

    private static func hiddenCardsStay() -> [String] {
        var problems: [String] = []
        let order = StoryTileKind.allCases
        let visible = order.filter { $0 != .pomodoro }
        let moved = StoryTileKind.placing(.focus, at: 1, among: visible, in: order)
        expect(moved == [.mac, .pomodoro, .focus, .apps, .rhythm, .streak],
               "the hidden Pomodoro card should keep second place, got \(moved)", &problems)
        let back = StoryTileKind.placing(.focus, at: 0, among: visible, in: moved)
        expect(back == order, "putting the card back should give the first order back, got \(back)", &problems)
        let hidden = StoryTileKind.placing(.pomodoro, at: 0, among: visible, in: order)
        expect(hidden == order, "a hidden card cannot be moved, got \(hidden)", &problems)
        return problems
    }

    private static func movesNeedArranging() -> [String] {
        var problems: [String] = []
        let arrangement = StoryRailArrangement()
        let order = StoryTileKind.allCases
        expect(!arrangement.move(.focus, to: 3, visible: order), "a resting rail should refuse a move", &problems)
        expect(arrangement.order == order, "a refused move should change nothing", &problems)
        arrangement.begin()
        expect(arrangement.move(.focus, to: 3, visible: order), "an arranging rail should take the move", &problems)
        expect(arrangement.order.firstIndex(of: .focus) == 3, "got \(arrangement.order)", &problems)
        expect(!arrangement.move(.focus, to: 3, visible: order),
               "a card already in its place has not moved", &problems)
        return problems
    }

    private static func slicesAddUp() -> [String] {
        var problems: [String] = []
        // 36 parts in all, eight categories, largest first.
        let shares = (1...8).reversed().map { part in
            WorkTypeShare(workType: WorkType(rawValue: "chart-\(part)"), seconds: TimeInterval(part * 600),
                          share: Double(part) / 36)
        }
        let slices = FocusShareRing.slices(shares)
        expect(slices.count == 6, "eight categories should draw five and the rest, got \(slices.count)", &problems)
        expect(slices.last?.name == "3 others", "got \(slices.last?.name ?? "none")", &problems)
        let total = slices.reduce(0) { $0 + $1.seconds }
        expect(abs(total - 36 * 600) < 1, "the ring lost time: \(total)", &problems)
        expect(abs((slices.last?.to ?? 0) - 1) < 0.000_001, "the ring should close, ended at \(slices.last?.to ?? 0)", &problems)
        for (slice, next) in zip(slices, slices.dropFirst()) {
            expect(abs(slice.to - next.from) < 0.000_001, "\(slice.name) and \(next.name) should meet", &problems)
        }
        let few = FocusShareRing.slices(Array(shares.prefix(6)))
        expect(few.count == 6 && !few.contains { $0.id == "others" },
               "six categories should each keep a name", &problems)
        return problems
    }

    private static func weekMapHours() -> [String] {
        var problems: [String] = []
        func hours(_ used: [Int]) -> Range<Int> {
            var monday = Array(repeating: TimeInterval(0), count: 24)
            for hour in used { monday[hour] = 60 }
            return WeekFocusMap.hours([monday])
        }
        for (used, expected) in [([], 9..<18), ([9, 16], 9..<18), ([10], 9..<18), ([23], 15..<24),
                                 ([0], 0..<9), ([0, 23], 0..<24), ([8, 19], 6..<21)] as [([Int], Range<Int>)] {
            expect(hours(used) == expected, "hours \(used) should draw \(expected), got \(hours(used))", &problems)
        }
        expect(WeekFocusMap.step(0, peak: 100) == .none, "no focus is no colour", &problems)
        expect(WeekFocusMap.step(1, peak: 100) == .under2h, "a little focus shows", &problems)
        expect(WeekFocusMap.step(100, peak: 100) == .over8h, "the most focus is the strongest", &problems)
        return problems
    }
}
