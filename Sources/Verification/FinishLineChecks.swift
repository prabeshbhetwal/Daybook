import Foundation

/// Guards the workday Finish line: setting defaults and working-hours
/// suggestion, same-day picker bounds, pure Core crossing/delivery decisions
/// across time zones and daylight-saving transitions, real coordinator paths
/// for automatic sessions, goal celebrations, turn-taking, recent input, break
/// offers, quiet behaviour, Day Review "First thing tomorrow" validation,
/// midnight pinning, quit handling, 7-day morning reminder window, and backup.
enum FinishLineChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Finish line starts off, suggests daytime working-hours end without copying working hours, clamps picker times, and restores defaults",
         settingsAndDefaults),
        ("Finish line crossing and calm moment decisions hold across zones, daylight-saving days, busy states, previous dates, and missed days",
         coreCrossingAndDelivery),
        ("After the finish line, automatic sessions still start, goals still celebrate in turn with the finish card, empty desks wait, Eyes waits, and timed-out break offers do not block",
         coordinatorAutomationGoalsAndTurns),
        ("Finish Day answers with no focus and with milestones off, editing after crossing and relaunch never replay, and going back a date never replays",
         earlyFinishEditsAndRelaunch),
        ("The header day strip shows the flag, quiet mode keeps saved next steps and coverage reasons, fresh break and name nudges go quiet, and setting off leaves nothing changed",
         ribbonFlagAndQuietNudges),
        ("First thing tomorrow validates Save and Finish identically, survives midnight and quit handling, carries Friday into Monday past automatic work, keeps text on Start failure, and expires after 7 days",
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

    /// A fixed-offset calendar in which `instant` falls around 15:00 local time,
    /// so finish-line offsets (+5m, +66m) never clamp or cross midnight on any runner.
    private static func middayCalendar(for instant: Date) -> Calendar {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var offset = 15 - utc.component(.hour, from: instant)
        if offset > 12 { offset -= 24 }
        if offset < -11 { offset += 24 }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: offset * 3_600)!
        return cal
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

    // MARK: - 2. Pure Core crossing, DST, time zones, busy gates, previous-date replay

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
            settled: [CalendarDay] = [],
            focused: TimeInterval = 3_600,
            session: Bool = false,
            call: Bool = false,
            onBreak: Bool = false,
            breakDecision: Bool = false,
            absent: Bool = false,
            hud: Bool = false
        ) -> FinishLine.MomentInput {
            FinishLine.MomentInput(
                finishMinute: finishMinute, now: now, calendar: calendar,
                finishedEarlyDay: early, settledDays: settled, focusedToday: focused,
                isSessionActive: session, isInCall: call,
                isOnBreak: onBreak, hasBreakDecision: breakDecision, isAbsent: absent, hasHUD: hud)
        }

        expect(FinishLine.evaluateMoment(makeInput(finishMinute: nil)) == .none,
               "off setting must never show", &problems)
        expect(FinishLine.evaluateMoment(makeInput(focused: 0)) == .none,
               "scheduled finish time on a day with no focus must stay silent", &problems)
        expect(FinishLine.evaluateMoment(makeInput(early: today, focused: 0)) == .show,
               "Finish Day chosen by the user must still answer with no focus", &problems)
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
               "crossed, focused, and clear must show", &problems)
        expect(FinishLine.evaluateMoment(makeInput(settled: [today])) == .none,
               "already settled today must not show again", &problems)

        // Exact settled-dates list keeps the most recent 14 entries in settled order,
        // so returning to an already-settled date never replays while a clock jump far
        // ahead does not silence unsettled days in between.
        let previousDay = date(2026, 10, 20, 18, 5, in: cal)
        let prevCalDay = CalendarDay(previousDay, calendar: cal)
        expect(FinishLine.evaluateMoment(makeInput(now: previousDay, settled: [prevCalDay, today])) == .none,
               "returning to a previously settled date must not replay", &problems)
        let monthAhead = CalendarDay(date(2026, 11, 21, 18, 5, in: cal), calendar: cal)
        expect(FinishLine.evaluateMoment(makeInput(now: atLine, settled: [monthAhead])) == .show,
               "a date settled a month ahead must not silence an unsettled earlier day", &problems)
        var list: [CalendarDay] = []
        for day in 1...16 {
            list = FinishLine.recordingSettledDay(CalendarDay(date(2026, 10, day, 18, 0, in: cal), calendar: cal), in: list)
        }
        expect(list.count == FinishLine.settledDayLimit
               && list.first == CalendarDay(date(2026, 10, 3, 18, 0, in: cal), calendar: cal)
               && list.last == CalendarDay(date(2026, 10, 16, 18, 0, in: cal), calendar: cal),
               "settled dates list must keep the most recent 14 in settled order, got count=\(list.count)", &problems)

        // Missing the moment (asleep/quit across midnight) is never replayed the next day.
        let nextMorning = date(2026, 10, 22, 8, 30, in: cal)
        expect(FinishLine.evaluateMoment(makeInput(now: nextMorning, settled: [])) == .none,
               "missed yesterday's finish line must not replay next morning", &problems)

        // Travelling west on the same calendar day after seeing the moment must not replay it.
        let laCal = calendar(zone: "America/Los_Angeles")
        let sameDayLA = date(2026, 10, 21, 18, 5, in: laCal)
        expect(FinishLine.evaluateMoment(makeInput(now: sameDayLA, calendar: laCal, settled: [today])) == .none,
               "same calendar day in another zone after settling must not celebrate again", &problems)
        return problems
    }

    // MARK: - 3. Real coordinator paths: automation, goals + turn-taking, recent input, Eyes, timed-out break

    private static func coordinatorAutomationGoalsAndTurns() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-finishline-coord-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let cal = calendar(zone: "Europe/Berlin")
            let clock = TestClock(date(2026, 10, 21, 18, 10, in: cal))
            let scratch = SelfTest.scratchDirectory()
            let prefs = PersistenceStore(defaults: defaults)
            prefs.finishLineMinute = 17 * 60 + 30
            prefs.dailyGoal = 30 * 60
            prefs.rewardsEnabled = true
            let rule = ActivityRule(name: "Build", workType: .deepWork,
                                    bundleIDs: ["com.apple.dt.Xcode"], isEnabled: true, startAfter: 60)
            prefs.activityRules = [rule]
            prefs.activityRuleAutomationEnabled = true

            let archive = SessionArchive(directory: scratch, calendar: cal, now: { clock.value })
            let usage = AppUsageArchive(directory: scratch, calendar: cal, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                          idle: .disabled, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.periodCalendarBase = cal
            store.attach(tracker: tracker, usage: usage)
            store.refresh()

            // 3a. Automatic session MUST still start after the finish line through the real coordinator input.
            expect(store.isPastFinishLine, "18:10 must be past 17:30 finish line", &problems)
            tracker.appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode")
            var detector = ActivityRuleDetector()
            let firstInput = AppCoordinator.makeActivityRuleInput(
                store: store, tracker: tracker, usage: usage, at: clock.value,
                presence: .present, frontmost: "com.apple.dt.Xcode",
                foregroundGeneration: 1, decisionPending: false)
            expect(firstInput.automationEnabled,
                   "activity rule automation must stay enabled after the finish line", &problems)
            _ = detector.evaluate(firstInput)

            clock.advance(65)
            let secondInput = AppCoordinator.makeActivityRuleInput(
                store: store, tracker: tracker, usage: usage, at: clock.value,
                presence: .present, frontmost: "com.apple.dt.Xcode",
                foregroundGeneration: 1, decisionPending: false)
            let result = detector.evaluate(secondInput)
            if case .start(let action) = result {
                let record = store.applyAutomaticActivity(action)
                store.catchUpWithEngine()
                expect(record != nil && store.state == .running && store.isAutoSession && store.activeIntent == "Build",
                       "automatic session should start after the finish line, got state=\(store.state) auto=\(store.isAutoSession)",
                       &problems)
            } else {
                problems.append("activity rule detector should emit .start after finish line, got \(result)")
            }

            // Focus-detector hold gate also does not hold automatic starts just because the finish line passed.
            clock.advance(35 * 60)
            store.stop()
            store.catchUpWithEngine()
            // Clear manual stop's brief hold by advancing past it so we check the finish-line gate alone.
            prefs.automaticStartsHeldSince = nil
            let snap = store.effectiveUsageSnapshot ?? AppUsageSnapshot(archive: usage, tracker: tracker)
            expect(!AppCoordinator.automaticStartsHeld(store: store, at: clock.value, usage: snap),
                   "automaticStartsHeld must not hold starts because of the finish line", &problems)

            // 3b. Goal reached after the finish line is STILL celebrated, never silently fired,
            // and takes turns with the finish card; optional rewards stay quiet.
            store.refresh()
            expect(store.goal.isMet, "35m session should meet 30m daily goal, got \(store.goal.achieved)", &problems)
            let hud = RewardHUD()
            defer { hud.dismissCelebration() }
            var pendingGoal: (day: Date, target: TimeInterval)? = nil
            var openedDay: Date? = nil

            // Pass 1: goal celebration shows first; finish card waits its turn.
            let rewardsPass1 = AppCoordinator.evaluateEarnedMoments(
                store: store, hud: hud, hasBreakHUD: false, present: true, displayAsleep: false,
                idleSeconds: 0, at: clock.value, pendingGoalMoment: &pendingGoal,
                openDayReview: { openedDay = $0 })
            expect(rewardsPass1 == nil, "goal delivery pass returns nil for optional rewards", &problems)
            expect(hud.displayedMedal == .dailyGoal,
                   "goal reached after finish line must still be celebrated, got \(String(describing: hud.displayedMedal))",
                   &problems)
            expect(prefs.finishLineSettledDays.isEmpty,
                   "finish card must wait while goal celebration is on screen", &problems)

            // Pass 2 while goal card is visible: neither replaces the other.
            _ = AppCoordinator.evaluateEarnedMoments(
                store: store, hud: hud, hasBreakHUD: false, present: true, displayAsleep: false,
                idleSeconds: 0, at: clock.value.addingTimeInterval(2), pendingGoalMoment: &pendingGoal,
                openDayReview: { openedDay = $0 })
            expect(hud.displayedMedal == .dailyGoal && prefs.finishLineSettledDays.isEmpty,
                   "finish card must not replace a visible goal celebration", &problems)

            // Goal card dismisses. Beyond 2 minutes idle (> 120s), finish card waits.
            hud.dismissCelebration()
            _ = AppCoordinator.evaluateEarnedMoments(
                store: store, hud: hud, hasBreakHUD: false, present: true, displayAsleep: false,
                idleSeconds: 125, at: clock.value.addingTimeInterval(6), pendingGoalMoment: &pendingGoal,
                openDayReview: { openedDay = $0 })
            expect(!hud.showsFinishLine && prefs.finishLineSettledDays.isEmpty,
                   "finish card must wait when idle for more than 2 minutes", &problems)

            // Input 11 to 90 seconds before a heartbeat counts as present (within 2 minutes).
            expect(AppCoordinator.finishLineReachesPerson(reachesScreen: true, idleSeconds: 11)
                   && AppCoordinator.finishLineReachesPerson(reachesScreen: true, idleSeconds: 90)
                   && !AppCoordinator.finishLineReachesPerson(reachesScreen: true, idleSeconds: 121),
                   "finish card presence window should accept 11..90s and reject > 120s", &problems)
            let rewardsAfterGoal = AppCoordinator.evaluateEarnedMoments(
                store: store, hud: hud, hasBreakHUD: false, present: true, displayAsleep: false,
                idleSeconds: 45, at: clock.value.addingTimeInterval(10), pendingGoalMoment: &pendingGoal,
                openDayReview: { openedDay = $0 })
            expect(rewardsAfterGoal == nil, "optional rewards must stay quiet after the finish line", &problems)
            expect(hud.showsFinishLine,
                   "finish card should show when input was 45s ago (within 2-minute window)", &problems)
            expect(prefs.finishLineSettledDays == [CalendarDay(clock.value, calendar: cal)],
                   "showing finish card should settle today", &problems)
            expect(openedDay == nil, "openDayReview runs only when the button is clicked", &problems)

            // 3c. Eyes reminder waits while the finish card is visible, and delivers once it leaves.
            let eyesPrompt = BreakPrompt(tier: .micro, worked: 20 * 60, appName: "Xcode")
            var eyesShown = 0
            let blocked = AppCoordinator.deliverBreakReminder(eyesPrompt, reachesScreen: true, hud: hud) { eyesShown += 1 }
            expect(!blocked && eyesShown == 0, "Eyes reminder must wait while finish card is visible", &problems)
            hud.dismissCelebration()
            let allowed = AppCoordinator.deliverBreakReminder(eyesPrompt, reachesScreen: true, hud: hud) { eyesShown += 1 }
            expect(allowed && eyesShown == 1, "Eyes reminder should deliver once finish card is gone", &problems)

            // 3c-2. Hover cap + medal queued behind the finish card is shown once the card caps out.
            problems += hoverCapAndQueuedMedal()

            // 3d. A timed-out break offer must NOT block the finish card all evening.
            guard let breakFixture = BreakStoreChecks.make() else {
                return problems + ["could not create isolated break fixture"]
            }
            defer { breakFixture.close() }
            let breakCal = middayCalendar(for: breakFixture.clock.value)
            breakFixture.store.periodCalendarBase = breakCal
            let nowParts = breakCal.dateComponents([.hour, .minute], from: breakFixture.clock.value)
            let currentMinute = (nowParts.hour ?? 10) * 60 + (nowParts.minute ?? 0)
            // Put finish line 5 minutes ahead so the break reminder is offered before the line.
            let lineMinute = FinishLine.clampedMinute(currentMinute + 5)
            breakFixture.persistence.finishLineMinute = lineMinute
            breakFixture.work(-55, 0)
            breakFixture.store.onBreakDue = { _ in true }
            breakFixture.store.refresh()
            guard let prompt = breakFixture.store.pendingBreakPrompt else {
                return problems + ["expected a pending main break prompt before the line"]
            }
            // Keep working across the finish line so the break offer remains genuinely due.
            breakFixture.work(0, 7)
            breakFixture.clock.advance(6 * 60)
            breakFixture.store.intent = "Afternoon session"
            breakFixture.store.start()
            breakFixture.store.catchUpWithEngine()
            breakFixture.clock.advance(60)
            breakFixture.store.stop()
            breakFixture.store.catchUpWithEngine()
            let whileOfferLive = breakFixture.store.finishLineMomentDecision(
                at: breakFixture.clock.value, isSessionActive: false, isInCall: false,
                hasBreakHUD: false, hasHUD: false, isAbsent: false)
            expect(whileOfferLive == .wait,
                   "an active unanswered break offer must make the finish card wait, got \(whileOfferLive)", &problems)

            // Now the break offer times out (unanswered): menu-bar actions outlive the card,
            // but the timed-out prompt must no longer block the finish card.
            breakFixture.store.breakPromptUnanswered(prompt)
            expect(breakFixture.store.pendingBreakPrompt != nil,
                   "menu-bar answers should still outlive the timed-out break card", &problems)
            let afterTimeout = breakFixture.store.finishLineMomentDecision(
                at: breakFixture.clock.value, isSessionActive: false, isInCall: false,
                hasBreakHUD: false, hasHUD: false, isAbsent: false)
            expect(afterTimeout == .show,
                   "a timed-out break offer must not block the finish card all evening, got \(afterTimeout)", &problems)
            return problems
        }
    }

    @MainActor private static func hoverCapAndQueuedMedal() -> [String] {
        var problems: [String] = []
        let suite = "fc-selftest-finishline-hover-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
        defer { MemoryDefaults.remove(named: suite) }

        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: SelfTest.base)
        let evening = cal.date(bySettingHour: 18, minute: 30, second: 0, of: todayStart) ?? SelfTest.base
        let clock = TestClock(evening)
        let prefs = PersistenceStore(defaults: defaults)
        prefs.finishLineMinute = 17 * 60 + 30
        prefs.dailyGoal = 4 * 3_600
        prefs.rewardsEnabled = true

        // Seed 9h of past focus across 3 earlier days so today's 1.5h crosses the 10h medal.
        var pastRecords: [SessionRecord] = []
        for offset in (1...3).reversed() {
            guard let day = cal.date(byAdding: .day, value: -offset, to: todayStart),
                  let start = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) else { continue }
            pastRecords.append(SessionRecord(name: "Deep work \(offset)", workType: .deepWork,
                                             start: start, end: start.addingTimeInterval(3 * 3_600),
                                             workSeconds: 3 * 3_600))
        }
        let archive = SelfTest.makeArchive(clock, records: pastRecords, calendar: cal)
        let usage = AppUsageArchive(directory: archive.dataDirectoryURL, calendar: cal, now: { clock.value })
        for r in pastRecords {
            _ = usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                             start: r.start, end: r.end))
        }
        let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                      idle: .disabled, now: { clock.value })
        let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                   schedulesDwell: false, now: { clock.value })
        let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
        store.attach(tracker: tracker, usage: usage)
        store.observeEarnedAwards(backfill: true)
        store.refresh()

        // Show finish card with a short hover cap and hold the pointer over it.
        prefs.finishLineSettledDays = [CalendarDay(clock.value, calendar: cal)]
        let hud = RewardHUD()
        defer { hud.dismissCelebration() }
        // Earlier checks have presented and dismissed other panels without
        // yielding to AppKit. Drain that work before this card starts its
        // timer so its first run-loop turn belongs to the hover check.
        guard mainQueueReady(&problems) else { return problems }
        hud.showFinishLine(title: "That's the day", detail: "1h 30m focused.",
                           duration: 0.05, maximumDuration: 0.15) {}
        hud.setHovered(true)

        // Earn the 10-hour medal while the finish card is on screen under a resting pointer.
        let todayWorkStart = cal.date(bySettingHour: 16, minute: 0, second: 0, of: todayStart) ?? evening.addingTimeInterval(-5_400)
        let todayWorkEnd = todayWorkStart.addingTimeInterval(5_400)
        archive.append(SessionRecord(name: "Wrap up", workType: .deepWork,
                                     start: todayWorkStart, end: todayWorkEnd, workSeconds: 5_400))
        _ = usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                         start: todayWorkStart, end: todayWorkEnd))
        store.refresh()

        var pendingGoal: (day: Date, target: TimeInterval)? = nil
        _ = AppCoordinator.evaluateEarnedMoments(
            store: store, hud: hud, hasBreakHUD: false, present: true, displayAsleep: false,
            idleSeconds: 0, at: clock.value, pendingGoalMoment: &pendingGoal, openDayReview: { _ in })
        guard let queuedMedal = store.nextAwardCelebration() else {
            return problems + ["expected a newly earned medal to queue behind the visible finish card"]
        }
        expect(hud.showsFinishLine,
               "queued medal must wait while the finish card is still visible", &problems)

        // Even while hovered, the finish card must dismiss once its cap elapses.
        let start = ProcessInfo.processInfo.systemUptime
        guard InstalledAppCatalog.turnRunLoop(until: { !hud.isVisible }, timeout: 2.0) else {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let state = hud.showsFinishLine ? "still accepting input" : "still fading out"
            return problems + ["hovered finish card should have dismissed within 2s, \(state) after \(elapsed)s"]
        }

        // Once the finish card leaves, the queued medal takes its turn immediately.
        _ = AppCoordinator.evaluateEarnedMoments(
            store: store, hud: hud, hasBreakHUD: false, present: true, displayAsleep: false,
            idleSeconds: 0, at: clock.value.addingTimeInterval(1), pendingGoalMoment: &pendingGoal,
            openDayReview: { _ in })
        expect(hud.displayedMedal == MedalDesign(award: queuedMedal),
               "medal queued behind the finish card must show right after it, got \(String(describing: hud.displayedMedal))",
               &problems)
        return problems
    }

    // MARK: - 4. Finish Day early (with & without focus, milestones off), edits, relaunch, previous date

    private static func earlyFinishEditsAndRelaunch() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-finishline-early-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let cal = calendar(zone: "Europe/Berlin")
            let clock = TestClock(date(2026, 10, 20, 18, 5, in: cal))
            let scratch = SelfTest.scratchDirectory()
            let prefs = PersistenceStore(defaults: defaults)
            prefs.finishLineMinute = 18 * 60
            prefs.rewardsEnabled = false
            let archive = SessionArchive(directory: scratch, calendar: cal, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.periodCalendarBase = cal
            store.refresh()

            let hud = RewardHUD()
            defer { hud.dismissCelebration() }
            var pendingGoal: (day: Date, target: TimeInterval)? = nil

            // 4a. Scheduled crossing with NO focus today stays silent.
            _ = AppCoordinator.evaluateEarnedMoments(
                store: store, hud: hud, hasBreakHUD: false, present: true, displayAsleep: false,
                idleSeconds: 0, at: clock.value, pendingGoalMoment: &pendingGoal, openDayReview: { _ in })
            expect(!hud.showsFinishLine && prefs.finishLineSettledDays.isEmpty,
                   "scheduled finish time on a zero-focus day must stay silent", &problems)

            // 4b. Choosing Finish Day early with NO focus today AND Celebrate milestones OFF
            // still answers with neutral wording and no invented figures.
            clock.value = date(2026, 10, 21, 14, 0, in: cal)
            store.refresh()
            expect(store.canFinishEarlyToday && !store.isPastFinishLine,
                   "published finish-line flags should reflect before-line state", &problems)
            store.finishDayEarly()
            store.catchUpWithEngine()
            expect(store.isPastFinishLine && !store.canFinishEarlyToday,
                   "finishDayEarly should update published finish-line flags", &problems)
            let zeroContent = store.finishLineMomentContent(at: clock.value)
            expect(zeroContent?.title == "That's the day" && zeroContent?.detail == "No focus recorded today.",
                   "Finish Day with no focus should use neutral wording, got \(String(describing: zeroContent))",
                   &problems)
            _ = AppCoordinator.evaluateEarnedMoments(
                store: store, hud: hud, hasBreakHUD: false, present: true, displayAsleep: false,
                idleSeconds: 0, at: clock.value, pendingGoalMoment: &pendingGoal, openDayReview: { _ in })
            expect(hud.showsFinishLine,
                   "Finish Day with no focus and milestones off must still show the calm card", &problems)
            // Running evaluateEarnedMoments again with milestones off must NOT dismiss the open finish card.
            _ = AppCoordinator.evaluateEarnedMoments(
                store: store, hud: hud, hasBreakHUD: false, present: true, displayAsleep: false,
                idleSeconds: 0, at: clock.value.addingTimeInterval(1), pendingGoalMoment: &pendingGoal,
                openDayReview: { _ in })
            expect(hud.showsFinishLine,
                   "having Celebrate milestones off must not dismiss a visible finish card", &problems)
            hud.dismissCelebration()

            // 4c. Clock briefly set a month ahead and back must NOT silence unsettled days
            // or delete a reminder, while an already-settled day still does not replay.
            clock.value = date(2026, 10, 21, 18, 10, in: cal)
            expect(store.saveTomorrowIntention("Survive clock jump", from: clock.value) == .saved,
                   "saving reminder before clock jump failed", &problems)
            // Jump a month ahead and settle 21 Nov.
            clock.value = date(2026, 11, 21, 18, 10, in: cal)
            store.refresh()
            store.settleFinishLineMoment(on: clock.value)
            expect(prefs.finishLineSettledDays.contains(CalendarDay(date(2026, 11, 21, 0, 0, in: cal), calendar: cal)),
                   "future settled day should be recorded in settled list", &problems)
            // Return to 21 Oct (already settled earlier): must NOT replay.
            clock.value = date(2026, 10, 21, 18, 15, in: cal)
            store.refresh()
            let onAlreadySettled = store.finishLineMomentDecision(
                at: clock.value, isSessionActive: false, isInCall: false,
                hasBreakHUD: false, hasHUD: false, isAbsent: false)
            expect(onAlreadySettled == .none,
                   "returning to an already-settled day must never replay, got \(onAlreadySettled)", &problems)
            // Move to 22 Oct morning: reminder survived the month-ahead clock jump!
            clock.value = date(2026, 10, 22, 8, 30, in: cal)
            store.refresh()
            expect(store.morningIntention?.text == "Survive clock jump",
                   "clock briefly jumped a month ahead must not delete the reminder, got \(String(describing: store.morningIntention))",
                   &problems)
            store.dismissMorningIntention()

            // 4d. Next day (22 Oct): unsettled day still shows finish card despite Nov 21 in settled list;
            // Finish Day early while a session runs waits until stop, survives relaunch, and editing time never replays.
            clock.value = date(2026, 10, 22, 15, 0, in: cal)
            prefs.rewardsEnabled = true
            store.refresh()
            store.intent = "Draft notes"
            store.start()
            store.catchUpWithEngine()
            clock.advance(45 * 60)

            expect(store.canFinishEarlyToday, "should be able to finish day early before 18:00", &problems)
            store.finishDayEarly()
            store.catchUpWithEngine()
            expect(store.isPastFinishLine && !store.canFinishEarlyToday,
                   "finishDayEarly should cross today's line", &problems)
            expect(store.state == .running, "finishDayEarly must not interrupt a running session", &problems)
            let whileRunning = store.finishLineMomentDecision(
                at: clock.value, isSessionActive: true, isInCall: false,
                hasBreakHUD: false, hasHUD: false, isAbsent: false)
            expect(whileRunning == .wait, "moment must wait while session runs, got \(whileRunning)", &problems)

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
            reopened.refresh()
            expect(reopened.isPastFinishLine, "relaunch on same day after Finish Day must stay crossed", &problems)
            let onRelaunch = reopened.finishLineMomentDecision(
                at: clock.value, isSessionActive: false, isInCall: false,
                hasBreakHUD: false, hasHUD: false, isAbsent: false)
            expect(onRelaunch == .none, "relaunch on same day must not replay moment, got \(onRelaunch)", &problems)

            // Editing finish time later (to 19:00) after settling moves the line forward
            // and still does NOT celebrate a second time at 19:00.
            let model = SettingsModel(store: prefs, isTrackingEnabled: true, onChange: { reopened.refresh() },
                                      onTrackingChanged: { _ in }, now: { clock.value }, calendar: { cal })
            model.finishLineTime = date(2026, 10, 22, 19, 0, in: cal)
            expect(!reopened.isPastFinishLine, "moving finish time to 19:00 at 16:05 puts line ahead again", &problems)
            clock.value = date(2026, 10, 22, 19, 5, in: cal)
            reopened.refresh()
            expect(reopened.isPastFinishLine, "at 19:05 the edited 19:00 line is crossed", &problems)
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

    // MARK: - 5. Ribbon flag, quiet nudges, fresh breaks & name suggestions, setting off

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

            // Quiet fixture (Activity Rules enabled + real next-step prompt + saved next step):
            let quiet = Snapshotter.finishLineStore(for: .finishLineQuiet)
            quiet.engine.store.rewardsEnabled = false
            quiet.refresh()
            let quietProjection = quiet.storyDayProjection(on: quiet.now())
            let quietRibbon = quiet.mastheadRibbon(for: quietProjection)
            expect(quietRibbon?.finishLine != nil, "flag must remain when rewards are off", &problems)
            expect(quietRibbon?.pace == nil, "pace mark must go quiet after the finish line", &problems)
            expect(quiet.nextStepPrompt == nil,
                   "prompt asking to write a new next step must go quiet after the line", &problems)
            expect(quiet.focusNextStep?.step.text == "Ask for the revised elevation notes",
                   "saved next step must stay offered after the finish line, got \(String(describing: quiet.focusNextStep))",
                   &problems)
            let quietCoverage = quiet.ruleCoverageNotice(for: quietProjection)
            expect(quietCoverage?.contains("this app has no rule.") == true,
                   "rule coverage reason must stay after the finish line, got \(String(describing: quietCoverage))",
                   &problems)
            expect(quietCoverage?.contains("Open a stretch below to log it.") == false,
                   "rule coverage log-it invitation must go quiet after the finish line, got \(String(describing: quietCoverage))",
                   &problems)

            // With Finish line OFF, nothing differs from baseline behaviour.
            quiet.engine.store.finishLineMinute = nil
            quiet.engine.store.finishLineEarlyDay = nil
            quiet.refresh()
            let offProjection = quiet.storyDayProjection(on: quiet.now())
            let offRibbon = quiet.mastheadRibbon(for: offProjection)
            expect(!quiet.isPastFinishLine && !quiet.canFinishEarlyToday,
                   "setting off must clear published finish-line flags", &problems)
            expect(offRibbon?.finishLine == nil && offRibbon?.pace != nil,
                   "setting off must remove finish flag and keep pace mark", &problems)
            expect(quiet.nextStepPrompt != nil,
                   "setting off must leave the real next-step prompt visible", &problems)
            expect(quiet.focusNextStep?.step.text == "Ask for the revised elevation notes",
                   "setting off must keep the saved next step visible", &problems)
            let offCoverage = quiet.ruleCoverageNotice(for: offProjection)
            expect(offCoverage?.contains("Open a stretch below to log it.") == true,
                   "setting off must keep the full rule coverage wording, got \(String(describing: offCoverage))",
                   &problems)

            // CompactGoalPresentation omits behind/ahead pace wording when quiet.
            let behindGoal = GoalProgress(goal: 4 * 3_600, achieved: 3_600, typical: 2 * 3_600)
            let loud = CompactGoalPresentation(behindGoal, quiet: false)
            let hushed = CompactGoalPresentation(behindGoal, quiet: true)
            expect(loud.paceLine.contains("behind") && !hushed.paceLine.contains("behind") && hushed.paceLine.isEmpty,
                   "quiet goal presentation must drop pace wording, got '\(hushed.paceLine)'", &problems)

            // Fresh automatic break reminders go quiet after the line, while an existing
            // offer on screen and any user-started break timer stay as they are.
            guard let breakFixture = BreakStoreChecks.make() else {
                return problems + ["could not create isolated break fixture"]
            }
            defer { breakFixture.close() }
            let breakCal = middayCalendar(for: breakFixture.clock.value)
            breakFixture.store.periodCalendarBase = breakCal
            let parts = breakCal.dateComponents([.hour, .minute], from: breakFixture.clock.value)
            let nowMin = (parts.hour ?? 10) * 60 + (parts.minute ?? 0)
            breakFixture.persistence.finishLineMinute = FinishLine.clampedMinute(nowMin + 5)
            var dueCount = 0
            breakFixture.store.onBreakDue = { _ in dueCount += 1; return true }
            breakFixture.work(-55, 0)
            breakFixture.store.refresh()
            guard let existingOffer = breakFixture.store.pendingBreakPrompt else {
                return problems + ["expected break offer before the finish line"]
            }
            // Keep working across the finish line: existing offer stays intact, no fresh offer fires.
            breakFixture.work(0, 6)
            breakFixture.go(toMinute: 6)
            breakFixture.store.refresh()
            expect(breakFixture.store.pendingBreakPrompt == existingOffer && dueCount == 1,
                   "an existing break offer must stay on screen while still due after crossing the finish line",
                   &problems)
            // Once the stretch naturally rests past break credit, normal clean-up clears
            // `pendingBreakPrompt` even after the finish line (before the quiet return).
            breakFixture.go(toMinute: 16)
            breakFixture.store.refresh()
            expect(breakFixture.store.pendingBreakPrompt == nil && !breakFixture.store.isBreakDue,
                   "normal clean-up must clear a no-longer-due pending break prompt after the line", &problems)
            // Working another hour after the line offers no fresh break reminder.
            breakFixture.work(16, 76)
            breakFixture.go(toMinute: 76)
            breakFixture.store.refresh()
            expect(dueCount == 1 && breakFixture.store.pendingBreakPrompt == nil && !breakFixture.store.isBreakDue,
                   "fresh automatic break reminders must go quiet after the line, got dueCount=\(dueCount)", &problems)
            // User-started break timer still works after the line.
            breakFixture.store.startBreak()
            expect(breakFixture.store.isOnBreak, "user-started break must still run after the line", &problems)

            // Fresh session-name suggestions go quiet after the line, while one already on screen stays.
            problems += nameSuggestionsQuietAfterFinishLine()
            return problems
        }
    }

    @MainActor private static func nameSuggestionsQuietAfterFinishLine() -> [String] {
        var problems: [String] = []
        let suite = "fc-selftest-finishline-names-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
        defer { MemoryDefaults.remove(named: suite) }

        let cal = calendar(zone: "Europe/Berlin")
        let clock = TestClock(date(2026, 10, 21, 17, 20, in: cal))
        let scratch = SelfTest.scratchDirectory()
        let prefs = PersistenceStore(defaults: defaults)
        prefs.useAppleIntelligence = true
        prefs.finishLineMinute = 17 * 60 + 30
        let archive = SessionArchive(directory: scratch, calendar: cal, now: { clock.value })
        let usage = AppUsageArchive(directory: scratch, calendar: cal, now: { clock.value })
        let metadata = SessionMetadataArchive(directory: scratch)
        let r1 = SessionRecord(name: "", workType: .deepWork,
                               start: date(2026, 10, 21, 9, 0, in: cal),
                               end: date(2026, 10, 21, 9, 40, in: cal), workSeconds: 40 * 60)
        let r2 = SessionRecord(name: "", workType: .deepWork,
                               start: date(2026, 10, 21, 14, 0, in: cal),
                               end: date(2026, 10, 21, 14, 40, in: cal), workSeconds: 40 * 60)
        archive.append(r1)
        archive.append(r2)
        _ = metadata.saveNote("rewrote cache eviction logic", for: r1.id)
        _ = metadata.saveNote("fixed export table alignment", for: r2.id)

        let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                   schedulesDwell: false, now: { clock.value })
        let store = SessionStore(engine: engine, schedulesTicker: false, metadataArchive: metadata,
                                 now: { clock.value })
        store.periodCalendarBase = cal
        let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                      idle: .disabled, now: { clock.value })
        store.attach(tracker: tracker, usage: usage)
        store.refresh()

        let suggester = NameSuggester(store: store)
        var asks = 0
        suggester.responder = { _ in
            asks += 1
            return asks == 1 ? .fresh("Cache eviction") : .fresh("Export alignment")
        }
        // Before the finish line: first suggestion is offered.
        suggester.refresh()
        _ = InstalledAppCatalog.turnRunLoop(until: { !suggester.isAsking }, timeout: 5)
        expect(suggester.current?.name == "Cache eviction" && asks == 1,
               "before the line, first name suggestion should be offered, got \(String(describing: suggester.current?.name))",
               &problems)

        // Cross the finish line: the suggestion already on screen stays intact.
        clock.value = date(2026, 10, 21, 17, 45, in: cal)
        store.refresh()
        suggester.refresh()
        _ = InstalledAppCatalog.turnRunLoop(until: { !suggester.isAsking }, timeout: 5)
        expect(suggester.current?.name == "Cache eviction" && asks == 1,
               "suggestion already on screen must stay after crossing the finish line", &problems)

        // Answering it clears the card and does NOT offer or ask for the second unnamed session.
        suggester.keep()
        _ = InstalledAppCatalog.turnRunLoop(until: { !suggester.isAsking }, timeout: 5)
        expect(suggester.current == nil && asks == 1,
               "after the finish line, no fresh name suggestion may be offered (asks=\(asks))", &problems)

        // A fresh suggester started after the finish line asks nothing and offers nothing.
        let fresh = NameSuggester(store: store)
        var freshAsks = 0
        fresh.responder = { _ in freshAsks += 1; return .fresh("Late work") }
        fresh.refresh()
        _ = InstalledAppCatalog.turnRunLoop(until: { !fresh.isAsking }, timeout: 5)
        expect(fresh.current == nil && freshAsks == 0,
               "fresh name suggestions must stay quiet after the finish line (asks=\(freshAsks))", &problems)
        return problems
    }

    // MARK: - 6. First thing tomorrow: validation, midnight, quit, Friday->Monday, 7-day expiry, Start failure, backup

    private static func firstThingTomorrowLifecycleAndBackup() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-finishline-tomorrow-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let cal = calendar(zone: "Europe/Berlin")
            // Wednesday 21 Oct 2026 at 15:00
            let clock = TestClock(date(2026, 10, 21, 15, 0, in: cal))
            let scratch = SelfTest.scratchDirectory()
            let prefs = PersistenceStore(defaults: defaults)
            prefs.finishLineMinute = 17 * 60 + 30
            let archive = SessionArchive(directory: scratch, calendar: cal, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.periodCalendarBase = cal

            // Review opened BEFORE the line (15:00) does not show First thing tomorrow yet,
            // shows it once the line passes (18:00), keeps it and its draft after midnight,
            // and hides the field (while keeping the draft) when Finish line is turned off.
            let openedDay = cal.startOfDay(for: clock.value)
            expect(!store.showsTomorrowIntention(for: openedDay, openedOnCurrentDay: true),
                   "Day Review opened before the line must not show First thing tomorrow yet", &problems)
            expect(!store.dailyReviewSnapshot().showsTomorrowIntention,
                   "Day Review before the line must not show First thing tomorrow", &problems)

            // After the line, Day Review offers First thing tomorrow on today, not on past days.
            clock.value = date(2026, 10, 21, 23, 50, in: cal)
            store.refresh()
            expect(store.showsTomorrowIntention(for: openedDay, openedOnCurrentDay: true),
                   "Day Review opened before the line must show First thing tomorrow once the line passes", &problems)
            expect(store.dailyReviewSnapshot().showsTomorrowIntention,
                   "Day Review after the line must offer First thing tomorrow", &problems)
            let yesterday = cal.date(byAdding: .day, value: -1, to: clock.value)!
            expect(!store.showsTomorrowIntention(for: yesterday, openedOnCurrentDay: false)
                   && !store.dailyReviewSnapshot(on: yesterday).showsTomorrowIntention,
                   "past Day Review must not show First thing tomorrow", &problems)

            // Overlong text with the shared Save/Finish commit fails validation, sets draft.error,
            // marks unsaved work, and blocks interactive quit instead of closing silently.
            let reviewedDay = cal.startOfDay(for: clock.value)
            let draft = store.inlineDrafts.tomorrowIntention(for: reviewedDay, calendar: cal)
            let overlong = String(repeating: "a", count: FinishLine.intentionCharacterLimit + 1)
            draft.edit(overlong, in: store)
            expect(store.holdsUnsavedWork, "unsaved First thing tomorrow draft must register in holdsUnsavedWork", &problems)
            expect(!store.commitTomorrowIntentionDraft(draft) && !draft.error.isEmpty,
                   "overlong text with Save or Finish must fail validation and populate error", &problems)
            var quitFailure: QuitNoteSaveFailure?
            let quitReply = store.prepareForTermination(quit: nil, isInteractive: true, prompt: { failure in
                quitFailure = failure
                return .cancelQuit
            })
            expect(quitReply == .terminateCancel && quitFailure?.failedReminders == 1,
                   "quitting with an invalid First thing tomorrow draft must prompt and cancel, got \(String(describing: quitFailure))",
                   &problems)

            // Midnight passes while Day Review (opened before the line) stays open:
            // field stays visible, draft stays tied to Oct 21 -> Oct 22; turning Finish line off
            // hides the field while keeping the draft intact.
            draft.edit("Ship the release notes", in: store)
            clock.value = date(2026, 10, 22, 0, 10, in: cal)
            store.refresh()
            expect(store.showsTomorrowIntention(for: openedDay, openedOnCurrentDay: true),
                   "Day Review opened before the line must keep First thing tomorrow after midnight", &problems)
            prefs.finishLineMinute = nil
            store.refresh()
            expect(!store.showsTomorrowIntention(for: openedDay, openedOnCurrentDay: true),
                   "turning Finish line off must hide First thing tomorrow", &problems)
            expect(store.inlineDrafts.tomorrowIntention(for: openedDay, calendar: cal).text == "Ship the release notes",
                   "turning Finish line off must keep the unsaved draft", &problems)
            prefs.finishLineMinute = 17 * 60 + 30
            store.refresh()
            expect(store.commitTomorrowIntentionDraft(draft) && draft.error.isEmpty,
                   "valid draft saved after midnight should commit against the pinned reviewed day", &problems)
            expect(prefs.firstThingTomorrow?.forDay == CalendarDay(date(2026, 10, 22, 0, 0, in: cal), calendar: cal),
                   "midnight commit must target 22 Oct (day after reviewed 21 Oct), got \(String(describing: prefs.firstThingTomorrow?.forDay))",
                   &problems)

            // Draft for Monday (reviewed Sunday 18 Oct), save Tuesday (reviewed Monday 19 Oct), quit:
            // saving Tuesday discards the older Monday draft, and even a stale Monday draft edited
            // later must never overwrite Tuesday's saved reminder on quit.
            let sunday = date(2026, 10, 18, 19, 0, in: cal)
            let monday = date(2026, 10, 19, 19, 0, in: cal)
            let mondayDraft = store.inlineDrafts.tomorrowIntention(for: sunday, calendar: cal)
            mondayDraft.edit("Stale Monday draft", in: store)
            expect(store.saveTomorrowIntention("Tuesday plan", from: monday) == .saved,
                   "saving Tuesday reminder failed", &problems)
            expect(store.inlineDrafts.tomorrowIntentions[CalendarDay(sunday, calendar: cal)] == nil,
                   "saving Tuesday reminder must discard earlier Monday draft", &problems)
            let lateMondayDraft = store.inlineDrafts.tomorrowIntention(for: sunday, calendar: cal)
            lateMondayDraft.edit("Late stale Monday draft", in: store)
            let staleQuit = store.saveNoteDraftsForQuit()
            expect(staleQuit.allSaved && prefs.firstThingTomorrow?.text == "Tuesday plan"
                   && prefs.firstThingTomorrow?.forDay == CalendarDay(date(2026, 10, 20, 0, 0, in: cal), calendar: cal),
                   "quit save must never replace a saved reminder for a later target day, got \(String(describing: prefs.firstThingTomorrow))",
                   &problems)

            // Clearing a saved reminder to blank on purpose is saved on quit too.
            let clearDraft = store.inlineDrafts.tomorrowIntention(for: monday, calendar: cal)
            clearDraft.syncIfClean(saved: "Tuesday plan")
            clearDraft.edit("", in: store)
            expect(clearDraft.unsavedText == "" && store.holdsUnsavedWork,
                   "intentional blank clear must be tracked as an unsaved change", &problems)
            let clearQuit = store.saveNoteDraftsForQuit()
            expect(clearQuit.allSaved && prefs.firstThingTomorrow == nil,
                   "clearing First thing tomorrow on purpose must be saved on quit", &problems)

            // Valid unsaved draft is automatically saved during quit handling.
            let quitDay = date(2026, 10, 22, 18, 30, in: cal)
            clock.value = quitDay
            store.refresh()
            let quitDraft = store.inlineDrafts.tomorrowIntention(for: quitDay, calendar: cal)
            quitDraft.edit("Check the survey numbers", in: store)
            let attempt = store.saveNoteDraftsForQuit()
            expect(attempt.allSaved && prefs.firstThingTomorrow?.text == "Check the survey numbers",
                   "quit handling must save a valid unsaved First thing tomorrow draft", &problems)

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

            // Friday note (23 Oct evening -> forDay Saturday 24 Oct) is there on Monday (26 Oct),
            // survives automatic morning work, hides only while a session runs, hides when Finish line
            // is off, and is dropped after 7 days (Saturday 31 Oct).
            clock.value = date(2026, 10, 23, 18, 0, in: cal) // Friday
            store.refresh()
            expect(store.saveTomorrowIntention("Finish the field guide maps", from: clock.value) == .saved,
                   "saving Friday intention failed", &problems)
            expect(store.morningIntention == nil,
                   "First thing tomorrow must not show on the evening it was written", &problems)

            // Monday 26 Oct morning (2 days after Saturday forDay): shown!
            clock.value = date(2026, 10, 26, 8, 30, in: cal)
            store.refresh()
            expect(store.morningIntention?.text == "Finish the field guide maps",
                   "Friday note must be shown on Monday morning, got \(String(describing: store.morningIntention))",
                   &problems)

            // Automatic session runs Monday 08:35..08:55: hidden while running, back once stopped!
            expect(store.startAutomatically(workType: .deepWork, name: "Morning mail",
                                            backdatedTo: clock.value, because: "Automatic rule"),
                   "automatic session should start on Monday morning", &problems)
            store.catchUpWithEngine()
            expect(store.morningIntention == nil,
                   "morning reminder must hide while a session is running", &problems)
            clock.advance(20 * 60)
            expect(store.stopAutomatically(endingAt: clock.value), "automatic session should stop cleanly", &problems)
            store.catchUpWithEngine()
            expect(store.finishLineFocusedSeconds(at: clock.value) >= 19 * 60,
                   "automatic work should record focus today", &problems)
            expect(store.morningIntention?.text == "Finish the field guide maps",
                   "automatic focus work must not make the Friday note vanish before it is seen", &problems)

            // Turning Finish line off hides the morning reminder; turning it back on restores it.
            prefs.finishLineMinute = nil
            store.refresh()
            expect(store.morningIntention == nil, "morning reminder must hide when Finish line is off", &problems)
            prefs.finishLineMinute = 17 * 60 + 30
            store.refresh()
            expect(store.morningIntention?.text == "Finish the field guide maps",
                   "turning Finish line back on should show the still-eligible reminder", &problems)

            // Day 6 after Saturday forDay (Friday 30 Oct): still eligible (< 7 days).
            clock.value = date(2026, 10, 30, 8, 30, in: cal)
            store.refresh()
            expect(store.morningIntention?.text == "Finish the field guide maps",
                   "reminder on day 6 should still show", &problems)

            // Day 7 after Saturday forDay (Saturday 31 Oct): hidden (not deleted in case of clock jump).
            clock.value = date(2026, 10, 31, 8, 30, in: cal)
            store.refresh()
            expect(store.morningIntention == nil && prefs.firstThingTomorrow != nil,
                   "reminder must be hidden after 7 days without being deleted from storage", &problems)

            // Start & Dismiss flow + Start failure keeps the reminder text and publishes the usual error.
            clock.value = date(2026, 11, 1, 18, 0, in: cal)
            store.refresh()
            expect(store.saveTomorrowIntention("Review pull request", from: clock.value) == .saved,
                   "saving reminder for Start/Dismiss check failed", &problems)
            clock.value = date(2026, 11, 2, 8, 30, in: cal)
            store.refresh()
            expect(store.startMorningIntention(), "Start should begin the planned session", &problems)
            store.catchUpWithEngine()
            expect(store.state == .running && store.activeIntent == "Review pull request",
                   "Start should run a session named 'Review pull request', got '\(store.activeIntent)'", &problems)
            expect(store.morningIntention == nil, "after Start, morning reminder must not reappear", &problems)
            clock.advance(5 * 60)
            store.stop()
            store.catchUpWithEngine()
            expect(store.morningIntention == nil, "after stopping, consumed reminder must stay gone", &problems)

            // Dismiss path.
            clock.value = date(2026, 11, 2, 18, 0, in: cal)
            expect(store.saveTomorrowIntention("Clean inbox", from: clock.value) == .saved,
                   "saving Dismiss reminder failed", &problems)
            clock.value = date(2026, 11, 3, 8, 30, in: cal)
            store.refresh()
            // Yesterday's review is still open, showing the reminder unedited.
            let openReview = TomorrowIntentionDraft(reviewedDay: date(2026, 11, 2, 0, 0, in: cal))
            openReview.syncIfClean(saved: "Clean inbox")
            store.dismissMorningIntention()
            expect(store.morningIntention == nil, "Dismiss should hide the morning reminder", &problems)
            expect(store.commitTomorrowIntentionDraft(openReview) && store.morningIntention == nil,
                   "finishing an unedited review must not bring a dismissed reminder back", &problems)

            // Start failure (ending a standalone break while history is read-only):
            // keeps the reminder text and shows the app's usual error message.
            let roSuite = "fc-selftest-finishline-ro-\(UUID().uuidString)"
            guard let roDefaults = MemoryDefaults.suite(named: roSuite) else { return problems + ["could not create ro defaults"] }
            defer { MemoryDefaults.remove(named: roSuite) }
            let roPrefs = PersistenceStore(defaults: roDefaults)
            roPrefs.finishLineMinute = 17 * 60 + 30
            let roClock = TestClock(date(2026, 11, 4, 8, 30, in: cal))
            roPrefs.firstThingTomorrow = TomorrowIntention(
                text: "Keep this reminder on failure",
                forDay: CalendarDay(roClock.value, calendar: cal),
                dismissed: false)
            let roDir = SelfTest.scratchDirectory()
            try? FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
            try? Data("not json".utf8).write(to: roDir.appendingPathComponent("sessions.json"))
            let roArchive = SessionArchive(directory: roDir, calendar: cal,
                                           now: { roClock.value }, writeOverride: { _ in "Disk full." })
            expect(roArchive.isReadOnly, "corrupt archive whose rewrite fails should enter read-only mode", &problems)
            let roEngine = SessionEngine(store: roPrefs, archive: roArchive, ownBundleID: FocusConstants.bundleIdentifier,
                                         schedulesDwell: false, now: { roClock.value })
            let roStore = SessionStore(engine: roEngine, schedulesTicker: false,
                                       now: { roClock.value }, readDisplayAwake: { true })
            roStore.periodCalendarBase = cal
            roStore.refresh()
            roStore.startBreak()
            expect(roStore.isOnBreak, "standalone break should start before testing Start failure", &problems)
            roClock.advance(2 * 60)
            expect(!roStore.startMorningIntention(),
                   "Start should fail when ending the active break cannot write to read-only history", &problems)
            expect(roStore.morningIntention?.text == "Keep this reminder on failure",
                   "failed Start must keep the morning reminder text intact", &problems)
            expect(roStore.focusOperationFailure != nil,
                   "failed Start must publish the app's usual error message", &problems)
            return problems
        }
    }
}
