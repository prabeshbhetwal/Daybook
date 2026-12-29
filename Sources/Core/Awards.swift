import Foundation

/// The plain figures an award is judged from. Values only, so the composition
/// is pure and a test can hand it a history without an archive behind it.
struct AwardFacts: Equatable {
    /// The daily focus goal in seconds. Zero means no goal is set, and the
    /// goal-based award is withheld rather than judged against nothing.
    var goal: TimeInterval = 0
    /// Goal credit per local day, keyed by start of day. This must be the same
    /// measure the rest of the app calls "goal met" — a day that counts here
    /// and not on Today would be two truths on one screen.
    var goalCreditByDay: [Date: TimeInterval] = [:]
    /// The single longest focus stretch on record, and the day it happened.
    var longestStretch: (seconds: TimeInterval, day: Date)?
    /// Days with any tracked time.
    var activeDays: Int = 0
    /// Total focused time across the whole record.
    var totalFocused: TimeInterval = 0
    var currentStreak: Int = 0
    var bestStreak: Int = 0
    var days: [HistoryDay] = []
    var focusedThisWeek: TimeInterval = 0

    var weekContributionLabel: String? {
        guard focusedThisWeek.isFinite, focusedThisWeek > 0 else { return nil }
        let duration = focusedThisWeek < 60 ? DurationText.precise(focusedThisWeek) : DurationText.compact(focusedThisWeek)
        return "+\(duration) this week"
    }

    static func == (lhs: AwardFacts, rhs: AwardFacts) -> Bool {
        lhs.goal == rhs.goal
            && lhs.goalCreditByDay == rhs.goalCreditByDay
            && lhs.longestStretch?.seconds == rhs.longestStretch?.seconds
            && lhs.longestStretch?.day == rhs.longestStretch?.day
            && lhs.activeDays == rhs.activeDays
            && lhs.totalFocused == rhs.totalFocused
            && lhs.currentStreak == rhs.currentStreak
            && lhs.bestStreak == rhs.bestStreak
            && lhs.days == rhs.days
            && lhs.focusedThisWeek == rhs.focusedThisWeek
    }
}

/// One earned or unearned award. Nothing here is motivational copy: `detail`
/// is the evidence that earned it, and an unearned award states real progress
/// rather than an exhortation.
struct Award: Identifiable, Equatable, Codable {
    let id: String
    let title: String
    /// The short line under the title — a date, a duration, or progress.
    let detail: String
    /// Exactly what was measured, for a reader who wants the method.
    let method: String
    let symbolName: String
    /// Identity colour, taken from the shared app ramp.
    let paletteRank: Int
    let isEarned: Bool
    var progress: Double = 0
    var target: String = ""
    var canBeEarned = true
    var earning: AwardEarning?

    var earnedDayLabel: String {
        guard let earning else { return "" }
        return DateFormats.dayMonth(earning.day, in: earning.timeZoneID.flatMap(TimeZone.init(identifier:)))
    }

    /// One sentence for the moment and the opened medal. A session can locate
    /// an hours milestone, while a day-based award tells the story of its days.
    var earningEvidenceLine: String? {
        guard let earning else { return nil }
        if let hours = Awards.tierHours.first(where: { Awards.tierID($0) == id }) {
            if let name = earning.session?.name {
                let hour = Awards.ordinalHour(hours)
                return "Your \(hour) hour came during \(name.endingInFullStop)"
            }
            if earning.amount != nil { return "You logged \(Awards.hoursLabel(hours)) hours of focus." }
        }
        switch id {
        case "goal-run": return "\(Awards.goalRunTarget) days in a row at your goal."
        case "active-days": return "You recorded time at your Mac on \(Awards.activeDayTarget) different days."
        case "steady-focus": return "You earned at least 30 minutes of goal credit on 10 different days."
        case "credited-day": return "You built up 24 hours of goal credit across your recorded days."
        case "perfect-week": return "You met or kept every goal on \(GoalDayResults.perfectWeekTarget) qualifying days."
        case "longest-stretch":
            if let amount = earning.amount { return "\(DurationText.compact(amount)) of logged focus in one session." }
        default:
            if id.hasPrefix("goal-") {
                let result = symbolName == "hourglass" ? "within this limit" : "at this goal"
                return "\(GoalDayResults.goalRunTarget) days in a row \(result)."
            }
        }
        return nil
    }

