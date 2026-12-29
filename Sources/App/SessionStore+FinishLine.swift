import Foundation

extension SessionStore {
    /// Minute of the local day when the finish line sits, or nil when off.
    var finishLineMinute: Int? { engine.store.finishLineMinute }

    /// The exact local wall-clock instant of the finish line on `day`, or nil
    /// when the setting is off.
    func finishLineDate(on day: Date) -> Date? {
        guard let minute = engine.store.finishLineMinute else { return nil }
        return FinishLine.finishDate(for: minute, on: day, calendar: periodCalendar)
    }

    /// Whether today's finish line has been crossed at `moment`.
    func isAfterFinishLine(at moment: Date) -> Bool {
        FinishLine.isCrossed(finishMinute: engine.store.finishLineMinute,
                             at: moment,
                             calendar: periodCalendar,
                             finishedEarlyDay: engine.store.finishLineEarlyDay)
    }

    /// Whether today's finish line has been crossed right now.
    var isAfterFinishLine: Bool { isAfterFinishLine(at: now()) }

    /// Whether the user can choose Finish Day earlier today.
    var canFinishDayEarly: Bool {
        FinishLine.canFinishEarly(finishMinute: engine.store.finishLineMinute,
                                  at: now(),
                                  calendar: periodCalendar,
                                  finishedEarlyDay: engine.store.finishLineEarlyDay)
    }

    /// True while Finish line is on and today's moment has not yet been
    /// settled, so the 1 Hz ticker stays alive even when app recording is off.
    var awaitsFinishLineMoment: Bool {
        guard engine.store.finishLineMinute != nil else { return false }
        let moment = now()
        let today = CalendarDay(moment, calendar: periodCalendar)
        guard !engine.store.finishLineSettledDays.contains(today) else { return false }
        if engine.store.finishLineEarlyDay == today { return true }
        return finishLineFocusedSeconds(at: moment) > 0
    }

    /// Marks today's workday finished earlier than the scheduled finish time.
    /// Does not interrupt a running session, break, or away question; the calm
    /// moment waits until they end.
    func finishDayEarly() {
        let moment = now()
        guard FinishLine.canFinishEarly(finishMinute: engine.store.finishLineMinute,
                                        at: moment,
                                        calendar: periodCalendar,
                                        finishedEarlyDay: engine.store.finishLineEarlyDay) else { return }
        engine.store.finishLineEarlyDay = CalendarDay(moment, calendar: periodCalendar)
        refresh()
        onRewardHeartbeat?()
    }

    /// Today's recorded focus seconds in `periodCalendar` (including any live
    /// focus stretch), using the day-scoped archive query.
    func finishLineFocusedSeconds(at moment: Date) -> TimeInterval {
        let calendar = periodCalendar
        guard let bounds = calendar.dateInterval(of: .day, for: moment) else { return 0 }
        var total = engine.archive.records(on: moment)
            .filter { $0.countsAsFocus }
            .reduce(0.0) { $0 + $1.workSeconds(in: (bounds.start, bounds.end)) }
        if let live = runningThread(), engine.activeCountsAsFocus, moment > live.start {
            total += live.workSeconds(in: (bounds.start, bounds.end), now: moment)
        }
        return total
    }

    /// True only while `pendingBreakPrompt` still awaits a live answer in the
    /// break log; a prompt that already timed out (`.unanswered`) does not keep
    /// blocking the finish-line moment all evening.
    var hasActiveBreakPrompt: Bool {
        guard let prompt = pendingBreakPrompt else { return false }
        guard let entry = breakLog.prompts.first(where: { $0.id == prompt.id }) else { return false }
        return entry.outcome == nil
    }

    /// Pure delivery decision for the coordinator's earned-moments gate.
    /// Returns early before reading any focus when the setting is off, not yet
    /// crossed, or already settled.
    func finishLineMomentDecision(at moment: Date,
                                  isSessionActive: Bool,
                                  isInCall: Bool,
                                  hasBreakHUD: Bool,
                                  hasHUD: Bool,
                                  isAbsent: Bool) -> FinishLine.MomentDecision {
        guard let finishMinute = engine.store.finishLineMinute else { return .none }
        let calendar = periodCalendar
        let earlyDay = engine.store.finishLineEarlyDay
        guard FinishLine.isCrossed(finishMinute: finishMinute,
                                   at: moment,
                                   calendar: calendar,
                                   finishedEarlyDay: earlyDay) else {
            return .none
        }
        let today = CalendarDay(moment, calendar: calendar)
        let settledDays = engine.store.finishLineSettledDays
        guard !settledDays.contains(today) else { return .none }
        let focused = earlyDay == today ? 0 : finishLineFocusedSeconds(at: moment)
        let input = FinishLine.MomentInput(
            finishMinute: finishMinute,
            now: moment,
            calendar: calendar,
            finishedEarlyDay: earlyDay,
            settledDays: settledDays,
            focusedToday: focused,
            isSessionActive: isSessionActive,
            isInCall: isInCall,
            isOnBreak: isOnBreak,
            hasBreakDecision: hasBreakHUD || hasActiveBreakPrompt,
            isAbsent: isAbsent,
            hasHUD: hasHUD)
        return FinishLine.evaluateMoment(input)
    }

    /// Marks today's finish-line moment as settled in the exact settled-dates
    /// list, keeping the most recent 14 dates in settled order.
    func settleFinishLineMoment(on moment: Date) {
        let today = CalendarDay(moment, calendar: periodCalendar)
        engine.store.finishLineSettledDays = FinishLine.recordingSettledDay(
            today, in: engine.store.finishLineSettledDays)
        updateTicker()
    }

