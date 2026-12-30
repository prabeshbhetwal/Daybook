import AppKit
import Foundation

/// Automatic sessions, break cards and calls: a session starts only after
/// steady work and is dated from it, Stop and Undo hold, cards wait for a
/// call to end and do not double for someone who takes their breaks, and
/// whatever changes by itself is said.
enum Pro147AutomaticChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A glance at a work app starts nothing", glanceStartsNothing),
        ("Five minutes of work start a session dated from when the work began", steadyWorkStarts),
        ("A session the app started ends where its work did, not in the mail after it", emailIsNotFocus),
        ("After Stop or Undo nothing starts until ten minutes away from work apps", stopAndUndoHold),
        ("An activity rule respects Stop as well", stopHoldsRules),
        ("The hold survives a relaunch and a clock set back", holdSurvives),
        ("Deleting a rule ends the session it started; turning it off does not", deletedRuleEndsSession),
        ("Five minutes of light input end a break where they began", lightInputEndsBreak),
        ("Two cards that ask for a real break are fifteen minutes apart", largeCardsAreSpaced),
        ("Taking every break does not double the reminders", takingBreaksDoesNotDouble),
        ("What counts as a call", callsAreRecognised),
        ("A break reminder waits for a call to end", reminderWaitsForCall),
        ("Later and Skip stay available until the reminder is answered", answersOutliveTheCard),
        ("What changes by itself is announced", changesAreAnnounced),
        ("Reward titles state facts", rewardTitlesAreFacts),
        ("A session handed to an agent says so and offers no Step Away", handOffIsNamed),
        ("Only editors and design tools count as focus, not every productivity app", productivityIsNotFocus),
        ("The setting's help states the rule for Stop and Undo", helpStatesTheHold),
        ("Automatic sessions still go to a category that was renamed", renamedCategoryIsFiled),
    ]

    private static let xcode = "com.apple.dt.Xcode"
    private static let mail = "com.apple.mail"

    // MARK: - A person at a Mac

    /// Uses apps one after another and lets the detector read them as the
    /// coordinator does: at every switch and every ten seconds.
    @MainActor
    final class Desk {
        let f: BreakStoreChecks.Fixture
        private var detector = AutoSessionDetector(autoSessionPauseLimit: 600)

        func replaceDetector() { detector = AutoSessionDetector(autoSessionPauseLimit: f.persistence.autoSessionPauseLimit) }

        init?() {
            guard let fixture = BreakStoreChecks.make() else { return nil }
            f = fixture
            fixture.engine.tripUnderWay = { [weak self] moment in
                MainActor.assumeIsolated {
                    guard let self else { return nil }
                    return self.detector.tripUnderWay(score: self.recent(at: moment), at: moment)
                }
            }
        }

        /// The last quarter of an hour, as a running session is judged by.
        private func recent(at moment: Date) -> FocusScore {
            FocusScorer().score(segments: AppUsageSnapshot(archive: f.usage).sessions, activity: .active,
                                window: (moment.addingTimeInterval(-FocusConstants.focusWindow), moment))
        }

        var began: Date? { f.engine.state == .idle ? nil : f.engine.sessionStartDate }
        var work: [SessionRecord] { f.engine.archive.records.filter { $0.workType != .breakTime } }

        /// `looking`: false for a stretch that ends before the detector's next look.
        func use(_ app: String, minutes: Double, looking: Bool = true) {
            var visit = AppUsageSession(bundleID: app, appName: app, start: f.clock.value, end: f.clock.value)
            f.engine.transition(on: .appActivated(bundleID: app, name: app))
            if looking { look() }
            var left = minutes * 60
            while left > 0 {
                let step = min(10, left)
                f.clock.advance(step)
                left -= step
                visit.end = f.clock.value
                f.usage.checkpoint(visit)
                if looking { look() }
            }
        }

        private func look() {
            let moment = f.clock.value, engine = f.engine
            let usage = AppUsageSnapshot(archive: f.usage)
            if engine.state == .idle, f.store.automaticStartsHeld(at: moment, usage: usage) {
                detector.suspend()
                return
            }
            let scorer = FocusScorer()
            let resuming = engine.automaticPause != nil
            let score = engine.state == .idle || resuming
                ? scorer.startScore(segments: usage.sessions, activity: .active, at: moment,
                                    lookBack: detector.startDwell + FocusConstants.focusWindow,
                                    notBefore: resuming ? nil : f.store.recordedUntil(moment))
                : recent(at: moment)
            let decision = detector.evaluate(score: score, at: moment, sessionRunning: engine.state != .idle,
                                             sessionWasAutoStarted: engine.activeIsAuto,
                                             enginePaused: engine.state.isPaused, automaticPause: engine.automaticPause)
            switch decision {
            case .none: break
            case .start(let type, let name, let start, let because):
                f.store.startAutomatically(workType: type, name: name, backdatedTo: start, because: because)
            case .pause(let pause, _): f.store.pauseAutomatically(pause)
            case .resume(let from): f.store.resumeAutomatically(from: from)
            case .end(let at, _):
                if f.store.stopAutomatically(endingAt: at) { detector.reset() }
            }
        }
    }

    private static func at(_ minutes: Double) -> Date { SelfTest.base.addingTimeInterval(minutes * 60) }

    private static func minute(_ moment: Date?) -> String {
        moment.map { String(format: "%.1f", $0.timeIntervalSince(SelfTest.base) / 60) } ?? "none"
    }

    // MARK: - Starting

    private static func glanceStartsNothing() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = Desk() else { return ["could not create isolated preferences"] }
            defer { desk.f.close() }
            desk.use(mail, minutes: 5)
            desk.use(xcode, minutes: 2.0 / 60)
            expect(desk.f.engine.state == .idle, "two seconds in a work app start nothing", &problems)
            desk.use(mail, minutes: 20)
            expect(desk.f.engine.state == .idle && desk.work.isEmpty,
                   "nor does the mail after them, got \(desk.f.engine.state), \(desk.work.count) records", &problems)
            // Many glances are still no work.
            for _ in 0..<10 {
                desk.use(xcode, minutes: 0.5)
                desk.use(mail, minutes: 2.5)
            }
            expect(desk.f.engine.state == .idle && desk.work.isEmpty,
                   "nor do ten half-minute looks, got \(desk.f.engine.state)", &problems)
            return problems
        }
    }

    private static func steadyWorkStarts() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = Desk() else { return ["could not create isolated preferences"] }
            defer { desk.f.close() }
            desk.use(mail, minutes: 10)
            desk.use(xcode, minutes: 4.5)
            expect(desk.f.engine.state == .idle, "four and a half minutes are not yet a session", &problems)
            desk.use(xcode, minutes: 0.5)
            expect(desk.f.engine.state == .running && desk.f.engine.activeIsAuto,
                   "five minutes are, whatever came before, got \(desk.f.engine.state)", &problems)
            expect(desk.began == at(10), "it counts from the first minute of work, got \(minute(desk.began))", &problems)

            // A short trip to another app is part of the work around it.
            guard let other = Desk() else { return problems + ["could not create isolated preferences"] }
            defer { other.f.close() }
            other.use(xcode, minutes: 3)
            other.use(mail, minutes: 0.5)
            other.use(xcode, minutes: 2)
            expect(other.f.engine.state == .running && other.began == at(0),
                   "half a minute in Mail does not begin the wait again, got \(minute(other.began))", &problems)
            return problems
        }
    }

    private static func renamedCategoryIsFiled() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = Desk() else { return ["could not create isolated preferences"] }
            defer { desk.f.close(); WorkTypeCatalog.shared.apply(customisations: []) }
            let coding = WorkTypeDefinition(id: "custom.coding", name: "Coding", symbolName: "hammer", hue: .blue)
            var renamed = coding
            renamed.name = "Programming"
            WorkTypeCatalog.shared.apply(customisations: [renamed.keepingLinkedPurpose(of: coding)])
            desk.use(xcode, minutes: 6)
            expect(desk.f.engine.activeWorkType.rawValue == coding.id,
                   "work in Xcode was filed under \(desk.f.engine.activeWorkType.displayName)", &problems)
            return problems
        }
    }

    private static func emailIsNotFocus() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let desk = Desk() else { return ["could not create isolated preferences"] }
            defer { desk.f.close() }
            desk.use(xcode, minutes: 20)
            desk.use(mail, minutes: 40)
            expect(desk.f.engine.state == .idle, "forty minutes of mail end the session, got \(desk.f.engine.state)",
                   &problems)
            let record = desk.work.last
            expect(desk.work.count == 1 && record?.start == at(0) && record?.workSeconds == 1_200,
                   "it holds the twenty minutes of work, got \(desk.work.map { $0.workSeconds / 60 })", &problems)
            expect(record.map { $0.end == at(20) } == true,
                   "and ends where the work did, got \(minute(record?.end))", &problems)

            // Back within the pause: a work app takes the session up again,
            // and the mail is left out of it.
            guard let back = Desk() else { return problems + ["could not create isolated preferences"] }
            defer { back.f.close() }
            back.use(xcode, minutes: 20)
            back.use(mail, minutes: 12)
            expect(back.f.engine.state == .paused(reason: .manual),
                   "twelve minutes of mail pause it, got \(back.f.engine.state)", &problems)
            back.use(xcode, minutes: 2.0 / 60)
            back.use(mail, minutes: 8)
            expect(back.f.engine.state == .paused(reason: .manual) && abs(back.f.engine.elapsed - 1_201) < 1.5,
                   "a two-second look back adds no more than itself, got \(back.f.engine.elapsed), \(back.f.engine.state)",
                   &problems)
            back.use(xcode, minutes: 5)
            expect(back.f.engine.state == .running && back.began == at(0) && abs(back.f.engine.elapsed - 1_501) < 1.5,
                   "and work goes on in the same session, got \(back.f.engine.elapsed), \(back.f.engine.state)",
                   &problems)
            return problems
        }
    }

    // MARK: - Stop and Undo

    private static func stopAndUndoHold() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for route in ["Stop", "Undo"] {
                guard let desk = Desk() else { return ["could not create isolated preferences"] }
                defer { desk.f.close() }
                desk.use(xcode, minutes: 6)
                // Undo reads the store's copy of the state, which follows the engine a moment later.
                desk.f.store.catchUpWithEngine()
                expect(desk.f.store.isAutoSession, "\(route): a session is running", &problems)
                if route == "Stop" { desk.f.store.stop() } else { desk.f.store.undoAutoSession() }
                expect(desk.f.engine.state == .idle, "\(route) ends it", &problems)
                desk.use(xcode, minutes: 40)
                expect(desk.f.engine.state == .idle, "\(route) holds while the same work goes on", &problems)
                desk.use(mail, minutes: 9)
                desk.use(xcode, minutes: 8)
                expect(desk.f.engine.state == .idle, "\(route) holds after nine minutes elsewhere", &problems)
                desk.use(mail, minutes: 10)
                let returned = desk.f.clock.value
                desk.use(xcode, minutes: 5)
                expect(desk.f.engine.state == .running && desk.began == returned,
                       "\(route): ten minutes elsewhere are moving on, got \(desk.f.engine.state) from \(minute(desk.began))",
                       &problems)
            }
            // Stop with nothing running asks for nothing.
            guard let idle = Desk() else { return problems + ["could not create isolated preferences"] }
            defer { idle.f.close() }
            idle.f.store.stop()
            expect(idle.f.persistence.automaticStartsHeldSince == nil, "Stop with no session holds nothing", &problems)
            return problems
        }
    }

    private static func stopHoldsRules() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = BreakStoreChecks.make(rules: true) else { return ["could not create isolated preferences"] }
            defer { f.close() }
            f.clock.advance(300)
            expect(f.store.applyAutomaticActivity(f.autoAction()) != nil, "the rule starts a session", &problems)
            f.clock.advance(600)
            f.store.stop()
            f.clock.advance(200)
            expect(f.store.applyAutomaticActivity(f.autoAction(generation: 2)) == nil && f.engine.state == .idle,
                   "and none after Stop", &problems)
            f.clock.advance(400)
            expect(!f.store.automaticStartsHeld(at: f.clock.value, usage: AppUsageSnapshot(archive: f.usage)),
                   "ten quiet minutes end the hold", &problems)
            expect(f.store.applyAutomaticActivity(f.autoAction(generation: 3)) != nil && f.engine.state == .running,
                   "and the rule works again", &problems)
            return problems
        }
    }

    private static func holdSurvives() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = BreakStoreChecks.make(prepare: BreakStoreChecks.autoRunning) else {
                return ["could not create isolated preferences"]
            }
            defer { f.close() }
            f.store.stop()
            let since = f.clock.value
            let relaunched = MemoryDefaults.suite(named: f.suite).map { PersistenceStore(defaults: $0) }
            expect(relaunched?.automaticStartsHeldSince == since, "a relaunch still finds the hold", &problems)

            // A clock set back an hour must not make the hold an hour longer.
            f.clock.advance(-3_600)
            let nothing = AppUsageSnapshot(archive: f.usage)
            expect(f.store.automaticStartsHeld(at: f.clock.value, usage: nothing), "the hold stands", &problems)
            f.clock.advance(FocusConstants.automaticStartHold)
            expect(!f.store.automaticStartsHeld(at: f.clock.value, usage: nothing),
                   "and ends ten minutes later by the new clock", &problems)
            expect(f.persistence.automaticStartsHeldSince == nil, "for good", &problems)
            return problems
        }
    }

    private static func deletedRuleEndsSession() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = BreakStoreChecks.make(rules: true) else { return ["could not create isolated preferences"] }
            defer { f.close() }
            f.clock.advance(300)
            guard f.store.applyAutomaticActivity(f.autoAction()) != nil else { return ["the rule started nothing"] }
            f.clock.advance(600)
            f.persistence.activityRules = ActivityRuleChecks.rules.map {
                var rule = $0
                rule.isEnabled = false
                return rule
            }
            expect(f.store.endSessionOfDeletedRule() == nil && f.engine.state == .running,
                   "a rule turned off leaves its session alone", &problems)
            f.persistence.activityRules = ActivityRuleChecks.rules.filter { $0.id != ActivityRuleChecks.codingID }
            expect(f.store.endSessionOfDeletedRule() == "Coding" && f.engine.state == .idle,
                   "a deleted one takes it along, got \(f.engine.state)", &problems)
            expect(f.engine.archive.records.last?.workSeconds == 720, "and the time is kept, got "
                   + "\(f.engine.archive.records.map(\.workSeconds))", &problems)

            guard let g = BreakStoreChecks.make(rules: true, prepare: BreakStoreChecks.running) else {
                return problems + ["could not create isolated preferences"]
            }
            defer { g.close() }
            g.persistence.activityRules = []
            expect(g.store.endSessionOfDeletedRule() == nil && g.engine.state == .running,
                   "a session the person started is never touched", &problems)
            return problems
        }
    }

    // MARK: - Breaks

    private static func lightInputEndsBreak() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = BreakStoreChecks.make(prepare: BreakStoreChecks.running) else {
                return ["could not create isolated preferences"]
            }
            defer { f.close() }
            f.store.startBreak(length: 300)
            f.clock.advance(400)
            let began = f.clock.value
            // One scroll every twenty seconds: reading.
            for second in 0...300 {
                f.idle.value = second % 20 == 0 ? 0 : 600
                f.store.runTick()
                if second == 290 { expect(f.store.isOnBreak, "not before five minutes", &problems) }
                f.clock.advance(1)
            }
            expect(!f.store.isOnBreak && f.breaks.first?.end == began,
                   "reading ends the break where it began, got \(minute(f.breaks.first?.end))", &problems)

            var rare = SustainedActivity()
            let touched = (0..<20).contains { rare.record(activeAt: at(Double($0) * 2)) != nil }
            expect(!touched, "a touch every two minutes ends nothing", &problems)
            return problems
        }
    }

    private static func largeCardsAreSpaced() -> [String] {
        var problems: [String] = []
        let work = [AppUsageSession(bundleID: "com.a", appName: "Alpha", start: at(0), end: at(100))]
        func shown(at minutes: Double, after tier: BreakTier, at said: Double) -> BreakTier? {
            BreakReminder.evaluate([AppUsageSession(bundleID: "com.a", appName: "Alpha", start: at(0), end: at(minutes))],
                                   now: at(minutes), last: BreakNotice(tier: tier, at: at(said))).prompt?.tier
        }
        expect(BreakReminder.evaluate(work, now: at(100), last: nil).due == .ultradian, "the guard is due", &problems)
        expect(shown(at: 91, after: .cognitive, at: 85) == nil, "not six minutes after the main card", &problems)
        expect(shown(at: 100, after: .cognitive, at: 85) == .ultradian, "but fifteen minutes after it", &problems)
        expect(shown(at: 91, after: .micro, at: 88) == .ultradian, "and Eyes never holds it back", &problems)
        return problems
    }

    /// A day at the Mac under Steady, less its `gaps` (minutes from the start).
    /// Returns the reminders shown, the breaks taken, each of which ends with
    /// one card more, and the eye cards in a block that began with a break.
    private static func day(takingBreaks: Bool, lasting minutes: Double = 480,
                            gaps: [(start: Double, length: Double)] = [])
        -> (reminders: Int, breaks: Int, eyesAfterRest: Int) {
        var done: [AppUsageSession] = []
        var clock = BreakClock(), last: BreakNotice?
        var blockStart = 0.0, now = 0.0, rested = false
        var reminders = 0, breaks = 0, eyesAfterRest = 0
        while now < minutes {
            now += 0.5
            if let gap = gaps.first(where: { $0.start < now && now <= $0.start + $0.length }) {
                if blockStart < gap.start {
                    done.append(AppUsageSession(bundleID: "com.a", appName: "Alpha",
                                                start: at(blockStart), end: at(gap.start)))
                }
                now = gap.start + gap.length
                blockStart = now
                // As long as Steady's break, it begins a block of its own.
                if gap.length >= 5 { rested = false }
                continue
            }
            let open = AppUsageSession(bundleID: "com.a", appName: "Alpha", start: at(blockStart), end: at(now))
            let answer = BreakReminder.evaluate(done + [open], now: at(now), last: last, clock: clock)
            clock = answer.clock
            guard let prompt = answer.prompt else { continue }
            reminders += 1
            last = BreakNotice(tier: prompt.tier, at: at(now), work: prompt.threshold)
            if prompt.tier == .micro {
                if rested { eyesAfterRest += 1 }
                continue
            }
            guard takingBreaks else { continue }
            done.append(open)
            now += answer.breakLength / 60
            clock.credit(at: at(now))
            blockStart = now
            rested = true
            breaks += 1
        }
        return (reminders, breaks, eyesAfterRest)
    }

    private static func takingBreaksDoesNotDouble() -> [String] {
        var problems: [String] = []
        func compare(_ label: String, lasting minutes: Double, gaps: [(start: Double, length: Double)]) {
            let ignored = day(takingBreaks: false, lasting: minutes, gaps: gaps)
            let taken = day(takingBreaks: true, lasting: minutes, gaps: gaps)
            expect(taken.breaks >= 5, "\(label) has its breaks, got \(taken.breaks)", &problems)
            expect(taken.eyesAfterRest == 0, "\(label): Eyes is quiet after a break, got \(taken.eyesAfterRest)",
                   &problems)
            expect(taken.reminders <= ignored.reminders + 2,
                   "\(label): taking every break brings \(taken.reminders) reminders, ignoring them \(ignored.reminders)",
                   &problems)
            // The card that ends each break counts as well. On a day nobody
            // leaves the Mac it cannot be held to this: whoever ignores a
            // reminder there is asked again only every ninety minutes.
            guard !gaps.isEmpty else { return }
            expect(taken.reminders + taken.breaks < ignored.reminders * 2,
                   "\(label): \(taken.reminders + taken.breaks) cards in all, against \(ignored.reminders)", &problems)
        }
        // The day 13-04 was found on: eight and a half hours with four gaps, laid out three ways.
        for starts in [[90.0, 180, 310, 410], [110, 170, 330, 390], [60, 180, 310, 430]] {
            compare("gaps at \(starts)", lasting: 510,
                    gaps: zip(starts, [8.0, 45, 4, 35]).map { (start: $0.0, length: $0.1) })
        }
        compare("an unbroken day", lasting: 480, gaps: [])
        return problems
    }

    // MARK: - Calls

    private static func callsAreRecognised() -> [String] {
        var problems: [String] = []
        func call(_ capturing: [String]?, microphone: Bool = false, camera: Bool = false,
                  watched: Set<String> = []) -> Bool {
            CallDetector.isCall(capturing: capturing, microphoneRunning: { microphone },
                                cameraRunning: { camera }, watchedApps: { watched })
        }
        expect(!call([]) && !call(nil), "nothing in use is no call", &problems)
        expect(call(["us.zoom.xos"]) && call(["com.google.Chrome.helper"]) && call([""]),
               "an app holding the microphone is, even one without a name", &problems)
        expect(!call(["com.apple.SpeechRecognitionCore.speechrecognitiond", "com.apple.assistantd"]),
               "dictation and Siri are not", &problems)
        expect(!call([], microphone: true), "which app it is decides, where the system says", &problems)
        expect(call(nil, microphone: true), "a running microphone does where it cannot", &problems)
        expect(call([], camera: true), "a camera is a call", &problems)
        expect(call([], watched: ["com.tinyspeck.slackmacgap"]),
               "so is a calling app that keeps the display awake", &problems)
        expect(!call([], watched: ["com.netflix.Netflix"]), "a film is not", &problems)
        return problems
    }

    private static func reminderWaitsForCall() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = BreakStoreChecks.make() else { return ["could not create isolated preferences"] }
            defer { f.close() }
            f.work(-55, 0)
            var inCall = true, shown = 0
            f.store.readCall = { inCall }
            f.store.onBreakDue = { [weak store = f.store] _ in
                guard let store, AppCoordinator.breakReminderReachesScreen(
                    store: store, screenLocked: false, displayAsleep: false, machineSleeping: false) else { return false }
                shown += 1
                return true
            }
            f.store.refresh()
            expect(shown == 0 && f.store.isBreakDue && f.store.pendingBreakPrompt == nil,
                   "the card waits, got \(shown)", &problems)
            expect(f.store.breakLabel == "Break due after your call", "and the menu bar says why, got "
                   + f.store.breakLabel, &problems)
            inCall = false
            f.clock.advance(10)
            f.store.refresh()
            expect(shown == 1 && f.store.breakLabel == "Break due",
                   "it comes once the call is over, got \(shown), \(f.store.breakLabel)", &problems)
            return problems
        }
    }

    private static func answersOutliveTheCard() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for action in [BreakHUDAction.later, .skip] {
                guard let f = BreakStoreChecks.make() else { return ["could not create isolated preferences"] }
                defer { f.close() }
                f.work(-55, 0)
                var dismissed = 0
                f.store.onBreakDue = { _ in true }
                f.store.onBreakPromptAnswered = { dismissed += 1 }
                expect(!BreakHUDCopy.offers(action, for: f.store.pendingBreakPrompt), "nothing to answer yet", &problems)
                f.store.refresh()
                guard let prompt = f.store.pendingBreakPrompt else { return problems + ["no reminder is pending"] }
                // Its card has gone by now; the answers have not.
                f.store.breakPromptUnanswered(prompt)
                expect(BreakHUDCopy.offers(action, for: SessionCommandState.Snapshot(f.store).pendingBreak),
                       "\(action) is offered after the card has gone", &problems)
                if action == .later { f.store.laterBreak(prompt) } else { f.store.skipBreak(prompt) }
                expect(f.store.pendingBreakPrompt == nil && dismissed == 1,
                       "\(action) answers it once, got \(dismissed)", &problems)
            }
            let keys = AppShortcutAction.allCases.map(\.defaultShortcut)
            expect(Set(keys.map(\.glyphs)).count == keys.count, "every default shortcut is its own", &problems)
            return problems
        }
    }

    // MARK: - Words

    private static func changesAreAnnounced() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = BreakStoreChecks.make(prepare: BreakStoreChecks.autoRunning) else {
                return ["could not create isolated preferences"]
            }
            defer { f.close() }
            var said: [String] = []
            f.store.onAnnounce = { said.append($0) }
            f.store.pauseAutomatically(AutomaticPause(cutoff: f.clock.value.addingTimeInterval(-60),
                                                       deadline: f.clock.value.addingTimeInterval(600)))
            f.clock.advance(60)
            f.store.resumeAutomatically()
            f.clock.advance(60)
            f.store.stopAutomatically(endingAt: f.clock.value)
            expect(said == ["Session paused. You left your work apps.", "Session resumed.", "Session ended."],
                   "each automatic change is said once, got \(said)", &problems)

            guard let g = BreakStoreChecks.make() else { return problems + ["could not create isolated preferences"] }
            defer { g.close() }
            g.idle.value = 0
            g.persistence.pomodoroAutoStartBreak = true
            g.store.refresh()
            var spoken: [String] = []
            g.store.onAnnounce = { spoken.append($0) }
            g.store.start()
            guard g.store.startPomodoro(presetOverride: .classic) else { return problems + ["Pomodoro did not start"] }
            g.clock.advance(25 * 60)
            g.store.runTick()
            expect(g.store.isOnBreak && spoken == ["Pomodoro complete. Your break has started."],
                   "a break that starts by itself is said, got \(spoken), on a break: \(g.store.isOnBreak)", &problems)
            return problems
        }
    }

    private static func rewardTitlesAreFacts() -> [String] {
        var problems: [String] = []
        func reward(media: (appName: String, seconds: TimeInterval)? = nil, music: TimeInterval? = nil) -> Reward? {
            RewardEngine(log: [:], now: { SelfTest.base }).next(for: RewardContext(
                focusedToday: 0, sameWeekdayLastWeek: nil, streak: 0, bestStreak: 0,
                goal: GoalProgress(goal: 14_400, achieved: 0, typical: nil),
                endedMedia: media, musicPairing: music))
        }
        let media = reward(media: ("Music", 1_500)), music = reward(music: FocusConstants.musicPairingDwell)
        expect(media?.title == "\(DurationText.compact(1_500)) in Music", "got \(media?.title ?? "none")", &problems)
        expect(music?.title == "Focus with music", "got \(music?.title ?? "none")", &problems)
        return problems
    }

    private static func handOffIsNamed() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.store(for: .running, accurateUsage: true)
            defer { FixtureFactory.cleanUp() }
            func liveStatus() -> String? {
                let projection = store.storyDayProjection(on: store.now())
                for case .session(let session) in projection.sessions where session.isRunning {
                    return DayStorySessionPresentation.make(session: session, isCurrentStoryDay: true,
                                                            store: store).liveStatus
                }
                return nil
            }
            expect(!FocusHero.liveSubtitle(store: store).contains("Handed off")
                   && liveStatus() == "Running now", "nothing says so before", &problems)
            store.engine.store.offersHandOff = true
            store.handOffToAgent()
            let subtitle = FocusHero.liveSubtitle(store: store)
            expect(subtitle.hasPrefix("Handed off · "), "the title bar names it, got \(subtitle)", &problems)
            expect(liveStatus() == "Handed off", "and the running card, got \(liveStatus() ?? "none")", &problems)
            expect(SessionCommandState.Snapshot(store).isHandedOff, "and the Session menu knows", &problems)
            return problems
        }
    }

    private static func productivityIsNotFocus() -> [String] {
        var problems: [String] = []
        expect(PurposeMap.categoryFallback("public.app-category.productivity") == .utility,
               "a productivity label says nothing about focus", &problems)
        for app in ["com.microsoft.Word", "com.apple.iWork.Pages", "md.obsidian", "com.sublimetext.4"] {
            expect(PurposeMap.purpose(for: app, activity: .active).isFocused, "\(app) is still work", &problems)
        }
        for app in ["com.apple.mail", "com.microsoft.Outlook", "com.apple.iCal"] {
            expect(!PurposeMap.purpose(for: app, activity: .active).isFocused, "\(app) is not focus", &problems)
        }
        return problems
    }

    private static func helpStatesTheHold() -> [String] {
        var problems: [String] = []
        let help = SettingsHelpText.automatic.first { $0.name.hasPrefix("Guess sessions from") }?.text ?? ""
        expect(help.lowercased().contains(AutomaticStartHold.rule.lowercased()),
               "Settings says what Stop and Undo ask for, got \(help)", &problems)
        expect(AutomaticStartHold.rule.contains("\(Int(FocusConstants.automaticStartHold / 60)) minutes"),
               "in the length the app keeps to", &problems)
        return problems
    }
}
