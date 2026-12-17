import Foundation

/// Regression checks for all 13 confirmed Ask Daybook & Search audit bugs
/// (H9, H14, H15, H16, M16, M17, M18, M19, M20, M21 part A, L5, L6, L7).
/// Every fixture date comes from the test calendar and keeps preferences in
/// `MemoryDefaults` so checks hold in every time zone without touching live data.
enum AskSearchAuditFixChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("AskSettingCatalog parseZoomPercent rejects non-finite and overflow values safely (H9)",
         zoomNonFiniteAndOverflowDoesNotCrash),
        ("SessionStore.askApp ranks exact matches above substrings and normalises dots on both sides (H14)",
         askAppExactPriorityAndDotNormalization),
        ("AskSettingCatalog Undo preserves custom WorkingHours and dockIconMode, and guards hidden menu bar (H15)",
         workingHoursAndDockUndoAndHiddenMenuBarGuard),
        ("AskSettingCatalog routes app recategorisation, Pomodoro keys, and boolean mode toggles accurately (H16)",
         settingCatalogAppRecatPomodoroAndBooleanModes),
        ("AskDaybookGuide routes Pomodoro/Break countdowns, Site signal, and why-questions accurately (M16)",
         guideRoutingDoesNotHijackCountdownsWhyOrSiteSignal),
        ("minimumRecordedSession formats sub-minute values with DurationText.precise in Ask (M17)",
         minimumRecordedSessionUsesPreciseDuration),
        ("askAppTime excludes non-focus sessions from session count and paused spans from duringFocus (M18)",
         appTimeExcludesNonFocusSessionsAndPausedSpans),
        ("AskSettingCatalog and AskDaybookGuide respect activityRuleAutomationEnabled (M19)",
         automaticSessionsRespectsActivityRules),
        ("askAppVisits deduplicates overlapping usage stretches before summing visit durations (M20)",
         appVisitsDeduplicatesOverlappingStretches),
        ("Multi-year Ask lookups match per-day ground truth without full-archive scans (M21A)",
         multiYearAskLookupsStayExactAndFast),
        ("AskSettingCatalog.applyValue fails cleanly on deleted custom AppPurpose without clearing override (L5)",
         deletedCustomAppPurposeFailsCleanlyWithoutClearing),
        ("askSessionDetail matches unnamed/noted running sessions and askFirstStart ignores non-focus stretches (L6)",
         sessionDetailMatchesUnnamedAndNotedRunningAndFirstStartSkipsNonFocus),
        ("SearchTokens closes punctuated quotes and rejects lone hyphens in number words (L7)",
         searchTokensPunctuatedQuotesAndHyphenGuard),
    ]

    // MARK: - H9: Zoom non-finite / overflow crash guard

    private static func zoomNonFiniteAndOverflowDoesNotCrash() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            for bad in ["inf", "infinity", "+inf", "1e20", "99999999999999999999%", "nan", "-100%", "0%", "0.001"] {
                let res = AskSettingCatalog.evaluate(setting: "zoom", value: bad, store: f.store)
                expect(res.offers.isEmpty && res.text.contains("80% to 160%"),
                       "zoom '\(bad)' should refuse cleanly without crashing, got offers=\(res.offers.count) text=“\(res.text)”",
                       &problems)
            }
            for (input, wantRaw) in [("120%", "120"), ("1.3", "130"), ("90", "90")] {
                let res = AskSettingCatalog.evaluate(setting: "zoom", value: input, store: f.store)
                if case .change(let key, let proposed, _)? = res.offers.first?.kind {
                    expect(key == "zoom" && proposed == wantRaw,
                           "zoom '\(input)' expected \(wantRaw), got key=\(key) raw=\(proposed)", &problems)
                } else {
                    problems.append("zoom '\(input)' did not propose a change: \(res.text)")
                }
            }
        }
    }

    // MARK: - H14: askApp exact priority & dotted app names

    private static func askAppExactPriorityAndDotNormalization() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let now = f.clock.value
            let today = f.calendar.startOfDay(for: now)
            func at(_ h: Int, _ m: Int) -> Date {
                f.calendar.date(bySettingHour: h, minute: m, second: 0, of: today)!
            }
            let samples: [(bundleID: String, name: String, start: Date, minutes: Double)] = [
                ("company.thebrowser.dia", "Dia", at(8, 0), 30),
                ("md.obsidian", "Obsidian", at(8, 30), 120),
                ("com.apple.Safari", "Safari", at(10, 30), 20),
                ("com.apple.SafariTechnologyPreview", "Safari Technology Preview", at(10, 50), 120),
                ("com.apple.Notes", "Notes", at(12, 50), 15),
                ("com.goodnotes.app", "Goodnotes", at(13, 5), 120),
                ("com.apple.Music", "Music", at(15, 5), 10),
                ("com.google.YouTubeMusic", "YouTube Music", at(15, 15), 60),
                ("com.jgraph.drawio.desktop", "Draw.io", at(16, 15), 25),
            ]
            for s in samples {
                let rec = AppUsageSession(bundleID: s.bundleID, appName: s.name,
                                          start: s.start, end: s.start.addingTimeInterval(s.minutes * 60))
                expect(f.store.usage?.record(rec) == true, "could not save usage for \(s.name)", &problems)
            }
            f.clock.value = at(17, 0)
            f.store.refreshReview(rebuildingHistory: true)

            let dia = f.store.askLookup(.appTime(.today, app: "Dia"))
            expect(dia.hasPrefix("Dia today: 30m in front"), "Dia matched wrong app: “\(dia)”", &problems)

            let safari = f.store.askLookup(.appTime(.today, app: "Safari"))
            expect(safari.hasPrefix("Safari today: 20m in front"), "Safari matched wrong app: “\(safari)”", &problems)

            let notes = f.store.askLookup(.appTime(.today, app: "Notes"))
            expect(notes.hasPrefix("Notes today: 15m in front"), "Notes matched wrong app: “\(notes)”", &problems)

            let music = f.store.askLookup(.appTime(.today, app: "Music"))
            expect(music.hasPrefix("Music today: 10m in front"), "Music matched wrong app: “\(music)”", &problems)

            let drawDot = f.store.askLookup(.appTime(.today, app: "Draw.io"))
            expect(drawDot.hasPrefix("Draw.io today: 25m in front"), "Draw.io failed to match: “\(drawDot)”", &problems)

            let drawNoDot = f.store.askLookup(.appTime(.today, app: "drawio"))
            expect(drawNoDot.hasPrefix("Draw.io today: 25m in front"), "drawio failed to match Draw.io: “\(drawNoDot)”", &problems)

            let diaFocus = f.store.askLookup(.focusTotals(.today, words: "Dia"))
            expect(diaFocus.contains("Dia itself was in front for 30m") && !diaFocus.contains("Obsidian"),
                   "focusTotals(words: Dia) matched wrong app: “\(diaFocus)”", &problems)
        }
    }

    // MARK: - H15: WorkingHours + dockIconMode Undo preservation & hidden menu-bar guard

    private static func workingHoursAndDockUndoAndHiddenMenuBarGuard() -> [String] {
        AskModelChecks.withFixture { f, problems in
            let prefs = f.engine.store
            let settings = SettingsModel(store: prefs, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })

            // (A) Custom WorkingHours (both daytime and overnight) survive Apply -> Undo.
            for customHours in [WorkingHours(fromMinute: 9 * 60 + 30, toMinute: 17 * 60),
                                WorkingHours(fromMinute: 22 * 60, toMinute: 6 * 60)] {
                var schedule = prefs.breakSchedule
                schedule.workingHours = customHours
                prefs.breakSchedule = schedule

                let res = AskSettingCatalog.evaluate(setting: "working hours", value: "off", store: f.store)
                guard case .change(let key, let proposed, let previous)? = res.offers.first?.kind else {
                    problems.append("working hours off did not emit .change offer")
                    continue
                }
                expect(AskSettingCatalog.applyValue(proposed, forKey: key, store: f.store, settings: settings),
                       "apply working hours off failed", &problems)
                expect(prefs.breakSchedule.workingHours == nil, "working hours should be nil after Apply", &problems)

                expect(AskSettingCatalog.applyValue(previous, forKey: key, store: f.store, settings: settings),
                       "undo working hours failed", &problems)
                expect(prefs.breakSchedule.workingHours == customHours,
                       "undo working hours should restore \(customHours), got \(String(describing: prefs.breakSchedule.workingHours))",
                       &problems)

                // Also verify with settings == nil path.
                expect(AskSettingCatalog.applyValue(proposed, forKey: key, store: f.store, settings: nil),
                       "apply working hours off (nil settings) failed", &problems)
                expect(AskSettingCatalog.applyValue(previous, forKey: key, store: f.store, settings: nil),
                       "undo working hours (nil settings) failed", &problems)
                expect(prefs.breakSchedule.workingHours == customHours,
                       "undo working hours (nil settings) lost custom hours: \(String(describing: prefs.breakSchedule.workingHours))",
                       &problems)
            }

            // (B) Hiding menu bar icon forces Dock to Always, and Undo restores prior dockIconMode.
            for priorDock in [DockIconMode.whileWindowOpen, DockIconMode.never] {
                settings.showsMenuBarIcon = true
                settings.dockIconMode = priorDock

                let hide = AskSettingCatalog.evaluate(setting: "menu bar icon", value: "off", store: f.store)
                guard case .change(let key, let proposed, let previous)? = hide.offers.first?.kind else {
                    problems.append("menu bar icon off did not emit .change offer")
                    continue
                }
                expect(AskSettingCatalog.applyValue(proposed, forKey: key, store: f.store, settings: settings),
                       "apply hide menu bar icon failed", &problems)
                expect(!prefs.showsMenuBarIcon && prefs.dockIconModeRawValue == DockIconMode.always.rawValue,
                       "hiding menu bar icon must force dock to always", &problems)

                // (C) While menu bar icon is hidden, Dock icon changes must be refused at both evaluate & apply.
                let dockAttempt = AskSettingCatalog.evaluate(setting: "dock icon", value: "never", store: f.store)
                expect(dockAttempt.offers.isEmpty && dockAttempt.text.contains("menu bar icon is hidden"),
                       "dock icon change while menu bar hidden must be refused: offers=\(dockAttempt.offers) text=“\(dockAttempt.text)”",
                       &problems)
                expect(!AskSettingCatalog.applyValue(DockIconMode.never.rawValue, forKey: "dockIconMode",
                                                     store: f.store, settings: settings),
                       "applyValue must refuse setting dockIconMode=never while menu bar icon is hidden", &problems)
                expect(prefs.dockIconModeRawValue == DockIconMode.always.rawValue,
                       "refused dockIconMode apply mutated preference to \(prefs.dockIconModeRawValue)", &problems)

                // Undo restores both showsMenuBarIcon == true and priorDock!
                expect(AskSettingCatalog.applyValue(previous, forKey: key, store: f.store, settings: settings),
                       "undo hide menu bar icon failed", &problems)
                expect(prefs.showsMenuBarIcon && prefs.dockIconModeRawValue == priorDock.rawValue,
                       "undo hide menu bar icon must restore dock=\(priorDock.rawValue), got \(prefs.dockIconModeRawValue)",
                       &problems)
            }
        }
    }

    // MARK: - H16: App recategorisation, Pomodoro disambiguation, boolean mode keys

    private static func settingCatalogAppRecatPomodoroAndBooleanModes() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            f.store.historyAppNames["us.zoom.xos"] = "Zoom"
            f.store.historyAppNames["com.docker.docker"] = "Docker"
            f.store.historyAppNames["com.apple.shortcuts"] = "Shortcuts"
            f.store.historyAppNames["com.jgraph.drawio.desktop"] = "Draw.io"

            // (A) Explicit app recategorisation is never hijacked by zoom / dock / shortcut matchers.
            let recats: [(setting: String, value: String, wantKey: String, wantRaw: String)] = [
                ("Zoom category", "Design", "appPurpose:us.zoom.xos", AppPurpose.design.rawValue),
                ("Docker category", "Utility", "appPurpose:com.docker.docker", AppPurpose.utility.rawValue),
                ("Shortcuts category", "Coding", "appPurpose:com.apple.shortcuts", AppPurpose.coding.rawValue),
                ("Draw.io category", "Design", "appPurpose:com.jgraph.drawio.desktop", AppPurpose.design.rawValue),
                ("Zoom", "Design", "appPurpose:us.zoom.xos", AppPurpose.design.rawValue),
            ]
            for row in recats {
                let res = AskSettingCatalog.evaluate(setting: row.setting, value: row.value, store: f.store)
                if case .change(let key, let raw, _)? = res.offers.first?.kind {
                    expect(key == row.wantKey && raw == row.wantRaw,
                           "'\(row.setting)' -> '\(row.value)' got key=\(key) raw=\(raw), expected \(row.wantKey)=\(row.wantRaw)",
                           &problems)
                } else {
                    problems.append("'\(row.setting)' -> '\(row.value)' did not propose app recategorisation: \(res.text)")
                }
            }
            // Bare "Zoom" with percentage still adjusts Interface zoom.
            let zoomPct = AskSettingCatalog.evaluate(setting: "Zoom", value: "120%", store: f.store)
            if case .change(let key, let raw, _)? = zoomPct.offers.first?.kind {
                expect(key == "zoom" && raw == "120", "Zoom 120% expected zoom=120, got \(key)=\(raw)", &problems)
            } else {
                problems.append("Zoom 120% failed to propose interface zoom")
            }

            // (B) Unmatched Pomodoro settings route to Settings › Pomodoro, never Break rhythm.
            for pomoKey in ["Pomodoro cycle mode", "Pomodoro countdown", "Pomodoro overtime", "Pomodoro pause behavior"] {
                let res = AskSettingCatalog.evaluate(setting: pomoKey, value: "single block", store: f.store)
                if case .openSettings(let section)? = res.offers.first?.kind {
                    expect(section == SettingsSection.pomodoro.rawValue,
                           "'\(pomoKey)' should open pomodoro, got section=\(section)", &problems)
                } else {
                    problems.append("'\(pomoKey)' should produce .openSettings(pomodoro), got \(String(describing: res.offers.first)) text=“\(res.text)”")
                }
            }
            // "pomodoro menu bar icon" matches pomodoroMenuBarIcon (not showsMenuBarIcon or pomodoroMenuBarMode).
            let pomoIcon = AskSettingCatalog.evaluate(setting: "pomodoro menu bar icon", value: "pomodoro ring", store: f.store)
            if case .change(let key, let raw, _)? = pomoIcon.offers.first?.kind {
                expect(key == "pomodoroMenuBarIcon" && raw == PomodoroMenuBarIcon.depletingPomodoroRing.rawValue,
                       "pomodoro menu bar icon got \(key)=\(raw)", &problems)
            } else {
                problems.append("pomodoro menu bar icon failed: \(pomoIcon.text)")
            }
            // Explicit Break rhythm still supports switching to Pomodoro preset.
            let rhythm = AskSettingCatalog.evaluate(setting: "break rhythm", value: "pomodoro", store: f.store)
            if case .change(let key, let raw, _)? = rhythm.offers.first?.kind {
                expect(key == "breakRhythm" && raw == BreakPreset.pomodoro.rawValue,
                       "break rhythm -> pomodoro got \(key)=\(raw)", &problems)
            } else {
                problems.append("break rhythm -> pomodoro failed: \(rhythm.text)")
            }

            // (C) Boolean values work for mode-named keys.
            f.engine.store.appearanceRawValue = AppearancePreference.system.rawValue
            let darkOn = AskSettingCatalog.evaluate(setting: "dark mode", value: "on", store: f.store)
            if case .change(let key, let raw, _)? = darkOn.offers.first?.kind {
                expect(key == "appearance" && raw == AppearancePreference.dark.rawValue,
                       "dark mode on got \(key)=\(raw)", &problems)
            } else {
                problems.append("dark mode on failed: \(darkOn.text)")
            }
            f.engine.store.appearanceRawValue = AppearancePreference.dark.rawValue
            let darkOff = AskSettingCatalog.evaluate(setting: "dark mode", value: "false", store: f.store)
            if case .change(let key, let raw, _)? = darkOff.offers.first?.kind {
                expect(key == "appearance" && raw == AppearancePreference.light.rawValue,
                       "dark mode false got \(key)=\(raw)", &problems)
            } else {
                problems.append("dark mode false failed: \(darkOff.text)")
            }

            f.engine.store.interfaceDensityRawValue = InterfaceDensity.comfortable.rawValue
            let compactOn = AskSettingCatalog.evaluate(setting: "compact mode", value: "true", store: f.store)
            if case .change(let key, let raw, _)? = compactOn.offers.first?.kind {
                expect(key == "density" && raw == InterfaceDensity.compact.rawValue,
                       "compact mode true got \(key)=\(raw)", &problems)
            } else {
                problems.append("compact mode true failed: \(compactOn.text)")
            }

            f.engine.store.askPlacement = .sheet
            let panelOn = AskSettingCatalog.evaluate(setting: "side panel", value: "on", store: f.store)
            if case .change(let key, let raw, _)? = panelOn.offers.first?.kind {
                expect(key == "askPlacement" && raw == AskPlacement.panel.rawValue,
                       "side panel on got \(key)=\(raw)", &problems)
            } else {
                problems.append("side panel on failed: \(panelOn.text)")
            }
            f.engine.store.askPlacement = .panel
            let panelOff = AskSettingCatalog.evaluate(setting: "side panel", value: "off", store: f.store)
            if case .change(let key, let raw, _)? = panelOff.offers.first?.kind {
                expect(key == "askPlacement" && raw == AskPlacement.sheet.rawValue,
                       "side panel off got \(key)=\(raw)", &problems)
            } else {
                problems.append("side panel off failed: \(panelOff.text)")
            }
        }
    }

    // MARK: - M16: AskDaybookGuide routing

    private static func guideRoutingDoesNotHijackCountdownsWhyOrSiteSignal() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            var cases: [(topic: String, mustContain: String, linkSection: SettingsSection)] = [
                ("pomodoro countdown", "Pomodoro layers a backwards countdown", .pomodoro),
                ("break countdown", "menu bar countdown is", .breaks),
                ("why did my session pause?", "Pause after no input", .away),
                ("why aren't break reminders firing?", "Break reminders are", .breaks),
            ]
            #if !MAS_BUILD
            cases.append(("browser site signal", "browser site signal", .tracking))
            #endif
            for item in cases {
                let res = AskDaybookGuide.lookup(topic: item.topic, store: f.store)
                expect(!res.text.contains("Daybook tracks three distinct numbers"),
                       "topic '\(item.topic)' was hijacked by Branch 1 counting guide: “\(res.text)”", &problems)
                expect(res.text.contains(item.mustContain),
                       "topic '\(item.topic)' missing '\(item.mustContain)': “\(res.text)”", &problems)
                let hasSection = res.links.contains {
                    if case .settings(let raw) = $0.target { return raw == item.linkSection.rawValue }
                    return false
                }
                expect(hasSection, "topic '\(item.topic)' should link to \(item.linkSection.rawValue)", &problems)
            }
            let counting = AskDaybookGuide.lookup(topic: "how is app time counted?", store: f.store)
            expect(counting.text.contains("Daybook tracks three distinct numbers"),
                   "counting topic regressed: “\(counting.text)”", &problems)
        }
    }

    // MARK: - M17: minimumRecordedSession sub-minute formatting

    private static func minimumRecordedSessionUsesPreciseDuration() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            f.engine.store.minimumRecordedSession = 30
            let guide = AskDaybookGuide.lookup(topic: "what are my session settings?", store: f.store)
            expect(guide.text.contains("keep sessions longer than 30s") && !guide.text.contains("longer than 0m"),
                   "guide rendered minimumRecordedSession poorly: “\(guide.text)”", &problems)

            let to10s = AskSettingCatalog.evaluate(setting: "keep sessions longer than", value: "10s", store: f.store)
            guard let offer10 = to10s.offers.first else {
                problems.append("expected offer for 30s -> 10s: \(to10s.text)")
                return
            }
            expect(offer10.currentLabel == "30s" && offer10.proposedLabel == "10s",
                   "30s -> 10s offer read \(offer10.currentLabel) -> \(offer10.proposedLabel)", &problems)

            let to1m = AskSettingCatalog.evaluate(setting: "keep sessions longer than", value: "1m", store: f.store)
            guard let offer1m = to1m.offers.first else {
                problems.append("expected offer for 30s -> 1m: \(to1m.text)")
                return
            }
            expect(offer1m.currentLabel == "30s" && offer1m.proposedLabel == "1m",
                   "30s -> 1m offer read \(offer1m.currentLabel) -> \(offer1m.proposedLabel)", &problems)
        }
    }

    // MARK: - M18: askAppTime non-focus sessions & paused spans

    private static func appTimeExcludesNonFocusSessionsAndPausedSpans() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let today = f.calendar.startOfDay(for: f.clock.value)
            func at(_ h: Int, _ m: Int) -> Date {
                f.calendar.date(bySettingHour: h, minute: m, second: 0, of: today)!
            }

            // (A) Non-focus (.unsorted) session with 20m of Safari: 0 sessions and all outside focus.
            let unsorted = SessionRecord(name: "Admin", workType: .unsorted,
                                         start: at(8, 0), end: at(8, 20), workSeconds: 1_200)
            expect(f.engine.archive.append(unsorted) == nil, "append unsorted failed", &problems)
            expect(f.store.usage?.record(AppUsageSession(bundleID: "com.apple.Safari", appName: "Safari",
                                                         start: at(8, 0), end: at(8, 20))) == true,
                   "record Safari failed", &problems)
            f.clock.value = at(9, 0)
            f.store.refreshReview(rebuildingHistory: true)

            let nonFocusSafari = f.store.askLookup(.appTime(.today, app: "safari"))
            expect(nonFocusSafari.contains("all outside focus sessions") && nonFocusSafari.contains("used in 0 sessions"),
                   "non-focus Safari contradicted itself: “\(nonFocusSafari)”", &problems)

            // (B) Focus session 09:00–11:00 paused 09:30–10:30, with Firefox used ONLY during the pause.
            let pausedFocus = SessionRecord(name: "Build", workType: .deepWork,
                                            start: at(9, 0), end: at(11, 0), workSeconds: 3_600,
                                            pausedSpans: [DateInterval(start: at(9, 30), end: at(10, 30))])
            expect(f.engine.archive.append(pausedFocus) == nil, "append pausedFocus failed", &problems)
            expect(f.store.usage?.record(AppUsageSession(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                                         start: at(9, 30), end: at(10, 30))) == true,
                   "record Firefox failed", &problems)
            expect(f.store.usage?.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                                         start: at(9, 0), end: at(9, 30))) == true,
                   "record Xcode failed", &problems)
            f.clock.value = at(11, 15)
            f.store.refreshReview(rebuildingHistory: true)

            let pausedFirefox = f.store.askLookup(.appTime(.today, app: "firefox"))
            expect(pausedFirefox.contains("all outside focus sessions") && !pausedFirefox.contains("during focus"),
                   "paused-span Firefox must not count as during focus: “\(pausedFirefox)”", &problems)
            let activeXcode = f.store.askLookup(.appTime(.today, app: "xcode"))
            expect(activeXcode.contains("all during focus") && activeXcode.contains("used in 1 session"),
                   "active-span Xcode should count during focus: “\(activeXcode)”", &problems)

            // (C) Live paused focus session subtracts runningPausedSpans from duringFocus.
            f.clock.value = at(12, 0)
            f.engine.start(workType: .deepWork, intent: "Live")
            f.clock.advance(10 * 60)
            f.engine.transition(on: .manualPause)
            f.store.tracker?.appActivated(bundleID: "com.apple.Mail", name: "Mail")
            f.clock.advance(15 * 60)
            let livePausedMail = f.store.askLookup(.appTime(.today, app: "mail"))
            expect(livePausedMail.contains("all outside focus sessions") && !livePausedMail.contains("during focus"),
                   "live paused Mail must not count as during focus: “\(livePausedMail)”", &problems)
        }
    }

    // MARK: - M19: Automatic sessions vs Activity Rules

    private static func automaticSessionsRespectsActivityRules() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let prefs = f.engine.store
            prefs.activityRuleAutomationEnabled = true
            prefs.autoSessionsEnabled = false

            let sessionGuide = AskDaybookGuide.lookup(topic: "are automatic sessions on?", store: f.store)
            expect(sessionGuide.text.contains("activity rules") && sessionGuide.text.contains("off while activity rules are on"),
                   "session guide did not reflect activityRuleAutomationEnabled: “\(sessionGuide.text)”", &problems)

            let overview = AskDaybookGuide.lookup(topic: "all settings", store: f.store)
            expect(overview.text.contains("automatic sessions on (activity rules)"),
                   "overview contradicted activityRuleAutomationEnabled: “\(overview.text)”", &problems)

            let proposal = AskSettingCatalog.evaluate(setting: "automatic sessions", value: "off", store: f.store)
            if case .openSettings(let section)? = proposal.offers.first?.kind {
                expect(section == SettingsSection.activities.rawValue,
                       "automatic sessions while rules on should open activities, got \(section)", &problems)
            } else {
                problems.append("automatic sessions while rules on must not offer direct .change: \(proposal.offers)")
            }

            prefs.autoSessionsEnabled = true
            MainActor.assumeIsolated {
                expect(!AskSettingCatalog.applyValue("0", forKey: "autoSessionsEnabled", store: f.store, settings: nil),
                       "applyValue must reject autoSessionsEnabled while activityRuleAutomationEnabled is true", &problems)
            }
            expect(prefs.autoSessionsEnabled, "rejected apply mutated raw autoSessionsEnabled", &problems)
        }
    }

    // MARK: - M20: askAppVisits overlap deduplication

    private static func appVisitsDeduplicatesOverlappingStretches() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let today = f.calendar.startOfDay(for: f.clock.value)
            func at(_ h: Int, _ m: Int) -> Date {
                f.calendar.date(bySettingHour: h, minute: m, second: 0, of: today)!
            }
            let bundleID = "com.apple.Safari"
            // Duplicate [9:00, 9:15) + overlapping [9:10, 9:20) -> true unique span is 9:00–9:20 (20m), never 40m!
            for (s, e) in [(at(9, 0), at(9, 15)), (at(9, 0), at(9, 15)), (at(9, 10), at(9, 20))] {
                expect(f.store.usage?.record(AppUsageSession(bundleID: bundleID, appName: "Safari", start: s, end: e)) == true,
                       "record duplicate stretch failed", &problems)
            }
            f.clock.value = at(10, 0)
            f.store.refreshReview(rebuildingHistory: true)

            let text = f.store.askLookup(.appTime(.today, app: "safari"))
            expect(text.contains("20m in front"), "headline total should be 20m: “\(text)”", &problems)
            expect(text.contains("visits: 9:00am–9:20am (20m)"),
                   "visit duration double-counted overlapping stretches: “\(text)”", &problems)
        }
    }

    // MARK: - M21 part A: Multi-year exactness & performance

    private static func multiYearAskLookupsStayExactAndFast() -> [String] {
        AskLookupChecks.withFixture(extraThesisDays: 400) { f, problems in
            let today = f.calendar.startOfDay(for: f.clock.value)
            f.engine.store.dailyGoal = 30 * 60
            let goal = f.engine.store.dailyGoal
            // Add a mix of Xcode usage stretches and focus sessions across several days and hours.
            for offset in [3, 5, 10, 20, 35] {
                guard let day = f.calendar.date(byAdding: .day, value: -offset, to: today),
                      let s1 = f.calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day),
                      let e1 = f.calendar.date(bySettingHour: 10, minute: 15, second: 0, of: day) else { continue }
                _ = f.engine.archive.append(SessionRecord(name: "Sprint \(offset)", workType: .deepWork,
                                                          start: s1, end: e1, workSeconds: 4_500))
                _ = f.store.usage?.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode", start: s1, end: e1))
            }
            f.store.refreshReview(rebuildingHistory: true)

            // Verify askGoals(.allTime) matches exact per-day focusedActiveSeconds count.
            let goalsText = f.store.askLookup(.goals(.allTime))
            let calendar = f.store.periodCalendar
            let interval = f.store.askInterval(.allTime)
            let snapshot = f.store.effectiveUsageSnapshot
            var cursor = calendar.startOfDay(for: max(interval.start, f.store.historyTop().firstDay))
            var expectedMet = 0
            var expectedDays = 0
            while cursor < interval.end, cursor <= today {
                expectedDays += 1
                if f.store.focusedActiveSeconds(on: cursor, usageSnapshot: snapshot?.restricted(to: cursor)) >= goal {
                    expectedMet += 1
                }
                cursor = HistoryTreeBuilder.dayAfter(cursor, calendar: calendar)
            }
            expect(expectedMet >= 6, "fixture should have >= 6 met days, got \(expectedMet)", &problems)
            let expectedLine = "All time: met on \(expectedMet) of \(expectedDays) days"
            expect(goalsText.contains(expectedLine),
                   "askGoals(.allTime) mismatch: expected “\(expectedLine)”, got “\(goalsText)”", &problems)

            // Verify askAppHours matches HistoryAppLens (hoursInSession + hoursOutside) across all 24 hours.
            let allSpan = f.store.askInterval(.allTime)
            for bundleID in ["com.apple.Safari", "com.apple.dt.Xcode"] {
                let fastHours = f.store.askAppHours(bundleID: bundleID, in: allSpan)
                let lens = f.store.appLens(bundleID: bundleID, usage: f.store.historySortedUsage())
                let lensHours = (0..<24).map { lens.hoursInSession[$0] + lens.hoursOutside[$0] }
                for h in 0..<24 {
                    expect(abs(fastHours[h] - lensHours[h]) < 0.01,
                           "askAppHours \(bundleID) hour \(h) differed: fast=\(fastHours[h]) lens=\(lensHours[h])", &problems)
                }
            }

            // Verify today's scoped askHits matches exact empty-today result cleanly.
            let todayTotals = f.store.askLookup(.focusTotals(.today, words: nil))
            expect(todayTotals.contains("No focus recorded today"),
                   "scoped today totals unexpectedly read “\(todayTotals)”", &problems)
        }
    }

    // MARK: - L5: Deleted custom AppPurpose fails cleanly without wiping override

    private static func deletedCustomAppPurposeFailsCleanlyWithoutClearing() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-ask-deleted-purpose-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer {
                AppPurposeCatalog.shared.apply(customisations: [])
                MemoryDefaults.remove(named: suite)
            }

            let clock = TestClock(SelfTest.base)
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let scratch = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: scratch) }
            let engine = SessionEngine(store: persistence, archive: SessionArchive(directory: scratch),
                                       now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })

            let bundleID = "com.example.Tool"
            store.historyAppNames[bundleID] = "Tool"
            _ = store.setAppPurpose(.coding, for: bundleID)

            let customID = AppPurposeCatalog.newCustomID()
            let def = AppPurposeDefinition(id: customID, name: "Audio Mix", symbolName: "waveform",
                                           hue: .teal, isFocused: true, canBeWatched: false)
            settings.saveAppPurpose(def, assignedBundleIDs: [])

            let proposal = AskSettingCatalog.evaluate(setting: "Tool category", value: "Audio Mix", store: store)
            guard case .change(let key, let proposed, _)? = proposal.offers.first?.kind else {
                return ["expected .change offer for custom AppPurpose"]
            }
            expect(proposed == customID, "expected customID \(customID), got \(proposed)", &problems)

            // User deletes the custom AppPurpose before clicking Apply.
            AppPurposeCatalog.shared.apply(customisations: [])
            expect(!AskSettingCatalog.applyValue(proposed, forKey: key, store: store, settings: settings),
                   "applyValue must return false when custom AppPurpose was deleted", &problems)
            expect(PurposeMap.override(for: bundleID, in: store.purposeOverrides) == .coding,
                   "failed apply must preserve existing .coding override, got \(String(describing: PurposeMap.override(for: bundleID, in: store.purposeOverrides)))",
                   &problems)

            // Explicit empty rawValue (reset to Automatic default) still succeeds.
            expect(AskSettingCatalog.applyValue("", forKey: key, store: store, settings: settings),
                   "explicit reset to default should succeed", &problems)
            expect(PurposeMap.override(for: bundleID, in: store.purposeOverrides) == nil,
                   "explicit reset did not clear override", &problems)
            return problems
        }
    }

    // MARK: - L6: Unnamed/noted running sessionDetail & mixed-thread askFirstStart

    private static func sessionDetailMatchesUnnamedAndNotedRunningAndFirstStartSkipsNonFocus() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let today = f.calendar.startOfDay(for: f.clock.value)
            func at(_ h: Int, _ m: Int) -> Date {
                f.calendar.date(bySettingHour: h, minute: m, second: 0, of: today)!
            }

            // (A) Mixed thread: non-focus .unsorted stretch at 08:00 + focus .deepWork stretch at 10:00.
            let thread = UUID()
            let nonFocus = SessionRecord(name: "Mixed", workType: .unsorted,
                                         start: at(8, 0), end: at(8, 30), workSeconds: 1_800, threadID: thread)
            let focus = SessionRecord(name: "Mixed", workType: .deepWork,
                                      start: at(10, 0), end: at(11, 0), workSeconds: 3_600, threadID: thread)
            expect(f.engine.archive.append(nonFocus) == nil && f.engine.archive.append(focus) == nil,
                   "could not append mixed thread", &problems)
            f.clock.value = at(11, 30)
            f.store.refreshReview(rebuildingHistory: true)

            let totals = f.store.askLookup(.focusTotals(.today, words: nil))
            expect(totals.contains("began at 10:00am") && !totals.contains("8:00am"),
                   "askFirstStart cited non-focus stretch start: “\(totals)”", &problems)

            // (B) Unnamed running Deep work session with live note matches both category name and note words.
            f.engine.start(workType: .deepWork, intent: "")
            guard case .saved = f.store.metadataArchive.saveNote("Investigating latency spike",
                                                                 for: f.engine.activeRecordID) else {
                problems.append("could not save live session note")
                return
            }
            f.clock.advance(15 * 60)

            let byCategory = f.store.askLookup(.sessionDetail(.today, words: "deep work"))
            expect(byCategory.contains("Deep work") && byCategory.contains("running from"),
                   "unnamed running session missed on category query: “\(byCategory)”", &problems)

            let byNote = f.store.askLookup(.sessionDetail(.today, words: "latency"))
            expect(byNote.contains("Deep work") && byNote.contains("Investigating latency spike"),
                   "running session missed on live note query: “\(byNote)”", &problems)

            let unrelated = f.store.askLookup(.sessionDetail(.today, words: "zebra"))
            expect(unrelated.hasPrefix("No sessions match"),
                   "unrelated word unexpectedly matched running session: “\(unrelated)”", &problems)
        }
    }

    // MARK: - L7: SearchTokens punctuated quotes & lone-hyphen guard

    private static func searchTokensPunctuatedQuotesAndHyphenGuard() -> [String] {
        var problems: [String] = []
        let calendar = SelfTest.gregorian.forPeriods
        let apps = ["com.apple.dt.Xcode": "Xcode"]

        let comma = SearchQuery.parse("\"Mondays\", over 1h", now: SelfTest.base, calendar: calendar,
                                      apps: apps, categories: [])
        expect(comma.minLength == 3_600 && comma.phrases.map(\.label) == ["Over 1h"]
               && comma.leftover == "\"Mondays\",",
               "punctuated comma quote broke following chip: phrases=\(comma.phrases.map(\.label)) leftover=\(comma.leftover)",
               &problems)

        let dot = SearchQuery.parse("\"last week\". Xcode", now: SelfTest.base, calendar: calendar,
                                    apps: apps, categories: [])
        expect(dot.appBundleID == "com.apple.dt.Xcode" && dot.phrases.map(\.label) == ["Xcode"]
               && dot.leftover == "\"last week\".",
               "punctuated period quote broke Xcode chip: phrases=\(dot.phrases.map(\.label)) leftover=\(dot.leftover)",
               &problems)

        let parens = SearchQuery.parse("(\"Mondays\"), over 30m", now: SelfTest.base, calendar: calendar,
                                       apps: apps, categories: [])
        expect(parens.minLength == 1_800 && parens.phrases.map(\.label) == ["Over 30m"],
               "parenthesised quote broke following chip: phrases=\(parens.phrases.map(\.label))", &problems)

        let loneHyphen = SearchQuery.parse("over one - hours", now: SelfTest.base, calendar: calendar,
                                           apps: apps, categories: [])
        expect(loneHyphen.minLength == nil && loneHyphen.phrases.isEmpty && loneHyphen.leftover == "over one - hours",
               "lone hyphen swallowed into length chip: phrases=\(loneHyphen.phrases.map(\.label)) min=\(String(describing: loneHyphen.minLength))",
               &problems)

        let compound = SearchQuery.parse("over forty-five minutes", now: SelfTest.base, calendar: calendar,
                                         apps: apps, categories: [])
        expect(compound.minLength == 2_700 && compound.phrases.map(\.label) == ["Over 45m"],
               "compound hyphenated number word regressed: \(compound.phrases.map(\.label))", &problems)

        // SearchRescue mirrors the same punctuated-quote boundary rule.
        problems += AskLookupChecks.withFixture { f, rescueProblems in
            MainActor.assumeIsolated {
                let rescue = SearchRescue(store: f.store)
                rescue.responder = { _ in (["last week"], ["\"Mondays\","]) }
                f.store.setHistoryQuery("\"Mondays\", zzzz")
                rescue.rescue(undoManager: nil)
                _ = InstalledAppCatalog.turnRunLoop(until: { !rescue.isRescuing }, timeout: 5)
                expect(f.store.historySearchText == "last week \"Mondays\",",
                       "SearchRescue failed to split punctuated quoted run: “\(f.store.historySearchText)”",
                       &rescueProblems)
            }
        }
        return problems
    }
}
