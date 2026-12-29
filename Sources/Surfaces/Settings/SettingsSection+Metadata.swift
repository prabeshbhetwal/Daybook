import SwiftUI

extension SettingsSection {
    var title: String {
        switch self {
        case .general: return "General"
        case .permissions: return "Permissions"
        case .keyboard: return "Keyboard"
        case .haptics: return "Haptics"
        case .focus: return "Sessions"
        case .categories: return "Session categories"
        case .away: return "Away"
        case .breaks: return "Breaks"
        case .pomodoro: return "Pomodoro"
        case .automatic: return "Automatic sessions"
        case .activities: return "Activity rules"
        case .appCategories: return "App categories"
        case .aiAgents: return "AI & Agents"
        case .tracking: return "Recording"
        case .appearance: return "Appearance"
        case .story: return "Today & History"
        case .data: return "Privacy and data"
        case .updates: return "Updates"
        case .advanced: return "About"
        case .labs: return "Labs"
        }
    }

    var symbol: String { SettingsPage(section: self).symbol }

    var controlLabels: [String] {
        switch self {
        case .general:
            return ["Open at login", "Show the icon in the menu bar",
                    "Show the session time in the menu bar", "Dock icon",
                    "Confirmations", "Ask before changing how a break counts",
                    "Ask before removing a session", "Getting started"]
        case .permissions:
            return ["Permissions"]
        case .keyboard:
            #if MAS_BUILD
            return ["Keyboard", "Global shortcut", "Start or end a session from any app",
                    "Park running work from any app", "Window shortcuts"]
            #else
            return ["Keyboard", "Global shortcut", "Start or end a session from any app",
                    "Park running work from any app", "Open the agent that needs you", "Window shortcuts"]
            #endif
        case .haptics:
            return ["Haptic feedback", "Strength", "Style", "Length", "Try haptic feedback"]
        case .focus:
            return ["Daily focus goal", "Category and app goals", "Add Goal", "App limit", "Usual pace compares with",
                    "Streak counts a day after", "Celebrate milestones", "New sessions start as",
                    "Suggest activities from", "Keep sessions longer than", "Finish line", "Finish time",
                    "Continue and Start Again", "Use my calendar"]
        case .categories:
            return ["Session categories", "Categories", "New Session Category", "New Category", "Category name",
                    "Icon", "Colour", "Daily goal", "Retire", "Restore",
                    "Remind me to take breaks during this category", "Counts while watching", "Reset to Default"]
        case .away:
            return ["Pause after no input for", "Ask me after", "Stop session after", "Full-screen prompt after"]
        case .breaks:
            return ["Remind me to take breaks", "Rhythm", "Work", "Break", "Long break every", "Long break length",
                    "Weekday plan", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
                    "Usual rhythm", "No reminders", "Overrides", "Today", "This week", "This month", "Dates",
                    "Working hours", "Eyes", "Long-stretch guard", "Guard comes after",
                    "Play a sound when a break is over", "Show break countdown in the menu bar"]
        case .pomodoro:
            return ["Preset", "Work", "Short break", "Long break every", "Long break length", "Cycle mode",
                    "Show in menu bar", "Countdown format", "Menu bar icon", "When work finishes",
                    "Starting while idle", "When focus session stops", "When session pauses",
                    "After returning from away", "During Agent Hand-Off",
                    "Auto-start breaks", "Auto-start next round after break",
                    "Play a sound when a round ends", "Break reminders during Pomodoro"]
        case .automatic:
            return ["Guess sessions from the app in front", "Guess sessions in apps without rules", "Start automatic session after",
                    "Count reading & AI tools with light typing", "Stop a paused automatic session after"]
        case .activities:
            return ["Use my activity rules", "Activity rules", "New Rule", "Activity name",
                    "Start after", "Use this rule", "Running now", "All apps", "Add App…", "Delete Rule"]
        case .appCategories:
            return ["App categories", "New App Category", "App category name", "Counts towards Focus Score",
                    "Search apps", "Recently used", "Changed by you", "All apps",
                    "Use Daybook's choice"] + AppPurpose.allCases.map(\.displayName)
        case .aiAgents:
            #if MAS_BUILD
            return ["Agent at work", "Unattended agent time counts for",
                    "Ask Daybook", "Show Ask in the toolbar", "Open Ask", "Open Ask in",
                    "Let AI assign categories to automatic sessions"]
                + (ModelGate.modelAvailable ? ["Use on-device AI"] : [])
            #else
            return ["Watch AI coding tools", "Connected tools", "Manual setup & other tools", "Clear Agent History",
                    "Agent at work", "Unattended agent time counts for",
                    "Notice apps working for you by themselves", "Let your agent tell Daybook when it works",
                    "Ask Daybook", "Show Ask in the toolbar", "Open Ask", "Open Ask in",
                    "Let AI assign categories to automatic sessions"]
                + (ModelGate.modelAvailable ? ["Use on-device AI"] : [])
            #endif
        case .tracking:
            return ["Record app use"]
        case .appearance:
            return ["Appearance", "Interface density", "Zoom"]
        case .story:
            return ["Show timestamps", "Expand entry details by default",
                    "Fold quiet stretches after", "Group loose app use across pauses",
                    "Apps shown in a card", "Recent app visits"]
        case .data:
            #if MAS_BUILD
            return ["Privacy", "Storage", "Privacy Policy", "Support",
                    "Backups", "Back up automatically",
                    "Back up to", "Keep automatic backups", "Last backup", "Next backup", "Back Up Now",
                    "Show Backups", "Reveal Data Folder"]
            #else
            return ["Privacy", "Storage", "Privacy Policy", "Support",
                    "Backups", "Back up automatically",
                    "Back up to", "Keep automatic backups", "Last backup", "Next backup", "Back Up Now",
                    "Show Backups", "Reveal Data Folder", "Site signal", "Read the kind of site in the front browser tab",
                    "Remember sites"]
            #endif
        case .updates:
            #if MAS_BUILD
            return ["About", "What's New", "Support"]
            #else
            return ["Check for updates automatically", "How often", "When an update is found",
                    "Check for Updates", "Last checked", "What's New", "Support"]
            #endif
        case .advanced:
            return ["Diagnostics", "Recovery", "App use measured precisely since", "Copy Diagnostics"]
        case .labs:
            #if MAS_BUILD
            return ["Hand off to agent", "Keep hand-off through a screen lock"]
            #else
            return ["Labs", "Hand off to agent", "Keep hand-off through a screen lock"]
            #endif
        }
    }

