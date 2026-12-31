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
    let calendar: Calendar
    let currentCalendar: Calendar
    let today: Date
    let evidence: SessionStore.EvidenceRevision
    let settledUsageRevision: Int
    let minute: Int?
    let agentGoalRule: AgentGoalRule
    let purposeOverridesDigest: String
    let appPurposeGeneration: UInt64
    let activityRuleVersion: UInt64
    let live: SessionStore.LiveSessionKey

    /// Goal credit reads the whole local day, which can outlast the report's last day.
    static func evidenceEnd(_ end: Date, calendar: Calendar, local: Calendar) -> Date {
        guard calendar.timeZone != local.timeZone,
              let lastDay = local.dateInterval(of: .day, for: end.addingTimeInterval(-1)) else { return end }
        return max(end, lastDay.end)
    }

    /// A live minute or today's app checkpoint may replace a reading in place.
    /// Past edits and a different running stretch need a fresh reading.
    func canDisplayWhileRefreshing(_ previous: Self) -> Bool {
        scope == previous.scope && anchor == previous.anchor && limit == previous.limit
            && calendar == previous.calendar && currentCalendar == previous.currentCalendar
            && today == previous.today && evidence.sameArchive(as: previous.evidence)
            && settledUsageRevision == previous.settledUsageRevision
            && agentGoalRule == previous.agentGoalRule && purposeOverridesDigest == previous.purposeOverridesDigest
            && appPurposeGeneration == previous.appPurposeGeneration && activityRuleVersion == previous.activityRuleVersion
            && live.threadID == previous.live.threadID && live.start == previous.live.start
            && live.workType == previous.live.workType
    }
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
    /// Closed periods and idle readings keep the same key on a clock tick.
    /// Keep both calendars: goal credit deliberately uses the local day.
    func insightCacheKey(scope: InsightRange, anchor: Date, limit: Int,
                         calendar: Calendar, factsOnly: Bool = true) -> InsightReadingKey {
        let calendar = calendar.forPeriods
        let moment = now()
        let day = calendar.startOfDay(for: anchor)
        let today = calendar.startOfDay(for: moment)
        let clamped = min(today, day)
        let bounds = calendar.dateInterval(of: scope.periodComponent, for: clamped)
        let currentCalendar = Calendar.current
        let usesBeats = !factsOnly || WorkType.startable.contains { ($0.dailyGoal ?? 0) > 0 }
        let end = bounds?.end ?? clamped
        let rangeEnd = usesBeats ? InsightReadingKey.evidenceEnd(end, calendar: calendar, local: currentCalendar) : end
        let rangeStart = bounds.flatMap {
            calendar.date(byAdding: scope.periodComponent, value: 1 - scope.boundedLimit(limit), to: $0.start)
        }.flatMap {
            calendar.dateInterval(of: scope.periodComponent, for: $0)?.start
        } ?? clamped
        let running = factsOnly ? storyRunningSpan : engine.runningSpan
        let liveFocus = running.map { $0.start < rangeEnd && $0.end >= rangeStart } ?? false
        // A pending close can replace an older checkpoint after tracking has stopped.
        let overlayReachesRange = today < rangeEnd || tracker?.usageOverlaySessions().contains {
            $0.start < rangeEnd
        } == true
        let liveUsage = tracker?.currentBundleID != nil && overlayReachesRange
        let settledEnd = min(rangeEnd, today, currentCalendar.startOfDay(for: moment))
        let settledUsageRevision = usage?.revision(reaching: settledEnd) ?? -1
        var revision = evidenceRevision
        if factsOnly {
            revision.usage = usage?.revision(reaching: rangeEnd) ?? -1
            if !overlayReachesRange { revision.overlay = 0 }
            if usesBeats {
                revision.beats = activityEvidence.archive.revision(reaching: rangeEnd)
            }
        }
        let advances = liveFocus || liveUsage || (!factsOnly && today < rangeEnd)
        return InsightReadingKey(scope: scope, anchor: day, limit: scope.boundedLimit(limit),
                                 calendar: calendar, currentCalendar: currentCalendar, today: today,
                                 evidence: usesBeats ? revision : revision.withoutBeats,
                                 settledUsageRevision: settledUsageRevision,
                                 minute: advances
                                     ? Int((moment.timeIntervalSinceReferenceDate / 60).rounded(.down)) : nil,
                                 agentGoalRule: engine.store.agentGoalRule,
                                 purposeOverridesDigest: SessionActivityShape.digest(engine.store.purposeOverrides),
                                 appPurposeGeneration: AppPurposeCatalog.shared.generation,
                                 activityRuleVersion: engine.store.activityRuleVersion,
                                 live: liveFocus || (!factsOnly && advances) ? liveSessionKey : .idle)
    }

    func insightReading(scope: InsightRange,
                        anchoredAt anchor: Date,
                        limit: Int,
                        calendar: Calendar = .current) -> InsightReading {
        let calendar = calendar.forPeriods
        let key = insightCacheKey(scope: scope, anchor: anchor, limit: limit, calendar: calendar, factsOnly: false)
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
        let slices = insightPeriodSlices(for: key)
        let facts = computeInsightRangeFacts(periodStarts: slices.map(\.start),
                                             days: slices.flatMap(\.days),
                                             scope: scope, calendar: calendar)
        rememberInsightFacts(facts, for: key)
        return facts
    }

    func cachedHistoryPeriodFacts(for key: InsightReadingKey) -> InsightRangeFacts? {
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("insight.read")
        defer { HistoryPerformance.end("insight.read", measurement) }
        #endif
        return insightFactsCache[key]
    }

    func isCurrentHistoryPeriodKey(_ key: InsightReadingKey) -> Bool {
        periodCalendar == key.calendar
            && insightCacheKey(scope: key.scope, anchor: key.anchor, limit: key.limit, calendar: key.calendar) == key
    }

    /// SwiftUI cancels the task when its selection disappears or is replaced.
    /// Recheck the store before each batch as revisions can change before
    /// SwiftUI processes the update. All store and catalogue reads stay local.
    @MainActor
    func loadHistoryPeriodFacts(for key: InsightReadingKey) async -> InsightRangeFacts? {
        func isCurrent() -> Bool {
            !Task.isCancelled && isCurrentHistoryPeriodKey(key)
        }

        guard await Self.nextHistoryRailTurn(), isCurrent() else { return nil }
        if let cached = insightFactsCache[key] { return cached }
        #if DAYBOOK_VERIFICATION
        HistoryPerformance.count("insight.build")
        #endif
        var slices: [(start: Date, days: [Date])] = []
        guard await Self.readHistoryPeriodBatches(0..<key.limit, while: isCurrent, read: { offset in
            if let slice = self.insightPeriodSlice(for: key, offset: offset) { slices.append(slice) }
        }) else { return nil }
        guard let build = InsightRangeFactsBuild(periodStarts: slices.map(\.start), days: slices.flatMap(\.days),
                                                 scope: key.scope, calendar: key.calendar,
                                                 currentCalendar: key.currentCalendar) else {
            guard isCurrent() else { return nil }
            rememberInsightFacts(.empty, for: key)
            return .empty
        }

        guard await Self.readHistoryPeriodBatches(engine.archive.records, while: isCurrent,
                                                  read: build.addRecord) else { return nil }
        #if DAYBOOK_VERIFICATION
        HistoryPeriodFactsChecks.afterRecords?()
        #endif
        guard isCurrent() else { return nil }
        let creditEnd = InsightReadingKey.evidenceEnd(build.range.end, calendar: key.calendar, local: key.currentCalendar)
        let liveCreditStart = storyRunningSpan.flatMap { span in
            span.start < creditEnd
                ? build.currentCalendar.startOfDay(for: max(span.start, build.range.start)) : nil
        }
        // Read the live work, usage and affected goal days before yielding.
        // The remainder uses this same usage snapshot and the archived records.
        addRunningFocus(to: build)
        let snapshot = effectiveUsageSnapshot
        let sessions = snapshot?.sessions ?? usage?.sessions ?? []
        if !build.goalTypes.isEmpty, let liveCreditStart {
            let bounds = DateInterval(start: max(liveCreditStart, build.range.start), end: build.range.end)
            let liveUsage = snapshot?.restricted(to: bounds).sessions ?? sessions
            for session in liveUsage {
                build.addGoalUsage(session, from: build.range.start, to: bounds.end, creditFrom: liveCreditStart)
            }
            for day in build.days where day >= liveCreditStart {
                addGoalCredit(on: build.currentCalendar.startOfDay(for: day), to: build)
            }
        }
        // The array is a value snapshot. Filter it in batches too, so a cold
        // range does not synchronously index and copy the entire usage archive.
        guard await Self.readHistoryPeriodBatches(sessions, while: isCurrent, read: { session in
            build.addUsage(session, creditBefore: liveCreditStart)
        }) else { return nil }
        if !build.goalTypes.isEmpty {
            guard await Self.readHistoryPeriodBatches(build.days, while: isCurrent, read: { day in
                if let liveCreditStart, day >= liveCreditStart { return }
                self.addGoalCredit(on: build.currentCalendar.startOfDay(for: day), to: build)
            }) else { return nil }
        }
        let facts = build.facts()
        guard isCurrent() else { return nil }
        rememberInsightFacts(facts, for: key)
        return facts
    }

    @MainActor
    private static func readHistoryPeriodBatches<Items: Sequence>(
        _ items: Items, while isCurrent: () -> Bool, read: (Items.Element) -> Void
    ) async -> Bool {
        var iterator = items.makeIterator()
        while isCurrent() {
            if readHistoryPeriodBatch(&iterator, read: read) { return isCurrent() }
            guard await nextHistoryRailTurn() else { return false }
        }
        return false
    }

    private static func readHistoryPeriodBatch<Items: IteratorProtocol>(
        _ iterator: inout Items, read: (Items.Element) -> Void
    ) -> Bool {
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("insight.slice")
        defer { HistoryPerformance.end("insight.slice", measurement) }
        #endif
        let deadline = DispatchTime.now().uptimeNanoseconds + 4_000_000
        while let item = iterator.next() {
            read(item)
            if DispatchTime.now().uptimeNanoseconds >= deadline { return false }
        }
        return true
    }

    @MainActor
    static func nextHistoryRailTurn() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        return !Task.isCancelled
    }

    private func rememberInsightFacts(_ facts: InsightRangeFacts, for key: InsightReadingKey) {
        insightFactsCache[key] = facts
        insightFactsCacheOrder.removeAll { $0 == key }
        insightFactsCacheOrder.append(key)
        while insightFactsCacheOrder.count > 8 {
            insightFactsCache.removeValue(forKey: insightFactsCacheOrder.removeFirst())
        }
    }

    private func insightPeriodSlices(for key: InsightReadingKey) -> [(start: Date, days: [Date])] {
        (0..<key.limit).compactMap { insightPeriodSlice(for: key, offset: $0) }
    }

    private func insightPeriodSlice(for key: InsightReadingKey, offset: Int) -> (start: Date, days: [Date])? {
        let calendar = key.calendar
        let component = key.scope.periodComponent
        let anchor = min(key.today, key.anchor)
        guard let reference = calendar.date(byAdding: component, value: -offset, to: anchor),
              let bounds = calendar.dateInterval(of: component, for: reference) else { return nil }
        let current = key.today >= bounds.start && key.today < bounds.end
        let last = current ? key.today : calendar.date(byAdding: .day, value: -1, to: bounds.end) ?? bounds.start
        var days: [Date] = []
        var day = calendar.startOfDay(for: bounds.start)
        while day <= last && days.count < 31 {
            days.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = calendar.startOfDay(for: next)
        }
        return (bounds.start, days)
    }

    func insightRangeFacts(periods: [StoryPeriodProjection],
                           scope: InsightRange = .week,
                           calendar: Calendar = .current) -> InsightRangeFacts {
        computeInsightRangeFacts(periodStarts: periods.map(\.start),
                                 days: periods.flatMap { $0.days.map(\.date) },
                                 scope: scope, calendar: calendar)
    }

    private func computeInsightRangeFacts(periodStarts: [Date], days: [Date], scope: InsightRange,
                                          calendar: Calendar) -> InsightRangeFacts {
        guard let build = InsightRangeFactsBuild(periodStarts: periodStarts, days: days,
                                                 scope: scope, calendar: calendar,
                                                 currentCalendar: .current) else { return .empty }
        for record in engine.archive.records { build.addRecord(record) }
        addRunningFocus(to: build)
        let snapshot = effectiveUsageSnapshot?.restricted(to: build.range)
        for session in snapshot?.sessions ?? usage?.sessions ?? [] { build.addUsage(session) }
        if !build.goalTypes.isEmpty {
            for day in days { addGoalCredit(on: build.currentCalendar.startOfDay(for: day), to: build) }
        }
        return build.facts()
    }

    private func addRunningFocus(to build: InsightRangeFactsBuild) {
        guard let running = storyRunningSpan else { return }
        let start = max(running.start, build.range.start), end = min(running.end, build.range.end)
        guard end > start else { return }
        build.addFocus(start: start, end: end, type: engine.activeWorkType, work: engine.elapsed(in:))
    }

    private func addGoalCredit(on day: Date, to build: InsightRangeFactsBuild) {
        guard build.focusedDaySet.contains(day) else { return }
        // The card's own accounting: focus with app use recorded.
        let credit = categoryCredit(on: day, usage: build.usageByDay[day] ?? [],
                                    records: build.recordsByDay[day] ?? [], onlyTypes: build.goalTypes,
                                    cacheActivity: false)
        build.addGoalCredit(credit)
    }
}

