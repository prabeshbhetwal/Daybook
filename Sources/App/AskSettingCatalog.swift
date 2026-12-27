import Foundation

/// Read-only setting-change evaluator + explicit user-confirmed Apply/Undo
/// executor for Ask Daybook.
///
/// INVARIANT: `evaluate(setting:value:store:)` MUST NEVER mutate UserDefaults,
/// `PersistenceStore`, `SettingsModel`, or any archive. Changes take effect
/// strictly inside `apply(_:store:settings:)` / `undo(_:store:settings:)` after
/// the user clicks the confirmation card in `AskTurnView`.
enum AskSettingCatalog {
    private static let idleOptions: [TimeInterval] = [120, 300, 600, 900, 1_200, 1_800]
    private static let awayPromptOptions: [TimeInterval] = [300, 600, 900, 1_800, 3_600]
    private static let longAwayOptions: [TimeInterval] = [3_600, 7_200, 10_800, 14_400, 21_600, 28_800]
    private static let fullPromptOptions: [TimeInterval] = [1_200, 1_800, 2_700, 3_600, 5_400, 7_200]
    private static let autoStopOptions: [TimeInterval] = [300, 600, 900, 1_200, 1_800, 2_700, 3_600]
    private static let streakOptions: [TimeInterval] = [300, 600, 900, 1_500, 1_800, 2_700, 3_600]
    private static let minSessionOptions: [TimeInterval] = [10, 30, 60, 120, 300]
    private static let agentLimitOptions: [TimeInterval] = [1_800, 3_600, 7_200, 14_400]
    private static let quietFoldOptions: [Int] = [0, 2, 3, 5, 8]
    private static let paceWindowOptions: [Int] = [7, 14, 21, 30]
    private static let zoomOptions: [Int] = [80, 90, 100, 110, 120, 130, 140, 150, 160]

    // MARK: - Read-only proposal evaluation

