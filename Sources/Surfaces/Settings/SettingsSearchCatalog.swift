import Foundation

extension SettingsSearchEngine {
    static var currentSiteSignalAvailable: Bool {
        SignalGate.isOn(.siteKind, macOSMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    static var catalog: [SettingsSearchEntry] {
        catalog(siteSignalAvailable: currentSiteSignalAvailable)
    }

    static func catalog(siteSignalAvailable: Bool) -> [SettingsSearchEntry] {
        primaryCatalog(siteSignalAvailable: siteSignalAvailable)
            + secondaryCatalog(siteSignalAvailable: siteSignalAvailable)
    }

    private static func primaryCatalog(siteSignalAvailable: Bool) -> [SettingsSearchEntry] {
        #if MAS_BUILD
        let permissionsEntry = SettingsSearchEntry(
            id: "permissions.checklist", title: "Permissions",
            subtitle: "Manage optional macOS access for Login Items, calendars and dictation.",
            panelTitle: "Permissions", section: .permissions,
            keywords: ["calendar", "calendars", "meetings", "microphone", "speech", "dictation", "login items", "system settings", "allow"])
        let hapticsEntries: [SettingsSearchEntry] = [
            SettingsSearchEntry(
                id: "haptics.toggle", title: "Haptic feedback",
                subtitle: "Gentle tactile taps on your Force Touch trackpad.",
                panelTitle: "Haptics", section: .haptics,
                keywords: ["trackpad", "vibration", "tactile", "force touch"]),
            SettingsSearchEntry(
                id: "haptics.strength", title: "Strength",
                subtitle: "Choose subtle, balanced or strong haptic pulse intensity.",
                panelTitle: "Haptics", section: .haptics,
                keywords: ["subtle", "balanced", "strong", "intensity", "haptic", "trackpad"]),
            SettingsSearchEntry(
                id: "haptics.style", title: "Style",
                subtitle: "Pick single tap, double tap or long roll for break and notice pulses.",
                panelTitle: "Haptics", section: .haptics,
                keywords: ["single tap", "double tap", "long roll", "pattern", "haptic"]),
            SettingsSearchEntry(
                id: "haptics.length", title: "Length",
                subtitle: "Set how long break and notice haptic cues repeat.",
                panelTitle: "Haptics", section: .haptics,
                keywords: ["short", "medium", "long", "duration", "haptic"]),
            SettingsSearchEntry(
                id: "haptics.try", title: "Try haptic feedback",
                subtitle: "Preview your chosen haptic pattern on your trackpad right now.",
                panelTitle: "Haptics", section: .haptics,
                keywords: ["preview", "haptic", "trackpad"]),
        ]
        let waitingAgentShortcutEntries: [SettingsSearchEntry] = []
        #else
        let waitingAgentShortcutEntries: [SettingsSearchEntry] = [
            SettingsSearchEntry(
                id: "keyboard.waitingAgent", title: "Open the agent that needs you",
                subtitle: "Record a global shortcut to jump to the longest-waiting AI coding agent.",
                panelTitle: "Global shortcut", section: .keyboard,
                keywords: ["agent", "waiting", "open agent", "hotkey", "global shortcut", "keybinding", "jump", "terminal"])
        ]
        let permissionsEntry = SettingsSearchEntry(
            id: "permissions.checklist", title: "Permissions",
            subtitle: siteSignalAvailable
                ? "Manage optional macOS access for Login Items, calendars, mouse haptics, Accessibility and dictation."
                : "Manage optional macOS access for Login Items, calendars, mouse haptics and dictation.",
            panelTitle: "Permissions", section: .permissions,
            keywords: (siteSignalAvailable ? ["accessibility"] : [])
                + ["calendar", "calendars", "meetings", "input monitoring", "microphone", "speech", "dictation", "login items", "system settings", "allow"])
        let hapticsEntries: [SettingsSearchEntry] = [
            SettingsSearchEntry(
                id: "haptics.toggle", title: "Haptic feedback",
                subtitle: "Gentle tactile taps on your trackpad or Logitech MX Master 4 mouse.",
                panelTitle: "Haptics", section: .haptics,
                keywords: ["mx master 4", "mouse", "trackpad", "vibration", "tactile", "input monitoring", "logitech"]),
            SettingsSearchEntry(
                id: "haptics.strength", title: "Strength",
                subtitle: "Choose subtle, balanced or strong haptic pulse intensity.",
                panelTitle: "Haptics", section: .haptics,
                keywords: ["subtle", "balanced", "strong", "intensity", "haptic", "mouse"]),
            SettingsSearchEntry(
                id: "haptics.style", title: "Style",
                subtitle: "Pick single tap, double tap or long roll for break and notice pulses.",
                panelTitle: "Haptics", section: .haptics,
                keywords: ["single tap", "double tap", "long roll", "pattern", "haptic"]),
            SettingsSearchEntry(
                id: "haptics.length", title: "Length",
                subtitle: "Set how long break and notice haptic cues repeat.",
                panelTitle: "Haptics", section: .haptics,
                keywords: ["short", "medium", "long", "duration", "haptic"]),
            SettingsSearchEntry(
                id: "haptics.try", title: "Try haptic feedback",
                subtitle: "Preview your chosen haptic pattern right now.",
                panelTitle: "Haptics", section: .haptics,
                keywords: ["test mouse", "preview", "haptic", "mx master"]),
        ]
        #endif
        return [
        // General
        SettingsSearchEntry(
            id: "general.login", title: "Open at login",
            subtitle: "Launch Daybook automatically when you sign in to your Mac.",
            panelTitle: "Menu bar, Dock and login", section: .general,
            keywords: ["startup", "launch", "boot", "login item", "autostart"]),
        SettingsSearchEntry(
            id: "general.menubar.icon", title: "Show the icon in the menu bar",
            subtitle: "Keep Daybook's timer icon in the top macOS menu bar.",
            panelTitle: "Menu bar, Dock and login", section: .general,
            keywords: ["status bar", "menubar", "top bar", "icon"]),
        SettingsSearchEntry(
            id: "general.menubar.time", title: "Show the session time in the menu bar",
            subtitle: "Display live elapsed time beside the menu bar icon.",
            panelTitle: "Menu bar, Dock and login", section: .general,
            keywords: ["clock", "timer", "menubar", "elapsed", "countdown"]),
        SettingsSearchEntry(
            id: "general.dock", title: "Dock icon",
            subtitle: "Choose when Daybook appears in the Dock and app menus.",
            panelTitle: "Menu bar, Dock and login", section: .general,
            keywords: ["hide dock", "dock", "menus", "always", "never"]),
        SettingsSearchEntry(
            id: "general.confirm.break", title: "Ask before changing how a break counts",
            subtitle: "Confirm before switching a recorded break to focus or uncounted.",
            panelTitle: "Confirmations", section: .general,
            keywords: ["warnings", "dialogs", "don't ask again", "prompt"]),
        SettingsSearchEntry(
            id: "general.confirm.remove", title: "Ask before removing a session",
            subtitle: "Confirm before deleting a session from your day.",
            panelTitle: "Confirmations", section: .general,
            keywords: ["delete", "warnings", "dialogs", "don't ask again"]),
        SettingsSearchEntry(
            id: "general.welcome", title: "Getting started",
            subtitle: "Replay or continue Daybook's interactive welcome tour.",
            panelTitle: "Getting started", section: .general,
            keywords: ["onboarding", "welcome", "tour", "guide", "tutorial"]),

        // Permissions
        permissionsEntry,

        // Keyboard
        SettingsSearchEntry(
            id: "keyboard.global", title: "Start or end a session from any app",
            subtitle: "Record a global keyboard shortcut to toggle focus from anywhere.",
            panelTitle: "Global shortcut", section: .keyboard,
            keywords: ["hotkey", "global shortcut", "keybinding", "chord", "control option space", "shortcuts"]),
        ] + waitingAgentShortcutEntries + [
        SettingsSearchEntry(
            id: "keyboard.park", title: "Park running work from any app",
            subtitle: "Record an optional global shortcut to save where you were when interrupted.",
            panelTitle: "Global shortcut", section: .keyboard,
            keywords: ["park", "interrupt", "hotkey", "global shortcut", "keybinding", "chord", "where were you"]),
        SettingsSearchEntry(
            id: "keyboard.reference", title: "Window shortcuts",
            subtitle: "View and customise session, Pomodoro, navigation and view keyboard shortcuts.",
            panelTitle: "Window shortcuts", section: .keyboard,
            keywords: ["keyboard", "shortcuts", "keys", "cheatsheet", "commands", "customise", "customize", "pomodoro", "⌘k", "⌘f", "⌘,"]),
        ] + hapticsEntries + [

        // Sessions & Goals
        SettingsSearchEntry(
            id: "focus.goal", title: "Daily focus goal",
            subtitle: "Set how much focus time you aim for each day.",
            panelTitle: "Goal", section: .focus,
            keywords: ["target", "hours", "ring", "focus goal"]),
        SettingsSearchEntry(
            id: "focus.pace", title: "Usual pace compares with",
            subtitle: "Choose how many past days build your usual daily pace.",
            panelTitle: "Goal", section: .focus,
            keywords: ["median", "pace", "average", "days", "compare"]),
        SettingsSearchEntry(
            id: "focus.streak", title: "Streak counts a day after",
            subtitle: "Minimum focus needed for a day to extend your streak.",
            panelTitle: "Goal", section: .focus,
            keywords: ["streak", "minimum", "consecutive"]),
        SettingsSearchEntry(
            id: "focus.milestones", title: "Celebrate milestones",
            subtitle: "Show a short celebration when you earn a medal or reach the daily goal.",
            panelTitle: "Goal", section: .focus,
            keywords: ["rewards", "awards", "medals", "celebration", "badges", "music", "video"]),
        SettingsSearchEntry(
            id: "focus.dailygoals", title: "Category and app goals",
            subtitle: "Add category goals and app time limits.",
            panelTitle: "Category and app goals", section: .focus,
            keywords: ["add goal", "app limit", "category goal", "coding goal", "screen time"]),
        SettingsSearchEntry(
            id: "focus.startas", title: "New sessions start as",
            subtitle: "Default category chosen when you start a focus session.",
            panelTitle: "Starting and ending", section: .focus,
            keywords: ["default category", "deep work", "start"]),
        SettingsSearchEntry(
            id: "focus.suggest", title: "Suggest activities from",
            subtitle: "How far back to look when offering recent session names.",
            panelTitle: "Starting and ending", section: .focus,
            keywords: ["quick start", "suggestions", "recent names"]),
        SettingsSearchEntry(
            id: "focus.minlength", title: "Keep sessions longer than",
            subtitle: "Discard accidental sessions shorter than this duration.",
            panelTitle: "Starting and ending", section: .focus,
            keywords: ["minimum session", "short sessions", "discard"]),
        SettingsSearchEntry(
            id: "focus.finishline", title: "Finish line",
            subtitle: "Set an end time for your workday and quiet optional nudges after it.",
            panelTitle: "Starting and ending", section: .focus,
            keywords: ["end of day", "finish day", "finish time", "wrap up", "quiet", "workday", "first thing tomorrow"]),
        SettingsSearchEntry(
            id: "focus.continue", title: "Continue and Start Again",
            subtitle: ContinuationPolicy.explanation,
            panelTitle: "Starting and ending", section: .focus,
            keywords: ["resume", "continue today", "offer to continue for", "window", "next step"]),
        SettingsSearchEntry(
            id: "focus.calendar", title: "Use my calendar",
            subtitle: "Show how long you have before your next meeting, in Focus and the menu bar.",
            panelTitle: "Calendar", section: .focus,
            keywords: ["calendar", "calendars", "meetings", "events", "schedule", "free time", "before meeting", "gap", "menu bar countdown", "permission"]),

        // Session Categories
        SettingsSearchEntry(
            id: "categories.list", title: "Session categories",
            subtitle: "Create, rename, colour, icon, retire or restore session categories.",
            panelTitle: "Session categories", section: .categories,
            keywords: ["categories", "new category", "new session category", "category name", "colour", "color", "icon", "retire", "restore", "counts while watching", "counts towards focus goals", "focus goals", "break reminders", "remind me to take breaks", "work type"]),

        // Automation
        SettingsSearchEntry(
            id: "auto.guess", title: "Guess sessions from the app in front",
            subtitle: "Start a session after steady work in work apps, and pause it when you leave them.",
            panelTitle: "Automatic sessions", section: .automatic,
            keywords: ["automatic sessions", "auto start", "detect", "front app", "after stop", "after undo"]),
        SettingsSearchEntry(
            id: "auto.unassigned", title: "Guess sessions in apps without rules",
            subtitle: "With rules on, also start sessions after sustained work in other focused apps.",
            panelTitle: "Automatic sessions", section: .automatic,
            keywords: ["automatic sessions", "unassigned", "coverage", "rules only"]),
        SettingsSearchEntry(
            id: "auto.dwell", title: "Start automatic session after",
            subtitle: "How long you must be working before an automatic session begins.",
            panelTitle: "Automatic sessions", section: .automatic,
            keywords: ["auto start", "dwell", "wait", "automatic sessions"]),
        SettingsSearchEntry(
            id: "auto.quietreading", title: "Count reading & AI tools with light typing",
            subtitle: "Keep Coding, Writing & AI and Design apps qualifying while reading or waiting on an AI.",
            panelTitle: "Automatic sessions", section: .automatic,
            keywords: ["reading", "ai", "passive", "browser", "media veto", "automatic sessions"]),
        SettingsSearchEntry(
            id: "auto.limit", title: "Stop a paused automatic session after",
            subtitle: "End an automatic session once paused for this long.",
            panelTitle: "Automatic sessions", section: .automatic,
            keywords: ["paused automatic", "auto stop", "timeout"]),
        SettingsSearchEntry(
            id: "activities.toggle", title: "Use my activity rules",
            subtitle: "Let your own app rules start named sessions automatically.",
            panelTitle: "Activity rules", section: .activities,
            keywords: ["rules", "automation", "triggers"]),
        SettingsSearchEntry(
            id: "activities.rules", title: "Activity rules",
            subtitle: "Create and edit custom rules linking Mac apps to activities.",
            panelTitle: "Rules", section: .activities,
            keywords: ["new rule", "activity name", "start after", "add app", "delete rule"]),
        ]
    }
}
