import Foundation

/// A session still running past midnight fills the goal of the day it began,
/// as its logged work already does; and the power log never writes over a
/// file it could not read.
enum GoalCreditAndPowerLogChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A session still running past midnight fills the goal of the day it began",
         runningSessionCreditsTheDayItBegan),
        ("The goal card advances when the live session meets its goal between minute ticks",
         goalSnapshotUpdatesWithinMinute),
        ("The power log never writes over a file it could not read", powerLogKeepsUnreadableFile),
        ("A power log that cannot save says why in whole sentences", powerLogSaveFailureReadsAsSentences),
    ]

    private static func runningSessionCreditsTheDayItBegan() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let calendar = Calendar.current
            let midnight = calendar.startOfDay(for: SelfTest.anchoredNow())
            let start = midnight.addingTimeInterval(-3_600)
            let clock = TestClock(start)
            let suite = "fc-selftest-goal-credit-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return ["could not create isolated preferences suite"]
            }
            defer { MemoryDefaults.remove(named: suite) }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let directory = SelfTest.scratchDirectory()
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: directory, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false,
                                       now: { clock.value })
            let usage = AppUsageArchive(directory: directory, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            // 23:00 start, a ten-minute pause at 23:20, still running at 00:30.
            engine.start(workType: .deepWork, intent: "Late night")
            clock.advance(20 * 60)
            engine.transition(on: .manualPause)
            clock.advance(10 * 60)
            engine.transition(on: .manualResume)
            clock.advance(60 * 60)
            // Hands on from 23:00 to 00:10, across midnight.
            usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                         start: start, end: midnight.addingTimeInterval(10 * 60),
                                         endReason: .appSwitch))
            let yesterday = calendar.startOfDay(for: start)
            guard !calendar.isDate(yesterday, inSameDayAs: clock.value), engine.state != .idle else {
                return ["the fixture did not leave a session running into the next day"]
            }

            SelfTest.expectClose(store.focusedActiveSeconds(on: yesterday), 50 * 60,
                                 "the day it began credits its worked minutes before midnight", &problems)
            SelfTest.expectClose(store.focusedActiveSeconds(on: clock.value), 10 * 60,
                                 "today credits only its hands-on minutes after midnight", &problems)
            // The rail caches a past day; one the running session reaches into
            // must not keep that session's credit once it is gone.
            SelfTest.expectClose(store.storyRailDay(on: yesterday).goal.achieved, 50 * 60,
                                 "yesterday's rail goal while the session runs", &problems)
            let goalRead = DailyProgressSnapshot()
            let dayGoal: TimeInterval = 3_600
            let summary = goalRead.reading(store: store, day: yesterday, target: dayGoal, includeSources: false)
            let details = goalRead.reading(store: store, day: yesterday, target: dayGoal, includeSources: true)
            expect(summary?.counted == 3_000 && details?.detail.totals == summary?.detail.totals,
                   "the goal and its calculation must use the same past-day credit", &problems)
            expect(summary?.detail.sources.isEmpty == true && details?.detail.sources.count == 1,
                   "calculate session links only for the open goal calculation", &problems)
            let today = goalRead.reading(store: store, day: clock.value, target: dayGoal, includeSources: false)
            expect(today?.counted == 600, "the snapshot must reset when the selected day changes", &problems)
            engine.discard()
            let afterDiscard = goalRead.reading(store: store, day: yesterday, target: dayGoal, includeSources: true)
            expect(afterDiscard?.counted == 0 && afterDiscard?.detail.sources.isEmpty == true,
                   "discarding a live session must clear both the goal and its linked sessions", &problems)
            SelfTest.expectClose(store.storyRailDay(on: yesterday).goal.achieved, 0,
                                 "yesterday's rail goal once the running session is discarded", &problems)
            let unreadable = SelfTest.scratchDirectory()
            do {
                try FileManager.default.createDirectory(at: unreadable.appendingPathComponent("app-usage.json"),
                                                        withIntermediateDirectories: true)
                store.usage = AppUsageArchive(directory: unreadable, now: { clock.value })
                let unavailable = goalRead.reading(store: store, day: clock.value, target: dayGoal, includeSources: false)
                expect(store.usage?.isReadOnly == true && unavailable?.detail.hasUsageArchive == false,
                       "an unreadable usage archive must not imply verified zero focus", &problems)
                let corrupt = SelfTest.scratchDirectory()
                try FileManager.default.createDirectory(at: corrupt, withIntermediateDirectories: true)
                try Data("corrupt app timing".utf8).write(to: corrupt.appendingPathComponent("app-usage.json"))
                store.usage = AppUsageArchive(directory: corrupt, now: { clock.value })
                let setAside = goalRead.reading(store: store, day: clock.value, target: dayGoal, includeSources: false)
                expect(store.usage?.isReadOnly == false && setAside?.detail.hasUsageArchive == false,
                       "setting corrupt app data aside must not imply verified zero focus", &problems)
                let unreadableJournal = SelfTest.scratchDirectory()
                try FileManager.default.createDirectory(
                    at: unreadableJournal.appendingPathComponent("app-usage-journal.jsonl"),
                    withIntermediateDirectories: true
                )
                let stored = AppUsageSession(bundleID: "example.editor", appName: "Editor",
                                             start: clock.value.addingTimeInterval(-300),
                                             end: clock.value, endReason: .appSwitch)
                try JSONEncoder().encode([stored]).write(
                    to: unreadableJournal.appendingPathComponent("app-usage.json")
                )
                let partial = AppUsageArchive(directory: unreadableJournal, now: { clock.value })
                store.usage = partial
                let incomplete = DailyProgressSnapshot().reading(
                    store: store, day: clock.value, target: dayGoal, includeSources: false
                )
                expect(partial.isReadOnly && partial.hasSessions && incomplete?.detail.hasUsageArchive == false,
                       "readable snapshot entries must not hide an unreadable journal", &problems)
            } catch {
                problems.append("could not make the unreadable usage fixture: \(error)")
            }
            return problems
        }
    }

    private static func goalSnapshotUpdatesWithinMinute() -> [String] {
        MainActor.assumeIsolated {
            let anchor = SelfTest.anchoredNow()
            let minute = Calendar.current.dateInterval(of: .minute, for: anchor)?.start ?? anchor
            let beforeGoal = minute.addingTimeInterval(20)
            let start = beforeGoal.addingTimeInterval(-599)
            let clock = TestClock(start)
            let engine = SelfTest.makeEngine(clock)
            engine.store.dailyGoal = 600
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.usage = SelfTest.makeUsageArchive(clock, sessions: [
                AppUsageSession(bundleID: "example.editor", appName: "Editor",
                                start: start, end: beforeGoal.addingTimeInterval(30), endReason: .appSwitch)
            ])
            engine.start(workType: .deepWork, intent: "Mid-minute goal")
            clock.advance(599)
            store.updateTimeDrivenFigures()
            let snapshot = DailyProgressSnapshot()
            let firstTick = store.liveMinuteTick
            let first = snapshot.reading(store: store, day: clock.value, target: 600, includeSources: false)
            clock.advance(2)
            store.updateTimeDrivenFigures()
            let next = snapshot.reading(store: store, day: clock.value, target: 600, includeSources: false)

            var problems: [String] = []
            expect(first?.counted == 599 && first?.isMet == false,
                   "the card should show a goal just short of completion", &problems)
            expect(firstTick == store.liveMinuteTick && store.goal.isMet,
                   "the fixture should cross its goal before the minute changes", &problems)
            expect(next?.counted == 601 && next?.isMet == true,
                   "the card should mark the goal met without waiting for the minute tick", &problems)
            return problems
        }
    }

    /// The system's reason ends in a full stop of its own or the message adds
    /// one, so the next step is a sentence and not the tail of the reason.
    private static func powerLogSaveFailureReadsAsSentences() -> [String] {
        var problems: [String] = []
        for (text, expected) in [("No space", "No space."), ("No space.", "No space."), ("Why?", "Why?"),
                                 ("  Why not \n", "Why not."), ("", "")] {
            expect(text.endingInFullStop == expected, "“\(text)” ended as “\(text.endingInFullStop)”", &problems)
        }
        // A file where the folder should be makes the save fail with a real system error.
        let blocker = URL(fileURLWithPath: SelfTest.scratchDirectory().path)
        guard (try? Data().write(to: blocker, options: .atomic)) != nil else { return ["could not write the blocking file"] }
        let moment = SelfTest.anchoredNow()
        let log = AmbientPowerLog(directory: blocker)
        let result = log.append(PowerObservation(timestamp: moment, source: .battery, percentage: 60, charging: .notCharging),
                                now: moment)
        guard case .failed(let message) = result else { return problems + ["a save into a file reported \(result)"] }
        expect(message.hasPrefix("Power readings couldn't be saved. ")
               && message.hasSuffix(". Check free space and folder access, then try again.")
               && !message.contains(":"),
               "a failed power save said “\(message)”", &problems)
        return problems
    }

    private static func powerLogKeepsUnreadableFile() -> [String] {
        var problems: [String] = []
        let payloads: [(String, Data)] = [
            ("an unreadable file", Data("not ambient power".utf8)),
            ("a newer version's file", Data(#"{"version":2,"observations":[]}"#.utf8)),
        ]
        let moment = SelfTest.anchoredNow()
        for (label, payload) in payloads {
            let directory = SelfTest.scratchDirectory()
            let file = directory.appendingPathComponent("ambient-power.json")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard (try? payload.write(to: file, options: .atomic)) != nil else {
                problems.append("could not write \(label)")
                continue
            }
            let log = AmbientPowerLog(directory: directory)
            let result = log.append(PowerObservation(timestamp: moment, source: .battery,
                                                     percentage: 60, charging: .notCharging),
                                    now: moment)
            expect(result != .saved, "appending over \(label) reported \(result)", &problems)
            expect(log.lastError != nil, "appending over \(label) cleared its error", &problems)
            if label == "an unreadable file" {
                expect(result == .failed("Power readings couldn't be read. The original file was kept. Reopen Daybook to try again."),
                       "an unreadable power log said \(result)", &problems)
            }
            let bytes = try? Data(contentsOf: file)
            expect(bytes == payload,
                   "appending over \(label) changed it to \(bytes.map { String(decoding: $0, as: UTF8.self) } ?? "nothing")",
                   &problems)
        }
        return problems
    }
}
