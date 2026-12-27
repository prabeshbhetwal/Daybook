import Foundation

/// Local work-pattern figures built only from recorded session times.
/// Copy names counts, denominators and coverage limits. It never claims a
/// cause, and nothing here changes a setting.
enum WorkPatterns {
    static let lookbackWorkingDays = 20
    static let comparisonWorkingDays = 5
    static let experimentWorkingDays = 5
    static let minimumFocusSeconds: TimeInterval = 1_800
    static let minimumWorkingDaysWithFocus = 3
    static let minimumTrustedSessionsForRate = 3
    /// A shorter stretch is a false start or a stray click, and a handful of
    /// them would halve the typical stretch.
    static let minimumStretchSeconds: TimeInterval = 5 * 60
    /// What a day needs inside a two-hour window before it counts as focus
    /// at those hours.
    static let minimumWindowSecondsPerDay: TimeInterval = 15 * 60
    static let minimumStretchesForSuggestion = 5
    static let minimumBreaksForSuggestion = 5
    static let sidecarFileName = "work-patterns.json"
    static let sidecarVersion = 1

    // MARK: - Snapshot

    struct Snapshot: Equatable {
        var generatedAt: Date
        var coverage: Coverage
        var windows: WindowReading
        /// What the charts draw.
        var charts: Charts
        var interruptions: InterruptionComparison
        var suggestions: Suggestions
        var experiment: ExperimentState
        var currentFocusMinutes: Int?
        var currentBreakMinutes: Int?
        var currentRhythmNote: String
        /// The weekdays these figures cover, as `Calendar` numbers them.
        var workingWeekdays: Set<Int>
        var keptFixedDurations: Bool
        var sidecarNote: String?
        var mutationError: String?
    }

    struct Coverage: Equatable {
        var workingDaysConsidered: Int
        var workingDaysWithFocus: Int
        var focusSeconds: TimeInterval
        var savedFocusSeconds: TimeInterval
        var liveFocusSeconds: TimeInterval
        var focusSessionCount: Int
        var trustedPauseSessionCount: Int
        var untrustedPauseSessionCount: Int
        var recordedBreakCount: Int
        var liveFocusContributed: Bool

        var pauseCoverageNote: String {
            if focusSessionCount == 0 {
                if liveFocusContributed {
                    return "No saved focus sessions in this span. Pause times join the rates after the running session is saved."
                }
                return "No saved focus sessions in this span, so pause times cannot be counted."
            }
            if untrustedPauseSessionCount == 0 {
                return "Exact pause times are recorded on all \(focusSessionCount) saved focus sessions."
            }
            return "Exact pause times are recorded on \(trustedPauseSessionCount) of \(focusSessionCount) saved focus sessions. \(untrustedPauseSessionCount) sessions cannot be split, so their pauses and focus seconds are left out of the rates."
        }

        var spanNote: String {
            let saved = "\(workingDaysWithFocus) of \(workingDaysConsidered) working days in this span have recorded focus (\(DurationText.compact(savedFocusSeconds)) across \(focusSessionCount) saved sessions)"
            if liveFocusContributed {
                return saved + ". The running session adds \(DurationText.compact(liveFocusSeconds)), for \(DurationText.compact(focusSeconds)) in total."
            }
            return saved + "."
        }
    }

    struct FocusWindow: Equatable, Identifiable {
        var startHour: Int
        var endHour: Int
        var focusSeconds: TimeInterval
        var spanFocusSeconds: TimeInterval
        var workingDaysWithFocusInWindow: Int
        var workingDaysWithFocus: Int
        var hourFocusSeconds: [TimeInterval]

        var id: String { "\(startHour)-\(endHour)" }

        var title: String {
            DateFormats.wholeHourRange(startHour, endHour)
        }

        var sentence: String {
            let share = spanFocusSeconds > 0
                ? DurationText.compact(focusSeconds) + " of " + DurationText.compact(spanFocusSeconds)
                : DurationText.compact(focusSeconds)
            return "\(title) held \(share) recorded focus, with at least 15 minutes on \(workingDaysWithFocusInWindow) of \(workingDaysWithFocus) working days that have focus."
        }
    }

    struct WindowReading: Equatable {
        var strongest: FocusWindow?
        var hourFocusSeconds: [TimeInterval]
        var withheldReason: String?
    }

    struct Rate: Equatable {
        var interruptionCount: Int
        var focusSeconds: TimeInterval
        var trustedSessionCount: Int
        var sessionCount: Int

        var perFocusHour: Double? {
            guard focusSeconds > 0, trustedSessionCount >= WorkPatterns.minimumTrustedSessionsForRate else {
                return nil
            }
            return Double(interruptionCount) / (focusSeconds / 3_600)
        }

        var sentence: String {
            let hours = DurationText.compact(focusSeconds)
            if trustedSessionCount < WorkPatterns.minimumTrustedSessionsForRate {
                return "\(interruptionCount) pauses in \(hours) of focus from \(trustedSessionCount) of \(sessionCount) sessions with exact pause times. A rate needs at least \(WorkPatterns.minimumTrustedSessionsForRate) such sessions."
            }
            guard let rate = perFocusHour else {
                return "No recorded focus with exact pause times, so a rate cannot be shown."
            }
            return "\(interruptionCount) pauses in \(hours) of focus with exact pause times (\(DurationText.oneDecimal(rate)) per focus hour), from \(trustedSessionCount) of \(sessionCount) sessions."
        }
    }

    struct InterruptionComparison: Equatable {
        var inStrongestWindow: Rate
        var outsideStrongestWindow: Rate
        var recentWorkingDays: Rate
        var previousWorkingDays: Rate
        var recordedBreaksRecent: Int
        var recordedBreaksPrevious: Int
        var coverageNote: String
        var comparisonNote: String
    }

