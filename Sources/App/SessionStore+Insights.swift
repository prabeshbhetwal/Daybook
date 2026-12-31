import Foundation

/// One range of evidence-backed statements for the Insights canvas. Optional
/// values are deliberate: absence means the source did not establish a claim,
/// never that the missing measure was zero.
struct InsightSurface: Equatable {
    let range: InsightRange
    let pace: Insight?
    let rhythm: Insight?
    let quality: Insight?
    let continuity: Insight?
    /// Where each category lands in the day: "Deep work 9 am – 11 am; Meetings
    /// 2 pm – 4 pm". Nil until a category has half an hour of evidence.
    var categories: Insight? = nil
    private let rangeEvidence: Bool

    var hasEvidence: Bool {
        pace != nil || rhythm != nil || quality != nil || continuity != nil || categories != nil
    }

    var hasRangeEvidence: Bool { rangeEvidence }

    static let insufficientEvidenceCopy =
        "Keep using Daybook; patterns appear once there is enough comparable history."

    static func empty(range: InsightRange) -> InsightSurface {
        InsightSurface(range: range, pace: nil, rhythm: nil,
                       quality: nil, continuity: nil, rangeEvidence: false)
    }

    /// Builds presentation copy from canonical facts only. `DailyGoal` owns the
    /// historical sample gate, `Rhythm` owns the non-zero hourly evidence,
    /// `FocusQuality` owns focus composition, and the caller supplies an
    /// optional like-for-like previous-period total.
    static func make(range: InsightRange,
                     goal: GoalProgress,
                     streakMinimum: TimeInterval = FocusConstants.streakMinimum,
                     rhythm: [RhythmHour],
                     rhythmPeak: String?,
                     quality: FocusQuality,
                     streak: Int,
                     activeDays: Int,
                     totalDays: Int,
                     tracked: TimeInterval,
                     comparableTracked: TimeInterval?,
                     categoryHours: [WorkType: [Int: TimeInterval]] = [:],
                     calendar: Calendar = .current) -> InsightSurface {
        let rhythmInsight = rhythmInsight(hours: rhythm, peak: rhythmPeak)
        let qualityInsight = qualityInsight(quality)
        return InsightSurface(
            range: range,
            pace: paceInsight(goal),
            rhythm: rhythmInsight,
            quality: qualityInsight,
            continuity: continuityInsight(
                range: range,
                streak: streak,
                streakMinimum: streakMinimum,
                activeDays: activeDays,
                totalDays: totalDays,
                tracked: tracked,
                comparableTracked: comparableTracked),
            categories: categoryInsight(byHour: categoryHours, days: activeDays, calendar: calendar),
            rangeEvidence: rhythmInsight != nil || qualityInsight != nil || activeDays > 0)
    }

    /// Where each category's focus lands in the day, from focused seconds per
    /// clock hour. Each category with at least half an hour gets its best
    /// two-hour window; the two largest lead the headline.
    static func categoryInsight(byHour: [WorkType: [Int: TimeInterval]], days: Int,
                                calendar: Calendar) -> Insight? {
        struct Placed { let type: WorkType; let total: TimeInterval; let startHour: Int }
        var placed: [Placed] = []
        for (type, hours) in byHour {
            let total: TimeInterval = hours.values.reduce(0, +)
            // The hours already contain only work eligible when it began.
            guard total >= 1_800 else { continue }
            var bestStart = 9
            var bestSum: TimeInterval = -1
            for start in 0..<23 {
                let sum: TimeInterval = (hours[start] ?? 0) + (hours[start + 1] ?? 0)
                if sum > bestSum { bestSum = sum; bestStart = start }
            }
            placed.append(Placed(type: type, total: total, startHour: bestStart))
        }
        placed.sort { $0.total > $1.total }
        guard !placed.isEmpty else { return nil }
        let leaders = placed.prefix(2).map { "\($0.type.displayName) \(DateFormats.wholeHourRange($0.startHour, $0.startHour + 2))" }
        let rest = placed.dropFirst(2)
        let detail = placed.map { "\($0.type.displayName) \(Tokens.duration($0.total))" }
            .joined(separator: ", ")
        let more = rest.isEmpty ? "."
            : ". \(rest.count == 1 ? "One more category has" : "\(rest.count) more categories have") its own window."
        return Insight(
            id: "categories",
            headline: leaders.joined(separator: "; "),
            detail: "Where each category's focus mostly falls, by clock hour across "
                + "\(days) \(days == 1 ? "day" : "days"): " + detail + more,
            symbolName: "tag")
    }

