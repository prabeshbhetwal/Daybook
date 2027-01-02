import Foundation

final class DayReadingCache {
    struct RibbonKey: Equatable {
        let day: Date
        let zone: TimeZone
        let minute: Int?
        let evidence: SessionStore.NoteEvidence
        let usage: Int
        let usageID: ObjectIdentifier?
        let overlay: Int?
        let live: SessionStore.LiveSessionKey
        let name: String?
        let decisionRevision: Int
        let agentTimelineGeneration: Int
        let machineEvents: Int
        let leisureBlocks: Int
        let pomodoroRevision: Int
        let looseGapBridge: TimeInterval
        let paceWindow: Int
        let finishLineMinute: Int?
        let isAfterFinishLine: Bool
    }

    struct HistoryKey: Equatable {
        let day: Date
        let zone: TimeZone
        let sessions: Int
        let catalogue: UInt64
        let usage: Int?
        let usageID: ObjectIdentifier?
        let overlay: Int?
    }

    var ribbon: (key: RibbonKey, value: DayRibbon?)?
    var card: (key: TodayCardReading.Cause, value: TodayCardReading?)?
    var history: [(key: HistoryKey, value: [DayReviewRhythm.Sample])] = []
    #if DAYBOOK_VERIFICATION
    var ribbonBuilds = 0
    var cardBuilds = 0
    var historyBuilds = 0
    #endif
}

struct TodayCardReading: Equatable {
    let date: Date
    let yesterday: HistoryPlace?
    let ribbon: DayRibbon?
    let goal: GoalProgress?
    let headline: String
    /// What agents did while nobody was at the Mac.
    var agents: String? = nil

    struct Cause: Equatable {
        let minute: Int
        let zone: TimeZone
        let live: SessionState
        let evidence: SessionStore.NoteEvidence
        let yesterday: SessionStore.YesterdayNoteEvidence
        let writing: Int
        let agentArchiveRevision: Int?
        let dismissed: Date?
    }

    static func cause(store: SessionStore) -> Cause {
        Cause(minute: Int(store.now().timeIntervalSinceReferenceDate / 60),
              zone: store.periodCalendar.timeZone, live: store.state,
              evidence: store.noteEvidence, yesterday: store.yesterdayNoteEvidence,
              writing: store.projectHistoryArchive.revision,
              agentArchiveRevision: store.agentActivity?.archive.revision,
              dismissed: store.dismissedDayReviewRecap)
    }
}

extension SessionStore {
    var dismissedDayReviewRecap: Date? { engine.store.yesterdayNoteDismissedDay }

    #if DAYBOOK_VERIFICATION
    var dayReadingBuildCounts: (ribbon: Int, card: Int, history: Int) {
        (dayReadingCache.ribbonBuilds, dayReadingCache.cardBuilds, dayReadingCache.historyBuilds)
    }
    #endif

    func todayCardReading() -> TodayCardReading? {
        let key = TodayCardReading.cause(store: self)
        if let cached = dayReadingCache.card, cached.key == key { return cached.value }
        let reading = buildTodayCardReading { dayReviewRhythm(on: $0, readsApps: false) }
        dayReadingCache.card = (key, reading)
        #if DAYBOOK_VERIFICATION
        dayReadingCache.cardBuilds += 1
        #endif
        return reading
    }

    func buildTodayCardReading(readRhythm: (Date) -> DayReviewRhythm) -> TodayCardReading? {
        let calendar = periodCalendar
        let current = now()
        let today = calendar.startOfDay(for: current)
        let rhythm = readRhythm(today)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        let phase = TodayCardPhase(focus: rhythm.actual.focused, clockTime: Self.reviewClockTime(current, calendar: calendar),
                                   usualFinish: rhythm.usualFinish,
                                   showsYesterday: yesterday != engine.store.yesterdayNoteDismissedDay)
        switch phase {
        case .none: return nil
        case .evening:
            let headline = dayReviewHeadline(rhythm, on: today)
            return TodayCardReading(date: today, yesterday: nil, ribbon: nil, goal: nil, headline: headline,
                                    agents: Self.agentsAwayLine(storyDayProjection(on: today, calendar: calendar)))
        case .yesterday:
            guard let yesterday else { return nil }
            let day = storyDayProjection(on: yesterday, calendar: calendar)
            let ribbon = dayRibbon(for: day, includesPace: false)
            let writing = dayReviewWriting(on: yesterday)
            guard ribbon != nil || !writing.day.isEmpty || !writing.project.isEmpty else { return nil }
            let rhythm = readRhythm(yesterday)
            let headline = dayReviewHeadline(rhythm, on: yesterday)
            let progress = GoalProgress(goal: engine.store.dailyGoal, achieved: day.goalCredit, typical: nil)
            return TodayCardReading(date: yesterday, yesterday: notePlace(forDayContaining: yesterday),
                                    ribbon: ribbon, goal: progress, headline: headline)
        }
    }

