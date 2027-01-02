import Foundation

/// Story shows stretches in chronological order. The compact Sessions digest
/// may fold a resumed thread; doing so here would move the afternoon above the
/// lunch break and hide the interval between them.
/// Why a hole in the day's recording is there. A machine event inside it —
/// a sleep, a shut down, a crash — names it. Without one, the recording
/// itself may say: the tracker ends a stretch `.idle` after three minutes
/// without input and `.systemLock` at the lock screen. Any other hole stays
/// "not recorded"; so do holes from before machine events were kept.
enum StoryGapReason: Equatable {
    case idle
    case locked
    case unknown
    /// Ended `.systemLock` after the machine event log began, with no event
    /// in the hole: a lock would have left one, so something else stopped
    /// the recording.
    case recordingStopped
    case machine(MachineEvent.Kind)

    /// Evidence that nobody was at the Mac. A hole without it can be time
    /// Daybook was not recording, with the person right there.
    var saysNobodyHere: Bool {
        switch self {
        case .idle, .locked: return true
        case .machine(let kind): return [.systemSleep, .userSwitchedOut, .lock, .displaySleep].contains(kind)
        case .unknown, .recordingStopped: return false
        }
    }

    /// What the row says. "Not recorded" answered what; the reader asks why.
    var title: String {
        switch self {
        case .idle: return "No input"
        case .locked: return "Mac locked"
        case .unknown, .recordingStopped: return "Not recorded"
        case .machine(let kind):
            return MachineEvent.Kind.gapCauses.first { $0.kind == kind }?.title ?? kind.title
        }
    }

    /// The likely causes, where the title cannot name one. "No input" and
    /// "Mac locked" are already their own reason.
    var explanation: String? {
        switch self {
        case .unknown: return "The Mac may have been asleep or off, or Daybook wasn't running."
        case .recordingStopped:
            return "Recording stopped while Spotlight, Control Centre or a password prompt was in front, "
                + "or Record app use was off."
        default: return nil
        }
    }
}

enum StoryMoment: Identifiable, Equatable {
    case entry(DayEntry)
    case appUse(DateInterval, seconds: TimeInterval)
    case unrecorded(DateInterval, reason: StoryGapReason = .unknown)
    /// A shut down, restart, quit or crash that left no hole of its own:
    /// Daybook was back within the minute a hole needs. `resumed` is when.
    case machine(MachineEvent, resumed: Date?)
    /// Watching or listening outside a session (`LeisureBlock`): never focus and never a break.
    case leisure(LeisureBlock)
    case agent(AgentTimeline.Group)

    var start: Date {
        switch self {
        case .entry(let entry): return entry.start
        case .appUse(let span, _), .unrecorded(let span, _): return span.start
        case .machine(let event, _): return event.at
        case .leisure(let block): return block.start
        case .agent(let run): return run.start
        }
    }

    var end: Date {
        switch self {
        case .entry(let entry): return entry.end
        case .appUse(let span, _), .unrecorded(let span, _): return span.end
        case .machine(let event, _): return event.end
        case .leisure(let block): return block.end
        case .agent(let run): return run.end
        }
    }

    var id: String {
        switch self {
        // One id for the session's whole life: ending it must not look like a
        // new row, which would shut its card and drop what is being typed.
        case .entry(.session(let session)): return "session-" + session.id.uuidString
        case .entry(.rest(let rest)): return "rest-" + rest.id.uuidString
        case .appUse(let span, _): return "app-\(span.start.timeIntervalSince1970)"
        case .unrecorded(let span, _): return "gap-\(span.start.timeIntervalSince1970)"
        case .machine(let event, _): return "machine-\(event.kind.rawValue)-\(event.at.timeIntervalSince1970)"
        case .leisure(let block): return "leisure-" + block.id.uuidString
        case .agent(let run): return run.id
        }
    }
}

