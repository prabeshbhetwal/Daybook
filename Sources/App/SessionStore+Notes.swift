import Foundation

/// What a review note is written from. Any History day, week or month becomes
/// `NoteFacts` through figures the app already computes: a day's from its
/// Story projection, a period's from History's summary and its days'
/// projections. Nothing here is stored; the questions below (current, Wrap
/// up, Yesterday) decide where a note is offered.
extension SessionStore {
    var appleIntelligenceEnabled: Bool { engine.store.useAppleIntelligence }

    /// The day containing `date`, spanned as History's tree spans its day
    /// rows, so a note keyed by this place is the note for that row.
    func notePlace(forDayContaining date: Date) -> HistoryPlace {
        HistoryPlace(level: .day, span: HistoryTreeBuilder.period(.day, containing: date, calendar: periodCalendar))
    }

    /// Whether the place holds the present, so its figures are still moving.
    func noteIsCurrent(_ place: HistoryPlace) -> Bool {
        place.span.holds(now())
    }

    /// What a note on screen is checked against again: the session archive's
    /// and the session metadata's revisions and the category catalogue's
    /// generation, as `evidenceRevision` has them, and the daily goal, which a
    /// day's facts and the Yesterday figures line both state and weigh the day
    /// against. A rename, correction, deletion, edited note, a session
    /// stopping, a category set not to count toward focus or a new goal moves
    /// one, and the facts may have changed with it. App use is left out on purpose: it moves every
    /// few seconds while you work, and a "Wrap up today" note just written
    /// would go back to its link. A few counters and no projection, so a view
    /// that redraws every second may take it.
    struct NoteEvidence: Hashable {
        let sessions: Int
        let metadata: Int
        let catalogue: UInt64
        let goal: TimeInterval
        /// Goal credit follows the Agent at work rule, so a note that states
        /// the goal is checked against it too.
        let agentGoalRule: AgentGoalRule
    }

    var noteEvidence: NoteEvidence {
        let revision = evidenceRevision
        return NoteEvidence(sessions: revision.sessions, metadata: revision.metadata, catalogue: revision.catalogue,
                            goal: engine.store.dailyGoal, agentGoalRule: engine.store.agentGoalRule)
    }

    /// What Yesterday's recap and its optional prose are checked against.
    /// App use is included only when it can still change yesterday: a write
    /// that started before today, or a live tail that still overlaps
    /// yesterday. Today's own tail is left out, so the rail does not rebuild
    /// the recap on every tick.
    struct YesterdayNoteEvidence: Hashable {
        let notes: NoteEvidence
        let usage: Int
        let runningName: String
        let runningWorkType: WorkType?
    }

    var yesterdayNoteEvidence: YesterdayNoteEvidence {
        YesterdayNoteEvidence(notes: noteEvidence, usage: yesterdayUsageStamp,
                              runningName: engine.state == .idle ? "" : engine.sessionName,
                              runningWorkType: engine.state == .idle ? nil : engine.activeWorkType)
    }