    func earningLine(asOf now: Date, calendar: Calendar = .current) -> String {
        if let earningEvidenceLine { return earningEvidenceLine }
        guard earning != nil else { return "" }
        if wasEarned(on: now, calendar: calendar) { return "You earned this medal today." }
        return "You earned this medal on \(earnedDayLabel)."
    }

    func wasEarned(on day: Date, calendar: Calendar = .current) -> Bool {
        guard let earning else { return false }
        var earnedCalendar = calendar
        if let zone = earning.timeZoneID.flatMap(TimeZone.init(identifier:)) { earnedCalendar.timeZone = zone }
        return earnedCalendar.isDate(earning.day, inSameDayAs: day)
    }
}

/// The first qualifying day and the known evidence captured on that day.
struct AwardEarning: Codable, Equatable {
    let day: Date
    var firstDay: Date? = nil
    var amount: TimeInterval? = nil
    var session: Session?
    var timeZoneID: String? = nil

    struct Session: Codable, Equatable {
        // The exact span distinguishes a renamed record from a split head
        // or a merged record that kept the same identity.
        var recordID: UUID? = nil
        var start: Date? = nil
        var end: Date? = nil
        var name: String? = nil
        let seconds: TimeInterval

        private enum CodingKeys: String, CodingKey { case recordID, start, end, seconds }
    }
}

/// Awards are judged from the record. The archive keeps the first earning
/// after the evidence has qualified, including if the goal later changes.
enum Awards {

    /// A run of consecutive local days that met the goal.
    struct GoalRun: Equatable {
        let length: Int
        let start: Date?
        let end: Date?

        static let none = GoalRun(length: 0, start: nil, end: nil)
    }

    static let goalRunTarget = 7
    static let activeDayTarget = 30
    static let tierHours = [10, 50, 100, 250, 500, 1_000]

    static func tierID(_ hours: Int) -> String {
        hours == 100 ? "focused-hours" : "focused-hours-\(hours)"
    }

    static func isFocusTier(_ id: String) -> Bool { tierHours.contains { tierID($0) == id } }

    static func usesClosedGoalResults(_ id: String) -> Bool {
        id == "perfect-week" || (id.hasPrefix("goal-") && id != "goal-run")
    }

    static func nearest(in awards: [Award]) -> Award? {
        let eligible = awards.filter { !$0.isEarned && $0.canBeEarned && !$0.target.isEmpty }
        if let nearest = eligible.max(by: { $0.progress < $1.progress }), nearest.progress > 0 { return nearest }
        return eligible.first { $0.id == tierID(10) } ?? eligible.first
    }

    static func collectionOrder(_ awards: [Award]) -> [Award] {
        awards.sorted { left, right in
            if left.isEarned != right.isEarned { return left.isEarned }
            if left.isEarned {
                return (left.earning?.day ?? .distantPast) > (right.earning?.day ?? .distantPast)
            }
            if left.canBeEarned != right.canBeEarned { return left.canBeEarned }
            return left.progress > right.progress
        }
    }

    static func hoursLabel(_ hours: Int) -> String {
        hours.formatted(.number.locale(Locale(identifier: "en_AU")))
    }

