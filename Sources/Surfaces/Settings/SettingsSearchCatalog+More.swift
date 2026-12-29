import Foundation

extension SettingsSearchEngine {
    static func secondaryCatalog(siteSignalAvailable: Bool) -> [SettingsSearchEntry] {
        #if MAS_BUILD
        let aiToolsEntries: [SettingsSearchEntry] = [
            SettingsSearchEntry(
                id: "ai.agentpolicy", title: "Agent at work",
                subtitle: "Decide how sessions behave while an AI agent works without your typing.",
                panelTitle: "Apps working for you", section: .aiAgents,
                keywords: ["track separately", "count with my time", "pause quietly", "unattended agent", "render", "build", "export", "agent time"]),
        ]
        let aboutEntries: [SettingsSearchEntry] = [
            SettingsSearchEntry(
                id: "about.info", title: "About Daybook",
                subtitle: "View version information, release notes and support.",
                panelTitle: "About", section: .updates,
                keywords: ["what's new", "release notes", "changelog", "support", "help", "about"]),
        ]
        let siteSignalEntries: [SettingsSearchEntry] = []
        #else
        let aiToolsEntries: [SettingsSearchEntry] = [
            SettingsSearchEntry(
                id: "ai.codingtools", title: "Watch AI coding tools",
                subtitle: "One-click setup to see when AI agents are working or waiting for approval.",
                panelTitle: "AI coding tools", section: .aiAgents,
                keywords: ["claude", "claude code", "codex", "opencode", "cursor", "antigravity", "gemini", "copilot", "pi", "agents", "handoff", "approval", "waiting", "hooks", "connected tools", "manual setup", "clear agent history"]),
            SettingsSearchEntry(
                id: "ai.agentpolicy", title: "Agent at work",
                subtitle: "Decide how sessions behave while an AI agent works without your typing.",
                panelTitle: "Apps working for you", section: .aiAgents,
                keywords: ["track separately", "count with my time", "pause quietly", "unattended agent", "notice apps working", "render", "build", "export", "agent time"]),
        ]
        let aboutEntries: [SettingsSearchEntry] = [
            SettingsSearchEntry(
                id: "updates.auto", title: "Check for updates automatically",
                subtitle: "Look for new versions of Daybook on a schedule and view release notes.",
                panelTitle: "Automatic updates", section: .updates,
                keywords: ["updates", "what's new", "release notes", "changelog", "how often", "frequency", "daily", "weekly", "fortnightly", "monthly", "when an update is found", "install automatically", "ask first", "check now", "last checked", "check for updates", "support"]),
        ]
        let siteSignalEntries: [SettingsSearchEntry] = siteSignalAvailable ? [
            SettingsSearchEntry(
                id: "privacy.sitesignal", title: "Site signal",
                subtitle: "Read the kind of site in your front browser tab and remember sites.",
                panelTitle: "Site signal", section: .data,
                keywords: ["accessibility", "browser", "tabs", "remember sites", "domains", "youtube", "safari", "dia"])
        ] : []
        #endif
        return [
        // App Categories
        SettingsSearchEntry(
            id: "appcat.browser", title: "App categories",
            subtitle: "Create custom app categories and sort Mac apps into Coding, Communication, Media, Research and more.",
            panelTitle: "App categories", section: .appCategories,
            keywords: ["new app category", "custom app category", "search apps", "recently used", "changed by you", "all apps", "coding", "browser", "messaging", "media", "utility", "purpose", "override"]),

        // Away
        SettingsSearchEntry(
            id: "away.idle", title: "Pause after no input for",
            subtitle: "How long without typing or pointer movement before pausing.",
            panelTitle: "Stepping away", section: .away,
            keywords: ["idle", "inactivity", "pause", "away", "reading"]),
        SettingsSearchEntry(
            id: "away.ask", title: "Ask me after",
            subtitle: "Minimum time away before Daybook asks how to file it.",
            panelTitle: "Stepping away", section: .away,
            keywords: ["absence", "away prompt", "question", "break threshold", "notifications"]),
        SettingsSearchEntry(
            id: "away.stop", title: "Stop session after",
            subtitle: "End a session automatically after a long absence.",
            panelTitle: "Stepping away", section: .away,
            keywords: ["long away", "cap", "overnight", "sleep", "end session"]),
        SettingsSearchEntry(
            id: "away.fullscreen", title: "Full-screen prompt after",
            subtitle: "Show the away question over the full screen after long absences.",
            panelTitle: "Stepping away", section: .away,
            keywords: ["full screen", "overlay", "prompt", "blur", "popup", "notifications"]),

        // Breaks
        SettingsSearchEntry(
            id: "breaks.reminders", title: "Remind me to take breaks",
            subtitle: "Turn break, eye and long-stretch reminders on or off.",
            panelTitle: "Reminders", section: .breaks,
            keywords: ["break reminders", "notifications", "alerts", "popup", "mute", "rest", "pomodoro", "rhythm", "steady", "flow", "deep work", "custom", "long break"]),
        SettingsSearchEntry(
            id: "breaks.weekday", title: "Weekday plan",
            subtitle: "Pick a different break rhythm for each day of the week.",
            panelTitle: "Weekday plan", section: .breaks,
            keywords: ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "schedule", "usual rhythm"]),
        SettingsSearchEntry(
            id: "breaks.overrides", title: "Overrides",
            subtitle: "Temporarily change break reminders for today, this week, month or dates.",
            panelTitle: "Overrides", section: .breaks,
            keywords: ["today", "this week", "this month", "dates", "holiday", "snooze"]),
        SettingsSearchEntry(
            id: "breaks.hours", title: "Working hours",
            subtitle: "Limit break reminders to your chosen hours of the day.",
            panelTitle: "Working hours", section: .breaks,
            keywords: ["schedule", "quiet hours", "from", "to", "9 to 5"]),
        SettingsSearchEntry(
            id: "breaks.eyes", title: "Eyes and long stretches",
            subtitle: "20-minute eye glance reminders and long-stretch break guard.",
            panelTitle: "Eyes and long stretches", section: .breaks,
            keywords: ["eyes", "notifications", "alerts", "20-20-20", "eye strain", "long-stretch guard", "guard comes after"]),
        SettingsSearchEntry(
            id: "breaks.ends", title: "When a break ends",
            subtitle: "Play a chime when break time is up and show countdown in menu bar.",
            panelTitle: "When a break ends", section: .breaks,
            keywords: ["sound", "alerts", "chime", "audio", "tink", "play a sound", "countdown", "menu bar"]),

        // AI & Agents
        ] + aiToolsEntries + [
        SettingsSearchEntry(
            id: "ai.ask", title: "Ask Daybook",
            subtitle: "Toolbar shortcut and Sheet or Side panel placement for ⌘K Ask.",
            panelTitle: "Ask Daybook", section: .aiAgents,
            keywords: ["show ask in the toolbar", "open ask in", "open ask", "side panel", "sheet", "sidebar", "inspector", "command-k", "⌘k", "assistant", "sparkles", "question", "apple intelligence"]), // name: Apple's
        SettingsSearchEntry(
            id: "ai.categories", title: "Let AI assign categories to automatic sessions",
            subtitle: "Automatically file automatic sessions using on-device AI.",
            panelTitle: "On-device AI", section: .aiAgents,
            keywords: ["automatic categories", "ai categories", "auto categorise", "auto categorize", "sparkle"]),

        // Appearance
        SettingsSearchEntry(
            id: "appearance.theme", title: "Appearance",
            subtitle: "Switch between System, Light, Dark and pitch-black OLED mode.",
            panelTitle: "Interface", section: .appearance,
            keywords: ["dark mode", "light mode", "oled", "pitch black", "true black", "black and white", "monochrome", "theme", "night mode", "system", "colour scheme"]),
        SettingsSearchEntry(
            id: "appearance.density", title: "Interface density",
            subtitle: "Choose Comfortable spacing or Compact high-density layout.",
            panelTitle: "Interface", section: .appearance,
            keywords: ["compact", "comfortable", "spacing", "layout", "dense"]),
        SettingsSearchEntry(
            id: "appearance.zoom", title: "Zoom",
            subtitle: "Scale text and controls from 80% to 160%.",
            panelTitle: "Interface", section: .appearance,
            keywords: ["text size", "font size", "bigger", "smaller", "scale", "magnify"]),

        // Story & History
        SettingsSearchEntry(
            id: "story.timestamps", title: "Show timestamps",
            subtitle: "Show or hide entry timestamps down the left side of Today.",
            panelTitle: "Today", section: .story,
            keywords: ["timeline labels", "times", "timestamps", "story", "story timestamps"]),
        SettingsSearchEntry(
            id: "story.expand", title: "Expand entry details by default",
            subtitle: "Open Today rows with app details already expanded.",
            panelTitle: "Today", section: .story,
            keywords: ["details", "collapse", "open rows", "story"]),
        SettingsSearchEntry(
            id: "story.fold", title: "Fold quiet stretches after",
            subtitle: "Group consecutive gaps and loose app visits into one line.",
            panelTitle: "Today", section: .story,
            keywords: ["quiet fold", "gaps", "group", "collapse"]),
        SettingsSearchEntry(
            id: "story.loosebridge", title: "Group loose app use across pauses",
            subtitle: "Bridge short no-input pauses between outside-session stretches without inflating active time.",
            panelTitle: "Today", section: .story,
            keywords: ["loose app use", "outside a session", "no input", "bridge", "pauses", "group"]),
        SettingsSearchEntry(
            id: "story.cardapps", title: "Apps shown in a card",
            subtitle: "How many top apps appear in Today and History cards.",
            panelTitle: "Today", section: .story,
            keywords: ["top apps", "rail apps", "card", "count"]),
        SettingsSearchEntry(
            id: "story.visits", title: "Recent app visits",
            subtitle: "How many recent rows fit in the expanded app visits list.",
            panelTitle: "Today", section: .story,
            keywords: ["sessions per app", "visits", "history"]),

        // Privacy & Data
        SettingsSearchEntry(
            id: "privacy.record", title: "Record app use",
            subtitle: "Record foreground app timing and input counts locally on this Mac.",
            panelTitle: "App use", section: .tracking,
            keywords: ["tracking", "recording", "usage", "privacy", "off"]),
        SettingsSearchEntry(
            id: "privacy.storage", title: "Privacy",
            subtitle: "See what Daybook stores locally, what leaves this Mac and view our privacy policy.",
            panelTitle: "Privacy", section: .data,
            keywords: ["storage", "local only", "icloud", "disclosure", "data", "privacy policy", "support"]),
        SettingsSearchEntry(
            id: "privacy.backups", title: "Backups",
            subtitle: "Automatic iCloud or folder backups, retention and Back Up Now.",
            panelTitle: "Backups", section: .data,
            keywords: ["back up automatically", "back up to", "icloud drive", "folder", "external disk", "keep automatic backups", "back up now", "show backups", "export"]),
        SettingsSearchEntry(
            id: "privacy.sharing", title: "Sync and Sharing",
            subtitle: "Copy sessions between Macs or share an activity summary with your team.",
            panelTitle: "Sync and Sharing", section: .data,
            keywords: ["personal sync", "share team summary", "icloud drive", "import", "export", "folder"]),
        SettingsSearchEntry(
            id: "privacy.folder", title: "Data folder",
            subtitle: "Open Daybook's local data folder in Finder.",
            panelTitle: "Data folder", section: .data,
            keywords: ["reveal data folder", "location", "finder", "files", "folder"]),

        // Pomodoro
        SettingsSearchEntry(
            id: "pomodoro.presets", title: "Pomodoro presets and cycle mode",
            subtitle: "Classic 25/5, Extended 50/10, Short sprint 15/3, custom durations and single block mode.",
            panelTitle: "Timer and presets", section: .pomodoro,
            keywords: ["pomodoro", "countdown", "timer", "25/5", "50/10", "15/3", "classic", "extended", "sprint", "custom", "cycle", "single block", "repeating", "long break"]),
        SettingsSearchEntry(
            id: "pomodoro.menubar", title: "Pomodoro in the menu bar",
            subtitle: "Show Pomodoro only, side by side left or right of session, or session only, plus format and ring style.",
            panelTitle: "Pomodoro in the menu bar", section: .pomodoro,
            keywords: ["pomodoro", "side by side", "left", "right", "countdown format", "depleting ring", "overtime", "00:00", "24:35", "backwards"]),
        SettingsSearchEntry(
            id: "pomodoro.sessions", title: "Pomodoro sessions and pauses",
            subtitle: "Standalone start, stopping with session, pausing on away and Agent Hand-Off.",
            panelTitle: "Pomodoro sessions and pauses", section: .pomodoro,
            keywords: ["pomodoro", "standalone", "idle", "pause with session", "wall clock", "away", "hand off", "handoff"]),
        SettingsSearchEntry(
            id: "pomodoro.breaks", title: "Pomodoro breaks and alerts",
            subtitle: "Auto-start breaks, auto-start next round, round-end sound and break reminder muting.",
            panelTitle: "Pomodoro breaks and alerts", section: .pomodoro,
            keywords: ["pomodoro", "auto-start", "autostart", "sound", "chime", "mute break reminders", "alerts", "notifications"]),

        // About / Updates
        ] + aboutEntries + [

        // Hand off to agent — inside AI & Agents
        SettingsSearchEntry(
            id: "labs.handoff", title: "Hand off to agent",
            subtitle: "Optional Hand Off button beside Step Away for cloud agent runs.",
            panelTitle: "Hand off to agent", section: .labs,
            keywords: ["cloud task", "step back", "agent", "handoff", "hand off", "screen lock", "lock"]),

        // Diagnostics — inside About
        SettingsSearchEntry(
            id: "about.diagnostics", title: "Diagnostics",
            subtitle: "Daybook version, file recovery, accuracy date and Copy Diagnostics.",
            panelTitle: "Diagnostics", section: .advanced,
            keywords: ["version", "build", "recovery", "app use measured precisely since", "about", "info", "diagnostics", "troubleshooting", "copy diagnostics"]),
        ]
        + (ModelGate.modelAvailable ? [
            SettingsSearchEntry(
                id: "ai.ondevice", title: "Use on-device AI",
                subtitle: "Local on-device AI summaries, suggestions and Ask search.",
                panelTitle: "On-device AI", section: .aiAgents,
                keywords: ["apple intelligence", "local ai", "ai", "on device", "notes", "suggestions"]) // name: Apple's
        ] : [])
        + siteSignalEntries
    }
}
