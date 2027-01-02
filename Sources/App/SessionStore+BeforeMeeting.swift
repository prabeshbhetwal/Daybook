import Foundation

extension SessionStore {
    /// Attaches the memory-only calendar reader once from `AppCoordinator` or a
    /// test harness. Never prompts for permission.
    func attach(calendar: CalendarAccess) {
        calendarAccess = calendar
        refreshBeforeMeeting()
        updateTicker()
    }

    /// True while calendar reading is on, granted and a qualifying meeting is
    /// near enough that Focus needs the existing ticker to show,
    /// count down and clear the card on time even with app recording off.
    var needsBeforeMeetingTicker: Bool {
        guard engine.store.useCalendar,
              let calendarAccess,
              calendarAccess.authorization.canReadEvents else {
            return false
        }
        if beforeMeetingCard != nil || beforeMeetingSessionLine != nil || beforeMeetingMenuMinutes != nil
            || calendarGlance?.underWay != nil {
            return true
        }
        return BeforeMeeting.hasNearbyEvent(
            in: calendarAccess.events,
            now: now(),
            excludedCalendarIDs: engine.store.excludedCalendarIDs,
            horizon: CalendarAccess.fetchHorizon
        )
    }

    /// True when the clock has crossed a meeting start, 3-hour entry, 10-minute
    /// suggestion threshold, or a minute of the session line or the menu bar's
    /// countdown since the last before-meeting evaluation.
    func beforeMeetingCrossedBoundary(at moment: Date) -> Bool {
        guard engine.store.useCalendar,
              let calendarAccess,
              calendarAccess.authorization.canReadEvents else {
            return beforeMeetingCard != nil || beforeMeetingSessionLine != nil || beforeMeetingMenuMinutes != nil
                || calendarGlance != nil
        }
        let events = calendarAccess.events
        let excluded = engine.store.excludedCalendarIDs
        if BeforeMeeting.menuBarMinutes(events: events, now: moment, excludedCalendarIDs: excluded)
            != beforeMeetingMenuMinutes { return true }
        if let glance = calendarGlance,
           CalendarPlan.underWay(in: glance.meetings, at: moment) != glance.underWay { return true }
        let mode = currentBeforeMeetingMode
        if mode == .idle, !isAway, !isOnBreak, !hasUnresolvedAwayDecision {
            let liveMeeting = BeforeMeeting.nextMeeting(
                from: events, now: moment, excludedCalendarIDs: excluded
            )
            if liveMeeting != beforeMeetingCard?.meeting { return true }
            if let card = beforeMeetingCard {
                let liveGap = card.meeting.start.timeIntervalSince(moment)
                let wasSuggestable = card.gap >= BeforeMeeting.minimumGapForSuggestion
                let isSuggestable = liveGap >= BeforeMeeting.minimumGapForSuggestion
                if wasSuggestable != isSuggestable { return true }
            }
            return false
        }
        if (mode == .running || mode == .paused || mode == .watching),
           !isAway, !isOnBreak, !hasUnresolvedAwayDecision {
            let liveLine = BeforeMeeting.sessionWarningLine(
                events: events, now: moment, excludedCalendarIDs: excluded
            )
            return liveLine != beforeMeetingSessionLine
        }
        return beforeMeetingCard != nil || beforeMeetingSessionLine != nil
    }

    /// Gathers candidate open work for the before-meeting suggestion in priority
    /// order: open next steps first, parked work among them, then continuable
    /// threads. Finished work is never offered, nor is work whose "Where were
    /// you?" field is open: it was put down a moment ago. Past the finish line
    /// nothing is: the day is over, so the card keeps only the time until the
    /// meeting. Nor is anything during a meeting, when that time is not free.
    func beforeMeetingCandidates(at moment: Date) -> [BeforeMeetingCandidate] {
        guard !isAfterFinishLine(at: moment),
              !BeforeMeeting.isInMeeting(calendarAccess?.events ?? [], now: moment,
                                         excludedCalendarIDs: engine.store.excludedCalendarIDs) else { return [] }
        let index = currentContinuationIndex
        let openSteps: [(savedAt: Date, record: SessionRecord, step: SessionNextStep)] = index.latestByActivity.values
            .compactMap { record in
                guard let step = sessionMetadata(for: record.id)?.nextStep,
                      !step.dismissed,
                      step.completedAt == nil,
                      index.latestWork(record.id, now: moment) != nil else { return nil }
                return (savedAt: step.savedAt, record: record, step: step)
            }
            .sorted { lhs, rhs in
                if lhs.savedAt != rhs.savedAt { return lhs.savedAt > rhs.savedAt }
                return lhs.record.id.uuidString > rhs.record.id.uuidString
            }

        var candidates: [BeforeMeetingCandidate] = openSteps.map { entry in
            let continues = !ContinuationPolicy.hasExpired(end: entry.record.end, now: moment)
            return BeforeMeetingCandidate(
                name: entry.record.name,
                workType: entry.record.workType,
                note: entry.step.text,
                action: .nextStep(recordID: entry.record.id, continuesThread: continues)
            )
        }

        for thread in continuableThreads {
            // Finishing or dismissing its next step takes the work off offer;
            // it must not come back as something to continue.
            if let latest = index.latestByThread[thread.threadID],
               let step = sessionMetadata(for: latest.id)?.nextStep,
               step.dismissed || step.completedAt != nil { continue }
            candidates.append(BeforeMeetingCandidate(
                name: thread.name,
                workType: thread.workType,
                note: nil,
                action: .continueThread(thread.threadID)
            ))
        }

        if let parking = parkDraft?.recordID,
           let record = engine.archive.records.first(where: { $0.id == parking }) {
            let key = ContinuationPolicy.activityKey(name: record.name, workType: record.workType)
            candidates.removeAll { $0.activityKey == key }
        }
        return candidates
    }

