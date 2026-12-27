import Foundation

/// Today or this week, in the same Monday-first calendar History uses.
enum AgentHistoryScope: String, Equatable, Hashable, CaseIterable {
    case today
    case week

    var title: String {
        switch self {
        case .today: return "Today"
        case .week: return "This week"
        }
    }
}

/// How a recorded agent stretch is known. Daybook never invents a fourth state.
enum AgentHistoryEvidence: String, Equatable, Hashable {
    /// Daybook saw the agent working, or a connected tool reported a confirmed interval.
    case observed
    /// The person handed the session to the agent.
    case declared
    /// The end was not observed: disconnect, restart, sleep, stale timeout, or a closed-app gap.
    case unknown
}

/// What Daybook can name as the last time the person left or the Mac locked.
enum AgentHistoryAwayKind: String, Equatable, Hashable {
    case screenLock
    case systemSleep
    case displaySleep
    case awayQuestion
}

/// Last away or lock, only when a machine event or an open away question proves it.
struct AgentHistoryAwayAnchor: Equatable {
    var at: Date
    var kind: AgentHistoryAwayKind
    /// Proven return: unlock, or the end of a recorded away question. A wake is not a return.
    var returnedAt: Date?
}

/// Agent-lane seconds in a window. Overlapping spans count once.
struct AgentHistoryLaneTotals: Equatable {
    /// False when every record in the window predates the lane (`agentSpans == nil`).
    var recorded: Bool
    var observedSeconds: TimeInterval
    var declaredSeconds: TimeInterval
    /// Union of observed and declared spans. Never the sum of the two.
    var totalSeconds: TimeInterval
    /// Time both lanes held at once. Reported beside the total, never added to it.
    var overlapSeconds: TimeInterval

    static let none = AgentHistoryLaneTotals(
        recorded: false, observedSeconds: 0, declaredSeconds: 0,
        totalSeconds: 0, overlapSeconds: 0)
}

/// Connected-tool work and waits. Kept apart from the Agent lane and from human coding.
struct AgentHistoryAdapterTotals: Equatable {
    var confirmedWorkingSeconds: TimeInterval
    var uncertainWorkingSeconds: TimeInterval
    var confirmedWaitSeconds: TimeInterval
    var uncertainWaitSeconds: TimeInterval

    static let empty = AgentHistoryAdapterTotals(
        confirmedWorkingSeconds: 0, uncertainWorkingSeconds: 0,
        confirmedWaitSeconds: 0, uncertainWaitSeconds: 0)
}

/// One wait Daybook can name. Duration is present only when the interval was proven.
struct AgentHistoryWaitRow: Equatable, Identifiable {
    var id: String
    let sessionKey: AgentSessionKey
    var toolName: String
    var workspaceName: String?
    var kindLabel: String
    var evidence: AgentHistoryEvidence
    var outstanding: Bool
    /// Nil when the wait ended without a proven close, or when the adapter never proved waits.
    var durationSeconds: TimeInterval?
    /// Recorded length kept for unknown ends so per-tool totals can stay honest
    /// without presenting that length as an exact duration.
    var recordedSeconds: TimeInterval
    var since: Date
    /// Parallel pending requests in this waiting session. One outstanding row
    /// can stand for more than one wait.
    var pendingCount: Int
    var adapterID: String = ""

    var isCustomAdapter: Bool { AgentAdapterRegistry.isCustomAdapterID(adapterID) }

    func attentionItem(in items: [AgentAttentionItem]) -> AgentAttentionItem? {
        guard outstanding else { return nil }
        return items.first { $0.sessionKey == sessionKey && $0.adapterID == adapterID }
    }
}

/// Per-tool wait totals. A tool with no proven wait is omitted, never shown as 0m.
struct AgentHistoryToolWaits: Equatable, Identifiable {
    var id: String
    var toolName: String
    var adapterID: String = ""
    var outstandingCount: Int
    var confirmedSeconds: TimeInterval
    var uncertainSeconds: TimeInterval

    var isCustomAdapter: Bool { AgentAdapterRegistry.isCustomAdapterID(adapterID) }
}

/// One readable history row. No session IDs, request IDs, paths or payloads.
struct AgentHistoryRow: Equatable, Identifiable {
    var id: String
    var start: Date
    var end: Date
    var title: String
    var detail: String
    var evidence: AgentHistoryEvidence
    var isCustomAdapter: Bool = false
}

