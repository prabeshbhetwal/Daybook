import Foundation

/// One local day's complete Story read model. It owns no engine or store: every
/// action still targets the single SessionStore through the exact IDs carried
/// by `chronology`.
struct StoryDayProjection: Identifiable {
    let date: Date
    let chronology: [StoryTimelineItem]
    let summaryFacts: [String]
    let focused: TimeInterval
    let tracked: TimeInterval
    let goalCredit: TimeInterval
    let longestFocusStretch: TimeInterval
    let sessions: [DayEntry]
    let apps: [AppRank]
    let sessionDetails: [UUID: StorySessionDetail]
    var stretchDetails: [UUID: StorySessionDetail] = [:]
    let integrityNote: String?
    let isCurrentDay: Bool
    var agentSessions: [UUID: AgentTimeline.Participation] = [:]
    /// Time away inside those sessions.
    var agentAbsences: [DateInterval] = []
    var agentTimelineGeneration = 0
    var gapAgentNotes: [DateInterval: String] = [:]

    var id: String { "story-day-\(date.timeIntervalSince1970)" }

    /// The cached detail whose spans match `session`. `sessionDetails` holds the
    /// merged thread-level entries from `sessions` (used by History), whereas
    /// `stretchDetails` holds the per-stretch entries from `chronology` (used by
    /// Story cards). Matching spans prevents an ended stretch card from inheriting
    /// a merged multi-stretch thread's apps and timeline when both share the first
    /// stretch's id.
    func detail(for session: DaySession) -> StorySessionDetail? {
        if let match = sessions.first(where: { entry in
            if case .session(let candidate) = entry {
                return candidate.id == session.id && candidate.spans == session.spans
            }
            return false
        }), let detail = sessionDetails[match.id] {
            return detail
        }
        if chronology.contains(where: { item in
            if case .moment(.entry(.session(let candidate))) = item {
                return candidate.id == session.id && candidate.spans == session.spans
            }
            return false
        }), let detail = stretchDetails[session.id] {
            return detail
        }
        return nil
    }
    /// Day Review and the Story measurement disclosure use the same timed
    /// overlap. The ribbon already leaves out waits and unobserved endings.
    func agentSplit(ribbon: DayRibbon?) -> DailyReviewAgents {
        let agentRanges = AgentLane.merged(ribbon?.segments.filter { $0.kind == .agent }.map(\.span) ?? [])
        let agentSeconds = agentRanges.reduce(0) { $0 + $1.duration }
        let yourSeconds = sessions.reduce(0.0) { total, entry in
            guard case .session(let session) = entry else { return total }
            return total + max(0, session.worked - session.agent + session.together)
        }
        let timedHuman = AgentLane.merged(agentSessions.values.flatMap(\.you))
        let timedHumanSeconds = timedHuman.reduce(0) { $0 + $1.duration }
        let eitherSeconds = AgentLane.merged(timedHuman + agentRanges).reduce(0) { $0 + $1.duration }
        let sharedSeconds = max(0, timedHumanSeconds + agentSeconds - eitherSeconds)
        return DailyReviewAgents(yours: yourSeconds, agents: agentSeconds,
                                 together: min(yourSeconds, agentSeconds, sharedSeconds))
    }

    var focusSessionCount: Int {
        Set(sessions.compactMap { entry -> UUID? in
            if case .session(let session) = entry,
               session.countsAsFocus, session.worked > 0 { return session.threadID }
            return nil
        }).count
    }
    var recordedBreakSeconds: TimeInterval {
        sessions.reduce(0) { total, entry in
            if case .rest(let rest) = entry { return total + rest.length }
            return total
        }
    }
}

