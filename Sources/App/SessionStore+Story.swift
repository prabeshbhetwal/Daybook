import Foundation

/// Focus figures for Story prose and tiles. They deliberately do not reuse
/// `PeriodSummary`: that type describes observed app use and remains the
/// source for tracked bars and tracked averages.
struct StoryFocusSummary: Equatable {
    let focused: TimeInterval
    let activeDays: Int
    let averagePerActiveDay: TimeInterval
    /// An actual focus stretch, never a resumed thread total.
    let longestStretch: TimeInterval
    let longestName: String?
}

/// The evidence split behind Story's "On this Mac" tile. `tracked` is only
/// observed app use; focus work that cannot be credited by that evidence is a
/// separate qualification rather than being folded into the headline.
struct StoryUsageBreakdown: Equatable {
    /// Session time, pauses out: the headline's "logged".
    var focused: TimeInterval = 0
    let tracked: TimeInterval
    let insideSessions: TimeInterval
    let outsideSessions: TimeInterval
    let uncoveredFocus: TimeInterval
}

extension SessionStore {

    var storyAgentTimelineBuildCount: Int { agentTimelineCache.buildCount }

    func storyAgents(in bounds: DateInterval) -> StoryAgentTimelineCache.Entry {
        let moment = now()
        let model = agentActivity
        let working = model?.workingItems.filter { $0.workingSince < bounds.end } ?? []
        let waiting = model?.attentionItems.filter { $0.waitingSince < bounds.end } ?? []
        let outsideStarts = model?.storyOutsideStarts.filter { $0.start < bounds.end } ?? []
        let running = engine.runningSpan.flatMap { span in
            span.end >= bounds.start && span.start < bounds.end ? runningThread() : nil
        }
        let liveOutside = bounds.holds(moment)
            && (model?.hasOpenOutsideAgentWork == true || !working.isEmpty)
        // An absence counted as work was the session's after all.
        var absences = engine.awayDecisions.filter { $0.decision != .mergeTime }.map(\.range)
        if let pending = engine.pendingAwayRange, pending.end > pending.start {
            absences.append(DateInterval(start: pending.start, end: pending.end))
        }
        absences = absences.filter { $0.end > bounds.start && $0.start < bounds.end }
        let key = StoryAgentTimelineCache.Key(
            bounds: bounds, sessions: evidenceRevision.sessions,
            decisions: engine.decisionHistoryRevision,
            model: model.map(ObjectIdentifier.init), archive: model?.archive.revision ?? 0,
            working: working, waiting: waiting, outsideStarts: outsideStarts,
            minute: running != nil || liveOutside ? Int(floor(moment.timeIntervalSince1970 / 60)) : nil,
            runningID: running.map { $0.recordID ?? $0.threadID },
            isPaused: running != nil && isPaused, isHandedOff: running != nil && engine.isHandedOff,
            runningAgentStarts: running?.agentSpans?.map(\.start) ?? [], absences: absences)
        return agentTimelineCache.read(key) {
            let recorded = model?.storyAgentIntervals(in: bounds) ?? []
            // A run that came in with the day began on the one before it.
            let earlier = recorded.contains { $0.start <= bounds.start.addingTimeInterval(1) }
                ? model?.storyAgentIntervals(in: DateInterval(start: bounds.start.addingTimeInterval(-12 * 3_600),
                                                              end: bounds.start)) ?? [] : []
            var activity = recorded.map(AgentTimeline.Activity.recorded) + outsideStarts
            activity += working.map {
                AgentTimeline.Activity(tool: .init(adapterID: $0.adapterID), kind: .working,
                                       start: $0.workingSince, end: nil, ongoing: true)
            }
            activity += waiting.map {
                AgentTimeline.Activity(tool: .init(adapterID: $0.adapterID), kind: .waiting($0.primaryWaitKind),
                                       start: $0.waitingSince, end: nil, ongoing: true)
            }
            var sessions: [AgentTimeline.Session] = []
            // A lock or quiet too short to ask about was time away too.
            func awayDuring(_ pauses: [DateInterval]?) -> [DateInterval] {
                (pauses ?? []).filter { $0.duration >= AgentPresence.window && $0.end > bounds.start && $0.start < bounds.end }
                    .flatMap { timeAway(from: $0.start, to: $0.end) }
            }
            func append(id: UUID, start: Date, end: Date, worked: TimeInterval,
                        pauses: [DateInterval]?, lane: [AgentSpan], live: Bool) {
                let from = max(start, bounds.start), to = min(end, bounds.end)
                guard to >= from, worked > 0 || live else { return }
                absences += awayDuring(pauses)
                let edges = worked > 0
                    ? SessionDigest.activeBounds(start: from, end: to, pausedSpans: pauses, trimTrailing: !live)
                    : (start: from, end: to)
                let visible = DateInterval(start: edges.start, end: edges.end)
                let human: [DateInterval]
                if let pauses {
                    human = AgentLane.subtracting(pauses, from: [visible])
                } else {
                    // Older records may have unlocated pause time. Show a
                    // human track only where the record can place it.
                    human = worked >= visible.duration && visible.duration > 0 ? [visible]
                        : lane.filter(\.isAlongside).map { DateInterval(start: $0.start, end: $0.end) }
                }
                sessions.append(AgentTimeline.Session(id: id, bounds: visible, humanRanges: human,
                                                      worked: worked, lane: lane))
            }
            let window = (start: bounds.start, end: bounds.end)
            // A saved decision is drawn in place of its record, without a
            // session card that could disclose the connected work.
            let decisionRecords = Set(engine.awayDecisions.compactMap { $0.filedMeeting == nil ? $0.insertedRecord?.id : nil })
            for record in engine.archive.records where !record.workType.isBreak
                && record.end > bounds.start && record.start < bounds.end && !decisionRecords.contains(record.id) {
                let lane = record.agentLane ?? []
                if !lane.isEmpty || !activity.isEmpty {
                    append(id: record.id, start: record.start, end: record.end,
                           worked: record.workSeconds(in: window), pauses: record.exactPausedSpans,
                           lane: lane, live: false)
                }
            }
            if let running, !running.workType.isBreak {
                append(id: running.recordID ?? running.threadID, start: running.start, end: moment,
                       worked: running.workSeconds(in: window, now: moment), pauses: running.pausedSpans,
                       lane: running.agentSpans ?? [], live: true)
            }
            return AgentTimeline.day(in: bounds, sessions: sessions, activity: activity,
                                     earlier: earlier.map(AgentTimeline.Activity.recorded), absences: absences)
        }
    }

