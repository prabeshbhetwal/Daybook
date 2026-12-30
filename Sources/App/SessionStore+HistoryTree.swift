import Foundation

/// One immutable set of inputs to the overview. Navigation can publish
/// several times while opening a month without changing a single day.
final class HistoryGridSnapshot {
    let grid: HistoryDayGrid
    let rootLevel: HistoryLevel
    let calendar: Calendar

    init(_ grid: HistoryDayGrid, rootLevel: HistoryLevel, calendar: Calendar) {
        self.grid = grid
        self.rootLevel = rootLevel
        self.calendar = calendar
    }
}

/// What the store keeps of History's tree between archive changes. Rows,
/// summaries and the front view's read models are built from `byDate` once;
/// only the path through today needs patching as the live figures move.
final class HistoryTreeCache {
    let key: JournalKey
    let calendar: Calendar
    let top: HistoryTop
    let byDate: [Date: HistoryDay]
    let agentDates: Set<Date>
    var cachedToday: HistoryDay? { byDate[top.today] }
    // Keep the last result per place, never a series of ticker snapshots.
    static let placeLimit = 64
    var rows: [String: (live: HistoryDay?, value: [HistoryRow])] = [:]
    var summaries: [String: (live: HistoryDay?, base: HistorySummary, value: HistorySummary)] = [:]
    var facts: (focus: TimeInterval, value: [String: HistoryRowFacts])?
    // Only one week can be unfolded. Its strips need no app timelines or Story cards.
    var stripWeek: DateInterval?
    var stripRecords: [SessionRecord] = []
    var strips: [Date: [DayEntry]] = [:]
    /// The day grid as the index knew it. `gridBuilt` tells a grid that does
    /// not exist (a week on top, or no record) from one not built yet.
    var gridBuilt = false
    var overview: HistoryGridSnapshot?
    var gridFocus: TimeInterval = 0
    /// What the whole record says about its days, as the index knew them.
    var record: HistoryRecord?
    /// Each place's seconds by category, by place id, with today left out.
    var categories: [String: [WorkType: TimeInterval]] = [:]

    init(key: JournalKey, calendar: Calendar, days: [HistoryDay], today: Date, agentDates: Set<Date> = []) {
        self.key = key
        self.calendar = calendar
        self.agentDates = agentDates
        let recorded = Set(days.map { calendar.startOfDay(for: $0.date) })
        let withAgents = days + agentDates.subtracting(recorded).map(Self.agentDay(on:))
        top = HistoryTreeBuilder.top(days: withAgents, today: today, calendar: calendar)
        byDate = HistoryTreeBuilder.index(withAgents, calendar: calendar)
    }

    static func agentDay(on date: Date) -> HistoryDay {
        HistoryDay(date: date, tracked: 0, focused: 0, sessions: 0, appBundleIDs: [], workTypes: [],
                   hasAgentActivity: true)
    }
}

extension SessionStore {
    /// Monday-first, so weeks in History are Monday to Sunday. Read each
    /// time, so a Mac that changes time zone is not held to the old one.
    static var historyCalendar: Calendar { HistoryTreeBuilder.calendar(.current) }

    /// The one calendar Review, Insights, the story, History and its search
    /// work their periods out in: Gregorian in the Mac's zone, weeks from
    /// Monday, so every period matches its Gregorian title.
    var periodCalendar: Calendar { (periodCalendarBase ?? .current).forPeriods }

    /// The top of History's tree for the current record and today.
    func historyTop() -> HistoryTop {
        tree().top
    }

    var hasHistoryTimelineEvidence: Bool { !historyDays.isEmpty || !tree().agentDates.isEmpty }

    /// One archive pass per opened week. A running stretch can reach back
    /// across midnight, so never keep its digest after this read.
    func historyStripEntries(on date: Date) -> [DayEntry] {
        let state = tree()
        let calendar = state.calendar
        let day = calendar.startOfDay(for: date)
        if state.stripWeek?.holds(day) != true {
            let week = HistoryTreeBuilder.period(.week, containing: day, calendar: calendar)
            state.stripWeek = week
            state.stripRecords = engine.archive.records.filter { $0.end >= week.start && $0.start < week.end }
            state.strips.removeAll(keepingCapacity: true)
            historyTreeComputeCount &+= 1
        }
        let running = engine.runningSpan.flatMap { span -> RunningThread? in
            guard span.end > day, span.start < HistoryTreeBuilder.dayAfter(day, calendar: calendar) else { return nil }
            return runningThread()
        }
        if running == nil, let entries = state.strips[day] { return entries }
        let entries = SessionDigest.entries(records: state.stripRecords, running: running,
                                            now: now(), day: day, calendar: calendar)
        if running == nil { state.strips[day] = entries }
        return entries
    }

