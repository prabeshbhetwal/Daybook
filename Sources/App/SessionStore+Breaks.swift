import SwiftUI
import AppKit
import Combine

extension SessionStore {
    // MARK: - Break reminders

    /// The plan in force at `moment`: the rhythm the weekday plans and overrides
    /// give that day (none on a No reminders day), the Eyes switch and the guard.
    func currentBreakPlan(at moment: Date) -> BreakPlan {
        let saved = engine.store
        return BreakPlan.resolve(schedule: saved.breakSchedule, eyes: saved.breakEyes,
                                 guardMinutes: saved.breakGuardEnabled ? saved.breakGuardMinutes : nil,
                                 on: moment, calendar: periodCalendar)
    }

    /// Continuous computer use, session or not: the case that hurts is grinding
    /// for hours without ever pressing Start.
    func refreshBreak() {
        let moment = now()
        let calendar = periodCalendar
        let plan = currentBreakPlan(at: moment)
        // Written before anything can return: a day with reminders off, a break
        // running, tracking off or a category asking for quiet still had a
        // rhythm ("off" is one), and the log must hold it. Days are counted in
        // the calendar read now, as the plan's are, so a zone change moves both.
        breakLog.noteRhythm(remindersEnabled ? plan.snapshot : .off, on: moment, calendar: calendar)
        // The evaluation is worked out in every state: Take a break starts at
        // the length it names (Flow's suggestion, the long break when it is
        // next) whether or not a reminder may speak. Only the code below the
        // guards acts on it.
        let kept = engine.store.breakClock
        if let savedNotice = engine.store.lastBreakNotice,
           BreakReminder.sanitizedNotice(savedNotice, now: moment) == nil {
            engine.store.lastBreakNotice = nil
        }
        let effectivePlan = effectiveBreakPlanForPomodoro(plan)
        let evaluated = effectivePlan.flatMap { activePlan in
            effectiveUsageSnapshot.map {
                BreakReminder.evaluate($0.sessions, now: moment, last: engine.store.lastBreakNotice,
                                       plan: activePlan, clock: kept, endOrdered: $0.isEndOrdered)
            }
        }
        let suggested = activePomodoroSuggestedBreakLength
            ?? recordableBreakLength(evaluated?.breakLength ?? plan.rhythm?.breakLength
                                     ?? BreakLength.standard)
        if suggestedBreakLength != suggested { suggestedBreakLength = suggested }
        // Published when this returns, whichever way, and only when changed.
        var outsideHours = false
        defer { if isOutsideWorkingHours != outsideHours { isOutsideWorkingHours = outsideHours } }
        // A break being taken is the answer to a reminder, and nothing is due
        // while one runs. When Pomodoro mutes all reminders, stay quiet too.
        guard !isOnBreak,
              effectivePlan != nil,
              let result = evaluated,
              remindersEnabled,
              remindersPausedByCategory == nil else {
            silenceBreakReminders()
            return
        }
        // Outside the working hours nothing speaks. The clocks go on counting
        // work, so a stretch begun before the window opens is due at its start.
        if let hours = engine.store.breakSchedule.workingHours,
           !hours.contains(moment, calendar: calendar) {
            outsideHours = true
            silenceBreakReminders()
            return
        }
        // `evaluate` clears an expired Later and sanitizes any future
        // floors/credits in its copy; persist every change so cleaned fields
        // never resurrect on the next tick.
        if result.clock != kept {
            engine.store.breakClock = result.clock
            if kept.snooze != nil, result.clock.snooze == nil, let tier = kept.snooze?.tier {
                breakLog.closeLater(of: BreakPromptKind.kinds(of: tier), at: moment)
            }
        }
        // After the finish line, no fresh automatic break reminder is offered.
        // An offer already pending keeps its controls until answered or gone.
        if isAfterFinishLine(at: moment) {
            if pendingBreakPrompt == nil {
                if breakCountdown != 0 { breakCountdown = 0 }
                if isBreakDue { isBreakDue = false }
                if nextBreakTier != nil { nextBreakTier = nil }
            }
            return
        }
        let nextCountdown = result.next?.seconds ?? 0
        if breakCountdown != nextCountdown { breakCountdown = nextCountdown }
        let nextTier = result.next?.tier
        if nextBreakTier != nextTier { nextBreakTier = nextTier }
        let due = result.due != nil
        if isBreakDue != due { isBreakDue = due }
        if let pending = pendingBreakPrompt, pending.tier != result.due { pendingBreakPrompt = nil }

        guard let prompt = result.prompt else { return }
        // Only a reminder that reached the screen is a reminder given: logged,
        // and written down so it is not repeated for the whole of its tier. One
        // that could not be shown (the screen out of reach, or no one listening
        // yet at launch) is asked again at the next pass.
        guard onBreakDue?(prompt) == true else { return }
        let notice = BreakNotice(tier: prompt.tier, at: moment, work: prompt.threshold)
        engine.store.lastBreakNotice = notice
        if prompt.tier > .micro { pendingBreakPrompt = prompt }
        // The evaluation has dropped a Later that no longer applies, so one
        // left on this tier is the one this showing answers.
        logShown(prompt, at: moment, returning: result.clock.snooze?.tier == prompt.tier)
        // A buttonless Eyes notice has just been delivered: advance the published
        // break line immediately instead of holding "Break due" until the next tick.
        if prompt.tier == .micro, let activePlan = effectivePlan, let snapshot = effectiveUsageSnapshot {
            let after = BreakReminder.evaluate(snapshot.sessions, now: moment, last: notice,
                                               plan: activePlan, clock: result.clock,
                                               endOrdered: snapshot.isEndOrdered)
            let afterCountdown = after.next?.seconds ?? 0
            if breakCountdown != afterCountdown { breakCountdown = afterCountdown }
            let afterTier = after.next?.tier
            if nextBreakTier != afterTier { nextBreakTier = afterTier }
            let afterDue = after.due != nil
            if isBreakDue != afterDue { isBreakDue = afterDue }
        }
    }