    static func showsRangeSelector(week: InsightSurface,
                                   month: InsightSurface) -> Bool {
        week.hasRangeEvidence && month.hasRangeEvidence
    }

    private static func paceInsight(_ goal: GoalProgress) -> Insight? {
        guard let typical = goal.typicalByNow,
              let difference = goal.aheadBy else { return nil }
        let headline: String
        if difference >= 60 {
            headline = "\(Tokens.preciseDuration(difference)) ahead of your usual pace"
        } else if difference <= -60 {
            headline = "\(Tokens.preciseDuration(-difference)) behind your usual pace"
        } else {
            headline = "On your usual pace"
        }
        return Insight(
            id: "pace",
            headline: headline,
            detail: "\(Tokens.preciseDuration(goal.achieved)) focused today; "
                + "\(Tokens.preciseDuration(typical)) is your median by this time of day "
                + "across at least three full days.",
            symbolName: "gauge.with.dots.needle.50percent")
    }

    private static func rhythmInsight(hours: [RhythmHour], peak: String?) -> Insight? {
        let present = hours.filter { $0.seconds > 0 }
        guard !present.isEmpty, let peak else { return nil }
        let total = present.reduce(0) { $0 + $1.seconds }
        let bucket = present.count == 1 ? "recorded hour" : "recorded hours"
        return Insight(
            id: "rhythm",
            headline: "\(peak) was the busiest period",
            detail: "\(Tokens.preciseDuration(total)) at the Mac across "
                + "\(present.count) \(bucket), summed from recorded app use.",
            symbolName: "waveform.path.ecg")
    }

    private static func qualityInsight(_ quality: FocusQuality) -> Insight? {
        guard quality.sessionCount > 0,
              let leading = quality.byWorkType.first,
              leading.seconds > 0,
              leading.share > 0 else { return nil }
        let percent = percentageText(leading.share)
        let sessionWord = quality.sessionCount == 1 ? "focus session" : "focus sessions"
        let supplies = quality.sessionCount == 1 ? "supplies" : "supply"
        var details = [
            "\(quality.sessionCount) recorded \(sessionWord) \(supplies) the category mix"
        ]
        if quality.insideSessionShare > 0 {
            details.append(
                "\(percentageText(quality.insideSessionShare)) of recorded time "
                    + "fell inside a focus session")
        }
        if quality.switchesPerSession > 0 {
            details.append(
                "\(rateText(quality.switchesPerSession)) app switches per recorded focus session")
        }
        return Insight(
            id: "quality",
            headline: "\(leading.workType.displayName) was \(percent) of focused time",
            detail: details.joined(separator: "; ") + ".",
            symbolName: "scope")
    }

    private static func percentageText(_ share: Double) -> String {
        let percentage = share * 100
        if percentage > 0 && percentage < 1 { return "<1%" }
        return DurationText.percent(share)
    }

    private static func rateText(_ value: Double) -> String {
        if value > 0 && value < 0.1 { return "<0.1" }
        return DurationText.oneDecimal(value)
    }

    private static func continuityInsight(range: InsightRange,
                                          streak: Int,
                                          streakMinimum: TimeInterval = FocusConstants.streakMinimum,
                                          activeDays: Int,
                                          totalDays: Int,
                                          tracked: TimeInterval,
                                          comparableTracked: TimeInterval?) -> Insight? {
        guard activeDays > 0 || streak > 0 else { return nil }
        let headline: String
        if activeDays > 0 {
            let dayCount: String
            if totalDays > 0 {
                dayCount = "\(activeDays) of \(totalDays) " + (totalDays == 1 ? "day" : "days")
            } else {
                dayCount = "\(activeDays) " + (activeDays == 1 ? "day" : "days")
            }
            headline = "\(dayCount) had recorded time \(range.periodPhrase)"
        } else {
            headline = streak == 1 ? "1-day current focus streak"
                                   : "\(streak)-day current focus streak"
        }

        var details: [String] = []
        if activeDays > 0 {
            details.append("An active day here is a full day, measured precisely, with "
                           + "some recorded time")
        }
        if streak > 0 {
            let streakText = streak == 1 ? "the current focus streak is 1 day"
                                         : "the current focus streak is \(streak) days"
            details.append(streakText + ", using the "
                           + "\(Tokens.preciseDuration(streakMinimum)) minimum")
        }
        if let comparableTracked, tracked > 0, comparableTracked > 0 {
            let difference = tracked - comparableTracked
            if abs(difference) < 60 {
                details.append("recorded time matches the previous period of the same length")
            } else {
                details.append(
                    "\(Tokens.preciseDuration(abs(difference))) "
                        + "\(difference > 0 ? "more" : "less") recorded than the "
                        + "previous period of the same length")
            }
        }
        return Insight(id: "continuity", headline: headline,
                       detail: details.joined(separator: "; ") + ".",
                       symbolName: "link")
    }
}