    static func evaluate(setting rawSetting: String, value rawValue: String, store: SessionStore) -> AskLookupResult {
        let key = SearchWords.fold(rawSetting)
        let val = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let valFold = SearchWords.fold(val)
        let prefs = store.engine.store

        func settingsLink(_ section: SettingsSection, _ label: String) -> AskLink {
            AskLink(target: .settings(section.rawValue), label: "Settings · \(label)", role: .settings,
                    names: [label, "Settings"])
        }

        func openOnly(title: String, section: SettingsSection, sectionTitle: String, reason: String) -> AskLookupResult {
            let offer = AskSettingOffer(title: title, currentLabel: "", proposedLabel: "Open Settings · \(sectionTitle)",
                                        section: section.rawValue, sectionTitle: sectionTitle,
                                        kind: .openSettings(section: section.rawValue))
            return AskLookupResult(text: AskFacts.capped(reason),
                                   links: [settingsLink(section, sectionTitle)],
                                   offers: [offer])
        }

        func propose(idKey: String, title: String, section: SettingsSection, sectionTitle: String,
                     currentRaw: String, proposedRaw: String,
                     currentLabel: String, proposedLabel: String) -> AskLookupResult {
            if currentRaw == proposedRaw {
                return AskLookupResult(
                    text: AskFacts.capped("\(title) is already set to \(currentLabel)."),
                    links: [settingsLink(section, sectionTitle)])
            }
            let offer = AskSettingOffer(title: title,
                                        currentLabel: currentLabel,
                                        proposedLabel: proposedLabel,
                                        section: section.rawValue,
                                        sectionTitle: sectionTitle,
                                        kind: .change(key: idKey, proposedRaw: proposedRaw, previousRaw: currentRaw))
            return AskLookupResult(
                text: AskFacts.capped("Ready to change \(title) from \(currentLabel) to \(proposedLabel). Nothing changes until Apply is clicked below."),
                links: [settingsLink(section, sectionTitle)],
                offers: [offer])
        }

        func proposeAppPurpose(for matchedApp: (key: String, value: String)) -> AskLookupResult {
            let currentPurpose = store.appPurpose(matchedApp.key)
            let previousOverride = PurposeMap.override(for: matchedApp.key, in: store.purposeOverrides)?.rawValue ?? ""
            if valFold == "reset" || valFold == "default" || valFold == "auto" {
                return propose(idKey: "appPurpose:\(matchedApp.key)",
                               title: "\(matchedApp.value) category",
                               section: .appCategories, sectionTitle: "App Categories",
                               currentRaw: previousOverride, proposedRaw: "",
                               currentLabel: currentPurpose.displayName, proposedLabel: "Automatic default")
            }
            guard let nextPurpose = parseAppPurpose(valFold) else {
                let names = AppPurpose.allCases.map(\.displayName).joined(separator: ", ")
                return AskLookupResult(text: "App categories support: \(names), or Default.",
                                       links: [settingsLink(.appCategories, "App Categories")])
            }
            return propose(idKey: "appPurpose:\(matchedApp.key)",
                           title: "\(matchedApp.value) category",
                           section: .appCategories, sectionTitle: "App Categories",
                           currentRaw: previousOverride, proposedRaw: nextPurpose.rawValue,
                           currentLabel: currentPurpose.displayName, proposedLabel: nextPurpose.displayName)
        }

        if matches(key, ["continue window", "continuewindow", "continuation window", "offer to continue",
                         "continue and start again"]) || key == "continue" {
            return AskLookupResult(text: "The time limit is fixed. " + ContinuationPolicy.explanation,
                                   links: [settingsLink(.focus, "Sessions & Goals")])
        }

        // 0. Explicit per-app category overrides (checked first so app names like
        // Zoom, Docker, or Shortcuts are never hijacked by general setting matchers).
        let isDefaultSessionCategory = matches(key, ["default category", "new sessions start as",
                                                     "default work type", "session category"])
        if !isDefaultSessionCategory && matches(key, ["app category", "app purpose", "category", "purpose"]) {
            let appQuery = extractAppCategoryQuery(from: key)
            if !appQuery.isEmpty, let matchedApp = deterministicAppMatch(appQuery, in: store.historyAppNames) {
                return proposeAppPurpose(for: matchedApp)
            }
            let targetName = appQuery.isEmpty ? rawSetting : appQuery
            return openOnly(title: rawSetting.isEmpty ? "App categories" : rawSetting,
                            section: .appCategories, sectionTitle: "App Categories",
                            reason: "I couldn't find “\(targetName)” in your recorded apps. Manage app categories in Settings › App Categories.")
        }
        if !isDefaultSessionCategory,
           let exactApp = exactAppMatch(key, in: store.historyAppNames),
           valFold == "reset" || valFold == "default" || valFold == "auto" || parseAppPurpose(valFold) != nil {
            return proposeAppPurpose(for: exactApp)
        }

        // 1. Sensitive / system / privacy / complex settings -> Open Settings card only
        if matches(key, ["login", "open at login", "startup"]) {
            return openOnly(title: "Open at login", section: .general, sectionTitle: "General",
                            reason: "Open at login registers a macOS login item, so it must be toggled directly in Settings › General.")
        }
        if matchesWord(key, ["shortcut", "shortcuts", "hotkey", "hotkeys", "keyboard"]) {
            return openOnly(title: "Global shortcut", section: .keyboard, sectionTitle: "Keyboard",
                            reason: "The global keyboard shortcut needs a key-chord capture in Settings › Keyboard.")
        }
        #if MAS_BUILD
        if matches(key, ["haptic", "vibration", "trackpad"]) {
            return openOnly(title: "Haptic feedback", section: .haptics, sectionTitle: "Haptics",
                            reason: "Trackpad haptic feedback is configured in Settings › Haptics.")
        }
        #else
        if matches(key, ["haptic", "mx master", "vibration"]) {
            return openOnly(title: "Haptic feedback", section: .haptics, sectionTitle: "Haptics",
                            reason: "Haptic feedback can request macOS hardware permissions, so toggle it in Settings › Haptics.")
        }
        #endif
        if matches(key, ["record app", "tracking", "usage recording"]) {
            return openOnly(title: "Record app use", section: .tracking, sectionTitle: "Privacy & Data",
                            reason: "Record app use controls privacy and disables goals and rules when turned off, so change it in Settings › Privacy & Data.")
        }
        if matches(key, ["apple intelligence", "on-device ai", "on device ai"]) {
            return openOnly(title: "Use on-device AI", section: .aiAgents, sectionTitle: "AI & Agents",
                            reason: "On-device AI controls privacy features across Daybook, so change it in Settings › AI & Agents.")
        }
        #if !MAS_BUILD
        if matches(key, ["site signal", "browser tab", "remember site"]) {
            return openOnly(title: "Site signal", section: .tracking, sectionTitle: "Privacy & Data",
                            reason: "Site signal requires explicit browser consent and Accessibility permissions in Settings › Privacy & Data.")
        }
        #endif
        if matches(key, ["backup", "icloud"]) {
            return openOnly(title: "Automatic backups", section: .data, sectionTitle: "Privacy & Data",
                            reason: "Backup schedules, folders, and pruning affect your saved archives, so configure them in Settings › Privacy & Data.")
        }
        #if !MAS_BUILD
        if matches(key, ["update", "sparkle"]) {
            return openOnly(title: "Updates", section: .updates, sectionTitle: "About & Updates",
                            reason: "Automatic update settings are managed in Settings › About & Updates.")
        }
        #endif
        if matches(key, ["hand off", "handoff"]) || matchesWord(key, ["labs"]) {
            return openOnly(title: "Hand off to agent", section: .labs, sectionTitle: "AI & Agents",
                            reason: "Hand off to agent is configured in Settings › AI & Agents.")
        }
        if matches(key, ["activity rule"]) {
            return openOnly(title: "Activity rules", section: .activities, sectionTitle: "Automation",
                            reason: "Activity rules and rule automation are managed in Settings › Automation.")
        }

        // 1b. Pomodoro timer settings (checked before General menu-bar & Break matchers so
        // Pomodoro keys like "pomodoro menu bar icon", "pomodoro cycle mode", or
        // "pomodoro countdown" never hijack into General or Break rhythm).
        if matches(key, ["pomodoro menu bar icon", "pomodoro icon", "pomodoro ring"]) {
            let target: PomodoroMenuBarIcon?
            if valFold.contains("deplet") || valFold.contains("pomodoro ring") {
                target = .depletingPomodoroRing
            } else if valFold.contains("goal") || valFold.contains("timer") {
                target = .goalRingAndTimerMark
            } else {
                target = nil
            }
            guard let target else {
                return AskLookupResult(text: "Pomodoro menu bar icon supports Goal ring + timer or Pomodoro ring.",
                                       links: [settingsLink(.pomodoro, "Pomodoro")])
            }
            return propose(idKey: "pomodoroMenuBarIcon", title: "Pomodoro menu bar icon", section: .pomodoro, sectionTitle: "Pomodoro",
                           currentRaw: prefs.pomodoroMenuBarIcon.rawValue, proposedRaw: target.rawValue,
                           currentLabel: prefs.pomodoroMenuBarIcon.title, proposedLabel: target.title)
        }

        if matches(key, ["pomodoro menu bar", "pomodoro display", "pomodoro layout", "pomodoro side"]) {
            let target: PomodoroMenuBarMode?
            if valFold.contains("session only") || valFold.contains("hide") || valFold == "off" {
                target = .sessionOnly
            } else if valFold.contains("pomodoro only") || valFold.contains("replace") {
                target = .pomodoroOnly
            } else if valFold.contains("pomodoro left") || (valFold.contains("left") && !valFold.contains("session left")) {
                target = .pomodoroLeftSessionRight
            } else if valFold.contains("session left") || valFold.contains("right") || valFold.contains("both") || valFold.contains("side") {
                target = .sessionLeftPomodoroRight
            } else {
                target = nil
            }
            guard let target else {
                return AskLookupResult(text: "Pomodoro menu bar display supports Pomodoro only, Pomodoro · Session, Session · Pomodoro, or Session only.",
                                       links: [settingsLink(.pomodoro, "Pomodoro")])
            }
            return propose(idKey: "pomodoroMenuBarMode", title: "Pomodoro in menu bar", section: .pomodoro, sectionTitle: "Pomodoro",
                           currentRaw: prefs.pomodoroMenuBarMode.rawValue, proposedRaw: target.rawValue,
                           currentLabel: prefs.pomodoroMenuBarMode.title, proposedLabel: target.title)
        }

        if matches(key, ["pomodoro format", "countdown format"]) {
            let target: PomodoroMenuBarFormat?
            if valFold.contains("second") || valFold.contains("24:35") || valFold.contains("mm:ss") {
                target = .minutesAndSeconds
            } else if valFold.contains("minute") || valFold.contains("calm") || valFold.contains("25m") {
                target = .calmMinutes
            } else {
                target = nil
            }
            guard let target else {
                return AskLookupResult(text: "Pomodoro countdown format supports 24:35 (minutes and seconds) or 25m (calm minutes).",
                                       links: [settingsLink(.pomodoro, "Pomodoro")])
            }
            return propose(idKey: "pomodoroMenuBarFormat", title: "Pomodoro countdown format", section: .pomodoro, sectionTitle: "Pomodoro",
                           currentRaw: prefs.pomodoroMenuBarFormat.rawValue, proposedRaw: target.rawValue,
                           currentLabel: prefs.pomodoroMenuBarFormat.title, proposedLabel: target.title)
        }

        if matches(key, ["pomodoro preset"]) {
            let target: PomodoroPreset?
            if valFold.contains("classic") || valFold.contains("25") { target = .classic }
            else if valFold.contains("extend") || valFold.contains("50") { target = .extended }
            else if valFold.contains("sprint") || valFold.contains("15") { target = .sprint }
            else if valFold.contains("custom") { target = .custom }
            else { target = nil }
            guard let target else {
                return AskLookupResult(text: "Pomodoro preset supports Classic (25/5), Extended (50/10), Short sprint (15/3), or Custom.",
                                       links: [settingsLink(.pomodoro, "Pomodoro")])
            }
            return propose(idKey: "pomodoroPreset", title: "Pomodoro preset", section: .pomodoro, sectionTitle: "Pomodoro",
                           currentRaw: prefs.pomodoroPreset.rawValue, proposedRaw: target.rawValue,
                           currentLabel: prefs.pomodoroPreset.pickerTitle, proposedLabel: target.pickerTitle)
        }

        if matches(key, ["pomodoro auto-start break", "pomodoro auto start break", "auto-start break", "auto start break"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Auto-start breaks supports On or Off.", links: [settingsLink(.pomodoro, "Pomodoro")])
            }
            return propose(idKey: "pomodoroAutoStartBreak", title: "Auto-start breaks", section: .pomodoro, sectionTitle: "Pomodoro",
                           currentRaw: flagRaw(prefs.pomodoroAutoStartBreak), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.pomodoroAutoStartBreak), proposedLabel: flagLabel(flag))
        }