    /// Called by `CalendarAccess.onUpdated` so Focus and the ticker react
    /// immediately when calendar events arrive, change or clear.
    func handleCalendarUpdate() {
        keepTurnedOffCalendarsOff()
        refreshBeforeMeeting()
        updateTicker()
    }

    /// A full sync can give a calendar a new identifier, and a turned-off one
    /// would come back on.
    private func keepTurnedOffCalendarsOff() {
        guard engine.store.useCalendar, let calendarAccess else {
            calendarExclusionMemory.forget()
            return
        }
        let excluded = engine.store.excludedCalendarIDs
        let replaced = calendarExclusionMemory.replacements(in: calendarAccess.calendars, excluded: excluded)
        if !replaced.isEmpty { engine.store.excludedCalendarIDs = excluded.union(replaced) }
    }

    /// Recomputes the idle Focus card, the session's quiet line and the menu
    /// bar's countdown from the in-memory calendar cache. Checks that a qualifying meeting
    /// exists before touching candidates or the archive, and reuses cached
    /// typical-session lengths across minute ticks.
    func refreshBeforeMeeting(at moment: Date? = nil) {
        let moment = moment ?? now()
        guard engine.store.useCalendar, let calendarAccess else {
            publishBeforeMeeting(card: nil, sessionLine: nil)
            publishCalendarGlance(nil)
            return
        }
        calendarAccess.refreshIfNeeded(force: false)
        guard calendarAccess.authorization.canReadEvents else {
            publishBeforeMeeting(card: nil, sessionLine: nil)
            publishCalendarGlance(nil)
            return
        }

        let events = calendarAccess.events
        let excluded = engine.store.excludedCalendarIDs
        let tomorrow = periodCalendar.date(byAdding: .day, value: 1, to: moment)
        publishCalendarGlance(CalendarPlan.glance(
            events: events, excludedCalendarIDs: excluded, now: moment,
            finishLine: isAfterFinishLine(at: moment) ? nil : finishLineDate(on: moment),
            tomorrowFinishLine: tomorrow.flatMap { finishLineDate(on: $0) },
            calendar: periodCalendar))
        let mode = currentBeforeMeetingMode
        // Whatever is going on, a break and Step Away included: those are when
        // a meeting is easiest to miss.
        let minutes = BeforeMeeting.menuBarMinutes(events: events, now: moment, excludedCalendarIDs: excluded)

        if mode == .idle, !isAway, !isOnBreak, !hasUnresolvedAwayDecision {
            // Check for a qualifying meeting BEFORE touching candidates or history.
            guard let meeting = BeforeMeeting.nextMeeting(
                from: events, now: moment, excludedCalendarIDs: excluded
            ) else {
                publishBeforeMeeting(card: nil, sessionLine: nil)
                return
            }
            let gap = meeting.start.timeIntervalSince(moment)
            guard gap > 0 else {
                publishBeforeMeeting(card: nil, sessionLine: nil)
                return
            }
            let suggestion: BeforeMeetingSuggestion?
            if gap >= BeforeMeeting.minimumGapForSuggestion {
                let candidates = beforeMeetingCandidates(at: moment)
                if candidates.isEmpty {
                    suggestion = nil
                } else {
                    let history = beforeMeetingTypicalHistory(at: moment)
                    suggestion = BeforeMeeting.chooseSuggestion(
                        gap: gap,
                        candidates: candidates,
                        history: history,
                        now: moment
                    )
                }
            } else {
                suggestion = nil
            }
            let card = BeforeMeeting.card(meeting: meeting, gap: gap, suggestion: suggestion)
            publishBeforeMeeting(card: card, sessionLine: nil, menuMinutes: minutes)
        } else if (mode == .running || mode == .paused || mode == .watching),
                  !isAway, !isOnBreak, !hasUnresolvedAwayDecision {
            let line = BeforeMeeting.sessionWarningLine(
                events: events,
                now: moment,
                excludedCalendarIDs: excluded
            )
            publishBeforeMeeting(card: nil, sessionLine: line, menuMinutes: minutes)
        } else {
            publishBeforeMeeting(card: nil, sessionLine: nil, menuMinutes: minutes)
        }
    }