/// What happened since the last away or lock, when that moment is known.
struct AgentHistoryReturnSummary: Equatable {
    var anchor: AgentHistoryAwayAnchor?
    var lane: AgentHistoryLaneTotals
    var adapter: AgentHistoryAdapterTotals
    var outstandingWaitCount: Int
    var unknownNotes: [String]
}

/// Read model for `AgentHistoryView`. Built only from verified local evidence.
struct AgentHistorySnapshot: Equatable {
    var scope: AgentHistoryScope
    var bounds: DateInterval
    var lane: AgentHistoryLaneTotals
    var adapter: AgentHistoryAdapterTotals
    var waits: [AgentHistoryWaitRow]
    var waitsByTool: [AgentHistoryToolWaits]
    var rows: [AgentHistoryRow]
    var returning: AgentHistoryReturnSummary
    var adaptersEnabled: Bool
    var limitations: [String]
}

/// Pure Agent history arithmetic and copy. Reads existing lane, adapter and
/// machine-event evidence; never changes session accounting.
enum AgentHistory {

    /// Five-minute presence window already used by the Agent lane. A relaunch
    /// shorter than this still does not fill the closed-app gap.
    static let presenceWindow = AgentPresence.window

    static func bounds(scope: AgentHistoryScope, now: Date, calendar: Calendar) -> DateInterval? {
        let periods = calendar.forPeriods
        switch scope {
        case .today:
            guard let day = SessionRecord.dayBounds(now, calendar: periods) else { return nil }
            return DateInterval(start: day.start, end: min(day.end, max(day.start, now)))
        case .week:
            guard let week = periods.dateInterval(of: .weekOfYear, for: now) else { return nil }
            return DateInterval(start: week.start, end: min(week.end, max(week.start, now)))
        }
    }

    static func laneTotals(_ spans: [AgentSpan]?, in bounds: DateInterval) -> AgentHistoryLaneTotals {
        guard let spans else { return .none }
        let clipped = spans.compactMap { $0.clipped(from: bounds.start, to: bounds.end) }
        let observed = clipped.filter { !$0.isDeclared }
        let declared = clipped.filter(\.isDeclared)
        return AgentHistoryLaneTotals(
            recorded: true,
            observedSeconds: AgentLane.seconds(observed, in: bounds),
            declaredSeconds: AgentLane.seconds(declared, in: bounds),
            totalSeconds: AgentLane.seconds(clipped, in: bounds),
            overlapSeconds: AgentLane.together(clipped, in: bounds))
    }

    /// Combines per-record lanes. Nil lanes stay omitted; they are not treated as zero.
    static func laneTotals(records: [[AgentSpan]?], running: [AgentSpan]?, in bounds: DateInterval)
        -> AgentHistoryLaneTotals {
        let recorded = records.contains { $0 != nil } || running != nil
        guard recorded else { return .none }
        var spans: [AgentSpan] = []
        for lane in records {
            if let lane { spans.append(contentsOf: lane) }
        }
        if let running { spans.append(contentsOf: running) }
        return laneTotals(spans, in: bounds)
    }

    static func adapterTotals(_ intervals: [AgentActivityInterval], in bounds: DateInterval)
        -> AgentHistoryAdapterTotals {
        let summary = AgentAttribution.summarize(in: bounds, humanSpans: [], agentIntervals: intervals)
        return AgentHistoryAdapterTotals(
            confirmedWorkingSeconds: summary.agentWorkingSeconds,
            uncertainWorkingSeconds: summary.uncertainWorkingSeconds,
            confirmedWaitSeconds: summary.confirmedWaitSeconds,
            uncertainWaitSeconds: summary.uncertainWaitSeconds)
    }