    /// The rows under a place, or the root rows for nil. Patch once per live
    /// change, even when navigation, the headline and the tree read together.
    func historyRows(under parent: HistoryPlace?) -> [HistoryRow] {
        historyRows(under: parent, in: tree())
    }

    private func historyRows(under parent: HistoryPlace?, in state: HistoryTreeCache) -> [HistoryRow] {
        let key = parent?.id ?? "root"
        let live = (parent?.span ?? state.top.span).holds(state.top.today) ? liveToday(state) : nil
        let rows: [HistoryRow]
        if let cached = state.rows[key] {
            guard cached.live != live else { return cached.value }
            rows = HistoryTreeBuilder.patching(cached.value, byDate: state.byDate, cachedToday: cached.live,
                                               live: live, calendar: state.calendar)
        } else {
            historyTreeComputeCount &+= 1
            let base = HistoryTreeBuilder.rows(under: parent, top: state.top, byDate: state.byDate, calendar: state.calendar)
            rows = HistoryTreeBuilder.patching(base, byDate: state.byDate, cachedToday: state.cachedToday,
                                               live: live, calendar: state.calendar)
            if state.rows.count >= HistoryTreeCache.placeLimit { state.rows.removeAll(keepingCapacity: true) }
        }
        state.rows[key] = (live, rows)
        return rows
    }

    /// The headline's figures for the top period, live for today.
    func historySummary() -> HistorySummary {
        historySummary(for: nil)
    }

    /// A place's figures and its best child, or the top period's for nil.
    /// Cached as the rows are; today's change is laid over the cached total.
    func historySummary(for place: HistoryPlace?) -> HistorySummary {
        let state = tree()
        let key = place?.id ?? "root"
        let live = (place?.span ?? state.top.span).holds(state.top.today) ? liveToday(state) : nil
        let cached = state.summaries[key]
        if let cached, cached.live == live { return cached.value }
        let top = place.map { HistoryTop(place: $0, firstDay: $0.span.start, today: state.top.today,
                                           calendar: state.calendar) } ?? state.top
        let base: HistorySummary
        if let cached {
            base = cached.base
        } else {
            historyTreeComputeCount &+= 1
            base = HistoryTreeBuilder.summary(top: top, byDate: state.byDate, calendar: state.calendar)
            if state.summaries.count >= HistoryTreeCache.placeLimit { state.summaries.removeAll(keepingCapacity: true) }
        }
        let value = HistoryTreeBuilder.patching(base, top: top, byDate: state.byDate, cachedToday: state.cachedToday,
                                               live: live, calendar: state.calendar)
        state.summaries[key] = (live, base, value)
        return value
    }

    /// The `level` period inside a span with the most focus, live for today:
    /// any range's best day, week or month, from the same day index as the rows.
    func historyBest(_ level: HistoryLevel, in span: DateInterval) -> (place: HistoryPlace, focused: TimeInterval)? {
        let state = tree()
        return HistoryTreeBuilder.best(level, in: span, byDate: state.byDate, live: liveToday(state),
                                       calendar: state.calendar)
    }

    /// A place's focus by category, largest first, live for today. Read from
    /// the same day index as the rows, so a card's split and its figure agree.
    /// The days are walked once per archive state, today left out; today's
    /// live figures are added on each read.
    func historyCategories(for place: HistoryPlace) -> [WorkTypeShare] {
        let state = tree()
        let calendar = state.calendar
        let today = state.top.today
        var seconds: [WorkType: TimeInterval]
        if let cached = state.categories[place.id] {
            seconds = cached
        } else {
            historyTreeComputeCount &+= 1
            seconds = [:]
            var cursor = calendar.startOfDay(for: place.span.start)
            while cursor < place.span.end {
                if cursor != today { Self.add(state.byDate[cursor], to: &seconds) }
                cursor = HistoryTreeBuilder.dayAfter(cursor, calendar: calendar)
            }
            if state.categories.count >= HistoryTreeCache.placeLimit { state.categories.removeAll(keepingCapacity: true) }
            state.categories[place.id] = seconds
        }
        if calendar.startOfDay(for: place.span.start) <= today, today < place.span.end {
            Self.add(liveToday(state) ?? state.byDate[today], to: &seconds)
        }
        return WorkTypeShare.shares(from: seconds)
    }