struct StoryDayProjectionCacheKey: Hashable {
    let day: Date
    let archiveRevision: Int
    let usageIdentity: ObjectIdentifier?
    /// The newest change to app use that reached the day or the one after, so
    /// that new use today leaves a finished day's story as it was.
    let usageRevision: Int
    let overlayRevision: Int
    let decisionHistoryRevision: Int
    /// A question filed on return from an absence writes no history.
    var awayDecisionCount = 0
    let metadataRevision: Int
    /// What counts toward focus follows the category catalogue, which changes with no record written.
    let catalogueGeneration: UInt64
    /// The log only grows, so its length is its revision. A launch adds a
    /// past day's crash or power loss after that day may have been drawn.
    let machineEventCount: Int
    /// Whether a hole that ended at the lock screen is called a lock.
    let machineEventLogStart: Date?
    /// Leisure blocks are only ever added, so their count is their revision.
    let leisureCount: Int
    /// Pomodoro log revisions invalidate cached day projections when a round finishes.
    var pomodoroRevision: Int = 0
    /// The person's app categories: a changed one regroups cards and redraws phases with no record written.
    var purposeOverridesDigest = ""
    /// Custom app category definitions (`isFocused`/`canBeWatched`/renames) change derived shapes and labels.
    var appPurposeGeneration: UInt64 = 0
    /// Whether unattended agent time counts toward the goal credit figure.
    var agentGoalRule: AgentGoalRule = .youOnly
    /// Recording-off captions on the card follow `isTrackingEnabled`.
    var isTrackingEnabled = true
    /// Pause-bridging threshold for loose outside-session app stretches.
    var looseGapBridgeSeconds: Int = Int(FocusConstants.defaultLooseGapBridge)
    var agentTimelineGeneration = 0
}

/// Agent evidence has its own cadence. The timer can still update a live
/// session's clock without reopening archives or joining the day's lanes.
final class StoryAgentTimelineCache {
    struct Key: Equatable {
        let bounds: DateInterval
        let sessions: Int
        let decisions: Int
        let model: ObjectIdentifier?
        let archive: Int
        let working: [AgentWorkingItem]
        let waiting: [AgentAttentionItem]
        let outsideStarts: [AgentTimeline.Activity]
        let minute: Int?
        let runningID: UUID?
        let isPaused: Bool
        let isHandedOff: Bool
        let runningAgentStarts: [Date]
        let absences: [DateInterval]
    }

    struct Entry {
        let key: Key
        let timeline: AgentTimeline.Day
        let generation: Int
    }

    private var entries: [DateInterval: Entry] = [:]
    private var generation = 0
    private(set) var buildCount = 0
    var historyDates: (calendar: Calendar, today: Date, model: ObjectIdentifier,
                       revision: Int, dates: Set<Date>)?

    func read(_ key: Key, build: () -> AgentTimeline.Day) -> Entry {
        let previous = entries[key.bounds]
        if let previous, previous.key == key { return previous }
        buildCount += 1
        let value = build()
        let version: Int
        if value.sessions.isEmpty, value.outside.isEmpty {
            version = 0
        } else if let previous, previous.timeline == value {
            version = previous.generation
        } else {
            generation += 1
            version = generation
        }
        let entry = Entry(key: key, timeline: value, generation: version)
        if entries.count >= 96, previous == nil { entries.removeAll(keepingCapacity: true) }
        entries[key.bounds] = entry
        return entry
    }
}

struct StoryPeriodProjection: Identifiable {
    let scope: InsightRange
    let start: Date
    let end: Date
    let isCurrent: Bool
    let days: [StoryDayProjection]

    var id: String { "\(scope.rawValue)-\(start.timeIntervalSince1970)" }
    var focused: TimeInterval { days.reduce(0) { $0 + $1.focused } }
    var tracked: TimeInterval { days.reduce(0) { $0 + $1.tracked } }
    var goalCredit: TimeInterval { days.reduce(0) { $0 + $1.goalCredit } }
    var activeDays: Int { days.filter { $0.focused > 0 || $0.tracked > 0 }.count }
}

extension SessionStore {
    /// On the day the counting changed the date is already above the notice,
    /// and only its hour tells one part of the day from the other.
    static func olderAppUseNote(before moment: Date, onSameDay: Bool) -> String {
        onSameDay
            ? "App use before \(Tokens.timeOfDayOnly(moment)) may include time when nobody was at the Mac."
            : "App use from before \(Tokens.longDate(moment)) was kept as it was and may include time when nobody was at the Mac."
    }

