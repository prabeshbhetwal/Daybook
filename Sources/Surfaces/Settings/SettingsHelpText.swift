import Foundation

/// What each Settings panel's info mark says, keyed by the panel's title as it
/// reads on screen. Words only: `SurfacePanel` draws them, and the checks read
/// them here without drawing anything. Every entry starts with a control's name
/// as the panel shows it, and says what changes for the person, in plain words.
enum SettingsHelpText {
    static var groups: [String: [HelpEntry]] {
        var map: [String: [HelpEntry]] = [
            "Menu bar, Dock and login": menuBar, "Ask Daybook": ask,
            "Global shortcut": globalShortcutHelp, "Window shortcuts": windowShortcutsHelp,
            "Haptics": haptics, "Confirmations": confirmations, "Interface": interface, "Today": story,
            "Goal": goal, "Starting and ending": startingAndEnding, "Calendar": calendar, "Session categories": categories,
            "On-device AI": onDeviceAIPanel, "Automatic sessions": automatic,
            "Activity rules": activityRules, "App categories": appCategories, "Rules": rules, "New rule": ruleForm, "Edit rule": ruleForm,
            "Stepping away": steppingAway, "Apps working for you": appsWorking,
            "Reminders": reminders, "Weekday plan": weekdayPlan, "Overrides": overrides,
            "Working hours": workingHours, "Eyes and long stretches": eyesAndStretches,
            "When a break ends": breakEnds,
            "Timer and presets": pomodoroTimer,
            "Pomodoro in the menu bar": pomodoroMenuBar,
            "Pomodoro sessions and pauses": pomodoroSessions,
            "Pomodoro breaks and alerts": pomodoroBreaks,
            "App use": appUse, "Category and app goals": dailyGoals, "Privacy": privacy, "Backups": backups
        ]
        #if !MAS_BUILD
        map["AI coding tools"] = aiCodingTools
        map["Automatic updates"] = updates
        #endif
        return map
    }

    /// Panels with no info mark, because each already says all it does.
    static var unexplained: Set<String> {
        var set: Set<String> = [
            // Buttons that replay the welcome tour, under a line saying how long it takes.
            "Getting started",
            // The folder's path and a button that shows it in Finder; nothing to set.
            "Data folder",
            // The version, the build and a recovery report, to read; nothing to set.
            "Diagnostics",
            // Hand off: the switch's own line and the line under it say what a hand-off does and how it ends.
            "Hand off to agent",
            // Each permission row states its live status, what feature uses it and how to fix it.
            "Permissions"
        ]
        #if !MAS_BUILD
        // Each row says what is read and kept, in the consent sheet's words; a card would restate them.
        set.insert("Site signal")
        #endif
        return set
    }

    // MARK: - General

    static let menuBar: [HelpEntry] = [
        HelpEntry("Open at login", """
            Daybook opens by itself each time you log in to your Mac, so it is ready to time your work. \
            If macOS asks you to approve it, a button appears here that takes you there.
            """),
        HelpEntry("Show the icon in the menu bar", """
            Puts Daybook's icon in the bar along the top of your screen, where you can start and stop \
            sessions. If you hide it, Daybook stays in the Dock so you can still open it.
            """),
        HelpEntry("Show the session time in the menu bar", """
            While a session runs, its time shows beside the icon. Off, the time is not shown. \
            This needs the menu bar icon to be shown.
            """),
        HelpEntry("Dock icon", """
            When Daybook appears in the Dock: while its window is open, always, or never. With Never, \
            Daybook also has no menus along the top of the screen. It always shows while the menu bar \
            icon is hidden.
            """)
    ]

    static let ask: [HelpEntry] = [
        HelpEntry("Show Ask in the toolbar", """
            Ask lets you type a question about your days, such as when you focus best, and on-device AI \
            answers on this Mac. Off hides the Ask button only: ⌘K still opens Ask.
            """),
        HelpEntry("Open Ask in", """
            Sheet opens Ask over the window. Side panel opens it beside your Story or History, so you can \
            read both at once. Small screens always get the sheet.
            """)
    ]