private extension InsightRange {
    var periodComponent: Calendar.Component {
        switch self {
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        }
    }

    func boundedLimit(_ limit: Int) -> Int {
        let maximum: Int
        switch self {
        case .day: maximum = 42
        case .week: maximum = 14
        case .month: maximum = 240
        }
        return min(max(1, limit), maximum)
    }
}

/// The same ordered accumulation for synchronous reports and the History rail.
private final class InsightRangeFactsBuild {
    let days: [Date]
    let range: DateInterval
    let currentCalendar: Calendar
    let goalTypes: [WorkType]
    private let calendar: Calendar
    private let rows: InsightGridRows
    private var grid: [[TimeInterval]]
    private var byCategory: [WorkType: TimeInterval] = [:]
    private(set) var recordsByDay: [Date: [SessionRecord]] = [:]
    private(set) var focusedDaySet: Set<Date> = []
    private var appTotals: [String: (name: String, total: TimeInterval, longest: TimeInterval)] = [:]
    private(set) var usageByDay: [Date: [AppUsageSession]] = [:]
    private var usageDays: DayBoundsMemo
    private var creditDays: DayBoundsMemo
    private var focusedDays = 0
    private var met: [WorkType: Int] = [:]

    init?(periodStarts: [Date], days: [Date], scope: InsightRange,
          calendar: Calendar, currentCalendar: Calendar) {
        guard let first = days.min(), let last = days.max(),
              let end = SessionRecord.dayBounds(last, calendar: calendar)?.end else { return nil }
        self.days = days
        self.calendar = calendar
        self.currentCalendar = currentCalendar
        usageDays = DayBoundsMemo(calendar: calendar)
        creditDays = DayBoundsMemo(calendar: currentCalendar)
        range = DateInterval(start: calendar.startOfDay(for: first), end: end)
        rows = InsightGridRows(scope: scope, periodStarts: periodStarts, calendar: calendar)
        grid = Array(repeating: Array(repeating: 0, count: 24), count: rows.labels.count)
        goalTypes = WorkType.startable.filter { ($0.dailyGoal ?? 0) > 0 }
    }