enum StoryChronology {
    /// `eventLogStart` is when the machine event log began, nil without one. `leisure`: the day's blocks, already
    /// clear of every session; app use inside one is told by the block, not again as loose app use.
    static func build(records: [SessionRecord], running: RunningThread?,
                      usage: [AppUsageSession], machineEvents: [MachineEvent] = [],
                      eventLogStart: Date? = nil, leisure: [LeisureBlock] = [], day: Date, now: Date,
                      calendar: Calendar = .current,
                      looseGapBridge: TimeInterval = FocusConstants.defaultLooseGapBridge,
                      agentRuns: [AgentTimeline.Group] = []) -> [StoryMoment] {
        guard let bounds = calendar.dateInterval(of: .day, for: day) else { return [] }
        var entries = records.filter { $0.end > bounds.start && $0.start < bounds.end }
            .flatMap { record in
                SessionDigest.entries(records: [record], running: nil, now: now,
                                      day: day, calendar: calendar)
            }
            .filter { entry in
                // A stretch that was 100% paused on this day carries 0s of work:
                // never render a phantom 0m Story card or erase loose app usage.
                if case .session(let session) = entry { return session.worked > 0 }
                return true
            }
        if let running {
            entries += SessionDigest.entries(records: [], running: running, now: now,
                                              day: day, calendar: calendar)
        }
        let occupied = merge(entries.map { entry -> DateInterval in
            switch entry {
            case .session(let session): return DateInterval(start: session.start, end: session.end)
            case .rest(let rest): return DateInterval(start: rest.start, end: rest.end)
            }
        } + leisure.map(\.interval))
        let recorded = usage.compactMap { session -> DateInterval? in
            let start = max(session.start, bounds.start)
            let end = min(session.end, bounds.end)
            return end > start ? DateInterval(start: start, end: end) : nil
        }
        var result = entries.map(StoryMoment.entry) + leisure.map(StoryMoment.leisure)
            + agentRuns.map(StoryMoment.agent)
        // Represent app use not already explained by a session or named rest.
        let evidence = recorded.flatMap { subtract($0, occupied: occupied) }
        let loose = mergeLoose(evidence, occupied: occupied, usage: usage,
                               events: machineEvents, bridge: max(60, looseGapBridge))
        var looseSpans: [DateInterval] = []
        for span in loose {
            // Bounds may bridge a short pause. Sum only actual outside
            // evidence, preserving the archive's canonical (even overlapping
            // legacy) values rather than inventing observation inside the gap.
            let seconds = evidence.reduce(0.0) { total, observed in
                total + max(0, min(span.end, observed.end)
                    .timeIntervalSince(max(span.start, observed.start)))
            }
            // Drop sub-noise-floor slivers (e.g. < 5s boundary skew beside a
            // session edge) so they never appear as "<1s" timeline cards.
            if seconds >= AppUsageConstants.minimumSegment {
                result.append(.appUse(span, seconds: seconds))
                looseSpans.append(span)
            }
        }
        // Only internal, evidenced boundaries: no invented wake/start-of-day or
        // away classification. Tiny switch gaps and pauses already grouped into
        // a loose card are left implicit, not duplicated as separate gap rows.
        let keptRecorded = recorded.filter { $0.duration >= AppUsageConstants.minimumSegment }
        // Agent observations are an overlay on the Mac's recording. They
        // must not create new boundaries for its unrecorded-time rows.
        let coverage = merge(occupied + looseSpans + keptRecorded)
        for pair in zip(coverage, coverage.dropFirst()) {
            if pair.1.start.timeIntervalSince(pair.0.end) >= 60 {
                let gap = DateInterval(start: pair.0.end, end: pair.1.start)
                result.append(.unrecorded(gap, reason: gapReason(for: gap, usage: usage, events: machineEvents,
                                                                 eventLogStart: eventLogStart)))
            }
        }
        result += pins(machineEvents, day: bounds, gaps: result)
        return result.sorted {
            $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start
        }
    }

    /// The most telling machine event inside the hole names it. The recording
    /// stops a moment after the event that stopped it, and a run found to
    /// have ended afterwards is dated from its last heartbeat, so an event
    /// counts from a little before the hole and by its whole window.
    ///
    /// A lock or a dark display that follows three minutes without input is
    /// what idleness does, not why the hole is there: "No input" stands.
    static func gapReason(for gap: DateInterval, usage: [AppUsageSession],
                          events: [MachineEvent], eventLogStart: Date? = nil) -> StoryGapReason {
        let inside = events.filter { $0.falls(in: gap) }.map(\.kind)
        let fallback = gapReason(endingAt: gap.start, in: usage, events: events, eventLogStart: eventLogStart)
        guard let cause = MachineEvent.Kind.gapCauses.first(where: { inside.contains($0.kind) })?.kind
        else { return fallback }
        // A short idle stretch that triggers auto-lock or display sleep still
        // reads "No input"; past an hour (such as an overnight plugged-in Mac
        // that never entered system sleep), the lasting machine state names it.
        if fallback == .idle, cause == .lock || cause == .displaySleep,
           gap.duration <= FocusConstants.idleLockDisplayLimit {
            return .idle
        }
        return .machine(cause)
    }

