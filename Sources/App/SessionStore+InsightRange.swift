import Foundation

/// How often the current category target would be met across focused days.
/// Recorded outcomes, including retired goals and days off, stay on each day.
struct InsightGoalRate: Identifiable, Equatable {
    static let title = "Focused days that would meet today’s category goals"
    let workType: WorkType
    let goal: TimeInterval
    let metDays: Int
    let focusedDays: Int
    var id: String { workType.rawValue }
    var share: Double { focusedDays > 0 ? Double(metDays) / Double(focusedDays) : 0 }

    func comparison(target: String) -> String {
        let days = focusedDays == 1 ? "focused day" : "focused days"
        return "\(metDays) of \(focusedDays) \(days) would meet today’s \(target) \(workType.displayName) target."
    }
}

/// Everything the Insights canvas draws about a whole range, beyond the
/// per-period totals the projections already hold. Built in one pass over the
/// archive so the chart, the grid and the rail cannot disagree.
struct InsightReading {
    let periods: [StoryPeriodProjection]
    let facts: InsightRangeFacts
}

struct InsightReadingKey: Hashable {
    let scope: InsightRange
    let anchor: Date
    let limit: Int
    let evidence: SessionStore.EvidenceRevision
    let minute: Int
    let agentGoalRule: AgentGoalRule
    let purposeOverridesDigest: String
    let appPurposeGeneration: UInt64
    let activityRuleVersion: UInt64
    let live: SessionStore.LiveSessionKey
}

struct InsightRangeFacts: Equatable {
    /// Focused seconds by row and clock hour. What a row stands for follows
    /// the span being read: a day, a weekday, or a month.
    let grid: [[TimeInterval]]
    /// Short axis label per row: "THU 17", "MON", "SEP".
    let rowLabels: [String]
    /// How a sentence places each row: "on Thursday 17 September", "on Mondays",
    /// "in September".
    let rowPhrases: [String]
    let categories: [WorkTypeShare]
    let apps: [AppRank]
    let goalRates: [InsightGoalRate]

    static let empty = InsightRangeFacts(grid: [], rowLabels: [], rowPhrases: [],
                                         categories: [], apps: [], goalRates: [])

    /// Focused seconds per clock hour, every weekday together.
    var hourTotals: [TimeInterval] {
        (0..<24).map { hour in grid.reduce(0) { $0 + $1[hour] } }
    }

    /// The two adjacent clock hours holding the most focus, or nil until half
    /// an hour of focus exists anywhere in the range.
    var bestWindow: (startHour: Int, seconds: TimeInterval)? {
        let totals = hourTotals
        guard totals.reduce(0, +) >= 1_800 else { return nil }
        var best = (startHour: 0, seconds: TimeInterval(-1))
        for start in 0..<23 {
            let sum = totals[start] + totals[start + 1]
            if sum > best.seconds { best = (start, sum) }
        }
        return best.seconds > 0 ? best : nil
    }

    /// The row holding over half of the best window's focus, as a phrase for
    /// "most of it on Tuesdays". Nil when no row holds that much.
    var bestWindowPhrase: String? {
        guard let window = bestWindow, let row = strongestRow, row.seconds > window.seconds / 2 else { return nil }
        return row.phrase
    }

    /// The row holding more of the best window's focus than any other, however
    /// small its share, for "strongest on Tuesdays". Nil when the grid has a
    /// single row, since then it says nothing.
    var strongestRow: (phrase: String, seconds: TimeInterval)? {
        guard grid.count > 1, let window = bestWindow else { return nil }
        var bestRow: Int?
        var bestSum: TimeInterval = 0
        for (row, hours) in grid.enumerated() {
            let sum = hours[window.startHour] + hours[window.startHour + 1]
            if sum > bestSum { bestSum = sum; bestRow = row }
        }
        guard let bestRow, rowPhrases.indices.contains(bestRow) else { return nil }
        return (rowPhrases[bestRow], bestSum)
    }
}