struct InsightMonthStamp: Equatable {
    let minute: Int
    let calendar: Calendar

    init(at moment: Date, calendar: Calendar) {
        minute = Int((moment.timeIntervalSinceReferenceDate / 60).rounded(.down))
        self.calendar = calendar
    }
}

extension SessionStore {
    func setInsightsVisible(_ visible: Bool) {
        fullInsightsVisible = visible
        if visible { refreshInsightsOnAppearance() }
    }

    func setHistoryMonthInsightsVisible(_ visible: Bool, claim: UUID) {
        if visible {
            historyMonthInsightClaims.insert(claim)
            refreshInsightsOnAppearance()
        } else {
            historyMonthInsightClaims.remove(claim)
        }
    }

    private func refreshInsightsOnAppearance() {
        let stamp = currentInsightMonthStamp
        if insightsRefreshPending || insightMonthStamp != stamp || (fullInsightsVisible && insightWeekStamp != stamp) {
            refreshVisibleInsights()
        }
    }

    var currentInsightMonthStamp: InsightMonthStamp {
        InsightMonthStamp(at: now(), calendar: periodCalendar)
    }

    func historyMonthSurface(for stamp: InsightMonthStamp) -> InsightSurface? {
        guard !insightsRefreshPending, insightMonthStamp == stamp else { return nil }
        return insightSurface(for: .month)
    }

    @MainActor
    func showHistoryMonthInsights(claim: UUID) async {
        guard await Self.nextHistoryRailTurn() else { return }
        setHistoryMonthInsightsVisible(true, claim: claim)
    }

    func refreshVisibleInsights() {
        refreshInsights(onlyMonth: !fullInsightsVisible)
    }

    func refreshInsights(onlyMonth: Bool = false) {
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("scope.insights")
        defer { HistoryPerformance.end("scope.insights", measurement) }
        #endif
        let calendar = periodCalendar
        let moment = now()
        let stamp = InsightMonthStamp(at: moment, calendar: calendar)
        insightMonthStamp = stamp
        insightWeekStamp = onlyMonth ? nil : stamp
        guard let usage else {
            if !onlyMonth {
                insightDaySurface = .empty(range: .day)
                insightWeekSurface = .empty(range: .week)
            }
            insightMonthSurface = .empty(range: .month)
            insightsRefreshPending = false
            return
        }
        insightsComputeCount &+= 1
        let snapshot = effectiveUsageSnapshot ?? AppUsageSnapshot(archive: usage)
        let goal = DailyGoal(
            archive: engine.archive,
            goal: engine.store.dailyGoal,
            usage: snapshot.sessions,
            usageAccurateFrom: snapshot.accurateFrom,
            running: engine.runningSpan,
            runningWork: engine.elapsedToday(),
            runningPaused: engine.runningPausedSpans,
            runningAgent: engine.runningAgentSpans, agent: engine.store.agentGoalRule,
            calendar: calendar,
            now: { moment },
            windowDays: engine.store.paceWindowDays).progress()
        let stats = DashboardStats(sessions: engine.archive, usage: usage,
                                   usageSnapshot: snapshot,
                                   calendar: calendar, now: { moment })
        let periodStats = PeriodStats(sessions: engine.archive, usage: usage,
                                      usageSnapshot: snapshot,
                                      calendar: calendar, now: { moment })
        if !onlyMonth {
            insightWeekSurface = makeInsightSurface(
                range: .week, goal: goal, stats: stats, periodStats: periodStats,
                snapshot: snapshot, moment: moment, calendar: calendar)
        }
        insightMonthSurface = makeInsightSurface(
            range: .month, goal: goal, stats: stats, periodStats: periodStats,
            snapshot: snapshot, moment: moment, calendar: calendar)
        insightsRefreshPending = false
    }

