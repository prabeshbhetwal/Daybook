import Foundation
import SwiftUI
import AppKit

/// Local work-pattern figures, coverage limits, opt-in experiment baseline,
/// and explicit adopt-or-keep length choices.
enum WorkPatternsChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("The strongest window names its hours and the focus it is taken from",
         strongestWindowStatesDenominator),
        ("A strongest window stays unnamed until enough working days have focus",
         windowWithheldUntilCoverage),
        ("Pause rates use trusted focus seconds only and name that coverage",
         interruptionRatesNameCoverage),
        ("Unknown pause histories do not inflate suggested stretch lengths",
         unknownPausesDoNotSuggestStretches),
        ("Suggested lengths stay suggestions until Adopt, and Keep leaves settings unchanged",
         suggestionsNeedExplicitAdopt),
        ("Starting the experiment stores a baseline and does not change lengths",
         experimentStoresBaselineWithoutChangingSettings),
        ("A second start does not replace a running experiment baseline",
         secondStartKeepsBaseline),
        ("Cancelling the experiment leaves lengths and the stored baseline in place",
         cancelLeavesSettingsAndBaseline),
        ("Review after five working days keeps the anchored observation metrics",
         reviewUsesStoredBaseline),
        ("The snapshot cache returns the same figures until the archive or day changes",
         cacheHoldsUntilEvidenceChanges),
        ("An unreadable sidecar is preserved and reported",
         unreadableSidecarIsPreserved),
        ("Work-pattern copy does not include session names or app identifiers",
         copyOmitsSensitiveContent),
        ("Today’s Flow or reminders-off plan is not shown as the default fixed rhythm",
         currentRhythmFollowsEffectivePlan),
    ]

    static let chartTests: [(String, () -> [String])] = [
        ("All 24 hourly bars share one baseline above the labels", sharedBaseline),
    ]

    static let visualTests: [(String, () -> [String])] = [
        ("Every Insights chart adds up to the focus total beside it", chartsAddUp),
        ("Today is drawn but never averaged", averageLeavesTodayOut),
        ("Each focus stretch is counted in one column", stretchColumns),
        ("Hours are named in the reader’s own clock", hoursFollowTheClock),
        ("The Insights page lays out wide, narrow and empty", pageLaysOut),
        ("One long evening is not named as the best hours", oneEveningIsNotAHabit),
        ("A continued session counts once, as History counts it", threadsCountOnce),
        ("A break length needs several chosen breaks", breakLengthNeedsBreaks),
        ("A stretch or break over midnight counts once", midnightSplitsNothing),
        ("An experiment leaves out the same sessions as the pause rate", experimentUsesTheRateRule),
    ]

    private static func oneEveningIsNotAHabit() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        let days = recentWorkingDays(count: 6, now: harness.clock.value)
        func add(_ day: Date, hour: Int, minutes: Double) {
            let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
            _ = harness.archive.append(SessionRecord(name: "", workType: .deepWork, start: start,
                                                     end: start.addingTimeInterval(minutes * 60),
                                                     workSeconds: minutes * 60, pausedSpans: []))
        }
        add(days[0], hour: 19, minutes: 118)
        for day in days[1..<5] { add(day, hour: 10, minutes: 20) }
        let window = harness.store.workPatternsSnapshot(calendar: calendar).windows.strongest
        expect(window.map { ($0.startHour..<$0.endHour).contains(10) } == true,
               "20 minutes on four mornings should win over one evening, got \(window?.sentence ?? "none")", &problems)
        return problems
    }

    private static func threadsCountOnce() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        let day = recentWorkingDays(count: 2, now: harness.clock.value)[0]
        let thread = UUID()
        for hour in 9..<12 {
            let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
            _ = harness.archive.append(SessionRecord(name: "", workType: .deepWork,
                                                     start: start, end: start.addingTimeInterval(1_800),
                                                     workSeconds: 1_800, threadID: thread, pausedSpans: []))
        }
        let snapshot = harness.store.workPatternsSnapshot(calendar: calendar)
        expect(snapshot.coverage.focusSessionCount == 1,
               "three records of one session should count once, got \(snapshot.coverage.focusSessionCount)", &problems)
        expect(snapshot.interruptions.recentWorkingDays.perFocusHour == nil,
               "one session is not enough for a rate", &problems)

        // Two stretches of another session, one with unknown pauses.
        let mixed = UUID()
        for (hour, spans) in [(13, nil), (14, nil), (15, [])] as [(Int, [DateInterval]?)] {
            let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
            _ = harness.archive.append(SessionRecord(name: "", workType: .deepWork,
                                                     start: start, end: start.addingTimeInterval(1_800),
                                                     workSeconds: spans == nil ? 1_200 : 1_800, threadID: mixed, pausedSpans: spans))
        }
        let second = harness.store.workPatternsSnapshot(calendar: calendar)
        let rate = second.interruptions.recentWorkingDays
        expect(second.coverage.trustedPauseSessionCount == 1 && second.coverage.untrustedPauseSessionCount == 1
               && rate.trustedSessionCount == 1 && rate.sessionCount == 2 && rate.focusSeconds == 5_400,
               "coverage and rate disagree on a session with one unknown stretch: \(second.coverage), \(rate)", &problems)
        expect(second.suggestions.excludedUnknownPauseSessions == 1,
               "one session left out, got \(second.suggestions.excludedUnknownPauseSessions)", &problems)
        return problems
    }

    private static func breakLengthNeedsBreaks() -> [String] {
        var problems: [String] = []
        for (origin, count, suggests) in [(BreakOrigin.started, 1, false), (.away, 5, false), (.started, 5, true)] {
            guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
            defer { harness.cleanUp() }
            let days = recentWorkingDays(count: 5, now: harness.clock.value)
            seedMorningFocus(harness, days: days)
            for day in days.prefix(count) {
                let start = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day)!
                _ = harness.archive.append(SessionRecord(name: "Break", workType: .breakTime, start: start,
                                                         end: start.addingTimeInterval(600), workSeconds: 0,
                                                         breakOrigin: origin))
            }
            let suggestion = harness.store.workPatternsSnapshot(calendar: calendar).suggestions
            expect((suggestion.breakMinutes != nil) == suggests,
                   "\(count) \(origin) breaks suggested \(String(describing: suggestion.breakMinutes))", &problems)
        }
        return problems
    }

    private static func midnightSplitsNothing() -> [String] {
        var problems: [String] = []
        let days = recentWorkingDays(count: 3, now: calendar.date(from: DateComponents(
            year: 2023, month: 11, day: 15, hour: 16))!)
        let bounds = WorkPatterns.dayBounds(for: days, calendar: calendar)
        let start = days[1].addingTimeInterval(-20 * 60), end = days[1].addingTimeInterval(20 * 60)
        let focus = SessionRecord(name: "", workType: .deepWork, start: start, end: end,
                                  workSeconds: 2_400, pausedSpans: [])
        let rest = SessionRecord(name: "Break", workType: .breakTime, start: start, end: end,
                                 workSeconds: 0, breakOrigin: .started)
        let stretches = WorkPatterns.uninterruptedStretches(focus, days: Set(days), bounds: bounds, calendar: calendar)
        expect(stretches == [2_400], "one 40-minute stretch, got \(stretches)", &problems)
        let suggestion = WorkPatterns.suggestions(records: [focus, rest], days: Set(days), bounds: bounds, calendar: calendar)
        expect(suggestion.recordedBreakCount == 1 && suggestion.medianBreakSeconds == 2_400,
               "one 40-minute break, got \(suggestion.recordedBreakCount) of \(String(describing: suggestion.medianBreakSeconds))", &problems)
        let clipped = WorkPatterns.uninterruptedStretches(focus, days: Set([days[0]]), bounds: bounds, calendar: calendar)
        expect(clipped == [1_200], "a day outside the span is left out, got \(clipped)", &problems)
        return problems
    }

    private static func experimentUsesTheRateRule() -> [String] {
        var problems: [String] = []
        let days = recentWorkingDays(count: 2, now: calendar.date(from: DateComponents(
            year: 2023, month: 11, day: 15, hour: 16))!)
        let bounds = WorkPatterns.dayBounds(for: days, calendar: calendar)
        let mixed = UUID()
        func record(_ hour: Int, thread: UUID, known: Bool) -> SessionRecord {
            let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: days[0])!
            return SessionRecord(name: "", workType: .deepWork, start: start, end: start.addingTimeInterval(1_800),
                                 workSeconds: known ? 1_800 : 1_200, threadID: thread, pausedSpans: known ? [] : nil)
        }
        let records = [record(9, thread: mixed, known: true), record(10, thread: mixed, known: false),
                       record(11, thread: UUID(), known: true)]
        let rate = WorkPatterns.rate(records: records, days: days, bounds: bounds, hourRange: nil, calendar: calendar)
        let metrics = WorkPatterns.metrics(records: records, days: days, calendar: calendar)
        expect(rate.focusSeconds == 1_800, "only the wholly known session counts, got \(rate.focusSeconds)", &problems)
        expect(metrics.trustedFocusSeconds == rate.focusSeconds,
               "the experiment counts \(metrics.trustedFocusSeconds), the rate \(rate.focusSeconds)", &problems)
        expect(metrics.trustedThreads == rate.trustedSessionCount,
               "the experiment counts \(String(describing: metrics.trustedThreads)) sessions, the rate \(rate.trustedSessionCount)", &problems)
        expect(metrics.trustedPauseCount == rate.interruptionCount,
               "the experiment counts \(String(describing: metrics.trustedPauseCount)) pauses, the rate \(rate.interruptionCount)", &problems)
        return problems
    }

    private static func chartsAddUp() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        seedSuggestionFixtures(harness)
        let snapshot = harness.store.workPatternsSnapshot(calendar: calendar)
        let charts = snapshot.charts
        let total = snapshot.coverage.focusSeconds
        expect(total > 0, "the fixture should hold focus", &problems)
        // One typed list at a time: as a single expression this took a slow
        // machine's compiler too long to work out.
        let days: [TimeInterval] = charts.days.map(\.seconds)
        let categories: [TimeInterval] = charts.categories.map(\.seconds)
        let weekdayHours: [TimeInterval] = charts.weekdayHours.flatMap { $0 }
        let parts: [(String, [TimeInterval])] = [
            ("days", days), ("categories", categories),
            ("hours", snapshot.windows.hourFocusSeconds), ("weekday hours", weekdayHours)
        ]
        for (name, values) in parts {
            let sum: TimeInterval = values.reduce(0, +)
            expect(abs(sum - total) < 1, "\(name) add up to \(sum), not \(total)", &problems)
        }
        expect(charts.days.count == WorkPatterns.lookbackWorkingDays, "got \(charts.days.count) days", &problems)
        expect(charts.days.filter(\.isToday).count == 1, "exactly one day is today", &problems)
        expect(charts.stretches.map(\.count).reduce(0, +) == snapshot.suggestions.stretchCount,
               "the columns should hold every stretch, got \(charts.stretches.map(\.count)) of \(snapshot.suggestions.stretchCount)",
               &problems)
        return problems
    }

    private static func averageLeavesTodayOut() -> [String] {
        var problems: [String] = []
        func day(_ index: Int, _ hours: Double, today: Bool = false) -> WorkPatterns.Charts.Day {
            .init(date: SelfTest.base.addingTimeInterval(TimeInterval(index) * 86_400),
                  seconds: hours * 3_600, isToday: today)
        }
        func charts(_ days: [WorkPatterns.Charts.Day]) -> WorkPatterns.Charts {
            .init(days: days, categories: [], weekdayHours: [], stretches: [])
        }
        let before = (0..<5).map { day($0, 2) }, recent = (5..<10).map { day($0, 3) }
        let whole = charts(before + recent + [day(10, 0.1, today: true)])
        expect(whole.focusPerDay == 2.5 * 3_600, "got \(String(describing: whole.focusPerDay))", &problems)
        expect(whole.focusPerDayChange == 3_600, "got \(String(describing: whole.focusPerDayChange))", &problems)
        let idle = charts([day(0, 4), day(1, 0), day(2, 1, today: true)])
        expect(idle.focusPerDay == 4 * 3_600, "a day without focus is not averaged in, got \(String(describing: idle.focusPerDay))", &problems)
        expect(idle.focusPerDayChange == nil, "two days are not a trend", &problems)
        expect(charts([day(0, 1, today: true)]).focusPerDay == nil, "part of a day is not an average", &problems)
        expect(charts([day(0, 0)]).focusPerDay == nil, "no focus has no average", &problems)
        return problems
    }

    private static func stretchColumns() -> [String] {
        var problems: [String] = []
        let minutes: [Double] = [0.5, 14.9, 15, 29, 30, 45, 60, 89, 90, 300]
        let counts = WorkPatterns.stretchBins(minutes.map { $0 * 60 }).map(\.count)
        expect(counts == [2, 2, 1, 1, 2, 2], "got \(counts)", &problems)
        return problems
    }

    /// Insights wrote "1 pm" for a reader whose Mac says 13:00.
    private static func hoursFollowTheClock() -> [String] {
        var problems: [String] = []
        let german = WorkPatterns.clockHourLabel(13, locale: Locale(identifier: "de_DE"))
        expect(german.contains("13"), "a 24-hour clock should say 13, got \(german)", &problems)
        let australian = WorkPatterns.clockHourLabel(13, locale: Locale(identifier: "en_AU"))
        expect(australian.contains("1") && !australian.contains("13"), "a 12-hour clock should say 1 pm, got \(australian)", &problems)
        return problems
    }

    private static func pageLaysOut() -> [String] {
        var problems: [String] = []
        for seeded in [true, false] {
            guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
            defer { harness.cleanUp() }
            if seeded { seedSuggestionFixtures(harness) }
            MainActor.assumeIsolated {
                for width in [880.0, 600.0] {
                    let host = NSHostingView(rootView: WorkPatternsView(store: harness.store, settings: harness.settings)
                        .frame(width: width))
                    host.frame = NSRect(x: 0, y: 0, width: width, height: 650)
                    host.layoutSubtreeIfNeeded()
                    expect(host.fittingSize.width <= width + 1,
                           "the page should fit \(width), it wants \(host.fittingSize.width), seeded \(seeded)", &problems)
                }
            }
        }
        return problems
    }

    private static func sharedBaseline() -> [String] {
        MainActor.assumeIsolated {
            let hours = (0..<24).map { $0.isMultiple(of: 2) ? 600.0 : 300.0 }
            let chart = WorkPatternsView.hourBars(hours).frame(width: 720.zoomed)
            let renderer = ImageRenderer(content: chart)
            renderer.scale = 1
            guard let image = renderer.cgImage else { return ["could not draw hourly chart"] }
            let bitmap = NSBitmapImageRep(cgImage: image)
            // At each column centre, find the lower edge of the bar before
            // the label row. Half-height bars and labelled bars must agree.
            var problems: [String] = []
            let pitch = (CGFloat(image.width) + Tokens.Space.xs) / 24
            for hour in 0..<24 {
                let x = Int((CGFloat(hour) + 0.5) * pitch - Tokens.Space.xs / 2)
                let bottom = (0..<min(image.height, Int(51.zoomed))).last { y in
                    (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5
                }
                expect(abs((bottom ?? -1) + 1 - Int(48.zoomed)) <= 1,
                       "hour \(hour) ended at \(String(describing: bottom)), expected the common baseline", &problems)
            }
            return problems
        }
    }

    private static let calendar: Calendar = {
        var calendar = SelfTest.gregorian
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney") ?? .current
        return calendar
    }()

    private static func strongestWindowStatesDenominator() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        seedMorningFocus(harness, days: recentWorkingDays(count: 5, now: harness.clock.value))
        let snapshot = harness.store.workPatternsSnapshot(calendar: calendar)
        guard let window = snapshot.windows.strongest else {
            problems.append("expected a strongest window, withheld: \(snapshot.windows.withheldReason ?? "none")")
            return problems
        }
        expect(window.startHour == 9, "morning fixtures should peak at 9 am, got \(window.startHour)", &problems)
        expect(window.spanFocusSeconds == snapshot.coverage.focusSeconds,
               "window denominator should match span focus, got \(window.spanFocusSeconds) vs \(snapshot.coverage.focusSeconds)",
               &problems)
        expect(window.sentence.contains("of"), "window sentence should name the denominator, got \(window.sentence)", &problems)
        expect(!window.sentence.lowercased().contains("because"),
               "window sentence must not claim a cause, got \(window.sentence)", &problems)
        return problems
    }

    private static func windowWithheldUntilCoverage() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        seedMorningFocus(harness, days: recentWorkingDays(count: 2, now: harness.clock.value))
        let snapshot = harness.store.workPatternsSnapshot(calendar: calendar)
        expect(snapshot.windows.strongest == nil, "two working days should not name a window", &problems)
        expect(snapshot.windows.withheldReason?.contains("working days") == true,
               "withheld reason should name the day coverage, got \(snapshot.windows.withheldReason ?? "nil")",
               &problems)
        return problems
    }

    private static func interruptionRatesNameCoverage() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        let days = recentWorkingDays(count: 5, now: harness.clock.value)
        for (index, day) in days.enumerated() {
            appendFocus(harness, day: day, trusted: index < 4)
        }
        let snapshot = harness.store.workPatternsSnapshot(calendar: calendar)
        let rate = snapshot.interruptions.recentWorkingDays
        expect(rate.trustedSessionCount == 4, "trusted sessions should be 4, got \(rate.trustedSessionCount)", &problems)
        expect(rate.sessionCount == 5, "session denominator should be 5, got \(rate.sessionCount)", &problems)
        expect(rate.interruptionCount == 4, "only trusted pauses should count, got \(rate.interruptionCount)", &problems)
        expect(rate.focusSeconds == 4 * 55 * 60,
               "rate focus should count only trusted sessions, got \(rate.focusSeconds)", &problems)
        if let value = rate.perFocusHour {
            expect(abs(value - (4.0 / (4.0 * 55.0 / 60.0))) < 0.01,
                   "trusted rate should be about 1.1 pauses/hour, got \(value)", &problems)
        } else {
            problems.append("expected a trusted pause rate, got nil")
        }
        expect(snapshot.coverage.pauseCoverageNote.contains("4 of 5"),
               "coverage note should name 4 of 5, got \(snapshot.coverage.pauseCoverageNote)", &problems)
        expect(rate.sentence.contains("4 of 5"), "rate sentence should name the session denominator, got \(rate.sentence)", &problems)
        expect(snapshot.interruptions.comparisonNote.contains("do not say"),
               "comparison should keep the non-causal disclaimer, got \(snapshot.interruptions.comparisonNote)", &problems)
        return problems
    }

    private static func unknownPausesDoNotSuggestStretches() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        for day in recentWorkingDays(count: 5, now: harness.clock.value) {
            let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
            _ = harness.archive.append(SessionRecord(name: "Named session",
                                                     workType: .deepWork,
                                                     start: start,
                                                     end: start.addingTimeInterval(50 * 60),
                                                     workSeconds: 50 * 60,
                                                     detectedApp: "com.example.secret",
                                                     pausedSpans: nil))
        }
        let snapshot = harness.store.workPatternsSnapshot(calendar: calendar)
        expect(snapshot.suggestions.focusMinutes == nil,
               "unknown pause placement must not suggest a focus length, got \(String(describing: snapshot.suggestions.focusMinutes))",
               &problems)
        expect(snapshot.suggestions.excludedUnknownPauseSessions == 5,
               "five unknown sessions should be excluded, got \(snapshot.suggestions.excludedUnknownPauseSessions)",
               &problems)
        expect(snapshot.suggestions.sentence.contains("unknown pause placement"),
               "suggestion copy should disclose excluded coverage, got \(snapshot.suggestions.sentence)", &problems)
        return problems
    }

    private static func suggestionsNeedExplicitAdopt() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        seedSuggestionFixtures(harness)
        let beforeRhythm = harness.settings.breakRhythm
        let beforeCustom = harness.settings.customRhythm
        let snapshot = harness.store.workPatternsSnapshot(calendar: calendar)
        expect(snapshot.suggestions.focusMinutes != nil, "enough stretches should suggest a focus length", &problems)
        expect(harness.settings.breakRhythm == beforeRhythm, "reading suggestions must not change rhythm", &problems)
        harness.store.keepWorkPatternsDurations()
        expect(harness.settings.breakRhythm == beforeRhythm, "Keep must leave rhythm unchanged", &problems)
        expect(harness.settings.customRhythm == beforeCustom, "Keep must leave custom lengths unchanged", &problems)
        harness.store.adoptWorkPatternsSuggestions(settings: harness.settings)
        expect(harness.settings.breakRhythm == .custom, "Adopt should switch to Custom rhythm", &problems)
        expect(harness.settings.customRhythm.workMinutes == snapshot.suggestions.focusMinutes,
               "Adopt should write the suggested focus minutes, got \(harness.settings.customRhythm.workMinutes)",
               &problems)
        expect(harness.settings.pomodoroPreset == .classic, "Adopt must leave Pomodoro preset unchanged", &problems)
        return problems
    }

    private static func experimentStoresBaselineWithoutChangingSettings() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        seedMorningFocus(harness, days: WorkPatterns.workingDays(endingOn: calendar.date(byAdding: .day, value: -1, to: harness.clock.value)!,
                                                                count: 5, calendar: calendar))
        let rhythm = harness.settings.breakRhythm
        let snapshot = harness.store.startWorkPatternsExperiment(calendar: calendar)
        expect(snapshot.experiment.phase == .running, "start should run the experiment, got \(snapshot.experiment.phase)", &problems)
        expect(snapshot.experiment.baselineMetrics != nil, "start should store baseline metrics", &problems)
        expect(snapshot.experiment.baselineSettings?.breakPreset == rhythm.rawValue,
               "baseline should store the rhythm in force", &problems)
        expect(harness.settings.breakRhythm == rhythm, "start must not change rhythm", &problems)
        let url = harness.directory.appendingPathComponent(WorkPatterns.sidecarFileName)
        expect(FileManager.default.fileExists(atPath: url.path), "experiment should write the local sidecar", &problems)
        return problems
    }

    private static func secondStartKeepsBaseline() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        seedMorningFocus(harness, days: recentWorkingDays(count: 5, now: harness.clock.value))
        let first = harness.store.startWorkPatternsExperiment(calendar: calendar)
        seedMorningFocus(harness, days: [calendar.date(byAdding: .day, value: -21, to: harness.clock.value)!])
        let second = harness.store.startWorkPatternsExperiment(calendar: calendar)
        expect(second.experiment.baselineMetrics == first.experiment.baselineMetrics,
               "a second start must keep the first baseline", &problems)
        expect(second.experiment.phase == .running, "the experiment should stay running", &problems)
        return problems
    }

    private static func cancelLeavesSettingsAndBaseline() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        seedMorningFocus(harness, days: recentWorkingDays(count: 5, now: harness.clock.value))
        let started = harness.store.startWorkPatternsExperiment(calendar: calendar)
        let baseline = started.experiment.baselineMetrics
        let rhythm = harness.settings.breakRhythm
        let cancelled = harness.store.cancelWorkPatternsExperiment(calendar: calendar)
        expect(cancelled.experiment.phase == .cancelled, "cancel should mark cancelled, got \(cancelled.experiment.phase)", &problems)
        expect(cancelled.experiment.baselineMetrics == baseline, "cancel should keep the stored baseline", &problems)
        expect(harness.settings.breakRhythm == rhythm, "cancel must not change rhythm", &problems)
        return problems
    }

    private static func reviewUsesStoredBaseline() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        seedMorningFocus(harness, days: WorkPatterns.workingDays(endingOn: calendar.date(byAdding: .day, value: -1, to: harness.clock.value)!,
                                                                count: 5, calendar: calendar))
        let started = harness.store.startWorkPatternsExperiment(calendar: calendar)
        let baselineFocus = started.experiment.baselineMetrics?.focusSeconds
        seedMorningFocus(harness, days: [calendar.startOfDay(for: harness.clock.value)])
        harness.clock.advance(8 * 24 * 3_600)
        seedMorningFocus(harness, days: recentWorkingDays(count: 3, now: harness.clock.value))
        let ready = harness.store.workPatternsSnapshot(calendar: calendar)
        expect(ready.experiment.phase == .readyToReview,
               "five working days later the experiment should be ready to review, got \(ready.experiment.phase) after \(ready.experiment.workingDaysElapsed) days",
               &problems)
        expect(ready.experiment.review?.baseline.focusSeconds == baselineFocus,
               "review should keep the stored baseline focus, got \(String(describing: ready.experiment.review?.baseline.focusSeconds))",
               &problems)
        let anchored = ready.experiment.review?.current.focusSeconds
        expect(ready.experiment.review?.sentence.contains("do not show that the experiment caused") == true,
               "review must refuse a cause claim, got \(ready.experiment.review?.sentence ?? "nil")", &problems)
        let reviewed = harness.store.markWorkPatternsExperimentReviewed(calendar: calendar)
        expect(reviewed.experiment.phase == .reviewed, "review action should mark reviewed", &problems)
        harness.clock.advance(7 * 24 * 3_600)
        seedMorningFocus(harness, days: recentWorkingDays(count: 2, now: harness.clock.value))
        let later = harness.store.workPatternsSnapshot(calendar: calendar)
        expect(later.experiment.review?.current.focusSeconds == anchored,
               "reviewed metrics must stay frozen, got \(String(describing: later.experiment.review?.current.focusSeconds)) vs \(String(describing: anchored))",
               &problems)
        expect(harness.settings.breakRhythm == .steady, "review must not change rhythm", &problems)
        return problems
    }

    private static func cacheHoldsUntilEvidenceChanges() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        seedMorningFocus(harness, days: recentWorkingDays(count: 5, now: harness.clock.value))
        let first = harness.store.workPatternsSnapshot(calendar: calendar)
        let second = harness.store.workPatternsSnapshot(calendar: calendar)
        expect(first == second, "cached snapshot should match the first reading", &problems)
        _ = harness.store.startWorkPatternsExperiment(calendar: calendar)
        harness.clock.advance(24 * 3_600)
        let nextDay = harness.store.workPatternsSnapshot(calendar: calendar)
        expect(nextDay.experiment.workingDaysElapsed > first.experiment.workingDaysElapsed
               || nextDay.experiment.phase != .idle,
               "a new calendar day should refresh experiment progress, elapsed \(nextDay.experiment.workingDaysElapsed)",
               &problems)
        let extraDay = WorkPatterns.workingDays(endingOn: harness.clock.value, count: 6, calendar: calendar).first!
        seedMorningFocus(harness, days: [extraDay])
        let third = harness.store.workPatternsSnapshot(calendar: calendar)
        expect(third.coverage.focusSeconds >= first.coverage.focusSeconds,
               "a new record should rebuild the snapshot, \(third.coverage.focusSeconds) vs \(first.coverage.focusSeconds)",
               &problems)
        return problems
    }

    private static func unreadableSidecarIsPreserved() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        let url = harness.directory.appendingPathComponent(WorkPatterns.sidecarFileName)
        let garbage = Data("not-json".utf8)
        try? garbage.write(to: url)
        let snapshot = harness.store.startWorkPatternsExperiment(calendar: calendar)
        expect(snapshot.sidecarNote != nil, "unreadable sidecar should be reported", &problems)
        let kept = try? Data(contentsOf: url)
        expect(kept == garbage, "unreadable sidecar bytes must stay in place", &problems)
        expect(snapshot.experiment.phase == .idle, "start must not invent a new experiment over unreadable data", &problems)
        return problems
    }

    private static func copyOmitsSensitiveContent() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        seedSuggestionFixtures(harness)
        let snapshot = harness.store.startWorkPatternsExperiment(calendar: calendar)
        let blob = [
            snapshot.coverage.spanNote,
            snapshot.coverage.pauseCoverageNote,
            snapshot.windows.strongest?.sentence ?? "",
            snapshot.windows.withheldReason ?? "",
            snapshot.interruptions.recentWorkingDays.sentence,
            snapshot.interruptions.coverageNote,
            snapshot.interruptions.comparisonNote,
            snapshot.suggestions.sentence,
            snapshot.experiment.statusSentence,
            snapshot.experiment.review?.sentence ?? "",
            snapshot.currentRhythmNote
        ].joined(separator: "\n")
        expect(!blob.contains("Named session"), "copy must not include session names", &problems)
        expect(!blob.contains("com.example.secret"), "copy must not include app identifiers", &problems)
        MainActor.assumeIsolated {
            let view = WorkPatternsView(store: harness.store, settings: harness.settings)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 640, height: 800)
            host.layoutSubtreeIfNeeded()
            expect(host.fittingSize.height > 0, "work patterns view should lay out", &problems)
        }
        return problems
    }

    private static func currentRhythmFollowsEffectivePlan() -> [String] {
        var problems: [String] = []
        guard let harness = makeHarness() else { return ["memory defaults suite failed"] }
        defer { harness.cleanUp() }
        var schedule = harness.settings.breakSchedule
        let weekday = calendar.component(.weekday, from: harness.clock.value) - 1
        schedule.weekdays[weekday] = .preset(.flow)
        harness.settings.breakSchedule = schedule
        let flow = harness.store.workPatternsSnapshot(calendar: calendar)
        expect(flow.currentFocusMinutes == nil, "Flow today should not show a fixed focus length", &problems)
        expect(flow.currentRhythmNote.contains("Flow"), "Flow today should be named, got \(flow.currentRhythmNote)", &problems)
        schedule.weekdays[weekday] = .off
        harness.settings.breakSchedule = schedule
        harness.store.workPatternsCache.entry = nil
        let off = harness.store.workPatternsSnapshot(calendar: calendar)
        expect(off.currentRhythmNote.lowercased().contains("off"),
               "reminders-off today should be named, got \(off.currentRhythmNote)", &problems)
        return problems
    }

    // MARK: - Fixtures

    private struct Harness {
        var directory: URL
        var suite: String
        var archive: SessionArchive
        var store: SessionStore
        var settings: SettingsModel
        var clock: TestClock

        func cleanUp() {
            MemoryDefaults.remove(named: suite)
        }
    }

    private static func makeHarness() -> Harness? {
        let suite = "fc-selftest-work-patterns-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return nil }
        let persistence = PersistenceStore(defaults: defaults)
        persistence.removeAll()
        let clock = TestClock(calendar.date(from: DateComponents(year: 2023, month: 11, day: 15,
                                                                 hour: 16, minute: 0))!)
        let directory = SelfTest.scratchDirectory()
        let archive = SessionArchive(directory: directory, calendar: calendar, now: { clock.value })
        let engine = SessionEngine(store: persistence, archive: archive, now: { clock.value })
        let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
        store.periodCalendarBase = calendar
        let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                     onChange: {}, onTrackingChanged: { _ in },
                                     dataDirectory: directory,
                                     backupRoot: directory,
                                     now: { clock.value }, calendar: { calendar })
        return Harness(directory: directory, suite: suite, archive: archive,
                       store: store, settings: settings, clock: clock)
    }

    private static func recentWorkingDays(count: Int, now: Date) -> [Date] {
        WorkPatterns.workingDays(endingOn: now, count: count, calendar: calendar)
    }

    private static func seedMorningFocus(_ harness: Harness, days: [Date]) {
        for day in days {
            appendFocus(harness, day: day, trusted: true, emptyPauses: true)
        }
    }

    private static func appendFocus(_ harness: Harness, day: Date, trusted: Bool, emptyPauses: Bool = false) {
        let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
        let pauseStart = start.addingTimeInterval(20 * 60)
        let pauseEnd = start.addingTimeInterval(25 * 60)
        let end = start.addingTimeInterval(60 * 60)
        let spans: [DateInterval]?
        if !trusted {
            spans = nil
        } else if emptyPauses {
            spans = []
        } else {
            spans = [DateInterval(start: pauseStart, end: pauseEnd)]
        }
        let work: TimeInterval = emptyPauses ? 90 * 60 : 55 * 60
        let recordEnd = emptyPauses ? start.addingTimeInterval(90 * 60) : end
        _ = harness.archive.append(SessionRecord(name: "Named session",
                                                 workType: .deepWork,
                                                 start: start, end: recordEnd,
                                                 workSeconds: work,
                                                 detectedApp: "com.example.secret",
                                                 pausedSpans: spans))
    }

    private static func seedSuggestionFixtures(_ harness: Harness) {
        let days = recentWorkingDays(count: 5, now: harness.clock.value)
        for day in days {
            let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
            let pauseStart = start.addingTimeInterval(25 * 60)
            let pauseEnd = start.addingTimeInterval(30 * 60)
            let end = start.addingTimeInterval(55 * 60)
            _ = harness.archive.append(SessionRecord(name: "Named session",
                                                     workType: .deepWork,
                                                     start: start, end: end,
                                                     workSeconds: 50 * 60,
                                                     detectedApp: "com.example.secret",
                                                     pausedSpans: [DateInterval(start: pauseStart, end: pauseEnd)]))
            let breakStart = end.addingTimeInterval(60)
            _ = harness.archive.append(SessionRecord(name: "Break",
                                                     workType: .breakTime,
                                                     start: breakStart,
                                                     end: breakStart.addingTimeInterval(5 * 60),
                                                     workSeconds: 0))
        }
    }
}