    /// A run's end that no hole already tells: a restart, quit or crash
    /// Daybook came back from within the minute, or one after the day's last
    /// recording. A gap's own events are inside its card. One inside a
    /// session is pinned too: the session's shape names a stop only where a
    /// recorded stretch ended at the lock screen, so it can miss a restart.
    private static func pins(_ events: [MachineEvent], day: DateInterval,
                             gaps moments: [StoryMoment]) -> [StoryMoment] {
        let gaps = moments.compactMap { moment -> DateInterval? in
            if case .unrecorded(let gap, _) = moment { return gap }
            return nil
        }
        return events.filter { event in
            MachineEvent.Kind.runEndings.contains(event.kind) && day.holds(event.at)
                && !gaps.contains { event.falls(in: $0) }
        }.map { event in
            .machine(event, resumed: events.first { $0.kind == .daybookStarted && $0.at >= event.end }?.at)
        }
    }

    /// The stretch that ended where the hole begins says why it ended. Only
    /// an idle trim or the lock screen is a cause; anything else is unknown.
    /// The tracker also ends a stretch `.systemLock` when Spotlight, Control
    /// Centre, the Dock or a password prompt comes forward, when recording
    /// is turned off and on Step away. Before the log that reads as a lock,
    /// as it always has; since, a lock leaves its own event in the hole, so
    /// reaching here it was one of the others. Or Daybook was on its way out:
    /// once a restart, shut down or log out is announced it can record a
    /// little more before it quits, so the hole starts past the event's 2 s.
    /// The event's pin beside the hole names that one.
    private static func gapReason(endingAt edge: Date, in usage: [AppUsageSession],
                                  events: [MachineEvent], eventLogStart: Date?) -> StoryGapReason {
        let ending = usage.filter { abs($0.end.timeIntervalSince(edge)) < 1 }
        if ending.contains(where: { $0.endReason == .idle }) { return .idle }
        if ending.contains(where: { $0.endReason == .systemLock }) {
            guard let eventLogStart, edge >= eventLogStart else { return .locked }
            let lastRunEdge = events.filter {
                $0.latest == nil && $0.at <= edge
                    && (MachineEvent.Kind.runEndings.contains($0.kind) || $0.kind == .daybookStarted)
            }.max { $0.at < $1.at }
            return lastRunEdge.map { $0.kind != .daybookStarted } == true ? .unknown : .recordingStopped
        }
        return .unknown
    }

    private static func merge(_ ranges: [DateInterval], bridging: TimeInterval = 0) -> [DateInterval] {
        var result: [DateInterval] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) where range.duration > 0 {
            if let last = result.last, range.start.timeIntervalSince(last.end) <= bridging {
                result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, range.end))
            } else { result.append(range) }
        }
        return result
    }

    /// Groups ordinary tiny unrecorded switch gaps and short idle pauses up to
    /// `bridge`, but never bridges through a known focus/rest/leisure interval,
    /// a system lock, or a machine event (sleep, lock, restart, crash, quit).
    private static func mergeLoose(_ ranges: [DateInterval],
                                   occupied: [DateInterval],
                                   usage: [AppUsageSession],
                                   events: [MachineEvent],
                                   bridge: TimeInterval) -> [DateInterval] {
        let gapCauseKinds = Set(MachineEvent.Kind.gapCauses.map(\.kind))
        var result: [DateInterval] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) where range.duration > 0 {
            guard let last = result.last else { result.append(range); continue }
            if range.start <= last.end {
                result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, range.end))
                continue
            }
            let gap = DateInterval(start: last.end, end: range.start)
            let crossesOccupied = gap.duration > 0 && occupied.contains { interval in
                interval.end > gap.start && interval.start < gap.end
            }
            guard !crossesOccupied else {
                result.append(range)
                continue
            }
            if gap.duration <= 60 {
                result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, range.end))
            } else if gap.duration <= bridge {
                let endingAtGap = usage.filter { abs($0.end.timeIntervalSince(gap.start)) < 1 }
                let endedByIdle = endingAtGap.contains { $0.endReason == .idle }
                let endedByLock = endingAtGap.contains { $0.endReason == .systemLock }
                let hasMachineCause = events.contains {
                    gapCauseKinds.contains($0.kind) && $0.falls(in: gap)
                }
                if endedByIdle && !endedByLock && !hasMachineCause {
                    result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, range.end))
                } else {
                    result.append(range)
                }
            } else {
                result.append(range)
            }
        }
        return result
    }

    private static func subtract(_ range: DateInterval, occupied: [DateInterval]) -> [DateInterval] {
        var start = range.start
        var result: [DateInterval] = []
        for covered in occupied where covered.end > start && covered.start < range.end {
            if covered.start > start {
                result.append(DateInterval(start: start, end: min(covered.start, range.end)))
            }
            start = max(start, covered.end)
            if start >= range.end { return result }
        }
        if start < range.end { result.append(DateInterval(start: start, end: range.end)) }
        return result
    }
}