    struct Suggestions: Equatable {
        var focusMinutes: Int?
        var breakMinutes: Int?
        var stretchCount: Int
        var recordedBreakCount: Int
        var excludedUnknownPauseSessions: Int
        var medianStretchSeconds: TimeInterval?
        var medianBreakSeconds: TimeInterval?
        var withheldReason: String?

        var sentence: String {
            let excluded: String
            if excludedUnknownPauseSessions > 0 {
                excluded = " \(excludedUnknownPauseSessions) sessions with unknown pause placement are left out of the stretch figures."
            } else {
                excluded = ""
            }
            if let withheldReason { return withheldReason + excluded }
            guard let focusMinutes, let breakMinutes,
                  let medianStretchSeconds, let medianBreakSeconds else {
                return "Not enough recorded stretches and breaks to suggest lengths." + excluded
            }
            return "Median uninterrupted focus stretch \(DurationText.compact(medianStretchSeconds)) across \(stretchCount) stretches with known pause placement; median recorded break \(DurationText.compact(medianBreakSeconds)) across \(recordedBreakCount) breaks. Suggested lengths: \(focusMinutes) minutes of focus and \(breakMinutes) minutes of break. These stay suggestions until you adopt them." + excluded
        }
    }

    struct SettingsBaseline: Equatable, Codable {
        var breakPreset: String
        var focusMinutes: Int?
        var breakMinutes: Int?
        var pomodoroPreset: String
        var pomodoroFocusMinutes: Int
        var pomodoroBreakMinutes: Int
    }

    struct MetricsBaseline: Equatable, Codable {
        var workingDaysWithFocus: Int
        var focusSeconds: TimeInterval
        var trustedPauseCount: Int
        var trustedFocusSeconds: TimeInterval
        var recordedBreakCount: Int
        var medianStretchSeconds: TimeInterval?
        var trustedThreads: Int? = nil

        /// Pauses for each hour of focus; nil until enough sessions carry
        /// exact pause times.
        var pausesPerFocusHour: Double? {
            guard trustedFocusSeconds > 0,
                  (trustedThreads ?? 0) >= WorkPatterns.minimumTrustedSessionsForRate else { return nil }
            return Double(trustedPauseCount) / (trustedFocusSeconds / 3_600)
        }
    }

    struct ExperimentRecord: Equatable, Codable {
        var version: Int
        var status: String
        var startedAt: Date
        var baselineSettings: SettingsBaseline
        var baselineMetrics: MetricsBaseline
        var keptFixedDurations: Bool
        var reviewedAt: Date?
        var cancelledAt: Date?
        var reviewedMetrics: MetricsBaseline?
        /// The start of the first whole working day observed. nil in an
        /// older experiment, which observes from `startedAt`.
        var observesFrom: Date? = nil
        /// The weekdays it counts, fixed when it starts so its five days
        /// cannot move. nil in an older one: Monday to Friday.
        var weekdays: [Int]? = nil

        static let currentVersion = 1

        /// Its figures keep the rules its stored baseline was counted with.
        var countsAsBefore: Bool { observesFrom == nil }
        var workingWeekdays: Set<Int> { weekdays.map { Set($0) } ?? WorkPatterns.mondayToFriday }
    }

    enum ExperimentPhase: String, Equatable {
        case idle
        case running
        case readyToReview
        case reviewed
        case cancelled
    }

    struct ExperimentState: Equatable {
        var phase: ExperimentPhase
        var startedAt: Date?
        var workingDaysElapsed: Int
        var workingDaysRequired: Int
        /// "Starts on Tuesday", until its first working day arrives.
        var startNote: String? = nil
        var baselineSettings: SettingsBaseline?
        var baselineMetrics: MetricsBaseline?
        var review: ExperimentReview?
        var statusSentence: String
    }

    struct ExperimentReview: Equatable {
        var baseline: MetricsBaseline
        var current: MetricsBaseline
        var sentence: String
    }

    struct CurrentRhythm: Equatable {
        var focusMinutes: Int?
        var breakMinutes: Int?
        var note: String
    }

    // MARK: - Calendar

    static let mondayToFriday: Set<Int> = [2, 3, 4, 5, 6]
    static let habitLookbackDays = 42
    /// Fewer days with focus than this say nothing about which weekdays the
    /// person works.
    static let minimumDaysForWorkingWeek = 10

    /// The weekdays outside the calendar's weekend, wherever the person's
    /// region puts it.
    static func calendarWeekdays(_ calendar: Calendar) -> Set<Int> {
        // 1 January 2023 was a Sunday, weekday 1. Noon exists in every zone.
        let days = (1...7).filter { weekday in
            guard let day = calendar.date(from: DateComponents(year: 2023, month: 1, day: weekday, hour: 12)) else {
                return mondayToFriday.contains(weekday)
            }
            return !calendar.isDateInWeekend(day)
        }
        return days.isEmpty ? mondayToFriday : Set(days)
    }

    /// The weekdays the person works, learned from the last six finished
    /// weeks: those with focus at least half as often as the busiest weekday.
    /// Until ten days hold focus, the calendar's own.
    static func workingWeekdays(records: [SessionRecord], now: Date, calendar: Calendar) -> Set<Int> {
        let today = calendar.startOfDay(for: now)
        guard let from = calendar.date(byAdding: .day, value: -habitLookbackDays, to: today) else {
            return calendarWeekdays(calendar)
        }
        var focus: [Date: TimeInterval] = [:]
        for record in records where record.countsAsFocus && record.end > from && record.start < today {
            var day = calendar.startOfDay(for: max(record.start, from))
            while day < min(record.end, today), let bounds = SessionRecord.dayBounds(day, calendar: calendar) {
                focus[day, default: 0] += record.workSeconds(in: bounds)
                guard bounds.end > day else { break }
                day = bounds.end
            }
        }
        let days = focus.filter { $0.value >= minimumWindowSecondsPerDay }.keys
        guard days.count >= minimumDaysForWorkingWeek else { return calendarWeekdays(calendar) }
        var counts: [Int: Int] = [:]
        for day in days { counts[calendar.component(.weekday, from: day), default: 0] += 1 }
        let busiest = counts.values.max() ?? 0
        return Set(counts.filter { $0.value * 2 >= busiest }.keys)
    }

