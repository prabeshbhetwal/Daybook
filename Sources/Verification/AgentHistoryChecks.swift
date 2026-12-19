import Foundation

/// Agent history and the return summary read only verified local evidence:
/// observed, declared and unknown stay distinct, overlap counts once, and
/// lock, sleep and a short relaunch keep the existing safe defaults.
enum AgentHistoryChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Overlapping agent spans count once, and alongside time is never added again",
         overlapCountsOnce),
        ("Observed, declared and unknown stay distinct; unproven waits are omitted",
         evidenceStaysHonest),
        ("Today and this week clip to now, and per-tool wait duration is shown only where proven",
         todayWeekAndProvenWaits),
        ("The return summary starts at the last known lock or away, and stays unknown without that evidence",
         returnSummaryUsesKnownAway),
        ("PRO-18: a lock ends declared hand-off, sleep expires live waits to unknown, and display wake does not",
         lockAndSleepSemantics),
        ("PRO-25: a relaunch below five minutes does not fill the closed-app gap or revive a wait",
         relaunchBelowFiveMinutes),
        ("Reading Agent history leaves session accounting, lock defaults and adapter opt-in unchanged",
         accountingAndDefaultsHold),
        ("A lock followed by sleep and a maintenance wake keeps the original absence until unlock",
         maintenanceWakeIsNotReturn),
        ("Return totals stay the same under Today and This week when the lock was before midnight",
         returnTotalsIgnoreSelectedPeriod),
        ("Two pending requests in one session count as two outstanding waits",
         parallelWaitsCountPendingRequests),
        ("A proven wait under a minute keeps a precise length, never 0m",
         shortProvenWaitKeepsSeconds),
        ("History chronology names the local day and start, and an unproven end stays off the range",
         weeklyRowsCarryChronology),
    ]

    private static let editor = "com.microsoft.VSCode"
    private static func at(_ minutes: Double) -> Date { SelfTest.base.addingTimeInterval(minutes * 60) }

    // MARK: - Overlap

    private static func overlapCountsOnce() -> [String] {
        var problems: [String] = []
        let bounds = DateInterval(start: at(0), end: at(30))
        let first = AgentSpan(start: at(0), end: at(20), since: at(0), app: editor)
        let second = AgentSpan(start: at(10), end: at(25), since: at(0), app: editor)
        let alongside = AgentSpan(start: at(5), end: at(15), since: at(0), app: editor, alongside: true)
        let totals = AgentHistory.laneTotals([first, second, alongside], in: bounds)
        SelfTest.expectClose(totals.totalSeconds, 25 * 60,
                             "overlapping 0–20, 10–25 and 5–15 count once as 25m, got \(totals.totalSeconds)",
                             &problems)
        SelfTest.expectClose(totals.overlapSeconds, 10 * 60,
                             "alongside 5–15 is 10m of overlap, got \(totals.overlapSeconds)", &problems)
        expect(totals.totalSeconds < (first.duration + second.duration + alongside.duration),
               "the union must be shorter than the summed spans", &problems)
        expect(totals.recorded, "a recorded lane is marked recorded", &problems)

        let missing = AgentHistory.laneTotals(nil, in: bounds)
        expect(!missing.recorded && missing.totalSeconds == 0,
               "a record from before the lane is not shown as 0m agent", &problems)
        return problems
    }

    // MARK: - Evidence

    private static func evidenceStaysHonest() -> [String] {
        var problems: [String] = []
        let bounds = DateInterval(start: at(0), end: at(40))
        let observed = AgentSpan(start: at(0), end: at(10), since: at(0), app: editor)
        let declared = AgentSpan(start: at(12), end: at(18), since: at(12), app: editor, declared: true)
        let totals = AgentHistory.laneTotals([observed, declared], in: bounds)
        SelfTest.expectClose(totals.observedSeconds, 10 * 60, "observed lane is 10m, got \(totals.observedSeconds)", &problems)
        SelfTest.expectClose(totals.declaredSeconds, 6 * 60, "declared lane is 6m, got \(totals.declaredSeconds)", &problems)
        SelfTest.expectClose(totals.totalSeconds, 16 * 60, "observed plus declared with no overlap is 16m", &problems)

        let confirmed = AgentActivityInterval(
            sessionKey: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "b1", sessionID: "s1"),
            providerDisplayName: "Codex", adapterID: "codex-app-server",
            kind: .waiting(.approval), certainty: .confirmed,
            start: at(20), end: at(26), workspace: nil)
        let uncertain = AgentActivityInterval(
            sessionKey: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "b1", sessionID: "s2"),
            providerDisplayName: "Codex", adapterID: "codex-app-server",
            kind: .waiting(.approval), certainty: .uncertainEnded,
            start: at(28), end: at(34), workspace: nil)
        let rows = AgentHistory.waitRows(intervals: [confirmed, uncertain], outstanding: [], now: at(40), in: bounds)
        expect(rows.contains { $0.evidence == .observed && $0.durationSeconds == 6 * 60 },
               "a confirmed wait keeps its proven 6m duration, got \(rows)", &problems)
        expect(rows.contains { $0.evidence == .unknown && $0.durationSeconds == nil },
               "an uncertain wait has no exact duration, got \(rows)", &problems)

        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value })
        let lifecycle = AgentActivityEvent(
            schemaVersion: 1, provider: "cursor", providerDisplayName: "Cursor",
            adapterID: "cursor", mode: .ide, sourceInstance: "ide-1", sessionID: "c1",
            turnID: nil, requestID: "r1", eventType: .waitOpened, waitKind: .approval,
            resolution: nil, endReason: nil, timestamp: at(0), eventID: nil,
            workspace: nil, sessionLink: nil, capabilities: .lifecycleOnly)
        let outcome = engine.ingest(lifecycle)
        expect(outcome == .unsupportedWaitIgnored && engine.attentionItems.isEmpty,
               "a lifecycle-only adapter never opens a wait, got \(outcome)", &problems)
        let invented = AgentHistory.waitRows(intervals: engine.closedIntervals, outstanding: engine.attentionItems,
                                             now: at(5), in: DateInterval(start: at(0), end: at(5)))
        expect(invented.isEmpty, "history invents no wait the adapter did not prove, got \(invented)", &problems)

        let history = AgentHistory.rows(laneSpans: [observed, declared], intervals: [confirmed, uncertain], in: bounds)
        expect(history.contains { $0.evidence == .declared && $0.title.contains("Declared") },
               "declared lane rows stay labelled declared", &problems)
        expect(history.contains { $0.evidence == .unknown && $0.detail == "End not observed" },
               "unknown adapter rows say the end was not observed", &problems)
        expect(!history.contains { $0.title.contains("s1") || $0.detail.contains("s1") },
               "history rows never print raw session IDs", &problems)
        return problems
    }

    // MARK: - Today, week, proven waits

    private static func todayWeekAndProvenWaits() -> [String] {
        var problems: [String] = []
        let calendar = SelfTest.gregorian.forPeriods
        let now = at(12)
        guard let today = AgentHistory.bounds(scope: .today, now: now, calendar: calendar),
              let week = AgentHistory.bounds(scope: .week, now: now, calendar: calendar) else {
            return ["could not build today or week bounds"]
        }
        expect(today.end == now, "today clips to now, got \(today.end)", &problems)
        expect(week.start <= today.start && week.end == now,
               "this week starts on or before today and clips to now", &problems)
        expect(calendar.component(.weekday, from: week.start) == 2,
               "the week starts on Monday, got weekday \(calendar.component(.weekday, from: week.start))",
               &problems)
        expect(today.start <= at(0) && at(12) <= today.end,
               "the wait fixture sits inside today, today \(today)", &problems)

        let waitA = AgentActivityInterval(
            sessionKey: AgentSessionKey(provider: "claude", mode: .cliInteractive, sourceInstance: "t1", sessionID: "a"),
            providerDisplayName: "Claude Code", adapterID: "claude-code",
            kind: .waiting(.input), certainty: .confirmed,
            start: at(0), end: at(10), workspace: nil)
        let waitB = AgentActivityInterval(
            sessionKey: AgentSessionKey(provider: "claude", mode: .cliInteractive, sourceInstance: "t1", sessionID: "b"),
            providerDisplayName: "Claude Code", adapterID: "claude-code",
            kind: .waiting(.review), certainty: .confirmed,
            start: at(5), end: at(12), workspace: nil)
        let tools = AgentHistory.waitsByTool(intervals: [waitA, waitB], outstanding: [], in: today)
        expect(tools.count == 1 && tools.first?.toolName == "Claude Code",
               "waits group by tool display name, got \(tools)", &problems)
        SelfTest.expectClose(tools.first?.confirmedSeconds ?? -1, 12 * 60,
                             "overlapping 0–10 and 5–12 waits count once as 12m, got \(String(describing: tools.first?.confirmedSeconds))",
                             &problems)
        return problems
    }

    // MARK: - Return summary

    private static func returnSummaryUsesKnownAway() -> [String] {
        var problems: [String] = []
        let lock = MachineEvent(kind: .lock, at: at(10))
        let unlock = MachineEvent(kind: .unlock, at: at(25))
        let anchor = AgentHistory.lastAway(events: [lock, unlock], pendingAwayStart: nil, now: at(40))
        expect(anchor?.kind == .screenLock && anchor?.at == at(10) && anchor?.returnedAt == at(25),
               "the last lock and its unlock are read from machine events, got \(String(describing: anchor))",
               &problems)

        let unknown = AgentHistory.returnSummary(
            now: at(40), laneRecords: [], runningLane: nil, intervals: [],
            outstanding: [], events: [], pendingAwayStart: nil)
        expect(unknown.anchor == nil
               && unknown.unknownNotes.contains("Daybook does not know when you last left or locked this Mac."),
               "without a lock or away the return summary stays unknown", &problems)

        let span = AgentSpan(start: at(12), end: at(20), since: at(11), app: editor)
        let known = AgentHistory.returnSummary(
            now: at(40), laneRecords: [[span]], runningLane: nil, intervals: [],
            outstanding: [], events: [lock, unlock], pendingAwayStart: nil)
        SelfTest.expectClose(known.lane.observedSeconds, 8 * 60,
                             "since the lock, only the 8m observed after it counts, got \(known.lane.observedSeconds)",
                             &problems)
        expect(AgentHistory.returnHeadline(known) == "Since screen locked",
               "the return headline names the lock, got \(AgentHistory.returnHeadline(known))", &problems)
        return problems
    }

    // MARK: - PRO-18

    private static func lockAndSleepSemantics() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            engine.store.idlePauseThreshold = 5 * 60
            engine.store.offersHandOff = true
            engine.start(workType: .deepWork, intent: "Hand off")
            clock.advance(60)
            engine.handOff(app: editor)
            clock.advance(5 * 60)
            engine.transition(on: .awayBegan(trigger: .screenLock))
            expect(!engine.isHandedOff, "PRO-18: a screen lock ends the hand-off", &problems)
            SelfTest.expectClose(AgentLane.seconds(engine.runningAgentSpans ?? []), 5 * 60,
                                 "PRO-18: declared time closes at the lock", &problems)

            clock.advance(10 * 60)
            SelfTest.expectClose(AgentLane.seconds(engine.runningAgentSpans ?? []), 5 * 60,
                                 "PRO-18: after the lock the lane still holds only the declared 5m, got \(String(describing: engine.runningAgentSpans))",
                                 &problems)

            let suite = "fc-selftest-agenthistory-lock-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no preferences suite"] }
            defer { MemoryDefaults.remove(named: suite) }
            let scratch = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: scratch) }
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let prefs = AgentActivityPreferences(defaults: defaults)
            let model = AgentActivityModel(
                preferences: prefs,
                archive: AgentActivityArchive(directory: scratch.appendingPathComponent(AgentActivityArchive.folderName)),
                socketURL: nil, startsReceiver: false, now: { clock.value })
            defer { model.shutdown() }
            model.setAdapterEnabled(true, id: "codex-app-server")
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(agentActivity: model)
            let log = MachineEventLog(directory: scratch)
            _ = log.append([MachineEvent(kind: .lock, at: at(6))])
            store.machineEventLog = log

            let caps = AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: true)
            clock.value = at(20)
            _ = model.ingest(waitEvent(at: clock.value, caps: caps, session: "sleep-1"))
            clock.advance(2 * 60)
            _ = model.ingest(heartbeatEvent(at: clock.value, caps: caps, session: "sleep-1"))
            store.syncAgentActivityReadModels()
            expect(store.agentAttentionItems.count == 1, "a proven wait is outstanding before sleep", &problems)

            store.noteDisplayWake()
            store.syncAgentActivityReadModels()
            expect(store.agentAttentionItems.count == 1,
                   "PRO-18: display wake leaves a live wait in place, got \(store.agentAttentionItems.count)",
                   &problems)

            store.noteMachineWake()
            store.syncAgentActivityReadModels()
            expect(store.agentAttentionItems.isEmpty,
                   "PRO-18: machine wake expires the live wait, got \(store.agentAttentionItems.count)",
                   &problems)
            if case .unknown(_, let reason) = model.engine.session(for: waitEvent(at: at(20), caps: caps, session: "sleep-1").sessionKey)?.state {
                expect(reason == .sleepWake, "PRO-18: sleep/wake marks the session unknown(sleepWake)", &problems)
            } else {
                problems.append("PRO-18: sleep/wake did not recover the wait as unknown")
            }

            guard let snapshot = store.agentHistory(scope: .today) else {
                return problems + ["PRO-18: today history should build"]
            }
            expect(snapshot.returning.anchor?.kind == .screenLock,
                   "PRO-18: the return summary names the recorded lock, got \(String(describing: snapshot.returning.anchor))",
                   &problems)
            expect(snapshot.waits.allSatisfy { !$0.outstanding },
                   "PRO-18: after sleep the history lists no outstanding wait", &problems)
            expect(snapshot.waits.contains { $0.evidence == .unknown && $0.durationSeconds == nil },
                   "PRO-18: the sleep-ended wait is unknown, not an exact duration, got \(snapshot.waits)",
                   &problems)
            return problems
        }
    }

    // MARK: - PRO-25

    private static func relaunchBelowFiveMinutes() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            expect(AgentHistory.presenceWindow == 5 * 60,
                   "the presence window stays five minutes, got \(AgentHistory.presenceWindow)", &problems)

            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            engine.start(workType: .deepWork, intent: "Agent run")
            clock.advance(30 * 60)
            engine.noteAgentAtWork(first: at(10), signal: at(30), lastInput: at(9), app: editor)
            let snapshot = engine.snapshot()
            let checkpoint = snapshot.savedAt
            let before = AgentLane.seconds(engine.runningAgentSpans ?? [])

            clock.advance(4 * 60)
            let relaunched = SelfTest.makeEngine(clock)
            relaunched.restore(from: snapshot)
            let lane = relaunched.runningAgentSpans ?? []
            expect(lane.count == 1 && lane.first?.end == checkpoint,
                   "PRO-25: a relaunch below 5m keeps the lane only to the checkpoint, got \(lane)", &problems)
            SelfTest.expectClose(AgentLane.seconds(lane), before,
                                 "PRO-25: the four closed minutes are not filled in as agent work", &problems)

            let store = SessionStore(engine: relaunched, schedulesTicker: false, now: { clock.value })
            guard let history = store.agentHistory(scope: .today) else {
                return problems + ["PRO-25: today history should build after relaunch"]
            }
            SelfTest.expectClose(history.lane.totalSeconds, before,
                                 "PRO-25: history does not count the closed-app gap, got \(history.lane.totalSeconds)",
                                 &problems)

            let suite = "fc-selftest-agenthistory-relaunch-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                return problems + ["no preferences suite"]
            }
            defer { MemoryDefaults.remove(named: suite) }
            let scratch = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: scratch) }
            let prefs = AgentActivityPreferences(defaults: defaults)
            let model = AgentActivityModel(
                preferences: prefs,
                archive: AgentActivityArchive(directory: scratch.appendingPathComponent(AgentActivityArchive.folderName)),
                socketURL: nil, startsReceiver: false, now: { clock.value })
            defer { model.shutdown() }
            model.setAdapterEnabled(true, id: "codex-app-server")
            let caps = AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: true)
            _ = model.ingest(waitEvent(at: clock.value, caps: caps, session: "restart-1"))
            expect(model.attentionItems.count == 1, "the wait is outstanding before restart", &problems)
            guard let openSession = model.engine.allSessions.first else {
                return problems + ["PRO-25: ingesting a proven wait should track one session"]
            }
            model.shutdown()

            clock.advance(4 * 60)
            let relaunchedModel = AgentActivityModel(
                preferences: prefs,
                archive: AgentActivityArchive(directory: scratch.appendingPathComponent(AgentActivityArchive.folderName)),
                socketURL: nil, startsReceiver: false, now: { clock.value })
            defer { relaunchedModel.shutdown() }
            expect(relaunchedModel.attentionItems.isEmpty,
                   "PRO-25: production relaunch does not revive the open wait, got \(relaunchedModel.attentionItems.count)",
                   &problems)
            expect(relaunchedModel.engine.session(for: openSession.key) == nil,
                   "PRO-25: production startup does not restore live snapshots", &problems)

            let relaunchedStore = SessionStore(engine: SelfTest.makeEngine(clock), schedulesTicker: false, now: { clock.value })
            relaunchedStore.attach(agentActivity: relaunchedModel)
            guard let relaunchedHistory = relaunchedStore.agentHistory(scope: .today) else {
                return problems + ["PRO-25: today history should build after adapter relaunch"]
            }
            expect(relaunchedHistory.waits.allSatisfy { !$0.outstanding },
                   "PRO-25: history lists no outstanding wait after relaunch", &problems)
            expect(!relaunchedHistory.waits.contains { $0.durationSeconds != nil && $0.since == openSession.lastEventAt },
                   "PRO-25: an open wait that never closed is not given an invented duration, got \(relaunchedHistory.waits)",
                   &problems)

            // A closed wait written through the production archive survives exactly once.
            let closedClock = TestClock(SelfTest.base)
            let closedScratch = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: closedScratch) }
            let closedArchiveURL = closedScratch.appendingPathComponent(AgentActivityArchive.folderName)
            let closedModel = AgentActivityModel(
                preferences: prefs,
                archive: AgentActivityArchive(directory: closedArchiveURL),
                socketURL: nil, startsReceiver: false, now: { closedClock.value })
            closedModel.setAdapterEnabled(true, id: "codex-app-server")
            _ = closedModel.ingest(workingEvent(at: closedClock.value, caps: caps, session: "restart-closed"))
            closedClock.advance(60)
            _ = closedModel.ingest(waitEvent(at: closedClock.value, caps: caps, session: "restart-closed"))
            closedClock.advance(90)
            _ = closedModel.ingest(resolveEvent(at: closedClock.value, caps: caps, session: "restart-closed"))
            closedClock.advance(30)
            _ = closedModel.ingest(idleEvent(at: closedClock.value, caps: caps, session: "restart-closed"))
            closedModel.shutdown()
            let closedArchive = AgentActivityArchive(directory: closedArchiveURL)
            let closedBounds = DateInterval(start: SelfTest.base, end: closedClock.value.addingTimeInterval(1))
            let archived = closedArchive.intervals(in: closedBounds).filter { $0.kind.isWait }
            expect(archived.count == 1, "the closed wait is archived once, got \(archived.count)", &problems)
            let archivedID = archived.first?.id

            let restoredModel = AgentActivityModel(
                preferences: prefs,
                archive: AgentActivityArchive(directory: closedArchiveURL),
                socketURL: nil, startsReceiver: false, now: { closedClock.value })
            defer { restoredModel.shutdown() }
            let restoredStore = SessionStore(engine: SelfTest.makeEngine(closedClock),
                                             schedulesTicker: false, now: { closedClock.value })
            restoredStore.attach(agentActivity: restoredModel)
            guard let restoredHistory = restoredStore.agentHistory(scope: .today) else {
                return problems + ["PRO-25: today history should build after a closed-wait relaunch"]
            }
            let restoredWaits = restoredHistory.waits.filter { $0.id == archivedID?.uuidString }
            expect(restoredWaits.count == 1,
                   "the archived wait survives relaunch exactly once, got \(restoredWaits.count)", &problems)
            expect(restoredWaits.first?.evidence == .observed && restoredWaits.first?.durationSeconds == 90,
                   "the archived wait keeps its proven 90s duration, got \(String(describing: restoredWaits.first))",
                   &problems)
            expect(restoredModel.attentionItems.isEmpty,
                   "relaunch does not revive a closed wait as outstanding", &problems)
            return problems
        }
    }

    // MARK: - Accounting and defaults

    private static func accountingAndDefaultsHold() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-agenthistory-defaults-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no preferences suite"] }
            defer { MemoryDefaults.remove(named: suite) }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            expect(persistence.agentQuietPolicy == .trackSeparately,
                   "a new Mac still tracks agent time separately, got \(persistence.agentQuietPolicy)", &problems)
            expect(persistence.idlePauseThreshold == FocusConstants.idlePauseThreshold,
                   "the idle pause default is unchanged, got \(persistence.idlePauseThreshold)", &problems)
            let prefs = AgentActivityPreferences(defaults: defaults)
            expect(prefs.enabledAdapterIDs.isEmpty, "connected tools stay off by default", &problems)

            let clock = TestClock(SelfTest.base)
            let engine = SessionEngine(store: persistence, archive: SelfTest.makeArchive(clock),
                                       ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            engine.start(workType: .deepWork, intent: "Coding")
            clock.advance(20 * 60)
            engine.noteAgentAtWork(first: at(10), signal: at(20), lastInput: at(9), app: editor)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let before = engine.elapsed
            _ = store.agentHistory(scope: .today)
            _ = store.agentHistory(scope: .week)
            SelfTest.expectClose(engine.elapsed, before,
                                 "reading Agent history does not change the session clock, got \(engine.elapsed)",
                                 &problems)
            expect(engine.state == .running, "reading history does not pause or stop the session", &problems)

            let bounds = DateInterval(start: at(0), end: at(20))
            let record = SessionRecord(name: "Coding", workType: .deepWork, start: at(0), end: at(20),
                                       workSeconds: 20 * 60, pausedSpans: [],
                                       agentSpans: [AgentSpan(start: at(10), end: at(20), since: at(9), app: editor)])
            let human = FocusedActiveTime.seconds(in: bounds, records: [record], usage: [], running: nil, agent: .youOnly)
            SelfTest.expectClose(human, 0, "human goal credit stays 0 without independent app use", &problems)
            return problems
        }
    }

    private static func maintenanceWakeIsNotReturn() -> [String] {
        var problems: [String] = []
        let events = [
            MachineEvent(kind: .lock, at: at(10)),
            MachineEvent(kind: .systemSleep, at: at(12)),
            MachineEvent(kind: .wake, at: at(20)),
            MachineEvent(kind: .unlock, at: at(40)),
        ]
        let beforeUnlock = AgentHistory.lastAway(events: Array(events.prefix(3)), pendingAwayStart: nil, now: at(25))
        expect(beforeUnlock?.kind == .screenLock && beforeUnlock?.at == at(10) && beforeUnlock?.returnedAt == nil,
               "lock, sleep and a maintenance wake keep the original lock with no return, got \(String(describing: beforeUnlock))",
               &problems)
        let afterUnlock = AgentHistory.lastAway(events: events, pendingAwayStart: nil, now: at(45))
        expect(afterUnlock?.kind == .screenLock && afterUnlock?.at == at(10) && afterUnlock?.returnedAt == at(40),
               "unlock is the proven return, not the maintenance wake, got \(String(describing: afterUnlock))",
               &problems)
        return problems
    }

    private static func returnTotalsIgnoreSelectedPeriod() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let calendar = SelfTest.gregorian
            let todayStart = calendar.startOfDay(for: SelfTest.base)
            guard let lockAt = calendar.date(byAdding: .hour, value: -1, to: todayStart) else {
                return ["could not build yesterday 23:00"]
            }
            let spanEnd = lockAt.addingTimeInterval(10 * 60)
            let clock = TestClock(SelfTest.base)
            let engine = SelfTest.makeEngine(clock)
            let record = SessionRecord(
                name: "Late agent", workType: .deepWork, start: lockAt, end: spanEnd, workSeconds: 10 * 60,
                pausedSpans: [],
                agentSpans: [AgentSpan(start: lockAt, end: spanEnd, since: lockAt, app: editor)])
            expect(engine.archive.append(record) == nil, "the overnight record is stored", &problems)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let scratch = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: scratch) }
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let log = MachineEventLog(directory: scratch)
            _ = log.append([MachineEvent(kind: .lock, at: lockAt)])
            store.machineEventLog = log

            guard let today = store.agentHistory(scope: .today),
                  let week = store.agentHistory(scope: .week) else {
                return ["today and week history should both build"]
            }
            SelfTest.expectClose(today.returning.lane.observedSeconds, 10 * 60,
                                 "Today's return summary keeps the 10m after the 23:00 lock, got \(today.returning.lane.observedSeconds)",
                                 &problems)
            SelfTest.expectClose(week.returning.lane.observedSeconds, today.returning.lane.observedSeconds,
                                 "This week reports the same return total as Today, got \(week.returning.lane.observedSeconds)",
                                 &problems)
            expect(today.returning.anchor?.at == lockAt && week.returning.anchor?.at == lockAt,
                   "both periods name the same lock, today \(String(describing: today.returning.anchor)) week \(String(describing: week.returning.anchor))",
                   &problems)
            SelfTest.expectClose(today.lane.totalSeconds, 0,
                                 "Today's own period does not include yesterday's 10m, got \(today.lane.totalSeconds)",
                                 &problems)
            return problems
        }
    }

    private static func parallelWaitsCountPendingRequests() -> [String] {
        var problems: [String] = []
        let item = AgentAttentionItem(
            id: "codex|app_server|bridge-1|parallel",
            sessionKey: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "bridge-1", sessionID: "parallel"),
            adapterID: "codex-app-server",
            providerDisplayName: "Codex",
            mode: .appServer,
            workspaceName: nil,
            workspacePath: nil,
            primaryWaitKind: .approval,
            pendingCount: 2,
            waitingSince: at(0),
            sessionLink: nil)
        let bounds = DateInterval(start: at(0), end: at(5))
        expect(AgentHistory.outstandingWaitCount([item]) == 2,
               "two pending requests count as two waits, got \(AgentHistory.outstandingWaitCount([item]))",
               &problems)
        let tools = AgentHistory.waitsByTool(intervals: [], outstanding: [item], in: bounds)
        expect(tools.first?.outstandingCount == 2,
               "the tool row counts both pending requests, got \(String(describing: tools.first?.outstandingCount))",
               &problems)
        let summary = AgentHistory.returnSummary(
            now: at(5), laneRecords: [], runningLane: nil, intervals: [],
            outstanding: [item], events: [MachineEvent(kind: .lock, at: at(0))], pendingAwayStart: nil)
        expect(summary.outstandingWaitCount == 2,
               "the return summary counts both pending requests, got \(summary.outstandingWaitCount)",
               &problems)
        return problems
    }

    private static func shortProvenWaitKeepsSeconds() -> [String] {
        var problems: [String] = []
        expect(AgentHistory.durationPhrase(30) == "30s",
               "a 30s proven wait stays 30s, got \(AgentHistory.durationPhrase(30))", &problems)
        expect(AgentHistory.durationPhrase(30) != "0m",
               "a 30s proven wait is never written as 0m", &problems)
        let bounds = DateInterval(start: at(0), end: at(5))
        let wait = AgentActivityInterval(
            sessionKey: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "b1", sessionID: "short"),
            providerDisplayName: "Codex", adapterID: "codex-app-server",
            kind: .waiting(.approval), certainty: .confirmed,
            start: at(0), end: at(0).addingTimeInterval(30), workspace: nil)
        let tools = AgentHistory.waitsByTool(intervals: [wait], outstanding: [], in: bounds)
        SelfTest.expectClose(tools.first?.confirmedSeconds ?? -1, 30,
                             "the tool total keeps the 30s confirmed wait, got \(String(describing: tools.first?.confirmedSeconds))",
                             &problems)
        let rows = AgentHistory.rows(laneSpans: [], intervals: [wait], in: bounds)
        expect(rows.first?.detail == "30s",
               "the history row shows 30s, got \(String(describing: rows.first?.detail))", &problems)
        return problems
    }

    private static func weeklyRowsCarryChronology() -> [String] {
        var problems: [String] = []
        let calendar = SelfTest.gregorian.forPeriods
        let row = AgentHistoryRow(
            id: "lane|0", start: at(0), end: at(10),
            title: "Observed agent time", detail: "10m", evidence: .observed)
        let unknown = AgentHistoryRow(
            id: "adapter|1", start: at(12), end: at(18),
            title: "Codex · Waiting for approval", detail: "End not observed", evidence: .unknown)
        let proven = AgentHistory.chronology(row, now: at(40), calendar: calendar)
        let hiddenEnd = AgentHistory.chronology(unknown, now: at(40), calendar: calendar)
        expect(proven.contains(DateFormats.clockTime(row.start)) && proven.contains(DateFormats.clockTime(row.end)),
               "a proven row names start and end, got \(proven)", &problems)
        expect(hiddenEnd.contains(DateFormats.clockTime(unknown.start))
               && !hiddenEnd.contains(DateFormats.clockTime(unknown.end)),
               "an unknown end is not shown as a proven close, got \(hiddenEnd)", &problems)
        expect(proven == DateFormats.datedClockRange(row.start, row.end, now: at(40), calendar: calendar),
               "weekly chronology names the local day, got \(proven)", &problems)
        return problems
    }

    private static func waitEvent(at timestamp: Date, caps: AgentCapabilities, session: String) -> AgentActivityEvent {
        AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
            adapterID: "codex-app-server", mode: .appServer, sourceInstance: "bridge-1",
            sessionID: session, turnID: "t1", requestID: "r1", eventType: .waitOpened,
            waitKind: .approval, resolution: nil, endReason: nil, timestamp: timestamp,
            eventID: nil, workspace: nil, sessionLink: nil, capabilities: caps)
    }

    private static func heartbeatEvent(at timestamp: Date, caps: AgentCapabilities, session: String) -> AgentActivityEvent {
        AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
            adapterID: "codex-app-server", mode: .appServer, sourceInstance: "bridge-1",
            sessionID: session, turnID: "t1", requestID: nil, eventType: .heartbeat,
            waitKind: nil, resolution: nil, endReason: nil, timestamp: timestamp,
            eventID: nil, workspace: nil, sessionLink: nil, capabilities: caps)
    }

    private static func workingEvent(at timestamp: Date, caps: AgentCapabilities, session: String) -> AgentActivityEvent {
        AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
            adapterID: "codex-app-server", mode: .appServer, sourceInstance: "bridge-1",
            sessionID: session, turnID: "t1", requestID: nil, eventType: .working,
            waitKind: nil, resolution: nil, endReason: nil, timestamp: timestamp,
            eventID: nil, workspace: nil, sessionLink: nil, capabilities: caps)
    }

    private static func resolveEvent(at timestamp: Date, caps: AgentCapabilities, session: String) -> AgentActivityEvent {
        AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
            adapterID: "codex-app-server", mode: .appServer, sourceInstance: "bridge-1",
            sessionID: session, turnID: "t1", requestID: "r1", eventType: .waitResolved,
            waitKind: nil, resolution: .approved, endReason: nil, timestamp: timestamp,
            eventID: nil, workspace: nil, sessionLink: nil, capabilities: caps)
    }

    private static func idleEvent(at timestamp: Date, caps: AgentCapabilities, session: String) -> AgentActivityEvent {
        AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
            adapterID: "codex-app-server", mode: .appServer, sourceInstance: "bridge-1",
            sessionID: session, turnID: "t1", requestID: nil, eventType: .turnIdle,
            waitKind: nil, resolution: nil, endReason: nil, timestamp: timestamp,
            eventID: nil, workspace: nil, sessionLink: nil, capabilities: caps)
    }
}