    static func ordinalHour(_ hours: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_AU")
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: hours)) ?? "\(hoursLabel(hours))th"
    }

    /// The longest unbroken run of goal-meeting days, with the dates that
    /// bound it. Days are consecutive by the calendar, so a missing day breaks
    /// the run even when the archive simply holds no record for it.
    static func longestGoalRun(_ facts: AwardFacts,
                               calendar: Calendar = .current) -> GoalRun {
        guard facts.goal > 0 else { return .none }
        let met = facts.goalCreditByDay
            .filter { $0.value >= facts.goal }
            .keys
            .map { calendar.startOfDay(for: $0) }
            .sorted()
        guard !met.isEmpty else { return .none }

        var best = GoalRun(length: 1, start: met[0], end: met[0])
        var runStart = met[0]
        var runLength = 1
        for index in 1..<met.count {
            let previous = met[index - 1]
            let day = met[index]
            let followsOn = calendar.date(byAdding: .day, value: 1, to: previous)
                .map { calendar.isDate($0, inSameDayAs: day) } ?? false
            if followsOn {
                runLength += 1
            } else {
                runStart = day
                runLength = 1
            }
            if runLength > best.length {
                best = GoalRun(length: runLength, start: runStart, end: day)
            }
        }
        return best
    }

    static func all(from facts: AwardFacts, calendar: Calendar = .current) -> [Award] {
        [goalRunAward(facts, calendar: calendar),
         longestStretchAward(facts),
         activeDaysAward(facts),
         steadyFocusAward(facts),
         creditedHoursAward(facts)] + tierHours.map { focusedHoursAward(facts, hours: $0) }
    }

    /// These milestones have no streak requirement. A weekend, a holiday
    /// or a gap in the archive should never reset either one.
    private static func steadyFocusAward(_ facts: AwardFacts) -> Award {
        let days = facts.goalCreditByDay.filter { $0.value >= 30 * 60 }.keys.sorted()
        let count = days.count
        return Award(id: "steady-focus", title: "Ten half-hours",
                     detail: count >= 10 ? "\(count) days with 30m or more"
                        : "\(count) of 10 days with 30m or more",
                     method: "Earn at least 30 minutes of focus credit on ten separate days. The days can be as far apart as you like.",
                     symbolName: "calendar.badge.clock", paletteRank: 2, isEarned: count >= 10,
                     progress: fraction(Double(count), 10), target: "10 days with at least 30m of goal credit",
                     earning: days.dropFirst(9).first.map { AwardEarning(day: $0, firstDay: days.first) })
    }

    private static func creditedHoursAward(_ facts: AwardFacts) -> Award {
        let total = facts.goalCreditByDay.values.reduce(0, +)
        return Award(id: "credited-day", title: "A day of focus",
                     detail: total >= 24 * 3600 ? "\(DurationText.compact(total)) of credit"
                        : "\(DurationText.compact(total)) of 24h credit",
                     method: "Build up 24 hours of daily goal credit across your recorded days. Shared minutes count once.",
                     symbolName: "sun.max", paletteRank: 3, isEarned: total >= 24 * 3600,
                     progress: fraction(total, 24 * 3600), target: "24h of goal credit",
                     earning: crossing(facts.goalCreditByDay.sorted { $0.key < $1.key }.map { ($0.key, $0.value) },
                                       target: 24 * 3600))
    }

    private static func goalRunAward(_ facts: AwardFacts, calendar: Calendar) -> Award {
        let run = longestGoalRun(facts, calendar: calendar)
        let earned = run.length >= goalRunTarget
        let detail: String
        if earned, let start = run.start, let end = run.end {
            detail = "\(dayMonth(start)) – \(dayMonth(end))"
        } else if facts.goal <= 0 {
            detail = "No daily goal set"
        } else {
            detail = "\(run.length) of \(goalRunTarget) days"
        }
        let metDays = facts.goalCreditByDay.filter { facts.goal > 0 && $0.value >= facts.goal }.keys
        let evidence = GoalDayResults.runEvidence(Array(metDays), target: goalRunTarget, calendar: calendar)
        return Award(id: "goal-run",
                     title: "Goal, \(goalRunTarget) days",
                     detail: detail,
                     method: "The longest unbroken run of days that reached your daily goal, "
                           + "measured with the same goal credit as Today.",
                     symbolName: "target",
                     paletteRank: 0, isEarned: earned,
                     progress: fraction(Double(run.length), Double(goalRunTarget)),
                     target: facts.goal > 0 ? "7 days at \(DurationText.compact(facts.goal)) of goal credit" : "7 days at a daily goal",
                     canBeEarned: facts.goal > 0,
                     earning: evidence.earning.map {
                         AwardEarning(day: $0.day, firstDay: $0.firstDay, amount: facts.goalCreditByDay[$0.day])
                     })
    }

    private static func longestStretchAward(_ facts: AwardFacts) -> Award {
        guard let longest = facts.longestStretch, longest.seconds > 0 else {
            return Award(id: "longest-stretch",
                         title: "Longest session",
                         detail: "No focus session recorded yet",
                         method: "The longest single focus session in your local record.",
                         symbolName: "flame",
                         paletteRank: 4,
                         isEarned: false)
        }
        return Award(id: "longest-stretch",
                     title: "Longest session",
                     detail: "\(DurationText.compact(longest.seconds)) · \(dayMonth(longest.day))",
                     method: "The longest single focus session in your local record, "
                           + "counting its focused time and leaving its pauses out.",
                     symbolName: "flame",
                     paletteRank: 4, isEarned: true, progress: 1,
                     earning: AwardEarning(day: longest.day, amount: longest.seconds))
    }

    private static func activeDaysAward(_ facts: AwardFacts) -> Award {
        let earned = facts.activeDays >= activeDayTarget
        let dated = facts.days.filter { $0.tracked > 0 }.sorted { $0.date < $1.date }
        return Award(id: "active-days",
                     title: "\(activeDayTarget) active days",
                     detail: earned
                        ? "\(facts.activeDays) days recorded"
                        : "\(facts.activeDays) of \(activeDayTarget) days",
                     method: "Days with any recorded time at the Mac, for as long as the "
                           + "record goes back.",
                     symbolName: "calendar",
                     paletteRank: 1, isEarned: earned,
                     progress: fraction(Double(facts.activeDays), Double(activeDayTarget)),
                     target: "\(activeDayTarget) days with recorded app use",
                     earning: dated.dropFirst(activeDayTarget - 1).first.map { AwardEarning(day: $0.date) })
    }

    private static func focusedHoursAward(_ facts: AwardFacts, hours: Int) -> Award {
        let target = Double(hours) * 3_600
        let earned = facts.totalFocused >= target
        return Award(id: tierID(hours),
                     title: "\(hoursLabel(hours)) hours focused",
                     detail: earned
                        ? "\(DurationText.compact(facts.totalFocused)) recorded"
                        : "\(DurationText.compact(facts.totalFocused)) of \(hoursLabel(hours))h",
                     method: "Every focus session you have recorded, added together.",
                     symbolName: "hourglass",
                     paletteRank: 3, isEarned: earned,
                     progress: fraction(facts.totalFocused, target), target: "\(hoursLabel(hours))h of logged focus",
                     earning: earned ? crossing(facts.days.map { ($0.date, $0.focused) }, target: target) : nil)
    }

    static func fraction(_ amount: Double, _ target: Double) -> Double {
        min(1, max(0, amount / target))
    }

    static func tierProgress(total: TimeInterval, tier: Int, previous: Int) -> Double {
        fraction(total - Double(previous) * 3_600, Double(tier - previous) * 3_600)
    }

    static func earlierTierProgress(facts: AwardFacts, tier: Int, previous: Int) -> Double {
        tierProgress(total: facts.totalFocused - max(0, facts.focusedThisWeek), tier: tier, previous: previous)
    }

    private static func crossing(_ days: [(Date, TimeInterval)], target: TimeInterval) -> AwardEarning? {
        var total: TimeInterval = 0
        for (day, amount) in days {
            total += amount
            if total >= target { return AwardEarning(day: day, amount: amount) }
        }
        return nil
    }

    // MARK: - Phrasing

    private static func dayMonth(_ date: Date) -> String {
        DateFormats.dayMonth(date)
    }
}
