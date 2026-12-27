import Foundation

/// Regression checks for the Ponytail audit & optimization pass (2026-11-29):
/// Agent Hand-Off edge cases, multi-year single-pass projections & caches,
/// transient file-read I/O safety, and storage/write-order hardening.
enum PonytailAuditChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Hand-off unattended limit stays paused when idleObserved arrives on the same tick",
         handOffLimitStaysPaused),
        ("Time spent in the agent's own app never bleeds into alongside shared time",
         agentAppDoesNotBleedIntoAlongside),
        ("Hand-off restore respects awayAtLaunch, short gaps, immediate relaunch app, and pauseFloor",
         handOffRestoreAndFloor),
        ("Hand-off lifecycle guards dwell, breaks, delayed ticks, stop, and FocusedActiveTime union",
         handOffLifecycleAndUnion),
        ("Single-pass insightRangeFacts matches insightReading and BeatArchive caches dayNames",
         insightRangeFactsAndBeatCache),
        ("Transient file-read I/O errors stay read-only without moving intact files aside",
         transientIOStaysReadOnly),
        ("Storage caches, observationOwners index, MachineEventLog fast path, and read-only logs hold",
         storageSafetyAndIndexes),
    ]

    private static let editor = "com.microsoft.VSCode"
    private static let browser = "com.google.Chrome"

    // MARK: - 1. Hand-off unattended limit stays paused

    private static func handOffLimitStaysPaused() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        engine.store.offersHandOff = true
        engine.store.idlePauseThreshold = FocusConstants.never
        engine.store.agentUnattendedLimit = 30 * 60
        engine.start(workType: .deepWork, intent: "Hand off cap")
        clock.advance(60)
        engine.handOff(app: editor)
        let since = clock.value

        // Reach the unattended limit and receive an idleObserved sample on the same tick
        // (both with idlePauseThreshold = Never and with a small quiet above awayDebounce).
        clock.advance(30 * 60)
        engine.observeHandOff(lastInput: since)
        expect(engine.state == .paused(reason: .idle),
               "hitting unattended limit should pause as idle, got \(engine.state)", &problems)
        engine.transition(on: .idleObserved(seconds: 60))
        expect(engine.state == .paused(reason: .idle),
               "a 60s idleObserved sample must not unpause the idle pause, got \(engine.state)", &problems)
        engine.transition(on: .idleObserved(seconds: 30 * 60))
        expect(engine.state == .paused(reason: .idle),
               "an idleObserved under Never threshold must not unpause, got \(engine.state)", &problems)
        // Genuine input (< awayDebounce) lifts it cleanly.
        engine.transition(on: .idleObserved(seconds: 1))
        expect(engine.state != .paused(reason: .idle),
               "real input under awayDebounce should lift the idle pause, got \(engine.state)", &problems)
        return problems
    }

    // MARK: - 2. Agent's own app never bleeds into alongside

    private static func agentAppDoesNotBleedIntoAlongside() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            engine.store.agentQuietPolicy = .countAsWork
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            engine.transition(on: .appActivated(bundleID: editor, name: "VS Code"))
            engine.start(workType: .deepWork, intent: "Code")
            clock.advance(10)

            // Switch to Chrome; agent pings while in Chrome -> opens alongside span at T+20.
            engine.transition(on: .appActivated(bundleID: browser, name: "Chrome"))
            clock.advance(10)
            store.lastAgentPing = clock.value
            store.noteAgentAlongside(now: clock.value, lastInput: clock.value)
            let firstSpanEnd = clock.value

            // Switch back into VS Code (agent's own app) for 4 minutes; hook pings inside VS Code.
            clock.advance(10)
            engine.transition(on: .appActivated(bundleID: editor, name: "VS Code"))
            clock.advance(230)
            store.lastAgentPing = clock.value
            store.noteAgentAlongside(now: clock.value, lastInput: clock.value)

            // Glance at Chrome for 2s with no new ping, then get a fresh ping 10s later.
            clock.advance(2)
            engine.transition(on: .appActivated(bundleID: browser, name: "Chrome"))
            store.noteAgentAlongside(now: clock.value, lastInput: clock.value)
            clock.advance(10)
            store.lastAgentPing = clock.value
            store.noteAgentAlongside(now: clock.value, lastInput: clock.value)

            let spans = engine.runningAgentSpans ?? []
            let together = AgentLane.together(spans)
            expect(together == 0,
                   "4 minutes inside the agent's own app must not be bridged as alongside time, got \(together)s (\(spans))",
                   &problems)
            if let first = spans.first {
                expect(first.end == firstSpanEnd,
                       "earlier alongside span should not extend across work in agent app", &problems)
            }
            return problems
        }
    }

    // MARK: - 3. Hand-off restore & pauseFloor

    private static func handOffRestoreAndFloor() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        engine.store.offersHandOff = true
        engine.store.agentUnattendedLimit = 30 * 60
        engine.start(workType: .deepWork, intent: "Restore")
        clock.advance(60)
        engine.handOff(app: editor)
        let immediateSnapshot = engine.snapshot()

        // (a) Immediate relaunch preserves declared `app` even when start == end == savedAt.
        clock.advance(30)
        let immediate = SelfTest.makeEngine(clock)
        immediate.store.offersHandOff = true
        immediate.store.agentUnattendedLimit = 30 * 60
        immediate.store.breakThreshold = 20 // shorter than the 30s restart gap
        immediate.restore(from: immediateSnapshot)
        expect(immediate.isHandedOff,
               "immediate relaunch within presence window should stay handed off", &problems)
        expect(immediate.state == .running,
               "short restart gap during hand-off should bank pause instead of awaiting decision, got \(immediate.state)",
               &problems)
        let restoredApp = immediate.snapshot().agentSpans?.last(where: \.isDeclared)?.app
        expect(restoredApp == editor,
               "immediate relaunch should preserve declared app \(editor), got \(String(describing: restoredApp))",
               &problems)

        // (b) Relaunching behind lock (`awayAtLaunch: true`) closes hand-off and leaves away resolvable.
        let locked = SelfTest.makeEngine(clock)
        locked.store.offersHandOff = true
        locked.store.agentUnattendedLimit = 30 * 60
        locked.restore(from: immediateSnapshot, awayAtLaunch: true)
        expect(!locked.isHandedOff,
               "awayAtLaunch: true must not keep hand-off running behind lock", &problems)
        clock.advance(60)
        locked.transition(on: .idleObserved(seconds: 1))
        expect(locked.awayInterval == nil,
               "input after awayAtLaunch restore should resolve awayInterval", &problems)

        // (c) `longAwayCap` clamp respects `pauseFloor` (declared hand-off end).
        let capClock = TestClock(SelfTest.base)
        let capEngine = SelfTest.makeEngine(capClock)
        capEngine.store.offersHandOff = true
        capEngine.store.idlePauseThreshold = FocusConstants.never
        capEngine.store.longAwayCap = 10 * 60
        capEngine.store.agentUnattendedLimit = 30 * 60
        capEngine.start(workType: .deepWork, intent: "Floor")
        capClock.advance(60)
        capEngine.handOff(app: editor)
        capClock.advance(20 * 60)
        capEngine.takeBackFromAgent()
        let closedAt = capClock.value
        capClock.advance(12 * 60)
        // Simulate raw idle pointing all the way back before the hand-off (33m ago).
        capEngine.transition(on: .idleObserved(seconds: 33 * 60))
        expect(capEngine.state == .idle, "cap should end the stretch", &problems)
        if let rec = capEngine.archive.records.last {
            expect(rec.end >= closedAt,
                   "longAwayCap must not back-date across declared hand-off end (\(closedAt)), got \(rec.end)",
                   &problems)
        } else {
            problems.append("expected archived record after longAwayCap")
        }
        return problems
    }

    // MARK: - 4. Hand-off lifecycle & FocusedActiveTime union

    private static func handOffLifecycleAndUnion() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        engine.store.offersHandOff = true
        engine.store.agentUnattendedLimit = 30 * 60
        engine.categories.setOverride(.breakTime, for: "com.example.video")
        engine.start(workType: .deepWork, intent: "Lifecycle")
        clock.advance(60)
        engine.transition(on: .appActivated(bundleID: "com.example.video", name: "Video"))
        engine.handOff(app: editor)
        // A stale dwellExpired while handed off must not pause the hand-off.
        engine.transition(on: .dwellExpired(bundleID: "com.example.video"))
        expect(engine.isHandedOff && engine.state == .running,
               "dwellExpired must not pause an active hand-off", &problems)

        // Starting a timed break closes the hand-off cleanly.
        clock.advance(5 * 60)
        expect(engine.startBreak(length: 5 * 60), "startBreak should succeed", &problems)
        expect(!engine.isHandedOff, "startBreak must close an active hand-off", &problems)

        // Delayed tick past unattended limit caps at limit even if input happened after limit.
        let delayedClock = TestClock(SelfTest.base)
        let delayed = SelfTest.makeEngine(delayedClock)
        delayed.store.offersHandOff = true
        delayed.store.agentUnattendedLimit = 30 * 60
        delayed.start(workType: .deepWork, intent: "Delayed")
        delayedClock.advance(60)
        delayed.handOff(app: editor)
        let since = delayedClock.value
        delayedClock.advance(90 * 60)
        delayed.observeHandOff(lastInput: delayedClock.value)
        expect(delayed.state == .paused(reason: .idle),
               "delayed tick with input after limit must pause at limit, got \(delayed.state)", &problems)
        SelfTest.expectClose(AgentLane.seconds(delayed.runningAgentSpans ?? []), 30 * 60,
                             "delayed tick must cap declared span at unattended limit", &problems)
        SelfTest.expectClose(delayed.snapshot().pauseStart?.timeIntervalSince(since) ?? -1, 30 * 60,
                             "delayed tick pause should start at unattended limit", &problems)

        // stop() extends open declared span up to end and clears handOffSince.
        let stopClock = TestClock(SelfTest.base)
        let stopEng = SelfTest.makeEngine(stopClock)
        stopEng.store.offersHandOff = true
        stopEng.store.agentUnattendedLimit = 30 * 60
        stopEng.start(workType: .deepWork, intent: "Stop")
        stopClock.advance(60)
        stopEng.handOff(app: editor)
        stopClock.advance(10 * 60)
        expect(stopEng.stop(), "stop while handed off should succeed", &problems)
        expect(stopEng.handOffSince == nil, "stop must clear handOffSince", &problems)
        if let rec = stopEng.archive.records.last {
            SelfTest.expectClose(AgentLane.seconds(rec.agentLane ?? []), 10 * 60,
                                 "stop should archive full declared span up to stop time", &problems)
        }

        // FocusedActiveTime takes union of hands-on and alongside per record, not sum.
        let start = SelfTest.base
        let end = start.addingTimeInterval(30 * 60)
        let alongside = [AgentSpan(start: start, end: start.addingTimeInterval(10 * 60),
                                   since: start, app: editor, alongside: true)]
        // Record has 20m workSeconds in a 30m span (10m untrusted pause), with only 10m of hands-on
        // overlapping the same 10m alongside window. True credit is 10m, not 10m + 10m = 20m.
        let record = SessionRecord(name: "Union", workType: .deepWork,
                                   start: start, end: end, workSeconds: 20 * 60,
                                   threadID: UUID(), pausedSpans: nil, agentSpans: alongside)
        let usage = [AppUsageSession(bundleID: browser, appName: "Chrome",
                                     start: start, end: start.addingTimeInterval(10 * 60),
                                     endReason: .appSwitch)]
        let credited = FocusedActiveTime.seconds(
            in: DateInterval(start: start, end: end),
            records: [record], usage: usage, running: nil,
            agent: AgentGoalRule(policy: .countAsWork, limit: 3_600))
        SelfTest.expectClose(credited, 10 * 60,
                             "FocusedActiveTime must union hands-on and alongside credit per record", &problems)
        return problems
    }

    // MARK: - 5. Single-pass insightRangeFacts & BeatArchive dayNames cache

    private static func insightRangeFactsAndBeatCache() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            let usageDir = SelfTest.scratchDirectory()
            let usage = AppUsageArchive(directory: usageDir, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: AppUsageTracker(archive: usage, ownBundleID: "fc.ponytail.test",
                                                  idle: .disabled, now: { clock.value }), usage: usage)

            let recStart = SelfTest.base.addingTimeInterval(-3_600)
            let recEnd = SelfTest.base.addingTimeInterval(-1_800)
            engine.archive.append(SessionRecord(name: "Deep", workType: .deepWork,
                                                start: recStart, end: recEnd, workSeconds: 1_800,
                                                threadID: UUID()))
            usage.record(AppUsageSession(id: UUID(), bundleID: editor, appName: "VS Code",
                                         start: recStart, end: recEnd, endReason: .appSwitch))
            store.refresh()

            let fast = store.insightRangeFacts(scope: .week, anchoredAt: clock.value, limit: 2)
            let full = store.insightReading(scope: .week, anchoredAt: clock.value, limit: 2).facts
            expect(fast == full,
                   "single-pass insightRangeFacts must match insightReading.facts", &problems)

            // BeatArchive caches dayNames() so repeated reads do zero extra directory reads.
            let beatsDir = SelfTest.scratchDirectory()
            let beats = BeatArchive(directory: beatsDir, calendar: .current)
            let beat = Beat(start: recStart, offset: 0,
                            slices: [BeatSlice(app: editor, seconds: 30, keys: 5, clicks: 0, scrolls: 0)],
                            presence: .input)
            try? beats.append(beat)
            let interval = DateInterval(start: recStart.addingTimeInterval(-60), end: recEnd)
            _ = beats.covers(from: recStart)
            let readsAfterFirst = beats.diskReads
            _ = beats.covers(from: recStart)
            _ = beats.beats(in: interval)
            expect(beats.diskReads == readsAfterFirst,
                   "BeatArchive should cache dayNames without extra diskReads, got +\(beats.diskReads - readsAfterFirst)",
                   &problems)
            return problems
        }
    }

    // MARK: - 6. Transient file-read I/O errors stay read-only

    private static func transientIOStaysReadOnly() -> [String] {
        var problems: [String] = []
        let manager = FileManager.default
        let dir = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: dir, withIntermediateDirectories: true)

        func writeAndLock(_ name: String, content: String) -> URL {
            let url = dir.appendingPathComponent(name)
            try? Data(content.utf8).write(to: url)
            try? manager.setAttributes([.posixPermissions: 0o200], ofItemAtPath: url.path)
            return url
        }

        let usageURL = writeAndLock("app-usage.json", content: "[]")
        let dhURL = writeAndLock("correction-history.json", content: "{\"version\":1}")
        let corrURL = writeAndLock("corrections.json", content: "{}")
        let aiURL = writeAndLock("ai-labels.json", content: "{}")
        let leisureURL = writeAndLock("leisure.json", content: "{\"version\":1,\"blocks\":[]}")
        defer {
            for url in [usageURL, dhURL, corrURL, aiURL, leisureURL] {
                try? manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            }
        }

        // Skip if running as root where chmod 0200 is still readable.
        if (try? Data(contentsOf: usageURL)) != nil { return [] }

        let usageArchive = AppUsageArchive(directory: dir, now: { SelfTest.base })
        let dh = DecisionHistory(directory: dir, now: SelfTest.base)
        let corr = CorrectionsStore(directory: dir, now: SelfTest.base)
        let ai = AILabelStore(directory: dir, now: SelfTest.base)
        let leisure = LeisureStore(directory: dir, now: SelfTest.base)

        expect(usageArchive.isReadOnly, "AppUsageArchive should stay read-only on read I/O error", &problems)
        expect(dh.error != nil, "DecisionHistory should report read-only error on read I/O error", &problems)
        expect(corr.failure != nil, "CorrectionsStore should report failure on read I/O error", &problems)
        expect(ai.failure != nil, "AILabelStore should report failure on read I/O error", &problems)
        expect(leisure.failure != nil, "LeisureStore should report failure on read I/O error", &problems)

        let files = (try? manager.contentsOfDirectory(atPath: dir.path)) ?? []
        let corruptFiles = files.filter { $0.contains("-corrupt-") }
        expect(corruptFiles.isEmpty,
               "transient read I/O error must not call setAside on intact files, got \(corruptFiles)", &problems)
        return problems
    }

    // MARK: - 7. Storage caches, indexes & read-only guards

    private static func storageSafetyAndIndexes() -> [String] {
        var problems: [String] = []

        // (a) PersistenceStore goalResultsByDay cache stays coherent across two instances.
        let suite = "fc.ponytail.cache.\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["failed to create defaults"] }
        defer { MemoryDefaults.remove(named: suite) }
        let storeA = PersistenceStore(defaults: defaults)
        let storeB = PersistenceStore(defaults: defaults)
        let sample = DailyGoalResult(goalID: UUID(), target: .category(WorkType.deepWork.rawValue),
                                     kind: .target, amount: 3_600, counted: 3_600, met: true)
        storeA.goalResultsByDay = ["2026-11-29": [sample]]
        expect(storeB.goalResultsByDay["2026-11-29"] == [sample],
               "second PersistenceStore should see updated goalResultsByDay", &problems)
        storeB.goalResultsByDay = [:]
        expect(storeA.goalResultsByDay.isEmpty,
               "first PersistenceStore cache must invalidate when underlying UserDefaults changes", &problems)

        // (b) SessionMetadataArchive.appendPower detects cross-session conflicts via observationOwners.
        let metaDir = SelfTest.scratchDirectory()
        let meta = SessionMetadataArchive(directory: metaDir)
        let recA = UUID(), recB = UUID(), obsID = UUID()
        let obs = PowerObservation(id: obsID, timestamp: SelfTest.base, source: .battery,
                                   percentage: 80, charging: .notCharging, boundary: nil, adapterWatts: nil)
        expect(meta.appendPower(obs, for: recA) == .saved, "first appendPower should save", &problems)
        if case .failed = meta.appendPower(obs, for: recB) {
            // expected
        } else {
            problems.append("appendPower must reject observation ID already owned by another session")
        }

        // (c) MachineEventLog in-order fast path maintains reach accurately.
        let logDir = SelfTest.scratchDirectory()
        let log = MachineEventLog(directory: logDir)
        let e1 = MachineEvent(kind: .lock, at: SelfTest.base, latest: SelfTest.base.addingTimeInterval(300))
        let e2 = MachineEvent(kind: .unlock, at: SelfTest.base.addingTimeInterval(600))
        expect(log.append([e1]), "first append should succeed", &problems)
        expect(log.append([e2]), "second in-order append should succeed", &problems)
        let found = log.events(in: DateInterval(start: SelfTest.base.addingTimeInterval(150),
                                                end: SelfTest.base.addingTimeInterval(200)))
        expect(found.count == 1 && found.first?.kind == .lock,
               "in-order append must maintain reach for overlapping queries, got \(found)", &problems)

        // (d) BreakLog & AmbientPowerLog do not mutate memory when loadFailure != nil.
        let badDir = SelfTest.scratchDirectory()
        try? FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        try? Data(#"{"version":2,"prompts":[],"days":[]}"#.utf8).write(to: badDir.appendingPathComponent(BreakLog.fileName))
        try? Data(#"{"version":2,"observations":[]}"#.utf8).write(to: badDir.appendingPathComponent("ambient-power.json"))
        let badBreakLog = BreakLog(directory: badDir)
        _ = badBreakLog.recordShown(BreakPromptEntry(id: UUID(), kind: .main,
                                                     due: SelfTest.base, shown: SelfTest.base))
        expect(badBreakLog.prompts.isEmpty,
               "BreakLog must not mutate prompts in memory when loadFailure is set", &problems)
        let badPowerLog = AmbientPowerLog(directory: badDir)
        _ = badPowerLog.append(obs, now: SelfTest.base)
        expect(badPowerLog.observations(in: DateInterval(start: SelfTest.base.addingTimeInterval(-60),
                                                         end: SelfTest.base.addingTimeInterval(60))).isEmpty,
               "AmbientPowerLog must not mutate observations in memory when loadFailure is set", &problems)

        return problems
    }
}