    func addRecord(_ record: SessionRecord) {
        let start = max(record.start, range.start), end = min(record.end, range.end)
        guard end > start, record.countsAsFocus else { return }
        addFocus(start: start, end: end, type: record.workType, work: record.workSeconds(in:), record: record)
    }

    func addFocus(start: Date, end: Date, type: WorkType,
                  work: ((start: Date, end: Date)) -> TimeInterval, record: SessionRecord? = nil) {
        HourlyWork.forEachHour(from: start, to: end, calendar: calendar, work: work) { slice, hour, seconds in
            if let row = rows.row(for: slice) { grid[row][hour] += seconds }
            byCategory[type, default: 0] += seconds
        }
        guard !goalTypes.isEmpty else { return }
        var cursor = currentCalendar.startOfDay(for: start)
        var visited = 0
        while cursor < end && visited < HistoryStats.maximumCalendarDaysPerRecord {
            visited += 1
            guard let bounds = SessionRecord.dayBounds(cursor, calendar: currentCalendar) else { break }
            if work(bounds) > 0 {
                focusedDaySet.insert(cursor)
                if let record { recordsByDay[cursor, default: []].append(record) }
            }
            cursor = bounds.end
        }
    }

    func addUsage(_ session: AppUsageSession, creditBefore: Date? = nil) {
        let start = max(session.start, range.start), end = min(session.end, range.end)
        guard end > start else { return }
        var cursor = start
        var visited = 0
        while cursor < end && visited < HistoryStats.maximumCalendarDaysPerRecord {
            visited += 1
            guard let bounds = usageDays.day(holding: cursor) else { break }
            let low = max(start, bounds.start), high = min(end, bounds.end)
            if high > low {
                let seconds = high.timeIntervalSince(low)
                let existing = appTotals[session.bundleID]
                appTotals[session.bundleID] = (session.appName, (existing?.total ?? 0) + seconds,
                                               max(existing?.longest ?? 0, seconds))
            }
            cursor = bounds.end
        }
        guard !goalTypes.isEmpty else { return }
        addGoalUsage(session, from: start, to: min(end, creditBefore ?? end))
    }