    func storyDayProjection(on requestedDate: Date,
                            calendar: Calendar = .current) -> StoryDayProjection {
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("story.projection", store: self)
        defer { HistoryPerformance.end("story.projection", measurement) }
        #endif
        let day = calendar.startOfDay(for: requestedDate)
        let dayBounds = calendar.dateInterval(of: .day, for: day)
        let revision = evidenceRevision
        let agents = dayBounds.map { storyAgents(in: $0) }
        let key = StoryDayProjectionCacheKey(
            day: day,
            archiveRevision: revision.sessions,
            usageIdentity: revision.usageID,
            usageRevision: usage?.revision(
                reaching: (dayBounds?.end ?? .distantFuture).addingTimeInterval(86_400)) ?? -1,
            overlayRevision: -1,
            decisionHistoryRevision: engine.decisionHistoryRevision,
            awayDecisionCount: engine.awayDecisions.count,
            metadataRevision: revision.metadata,
            catalogueGeneration: revision.catalogue,
            machineEventCount: machineEventLog?.events.count ?? 0,
            machineEventLogStart: machineEventLog?.events.first?.at,
            leisureCount: leisureStore.blocks.count,
            pomodoroRevision: pomodoroLog.revision,
            purposeOverridesDigest: SessionActivityShape.digest(engine.store.purposeOverrides),
            appPurposeGeneration: AppPurposeCatalog.shared.generation,
            agentGoalRule: engine.store.agentGoalRule,
            isTrackingEnabled: isTrackingEnabled,
            looseGapBridgeSeconds: Int(engine.store.looseGapBridge),
            agentTimelineGeneration: agents?.generation ?? 0)
        let runningTouchesDay = dayBounds.map { bounds in
            engine.runningSpan.map { $0.end > bounds.start && $0.start < bounds.end } ?? false
        } ?? false
        let overlayTouchesDay = dayBounds.map { bounds in
            (tracker?.usageOverlaySessions() ?? []).contains {
                $0.end > bounds.start && $0.start < bounds.end
            }
        } ?? false
        let pendingAwayTouchesDay = dayBounds.map { bounds in
            (engine.pendingAwayRange ?? pendingAwayRange).map {
                $0.end > bounds.start && $0.start < bounds.end
            } ?? false
        } ?? false
        let isCurrent = calendar.isDate(day, inSameDayAs: now())
        if !isCurrent, !runningTouchesDay, !overlayTouchesDay, !pendingAwayTouchesDay,
           let cached = storyProjectionCache[key] {
            return cached
        }

        let running = runningTouchesDay ? runningThread() : nil
        let entries = SessionDigest.entries(records: engine.archive.records,
                                             running: running,
                                             now: now(), day: day,
                                             calendar: calendar)
        // Everything below reads this one day, so it reads that day's records
        // rather than the whole uncapped history.
        let snapshot = effectiveUsageSnapshot?.restricted(to: day, calendar: calendar)
        let stats: DashboardStats? = usage.map {
            DashboardStats(sessions: engine.archive, usage: $0,
                           usageSnapshot: snapshot, calendar: calendar, now: now)
        }
        let apps = stats?.rankedApps(for: day) ?? []
        let tracked = apps.reduce(0) { $0 + $1.total }
        let focused = storyFocusedSeconds(on: day)
        // Goal credit clips to the current calendar's day, so it is restricted
        // by that calendar, whatever this projection was asked for.
        let goalCredit = focusedActiveSeconds(
            on: day, usageSnapshot: effectiveUsageSnapshot?.restricted(to: day))
        let chronology = storyTimelineItems(on: day, calendar: calendar, agents: agents?.timeline)
        let dayTimeline = stats?.timeline(for: day) ?? []
        var details: [UUID: StorySessionDetail] = [:]
        var sessionSpansByID: [UUID: [DateInterval]] = [:]
        for entry in entries {
            if case .session(let session) = entry {
                details[session.id] = storySessionDetail(session, on: day, withPhases: false, dayTimeline: dayTimeline)
                sessionSpansByID[session.id] = session.spans
            }
        }
        var stretchDetails: [UUID: StorySessionDetail] = [:]
        for item in chronology {
            if case .moment(.entry(.session(let session))) = item {
                if sessionSpansByID[session.id] == session.spans, let shared = details[session.id] {
                    stretchDetails[session.id] = shared
                } else {
                    stretchDetails[session.id] = storySessionDetail(session, on: day, withPhases: false, dayTimeline: dayTimeline)
                }
            }
        }
        let integrityNote: String?
        if let usage, let bounds = dayBounds {
            let accuracyEpoch = snapshot?.accurateFrom ?? usage.metadata.accurateFrom
            integrityNote = usage.containsUsage(in: bounds, before: accuracyEpoch)
                ? Self.olderAppUseNote(before: accuracyEpoch, onSameDay: calendar.isDate(accuracyEpoch, inSameDayAs: day))
                : nil
        } else {
            integrityNote = nil
        }
        var summary = Self.storyDaySummaryFacts(entries: entries, apps: apps)
        let outside = agents?.timeline.outside ?? []
        if agents?.timeline.sessions.values.contains(where: { !$0.agent.isEmpty }) == true
            || outside.contains(where: { $0.lanes.contains { !$0.work.isEmpty } }) {
            summary.append("Agent activity can overlap your work. Time together counts once. "
                           + "Agent work outside a session adds no focus goal credit.")
        }
        let projection = StoryDayProjection(
            date: day, chronology: chronology, summaryFacts: summary,
            focused: focused, tracked: tracked, goalCredit: goalCredit,
            longestFocusStretch: storyLongestStretch(on: day),
            sessions: entries, apps: apps, sessionDetails: details,
            stretchDetails: stretchDetails,
            integrityNote: integrityNote, isCurrentDay: isCurrent,
            agentSessions: agents?.timeline.sessions ?? [:],
            agentAbsences: agents?.timeline.absences ?? [],
            agentTimelineGeneration: agents?.generation ?? 0,
            gapAgentNotes: Self.gapAgentNotes(in: chronology, outside: outside))
        if !isCurrent, !runningTouchesDay, !overlayTouchesDay, !pendingAwayTouchesDay {
            storyProjectionCache[key] = projection
            storyProjectionCacheOrder.removeAll { $0 == key }
            storyProjectionCacheOrder.append(key)
            while storyProjectionCacheOrder.count > 96 {
                storyProjectionCache.removeValue(forKey: storyProjectionCacheOrder.removeFirst())
            }
        }
        return projection
    }

