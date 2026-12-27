import Foundation

/// Read-only Daybook knowledge & live settings inspector for Ask Daybook's
/// `daybookGuide` tool. Answers any question about how Daybook counts time,
/// how features work, or what the user's current settings are—strictly from
/// live store state and real app rules, capped cleanly inside 1 KB.
enum AskDaybookGuide {
    static func lookup(topic rawTopic: String, store: SessionStore) -> AskLookupResult {
        let query = SearchWords.fold(rawTopic)
        let prefs = store.engine.store

        func settingsLink(_ section: SettingsSection, _ label: String, names: [String] = []) -> AskLink {
            AskLink(target: .settings(section.rawValue), label: label, role: .settings,
                    names: names.isEmpty ? [label, "Settings"] : names + ["Settings"])
        }

        func continuationGuide() -> AskLookupResult {
            let text = ContinuationPolicy.explanation
                + " The limit is fixed. After stopping work, choose Add Next Step to leave a reminder "
                + "in Focus and the menu bar, even the next day. It disappears when you dismiss it "
                + "or finish another stretch of that activity. "
                + "Open the session to edit or clear it independently of its notes."
            return AskLookupResult(text: AskFacts.capped(text), links: [settingsLink(.focus, "Settings · Sessions & Goals")])
        }

        if matches(query, anyOf: ["continuation", "start again", "next step"]) { return continuationGuide() }

        // 1. How app time vs focus time vs goal credit are counted.
        // Anchored so countdowns, site signal, and "why ..." questions about
        // pauses or break reminders reach their own guides below.
        let isSiteSignal = matches(query, anyOf: ["site signal", "browser tab", "remember site"])
        let isCountingQuestion = !isSiteSignal
            && !matches(query, anyOf: ["pomodoro", "pomo", "countdown"])
            && (matches(query, anyOf: ["app time", "browser time", "frontmost", "background", "top app",
                                       "difference", "math", "goal credit", "accuracy", "measure",
                                       "counted", "counting"])
                || matchesWord(query, anyOf: ["count", "counts", "front", "dia"]))
        if isCountingQuestion {
            let tracking = store.isTrackingEnabled ? "on" : "off"
            let idle = durationOrNever(prefs.idlePauseThreshold)
            let goal = DurationText.compact(prefs.dailyGoal)
            let text = "Daybook tracks three distinct numbers: "
                + "(1) App time counts only the single frontmost app window while you give keyboard/mouse input—background or side-by-side windows never accrue time, stretches stop and roll back to last input after 3m idle, hops under 5s are dropped, lock/sleep/system UI are excluded, opening Daybook itself does not interrupt the previous app, and app time updates live whether or not a focus session is running. "
                + "(2) Focus time counts timed focus sessions (excluding breaks, pauses, and away gaps). "
                + "(3) Daily goal credit counts focus time overlapping active app use (plus unattended agent time if enabled). "
                + "Current settings: Record app use is \(tracking); daily goal is \(goal); pause after no input is \(idle)."
            return AskLookupResult(
                text: AskFacts.capped(text),
                links: [settingsLink(.tracking, "Settings · Privacy & Data", names: ["Privacy & Data", "Record app use"]),
                        settingsLink(.focus, "Settings · Sessions & Goals", names: ["Sessions & Goals", "Sessions", "Daily goal"])])
        }

        // 2. Pomodoro timer, menu bar layout, coupling and rounds (checked before
        // Away and Breaks so "pomodoro countdown" and "pomodoro pause" land here,
        // while "break countdown" and "break rhythm" still route to Breaks below).
        if (matches(query, anyOf: ["pomodoro", "pomo"]) && !matches(query, anyOf: ["break rhythm", "working hour", "eye"]))
            || (matches(query, anyOf: ["countdown"]) && !matches(query, anyOf: ["break", "remind"])) {
            let preset = prefs.pomodoroPreset.pickerTitle
            let cycle = prefs.pomodoroCycleMode.title
            let menuBar = prefs.pomodoroMenuBarMode.title
            let format = prefs.pomodoroMenuBarFormat.title
            let icon = prefs.pomodoroMenuBarIcon.title
            let pause = prefs.pomodoroPauseBehavior.title
            let autoBreak = prefs.pomodoroAutoStartBreak ? "on" : "off"
            let autoNext = prefs.pomodoroAutoStartNextRound ? "on" : "off"
            let todayPomo = store.pomodoroStats(on: store.now())
            let todayNote = todayPomo.askSummarySentence.map { " Today: \($0)." } ?? ""
            let text = "Pomodoro layers a backwards countdown on top of any running focus session (or runs standalone) without changing how sessions are recorded. "
                + "Current settings: preset is \(preset) (\(cycle)); menu bar shows \(menuBar) in \(format) format with \(icon); "
                + "pause behaviour is \(pause); auto-start breaks is \(autoBreak); auto-start next round is \(autoNext).\(todayNote)"
            return AskLookupResult(
                text: AskFacts.capped(text),
                links: [settingsLink(.pomodoro, "Settings · Pomodoro", names: ["Pomodoro"])])
        }

        // 2b. Away, idle pauses, watching breaks, agent hand-off
        if matches(query, anyOf: ["away", "idle", "pause", "watch", "sleep", "lock", "agent", "hand off", "handoff"]) {
            let idle = durationOrNever(prefs.idlePauseThreshold)
            let prompt = durationOrNever(prefs.breakThreshold)
            let cap = durationOrNever(prefs.longAwayCap)
            let full = prefs.fullPromptAfter.map { $0 > 0 ? DurationText.compact($0) : "Never" } ?? "Never"
            let agent = agentPolicyLabel(prefs.agentQuietPolicy)
            let limit = durationOrNever(prefs.agentUnattendedLimit)
            #if MAS_BUILD
            let agentDetail = "Agent at work is \(agent) (unattended limit \(limit)). "
            #else
            let notices = prefs.noticesAppsAtWork ? "on" : "off"
            let agentDetail = "Agent at work is \(agent) (unattended limit \(limit); notice apps working by themselves is \(notices)). "
            #endif
            let text = "Away settings right now: Pause after no input is \(idle); Ask me after (away prompt) is \(prompt); "
                + "Stop session after is \(cap); Full-screen prompt after is \(full). "
                + agentDetail
                + "Short absences under the threshold pause quietly; longer absences ask whether to count as focus, record as a break, or leave uncounted—always undoable."
            return AskLookupResult(
                text: AskFacts.capped(text),
                links: [settingsLink(.away, "Settings · Away", names: ["Away"]),
                        settingsLink(.aiAgents, "Settings · AI & Agents", names: ["AI & Agents", "Agent at work"])])
        }

        // 3. Breaks, reminders, rhythms, working hours
        if matches(query, anyOf: ["break", "remind", "rhythm", "pomodoro", "working hour", "eye", "guard", "sound"]) {
            let reminders = prefs.remindersEnabled ? "on" : "off"
            let schedule = prefs.breakSchedule
            let rhythm = schedule.rhythm.title
            let workHours = schedule.workingHours != nil ? "on" : "off"
            let eyes = prefs.breakEyes ? "on" : "off"
            let guardText = prefs.breakGuardEnabled ? "on (after \(prefs.breakGuardMinutes)m)" : "off"
            let sound = prefs.breakOverSound ? "on" : "off"
            let menuCountdown = prefs.menuBarShowsBreakCountdown ? "on" : "off"
            let text = "Break settings right now: Break reminders are \(reminders); rhythm is \(rhythm); "
                + "working hours are \(workHours); 20-minute eye reminders are \(eyes); "
                + "long-stretch guard is \(guardText); break-over sound is \(sound); menu bar countdown is \(menuCountdown). "
                + "Reminders wait while you are in a call. "
                + "Recorded breaks do not count as focus and can be renamed or reclassified from the Today story."
            return AskLookupResult(
                text: AskFacts.capped(text),
                links: [settingsLink(.breaks, "Settings · Breaks", names: ["Breaks"])])
        }

        // 4. Goals, streaks, pace, milestones
        if matches(query, anyOf: ["goal", "streak", "pace", "award", "milestone", "reward"]) {
            let goal = DurationText.compact(prefs.dailyGoal)
            let streakMin = DurationText.compact(prefs.streakMinimum)
            let pace = "\(prefs.paceWindowDays) days"
            let rewards = prefs.rewardsEnabled ? "on" : "off"
            let extraGoals = prefs.dailyGoalItems.count
            let text = "Goal & streak settings right now: Daily focus goal is \(goal)"
                + (extraGoals > 0 ? " (plus \(extraGoals) custom category/app goal\(extraGoals == 1 ? "" : "s"))" : "")
                + "; streak counts a day after \(streakMin) of focus; usual pace compares against the last \(pace); "
                + "milestone celebrations are \(rewards). Daily goal credit counts focus time with recorded active app use."
            return AskLookupResult(
                text: AskFacts.capped(text),
                links: [settingsLink(.focus, "Settings · Sessions & Goals", names: ["Sessions & Goals", "Sessions", "Daily goal"])])
        }

        // "Continue" can also refer to a Pomodoro, a streak or counting time.
        // Give those topics their own guide before the general session action.
        if matchesWord(query, anyOf: ["continue"]) { return continuationGuide() }

        // 5. Sessions, automatic sessions, activity rules, categories, phases, timeline tree, edits/undo
        if matches(query, anyOf: ["session", "auto", "rule", "categor", "phase", "tree", "nested", "timeline",
                                  "split", "rename", "undo", "stretch"]) {
            let autoSummary: String
            switch prefs.automationMode {
            case .activityRules:
                autoSummary = prefs.guessUnassignedApps
                    ? "using activity rules and guessing for focused apps without rules"
                    : "driven by activity rules (guessing is off while activity rules are on)"
            case .legacyHeuristic:
                autoSummary = "on (guessing from the app in front; custom activity rules are off)"
            case .off:
                autoSummary = "off (custom activity rules are off)"
            }
            let autoStop = durationOrNever(prefs.autoSessionPauseLimit)
            let minRec = DurationText.precise(prefs.minimumRecordedSession)
            let defCat = prefs.defaultWorkType.displayName
            let overrides = store.purposeOverrides.values.compactMap(AppPurpose.init(rawValue:)).count
            let text = "Session settings right now: Default category is \(defCat); automatic sessions are \(autoSummary) "
                + "(stop paused auto session after \(autoStop)); "
                + "after Stop or Undo, nothing starts by itself until you have been away from your work apps for 10 minutes; "
                + "keep sessions longer than \(minRec). Continue is available for up to \(ContinuationPolicy.windowLabel). \(overrides) custom app category override\(overrides == 1 ? "" : "s"). "
                + "Renaming or recategorising a stretch edits only that stretch (detaching it if needed) with full Undo. "
                + "Opening a session on the Today spine expands its activity breakdown and chronological app tree."
            return AskLookupResult(
                text: AskFacts.capped(text),
                links: [settingsLink(.automatic, "Settings · Automation", names: ["Automation", "Automatic"]),
                        settingsLink(.appCategories, "Settings · App Categories", names: ["App Categories", "Session Categories"])])
        }

        // 6. Appearance, layout, menu bar, dock, Ask Daybook, shortcuts, haptics
        if matches(query, anyOf: ["appear", "dark", "light", "theme", "zoom", "densit", "compact", "menu bar",
                                  "dock", "shortcut", "hotkey", "ask", "panel", "sheet", "timestamp", "label",
                                  "expand", "quiet", "fold", "haptic", "login"]) {
            let appearance = appearanceLabel(prefs.appearanceRawValue)
            let density = prefs.interfaceDensityRawValue == "compact" ? "Compact" : "Comfortable"
            let zoom = "\(prefs.interfaceZoomPercent)%"
            let labels = prefs.showsTimelineLabels ? "on" : "off"
            let expand = prefs.expandsEntryDetails ? "on" : "off"
            let quiet = prefs.quietFold == 0 ? "Never" : "after \(prefs.quietFold) rows"
            let menuIcon = prefs.showsMenuBarIcon ? "on" : "off"
            let menuTime = prefs.menuBarShowsTime ? "on" : "off"
            let dock = dockModeLabel(prefs.dockIconModeRawValue)
            let askBtn = prefs.showsAskButton ? "shown" : "hidden"
            let askPlace = prefs.askPlacement == .panel ? "Side panel" : "Sheet"
            let text = "Appearance & General settings right now: Appearance is \(appearance); density is \(density); zoom is \(zoom); "
                + "Story timestamps are \(labels); expand entry details by default is \(expand); fold quiet stretches \(quiet). "
                + "Menu bar icon is \(menuIcon) (show time: \(menuTime)); Dock icon is \(dock); "
                + "Ask toolbar button is \(askBtn) and opens as \(askPlace)."
            return AskLookupResult(
                text: AskFacts.capped(text),
                links: [settingsLink(.appearance, "Settings · Appearance", names: ["Appearance"])])
        }

        // 7. Privacy, AI, site signal, backups, updates, data, hand-off
        #if MAS_BUILD
        let privacyKeywords = ["privacy", "data", "ai", "intelligence", "on-device", "local", "cloud",
                               "backup", "icloud", "version", "about", "support"]
        #else
        let privacyKeywords = ["privacy", "data", "ai", "intelligence", "on-device", "local", "cloud",
                               "site", "backup", "icloud", "update", "version", "sparkle", "lab"]
        #endif
        if matches(query, anyOf: privacyKeywords) {
            let tracking = store.isTrackingEnabled ? "on" : "off"
            let ai = prefs.useAppleIntelligence ? "on" : "off"
            #if MAS_BUILD
            let text = "Privacy & Data right now: Your sessions, app use, notes, and on-device AI stay locally on this Mac. "
                + "Only two optional things ever leave this Mac: iCloud Drive backups (if turned on) and Apple dictation when this Mac can't recognise your language locally. "
                + "Record app use is \(tracking); on-device AI (day notes, History search help, suggestions) is \(ai). "
                + "Backups live in Settings › Privacy & Data; version, release notes, privacy policy and diagnostics in Settings › About; agent hand-off in Settings › AI & Agents."
            return AskLookupResult(
                text: AskFacts.capped(text),
                links: [settingsLink(.tracking, "Settings · Privacy & Data", names: ["Privacy & Data"]),
                        settingsLink(.updates, "Settings · About", names: ["About"])])
            #else
            let text = "Privacy & Data right now: Your sessions, app use, notes, and on-device AI stay locally on this Mac. "
                + "Only three optional things ever leave this Mac: iCloud Drive backups (if turned on), version-only update checks, and Apple dictation when this Mac can't recognise your language locally. "
                + "Record app use is \(tracking); on-device AI (day notes, History search help, suggestions) is \(ai). "
                + "Backups and browser site signal live in Settings › Privacy & Data; updates in Settings › About & Updates; agent hand-off in Settings › AI & Agents."
            return AskLookupResult(
                text: AskFacts.capped(text),
                links: [settingsLink(.tracking, "Settings · Privacy & Data", names: ["Privacy & Data"]),
                        settingsLink(.updates, "Settings · About & Updates", names: ["About & Updates"])])
            #endif
        }

        // 8. Fallback: compact overview of all Daybook areas + current headline settings
        let goal = DurationText.compact(prefs.dailyGoal)
        let appearance = appearanceLabel(prefs.appearanceRawValue)
        let askPlace = prefs.askPlacement == .panel ? "Side panel" : "Sheet"
        let auto: String
        switch prefs.automationMode {
        case .activityRules:
            auto = prefs.guessUnassignedApps ? "on (activity rules and guessing for other work apps)" : "on (activity rules)"
        case .legacyHeuristic: auto = "on"
        case .off: auto = "off"
        }
        let reminders = prefs.remindersEnabled ? "on" : "off"
        let prompt = durationOrNever(prefs.breakThreshold)
        let text = "Daybook tracks focus sessions, live frontmost app time (paused after 3m idle), breaks, goals, streaks, and on-device insights—all locally on this Mac. "
            + "Current key settings: Daily goal \(goal), automatic sessions \(auto), away prompt \(prompt), break reminders \(reminders) (\(prefs.breakSchedule.rhythm.title)), "
            + "appearance \(appearance) (\(prefs.interfaceZoomPercent)% zoom), Ask opens in \(askPlace). "
            + "Ask about any specific setting or say what you want changed and I can offer a one-click Apply button."
        return AskLookupResult(
            text: AskFacts.capped(text),
            links: [settingsLink(.general, "Settings · General", names: ["General"])])
    }

