import Foundation

/// Times a lookup gives to a name, so that an answer cannot give them to
/// another: a session, app or category, or a period.
struct AskNamedTime: Equatable {
    let name: String
    let seconds: [TimeInterval]
    var isPeriod = false

    static func period(_ name: String, _ seconds: [TimeInterval]) -> AskNamedTime {
        AskNamedTime(name: name, seconds: seconds, isPeriod: true)
    }

    /// The ways an answer may write the name, lower-cased: `Tue 14 Nov` as
    /// `tuesday` and `14 november` too, `today (Wed 15 Nov)` as either part,
    /// `October 2023` as `october`.
    var spellings: Set<String> {
        isPeriod ? Self.periodSpellings(name.lowercased()) : [name.lowercased()]
    }

    private static func periodSpellings(_ name: String) -> Set<String> {
        if name.hasSuffix(")"), let open = name.range(of: " (") {
            return periodSpellings(String(name[..<open.lowerBound]))
                .union(periodSpellings(String(name[open.upperBound...].dropLast())))
        }
        var found: Set<String> = [name]
        let parts = name.split(separator: " ").map(String.init)
        if parts.count == 2, months.contains(parts[0]), parts[0] != "may", Int(parts[1]) != nil {
            found.insert(parts[0])
        }
        if parts.count == 3 || parts.count == 4, let weekday = weekdays.first(where: { $0.hasPrefix(parts[0]) }),
           Int(parts[1]) != nil, let month = months.first(where: { $0.hasPrefix(parts[2]) }) {
            let short = parts[1] + " " + parts[2], long = parts[1] + " " + month
            found.formUnion([weekday, short, long, weekday + " " + short, weekday + " " + long, parts[0] + " " + long])
        }
        return found
    }

    private static let weekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                                 "october", "november", "december"]
}

extension AskTotals {
    /// The times these totals name, `range` being the period they are of.
    func named(_ range: AskRange) -> [AskNamedTime] {
        let whole = [focused, app?.total, besideProject?.focused].compactMap { $0 }
        var times = [AskNamedTime.period(range.title, whole)]
        if let dates { times.append(.period(dates, whole)) }
        for item in best { times.append(.period(item.label, [item.focused])) }
        for item in parts?.items ?? [] { times.append(.period(item.label, [item.focused])) }
        for share in Array(top.prefix(5)) + workTypes { times.append(AskNamedTime(name: share.name, seconds: [share.seconds])) }
        if let app { times.append(AskNamedTime(name: app.name, seconds: [app.total])) }
        if let longest {
            times.append(AskNamedTime(name: longest.name, seconds: [longest.worked]))
            times.append(.period(longest.day, [longest.worked]))
        }
        return times
    }
}

extension AskGoals {
    /// The times these goals name.
    var named: [AskNamedTime] {
        var times = [AskNamedTime.period("today", [today, max(0, goal - AskFacts.shownMinutes(today))])]
        if let period, let reached = period.reached { times.append(.period(period.label, [reached])) }
        for line in others { times.append(AskNamedTime(name: line.name, seconds: [line.achieved, line.goal])) }
        return times
    }
}