    /// "Agents worked for 3h 5m today, 1h 11m of it while you were away." Nil
    /// until they have worked a minute of an absence. Work at once counts once.
    static func agentsAwayLine(_ day: StoryDayProjection) -> String? {
        var all = AgentLane.merged(day.agentSessions.values.flatMap(\.agent))
        // A moment away too short to leave the session's card is still away.
        var away = AgentLane.subtracting(AgentLane.subtracting(day.agentAbsences, from: all), from: all)
        var tools = Set(day.agentSessions.values.filter { !$0.agent.isEmpty }.flatMap(\.participants))
        for case .moment(.agent(let group)) in day.chronology {
            let work = group.lanes.flatMap(\.work)
            all += work
            tools.formUnion(group.lanes.filter { !$0.work.isEmpty }.map(\.tool))
            away += group.awayWork
        }
        func seconds(_ ranges: [DateInterval]) -> TimeInterval {
            AgentLane.merged(ranges).reduce(0) { $0 + $1.duration }
        }
        let alone = seconds(away), total = seconds(all)
        guard alone >= 60 else { return nil }
        let named = tools.filter { !$0.adapterID.isEmpty }
        let subject = tools.count == 1 ? named.first?.name ?? "Agents" : "Agents"
        guard total - alone >= 60 else {
            return "\(subject) worked for \(DurationText.precise(alone)) while you were away."
        }
        return "\(subject) worked for \(DurationText.precise(total)) today, "
            + "\(DurationText.precise(alone)) of it while you were away."
    }

    func mastheadRibbon(for projection: StoryDayProjection) -> DayRibbon? {
        let calendar = periodCalendar
        guard let bounds = calendar.dateInterval(of: .day, for: projection.date) else { return nil }
        let live = engine.runningSpan.map { $0.end > bounds.start && $0.start < bounds.end } ?? false
        let overlay = tracker?.usageOverlaySessions().contains {
            $0.end > bounds.start && $0.start < bounds.end
        } ?? false
        let moves = projection.isCurrentDay || live || overlay
        let key = DayReadingCache.RibbonKey(
            day: bounds.start, zone: calendar.timeZone,
            minute: moves ? Int(now().timeIntervalSinceReferenceDate / 60) : nil,
            evidence: noteEvidence, usage: usage?.revision(reaching: bounds.end) ?? -1,
            usageID: usage.map { ObjectIdentifier($0) },
            overlay: moves ? tracker?.overlayRevision : nil, live: moves ? liveSessionKey : .idle,
            name: live ? engine.sessionName : nil, decisionRevision: engine.decisionHistoryRevision,
            agentTimelineGeneration: projection.agentTimelineGeneration,
            machineEvents: machineEventLog?.events.count ?? 0, leisureBlocks: leisureStore.blocks.count,
            pomodoroRevision: pomodoroLog.revision, looseGapBridge: engine.store.looseGapBridge,
            paceWindow: engine.store.paceWindowDays,
            finishLineMinute: projection.isCurrentDay ? finishLineMinute : nil,
            isAfterFinishLine: projection.isCurrentDay && isAfterFinishLine)
        if let cached = dayReadingCache.ribbon, cached.key == key { return cached.value }
        let ribbon = dayRibbon(for: projection, includesFinishLine: projection.isCurrentDay)
        dayReadingCache.ribbon = (key, ribbon)
        #if DAYBOOK_VERIFICATION
        dayReadingCache.ribbonBuilds += 1
        #endif
        return ribbon
    }

