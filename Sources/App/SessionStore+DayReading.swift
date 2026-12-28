import Foundation

struct TodayCardReading: Equatable {
    let date: Date
    let yesterday: HistoryPlace?
    let ribbon: DayRibbon?
    let goal: GoalProgress?
    let headline: String

    struct Cause: Equatable {
        let minute: Int
        let live: SessionState
        let evidence: SessionStore.NoteEvidence
        let yesterday: SessionStore.YesterdayNoteEvidence
        let writing: Int
    }

    @MainActor static func cause(store: SessionStore) -> Cause {
        Cause(minute: Int(store.now().timeIntervalSinceReferenceDate / 60), live: store.state,
              evidence: store.noteEvidence, yesterday: store.yesterdayNoteEvidence,
              writing: store.projectHistoryArchive.revision)
    }
}

extension SessionStore {
    func todayCardReading() -> TodayCardReading? {
        let calendar = periodCalendar
        let current = now()
        let today = calendar.startOfDay(for: current)
        let rhythm = dayReviewRhythm(on: today, readsApps: false)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        let phase = TodayCardPhase(focus: rhythm.actual.focused, clockTime: Self.reviewClockTime(current, calendar: calendar),
                                   usualFinish: rhythm.usualFinish,
                                   showsYesterday: yesterday != engine.store.yesterdayNoteDismissedDay)
        switch phase {
        case .none: return nil
        case .evening:
            let headline = dayReviewHeadline(rhythm, on: today, writing: dayReviewWriting(on: today))
            return TodayCardReading(date: today, yesterday: nil, ribbon: nil, goal: nil, headline: headline)
        case .yesterday:
            guard let yesterday else { return nil }
            let day = storyDayProjection(on: yesterday, calendar: calendar)
            let ribbon = dayRibbon(for: day, includesPace: false)
            let writing = dayReviewWriting(on: yesterday)
            guard ribbon != nil || !writing.day.isEmpty || !writing.project.isEmpty else { return nil }
            let rhythm = dayReviewRhythm(on: yesterday, readsApps: false)
            let headline = dayReviewHeadline(rhythm, on: yesterday, writing: writing)
            let progress = GoalProgress(goal: engine.store.dailyGoal, achieved: day.goalCredit, typical: nil)
            return TodayCardReading(date: yesterday, yesterday: notePlace(forDayContaining: yesterday),
                                    ribbon: ribbon, goal: progress, headline: headline)
        }
    }

    func dayRibbon(for projection: StoryDayProjection, includesPace: Bool = true) -> DayRibbon? {
        let calendar = periodCalendar
        guard let day = calendar.dateInterval(of: .day, for: projection.date) else { return nil }
        let moment = now()
        let end = min(moment, day.end)
        guard end > day.start else { return nil }
        let records = Dictionary(engine.archive.records(on: projection.date).map { ($0.id, $0) },
                                 uniquingKeysWith: { first, _ in first })
        let live = runningThread()
        let bounds = DateInterval(start: day.start, end: end)
        let pieces = projection.chronology.flatMap { item in
            ribbonPieces(item, in: bounds, records: records, live: live)
        }
        guard let first = pieces.filter({ $0.kind != .gap }).map(\.span.start).min() else { return nil }
        let span = DateInterval(start: projection.isCurrentDay ? first : bounds.start, end: end)
        let occupied = pieces.filter { $0.kind != .gap && $0.kind != .agent }
        let gaps = AgentLane.subtracting(occupied.map(\.span), from: [span]).flatMap { hole -> [DayRibbon.Segment] in
            let known = pieces.filter { $0.kind == .gap }.compactMap { piece -> DayRibbon.Segment? in
                guard let overlap = piece.span.intersection(with: hole), overlap.duration > 0 else { return nil }
                return DayRibbon.Segment(span: overlap, kind: .gap, title: piece.title, target: piece.target)
            }
            return known + AgentLane.subtracting(known.map(\.span), from: [hole]).map {
                DayRibbon.Segment(span: $0, kind: .gap, title: "Unrecorded time")
            }
        }
        let segments = (occupied + gaps).sorted { $0.span.start < $1.span.start }
            + pieces.filter { $0.kind == .agent }.sorted { $0.span.start < $1.span.start }
        return DayRibbon(span: span, segments: segments,
                         pace: includesPace ? dayRibbonPace(for: projection) : nil)
    }

