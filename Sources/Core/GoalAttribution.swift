import Foundation

/// Subtract printed totals so rounding never creates or loses a displayed
/// minute. Only extra seconds beyond personal credit belong to the agent.
struct GoalAttribution: Equatable {
    let logged: TimeInterval
    let personal: TimeInterval
    let additionalAgent: TimeInterval
    let excluded: TimeInterval
    var counted: TimeInterval { personal + additionalAgent }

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

    static func panelDuration(_ seconds: TimeInterval) -> String {
        seconds > 0 && seconds < 60 ? DurationText.precise(seconds) : DurationText.compact(seconds)
    }

    /// Split the same complete minutes shown in the centre. When both
    /// parts contain whole minutes, the larger remainder receives any
    /// minute completed by their combined seconds.
    var panelCredits: (personal: String, agent: String) {
        guard personal >= 60 || additionalAgent >= 60 else {
            return (Self.panelDuration(personal), Self.panelDuration(additionalAgent))
        }
        let personalMinutes = floor(personal / 60)
        let agentMinutes = floor(additionalAgent / 60)
        let extra = floor(counted / 60) - personalMinutes - agentMinutes
        let goesToPersonal = additionalAgent < 60 ||
            (personal >= 60 && personal.truncatingRemainder(dividingBy: 60)
                >= additionalAgent.truncatingRemainder(dividingBy: 60))
        func label(_ seconds: TimeInterval, _ minutes: Double) -> String {
            seconds > 0 && seconds < 60 ? "<1m" : DurationText.compact(minutes * 60)
        }
        return (label(personal, personalMinutes + (goesToPersonal ? extra : 0)),
                label(additionalAgent, agentMinutes + (goesToPersonal ? 0 : extra)))
    }

    static func spokenPanelDuration(_ label: String) -> String {
        label == "<1m" ? "Less than one minute" : DurationText.spoken(in: label)
    }
    /// Keep the seconds when they affect the displayed equation.
    static func duration(_ seconds: TimeInterval) -> String {
        let whole = DurationText.wholeSeconds(seconds) ?? 0
        let remainder = whole % 60
        guard whole >= 60 && remainder > 0 else { return DurationText.precise(TimeInterval(whole)) }
        return DurationText.precise(TimeInterval(whole - remainder)) + " \(remainder)s"
    }
}