    /// Every figure here covers working days only, so focus on a day off is in
    /// none of them. `weekdays` nil reads the calendar's own working week.
    static func isWorkingDay(_ date: Date, calendar: Calendar, weekdays: Set<Int>? = nil) -> Bool {
        (weekdays ?? calendarWeekdays(calendar)).contains(calendar.component(.weekday, from: date))
    }

    static func workingDays(endingOn end: Date, count: Int, calendar: Calendar,
                            weekdays: Set<Int>? = nil) -> [Date] {
        let weekdays = weekdays ?? calendarWeekdays(calendar)
        guard count > 0 else { return [] }
        var days: [Date] = []
        var cursor = calendar.startOfDay(for: end)
        var guardCount = 0
        while days.count < count && guardCount < count * 7 + 14 {
            guardCount += 1
            if isWorkingDay(cursor, calendar: calendar, weekdays: weekdays) {
                days.append(cursor)
            }
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return days.reversed()
    }

    static func workingDays(startingOn start: Date, count: Int, calendar: Calendar,
                            weekdays: Set<Int>? = nil) -> [Date] {
        let weekdays = weekdays ?? calendarWeekdays(calendar)
        guard count > 0 else { return [] }
        var days: [Date] = []
        var cursor = calendar.startOfDay(for: start)
        var guardCount = 0
        while days.count < count && guardCount < count * 7 + 14 {
            guardCount += 1
            if isWorkingDay(cursor, calendar: calendar, weekdays: weekdays) {
                days.append(cursor)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return days
    }

    static func workingDaysElapsed(from start: Date, to end: Date, calendar: Calendar,
                                   weekdays: Set<Int>? = nil) -> Int {
        let weekdays = weekdays ?? calendarWeekdays(calendar)
        let startDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        guard endDay >= startDay else { return 0 }
        var count = 0
        var cursor = startDay
        var guardCount = 0
        while cursor <= endDay && guardCount < 40 {
            guardCount += 1
            if isWorkingDay(cursor, calendar: calendar, weekdays: weekdays) { count += 1 }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return count
    }

    /// "9 am", or "09:00" for a reader on a 24-hour clock.
    static func clockHourLabel(_ hour: Int, locale: Locale = .current) -> String {
        DateFormats.wholeHour(hour, locale: locale)
    }

    static func dayBounds(for days: [Date], calendar: Calendar) -> [Date: (start: Date, end: Date)] {
        var bounds: [Date: (start: Date, end: Date)] = [:]
        for day in days {
            if let value = SessionRecord.dayBounds(day, calendar: calendar) {
                bounds[day] = value
            }
        }
        return bounds
    }

    // MARK: - Measure

    static func snapshot(records: [SessionRecord],
                         liveFocus: LiveFocus?,
                         now: Date,
                         calendar: Calendar,
                         rhythm: CurrentRhythm,
                         experiment: ExperimentRecord?,
                         keptFixedDurations: Bool,
                         sidecarNote: String?,
                         mutationError: String?) -> Snapshot {
        let weekdays = workingWeekdays(records: records, now: now, calendar: calendar)
        let days = workingDays(endingOn: now, count: lookbackWorkingDays, calendar: calendar, weekdays: weekdays)
        let bounds = dayBounds(for: days, calendar: calendar)
        let relevant = recordsOverlapping(records, days: days, bounds: bounds)
        let coverage = coverage(records: relevant, liveFocus: liveFocus, days: days,
                                bounds: bounds, now: now, calendar: calendar)
        let hours = hourFocus(records: relevant, liveFocus: liveFocus, days: days,
                              bounds: bounds, now: now, calendar: calendar)
        let windows = windowReading(hourFocusSeconds: hours.totals,
                                    byDay: Array(hours.byDay.values),
                                    coverage: coverage)
        let interruptions = interruptionComparison(records: relevant, days: days, bounds: bounds,
                                                   windows: windows, coverage: coverage,
                                                   calendar: calendar)
        let suggestions = suggestions(records: relevant, days: Set(days), bounds: bounds, calendar: calendar)
        let experimentState = experimentState(record: experiment, now: now, calendar: calendar,
                                              records: records)
        return Snapshot(generatedAt: now,
                        coverage: coverage,
                        windows: windows,
                        charts: charts(records: relevant, liveFocus: liveFocus, days: days,
                                       hours: hours.byDay, bounds: bounds, weekdays: weekdays,
                                       now: now, calendar: calendar),
                        interruptions: interruptions,
                        suggestions: suggestions,
                        experiment: experimentState,
                        currentFocusMinutes: rhythm.focusMinutes,
                        currentBreakMinutes: rhythm.breakMinutes,
                        currentRhythmNote: rhythm.note,
                        workingWeekdays: weekdays,
                        keptFixedDurations: keptFixedDurations,
                        sidecarNote: sidecarNote,
                        mutationError: mutationError)
    }

    struct LiveFocus: Equatable {
        var start: Date
        var workType: WorkType
        var elapsed: (DateInterval) -> TimeInterval

        static func == (lhs: LiveFocus, rhs: LiveFocus) -> Bool {
            lhs.start == rhs.start && lhs.workType == rhs.workType
        }
    }

    static func recordsOverlapping(_ records: [SessionRecord],
                                   days: [Date],
                                   bounds: [Date: (start: Date, end: Date)]) -> [SessionRecord] {
        guard let first = days.first, let last = days.last,
              let start = bounds[first]?.start, let end = bounds[last]?.end else { return [] }
        return records.filter { $0.end > start && $0.start < end }
    }

    static func coverage(records: [SessionRecord],
                         liveFocus: LiveFocus?,
                         days: [Date],
                         bounds: [Date: (start: Date, end: Date)],
                         now: Date,
                         calendar: Calendar) -> Coverage {
        var workingDaysWithFocus = 0
        var savedFocus: TimeInterval = 0
        var liveSeconds: TimeInterval = 0
        var seenFocus = Set<UUID>()
        var untrustedIDs = Set<UUID>()
        var breakIDs = Set<UUID>()
        for day in days {
            guard let dayBounds = bounds[day] else { continue }
            var dayFocus: TimeInterval = 0
            for record in records where record.end > dayBounds.start && record.start < dayBounds.end {
                if record.workType.isBreak {
                    if isTakenBreak(record) { breakIDs.insert(record.id) }
                    continue
                }
                guard record.countsAsFocus else { continue }
                let seconds = record.workSeconds(in: dayBounds)
                guard seconds > 0 else { continue }
                dayFocus += seconds
                savedFocus += seconds
                // By thread, as History counts them: a session continued twice
                // is three records and one session.
                seenFocus.insert(record.threadID)
                if trustedSpans(record) == nil { untrustedIDs.insert(record.threadID) }
            }
            if let liveFocus, liveFocus.workType.countsAsFocus(on: liveFocus.start) {
                let interval = DateInterval(start: dayBounds.start, end: min(dayBounds.end, now))
                if interval.end > interval.start {
                    let live = liveFocus.elapsed(interval)
                    if live > 0 {
                        dayFocus += live
                        liveSeconds += live
                    }
                }
            }
            if dayFocus > 0 { workingDaysWithFocus += 1 }
        }
        _ = calendar
        return Coverage(workingDaysConsidered: days.count,
                        workingDaysWithFocus: workingDaysWithFocus,
                        focusSeconds: savedFocus + liveSeconds,
                        savedFocusSeconds: savedFocus,
                        liveFocusSeconds: liveSeconds,
                        focusSessionCount: seenFocus.count,
                        trustedPauseSessionCount: seenFocus.count - untrustedIDs.count,
                        untrustedPauseSessionCount: untrustedIDs.count,
                        recordedBreakCount: breakIDs.count,
                        liveFocusContributed: liveSeconds > 0)
    }

    private static func hourFocus(records: [SessionRecord],
                                  liveFocus: LiveFocus?,
                                  days: [Date],
                                  bounds: [Date: (start: Date, end: Date)],
                                  now: Date,
                                  calendar: Calendar)
        -> (totals: [TimeInterval], byDay: [Date: [TimeInterval]]) {
        var totals = Array(repeating: TimeInterval(0), count: 24)
        var byDay: [Date: [TimeInterval]] = [:]
        for day in days {
            guard let dayBounds = bounds[day] else { continue }
            var hourSeconds = Array(repeating: TimeInterval(0), count: 24)
            for record in records where record.countsAsFocus
                && record.end > dayBounds.start && record.start < dayBounds.end {
                addHours(from: max(record.start, dayBounds.start),
                         to: min(record.end, dayBounds.end),
                         calendar: calendar,
                         work: { record.workSeconds(in: $0) },
                         into: &hourSeconds)
            }
            if let liveFocus, liveFocus.workType.countsAsFocus(on: liveFocus.start) {
                addHours(from: max(liveFocus.start, dayBounds.start),
                         to: min(now, dayBounds.end),
                         calendar: calendar,
                         work: { slice in liveFocus.elapsed(DateInterval(start: slice.start, end: slice.end)) },
                         into: &hourSeconds)
            }
            for hour in 0..<24 { totals[hour] += hourSeconds[hour] }
            byDay[day] = hourSeconds
        }
        return (totals, byDay)
    }

    private static func addHours(from start: Date, to end: Date, calendar: Calendar,
                                 work: ((start: Date, end: Date)) -> TimeInterval,
                                 into hourSeconds: inout [TimeInterval]) {
        guard end > start else { return }
        HourlyWork.forEachHour(from: start, to: end, calendar: calendar, work: work) { _, hour, seconds in
            if hourSeconds.indices.contains(hour) { hourSeconds[hour] += seconds }
        }
    }

    /// Any two hours in a row, ranked by what a typical day holds in them, so
    /// one long evening is not a habit however much focus it held. A day with
    /// under fifteen minutes there does not count as a day at those hours.
    /// `byDay` is each day's 24 clock hours.
    static func windowReading(hourFocusSeconds: [TimeInterval],
                              byDay: [[TimeInterval]],
                              coverage: Coverage) -> WindowReading {
        let totals = hourFocusSeconds.count == 24 ? hourFocusSeconds : Array(repeating: 0, count: 24)
        if coverage.workingDaysWithFocus < minimumWorkingDaysWithFocus {
            return WindowReading(strongest: nil, hourFocusSeconds: totals,
                                 withheldReason: "A strongest window needs focus on at least \(minimumWorkingDaysWithFocus) working days. This span has \(coverage.workingDaysWithFocus) of \(coverage.workingDaysConsidered).")
        }
        if coverage.focusSeconds < minimumFocusSeconds {
            return WindowReading(strongest: nil, hourFocusSeconds: totals,
                                 withheldReason: "A strongest window needs at least \(DurationText.compact(minimumFocusSeconds)) of recorded focus. This span has \(DurationText.compact(coverage.focusSeconds)).")
        }
        var best: (start: Int, typical: TimeInterval, total: TimeInterval, days: Int)?
        for start in 0..<23 {
            let held = byDay.map { $0.count == 24 ? $0[start] + $0[start + 1] : 0 }
                .filter { $0 >= minimumWindowSecondsPerDay }
            guard held.count >= minimumWorkingDaysWithFocus, let typical = median(held) else { continue }
            let total = totals[start] + totals[start + 1]
            if let best, (typical, total) <= (best.typical, best.total) { continue }
            best = (start, typical, total, held.count)
        }
        guard let best else {
            return WindowReading(strongest: nil, hourFocusSeconds: totals,
                                 withheldReason: "No two neighbouring hours hold 15 minutes of focus on at least \(minimumWorkingDaysWithFocus) working days yet.")
        }
        let window = FocusWindow(startHour: best.start,
                                 endHour: best.start + 2,
                                 focusSeconds: best.total,
                                 spanFocusSeconds: coverage.focusSeconds,
                                 workingDaysWithFocusInWindow: best.days,
                                 workingDaysWithFocus: coverage.workingDaysWithFocus,
                                 hourFocusSeconds: totals)
        return WindowReading(strongest: window, hourFocusSeconds: totals, withheldReason: nil)
    }

    static func interruptionComparison(records: [SessionRecord],
                                       days: [Date],
                                       bounds: [Date: (start: Date, end: Date)],
                                       windows: WindowReading,
                                       coverage: Coverage,
                                       calendar: Calendar) -> InterruptionComparison {
        let recentDays = Array(days.suffix(comparisonWorkingDays))
        let previousDays = Array(days.dropLast(comparisonWorkingDays).suffix(comparisonWorkingDays))
        let recent = rate(records: records, days: recentDays, bounds: bounds, hourRange: nil, calendar: calendar)
        let previous = rate(records: records, days: previousDays, bounds: bounds, hourRange: nil, calendar: calendar)
        let windowHours: Range<Int>? = windows.strongest.map { $0.startHour..<$0.endHour }
        let inWindow = rate(records: records, days: days, bounds: bounds, hourRange: windowHours, calendar: calendar)
        let outside: Rate
        if let windowHours {
            outside = rate(records: records, days: days, bounds: bounds, hourRange: nil,
                           excluding: windowHours, calendar: calendar)
        } else {
            outside = Rate(interruptionCount: 0, focusSeconds: 0, trustedSessionCount: 0, sessionCount: 0)
        }
        let breaksRecent = breakCount(records: records, days: Set(recentDays), calendar: calendar)
        let breaksPrevious = breakCount(records: records, days: Set(previousDays), calendar: calendar)
        let comparison: String
        if windows.strongest == nil {
            comparison = "Window comparison waits until a strongest window can be named from the coverage above."
        } else {
            comparison = "These rates count recorded pauses. They do not say that a window or a pause caused the other figure."
        }
        return InterruptionComparison(inStrongestWindow: inWindow,
                                      outsideStrongestWindow: outside,
                                      recentWorkingDays: recent,
                                      previousWorkingDays: previous,
                                      recordedBreaksRecent: breaksRecent,
                                      recordedBreaksPrevious: breaksPrevious,
                                      coverageNote: coverage.pauseCoverageNote,
                                      comparisonNote: comparison)
    }

    static func rate(records: [SessionRecord],
                     days: [Date],
                     bounds: [Date: (start: Date, end: Date)],
                     hourRange: Range<Int>?,
                     excluding: Range<Int>? = nil,
                     calendar: Calendar) -> Rate {
        var pauses = 0
        var focus: TimeInterval = 0
        var counted: [(record: SessionRecord, focus: TimeInterval, spans: [DateInterval])] = []
        var untrusted = Set<UUID>()
        var sessions = Set<UUID>()
        let daySet = Set(days)
        for record in records where record.countsAsFocus {
            var sessionFocus: TimeInterval = 0
            var sessionCounted = false
            for day in days {
                guard let dayBounds = bounds[day] else { continue }
                guard record.end > dayBounds.start && record.start < dayBounds.end else { continue }
                sessionCounted = true
                sessionFocus += clippedFocus(record, dayBounds: dayBounds, hourRange: hourRange,
                                             excluding: excluding, calendar: calendar)
            }
            guard sessionCounted, sessionFocus > 0 else { continue }
            sessions.insert(record.threadID)
            guard let spans = trustedSpans(record) else {
                untrusted.insert(record.threadID)
                continue
            }
            counted.append((record, sessionFocus, spans))
        }
        // One stretch with unknown pauses leaves its whole session out, as
        // the coverage line counts it.
        for item in counted where !untrusted.contains(item.record.threadID) {
            focus += item.focus
            for span in item.spans {
                if pauseBelongs(span, record: item.record, days: daySet, hourRange: hourRange,
                                excluding: excluding, calendar: calendar) {
                    pauses += 1
                }
            }
        }
        return Rate(interruptionCount: pauses, focusSeconds: focus,
                    trustedSessionCount: sessions.count - untrusted.count, sessionCount: sessions.count)
    }

    private static func clippedFocus(_ record: SessionRecord,
                                     dayBounds: (start: Date, end: Date),
                                     hourRange: Range<Int>?,
                                     excluding: Range<Int>?,
                                     calendar: Calendar) -> TimeInterval {
        if let hourRange {
            return focusSeconds(record, dayBounds: dayBounds, hours: hourRange, calendar: calendar)
        }
        if let excluding {
            let all = record.workSeconds(in: dayBounds)
            let inside = focusSeconds(record, dayBounds: dayBounds, hours: excluding, calendar: calendar)
            return max(0, all - inside)
        }
        return record.workSeconds(in: dayBounds)
    }

    private static func focusSeconds(_ record: SessionRecord,
                                     dayBounds: (start: Date, end: Date),
                                     hours: Range<Int>,
                                     calendar: Calendar) -> TimeInterval {
        var total: TimeInterval = 0
        HourlyWork.forEachHour(from: max(record.start, dayBounds.start),
                               to: min(record.end, dayBounds.end),
                               calendar: calendar,
                               work: record.workSeconds(in:)) { _, hour, seconds in
            if hours.contains(hour) { total += seconds }
        }
        return total
    }

    private static func pauseBelongs(_ span: DateInterval,
                                     record: SessionRecord,
                                     days: Set<Date>,
                                     hourRange: Range<Int>?,
                                     excluding: Range<Int>?,
                                     calendar: Calendar) -> Bool {
        let start = max(span.start, record.start)
        let day = calendar.startOfDay(for: start)
        guard days.contains(day) else { return false }
        let hour = calendar.component(.hour, from: start)
        if let hourRange { return hourRange.contains(hour) }
        if let excluding { return !excluding.contains(hour) }
        return true
    }

    /// A break someone took, or was reminded to. Time away and films are rest,
    /// but nobody chose them as a break.
    static func isTakenBreak(_ record: SessionRecord) -> Bool {
        record.workType.isBreak && record.breakOrigin != .away && record.breakOrigin != .watching
    }

    static func breakCount(records: [SessionRecord], days: Set<Date>, calendar: Calendar) -> Int {
        var ids = Set<UUID>()
        for record in records where isTakenBreak(record) {
            if days.contains(where: { day in
                guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { return false }
                return record.end > bounds.start && record.start < bounds.end
            }) {
                ids.insert(record.id)
            }
        }
        return ids.count
    }

    static func suggestions(records: [SessionRecord],
                            days: Set<Date>,
                            bounds: [Date: (start: Date, end: Date)],
                            calendar: Calendar) -> Suggestions {
        var stretches: [TimeInterval] = []
        var breaks: [TimeInterval] = []
        var excludedSessions = Set<UUID>()
        var seenBreaks = Set<UUID>()
        var seenFocus = Set<UUID>()
        for record in records {
            let overlaps = days.contains { day in
                guard let dayBounds = bounds[day] else { return false }
                return record.end > dayBounds.start && record.start < dayBounds.end
            }
            guard overlaps else { continue }
            if record.workType.isBreak {
                guard isTakenBreak(record), seenBreaks.insert(record.id).inserted else { continue }
                let length = record.end.timeIntervalSince(record.start)
                guard length.isFinite, length > 0, length <= 86_400 else { continue }
                // A break over midnight is still one break.
                let taken = days.reduce(TimeInterval(0)) { total, day in
                    guard let bound = bounds[day] else { return total }
                    return total + max(0, min(record.end, bound.end).timeIntervalSince(max(record.start, bound.start)))
                }
                if taken > 0 { breaks.append(taken) }
                continue
            }
            guard record.countsAsFocus, seenFocus.insert(record.id).inserted else { continue }
            if trustedSpans(record) == nil {
                excludedSessions.insert(record.threadID)
                continue
            }
            stretches.append(contentsOf: uninterruptedStretches(record, days: days, bounds: bounds, calendar: calendar))
        }
        let excluded = excludedSessions.count
        let medianStretch = median(stretches)
        let medianBreak = median(breaks)
        if stretches.count < minimumStretchesForSuggestion {
            return Suggestions(focusMinutes: nil, breakMinutes: nil,
                               stretchCount: stretches.count, recordedBreakCount: breaks.count,
                               excludedUnknownPauseSessions: excluded,
                               medianStretchSeconds: medianStretch, medianBreakSeconds: medianBreak,
                               withheldReason: "Suggested lengths need at least \(minimumStretchesForSuggestion) recorded focus stretches with known pause placement. This span has \(stretches.count).")
        }
        guard let medianStretch, let medianBreak, breaks.count >= minimumBreaksForSuggestion else {
            return Suggestions(focusMinutes: nil, breakMinutes: nil,
                               stretchCount: stretches.count, recordedBreakCount: breaks.count,
                               excludedUnknownPauseSessions: excluded,
                               medianStretchSeconds: medianStretch, medianBreakSeconds: medianBreak,
                               withheldReason: "Suggested lengths need at least \(minimumBreaksForSuggestion) recorded breaks as well as focus stretches. This span has \(breaks.count).")
        }
        let focusMinutes = clamp(Int(min(180, max(10, medianStretch / 60)).rounded()), min: 10, max: 180, step: 5)
        let breakMinutes = clamp(Int(min(30, max(1, medianBreak / 60)).rounded()), min: 1, max: 30, step: 1)
        return Suggestions(focusMinutes: focusMinutes, breakMinutes: breakMinutes,
                           stretchCount: stretches.count, recordedBreakCount: breaks.count,
                           excludedUnknownPauseSessions: excluded,
                           medianStretchSeconds: medianStretch, medianBreakSeconds: medianBreak,
                           withheldReason: nil)
    }

    /// Trusted empty pause lists are one uninterrupted stretch. Unknown pause
    /// placement returns no stretches, and one shorter than `shortest` is not
    /// counted as a stretch.
    static func uninterruptedStretches(_ record: SessionRecord,
                                       days: Set<Date>? = nil,
                                       bounds: [Date: (start: Date, end: Date)] = [:],
                                       calendar: Calendar = Calendar(identifier: .gregorian),
                                       interval: DateInterval? = nil,
                                       shortest: TimeInterval = WorkPatterns.minimumStretchSeconds) -> [TimeInterval] {
        guard record.countsAsFocus, record.workSeconds > 0 else { return [] }
        guard let spans = trustedSpans(record) else { return [] }
        let ordered = spans.sorted { $0.start < $1.start }
        var ranges: [(Date, Date)] = []
        var cursor = record.start
        for span in ordered {
            if span.start > cursor { ranges.append((cursor, span.start)) }
            cursor = max(cursor, span.end)
        }
        if record.end > cursor { ranges.append((cursor, record.end)) }
        return ranges.compactMap { start, end -> TimeInterval? in
            let low = max(start, interval?.start ?? start)
            let high = min(end, interval?.end ?? end)
            guard high > low else { return nil }
            guard let days else {
                let seconds = high.timeIntervalSince(low)
                return seconds >= shortest ? seconds : nil
            }
            // Only the days in the span count, but midnight between two of
            // them does not end a stretch.
            let seconds = days.reduce(TimeInterval(0)) { total, day in
                guard let bound = bounds[day] else { return total }
                return total + max(0, min(high, bound.end).timeIntervalSince(max(low, bound.start)))
            }
            return seconds > 0 && seconds >= shortest ? seconds : nil
        }
    }

    static func trustedSpans(_ record: SessionRecord) -> [DateInterval]? {
        record.exactPausedSpans
    }

    /// `asBefore` counts time away as breaks and the shortest stretches too,
    /// to match a baseline stored under those rules.
    static func metrics(records: [SessionRecord],
                        days: [Date],
                        calendar: Calendar,
                        interval: DateInterval? = nil,
                        asBefore: Bool = false) -> MetricsBaseline {
        let bounds = dayBounds(for: days, calendar: calendar)
        let relevant = recordsOverlapping(records, days: days, bounds: bounds)
        var focusSeconds: TimeInterval = 0
        var daysWithFocus = 0
        var trustedThreads = Set<UUID>()
        var trustedPauses = 0
        var trustedFocus: TimeInterval = 0
        var breakIDs = Set<UUID>()
        var stretches: [TimeInterval] = []
        var seenFocus = Set<UUID>()
        let clips = days.compactMap { day -> (start: Date, end: Date)? in
            guard let dayBounds = bounds[day] else { return nil }
            let start = max(dayBounds.start, interval?.start ?? dayBounds.start)
            let end = min(dayBounds.end, interval?.end ?? dayBounds.end)
            return end > start ? (start, end) : nil
        }
        // The same rule as `rate`: one stretch with unknown pauses leaves its
        // whole session out.
        let untrusted = Set(relevant.filter { record in
            record.countsAsFocus && trustedSpans(record) == nil
                && clips.contains { record.workSeconds(in: $0) > 0 }
        }.map(\.threadID))
        for (clipStart, clipEnd) in clips {
            var dayFocus: TimeInterval = 0
            for record in relevant where record.end > clipStart && record.start < clipEnd {
                if record.workType.isBreak {
                    if asBefore || isTakenBreak(record) { breakIDs.insert(record.id) }
                    continue
                }
                guard record.countsAsFocus else { continue }
                let seconds = record.workSeconds(in: (clipStart, clipEnd))
                dayFocus += seconds
                if let spans = trustedSpans(record), !untrusted.contains(record.threadID) {
                    if seconds > 0 { trustedThreads.insert(record.threadID) }
                    trustedFocus += seconds
                    trustedPauses += spans.filter { $0.start >= clipStart && $0.start < clipEnd }.count
                }
                if seenFocus.insert(record.id).inserted {
                    stretches.append(contentsOf: uninterruptedStretches(
                        record, days: Set(days), bounds: bounds, calendar: calendar, interval: interval,
                        shortest: asBefore ? 0 : minimumStretchSeconds))
                }
            }
            if dayFocus > 0 { daysWithFocus += 1 }
            focusSeconds += dayFocus
        }
        return MetricsBaseline(workingDaysWithFocus: daysWithFocus,
                               focusSeconds: focusSeconds,
                               trustedPauseCount: trustedPauses,
                               trustedFocusSeconds: trustedFocus,
                               recordedBreakCount: breakIDs.count,
                               medianStretchSeconds: median(stretches), trustedThreads: trustedThreads.count)
    }

    /// The start of the first working day after `date`: an experiment compares
    /// five whole days, so the day it is started on is not one of them.
    static func nextWorkingDay(after date: Date, calendar: Calendar, weekdays: Set<Int>) -> Date? {
        guard let tomorrow = SessionRecord.dayBounds(date, calendar: calendar)?.end else { return nil }
        return workingDays(startingOn: tomorrow, count: 1, calendar: calendar, weekdays: weekdays).first
    }

    /// The five working days an experiment observes.
    static func experimentDays(_ record: ExperimentRecord, calendar: Calendar) -> [Date] {
        workingDays(startingOn: record.observesFrom ?? record.startedAt, count: experimentWorkingDays,
                    calendar: calendar, weekdays: record.workingWeekdays)
    }

    static func experimentObservationInterval(_ record: ExperimentRecord, calendar: Calendar) -> DateInterval? {
        let start = record.observesFrom ?? record.startedAt
        guard let last = experimentDays(record, calendar: calendar).last,
              let end = SessionRecord.dayBounds(last, calendar: calendar)?.end, end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    static func experimentState(record: ExperimentRecord?,
                                now: Date,
                                calendar: Calendar,
                                records: [SessionRecord]) -> ExperimentState {
        guard let record else {
            return ExperimentState(phase: .idle, startedAt: nil, workingDaysElapsed: 0,
                                   workingDaysRequired: experimentWorkingDays,
                                   baselineSettings: nil, baselineMetrics: nil, review: nil,
                                   statusSentence: "A five-working-day experiment stays off until you start it. Starting stores a baseline and does not change focus or break lengths. Counting begins on the next working day.")
        }
        let observed = workingDaysElapsed(from: record.observesFrom ?? record.startedAt, to: now,
                                          calendar: calendar, weekdays: record.workingWeekdays)
        if record.status == ExperimentPhase.cancelled.rawValue {
            return ExperimentState(phase: .cancelled, startedAt: record.startedAt,
                                   workingDaysElapsed: observed,
                                   workingDaysRequired: experimentWorkingDays,
                                   baselineSettings: record.baselineSettings,
                                   baselineMetrics: record.baselineMetrics, review: nil,
                                   statusSentence: "The experiment was cancelled. Focus and break lengths were left as they were.")
        }
        let elapsed = min(experimentWorkingDays, observed)
        let days = experimentDays(record, calendar: calendar)
        let interval = experimentObservationInterval(record, calendar: calendar)
        let liveCurrent = metrics(records: records, days: days, calendar: calendar, interval: interval,
                                  asBefore: record.countsAsBefore)
        let current = record.reviewedMetrics ?? liveCurrent
        let review = ExperimentReview(baseline: record.baselineMetrics, current: current,
                                      sentence: reviewSentence(baseline: record.baselineMetrics, current: current))
        if record.status == ExperimentPhase.reviewed.rawValue {
            return ExperimentState(phase: .reviewed, startedAt: record.startedAt,
                                   workingDaysElapsed: elapsed, workingDaysRequired: experimentWorkingDays,
                                   baselineSettings: record.baselineSettings,
                                   baselineMetrics: record.baselineMetrics, review: review,
                                   statusSentence: "Review compares this span with the stored baseline. Lengths change only if you adopt a suggestion.")
        }
        if let interval, now >= interval.end {
            return ExperimentState(phase: .readyToReview, startedAt: record.startedAt,
                                   workingDaysElapsed: elapsed, workingDaysRequired: experimentWorkingDays,
                                   baselineSettings: record.baselineSettings,
                                   baselineMetrics: record.baselineMetrics, review: review,
                                   statusSentence: "Five working days have passed. Review compares recorded figures with the stored baseline. Nothing changes unless you adopt a suggestion.")
        }
        if elapsed == 0, let first = days.first {
            let name = DateFormats.localized("EEEE", in: calendar.timeZone).string(from: first)
            return ExperimentState(phase: .running, startedAt: record.startedAt,
                                   workingDaysElapsed: 0, workingDaysRequired: experimentWorkingDays,
                                   startNote: "Starts on \(name)",
                                   baselineSettings: record.baselineSettings,
                                   baselineMetrics: record.baselineMetrics, review: nil,
                                   statusSentence: "The \(experimentWorkingDays) working days begin on \(name), so each one counts from its start. Focus and break lengths stay as they were at the start.")
        }
        return ExperimentState(phase: .running, startedAt: record.startedAt,
                               workingDaysElapsed: elapsed, workingDaysRequired: experimentWorkingDays,
                               baselineSettings: record.baselineSettings,
                               baselineMetrics: record.baselineMetrics, review: nil,
                               statusSentence: "Experiment running: \(elapsed) of \(experimentWorkingDays) working days. Focus and break lengths stay as they were at the start.")
    }

    static func reviewSentence(baseline: MetricsBaseline, current: MetricsBaseline) -> String {
        let baselineRate = rateText(baseline)
        let currentRate = rateText(current)
        return "Baseline: \(DurationText.compact(baseline.focusSeconds)) focus on \(baseline.workingDaysWithFocus) working days, \(baseline.trustedPauseCount) pauses in \(DurationText.compact(baseline.trustedFocusSeconds)) with exact pause times (\(baselineRate)), \(baseline.recordedBreakCount) recorded breaks. Experiment span: \(DurationText.compact(current.focusSeconds)) focus on \(current.workingDaysWithFocus) working days, \(current.trustedPauseCount) pauses in \(DurationText.compact(current.trustedFocusSeconds)) with exact pause times (\(currentRate)), \(current.recordedBreakCount) recorded breaks. These figures sit side by side; they do not show that the experiment caused a change."
    }

    private static func rateText(_ metrics: MetricsBaseline) -> String {
        metrics.pausesPerFocusHour.map { DurationText.oneDecimal($0) + " per focus hour" } ?? "no rate"
    }

    static func median(_ values: [TimeInterval]) -> TimeInterval? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[mid] }
        return (sorted[mid - 1] + sorted[mid]) / 2
    }

    static func clamp(_ value: Int, min minValue: Int, max maxValue: Int, step: Int) -> Int {
        let stepped = step > 1 ? Int((Double(value) / Double(step)).rounded()) * step : value
        return Swift.min(Swift.max(stepped, minValue), maxValue)
    }

    static func currentRhythm(schedule: BreakSchedule, on date: Date, calendar: Calendar) -> CurrentRhythm {
        let resolved = schedule.preset(on: date, calendar: calendar)
        guard let preset = resolved.preset else {
            return CurrentRhythm(focusMinutes: nil, breakMinutes: nil,
                                 note: "Reminders are off today, so there is no fixed focus or break length. Adopting a suggestion changes the default Custom rhythm.")
        }
        let rhythm = BreakRhythm(preset, custom: schedule.custom)
        if preset == .flow || rhythm.work == nil {
            return CurrentRhythm(focusMinutes: nil, breakMinutes: nil,
                                 note: "Today’s rhythm is Flow, so focus length is chosen as you work. Adopting a suggestion changes the default Custom rhythm.")
        }
        let focus = rhythm.work.map { Int(($0 / 60).rounded()) }
        let brk = rhythm.breakLength.map { Int(($0 / 60).rounded()) }
        let focusText = focus.map { "\($0) minutes" } ?? "no fixed focus length"
        let breakText = brk.map { "\($0) minutes" } ?? "no fixed break length"
        var note = "Current rhythm: \(focusText) of focus, \(breakText) of break."
        if resolved.override != nil {
            note += " A weekday or date override is in force today."
        }
        note += " Adopting a suggestion changes the default Custom rhythm. Pomodoro lengths stay as they are."
        return CurrentRhythm(focusMinutes: focus, breakMinutes: brk, note: note)
    }

    static func pomodoroLengths(preset: PomodoroPreset, custom: PomodoroCustomConfig) -> (focus: Int, brk: Int) {
        switch preset {
        case .classic: return (25, 5)
        case .extended: return (50, 10)
        case .sprint: return (15, 3)
        case .custom:
            let c = custom.clamped()
            return (c.workMinutes, c.shortBreakMinutes)
        }
    }
}