    /// Nothing is due, counting down or named while reminders cannot speak.
    private func silenceBreakReminders() {
        if breakCountdown != 0 { breakCountdown = 0 }
        if isBreakDue { isBreakDue = false }
        if nextBreakTier != nil { nextBreakTier = nil }
        if pendingBreakPrompt != nil { pendingBreakPrompt = nil }
    }

    /// Eyes prompts are counted by day; every other kind is listed, under the
    /// id of this showing. A prompt that returns after a Later is a new
    /// showing of the same row (`returning`).
    /// Not private so a check can hand it a prompt that no phase-1 plan raises.
    func logShown(_ prompt: BreakPrompt, at moment: Date, returning: Bool = false) {
        guard prompt.kind != .eyes else {
            breakLog.noteEyesPrompt(at: moment, calendar: periodCalendar)
            return
        }
        let overdue = max(0, prompt.worked - prompt.threshold)
        breakLog.recordShown(BreakPromptEntry(id: prompt.id, kind: prompt.kind,
                                              due: moment.addingTimeInterval(-overdue), shown: moment),
                           returning: returning)
    }

    /// Whether a card shown now would interrupt a call. Asked only when one is
    /// about to be shown, and then at most every five seconds.
    var isInCall: Bool {
        let moment = now()
        if let callCache, abs(moment.timeIntervalSince(callCache.at)) < 5 { return callCache.value }
        let value = readCall()
        callCache = (moment, value)
        return value
    }

    // Settings are written by `SettingsModel`; these are the read side the
    // surfaces still need.
    var remindersEnabled: Bool { engine.store.remindersEnabled }

    /// The running category that has asked not to be interrupted, or nil.
    var remindersPausedByCategory: WorkType? {
        guard engine.state != .idle, !engine.activeWorkType.remindsBreaks else { return nil }
        return engine.activeWorkType
    }

    /// How long an absence has to be before the app asks about it rather than
    /// quietly leaving it out.
    var breakThreshold: TimeInterval { engine.breakThreshold }

    /// And how long before it stops asking and simply ends the session.
    var longAwayCap: TimeInterval { engine.store.longAwayCap }

    /// `Look away in 3m`, or `Break due` once one is. Names the kind of break so
    /// a thirty-second look-away is not mistaken for a quarter of an hour off.
    var breakLabel: String {
        guard remindersEnabled else { return "Reminders off" }
        if let paused = remindersPausedByCategory { return "No reminders during \(paused.displayName)" }
        if isOutsideWorkingHours { return "Outside working hours" }
        if isBreakDue { return callCache?.value == true ? "Break due after your call" : "Break due" }
        guard let tier = nextBreakTier else { return "No break due" }
        return "\(tier.shortLabel) in \(BreakCountdown.until(remaining: breakCountdown))"
    }
}
