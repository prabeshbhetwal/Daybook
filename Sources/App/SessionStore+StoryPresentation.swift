import Foundation

struct StoryAppEvidence: Equatable {
    let visits: [AppUsageSession]
    var total: TimeInterval { visits.reduce(0) { $0 + $1.seconds } }

    static func clipped(_ sessions: [AppUsageSession], bundleID: String,
                        to bounds: DateInterval) -> StoryAppEvidence {
        let visits = sessions.compactMap { source -> AppUsageSession? in
            guard source.bundleID == bundleID else { return nil }
            let start = max(source.start, bounds.start)
            let end = min(source.end, bounds.end)
            guard end > start else { return nil }
            var result = source
            result.start = start
            result.end = end
            return result
        }.sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start > $1.start }
        return StoryAppEvidence(visits: visits)
    }
}

extension SessionStore {
    var storyMoments: [StoryMoment] {
        storyMoments(on: selectedDay)
    }

    func storyMoments(on day: Date, calendar: Calendar = .current,
                      agentRuns: [AgentTimeline.Group]? = nil) -> [StoryMoment] {
        let bounds = calendar.dateInterval(of: .day, for: day)
        let runningIsOnDay = bounds.map { interval in
            engine.runningSpan.map { $0.end > interval.start && $0.start < interval.end } ?? false
        } ?? false
        let running = runningThread()
        return Array(StoryChronology.build(records: engine.archive.records, running: running,
                                          usage: effectiveUsageSnapshot?.sessions(touching: day) ?? [],
                                          machineEvents: machineEvents(on: day),
                                          eventLogStart: machineEventLog?.events.first?.at,
                                          leisure: bounds.map(leisureBlocks(on:)) ?? [],
                                          day: day, now: now(), calendar: calendar,
                                          looseGapBridge: engine.store.looseGapBridge,
                                          agentRuns: agentRuns ?? bounds.map { storyAgents(in: $0).timeline.outside } ?? []).reversed())
            .filter { moment in
                if case .entry(.session(let session)) = moment, session.isRunning {
                    return runningIsOnDay
                }
                return true
            }
    }

    /// Why each gap in a day's recording is there, by the Story's own rule,
    /// so a session report says "No input" where the day's hole card does.
    func gapReasons(for gaps: [DateInterval], on day: Date) -> [StoryGapReason] {
        let usage = effectiveUsageSnapshot?.sessions(touching: day) ?? []
        let events = machineEvents(on: day), logStart = machineEventLog?.events.first?.at
        return gaps.map { StoryChronology.gapReason(for: $0, usage: usage, events: events, eventLogStart: logStart) }
    }

    /// The machine events of a day, oldest first, including one found
    /// afterwards whose window reaches into it.
    func machineEvents(on day: Date) -> [MachineEvent] {
        guard let bounds = Calendar.current.dateInterval(of: .day, for: day) else { return [] }
        return machineEventLog?.events(in: bounds) ?? []
    }

    /// What the Mac did across a day, or the day so far on today; nil when
    /// it was in use throughout, or nothing was logged.
    func macAccount(on day: Date) -> DayMacAccount? {
        guard let bounds = Calendar.current.dateInterval(of: .day, for: day) else { return nil }
        let span = DateInterval(start: bounds.start, end: min(bounds.end, max(bounds.start, now())))
        let account = DayMacAccount(span: span, events: machineEvents(on: day))
        return account.rows.isEmpty ? nil : account
    }

    /// What the Mac's events say happened inside a hole in the day. An away
    /// answer splits a hole and each piece keeps the hole's name, so a piece
    /// beside an answer is read against the whole hole it came from.
    func gapAnatomy(of gap: DateInterval) -> GapAnatomy {
        let events = machineEvents(on: gap.start)
        let split = engine.awayDecisions.contains { $0.range.start <= gap.end && $0.range.end >= gap.start }
        guard split else { return GapAnatomy.of(gap, events: events) }
        return GapAnatomy.of(gap, in: storyHole(around: gap), events: events)
    }

    /// The whole hole a piece came from. The story the piece is drawn in was
    /// just built and kept its holes; building the day again for each piece
    /// was the dearest part of a redraw.
    private func storyHole(around gap: DateInterval) -> DateInterval? {
        func held() -> DateInterval? {
            storyHoles[Calendar.current.startOfDay(for: gap.start)]?.first { $0.start <= gap.start && $0.end >= gap.end }
        }
        if let hole = held() { return hole }
        storyHoleSearchCount &+= 1
        keepStoryHoles(of: storyMoments(on: gap.start), on: gap.start)
        return held()
    }

    /// Keeps the holes among a day's moments, as `storyMoments(on:)` found them.
    func keepStoryHoles(of moments: [StoryMoment], on day: Date) {
        // As many days as story projections are held for.
        if storyHoles.count > 96 { storyHoles.removeAll() }
        storyHoles[Calendar.current.startOfDay(for: day)] = moments.compactMap { moment in
            if case .unrecorded(let hole, _) = moment { return hole }
            return nil
        }
    }

    /// `day` is History's open day; nil is the dashboard's.
    func storyAppEvidence(for bundleID: String, period: TrackingPeriod?, day: Date? = nil) -> StoryAppEvidence {
        let bounds = period == nil
            ? Calendar.current.dateInterval(of: .day, for: day ?? selectedDay) : storyReviewBounds()
        guard let bounds else { return StoryAppEvidence(visits: []) }
        return StoryAppEvidence.clipped(effectiveUsageSnapshot?.sessions ?? [],
                                        bundleID: bundleID, to: bounds)
    }
}
