import Foundation

/// Periods keep the same composition through Stop. Reports use the rules
/// their stretches began under, while range goals compare current targets.
enum HistoricalReportingChecks: CheckSuite {
    private typealias Goals = Pro147GoalsChecks

    static let tests: [(String, () -> [String])] = [
        ("Live and saved focus quality agree across midnight, a month end and a week end", overnightQuality),
        ("The repeated hour counts once per occurrence and an overnight pause stays on its days", repeatedHourQuality),
        ("History compares current targets without changing yesterday's recorded outcome", currentTargets),
        ("A filing notice leaves direct, app and rule credit to the goal row", creditedFiling),
        ("Session reports use each stretch's dated focus rule across midnight and Stop", datedReport)
    ]

    private static func overnightQuality() -> [String] {
        MainActor.assumeIsolated {
            let calendar = Calendar.current.forPeriods
            // Wednesday, first of a month on Wednesday, and Monday.
            return [(6, 10), (7, 1), (6, 15)].flatMap { month, day in
                let midnight = calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
                return checkQuality(midnight: midnight, calendar: calendar, today: 600, yesterday: 3_600)
            }
        }
    }

    private static func repeatedHourQuality() -> [String] {
        MainActor.assumeIsolated {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
            let midnight = calendar.date(from: DateComponents(year: 2026, month: 4, day: 5))!
            // 23:00 to 04:00, with two 02:00 hours and a 23:45 to 00:15 pause.
            return checkQuality(midnight: midnight, calendar: calendar.forPeriods, today: 17_100, yesterday: 2_700)
        }
    }

    private static func currentTargets() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let rig = Goals.makeHarness(recordingSince: 4) else { return ["No goal fixture"] }
            defer { rig.cleanUp() }
            let start = Goals.day(-1).addingTimeInterval(9 * 3_600)
            let coding = WorkTypeDefinition(id: "custom.coding", name: "Coding", symbolName: "hammer", hue: .blue)
            let former = WorkTypeDefinition(id: "custom.former", name: "Former", symbolName: "book", hue: .blue,
                                            isRetired: true)
            rig.persistence.workTypeDefinitions = [coding, former]
            rig.archive.append(Goals.focus(start, minutes: 45))
            rig.usage.record(Goals.use("com.apple.dt.Xcode", "Xcode", start, minutes: 45))
            let recorded = DailyGoalResult(goalID: UUID(), target: .category(coding.id), kind: .target,
                                           amount: 1_800, counted: 2_700, met: true)
            let retired = DailyGoalResult(goalID: UUID(), target: .category(former.id), kind: .target,
                                          amount: 1_200, counted: 0, met: false)
            var paused = recorded
            paused.paused = true
            rig.persistence.goalResultsByDay = [Goals.key(-1): [recorded, retired], Goals.key(-2): [paused]]