    func insightSurface(for requestedRange: InsightRange) -> InsightSurface {
        switch requestedRange {
        case .day: return insightDaySurface
        case .week: return insightWeekSurface
        case .month: return insightMonthSurface
        }
    }

    private func makeInsightSurface(range: InsightRange,
                                    goal: GoalProgress,
                                    stats: DashboardStats,
                                    periodStats: PeriodStats,
                                    snapshot: AppUsageSnapshot,
                                    moment: Date,
                                    calendar: Calendar) -> InsightSurface {
        let period = range.trackingPeriod
        let today = calendar.startOfDay(for: moment)
        let elapsedDays = periodStats.days(for: period, containing: moment).filter { $0.date <= today }
        let firstCompleteAccurateDay = SessionRecord.dayBounds(
            snapshot.accurateFrom, calendar: calendar)?.end
        let authoritativeDays = elapsedDays.filter { day in
            guard let firstCompleteAccurateDay else { return false }
            return day.date >= firstCompleteAccurateDay
        }
        let activeDays = authoritativeDays.filter { $0.tracked > 0 }.count
        let rhythm = insightRhythm(stats: stats, days: authoritativeDays,
                                   calendar: calendar)
        let quality = insightQuality(stats: stats, days: authoritativeDays, calendar: calendar)
        let comparable = comparablePreviousTracked(
            period: period, periodStats: periodStats, stats: stats,
            snapshot: snapshot, moment: moment, calendar: calendar)
        let categoryHours = categoryHours(days: authoritativeDays, calendar: calendar)
        return InsightSurface.make(
            range: range,
            goal: goal,
            streakMinimum: engine.store.streakMinimum,
            rhythm: rhythm.hours,
            rhythmPeak: rhythm.peak,
            quality: quality,
            streak: streak,
            activeDays: activeDays,
            totalDays: authoritativeDays.count,
            tracked: authoritativeDays.reduce(0) { $0 + $1.tracked },
            comparableTracked: comparable,
            categoryHours: categoryHours,
            calendar: calendar)
    }

    /// Focused seconds per category per clock hour over the given days, each
    /// record's work filed under the hours it happened in.
    private func categoryHours(days: [PeriodDay], calendar: Calendar) -> [WorkType: [Int: TimeInterval]] {
        var result: [WorkType: [Int: TimeInterval]] = [:]
        let bounded = days.compactMap { SessionRecord.dayBounds($0.date, calendar: calendar) }
        guard let first = bounded.map(\.start).min(), let last = bounded.map(\.end).max() else { return result }
        // The range's own records, found once rather than once per day.
        let records = engine.archive.records.filter {
            $0.end > first && $0.start < last && $0.countsAsFocus
        }
        let running = storyRunningSpan
        for bounds in bounded {
            for record in records where record.end > bounds.start && record.start < bounds.end {
                let start = max(record.start, bounds.start), end = min(record.end, bounds.end)
                guard end > start else { continue }
                HourlyWork.forEachHour(from: start, to: end, calendar: calendar,
                                       work: record.workSeconds(in:)) { _, hour, seconds in
                    result[record.workType, default: [:]][hour, default: 0] += seconds
                }
            }
            if let running, running.end > bounds.start, running.start < bounds.end {
                HourlyWork.forEachHour(from: max(running.start, bounds.start), to: min(running.end, bounds.end),
                                       calendar: calendar, work: engine.elapsed(in:)) { _, hour, seconds in
                    result[engine.activeWorkType, default: [:]][hour, default: 0] += seconds
                }
            }
        }
        return result
    }

    private func insightRhythm(stats: DashboardStats,
                               days: [PeriodDay],
                               calendar: Calendar) -> (hours: [RhythmHour], peak: String?) {
        var byClockHour: [Int: TimeInterval] = [:]
        for day in days where day.tracked > 0 {
            guard let bounds = SessionRecord.dayBounds(day.date, calendar: calendar) else {
                continue
            }
            for hour in Rhythm.hours(segments: stats.timeline(for: day.date),
                                     window: (bounds.start, bounds.end),
                                     calendar: calendar) where hour.seconds > 0 {
                byClockHour[calendar.component(.hour, from: hour.hour), default: 0]
                    += hour.seconds
            }
        }
        let hours = Rhythm.clockHours(calendar: calendar) { byClockHour[$0] ?? 0 }
        let peak = Rhythm.peakLabel(hours) { DateFormats.hourLabel($0, in: calendar.timeZone) }
        return (hours, peak)
    }

