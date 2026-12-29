import Foundation

/// The rail's figures in whole minutes, as they are printed. Each total is
/// the sum of its printed parts and each difference is taken between printed
/// figures, so what the reader adds up on screen always adds up. Seconds
/// rounded separately had a goal of 4h 43m beside "In a focus session 4h 44m"
/// and a "5h" beside parts summing to 4h 59m.
enum StoryRailFigures {
    /// Whole minutes, rounded down as `Tokens.preciseDuration` prints them. A
    /// length no session can have reads as none rather than trapping.
    static func minutes(_ seconds: TimeInterval) -> Int {
        (DurationText.wholeSeconds(seconds) ?? 0) / 60
    }

    /// The top apps tile's explanation: the period and what counts, then how
    /// many apps the list was cut from. `dayLabel` is the tile's trailing
    /// label ("Today", "Yesterday", "Mon 17 Nov").
    static func appsHelp(shown: Int, total: Int, dayLabel: String) -> [HelpEntry] {
        let day = dayLabel == "Today" || dayLabel == "Yesterday" ? dayLabel.lowercased() : "on \(dayLabel)"
        let count = total == 1 ? "The only app you used."
            : shown < total ? "Showing \(shown) of the \(total) apps you used."
            : "All \(total) apps you used."
        return [HelpEntry("What it shows", "Your most-used apps \(day), in and out of focus sessions."),
                HelpEntry("How many", count)]
    }

    static func streakDayLabel(_ day: Date, met: Bool, minimum: TimeInterval,
                               currentFocus: TimeInterval? = nil) -> String {
        let date = Tokens.dayLabel(day)
        let target = Tokens.preciseDuration(minimum)
        if let currentFocus {
            let state = met ? "Earned" : "Still open"
            return "Today, \(date) · \(state) · \(Tokens.preciseDuration(currentFocus)) of \(target) minimum"
        }
        return "\(date) · \(met ? "Met" : "Under") \(target) minimum"
    }

    struct MacRows: Equatable {
        /// The goal's own figure: app use that counted as focus.
        let duringFocus: Int
        /// App use inside a session's span that did not count: its pauses.
        let duringPauses: Int
        let outside: Int
        var total: Int { duringFocus + duringPauses + outside }
    }

    /// Match the sidebar's printed total, including its per-part rounding.
    /// Preserve sub-minute evidence when all the minute buckets are empty.
    static func appUseFacts(_ evidence: StoryUsageBreakdown, handsOn: TimeInterval) -> [String] {
        guard evidence.tracked > 0 else { return [] }
        let rows = macRows(tracked: evidence.tracked, insideSessions: evidence.insideSessions,
                           countedFocus: handsOn)
        let total = rows.total > 0 ? TimeInterval(rows.total * 60) : evidence.tracked
        var facts = ["\(Tokens.preciseDuration(total)) recorded app use"]
        if rows.outside > 0 {
            facts.append("\(Tokens.preciseDuration(TimeInterval(rows.outside * 60))) outside sessions")
        }
        return facts
    }

    /// Recorded app use split three ways that add up to the whole.
    static func macRows(tracked: TimeInterval, insideSessions: TimeInterval,
                        countedFocus: TimeInterval) -> MacRows {
        let focus = min(countedFocus, insideSessions)
        return MacRows(duringFocus: minutes(focus),
                       duringPauses: minutes(max(0, insideSessions - focus)),
                       outside: minutes(max(0, tracked - insideSessions)))
    }
}