            func rates(_ seconds: TimeInterval) -> [InsightGoalRate] {
                rig.persistence.dailyGoalItems = [DailyGoalItem(id: recorded.goalID, target: recorded.target,
                                                               kind: .target, seconds: seconds)]
                WorkTypeCatalog.shared.apply(customisations: [coding, former], goals: [coding.id: seconds])
                return rig.store.insightRangeFacts(scope: .day, anchoredAt: Goals.day(0), limit: 3).goalRates
            }
            expect(rates(1_800).first?.metDays == 1, "45 minutes in Xcode missed a 30-minute target", &problems)
            let current = rates(3_600)
            expect(current == [InsightGoalRate(workType: coding.workType, goal: 3_600, metDays: 0, focusedDays: 1)],
                   "Current targets counted the retired goal or an unfocused day: \(current)", &problems)
            expect(InsightGoalRate.title.contains("today’s") && current.first?.comparison(target: "1h").contains("would meet today’s") == true,
                   "History did not identify the current target", &problems)
            let yesterday = rig.store.categoryGoals(on: start)
            expect(yesterday.contains { $0.type == coding.workType && $0.isMet && $0.goal == 1_800 }
                   && yesterday.contains { $0.type == former.workType } && rig.store.categoryGoals(on: Goals.day(-2)).isEmpty,
                   "Saved results changed with the target: \(yesterday)", &problems)
            return problems
        }
    }

    private static func creditedFiling() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let rig = Goals.makeHarness(recordingSince: 2) else { return ["No goal fixture"] }
            defer { rig.cleanUp() }
            let coding = WorkTypeDefinition(id: "custom.coding", name: "Coding", symbolName: "hammer", hue: .blue)
            rig.persistence.workTypeDefinitions = [coding]
            rig.persistence.dailyGoalItems = [DailyGoalItem(target: .category(coding.id), kind: .target, seconds: 1_800)]
            WorkTypeCatalog.shared.apply(customisations: [coding], goals: [coding.id: 1_800])
            let xcode = "com.apple.dt.Xcode", tool = "test.tool"
            rig.persistence.activityRules = [ActivityRule(name: "Tools", workType: coding.workType, bundleIDs: [xcode, tool])]
            let start = rig.clock.value.addingTimeInterval(-3_600)
            let end = start.addingTimeInterval(1_800)
            rig.archive.append(SessionRecord(name: "Coding", workType: .deepWork, start: start, end: end, workSeconds: 1_800))
            // Leave room below the ring cap, so double-counting Xcode through
            // both the app and rule paths would really change the result.
            rig.archive.append(Goals.focus(end, minutes: 15))
            rig.usage.record(Goals.use(xcode, "Xcode", start, minutes: 15))
            rig.usage.record(Goals.use(tool, "Tool", start.addingTimeInterval(900), minutes: 15))
            rig.usage.record(Goals.use("com.figma.Desktop", "Figma", end, minutes: 15))
            guard let tidy = rig.store.nameCategoryTidies(rules: rig.settings.activityRules, on: start).first else {
                return ["No filing offer for a session named Coding"]
            }
            expect(tidy.sentence == "Today, 1 session named “Coding” is filed under Deep work.",
                   "The filing notice said \(tidy.sentence)", &problems)
            func credit() -> TimeInterval {
                rig.store.unifiedGoalRows(on: start).first { $0.kind == .categoryTarget(coding.workType) }?.achieved ?? -1
            }
            SelfTest.expectClose(credit(), 1_800, "Credit through Xcode and the rule", &problems)
            var changes = rig.store.fileSessionsUnderTheirNamedCategory(tidy, settings: rig.settings)
            expect(changes.corrections.count == 1, "Move said \(changes.sentence)", &problems)
            SelfTest.expectClose(credit(), 1_800, "Direct credit with the same app and rule", &problems)
            expect(rig.store.undoNameCategoryTidy(&changes, settings: rig.settings), "Undo was refused", &problems)
            SelfTest.expectClose(credit(), 1_800, "App and rule credit after Undo", &problems)
            return problems
        }
    }

    private static func datedReport() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for countedBefore in [true, false] {
                guard let rig = Goals.makeHarness(recordingSince: 3) else { return ["No report fixture"] }
                defer { rig.cleanUp() }
                let midnight = Goals.day(0)
                var type = WorkTypeDefinition(id: "custom.reading", name: "Reading", symbolName: "book", hue: .blue)
                type.countsTowardFocus = !countedBefore
                type.focusRuleChanges = [FocusRuleChange(from: midnight, countedBefore: countedBefore)]
                rig.persistence.workTypeDefinitions = [type]
                WorkTypeCatalog.shared.apply(customisations: [type])
                let engine = rig.store.engine, thread = UUID()
                rig.clock.value = midnight.addingTimeInterval(-3_600)
                engine.start(workType: type.workType, intent: "Novel", threadID: thread)
                rig.clock.advance(4_200)
                func report(on date: Date) -> SessionReport? {
                    let entries = SessionDigest.entries(records: rig.archive.records, running: rig.store.runningThread(),
                                                        now: rig.clock.value, day: date)
                    guard case .session(let session)? = entries.first else { return nil }
                    return SessionReport.make(for: session, store: rig.store)
                }
                let expected: SessionReport.Focus = countedBefore ? .included : .excluded
                expect(report(on: midnight)?.focus == expected, "Live report used today's rule, expected \(expected)", &problems)
                guard engine.stop() else { return ["Could not save overnight reading"] }
                expect(report(on: midnight)?.focus == expected && report(on: midnight.addingTimeInterval(-1))?.focus == expected,
                       "Stop or midnight changed the earlier rule \(expected)", &problems)
                rig.clock.advance(600)
                engine.start(workType: type.workType, intent: "Novel", threadID: thread)
                rig.clock.advance(1_200)
                let mixed: SessionReport.Focus = .mixed(countedBefore ? 600 : 1_200)
                expect(report(on: midnight)?.focus == mixed, "Live combined report should show \(mixed)", &problems)
                guard engine.stop() else { return ["Could not save today's reading"] }
                expect(report(on: midnight)?.focus == mixed, "Saved combined report should show \(mixed)", &problems)
            }
            return problems
        }
    }

    @MainActor private static func checkQuality(midnight: Date, calendar: Calendar,
                                                 today: TimeInterval, yesterday: TimeInterval) -> [String] {
        var problems: [String] = []
        let start = midnight.addingTimeInterval(-3_600), prior = start.addingTimeInterval(-7_200)
        let clock = TestClock(start)
        let paused = yesterday < 3_600
        let end = midnight.addingTimeInterval(today + (paused ? 900 : 0))
        let admin = SessionRecord(name: "Admin first", workType: .admin, start: prior,
                                  end: prior.addingTimeInterval(1_800), workSeconds: 1_800)
        let suite = "fc-selftest-range-quality-\(UUID())"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["No isolated preferences"] }
        defer { MemoryDefaults.remove(named: suite) }
        let archive = SelfTest.makeArchive(clock, records: [admin], calendar: calendar)
        let engine = SessionEngine(store: PersistenceStore(defaults: defaults), archive: archive,
                                   schedulesDwell: false, now: { clock.value })
        let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
        store.periodCalendarBase = calendar
        let usage = SelfTest.makeUsageArchive(clock, sessions: [
            AppUsageSession(bundleID: "test.admin", appName: "Admin", start: prior, end: admin.end),
            AppUsageSession(bundleID: "test.work", appName: "Work", start: start, end: end)
        ], accurateFrom: calendar.date(byAdding: .day, value: -10, to: midnight))
        let tracker = AppUsageTracker(archive: usage, ownBundleID: "test.self", idle: .disabled, now: { clock.value })
        store.attach(tracker: tracker, usage: usage)
        store.setInsightsVisible(true)
        store.setDashboardVisible(true)
        engine.start(workType: .deepWork, intent: "Late")
        if paused {
            clock.advance(yesterday)
            engine.transition(on: .manualPause)
            clock.advance(1_800)
            engine.transition(on: .manualResume)
        }
        clock.value = end
        store.updateTimeDrivenFigures()
        for stopped in [false, true] {
            if stopped {
                guard engine.stop() else { return ["Could not stop the overnight session"] }
                store.refresh()
            }
            for scope in [InsightRange.week, .month] {
                let component: Calendar.Component = scope == .week ? .weekOfYear : .month
                let bothDays = calendar.dateInterval(of: component, for: end)!.start < midnight
                let deep = today + (bothDays ? yesterday : 0)
                let share = deep / (deep + (bothDays ? 1_800 : 0))
                let facts = store.insightRangeFacts(scope: scope, anchoredAt: end, limit: 1, calendar: calendar)
                let surface = store.insightSurface(for: scope)
                let label = "\(scope), \(midnight), stopped \(stopped)"
                SelfTest.expectClose(facts.categories.first(where: { $0.workType == .deepWork })?.seconds ?? -1,
                                     deep, "Deep work on the chart, \(label)", &problems)
                SelfTest.expectClose(facts.categories.first(where: { $0.workType == .admin })?.seconds ?? 0,
                                     bothDays ? 1_800 : 0, "Admin on the chart, \(label)", &problems)
                expect(surface.quality?.headline == "Deep work was \(DurationText.percent(share)) of focused time",
                       "Quality for \(label) read \(surface.quality?.headline ?? "nil")", &problems)
                if deep >= 1_800 {
                    expect(surface.categories?.headline.contains("Deep work") == true,
                           "Category hours for \(label) missed Deep work", &problems)
                }
            }
            for (offset, expected) in [(0, today), (1, yesterday), (0, today)] {
                let date = calendar.date(byAdding: .day, value: -offset, to: midnight)!
                let facts = store.insightRangeFacts(scope: .day, anchoredAt: date, limit: 1, calendar: calendar)
                SelfTest.expectClose(facts.categories.first(where: { $0.workType == .deepWork })?.seconds ?? -1,
                                     expected, "Day chart for \(date), stopped \(stopped)", &problems)
                if calendar.timeZone == Calendar.current.timeZone {
                    store.selectDay(offset: offset)
                    let seconds = store.focusQuality.byWorkType.first { $0.workType == .deepWork }?.seconds
                    SelfTest.expectClose(seconds ?? -1, expected, "Selected day \(date), stopped \(stopped)", &problems)
                }
            }
        }
        return problems
    }
}
