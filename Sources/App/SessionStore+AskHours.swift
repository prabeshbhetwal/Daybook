import Foundation

/// The hours of the day Ask's app time names, read from what the screen draws.
extension SessionStore {
    /// Seconds an app was in front in each clock hour of the period, in sessions
    /// and out. Uses `SortedUsage.forEachOverlap` + merged intervals directly
    /// (mathematically identical to `hoursInSession + hoursOutside` on
    /// `HistoryAppLens` without scanning session records or rebuilding `SortedUsage`).
    func askAppHours(bundleID: String, in interval: DateInterval) -> [TimeInterval] {
        var pieces: [DateInterval] = []
        historySortedUsage().forEachOverlap([interval]) { stretch, piece in
            if stretch.bundleID == bundleID { pieces.append(piece) }
        }
        var hours = Array(repeating: TimeInterval(0), count: 24)
        let calendar = Calendar.current
        let limit = HistoryStats.maximumCalendarDaysPerRecord * 25
        for piece in HistoryAppLens.merged(pieces) {
            var cursor = piece.start
            var steps = 0
            while cursor < piece.end, steps < limit {
                steps += 1
                guard let hour = calendar.dateInterval(of: .hour, for: cursor) else { break }
                let next = hour.end > cursor ? hour.end : cursor.addingTimeInterval(3_600)
                let end = min(next, piece.end)
                guard end > cursor else { break }
                hours[calendar.component(.hour, from: hour.start)] += end.timeIntervalSince(cursor)
                cursor = end
            }
        }
        return hours
    }

    /// Seconds recorded in each clock hour of one day: the hours the Story
    /// rail draws for it.
    func askRailHours(on day: Date) -> [TimeInterval] {
        var hours = Array(repeating: TimeInterval(0), count: 24)
        for hour in storyRailDay(on: day).rhythm {
            hours[Calendar.current.component(.hour, from: hour.hour)] += hour.seconds
        }
        return hours
    }
}