    static let globalShortcutHelp: [HelpEntry] = {
        var entries = [
            HelpEntry("Start or end a session from any app", """
                Press these keys in any app. With no session running, a focus session starts; with one running, \
                it stops. Click the keys to record your own. Reset brings back Control-Option-Space, and Turn \
                Off removes them.
                """),
            HelpEntry("Park running work from any app", """
                Press these keys in any app while a focus session runs to save where you were and end the \
                session. Off by default. Click the keys to record a shortcut, or Turn Off to clear it.
                """)
        ]
        #if !MAS_BUILD
        entries.append(HelpEntry("Open the agent that needs you", """
            Press these keys in any app to jump to the coding agent that has waited longest. \
            Sessions in tmux, SSH or detached shells may have no Open button. Click to record keys, \
            or Turn Off to clear them.
            """))
        #endif
        return entries
    }()

    static let windowShortcutsHelp: [HelpEntry] = [
        HelpEntry("Window shortcuts", """
            Click any shortcut to record your own key combination. Press Escape to cancel, Delete to clear a \
            shortcut, or Reset to bring back Daybook's default.
            """)
    ]

    static let confirmations: [HelpEntry] = [
        HelpEntry("Ask before changing how a break counts", """
            On a recorded break, Count as Focus and Leave Uncounted ask you to confirm first. Off, they \
            change it straight away. Undo can put it back either way.
            """),
        HelpEntry("Ask before removing a session", """
            Remove on a session asks you to confirm first. Off, the session is removed straight away. \
            Undo can bring it back either way.
            """)
    ]

    static let interface: [HelpEntry] = [
        HelpEntry("Appearance", """
            Light, Dark or OLED sets how Daybook looks. OLED uses pure black surfaces with refined monochrome ink and quiet hairlines. \
            System follows your Mac, so Daybook changes when your Mac does.
            """),
        HelpEntry("Interface density", """
            Compact fits more on the screen, with less space between things. Comfortable gives everything \
            more room.
            """),
        HelpEntry("Zoom", """
            Makes everything in Daybook bigger or smaller, from 80% to 160%. If you set 120%, text and \
            controls are a fifth larger. The arrow beside it, or ⌘0, goes back to 100%.
            """)
    ]

    static let story: [HelpEntry] = [
        HelpEntry("Show timestamps", """
            Shows the time of each entry down the left of the Story, the page that tells your day in \
            order. Off hides those times.
            """),
        HelpEntry("Expand entry details by default", """
            Entries in the Story open with their details showing, such as the apps you used. Off, they \
            start closed and you click one to open it.
            """),
        HelpEntry("Fold quiet stretches after", """
            Gaps, and app use outside your sessions, fold into one line you can open. If you set 3 rows, \
            three or more such rows in a row become one line. Never shows every row.
            """),
        HelpEntry("Group loose app use across pauses", """
            Combines outside-session app stretches separated by short no-input pauses into one Story card. \
            Only active app time counts towards the card total.
            """),
        HelpEntry("Apps shown in a card", """
            How many apps the Top apps card lists in the Story and History. If you set 4, you see your top \
            4 apps.
            """),
        HelpEntry("Recent app visits", """
            In an app’s detail, this sets how many recent rows fit in the expanded visits list, up to the \
            available space. Scroll the list to see the rest.
            """)
    ]

    #if MAS_BUILD
    static let haptics: [HelpEntry] = [
        HelpEntry("Haptic feedback", """
            Your trackpad gives a small tap at moments such as a session starting or stopping, a break being \
            due or over, or your goal being reached.
            """),
        HelpEntry("Strength", """
            Chooses how gentle or firm alerts feel on your trackpad, from a light whisper tap to a sharper knock.
            """),
        HelpEntry("Style", """
            Picks the pattern used for break reminders and notices: one crisp tap, a quick double tap or a \
            longer rolling pulse. Small interface taps stay single.
            """),
        HelpEntry("Length", """
            Sets how long break and notice cues repeat, from one short beat to a longer sequence that is \
            harder to miss while typing or moving the pointer.
            """),
        HelpEntry("Try haptic feedback", """
            Try plays a break pulse on your trackpad now using your chosen strength, style and length.
            """)
    ]
    #else
    static let haptics: [HelpEntry] = [
        HelpEntry("Haptic feedback", """
            Your trackpad, or a Logitech MX Master 4 mouse, gives a small tap at moments such as a session \
            starting or stopping, a break being due or over, or your goal being reached.
            """),
        HelpEntry("Strength", """
            Chooses how gentle or firm alerts feel, from a light whisper tap to a sharper knock. Your mouse \
            app keeps control of its own hardware level.
            """),
        HelpEntry("Style", """
            Picks the pattern used for break reminders and notices: one crisp tap, a quick double tap or a \
            longer rolling pulse. Small interface taps stay single.
            """),
        HelpEntry("Length", """
            Sets how long break and notice cues repeat, from one short beat to a longer sequence that is \
            harder to miss while typing or moving the pointer.
            """),
        HelpEntry("Try haptic feedback", """
            Try plays a break pulse now using your chosen strength, style and length, and says so if macOS \
            blocked access to the mouse.
            """)
    ]
    #endif

