import AppKit
import Foundation
#if !MAS_BUILD
import Darwin
#endif

/// Guards one-click opening of waiting AI coding agents:
/// - choice order (verified custom link -> peer-proven running host app -> none)
/// - custom link resolved first without probing any process
/// - exact microsecond kernel birth-time verification (1 us difference refused)
/// - peer-only host provenance (payload host/PID ignored, no bundle-ID prefix fallback)
/// - wait-bound host conflict handling (conflicting hosts offer no app button)
/// - several waiting agents, wait resolved before click, named Session menu disappearance
/// - custom-tool link confirmation kept everywhere
/// - optional global shortcut, multi-hotkey ID dispatch, and MAS isolation.
enum WaitingAgentOpenChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        var suite: [(String, () -> [String])] = [
            ("Waiting agent target resolution follows link, app, none without probing processes for custom links",
             choiceOrderAndZeroProbeCustomLink),
            ("Reused PIDs even 1 microsecond apart, quit apps, and prefix-only helpers are refused",
             exactMicrosecondStartTimeAndNoPrefixMatch),
            ("Conflicting hosts claiming an open wait offer no app button while keeping custom links",
             conflictingHostsBoundToWait),
            ("Several waiting agents order longest-wait-first, probe only on click, and never alter the user's session",
             severalWaitingAgentsAndSessionIsolation),
            ("A wait resolved before click or a disappeared named Session menu target opens nothing",
             waitResolvedAndNamedMenuDisappeared),
            ("Custom-tool link confirmation is kept for row clicks, named menu actions, and the global shortcut",
             customToolLinkConfirmationKept),
            ("The optional waiting-agent global shortcut is unset by default, checks conflicts, respects MAS, and dispatches both hotkey IDs independently",
             globalShortcutMultiIDAndMAS),
            ("Payload-claimed PID, birth time, and bundle ID have no effect during event normalization",
             payloadHostClaimsIgnored),
        ]
        #if !MAS_BUILD
        suite.append(("AgentEventReceiver uses only the kernel peer PID and gives no button when the peer cannot reach a regular app",
                      receiverPeerOnlyHostResolution))
        #endif
        return suite
    }

    private static let ownPID: Int32 = 900
    private static let ownBundleID = FocusConstants.bundleIdentifier
    private static let baseSec: UInt64 = 1_700_000_000
    private static let baseUsec: UInt64 = 456_789
    private static func at(_ minutes: Double) -> Date { SelfTest.base.addingTimeInterval(minutes * 60) }

    private static func makeEngine(_ clock: TestClock, defaults: UserDefaults) -> SessionEngine {
        let persistence = PersistenceStore(defaults: defaults)
        persistence.removeAll()
        return SessionEngine(
            store: persistence,
            archive: SelfTest.makeArchive(clock),
            ownBundleID: FocusConstants.bundleIdentifier,
            schedulesDwell: false,
            now: { clock.value })
    }

    private static func makeHost(pid: Int32, sec: UInt64 = baseSec, usec: UInt64 = baseUsec,
                                 bundleID: String, appName: String) -> AgentHostEvidence {
        AgentHostEvidence(
            bundleID: bundleID,
            appName: appName,
            process: AgentProcessIdentity(pid: pid, startTimeSec: sec, startTimeUsec: usec))!
    }

    // MARK: - 1. Choice order (link > app > none) & zero process probe for custom links

    private static func choiceOrderAndZeroProbeCustomLink() -> [String] {
        var problems: [String] = []
        let terminalHost = makeHost(pid: 2100, bundleID: "com.apple.Terminal", appName: "Terminal")
        let t3Host = makeHost(pid: 2200, sec: baseSec + 10, usec: 100,
                              bundleID: AgentPresence.t3CodeBundleID, appName: "T3 Code")
        let customLink = AgentSessionLink(url: "https://agents.example.com/run/99", label: "Open session")

        let liveByPID: [Int32: LiveHostProcess] = [
            2100: LiveHostProcess(identity: terminalHost.process, bundleID: "com.apple.Terminal", localizedName: "Terminal"),
            2200: LiveHostProcess(identity: t3Host.process, bundleID: AgentPresence.t3CodeBundleID, localizedName: "T3 Code"),
        ]

        // 1a. Verified custom-tool link wins over host app AND never invokes probeProcess!
        var probeCount = 0
        let customWithHost = AgentAttentionItem(
            id: "c1",
            sessionKey: AgentSessionKey(adapterID: AgentAdapterRegistry.customAdapterID, provider: "acme",
                                        mode: .cliInteractive, sourceInstance: "s1", sessionID: "1"),
            adapterID: AgentAdapterRegistry.customAdapterID,
            providerDisplayName: "Acme",
            mode: .cliInteractive,
            workspaceName: "Daybook",
            workspacePath: "/tmp/work/Daybook",
            primaryWaitKind: .approval,
            pendingCount: 1,
            waitingSince: at(0),
            sessionLink: customLink,
            host: terminalHost)
        let linkTarget = WaitingAgentTargetResolver.resolveForExecution(
            for: customWithHost,
            probeProcess: { pid in probeCount += 1; return liveByPID[pid] },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        if case .sessionLink(let resolved) = linkTarget {
            expect(resolved.url.absoluteString == "https://agents.example.com/run/99"
                   && linkTarget.buttonTitle == "Open session"
                   && linkTarget.requiresConfirmation
                   && probeCount == 0,
                   "verified custom link must resolve first without probing any process, probes=\(probeCount)", &problems)
        } else {
            problems.append("expected .sessionLink first in choice order, got \(linkTarget)")
        }

        // 1b. Built-in adapter ignores any sessionLink and resolves to the verified running host app.
        let builtInItem = AgentAttentionItem(
            id: "b1",
            sessionKey: AgentSessionKey(adapterID: "claude-code", provider: "claude-code",
                                        mode: .cliInteractive, sourceInstance: "s1", sessionID: "2"),
            adapterID: "claude-code",
            providerDisplayName: "Claude Code",
            mode: .cliInteractive,
            workspaceName: "Daybook",
            workspacePath: "/tmp/work/Daybook",
            primaryWaitKind: .approval,
            pendingCount: 1,
            waitingSince: at(0),
            sessionLink: customLink,
            host: terminalHost)
        var probedPIDs: [Int32] = []
        let appTarget = WaitingAgentTargetResolver.resolveForExecution(
            for: builtInItem,
            probeProcess: { pid in probedPIDs.append(pid); return liveByPID[pid] },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        if case .app(let app) = appTarget {
            expect(app.bundleID == "com.apple.Terminal"
                   && app.process == terminalHost.process
                   && appTarget.buttonTitle == "Open Terminal"
                   && !appTarget.requiresConfirmation
                   && probedPIDs == [2100],
                   "built-in host must probe only PID 2100 and label 'Open Terminal', got \(appTarget) probed=\(probedPIDs)",
                   &problems)
        } else {
            problems.append("expected .app for built-in host, got \(appTarget)")
        }

        // 1c. T3 Code host brings T3 Code forward (no unconfirmed deep link fabricated).
        let t3Item = AgentAttentionItem(
            id: "t3-1",
            sessionKey: AgentSessionKey(adapterID: "codex-app-server", provider: "codex",
                                        mode: .appServer, sourceInstance: "t3", sessionID: "thread-1"),
            adapterID: "codex-app-server",
            providerDisplayName: "Codex",
            mode: .appServer,
            workspaceName: "Daybook",
            workspacePath: "/tmp/Daybook",
            primaryWaitKind: .approval,
            pendingCount: 1,
            waitingSince: at(0),
            sessionLink: nil,
            host: t3Host)
        let t3Target = WaitingAgentTargetResolver.resolveForExecution(
            for: t3Item,
            probeProcess: { liveByPID[$0] },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        expect(t3Target.buttonTitle == "Open T3 Code",
               "T3 Code host must bring T3 Code forward as 'Open T3 Code', got \(String(describing: t3Target.buttonTitle))",
               &problems)

        // 1d. No host evidence -> .none (never guesses from provider name).
        let noHostItem = AgentAttentionItem(
            id: "none-1",
            sessionKey: AgentSessionKey(adapterID: "claude-code", provider: "claude-code",
                                        mode: .cliInteractive, sourceInstance: "s1", sessionID: "no-host"),
            adapterID: "claude-code",
            providerDisplayName: "Claude Code",
            mode: .cliInteractive,
            workspaceName: "Daybook",
            workspacePath: "/tmp/work/Daybook",
            primaryWaitKind: .approval,
            pendingCount: 1,
            waitingSince: at(0),
            sessionLink: nil,
            host: nil)
        let noneTarget = WaitingAgentTargetResolver.resolveForExecution(
            for: noHostItem,
            probeProcess: { liveByPID[$0] },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        expect(noneTarget == .none && noneTarget.buttonTitle == nil,
               "missing host evidence must yield .none with no button, got \(noneTarget)", &problems)

        return problems
    }

    // MARK: - 2. Exact microsecond start time, PID reuse, and no bundle-ID prefix matching

    private static func exactMicrosecondStartTimeAndNoPrefixMatch() -> [String] {
        var problems: [String] = []
        let storedHost = makeHost(pid: 3000, sec: baseSec, usec: baseUsec,
                                  bundleID: "com.apple.Terminal", appName: "Terminal")
        let item = AgentAttentionItem(
            id: "p1",
            sessionKey: AgentSessionKey(adapterID: "claude-code", provider: "claude-code",
                                        mode: .cliInteractive, sourceInstance: "s1", sessionID: "p1"),
            adapterID: "claude-code",
            providerDisplayName: "Claude Code",
            mode: .cliInteractive,
            workspaceName: "Daybook",
            workspacePath: "/tmp/Daybook",
            primaryWaitKind: .approval,
            pendingCount: 1,
            waitingSince: at(0),
            sessionLink: nil,
            host: storedHost)

        // 2a. Exact microsecond match succeeds and passes the stored identity forward.
        let exactLive = LiveHostProcess(identity: storedHost.process, bundleID: "com.apple.Terminal", localizedName: "Terminal")
        let exactTarget = WaitingAgentTargetResolver.resolveForExecution(
            for: item, probeProcess: { $0 == 3000 ? exactLive : nil }, ownPID: ownPID, ownBundleID: ownBundleID)
        if case .app(let verified) = exactTarget {
            expect(verified.process == storedHost.process,
                   "resolved app target must pass stored process identity", &problems)
        } else {
            problems.append("exact microsecond match should resolve to .app, got \(exactTarget)")
        }

        // 2b. Reused PID only 1 microsecond newer -> REFUSED (zero tolerance!).
        let plusOneUsec = AgentProcessIdentity(pid: 3000, startTimeSec: baseSec, startTimeUsec: baseUsec + 1)!
        let reusedPlusOne = LiveHostProcess(identity: plusOneUsec, bundleID: "com.apple.Terminal", localizedName: "Terminal")
        expect(WaitingAgentTargetResolver.resolveForExecution(
            for: item, probeProcess: { $0 == 3000 ? reusedPlusOne : nil }, ownPID: ownPID, ownBundleID: ownBundleID) == .none,
               "PID reused 1 microsecond later must be refused", &problems)

        // 2c. Reused PID 1 microsecond earlier -> REFUSED.
        let minusOneUsec = AgentProcessIdentity(pid: 3000, startTimeSec: baseSec, startTimeUsec: baseUsec - 1)!
        let reusedMinusOne = LiveHostProcess(identity: minusOneUsec, bundleID: "com.apple.Terminal", localizedName: "Terminal")
        expect(WaitingAgentTargetResolver.resolveForExecution(
            for: item, probeProcess: { $0 == 3000 ? reusedMinusOne : nil }, ownPID: ownPID, ownBundleID: ownBundleID) == .none,
               "PID with birth time 1 microsecond earlier must be refused", &problems)

        // 2d. Same birth time, different bundle ID -> REFUSED.
        let differentBundle = LiveHostProcess(identity: storedHost.process, bundleID: "com.apple.Safari", localizedName: "Safari")
        expect(WaitingAgentTargetResolver.resolveForExecution(
            for: item, probeProcess: { $0 == 3000 ? differentBundle : nil }, ownPID: ownPID, ownBundleID: ownBundleID) == .none,
               "different bundle ID on same PID must be refused", &problems)

        // 2e. Quit / missing or terminated process -> REFUSED.
        expect(WaitingAgentTargetResolver.resolveForExecution(
            for: item, probeProcess: { _ in nil }, ownPID: ownPID, ownBundleID: ownBundleID) == .none,
               "quit process must resolve to .none", &problems)
        let terminated = LiveHostProcess(identity: storedHost.process, bundleID: "com.apple.Terminal",
                                         localizedName: "Terminal", isRegularApp: true, isTerminated: true)
        expect(WaitingAgentTargetResolver.resolveForExecution(
            for: item, probeProcess: { $0 == 3000 ? terminated : nil }, ownPID: ownPID, ownBundleID: ownBundleID) == .none,
               "terminated process must resolve to .none", &problems)

        // 2f. Process tree walking: regular parent resolves; tmux/launchd orphan (parent 1) gives nil;
        //     bundle-ID prefix match is NOT used for waiting agents while OwningApp.resolve keeps it!
        let regularTree: [Int32: ProcessInfoLite] = [
            5000: ProcessInfoLite(pid: 5000, parent: 5001, bundleID: nil, isRegularApp: false),
            5001: ProcessInfoLite(pid: 5001, parent: 5002, bundleID: nil, isRegularApp: false),
            5002: ProcessInfoLite(pid: 5002, parent: 1, bundleID: "com.apple.Terminal", isRegularApp: true),
            5010: ProcessInfoLite(pid: 5010, parent: 5011, bundleID: nil, isRegularApp: false),
            5011: ProcessInfoLite(pid: 5011, parent: 1, bundleID: nil, isRegularApp: false), // tmux/ssh under launchd
            5020: ProcessInfoLite(pid: 5020, parent: 1, bundleID: "com.apple.Terminal.helper", isRegularApp: false),
        ]
        let ownerID = AgentProcessIdentity(pid: 5002, startTimeSec: baseSec, startTimeUsec: baseUsec)!
        let resolvedRegular = WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5000,
            lookup: { regularTree[$0] },
            processIdentity: { $0 == 5002 ? ownerID : nil },
            appName: { $0 == 5002 ? "Terminal" : nil },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        expect(resolvedRegular?.bundleID == "com.apple.Terminal"
               && resolvedRegular?.process == ownerID
               && resolvedRegular?.appName == "Terminal",
               "parent chain reaching Terminal must resolve exact host, got \(String(describing: resolvedRegular))", &problems)

        let resolvedTmux = WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5010,
            lookup: { regularTree[$0] },
            processIdentity: { _ in ownerID },
            appName: { _ in "Terminal" },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        expect(resolvedTmux == nil,
               "peer whose parent chain stops at launchd (tmux/ssh) must return nil", &problems)

        // Orphaned helper with matching bundle-ID prefix: OwningApp.resolve still works for other callers,
        // but resolveHostFromProcessTree MUST NOT match by bundle-ID prefix!
        expect(OwningApp.resolve(regularTree[5020]!, lookup: { regularTree[$0] }, runningApps: ["com.apple.Terminal"]) == "com.apple.Terminal",
               "OwningApp.resolve must preserve bundle-ID prefix behaviour for existing callers", &problems)
        let resolvedPrefix = WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5020,
            lookup: { regularTree[$0] },
            processIdentity: { _ in ownerID },
            appName: { _ in "Terminal" },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        expect(resolvedPrefix == nil,
               "waiting-agent host resolution must not match by bundle-ID prefix", &problems)

        return problems
    }

    // MARK: - 3. Conflicting hosts bound to a wait

    private static func conflictingHostsBoundToWait() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value })

        let hostA = makeHost(pid: 4100, sec: baseSec, usec: 10, bundleID: "com.apple.Terminal", appName: "Terminal")
        let hostB = makeHost(pid: 4200, sec: baseSec, usec: 20, bundleID: "com.googlecode.iterm2", appName: "iTerm2")
        let caps = AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: true)

        func makeEvent(_ type: AgentEventType, minute: Double, host: AgentHostEvidence?,
                       adapterID: String = "codex-app-server", provider: String = "codex",
                       sessionID: String = "conflict-sess", requestID: String? = "r1",
                       link: AgentSessionLink? = nil) -> AgentActivityEvent {
            AgentActivityEvent(
                schemaVersion: 1, provider: provider, providerDisplayName: "Codex",
                adapterID: adapterID, mode: .appServer, sourceInstance: "s1",
                sessionID: sessionID, turnID: nil, requestID: requestID,
                eventType: type, waitKind: type == .waitOpened ? .approval : nil,
                resolution: type == .waitResolved ? .approved : nil, endReason: nil,
                timestamp: at(minute), eventID: "evt-\(sessionID)-\(minute)-\(type.rawValue)",
                workspace: nil, sessionLink: link, capabilities: caps, host: host)
        }

        // Open wait from host A -> bound to host A.
        engine.ingest(makeEvent(.waitOpened, minute: 1, host: hostA))
        expect(engine.attentionItems.first?.host == hostA,
               "open wait should bind to its proven peer host A", &problems)

        // Later connection claiming the same session with different proven host B -> conflicted (no app button!).
        engine.ingest(makeEvent(.heartbeat, minute: 2, host: hostB))
        expect(engine.attentionItems.count == 1 && engine.attentionItems.first?.host == nil,
               "conflicting host on an open wait must clear the app button instead of replacing host A, got \(String(describing: engine.attentionItems.first?.host))",
               &problems)

        // Another event from host A while still waiting must NOT clear the conflict.
        engine.ingest(makeEvent(.heartbeat, minute: 3, host: hostA))
        expect(engine.attentionItems.first?.host == nil,
               "conflicted wait host must stay conflicted until the wait closes", &problems)

        // Custom-tool session link remains available even when peer hosts conflict.
        let customLink = AgentSessionLink(url: "https://acme.example.com/s/1", label: "Open session")
        engine.ingest(makeEvent(.waitOpened, minute: 4, host: hostA,
                                adapterID: AgentAdapterRegistry.customAdapterID, provider: "acme",
                                sessionID: "custom-conflict", requestID: "rc1", link: customLink))
        engine.ingest(makeEvent(.heartbeat, minute: 5, host: hostB,
                                adapterID: AgentAdapterRegistry.customAdapterID, provider: "acme",
                                sessionID: "custom-conflict", requestID: nil, link: customLink))
        if let customItem = engine.attentionItems.first(where: { $0.sessionKey.sessionID == "custom-conflict" }) {
            let target = WaitingAgentTargetResolver.displayTarget(for: customItem, ownPID: ownPID, ownBundleID: ownBundleID)
            expect(customItem.host == nil && target.buttonTitle == "Open session",
                   "conflicting hosts clear app host while preserving verified custom-tool link, got \(target)", &problems)
        } else {
            problems.append("custom-conflict waiting item missing")
        }

        return problems
    }

    // MARK: - 4. Several waiting agents, zero background probing, & session isolation

    private static func severalWaitingAgentsAndSessionIsolation() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-waiting-multi-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let engine = makeEngine(clock, defaults: defaults)
            engine.start(workType: .deepWork, intent: "Refactor parser")
            let initialRecordID = engine.activeRecordID
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            let prefs = AgentActivityPreferences(defaults: defaults)
            prefs.setEnabled(true, for: "claude-code")
            prefs.setEnabled(true, for: "codex-app-server")
            let model = AgentActivityModel(
                preferences: prefs,
                archive: AgentActivityArchive(directory: SelfTest.scratchDirectory()),
                socketURL: nil, startsReceiver: false, now: { clock.value })

            let termHost = makeHost(pid: 6100, sec: baseSec, usec: 100, bundleID: "com.apple.Terminal", appName: "Terminal")
            let cursorHost = makeHost(pid: 6200, sec: baseSec, usec: 200, bundleID: "com.todesktop.230313mzl4w4u92", appName: "Cursor")
            let liveByPID: [Int32: LiveHostProcess] = [
                6100: LiveHostProcess(identity: termHost.process, bundleID: termHost.bundleID, localizedName: "Terminal"),
                6200: LiveHostProcess(identity: cursorHost.process, bundleID: cursorHost.bundleID, localizedName: "Cursor"),
            ]
            var probedPIDs: [Int32] = []
            var openedApps: [WaitingAgentTarget.VerifiedHostApp] = []
            store.waitingAgentEnvironment = WaitingAgentEnvironment(
                probeProcess: { pid in probedPIDs.append(pid); return liveByPID[pid] },
                openApp: { app in openedApps.append(app); return true },
                openConfirmedURL: { _ in false },
                ownPID: ownPID,
                ownBundleID: ownBundleID)
            store.attach(agentActivity: model)

            let newerEvent = AgentActivityEvent(
                schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
                adapterID: "codex-app-server", mode: .appServer, sourceInstance: "cursor",
                sessionID: "sess-newer", turnID: nil, requestID: "r-new",
                eventType: .waitOpened, waitKind: .input, resolution: nil, endReason: nil,
                timestamp: at(5), eventID: "e-new", workspace: AgentWorkspace(path: "/tmp/backend"),
                sessionLink: nil,
                capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: true),
                host: cursorHost)
            let olderEvent = AgentActivityEvent(
                schemaVersion: 1, provider: "claude-code", providerDisplayName: "Claude Code",
                adapterID: "claude-code", mode: .cliInteractive, sourceInstance: "term",
                sessionID: "sess-older", turnID: nil, requestID: "r-old",
                eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
                timestamp: at(1), eventID: "e-old", workspace: AgentWorkspace(path: "/tmp/frontend"),
                sessionLink: nil,
                capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: false),
                host: termHost)

            model.ingest(newerEvent)
            model.ingest(olderEvent)
            store.refresh()
            _ = store.agentAttentionItems.map { store.waitingAgentTarget(for: $0) }

            // Zero process inspection during ingest, refresh, or displayTarget projection!
            expect(probedPIDs.isEmpty,
                   "ingest, refresh, and view target reads must never inspect processes, probed=\(probedPIDs)", &problems)
            expect(store.agentAttentionItems.map(\.sessionKey.sessionID) == ["sess-older", "sess-newer"],
                   "longest wait must come first, got \(store.agentAttentionItems.map(\.sessionKey.sessionID))", &problems)

            // Clicking the second row probes ONLY PID 6200 and opens Cursor with its stored identity.
            let secondOutcome = store.openWaitingAgent(sessionKey: newerEvent.sessionKey)
            expect({
                if case .opened(.app(let app)) = secondOutcome { return app.process == cursorHost.process }
                return false
            }(), "second row must open its own Cursor host, got \(secondOutcome)", &problems)
            expect(probedPIDs == [6200], "clicking second row must probe only PID 6200, got \(probedPIDs)", &problems)

            // Clicking the first row probes ONLY PID 6100 and opens Terminal.
            probedPIDs.removeAll()
            let firstOutcome = store.openWaitingAgent(sessionKey: olderEvent.sessionKey)
            expect({
                if case .opened(.app(let app)) = firstOutcome { return app.process == termHost.process }
                return false
            }(), "first row must open its own Terminal host, got \(firstOutcome)", &problems)
            expect(probedPIDs == [6100], "clicking first row must probe only PID 6100, got \(probedPIDs)", &problems)

            // Global shortcut picks the longest-waiting agent (Terminal / sess-older).
            probedPIDs.removeAll()
            let shortcutOutcome = store.openLongestWaitingAgent()
            expect({
                if case .opened(.app(let app)) = shortcutOutcome { return app.process == termHost.process }
                return false
            }(), "openLongestWaitingAgent must pick the longest-waiting agent, got \(shortcutOutcome)", &problems)
            expect(probedPIDs == [6100] && openedApps.count == 3,
                   "shortcut probes only longest-wait PID 6100; got probed=\(probedPIDs) opens=\(openedApps.count)", &problems)

            // Opening NEVER alters the user's running session or resolves agent waits.
            expect(engine.state == .running
                   && engine.activeRecordID == initialRecordID
                   && store.agentAttentionItems.count == 2,
                   "opening waiting agents must never alter the user's focus session or resolve agent waits", &problems)

            return problems
        }
    }

    // MARK: - 5. Wait resolved before click & named Session menu target disappearing

    private static func waitResolvedAndNamedMenuDisappeared() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-waiting-race-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let engine = makeEngine(clock, defaults: defaults)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let prefs = AgentActivityPreferences(defaults: defaults)
            prefs.setEnabled(true, for: "claude-code")
            prefs.setEnabled(true, for: "codex-app-server")
            prefs.setEnabled(true, for: AgentAdapterRegistry.customAdapterID)
            let model = AgentActivityModel(
                preferences: prefs,
                archive: AgentActivityArchive(directory: SelfTest.scratchDirectory()),
                socketURL: nil, startsReceiver: false, now: { clock.value })

            let termHost = makeHost(pid: 7100, sec: baseSec, usec: 1, bundleID: "com.apple.Terminal", appName: "Terminal")
            let cursorHost = makeHost(pid: 7200, sec: baseSec, usec: 2, bundleID: "com.todesktop.230313mzl4w4u92", appName: "Cursor")
            let liveByPID: [Int32: LiveHostProcess] = [
                7100: LiveHostProcess(identity: termHost.process, bundleID: termHost.bundleID, localizedName: "Terminal"),
                7200: LiveHostProcess(identity: cursorHost.process, bundleID: cursorHost.bundleID, localizedName: "Cursor"),
            ]
            var openedAppCount = 0
            var openedURLCount = 0
            store.waitingAgentEnvironment = WaitingAgentEnvironment(
                probeProcess: { liveByPID[$0] },
                openApp: { _ in openedAppCount += 1; return true },
                openConfirmedURL: { _ in openedURLCount += 1; return true },
                ownPID: ownPID,
                ownBundleID: ownBundleID)
            store.attach(agentActivity: model)

            // Two waiting agents: Terminal (older) and Cursor (newer).
            let termWait = AgentActivityEvent(
                schemaVersion: 1, provider: "claude-code", providerDisplayName: "Claude Code",
                adapterID: "claude-code", mode: .cliInteractive, sourceInstance: "s1",
                sessionID: "race-term", turnID: nil, requestID: "req-1",
                eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
                timestamp: at(1), eventID: "race-open-1", workspace: nil, sessionLink: nil,
                capabilities: AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: false),
                host: termHost)
            let cursorWait = AgentActivityEvent(
                schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
                adapterID: "codex-app-server", mode: .appServer, sourceInstance: "s2",
                sessionID: "race-cursor", turnID: nil, requestID: "req-2",
                eventType: .waitOpened, waitKind: .input, resolution: nil, endReason: nil,
                timestamp: at(2), eventID: "race-open-2", workspace: nil, sessionLink: nil,
                capabilities: AgentCapabilities(provenWaitKinds: [.input], supportsParallelRequests: true),
                host: cursorHost)
            model.ingest(termWait)
            model.ingest(cursorWait)

            // Capture what the Session menu named ("Open Terminal" for race-term) while both are waiting.
            guard let menuAction = store.primaryNamedWaitingAgentAction else {
                return ["expected primaryNamedWaitingAgentAction before resolution"]
            }
            expect(menuAction.sessionKey == termWait.sessionKey && menuAction.buttonTitle == "Open Terminal",
                   "Session menu should name the longest-waiting Terminal session, got \(menuAction)", &problems)

            // The Terminal wait resolves while Cursor is STILL waiting!
            var resolveTerm = termWait
            resolveTerm.eventType = .waitResolved
            resolveTerm.waitKind = nil
            resolveTerm.resolution = .approved
            resolveTerm.timestamp = at(3)
            resolveTerm.eventID = "race-resolve-1"
            model.ingest(resolveTerm)

            // Clicking the stale row opens nothing.
            let rowOutcome = store.openWaitingAgent(sessionKey: termWait.sessionKey)
            expect(rowOutcome == .waitAlreadyResolved && openedAppCount == 0,
                   "clicking a resolved row must open nothing, got \(rowOutcome)", &problems)

            // Clicking the named Session menu item ("Open Terminal") MUST DO NOTHING — never jump to Cursor!
            let menuOutcome = store.openNamedWaitingAgent(menuAction)
            expect(menuOutcome == .waitAlreadyResolved && openedAppCount == 0,
                   "clicking a named Session menu item after its wait disappeared must open nothing even when another agent waits, got \(menuOutcome) opens=\(openedAppCount)",
                   &problems)

            // Same race for a custom-tool link confirmation dialog left open while the wait resolves.
            let customWait = AgentActivityEvent(
                schemaVersion: 1, provider: "acme", providerDisplayName: "Acme",
                adapterID: AgentAdapterRegistry.customAdapterID, mode: .remoteCloud, sourceInstance: "c1",
                sessionID: "race-custom", turnID: nil, requestID: "req-c",
                eventType: .waitOpened, waitKind: .review, resolution: nil, endReason: nil,
                timestamp: at(4), eventID: "rc-open", workspace: nil,
                sessionLink: AgentSessionLink(url: "https://acme.example.com/r/1", label: "Open review"),
                capabilities: AgentCapabilities(provenWaitKinds: [.review], supportsParallelRequests: true))
            model.ingest(customWait)
            guard case .needsLinkConfirmation(let pendingLink) = store.openWaitingAgent(sessionKey: customWait.sessionKey) else {
                problems.append("expected custom wait to ask confirmation first")
                return problems
            }
            var resolveCustom = customWait
            resolveCustom.eventType = .waitResolved
            resolveCustom.waitKind = nil
            resolveCustom.resolution = .approved
            resolveCustom.timestamp = at(5)
            resolveCustom.eventID = "rc-resolve"
            model.ingest(resolveCustom)

            expect(!store.confirmOpenWaitingAgentLink(pendingLink) && openedURLCount == 0,
                   "confirming custom link after wait resolved must open zero URLs", &problems)

            return problems
        }
    }

    // MARK: - 6. Custom-tool link confirmation kept everywhere

    private static func customToolLinkConfirmationKept() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-waiting-custom-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let engine = makeEngine(clock, defaults: defaults)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let prefs = AgentActivityPreferences(defaults: defaults)
            prefs.setEnabled(true, for: AgentAdapterRegistry.customAdapterID)
            let model = AgentActivityModel(
                preferences: prefs,
                archive: AgentActivityArchive(directory: SelfTest.scratchDirectory()),
                socketURL: nil, startsReceiver: false, now: { clock.value })

            var openedURLs: [URL] = []
            var probeCount = 0
            store.waitingAgentEnvironment = WaitingAgentEnvironment(
                probeProcess: { _ in probeCount += 1; return nil },
                openApp: { _ in false },
                openConfirmedURL: { url in openedURLs.append(url); return true },
                ownPID: ownPID,
                ownBundleID: ownBundleID)
            store.attach(agentActivity: model)

            let customEvent = AgentActivityEvent(
                schemaVersion: 1, provider: "acme", providerDisplayName: "Acme",
                adapterID: AgentAdapterRegistry.customAdapterID, mode: .remoteCloud, sourceInstance: "c1",
                sessionID: "custom-confirm", turnID: nil, requestID: "req-1",
                eventType: .waitOpened, waitKind: .review, resolution: nil, endReason: nil,
                timestamp: at(1), eventID: "cc-1", workspace: nil,
                sessionLink: AgentSessionLink(url: "https://acme.example.com/sessions/7", label: "Open session"),
                capabilities: AgentCapabilities(provenWaitKinds: [.review], supportsParallelRequests: true))
            model.ingest(customEvent)

            let rowOutcome = store.openWaitingAgent(sessionKey: customEvent.sessionKey)
            let shortcutOutcome = store.openLongestWaitingAgent()
            let menuOutcome = store.primaryNamedWaitingAgentAction.map { store.openNamedWaitingAgent($0) }
            expect(openedURLs.isEmpty && probeCount == 0,
                   "row, menu, and shortcut must ask confirmation without opening URL or probing processes", &problems)

            if case .needsLinkConfirmation(let rowLink) = rowOutcome,
               case .needsLinkConfirmation(let shortcutLink) = shortcutOutcome,
               case .needsLinkConfirmation(let menuLink)? = menuOutcome {
                expect(rowLink == shortcutLink && rowLink == menuLink && rowLink.destination == "https://acme.example.com",
                       "all three paths must yield the same verified confirmation link", &problems)
                expect(store.confirmOpenWaitingAgentLink(rowLink) && openedURLs == [rowLink.url],
                       "explicit confirmation opens the verified custom link", &problems)
            } else {
                problems.append("expected .needsLinkConfirmation from all paths")
            }

            return problems
        }
    }

    // MARK: - 7. Optional global shortcut, multi-ID hotkey dispatch & MAS isolation

    private static func globalShortcutMultiIDAndMAS() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-waiting-shortcut-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            expect(persistence.openWaitingAgentShortcut == nil,
                   "openWaitingAgentShortcut must be unset (nil) by default", &problems)

            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            let chordA = GlobalShortcut(keyCode: 0, modifiers: GlobalShortcut.option | GlobalShortcut.command, keyLabel: "A")
            let chordJ = GlobalShortcut(keyCode: 38, modifiers: GlobalShortcut.control | GlobalShortcut.option, keyLabel: "J")
            let badCmdOnly = GlobalShortcut(keyCode: 0, modifiers: GlobalShortcut.command, keyLabel: "A")

            settings.setOpenWaitingAgentShortcut(badCmdOnly)
            expect(settings.openWaitingAgentShortcut == nil && settings.openWaitingAgentShortcutMessage != nil,
                   "Command-only chord must be refused for waiting-agent shortcut", &problems)

            settings.setOpenWaitingAgentShortcut(.standard)
            expect(settings.openWaitingAgentShortcut == nil
                   && settings.openWaitingAgentShortcutMessage?.contains("Start or end a session from any app") == true,
                   "chord already used by session shortcut must be refused", &problems)

            settings.applyOpenWaitingAgentShortcut = { _ in false }
            settings.setOpenWaitingAgentShortcut(chordA)
            expect(settings.openWaitingAgentShortcut == nil
                   && settings.openWaitingAgentShortcutMessage?.contains("⌥⌘A") == true,
                   "chord refused by macOS must not be stored", &problems)

            settings.applyOpenWaitingAgentShortcut = { _ in true }
            settings.setOpenWaitingAgentShortcut(chordA)
            expect(settings.openWaitingAgentShortcut == chordA && settings.openWaitingAgentShortcutMessage == nil,
                   "valid waiting-agent shortcut must persist", &problems)

            settings.applyGlobalShortcut = { _ in true }
            #if MAS_BUILD
            // In MAS_BUILD, the waiting-agent shortcut is hidden so session-shortcut validation MUST ignore it.
            settings.setGlobalShortcut(chordA)
            expect(settings.globalShortcut == chordA && settings.globalShortcutMessage == nil,
                   "MAS_BUILD setGlobalShortcut must ignore hidden openWaitingAgentShortcut preference", &problems)
            #else
            // In Direct builds, session shortcut must refuse a chord bound to the waiting-agent shortcut.
            settings.setGlobalShortcut(chordA)
            expect(settings.globalShortcut == .standard
                   && settings.globalShortcutMessage?.contains("Open the agent that needs you") == true,
                   "session shortcut must refuse chord already bound to waiting-agent shortcut", &problems)
            #endif

            // Swap and Restore Defaults resets both cleanly.
            settings.setGlobalShortcut(chordJ)
            settings.setOpenWaitingAgentShortcut(.standard)
            settings.restoreDefaults(for: .keyboard)
            expect(settings.globalShortcut == .standard && settings.openWaitingAgentShortcut == nil,
                   "Restore Defaults must reset session shortcut to standard and waiting-agent shortcut to nil",
                   &problems)

            // Shortcut with nothing waiting reports briefly and leaves running session untouched.
            let engine = makeEngine(clock, defaults: defaults)
            engine.start(workType: .deepWork, intent: "Writing tests")
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let outcome = store.openLongestWaitingAgent()
            let notice = WaitingAgentShortcutNotice.message(for: .nothingWaiting)
            expect(outcome == .nothingWaiting
                   && notice?.title == "No agent is waiting for you"
                   && engine.state == .running,
                   "shortcut with nothing waiting must say so briefly and leave session running, got \(outcome)", &problems)

            // Both hot-key IDs dispatch to their own action, and removing one keeps the other.
            _ = NSApplication.shared
            var fired: [String] = []
            let first = HotKeyMonitor(hotKeyID: 101, initialShortcut: nil)
            let second = HotKeyMonitor(hotKeyID: 102, initialShortcut: nil)
            defer {
                first.unregister()
                second.unregister()
            }
            _ = first.register(nil) { fired.append("first") }
            _ = second.register(nil) { fired.append("second") }

            HotKeyMonitor.dispatch(id: 101)
            HotKeyMonitor.dispatch(id: 102)
            expect(fired == ["first", "second"],
                   "each hot-key ID must dispatch only to its own handler, got \(fired)", &problems)

            first.unregister()
            HotKeyMonitor.dispatch(id: 101)
            HotKeyMonitor.dispatch(id: 102)
            expect(fired == ["first", "second", "second"],
                   "unregistering hot-key ID 101 must keep ID 102 active and silence ID 101, got \(fired)", &problems)

            second.unregister()
            HotKeyMonitor.dispatch(id: 102)
            expect(fired == ["first", "second", "second"],
                   "unregistering hot-key ID 102 must silence it", &problems)

            // Settings search & MAS boundary.
            let searchHits = SettingsSearchEngine.search("Open the agent that needs you")
            #if MAS_BUILD
            expect(searchHits.isEmpty,
                   "MAS_BUILD must not expose the waiting-agent global shortcut in Settings search", &problems)
            expect(WaitingAgentOpener.probeProcess(pid: ProcessInfo.processInfo.processIdentifier) == nil
                   && WaitingAgentOpener.resolveHostProcess(pid: ProcessInfo.processInfo.processIdentifier) == nil,
                   "MAS_BUILD WaitingAgentOpener must remain inert", &problems)
            #else
            expect(searchHits.first?.entry.id == "keyboard.waitingAgent",
                   "Settings search must find 'Open the agent that needs you' in Keyboard, got \(searchHits.map(\.entry.id))",
                   &problems)
            #endif

            return problems
        }
    }

    // MARK: - 8. Payload-claimed host fields are ignored completely

    private static func payloadHostClaimsIgnored() -> [String] {
        var problems: [String] = []
        let ts = Int(SelfTest.base.timeIntervalSince1970)

        let schemaV1WithClaimedHost = Data(
            "{\"schemaVersion\":1,\"provider\":\"acme\",\"adapterID\":\"custom\",\"mode\":\"cli_interactive\",\"sourceInstance\":\"s1\",\"sessionID\":\"claim-1\",\"eventType\":\"wait_opened\",\"waitKind\":\"approval\",\"timestamp\":\(ts),\"capabilities\":{\"provenWaitKinds\":[\"approval\"]},\"host\":{\"pid\":4100,\"processStartTime\":1700000000,\"bundleID\":\"com.apple.Terminal\",\"appName\":\"Terminal\"}}"
                .utf8)
        if case .success(let events) = AgentAdapterRawEnvelope.normalizeIncoming(schemaV1WithClaimedHost, fallbackTimestamp: SelfTest.base),
           let event = events.first {
            expect(event.host == nil,
                   "schema v1 normalization must ignore any host/PID/bundleID claimed in JSON, got \(String(describing: event.host))",
                   &problems)
        } else {
            problems.append("schema v1 event with extra host object should still normalize cleanly")
        }

        let rawEnvelopeWithClaimedHost = Data(
            "{\"adapter\":\"claude-code\",\"sourceInstance\":\"s1\",\"senderPID\":4100,\"host\":{\"pid\":4100,\"bundleID\":\"com.apple.Terminal\"},\"timestamp\":\(ts),\"payload\":{\"hook_event_name\":\"Notification\",\"notification_type\":\"permission_prompt\",\"session_id\":\"claim-2\"}}"
                .utf8)
        if case .success(let events) = AgentAdapterRawEnvelope.normalizeIncoming(rawEnvelopeWithClaimedHost, fallbackTimestamp: SelfTest.base),
           let event = events.first {
            expect(event.host == nil,
                   "raw envelope normalization must ignore any senderPID or host claimed in JSON, got \(String(describing: event.host))",
                   &problems)
        } else {
            problems.append("raw envelope with extra host/senderPID should still normalize cleanly")
        }

        return problems
    }

    // MARK: - 9. AgentEventReceiver peer-only host resolution (Direct build)

    #if !MAS_BUILD
    private static func receiverPeerOnlyHostResolution() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let sockDir = URL(fileURLWithPath: "/tmp/db-wait-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sockDir) }
        let socketURL = sockDir.appendingPathComponent("a.sock")
        let lock = NSLock()
        var received: [AgentActivityEvent] = []
        var resolvedPeerPIDs: [Int32] = []

        // Scenario A: payload claims Safari PID 9999, but kernel peer PID resolves to Terminal -> peer wins!
        let peerTerminal = makeHost(pid: 9100, sec: baseSec, usec: baseUsec,
                                    bundleID: "com.apple.Terminal", appName: "Terminal")
        let receiverA = AgentEventReceiver(
            socketURL: socketURL,
            now: { clock.value },
            hostResolver: { pid in
                lock.lock(); resolvedPeerPIDs.append(pid); lock.unlock()
                return pid == ProcessInfo.processInfo.processIdentifier ? peerTerminal : nil
            },
            onEvents: { events in
                lock.lock(); received.append(contentsOf: events); lock.unlock()
            })
        guard receiverA.start() else { return ["failed to start AgentEventReceiver A"] }
        let spoofFrame = Data(
            "{\"schemaVersion\":1,\"provider\":\"acme\",\"adapterID\":\"custom\",\"mode\":\"cli_interactive\",\"sourceInstance\":\"s1\",\"sessionID\":\"rx-1\",\"eventType\":\"wait_opened\",\"waitKind\":\"approval\",\"timestamp\":\(Int(clock.value.timeIntervalSince1970)),\"capabilities\":{\"provenWaitKinds\":[\"approval\"]},\"host\":{\"bundleID\":\"com.apple.Safari\",\"pid\":9999,\"processStartTime\":1700000000,\"appName\":\"Safari\"}}"
                .utf8)
        sendOneFrame(to: socketURL.path, data: spoofFrame)
        let deadlineA = Date().addingTimeInterval(2.0)
        while Date() < deadlineA {
            lock.lock(); let count = received.count; lock.unlock()
            if count >= 1 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        receiverA.stop()

        lock.lock()
        let eventsA = received
        let peerPIDsA = resolvedPeerPIDs
        received.removeAll()
        resolvedPeerPIDs.removeAll()
        lock.unlock()
        expect(peerPIDsA == [ProcessInfo.processInfo.processIdentifier]
               && eventsA.count == 1
               && eventsA[0].host == peerTerminal,
               "claimed PID in payload must have no effect; kernel peer PID must win, got host=\(String(describing: eventsA.first?.host)) pids=\(peerPIDsA)",
               &problems)

        // Scenario B: peer cannot reach a regular app (hostResolver returns nil) -> event is kept, host is nil, no button!
        let receiverB = AgentEventReceiver(
            socketURL: socketURL,
            now: { clock.value },
            hostResolver: { _ in nil },
            onEvents: { events in
                lock.lock(); received.append(contentsOf: events); lock.unlock()
            })
        guard receiverB.start() else { return ["failed to start AgentEventReceiver B"] }
        sendOneFrame(to: socketURL.path, data: spoofFrame)
        let deadlineB = Date().addingTimeInterval(2.0)
        while Date() < deadlineB {
            lock.lock(); let count = received.count; lock.unlock()
            if count >= 1 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        receiverB.stop()

        lock.lock(); let eventsB = received; lock.unlock()
        expect(eventsB.count == 1 && eventsB[0].host == nil,
               "unavailable peer must keep the event with host == nil and offer no button, got \(String(describing: eventsB.first?.host))",
               &problems)

        if let itemEvent = eventsB.first {
            let engine = AgentActivityEngine(now: { clock.value })
            engine.ingest(itemEvent)
            if let waitItem = engine.attentionItems.first {
                let target = WaitingAgentTargetResolver.displayTarget(for: waitItem, ownPID: ownPID, ownBundleID: ownBundleID)
                expect(target == .none && target.buttonTitle == nil,
                       "unavailable peer must produce no Open button, got \(target)", &problems)
            } else {
                problems.append("event with unavailable peer should still create an attention item")
            }
        }

        // Scenario C: unconnected/unavailable peer descriptor yields nil peer PID.
        let unconnectedFD = socket(AF_UNIX, SOCK_STREAM, 0)
        if unconnectedFD >= 0 {
            defer { close(unconnectedFD) }
            expect(AgentEventReceiver.peerPID(of: unconnectedFD) == nil,
                   "unconnected socket must return nil peer PID", &problems)
        }
        expect(AgentEventReceiver.peerPID(of: -1) == nil,
               "invalid socket descriptor must return nil peer PID", &problems)

        return problems
    }

    private static func sendOneFrame(to path: String, data: Data) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < maxLen else { return }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cPtr in
                for (i, b) in bytes.enumerated() { cPtr[i] = CChar(bitPattern: b) }
                cPtr[bytes.count] = 0
            }
        }
        let len = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + bytes.count + 1)
        addr.sun_len = UInt8(len)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) }
        }
        guard rc == 0 else { return }
        var frame = data
        frame.append(UInt8(ascii: "\n"))
        frame.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = write(fd, base, raw.count)
        }
        // Half-close writes to deliver EOF while keeping the kernel peer link alive
        // until AgentEventReceiver accepts and queries LOCAL_PEERPID.
        _ = shutdown(fd, SHUT_WR)
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        _ = poll(&pfd, 1, 500)
    }
    #endif
}