    /// Last lock, sleep or away question at or before `now`. Nested sleep during
    /// a lock keeps the original absence. Only unlock or a recorded away-question
    /// end counts as return; a maintenance wake does not.
    static func lastAway(events: [MachineEvent],
                         pendingAwayStart: Date?,
                         pendingAwayEnd: Date? = nil,
                         now: Date) -> AgentHistoryAwayAnchor? {
        let ordered = events.sorted { $0.at < $1.at }
        var open: AgentHistoryAwayAnchor?
        var last: AgentHistoryAwayAnchor?
        for event in ordered where event.at <= now {
            if let kind = awayKind(event.kind) {
                if open == nil {
                    open = AgentHistoryAwayAnchor(at: event.at, kind: kind, returnedAt: nil)
                }
                continue
            }
            if event.kind == .unlock, var current = open {
                current.returnedAt = event.at
                last = current
                open = nil
            }
        }
        if let open { last = open }

        if let pendingAwayStart, pendingAwayStart <= now {
            let pendingReturn: Date?
            if let pendingAwayEnd, pendingAwayEnd >= pendingAwayStart, pendingAwayEnd <= now {
                pendingReturn = pendingAwayEnd
            } else {
                pendingReturn = nil
            }
            if last == nil || pendingAwayStart >= (last?.returnedAt ?? last?.at ?? pendingAwayStart) {
                last = AgentHistoryAwayAnchor(at: pendingAwayStart, kind: .awayQuestion, returnedAt: pendingReturn)
            } else if var current = last, current.returnedAt == nil, let pendingReturn, pendingReturn >= current.at {
                current.returnedAt = pendingReturn
                last = current
            }
        }
        return last
    }

    static func outstandingWaitCount(_ items: [AgentAttentionItem]) -> Int {
        items.reduce(0) { $0 + max(1, $1.pendingCount) }
    }

    static func waitRows(intervals: [AgentActivityInterval],
                         outstanding: [AgentAttentionItem],
                         now: Date,
                         in bounds: DateInterval) -> [AgentHistoryWaitRow] {
        var rows: [AgentHistoryWaitRow] = []
        for item in outstanding {
            let since = max(item.waitingSince, bounds.start)
            guard since <= now, item.waitingSince < bounds.end else { continue }
            let live = max(0, now.timeIntervalSince(item.waitingSince))
            rows.append(AgentHistoryWaitRow(
                id: "live|\(item.id)",
                sessionKey: item.sessionKey,
                toolName: item.providerDisplayName,
                workspaceName: item.workspaceName,
                kindLabel: item.primaryWaitKind.displayName,
                evidence: .observed,
                outstanding: true,
                durationSeconds: live,
                recordedSeconds: live,
                since: item.waitingSince,
                pendingCount: max(1, item.pendingCount),
                adapterID: item.adapterID))
        }
        for interval in intervals where interval.kind.isWait {
            guard let clipped = interval.clipped(to: bounds) else { continue }
            let kind = interval.kind.waitKind
            let proven = interval.certainty == .confirmed
            rows.append(AgentHistoryWaitRow(
                id: interval.id.uuidString,
                sessionKey: interval.sessionKey,
                toolName: interval.providerDisplayName,
                workspaceName: interval.workspace?.displayName,
                kindLabel: kind?.displayName ?? "Waiting",
                evidence: proven ? .observed : .unknown,
                outstanding: false,
                durationSeconds: proven ? clipped.duration : nil,
                recordedSeconds: clipped.duration,
                since: clipped.start,
                pendingCount: 1,
                adapterID: interval.adapterID))
        }
        return rows.sorted { lhs, rhs in
            if lhs.outstanding != rhs.outstanding { return lhs.outstanding && !rhs.outstanding }
            if lhs.since != rhs.since { return lhs.since > rhs.since }
            return lhs.id < rhs.id
        }
    }

    static func waitsByTool(intervals: [AgentActivityInterval],
                            outstanding: [AgentAttentionItem],
                            in bounds: DateInterval) -> [AgentHistoryToolWaits] {
        struct ToolKey: Hashable {
            let adapterID: String
            let toolName: String
            var id: String { "\(adapterID)|\(toolName)" }
        }
        var order: [ToolKey] = []
        var seen: Set<ToolKey> = []
        var confirmed: [ToolKey: [DateInterval]] = [:]
        var uncertain: [ToolKey: [DateInterval]] = [:]
        var live: [ToolKey: Int] = [:]
        func remember(_ key: ToolKey) {
            if seen.insert(key).inserted {
                order.append(key)
            }
        }
        for item in outstanding where item.waitingSince < bounds.end {
            let key = ToolKey(adapterID: item.adapterID, toolName: item.providerDisplayName)
            remember(key)
            live[key, default: 0] += max(1, item.pendingCount)
        }
        for interval in intervals where interval.kind.isWait {
            guard let clipped = interval.clipped(to: bounds) else { continue }
            let key = ToolKey(adapterID: clipped.adapterID, toolName: clipped.providerDisplayName)
            remember(key)
            let span = DateInterval(start: clipped.start, end: clipped.end)
            if clipped.certainty == .confirmed {
                confirmed[key, default: []].append(span)
            } else {
                uncertain[key, default: []].append(span)
            }
        }
        return order.map { key in
            AgentHistoryToolWaits(
                id: key.id,
                toolName: key.toolName,
                adapterID: key.adapterID,
                outstandingCount: live[key] ?? 0,
                confirmedSeconds: mergedSeconds(confirmed[key] ?? []),
                uncertainSeconds: mergedSeconds(uncertain[key] ?? []))
        }
        .filter { $0.outstandingCount > 0 || $0.confirmedSeconds > 0 || $0.uncertainSeconds > 0 }
    }

