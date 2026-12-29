import Foundation

/// Guards the workday Finish line: setting defaults and working-hours
/// suggestion, same-day picker bounds, pure Core crossing/delivery decisions
/// across time zones and daylight-saving transitions, editing after crossing,
/// relaunch persistence, quiet behaviour, Day Review "First thing tomorrow",
/// next-morning Start/Dismiss, and backup inclusion.
enum FinishLineChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Finish line starts off, suggests daytime working-hours end without copying working hours, clamps picker times, and restores defaults",
         settingsAndDefaults),
        ("Finish line crossing and calm moment decisions hold across zones, daylight-saving days, busy states, rewards off, and missed days",
         coreCrossingAndDelivery),
        ("Finish Day early, editing after crossing, and same-day relaunch never celebrate twice or interrupt a running session",
         earlyFinishEditsAndRelaunch),
        ("The header day strip shows the finish flag without future gaps and optional nudges go quiet after the line",
         ribbonFlagAndQuietNudges),
        ("Day Review offers First thing tomorrow after the line, shows it once the next morning with Start and Dismiss, and backs it up",
         firstThingTomorrowLifecycleAndBackup),
    ]

    private static func calendar(zone: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: zone)!
        cal.locale = Locale(identifier: "en_US_POSIX")
        return cal
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int,
                             in cal: Calendar) -> Date {
        cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0))!
    }

    // MARK: - 1. Settings & defaults

    private static func settingsAndDefaults() -> [String] {
        var problems: [String] = []
        let suite = "fc-selftest-finishline-settings-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
        defer { MemoryDefaults.remove(named: suite) }

        let cal = calendar(zone: "Europe/Berlin")
        let clock = TestClock(date(2026, 10, 21, 10, 0, in: cal))
        let prefs = PersistenceStore(defaults: defaults)
        let model = SettingsModel(store: prefs, isTrackingEnabled: true, onChange: {}, onTrackingChanged: { _ in },
                                  now: { clock.value }, calendar: { cal })

        expect(!model.finishLineEnabled && prefs.finishLineMinute == nil,
               "finish line should start off, got \(String(describing: prefs.finishLineMinute))", &problems)

        // Turning on without working hours defaults to 18:00.
        model.finishLineEnabled = true
        expect(prefs.finishLineMinute == 18 * 60,
               "default finish line without working hours should be 18:00, got \(String(describing: prefs.finishLineMinute))",
               &problems)
        model.finishLineEnabled = false
        expect(prefs.finishLineMinute == nil, "turning finish line off should clear the stored minute", &problems)

        // With daytime working hours set, turning finish line on suggests their end
        // without copying or mutating working hours.
        var schedule = prefs.breakSchedule
        schedule.workingHours = WorkingHours(fromMinute: 9 * 60, toMinute: 17 * 60 + 30)
        prefs.breakSchedule = schedule
        model.finishLineEnabled = true
        expect(prefs.finishLineMinute == 17 * 60 + 30,
               "finish line should suggest working hours end (1050), got \(String(describing: prefs.finishLineMinute))",
               &problems)

        // Changing finish line time never alters working hours.
        model.finishLineTime = date(2026, 10, 21, 19, 15, in: cal)
        expect(prefs.finishLineMinute == 19 * 60 + 15,
               "picked finish time should store 1155, got \(String(describing: prefs.finishLineMinute))", &problems)
        expect(prefs.breakSchedule.workingHours == WorkingHours(fromMinute: 9 * 60, toMinute: 17 * 60 + 30),
               "editing finish line must not mutate working hours", &problems)

        // After-midnight times are clearly limited to the same-day picker range (06:00..23:59).
        model.finishLineTime = date(2026, 10, 21, 1, 30, in: cal)
        expect(prefs.finishLineMinute == FinishLine.minimumMinute,
               "after-midnight 01:30 must clamp to 06:00 (360), got \(String(describing: prefs.finishLineMinute))",
               &problems)
        let rangeStart = cal.dateComponents([.hour, .minute], from: model.finishLinePickerRange.lowerBound)
        let rangeEnd = cal.dateComponents([.hour, .minute], from: model.finishLinePickerRange.upperBound)
        expect(rangeStart.hour == 6 && rangeStart.minute == 0 && rangeEnd.hour == 23 && rangeEnd.minute == 59,
               "picker range should be 06:00..23:59, got \(rangeStart)..\(rangeEnd)", &problems)

        // Overnight working hours (22:00..04:00) fall back to 18:00 instead of suggesting 04:00.
        model.finishLineEnabled = false
        var nightSchedule = prefs.breakSchedule
        nightSchedule.workingHours = WorkingHours(fromMinute: 22 * 60, toMinute: 4 * 60)
        prefs.breakSchedule = nightSchedule
        model.finishLineEnabled = true
        expect(prefs.finishLineMinute == FinishLine.defaultMinute,
               "overnight working hours should fall back to 18:00, got \(String(describing: prefs.finishLineMinute))",
               &problems)

        // Restore Defaults turns Finish line back off without erasing working hours.
        model.restoreDefaults(for: .focus)
        expect(!model.finishLineEnabled && prefs.finishLineMinute == nil,
               "Restore Defaults for Sessions should turn finish line off", &problems)
        expect(prefs.breakSchedule.workingHours == WorkingHours(fromMinute: 22 * 60, toMinute: 4 * 60),
               "Restore Defaults for Sessions must leave Breaks working hours untouched", &problems)

        // Search catalogue finds Finish line under Sessions.
        expect(SettingsSection.matching("Finish line").contains(.focus),
               "Settings search for Finish line should find Sessions", &problems)
        expect(SettingsSection.matching("end of day").contains(.focus),
               "Settings search for end of day should find Sessions", &problems)
        return problems
    }

    // MARK: - 2. Pure Core crossing, DST, time zones, busy gates, rewards off, missed days

    private static func coreCrossingAndDelivery() -> [String] {
        var problems: [String] = []

        // DST spring-forward (23-hour day) and fall-back (25-hour day) in America/New_York and Europe/Berlin.
        let dstCases: [(zone: String, year: Int, month: Int, day: Int)] = [
            ("America/New_York", 2026, 3, 8),   // spring forward
            ("America/New_York", 2026, 11, 1),  // fall back
            ("Europe/Berlin", 2026, 3, 29),     // spring forward
            ("Europe/Berlin", 2026, 10, 25),    // fall back
            ("Pacific/Kiritimati", 2026, 6, 15) // UTC+14
        ]
        for entry in dstCases {
            let cal = calendar(zone: entry.zone)
            let before = date(entry.year, entry.month, entry.day, 17, 59, in: cal)
            let exact = date(entry.year, entry.month, entry.day, 18, 0, in: cal)
            expect(!FinishLine.isCrossed(finishMinute: 18 * 60, at: before, calendar: cal, finishedEarlyDay: nil),
                   "\(entry.zone) \(entry.year)-\(entry.month)-\(entry.day): 17:59 must be before 18:00", &problems)
            expect(FinishLine.isCrossed(finishMinute: 18 * 60, at: exact, calendar: cal, finishedEarlyDay: nil),
                   "\(entry.zone) \(entry.year)-\(entry.month)-\(entry.day): 18:00 must cross 18:00", &problems)
        }

        let cal = calendar(zone: "America/New_York")
        let atLine = date(2026, 10, 21, 18, 0, in: cal)
        let today = CalendarDay(atLine, calendar: cal)

        func makeInput(
            finishMinute: Int? = 18 * 60,
            now: Date = atLine,
            calendar: Calendar = cal,
            early: CalendarDay? = nil,
            settled: CalendarDay? = nil,
            focused: TimeInterval = 3_600,
            rewards: Bool = true,
            session: Bool = false,
            call: Bool = false,
            onBreak: Bool = false,
            breakDecision: Bool = false,
            absent: Bool = false,
            hud: Bool = false
        ) -> FinishLine.MomentInput {
            FinishLine.MomentInput(
                finishMinute: finishMinute, now: now, calendar: calendar,
                finishedEarlyDay: early, settledDay: settled, focusedToday: focused,
                rewardsEnabled: rewards, isSessionActive: session, isInCall: call,
                isOnBreak: onBreak, hasBreakDecision: breakDecision, isAbsent: absent, hasHUD: hud)
        }

        expect(FinishLine.evaluateMoment(makeInput(finishMinute: nil)) == .none,
               "off setting must never show", &problems)
        expect(FinishLine.evaluateMoment(makeInput(focused: 0)) == .none,
               "a day with no focus must get no moment", &problems)
        expect(FinishLine.evaluateMoment(makeInput(rewards: false)) == .settleSilently,
               "rewards off must settle silently without showing", &problems)
        expect(FinishLine.evaluateMoment(makeInput(session: true)) == .wait,
               "running session must wait", &problems)
        expect(FinishLine.evaluateMoment(makeInput(call: true)) == .wait,
               "active call must wait", &problems)
        expect(FinishLine.evaluateMoment(makeInput(onBreak: true)) == .wait,
               "active break must wait", &problems)
        expect(FinishLine.evaluateMoment(makeInput(breakDecision: true)) == .wait,
               "pending break decision must wait", &problems)
        expect(FinishLine.evaluateMoment(makeInput(absent: true)) == .wait,
               "absence/sleep/lock must wait", &problems)
        expect(FinishLine.evaluateMoment(makeInput(hud: true)) == .wait,
               "visible HUD must wait", &problems)
        expect(FinishLine.evaluateMoment(makeInput()) == .show,
               "crossed, focused, clear and rewards on must show", &problems)
        expect(FinishLine.evaluateMoment(makeInput(settled: today)) == .none,
               "already settled today must not show again", &problems)

        // Missing the moment (asleep/quit across midnight) is never replayed the next day.
        let nextMorning = date(2026, 10, 22, 8, 30, in: cal)
        expect(FinishLine.evaluateMoment(makeInput(now: nextMorning, settled: nil)) == .none,
               "missed yesterday's finish line must not replay next morning", &problems)

        // Travelling west on the same calendar day after seeing the moment must not replay it.
        let laCal = calendar(zone: "America/Los_Angeles")
        let sameDayLA = date(2026, 10, 21, 18, 5, in: laCal)
        expect(FinishLine.evaluateMoment(makeInput(now: sameDayLA, calendar: laCal, settled: today)) == .none,
               "same calendar day in another zone after settling must not celebrate again", &problems)
        return problems
    }

    // MARK: - 3. Finish Day early, editing time after crossing, same-day relaunch

    private static func earlyFinishEditsAndRelaunch() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-finishline-early-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let cal = calendar(zone: "Europe/Berlin")
            let clock = TestClock(date(2026, 10, 21, 15, 0, in: cal))
            let scratch = SelfTest.scratchDirectory()
            let prefs = PersistenceStore(defaults: defaults)
            prefs.finishLineMinute = 18 * 60
            let archive = SessionArchive(directory: scratch, calendar: cal, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.periodCalendarBase = cal

            // Start a session at 15:00 and run for 45 minutes.
            store.intent = "Draft notes"
            store.start()
            store.catchUpWithEngine()
            clock.advance(45 * 60)

            // User chooses Finish Day earlier while the session is still running:
            // line crosses without stopping the running session, and the moment waits.
            expect(store.canFinishDayEarly, "should be able to finish day early before 18:00", &problems)
            store.finishDayEarly()
            store.catchUpWithEngine()
            expect(store.isAfterFinishLine && !store.canFinishDayEarly,
                   "finishDayEarly should cross today's line", &problems)
            expect(store.state == .running, "finishDayEarly must not interrupt a running session", &problems)
            let whileRunning = store.finishLineMomentDecision(
                at: clock.value, isSessionActive: true, isInCall: false,
                hasBreakHUD: false, hasHUD: false, isAbsent: false)
            expect(whileRunning == .wait, "moment must wait while session runs, got \(whileRunning)", &problems)

            // Once the session stops, the calm moment is ready with focused time and highlight.
            store.stop()
            store.catchUpWithEngine()
            let afterStop = store.finishLineMomentDecision(
                at: clock.value, isSessionActive: false, isInCall: false,
                hasBreakHUD: false, hasHUD: false, isAbsent: false)
            expect(afterStop == .show, "moment should show once session stops, got \(afterStop)", &problems)
            let content = store.finishLineMomentContent(at: clock.value)
            expect(content?.title == "That's the day" && content?.detail.contains("45m focused.") == true,
                   "moment content should say That's the day and 45m focused, got \(String(describing: content))",
                   &problems)
            store.settleFinishLineMoment(on: clock.value)

            // Same-day relaunch must stay past the line and never replay the moment.
            clock.advance(20 * 60)
            let reopenedEngine = SessionEngine(store: prefs, archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                               schedulesDwell: false, now: { clock.value })
            let reopened = SessionStore(engine: reopenedEngine, schedulesTicker: false, now: { clock.value })
            reopened.periodCalendarBase = cal
            expect(reopened.isAfterFinishLine, "relaunch on same day after Finish Day must stay crossed", &problems)
            let onRelaunch = reopened.finishLineMomentDecision(
                at: clock.value, isSessionActive: false, isInCall: false,
                hasBreakHUD: false, hasHUD: false, isAbsent: false)
            expect(onRelaunch == .none, "relaunch on same day must not replay moment, got \(onRelaunch)", &problems)

            // Editing finish time later (to 19:00) after settling moves the line forward
            // and still does NOT celebrate a second time at 19:00.
            let model = SettingsModel(store: prefs, isTrackingEnabled: true, onChange: { reopened.refresh() },
                                      onTrackingChanged: { _ in }, now: { clock.value }, calendar: { cal })
            model.finishLineTime = date(2026, 10, 21, 19, 0, in: cal)
            expect(!reopened.isAfterFinishLine, "moving finish time to 19:00 at 16:05 puts line ahead again", &problems)
            clock.value = date(2026, 10, 21, 19, 5, in: cal)
            expect(reopened.isAfterFinishLine, "at 19:05 the edited 19:00 line is crossed", &problems)
            let secondCross = reopened.finishLineMomentDecision(
                at: clock.value, isSessionActive: false, isInCall: false,
                hasBreakHUD: false, hasHUD: false, isAbsent: false)
            expect(secondCross == .none, "editing finish time after crossing must never celebrate twice", &problems)

            // User can still start and stop a manual session after the line without judgement or re-celebration.
            reopened.intent = "Late fix"
            reopened.start()
            reopened.catchUpWithEngine()
            expect(reopened.state == .running, "manual session after finish line must start normally", &problems)
            clock.advance(10 * 60)
            reopened.stop()
            reopened.catchUpWithEngine()
            let afterExtraWork = reopened.finishLineMomentDecision(
                at: clock.value, isSessionActive: false, isInCall: false,
                hasBreakHUD: false, hasHUD: false, isAbsent: false)
            expect(afterExtraWork == .none, "working after the line must not celebrate again", &problems)
            return problems
        }
    }

    // MARK: - 4. Ribbon flag and quiet nudges

    private static func ribbonFlagAndQuietNudges() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = Snapshotter.finishLineStore(for: .finishLineRibbon)
            let projection = store.storyDayProjection(on: store.now())
            guard let ribbon = store.mastheadRibbon(for: projection) else {
                return ["expected masthead ribbon with finish line enabled"]
            }
            let expectedFlag = FinishLine.finishDate(for: 17 * 60 + 30, on: store.now(), calendar: store.periodCalendar)
            expect(ribbon.finishLine == expectedFlag,
                   "ribbon should carry finish flag at 17:30, got \(String(describing: ribbon.finishLine))", &problems)
            expect(ribbon.span.end == store.now() && ribbon.displaySpan.end == expectedFlag,
                   "displaySpan should reach 17:30 while recorded span ends at now without future gaps", &problems)
            expect(!ribbon.segments.contains { $0.span.end > store.now().addingTimeInterval(1) },
                   "ribbon must not create future gap segments after now", &problems)

            // Even with rewards off, the flag and quiet behaviour remain.
            let quiet = Snapshotter.finishLineStore(for: .finishLineQuiet)
            quiet.engine.store.rewardsEnabled = false
            quiet.refresh()
            let quietProjection = quiet.storyDayProjection(on: quiet.now())
            let quietRibbon = quiet.mastheadRibbon(for: quietProjection)
            expect(quietRibbon?.finishLine != nil, "flag must remain when rewards are off", &problems)
            expect(quietRibbon?.pace == nil, "pace mark must go quiet after the finish line", &problems)
            expect(quiet.nextStepPrompt == nil && quiet.focusNextStep == nil,
                   "start-a-session next-step offers must go quiet after the line", &problems)
            expect(quiet.ruleCoverageNotice(for: quietProjection) == nil,
                   "rule coverage nudge must go quiet after the line", &problems)

            // CompactGoalPresentation omits behind/ahead pace wording when quiet.
            let behindGoal = GoalProgress(goal: 4 * 3_600, achieved: 3_600, typical: 2 * 3_600)
            let loud = CompactGoalPresentation(behindGoal, quiet: false)
            let hushed = CompactGoalPresentation(behindGoal, quiet: true)
            expect(loud.paceLine.contains("behind") && !hushed.paceLine.contains("behind") && hushed.paceLine.isEmpty,
                   "quiet goal presentation must drop pace wording, got '\(hushed.paceLine)'", &problems)
            return problems
        }
    }

    // MARK: - 5. First thing tomorrow + next morning Start/Dismiss + backup

    private static func firstThingTomorrowLifecycleAndBackup() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-finishline-tomorrow-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let cal = calendar(zone: "Europe/Berlin")
            let clock = TestClock(date(2026, 10, 21, 15, 0, in: cal))
            let scratch = SelfTest.scratchDirectory()
            let prefs = PersistenceStore(defaults: defaults)
            prefs.finishLineMinute = 17 * 60 + 30
            let archive = SessionArchive(directory: scratch, calendar: cal, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.periodCalendarBase = cal

            // Before the line, Day Review does not offer First thing tomorrow.
            expect(!store.dailyReviewSnapshot().showsTomorrowIntention,
                   "Day Review before the line must not show First thing tomorrow", &problems)

            // After the line, Day Review offers First thing tomorrow on today, not on past days.
            clock.value = date(2026, 10, 21, 18, 0, in: cal)
            store.refresh()
            expect(store.dailyReviewSnapshot().showsTomorrowIntention,
                   "Day Review after the line must offer First thing tomorrow", &problems)
            let yesterday = cal.date(byAdding: .day, value: -1, to: clock.value)!
            expect(!store.dailyReviewSnapshot(on: yesterday).showsTomorrowIntention,
                   "past Day Review must not show First thing tomorrow", &problems)

            // Overlong text is refused without truncation; latest save overwrites the previous entry.
            let overlong = String(repeating: "a", count: FinishLine.intentionCharacterLimit + 1)
            if case .saved = store.saveTomorrowIntention(overlong, from: clock.value) {
                problems.append("overlong First thing tomorrow should be refused")
            }
            expect(store.saveTomorrowIntention("First draft", from: clock.value) == .saved,
                   "saving First thing tomorrow failed", &problems)
            expect(store.saveTomorrowIntention("Ship the release notes", from: clock.value) == .saved,
                   "updating First thing tomorrow failed", &problems)
            expect(store.dailyReviewSnapshot().tomorrowIntention == "Ship the release notes",
                   "Day Review should read back the latest First thing tomorrow", &problems)
            expect(store.morningIntention == nil,
                   "First thing tomorrow must not show on the evening it was written", &problems)

            // Included in backup preferences.plist.
            expect(prefs.backupSnapshot["fc.firstThingTomorrow"] != nil,
                   "First thing tomorrow must be included in backupSnapshot", &problems)
            let backupRoot = SelfTest.scratchDirectory()
            do {
                try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: backupRoot, withIntermediateDirectories: true)
                let backup = try DataBackup.make(from: scratch, preferences: prefs.backupSnapshot,
                                                 into: backupRoot, at: clock.value, isICloudDrive: false)
                let plistURL = backup.appendingPathComponent(DataBackup.preferencesFile)
                let plistData = try Data(contentsOf: plistURL)
                let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
                expect(plist?["fc.firstThingTomorrow"] != nil,
                       "backup preferences.plist must contain fc.firstThingTomorrow", &problems)
            } catch {
                problems.append("backup creation failed: \(error)")
            }

            // Next morning at 08:30: shows once at start of day, Start begins that session and consumes it.
            clock.value = date(2026, 10, 22, 8, 30, in: cal)
            store.refresh()
            expect(store.morningIntention?.text == "Ship the release notes",
                   "next morning should show First thing tomorrow, got \(String(describing: store.morningIntention))",
                   &problems)
            expect(store.startMorningIntention(), "Start should begin the planned session", &problems)
            store.catchUpWithEngine()
            expect(store.state == .running && store.activeIntent == "Ship the release notes",
                   "Start should run a session named 'Ship the release notes', got '\(store.activeIntent)'", &problems)
            expect(store.morningIntention == nil, "after Start, morning reminder must not reappear", &problems)
            clock.advance(5 * 60)
            store.stop()
            store.catchUpWithEngine()
            expect(store.morningIntention == nil, "after stopping, consumed morning reminder must stay gone", &problems)

            // Dismiss path: write on 22 Oct evening, dismiss on 23 Oct morning, verify it never returns.
            clock.value = date(2026, 10, 22, 18, 0, in: cal)
            expect(store.saveTomorrowIntention("Review pull request", from: clock.value) == .saved,
                   "saving second day's intention failed", &problems)
            clock.value = date(2026, 10, 23, 8, 0, in: cal)
            store.refresh()
            expect(store.morningIntention?.text == "Review pull request",
                   "23 Oct morning should show the saved intention", &problems)
            store.dismissMorningIntention()
            expect(store.morningIntention == nil, "Dismiss should hide the morning reminder", &problems)

            // Skipping a day: an intention for 24 Oct does not show on 25 Oct.
            clock.value = date(2026, 10, 23, 18, 0, in: cal)
            expect(store.saveTomorrowIntention("Check metrics", from: clock.value) == .saved,
                   "saving 24 Oct intention failed", &problems)
            clock.value = date(2026, 10, 25, 8, 0, in: cal)
            store.refresh()
            expect(store.morningIntention == nil, "a missed day's intention must not show two days later", &problems)
            return problems
        }
    }
}