    // MARK: - Sessions

    static let dailyGoals: [HelpEntry] = [
        HelpEntry("Add Goal", """
            Adds a goal for a category, such as Coding, or an app. A category goal counts focus with an \
            app in use, as your daily goal does. Each goal's menu sets its amount, pauses it or removes it. \
            You can keep up to eight goals.
            """),
        HelpEntry("App limit", """
            Time to keep an app under, such as a video app. It counts all the time the app was in front \
            that day, in a session or not. If you set 2 hours, you have 1 hour 15 minutes left after 45 \
            minutes.
            """)
    ]
    static let goal: [HelpEntry] = [
        HelpEntry("Daily focus goal", """
            How much focus you aim for each day. Focus is time in focus sessions, the stretches of work \
            you time, and it counts only while you are using the Mac. If you set 4 hours, the goal is met \
            at 4 hours.
            """),
        HelpEntry("Usual pace compares with", """
            Daybook compares your focus so far today with what you usually had by this time of day. If you \
            set last 14 days, your usual comes from the past 14 days.
            """),
        HelpEntry("Streak counts a day after", """
            Your streak is how many days in a row reach this much focus. If you set 25 minutes, a day with \
            only 20 minutes ends the run.
            """),
        HelpEntry("Celebrate milestones", """
            Daybook marks a new medal or a reached daily goal with a short celebration. These moments \
            wait until your session and any call are over. When off, Daybook still keeps your earned medals \
            in Awards.
            """)
    ]

    static let startingAndEnding: [HelpEntry] = [
        HelpEntry("New sessions start as", """
            The category already chosen for your next session when Daybook opens. A category is the kind \
            of work a session is filed under, such as Deep work. You can pick another before you start.
            """),
        HelpEntry("Suggest activities from", """
            Names you gave sessions recently are offered when you start the next one. If you set last 30 \
            days, a name you last used 6 weeks ago is not offered.
            """),
        HelpEntry("Keep sessions longer than", """
            A session shorter than this is not saved. If you set 1 minute, a session you stop after 40 \
            seconds leaves nothing behind. Breaks and time away shorter than this are not saved either.
            """),
        HelpEntry("Finish line", """
            Marks the end of your workday on the day strip between 6:00 am and 11:59 pm. After that time, \
            optional nudges go quiet for the rest of the day while recording and sessions you start carry on.
            """),
        HelpEntry("Continue and Start Again", ContinuationPolicy.explanation
            + " Add Next Step keeps a reminder in Focus and the menu bar. Edit or clear it on the session.")
    ]

    static let calendar: [HelpEntry] = [
        HelpEntry("Use my calendar", """
            Shows how long you have before your next meeting and one task that fits. During a session the \
            time left appears from 30 minutes before, and the menu bar counts down the last 5, without the \
            meeting's name. Event details stay in memory \
            only; Daybook saves only which calendars you turned off, by identifier, never names or events.
            """)
    ]

    static let categories: [HelpEntry] = [
        HelpEntry("New Session Category", """
            Makes a session category of your own for work the others do not describe. Click any category in \
            the list to change it.
            """),
        HelpEntry("Category name", """
            What the category is called wherever Daybook shows it. Two categories cannot share a name.
            """),
        HelpEntry("Colour", """
            The colour the category wears in your Story, History and charts.
            """),
        HelpEntry("Icon", """
            The small picture beside the category's name: a symbol, or a letter or number drawn in a \
            circle or a square.
            """),
        HelpEntry("Daily goal", """
            A goal for this category alone, shown as its own line under the day's goal. If you set 1 hour, \
            that line is met after an hour of this kind of work. None leaves it out.
            """),
        HelpEntry("Remind me to take breaks during this category", """
            On, break reminders appear as usual during this category's sessions. Off, they wait until \
            the session ends, which suits calls.
            """),
        HelpEntry("Counts while watching", """
            For categories you make. On, time spent watching without typing, such as a call or a lecture, \
            still counts. Off, it pauses the clock.
            """),
        HelpEntry("Reset to Default", """
            For a built-in category you changed. Its name, icon and colour go back to the originals, its \
            daily goal is removed and break reminders go back to normal. You confirm first.
            """),
        HelpEntry("Retire", """
            Stops offering the category for new sessions. Sessions already filed under it keep it. The \
            last category that can start a session cannot be retired.
            """),
        HelpEntry("Restore", """
            Offers a retired category for new sessions again.
            """)
    ]

