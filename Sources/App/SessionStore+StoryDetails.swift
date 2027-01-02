import Foundation

extension StoryGapReason {
    /// The agent timeline has its own observations even through a hole in
    /// foreground recording. Keep a known Mac event as the more specific title.
    var macActivityTitle: String {
        switch self {
        case .unknown, .recordingStopped: return "No Mac activity recorded"
        default: return title
        }
    }
}

/// Presentation items keep confirmations in the chronology without inserting
/// artificial sessions into the evidence archive.
/// One row of the story: an item shown in full, a collapsed run of quiet
/// ones the reader can open, or back-to-back Mac events as one card.
enum StoryTimelineRow: Identifiable {
    case item(StoryTimelineItem)
    case quiet(StoryQuietRun)
    case machineRun(StoryMachineRun)

    var id: String {
        switch self {
        case .item(let item): return item.id
        case .quiet(let run): return "quiet-" + run.id
        case .machineRun(let run): return run.id
        }
    }
}

extension StoryTimelineItem {
    /// The quiet moment this row carries, if it is one.
    var quietMoment: StoryMoment? {
        guard case .moment(let moment) = self,
              StoryQuietGrouping.isQuiet(moment) else { return nil }
        return moment
    }
}

extension AgentTimeline.Group {
    /// The CLI identifies its work directly. Its terminal host and the
    /// separate Claude desktop app keep their own app categories.
    var storyPurpose: AppPurpose? {
        !whileAway && lanes.count == 1 && lanes.first?.tool.adapterID == "claude-code" ? .coding : nil
    }

    var isCompletedCoding: Bool {
        storyPurpose == .coding && runs.allSatisfy { !$0.kind.isWait && !$0.ongoing && !$0.ranges.isEmpty }
    }
}

extension Array where Element == StoryTimelineItem {
    /// Fold only neighbouring completed runs in the day's newest-first story.
    /// Keep every measured interval so the ribbon and the expanded card agree.
    func groupingCodingRuns() -> [StoryTimelineItem] {
        var result: [StoryTimelineItem] = []
        var pending: [AgentTimeline.Group] = []
        func flush() {
            guard let first = pending.first else { return }
            var group = pending.count == 1 ? first : AgentTimeline.Group(runs: pending.reversed().flatMap(\.runs))
            group.awayWork = AgentLane.merged(pending.flatMap(\.awayWork))
            result.append(.moment(.agent(group)))
            pending.removeAll(keepingCapacity: true)
        }
        for item in self {
            if case .moment(.agent(let group)) = item, group.isCompletedCoding {
                pending.append(group)
            } else {
                flush()
                result.append(item)
            }
        }
        flush()
        return result
    }

    /// Groups runs of `minimumRun` or more consecutive quiet rows. A shorter
    /// run stays expanded: hiding one interval behind a disclosure costs the
    /// reader a click and saves them nothing. Back-to-back Mac events are
    /// gathered too (`gatheringMachineRuns`).
    func groupingQuietRuns(minimumRun: Int = 3) -> [StoryTimelineRow] {
        var rows: [StoryTimelineRow] = []
        var pending: [StoryTimelineItem] = []

        func flush() {
            guard !pending.isEmpty else { return }
            if pending.count >= minimumRun {
                rows.append(.quiet(StoryQuietGrouping.run(from: pending.compactMap(\.quietMoment))))
            } else {
                rows.append(contentsOf: pending.map(StoryTimelineRow.item))
            }
            pending = []
        }

        for item in self {
            if item.quietMoment != nil {
                pending.append(item)
            } else {
                flush()
                rows.append(.item(item))
            }
        }
        flush()
        return rows.gatheringMachineRuns()
    }
}

extension Array where Element == StoryTimelineRow {
    /// Two or more Mac-event pins with nothing between them become one card;
    /// a lone pin stays a line, as a card for one would only add a click.
    func gatheringMachineRuns() -> [StoryTimelineRow] {
        var rows: [StoryTimelineRow] = []
        var pins: [StoryMoment] = []

        func flush() {
            if pins.count >= 2 {
                rows.append(.machineRun(StoryMachineRun(moments: pins)))
            } else {
                rows += pins.map { .item(.moment($0)) }
            }
            pins = []
        }

        for row in self {
            if case .item(.moment(let moment)) = row, case .machine = moment {
                pins.append(moment)
            } else {
                flush()
                rows.append(row)
            }
        }
        flush()
        return rows
    }
}

enum StoryTimelineItem: Identifiable {
    case moment(StoryMoment)
    case pending(DateInterval)
    case decision(AwayDecisionReceipt, DateInterval)
    case correction(UUID, String, DateInterval)

