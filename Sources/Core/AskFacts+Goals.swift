import Foundation

/// An award as the Awards sheet shows it: its title and the line under it.
struct AskAwardLine: Equatable {
    let title: String
    let detail: String
}

/// How many days of a period met the goal, out of the days it has had so far.
/// `label` names the period with its dates: `This week (13 Nov – 19 Nov)`.
struct AskGoalPeriod: Equatable {
    let label: String
    let met: Int
    let days: Int
    /// A single day before today: how much it reached, and that as a share of the goal.
    var reached: TimeInterval?
    var percent: String?
}

/// A goal or limit beside the daily one: on a category, an activity or an app.
struct AskGoalLine: Equatable {
    let name: String
    let achieved: TimeInterval
    let goal: TimeInterval
    /// A goal to reach; otherwise a limit to stay under.
    let isTarget: Bool
    let isMet: Bool
    /// A limit Daybook cannot judge: some use had no known activity and could have broken it.
    var isUnjudged = false
    /// A past day's limit whose day has not been worked out yet.
    var isWaiting = false
}

/// What `goals` says, all read by the store: the goal and today's goal credit
/// (`todayPercent` as the Story's goal tile words it), the days the period
/// met the goal, the streak on the store's clock (`streakSince` is the day it
/// began, as `askDay` says it, and nil when there is none) and the awards.
struct AskGoals: Equatable {
    let goal: TimeInterval
    let today: TimeInterval
    let todayPercent: String
    let period: AskGoalPeriod?
    let streakDays: Int
    let streakSince: String?
    let streakMinimum: TimeInterval
    let bestStreak: Int
    let earned: [AskAwardLine]
    let toEarn: [AskAwardLine]
    /// The other goals of the day asked about, or of today.
    var others: [AskGoalLine] = []
}

extension AskFacts {
    /// One line each for the goal with today's progress, the period when one
    /// was asked about, the streak and the awards. The awards come last, so a
    /// cap cuts them before the figures.
    static func goals(_ goals: AskGoals) -> String {
        let progress = goals.today >= goals.goal
            ? "Today: \(DurationText.compact(goals.today)), met."
            : "Today so far: \(DurationText.compact(goals.today)), \(goals.todayPercent), not met yet, "
                + "\(DurationText.compact(goals.goal - shownMinutes(goals.today))) to go."
        var lines = ["Daily goal: \(DurationText.compact(goals.goal)) of focus during recorded app use. \(progress)"]
        // A day asked about comes before today, which the question was not about.
        let pastDay = goals.period.flatMap { period in period.reached.map { (period, $0) } }
        if let (period, reached) = pastDay {
            lines.insert("\(period.label): \(DurationText.compact(reached)) of focus during recorded app use, "
                         + "\(period.percent.map { $0 + " of " } ?? "against ")today's goal of \(DurationText.compact(goals.goal)), "
                         + "\(period.met > 0 ? "met" : "not met").", at: 0)
        }
        if !goals.others.isEmpty {
            let whose = pastDay == nil ? "Today's other goals" : "Its other goals"
            lines.append("\(whose): " + goals.others.map { goalText($0, over: pastDay != nil) }.joined(separator: "; ") + ".")
        }
        if let period = goals.period, pastDay == nil {
            lines.append("\(period.label): met on \(period.met) of \(count(period.days, "day")), against today's goal.")
        }
        let minimum = DurationText.compact(goals.streakMinimum)
        let longest = "Longest: \(count(goals.bestStreak, "day"))."
        if let since = goals.streakSince, goals.streakDays > 0 {
            lines.append("Current streak: \(count(goals.streakDays, "day")) with at least \(minimum) of focus, "
                         + "since \(since). \(longest)")
        } else {
            lines.append("No current streak: a day counts at \(minimum) of focus. \(longest)")
        }
        var awards = [goals.earned.isEmpty ? "No awards earned yet." : "Awards earned: \(awardList(goals.earned))."]
        if !goals.toEarn.isEmpty { awards.append("Still to earn: \(awardList(goals.toEarn)).") }
        lines.append(awards.joined(separator: " "))
        return capped(lines.joined(separator: "\n"))
    }

    /// `Deep work 1h of 2h, not met yet`, `Safari 40m of a 30m limit, over`.
    private static func goalText(_ line: AskGoalLine, over: Bool) -> String {
        let used = DurationText.compact(line.achieved), goal = DurationText.compact(line.goal)
        if line.isWaiting { return "\(line.name) has a \(goal) limit, not worked out yet" }
        if line.isUnjudged {
            return "\(line.name) \(used) known of a \(goal) limit, and Daybook cannot tell whether it \(over ? "was" : "is") kept"
        }
        guard line.isTarget else { return "\(line.name) \(used) of a \(goal) limit, \(line.isMet ? "within it" : "over it")" }
        return "\(line.name) \(used) of \(goal), \(line.isMet ? "met" : over ? "not met" : "not met yet")"
    }

    private static func awardList(_ awards: [AskAwardLine]) -> String {
        awards.map { $0.detail.isEmpty ? $0.title : "\($0.title) (\($0.detail))" }.joined(separator: "; ")
    }
}
