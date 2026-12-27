import AppKit
import Foundation

/// What a review of the automatic sessions still found: trips to another app
/// are left out however often they come, a work app left in front keeps the
/// hold after Stop, and a Pomodoro break that starts by itself waits for a call.
enum Pro147AutomaticReviewChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Every longer trip to Mail is left out of an automatic session", mailTripsAreLeftOut),
        ("Work taken up again in a browser counts from its first minute", browserWorkCountsWhole),
        ("Reading in a work app keeps the hold after Stop; ten minutes away end it", readingKeepsTheHold),
        ("An automatic Pomodoro break waits for a call to end", pomodoroBreakWaitsForCall),
        ("A trip to Mail is left out however an automatic session is saved", tripIsLeftOutAtEverySave),
    ]

    private static let xcode = "com.apple.dt.Xcode"
    private static let mail = "com.apple.mail"

    private static func minutes(_ records: [SessionRecord]) -> [Double] { records.map { $0.workSeconds / 60 } }

    private static func mailTripsAreLeftOut() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = Pro147AutomaticChecks.Desk() else { return ["could not create isolated preferences"] }
            defer { desk.f.close() }
            desk.use(xcode, minutes: 20)
            for _ in 0..<3 {
                desk.use(mail, minutes: 8)
                desk.use(xcode, minutes: 20)
            }
            expect(desk.f.engine.state == .running, "the session goes on, got \(desk.f.engine.state)", &problems)
            desk.f.store.stop()
            expect(desk.work.count == 1 && abs((desk.work.first?.workSeconds ?? 0) - 4_800) < 1,
                   "eighty minutes of work and none of the mail, got \(minutes(desk.work))", &problems)

            // Stop pressed in Mail, long before the score has fallen.
            guard let early = Pro147AutomaticChecks.Desk() else {
                return problems + ["could not create isolated preferences"]
            }
            defer { early.f.close() }
            early.use(xcode, minutes: 20)
            early.use(mail, minutes: 5)
            early.f.store.stop()
            expect(early.work.count == 1 && abs((early.work.first?.workSeconds ?? 0) - 1_200) < 1,
                   "Stop in Mail saves the work before it, got \(minutes(early.work))", &problems)

            // A short trip is still part of the work around it.
            guard let short = Pro147AutomaticChecks.Desk() else {
                return problems + ["could not create isolated preferences"]
            }
            defer { short.f.close() }
            short.use(xcode, minutes: 20)
            short.use(mail, minutes: 1.5)
            expect(short.f.engine.state == .running, "ninety seconds pause nothing, got \(short.f.engine.state)",
                   &problems)
            return problems
        }
    }

    /// Two minutes and ten seconds into Mail, with the detector's last look at
    /// one minute fifty-five: whatever comes next must not wait for the next one.
    private static func tripIsLeftOutAtEverySave() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            @MainActor func inMail(_ body: (BreakStoreChecks.Fixture) -> Void) {
                guard let desk = Pro147AutomaticChecks.Desk() else {
                    problems.append("could not create isolated preferences")
                    return
                }
                defer { desk.f.close() }
                desk.use(xcode, minutes: 20)
                desk.use(mail, minutes: 115.0 / 60)
                desk.use(mail, minutes: 15.0 / 60, looking: false)
                expect(desk.f.engine.state == .running && desk.f.engine.activeIsAuto,
                       "nothing has looked yet, got \(desk.f.engine.state)", &problems)
                body(desk.f)
            }
            @MainActor func saved(_ f: BreakStoreChecks.Fixture, _ how: String, seconds: Double = 1_200) {
                let work = f.engine.archive.records.filter { $0.workType != .breakTime }
                expect(work.count == 1 && abs((work.first?.workSeconds ?? 0) - seconds) < 1,
                       "\(how) saves \(seconds) seconds, got \(work.map(\.workSeconds))", &problems)
            }
            @MainActor func counted(_ f: BreakStoreChecks.Fixture, _ how: String) {
                expect(abs(f.engine.elapsed - 1_200) < 1, "\(how) counts the work alone, got \(f.engine.elapsed)",
                       &problems)
            }
            inMail { f in
                f.store.stop()
                saved(f, "Stop")
            }
            inMail { f in
                expect(f.store.replaceSession(workType: .deepWork, intent: "Next"), "a new session starts", &problems)
                saved(f, "a new session")
            }
            inMail { f in
                f.engine.transition(on: .awayBegan(trigger: .systemSleep))
                f.clock.advance(60)
                counted(f, "a sleep")
            }
            inMail { f in
                f.engine.transition(on: .manualPause)
                counted(f, "Pause")
                f.store.stop()
                saved(f, "Stop after Pause")
            }
            inMail { f in
                expect(f.engine.startBreak(length: 300), "a break starts", &problems)
                counted(f, "a break")
            }
            inMail { f in
                f.engine.leaveOutTripUnderWay()
                f.engine.leaveOutTripUnderWay()
                counted(f, "a quit")
            }
            // One the person made their own is theirs to the last second.
            inMail { f in
                f.engine.claim()
                f.store.stop()
                saved(f, "Stop in a claimed session", seconds: 1_330)
            }

            // A short trip is still part of the work around it.
            guard let short = Pro147AutomaticChecks.Desk() else {
                return problems + ["could not create isolated preferences"]
            }
            defer { short.f.close() }
            short.use(xcode, minutes: 20)
            short.use(mail, minutes: 1.5)
            short.f.store.stop()
            saved(short.f, "Stop after ninety seconds", seconds: 1_290)
            return problems
        }
    }

    /// No activation resumes a session for a browser: the detector does, once
    /// the work there has gone on for a while, and the wait is not lost.
    private static func browserWorkCountsWhole() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = Pro147AutomaticChecks.Desk() else { return ["could not create isolated preferences"] }
            defer { desk.f.close() }
            desk.use(xcode, minutes: 20)
            desk.use(mail, minutes: 8)
            // Dia is Writing & AI in active use, so it is work; its activation resumes nothing.
            desk.use("company.thebrowser.dia", minutes: 10)
            expect(desk.f.engine.state == .running, "work in the browser resumes it, got \(desk.f.engine.state)",
                   &problems)
            desk.f.store.stop()
            expect(desk.work.count == 1 && abs((desk.work.first?.workSeconds ?? 0) - 1_800) < 1,
                   "twenty minutes and ten, got \(minutes(desk.work))", &problems)

            // Safari is Browsing & research, which is not focus unless the person says so.
            guard let reading = Pro147AutomaticChecks.Desk() else {
                return problems + ["could not create isolated preferences"]
            }
            defer { reading.f.close() }
            reading.use(xcode, minutes: 20)
            reading.use("com.apple.Safari", minutes: 8)
            expect(reading.f.engine.state == .paused(reason: .manual),
                   "eight minutes in Safari pause it, got \(reading.f.engine.state)", &problems)
            reading.f.store.stop()
            expect(reading.work.count == 1 && abs((reading.work.first?.workSeconds ?? 0) - 1_200) < 1,
                   "and are left out like Mail, got \(minutes(reading.work))", &problems)
            return problems
        }
    }

    private static func readingKeepsTheHold() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            @MainActor func stoppedInXcode() -> BreakStoreChecks.Fixture? {
                guard let f = BreakStoreChecks.make(prepare: BreakStoreChecks.autoRunning) else { return nil }
                f.engine.transition(on: .appActivated(bundleID: xcode, name: "Xcode"))
                f.store.stop()
                return f
            }
            func pass(_ seconds: Int, in f: BreakStoreChecks.Fixture, typing: Bool) {
                for second in 1...seconds {
                    f.clock.advance(1)
                    f.idle.value = typing ? 0 : TimeInterval(second)
                    f.store.runTick()
                }
            }
            func held(_ f: BreakStoreChecks.Fixture) -> Bool {
                f.store.automaticStartsHeld(at: f.clock.value, usage: AppUsageSnapshot(archive: f.usage))
            }
            guard let f = stoppedInXcode() else { return ["could not create isolated preferences"] }
            defer { f.close() }
            // Nothing is recorded of these minutes: nobody typed.
            pass(780, in: f, typing: false)
            expect(held(f), "thirteen minutes of reading are not ten minutes away", &problems)
            pass(1, in: f, typing: true)
            f.store.handleApplicationActivation(bundleID: mail, name: "Mail")
            pass(590, in: f, typing: true)
            expect(held(f), "nor is a little under ten minutes of mail", &problems)
            pass(20, in: f, typing: true)
            expect(!held(f), "ten minutes of mail are", &problems)

            // The same app behind a locked screen is not in front of anyone.
            guard let g = stoppedInXcode() else { return problems + ["could not create isolated preferences"] }
            defer { g.close() }
            g.store.screenLocked = true
            pass(610, in: g, typing: false)
            g.store.screenLocked = false
            pass(30, in: g, typing: true)
            expect(!held(g), "ten minutes behind a lock end the hold", &problems)
            return problems
        }
    }

    private static func pomodoroBreakWaitsForCall() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = BreakStoreChecks.make() else { return ["could not create isolated preferences"] }
            defer { f.close() }
            f.idle.value = 0
            f.persistence.pomodoroAutoStartBreak = true
            f.store.refresh()
            var inCall = true, cues = 0, spoken: [String] = []
            f.store.readCall = { inCall }
            f.store.onPomodoroWorkDoneAutoBreak = { cues += 1 }
            f.store.onAnnounce = { spoken.append($0) }
            f.store.start()
            guard f.store.startPomodoro(presetOverride: .classic) else { return ["Pomodoro did not start"] }
            f.clock.advance(25 * 60)
            f.store.runTick()
            f.clock.advance(10)
            f.store.runTick()
            expect(!f.store.isOnBreak && f.engine.state == .running && cues == 0 && spoken.isEmpty,
                   "nothing starts or speaks during the call, got \(f.engine.state), \(cues), \(spoken)", &problems)
            expect(f.store.canTakeBreak, "a break can still be taken by hand", &problems)
            inCall = false
            f.clock.advance(10)
            f.store.runTick()
            expect(f.store.isOnBreak && cues == 1 && spoken == ["Pomodoro complete. Your break has started."],
                   "it starts once the call is over, got \(f.engine.state), \(cues), \(spoken)", &problems)
            return problems
        }
    }
}
