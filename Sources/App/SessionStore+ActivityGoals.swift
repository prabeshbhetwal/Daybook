import Foundation

/// Activity goals: coding (or writing and AI, or design) counted in any focus
/// session, whatever the session is filed under.
extension SessionStore {
    /// The day's focus by purpose raw value: each focus session row's credited
    /// seconds from its phases' shape, capped at the ring. Held until the
    /// evidence changes, and for today or a day the running session reaches,
    /// until the minute turns over, like the rail's figures it is drawn beside.
    func focusByPurpose(on requested: Date) -> [String: TimeInterval] {
        focusByPurpose(on: requested, excludingWorkType: nil, excludingSpans: [], ringOverride: nil)
    }

    /// The day's focus by purpose raw value, optionally excluding stretches of
    /// `excludingWorkType` and wall-clock intervals in `excludingSpans` so
    /// unified category goals can union explicit sessions with app-attributed
    /// work in other focus sessions without double counting.
    func focusByPurpose(on requested: Date,
                        excludingWorkType: WorkType?,
                        excludingSpans: [DateInterval],
                        ringOverride: TimeInterval?,
                        dayRecords: [SessionRecord]? = nil,
                        dayUsage: [AppUsageSession]? = nil,
                        cacheActivity: Bool = true) -> [String: TimeInterval] {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: requested)
        let isFiltered = excludingWorkType != nil || !excludingSpans.isEmpty
        let minute = calendar.isDate(day, inSameDayAs: now()) || engine.runningSpan != nil
            ? Int(now().timeIntervalSinceReferenceDate / 60) : 0
        // A changed app category moves time between activities with no new evidence.
        let rule = engine.store.agentGoalRule
        let overrides = SessionActivityShape.digest(engine.store.purposeOverrides)
            + "|\(AppPurposeCatalog.shared.generation)|\(rule.policy.rawValue)|\(rule.limit)"
        let live = minute != 0 ? liveSessionKey : .idle
        if !isFiltered, let cached = focusByPurposeCache, cached.day == day, cached.revision == evidenceRevision,
           cached.minute == minute, cached.overrides == overrides, cached.live == live {
            return cached.value
        }
        // The digest alone, as the projection builds its rows: the whole projection (stats, details,
        // timeline) is far more than a day's session rows, and a miss comes with every app switch.
        let dayBounds = SessionRecord.dayBounds(day, calendar: calendar)
        let runningTouchesDay = dayBounds.map { bounds in
            engine.runningSpan.map { $0.end > bounds.start && $0.start < bounds.end } ?? false
        } ?? false
        let sourceRecords = dayRecords ?? dayBounds.map { bounds in
            engine.archive.records.filter { $0.end >= bounds.start && $0.start < bounds.end }
        } ?? engine.archive.records
        let recordsByID = Dictionary(sourceRecords.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = SessionDigest.entries(records: sourceRecords,
                                            running: runningTouchesDay ? runningThread() : nil,
                                            now: now(), day: day, calendar: calendar)
        // Slices, not whole rows: a paused stretch covers nothing, and a row that folds an Unsorted
        // stretch with a focus one it was continued into counts the focus one.
        let rows = entries.flatMap { entry -> [(span: DateInterval, credited: [String: TimeInterval])] in
            guard case .session(let session) = entry else { return [] }
            let focus = focusIntervals(of: session, excludingWorkType: excludingWorkType,
                                       excludingSpans: excludingSpans, recordsByID: recordsByID)
            guard !focus.isEmpty,
                  let shape = sessionActivity(for: session, recordsByID: recordsByID,
                                              dayUsage: dayUsage, cacheResult: cacheActivity) else { return [] }
            return DailyGoalList.focusSlices(credited: shape.credited, phases: shape.phases,
                                             span: DateInterval(start: session.start, end: max(session.start, session.end)),
                                             focus: focus)
        }
        // The ring's figure worked out afresh: today's published goal moves only on a tick, and a
        // stale one would cap the rows for the whole minute this is held.
        let ring = ringOverride ?? focusedActiveSeconds(on: day)
        let sessions = entries.compactMap { entry -> DaySession? in
            if case .session(let session) = entry { return session } else { return nil }
        }
        let value = DailyGoalList.focusByPurpose(rows: rows, ring: ring)
            .merging(agentFocusByPurpose(sessions, on: day, rule: rule,
                                         excludingWorkType: excludingWorkType,
                                         excludingSpans: excludingSpans,
                                         recordsByID: recordsByID,
                                         dayUsage: dayUsage,
                                         cacheActivity: cacheActivity),
                     uniquingKeysWith: +)
            .mapValues { min($0, max(0, ring)) }
        if !isFiltered {
            focusByPurposeCache = (day, evidenceRevision, minute, overrides, live, value)
        }
        return value
    }

    /// The spans of a row's stretches filed under a category that counts as focus. A row's own
    /// category is its first stretch's, so each record is asked for its own.
    func focusIntervals(of session: DaySession,
                        excludingWorkType: WorkType? = nil,
                        excludingSpans: [DateInterval] = [],
                        recordsByID: [UUID: SessionRecord]? = nil) -> [DateInterval] {
        let records: [SessionRecord]
        if let recordsByID {
            records = session.recordIDs.compactMap { recordsByID[$0] }
        } else {
            records = engine.archive.records.filter { session.recordIDs.contains($0.id) }
        }
        let counted = records.filter { $0.workType.countsAsFocus && $0.workType != excludingWorkType }
            .map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }
        // A stretch with no record yet is the running one: it counts as the session now running is filed.
        let recorded = records.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }
        // Real overlap, not a shared endpoint: a reset starts the next stretch the instant the last one ends.
        let unrecorded = session.spans.filter { span in
            !recorded.contains { ($0.intersection(with: span)?.duration ?? 0) > 0 }
        }
        let liveType = session.isRunning ? engine.activeWorkType : session.workType
        let runningCounts = liveType.countsAsFocus && liveType != excludingWorkType
        let combined = counted + (runningCounts ? unrecorded : [])
        return excludingSpans.isEmpty ? combined : DailyGoalList.subtracting(excludingSpans, from: combined)
    }

    /// The activity targets in use, with the day's count of each. A closed day with a saved result
    /// shows what was recorded, so recategorising an app today cannot turn a met goal missed.
    func activityTargets(on day: Date) -> [(id: UUID, purpose: AppPurpose, goal: TimeInterval, achieved: TimeInterval)] {
        let targets = DailyGoalList.activityTargets(goalItems)
        guard !targets.isEmpty else { return [] }
        let calendar = Calendar.current
        let saved = calendar.startOfDay(for: day) < calendar.startOfDay(for: now())
            ? engine.store.goalResultsByDay[DailyGoalList.dayKey(day, calendar: calendar)] ?? [] : []
        let unsaved = targets.contains { target in !saved.contains { $0.goalID == target.id } }
        let credit = unsaved ? focusByPurpose(on: day) : [:]
        let categoryCredits = unsaved ? storyRailDay(on: day).creditByCategory : [:]
        let goalable = WorkType.goalable
        return targets.compactMap { target in
            if let result = saved.first(where: { $0.goalID == target.id }) {
                guard result.paused != true else { return nil }
                return (target.id, target.purpose, result.amount, result.counted)
            }
            let byPurpose = credit[target.purpose.rawValue] ?? 0
            let byCategory = target.purpose.matchingWorkType(in: goalable)
                .flatMap { categoryCredits[$0.rawValue] } ?? 0
            return (target.id, target.purpose, target.goal, max(byPurpose, byCategory))
        }
    }
}