extension SessionStore {
    /// The range's grid, category shares, apps and goal rates. `periods` are
    /// the projections the canvas already lists, so both describe the same days.
    /// Everything History draws for one span: its periods and the facts across
    /// them. Served from a one-entry cache until the evidence behind it
    /// changes, or until the current minute turns over when today is in the
    /// range — the only period whose figures can move without an archive write.
    ///
    /// The view reads this from `body`, and `body` runs once a second while a
    /// session ticks. Before this the reading was rebuilt each time: every
    /// day's projection, every session spread across the hour grid. A page of
    /// History held a core at full load for as long as it was open.
    private func insightCacheKey(scope: InsightRange, anchor: Date, limit: Int,
                                 calendar: Calendar) -> InsightReadingKey {
        let day = calendar.startOfDay(for: anchor)
        let today = calendar.startOfDay(for: now())
        let clampedAnchor = min(today, day)
        let anchorBounds: DateInterval?
        switch scope {
        case .day: anchorBounds = calendar.dateInterval(of: .day, for: clampedAnchor)
        case .week: anchorBounds = calendar.dateInterval(of: .weekOfYear, for: clampedAnchor)
        case .month: anchorBounds = calendar.dateInterval(of: .month, for: clampedAnchor)
        }
        let includesToday = anchorBounds.map { today >= $0.start && today < $0.end } ?? (day >= today)
        let rangeEnd = anchorBounds?.end ?? (calendar.date(byAdding: .day, value: 1, to: day) ?? day)
        let liveTouchesRange = engine.runningSpan.map { $0.start < rangeEnd } ?? false
        let minute = (includesToday || liveTouchesRange)
            ? Int(now().timeIntervalSinceReferenceDate / 60) : 0
        let live = minute != 0 ? liveSessionKey : .idle
        return InsightReadingKey(scope: scope, anchor: day, limit: limit,
                                 evidence: evidenceRevision, minute: minute,
                                 agentGoalRule: engine.store.agentGoalRule,
                                 purposeOverridesDigest: SessionActivityShape.digest(engine.store.purposeOverrides),
                                 appPurposeGeneration: AppPurposeCatalog.shared.generation,
                                 activityRuleVersion: engine.store.activityRuleVersion,
                                 live: live)
    }

    func insightReading(scope: InsightRange,
                        anchoredAt anchor: Date,
                        limit: Int,
                        calendar: Calendar = .current) -> InsightReading {
        let calendar = calendar.forPeriods
        let key = insightCacheKey(scope: scope, anchor: anchor, limit: limit, calendar: calendar)
        if let cached = insightReadingCache[key] { return cached }
        insightReadingComputeCount &+= 1
        let periods = insightPeriodProjections(scope: scope, anchoredAt: anchor,
                                               limit: limit, calendar: calendar)
        let reading = InsightReading(periods: periods,
                                     facts: insightRangeFacts(periods: periods, scope: scope,
                                                              calendar: calendar))
        insightReadingCache[key] = reading
        insightReadingCacheOrder.removeAll { $0 == key }
        insightReadingCacheOrder.append(key)
        while insightReadingCacheOrder.count > 8 {
            insightReadingCache.removeValue(forKey: insightReadingCacheOrder.removeFirst())
        }
        return reading
    }

    /// Computes only the summary facts for an insight range in a single
    /// day-bucketed pass without materialising a full `StoryDayProjection`
    /// for every historical day.
    func insightRangeFacts(scope: InsightRange,
                           anchoredAt anchor: Date,
                           limit: Int,
                           calendar: Calendar = .current) -> InsightRangeFacts {
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("insight.read")
        defer { HistoryPerformance.end("insight.read", measurement) }
        #endif
        let calendar = calendar.forPeriods
        let key = insightCacheKey(scope: scope, anchor: anchor, limit: limit, calendar: calendar)
        if let cached = insightFactsCache[key] { return cached }
        #if DAYBOOK_VERIFICATION
        HistoryPerformance.count("insight.build")
        #endif
        let slices = insightPeriodSlices(scope: scope, anchoredAt: anchor, limit: limit, calendar: calendar)
        let facts = computeInsightRangeFacts(periodStarts: slices.map(\.start),
                                             days: slices.flatMap(\.days),
                                             scope: scope,
                                             calendar: calendar)
        insightFactsCache[key] = facts
        insightFactsCacheOrder.removeAll { $0 == key }
        insightFactsCacheOrder.append(key)
        while insightFactsCacheOrder.count > 8 {
            insightFactsCache.removeValue(forKey: insightFactsCacheOrder.removeFirst())
        }
        return facts
    }

    private func insightPeriodSlices(scope: InsightRange,
                                     anchoredAt requestedAnchor: Date,
                                     limit requestedLimit: Int,
                                     calendar: Calendar) -> [(start: Date, end: Date, days: [Date])] {
        let today = calendar.startOfDay(for: now())
        let anchor = min(today, calendar.startOfDay(for: requestedAnchor))
        let limit: Int
        let component: Calendar.Component
        switch scope {
        case .day: limit = min(max(1, requestedLimit), 42); component = .day
        case .week: limit = min(max(1, requestedLimit), 14); component = .weekOfYear
        case .month: limit = min(max(1, requestedLimit), 240); component = .month
        }
        var result: [(start: Date, end: Date, days: [Date])] = []
        for offset in 0..<limit {
            guard let reference = calendar.date(byAdding: component, value: -offset, to: anchor),
                  let bounds = scope == .day
                    ? calendar.dateInterval(of: .day, for: reference)
                    : calendar.dateInterval(of: component, for: reference) else { continue }
            let current = today >= bounds.start && today < bounds.end
            let lastIncluded = current ? today
                : calendar.date(byAdding: .day, value: -1, to: bounds.end) ?? bounds.start
            var days: [Date] = []
            var day = calendar.startOfDay(for: bounds.start)
            var visited = 0
            while day <= lastIncluded && visited < 31 {
                visited += 1
                days.append(day)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = calendar.startOfDay(for: next)
            }
            result.append((bounds.start, bounds.end, days))
        }
        return result
    }