        if matches(key, ["pomodoro auto-start next", "auto-start next round", "auto start next round"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Auto-start next round supports On or Off.", links: [settingsLink(.pomodoro, "Pomodoro")])
            }
            return propose(idKey: "pomodoroAutoStartNextRound", title: "Auto-start next round after break", section: .pomodoro, sectionTitle: "Pomodoro",
                           currentRaw: flagRaw(prefs.pomodoroAutoStartNextRound), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.pomodoroAutoStartNextRound), proposedLabel: flagLabel(flag))
        }

        if matches(key, ["pomodoro sound", "round end sound"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Pomodoro round-end sound supports On or Off.", links: [settingsLink(.pomodoro, "Pomodoro")])
            }
            return propose(idKey: "pomodoroWorkEndSound", title: "Play a sound when a round ends", section: .pomodoro, sectionTitle: "Pomodoro",
                           currentRaw: flagRaw(prefs.pomodoroWorkEndSound), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.pomodoroWorkEndSound), proposedLabel: flagLabel(flag))
        }

        if matchesWord(key, ["pomodoro", "pomo"]) && !matches(key, ["break rhythm", "rhythm"]) {
            return openOnly(title: rawSetting.isEmpty ? "Pomodoro" : rawSetting,
                            section: .pomodoro, sectionTitle: "Pomodoro",
                            reason: "Configure “\(rawSetting.isEmpty ? "Pomodoro" : rawSetting)” in Settings › Pomodoro.")
        }

        // 2. Safe, reversible settings
        if matches(key, ["daily goal", "focus goal", "goal"]) {
            guard let seconds = parseDuration(valFold),
                  let snapped = nearest(seconds, in: FocusConstants.dailyGoalOptions) else {
                return AskLookupResult(text: "Daily goal supports 30m to 12h (e.g. 2h, 4h, 5h, 6h). Ask which target the user wants.",
                                       links: [settingsLink(.focus, "Sessions & Goals")])
            }
            return propose(idKey: "dailyGoal", title: "Daily goal", section: .focus, sectionTitle: "Sessions & Goals",
                           currentRaw: String(Int(prefs.dailyGoal)), proposedRaw: String(Int(snapped)),
                           currentLabel: DurationText.compact(prefs.dailyGoal), proposedLabel: DurationText.compact(snapped))
        }

        if matches(key, ["appearance", "theme", "dark mode", "light mode", "oled", "pitch black", "true black"]) {
            let target: AppearancePreference?
            if valFold.contains("oled") || valFold.contains("pitch black") || valFold.contains("true black") { target = .oled }
            else if valFold.contains("dark") { target = .dark }
            else if valFold.contains("light") { target = .light }
            else if valFold.contains("system") || valFold.contains("auto") { target = .system }
            else if let flag = parseBool(valFold) {
                if matches(key, ["oled", "pitch black", "true black"]) { target = flag ? .oled : .dark }
                else if matches(key, ["dark mode", "dark"]) { target = flag ? .dark : .light }
                else if matches(key, ["light mode", "light"]) { target = flag ? .light : .dark }
                else { target = nil }
            } else { target = nil }
            guard let target else {
                return AskLookupResult(text: "Appearance supports System, Light, Dark, or OLED.",
                                       links: [settingsLink(.appearance, "Appearance")])
            }
            return propose(idKey: "appearance", title: "Appearance", section: .appearance, sectionTitle: "Appearance",
                           currentRaw: prefs.appearanceRawValue, proposedRaw: target.rawValue,
                           currentLabel: AskDaybookGuide.appearanceLabel(prefs.appearanceRawValue),
                           proposedLabel: AskDaybookGuide.appearanceLabel(target.rawValue))
        }

        if matches(key, ["density", "compact", "comfortable"]) {
            let target: InterfaceDensity?
            if valFold.contains("compact") { target = .compact }
            else if valFold.contains("comfort") || valFold.contains("normal") || valFold.contains("regular") { target = .comfortable }
            else if let flag = parseBool(valFold) {
                if matches(key, ["compact"]) { target = flag ? .compact : .comfortable }
                else if matches(key, ["comfortable"]) { target = flag ? .comfortable : .compact }
                else { target = nil }
            } else { target = nil }
            guard let target else {
                return AskLookupResult(text: "Interface density supports Comfortable or Compact.",
                                       links: [settingsLink(.appearance, "Appearance")])
            }
            return propose(idKey: "density", title: "Interface density", section: .appearance, sectionTitle: "Appearance",
                           currentRaw: prefs.interfaceDensityRawValue, proposedRaw: target.rawValue,
                           currentLabel: prefs.interfaceDensityRawValue == "compact" ? "Compact" : "Comfortable",
                           proposedLabel: target == .compact ? "Compact" : "Comfortable")
        }

        if matchesWord(key, ["zoom", "scale", "text size"]) {
            guard let pct = parseZoomPercent(valFold), let snapped = nearestInt(pct, in: zoomOptions) else {
                return AskLookupResult(text: "Zoom supports 80% to 160% in 10% steps (e.g. 90%, 100%, 110%, 120%).",
                                       links: [settingsLink(.appearance, "Appearance")])
            }
            return propose(idKey: "zoom", title: "Interface zoom", section: .appearance, sectionTitle: "Appearance",
                           currentRaw: "\(prefs.interfaceZoomPercent)", proposedRaw: "\(snapped)",
                           currentLabel: "\(prefs.interfaceZoomPercent)%", proposedLabel: "\(snapped)%")
        }

        if matches(key, ["ask placement", "open ask", "side panel", "ask panel", "ask sheet"]) {
            let target: AskPlacement?
            if valFold.contains("panel") || valFold.contains("side") { target = .panel }
            else if valFold.contains("sheet") { target = .sheet }
            else if let flag = parseBool(valFold) {
                if matches(key, ["side panel", "ask panel", "panel"]) { target = flag ? .panel : .sheet }
                else if matches(key, ["ask sheet", "sheet"]) { target = flag ? .sheet : .panel }
                else { target = nil }
            } else { target = nil }
            guard let target else {
                return AskLookupResult(text: "Open Ask in supports Sheet or Side panel.",
                                       links: [settingsLink(.aiAgents, "AI & Agents")])
            }
            return propose(idKey: "askPlacement", title: "Open Ask in", section: .aiAgents, sectionTitle: "AI & Agents",
                           currentRaw: prefs.askPlacement.rawValue, proposedRaw: target.rawValue,
                           currentLabel: prefs.askPlacement == .panel ? "Side panel" : "Sheet",
                           proposedLabel: target == .panel ? "Side panel" : "Sheet")
        }

        if matches(key, ["ask button", "show ask"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Show Ask in toolbar supports On or Off.", links: [settingsLink(.aiAgents, "AI & Agents")])
            }
            return propose(idKey: "showsAskButton", title: "Show Ask in toolbar", section: .aiAgents, sectionTitle: "AI & Agents",
                           currentRaw: flagRaw(prefs.showsAskButton), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.showsAskButton), proposedLabel: flagLabel(flag))
        }

        if matches(key, ["timeline label", "story timestamp", "timestamp"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Show Story timestamps supports On or Off.", links: [settingsLink(.story, "Story & History")])
            }
            return propose(idKey: "showsTimelineLabels", title: "Show Story timestamps", section: .story, sectionTitle: "Story & History",
                           currentRaw: flagRaw(prefs.showsTimelineLabels), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.showsTimelineLabels), proposedLabel: flagLabel(flag))
        }

        if matches(key, ["expand entry", "expand detail", "expand by default"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Expand entry details by default supports On or Off.", links: [settingsLink(.story, "Story & History")])
            }
            return propose(idKey: "expandsEntryDetails", title: "Expand entry details by default", section: .story, sectionTitle: "Story & History",
                           currentRaw: flagRaw(prefs.expandsEntryDetails), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.expandsEntryDetails), proposedLabel: flagLabel(flag))
        }

        if matches(key, ["quiet fold", "fold quiet"]) {
            let parsed: Int? = valFold.contains("never") || valFold == "off" || valFold == "0" ? 0 : Int(valFold.filter(\.isNumber))
            guard let parsed, let snapped = nearestInt(parsed, in: quietFoldOptions) else {
                return AskLookupResult(text: "Fold quiet stretches supports Never, 2, 3, 5, or 8 rows.", links: [settingsLink(.story, "Story & History")])
            }
            return propose(idKey: "quietFold", title: "Fold quiet stretches", section: .story, sectionTitle: "Story & History",
                           currentRaw: "\(prefs.quietFold)", proposedRaw: "\(snapped)",
                           currentLabel: prefs.quietFold == 0 ? "Never" : "After \(prefs.quietFold) rows",
                           proposedLabel: snapped == 0 ? "Never" : "After \(snapped) rows")
        }

        if matches(key, ["menu bar time", "session time in the menu bar"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Show session time in menu bar supports On or Off.", links: [settingsLink(.general, "General")])
            }
            return propose(idKey: "menuBarShowsTime", title: "Show session time in menu bar", section: .general, sectionTitle: "General",
                           currentRaw: flagRaw(prefs.menuBarShowsTime), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.menuBarShowsTime), proposedLabel: flagLabel(flag))
        }

        if matches(key, ["menu bar icon"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Show icon in menu bar supports On or Off.", links: [settingsLink(.general, "General")])
            }
            let current = prefs.showsMenuBarIcon
            if current == flag {
                return AskLookupResult(
                    text: AskFacts.capped("Show icon in menu bar is already set to \(flagLabel(current))."),
                    links: [settingsLink(.general, "General")])
            }
            // Capture the current dockIconMode so Undo restores it after hiding the menu bar icon forced Dock to Always.
            let currentRaw = "\(flagRaw(current)):\(prefs.dockIconModeRawValue)"
            let proposedRaw = flagRaw(flag)
            return propose(idKey: "showsMenuBarIcon", title: "Show icon in menu bar", section: .general, sectionTitle: "General",
                           currentRaw: currentRaw, proposedRaw: proposedRaw,
                           currentLabel: flagLabel(current),
                           proposedLabel: flag ? "On" : "Off, with the Dock icon always shown")
        }

        if matchesWord(key, ["dock", "dock icon", "dock mode"]) {
            guard prefs.showsMenuBarIcon else {
                return AskLookupResult(
                    text: "Dock icon stays Always while the menu bar icon is hidden. Turn Show icon in menu bar on in Settings › General first.",
                    links: [settingsLink(.general, "General")])
            }
            let target: DockIconMode?
            if valFold.contains("always") { target = .always }
            else if valFold.contains("never") || valFold.contains("hide") { target = .never }
            else if valFold.contains("window") || valFold.contains("open") { target = .whileWindowOpen }
            else if let flag = parseBool(valFold) { target = flag ? .always : .never }
            else { target = nil }
            guard let target else {
                return AskLookupResult(text: "Dock icon supports While window is open, Always, or Never.", links: [settingsLink(.general, "General")])
            }
            return propose(idKey: "dockIconMode", title: "Dock icon", section: .general, sectionTitle: "General",
                           currentRaw: prefs.dockIconModeRawValue, proposedRaw: target.rawValue,
                           currentLabel: AskDaybookGuide.dockModeLabel(prefs.dockIconModeRawValue),
                           proposedLabel: AskDaybookGuide.dockModeLabel(target.rawValue))
        }

        if matches(key, ["idle pause", "pause after no input", "no input"]) {
            guard let snapped = resolveDurationOrNever(valFold, in: idleOptions, neverValue: FocusConstants.never) else {
                return AskLookupResult(text: "Pause after no input supports 2m, 5m, 10m, 15m, 20m, 30m, or Never.", links: [settingsLink(.away, "Away")])
            }
            return propose(idKey: "idlePauseThreshold", title: "Pause after no input", section: .away, sectionTitle: "Away",
                           currentRaw: String(Int(prefs.idlePauseThreshold)), proposedRaw: String(Int(snapped)),
                           currentLabel: AskDaybookGuide.durationOrNever(prefs.idlePauseThreshold),
                           proposedLabel: AskDaybookGuide.durationOrNever(snapped))
        }

        // Specific full-screen prompt matcher must run before the broad "away prompt" matcher.
        if matches(key, ["full screen prompt", "full-screen prompt", "full prompt", "full screen away", "full-screen away"]) {
            guard let snapped = resolveDurationOrNever(valFold, in: fullPromptOptions, neverValue: 0) else {
                return AskLookupResult(text: "Full-screen prompt after supports 20m, 30m, 45m, 60m, 90m, 120m, or Never.", links: [settingsLink(.away, "Away")])
            }
            let current = prefs.fullPromptAfter ?? 0
            return propose(idKey: "fullPromptAfter", title: "Full-screen prompt after", section: .away, sectionTitle: "Away",
                           currentRaw: String(Int(current)), proposedRaw: String(Int(snapped)),
                           currentLabel: AskDaybookGuide.durationOrNever(current),
                           proposedLabel: AskDaybookGuide.durationOrNever(snapped))
        }

        if matches(key, ["away prompt", "ask me after", "break threshold", "away threshold"]) {
            guard let snapped = resolveDurationOrNever(valFold, in: awayPromptOptions, neverValue: FocusConstants.never) else {
                return AskLookupResult(text: "Ask me after (away prompt) supports 5m, 10m, 15m, 30m, 60m, or Never.", links: [settingsLink(.away, "Away")])
            }
            return propose(idKey: "breakThreshold", title: "Ask me after (away prompt)", section: .away, sectionTitle: "Away",
                           currentRaw: String(Int(prefs.breakThreshold)), proposedRaw: String(Int(snapped)),
                           currentLabel: AskDaybookGuide.durationOrNever(prefs.breakThreshold),
                           proposedLabel: AskDaybookGuide.durationOrNever(snapped))
        }

        if matches(key, ["long away", "stop session after"]) {
            guard let snapped = resolveDurationOrNever(valFold, in: longAwayOptions, neverValue: FocusConstants.never) else {
                return AskLookupResult(text: "Stop session after supports 1h, 2h, 3h, 4h, 6h, 8h, or Never.", links: [settingsLink(.away, "Away")])
            }
            return propose(idKey: "longAwayCap", title: "Stop session after", section: .away, sectionTitle: "Away",
                           currentRaw: String(Int(prefs.longAwayCap)), proposedRaw: String(Int(snapped)),
                           currentLabel: AskDaybookGuide.durationOrNever(prefs.longAwayCap),
                           proposedLabel: AskDaybookGuide.durationOrNever(snapped))
        }

        if matches(key, ["agent quiet", "agent at work", "agent policy"]) {
            let target: AgentQuietPolicy?
            if valFold.contains("separat") { target = .trackSeparately }
            else if valFold.contains("count") || valFold.contains("work") { target = .countAsWork }
            else if valFold.contains("pause") || valFold.contains("quiet") { target = .pauseQuietly }
            else if valFold.contains("ignore") || valFold == "off" { target = .ignore }
            else { target = nil }
            guard let target else {
                return AskLookupResult(text: "Agent at work supports Track separately, Count as work, Pause quietly, or Ignore.", links: [settingsLink(.aiAgents, "AI & Agents")])
            }
            return propose(idKey: "agentQuietPolicy", title: "Agent at work", section: .aiAgents, sectionTitle: "AI & Agents",
                           currentRaw: prefs.agentQuietPolicy.rawValue, proposedRaw: target.rawValue,
                           currentLabel: AskDaybookGuide.agentPolicyLabel(prefs.agentQuietPolicy),
                           proposedLabel: AskDaybookGuide.agentPolicyLabel(target))
        }

        if matches(key, ["agent limit", "unattended agent"]) {
            guard let snapped = resolveDurationOrNever(valFold, in: agentLimitOptions, neverValue: FocusConstants.never) else {
                return AskLookupResult(text: "Unattended agent limit supports 30m, 1h, 2h, 4h, or No limit.", links: [settingsLink(.aiAgents, "AI & Agents")])
            }
            let currentLabel = (prefs.agentUnattendedLimit <= 0 || FocusConstants.isNever(prefs.agentUnattendedLimit))
                ? "No limit" : DurationText.compact(prefs.agentUnattendedLimit)
            let proposedLabel = (snapped <= 0 || FocusConstants.isNever(snapped))
                ? "No limit" : DurationText.compact(snapped)
            return propose(idKey: "agentUnattendedLimit", title: "Unattended agent limit", section: .aiAgents, sectionTitle: "AI & Agents",
                           currentRaw: String(Int(prefs.agentUnattendedLimit)), proposedRaw: String(Int(snapped)),
                           currentLabel: currentLabel, proposedLabel: proposedLabel)
        }

        // Specific auto-session pause limit matcher must run before the broad "automatic session" matcher.
        if matches(key, ["stop a paused automatic", "stop paused automatic", "paused automatic session", "automatic pause", "auto pause"]) {
            guard let snapped = resolveDurationOrNever(valFold, in: autoStopOptions, neverValue: FocusConstants.never) else {
                return AskLookupResult(text: "Stop paused automatic session after supports 5m, 10m, 15m, 20m, 30m, 45m, 60m, or Never.", links: [settingsLink(.automatic, "Automation")])
            }
            return propose(idKey: "autoSessionPauseLimit", title: "Stop paused automatic session after", section: .automatic, sectionTitle: "Automation",
                           currentRaw: String(Int(prefs.autoSessionPauseLimit)), proposedRaw: String(Int(snapped)),
                           currentLabel: AskDaybookGuide.durationOrNever(prefs.autoSessionPauseLimit),
                           proposedLabel: AskDaybookGuide.durationOrNever(snapped))
        }

        if matches(key, ["auto session", "automatic session", "guess session"]) {
            if prefs.activityRuleAutomationEnabled {
                return openOnly(title: "Automatic sessions", section: .activities, sectionTitle: "Automation",
                                reason: prefs.guessUnassignedApps
                                    ? "Activity rules and guessing for unassigned work apps are on. Manage both in Settings › Automation."
                                    : "Only apps in enabled activity rules can start sessions. Manage rules and guessing in Settings › Automation.")
            }
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Automatic sessions supports On or Off.", links: [settingsLink(.automatic, "Automation")])
            }
            return propose(idKey: "autoSessionsEnabled", title: "Automatic sessions", section: .automatic, sectionTitle: "Automation",
                           currentRaw: flagRaw(prefs.autoSessionsEnabled), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.autoSessionsEnabled), proposedLabel: flagLabel(flag))
        }

        // Specific eye-reminder matcher must run before the broad "reminders" matcher.
        if matches(key, ["eye reminder", "eyes"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "20-minute eye reminders supports On or Off.", links: [settingsLink(.breaks, "Breaks")])
            }
            return propose(idKey: "breakEyes", title: "20-minute eye reminders", section: .breaks, sectionTitle: "Breaks",
                           currentRaw: flagRaw(prefs.breakEyes), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.breakEyes), proposedLabel: flagLabel(flag))
        }

        if matches(key, ["break reminder", "remind me to take breaks", "reminders"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Break reminders supports On or Off.", links: [settingsLink(.breaks, "Breaks")])
            }
            return propose(idKey: "remindersEnabled", title: "Break reminders", section: .breaks, sectionTitle: "Breaks",
                           currentRaw: flagRaw(prefs.remindersEnabled), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.remindersEnabled), proposedLabel: flagLabel(flag))
        }

        if matches(key, ["break rhythm", "rhythm"]) {
            let target: BreakPreset?
            if valFold.contains("pomodoro") { target = .pomodoro }
            else if valFold.contains("steady") { target = .steady }
            else if valFold.contains("deep") { target = .deepWork }
            else if valFold.contains("flow") { target = .flow }
            else { target = nil }
            guard let target else {
                return AskLookupResult(text: "Break rhythm supports Steady (50/5), Pomodoro, Deep work, or Flow.", links: [settingsLink(.breaks, "Breaks")])
            }
            return propose(idKey: "breakRhythm", title: "Break rhythm", section: .breaks, sectionTitle: "Breaks",
                           currentRaw: prefs.breakSchedule.rhythm.rawValue, proposedRaw: target.rawValue,
                           currentLabel: prefs.breakSchedule.rhythm.title, proposedLabel: target.title)
        }

        if matches(key, ["working hour"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Working hours supports On or Off (configure exact hours in Settings › Breaks).", links: [settingsLink(.breaks, "Breaks")])
            }
            let existing = prefs.breakSchedule.workingHours
            let current = existing != nil
            if current == flag {
                return AskLookupResult(
                    text: AskFacts.capped("Working hours is already set to \(flagLabel(current))."),
                    links: [settingsLink(.breaks, "Breaks")])
            }
            // Encode exact start/end minutes so Undo restores custom WorkingHours rather than overwriting with 08:00–18:00.
            let currentRaw = workingHoursRaw(existing)
            let proposedRaw = flag ? "on:\(8 * 60):\(18 * 60)" : "off"
            return propose(idKey: "workingHoursEnabled", title: "Working hours", section: .breaks, sectionTitle: "Breaks",
                           currentRaw: currentRaw, proposedRaw: proposedRaw,
                           currentLabel: workingHoursLabel(existing),
                           proposedLabel: workingHoursLabel(flag ? WorkingHours(fromMinute: 8 * 60, toMinute: 18 * 60) : nil))
        }

        if matches(key, ["long-stretch guard", "long stretch guard", "break guard"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Long-stretch guard supports On or Off.", links: [settingsLink(.breaks, "Breaks")])
            }
            return propose(idKey: "breakGuardEnabled", title: "Long-stretch guard", section: .breaks, sectionTitle: "Breaks",
                           currentRaw: flagRaw(prefs.breakGuardEnabled), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.breakGuardEnabled), proposedLabel: flagLabel(flag))
        }

        if matches(key, ["break sound", "break-over sound", "break over sound"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Break-over sound supports On or Off.", links: [settingsLink(.breaks, "Breaks")])
            }
            return propose(idKey: "breakOverSound", title: "Break-over sound", section: .breaks, sectionTitle: "Breaks",
                           currentRaw: flagRaw(prefs.breakOverSound), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.breakOverSound), proposedLabel: flagLabel(flag))
        }

        if matches(key, ["streak"]) {
            guard let seconds = parseDuration(valFold), let snapped = nearest(seconds, in: streakOptions) else {
                return AskLookupResult(text: "Streak minimum supports 5m, 10m, 15m, 25m, 30m, 45m, or 60m.", links: [settingsLink(.focus, "Sessions & Goals")])
            }
            return propose(idKey: "streakMinimum", title: "Streak minimum", section: .focus, sectionTitle: "Sessions & Goals",
                           currentRaw: String(Int(prefs.streakMinimum)), proposedRaw: String(Int(snapped)),
                           currentLabel: DurationText.compact(prefs.streakMinimum), proposedLabel: DurationText.compact(snapped))
        }

        if matches(key, ["pace window", "usual pace"]) {
            guard let days = Int(valFold.filter(\.isNumber)), let snapped = nearestInt(days, in: paceWindowOptions) else {
                return AskLookupResult(text: "Usual pace window supports 7, 14, 21, or 30 days.", links: [settingsLink(.focus, "Sessions & Goals")])
            }
            return propose(idKey: "paceWindowDays", title: "Usual pace window", section: .focus, sectionTitle: "Sessions & Goals",
                           currentRaw: "\(prefs.paceWindowDays)", proposedRaw: "\(snapped)",
                           currentLabel: "\(prefs.paceWindowDays) days", proposedLabel: "\(snapped) days")
        }

        if matches(key, ["milestone", "celebrat", "reward"]) {
            guard let flag = parseBool(valFold) else {
                return AskLookupResult(text: "Celebrate milestones supports On or Off.", links: [settingsLink(.focus, "Sessions & Goals")])
            }
            return propose(idKey: "rewardsEnabled", title: "Celebrate milestones", section: .focus, sectionTitle: "Sessions & Goals",
                           currentRaw: flagRaw(prefs.rewardsEnabled), proposedRaw: flagRaw(flag),
                           currentLabel: flagLabel(prefs.rewardsEnabled), proposedLabel: flagLabel(flag))
        }

        if matches(key, ["minimum session", "keep sessions longer"]) {
            guard let seconds = parseDuration(valFold), let snapped = nearest(seconds, in: minSessionOptions) else {
                return AskLookupResult(text: "Keep sessions longer than supports 10s, 30s, 1m, 2m, or 5m.", links: [settingsLink(.focus, "Sessions & Goals")])
            }
            return propose(idKey: "minimumRecordedSession", title: "Keep sessions longer than", section: .focus, sectionTitle: "Sessions & Goals",
                           currentRaw: String(Int(prefs.minimumRecordedSession)), proposedRaw: String(Int(snapped)),
                           currentLabel: DurationText.precise(prefs.minimumRecordedSession), proposedLabel: DurationText.precise(snapped))
        }

        if matches(key, ["default category", "new sessions start as", "default work type"]) {
            guard let matched = WorkType.startable.first(where: { SearchWords.fold($0.displayName).contains(valFold) || SearchWords.fold($0.rawValue) == valFold }) else {
                let choices = WorkType.startable.map(\.displayName).joined(separator: ", ")
                return AskLookupResult(text: "New sessions can start as: \(choices).", links: [settingsLink(.focus, "Sessions & Goals")])
            }
            return propose(idKey: "defaultWorkType", title: "New sessions start as", section: .focus, sectionTitle: "Sessions & Goals",
                           currentRaw: prefs.defaultWorkType.rawValue, proposedRaw: matched.rawValue,
                           currentLabel: prefs.defaultWorkType.displayName, proposedLabel: matched.displayName)
        }

        // 3. Per-app category override fallback (e.g. setting: "Dia", value: "research")
        let appQuery = extractAppCategoryQuery(from: key)
        if !appQuery.isEmpty,
           let matchedApp = deterministicAppMatch(appQuery, in: store.historyAppNames) {
            return proposeAppPurpose(for: matchedApp)
        }

        // Fallback: open General Settings
        return openOnly(title: rawSetting.isEmpty ? "Daybook Settings" : rawSetting,
                        section: .general, sectionTitle: "General",
                        reason: "I couldn't match “\(rawSetting)” to a direct one-click setting. Open Settings to adjust it there.")
    }

    // MARK: - Explicit user-confirmed Apply / Undo

    /// Whether the setting still has the value a card was made from (or set),
    /// so a card left in the chat cannot overwrite a newer choice.
    static func holds(_ rawValue: String, forKey key: String, store: SessionStore) -> Bool {
        guard let current = currentRaw(forKey: key, store: store) else { return false }
        // A card that shows the icon knows only that, not the Dock mode beside it.
        if key == "showsMenuBarIcon", !rawValue.contains(":") { return current.hasPrefix(rawValue + ":") }
        return current == rawValue
    }

    /// The setting as `propose` writes it into a card; nil for a key no card changes.
    private static func currentRaw(forKey key: String, store: SessionStore) -> String? {
        let prefs = store.engine.store
        if key.hasPrefix("appPurpose:") {
            let bundleID = String(key.dropFirst("appPurpose:".count))
            return PurposeMap.override(for: bundleID, in: store.purposeOverrides)?.rawValue ?? ""
        }
        switch key {
        case "dailyGoal": return String(Int(prefs.dailyGoal))
        case "appearance": return prefs.appearanceRawValue
        case "density": return prefs.interfaceDensityRawValue
        case "zoom": return "\(prefs.interfaceZoomPercent)"
        case "askPlacement": return prefs.askPlacement.rawValue
        case "showsAskButton": return flagRaw(prefs.showsAskButton)
        case "showsTimelineLabels": return flagRaw(prefs.showsTimelineLabels)
        case "expandsEntryDetails": return flagRaw(prefs.expandsEntryDetails)
        case "quietFold": return "\(prefs.quietFold)"
        case "menuBarShowsTime": return flagRaw(prefs.menuBarShowsTime)
        case "showsMenuBarIcon": return "\(flagRaw(prefs.showsMenuBarIcon)):\(prefs.dockIconModeRawValue)"
        case "dockIconMode": return prefs.dockIconModeRawValue
        case "idlePauseThreshold": return String(Int(prefs.idlePauseThreshold))
        case "breakThreshold": return String(Int(prefs.breakThreshold))
        case "longAwayCap": return String(Int(prefs.longAwayCap))
        case "fullPromptAfter": return String(Int(prefs.fullPromptAfter ?? 0))
        case "agentQuietPolicy": return prefs.agentQuietPolicy.rawValue
        case "agentUnattendedLimit": return String(Int(prefs.agentUnattendedLimit))
        case "autoSessionsEnabled": return flagRaw(prefs.autoSessionsEnabled)
        case "autoSessionPauseLimit": return String(Int(prefs.autoSessionPauseLimit))
        case "remindersEnabled": return flagRaw(prefs.remindersEnabled)
        case "breakRhythm": return prefs.breakSchedule.rhythm.rawValue
        case "workingHoursEnabled": return workingHoursRaw(prefs.breakSchedule.workingHours)
        case "breakEyes": return flagRaw(prefs.breakEyes)
        case "breakGuardEnabled": return flagRaw(prefs.breakGuardEnabled)
        case "breakOverSound": return flagRaw(prefs.breakOverSound)
        case "pomodoroPreset": return prefs.pomodoroPreset.rawValue
        case "pomodoroMenuBarMode": return prefs.pomodoroMenuBarMode.rawValue
        case "pomodoroMenuBarFormat": return prefs.pomodoroMenuBarFormat.rawValue
        case "pomodoroMenuBarIcon": return prefs.pomodoroMenuBarIcon.rawValue
        case "pomodoroAutoStartBreak": return flagRaw(prefs.pomodoroAutoStartBreak)
        case "pomodoroAutoStartNextRound": return flagRaw(prefs.pomodoroAutoStartNextRound)
        case "pomodoroWorkEndSound": return flagRaw(prefs.pomodoroWorkEndSound)
        case "streakMinimum": return String(Int(prefs.streakMinimum))
        case "paceWindowDays": return "\(prefs.paceWindowDays)"
        case "rewardsEnabled": return flagRaw(prefs.rewardsEnabled)
        case "minimumRecordedSession": return String(Int(prefs.minimumRecordedSession))
        case "defaultWorkType": return prefs.defaultWorkType.rawValue
        default: return nil
        }
    }

    private static func workingHoursRaw(_ hours: WorkingHours?) -> String {
        hours.map { "on:\($0.fromMinute):\($0.toMinute)" } ?? "off"
    }

    /// `On, 8:00 am – 6:00 pm`: turning them on also sets the hours, so the card says which.
    private static func workingHoursLabel(_ hours: WorkingHours?) -> String {
        guard let hours else { return "Off" }
        // A fixed day in UTC, so no clock change can move the hours.
        func date(_ minute: Int) -> Date { Date(timeIntervalSinceReferenceDate: TimeInterval(minute * 60)) }
        return "On, " + DateFormats.clockRange(date(hours.fromMinute), date(hours.toMinute), in: .gmt)
    }

    @MainActor
    static func applyValue(_ rawValue: String, forKey key: String, store: SessionStore, settings: SettingsModel?) -> Bool {
        let prefs = store.engine.store
        if key.hasPrefix("appPurpose:") {
            let bundleID = String(key.dropFirst("appPurpose:".count))
            guard !bundleID.isEmpty else { return false }
            if rawValue.isEmpty {
                _ = store.setAppPurpose(nil, for: bundleID)
                return true
            }
            guard let choice = AppPurpose(rawValue: rawValue) else { return false }
            _ = store.setAppPurpose(choice, for: bundleID)
            return true
        }
        switch key {
        case "dailyGoal":
            guard let v = Double(rawValue) else { return false }
            if let settings { settings.dailyGoal = v } else { prefs.dailyGoal = v; store.refresh() }
            return true
        case "appearance":
            guard let v = AppearancePreference(rawValue: rawValue) else { return false }
            if let settings { settings.appearancePreference = v } else { prefs.appearanceRawValue = v.rawValue; store.refresh() }
            return true
        case "density":
            guard let v = InterfaceDensity(rawValue: rawValue) else { return false }
            if let settings { settings.interfaceDensity = v } else { prefs.interfaceDensityRawValue = v.rawValue; store.refresh() }
            return true
        case "zoom":
            guard let pct = Int(rawValue), (80...160).contains(pct) else { return false }
            if let settings { settings.interfaceZoom = Double(pct) / 100 }
            else { prefs.interfaceZoomPercent = pct; ZoomModel.shared.apply(percent: pct) }
            return true
        case "askPlacement":
            guard let v = AskPlacement(rawValue: rawValue) else { return false }
            if let settings { settings.askPlacement = v } else { prefs.askPlacement = v; store.refresh() }
            return true
        case "showsAskButton":
            let v = rawValue == "1"
            if let settings { settings.showsAskButton = v } else { prefs.showsAskButton = v; store.refresh() }
            return true
        case "showsTimelineLabels":
            let v = rawValue == "1"
            if let settings { settings.showsTimelineLabels = v } else { prefs.showsTimelineLabels = v; store.refresh() }
            return true
        case "expandsEntryDetails":
            let v = rawValue == "1"
            if let settings { settings.expandsEntryDetails = v } else { prefs.expandsEntryDetails = v; store.refresh() }
            return true
        case "quietFold":
            guard let v = Int(rawValue) else { return false }
            if let settings { settings.quietFold = v } else { prefs.quietFold = v; store.refresh() }
            return true
        case "menuBarShowsTime":
            let v = rawValue == "1"
            if let settings { settings.menuBarShowsTime = v } else { prefs.menuBarShowsTime = v; store.refresh() }
            return true
        case "showsMenuBarIcon":
            guard let parsed = parseMenuBarIconRaw(rawValue) else { return false }
            if let settings {
                settings.showsMenuBarIcon = parsed.shown
                if parsed.shown, let restoreDock = parsed.dockMode {
                    settings.dockIconMode = restoreDock
                }
            } else {
                prefs.showsMenuBarIcon = parsed.shown
                if !parsed.shown {
                    prefs.dockIconModeRawValue = DockIconMode.always.rawValue
                } else if let restoreDock = parsed.dockMode {
                    prefs.dockIconModeRawValue = restoreDock.rawValue
                }
                store.refresh()
            }
            return true
        case "dockIconMode":
            guard let v = DockIconMode(rawValue: rawValue) else { return false }
            guard prefs.showsMenuBarIcon || v == .always else { return false }
            if let settings { settings.dockIconMode = v } else { prefs.dockIconModeRawValue = v.rawValue; store.refresh() }
            return true
        case "idlePauseThreshold":
            guard let v = Double(rawValue) else { return false }
            if let settings { settings.idlePauseThreshold = v } else { prefs.idlePauseThreshold = v; store.refresh() }
            return true
        case "breakThreshold":
            guard let v = Double(rawValue) else { return false }
            if let settings { settings.breakThreshold = v } else { prefs.breakThreshold = v; store.refresh() }
            return true
        case "longAwayCap":
            guard let v = Double(rawValue) else { return false }
            if let settings { settings.longAwayCap = v } else { prefs.longAwayCap = v; store.refresh() }
            return true
        case "fullPromptAfter":
            guard let v = Double(rawValue) else { return false }
            if let settings { settings.fullPromptAfter = v } else { prefs.fullPromptAfter = v > 0 ? v : nil; store.refresh() }
            return true
        case "agentQuietPolicy":
            guard let v = AgentQuietPolicy(rawValue: rawValue) else { return false }
            if let settings { settings.agentQuietPolicy = v } else { prefs.agentQuietPolicy = v; store.refresh() }
            return true
        case "agentUnattendedLimit":
            guard let v = Double(rawValue) else { return false }
            if let settings { settings.agentUnattendedLimit = v } else { prefs.agentUnattendedLimit = v; store.refresh() }
            return true
        case "autoSessionsEnabled":
            guard !prefs.activityRuleAutomationEnabled else { return false }
            let v = rawValue == "1"
            if let settings { settings.autoSessionsEnabled = v } else { prefs.autoSessionsEnabled = v; store.refresh() }
            return true
        case "autoSessionPauseLimit":
            guard let v = Double(rawValue) else { return false }
            if let settings { settings.autoSessionPauseLimit = v } else { prefs.autoSessionPauseLimit = v; store.refresh() }
            return true
        case "remindersEnabled":
            let v = rawValue == "1"
            if let settings { settings.remindersEnabled = v } else { prefs.remindersEnabled = v; store.refresh() }
            return true
        case "breakRhythm":
            guard let v = BreakPreset(rawValue: rawValue) else { return false }
            if let settings { settings.breakRhythm = v }
            else { var schedule = prefs.breakSchedule; schedule.rhythm = v; prefs.breakSchedule = schedule; store.refresh() }
            return true
        case "workingHoursEnabled":
            guard let targetHours = parseWorkingHoursRaw(rawValue, existing: prefs.breakSchedule.workingHours) else {
                return false
            }
            if let settings {
                var schedule = settings.breakSchedule
                schedule.workingHours = targetHours
                settings.breakSchedule = schedule
            } else {
                var schedule = prefs.breakSchedule
                schedule.workingHours = targetHours
                prefs.breakSchedule = schedule
                store.refresh()
            }
            return true
        case "breakEyes":
            let v = rawValue == "1"
            if let settings { settings.breakEyes = v } else { prefs.breakEyes = v; store.refresh() }
            return true
        case "breakGuardEnabled":
            let v = rawValue == "1"
            if let settings { settings.breakGuardEnabled = v } else { prefs.breakGuardEnabled = v; store.refresh() }
            return true
        case "breakOverSound":
            let v = rawValue == "1"
            if let settings { settings.breakOverSound = v } else { prefs.breakOverSound = v; store.refresh() }
            return true
        case "pomodoroPreset":
            guard let v = PomodoroPreset(rawValue: rawValue) else { return false }
            if let settings { settings.pomodoroPreset = v } else { prefs.pomodoroPreset = v; store.refresh() }
            return true
        case "pomodoroMenuBarMode":
            guard let v = PomodoroMenuBarMode(rawValue: rawValue) else { return false }
            if let settings { settings.pomodoroMenuBarMode = v } else { prefs.pomodoroMenuBarMode = v; store.refresh() }
            return true
        case "pomodoroMenuBarFormat":
            guard let v = PomodoroMenuBarFormat(rawValue: rawValue) else { return false }
            if let settings { settings.pomodoroMenuBarFormat = v } else { prefs.pomodoroMenuBarFormat = v; store.refresh() }
            return true
        case "pomodoroMenuBarIcon":
            guard let v = PomodoroMenuBarIcon(rawValue: rawValue) else { return false }
            if let settings { settings.pomodoroMenuBarIcon = v } else { prefs.pomodoroMenuBarIcon = v; store.refresh() }
            return true
        case "pomodoroAutoStartBreak":
            let v = rawValue == "1"
            if let settings { settings.pomodoroAutoStartBreak = v } else { prefs.pomodoroAutoStartBreak = v; store.refresh() }
            return true
        case "pomodoroAutoStartNextRound":
            let v = rawValue == "1"
            if let settings { settings.pomodoroAutoStartNextRound = v } else { prefs.pomodoroAutoStartNextRound = v; store.refresh() }
            return true
        case "pomodoroWorkEndSound":
            let v = rawValue == "1"
            if let settings { settings.pomodoroWorkEndSound = v } else { prefs.pomodoroWorkEndSound = v; store.refresh() }
            return true
        case "streakMinimum":
            guard let v = Double(rawValue) else { return false }
            if let settings { settings.streakMinimum = v } else { prefs.streakMinimum = v; store.refresh() }
            return true
        case "paceWindowDays":
            guard let v = Int(rawValue) else { return false }
            if let settings { settings.paceWindowDays = v } else { prefs.paceWindowDays = v; store.refresh() }
            return true
        case "rewardsEnabled":
            let v = rawValue == "1"
            if let settings { settings.rewardsEnabled = v } else { prefs.rewardsEnabled = v; store.refresh() }
            return true
        case "minimumRecordedSession":
            guard let v = Double(rawValue) else { return false }
            if let settings { settings.minimumRecordedSession = v } else { prefs.minimumRecordedSession = v; store.refresh() }
            return true
        case "defaultWorkType":
            let v = WorkType(rawValue: rawValue)
            guard WorkType.startable.contains(v) else { return false }
            if let settings { settings.defaultWorkType = v } else { prefs.defaultWorkType = v; store.refresh() }
            return true
        default:
            return false
        }
    }

    // MARK: - Parsers

    private static func matches(_ foldedKey: String, _ needles: [String]) -> Bool {
        needles.contains { foldedKey.contains($0) }
    }

    private static func matchesWord(_ foldedKey: String, _ needles: [String]) -> Bool {
        needles.contains { needle in
            var start = foldedKey.startIndex
            while let range = foldedKey.range(of: needle, range: start..<foldedKey.endIndex) {
                let beforeOK = range.lowerBound == foldedKey.startIndex
                    || !(foldedKey[foldedKey.index(before: range.lowerBound)].isLetter
                         || foldedKey[foldedKey.index(before: range.lowerBound)].isNumber)
                let afterOK = range.upperBound == foldedKey.endIndex
                    || !(foldedKey[range.upperBound].isLetter || foldedKey[range.upperBound].isNumber)
                if beforeOK && afterOK { return true }
                start = range.upperBound
            }
            return false
        }
    }

    private static func extractAppCategoryQuery(from foldedKey: String) -> String {
        var stripped = foldedKey
        for token in ["app category", "app purpose", "category", "purpose"] {
            stripped = stripped.replacingOccurrences(of: token, with: " ")
        }
        var words = stripped.split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = words.first, ["for", "of", "the", "app"].contains(first) { words.removeFirst() }
        while let last = words.last, ["for", "of", "the", "app"].contains(last) { words.removeLast() }
        return words.joined(separator: " ")
    }

    private static func normalizedAppName(_ text: String) -> String {
        SearchWords.fold(text)
            .replacingOccurrences(of: ".", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func exactAppMatch(_ query: String,
                                      in appNames: [String: String]) -> (key: String, value: String)? {
        let wanted = normalizedAppName(query)
        guard !wanted.isEmpty else { return nil }
        let sorted = appNames.sorted { lhs, rhs in
            let lName = normalizedAppName(lhs.value), rName = normalizedAppName(rhs.value)
            return lName == rName ? lhs.key < rhs.key : lName < rName
        }
        return sorted.first(where: { normalizedAppName($0.value) == wanted }).map { ($0.key, $0.value) }
    }

    private static func parseMenuBarIconRaw(_ raw: String) -> (shown: Bool, dockMode: DockIconMode?)? {
        if raw == "1" { return (true, nil) }
        if raw == "0" { return (false, nil) }
        let parts = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let shown = parts[0] == "1" ? true : (parts[0] == "0" ? false : nil) else {
            return nil
        }
        let dockRaw = String(parts[1])
        guard !dockRaw.isEmpty, let mode = DockIconMode(rawValue: dockRaw) else { return nil }
        return (shown, mode)
    }

    /// Parses encoded WorkingHours raw payloads (`"off"`, `"0"`, `"1"`, or `"on:<from>:<to>"`).
    /// Returns `.some(nil)` to disable working hours, `.some(hours)` to enable with exact minutes,
    /// or `nil` when `raw` is malformed.
    private static func parseWorkingHoursRaw(_ raw: String, existing: WorkingHours?) -> WorkingHours?? {
        if raw == "off" || raw == "0" { return .some(nil) }
        if raw == "1" { return .some(existing ?? WorkingHours(fromMinute: 8 * 60, toMinute: 18 * 60)) }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "on",
              let from = Int(parts[1]), let to = Int(parts[2]),
              (0..<(24 * 60)).contains(from), (0..<(24 * 60)).contains(to) else {
            return nil
        }
        return .some(WorkingHours(fromMinute: from, toMinute: to))
    }

    private static func flagRaw(_ value: Bool) -> String { value ? "1" : "0" }
    private static func flagLabel(_ value: Bool) -> String { value ? "On" : "Off" }

    private static func parseBool(_ folded: String) -> Bool? {
        if ["on", "true", "yes", "enable", "enabled", "show", "shown"].contains(folded) { return true }
        if ["off", "false", "no", "disable", "disabled", "hide", "hidden"].contains(folded) { return false }
        return nil
    }

    private static func resolveDurationOrNever(_ folded: String,
                                               in options: [TimeInterval],
                                               neverValue: TimeInterval) -> TimeInterval? {
        if folded.contains("never") || folded.contains("no limit") || folded == "off" || folded == "0" {
            return neverValue
        }
        guard let parsed = parseDuration(folded) else { return nil }
        return nearest(parsed, in: options)
    }

    private static func deterministicAppMatch(_ query: String,
                                              in appNames: [String: String]) -> (key: String, value: String)? {
        let wanted = normalizedAppName(query)
        guard !wanted.isEmpty else { return nil }
        let sorted = appNames.sorted { lhs, rhs in
            let lName = normalizedAppName(lhs.value), rName = normalizedAppName(rhs.value)
            return lName == rName ? lhs.key < rhs.key : lName < rName
        }
        if let exact = sorted.first(where: { normalizedAppName($0.value) == wanted }) {
            return (exact.key, exact.value)
        }
        if let prefixed = sorted.first(where: { normalizedAppName($0.value).hasPrefix(wanted) }) {
            return (prefixed.key, prefixed.value)
        }
        return sorted.first(where: { normalizedAppName($0.value).contains(wanted) }).map { ($0.key, $0.value) }
    }

    private static func parseDuration(_ folded: String) -> TimeInterval? {
        let cleaned = folded.replacingOccurrences(of: " ", with: "")
        // Support combined forms like "1h30m", "2.5h", "45m", "30s"
        var total: TimeInterval = 0
        var matched = false
        let pattern = #"(\d+(?:\.\d+)?)(hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            for hit in regex.matches(in: cleaned, range: range) {
                guard let numRange = Range(hit.range(at: 1), in: cleaned),
                      let unitRange = Range(hit.range(at: 2), in: cleaned),
                      let num = Double(cleaned[numRange]), num.isFinite else { continue }
                let unit = cleaned[unitRange]
                if unit.hasPrefix("h") { total += num * 3_600 }
                else if unit.hasPrefix("m") { total += num * 60 }
                else if unit.hasPrefix("s") { total += num }
                matched = true
            }
        }
        return matched && total.isFinite && total > 0 ? total : nil
    }

    private static func parseZoomPercent(_ folded: String) -> Int? {
        let cleaned = folded.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned), value.isFinite, value > 0 else { return nil }
        let percent = value <= 3 ? value * 100 : value
        guard percent.isFinite, percent >= 10, percent <= 1_000 else { return nil }
        return Int(percent.rounded())
    }

    private static func parseAppPurpose(_ folded: String) -> AppPurpose? {
        for purpose in AppPurpose.allCases {
            if SearchWords.fold(purpose.displayName) == folded || SearchWords.fold(purpose.rawValue) == folded {
                return purpose
            }
        }
        // By word, mail first: "email" and "entertainment" hold the letters "ai".
        let words = folded.split { !$0.isLetter }
        func says(_ stems: String...) -> Bool { words.contains { word in stems.contains { word.hasPrefix($0) } } }
        if says("mail", "comm", "chats", "chatt") || words.contains("chat") || words.contains(where: { $0.hasSuffix("mail") }) { return .communication }
        if says("cod", "dev") { return .coding }
        if says("writ", "chatgpt") || words.contains("ai") { return .writingAI }
        if says("research", "read", "brows") { return .research }
        if says("design", "creat") { return .design }
        if says("media", "entertain", "video") { return .media }
        if says("util", "other", "everything") { return .utility }
        return nil
    }

    private static func nearest(_ value: TimeInterval, in options: [TimeInterval]) -> TimeInterval? {
        options.min { abs($0 - value) < abs($1 - value) }
    }

    private static func nearestInt(_ value: Int, in options: [Int]) -> Int? {
        options.min { abs($0 - value) < abs($1 - value) }
    }
}