    private func insightQuality(stats: DashboardStats,
                                days: [PeriodDay],
                                calendar: Calendar) -> FocusQuality {
        var qualityStats = stats
        qualityStats.activeWorkType = engine.activeWorkType
        qualityStats.activeCountsAsFocus = engine.activeCountsAsFocus
        // Match the archived allocation over the same eligible dates. A live
        // stretch can reach back across midnight or into the previous period.
        var seconds: TimeInterval = 0
        if let span = storyRunningSpan {
            for day in days where day.date < span.end {
                guard let bounds = SessionRecord.dayBounds(day.date, calendar: calendar),
                      bounds.end > span.start else { continue }
                seconds += engine.elapsed(in: bounds)
            }
        }
        return qualityStats.focusQuality(
            for: days.map(\.date),
            runningSeconds: seconds > 0 ? seconds : nil,
            runningThreadID: seconds > 0 ? engine.activeThreadID : nil)
    }

    /// Compares the current calendar range-to-now with the same local day and
    /// clock position in the previous range. Full previous periods are not
    /// compared with partial current ones, and neither side crosses the usage
    /// accuracy epoch.
    private func comparablePreviousTracked(period: TrackingPeriod,
                                           periodStats: PeriodStats,
                                           stats: DashboardStats,
                                           snapshot: AppUsageSnapshot,
                                           moment: Date,
                                           calendar: Calendar) -> TimeInterval? {
        let currentBounds = periodStats.bounds(for: period, containing: moment)
        guard let previousReference = calendar.date(byAdding: .second, value: -1,
                                                    to: currentBounds.start) else { return nil }
        let previousBounds = periodStats.bounds(for: period, containing: previousReference)
        guard let firstCompleteAccurateDay = SessionRecord.dayBounds(
            snapshot.accurateFrom, calendar: calendar)?.end,
              currentBounds.start >= firstCompleteAccurateDay,
              previousBounds.start >= firstCompleteAccurateDay else { return nil }

        let currentDay = calendar.startOfDay(for: moment)
        guard let firstOrdinal = calendar.ordinality(of: .day, in: .era, for: currentBounds.start),
              let currentOrdinal = calendar.ordinality(of: .day, in: .era, for: currentDay) else { return nil }
        let dayOffset = currentOrdinal - firstOrdinal
        guard let matchingDay = calendar.date(byAdding: .day, value: dayOffset,
                                              to: previousBounds.start),
              matchingDay < previousBounds.end else { return nil }
        var time = calendar.dateComponents([.hour, .minute, .second], from: moment)
        time.calendar = calendar
        time.timeZone = calendar.timeZone
        let cutoff = min(
            previousBounds.end,
            calendar.nextDate(after: calendar.startOfDay(for: matchingDay).addingTimeInterval(-1),
                              matching: time,
                              matchingPolicy: .nextTime,
                              repeatedTimePolicy: .first,
                              direction: .forward) ?? previousBounds.end)
        guard cutoff > previousBounds.start else { return nil }

        var total: TimeInterval = 0
        var cursor = previousBounds.start
        var visited = 0
        while cursor < cutoff && visited < 40 {
            visited += 1
            guard let next = SessionRecord.dayBounds(cursor, calendar: calendar)?.end else {
                break
            }
            if next <= cutoff {
                total += stats.trackedTotal(for: cursor)
            } else {
                total += stats.timeline(for: cursor).reduce(0) { result, segment in
                    let start = max(segment.start, cursor)
                    let end = min(segment.end, cutoff)
                    return end > start ? result + end.timeIntervalSince(start) : result
                }
            }
            cursor = next
        }
        return total
    }
}

private extension InsightRange {
    var trackingPeriod: TrackingPeriod {
        switch self {
        case .day: return .day
        case .week: return .week
        case .month: return .month
        }
    }

    var periodPhrase: String {
        switch self {
        case .day: return "on this day"
        case .week: return "this week"
        case .month: return "this month"
        }
    }
}