    var id: String {
        switch self {
        case .moment(let moment): return moment.id
        case .pending(let range): return "pending-\(range.start.timeIntervalSince1970)"
        case .decision(let receipt, _): return "decision-\(receipt.id.uuidString)"
        case .correction(let id, _, _): return "correction-\(id)"
        }
    }

    var start: Date {
        switch self {
        case .moment(let moment): return moment.start
        case .pending(let range), .decision(_, let range), .correction(_, _, let range): return range.start
        }
    }

    var isLive: Bool {
        if case .moment(.entry(.session(let session))) = self { return session.isRunning }
        return false
    }
}

extension SessionStore {
    func storySessionDetail(_ session: DaySession) -> StorySessionDetail {
        storySessionDetail(session, on: selectedDay)
    }

    /// The explicit day keeps historical projections independent of whichever
    /// Story date happens to be selected by another workspace. A caller that wants only the prose
    /// leaves the phases out with `withPhases: false` and pays nothing for them.
    func storySessionDetail(_ session: DaySession, on day: Date, withPhases: Bool = true,
                            dayTimeline: [TimelineSegment]? = nil) -> StorySessionDetail {
        let segments = timelineSegments(of: session, on: day, dayTimeline: dayTimeline)
        let activity = RecordedActivity(segments: segments, spans: session.spans)
        let apps = activity.appRanks
        // The session's own events, with the 2 s a stop at either end, or at
        // midnight, may be matched across.
        let reach = DateInterval(start: session.start.addingTimeInterval(-2),
                                 end: max(session.start, session.end).addingTimeInterval(2))
        let text = SessionShape.storyProse(.init(segments: segments, activity: activity,
                                                 workType: session.workType,
                                                 stretches: session.stretches, worked: session.worked,
                                                 machineEvents: machineEventLog?.events(in: reach) ?? [],
                                                 eventLogStart: machineEventLog?.events.first?.at))
        let bounds = session.end > session.start ? DateInterval(start: session.start, end: session.end) : nil
        let bins = bounds.map { SessionShape.bins(activity: activity, in: $0) } ?? []
        let notes = Self.sessionEvidenceNotes(
            coverage: activity.coverage,
            gap: activity.gapDuration,
            isRunning: session.isRunning,
            isTrackingEnabled: isTrackingEnabled,
            conflicting: activity.hasConflictingForegroundEvidence)
        let stretchIntervals: [DateInterval] = {
            let fromSpans = session.spans
                .filter { $0.end > $0.start }
                .map { DateInterval(start: $0.start, end: $0.end) }
            if !fromSpans.isEmpty { return fromSpans }
            return session.end > session.start ? [DateInterval(start: session.start, end: session.end)] : []
        }()
        return StorySessionDetail(apps: apps, text: text, caption: notes.card, reportNote: notes.report,
                                  activity: activity, bins: bins,
                                  phases: withPhases ? sessionActivity(for: session, apps: activity) : nil,
                                  pomodoroSummary: pomodoroSummary(for: stretchIntervals))
    }

    /// What a session's recording says beyond the figures beside it. The card
    /// already shows logged focus as its clock, so its caption leaves that out.
    /// The report also shows recorded app use and the time range, so its note
    /// keeps only the recording gap. A running session with recording off says
    /// nothing on the card, because the day's banner already says it.
    /// The card's line is one short sentence; the time with nothing recorded
    /// is the report's note and the card's info. `gap` is the unrecorded time
    /// inside the session's own spans (a break between stretches is not one),
    /// and the span is the printed use plus the printed gap, so "9m of 14m"
    /// and "5m" always add up.
    static func sessionEvidenceNotes(coverage: TimeInterval, gap: TimeInterval,
                                     isRunning: Bool,
                                     isTrackingEnabled: Bool,
                                     conflicting: Bool) -> (card: String?, report: String?) {
        var card: String?
        var report: String?
        if coverage > 0 {
            let minutes = { (seconds: TimeInterval) in (DurationText.wholeSeconds(seconds) ?? 0) / 60 }
            let used = minutes(coverage)
            let missing = minutes(gap)
            let span = used + missing
            report = missing > 0 ? "Nothing was recorded for \(Tokens.duration(TimeInterval(missing * 60)))." : nil
            card = "Apps in use for \(Tokens.duration(TimeInterval(used * 60))) "
                + "of \(Tokens.duration(TimeInterval(span * 60)))."
        } else if isRunning {
            card = isTrackingEnabled ? "No app use recorded yet." : nil
            report = isTrackingEnabled ? "No app use recorded yet."
                                       : "Record app use is off, so no app use is being recorded."
        } else {
            card = "No app use was recorded for this session."
                + (isTrackingEnabled ? "" : " Record app use is off.")
            report = card
        }
        if conflicting {
            let note = "Some app records overlapped; Daybook counted one app at a time."
            card = card.map { $0 + " " + note } ?? note
            report = report.map { $0 + " " + note } ?? note
        }
        return (card, report)
    }