    /// Copy and target day for the calm "That's the day" HUD, built directly
    /// from the existing Day Review reading. Choosing Finish Day with no focus
    /// still answers with neutral wording and no invented figures.
    func finishLineMomentContent(at moment: Date) -> (title: String, detail: String, day: Date)? {
        let calendar = periodCalendar
        let day = calendar.startOfDay(for: moment)
        let today = CalendarDay(moment, calendar: calendar)
        let finishedEarlyToday = engine.store.finishLineEarlyDay == today
        let rhythm = dayReviewRhythm(on: day, readsApps: false)
        if rhythm.actual.focused <= 0 {
            guard finishedEarlyToday else { return nil }
            return (title: "That's the day",
                    detail: FinishLine.momentDetail(focused: 0, highlight: ""),
                    day: day)
        }
        let highlight = dayReviewHeadline(rhythm, on: day)
        return (title: "That's the day",
                detail: FinishLine.momentDetail(focused: rhythm.actual.focused, highlight: highlight),
                day: day)
    }

    // MARK: - First thing tomorrow

    /// Saved "First thing tomorrow" text for the day following `day`, if any.
    func tomorrowIntentionText(from day: Date) -> String? {
        guard let target = FinishLine.nextDay(after: day, calendar: periodCalendar),
              let saved = engine.store.firstThingTomorrow,
              saved.forDay == target, !saved.dismissed else { return nil }
        return saved.text
    }

    /// Whether Day Review should show the "First thing tomorrow" field for
    /// `reviewedDay`, keeping it across midnight once the line passes and
    /// hiding it immediately when Finish line is off.
    func showsTomorrowIntention(for reviewedDay: Date, openedOnCurrentDay: Bool) -> Bool {
        FinishLine.showsTomorrowField(
            reviewedDay: reviewedDay,
            openedOnCurrentDay: openedOnCurrentDay,
            finishMinute: engine.store.finishLineMinute,
            at: now(),
            calendar: periodCalendar,
            finishedEarlyDay: engine.store.finishLineEarlyDay)
    }

    /// Saves or clears "First thing tomorrow" for the day following `day`,
    /// discarding any older unsaved drafts for the same or earlier target days.
    @discardableResult
    func saveTomorrowIntention(_ raw: String, from day: Date) -> SessionMetadataWriteResult {
        guard let target = FinishLine.nextDay(after: day, calendar: periodCalendar) else {
            return .failed("Could not work out tomorrow's date.")
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if engine.store.firstThingTomorrow?.forDay == target {
                engine.store.firstThingTomorrow = nil
                objectWillChange.send()
            }
            inlineDrafts.clearTomorrowIntentionDrafts(through: target, savedForTarget: "", calendar: periodCalendar)
            return .saved
        }
        guard let cleaned = FinishLine.cleanedIntention(raw) else {
            return .failed("First thing tomorrow can be at most \(FinishLine.intentionCharacterLimit) characters.")
        }
        engine.store.firstThingTomorrow = TomorrowIntention(text: cleaned, forDay: target, dismissed: false)
        inlineDrafts.clearTomorrowIntentionDrafts(through: target, savedForTarget: cleaned, calendar: periodCalendar)
        objectWillChange.send()
        return .saved
    }

    /// Validated save shared by Day Review's Save and Finish buttons.
    /// Returns `true` when unchanged or saved, `false` (leaving `draft.error`
    /// set and the sheet open) when validation fails.
    @discardableResult
    func commitTomorrowIntentionDraft(_ draft: TomorrowIntentionDraft,
                                      saved: String? = nil) -> Bool {
        let currentSaved = saved ?? (tomorrowIntentionText(from: draft.reviewedDay) ?? "")
        // Only an edit is saved. A reminder started or dismissed while the review
        // was open reads as no saved text, and must not come back.
        guard draft.isDirty, draft.trimmedText != currentSaved else {
            draft.error = ""
            return true
        }
        let cleaned = draft.trimmedText
        switch saveTomorrowIntention(draft.text, from: draft.reviewedDay) {
        case .saved:
            draft.markSaved(cleaned)
            return true
        case .failed(let message):
            draft.error = message
            draft.savedNotice = false
            return false
        }
    }

    /// The morning reminder active right now, or nil when Finish line is off,
    /// absent, dismissed, past 7 days, while a session is running, after
    /// today's finish line, or while an away question waits.
    var morningIntention: TomorrowIntention? {
        guard engine.store.finishLineMinute != nil,
              let saved = engine.store.firstThingTomorrow,
              !saved.dismissed else { return nil }
        let moment = now()
        return FinishLine.activeMorningIntention(
            saved,
            finishLineEnabled: true,
            at: moment,
            calendar: periodCalendar,
            isSessionActive: engine.state != .idle,
            isAfterFinishLine: isAfterFinishLine(at: moment),
            hasPendingDecision: hasUnresolvedAwayDecision)
    }

    /// Starts a focus session with the morning reminder's name and consumes it
    /// so it does not show again. If Start fails, keeps the reminder and shows
    /// the app's usual error message.
    @discardableResult
    func startMorningIntention() -> Bool {
        guard let intention = morningIntention else { return false }
        guard start(intent: intention.text, workType: workType) else {
            if correctionError == nil {
                publishCorrectionError(engine.awayDecisionError
                    ?? (hasUnresolvedAwayDecision
                        ? "Answer the away question first."
                        : "Couldn't start that session. Your reminder was kept."))
            }
            return false
        }
        var consumed = intention
        consumed.dismissed = true
        engine.store.firstThingTomorrow = consumed
        objectWillChange.send()
        return true
    }

    /// Dismisses the morning reminder so it will not reappear.
    func dismissMorningIntention() {
        guard var intention = engine.store.firstThingTomorrow, !intention.dismissed else { return }
        intention.dismissed = true
        engine.store.firstThingTomorrow = intention
        objectWillChange.send()
    }
}
