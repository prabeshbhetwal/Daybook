import AppKit
import Foundation

/// Time around an absence is never lost, counted twice or put on another day,
/// whatever happens while its question waits, and the question itself is asked
/// once and only to somebody who is there.
///
/// The invariants, held by `Walk` against a ledger of its own:
/// 1. Focus time is exactly the time somebody was in a work app with a session
///    running, the 20 seconds a break app is given, and the absences answered
///    "I was working", in total and hour by hour.
/// 2. No answer, second absence, relaunch, Undo or midnight changes any of it
///    beyond the one absence it is about.
/// 3. A question asked is there until it is answered, about a real absence.
/// 4. The breaks on record are exactly the absences answered "It was a break".
enum Pro147AwayChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Random days of absences, answers, Undo and relaunches never lose or double focus time", randomDays),
        ("Random days with the clock changed under them keep every total", randomClockChanges),
        ("A second absence behind a waiting question erases no finished work", secondAbsenceKeepsWork),
        ("Work the morning after an unanswered question is counted in its own session", nextMorningCounts),
        ("Answering an old question keeps the work before and after midnight on its own day", oldAnswerKeepsDays),
        ("A break app stops the clock while a question waits and after its answer", breakAppWhileAsked),
        ("An automatic session is still automatic after a break and an away answer", automaticStaysAutomatic),
        ("The saved state repeats only recent away answers, and a relaunch has them all", answersAreTrimmed),
        ("Later puts the full question off, and it never takes the screen again by itself", laterPutsOff),
        ("The app in front before the full question gets the keyboard back after an answer", keyboardGoesBack),
        ("A key pressed for something else does not answer the full question", strayKeysDoNotAnswer),
        ("Input behind a lock whose unlock was never announced counts again", missedUnlock),
        ("A sleep nobody announced is an absence, and a changed clock moves nothing", clocksAreWatched),
        ("A Pomodoro round left before its end is not completed, and nobody is shown its card", roundLeftEarly),
        ("The automatic break after a round waits for someone to be there", automaticBreakWaits),
        ("A round left open in overtime logs at most one more work length", openRoundIsBounded),
        ("Today asks about time away in one place", askedOnceOnToday)
    ]

    private static let minute: TimeInterval = 60
    private static let hour: TimeInterval = 3_600
    private static let workApp = "com.apple.dt.Xcode"
    private static let breakApp = "com.netflix.Netflix"

    // MARK: - A day, and the ledger kept beside it

    /// SplitMix64, so a failing day can be run again from its number.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Drives an engine as the app does and writes down, on its own, what a
    /// person at the Mac would say they did.
    private final class Walk {
        let clock: TestClock
        let suite = "fc-selftest-pro147-\(UUID().uuidString)"
        let directory = SelfTest.scratchDirectory()
        let persistence: PersistenceStore
        private(set) var engine: SessionEngine
        let began: Date
        /// Present in a work app, or in a break app for its first 20 seconds.
        var worked: [DateInterval] = []
        var absences: [DateInterval] = []
        /// Absences answered "I was working" and "It was a break", in force now.
        var credited: [DateInterval] = []
        var rests: [DateInterval] = []
        var asked: [DateInterval] = []
        var log: [String] = []
        var problems: [String] = []

        init(at start: Date = SelfTest.base) {
            let time = TestClock(start)
            clock = time
            began = start
            persistence = PersistenceStore(defaults: MemoryDefaults.suite(named: suite) ?? .standard)
            engine = SessionEngine(store: persistence,
                                   archive: SessionArchive(directory: directory, now: { time.value }),
                                   ownBundleID: FocusConstants.bundleIdentifier,
                                   schedulesDwell: false, now: { time.value })
            engine.start(workType: .deepWork, intent: "Coding")
            engine.transition(on: .appActivated(bundleID: Pro147AwayChecks.workApp, name: "Xcode"))
        }

        func close() { MemoryDefaults.remove(named: suite) }

        var isAsking: Bool {
            if case .awaitingUserDecision = engine.state { return true }
            return false
        }

        func note(_ text: String) {
            log.append("+\(Int(clock.value.timeIntervalSince(began)))s \(text)")
        }

        func fail(_ text: String) { problems.append(text) }

        /// Whatever the last event asked or ended.
        func settle() {
            if let range = engine.pendingAwayRange {
                let question = DateInterval(start: range.start, end: max(range.start, range.end))
                if !asked.contains(where: { Self.same($0, question) }) {
                    asked.append(question)
                    note("asked about \(Int(question.duration))s")
                }
            }
            if engine.state == .idle {
                engine.start(workType: .deepWork, intent: "Coding")
                note("started again")
            }
        }

        static func same(_ a: DateInterval, _ b: DateInterval) -> Bool {
            abs(a.start.timeIntervalSince(b.start)) < 0.01 && abs(a.end.timeIntervalSince(b.end)) < 0.01
        }

        // MARK: What happens

        func work(_ seconds: TimeInterval) {
            settle()
            let from = clock.value
            clock.advance(seconds)
            worked.append(DateInterval(start: from, end: clock.value))
            engine.transition(on: .idleObserved(seconds: 0))
            note("worked \(Int(seconds))s")
        }

        /// A lock or a sleep, with the app closed and opened again behind it
        /// where `relaunching`. `returns` false leaves the return unseen, for
        /// an answer that comes before any sample.
        func away(_ seconds: TimeInterval, trigger: AwayTrigger = .screenLock,
                  relaunching: Bool = false, returns: Bool = true) {
            let left = clock.value
            engine.transition(on: .awayBegan(trigger: trigger))
            if relaunching {
                clock.advance((seconds / 3).rounded())
                engine.persist()
                clock.advance((seconds / 5).rounded())
                restore(awayAtLaunch: true)
                clock.advance(left.addingTimeInterval(seconds).timeIntervalSince(clock.value))
            } else {
                clock.advance(seconds)
            }
            absences.append(DateInterval(start: left, end: clock.value))
            note("\(trigger) \(Int(seconds))s\(relaunching ? ", relaunched behind it" : "")\(returns ? "" : ", unseen")")
            guard returns else { return }
            engine.transition(on: trigger == .screenLock ? .awayEnded : .idleObserved(seconds: 0))
            settle()
        }

        /// Hands off the Mac with nothing announced, sampled as it grows.
        func quiet(_ seconds: TimeInterval) {
            let left = clock.value
            var passed: TimeInterval = 0
            while passed < seconds {
                let step = min(passed < 900 ? 60 : 600, seconds - passed)
                clock.advance(step)
                passed += step
                engine.transition(on: .idleObserved(seconds: passed))
            }
            engine.transition(on: .idleObserved(seconds: 0))
            let span = DateInterval(start: left, end: clock.value)
            // Under the idle threshold, hands still is still work.
            if seconds < persistence.idlePauseThreshold { worked.append(span) } else { absences.append(span) }
            note("quiet \(Int(seconds))s")
            settle()
        }

        func openBreakApp() {
            engine.transition(on: .appActivated(bundleID: Pro147AwayChecks.breakApp, name: "Netflix"))
            note("break app")
        }

        /// The 20 seconds a break app is given, from now.
        func dwell() {
            let from = clock.value
            clock.advance(FocusConstants.distractionDwell)
            worked.append(DateInterval(start: from, end: clock.value))
            engine.transition(on: .dwellExpired(bundleID: Pro147AwayChecks.breakApp))
        }

        func backToWorkApp() {
            engine.transition(on: .appActivated(bundleID: Pro147AwayChecks.workApp, name: "Xcode"))
            note("work app")
            settle()
        }

        func uncounted(_ seconds: TimeInterval) { clock.advance(seconds) }

        /// The app closed with the person at the Mac, and opened again.
        func relaunch(after offline: TimeInterval) {
            engine.persist()
            let left = clock.value
            clock.advance(offline)
            absences.append(DateInterval(start: left, end: clock.value))
            restore(awayAtLaunch: false)
            note("relaunched after \(Int(offline))s")
            settle()
        }

        private func restore(awayAtLaunch: Bool) {
            let time = clock
            engine = SessionEngine(store: persistence,
                                   archive: SessionArchive(directory: directory, now: { time.value }),
                                   ownBundleID: FocusConstants.bundleIdentifier,
                                   schedulesDwell: false, now: { time.value })
            guard let saved = persistence.loadState() else { return fail("no saved state at a relaunch") }
            engine.restore(from: saved, awayAtLaunch: awayAtLaunch)
        }

        func answer(_ decision: UserDecision) {
            guard let range = engine.pendingAwayRange else { return fail("nothing to answer") }
            let question = DateInterval(start: range.start, end: range.end)
            let label = decision == .tookBreak ? "Lunch" : nil
            guard engine.decide(decision, label: label) else {
                return fail("\(decision) was refused: \(engine.awayDecisionError ?? "no reason")")
            }
            answered(question, decision)
            settle()
        }

        private func answered(_ question: DateInterval, _ decision: UserDecision) {
            if decision == .mergeTime { credited.append(question) }
            if decision == .tookBreak { rests.append(question) }
            note("answered \(decision.rawValue) to \(Int(question.duration))s")
        }

        var openReceipts: [AwayDecisionReceipt] { engine.awayDecisions.filter { !$0.isResolved } }
        var closedReceipts: [AwayDecisionReceipt] { engine.awayDecisions.filter(\.isResolved) }

        func answerLater(_ receipt: AwayDecisionReceipt, _ decision: UserDecision) {
            guard engine.reviseAwayDecision(decision, label: "Lunch", expectedID: receipt.id) else {
                return fail("a later \(decision) was refused: \(engine.awayDecisionError ?? "no reason")")
            }
            answered(receipt.range, decision)
        }

        func undo(_ receipt: AwayDecisionReceipt) {
            guard engine.undoAwayDecision(expectedID: receipt.id) else {
                return fail("Undo of \(String(describing: receipt.decision)) was refused: "
                    + (engine.awayDecisionError ?? "no reason"))
            }
            credited.removeAll { Self.same($0, receipt.range) }
            rests.removeAll { Self.same($0, receipt.range) }
            note("undid an answer to \(Int(receipt.range.duration))s")
        }

        // MARK: What must hold

        /// Focus time in `range`: what is on record and what is running.
        func focus(in range: DateInterval) -> TimeInterval {
            let bounds = (start: range.start, end: range.end)
            return engine.archive.records.filter { !$0.workType.isBreak }
                .reduce(engine.elapsed(in: bounds)) { $0 + $1.workSeconds(in: bounds) }
        }

        func ledger(in range: DateInterval) -> TimeInterval {
            (worked + credited).reduce(0) { $0 + ($1.intersection(with: range)?.duration ?? 0) }
        }

        /// Total and each calendar day, and hour by hour where asked.
        func check(byHour: Bool = false) {
            let whole = DateInterval(start: began.addingTimeInterval(-1), end: clock.value.addingTimeInterval(1))
            compare(whole, "in total")
            let calendar = Calendar.current
            var from = calendar.startOfDay(for: began)
            while from < clock.value, let next = calendar.date(byAdding: .day, value: 1, to: from) {
                compare(DateInterval(start: from, end: next), "on the day of \(from)")
                from = next
            }
            if byHour {
                var at = began
                while at < clock.value {
                    compare(DateInterval(start: at, duration: 3_600), "in the hour from +\(Int(at.timeIntervalSince(began)))s")
                    at = at.addingTimeInterval(3_600)
                }
            }
            for range in asked {
                let waits = engine.pendingAwayRange.map { Self.same(DateInterval(start: $0.start, end: $0.end), range) }
                if waits != true, !engine.awayDecisions.contains(where: { Self.same($0.range, range) }) {
                    fail("the question about \(range) is gone")
                }
                if !absences.contains(where: { $0.start.timeIntervalSince(range.start) < 0.01
                    && range.end.timeIntervalSince($0.end) < 0.01 }) {
                    fail("asked about \(range), which is no absence")
                }
            }
            let recorded = engine.archive.records.filter { $0.breakOrigin == .answered }
                .map { DateInterval(start: $0.start, end: $0.end) }
            if recorded.count != rests.count
                || !rests.allSatisfy({ rest in recorded.contains { Self.same($0, rest) } }) {
                fail("breaks on record \(recorded.map(\.duration)), answered \(rests.map(\.duration))")
            }
        }

        private func compare(_ range: DateInterval, _ label: String) {
            let has = focus(in: range), should = ledger(in: range)
            if abs(has - should) > 1 { fail("\(label): \(Int(has))s of focus, \(Int(should))s worked") }
        }
    }

    // MARK: - Random days

    private static func randomDays() -> [String] {
        var problems: [String] = []
        var answers = 0, laterAnswers = 0, undos = 0, relaunches = 0, follows = 0, ended = 0, nights = 0
        for number in 0..<60 {
            let walk = Walk(at: SelfTest.base.addingTimeInterval(Double(number % 12) * hour))
            defer { walk.close() }
            var random = Seeded(state: UInt64(number) &* 7_919 &+ 11)
            func seconds(_ range: ClosedRange<Int>) -> TimeInterval { TimeInterval(Int.random(in: range, using: &random)) }
            func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
            func length() -> TimeInterval {
                switch Int.random(in: 0..<10, using: &random) {
                case 0...3: return seconds(30...840)
                case 4...7: return seconds(960...9_000)
                case 8: return seconds(9_000...14_000)
                default: return seconds(14_500...40_000)
                }
            }
            func decision() -> UserDecision { UserDecision.allCases.randomElement(using: &random) ?? .continueSession }
            walk.work(seconds(60...3_600))
            for _ in 0..<22 where walk.problems.isEmpty {
                let sessions = walk.engine.archive.records.count
                let wasAsking = walk.isAsking
                switch Int.random(in: 0..<14, using: &random) {
                case 0...3:
                    let relaunching = chance(35)
                    if relaunching { relaunches += 1 }
                    let trigger: AwayTrigger = chance(60) ? .screenLock : (chance(50) ? .systemSleep : .displaySleep)
                    walk.away(length(), trigger: trigger, relaunching: relaunching)
                case 4:
                    walk.quiet(chance(30) ? seconds(60...540) : max(660, length()))
                case 5:
                    walk.openBreakApp()
                    walk.dwell()
                    walk.uncounted(seconds(30...4_000))
                    if walk.isAsking, chance(40) {
                        walk.answer(decision())
                        answers += 1
                        walk.uncounted(seconds(30...900))
                    }
                    if chance(30) { walk.away(seconds(60...6_000)) }
                    walk.backToWorkApp()
                case 6:
                    // Gone before the break app had its 20 seconds, so it is
                    // the return that must start them.
                    walk.openBreakApp()
                    let from = walk.clock.value
                    walk.clock.advance(10)
                    walk.worked.append(DateInterval(start: from, end: walk.clock.value))
                    walk.away(seconds(960...9_000))
                    walk.dwell()
                    walk.uncounted(seconds(30...900))
                    if walk.isAsking, chance(50) {
                        walk.answer(decision())
                        answers += 1
                        walk.uncounted(seconds(30...900))
                    }
                    walk.backToWorkApp()
                case 7:
                    relaunches += 1
                    walk.relaunch(after: length())
                case 8 where walk.isAsking:
                    // Answered before anything noticed the return.
                    walk.away(length(), returns: false)
                    walk.answer(decision())
                    answers += 1
                    walk.engine.transition(on: .awayEnded)
                    walk.settle()
                case 8...11:
                    if walk.isAsking {
                        walk.answer(decision())
                        answers += 1
                        if walk.isAsking { follows += 1 }
                    } else if let open = walk.openReceipts.randomElement(using: &random) {
                        walk.answerLater(open, decision())
                        laterAnswers += 1
                    }
                case 12:
                    if !walk.isAsking, let closed = walk.closedReceipts.randomElement(using: &random) {
                        walk.undo(closed)
                        undos += 1
                    }
                default:
                    if !walk.isAsking {
                        walk.engine.stop()
                        walk.note("stopped")
                        walk.uncounted(seconds(30...900))
                    }
                }
                if wasAsking, !walk.isAsking, walk.engine.archive.records.count > sessions, !walk.openReceipts.isEmpty {
                    ended += 1
                }
                walk.work(seconds(60...3_600))
                walk.check()
            }
            if walk.problems.isEmpty { walk.check(byHour: true) }
            if walk.clock.value.timeIntervalSince(walk.began) > 86_400 { nights += 1 }
            if !walk.problems.isEmpty {
                problems.append("day \(number): " + walk.problems.prefix(3).joined(separator: "; ")
                    + " — after " + walk.log.suffix(14).joined(separator: ", "))
                if problems.count == 3 { return problems }
            }
        }
        // A driver that never reached a case would prove nothing about it.
        let reached: [(Int, Int)] = [(answers, 100), (laterAnswers, 20), (undos, 20), (relaunches, 100),
                                     (follows, 5), (ended, 10), (nights, 30)]
        expect(reached.allSatisfy { $0.0 > $0.1 },
               "the days reach every case: \(answers) answers, \(laterAnswers) later, \(undos) undone, "
               + "\(relaunches) relaunches, \(follows) followed up, \(ended) ended asking, \(nights) past a day",
               &problems)
        return problems
    }

    /// The same totals with the wall clock set forward and back while a
    /// session runs, a question waits and an absence is under way.
    private static func randomClockChanges() -> [String] {
        var problems: [String] = []
        for number in 0..<40 {
            var random = Seeded(state: UInt64(number) &* 104_729 &+ 3)
            let walk = Walk()
            defer { walk.close() }
            func move() {
                let delta = TimeInterval(Int.random(in: -20_000...20_000, using: &random))
                let running = walk.engine.elapsed
                let question = walk.engine.pendingAwayRange.map { $0.end.timeIntervalSince($0.start) }
                walk.clock.advance(delta)
                walk.engine.clockMoved(by: delta)
                if abs(walk.engine.elapsed - running) > 0.01 {
                    problems.append("walk \(number): \(Int(delta))s on the clock took the timer from \(running) to \(walk.engine.elapsed)")
                }
                let after = walk.engine.pendingAwayRange.map { $0.end.timeIntervalSince($0.start) }
                if (question == nil) != (after == nil) || abs((question ?? 0) - (after ?? 0)) > 0.01 {
                    problems.append("walk \(number): the question went from \(String(describing: question)) to \(String(describing: after))")
                }
            }
            var expected: TimeInterval = 0
            func work(_ seconds: TimeInterval) {
                walk.clock.advance(seconds)
                expected += seconds
                walk.engine.transition(on: .idleObserved(seconds: 0))
            }
            work(1_800); move(); work(600)
            walk.engine.transition(on: .awayBegan(trigger: .screenLock))
            walk.clock.advance(900); move(); walk.clock.advance(900)
            walk.engine.transition(on: .awayEnded)
            work(900); move(); work(300)
            // A second, shorter absence behind the question.
            walk.engine.transition(on: .awayBegan(trigger: .screenLock))
            walk.clock.advance(300); move(); walk.clock.advance(300)
            walk.engine.transition(on: .awayEnded)
            work(600); move()
            let decision = UserDecision.allCases[number % UserDecision.allCases.count]
            if !walk.engine.decide(decision) { problems.append("walk \(number): \(decision) was refused") }
            if decision == .mergeTime { expected += 1_800 }
            move(); work(1_200)
            walk.engine.stop()
            let total = walk.engine.archive.records.filter { !$0.workType.isBreak }.reduce(0) { $0 + $1.workSeconds }
            if abs(total - expected) > 1 { problems.append("walk \(number) \(decision): \(total)s kept of \(expected)s") }
        }
        return Array(problems.prefix(4))
    }

    // MARK: - The reported days

    private static func secondAbsenceKeepsWork() -> [String] {
        let walk = Walk()
        defer { walk.close() }
        walk.work(hour)
        walk.away(25 * minute)
        walk.work(30 * minute)
        walk.away(47 * minute, relaunching: true)
        walk.work(20 * minute)
        walk.check()
        walk.answer(.continueSession)
        SelfTest.expectClose(walk.engine.pendingAwayRange.map { $0.end.timeIntervalSince($0.start) } ?? 0,
                             47 * minute, "the second absence is asked about whole", &walk.problems)
        walk.check()
        walk.answer(.continueSession)
        expect(!walk.isAsking, "and nothing more is asked", &walk.problems)
        walk.work(minute)
        walk.engine.stop()
        walk.check(byHour: true)
        let kept = walk.engine.archive.records.reduce(0) { $0 + $1.workSeconds }
        SelfTest.expectClose(kept, 111 * minute, "every minute worked is on record", &walk.problems)
        return walk.problems
    }

    private static func nextMorningCounts() -> [String] {
        var problems: [String] = []
        for quietly in [false, true] {
            let walk = Walk(at: SelfTest.base.addingTimeInterval(9 * hour))
            defer { walk.close() }
            walk.work(hour)
            walk.away(30 * minute)
            guard let question = walk.asked.first else { return ["the first absence was not asked about"] }
            walk.work(30 * minute)
            if quietly { walk.quiet(13 * hour) } else { walk.away(13 * hour) }
            expect(!walk.isAsking && walk.engine.state == .running,
                   "a night ends the asked session and new work starts, got \(walk.engine.state)", &walk.problems)
            walk.work(90 * minute)
            SelfTest.expectClose(walk.engine.elapsed, 90 * minute, "the morning counts in its own session", &walk.problems)
            let waiting = walk.openReceipts
            expect(waiting.count == 1 && waiting.allSatisfy { Walk.same($0.range, question) },
                   "the question waits unanswered on its own day, got \(waiting.count)", &walk.problems)
            walk.check(byHour: true)
            // Still there and answerable after a relaunch.
            walk.relaunch(after: 2 * minute)
            if let open = walk.openReceipts.first { walk.answerLater(open, .tookBreak) } else {
                walk.fail("the question was lost at a relaunch")
            }
            walk.check(byHour: true)
            problems += walk.problems.map { (quietly ? "quiet: " : "locked: ") + $0 }
        }
        return problems
    }

    private static func oldAnswerKeepsDays() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: SelfTest.base)
        guard let evening = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: SelfTest.base),
              let nextDay = calendar.date(byAdding: .day, value: 1, to: midnight),
              let dayAfter = calendar.date(byAdding: .day, value: 2, to: midnight) else {
            return ["could not build the evening"]
        }
        let answers: [(Bool, UserDecision)] = [(true, .continueSession), (false, .continueSession), (false, .tookBreak)]
        for (seen, decision) in answers {
            let walk = Walk(at: evening)
            defer { walk.close() }
            walk.work(20 * minute)
            walk.away(25 * minute)
            walk.work(2 * hour)
            walk.away(2.5 * hour)
            walk.work(30 * minute)
            walk.away(7 * hour, trigger: .systemSleep, returns: seen)
            if seen {
                if let open = walk.openReceipts.first { walk.answerLater(open, decision) } else {
                    walk.fail("the question did not outlive the night")
                }
            } else {
                walk.answer(decision)
            }
            walk.check(byHour: true)
            SelfTest.expectClose(walk.focus(in: DateInterval(start: midnight, end: nextDay)), 140 * minute,
                                 "the evening keeps its work", &walk.problems)
            SelfTest.expectClose(walk.focus(in: DateInterval(start: nextDay, end: dayAfter)), 30 * minute,
                                 "and the night its own", &walk.problems)
            problems += walk.problems.map { "\(seen ? "seen" : "unseen") \(decision): " + $0 }
        }
        return problems
    }

    private static func breakAppWhileAsked() -> [String] {
        let walk = Walk()
        defer { walk.close() }
        walk.work(hour)
        walk.openBreakApp()
        walk.clock.advance(5)
        walk.worked.append(DateInterval(start: walk.clock.value.addingTimeInterval(-5), end: walk.clock.value))
        walk.away(25 * minute)
        expect(walk.isAsking, "the absence is asked about", &walk.problems)
        walk.dwell()
        let atPause = walk.engine.elapsed
        walk.uncounted(10 * minute)
        SelfTest.expectClose(walk.engine.elapsed, atPause, "a break app stops the clock behind the question", &walk.problems)
        expect(walk.isAsking, "and the question stays", &walk.problems)
        // The pause goes on across a relaunch, and after the answer.
        walk.relaunch(after: 3 * minute)
        walk.uncounted(5 * minute)
        walk.answer(.continueSession)
        expect(walk.engine.state == .paused(reason: .distractionApp(bundleID: breakApp)),
               "an answer given in the break app leaves it paused, got \(walk.engine.state)", &walk.problems)
        walk.uncounted(10 * minute)
        walk.backToWorkApp()
        expect(walk.engine.state == .running, "a work app starts the clock, got \(walk.engine.state)", &walk.problems)
        walk.work(10 * minute)
        walk.check(byHour: true)
        return walk.problems
    }

    // MARK: - Automatic sessions

    private static func automaticStaysAutomatic() -> [String] {
        var problems: [String] = []
        for decision in [UserDecision.continueSession, .tookBreak, .mergeTime] {
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            engine.start(workType: .deepWork, intent: "Coding", isAuto: true)
            clock.advance(hour)
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(25 * minute)
            engine.transition(on: .awayEnded)
            clock.advance(5 * minute)
            expect(engine.decide(decision), "\(decision) is kept", &problems)
            expect(engine.state == .running && engine.activeIsAuto,
                   "an automatic session stays automatic after \(decision)", &problems)
        }
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        engine.start(workType: .deepWork, intent: "Coding", isAuto: true)
        clock.advance(hour)
        expect(engine.startBreak(length: 5 * minute), "a break starts", &problems)
        clock.advance(5 * minute)
        _ = engine.endBreak()
        expect(engine.state == .running && engine.activeIsAuto, "and after a break, got \(engine.state)", &problems)
        // One begun by hand after it is not.
        engine.transition(on: .resetSession)
        expect(engine.state == .running && !engine.activeIsAuto, "a session started over is the person's own", &problems)
        return problems
    }

    // MARK: - The saved list of answers

    private static func answersAreTrimmed() -> [String] {
        let walk = Walk()
        defer { walk.close() }
        for _ in 0..<115 {
            walk.work(2 * minute)
            walk.away(20 * minute)
            walk.answer(.continueSession)
        }
        walk.engine.persist()
        let saved = walk.persistence.loadState()?.awayDecisions?.count ?? 0
        expect(walk.engine.awayDecisions.count == 115, "115 answers are known, got \(walk.engine.awayDecisions.count)", &walk.problems)
        expect(saved == 100, "the saved state repeats the last 100, got \(saved)", &walk.problems)
        let before = walk.engine.awayDecisions
        walk.relaunch(after: minute)
        expect(walk.engine.awayDecisions == before, "a relaunch reads them all back, got \(walk.engine.awayDecisions.count)",
               &walk.problems)
        return walk.problems
    }

    // MARK: - The full question

    private static func laterPutsOff() -> [String] {
        var problems: [String] = []
        let question = UUID(), next = UUID()
        var memory = AwayPromptMemory()
        expect(memory.published(question), "a new question is put", &problems)
        expect(memory.tier(for: question, away: 7_200, fullPromptAfter: 3_600, asked: false) == .full,
               "a long absence is asked in full", &problems)
        memory.presented(question)
        expect(!memory.published(question), "and not again while it is up", &problems)
        // Later puts it off, and its window closes through `dismissed`.
        memory.putOff()
        memory.dismissed()
        for _ in 0..<3 {
            expect(!memory.published(question), "Later: the next app switch does not bring it back", &problems)
        }
        expect(memory.tier(for: question, away: 7_200, fullPromptAfter: 3_600, asked: false) == .quick,
               "put again by a return, it is the small card", &problems)
        expect(memory.tier(for: question, away: 7_200, fullPromptAfter: 3_600, asked: true) == .full,
               "opened by the person, it is whole", &problems)
        expect(memory.published(next), "another question is put as usual", &problems)
        expect(memory.tier(for: next, away: 7_200, fullPromptAfter: 3_600, asked: false) == .full,
               "and in full", &problems)
        memory.cleared()
        expect(memory.published(UUID()), "and so is one after an answer", &problems)
        return problems
    }

    private static func keyboardGoesBack() -> [String] {
        var problems: [String] = []
        var showing = AwayPromptShowing<String>()
        var handed: [String] = []
        showing.show(alreadyUp: false) { "Notes" }
        // An answer closes it once itself and once when the question clears.
        let first = showing.close(), second = showing.close()
        expect(first != nil && second == nil, "the second close of one showing does nothing", &problems)
        expect(showing.finishClosing(first ?? -1) { handed.append($0) }, "the close finishes", &problems)
        expect(handed == ["Notes"], "the app in front before gets the keyboard, got \(handed)", &problems)
        // Shown again during its fade, with Daybook itself in front by then.
        showing.show(alreadyUp: false) { "Mail" }
        let faded = showing.close()
        showing.show(alreadyUp: true) { "Daybook" }
        expect(!showing.finishClosing(faded ?? -1) { handed.append($0) }, "a fade it interrupted closes nothing", &problems)
        let last = showing.close()
        expect(last != nil && showing.finishClosing(last ?? -1) { handed.append($0) }, "it closes later", &problems)
        expect(handed == ["Notes", "Mail"], "and the keyboard goes to the first app, got \(handed)", &problems)
        return problems
    }

    private final class Answers: NSObject {
        var count = 0
        @objc func answer() { count += 1 }
    }

    private static func strayKeysDoNotAnswer() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            expect(!AwayPromptKeys.isMeant(pressed: 100.1, shown: 100), "a key as it appears is not an answer", &problems)
            expect(!AwayPromptKeys.isMeant(pressed: 99.9, shown: 100), "nor one pressed before", &problems)
            expect(AwayPromptKeys.isMeant(pressed: 100.7, shown: 100), "one pressed after a look is", &problems)
            let answers = Answers()
            let button = AwayAnswerNSButton()
            button.target = answers
            button.action = #selector(Answers.answer)
            func press(_ key: UInt16, repeating: Bool) {
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: 0, context: nil, characters: "\r",
                                                   charactersIgnoringModifiers: "\r", isARepeat: repeating,
                                                   keyCode: key) else { return }
                button.keyDown(with: event)
            }
            for key: UInt16 in [36, 49, 76] { press(key, repeating: true) }
            expect(answers.count == 0, "a key still held from before answers nothing, got \(answers.count)", &problems)
            press(36, repeating: false)
            expect(answers.count == 1, "Return answers, got \(answers.count)", &problems)
            return problems
        }
    }

    // MARK: - Missed notices and changed clocks

    private static func missedUnlock() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let now = SelfTest.base
            let inFront: [String: Any] = ["kCGSSessionOnConsoleKey": true]
            func missed(_ lockedAgo: TimeInterval?, _ session: [String: Any]?) -> Bool {
                AppCoordinator.missedUnlock(lockedAt: lockedAgo.map { now.addingTimeInterval(-$0) }, now: now, session: session)
            }
            expect(missed(600, inFront), "an unlocked session in front behind a lock is a missed unlock", &problems)
            expect(!missed(2, inFront), "a lock just told of is given a moment", &problems)
            expect(!missed(600, inFront.merging(["CGSSessionScreenIsLocked": true]) { $1 }),
                   "a password being typed is not", &problems)
            expect(!missed(600, ["kCGSSessionOnConsoleKey": false]) && !missed(600, nil),
                   "nor is somebody else's session", &problems)

            guard let r = ActivityEvidenceStoreChecks.rig(session: true, sessionAge: 0, countsInput: true) else {
                return problems + ["could not create isolated preferences"]
            }
            defer { r.close() }
            var raised = 0
            r.store.onInputWhileLocked = {
                raised += 1
                r.store.screenLocked = false
                r.engine.transition(on: .awayEnded)
            }
            r.store.screenLocked = true
            r.store.beginSystemAway(trigger: .screenLock)
            r.idle.value = 300
            r.clock.advance(300)
            r.store.runTick()
            expect(raised == 0, "a quiet lock raises nothing", &problems)
            r.clock.advance(300)
            r.idle.value = 0
            r.keys.value += 1
            r.store.runTick()
            expect(raised == 1, "input behind it does, got \(raised)", &problems)
            let returned = r.engine.elapsed
            for _ in 0..<12 {
                r.clock.advance(600)
                r.keys.value += 1
                r.store.runTick()
            }
            expect(abs(r.engine.elapsed - returned - 7_200) < 1 && raised == 1,
                   "the two hours after it count, got \(r.engine.elapsed - returned)", &problems)
            return problems
        }
    }

    private static func clocksAreWatched() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            var watch = ClockWatch()
            let at = SelfTest.base
            func reading(_ wall: TimeInterval, _ steady: TimeInterval, _ awake: TimeInterval) -> ClockReading {
                ClockReading(wall: at.addingTimeInterval(wall), steady: steady, awake: awake)
            }
            expect(watch.read(reading(0, 0, 0)) == nil, "the first reading says nothing", &problems)
            expect(watch.read(reading(1, 1, 1)) == nil, "an ordinary second neither", &problems)
            expect(watch.read(reading(12, 2, 2)) == nil, "nor a network correction", &problems)
            expect(watch.read(reading(3_613, 3, 3)) == ClockWatch.Jump(moved: 3_600, lastSeen: at.addingTimeInterval(3_612), slept: false),
                   "an hour forward is a move", &problems)
            expect(watch.read(reading(25_213, 21_603, 4)) == ClockWatch.Jump(moved: 0, lastSeen: at.addingTimeInterval(3_613), slept: true),
                   "six hours with the processor stopped are a sleep", &problems)
            watch.forget()
            expect(watch.read(reading(90_000, 90_000, 4)) == nil, "one already told of is not found twice", &problems)

            let cases: [(String, TimeInterval, TimeInterval)] = [
                ("sleep", 6 * hour, 0), ("an hour forward", 0, hour),
                ("three hours back", 0, -3 * hour), ("both", 6 * hour, -hour)]
            for (name, sleep, move) in cases {
                guard let r = ActivityEvidenceStoreChecks.rig(session: true, sessionAge: hour, countsInput: true) else {
                    return problems + ["could not create isolated preferences"]
                }
                defer { r.close() }
                var moved = 0.0, slept = 0.0
                r.store.readClocks = {
                    let steady = r.clock.value.timeIntervalSinceReferenceDate - moved
                    return ClockReading(wall: r.clock.value, steady: steady, awake: steady - slept)
                }
                func tick() {
                    r.clock.advance(1)
                    r.keys.value += 1
                    r.store.runTick()
                }
                for _ in 0..<5 { tick() }
                r.clock.advance(sleep + move)
                moved += move
                slept += sleep
                for _ in 0..<5 { tick() }
                // A night asleep ends the session at the tick before it, and `elapsed` runs on with none running.
                let running = r.engine.state == .idle ? 0 : r.engine.elapsed
                let kept = r.engine.archive.records.filter { !$0.workType.isBreak }.reduce(running) { $0 + $1.workSeconds }
                let should = hour + (sleep > 0 ? 5 : 10)
                expect(abs(kept - should) <= 2, "\(name): \(should)s are kept, got \(kept)", &problems)
            }
            return problems
        }
    }

    // MARK: - Pomodoro

    @MainActor
    private final class Rounds {
        /// Whoever is at the keyboard, or is not.
        final class Hands {
            let clock = TestClock(SelfTest.base)
            var lastInput = SelfTest.base
            var quiet: TimeInterval { max(0, clock.value.timeIntervalSince(lastInput)) }
        }

        let hands = Hands()
        var clock: TestClock { hands.clock }
        let suite = "fc-selftest-pro147-rounds-\(UUID().uuidString)"
        let persistence: PersistenceStore
        let engine: SessionEngine
        let log: PomodoroLog
        let store: SessionStore

        init() {
            let hands = self.hands
            let directory = SelfTest.scratchDirectory()
            persistence = PersistenceStore(defaults: MemoryDefaults.suite(named: suite) ?? .standard)
            engine = SessionEngine(store: persistence,
                                   archive: SessionArchive(directory: directory, now: { hands.clock.value }),
                                   schedulesDwell: false, now: { hands.clock.value })
            log = PomodoroLog(directory: directory)
            store = SessionStore(engine: engine, schedulesTicker: false, pomodoroLog: log,
                                 now: { hands.clock.value },
                                 idle: IdleMonitor(idleSeconds: { hands.quiet }, inputCount: { nil }),
                                 readDisplayAwake: { true },
                                 frontmostApplication: { ("com.apple.dt.Xcode", "Xcode") })
            store.usage = AppUsageArchive(directory: directory, now: { hands.clock.value })
        }

        func close() { MemoryDefaults.remove(named: suite) }

        /// Minute by minute, at the keyboard or away from it.
        func run(minutes: Int, present: Bool) {
            for _ in 0..<minutes {
                clock.advance(60)
                if present { hands.lastInput = clock.value }
                store.runTick()
            }
        }

        var completed: Int { log.entries.filter { $0.outcome == .completed }.count }
    }

    private static func roundLeftEarly() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let r = Rounds()
            defer { r.close() }
            r.persistence.breakThreshold = 30 * minute
            var cards = 0
            r.store.onPomodoroWorkDone = { _ in cards += 1; return true }
            r.store.start()
            expect(r.store.startPomodoro(presetOverride: .classic), "a 25 minute round starts", &problems)
            r.run(minutes: 16, present: true)
            r.run(minutes: 12, present: false)
            expect(r.completed == 0, "a round left at minute 16 is not completed, got \(r.completed)", &problems)
            expect(cards == 0, "and nobody is shown its card, got \(cards)", &problems)
            expect(r.store.activePomodoro?.phase == .working && r.store.activePomodoro?.completedRounds == 0,
                   "it waits, unfinished: \(String(describing: r.store.activePomodoro?.phase))", &problems)
            r.run(minutes: 1, present: true)
            let left = r.store.activePomodoro?.remaining(at: r.clock.value) ?? 0
            expect(left > 7 * minute && left <= 9 * minute + 1, "and goes on from there, \(left)s left", &problems)
            r.run(minutes: 11, present: true)
            expect(r.completed == 1 && cards == 1,
                   "worked to its end it completes once, got \(r.completed) and \(cards) cards", &problems)
            return problems
        }
    }

    private static func automaticBreakWaits() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let r = Rounds()
            defer { r.close() }
            r.persistence.pomodoroAutoStartBreak = true
            var breaks = 0
            r.store.onPomodoroWorkDoneAutoBreak = { breaks += 1 }
            r.store.start()
            expect(r.store.startPomodoro(presetOverride: .classic), "a round starts", &problems)
            r.run(minutes: 22, present: true)
            r.run(minutes: 5, present: false)
            expect(breaks == 0 && !r.store.isOnBreak, "no break starts for an empty chair", &problems)
            r.run(minutes: 1, present: true)
            expect(breaks == 1 && r.store.isOnBreak, "it starts when somebody is back, got \(breaks)", &problems)
            return problems
        }
    }

    private static func openRoundIsBounded() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let suite = "fc-selftest-pro147-round-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated preferences"] }
        defer { MemoryDefaults.remove(named: suite) }
        let log = PomodoroLog(directory: SelfTest.scratchDirectory())
        let engine = PomodoroEngine(store: PersistenceStore(defaults: defaults), log: log, now: { clock.value })
        let config = PomodoroConfig(preset: .classic, workLength: 25 * minute, shortBreakLength: 5 * minute,
                                    longBreakEvery: 4, longBreakLength: 15 * minute)
        for (overtime, expected) in [(10 * minute, 35 * minute), (170 * minute, 50 * minute)] {
            expect(engine.start(config: config, attachedThreadID: nil, isStandalone: true), "a round starts", &problems)
            let began = clock.value
            clock.advance(25 * minute)
            _ = engine.tick()
            clock.advance(overtime)
            engine.stop()
            guard let entry = log.entries.max(by: { $0.start < $1.start }) else { return problems + ["nothing was logged"] }
            expect(entry.outcome == .completed, "the round is completed", &problems)
            SelfTest.expectClose(entry.actualWorkSeconds, expected, "\(Int(overtime / 60)) minutes of overtime", &problems)
            SelfTest.expectClose(entry.end.timeIntervalSince(began), expected, "and it ends there", &problems)
            clock.advance(minute)
        }
        return problems
    }

    // MARK: - Today

    private static func askedOnceOnToday() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            defer { FixtureFactory.cleanUp() }
            let asking = FixtureFactory.store(for: .needsResolution)
            guard let range = asking.engine.pendingAwayRange else { return ["the fixture asks nothing"] }
            expect(asking.storyAsksAwayQuestion(on: range.end), "the story of its day holds the question", &problems)
            expect(!asking.storyAsksAwayQuestion(on: range.end.addingTimeInterval(-5 * 86_400)),
                   "the story of another day does not", &problems)
            expect(SessionUnderline.hasContent(asking), "the line under the bar asks elsewhere", &problems)
            expect(!FocusHero.underlineHasContent(asking, asksAwayQuestion: false),
                   "and is silent where the story asks", &problems)
            let running = FixtureFactory.store(for: .running)
            expect(!running.storyAsksAwayQuestion(on: Date()), "nothing waits, nothing is asked", &problems)
            return problems
        }
    }
}
