import Foundation

/// Goal attribution and the Mac tile's printed figures account for all their parts.
enum StoryRailFiguresChecks {
    static let tests: [(String, () -> [String])] = [
        ("The focus calculation and Mac tile each account for every part of their totals",
         figuresAddUp)
    ]

    static func figuresAddUp() -> [String] {
        var problems: [String] = []
        // Today's case: 5h 16m logged, 4h 43m counted, seconds that rounded apart.
        let logged: TimeInterval = 5 * 3_600 + 16 * 60 + 40
        let counted: TimeInterval = 4 * 3_600 + 43 * 60 + 50
        let rounded = GoalAttribution(logged: logged, credited: counted, handsOn: counted)
        if rounded.excluded != 32 * 60 + 50 || rounded.personal + rounded.excluded != rounded.logged {
            problems.append("the disclosure lost time when preserving seconds")
        }
        let mixed = GoalAttribution(logged: 100, credited: 45, handsOn: 45)
        if GoalAttribution.duration(mixed.logged) != "1m 40s" || mixed.excluded != 55 {
            problems.append("the displayed duration hid seconds in a mixed-unit calculation")
        }
        if GoalAttribution.duration(mixed.personal) != "45s" || GoalAttribution.duration(mixed.excluded) != "55s" {
            problems.append("the session row and its VoiceOver label must retain exact credit and exclusions")
        }
        let brief = GoalAttribution(logged: 180, credited: 45, handsOn: 15)
        if brief.personal != 15 || brief.additionalAgent != 30 || brief.excluded != 135 {
            problems.append("sub-minute credit was lost in a longer session")
        }
        let invalid = GoalAttribution(logged: .infinity, credited: .nan, handsOn: .nan)
        if invalid.logged != 0 || invalid.personal != 0 { problems.append("invalid credit was shown") }
        let personal = GoalAttribution(logged: 3600, credited: 2400, handsOn: 2400)
        let combined = GoalAttribution(logged: 3600, credited: 3300, handsOn: 2400)
        if personal.additionalAgent != 0 || personal.excluded != 1200 ||
            combined.personal != 2400 || combined.additionalAgent != 900 || combined.excluded != 300 {
            problems.append("the split double-counted shared time or lost unconfirmed time")
        }
        let rows = StoryRailFigures.macRows(tracked: 4 * 3_600 + 59 * 60 + 40,
                                            insideSessions: 4 * 3_600 + 44 * 60 + 30,
                                            countedFocus: counted)
        if rows.duringFocus != StoryRailFigures.minutes(counted) {
            problems.append("During focus (\(rows.duringFocus)m) was not the goal's figure")
        }
        if rows.duringPauses != 0 || rows.outside != 15 {
            problems.append("pauses \(rows.duringPauses)m and outside \(rows.outside)m, not 0m and 15m")
        }
        if rows.total != rows.duringFocus + rows.duringPauses + rows.outside {
            problems.append("the Mac tile's total was not the sum of its rows")
        }
        // Credit can never exceed the app use it came from.
        let capped = StoryRailFigures.macRows(tracked: 600, insideSessions: 300, countedFocus: 900)
        if capped.duringFocus != 5 || capped.duringPauses != 0 || capped.outside != 5 {
            problems.append("focus beyond the app use inside sessions was not capped: \(capped)")
        }
        return problems
    }
}
