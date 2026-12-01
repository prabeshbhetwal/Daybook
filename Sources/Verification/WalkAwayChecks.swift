import Foundation

/// Walking away from an unlocked Mac with an AI app in front and a keep-awake
/// app holding the screen on. Neither is a person: both stay exactly so after
/// the person has gone. Counting them held an hour of absence as work until
/// the long-away cap, then asked about only the minutes after it.
enum WalkAwayChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Walking away is an absence from the last input, whatever is in front or still working", walkAwayIsAnAbsence),
        ("Passive background traffic without agent hooks stops at 15m and backdates away to last input",
         passiveTrafficCapsAndBackdates),
        ("Auto-sleep and auto-lock backdate away to last input while manual lock and films keep now",
         systemAwayBackdatesUnattendedQuiet),
        ("Explicit hooked agent work before an absence is disclosed in the away continuation note",
         continuationNoteDisclosesAgentActivity),
        ("A film watched past the long-away cap does not end the session when it stops", filmPastCapKeepsSession),
        ("A pause that began when a film ended keeps its start after a relaunch", restoredPauseKeepsItsStart),
    ]

    /// After a relaunch the sampler is new and sends the raw quiet since the
    /// last key, from before the film. The pause began when the film ended,
    /// and the credited time before it must stay.
    private static func restoredPauseKeepsItsStart() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        engine.store.idlePauseThreshold = 300
        engine.store.longAwayCap = 3_600
        engine.start(workType: .deepWork, intent: "Lecture")
        clock.advance(5 * 60)
        engine.transition(on: .idleObserved(seconds: 0))           // the last key, then a four-hour film
        clock.advance(4 * 3_600 + 10 * 60)
        engine.transition(on: .idleObserved(seconds: 300))         // the film ended five minutes ago
        let filmEnded = clock.value.addingTimeInterval(-300)
        clock.advance(60)                                           // relaunched: the raw quiet since the key
        engine.transition(on: .idleObserved(seconds: clock.value.timeIntervalSince(SelfTest.base) - 5 * 60))
        let record = engine.archive.records.first
        SelfTest.expectClose(record?.workSeconds ?? -1, filmEnded.timeIntervalSince(SelfTest.base),
                             "the session keeps its time up to the film's end", &problems)
        SelfTest.expectClose(record?.end.timeIntervalSince(filmEnded) ?? -1, 0,
                             "the session ends where the film ended, not at the key before it", &problems)
        return problems
    }

    private static func filmPastCapKeepsSession() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let r = ActivityEvidenceStoreChecks.rig(sessionAge: 900, countsInput: true) else {
                return ["could not create isolated preferences"]
            }
            defer { r.close() }
            r.persistence.idlePauseThreshold = 300
            r.persistence.longAwayCap = 3_600
            r.persistence.noticesAppsAtWork = false
            let playing = BreakStoreChecks.Box(true)
            r.store.readWatching = {
                .init(watching: playing.value, keptAwake: false, watchedApps: playing.value ? ["com.example.player"] : [])
            }
            let left = r.clock.value
            r.store.runTick()
            for seconds in [600.0, 3_600, 5_400, 5_430] {
                playing.value = seconds <= 5_400
                r.idle.value = seconds
                r.clock.value = left.addingTimeInterval(seconds)
                r.store.runTick()
            }
            // The film itself is kept as a watching rest; no session was ended.
            let ended = r.engine.archive.records.filter { $0.breakOrigin != .watching }
            expect(ended.isEmpty, "the film's end is presence, not an absence past the cap, got \(ended.count) records",
                   &problems)
            expect(r.engine.state == .running, "the session carries on after the film, got \(r.engine.state)", &problems)
            return problems
        }
    }

    private static func walkAwayIsAnAbsence() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            // (label, minutes away, last agent ping and autoplay start, in
            // seconds after leaving). 88 minutes passes the cap; 20 is asked about.
            let cases: [(String, Int, TimeInterval?, TimeInterval?)] = [
                ("AI app in front, keep-awake on, 88m", 88, nil, nil),
                ("AI app in front, keep-awake on, 20m", 20, nil, nil),
                ("agent pinging until the cap, 88m", 88, 3_590, nil),
                ("agent stopping at 40m, 88m", 88, 2_400, nil),
                ("agent stopping at 40m, then autoplay during the pause, 88m", 88, 2_400, 3_590),
            ]
            for (label, minutes, lastPing, autoplayFrom) in cases {
                guard let r = ActivityEvidenceStoreChecks.rig(sessionAge: 900, countsInput: true) else {
                    return ["could not create isolated preferences"]
                }
                defer { r.close() }
                // The retired opt-ins, on as they were on the Mac that found this.
                MemoryDefaults.suite(named: r.suite)?.set(true, forKey: "fc.countsAgentAppInFront")
                MemoryDefaults.suite(named: r.suite)?.set(true, forKey: "fc.countsKeepAwake")
                r.persistence.idlePauseThreshold = 300
                r.persistence.breakThreshold = 300
                r.persistence.longAwayCap = 3_600
                r.persistence.noticesAppsAtWork = false
                let autoplay = BreakStoreChecks.Box(false)
                r.store.readWatching = {
                    .init(watching: autoplay.value, keptAwake: true,
                          watchedApps: autoplay.value ? ["com.example.player"] : [])
                }
                r.activate("com.anthropic.claudefordesktop")

                let left = r.clock.value
                r.store.runTick()
                for seconds in [60.0, 600, 1_800, 2_400, 2_700, 3_590, 3_600, 4_200] where seconds < Double(minutes * 60) {
                    r.idle.value = seconds
                    r.clock.value = left.addingTimeInterval(seconds)
                    if let lastPing, seconds <= lastPing { r.store.lastAgentPing = r.clock.value }
                    autoplay.value = autoplayFrom.map { seconds >= $0 } ?? false
                    r.store.runTick()
                    if let record = r.engine.archive.records.first {
                        // Once the session has ended at the cap, its record is what counts.
                        SelfTest.expectClose(record.workSeconds, 900,
                                             "\(label): at \(Int(seconds))s the session has ended with its work", &problems)
                        expect(r.engine.state != .running, "\(label): nothing runs on after the cap, got \(r.engine.state)",
                               &problems)
                    } else if seconds > 3_600 {
                        problems.append("\(label): at \(Int(seconds))s the session should have ended at the cap")
                    } else if lastPing == nil, seconds >= 600 {
                        SelfTest.expectClose(r.engine.elapsed, 900,
                                             "\(label): at \(Int(seconds))s away nothing more counts", &problems)
                    }
                }
                r.clock.value = left.addingTimeInterval(Double(minutes * 60))
                r.idle.value = 0
                r.keys.value += 1
                r.store.runTick()
                if minutes == 88 {
                    // Past the cap the session ends where the person left.
                    let record = r.engine.archive.records.first
                    SelfTest.expectClose(record?.workSeconds ?? -1, 900,
                                         "\(label): only the work before leaving is kept", &problems)
                    SelfTest.expectClose(record?.end.timeIntervalSince(left) ?? -1, 0,
                                         "\(label): the session ends at the last input", &problems)
                } else {
                    let range = r.engine.pendingAwayRange
                    expect(range?.start == left && range?.end == r.clock.value,
                           "\(label): the question covers the last input to the return, got \(String(describing: range))",
                           &problems)
                    SelfTest.expectClose(r.engine.elapsed, 900, "\(label): the absence is out until answered", &problems)
                }
            }
            return problems
        }
    }

    private static func passiveTrafficCapsAndBackdates() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            // Reproduces leaving at 11:44 after 20m of work while passive
            // background network/CPU traffic continues until 12:23 and the user
            // returns at 1:00 (76m away, well below the 4h long-away cap).
            guard let r = ActivityEvidenceStoreChecks.rig(sessionAge: 20 * 60, countsInput: true) else {
                return ["could not create isolated preferences"]
            }
            defer { r.close() }
            r.persistence.idlePauseThreshold = 600
            r.persistence.breakThreshold = 600
            r.persistence.longAwayCap = 4 * 3_600
            r.persistence.noticesAppsAtWork = true
            r.activate("com.anthropic.claudefordesktop")

            let left = r.clock.value
            r.store.runTick()

            // Feed passive WorkTraffic readings every 20s (no explicit lastAgentPing!)
            // up to 39m after leaving.
            var bytesSent: UInt64 = 0
            r.store.readWorkTraffic = { done in
                bytesSent += 120 * 1_024
                let reading = WorkTrafficReader.Reading(
                    sent: [101: bytesSent], cpu: [:],
                    apps: [101: "com.anthropic.claudefordesktop"])
                MainActor.assumeIsolated { done(reading) }
            }
            for step in 1...(40 * 3) {
                let seconds = TimeInterval(step * 20)
                r.idle.value = seconds
                r.clock.value = left.addingTimeInterval(seconds)
                r.store.runTick()
            }
            // Past 15m of zero input with only passive traffic, the session must
            // already be paused backdated to `left`, not still ticking to 59m.
            expect(r.engine.state == .paused(reason: .idle),
                   "passive traffic alone must yield to an idle pause past 15m, got \(r.engine.state)", &problems)
            SelfTest.expectClose(r.engine.elapsed, 20 * 60,
                                 "passive traffic past 15m must not inflate focus from 20m to 59m", &problems)

            // Return at 76m: away card covers the full absence from `left`.
            r.clock.value = left.addingTimeInterval(76 * 60)
            r.idle.value = 0
            r.keys.value += 1
            r.store.runTick()
            let range = r.engine.pendingAwayRange
            expect(range?.start == left && range?.end == r.clock.value,
                   "away range should run from last input to return, got \(String(describing: range))", &problems)
            SelfTest.expectClose(r.engine.elapsed, 20 * 60,
                                 "worked total should remain 20m until the user answers", &problems)
            return problems
        }
    }

    private static func systemAwayBackdatesUnattendedQuiet() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // Case 1: User walks away for 8m (< 10m idle threshold) and macOS
            // auto-sleeps with no new input -> away starts at last input.
            guard let autoRig = ActivityEvidenceStoreChecks.rig(sessionAge: 20 * 60, countsInput: true) else {
                return ["could not create isolated preferences"]
            }
            defer { autoRig.close() }
            autoRig.persistence.idlePauseThreshold = 600
            autoRig.persistence.breakThreshold = 600
            let left = autoRig.clock.value
            autoRig.store.runTick()
            autoRig.idle.value = 8 * 60
            autoRig.clock.value = left.addingTimeInterval(8 * 60)
            autoRig.store.runTick()
            autoRig.store.beginSystemAway(trigger: .systemSleep)
            autoRig.clock.value = left.addingTimeInterval(45 * 60)
            autoRig.engine.transition(on: .awayEnded)
            let autoRange = autoRig.engine.pendingAwayRange
            expect(autoRange?.start == left,
                   "auto-sleep after 8m quiet should backdate away start to last input, got \(String(describing: autoRange))",
                   &problems)
            SelfTest.expectClose(autoRig.engine.elapsed, 20 * 60,
                                 "pre-sleep 8m quiet must not be counted as focus", &problems)

            // Case 2: Manual lock (input counter moved right as Cmd+Ctrl+Q pressed)
            // stamps the lock moment, never backdating earlier quiet reading.
            guard let manualRig = ActivityEvidenceStoreChecks.rig(sessionAge: 20 * 60, countsInput: true) else {
                return ["could not create isolated preferences"]
            }
            defer { manualRig.close() }
            manualRig.persistence.idlePauseThreshold = 600
            manualRig.persistence.breakThreshold = 600
            let readStart = manualRig.clock.value
            manualRig.store.runTick()
            manualRig.idle.value = 5 * 60
            manualRig.clock.value = readStart.addingTimeInterval(5 * 60)
            manualRig.store.runTick()
            let lockedAt = manualRig.clock.value
            manualRig.keys.value += 1 // Cmd+Ctrl+Q
            manualRig.store.beginSystemAway(trigger: .screenLock)
            manualRig.clock.value = lockedAt.addingTimeInterval(30 * 60)
            manualRig.engine.transition(on: .awayEnded)
            let manualRange = manualRig.engine.pendingAwayRange
            expect(manualRange?.start == lockedAt,
                   "manual lock with fresh input should start away at lock time, got \(String(describing: manualRange))",
                   &problems)

            // Case 3: Film playing when lid closes keeps the film and starts away at sleep.
            guard let filmRig = ActivityEvidenceStoreChecks.rig(sessionAge: 20 * 60, countsInput: true) else {
                return ["could not create isolated preferences"]
            }
            defer { filmRig.close() }
            filmRig.persistence.idlePauseThreshold = 600
            filmRig.persistence.breakThreshold = 600
            filmRig.store.readWatching = { .init(watching: true, keptAwake: false, watchedApps: ["com.example.player"]) }
            let filmStart = filmRig.clock.value
            filmRig.store.runTick()
            filmRig.idle.value = 5 * 60
            filmRig.clock.value = filmStart.addingTimeInterval(5 * 60)
            filmRig.store.runTick()
            let sleptAt = filmRig.clock.value
            filmRig.store.beginSystemAway(trigger: .systemSleep)
            filmRig.clock.value = sleptAt.addingTimeInterval(30 * 60)
            filmRig.engine.transition(on: .awayEnded)
            let filmRange = filmRig.engine.pendingAwayRange
            expect(filmRange?.start == sleptAt,
                   "sleep during watched film should start away at sleep, got \(String(describing: filmRange))",
                   &problems)

            return problems
        }
    }

    private static func continuationNoteDisclosesAgentActivity() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let r = ActivityEvidenceStoreChecks.rig(sessionAge: 20 * 60, countsInput: true) else {
                return ["could not create isolated preferences"]
            }
            defer { r.close() }
            r.persistence.idlePauseThreshold = 600
            r.persistence.breakThreshold = 600
            r.persistence.longAwayCap = 4 * 3_600
            r.activate("com.anthropic.claudefordesktop")

            let left = r.clock.value
            r.store.runTick()
            // Explicit hook pings keep the agent running for 25m (10m..25m is 15m in Agent lane).
            for minute in 1...25 {
                let seconds = TimeInterval(minute * 60)
                r.idle.value = seconds
                r.clock.value = left.addingTimeInterval(seconds)
                r.store.lastAgentPing = r.clock.value
                r.store.runTick()
            }
            // Agent stops at 25m; user stays away until 65m (40m away since 25m).
            for minute in 26...64 {
                let seconds = TimeInterval(minute * 60)
                r.idle.value = seconds
                r.clock.value = left.addingTimeInterval(seconds)
                r.store.runTick()
            }
            r.clock.value = left.addingTimeInterval(65 * 60)
            r.idle.value = 0
            r.keys.value += 1
            r.store.runTick()
            r.store.refresh()

            let note = r.store.continuationNote ?? ""
            expect(note.contains("agent activity before"),
                   "continuationNote should transparently disclose agent time before the away gap, got: \(note)",
                   &problems)
            return problems
        }
    }
}