    // MARK: - Formatting helpers

    private static func matches(_ foldedQuery: String, anyOf keywords: [String]) -> Bool {
        keywords.contains { foldedQuery.contains($0) }
    }

    private static func matchesWord(_ foldedQuery: String, anyOf keywords: [String]) -> Bool {
        keywords.contains { word in
            var start = foldedQuery.startIndex
            while let range = foldedQuery.range(of: word, range: start..<foldedQuery.endIndex) {
                let beforeOK = range.lowerBound == foldedQuery.startIndex
                    || !(foldedQuery[foldedQuery.index(before: range.lowerBound)].isLetter
                         || foldedQuery[foldedQuery.index(before: range.lowerBound)].isNumber)
                let afterOK = range.upperBound == foldedQuery.endIndex
                    || !(foldedQuery[range.upperBound].isLetter || foldedQuery[range.upperBound].isNumber)
                if beforeOK && afterOK { return true }
                start = range.upperBound
            }
            return false
        }
    }

    static func durationOrNever(_ seconds: TimeInterval) -> String {
        seconds <= 0 || FocusConstants.isNever(seconds) ? "Never" : DurationText.compact(seconds)
    }

    static func appearanceLabel(_ raw: String) -> String {
        switch raw {
        case "light": return "Light"
        case "dark": return "Dark"
        case "oled": return "OLED"
        default: return "System"
        }
    }

    static func dockModeLabel(_ raw: String) -> String {
        switch raw {
        case DockIconMode.always.rawValue: return "Always"
        case DockIconMode.never.rawValue: return "Never"
        default: return "While window is open"
        }
    }

    static func agentPolicyLabel(_ policy: AgentQuietPolicy) -> String {
        switch policy {
        case .trackSeparately: return "Track separately"
        case .countAsWork: return "Count as work"
        case .pauseQuietly: return "Pause quietly"
        case .ignore: return "Ignore"
        }
    }
}
