import Foundation

extension WorkPatterns {
    /// The figures Insights draws, taken from the same records, days and live
    /// session as its sentences. The days and the categories each add up to
    /// `Coverage.focusSeconds`, so a chart never disagrees with the words
    /// beside it.
    struct Charts: Equatable {
        struct Day: Equatable, Identifiable {
            var date: Date
            var seconds: TimeInterval
            /// Today is still going, so it is drawn but never averaged.
            var isToday: Bool
            var id: Date { date }
        }

        /// How many uninterrupted stretches fell in a range of minutes.
        struct StretchBin: Equatable, Identifiable {
            var lowerMinutes: Int
            /// nil: no upper limit.
            var upperMinutes: Int?
            var count: Int
            var id: Int { lowerMinutes }

            var label: String {
                upperMinutes.map { "\(lowerMinutes)–\($0)" } ?? "\(lowerMinutes)+"
            }

            func contains(_ seconds: TimeInterval) -> Bool {
                let minutes = seconds / 60
                return minutes >= Double(lowerMinutes) && upperMinutes.map { minutes < Double($0) } ?? true
            }
        }

        /// Every working day in the span, oldest first.
        var days: [Day]
        /// Focus by category, largest first.
        var categories: [WorkTypeShare]
        /// Monday to Friday, each holding 24 clock hours.
        var weekdayHours: [[TimeInterval]]
        var stretches: [StretchBin]

        /// Focus on a typical day that has any. Finished days only, unless
        /// today is all there is.
        var focusPerDay: TimeInterval? {
            Self.average(days.filter { !$0.isToday }) ?? Self.average(days)
        }

        /// How the last five finished working days compare with the five
        /// before. nil until both have enough days with focus.
        var focusPerDayChange: TimeInterval? {
            let finished = days.filter { !$0.isToday }
            let recent = Array(finished.suffix(WorkPatterns.comparisonWorkingDays))
            let previous = Array(finished.dropLast(WorkPatterns.comparisonWorkingDays)
                .suffix(WorkPatterns.comparisonWorkingDays))
            let enough = WorkPatterns.minimumWorkingDaysWithFocus
            guard recent.filter({ $0.seconds > 0 }).count >= enough,
                  previous.filter({ $0.seconds > 0 }).count >= enough,
                  let now = Self.average(recent), let before = Self.average(previous) else { return nil }
            return now - before
        }

        private static func average(_ days: [Day]) -> TimeInterval? {
            let focused = days.filter { $0.seconds > 0 }
            guard !focused.isEmpty else { return nil }
            return focused.reduce(0) { $0 + $1.seconds } / Double(focused.count)
        }
    }

    /// Upper edges, in minutes, of the stretch chart's columns.
    static let stretchEdges = [15, 30, 45, 60, 90]

    /// `hours` is each day's 24 clock hours, as the strongest window reads them.
    static func charts(records: [SessionRecord],
                       liveFocus: LiveFocus?,
                       days: [Date],
                       hours: [Date: [TimeInterval]],
                       bounds: [Date: (start: Date, end: Date)],
                       now: Date,
                       calendar: Calendar) -> Charts {
        let today = calendar.startOfDay(for: now)
        var chartDays: [Charts.Day] = []
        var categories: [WorkType: TimeInterval] = [:]
        var weekdayHours = Array(repeating: Array(repeating: TimeInterval(0), count: 24), count: 5)
        for day in days {
            guard let dayBounds = bounds[day] else { continue }
            var total: TimeInterval = 0
            for record in records where record.workType.countsAsFocus
                && record.end > dayBounds.start && record.start < dayBounds.end {
                let seconds = record.workSeconds(in: dayBounds)
                guard seconds > 0 else { continue }
                total += seconds
                categories[record.workType, default: 0] += seconds
            }
            let liveEnd = min(dayBounds.end, now)
            if let liveFocus, liveFocus.workType.countsAsFocus, liveEnd > dayBounds.start {
                let seconds = liveFocus.elapsed(DateInterval(start: dayBounds.start, end: liveEnd))
                if seconds > 0 {
                    total += seconds
                    categories[liveFocus.workType, default: 0] += seconds
                }
            }
            chartDays.append(Charts.Day(date: day, seconds: total, isToday: day == today))
            let weekday = calendar.component(.weekday, from: day) - 2
            if weekdayHours.indices.contains(weekday), let dayHours = hours[day], dayHours.count == 24 {
                for hour in 0..<24 { weekdayHours[weekday][hour] += dayHours[hour] }
            }
        }
        return Charts(days: chartDays,
                      categories: WorkTypeShare.shares(from: categories),
                      weekdayHours: weekdayHours,
                      stretches: stretchBins(recordedStretches(records: records, days: Set(days),
                                                               bounds: bounds, calendar: calendar)))
    }

    /// Every uninterrupted focus stretch in the span whose pauses are known.
    static func recordedStretches(records: [SessionRecord],
                                  days: Set<Date>,
                                  bounds: [Date: (start: Date, end: Date)],
                                  calendar: Calendar) -> [TimeInterval] {
        var seen = Set<UUID>()
        return records.flatMap { record -> [TimeInterval] in
            guard record.workType.countsAsFocus, seen.insert(record.id).inserted else { return [] }
            return uninterruptedStretches(record, days: days, bounds: bounds, calendar: calendar)
        }
    }

    static func stretchBins(_ stretches: [TimeInterval]) -> [Charts.StretchBin] {
        let lowers = [0] + stretchEdges
        let uppers: [Int?] = stretchEdges.map(Optional.some) + [nil]
        return zip(lowers, uppers).map { lower, upper in
            var bin = Charts.StretchBin(lowerMinutes: lower, upperMinutes: upper, count: 0)
            bin.count = stretches.filter { bin.contains($0) }.count
            return bin
        }
    }
}