    /// Starts the suggested work using Daybook's existing next-step and continue
    /// paths. Rechecks at click time that Focus is still idle, calendar is on and
    /// granted, the same work is still open, and it still fits the remaining gap;
    /// otherwise refreshes the card and does nothing. Never replaces a running session.
    func startBeforeMeetingSuggestion(_ suggestion: BeforeMeetingSuggestion) {
        let moment = now()
        guard engine.state == .idle,
              !isAway, !isOnBreak, !hasUnresolvedAwayDecision,
              engine.store.useCalendar,
              let calendarAccess,
              calendarAccess.authorization.canReadEvents else {
            refreshBeforeMeeting(at: moment)
            return
        }
        guard let meeting = BeforeMeeting.nextMeeting(
            from: calendarAccess.events,
            now: moment,
            excludedCalendarIDs: engine.store.excludedCalendarIDs
        ) else {
            refreshBeforeMeeting(at: moment)
            return
        }
        let gap = meeting.start.timeIntervalSince(moment)
        guard gap >= BeforeMeeting.minimumGapForSuggestion else {
            refreshBeforeMeeting(at: moment)
            return
        }

        let liveCandidates = beforeMeetingCandidates(at: moment)
        guard let liveCandidate = liveCandidates.first(where: { candidate in
            candidate.activityKey == suggestion.candidate.activityKey
                && Self.matchesCandidateAction(candidate.action, expected: suggestion.candidate.action)
        }) else {
            refreshBeforeMeeting(at: moment)
            return
        }

        let history = beforeMeetingTypicalHistory(at: moment)
        guard let typical = history.typical(forActivityKey: liveCandidate.activityKey, now: moment),
              typical.duration > 0,
              typical.duration <= gap else {
            refreshBeforeMeeting(at: moment)
            return
        }

        switch liveCandidate.action {
        case .nextStep(let recordID, let continuesThread):
            if let featured = focusNextStep, featured.source.id == recordID {
                startFromNextStep(featured)
                return
            }
            guard let record = currentContinuationIndex.latestWork(recordID, now: moment) else {
                refreshBeforeMeeting(at: moment)
                return
            }
            let threadID = continuesThread ? record.threadID : UUID()
            guard replaceSession(workType: record.workType, intent: record.name, threadID: threadID) else {
                refreshBeforeMeeting(at: moment)
                return
            }
            refresh()
        case .continueThread(let threadID):
            guard let thread = continuableThreads.first(where: { $0.threadID == threadID }) else {
                refreshBeforeMeeting(at: moment)
                return
            }
            continueThread(thread)
        }
    }

    private static func matchesCandidateAction(_ live: BeforeMeetingCandidate.Action,
                                               expected: BeforeMeetingCandidate.Action) -> Bool {
        switch (live, expected) {
        case (.nextStep(let liveID, _), .nextStep(let expectedID, _)):
            return liveID == expectedID
        case (.continueThread(let liveThread), .continueThread(let expectedThread)):
            return liveThread == expectedThread
        default:
            return false
        }
    }

    private var currentBeforeMeetingMode: FocusSurfaceMode {
        // Read `engine.state`, not the async-hopped published mirror `state`,
        // so synchronous `refresh()` after start/stop/break/away sees the live state.
        FocusSurfaceComposition(
            state: engine.state,
            hasPendingDecision: hasUnresolvedAwayDecision,
            isAutomatic: isAutoSession,
            isOnBreak: isOnBreak,
            canTakeBreak: canTakeBreak
        ).mode
    }

    private func beforeMeetingTypicalHistory(at moment: Date) -> BeforeMeeting.TypicalHistory {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: moment)
        let revision = engine.archive.revision
        let catalogue = WorkTypeCatalog.shared.generation
        let timeZone = calendar.timeZone.identifier
        if let cached = beforeMeetingHistoryCache,
           cached.revision == revision,
           cached.catalogue == catalogue,
           cached.day == day,
           cached.timeZone == timeZone {
            return cached.history
        }
        let history = BeforeMeeting.TypicalHistory(
            records: engine.archive.records,
            referenceDay: day,
            calendar: calendar
        )
        beforeMeetingHistoryCache = (revision, catalogue, day, timeZone, history)
        beforeMeetingHistoryBuildCount &+= 1
        return history
    }

    private func publishCalendarGlance(_ glance: CalendarGlance?) {
        if calendarGlance != glance { calendarGlance = glance }
    }

    private func publishBeforeMeeting(card: BeforeMeetingCard?, sessionLine: String?, menuMinutes: Int? = nil) {
        if beforeMeetingMenuMinutes != menuMinutes { beforeMeetingMenuMinutes = menuMinutes }
        if beforeMeetingCard != card { beforeMeetingCard = card }
        if beforeMeetingSessionLine != sessionLine { beforeMeetingSessionLine = sessionLine }
    }
}