    static let automatic: [HelpEntry] = [
        HelpEntry("Guess sessions from the app in front", """
            Steady work in Coding, Writing & AI or Design apps starts a session after the wait below. A \
            quick look starts nothing. After Stop or Undo, nothing starts by itself until you have been \
            away from your work apps for 10 minutes.
            """),
        HelpEntry("Guess sessions in apps without rules", """
            With activity rules on, a focused app you have not assigned can still start a session after \
            sustained use. Apps in disabled rules stay excluded. Turn this off to use rules only.
            """),
        HelpEntry("Start automatic session after", """
            How long you must be working before Daybook starts a session on its own. The session is then \
            counted back to when that work began, not to when you opened the Mac.
            """),
        HelpEntry("Count reading & AI tools with light typing", """
            Keeps Coding, Writing & AI and Design apps qualifying while you read or wait for an AI reply. \
            Browsers still pause a session when a video is playing.
            """),
        HelpEntry("Stop a paused automatic session after", """
            A session Daybook started by itself ends once it has been paused this long. If you set 10 \
            minutes, a 15-minute video ends it. Never keeps it paused until you come back.
            """)
    ]

    // MARK: - Activities

    static let appCategories: [HelpEntry] = [
        HelpEntry("App categories", """
            Daybook sorts every app you use by the kind of work it is, such as Coding or Chat & email. \
            Sessions and goals follow these categories.
            """),
        HelpEntry("New App Category", """
            Creates your own app category with its own name, colour, icon and assigned apps. Choose whether \
            its apps count towards Focus Score or carry a daily limit.
            """),
        HelpEntry("Recently used", """
            Shows apps you used in the past two weeks first, so you can change their category without \
            scrolling through every app on this Mac. Changed by you lists your overrides.
            """),
        HelpEntry("Use Daybook's choice", """
            Click an app's category to change it. The change applies to past days too. Use Daybook's choice \
            puts back the category Daybook picked.
            """)
    ]

    static let activityRules: [HelpEntry] = [
        HelpEntry("Use my activity rules", """
            Rules start named sessions in the apps you choose. Switching apps keeps the session name. \
            You can keep guessing for other work apps. Turning rules off restores your previous guessing setting.
            """)
    ]

    static let rules: [HelpEntry] = [
        HelpEntry("New Rule", """
            Opens a form for a new rule: its name, its apps and how long to wait. Click a rule to change \
            it. Its switch turns it on or off, and its … menu can also duplicate or delete it.
            """)
    ]

    static let ruleForm: [HelpEntry] = [
        HelpEntry("Activity name", """
            What the rule's sessions are called. The category beside it is where they are filed. Typing a \
            category's name, such as Meetings, picks that category for you.
            """),
        HelpEntry("Start after", """
            How long you must stay in one of the rule's apps before its session starts. If you set 3 \
            minutes, a 1-minute visit starts nothing. Custom takes 30 to 1,800 seconds.
            """),
        HelpEntry("Use this rule", """
            Shown for a new rule. Off, the rule is saved but starts nothing until you turn on the switch on \
            its card.
            """),
        HelpEntry("Running now", """
            Apps open on your Mac right now. Click one to add it to this rule.
            """),
        HelpEntry("All apps", """
            Every app on your Mac. Click an app to add it to the rule or take it out, or search for one by \
            name. Apps in the rule show under In this activity, where a click takes one out.
            """),
        HelpEntry("Add App…", """
            Choose an app that is not in the list, such as one kept outside your Applications folder.
            """),
        HelpEntry("Delete Rule", """
            Removes the rule after you confirm. Sessions it already started stay in your history.
            """)
    ]
}