    var mutableControlKeys: [SettingsControlKey] {
        switch self {
        case .general: return [.openAtLogin, .menuBarIcon, .menuBarTime, .dockIcon, .confirmations]
        case .permissions: return []
        case .keyboard: return []
        case .haptics: return [.haptics, .hapticStrength, .hapticStyle, .hapticDuration]
        case .focus: return [.dailyGoal, .paceWindow, .suggestionWindow, .streakMinimum, .rewards, .defaultCategory,
                             .minimumSession, .finishLine, .useCalendar]
        case .categories: return [.categories]
        case .away: return [.idlePause, .breakThreshold, .longAwayCap, .fullPromptAfter]
        case .breaks: return [.reminders, .breakRhythm, .breakWeekdays, .breakOverrides, .workingHours, .breakEyes,
                              .breakGuard, .breakOverSound, .menuBarShowsBreakCountdown]
        case .pomodoro: return [.pomodoroPreset, .pomodoroCycleMode, .pomodoroMenuBarMode,
                                .pomodoroMenuBarFormat, .pomodoroMenuBarIcon, .pomodoroOvertimeDisplay,
                                .pomodoroIdleStartBehavior, .pomodoroOnSessionStop, .pomodoroPauseBehavior,
                                .pomodoroAwayBehavior, .pomodoroHandOffBehavior, .pomodoroAutoStartBreak,
                                .pomodoroAutoStartNextRound, .pomodoroWorkEndSound, .pomodoroBreakReminderPolicy]
        case .automatic: return [.automaticSessions, .guessUnassignedApps, .automaticStartDwell, .automaticQuietReading, .automaticGap]
        case .activities: return [.activityRuleAutomation, .activityRules]
        case .appCategories: return [.appCategories]
        case .aiAgents:
            #if MAS_BUILD
            return [.agentQuiet, .agentLimit, .askButton, .askPlacement, .appleIntelligence]
            #else
            return [.agentQuiet, .agentLimit, .appsAtWork, .askButton, .askPlacement, .appleIntelligence]
            #endif
        case .tracking: return [.usageRecording]
        case .appearance: return [.appearance, .density, .zoom]
        case .story: return [.timelineLabels, .entryDetails, .quietFold, .looseGapBridge, .railApps, .sessionsPerApp]
        case .data: return [.backupSchedule, .backupDestination, .backupRetention]
        case .updates:
            #if MAS_BUILD
            return []
            #else
            return [.updateChecks, .updateFrequency, .updateInstall]
            #endif
        case .advanced: return []
        case .labs: return [.handOff, .handOffLock]
        }
    }