    func insightRangeFacts(periods: [StoryPeriodProjection],
                           scope: InsightRange = .week,
                           calendar: Calendar = .current) -> InsightRangeFacts {
        computeInsightRangeFacts(periodStarts: periods.map(\.start),
                                 days: periods.flatMap { $0.days.map(\.date) },
                                 scope: scope,
                                 calendar: calendar)
    }

    private func computeInsightRangeFacts(periodStarts: [Date],
                                          days: [Date],
                                          scope: InsightRange,
                                          calendar: Calendar) -> InsightRangeFacts {
        guard let first = days.min(), let last = days.max(),
              let rangeEnd = SessionRecord.dayBounds(last, calendar: calendar)?.end
        else { return .empty }
        let rangeStart = calendar.startOfDay(for: first)
        let rows = InsightGridRows(scope: scope, periodStarts: periodStarts, calendar: calendar)
        var grid = Array(repeating: Array(repeating: TimeInterval(0), count: 24), count: rows.labels.count)
        var byCategory: [WorkType: TimeInterval] = [:]
        let currentCalendar = Calendar.current
        let goalTypes = WorkType.startable.filter { ($0.dailyGoal ?? 0) > 0 }
        let wantsGoalRates = !goalTypes.isEmpty
        var recordsByDay: [Date: [SessionRecord]] = [:]
        var focusedDaySet: Set<Date> = []

        func spread(start: Date, end: Date, type: WorkType,
                    work: ((start: Date, end: Date)) -> TimeInterval) {
            HourlyWork.forEachHour(from: start, to: end, calendar: calendar, work: work) { slice, hour, seconds in
                if let row = rows.row(for: slice) { grid[row][hour] += seconds }
                byCategory[type, default: 0] += seconds
            }
        }

        func markFocusedDays(start: Date, end: Date,
                             work: ((start: Date, end: Date)) -> TimeInterval,
                             record: SessionRecord? = nil) {
            var cursor = currentCalendar.startOfDay(for: start)
            var visited = 0
            while cursor < end && visited < HistoryStats.maximumCalendarDaysPerRecord {
                visited += 1
                guard let bounds = SessionRecord.dayBounds(cursor, calendar: currentCalendar) else { break }
                if work(bounds) > 0 {
                    focusedDaySet.insert(cursor)
                    if wantsGoalRates, let record {
                        recordsByDay[cursor, default: []].append(record)
                    }
                }
                cursor = bounds.end
            }
        }

        for record in engine.archive.records where record.end > rangeStart && record.start < rangeEnd && record.countsAsFocus {
            let start = max(record.start, rangeStart), end = min(record.end, rangeEnd)
            guard end > start else { continue }
            spread(start: start, end: end, type: record.workType, work: record.workSeconds(in:))
            markFocusedDays(start: start, end: end, work: record.workSeconds(in:), record: record)
        }
        if engine.state != .idle, engine.activeCountsAsFocus {
            let start = max(engine.sessionStartDate, rangeStart), end = min(now(), rangeEnd)
            if end > start {
                spread(start: start, end: end, type: engine.activeWorkType, work: engine.elapsed(in:))
                markFocusedDays(start: start, end: end, work: engine.elapsed(in:))
            }
        }

        let categories = WorkTypeShare.shares(from: byCategory)

        let rangeInterval = DateInterval(start: rangeStart, end: rangeEnd)
        let usageSessions = effectiveUsageSnapshot?.restricted(to: rangeInterval).sessions
            ?? usage?.sessions.filter { $0.end > rangeStart && $0.start < rangeEnd } ?? []
        var appTotals: [String: (name: String, total: TimeInterval, longest: TimeInterval)] = [:]
        var usageByDay: [Date: [AppUsageSession]] = [:]
        for session in usageSessions {
            let clippedStart = max(session.start, rangeStart)
            let clippedEnd = min(session.end, rangeEnd)
            guard clippedEnd > clippedStart else { continue }
            var cursor = calendar.startOfDay(for: clippedStart)
            var visited = 0
            while cursor < clippedEnd && visited < HistoryStats.maximumCalendarDaysPerRecord {
                visited += 1
                guard let bounds = SessionRecord.dayBounds(cursor, calendar: calendar) else { break }
                let low = max(clippedStart, bounds.start)
                let high = min(clippedEnd, bounds.end)
                if high > low {
                    let seconds = high.timeIntervalSince(low)
                    let existing = appTotals[session.bundleID]
                    appTotals[session.bundleID] = (session.appName,
                                                   (existing?.total ?? 0) + seconds,
                                                   max(existing?.longest ?? 0, seconds))
                }
                cursor = bounds.end
            }
            if wantsGoalRates {
                var dayCursor = currentCalendar.startOfDay(for: clippedStart)
                var dayVisited = 0
                while dayCursor < clippedEnd && dayVisited < HistoryStats.maximumCalendarDaysPerRecord {
                    dayVisited += 1
                    guard let bounds = SessionRecord.dayBounds(dayCursor, calendar: currentCalendar) else { break }
                    if focusedDaySet.contains(dayCursor) {
                        usageByDay[dayCursor, default: []].append(session)
                    }
                    dayCursor = bounds.end
                }
            }
        }
        var appSum: TimeInterval = 0
        for value in appTotals.values { appSum += value.total }
        var apps: [AppRank] = []
        apps.reserveCapacity(appTotals.count)
        for (key, value) in appTotals {
            let share: Double = appSum > 0 ? value.total / appSum : 0
            apps.append(AppRank(bundleID: key, appName: value.name, total: value.total,
                                share: share, longest: value.longest))
        }
        apps.sort { (a: AppRank, b: AppRank) -> Bool in
            a.total == b.total ? a.appName < b.appName : a.total > b.total
        }

        let focusedDays = days.filter { focusedDaySet.contains(currentCalendar.startOfDay(for: $0)) }
        var met: [WorkType: Int] = [:]
        if wantsGoalRates {
            for day in focusedDays {
                let dayKey = currentCalendar.startOfDay(for: day)
                // The card's own accounting: focus with app use recorded.
                let credit = categoryCredit(on: dayKey,
                                            usage: usageByDay[dayKey] ?? [],
                                            records: recordsByDay[dayKey] ?? [],
                                            onlyTypes: goalTypes,
                                            cacheActivity: false)
                for type in goalTypes where (credit[type.rawValue] ?? 0) >= (type.dailyGoal ?? .infinity) {
                    met[type, default: 0] += 1
                }
            }
        }
        let goalRates = goalTypes.map {
            InsightGoalRate(workType: $0, goal: $0.dailyGoal ?? 0,
                            metDays: met[$0] ?? 0, focusedDays: focusedDays.count)
        }
        return InsightRangeFacts(grid: grid, rowLabels: rows.labels, rowPhrases: rows.phrases,
                                 categories: categories,
                                 apps: apps, goalRates: focusedDays.isEmpty ? [] : goalRates)
    }
}

