import Foundation

/// Per-page "Restore Defaults…" support for Settings, mirroring Tessera's
/// clean per-page reset footer without touching user history, custom categories,
/// saved rules, login items, or external AI tool configs.
extension SettingsModel {
    func restoreDefaults(for sections: [SettingsSection]) {
        for section in sections {
            restoreDefaults(for: section)
        }
    }

    func restoreDefaults(for section: SettingsSection) {
        switch section {
        case .general:
            showsMenuBarIcon = true
            menuBarShowsTime = true
            dockIconMode = .whileWindowOpen
            skippedConfirmations = []

        case .keyboard:
            setGlobalShortcut(.standard)
            resetAllAppShortcuts()

        case .haptics:
            hapticsEnabled = true
            hapticStrength = HapticProfile.standard.strength
            hapticStyle = HapticProfile.standard.style
            hapticDuration = HapticProfile.standard.duration

        case .focus:
            dailyGoal = FocusConstants.defaultDailyGoal
            paceWindowDays = FocusConstants.quickStartWindowDays
            streakMinimum = FocusConstants.streakMinimum
            rewardsEnabled = true
            defaultWorkType = .deepWork
            suggestionWindowDays = 30
            minimumRecordedSession = FocusConstants.minimumRecordedSession
            continueWindow = FocusConstants.continueWindow

        case .automatic:
            autoSessionsEnabled = false
            autoStartDwell = FocusConstants.autoStartDwell
            autoSessionsIncludeQuietReading = true
            autoSessionPauseLimit = FocusConstants.defaultAutoSessionPauseLimit

        case .activities:
            activityRuleAutomationEnabled = false

        case .away:
            idlePauseThreshold = FocusConstants.idlePauseThreshold
            breakThreshold = FocusConstants.defaultThreshold
            longAwayCap = FocusConstants.defaultLongAwayCap
            fullPromptAfter = FocusConstants.defaultFullPromptAfter

        case .breaks:
            remindersEnabled = true
            breakSchedule = BreakSchedule()
            breakEyes = true
            breakGuardEnabled = true
            breakGuardMinutes = BreakPlan.defaultGuardMinutes
            breakOverSound = true
            menuBarShowsBreakCountdown = true

        case .pomodoro:
            pomodoroPreset = .classic
            pomodoroCustom = PomodoroCustomConfig()
            pomodoroCycleMode = .repeating
            pomodoroMenuBarMode = .pomodoroOnly
            pomodoroMenuBarFormat = .minutesAndSeconds
            pomodoroMenuBarIcon = .goalRingAndTimerMark
            pomodoroOvertimeDisplay = .countUp
            pomodoroIdleStartBehavior = .startFocusSession
            pomodoroOnSessionStop = .endPomodoro
            pomodoroPauseBehavior = .pauseWithSession
            pomodoroAwayBehavior = .followSessionHonestly
            pomodoroHandOffBehavior = .pauseWhileHandedOff
            pomodoroAutoStartBreak = false
            pomodoroAutoStartNextRound = false
            pomodoroWorkEndSound = true
            pomodoroBreakReminderPolicy = .muteMainRhythm

        case .aiAgents:
            agentQuietPolicy = .trackSeparately
            agentUnattendedLimit = FocusConstants.defaultAgentUnattendedLimit
            noticesAppsAtWork = true
            showsAskButton = true
            askPlacement = .sheet
            if ModelGate.modelAvailable {
                useAppleIntelligence = true
            }
            aiAssignsCategories = false

        case .appearance:
            appearancePreference = .system
            interfaceDensity = .comfortable
            interfaceZoom = Double(InterfaceZoom.defaultPercent) / 100.0

        case .story:
            showsTimelineLabels = true
            expandsEntryDetails = false
            quietFold = FocusConstants.defaultQuietFold
            looseGapBridge = FocusConstants.defaultLooseGapBridge
            railAppCount = FocusConstants.defaultMenuApps
            menuSessionCount = FocusConstants.defaultMenuSessions

        case .updates:
            checksForUpdatesAutomatically = true
            updateFrequency = .weekly
            updateInstallMode = .askFirst

        case .labs:
            offersHandOff = false

        case .categories, .appCategories, .permissions, .tracking, .data, .advanced:
            break
        }
    }
}