    /// Whether the story of `date` holds the card that asks the waiting away
    /// question. Asked there, it is asked nowhere else in the window.
    func storyAsksAwayQuestion(on date: Date) -> Bool {
        guard pendingAway != nil, let range = engine.pendingAwayRange ?? pendingAwayRange,
              let day = Calendar.current.dateInterval(of: .day, for: date) else { return false }
        return min(day.end, range.end) > max(day.start, range.start)
    }

    /// The story row holding the away question, for the toolbar to scroll to.
    func storyAwayCardID(on date: Date) -> String? {
        storyDayProjection(on: date).chronology.first { item in
            if case .pending = item { return true }
            return false
        }?.id
    }

    var storyTimelineItems: [StoryTimelineItem] {
        storyTimelineItems(on: selectedDay)
    }

    /// A saved change says what it changed, so Undo is not pressed blind.
    static func renamedTitle(_ name: String) -> String {
        name.allSatisfy(\.isWhitespace) ? "Session name removed" : "Renamed to “\(name)”"
    }

    static func recategorisedTitle(_ name: String, to type: WorkType) -> String {
        name.allSatisfy(\.isWhitespace) ? "Changed to \(type.displayName)"
            : "“\(name)” changed to \(type.displayName)"
    }

    func storyTimelineItems(on selectedDate: Date, calendar: Calendar = .current,
                            agents: AgentTimeline.Day? = nil) -> [StoryTimelineItem] {
        guard let day = calendar.dateInterval(of: .day, for: selectedDate) else { return [] }
        func clipped(_ range: DateInterval) -> DateInterval? {
            let start = max(day.start, range.start), end = min(day.end, range.end)
            return end > start ? DateInterval(start: start, end: end) : nil
        }
        let agents = agents ?? storyAgents(in: day).timeline
        var moments = storyMoments(on: selectedDate, calendar: calendar, agentRuns: agents.outside)
        keepStoryHoles(of: moments, on: day.start)
        moments = gatheringAgentWork(in: moments, of: day, during: agents.absences, calendar: calendar, clipped: clipped)
        var notices: [StoryTimelineItem] = []
        for receipt in engine.awayDecisions {
            // A saved meeting shows as its own session, with the time around it as it was.
            guard receipt.filedMeeting == nil, let range = clipped(receipt.range) else { continue }
            // The receipt is the representation of its classified interval;
            // do not repeat the same break below the green confirmation row.
            moments.removeAll {
                if case .entry(let entry) = $0 { return entry.id == receipt.insertedRecord?.id }
                return false
            }
            moments = moments.flatMap { moment -> [StoryMoment] in
                guard case .unrecorded(let gap, let reason) = moment,
                      gap.end > range.start, gap.start < range.end else { return [moment] }
                var fragments: [StoryMoment] = []
                if gap.start < range.start { fragments.append(.unrecorded(DateInterval(start: gap.start, end: range.start), reason: reason)) }
                if gap.end > range.end { fragments.append(.unrecorded(DateInterval(start: range.end, end: gap.end), reason: reason)) }
                return fragments
            }
            notices.append(.decision(receipt, range))
        }
        var momentSessionThreads: Set<UUID> = []
        var momentRestIDs: Set<UUID> = []
        for moment in moments {
            switch moment {
            case .entry(.session(let session)): momentSessionThreads.insert(session.threadID)
            case .entry(.rest(let rest)): momentRestIDs.insert(rest.id)
            default: break
            }
        }
        var restRecordIDsByThread: [UUID: Set<UUID>] = [:]
        if !momentRestIDs.isEmpty {
            for record in engine.archive.records where momentRestIDs.contains(record.id) {
                restRecordIDsByThread[record.threadID, default: []].insert(record.id)
            }
        }
        var presentedThreads = Set<UUID>()
        for correction in corrections.reversed() {
            if correction.restructure == .removal {
                guard presentedThreads.insert(correction.threadID).inserted else { continue }
                // Nothing of the session is left to attach the notice to; the
                // journal remembers its span.
                if let range = correction.removedRange.flatMap(clipped) {
                    notices.append(.correction(correction.id, "Session removed", range))
                }
                continue
            }
            if correction.restructure == .split {
                // The cut belongs to the tail's day, which can start just as
                // the head ends. A later edit may make this split unsafe to undo.
                guard let cut = correction.noticeDate, day.holds(cut),
                      let added = correction.addedRecords,
                      added.allSatisfy({ engine.archive.records.contains($0) }),
                      presentedThreads.insert(correction.threadID).inserted else { continue }
                notices.append(.correction(correction.id, correction.restructureTitle,
                                           DateInterval(start: cut, duration: 0)))
                continue
            }
            guard presentedThreads.insert(correction.threadID).inserted else { continue }
            let threadID = correction.threadID
            let targetIDs = correction.targetRecordIDs
            let restIDs = restRecordIDsByThread[threadID]
            guard momentSessionThreads.contains(threadID)
                || momentRestIDs.contains(threadID)
                || restIDs != nil else { continue }
            if let match = moments.first(where: { moment in
                switch moment {
                case .entry(.session(let session)):
                    if let targetIDs, !session.recordIDs.isEmpty {
                        return session.threadID == threadID && !targetIDs.isDisjoint(with: session.recordIDs)
                    }
                    return session.threadID == threadID
                case .entry(.rest(let rest)):
                    if let targetIDs { return targetIDs.contains(rest.id) }
                    return (restIDs?.contains(rest.id) ?? false) || rest.id == threadID
                default: return false
                }
            }), case .entry(let entry) = match {
                // A renamed break keeps its own row, which now reads its name
                // and offers the Undo; a notice in its place hid the name, the
                // length and the menu, and took it out of its session.
                if case .rest = entry, case .rename = correction.correction { continue }
                let end: Date
                switch entry {
                case .session(let session): end = session.end
                case .rest(let rest): end = rest.end
                }
                let title: String
                switch correction.correction {
                case .rename(let name): title = Self.renamedTitle(name)
                case .workType(.breakTime):
                    // The row replaces the break's own entry, so it carries the name.
                    if case .rest(let rest) = entry, !rest.name.isEmpty, rest.name != "Break" {
                        title = "\(rest.name) · recorded as a break"
                    } else {
                        title = "Recorded as a break"
                    }
                case .workType(let type):
                    var name = ""
                    if case .session(let session) = entry { name = session.name }
                    title = Self.recategorisedTitle(name, to: type)
                case .removed: title = correction.restructureTitle
                }
                // A session's notice stands when it was edited. A break's
                // notice keeps its span, as does a notice from another day.
                var range = DateInterval(start: entry.start, end: max(entry.start, end))
                if case .session = entry, let at = correction.madeAt, day.holds(at) {
                    range = DateInterval(start: at, duration: 0)
                }
                notices.append(.correction(correction.id, title, range))
                if case .rest = entry { moments.removeAll { $0.id == match.id } }
            }
        }
        // Show any pending away decision on whichever day its absence overlaps
        // (including yesterday when an unanswered card crosses midnight).
        if let range = engine.pendingAwayRange ?? pendingAwayRange,
           let visible = clipped(DateInterval(start: range.start, end: max(range.start, range.end))) {
            notices.append(.pending(visible))
        }
        return (moments.map(StoryTimelineItem.moment) + notices).sorted { lhs, rhs in
            if lhs.isLive != rhs.isLive { return lhs.isLive }
            return lhs.start == rhs.start ? lhs.id < rhs.id : lhs.start > rhs.start
        }.groupingCodingRuns()
    }

