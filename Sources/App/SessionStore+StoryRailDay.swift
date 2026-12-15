import Foundation

/// What the dashboard's rail shows for one day: the goal, the ranked apps
/// and the rhythm by hour. The dashboard keeps these for the day it shows;
/// History asks for any other day and gets the same figures, built from the
/// same evidence the same way.
struct StoryRailDay: Equatable {
    let goal: GoalProgress
    let apps: [AppRank]
    let rhythm: [RhythmHour]
    let rhythmPeak: String?
    /// The day in eight 3-hour blocks, with focus told apart from other use.
    var blocks: [RhythmBlock] = []
    /// Focus with app use recorded, per category id, as the daily goal counts
    /// it: what each category goal is measured against.
    var creditByCategory: [String: TimeInterval] = [:]
}

/// Weak-key taxonomy stamp for `storyRailDayCache` so changes to app categories
/// or activity rules invalidate cached `creditByCategory` immediately without
/// altering `SessionStore.swift`'s stored properties.
private final class RailTaxonomyStampCache {
    private struct Entry {
        weak var store: SessionStore?
        var stamp: String
    }

    private static let lock = NSLock()
    private static var entries: [ObjectIdentifier: Entry] = [:]

    static func matches(_ store: SessionStore, stamp: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let key = ObjectIdentifier(store)
        return entries[key]?.store === store && entries[key]?.stamp == stamp
    }

    static func record(_ store: SessionStore, stamp: String) {
        lock.lock()
        defer { lock.unlock() }
        if entries.count > 16 {
            entries = entries.filter { $0.value.store != nil }
        }
        entries[ObjectIdentifier(store)] = Entry(store: store, stamp: stamp)
    }
}

