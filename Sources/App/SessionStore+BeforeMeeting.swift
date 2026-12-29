import Foundation

extension SessionStore {
    /// Attaches the memory-only calendar reader once from `AppCoordinator` or a
    /// test harness. Never prompts for permission.
    func attach(calendar: CalendarAccess) {
        calendarAccess = calendar
        refreshBeforeMeeting()
    }

    /// Gathers candidate work for the before-meeting suggestion in priority
    /// order: open next steps first, then continuable threads and recent work.
    /// Additional work lists (such as parked work) can be spliced here without
    /// changing Core's fit calculation.
    func beforeMeetingCandidates(at moment: Date) -> [BeforeMeetingCandidate] {
        let index = currentContinuationIndex
        let openSteps: [(savedAt: Date, record: SessionRecord, step: SessionNextStep)] = engine.archive.records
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
            candidates.append(BeforeMeetingCandidate(
                name: thread.name,
                workType: thread.workType,
                note: nil,
                action: .continueThread(thread.threadID)
            ))
        }

        for quick in quickStarts {
            candidates.append(BeforeMeetingCandidate(
                name: quick.name,
                workType: quick.workType,
                note: nil,
                action: .startQuick
            ))
        }

        return candidates
    }

    /// Recomputes the idle Focus card and the running-session 5-minute quiet
    /// line from the in-memory calendar cache. Uses the app's existing refresh
    /// and minute tick without adding a new timer.
    func refreshBeforeMeeting(at moment: Date? = nil) {
        let moment = moment ?? now()
        guard engine.store.useCalendar, let calendarAccess else {
            publishBeforeMeeting(card: nil, sessionLine: nil)
            return
        }
        calendarAccess.refreshIfNeeded(force: false)
        guard calendarAccess.authorization.canReadEvents else {
            publishBeforeMeeting(card: nil, sessionLine: nil)
            return
        }

        let events = calendarAccess.events
        let excluded = engine.store.excludedCalendarIDs
        // Read `engine.state`, not the async-hopped published mirror `state`,
        // so synchronous `refresh()` after start/stop/break/away sees the live state.
        let mode = FocusSurfaceComposition(
            state: engine.state,
            hasPendingDecision: hasUnresolvedAwayDecision,
            isAutomatic: isAutoSession,
            isOnBreak: isOnBreak,
            canTakeBreak: canTakeBreak
        ).mode

        if mode == .idle, !isAway, !isOnBreak, !hasUnresolvedAwayDecision {
            let candidates = beforeMeetingCandidates(at: moment)
            let card = BeforeMeeting.card(
                events: events,
                candidates: candidates,
                records: engine.archive.records,
                now: moment,
                excludedCalendarIDs: excluded
            )
            publishBeforeMeeting(card: card, sessionLine: nil)
        } else if (mode == .running || mode == .paused || mode == .watching),
                  !isAway, !isOnBreak, !hasUnresolvedAwayDecision {
            let line = BeforeMeeting.sessionWarningLine(
                events: events,
                now: moment,
                excludedCalendarIDs: excluded
            )
            publishBeforeMeeting(card: nil, sessionLine: line)
        } else {
            publishBeforeMeeting(card: nil, sessionLine: nil)
        }
    }

    /// Starts the suggested work using Daybook's existing next-step, continue
    /// and quick-start paths.
    func startBeforeMeetingSuggestion(_ suggestion: BeforeMeetingSuggestion) {
        guard !hasUnresolvedAwayDecision else { return }
        let quick = QuickStart(id: suggestion.candidate.activityKey,
                               name: suggestion.candidate.name,
                               workType: suggestion.candidate.workType)
        switch suggestion.candidate.action {
        case .nextStep(let recordID, _):
            if let featured = focusNextStep, featured.source.id == recordID {
                startFromNextStep(featured)
                return
            }
            let moment = now()
            if let record = currentContinuationIndex.latestWork(recordID, now: moment) {
                let expired = ContinuationPolicy.hasExpired(end: record.end, now: moment)
                let threadID = expired ? UUID() : record.threadID
                guard replaceSession(workType: record.workType, intent: record.name, threadID: threadID) else {
                    return
                }
                refresh()
            } else {
                startQuick(quick)
            }
        case .continueThread(let threadID):
            if let thread = continuableThreads.first(where: { $0.threadID == threadID }) {
                continueThread(thread)
            } else {
                startQuick(quick)
            }
        case .startQuick:
            startQuick(quick)
        }
    }

    private func publishBeforeMeeting(card: BeforeMeetingCard?, sessionLine: String?) {
        if beforeMeetingCard != card { beforeMeetingCard = card }
        if beforeMeetingSessionLine != sessionLine { beforeMeetingSessionLine = sessionLine }
    }
}