    func storyAgentParticipation(for session: DaySession, on day: Date) -> AgentTimeline.Participation? {
        guard let bounds = Calendar.current.dateInterval(of: .day, for: day) else { return nil }
        return storyAgents(in: bounds).timeline.sessions[session.id]
    }

    /// The History tree needs dates with only agent evidence too. These
    /// zero-figure placeholders live only in its presentation index.
    func storyAgentHistoryDates(calendar: Calendar) -> Set<Date> {
        guard let model = agentActivity else { return [] }
        let today = calendar.startOfDay(for: now())
        let identity = ObjectIdentifier(model)
        let revision = model.archive.revision
        var dates: Set<Date>
        if let cached = agentTimelineCache.historyDates, cached.calendar == calendar,
           cached.today == today, cached.model == identity, cached.revision == revision {
            dates = cached.dates
        } else {
            dates = []
            let bounds = DateInterval(start: min(today, HistoryStats.firstDay(calendar: calendar)),
                                      end: HistoryTreeBuilder.dayAfter(today, calendar: calendar))
            for record in model.archive.intervals(in: bounds) {
                var date = calendar.startOfDay(for: max(bounds.start, record.start))
                if record.certainty == .uncertainEnded {
                    if bounds.holds(record.start) { dates.insert(date) }
                    continue
                }
                var visited = 0
                while date < min(bounds.end, record.end), visited < HistoryStats.maximumCalendarDaysPerRecord {
                    dates.insert(date)
                    visited += 1
                    date = HistoryTreeBuilder.dayAfter(date, calendar: calendar)
                }
            }
            agentTimelineCache.historyDates = (calendar, today, identity, model.archive.revision, dates)
        }
        if !model.workingItems.isEmpty || !model.attentionItems.isEmpty || model.hasOpenOutsideAgentWork {
            dates.insert(today)
        }
        return dates
    }

