import Foundation

enum DayReadingChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("The rail changes from Yesterday to no card to an evening review at the recorded time", cardChanges),
        ("The rail has its morning or evening card on the first frame", firstCardReading),
        ("The evening card updates at the minute boundary while the recorder is idle", idleCardBoundary),
        ("Day Review compares with preceding days and leaves sparse comparisons out", comparisons),
        ("The ribbon separates focus, rest, missing time and observed agent work", ribbon),
        ("Day Review records accomplishments on the selected date and classifies completed next steps", writing),
        ("The comparison mark and bar lengths agree at low app switching rates", comparisonMarks),
        ("Ribbon actions open the selected entry, including inside a folded run", ribbonActions),
        ("Second ticks reuse the ribbon and recap, and minute ticks reuse earlier comparisons", readingCost),
        ("Day Review writing survives reopening and protects the new project history fields", savedWriting),
        ("A session with unknown pause times keeps its category colour on the ribbon", unknownPauses),
        ("Day Review includes both kinds of finished project work on their saved day", projectWork)
    ]

    private static func cardChanges() -> [String] {
        var problems: [String] = []
        func phase(_ hour: Int, _ focus: TimeInterval, usualFinish: TimeInterval? = nil,
                   yesterday: Bool = true) -> TodayCardPhase {
            TodayCardPhase(focus: focus, clockTime: Double(hour * 3_600), usualFinish: usualFinish,
                           showsYesterday: yesterday)
        }
        expect(phase(5, 0) == .yesterday, "an empty day at 5 am did not look back", &problems)
        expect(phase(8, 60, yesterday: false) == .none, "dismissed Yesterday came back", &problems)
        expect(phase(12, 7_199) == .yesterday, "Yesterday left before two hours of focus", &problems)
        expect(phase(12, 7_200) == .none, "Yesterday stayed after two hours of focus", &problems)
        expect(phase(16, 7_200) == .none, "fallback evening began before 5 pm", &problems)
        expect(phase(17, 7_200) == .evening, "fallback evening did not begin at 5 pm", &problems)
        expect(phase(16, 60, usualFinish: 16 * 3_600) == .evening, "known usual finish was ignored", &problems)
        expect(phase(19, 0, yesterday: false) == .none, "empty evening claimed a day so far", &problems)
        return problems
    }

    private static func comparisons() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = Snapshotter.dayReadingStore(for: .dailyReview)
            let now = store.now()
            let today = store.dailyReviewSnapshot()
            let pastDate = store.periodCalendar.date(byAdding: .day, value: -1, to: now) ?? now
            let past = store.dailyReviewSnapshot(on: pastDate)
            expect(today.rhythm.pairs.count == 3 && today.rhythm.clockComparison != nil,
                   "expected three measures and a clock comparison, got \(today.rhythm.pairs)", &problems)
            expect(past.rhythm.pairs.first?.usual == 3 * 3_600,
                   "the baseline for yesterday used later work: \(past.rhythm.pairs)", &problems)
            expect(today.rhythm.pairs.first(where: { $0.measure == .switches })?.actual ?? 9 < 1,
                   "switches per hour did not use the recorded visits", &problems)
            expect(today.rhythm.movedCategories.contains { $0.type == .deepWork && $0.delta == 90 * 60 },
                   "missing changed category: \(today.rhythm.movedCategories)", &problems)
            let sparse = Snapshotter.dayReadingStore(for: .dailyReviewSparse).dailyReviewSnapshot()
            expect(!sparse.rhythm.hasHistory && sparse.rhythm.pairs.isEmpty,
                   "a single earlier day supplied pairs", &problems)
            return problems
        }
    }

    private static func firstCardReading() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let morning = Snapshotter.dayReadingStore(for: .storyBriefing)
            let yesterday = TodayBriefing(store: morning, openReview: { _ in }).visibleReading
            expect(yesterday?.yesterday != nil && yesterday?.ribbon != nil && yesterday?.goal != nil,
                   "the empty morning frame omitted Yesterday's picture", &problems)
            let noon = Snapshotter.dayReadingStore(for: .storyDayMidday)
            expect(TodayBriefing(store: noon, openReview: { _ in }).visibleReading == nil,
                   "the midday frame added a recap card", &problems)
            let evening = Snapshotter.dayReadingStore(for: .storyDayEvening)
            let today = TodayBriefing(store: evening, openReview: { _ in }).visibleReading
            expect(today?.date == evening.periodCalendar.startOfDay(for: evening.now()) && today?.yesterday == nil,
                   "the evening frame omitted the current day's recap", &problems)
            return problems
        }
    }

    private static func idleCardBoundary() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let calendar = Calendar.current
            let day = calendar.startOfDay(for: SelfTest.base)
            guard let before = calendar.date(bySettingHour: 16, minute: 59, second: 59, of: day),
                  let start = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: day) else {
                return ["could not set the local clock for the evening switch"]
            }
            let time = TestClock(before)
            let engine = SelfTest.makeEngine(time)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { time.value })
            engine.archive.append(SessionRecord(name: "Proofread", workType: .deepWork, start: start,
                                                end: start.addingTimeInterval(7_200), workSeconds: 7_200))
            store.setDashboardVisible(true)
            store.updateTimeDrivenFigures()
            expect(store.state == .idle && store.todayCardReading() == nil,
                   "the fixture expected an idle store and no card before 5 pm", &problems)
            let previousMinute = store.clock.storyMinute
            time.advance(1)
            store.updateTimeDrivenFigures()
            expect(store.clock.storyMinute != previousMinute, "the rail was not notified of the new minute", &problems)
            expect(store.todayCardReading()?.date == day, "the rail did not offer the evening card", &problems)
            return problems
        }
    }

    private static func ribbon() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = Snapshotter.dayReadingStore(for: .storyDayMidday)
            guard let ribbon = store.dayRibbon(for: store.storyDayProjection(on: store.now())) else {
                return ["today had activity without a ribbon"]
            }
            expect(ribbon.span.end == store.now(), "live ribbon stopped before now", &problems)
            expect(ribbon.segments.contains { $0.kind == .focus(.deepWork) && $0.target != nil },
                   "the recorded focus mark did not carry its entry", &problems)
            expect(ribbon.segments.contains { $0.kind == .quiet && $0.title == "Coffee" },
                   "the recorded break did not get a quiet mark", &problems)
            expect(ribbon.segments.contains { $0.kind == .gap }, "unrecorded time was filled", &problems)
            expect(ribbon.segments.filter { $0.kind == .agent }.map(\.span.duration) == [1_200],
                   "the ribbon did not draw just the observed agent interval", &problems)
            let pastDate = store.periodCalendar.date(byAdding: .day, value: -1, to: store.now()) ?? store.now()
            let past = store.dayRibbon(for: store.storyDayProjection(on: pastDate))
            let first = store.periodCalendar.date(bySettingHour: 8, minute: 0, second: 0, of: pastDate)
            let last = store.periodCalendar.date(bySettingHour: 16, minute: 30, second: 0, of: pastDate)
            expect(past?.span.start == first && past?.span.end == last,
                   "the past ribbon did not stop at its first and last activity", &problems)
            expect(past?.pace?.byNow == false, "past pace did not use full days", &problems)
            return problems
        }
    }

    private static func unknownPauses() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let time = TestClock(SelfTest.base.addingTimeInterval(7_200))
            let engine = SelfTest.makeEngine(time)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { time.value })
            // Ninety minutes holding eighty of work, with no record of when it paused.
            engine.archive.append(SessionRecord(name: "Proofread", workType: .deepWork, start: SelfTest.base,
                                                end: SelfTest.base.addingTimeInterval(5_400), workSeconds: 4_800))
            let segments = store.dayRibbon(for: store.storyDayProjection(on: time.value))?.segments ?? []
            let session = segments.filter { $0.title.hasPrefix("Proofread") }
            expect(session.map(\.kind) == [.focus(.deepWork)] && session.first?.span.duration == 5_400,
                   "the session should be one focus mark over its whole span, got \(session)", &problems)
            expect(session.first?.title.contains("unknown times") == true,
                   "the mark did not say its pause times are unknown", &problems)
            return problems
        }
    }

    private static func writing() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = Snapshotter.dayReadingStore(for: .dailyReview)
            let yesterday = store.periodCalendar.date(byAdding: .day, value: -1, to: store.now()) ?? store.now()
            let id = UUID()
            expect(store.saveDayReviewAccomplishment("Proofread the map", on: yesterday, id: id) == .saved,
                   "could not save a past day's accomplishment", &problems)
            expect(store.saveDayReviewAccomplishment("Proofread the map", on: yesterday, id: id) == .saved,
                   "retrying a successful save failed", &problems)
            let navigation = MainWindowModel(store: store)
            navigation.openDayReview(yesterday)
            expect(navigation.dayReviewDate == yesterday && store.isToday,
                   "a past day review changed the Story date or lost its own", &problems)
            let past = store.dailyReviewSnapshot(on: navigation.dayReviewDate)
            let current = store.dailyReviewSnapshot()
            expect(past.accomplishments.map(\.title) == ["Proofread the map"] && current.accomplishments.isEmpty,
                   "an accomplishment was duplicated or saved on the wrong day", &problems)
            expect(current.completedSteps.map(\.value.text) == ["Check the distance markers"]
                   && current.openSteps.map(\.value.text) == ["Ask for the revised elevation notes"],
                   "completed and pending next steps were not separated", &problems)
            return problems
        }
    }

    private static func comparisonMarks() -> [String] {
        var problems: [String] = []
        let visible = DayReviewRhythm.Pair(measure: .switches, actual: 0.4, usual: 0.6)
        let level = DayReviewRhythm.Pair(measure: .switches, actual: 1, usual: 1.02)
        expect(visible.change == .better && visible.barValues.actual < visible.barValues.usual,
               "a clearly shorter switch bar was labelled equal", &problems)
        expect(level.change == .same && level.barValues.actual == level.barValues.usual,
               "the equal mark had two different lengths", &problems)
        return problems
    }

    private static func projectWork() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = Snapshotter.dayReadingStore(for: .dailyReview)
            defer { FixtureFactory.cleanUp() }
            let calendar = store.periodCalendar
            let today = calendar.startOfDay(for: store.now())
            guard let day = calendar.date(byAdding: .day, value: -2, to: today),
                  let earlier = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day),
                  let later = calendar.date(bySettingHour: 11, minute: 0, second: 0, of: day),
                  let project = store.createProject(named: "Field guide") else { return ["Could not prepare project work"] }
            expect(store.addProjectAccomplishment(projectID: project.id, date: earlier, title: "Drafted the map"),
                   "the earlier accomplishment did not save", &problems)
            expect(store.addProjectWork(projectID: project.id, date: later, title: "Checked the routes", detail: ""),
                   "the finished work did not save", &problems)
            let past = store.dailyReviewSnapshot(on: day).projectWork.map(\.title)
            expect(past == ["Checked the routes", "Drafted the map"],
                   "the selected day should show both entries in date order, got \(past)", &problems)
            expect(store.dailyReviewSnapshot().projectWork.isEmpty,
                   "the entries should stay on their saved day", &problems)
            return problems
        }
    }

    private static func ribbonActions() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let t = SelfTest.base
            func interval(_ minutes: Int) -> DateInterval {
                DateInterval(start: t.addingTimeInterval(Double(minutes * 60)), duration: 60)
            }
            let nested = StoryMoment.appUse(interval(1), seconds: 60)
            let rest = RestEntry(id: UUID(), name: "Coffee", start: t, end: t.addingTimeInterval(60))
            let standAlone = StoryMoment.entry(.rest(rest))
            let items: [StoryTimelineItem] = [.moment(standAlone), .moment(nested),
                                               .moment(.unrecorded(interval(2))), .moment(.unrecorded(interval(3)))]
            let rows = items.groupingQuietRuns()
            guard let group = rows.last, case .quiet = group else { return ["could not fold the quiet run"] }
            let disclosure = StoryDisclosureState()
            let segments = [
                DayRibbon.Segment(span: interval(0), kind: .quiet, title: "Coffee", target: standAlone.id),
                DayRibbon.Segment(span: interval(1), kind: .quiet, title: "App use", target: nested.id)
            ]
            var scrolled: [String] = []
            let view = DayRibbonView(ribbon: DayRibbon(span: DateInterval(start: t, duration: 240),
                                                      segments: segments, pace: nil), open: { target in
                disclosure.revealRibbonEntry(target, rows: rows, nestedOwner: nil) { scrolled.append($0) }
            })
            view.action(for: segments[0])?()
            expect(disclosure.ids == [standAlone.id] && scrolled == [standAlone.id],
                   "the standalone button opened the wrong row", &problems)
            view.action(for: segments[1])?()
            expect(disclosure.ids.isSuperset(of: [group.id, nested.id]) && scrolled.last == group.id,
                   "the folded button did not open its containing run", &problems)
            disclosure.ribbonEntryMounted(standAlone.id)
            expect(scrolled.last == group.id, "an unrelated mounted row took the folded target", &problems)
            disclosure.ribbonEntryMounted(nested.id)
            expect(scrolled == [standAlone.id, group.id, nested.id],
                   "the folded button scrolled to \(scrolled)", &problems)
            return problems
        }
    }

    private static func readingCost() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let calendar = Calendar.current
            let day = calendar.startOfDay(for: SelfTest.base)
            guard let now = calendar.date(bySettingHour: 19, minute: 5, second: 0, of: day),
                  let yesterday = calendar.date(byAdding: .day, value: -1, to: day),
                  let epoch = calendar.date(byAdding: .day, value: -66, to: day) else {
                return ["could not construct the timing fixture"]
            }
            let clock = TestClock(now)
            let engine = SelfTest.makeEngine(clock)
            var records: [SessionRecord] = []
            var appUse: [AppUsageSession] = []
            for offset in (0..<64).reversed() {
                guard let date = calendar.date(byAdding: .day, value: -offset, to: day) else { continue }
                for hour in 8..<13 {
                    guard let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date) else { continue }
                    let end = start.addingTimeInterval(2_100)
                    records.append(SessionRecord(name: "Recorded stretch", workType: .deepWork,
                                                 start: start, end: end, workSeconds: 2_100, pausedSpans: []))
                    appUse.append(AppUsageSession(bundleID: "com.example.editor", appName: "Editor",
                                                  start: start, end: end))
                }
            }
            let visits = SelfTest.makeUsageArchive(clock, sessions: appUse, accurateFrom: epoch)
            guard engine.archive.edit(adding: records) == nil, engine.archive.records.count == 320,
                  visits.sessions.count == records.count else { return ["the timing fixture lost records or visits"] }
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.usage = visits
            store.setDashboardVisible(true)
            let past = store.storyDayProjection(on: yesterday)
            let current = store.storyDayProjection(on: day)
            guard store.mastheadRibbon(for: past)?.pace != nil else { return ["no historical pace in the timing fixture"] }
            let live = store.mastheadRibbon(for: current)
            let recap = store.todayCardReading()
            let counts = store.dayReadingBuildCounts
            clock.advance(1)
            store.updateTimeDrivenFigures()
            let next = store.storyDayProjection(on: day)
            expect(store.mastheadRibbon(for: next) == live && store.todayCardReading() == recap,
                   "a second changed the held ribbon or recap", &problems)
            expect(counts == store.dayReadingBuildCounts,
                   "a second rebuilt the held readings", &problems)
            clock.advance(60)
            store.updateTimeDrivenFigures()
            _ = store.todayCardReading()
            expect(store.dayReadingBuildCounts.card == counts.1 + 1 && store.dayReadingBuildCounts.history == counts.2,
                   "a minute did not reuse the fourteen-day comparison", &problems)

            let repetitions = 80
            func mean(_ operation: () -> Void) -> Double {
                let start = ProcessInfo.processInfo.systemUptime
                for _ in 0..<repetitions { operation() }
                return (ProcessInfo.processInfo.systemUptime - start) * 1_000 / Double(repetitions)
            }
            let ribbonBefore = mean { _ = store.dayRibbon(for: past) }
            _ = store.mastheadRibbon(for: past)
            let ribbonAfter = mean { _ = store.mastheadRibbon(for: past) }
            let benchmarkStart = clock.value
            let cardBefore = mean {
                clock.advance(60)
                _ = store.buildTodayCardReading { date in
                    let rhythm = store.dayReviewRhythm(on: date, readsApps: false)
                    return DayReviewRhythm(actual: rhythm.actual,
                                          earlier: store.dayReviewHistory(before: date, readsApps: false))
                }
            }
            clock.value = benchmarkStart
            _ = store.todayCardReading()
            let cardAfter = mean { _ = store.todayCardReading() }
            let minuteAfter = mean {
                clock.advance(60)
                _ = store.todayCardReading()
            }
            print(String(format: "Day Reading timing, 320 sessions and 320 visits, mean of 80 reads (ms): "
                         + "past ribbon %.4f uncached / %.4f cached, "
                         + "recap %.4f before / %.4f within the same minute / %.4f across new minutes",
                         ribbonBefore, ribbonAfter, cardBefore, cardAfter, minuteAfter))
            return problems
        }
    }

    private static func savedWriting() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let directory = SelfTest.scratchDirectory()
            let file = directory.appendingPathComponent(ProjectHistoryArchive.fileName)
            let v1 = Data(#"{"version":1,"projects":[],"assignments":[],"work":[],"notes":[],"accomplishments":[],"dismissedSuggestions":[]}"#.utf8)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try v1.write(to: file)
                let archive = ProjectHistoryArchive(directory: directory)
                expect(!archive.isReadOnly && archive.document.version == 1 && archive.document.dayAccomplishments == nil,
                       "a version 1 project file did not load", &problems)
                let id = UUID()
                expect(archive.saveDayAccomplishment(id: id, day: "2026-12-28", title: "Check the map"),
                       "the day accomplishment did not save", &problems)
                let reopened = ProjectHistoryArchive(directory: directory)
                let original = DayReviewAccomplishment(id: id, day: "2026-12-28", title: "Check the map")
                expect(reopened.document.version == 2 && reopened.document.dayAccomplishments == [original],
                       "the accomplishment or downgrade-protecting version did not round trip", &problems)
                expect(reopened.changeDayAccomplishment(original, title: "Check the trail"),
                       "the accomplishment could not be edited", &problems)
                expect(!reopened.changeDayAccomplishment(original, title: nil),
                       "a stale remove deleted a newer edit", &problems)
                if let undo = reopened.document.lastUndo {
                    expect(reopened.applyUndo(undo), "could not undo the edit", &problems)
                }
                expect(reopened.document.dayAccomplishments == [original], "Undo did not restore the original text", &problems)
                expect(reopened.changeDayAccomplishment(original, title: nil), "could not remove the accomplishment", &problems)
                let removed = ProjectHistoryArchive(directory: directory)
                if let undo = removed.document.lastUndo {
                    expect(removed.applyUndo(undo), "could not undo removal after reopening", &problems)
                }
                expect(removed.document.dayAccomplishments == [original], "removal Undo did not restore the accomplishment", &problems)

                let metadataFile = directory.appendingPathComponent("session-metadata.json")
                let oldMetadata = #"""
                    {"version":1,"entries":[{"recordID":"\#(id.uuidString)","power":[],
                    "nextStep":{"text":"Check the map","savedAt":0,"dismissed":true}}]}
                    """#
                try Data(oldMetadata.utf8).write(to: metadataFile)
                let metadata = SessionMetadataArchive(directory: directory)
                guard let legacy = metadata.metadata(for: id)?.nextStep else {
                    return problems + ["version 1 metadata did not load the older next step"]
                }
                expect(legacy.dismissed && legacy.completedAt == nil, "an older dismissal decoded as complete", &problems)
                let step = SessionNextStep(text: legacy.text, savedAt: legacy.savedAt, dismissed: true, completedAt: SelfTest.base)
                let decoded = try JSONDecoder().decode(SessionNextStep.self, from: JSONEncoder().encode(step))
                expect(decoded == step, "the completion timestamp did not round trip", &problems)
                expect(metadata.saveNote("Marked the route", for: id) == .saved,
                       "the first write did not migrate the old metadata snapshot", &problems)
                expect(metadata.update(id) { $0.nextStep = step } == .saved, "the metadata journal refused the step", &problems)
                let journal = try Data(contentsOf: directory.appendingPathComponent("session-metadata-journal.jsonl"))
                expect(String(decoding: journal, as: UTF8.self).contains("completedAt"), "the journal omitted the completion", &problems)
                expect(SessionMetadataArchive(directory: directory).metadata(for: id)?.nextStep == step,
                       "the completion did not survive journal replay", &problems)
            } catch {
                problems.append("could not verify the saved formats: \(error)")
            }
            return problems
        }
    }
}