    private func ribbonPieces(_ item: StoryTimelineItem, in bounds: DateInterval,
                              records: [UUID: SessionRecord], live: RunningThread?) -> [DayRibbon.Segment] {
        switch item {
        case .moment(.entry(.session(let session))):
            guard session.end > session.start,
                  let span = bounds.intersection(with: DateInterval(start: session.start, end: session.end)),
                  span.duration > 0 else { return [] }
            let record = records[session.id]
            let pauses = session.isRunning ? live?.pausedSpans : record?.exactPausedSpans
            let name = session.workType.sessionTitle(named: session.name)
            let kind: DayRibbon.Segment.Kind = session.countsAsFocus ? .focus(session.workType) : .quiet
            // Older records can give a paused total without telling us when.
            let ranges = pauses == nil && session.worked < span.duration - 1
                ? [] : AgentLane.subtracting(pauses ?? [], from: [span])
            let work = ranges.map { DayRibbon.Segment(span: $0, kind: kind, title: name, target: item.id) }
            let paused = (pauses ?? []).compactMap { pause -> DayRibbon.Segment? in
                guard let clipped = span.intersection(with: pause), clipped.duration > 0 else { return nil }
                return DayRibbon.Segment(span: clipped, kind: .quiet, title: "Paused", target: item.id)
            }
            let uncertain = ranges.isEmpty && pauses == nil
                ? [DayRibbon.Segment(span: span, kind: .quiet, title: name + " · pause times unavailable", target: item.id)]
                : []
            let lane = session.isRunning
                ? AgentLane.counted(live?.agentSpans ?? [], in: span, paused: pauses ?? [])
                : record?.agentLane ?? []
            let agents = AgentLane.intervals(lane, in: span).map {
                DayRibbon.Segment(span: $0, kind: .agent, title: "Agent at work", target: item.id)
            }
            return work + paused + uncertain + agents
        case .moment(let moment):
            guard moment.end > moment.start,
                  let span = bounds.intersection(with: DateInterval(start: moment.start, end: moment.end)),
                  span.duration > 0 else { return [] }
            let kind: DayRibbon.Segment.Kind
            let title: String
            switch moment {
            case .entry(.rest(let rest)): (kind, title) = (.quiet, rest.name.isEmpty ? "Break" : rest.name)
            case .unrecorded(_, let reason):
                switch reason {
                case .unknown, .recordingStopped: kind = .gap
                default: kind = .quiet
                }
                title = reason.title
            case .appUse: (kind, title) = (.quiet, "App use outside a session")
            case .leisure: (kind, title) = (.quiet, "Leisure")
            default: return []
            }
            return [DayRibbon.Segment(span: span, kind: kind, title: title, target: item.id)]
        case .pending(let span), .decision(_, let span):
            guard let clipped = bounds.intersection(with: span), clipped.duration > 0 else { return [] }
            if case .decision(let receipt, _) = item, receipt.decision == .mergeTime {
                guard let id = receipt.insertedRecord?.id, let record = records[id], record.countsAsFocus,
                      record.end > record.start,
                      let recorded = DateInterval(start: record.start, end: record.end).intersection(with: clipped)
                else { return [] }
                return AgentLane.subtracting(record.exactPausedSpans ?? [], from: [recorded]).map {
                    DayRibbon.Segment(span: $0, kind: .focus(record.workType),
                                      title: record.workType.sessionTitle(named: record.name), target: item.id)
                }
            }
            let title: String
            if case .decision(let receipt, _) = item, receipt.decision == .tookBreak { title = "Break" }
            else { title = "Time away" }
            return [DayRibbon.Segment(span: clipped, kind: .quiet, title: title, target: item.id)]
        case .correction: return []
        }
    }

    private func dayRibbonPace(for day: StoryDayProjection) -> DayRibbon.Pace? {
        if day.isCurrentDay {
            guard let typical = goal.typicalByNow else { return nil }
            return DayRibbon.Pace(actual: goal.achieved, typical: typical, byNow: true)
        }
        let usage = effectiveUsageSnapshot
        let daily = DailyGoal(archive: engine.archive, goal: engine.store.dailyGoal,
                              usage: usage?.sessions ?? [], usageAccurateFrom: usage?.accurateFrom,
                              agent: engine.store.agentGoalRule, calendar: periodCalendar, now: { day.date },
                              windowDays: engine.store.paceWindowDays)
        guard let typical = daily.typical(overFullDay: true) else { return nil }
        return DayRibbon.Pace(actual: day.goalCredit, typical: typical, byNow: false)
    }