    /// A reversible classification is itself dated History evidence even when
    /// its classified record has been removed. It never contributes fabricated
    /// focus, app use or a session count.
    func storyHistoryDaysIncludingDecisionReceipts(_ days: [HistoryDay],
                                                    calendar: Calendar = .current) -> [HistoryDay] {
        var result = days
        for receipt in engine.awayDecisions {
            var day = calendar.startOfDay(for: receipt.range.start)
            var visited = 0
            while day < receipt.range.end && visited < HistoryStats.maximumCalendarDaysPerRecord {
                visited += 1
                if !result.contains(where: { calendar.isDate($0.date, inSameDayAs: day) }) {
                    result.append(HistoryDay(date: day, tracked: 0, focused: 0,
                                             sessions: 0, appBundleIDs: [],
                                             workTypes: [receipt.workType]))
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = calendar.startOfDay(for: next)
            }
        }
        return result.sorted { $0.date > $1.date }
    }

    /// Declared focus attributable to one local day, including a running
    /// stretch where it intersects that day. The live projection is never
    /// written to `SessionArchive`.
    func storyFocusedSeconds(on day: Date) -> TimeInterval {
        let calendar = Calendar.current
        guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { return 0 }
        return storyFocusedSeconds(in: DateInterval(start: bounds.start, end: bounds.end))
    }

    /// Focused seconds per category on a day, live stretch included, for the
    /// category goals under Focus time. Same accounting as the day's total,
    /// split by what each stretch was filed under.
    func storyCategorySeconds(on day: Date) -> [WorkType: TimeInterval] {
        let calendar = Calendar.current
        guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { return [:] }
        let interval = (start: bounds.start, end: bounds.end)
        var seconds: [WorkType: TimeInterval] = [:]
        for record in engine.archive.records where record.end >= interval.start && record.start < interval.end && record.countsAsFocus {
            let worked = record.workSeconds(in: interval)
            if worked > 0 { seconds[record.workType, default: 0] += worked }
        }
        // Pause-aware, as the day's total is: capping the whole stretch's work
        // at the day's overlap gave a day the work done before a pause that
        // filled it.
        let live = engine.elapsed(in: interval)
        if live > 0 { seconds[engine.activeWorkType, default: 0] += live }
        return seconds
    }

    /// Focus sessions are threads. A resumed thread with an archived earlier
    /// stretch and a running stretch remains one session on each affected day.
    func storySessionCount(on day: Date) -> Int {
        let calendar = Calendar.current
        guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { return 0 }
        var threadIDs = Set(engine.archive.records.compactMap { record -> UUID? in
            guard record.end >= bounds.start, record.start < bounds.end, record.countsAsFocus,
                  record.workSeconds(in: bounds) > 0 else { return nil }
            return record.threadID
        })
        if storyRunningFocusSeconds(in: DateInterval(start: bounds.start, end: bounds.end)) > 0 {
            threadIDs.insert(engine.activeThreadID)
        }
        return threadIDs.count
    }

    /// The longest actual focus stretch on one local day. Resumed pieces keep
    /// one thread identity for session counts, but are never added together
    /// under a stretch label.
    func storyLongestStretch(on day: Date) -> TimeInterval {
        let calendar = Calendar.current
        guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { return 0 }
        return storyLongestFocusStretch(
            in: DateInterval(start: bounds.start, end: bounds.end))?.seconds ?? 0
    }

    /// Story's focused-period values for the currently published Review range.
    /// The range is derived even before Review has published rows, so focus-only
    /// periods remain meaningful with an otherwise empty usage archive.
    var storyFocusSummary: StoryFocusSummary {
        let bounds = storyReviewBounds()
        let calendar = Calendar.current
        var days: [Date] = []
        var cursor = bounds.start
        while cursor < bounds.end && days.count < 40 {
            days.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = calendar.startOfDay(for: next)
        }
        let focusedByDay = days.map { storyFocusedSeconds(on: $0) }
        let activeDays = focusedByDay.filter { $0 > 0 }.count
        let focused = focusedByDay.reduce(0, +)
        let longest = storyLongestFocusStretch(in: bounds)
        return StoryFocusSummary(
            focused: focused,
            activeDays: activeDays,
            averagePerActiveDay: activeDays > 0 ? focused / Double(activeDays) : 0,
            longestStretch: longest?.seconds ?? 0,
            longestName: longest?.name)
    }

    /// Evidence accounting for one explicit interval. Inside/outside classify
    /// observed app use by literal temporal membership in declared session
    /// spans. Credited focus is deliberately separate: it only determines the
    /// uncovered-work qualification below and never rewrites observed use.
    func storyUsageBreakdown(in interval: DateInterval) -> StoryUsageBreakdown {
        guard interval.duration > 0 else {
            return StoryUsageBreakdown(tracked: 0, insideSessions: 0,
                                       outsideSessions: 0, uncoveredFocus: 0)
        }
        let records = engine.archive.records.filter { $0.end >= interval.start && $0.start < interval.end }
        let usageSessions = effectiveUsageSnapshot?.restricted(to: interval).sessions
            ?? usage?.sessions.filter { $0.end > interval.start && $0.start < interval.end } ?? []
        let running = storyRunningSpan
        let runningWork = storyRunningFocusSeconds(in: interval)
        let focusRecords = records.filter { $0.countsAsFocus }
        let focused = focusRecords.reduce(0) { $0 + $1.workSeconds(in: (start: interval.start, end: interval.end)) }
            + runningWork
        let credited = storyCreditedFocusSeconds(in: interval,
                                                 records: records,
                                                 usage: usageSessions,
                                                 running: running)

        let focusRanges = mergedStoryRanges(
            focusRecords.compactMap { record -> StoryRange? in
                guard record.workSeconds(in: (start: interval.start, end: interval.end)) > 0 else {
                    return nil
                }
                return StoryRange(start: record.start, end: record.end)
            } + (runningWork > 0 ? running.map { [StoryRange(start: $0.start, end: $0.end)] } ?? [] : []),
            clippedTo: interval)

        var tracked: TimeInterval = 0
        var rawInside: TimeInterval = 0
        for session in usageSessions {
            let start = max(session.start, interval.start)
            let end = min(session.end, interval.end)
            guard end > start else { continue }
            tracked += end.timeIntervalSince(start)
            for range in focusRanges {
                let overlapStart = max(start, range.start)
                let overlapEnd = min(end, range.end)
                if overlapEnd > overlapStart {
                    rawInside += overlapEnd.timeIntervalSince(overlapStart)
                }
            }
        }
        let inside = max(0, rawInside)
        return StoryUsageBreakdown(
            focused: focused,
            tracked: tracked,
            insideSessions: inside,
            outsideSessions: max(0, tracked - inside),
            uncoveredFocus: max(0, focused - credited))
    }

    /// Resolves the up-to-date `DaySession` for a report opened on a running
    /// session, preserving single-stretch vs merged-thread scope and never
    /// resolving to an earlier ended stretch on a multi-stretch thread.
    func liveReportSession(matching session: DaySession) -> DaySession? {
        let projection = storyDayProjection(on: session.start)
        let chronologySessions: [DaySession] = projection.chronology.compactMap { item in
            if case .moment(.entry(.session(let candidate))) = item { return candidate }
            return nil
        }
        if session.stretches == 1 {
            if let exact = chronologySessions.first(where: { $0.id == session.id }) { return exact }
            if let running = chronologySessions.last(where: { $0.threadID == session.threadID && $0.isRunning }) {
                return running
            }
        }
        let groupedSessions: [DaySession] = projection.sessions.compactMap { entry in
            if case .session(let candidate) = entry { return candidate }
            return nil
        }
        if let running = groupedSessions.last(where: { $0.threadID == session.threadID && $0.isRunning }) {
            return running
        }
        if let exact = groupedSessions.first(where: { $0.id == session.id }) { return exact }
        return groupedSessions.last(where: { $0.threadID == session.threadID })
    }

    /// Day convenience so Story Day never has to reimplement local boundaries.
    func storyUsageBreakdown(on day: Date) -> StoryUsageBreakdown {
        let calendar = Calendar.current
        guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else {
            return StoryUsageBreakdown(tracked: 0, insideSessions: 0,
                                       outsideSessions: 0, uncoveredFocus: 0)
        }
        return storyUsageBreakdown(in: DateInterval(start: bounds.start, end: bounds.end))
    }

    /// Evidence accounting for the current Review period.
    var storyUsageBreakdown: StoryUsageBreakdown {
        storyUsageBreakdown(in: storyReviewBounds())
    }

    /// Adds the in-flight projection to every local day it intersects in the
    /// canonical History result. No archive record is invented, and existing
    /// archive/app identities survive.
    func storyHistoryDaysIncludingRunning(_ days: [HistoryDay]) -> [HistoryDay] {
        let calendar = Calendar.current
        guard let running = storyRunningSpan else { return days }

        var result = days
        var day = calendar.startOfDay(for: running.start)
        let finalDay = calendar.startOfDay(for: running.end)
        var guardRail = 0
        while day <= finalDay && guardRail < HistoryStats.maximumCalendarDaysPerRecord {
            guardRail += 1
            let contributed = storyRunningFocusSeconds(on: day)
            if contributed > 0 {
                if let index = result.firstIndex(where: { calendar.isDate($0.date, inSameDayAs: day) }) {
                    let existing = result[index]
                    var workTypes = existing.workTypes
                    workTypes.insert(engine.activeWorkType)
                    var threadIDs = existing.threadIDs
                    threadIDs.insert(engine.activeThreadID)
                    result[index] = HistoryDay(date: existing.date,
                                               tracked: existing.tracked,
                                               focused: existing.focused + contributed,
                                               sessions: storySessionCount(on: day),
                                               appBundleIDs: existing.appBundleIDs,
                                               workTypes: workTypes,
                                               focusByWorkType: existing.focusByWorkType
                                                   .merging([engine.activeWorkType: contributed], uniquingKeysWith: +),
                                               threadIDs: threadIDs)
                } else {
                    result.append(HistoryDay(date: day, tracked: 0, focused: contributed,
                                             sessions: storySessionCount(on: day),
                                             appBundleIDs: [], workTypes: [engine.activeWorkType],
                                             focusByWorkType: [engine.activeWorkType: contributed],
                                             threadIDs: [engine.activeThreadID]))
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = calendar.startOfDay(for: next)
        }
        return result.sorted { $0.date > $1.date }
    }

    /// The interval published by Review, including focus-only periods before
    /// a tracked rollup has produced an entry for every day.
    func storyReviewBounds() -> DateInterval {
        let calendar = periodCalendar
        if let first = reviewDays.map(\.date).min(),
           let last = reviewDays.map(\.date).max(),
           let end = SessionRecord.dayBounds(last, calendar: calendar)?.end {
            return DateInterval(start: first, end: end)
        }
        let anchor = reviewAnchor ?? calendar.startOfDay(for: now())
        let start = calendar.startOfDay(for: anchor)
        let component: Calendar.Component = reviewPeriod == .month ? .month : .weekOfYear
        let interval = calendar.dateInterval(of: component, for: start)
        let end = interval?.end ?? SessionRecord.dayBounds(start, calendar: calendar)?.end ?? start
        return DateInterval(start: interval?.start ?? start, end: end)
    }

    private struct StoryRange {
        var start: Date
        var end: Date
    }

    var storyRunningSpan: (start: Date, end: Date)? {
        guard engine.state != .idle, engine.activeCountsAsFocus else { return nil }
        return engine.runningSpan
    }

    func storyFocusedSeconds(in interval: DateInterval, records: [SessionRecord]? = nil) -> TimeInterval {
        let archived = (records ?? engine.archive.records).reduce(0) { total, record in
            guard record.end >= interval.start, record.start < interval.end, record.countsAsFocus else { return total }
            return total + record.workSeconds(in: (start: interval.start, end: interval.end))
        }
        return archived + storyRunningFocusSeconds(in: interval)
    }

    func storyRunningFocusSeconds(on day: Date) -> TimeInterval {
        let calendar = Calendar.current
        guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { return 0 }
        return storyRunningFocusSeconds(in: DateInterval(start: bounds.start, end: bounds.end))
    }

    /// Uses the engine's pause-aware live allocation, matching archived records.
    /// It is an ephemeral calculation, not a synthetic session record.
    func storyRunningFocusSeconds(in interval: DateInterval) -> TimeInterval {
        guard storyRunningSpan != nil else { return 0 }
        return engine.elapsed(in: (start: interval.start, end: interval.end))
    }

    /// Credit is calculated in canonical local-day slices. A paused span can
    /// cross midnight: capping it only once over a week would let observed use
    /// on one day consume another day's allocated work and erase that day's
    /// missing-coverage qualification.
    /// Hands-on focus backed by recorded app use on `day` (excluding quiet
    /// unattended agent time), used by the "On this Mac" breakdown so quiet
    /// agent minutes never misclassify paused app use as focus.
    func storyHandsOnFocusSeconds(on day: Date) -> TimeInterval {
        guard let usage, let bounds = SessionRecord.dayBounds(day, calendar: Calendar.current) else { return 0 }
        let snapshot = effectiveUsageSnapshot?.restricted(to: day)
        return storyCreditedFocusSeconds(
            in: DateInterval(start: bounds.start, end: bounds.end),
            records: engine.archive.records,
            usage: snapshot?.sessions ?? usage.sessions,
            running: storyRunningSpan,
            agent: .youOnly)
    }

    func storyCreditedFocusSeconds(in interval: DateInterval,
                                           records: [SessionRecord],
                                           usage: [AppUsageSession],
                                           running: (start: Date, end: Date)?,
                                           agent: AgentGoalRule? = nil) -> TimeInterval {
        let calendar = Calendar.current
        let rule = agent ?? engine.store.agentGoalRule
        var cursor = calendar.startOfDay(for: interval.start)
        var credited: TimeInterval = 0
        var guardRail = 0
        while cursor < interval.end && guardRail < HistoryStats.maximumCalendarDaysPerRecord {
            guardRail += 1
            guard let nextDay = SessionRecord.dayBounds(cursor, calendar: calendar)?.end else { break }
            let start = max(cursor, interval.start)
            let end = min(nextDay, interval.end)
            if end > start {
                let slice = DateInterval(start: start, end: end)
                credited += FocusedActiveTime.seconds(
                    in: slice,
                    records: records,
                    usage: usage,
                    running: running,
                    runningWork: storyRunningFocusSeconds(in: slice),
                    runningPaused: running == nil ? nil : engine.runningPausedSpans,
                    runningAgent: running == nil ? nil : engine.runningAgentSpans,
                    agent: rule)
            }
            cursor = nextDay
        }
        return credited
    }

    func storyLongestFocusStretch(in interval: DateInterval)
        -> (seconds: TimeInterval, name: String, start: Date)? {
        var candidates: [(seconds: TimeInterval, name: String, start: Date)] = []
        for record in engine.archive.records where record.end >= interval.start && record.start < interval.end && record.countsAsFocus {
            let seconds = record.workSeconds(in: (start: interval.start, end: interval.end))
            guard seconds > 0 else { continue }
            candidates.append((seconds: seconds,
                               name: record.workType.sessionTitle(named: record.name),
                               start: max(record.start, interval.start)))
        }
        if let running = storyRunningSpan {
            let seconds = storyRunningFocusSeconds(in: interval)
            if seconds > 0 {
                candidates.append((seconds: seconds,
                                   name: engine.activeWorkType.sessionTitle(named: engine.sessionName),
                                   start: max(running.start, interval.start)))
            }
        }
        return candidates.max { left, right in
            left.seconds == right.seconds ? left.start > right.start : left.seconds < right.seconds
        }
    }

    private func mergedStoryRanges(_ ranges: [StoryRange], clippedTo interval: DateInterval)
        -> [StoryRange] {
        let clipped = ranges.compactMap { range -> StoryRange? in
            let start = max(range.start, interval.start)
            let end = min(range.end, interval.end)
            return end > start ? StoryRange(start: start, end: end) : nil
        }
        .sorted { $0.start < $1.start }
        var result: [StoryRange] = []
        for range in clipped {
            if let last = result.last, range.start <= last.end {
                result[result.count - 1].end = max(last.end, range.end)
            } else {
                result.append(range)
            }
        }
        return result
    }
}