extension SessionStore {
    /// One day's rail figures, cached until the evidence changes (and, for
    /// today or any day the running session reaches into, until the minute
    /// turns over: yesterday's goal counts a session still open past midnight,
    /// and discarding that session must not leave its credit behind).
    func storyRailDay(on requested: Date) -> StoryRailDay {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: requested)
        let isCurrentDay = calendar.isDate(day, inSameDayAs: now())
        let runningTouchesDay = calendar.dateInterval(of: .day, for: day).map { bounds in
            engine.runningSpan.map { $0.end > bounds.start && $0.start < bounds.end } ?? false
        } ?? false
        let minute = isCurrentDay || runningTouchesDay ? Int(now().timeIntervalSinceReferenceDate / 60) : 0
        let revision = evidenceRevision
        let dailyGoal = engine.store.dailyGoal
        let agentGoalRule = engine.store.agentGoalRule
        let railTaxonomy = SessionActivityShape.digest(engine.store.purposeOverrides)
            + "|\(AppPurposeCatalog.shared.generation)|\(engine.store.activityRuleVersion)"
        let live = isCurrentDay || runningTouchesDay ? liveSessionKey : .idle
        if let cached = storyRailDayCache, cached.day == day, cached.revision == revision,
           cached.minute == minute, cached.dailyGoal == dailyGoal, cached.agentGoalRule == agentGoalRule,
           cached.live == live, RailTaxonomyStampCache.matches(self, stamp: railTaxonomy) {
            return cached.reading
        }
        let reading: StoryRailDay
        if let usage {
            let snapshot = effectiveUsageSnapshot?.restricted(to: day)
            let stats = DashboardStats(sessions: engine.archive, usage: usage, usageSnapshot: snapshot, now: now)
            let segments = stats.timeline(for: day)
            let rhythm = stats.timelineWindow(for: day).map { Rhythm.hours(segments: segments, window: $0) } ?? []
            let dayUsage = snapshot?.sessions ?? usage.sessions
            let dayBounds = SessionRecord.dayBounds(day, calendar: calendar)
            let dayRecords = dayBounds.map { bounds in
                engine.archive.records.filter { $0.end >= bounds.start && $0.start < bounds.end }
            } ?? engine.archive.records
            reading = StoryRailDay(
                goal: isCurrentDay ? goal
                    : GoalProgress(goal: engine.store.dailyGoal,
                                   achieved: focusedActiveSeconds(on: day, usageSnapshot: snapshot), typical: nil),
                apps: stats.rankedApps(for: day),
                rhythm: rhythm,
                rhythmPeak: Rhythm.peakLabel(rhythm) { DateFormats.hourLabel($0) },
                blocks: rhythmBlocks(segments: segments, day: day, records: dayRecords, usage: dayUsage),
                creditByCategory: categoryCredit(on: day, usage: dayUsage, records: dayRecords))
        } else {
            reading = StoryRailDay(goal: GoalProgress(goal: engine.store.dailyGoal, achieved: 0, typical: nil),
                                   apps: [], rhythm: [], rhythmPeak: nil)
        }
        storyRailDayCache = (day, revision, minute, dailyGoal, agentGoalRule, live, reading)
        RailTaxonomyStampCache.record(self, stamp: railTaxonomy)
        return reading
    }

    /// Eight credit calls, one per block, made once a minute at most: the
    /// reading above is cached on the evidence and the minute. Uses hands-on
    /// focus (`agent: .youOnly`) because `RhythmBlock` partitions recorded
    /// foreground app use into focus vs other app use.
    private func rhythmBlocks(segments: [TimelineSegment], day: Date,
                              records: [SessionRecord],
                              usage: [AppUsageSession]) -> [RhythmBlock] {
        let running = storyRunningSpan
        return Rhythm.blocks(segments: segments, day: day, now: now()) { block in
            storyCreditedFocusSeconds(in: block, records: records, usage: usage, running: running, agent: .youOnly)
        }
    }

    /// Each category's unified credited focus on a day, capped at the day's
    /// focus ring: the deduplicated union of (a) focused active time in
    /// sessions explicitly filed under that `WorkType` AND (b) active focused
    /// time in apps mapped to that category (via a matching focused `AppPurpose`
    /// with user overrides, or via enabled `ActivityRule`s) inside any
    /// `countsAsFocus` session.
    func categoryCredit(on day: Date, usage: [AppUsageSession],
                        records: [SessionRecord]? = nil,
                        onlyTypes: [WorkType]? = nil,
                        cacheActivity: Bool = true) -> [String: TimeInterval] {
        guard let bounds = SessionRecord.dayBounds(day, calendar: Calendar.current) else { return [:] }
        let interval = DateInterval(start: bounds.start, end: bounds.end)
        let sourceRecords = records ?? engine.archive.records.filter { $0.end >= bounds.start && $0.start < bounds.end }
        let running = storyRunningSpan
        let ring = storyCreditedFocusSeconds(in: interval, records: sourceRecords, usage: usage, running: running)
        guard ring > 0 else { return [:] }

        let types: [WorkType]
        if let onlyTypes {
            types = onlyTypes
        } else {
            var set = Set(sourceRecords.filter {
                $0.workSeconds(in: (start: bounds.start, end: bounds.end)) > 0 && $0.workType.countsAsFocus
            }.map(\.workType))
            if running != nil, engine.activeWorkType.countsAsFocus { set.insert(engine.activeWorkType) }
            // Include startable focus categories in the catalogue so a user's
            // Coding (or rule-backed) category goal credits matching apps used
            // inside Deep work sessions even when zero sessions were filed directly under it.
            set.formUnion(WorkType.goalable)
            types = Array(set)
        }

        let enabledRules = engine.store.activityRules.filter(\.isEnabled)
        let overrides = engine.store.purposeOverrides
        var credit: [String: TimeInterval] = [:]

        for type in types {
            let explicitRecords = sourceRecords.filter { $0.workType == type }
            let runningIsType = running != nil && engine.activeWorkType == type
            let explicitSeconds = storyCreditedFocusSeconds(
                in: interval, records: explicitRecords, usage: usage,
                running: runningIsType ? running : nil)

            let bridgedPurpose = AppPurpose.matching(workType: type).flatMap { $0.isFocused ? $0 : nil }
            let ruleBundleIDs = Set(enabledRules.filter { $0.workType == type }.flatMap(\.bundleIDs))

            if bridgedPurpose == nil && ruleBundleIDs.isEmpty {
                if explicitSeconds > 0 { credit[type.rawValue] = min(ring, explicitSeconds) }
                continue
            }

            let explicitSpans = activeIntervals(of: explicitRecords,
                                                running: runningIsType ? running : nil,
                                                within: interval)
            var bridgedSeconds: TimeInterval = 0
            if let bridgedPurpose {
                bridgedSeconds = focusByPurpose(on: day, excludingWorkType: type,
                                                excludingSpans: explicitSpans,
                                                ringOverride: ring,
                                                dayRecords: sourceRecords,
                                                dayUsage: usage,
                                                cacheActivity: cacheActivity)[bridgedPurpose.rawValue] ?? 0
            }

            var ruleSeconds: TimeInterval = 0
            if !ruleBundleIDs.isEmpty {
                let otherRecords = sourceRecords.filter { $0.workType.countsAsFocus && $0.workType != type }
                let otherRunning = (running != nil && engine.activeWorkType.countsAsFocus && engine.activeWorkType != type)
                    ? running : nil
                if !otherRecords.isEmpty || otherRunning != nil {
                    // Exclude only intervals actually credited via `bridgedPurpose`
                    // (e.g. exact beat slices for ambiguous browsers such as Dia),
                    // never entire mixed phases containing non-bridged rule apps.
                    let needsBridgedSpans: Bool
                    if let bridgedPurpose {
                        needsBridgedSpans = bridgedPurpose.canBeWatched
                            || usage.contains { seg in
                                seg.end > seg.start
                                    && ruleBundleIDs.contains(seg.bundleID.lowercased())
                                    && ActivityCredit.isAmbiguous(seg.bundleID, overrides)
                            }
                    } else {
                        needsBridgedSpans = false
                    }
                    let bridgedSpans: (allApps: [DateInterval], ambiguousOnly: [DateInterval])
                    if needsBridgedSpans, let purpose = bridgedPurpose {
                        bridgedSpans = bridgedCreditedSpans(on: day, purpose: purpose,
                                                            excludingWorkType: type,
                                                            excludingSpans: explicitSpans,
                                                            dayRecords: sourceRecords,
                                                            dayUsage: usage,
                                                            cacheActivity: cacheActivity)
                    } else {
                        bridgedSpans = ([], [])
                    }
                    let ruleUsage = ruleAttributedUsage(from: usage, ruleBundleIDs: ruleBundleIDs,
                                                        excludingPurpose: bridgedPurpose,
                                                        overrides: overrides,
                                                        excludingSpans: explicitSpans + bridgedSpans.allApps,
                                                        ambiguousExcludingSpans: bridgedSpans.ambiguousOnly)
                    if !ruleUsage.isEmpty {
                        ruleSeconds = storyCreditedFocusSeconds(in: interval, records: otherRecords,
                                                                usage: ruleUsage, running: otherRunning,
                                                                agent: .youOnly)
                    }
                }
            }

            let unified = min(ring, explicitSeconds + bridgedSeconds + ruleSeconds)
            if unified > 0 { credit[type.rawValue] = unified }
        }
        return credit
    }

    /// Active (non-paused) intervals of explicit `records` and optional running
    /// span, clipped to `dayBounds`, so overlapping other focus sessions never
    /// double-count seconds already credited to explicit sessions.
    private func activeIntervals(of records: [SessionRecord],
                                 running: (start: Date, end: Date)?,
                                 within dayBounds: DateInterval) -> [DateInterval] {
        var spans: [DateInterval] = []
        for record in records {
            let start = max(record.start, dayBounds.start), end = min(record.end, dayBounds.end)
            guard end > start else { continue }
            let raw = [DateInterval(start: start, end: end)]
            if let paused = record.exactPausedSpans, !paused.isEmpty {
                spans += DailyGoalList.subtracting(paused, from: raw)
            } else {
                spans += raw
            }
        }
        if let running {
            let start = max(running.start, dayBounds.start), end = min(running.end, dayBounds.end)
            if end > start {
                let raw = [DateInterval(start: start, end: end)]
                if let paused = engine.runningPausedSpans, !paused.isEmpty {
                    spans += DailyGoalList.subtracting(paused, from: raw)
                } else {
                    spans += raw
                }
            }
        }
        return spans
    }

    /// Exact spans inside other focus sessions already credited to `purpose`
    /// by beat derivation (falling back to phase-level exclusion for ambiguous
    /// browsers only when beats have expired), so rule-attributed usage never
    /// double-counts bridged minutes while preserving non-bridged rule apps in
    /// mixed phases.
    private func bridgedCreditedSpans(on day: Date,
                                      purpose: AppPurpose,
                                      excludingWorkType: WorkType,
                                      excludingSpans: [DateInterval],
                                      dayRecords: [SessionRecord],
                                      dayUsage: [AppUsageSession],
                                      cacheActivity: Bool) -> (allApps: [DateInterval], ambiguousOnly: [DateInterval]) {
        let calendar = Calendar.current
        let runningTouchesDay = calendar.dateInterval(of: .day, for: day).map { bounds in
            engine.runningSpan.map { $0.end > bounds.start && $0.start < bounds.end } ?? false
        } ?? false
        let recordsByID = Dictionary(dayRecords.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = SessionDigest.entries(records: dayRecords,
                                            running: runningTouchesDay ? runningThread() : nil,
                                            now: now(), day: day, calendar: calendar)
        let overrides = engine.store.purposeOverrides
        let moment = now()
        var exactSpans: [DateInterval] = []
        var ambiguousPhaseSpans: [DateInterval] = []
        for entry in entries {
            guard case .session(let session) = entry else { continue }
            let focus = focusIntervals(of: session, excludingWorkType: excludingWorkType,
                                       excludingSpans: excludingSpans, recordsByID: recordsByID)
            guard !focus.isEmpty else { continue }
            let bounds = DateInterval(start: session.start, end: max(session.start, session.end))
            guard bounds.duration > 0 else { continue }
            if let exact = bridgedPurposeExactSpans(for: session, purpose: purpose, bounds: bounds,
                                                    recordsByID: recordsByID, at: moment) {
                for slice in exact {
                    for allowed in focus {
                        if let overlap = slice.intersection(with: allowed), overlap.duration > 0 {
                            exactSpans.append(overlap)
                        }
                    }
                }
                continue
            }
            guard let shape = sessionActivity(for: session, recordsByID: recordsByID,
                                              dayUsage: dayUsage, cacheResult: cacheActivity),
                  shape.fidelity == .beats else { continue }
            for phase in shape.phases where phase.counted && phase.end > phase.start {
                let credited = phase.credited[purpose.rawValue] ?? 0
                guard credited > 0 else { continue }
                let phaseSpan = DateInterval(start: phase.start, end: phase.end)
                // Only exclude ambiguous browser usage in a stored beat phase when
                // the phase's bridged credit exceeds fixed-purpose usage for `purpose`.
                let fixedBridged = dayUsage.reduce(0.0) { total, seg in
                    guard seg.end > phaseSpan.start && seg.start < phaseSpan.end,
                          !ActivityCredit.isAmbiguous(seg.bundleID, overrides),
                          PurposeMap.purpose(for: seg.bundleID, activity: .active, overrides: overrides) == purpose else {
                        return total
                    }
                    let lo = max(seg.start, phaseSpan.start), hi = min(seg.end, phaseSpan.end)
                    return hi > lo ? total + hi.timeIntervalSince(lo) : total
                }
                guard credited > fixedBridged + 1 else { continue }
                for allowed in focus {
                    if let overlap = phaseSpan.intersection(with: allowed), overlap.duration > 0 {
                        ambiguousPhaseSpans.append(overlap)
                        if purpose.canBeWatched { exactSpans.append(overlap) }
                    }
                }
            }
        }
        return (AgentLane.merged(exactSpans), AgentLane.merged(ambiguousPhaseSpans))
    }

    /// Usage segments belonging to an enabled `ActivityRule`'s apps that are
    /// not already credited via `excludingPurpose` and fall outside `excludingSpans`.
    private func ruleAttributedUsage(from usage: [AppUsageSession],
                                     ruleBundleIDs: Set<String>,
                                     excludingPurpose: AppPurpose?,
                                     overrides: [String: String],
                                     excludingSpans: [DateInterval],
                                     ambiguousExcludingSpans: [DateInterval] = []) -> [AppUsageSession] {
        var result: [AppUsageSession] = []
        for seg in usage {
            let key = seg.bundleID.lowercased()
            guard ruleBundleIDs.contains(key), seg.end > seg.start else { continue }
            let ambiguous = ActivityCredit.isAmbiguous(seg.bundleID, overrides)
            if let excludingPurpose,
               !ambiguous,
               PurposeMap.purpose(for: seg.bundleID, activity: .active, overrides: overrides) == excludingPurpose {
                continue
            }
            let exclusions = ambiguous && !ambiguousExcludingSpans.isEmpty
                ? excludingSpans + ambiguousExcludingSpans : excludingSpans
            let pieces = exclusions.isEmpty
                ? [DateInterval(start: seg.start, end: seg.end)]
                : DailyGoalList.subtracting(exclusions, from: [DateInterval(start: seg.start, end: seg.end)])
            for piece in pieces {
                result.append(AppUsageSession(bundleID: seg.bundleID, appName: seg.appName,
                                              start: piece.start, end: piece.end, endReason: seg.endReason))
            }
        }
        return result
    }
}