    /// One Agent session for everything agents did across one absence. Judged
    /// before an answer cuts the gap, so answering does not regroup the day.
    private func gatheringAgentWork(in moments: [StoryMoment], of day: DateInterval,
                                    during pauses: [DateInterval], calendar: Calendar,
                                    clipped: (DateInterval) -> DateInterval?) -> [StoryMoment] {
        var groups: [AgentTimeline.Group] = [], absences = pauses, others: [StoryMoment] = []
        for moment in moments {
            if case .agent(let group) = moment { groups.append(group); continue }
            if case .unrecorded(let gap, let reason) = moment, reason.saysNobodyHere {
                absences += timeAway(from: gap.start, to: gap.end, locked: reason == .locked)
            }
            others.append(moment)
        }
        guard !groups.isEmpty else { return moments }
        absences += openAbsences(around: others, in: day, calendar: calendar)
        absences += engine.awayDecisions.compactMap { clipped($0.range) }
        if let range = engine.pendingAwayRange ?? pendingAwayRange,
           let pending = clipped(DateInterval(start: range.start, end: max(range.start, range.end))) {
            absences.append(pending)
        }
        let gathered = AgentTimeline.gathering(groups, whileAway: AgentLane.merged(absences))
        return others + gathered.map(StoryMoment.agent)
    }

