import Foundation

/// What Stop and Undo ask of automatic sessions: nothing starts by itself
/// until the person has clearly moved on, which is ten minutes in a row
/// without a work app in front (`FocusConstants.automaticStartHold`). Time in
/// other apps, on a break, away, asleep or with Daybook closed all count. A work
/// app left in front without typing does not: the store moves `since` on for it
/// (`SessionStore.keepHoldForWorkAppInFront`).
enum AutomaticStartHold {
    /// The rule, as it is said wherever Stop and Undo are explained.
    static let rule = "Nothing starts by itself until you have been away from your work apps for 10 minutes."

    /// Whether that has happened since `since`. `isWork` says whether an app
    /// could start a session.
    static func isOver(since: Date, at moment: Date, usage: [AppUsageSession], endOrdered: Bool,
                       isWork: (String) -> Bool) -> Bool {
        var known: [String: Bool] = [:]
        var visits: [DateInterval] = []
        for session in usage.reversed() {
            guard session.end > since else {
                if endOrdered { break }
                continue
            }
            let start = max(session.start, since), end = min(session.end, moment)
            guard end > start else { continue }
            let works = known[session.bundleID] ?? isWork(session.bundleID)
            known[session.bundleID] = works
            if works { visits.append(DateInterval(start: start, end: end)) }
        }
        var quietSince = since
        for visit in visits.sorted(by: { $0.start < $1.start }) {
            if visit.start.timeIntervalSince(quietSince) >= FocusConstants.automaticStartHold { return true }
            quietSince = max(quietSince, visit.end)
        }
        return moment.timeIntervalSince(quietSince) >= FocusConstants.automaticStartHold
    }
}