    static func matching(_ query: String,
                         siteSignalAvailable: Bool = SettingsSearchEngine.currentSiteSignalAvailable) -> [SettingsSection] {
        SettingsSearchEngine.matchingSections(query, siteSignalAvailable: siteSignalAvailable)
    }
}

extension SettingsControlKey {
    var searchTerms: [String] {
        switch self {
        case .zoom: return ["Text size", "Bigger", "Smaller", "Scale"]
        case .appearance: return ["Dark mode", "Light mode", "OLED", "Pitch black", "True black", "Theme"]
        case .haptics:
            #if MAS_BUILD
            return ["Trackpad", "Vibration", "Tactile", "Force Touch"]
            #else
            return ["MX Master 4", "Mouse", "Trackpad", "Input Monitoring", "Vibration", "Permissions"]
            #endif
        case .hapticStrength: return ["Subtle", "Balanced", "Strong", "Intensity", "Haptic"]
        case .hapticStyle: return ["Single tap", "Double tap", "Long roll", "Pattern", "Haptic"]
        case .hapticDuration: return ["Short", "Medium", "Long", "Duration", "Haptic"]
        case .confirmations: return ["Don't ask again", "Warnings", "Dialogs"]
        case .agentQuiet:
            #if MAS_BUILD
            return ["AI", "Agent", "Render", "Export", "Build", "Track separately", "Count with my time"]
            #else
            return ["AI", "Agent", "Claude", "Codex", "OpenCode", "Cursor", "Gemini", "Antigravity", "Hooks",
                    "Render", "Export", "Build", "Track separately", "Count with my time"]
            #endif
        case .agentLimit: return ["Unattended", "Agent limit", "No limit"]
        case .handOff: return ["Agent", "Step back", "Cloud task", "Hand off"]
        case .handOffLock: return ["Screen lock", "Lock", "Hand off", "Cloud task"]
        case .breakRhythm: return BreakPreset.allCases.map(\.title)
        case .finishLine: return ["End of day", "Finish day", "Finish time", "Wrap up", "Quiet hours", "Workday",
                                  "First thing tomorrow"]
        case .backupSchedule: return ["iCloud", "Schedule", "Copy"]
        case .backupDestination: return ["iCloud Drive", "Folder", "External disk"]
        // Rows say "on-device AI"; Apple's name for its model still finds them.
        case .askButton: return ["Apple Intelligence", "On-device AI", "Question", "Command-K", "Sparkles", "Assistant"] // name: Apple's
        case .appleIntelligence: return ["Apple Intelligence"] // name: Apple's
        case .askPlacement: return ["Side panel", "Sheet", "Sidebar", "Inspector", "Panel"]
        case .categories: return ["Categories", "Session categories", "Work types", "New category"]
        case .appCategories: return ["Coding", "AI", "Browser", "Messaging", "Communication", "Research", "Media",
                                     "Utility", "Purpose", "Kind of work", "Custom app category", "New app category"]
        case .useCalendar: return ["Calendar", "Meetings", "Events", "Schedule", "Free time", "Before meeting", "Gap"]
        default: return []
        }
    }
}