    func addGoalUsage(_ session: AppUsageSession, from lower: Date, to upper: Date, creditFrom: Date? = nil) {
        var cursor = max(session.start, lower)
        let end = min(session.end, upper)
        var visited = 0
        while cursor < end && visited < HistoryStats.maximumCalendarDaysPerRecord {
            visited += 1
            guard let bounds = creditDays.day(holding: cursor) else { break }
            if focusedDaySet.contains(bounds.start), creditFrom.map({ bounds.start >= $0 }) ?? true {
                usageByDay[bounds.start, default: []].append(session)
            }
            cursor = bounds.end
        }
    }

    func addGoalCredit(_ credit: [String: TimeInterval]) {
        focusedDays += 1
        for type in goalTypes where (credit[type.rawValue] ?? 0) >= (type.dailyGoal ?? .infinity) {
            met[type, default: 0] += 1
        }
    }

    func facts() -> InsightRangeFacts {
        let appSum: TimeInterval = appTotals.values.reduce(0) { $0 + $1.total }
        var apps: [AppRank] = []
        apps.reserveCapacity(appTotals.count)
        for (key, value) in appTotals {
            let share = appSum > 0 ? value.total / appSum : 0
            apps.append(AppRank(bundleID: key, appName: value.name, total: value.total,
                                share: share, longest: value.longest))
        }
        apps.sort { a, b in
            a.total == b.total ? a.appName < b.appName : a.total > b.total
        }
        let goalRates = focusedDays == 0 ? [] : goalTypes.map {
            InsightGoalRate(workType: $0, goal: $0.dailyGoal ?? 0,
                            metDays: met[$0] ?? 0, focusedDays: focusedDays)
        }
        return InsightRangeFacts(grid: grid, rowLabels: rows.labels, rowPhrases: rows.phrases,
                                 categories: WorkTypeShare.shares(from: byCategory),
                                 apps: apps, goalRates: goalRates)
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
