import Foundation

enum DayReadingChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("The rail changes from Yesterday to no card to an evening review at the recorded time", cardChanges),
        ("The rail has its morning or evening card on the first frame", firstCardReading),
        ("The evening card updates at the minute boundary while the recorder is idle", idleCardBoundary),
        ("Day Review compares with preceding days and leaves sparse comparisons out", comparisons),
        ("The ribbon separates focus, rest, missing time and observed agent work", ribbon),
        ("Day Review records accomplishments on the selected date and classifies completed next steps", writing)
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
            expect(today.rhythm.pairs.count == 5, "expected five supported comparisons, got \(today.rhythm.pairs)", &problems)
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
            expect(past?.span == store.periodCalendar.dateInterval(of: .day, for: pastDate),
                   "the past ribbon did not cover its full local day", &problems)
            expect(past?.pace?.byNow == false, "past pace did not use full days", &problems)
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
}