    /// A place's category split as the bar parts its row draws; the same
    /// figures as `historyCategories(for:)`.
    func historySplit(for place: HistoryPlace) -> [HistorySplitPart] {
        HistorySplit.parts(historyCategories(for: place))
    }

    /// The day grid of the whole record, live for today. Built once per
    /// archive state; a running session only redraws today's cell.
    func historyDayGrid() -> HistoryDayGrid? { historyOverview()?.grid }

    /// Keep the grid, month actions and calendar on one tree revision.
    /// A focus change can reuse the exact calendar that laid out its cells.
    func historyOverview() -> HistoryGridSnapshot? {
        let state = tree()
        let calendar = state.calendar
        func snapshot(_ grid: HistoryDayGrid) -> HistoryGridSnapshot {
            HistoryGridSnapshot(grid, rootLevel: state.top.rootLevel, calendar: calendar)
        }
        if !state.gridBuilt {
            historyTreeComputeCount &+= 1
            state.overview = HistoryDayGridBuilder.grid(top: state.top, byDate: state.byDate, calendar: calendar).map(snapshot)
            state.gridBuilt = true
            state.gridFocus = state.cachedToday?.focused ?? 0
        }
        if let grid = state.overview?.grid, let live = liveToday(state), live.focused != state.gridFocus {
            state.overview = snapshot(HistoryDayGridBuilder.patching(grid, live: live, today: state.top.today, calendar: calendar))
            state.gridFocus = live.focused
        }
        return state.overview
    }

    /// What stands out about each root row, by place id, live for today. The
    /// record the rows are judged against is walked once per archive state;
    /// only a change to focus can move a fact within that day.
    func historyRowFacts() -> [String: HistoryRowFacts] {
        let state = tree()
        let live = liveToday(state)
        let focus = live?.focused ?? 0
        if let cached = state.facts, cached.focus == focus { return cached.value }
        // A second tree lookup could roll over to a different day mid-read.
        let rows = historyRows(under: nil, in: state)
        let record: HistoryRecord
        if let cached = state.record {
            record = cached
        } else {
            historyTreeComputeCount &+= 1
            record = HistoryRecord.of(byDate: state.byDate)
            state.record = record
        }
        let facts = HistoryRowFactsBuilder.facts(
            rows: rows, top: state.top,
            record: record.patched(live: live, cachedToday: state.cachedToday,
                                   byDate: state.byDate, calendar: state.calendar),
            calendar: state.calendar)
        state.facts = (focus, facts)
        return facts
    }

    private static func add(_ day: HistoryDay?, to seconds: inout [WorkType: TimeInterval]) {
        for (type, value) in day?.focusByWorkType ?? [:] { seconds[type, default: 0] += value }
    }

    private func liveToday(_ state: HistoryTreeCache) -> HistoryDay? {
        // Newest first. Stop at the first past day even when today is empty.
        guard let first = historyDays.first(where: { $0.date < state.top.span.end }),
              first.date >= state.top.today else {
            return state.agentDates.contains(state.top.today) ? HistoryTreeCache.agentDay(on: state.top.today) : nil
        }
        return first
    }

    private func tree() -> HistoryTreeCache {
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("tree.read")
        defer { HistoryPerformance.end("tree.read", measurement) }
        #endif
        let calendar = periodCalendar
        let key = JournalKey(evidence: evidenceRevision, indexGeneration: historyIndexGeneration,
                             dayCount: historyDays.count, oldest: historyDays.last?.date)
        let today = calendar.startOfDay(for: now())
        let agentDates = storyAgentHistoryDates(calendar: calendar)
        // refreshHistory drops the tree if a live checkpoint touched a past
        // day. Today's overlay and beats alone do not change the archive.
        if let cached = historyTreeCache, cached.calendar == calendar, cached.top.today == today,
           cached.key.indexGeneration == key.indexGeneration, cached.key.dayCount == key.dayCount,
           cached.key.oldest == key.oldest, cached.agentDates == agentDates,
           cached.key.evidence.sameArchive(as: key.evidence) { return cached }
        historyTreeComputeCount &+= 1
        let fresh = HistoryTreeCache(key: key, calendar: calendar, days: historyDays,
                                     today: today, agentDates: agentDates)
        historyTreeCache = fresh
        return fresh
    }
}