    /// Yesterday's app-use identity: ids and the stretch clipped to that day,
    /// including a live tail that still overlaps it. An app left in front
    /// across midnight keeps yesterday's clipped end at midnight, so the
    /// stamp does not move every second. Today's own tail is left out.
    var yesterdayUsageStamp: Int {
        let calendar = periodCalendar
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now())),
              let bounds = SessionRecord.dayBounds(yesterday, calendar: calendar),
              let usage else { return 0 }
        let usageID = ObjectIdentifier(usage)
        let overlay = tracker?.overlayRevision ?? 0
        let stamp: Int
        if let last = yesterdayStampCache, last.usageID == usageID, last.day == bounds.start,
           last.end == bounds.end, last.revision == usage.revision, last.overlay == overlay {
            stamp = last.stamp
        } else {
            guard let snapshot = effectiveUsageSnapshot else { return 0 }
            var hasher = Hasher()
            for session in snapshot.restricted(to: yesterday, calendar: calendar).sessions {
                hasher.combine(session.id)
                hasher.combine(session.bundleID)
                hasher.combine(session.appName)
                hasher.combine(max(session.start, bounds.start))
                hasher.combine(min(session.end, bounds.end))
            }
            stamp = hasher.finalize()
            yesterdayStampCache = (bounds.start, bounds.end, usageID, usage.revision, overlay, stamp)
        }
        guard let running = runningThread(), running.start < bounds.end else { return stamp }
        var key = Hasher()
        key.combine(stamp)
        for pause in running.pausedSpans ?? [] where pause.start < bounds.end {
            key.combine(pause.start)
            key.combine(min(pause.end, bounds.end))
        }
        for agent in running.agentSpans ?? [] where agent.start < bounds.end {
            key.combine(agent.start)
            key.combine(min(agent.end, bounds.end))
        }
        return key.finalize()
    }

    /// Automatic Yesterday prose uses the day's note facts, which still
    /// describe goal credit as hands-on app use. When Agent at work counts
    /// unattended agent time, that wording would be wrong, so the recap
    /// stays factual and the prose is left out.
    var yesterdayProseAllowed: Bool {
        engine.store.agentQuietPolicy != .countAsWork
    }

    /// The facts for a day, week or month; nil for a year, and for a place
    /// with no sessions. A week's or month's summary and previous-period focus
    /// come from History's index, its session totals and goal days from
    /// per-day projections; request them from History, where the index is
    /// current.
    func noteFacts(for place: HistoryPlace) -> NoteFacts? {
        switch place.level {
        case .day: return dayNoteFacts(place)
        case .week, .month: return periodNoteFacts(place)
        case .year: return nil
        }
    }

    /// "1h 30m focus · 1 session", and the goal on a second line. A day's figures come from
    /// its own projection, which is always current: History's index is
    /// refreshed only while History is open or when Ask looks something up,
    /// and the Yesterday notice shows this line over the Story. Other places
    /// read History's summary, goal left out.
    func noteFiguresLine(for place: HistoryPlace) -> String {
        guard place.level == .day else {
            let summary = historySummary(for: place)
            return NoteFacts.figuresLine(focused: summary.focused, sessions: summary.sessions, goal: 0, goalCredit: 0)
        }
        let day = storyDayProjection(on: place.start, calendar: periodCalendar)
        return noteFiguresLine(for: place, projection: day)
    }

    private func noteFiguresLine(for place: HistoryPlace, projection day: StoryDayProjection) -> String {
        NoteFacts.figuresLine(focused: day.focused, sessions: day.focusSessionCount,
                              goal: engine.store.dailyGoal, goalCredit: day.goalCredit)
    }

    // MARK: - Where a note is offered

    /// Today has a session and none is running, so "Wrap up today" can be
    /// offered.
    var wrapUpOffered: Bool {
        let sessions = storyDayProjection(on: now(), calendar: periodCalendar).focusSessions
        return !sessions.isEmpty && !sessions.contains { $0.isRunning }
    }

    /// Yesterday, when it had a session and the notice has not been closed
    /// for it. The factual recap uses this whether or not on-device AI is on.
    /// Asks the day's projection, not its facts: a day has facts exactly when
    /// it has a focus session, and the facts weigh 14 days more.
    func yesterdayNotePlace() -> HistoryPlace? {
        yesterdayOffer(includeFacts: false)?.place
    }

    /// Yesterday's recap from one day projection: the figures line, the
    /// glanceable rows, and, when asked, the facts the optional prose is
    /// written from. Nil when yesterday had no focus session or the notice
    /// was closed for that date.
    struct YesterdayOffer {
        let place: HistoryPlace
        let figures: String
        let recap: DayRecap
        let facts: NoteFacts?
        let evidence: YesterdayNoteEvidence
        let perfect: Bool
    }

    func yesterdayOffer(includeFacts: Bool) -> YesterdayOffer? {
        guard let place = yesterdayPlace(), engine.store.yesterdayNoteDismissedDay != place.start else { return nil }
        let day = storyDayProjection(on: place.start, calendar: periodCalendar)
        guard let input = dayNoteInput(place, projection: day) else { return nil }
        let prose = includeFacts && yesterdayProseAllowed
        return YesterdayOffer(place: place, figures: noteFiguresLine(for: place, projection: day),
                              recap: DayRecap(input),
                              facts: prose ? NoteFacts.day(input, calendar: periodCalendar) : nil,
                              evidence: yesterdayNoteEvidence,
                              perfect: wasPerfectDay(place))
    }

    /// Closes the Yesterday notice for the day it is showing. The caller names
    /// the day, since pressing Done after midnight finds a later yesterday.
    func dismissYesterdayNote(_ place: HistoryPlace) {
        engine.store.yesterdayNoteDismissedDay = place.start
        objectWillChange.send()
    }

    private func yesterdayPlace() -> HistoryPlace? {
        periodCalendar.date(byAdding: .day, value: -1, to: now()).map { notePlace(forDayContaining: $0) }
    }

    // MARK: - Facts

    private func dayNoteFacts(_ place: HistoryPlace) -> NoteFacts? {
        dayNoteInput(place).flatMap { NoteFacts.day($0, calendar: periodCalendar) }
    }
    /// Daily Review and the standalone recap use the same projection and comparison.
    func noteRecap(for place: HistoryPlace, projection: StoryDayProjection? = nil) -> DayRecap? {
        guard place.level == .day else { return nil }
        let current = now()
        let today = place.span.holds(current)
        guard let input = dayNoteInput(place, projection: projection, includeTypical: !today) else { return nil }
        return DayRecap(input, byNow: today ? recapByNow(current) : nil)
    }

    /// A later start counts as zero by now if the full day had focus.
    /// DailyGoal uses app-backed credit. Here both sides use Story's logged
    /// work, including exact pauses and any live stretch crossing midnight.
    private func recapByNow(_ current: Date) -> DayRecap.Comparison? {
        let calendar = periodCalendar
        let today = calendar.startOfDay(for: current)
        guard let floor = calendar.date(byAdding: .day, value: -NoteBaseline.days, to: today) else { return nil }
        let records = engine.archive.records.filter { $0.end >= floor && $0.start < current && $0.workType.countsAsFocus }
        // Skip a missing spring-forward time and use the first occurrence of a repeated time.
        let clock = calendar.dateComponents([.hour, .minute, .second], from: current)
        var samples: [TimeInterval] = []
        for offset in 1...NoteBaseline.days {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today),
                  let day = calendar.dateInterval(of: .day, for: date),
                  storyFocusedSeconds(in: day, records: records) > 0,
                  let cutoff = calendar.nextDate(after: day.start.addingTimeInterval(-1), matching: clock,
                                                 matchingPolicy: .strict, repeatedTimePolicy: .first),
                  cutoff < day.end else { continue }
            samples.append(storyFocusedSeconds(in: DateInterval(start: day.start, end: cutoff), records: records))
        }
        guard samples.count >= FocusConstants.goalMedianMinimumDays else { return nil }
        let elapsed = storyFocusedSeconds(in: DateInterval(start: today, end: current), records: records)
        return DayRecap.Comparison(focused: elapsed, typical: samples.median, days: samples.count)
    }

    private func dayNoteInput(_ place: HistoryPlace, projection: StoryDayProjection? = nil,
                              includeTypical: Bool = true) -> NoteDayInput? {
        let day = projection ?? storyDayProjection(on: place.start, calendar: periodCalendar)
        let sessions = day.focusSessions
        guard !sessions.isEmpty else { return nil }
        let typical = NoteBaseline.typical(includeTypical ? noteEarlierDays(before: place.start) : [])
        // The Story's own longest stretch: a session's span counts its pauses, its work does not.
        let longest = storyLongestFocusStretch(in: place.span)
            .map { NoteStretch(name: $0.name, start: $0.start, worked: $0.seconds) }
        return NoteDayInput(date: place.start, isCurrent: noteIsCurrent(place), sessions: sessions,
                            sessionCount: day.focusSessionCount, apps: day.apps, focused: day.focused,
                            goal: engine.store.dailyGoal, goalCredit: day.goalCredit,
                            typicalFocused: typical.focused, typicalStretch: typical.stretch,
                            typicalDays: typical.days, longestStretch: longest,
                            focusByPart: noteFocusByPart(place.span))
    }
    /// The baseline's days, the 14 whole days before `day`: each one's focus
    /// and how many focus stretches had work on it, counted as the Story
    /// counts a day's focus (each stretch's own work inside the day, the
    /// running one's too). One pass over the stretches inside the window: the
    /// facts are built for every History day row's note.
    func noteEarlierDays(before day: Date) -> [(focused: TimeInterval, stretches: Int)] {
        let calendar = periodCalendar
        var days: [(span: DateInterval, focused: TimeInterval, stretches: Int)] = []
        var end = calendar.startOfDay(for: day)
        for _ in 0..<NoteBaseline.days {
            guard let earlier = calendar.date(byAdding: .day, value: -1, to: end) else { break }
            let start = calendar.startOfDay(for: earlier)
            days.append((DateInterval(start: start, end: end), 0, 0))
            end = start
        }
        guard let first = days.last?.span.start, let last = days.first?.span.end else { return [] }
        for record in engine.archive.records
        where record.workType.countsAsFocus && record.end > first && record.start < last {
            for index in days.indices {
                let work = record.workSeconds(in: (start: days[index].span.start, end: days[index].span.end))
                if work > 0 { days[index].focused += work; days[index].stretches += 1 }
            }
        }
        return days.map { ($0.focused + storyRunningFocusSeconds(in: $0.span), $0.stretches) }
    }

    /// The day's focus by part of the day, counted as its total is: each
    /// stretch's own work inside the part, the running one's too.
    func noteFocusByPart(_ day: DateInterval) -> [NoteDayPart: TimeInterval] {
        let calendar = periodCalendar
        func clock(_ hour: Int) -> Date {
            hour >= 24 ? day.end : calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day.start) ?? day.start
        }
        let records = engine.archive.records(on: day.start).filter { $0.workType.countsAsFocus }
        var focus: [NoteDayPart: TimeInterval] = [:]
        for part in NoteDayPart.allCases {
            for hours in part.hours {
                let span = (start: clock(hours.from), end: clock(hours.to))
                guard span.end > span.start else { continue }
                let archived = records.reduce(0) { $0 + $1.workSeconds(in: span) }
                focus[part, default: 0] += archived + storyRunningFocusSeconds(in: DateInterval(start: span.start, end: span.end))
            }
        }
        return focus
    }

    private func periodNoteFacts(_ place: HistoryPlace) -> NoteFacts? {
        let calendar = periodCalendar
        let summary = historySummary(for: place)
        guard summary.sessions > 0 else { return nil }
        let goal = engine.store.dailyGoal
        let today = calendar.startOfDay(for: now())
        var worked: [String: TimeInterval] = [:]
        var weekdays: [Int: NoteWeekday] = [:]
        var goalMetDays = 0
        var cursor = calendar.startOfDay(for: place.span.start)
        while cursor < place.span.end, cursor <= today {
            let day = storyDayProjection(on: cursor, calendar: calendar)
            // Named as the Story and a day's facts name them: a blank name is its kind's.
            for session in day.focusSessions {
                worked[session.workType.sessionTitle(named: session.name), default: 0] += session.worked
            }
            if goal > 0, day.goalCredit >= goal { goalMetDays += 1 }
            if day.focused > 0 {
                let weekday = calendar.component(.weekday, from: cursor)
                let seen = weekdays[weekday]
                weekdays[weekday] = NoteWeekday(date: seen?.date ?? cursor, focused: (seen?.focused ?? 0) + day.focused,
                                                days: (seen?.days ?? 0) + 1)
            }
            cursor = HistoryTreeBuilder.dayAfter(cursor, calendar: calendar)
        }
        let totals = worked.map { (name: $0.key, worked: $0.value) }
            .sorted { $0.worked != $1.worked ? $0.worked > $1.worked : $0.name < $1.name }
        // Worth saying only when focus fell on more than one weekday.
        let busiest = weekdays.count > 1
            ? weekdays.values.max { $0.focused != $1.focused ? $0.focused < $1.focused : $0.date > $1.date } : nil
        let longest = storyLongestFocusStretch(in: place.span)
            .map { NoteStretch(name: $0.name, start: $0.start, worked: $0.seconds) }
        let current = noteIsCurrent(place)
        return NoteFacts.period(NotePeriodInput(span: place.span, level: place.level, isCurrent: current,
                                                summary: summary, sessionTotals: totals, goal: goal,
                                                goalMetDays: goalMetDays,
                                                previousFocused: previousFocused(before: place, isCurrent: current),
                                                longestStretch: longest, busiestWeekday: busiest),
                                calendar: calendar)
    }

    /// The focus of the same-level period just before, or 0 for no
    /// comparison. A period still running, or cut short by a month's edge or
    /// the start of the record, is not weighed against a whole one, nor is one
    /// whose period before began ahead of the record's first day.
    private func previousFocused(before place: HistoryPlace, isCurrent: Bool) -> TimeInterval {
        let calendar = periodCalendar
        let whole = HistoryTreeBuilder.period(place.level, containing: place.start, calendar: calendar)
        guard !isCurrent, whole == place.span,
              let dayBefore = calendar.date(byAdding: .day, value: -1, to: place.start) else { return 0 }
        let span = HistoryTreeBuilder.period(place.level, containing: dayBefore, calendar: calendar)
        guard span.start >= historyTop().firstDay else { return 0 }
        return historySummary(for: HistoryPlace(level: place.level, span: span)).focused
    }
}

private extension StoryDayProjection {
    /// The focus sessions of the day; breaks and non-focus categories left out.
    var focusSessions: [DaySession] {
        sessions.compactMap { entry -> DaySession? in
            if case .session(let session) = entry,
               session.workType.countsAsFocus, session.worked > 0 { return session }
            return nil
        }
    }
}