    func dayRibbon(for projection: StoryDayProjection, includesPace: Bool = true,
                   includesFinishLine: Bool = false) -> DayRibbon? {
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
            ribbonPieces(item, in: bounds, records: records, live: live, agentSessions: projection.agentSessions)
        }
        let activity = pieces.filter { $0.kind != .gap }
        guard let first = activity.map(\.span.start).min(), let last = activity.map(\.span.end).max()
        else { return nil }
        let span = DateInterval(start: first, end: projection.isCurrentDay ? end : last)
        let occupied = activity.filter { $0.kind != .agent }
        let gaps = AgentLane.subtracting(occupied.map(\.span), from: [span]).flatMap { hole -> [DayRibbon.Segment] in
            let known = pieces.filter { $0.kind == .gap }.compactMap { piece -> DayRibbon.Segment? in
                guard let overlap = piece.span.intersection(with: hole), overlap.duration > 0 else { return nil }
                return DayRibbon.Segment(span: overlap, kind: .gap, title: piece.title, target: piece.target)
            }
            return known + AgentLane.subtracting(known.map(\.span), from: [hole]).map {
                DayRibbon.Segment(span: $0, kind: .gap, title: "No Mac activity recorded")
            }
        }
        let segments = (occupied + gaps).sorted { $0.span.start < $1.span.start }
            + activity.filter { $0.kind == .agent }.sorted { $0.span.start < $1.span.start }
        return DayRibbon(span: span, segments: segments,
                         pace: includesPace ? dayRibbonPace(for: projection) : nil,
                         finishLine: includesFinishLine && projection.isCurrentDay
                            ? finishLineDate(on: projection.date) : nil)
    }

    private func ribbonPieces(_ item: StoryTimelineItem, in bounds: DateInterval,
                              records: [UUID: SessionRecord], live: RunningThread?,
                              agentSessions: [UUID: AgentTimeline.Participation]) -> [DayRibbon.Segment] {
        switch item {
        case .moment(.entry(.session(let session))):
            guard session.end > session.start,
                  let span = bounds.intersection(with: DateInterval(start: session.start, end: session.end)),
                  span.duration > 0 else { return [] }
            let record = records[session.id]
            let pauses = session.isRunning ? live?.pausedSpans : record?.exactPausedSpans
            let name = session.workType.sessionTitle(named: session.name)
            let kind: DayRibbon.Segment.Kind = session.countsAsFocus ? .focus(session.workType) : .quiet
            // Older records can give a paused total without telling us when. The
            // session keeps its colour; its label says the pauses are inside it.
            let ranges = pauses == nil && session.worked < span.duration - 1
                ? [] : AgentLane.subtracting(pauses ?? [], from: [span])
            let work = ranges.map { DayRibbon.Segment(span: $0, kind: kind, title: name, target: item.id) }
            let paused = (pauses ?? []).compactMap { pause -> DayRibbon.Segment? in
                guard let clipped = span.intersection(with: pause), clipped.duration > 0 else { return nil }
                return DayRibbon.Segment(span: clipped, kind: .quiet, title: "Paused", target: item.id)
            }
            let uncertain = ranges.isEmpty && pauses == nil
                ? [DayRibbon.Segment(span: span, kind: kind, title: name + " · includes pauses at unknown times", target: item.id)]
                : []
            let agents = agentRibbonPieces(agentSessions[session.id]?.agent ?? [], in: span, target: item.id)
            return work + paused + uncertain + agents
        case .moment(.agent(let group)):
            let confirmed = AgentLane.merged(group.lanes.flatMap(\.work))
            return agentRibbonPieces(confirmed, in: bounds, target: item.id)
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
                title = reason.macActivityTitle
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

    private func agentRibbonPieces(_ confirmed: [DateInterval], in bounds: DateInterval,
                                   target: String) -> [DayRibbon.Segment] {
        confirmed.compactMap { range in
            guard let span = bounds.intersection(with: range), span.duration > 0 else { return nil }
            return DayRibbon.Segment(span: span, kind: .agent, title: "Agent at work", target: target)
        }
    }

    private func dayRibbonPace(for day: StoryDayProjection) -> DayRibbon.Pace? {
        if day.isCurrentDay {
            if isAfterFinishLine { return nil }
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
        let revision = evidenceRevision
        let overlay = readsApps && (tracker?.usageOverlaySessions().contains { $0.start < start } ?? false)
            ? tracker?.overlayRevision : nil
        let key = DayReadingCache.HistoryKey(day: start, zone: calendar.timeZone, sessions: revision.sessions,
                                             catalogue: revision.catalogue,
                                             usage: readsApps ? usage?.revision(reaching: start) ?? -1 : nil,
                                             usageID: readsApps ? revision.usageID : nil, overlay: overlay)
        let earlier: [DayReviewRhythm.Sample]
        if let cached = dayReadingCache.history.first(where: { $0.key == key }) {
            earlier = cached.value
        } else {
            earlier = dayReviewHistory(before: start, readsApps: readsApps)
            dayReadingCache.history.removeAll { $0.key.day == start && ($0.key.usage == nil) == (key.usage == nil) }
            dayReadingCache.history.append((key, earlier))
            if dayReadingCache.history.count > 4 { dayReadingCache.history.removeFirst() }
            #if DAYBOOK_VERIFICATION
            dayReadingCache.historyBuilds += 1
            #endif
        }
        let records = engine.archive.records(on: start).filter(\.countsAsFocus)
        let actual = reviewSample(on: start, records: records, includesLive: true, readsApps: readsApps)
        return DayReviewRhythm(actual: actual, earlier: earlier)
    }

    func dayReviewHistory(before start: Date, readsApps: Bool) -> [DayReviewRhythm.Sample] {
        let calendar = periodCalendar
        let earlierDays = (1...NoteBaseline.days).compactMap { calendar.date(byAdding: .day, value: -$0, to: start) }
        let floor = earlierDays.last ?? start
        let records = engine.archive.records.filter { $0.countsAsFocus && $0.end > floor && $0.start < start }
        return earlierDays.map { reviewSample(on: $0, records: records, includesLive: false, readsApps: readsApps) }
            .filter { $0.focused > 0 }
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
