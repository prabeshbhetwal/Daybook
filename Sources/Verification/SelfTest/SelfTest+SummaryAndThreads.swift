import Foundation
import SwiftUI
import Combine
import AppKit

extension SelfTest {
    // MARK: - 92

    /// "Apps used inside this session": usage intersected with the session's
    /// spans, ranked, with shares out of the inside rather than the day.
    static func testAppsWithinSpans() -> [String] {
        var problems: [String] = []
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = TestClock(base)
        let usage = AppUsageArchive(directory: directory, now: { clock.value })
        let day = Calendar.current.startOfDay(for: base)
        func at(_ h: Double) -> Date { day.addingTimeInterval(h * 3_600) }
        usage.record(AppUsageSession(bundleID: "com.a", appName: "A", start: at(9), end: at(10)))   // 1h
        usage.record(AppUsageSession(bundleID: "com.b", appName: "B", start: at(10), end: at(10.5))) // 30m
        usage.record(AppUsageSession(bundleID: "com.c", appName: "C", start: at(14), end: at(16)))  // outside
        let stats = DashboardStats(sessions: SessionArchive(directory: directory, now: { clock.value }),
                                   usage: usage, now: { clock.value })
        let inside = stats.rankedApps(for: day, within: [DateInterval(start: at(9.5), end: at(10.5))])
        expect(inside.map(\.bundleID) == ["com.a", "com.b"], "A then B, C excluded, got \(inside.map(\.bundleID))",
               &problems)
        expectClose(inside.first?.total ?? 0, 1_800, "A counts only its 30m inside the span", &problems)
        expectClose(inside.first?.share ?? 0, 0.5, "shares are of the inside (30m of 60m)", &problems)
        expectClose(stats.trackedTotal(for: day, within: [DateInterval(start: at(9.5), end: at(10.5))]),
                    3_600, "hands-on inside the span", &problems)
        return problems
    }

    // MARK: - 93

    // MARK: - 94

    /// A session is a thread. Two stretches of one thread are one session with
    /// their work added; the running stretch joins its thread's count rather
    /// than adding one; a different thread is another session.
    static func testSessionsAreThreads() -> [String] {
        var problems: [String] = []
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = MemoryDefaults.suite(named: suiteName) ?? .standard
        let prefs = PersistenceStore(defaults: defaults)
        prefs.removeAll()
        let archive = SessionArchive(directory: directory)
        let engine = SessionEngine(store: prefs, archive: archive,
                                   ownBundleID: "com.test", schedulesDwell: false)
        let thread = UUID()
        let now = anchoredNow()
        archive.append(SessionRecord(name: "Parser", workType: .deepWork,
                                     start: now.addingTimeInterval(-7_200),
                                     end: now.addingTimeInterval(-5_400),
                                     workSeconds: 1_800, threadID: thread))
        archive.append(SessionRecord(name: "Parser, tests", workType: .deepWork,
                                     start: now.addingTimeInterval(-5_000),
                                     end: now.addingTimeInterval(-2_300),
                                     workSeconds: 2_700, threadID: thread))
        archive.append(SessionRecord(name: "Email", workType: .admin,
                                     start: now.addingTimeInterval(-2_000),
                                     end: now.addingTimeInterval(-1_000),
                                     workSeconds: 1_000))
        archive.append(SessionRecord(name: "Lunch", workType: .breakTime,
                                     start: now.addingTimeInterval(-5_400),
                                     end: now.addingTimeInterval(-5_000),
                                     workSeconds: 400))
        expect(archive.threadCount(on: now) == 2,
               "two sessions — the thread once, got \(archive.threadCount(on: now))", &problems)
        let longest = archive.longestThread(on: now)
        expectClose(longest?.seconds ?? 0, 4_500, "the thread's stretches add up", &problems)
        expect(longest?.name == "Parser, tests", "named by its latest stretch, got \(longest?.name ?? "nil")",
               &problems)
        expectClose(archive.threadWork(thread, on: now), 4_500, "thread work on the day", &problems)
        expect(archive.sessionsToday() == 2 && abs(archive.longestToday() - 4_500) < 1,
               "today's figures count threads", &problems)

        // Running on the same thread: still two sessions; the longest grows.
        engine.start(workType: .deepWork, intent: "Parser", threadID: thread)
        expect(engine.sessionsToday == 2, "the running stretch joins its thread, got \(engine.sessionsToday)",
               &problems)
        engine.stop()
        // Running on a new thread: a third session.
        engine.start(workType: .deepWork, intent: "Fresh")
        expect(engine.sessionsToday == 3, "a new thread is a new session, got \(engine.sessionsToday)",
               &problems)
        engine.stop()
        return problems
    }

    // MARK: - 95

    /// The lid closes at T (away begins). The machine sleeps; during a dark
    /// wake the idle sampler, whose clock did not run while asleep, back-dates
    /// a pause only to T+86m. The wake at T+132m must measure the absence from
    /// T: past the cap the session ends where the lid closed, and below the
    /// cap the question is about the whole of it.
    static func testAbsenceFromWhereItBegan() -> [String] {
        var problems: [String] = []
        func scenario(capHours: Double) -> (engine: SessionEngine, archive: SessionArchive, clock: TestClock) {
            let directory = scratchDirectory()
            let defaults = MemoryDefaults.suite(named: suiteName) ?? .standard
            let prefs = PersistenceStore(defaults: defaults)
            prefs.removeAll()
            prefs.longAwayCap = capHours * 3_600
            let clock = TestClock(base)
            let archive = SessionArchive(directory: directory, now: { clock.value })
            let engine = SessionEngine(store: prefs, archive: archive, ownBundleID: "com.test",
                                       schedulesDwell: false, now: { clock.value })
            engine.start(workType: .deepWork, intent: "Lid test")
            clock.advance(30 * 60)                                     // 30m of work
            engine.transition(on: .awayBegan(trigger: .systemSleep))    // T: lid closes
            clock.advance(96 * 60)                                     // asleep, dark wakes
            engine.transition(on: .idleObserved(seconds: 600))         // sampler: "idle 10m" → pause at T+86m
            guard engine.state.isPaused else { problems.append("the sampler pauses"); return (engine, archive, clock) }
            clock.advance(36 * 60)                                     // T+132m: lid opens
            engine.transition(on: .awayEnded)
            return (engine, archive, clock)
        }

        // Cap one hour: 132 minutes away ends the session where the lid closed.
        let capped = scenario(capHours: 1)
        expect(capped.engine.state == .idle, "past the cap the session is over, got \(capped.engine.state)", &problems)
        let record = capped.archive.records.last
        expectClose(record?.end.timeIntervalSince(base) ?? 0, 30 * 60,
                    "the record ends where the lid closed, not at the late pause", &problems)
        expectClose(record?.workSeconds ?? 0, 30 * 60, "and carries only the work before it", &problems)

        // Cap four hours: the question is about 132 minutes, not the pause's 46.
        let asked = scenario(capHours: 4)
        if case .awaitingUserDecision(let away, _) = asked.engine.state {
            expectClose(away, 132 * 60, "the whole absence is asked about, got \(Int(away / 60))m", &problems)
        } else {
            problems.append("below the cap the absence is asked about, got \(asked.engine.state)")
        }
        return problems
    }
}