/// What each row of the focus grid stands for. The rows follow the span the
/// reader chose, so the grid answers that span's question: which hours each
/// day, which hours each weekday, which hours each month.
struct InsightGridRows {
    let labels: [String]
    let phrases: [String]
    private let scope: InsightRange
    private let calendar: Calendar
    private let keys: [Date]
    private let weekdays: [Int]

    init(scope: InsightRange, periods: [StoryPeriodProjection], calendar: Calendar) {
        self.init(scope: scope, periodStarts: periods.map(\.start), calendar: calendar)
    }

    init(scope: InsightRange, periodStarts: [Date], calendar: Calendar) {
        let calendar = calendar.forPeriods
        self.scope = scope
        self.calendar = calendar
        func text(_ template: String, _ date: Date) -> String {
            DateFormats.localized(template, in: calendar.timeZone).string(from: date)
        }
        switch scope {
        case .week:
            let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
            weekdays = order
            keys = []
            let symbols = calendar.weekdaySymbols
            labels = order.map { String(symbols[$0 - 1].prefix(3)).uppercased() }
            phrases = order.map { "on \(symbols[$0 - 1])s" }
        case .day:
            weekdays = []
            // Newest first, as the periods arrive.
            keys = periodStarts.map { calendar.startOfDay(for: $0) }
            labels = keys.map { text("EEEd", $0).uppercased() }
            phrases = keys.map { "on \(Tokens.longDate($0))" }
        case .month:
            weekdays = []
            keys = periodStarts
            labels = keys.map { text("MMM", $0).uppercased() }
            phrases = keys.map { "in \(text("MMMM", $0))" }
        }
    }

    func row(for moment: Date) -> Int? {
        switch scope {
        case .week:
            return weekdays.firstIndex(of: calendar.component(.weekday, from: moment))
        case .day:
            return keys.firstIndex(of: calendar.startOfDay(for: moment))
        case .month:
            guard let start = calendar.dateInterval(of: .month, for: moment)?.start else { return nil }
            return keys.firstIndex(of: start)
        }
    }
}