    func dayReviewRhythm(on day: Date, readsApps: Bool = true) -> DayReviewRhythm {
        let calendar = periodCalendar
        let start = calendar.startOfDay(for: day)
        let earlierDays = (1...NoteBaseline.days).compactMap { calendar.date(byAdding: .day, value: -$0, to: start) }
        let floor = earlierDays.last ?? start
        let end = calendar.dateInterval(of: .day, for: start)?.end ?? start
        let recent = engine.archive.records.filter { $0.countsAsFocus && $0.end > floor && $0.start < end }
        let sample = { (date: Date, includesLive: Bool) in
            self.reviewSample(on: date, records: recent, includesLive: includesLive, readsApps: readsApps)
        }
        return DayReviewRhythm(actual: sample(start, true),
                               earlier: earlierDays.map { sample($0, false) }.filter { $0.focused > 0 })
    }

    private func reviewSample(on day: Date, records: [SessionRecord],
                              includesLive: Bool, readsApps: Bool) -> DayReviewRhythm.Sample {
        let calendar = periodCalendar
        guard let bounds = calendar.dateInterval(of: .day, for: day) else { return .init() }
        let moment = now()
        var sample = DayReviewRhythm.Sample()
        var ranges: [UUID: [DateInterval]] = [:]
        func add(_ span: DateInterval, focused: TimeInterval, pauses: [DateInterval]?,
                 type: WorkType, thread: UUID) {
            guard focused > 0, let clip = span.intersection(with: bounds), clip.duration > 0 else { return }
            sample.byCategory[type, default: 0] += focused
            let pieces = pauses == nil && focused < clip.duration - 1
                ? [] : AgentLane.subtracting(pauses ?? [], from: [clip])
            if let longest = pieces.map(\.duration).max() {
                sample.longest = max(sample.longest ?? 0, longest)
            }
            ranges[thread, default: []] += pieces
        }
        for record in records where record.end > max(record.start, bounds.start) && record.start < bounds.end {
            add(DateInterval(start: record.start, end: record.end),
                focused: record.workSeconds(in: (bounds.start, bounds.end)),
                pauses: record.exactPausedSpans, type: record.workType, thread: record.threadID)
        }
        if includesLive, let live = runningThread(), engine.activeCountsAsFocus, moment > live.start {
            add(DateInterval(start: live.start, end: moment),
                focused: live.workSeconds(in: (bounds.start, bounds.end), now: moment),
                pauses: live.pausedSpans, type: live.workType, thread: live.threadID)
        }
        let pieces = ranges.values.flatMap { $0 }
        if let first = pieces.map(\.start).min(), let last = pieces.map(\.end).max() {
            sample.start = Self.reviewClockTime(first, calendar: calendar)
            sample.finish = last == bounds.end ? 24 * 3_600 : Self.reviewClockTime(last, calendar: calendar)
        }
        if readsApps, sample.focused > 0, let usage = effectiveUsageSnapshot?.restricted(to: bounds),
           bounds.start >= usage.accurateFrom {
            let focus = AgentLane.merged(pieces)
            let seen = usage.sessions.filter { visit in focus.contains { visit.start < $0.end && visit.end > $0.start } }
            let observed = seen.reduce(0.0) { total, visit in
                guard visit.end > visit.start else { return total }
                let visitSpan = DateInterval(start: visit.start, end: visit.end)
                return total + focus.reduce(0) { $0 + ($1.intersection(with: visitSpan)?.duration ?? 0) }
            }
            if observed >= 15 * 60 {
                let switches = DashboardStats.appSwitches(
                    in: ranges, usage: seen.sorted { $0.start < $1.start }.map { ($0.bundleID, $0.start, $0.end) })
                sample.switches = Double(switches) * 3_600 / observed
            }
        }
        return sample
    }

    static func reviewClockTime(_ date: Date, calendar: Calendar) -> TimeInterval {
        let time = calendar.dateComponents([.hour, .minute, .second], from: date)
        return TimeInterval((time.hour ?? 0) * 3_600 + (time.minute ?? 0) * 60 + (time.second ?? 0))
    }
}
