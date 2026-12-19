import Foundation

/// Subtract printed totals so rounding never creates or loses a displayed
/// minute. Only extra seconds beyond personal credit belong to the agent.
struct GoalAttribution: Equatable {
    let logged: TimeInterval
    let personal: TimeInterval
    let additionalAgent: TimeInterval
    let excluded: TimeInterval

    init(logged: TimeInterval, credited: TimeInterval, handsOn: TimeInterval) {
        func printed(_ value: TimeInterval) -> TimeInterval {
            TimeInterval(DurationText.wholeSeconds(value) ?? 0)
        }
        self.logged = printed(logged)
        let counted = min(self.logged, printed(credited))
        personal = min(counted, printed(handsOn))
        additionalAgent = counted - personal
        excluded = self.logged - counted
    }
    /// Keep the seconds when they affect the displayed equation.
    static func duration(_ seconds: TimeInterval) -> String {
        let whole = DurationText.wholeSeconds(seconds) ?? 0
        let remainder = whole % 60
        guard whole >= 60 && remainder > 0 else { return DurationText.precise(TimeInterval(whole)) }
        return DurationText.precise(TimeInterval(whole - remainder)) + " \(remainder)s"
    }
}
