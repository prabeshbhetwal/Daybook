import AppKit

/// What the coordinator decides about a break reminder, apart from the
/// panels, so each decision is checked without a screen.
extension AppCoordinator {
    /// Shows a due reminder and says whether it was shown. The eyes reminder
    /// uses the card that may be offering Undo for an automatic session, so it
    /// is refused while that is up: the store then asks again on a later pass,
    /// and only if the reminder is still due.
    @MainActor static func deliverBreakReminder(_ prompt: BreakPrompt, reachesScreen: Bool,
                                                hud: RewardHUD, show: () -> Void) -> Bool {
        guard reachesScreen,
              !(prompt.tier == .micro && (hud.offersUndo || hud.showsFinishLine)) else { return false }
        show()
        return true
    }

    /// Whether the screen is open and the person is present to see a break-over
    /// prompt: the three states of the machine, and the store's own word on
    /// whether they are away, in a call, or have yet to show they are back
    /// after a wake. A calendar meeting under way does not hold back the end
    /// of a break already running.
    static func breakOverReachesScreen(store: SessionStore,
                                       screenLocked: Bool,
                                       displayAsleep: Bool,
                                       machineSleeping: Bool) -> Bool {
        let absent: Bool
        switch store.engine.state {
        case .paused(.away), .paused(.idle), .paused(.systemSleep): absent = true
        default: absent = store.isAway
        }
        return breakReminderReachesScreen(screenLocked: screenLocked, displayAsleep: displayAsleep,
                                          machineSleeping: machineSleeping, away: absent,
                                          awaitingPresence: store.isAwaitingPresence)
            && !store.isInCall
    }

    /// Whether a reminder shown now would be seen by the person: the three
    /// states of the machine, and the store's own word on whether they are
    /// away, in a call, in a calendar meeting, or have yet to show they are
    /// back after a wake.
    static func breakReminderReachesScreen(store: SessionStore,
                                           screenLocked: Bool,
                                           displayAsleep: Bool,
                                           machineSleeping: Bool) -> Bool {
        breakOverReachesScreen(store: store, screenLocked: screenLocked,
                               displayAsleep: displayAsleep, machineSleeping: machineSleeping)
            && store.calendarGlance?.underWay == nil
    }

    /// The HUD for a reminder that answers with buttons (every tier but
    /// Eyes). Start is on it only where the store would begin a break, and
    /// VoiceOver is told of the menu bar's Take a break only then. A reminder
    /// left with no button at all is shown without a row, and going away
    /// unanswered is what the log records.
    static func breakReminderContent(_ prompt: BreakPrompt, store: SessionStore,
                                     answer: @escaping (BreakHUDAction) -> Void) -> BreakHUDContent {
        let canStart = store.canTakeBreak
        let copy = BreakHUDCopy.reminder(prompt, canStart: canStart)
        let buttons = copy.buttons.enumerated().map { index, choice in
            BreakHUDButton(title: choice.title, isPrimary: index == 0) { answer(choice.action) }
        }
        return BreakHUDContent(
            title: copy.title, detail: copy.detail, symbolName: prompt.tier.symbolName,
            buttons: buttons, duration: FocusConstants.breakHUDSeconds,
            onTimeout: { [weak store] in store?.breakPromptUnanswered(prompt) },
            mentionsMenuBar: canStart)
    }

    /// The HUD for a completed Pomodoro work block when auto-start breaks is off.
    static func pomodoroWorkDoneContent(_ pomo: ActivePomodoro,
                                        store: SessionStore,
                                        onDismiss: @escaping () -> Void = {}) -> BreakHUDContent {
        let breakMinutes = PomodoroConfig.wholeMinutes(pomo.nextBreakLength)
        let minuteWord = breakMinutes == 1 ? "1 minute" : "\(breakMinutes) minutes"
        let title: String
        if pomo.isNextBreakLong, let every = pomo.config.longBreakEvery {
            title = "\(every) rounds done — take \(minuteWord)"
        } else {
            title = "Pomodoro complete — take \(minuteWord)"
        }
        let workMinutes = PomodoroConfig.wholeMinutes(pomo.targetDuration)
        let detail = "\(pomo.roundBadge) · \(workMinutes)m focused."
        let canStart = store.canTakeBreak
        var buttons: [BreakHUDButton] = []
        if canStart {
            buttons.append(BreakHUDButton(title: "Start Break", isPrimary: true) { [weak store] in
                onDismiss()
                store?.startPomodoroBreak()
            })
        }
        buttons.append(BreakHUDButton(title: "+5 min", isPrimary: !canStart) { [weak store] in
            onDismiss()
            store?.extendPomodoro()
        })
        if pomo.config.cycleMode == .repeating {
            buttons.append(BreakHUDButton(title: "Skip Break", isPrimary: false) { [weak store] in
                onDismiss()
                store?.skipPomodoroBreak()
            })
        }
        buttons.append(BreakHUDButton(title: "End Pomodoro", isPrimary: false) { [weak store] in
            onDismiss()
            store?.stopPomodoro()
        })
        return BreakHUDContent(
            title: title,
            detail: detail,
            symbolName: "timer",
            buttons: buttons,
            duration: FocusConstants.breakHUDSeconds,
            onTimeout: onDismiss,
            mentionsMenuBar: canStart)
    }
}