    private static func mergedSeconds(_ intervals: [DateInterval]) -> TimeInterval {
        AgentLane.merged(intervals).reduce(0) { $0 + $1.duration }
    }

    static func rows(laneSpans: [AgentSpan],
                     intervals: [AgentActivityInterval],
                     in bounds: DateInterval) -> [AgentHistoryRow] {
        var rows: [AgentHistoryRow] = []
        for (index, span) in laneSpans.enumerated() {
            guard let clipped = span.clipped(from: bounds.start, to: bounds.end) else { continue }
            let evidence: AgentHistoryEvidence = clipped.isDeclared ? .declared : .observed
            let title = clipped.isDeclared ? "Declared agent time" : "Observed agent time"
            var detail = durationPhrase(clipped.duration)
            if clipped.isAlongside {
                detail += " · at once with your work"
            }
            rows.append(AgentHistoryRow(
                id: "lane|\(index)|\(clipped.start.timeIntervalSince1970)",
                start: clipped.start, end: clipped.end,
                title: title, detail: detail, evidence: evidence))
        }
        for interval in intervals {
            guard let clipped = interval.clipped(to: bounds) else { continue }
            let evidence: AgentHistoryEvidence = clipped.certainty == .confirmed ? .observed : .unknown
            let title: String
            if let kind = clipped.kind.waitKind {
                title = "\(clipped.providerDisplayName) · \(kind.displayName)"
            } else {
                title = "\(clipped.providerDisplayName) · Working"
            }
            let detail: String
            if evidence == .unknown {
                detail = "End not observed"
            } else {
                detail = durationPhrase(clipped.duration)
            }
            rows.append(AgentHistoryRow(
                id: "adapter|\(clipped.id.uuidString)",
                start: clipped.start, end: clipped.end,
                title: title, detail: detail, evidence: evidence,
                isCustomAdapter: AgentAdapterRegistry.isCustomAdapterID(clipped.adapterID)))
        }
        return rows.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start > rhs.start }
            return lhs.id < rhs.id
        }
    }

    static func snapshot(scope: AgentHistoryScope,
                         now: Date,
                         calendar: Calendar,
                         laneRecords: [[AgentSpan]?],
                         returnLaneRecords: [[AgentSpan]?]? = nil,
                         runningLane: [AgentSpan]?,
                         intervals: [AgentActivityInterval],
                         outstanding: [AgentAttentionItem],
                         events: [MachineEvent],
                         pendingAwayStart: Date?,
                         pendingAwayEnd: Date? = nil,
                         adaptersEnabled: Bool) -> AgentHistorySnapshot? {
        guard let bounds = bounds(scope: scope, now: now, calendar: calendar) else { return nil }
        let lane = laneTotals(records: laneRecords, running: runningLane, in: bounds)
        let adapter = adapterTotals(intervals, in: bounds)
        let waits = waitRows(intervals: intervals, outstanding: outstanding, now: now, in: bounds)
        var laneSpans: [AgentSpan] = []
        for record in laneRecords { if let record { laneSpans.append(contentsOf: record) } }
        if let runningLane { laneSpans.append(contentsOf: runningLane) }
        let returning = returnSummary(
            now: now,
            laneRecords: returnLaneRecords ?? laneRecords, runningLane: runningLane,
            intervals: intervals, outstanding: outstanding,
            events: events, pendingAwayStart: pendingAwayStart, pendingAwayEnd: pendingAwayEnd)
        return AgentHistorySnapshot(
            scope: scope,
            bounds: bounds,
            lane: lane,
            adapter: adapter,
            waits: waits,
            waitsByTool: waitsByTool(intervals: intervals, outstanding: outstanding, in: bounds),
            rows: rows(laneSpans: laneSpans, intervals: intervals, in: bounds),
            returning: returning,
            adaptersEnabled: adaptersEnabled,
            limitations: limitations(lane: lane, adaptersEnabled: adaptersEnabled, adapter: adapter))
    }

    static func returnSummary(now: Date,
                              laneRecords: [[AgentSpan]?],
                              runningLane: [AgentSpan]?,
                              intervals: [AgentActivityInterval],
                              outstanding: [AgentAttentionItem],
                              events: [MachineEvent],
                              pendingAwayStart: Date?,
                              pendingAwayEnd: Date? = nil) -> AgentHistoryReturnSummary {
        let waiting = outstandingWaitCount(outstanding)
        let anchor = lastAway(events: events, pendingAwayStart: pendingAwayStart,
                              pendingAwayEnd: pendingAwayEnd, now: now)
        guard let anchor else {
            return AgentHistoryReturnSummary(
                anchor: nil,
                lane: .none,
                adapter: .empty,
                outstandingWaitCount: waiting,
                unknownNotes: ["Daybook does not know when you last left or locked this Mac."])
        }
        let window = DateInterval(start: anchor.at, end: max(anchor.at, now))
        let lane = laneTotals(records: laneRecords, running: runningLane, in: window)
        let adapter = adapterTotals(intervals, in: window)
        var notes: [String] = []
        if adapter.uncertainWorkingSeconds > 0 || adapter.uncertainWaitSeconds > 0 {
            notes.append("Some connected-tool time ended without a proven close, so it stays unknown.")
        }
        if !lane.recorded {
            notes.append("This session has no Agent lane record, so lane time is not shown as zero.")
        }
        return AgentHistoryReturnSummary(
            anchor: anchor,
            lane: lane,
            adapter: adapter,
            outstandingWaitCount: waiting,
            unknownNotes: notes)
    }

    static func limitations(lane: AgentHistoryLaneTotals,
                            adaptersEnabled: Bool,
                            adapter: AgentHistoryAdapterTotals) -> [String] {
        var lines: [String] = [
            "Agent time stays apart from your coding time. Overlap is counted once.",
            "Work counts only while the screen is on and unlocked."
        ]
        if !lane.recorded {
            lines.append("Older sessions without an Agent lane show no split, never 0m agent.")
        }
        if !adaptersEnabled {
            lines.append("Connected tools are off, so wait history appears only after you connect them.")
        } else if adapter.uncertainWaitSeconds > 0 || adapter.uncertainWorkingSeconds > 0 {
            lines.append("Unknown ends are listed separately and are not shown as exact durations.")
        }
        return lines
    }

    static func evidenceLabel(_ evidence: AgentHistoryEvidence) -> String {
        switch evidence {
        case .observed: return "Observed"
        case .declared: return "Declared"
        case .unknown: return "Unknown"
        }
    }

    static func awayTitle(_ kind: AgentHistoryAwayKind) -> String {
        switch kind {
        case .screenLock: return "Screen locked"
        case .systemSleep: return "Mac went to sleep"
        case .displaySleep: return "Display turned off"
        case .awayQuestion: return "Away"
        }
    }

    /// Compact minutes, or a precise sub-minute length when the proven duration
    /// is under a minute. Never rounds a positive wait down to `0m`.
    static func durationPhrase(_ seconds: TimeInterval) -> String {
        if seconds > 0 && seconds < 60 { return DurationText.precise(seconds) }
        return DurationText.compact(seconds)
    }

    static func spokenDuration(_ seconds: TimeInterval) -> String {
        DurationText.spoken(in: durationPhrase(seconds))
    }

    static func returnHeadline(_ summary: AgentHistoryReturnSummary) -> String {
        guard let anchor = summary.anchor else {
            return "Last away or lock unknown"
        }
        return "Since \(awayTitle(anchor.kind).lowercased())"
    }

    static func chronology(_ row: AgentHistoryRow, now: Date, calendar: Calendar) -> String {
        let start = DateFormats.datedClockTime(row.start, now: now, calendar: calendar)
        if row.evidence == .unknown {
            return start
        }
        return DateFormats.datedClockRange(row.start, row.end, now: now, calendar: calendar)
    }

    private static func awayKind(_ kind: MachineEvent.Kind) -> AgentHistoryAwayKind? {
        switch kind {
        case .lock: return .screenLock
        case .systemSleep: return .systemSleep
        case .displaySleep: return .displaySleep
        default: return nil
        }
    }
}
