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
        guard engine.store.finishLineSettledDay != today else { return false }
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
    /// focus stretch), matching Day Review's own focus accounting without
    /// scanning earlier days.
    func finishLineFocusedSeconds(at moment: Date) -> TimeInterval {
        let calendar = periodCalendar
        guard let bounds = calendar.dateInterval(of: .day, for: moment) else { return 0 }
        var total = engine.archive.records
            .filter { $0.countsAsFocus && $0.end > bounds.start && $0.start < bounds.end }
            .reduce(0.0) { $0 + $1.workSeconds(in: (bounds.start, bounds.end)) }
        if let live = runningThread(), engine.activeCountsAsFocus, moment > live.start {
            total += live.workSeconds(in: (bounds.start, bounds.end), now: moment)
        }
        return total
    }

    /// Pure delivery decision for the coordinator's earned-moments gate.
    func finishLineMomentDecision(at moment: Date,
                                  isSessionActive: Bool,
                                  isInCall: Bool,
                                  hasBreakHUD: Bool,
                                  hasHUD: Bool,
                                  isAbsent: Bool) -> FinishLine.MomentDecision {
        let calendar = periodCalendar
        let input = FinishLine.MomentInput(
            finishMinute: engine.store.finishLineMinute,
            now: moment,
            calendar: calendar,
            finishedEarlyDay: engine.store.finishLineEarlyDay,
            settledDay: engine.store.finishLineSettledDay,
            focusedToday: finishLineFocusedSeconds(at: moment),
            rewardsEnabled: engine.store.rewardsEnabled,
            isSessionActive: isSessionActive,
            isInCall: isInCall,
            isOnBreak: isOnBreak,
            hasBreakDecision: pendingBreakPrompt != nil || hasBreakHUD,
            isAbsent: isAbsent,
            hasHUD: hasHUD)
        return FinishLine.evaluateMoment(input)
    }

    /// Marks today's finish-line moment as settled so it is never shown twice
    /// on the same local day (including across relaunches or time edits).
    func settleFinishLineMoment(on moment: Date) {
        engine.store.finishLineSettledDay = CalendarDay(moment, calendar: periodCalendar)
        updateTicker()
    }

    /// Copy and target day for the calm "That's the day" HUD, built directly
    /// from the existing Day Review reading.
    func finishLineMomentContent(at moment: Date) -> (title: String, detail: String, day: Date)? {
        let calendar = periodCalendar
        let day = calendar.startOfDay(for: moment)
        let rhythm = dayReviewRhythm(on: day, readsApps: false)
        guard rhythm.actual.focused > 0 else { return nil }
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

    /// Saves or clears "First thing tomorrow" for the day following `day`.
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
            return .saved
        }
        guard let cleaned = FinishLine.cleanedIntention(raw) else {
            return .failed("First thing tomorrow can be at most \(FinishLine.intentionCharacterLimit) characters.")
        }
        engine.store.firstThingTomorrow = TomorrowIntention(text: cleaned, forDay: target, dismissed: false)
        objectWillChange.send()
        return .saved
    }

    /// The morning reminder active right now, or nil once started, dismissed,
    /// focused, past the finish line, or on any other day.
    var morningIntention: TomorrowIntention? {
        let moment = now()
        return FinishLine.activeMorningIntention(
            engine.store.firstThingTomorrow,
            at: moment,
            calendar: periodCalendar,
            focusedToday: finishLineFocusedSeconds(at: moment),
            isSessionActive: engine.state != .idle || isOnBreak,
            isAfterFinishLine: isAfterFinishLine(at: moment),
            hasPendingDecision: hasUnresolvedAwayDecision)
    }

    /// Starts a focus session with the morning reminder's name and consumes it
    /// so it does not show again.
    @discardableResult
    func startMorningIntention() -> Bool {
        guard let intention = morningIntention else { return false }
        guard start(intent: intention.text, workType: workType) else { return false }
        var consumed = intention
        consumed.dismissed = true
        engine.store.firstThingTomorrow = consumed
        objectWillChange.send()
        return true
    }

    /// Dismisses the morning reminder so it will not reappear today.
    func dismissMorningIntention() {
        guard var intention = engine.store.firstThingTomorrow, !intention.dismissed else { return }
        intention.dismissed = true
        engine.store.firstThingTomorrow = intention
        objectWillChange.send()
    }
}