    /// Intersect confirmed work with the final gaps, including fragments left
    /// by Away decisions. Neither the bounds of a group nor its waits are work.
    static func gapAgentNotes(in chronology: [StoryTimelineItem],
                              outside: [AgentTimeline.Group]) -> [DateInterval: String] {
        guard !outside.isEmpty else { return [:] }
        let gaps = chronology.compactMap { item -> DateInterval? in
            guard case .moment(.unrecorded(let gap, _)) = item else { return nil }
            return gap
        }.sorted { $0.start < $1.start }
        guard !gaps.isEmpty else { return [:] }
        var notes: [DateInterval: String] = [:]
        var first = outside.startIndex
        for gap in gaps {
            while first < outside.endIndex && outside[first].end <= gap.start { first += 1 }
            var tools = Set<AgentTimeline.Tool>()
            var work: [DateInterval] = []
            for group in outside[first...] {
                if group.start >= gap.end { break }
                for lane in group.lanes {
                    for range in lane.work {
                        guard let part = gap.intersection(with: range), part.duration > 0 else { continue }
                        tools.insert(lane.tool)
                        work.append(part)
                    }
                }
            }
            guard let tool = tools.first else { continue }
            let seconds = AgentLane.merged(work).reduce(0) { $0 + $1.duration }
            let subject = tools.count == 1 ? tool.name : "Agents"
            notes[gap] = "\(subject) worked for \(DurationText.precise(seconds)) during this gap."
        }
        return notes
    }

    func insightPeriodProjections(scope: InsightRange,
                                  anchoredAt requestedAnchor: Date,
                                  limit requestedLimit: Int,
                                  calendar: Calendar = .current) -> [StoryPeriodProjection] {
        let calendar = calendar.forPeriods
        let today = calendar.startOfDay(for: now())
        let anchor = min(today, calendar.startOfDay(for: requestedAnchor))
        let limit: Int
        switch scope {
        case .day: limit = min(max(1, requestedLimit), 42)
        case .week: limit = min(max(1, requestedLimit), 14)
        case .month: limit = min(max(1, requestedLimit), 240)
        }
        let component: Calendar.Component
        switch scope {
        case .day: component = .day
        case .week: component = .weekOfYear
        case .month: component = .month
        }
        var result: [StoryPeriodProjection] = []
        for offset in 0..<limit {
            guard let reference = calendar.date(byAdding: component, value: -offset,
                                                to: anchor),
                  let bounds = scope == .day
                    ? calendar.dateInterval(of: .day, for: reference)
                    : calendar.dateInterval(of: component, for: reference) else { continue }
            let current = today >= bounds.start && today < bounds.end
            let lastIncluded = current ? today
                : calendar.date(byAdding: .day, value: -1, to: bounds.end) ?? bounds.start
            var days: [StoryDayProjection] = []
            var day = calendar.startOfDay(for: bounds.start)
            var visited = 0
            while day <= lastIncluded && visited < 31 {
                visited += 1
                days.append(storyDayProjection(on: day, calendar: calendar))
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = calendar.startOfDay(for: next)
            }
            result.append(StoryPeriodProjection(scope: scope, start: bounds.start,
                                                end: bounds.end, isCurrent: current,
                                                days: days))
        }
        return result
    }
}