    /// The absences a day's gaps leave out, which need the Mac in use on both
    /// sides: a night, before and after midnight, and one that goes on now.
    private func openAbsences(around moments: [StoryMoment], in day: DateInterval, calendar: Calendar) -> [DateInterval] {
        let used = moments.filter {
            switch $0 {
            case .entry, .appUse, .leisure: return true
            case .unrecorded, .machine, .agent: return false
            }
        }
        let close = min(day.end, now())
        guard close > day.start else { return [] }
        var result: [DateInterval] = []
        let first = min(close, used.map(\.start).min() ?? close)
        if first > day.start, let before = calendar.date(byAdding: .day, value: -1, to: day.start) {
            // With no app use from the day before, what the Mac did then says.
            let lastUse = effectiveUsageSnapshot?.sessions(touching: before).map(\.end).max() ?? before
            if lastUse <= day.start {
                result += timeAway(from: lastUse, to: first).filter { $0.end > day.start }
                    .map { DateInterval(start: max(day.start, $0.start), end: $0.end) }
            }
        }
        if let last = used.map(\.end).max(), last < close {
            result += timeAway(from: last, to: close)
        }
        return result
    }

    /// Away from `start`, when the Mac was `locked` or the app in use then
    /// ended for want of input, and from each lock or sleep, always until the
    /// Mac says the person is back. Record app use can be off meanwhile.
    func timeAway(from start: Date, to end: Date, locked: Bool = false) -> [DateInterval] {
        let wentQuiet = locked || effectiveUsageSnapshot?.sessions(touching: start.addingTimeInterval(-1)).contains {
            $0.endReason == .idle && abs($0.end.timeIntervalSince(start)) < 1
        } == true
        // A day further, for the unlock that tells of a lock Daybook opened to.
        let events = machineEventLog?.events(in: DateInterval(start: start.addingTimeInterval(-2),
                                                              end: end.addingTimeInterval(86_400))) ?? []
        return Self.timeAway(from: start, to: end, wentQuiet: wentQuiet, events: events)
    }

    /// When nobody was at the Mac between two uses of it, by what it did. A
    /// locked Mac can wake by itself, so only an unlock ends a lock. Nothing is
    /// known from when Daybook stops. One it opens to is known by its unlock.
    static func timeAway(from start: Date, to end: Date, wentQuiet: Bool, events: [MachineEvent]) -> [DateInterval] {
        var result: [DateInterval] = []
        var since = wentQuiet ? start : nil, opened: Date?, locked = false
        for event in events where event.at >= start.addingTimeInterval(-2) && event.at < end {
            switch event.kind {
            case .lock, .userSwitchedOut:
                locked = true
                opened = nil
                since = since ?? max(start, event.at)
            case .systemSleep, .displaySleep:
                since = since ?? max(start, event.at)
            case _ where MachineEvent.Kind.runEndings.contains(event.kind),
                 .daybookStarted, .unlock, .userSwitchedIn, .macStarted, .wake, .displayWake:
                if event.kind == .wake || event.kind == .displayWake, locked { continue }
                if event.kind == .unlock, let opened { since = opened }
                if event.kind == .unlock { opened = nil }
                if event.kind == .daybookStarted { opened = max(start, event.at) }
                locked = false
                if let began = since, event.at > began { result.append(DateInterval(start: began, end: event.at)) }
                since = nil
            default: continue
            }
        }
        let telling = MachineEvent.Kind.runEndings.union([.lock, .userSwitchedOut, .unlock, .userSwitchedIn, .daybookStarted])
        if let opened, events.first(where: { $0.at >= end && telling.contains($0.kind) })?.kind == .unlock { since = opened }
        if let since, end > since { result.append(DateInterval(start: since, end: end)) }
        return AgentLane.merged(result)
    }

    /// The rename a break's own row can undo: the last change made to the
    /// break, when that change named it. Nil once something else changed it.
    func breakRenameCorrectionID(recordID: UUID) -> UUID? {
        guard !corrections.isEmpty, let record = legacyBreakRecord(id: recordID),
              let latest = corrections.last(where: { $0.threadID == record.threadID }),
              case .rename = latest.correction,
              latest.targetRecordIDs.map({ $0.contains(recordID) }) ?? true else { return nil }
        return latest.id
    }
}
