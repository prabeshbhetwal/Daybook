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
            ("Reused PIDs even 1 microsecond apart, quit apps, prefix-only helpers, root intermediaries, and read consistency",
             exactMicrosecondStartTimeAndNoPrefixMatch),
            ("Hosts belong strictly to one wait: never carried across waits, cleared on disagreement, and clean on the next wait",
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
        suite.append(("Real hook script and codex bridge keep the kernel peer alive across receiver delay and return promptly when a receiver never closes",
                      realSendersKeepPeerAliveAndBoundCloseWait))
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

        // 2f. Process tree walking through the lookup seam:
        //     - regular user parent resolves
        //     - root-owned /usr/bin/login intermediary (readable path OR unreadable path with kernel name "login") resolves Terminal
        //     - any other root process (sshd, spoofed /tmp/login, unreadable non-login) is refused
        //     - non-user connecting peer or non-user final app is refused
        //     - tmux/ssh/launchd orphan (parent 1) gives nil
        //     - bundle-ID prefix match is NOT used for waiting agents while OwningApp.resolve keeps it
        //     - read consistency: peer identity changing or vanishing after the walk gives nil
        let userUID: UInt32 = 501
        func node(_ pid: Int32, parent: Int32?, uid: UInt32 = userUID,
                  sec: UInt64 = baseSec, usec: UInt64 = baseUsec,
                  path: String? = nil, comm: String? = nil,
                  bundleID: String? = nil, appName: String? = nil,
                  isRegular: Bool = false) -> WaitingAgentProcessNode {
            WaitingAgentProcessNode(
                identity: AgentProcessIdentity(pid: pid, startTimeSec: sec, startTimeUsec: usec)!,
                parent: parent,
                ownerUID: uid,
                executablePath: path,
                kernelProcessName: comm,
                bundleID: bundleID,
                appName: appName,
                isRegularApp: isRegular)
        }

        let ownerID = AgentProcessIdentity(pid: 5002, startTimeSec: baseSec, startTimeUsec: baseUsec)!
        let tree: [Int32: WaitingAgentProcessNode] = [
            // Direct user chain: hook (5000) -> shell (5001) -> Terminal (5002)
            5000: node(5000, parent: 5001),
            5001: node(5001, parent: 5002),
            5002: node(5002, parent: nil, bundleID: "com.apple.Terminal", appName: "Terminal", isRegular: true),
            // Apple Terminal chain with readable root /usr/bin/login: hook (5030) -> zsh (5031) -> root /usr/bin/login (5032) -> Terminal (5002)
            5030: node(5030, parent: 5031),
            5031: node(5031, parent: 5032),
            5032: node(5032, parent: 5002, uid: 0, path: "/usr/bin/login", comm: "login"),
            // Apple Terminal chain when proc_pidpath returns EPERM (path == nil) on root login: hook (5040) -> zsh (5041) -> root login (5042) -> Terminal (5002)
            5040: node(5040, parent: 5041),
            5041: node(5041, parent: 5042),
            5042: node(5042, parent: 5002, uid: 0, path: nil, comm: "login"),
            // Refused root intermediary: sshd (readable path)
            5050: node(5050, parent: 5051),
            5051: node(5051, parent: 5002, uid: 0, path: "/usr/sbin/sshd", comm: "sshd"),
            // Refused root intermediary: spoofed path /tmp/login even though comm == "login"
            5060: node(5060, parent: 5061),
            5061: node(5061, parent: 5002, uid: 0, path: "/tmp/login", comm: "login"),
            // Refused root intermediary: unreadable path and comm != "login"
            5070: node(5070, parent: 5071),
            5071: node(5071, parent: 5002, uid: 0, path: nil, comm: "sshd"),
            // Refused: connecting peer is root (must belong to current user)
            5080: node(5080, parent: 5002, uid: 0, path: "/usr/bin/login", comm: "login"),
            // Refused: final regular app belongs to root or another user
            5090: node(5090, parent: 5091),
            5091: node(5091, parent: nil, uid: 0, bundleID: "com.apple.Terminal", appName: "Terminal", isRegular: true),
            5095: node(5095, parent: 5096),
            5096: node(5096, parent: nil, uid: 502, bundleID: "com.apple.Terminal", appName: "Terminal", isRegular: true),
            // tmux / ssh / launchd orphan (parent nil / 1)
            5010: node(5010, parent: 5011),
            5011: node(5011, parent: nil),
            // Orphaned helper with matching bundle-ID prefix
            5020: node(5020, parent: nil, bundleID: "com.apple.Terminal.helper", isRegular: false),
        ]

        let resolvedRegular = WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5000, currentUID: userUID, lookup: { tree[$0] }, ownPID: ownPID, ownBundleID: ownBundleID)
        expect(resolvedRegular?.bundleID == "com.apple.Terminal"
               && resolvedRegular?.process == ownerID
               && resolvedRegular?.appName == "Terminal",
               "parent chain reaching Terminal must resolve exact host, got \(String(describing: resolvedRegular))", &problems)

        // Root /usr/bin/login walk (readable path) -> ACCEPTED
        let resolvedLoginPath = WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5030, currentUID: userUID, lookup: { tree[$0] }, ownPID: ownPID, ownBundleID: ownBundleID)
        expect(resolvedLoginPath?.bundleID == "com.apple.Terminal"
               && resolvedLoginPath?.process == ownerID,
               "root /usr/bin/login intermediary must be walked through to Terminal, got \(String(describing: resolvedLoginPath))",
               &problems)

        // Root login walk when path cannot be read (path == nil, comm == "login") -> ACCEPTED
        let resolvedLoginComm = WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5040, currentUID: userUID, lookup: { tree[$0] }, ownPID: ownPID, ownBundleID: ownBundleID)
        expect(resolvedLoginComm?.bundleID == "com.apple.Terminal"
               && resolvedLoginComm?.process == ownerID,
               "root login intermediary with unreadable path and kernel name 'login' must be walked through to Terminal, got \(String(describing: resolvedLoginComm))",
               &problems)

        // Other root processes -> REFUSED
        expect(WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5050, currentUID: userUID, lookup: { tree[$0] }, ownPID: ownPID, ownBundleID: ownBundleID) == nil,
               "root /usr/sbin/sshd intermediary must be refused", &problems)
        expect(WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5060, currentUID: userUID, lookup: { tree[$0] }, ownPID: ownPID, ownBundleID: ownBundleID) == nil,
               "root intermediary at /tmp/login must be refused even when kernel name is 'login'", &problems)
        expect(WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5070, currentUID: userUID, lookup: { tree[$0] }, ownPID: ownPID, ownBundleID: ownBundleID) == nil,
               "root intermediary with unreadable path and kernel name 'sshd' must be refused", &problems)
        expect(WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5080, currentUID: userUID, lookup: { tree[$0] }, ownPID: ownPID, ownBundleID: ownBundleID) == nil,
               "root-owned connecting peer must be refused", &problems)
        expect(WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5090, currentUID: userUID, lookup: { tree[$0] }, ownPID: ownPID, ownBundleID: ownBundleID) == nil,
               "root-owned final regular app must be refused", &problems)
        expect(WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5095, currentUID: userUID, lookup: { tree[$0] }, ownPID: ownPID, ownBundleID: ownBundleID) == nil,
               "other-user final regular app must be refused", &problems)

        // tmux / launchd orphan -> REFUSED
        expect(WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5010, currentUID: userUID, lookup: { tree[$0] }, ownPID: ownPID, ownBundleID: ownBundleID) == nil,
               "peer whose parent chain stops at launchd (tmux/ssh) must return nil", &problems)

        // Orphaned helper with matching bundle-ID prefix: OwningApp.resolve still works for other callers,
        // but resolveHostFromProcessTree MUST NOT match by bundle-ID prefix!
        let legacyLite = ProcessInfoLite(pid: 5020, parent: 1, bundleID: "com.apple.Terminal.helper", isRegularApp: false)
        expect(OwningApp.resolve(legacyLite, lookup: { _ in nil }, runningApps: ["com.apple.Terminal"]) == "com.apple.Terminal",
               "OwningApp.resolve must preserve bundle-ID prefix behaviour for existing callers", &problems)
        expect(WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5020, currentUID: userUID, lookup: { tree[$0] }, ownPID: ownPID, ownBundleID: ownBundleID) == nil,
               "waiting-agent host resolution must not match by bundle-ID prefix", &problems)

        // Read consistency: if the peer's start time changes by 1 us or the peer exits during the walk -> REFUSED!
        var peerReads = 0
        let changedDuringWalk = WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5000,
            currentUID: userUID,
            lookup: { pid in
                if pid == 5000 {
                    peerReads += 1
                    return peerReads == 1
                        ? node(5000, parent: 5001, sec: baseSec, usec: baseUsec)
                        : node(5000, parent: 5001, sec: baseSec, usec: baseUsec + 1)
                }
                return tree[pid]
            },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        expect(changedDuringWalk == nil && peerReads == 2,
               "peer whose identity changed by 1 us during the walk must yield nil, got \(String(describing: changedDuringWalk)) reads=\(peerReads)",
               &problems)

        var vanishReads = 0
        let vanishedDuringWalk = WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5000,
            currentUID: userUID,
            lookup: { pid in
                if pid == 5000 {
                    vanishReads += 1
                    return vanishReads == 1 ? node(5000, parent: 5001) : nil
                }
                return tree[pid]
            },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        expect(vanishedDuringWalk == nil && vanishReads == 2,
               "peer that exited before post-walk confirmation must yield nil, got \(String(describing: vanishedDuringWalk)) reads=\(vanishReads)",
               &problems)

        return problems
    }

    // MARK: - 3. Hosts belong strictly to one wait

    private static func conflictingHostsBoundToWait() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value })

        let hostA = makeHost(pid: 4100, sec: baseSec, usec: 10, bundleID: "com.apple.Terminal", appName: "Terminal")
        let hostB = makeHost(pid: 4200, sec: baseSec, usec: 20, bundleID: "com.googlecode.iterm2", appName: "iTerm2")
        let caps = AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: true)

        func makeEvent(_ type: AgentEventType, minute: Double, host: AgentHostEvidence?,
                       adapterID: String = "codex-app-server", provider: String = "codex",
                       sessionID: String = "wait-scope-sess", requestID: String? = "r1",
                       link: AgentSessionLink? = nil) -> AgentActivityEvent {
            AgentActivityEvent(
                schemaVersion: 1, provider: provider, providerDisplayName: "Codex",
                adapterID: adapterID, mode: .appServer, sourceInstance: "s1",
                sessionID: sessionID, turnID: nil, requestID: requestID,
                eventType: type, waitKind: type == .waitOpened ? .approval : nil,
                resolution: type == .waitResolved ? .approved : nil, endReason: nil,
                timestamp: at(minute), eventID: "evt-\(sessionID)-\(minute)-\(type.rawValue)-\(requestID ?? "none")",
                workspace: nil, sessionLink: link, capabilities: caps, host: host)
        }

        // Case 1: Session events with host A must NEVER carry a host into a wait that opens with nil host!
        engine.ingest(makeEvent(.sessionStarted, minute: 0, host: hostA, requestID: nil))
        engine.ingest(makeEvent(.working, minute: 1, host: hostA, requestID: nil))
        engine.ingest(makeEvent(.waitOpened, minute: 2, host: nil, requestID: "r-unproven"))
        expect(engine.attentionItems.count == 1 && engine.attentionItems.first?.host == nil,
               "wait opened with no peer proof must offer no button even when earlier session events had host A, got \(String(describing: engine.attentionItems.first?.host))",
               &problems)
        // A late heartbeat with host A while that unproven wait is open must not retroactively attach a host.
        engine.ingest(makeEvent(.heartbeat, minute: 3, host: hostA, requestID: nil))
        expect(engine.attentionItems.first?.host == nil,
               "later event must not attach a host to a wait that opened without proof", &problems)
        engine.ingest(makeEvent(.waitResolved, minute: 4, host: hostA, requestID: "r-unproven"))

        // Also: an earlier wait's proven host A must NEVER carry into a later wait that opens with nil host!
        engine.ingest(makeEvent(.waitOpened, minute: 5, host: hostA, requestID: "r-proven-1"))
        expect(engine.attentionItems.first?.host == hostA,
               "wait with its own proven host A should expose host A", &problems)
        engine.ingest(makeEvent(.waitResolved, minute: 6, host: hostA, requestID: "r-proven-1"))
        engine.ingest(makeEvent(.waitOpened, minute: 7, host: nil, requestID: "r-unproven-2"))
        expect(engine.attentionItems.first?.host == nil,
               "next wait with no proof must offer no button instead of carrying host A from the earlier wait, got \(String(describing: engine.attentionItems.first?.host))",
               &problems)
        engine.ingest(makeEvent(.waitResolved, minute: 8, host: nil, requestID: "r-unproven-2"))

        // Case 2: Disagreement within an open wait removes the button until that wait ends.
        engine.ingest(makeEvent(.waitOpened, minute: 9, host: hostA, requestID: "r-conflict"))
        expect(engine.attentionItems.first?.host == hostA,
               "open wait should bind to its proven peer host A", &problems)
        engine.ingest(makeEvent(.heartbeat, minute: 10, host: hostB, requestID: nil))
        expect(engine.attentionItems.count == 1 && engine.attentionItems.first?.host == nil,
               "conflicting host within an open wait must clear the app button, got \(String(describing: engine.attentionItems.first?.host))",
               &problems)
        engine.ingest(makeEvent(.heartbeat, minute: 11, host: hostA, requestID: nil))
        expect(engine.attentionItems.first?.host == nil,
               "conflicted wait host must stay conflicted until the wait closes", &problems)
        engine.ingest(makeEvent(.waitResolved, minute: 12, host: hostA, requestID: "r-conflict"))

        // Case 3: Next wait starts clean even after an earlier wait conflicted!
        engine.ingest(makeEvent(.waitOpened, minute: 13, host: hostB, requestID: "r-clean-next"))
        expect(engine.attentionItems.count == 1 && engine.attentionItems.first?.host == hostB,
               "next wait after a conflicted wait must start clean with its own proven host B, got \(String(describing: engine.attentionItems.first?.host))",
               &problems)
        engine.ingest(makeEvent(.waitResolved, minute: 14, host: hostB, requestID: "r-clean-next"))

        // Case 4: Parallel requests. One without proof never borrows the app of
        // another that has been answered; one with its own proof keeps its button.
        for (session, secondHost) in [("parallel-unproven", nil), ("parallel-proven", hostA)] as [(String, AgentHostEvidence?)] {
            func hostShown() -> AgentHostEvidence? {
                engine.attentionItems.first { $0.sessionKey.sessionID == session }?.host
            }
            engine.ingest(makeEvent(.waitOpened, minute: 15, host: hostA, sessionID: session, requestID: "p-1"))
            engine.ingest(makeEvent(.waitOpened, minute: 16, host: secondHost, sessionID: session, requestID: "p-2"))
            expect(hostShown() == hostA, "\(session): the first request's own app must show while it waits", &problems)
            engine.ingest(makeEvent(.waitResolved, minute: 17, host: hostA, sessionID: session, requestID: "p-1"))
            expect(engine.attentionItems.contains { $0.sessionKey.sessionID == session },
                   "\(session): the second request must still wait", &problems)
            expect(hostShown() == secondHost,
                   "\(session): after the first answer expected \(String(describing: secondHost)), got \(String(describing: hostShown()))",
                   &problems)
            engine.ingest(makeEvent(.waitResolved, minute: 18, host: hostA, sessionID: session, requestID: "p-2"))
        }

        // Custom-tool session link remains available even when peer hosts disagree within an open wait.
        let customLink = AgentSessionLink(url: "https://acme.example.com/s/1", label: "Open session")
        engine.ingest(makeEvent(.waitOpened, minute: 15, host: hostA,
                                adapterID: AgentAdapterRegistry.customAdapterID, provider: "acme",
                                sessionID: "custom-conflict", requestID: "rc1", link: customLink))
        engine.ingest(makeEvent(.heartbeat, minute: 16, host: hostB,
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

            // The same session waits again from another app. The old menu item opens
            // nothing, and must not cost the new wait its Open button.
            var movedWait = termWait
            movedWait.requestID = "req-1b"
            movedWait.timestamp = at(3.5)
            movedWait.eventID = "race-open-1b"
            movedWait.host = cursorHost
            model.ingest(movedWait)
            _ = store.openNamedWaitingAgent(menuAction)
            let offered = store.agentAttentionItems.filter { store.waitingAgentTarget(for: $0).buttonTitle == "Open Cursor" }
            expect(openedAppCount == 0 && offered.count == 2,
                   "an outdated menu item took the Open button from \(2 - offered.count) waiting agents, opens=\(openedAppCount)",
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

            // Parking work has a chord of its own, and neither takes the other's.
            settings.applyParkGlobalShortcut = { _ in true }
            settings.setParkGlobalShortcut(chordJ)
            settings.setOpenWaitingAgentShortcut(chordJ)
            expect(settings.parkGlobalShortcut == chordJ && settings.openWaitingAgentShortcut == chordA
                   && settings.openWaitingAgentShortcutMessage?.contains("Park running work from any app") == true,
                   "waiting-agent shortcut must refuse the chord that parks work", &problems)
            #if !MAS_BUILD
            settings.setParkGlobalShortcut(chordA)
            expect(settings.parkGlobalShortcut == chordJ
                   && settings.parkGlobalShortcutMessage?.contains("Open the agent that needs you") == true,
                   "park shortcut must refuse the chord that opens a waiting agent", &problems)
            #endif
            settings.setParkGlobalShortcut(nil)
            settings.setOpenWaitingAgentShortcut(chordA)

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

    // MARK: - 10. Real hook script & bridge sender peer retention + bounded close-wait

    private static func realSendersKeepPeerAliveAndBoundCloseWait() -> [String] {
        var problems: [String] = []
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let hookScript = cwd.appendingPathComponent("scripts/daybook-agent-hook.py")
        let bridgeScript = cwd.appendingPathComponent("scripts/daybook-codex-bridge.py")
        guard FileManager.default.fileExists(atPath: hookScript.path),
              FileManager.default.fileExists(atPath: bridgeScript.path) else {
            return ["real hook or bridge script missing from \(cwd.path)"]
        }

        let sockDir = URL(fileURLWithPath: "/tmp/db-snd-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sockDir) }
        let socketURL = sockDir.appendingPathComponent("a.sock")
        let clock = TestClock(SelfTest.base)
        let peerTerminal = makeHost(pid: 9200, sec: baseSec, usec: baseUsec,
                                    bundleID: "com.apple.Terminal", appName: "Terminal")

        let lock = NSLock()
        var resolvedPIDs: [Int32] = []
        var receivedEvents: [AgentActivityEvent] = []

        // Artificial 25 ms delay before AgentEventReceiver reads LOCAL_PEERPID.
        // Without shutdown(SHUT_WR) + close-wait, senders close immediately and peerPID fails.
        let receiver = AgentEventReceiver(
            socketURL: socketURL,
            now: { clock.value },
            hostResolver: { pid in
                lock.lock(); resolvedPIDs.append(pid); lock.unlock()
                return peerTerminal
            },
            beforePeerRead: { usleep(25_000) },
            onEvents: { events in
                lock.lock(); receivedEvents.append(contentsOf: events); lock.unlock()
            })
        guard receiver.start() else { return ["failed to start delayed AgentEventReceiver"] }
        defer { receiver.stop() }

        // 10a. Real hook script: 20 sequential connections against delayed receiver -> peer PID every time!
        let hookCount = 20
        var expectedHookPIDs: [Int32] = []
        for idx in 0..<hookCount {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            proc.arguments = [hookScript.path, "--adapter", "claude-code", "--socket", socketURL.path]
            let inPipe = Pipe()
            let outPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = outPipe
            proc.standardError = Pipe()
            do {
                try proc.run()
                let childPID = proc.processIdentifier
                expectedHookPIDs.append(childPID)
                let body = #"{"hook_event_name":"Notification","notification_type":"permission_prompt","session_id":"hook-\#(idx)"}"#
                inPipe.fileHandleForWriting.write(Data(body.utf8))
                inPipe.fileHandleForWriting.closeFile()
                proc.waitUntilExit()
                let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                expect(proc.terminationStatus == 0 && stdout.isEmpty,
                       "hook run #\(idx) must exit 0 with empty stdout, got code=\(proc.terminationStatus)", &problems)
            } catch {
                problems.append("failed to run hook script #\(idx): \(error)")
            }
        }
        let hookDeadline = Date().addingTimeInterval(3.0)
        while Date() < hookDeadline {
            lock.lock(); let count = receivedEvents.count; lock.unlock()
            if count >= hookCount { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        lock.lock()
        let hookEvents = receivedEvents
        let hookPIDs = resolvedPIDs
        receivedEvents.removeAll()
        resolvedPIDs.removeAll()
        lock.unlock()
        expect(hookEvents.count == hookCount
               && hookPIDs == expectedHookPIDs
               && hookEvents.allSatisfy({ $0.host == peerTerminal }),
               "real hook script must deliver kernel peer PID on all \(hookCount) delayed connections (got \(hookPIDs.count)/\(hookCount) peers, \(hookEvents.count) events)",
               &problems)

        // 10b. Real codex bridge: 20 connections from AsyncSocketEmitter against delayed receiver -> peer PID every time!
        let bridgeCount = 20
        let childEmitterCode = """
        import json, sys
        for i in range(\(bridgeCount)):
            print(json.dumps({"method": "item/commandExecution/requestApproval", "id": i + 1, "params": {"threadId": f"bt-{i}", "requestId": f"br-{i}"}}), flush=True)
        sys.stdin.read()
        """
        let bridgeProc = Process()
        bridgeProc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        bridgeProc.arguments = [bridgeScript.path, "--socket", socketURL.path, "--", "/usr/bin/python3", "-c", childEmitterCode]
        let bridgeIn = Pipe()
        let bridgeOut = Pipe()
        bridgeProc.standardInput = bridgeIn
        bridgeProc.standardOutput = bridgeOut
        bridgeProc.standardError = Pipe()
        do {
            try bridgeProc.run()
            let bridgePID = bridgeProc.processIdentifier
            let bridgeDeadline = Date().addingTimeInterval(8.0)
            while Date() < bridgeDeadline {
                lock.lock(); let count = receivedEvents.count; lock.unlock()
                if count >= bridgeCount { break }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            // Taken before the bridge ends: closing its input makes it report
            // each thread still open as disconnected, on connections of their own.
            lock.lock()
            let bridgeEvents = receivedEvents
            let bridgePIDs = resolvedPIDs
            lock.unlock()
            bridgeIn.fileHandleForWriting.closeFile()
            bridgeProc.waitUntilExit()
            expect(bridgeProc.terminationStatus == 0
                   && bridgeEvents.count == bridgeCount
                   && bridgePIDs.count == bridgeCount
                   && bridgePIDs.allSatisfy({ $0 == bridgePID })
                   && bridgeEvents.allSatisfy({ $0.host == peerTerminal }),
                   "real codex bridge must deliver kernel peer PID on all \(bridgeCount) delayed connections (code=\(bridgeProc.terminationStatus), peers=\(bridgePIDs.count)/\(bridgeCount), events=\(bridgeEvents.count))",
                   &problems)
        } catch {
            problems.append("failed to run codex bridge: \(error)")
        }

        // Codex ending with a full queue: every thread must end on its own last
        // word, closed or disconnected, with nothing about it arriving later. Two
        // hundred threads need several sends, which must share the half second.
        let burstCode = """
        import json
        def say(method, thread, **more):
            print(json.dumps({"method": method, "params": {"threadId": thread, **more}}), flush=True)
        for i in range(600):
            say("turn/started", f"burst-{i % 200}", turn={"id": f"t-{i}"})
        say("thread/closed", "burst-0")
        say("thread/closed", "burst-1")
        """
        let burstProc = Process()
        burstProc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        burstProc.arguments = [bridgeScript.path, "--socket", socketURL.path, "--", "/usr/bin/python3", "-c", burstCode]
        burstProc.standardInput = Pipe()
        burstProc.standardOutput = FileHandle.nullDevice
        burstProc.standardError = FileHandle.nullDevice
        do {
            try burstProc.run()
            burstProc.waitUntilExit()
            func lastWords() -> [AgentEventType?] {
                lock.lock(); defer { lock.unlock() }
                let last = Dictionary(receivedEvents.map { ($0.sessionID, $0.eventType) }, uniquingKeysWith: { $1 })
                return (0..<200).map { last["burst-\($0)"] }
            }
            let expected: [AgentEventType?] = (0..<200).map { $0 < 2 ? .sessionEnded : .sourceDisconnected }
            let burstDeadline = Date().addingTimeInterval(3.0)
            while Date() < burstDeadline, lastWords() != expected {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            expect(burstProc.terminationStatus == 0 && lastWords() == expected,
                   "a bridge closing with a full queue must report every thread's end, missing \(zip(lastWords(), expected).filter { $0 != $1 }.count) of 200, code=\(burstProc.terminationStatus)",
                   &problems)
        } catch {
            problems.append("failed to run codex bridge with a full queue: \(error)")
        }

        // 10c. Never-closing receiver: both real hook script and real codex bridge return promptly within their ~0.25 s bound!
        let hangSocketURL = sockDir.appendingPathComponent("hang.sock")
        let hangFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard hangFD >= 0 else { return problems + ["failed to create hang test socket"] }
        var hangAddr = sockaddr_un()
        hangAddr.sun_family = sa_family_t(AF_UNIX)
        let hangBytes = Array(hangSocketURL.path.utf8)
        let hangMax = MemoryLayout.size(ofValue: hangAddr.sun_path)
        withUnsafeMutablePointer(to: &hangAddr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: hangMax) { cPtr in
                for (i, b) in hangBytes.enumerated() { cPtr[i] = CChar(bitPattern: b) }
                cPtr[hangBytes.count] = 0
            }
        }
        let hangLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + hangBytes.count + 1)
        hangAddr.sun_len = UInt8(hangLen)
        let bound = withUnsafePointer(to: &hangAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(hangFD, $0, hangLen) }
        }
        guard bound == 0, listen(hangFD, 8) == 0 else {
            close(hangFD)
            return problems + ["failed to bind/listen on never-closing test socket"]
        }
        let hangFlags = fcntl(hangFD, F_GETFL, 0)
        if hangFlags >= 0 { _ = fcntl(hangFD, F_SETFL, hangFlags | O_NONBLOCK) }

        let hangLock = NSLock()
        var heldClientFDs: [Int32] = []
        let hangQueue = DispatchQueue(label: "com.prabesh.daybook.selftest.never-close")
        let hangSource = DispatchSource.makeReadSource(fileDescriptor: hangFD, queue: hangQueue)
        hangSource.setEventHandler {
            while true {
                let cfd = accept(hangFD, nil, nil)
                if cfd < 0 { break }
                // Drain incoming data without blocking and intentionally NEVER close cfd until teardown.
                let cFlags = fcntl(cfd, F_GETFL, 0)
                if cFlags >= 0 { _ = fcntl(cfd, F_SETFL, cFlags | O_NONBLOCK) }
                var buf = [UInt8](repeating: 0, count: 4_096)
                _ = read(cfd, &buf, buf.count)
                hangLock.lock(); heldClientFDs.append(cfd); hangLock.unlock()
            }
        }
        hangSource.setCancelHandler {
            close(hangFD)
        }
        hangSource.resume()
        defer {
            hangSource.cancel()
            hangQueue.sync {}
            hangLock.lock()
            let fds = heldClientFDs
            heldClientFDs.removeAll()
            hangLock.unlock()
            for fd in fds { close(fd) }
        }

        // Hook script against never-closing receiver
        let hookHangStart = Date()
        let hookHangProc = Process()
        hookHangProc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        hookHangProc.arguments = [hookScript.path, "--adapter", "claude-code", "--socket", hangSocketURL.path]
        let hhIn = Pipe()
        let hhOut = Pipe()
        hookHangProc.standardInput = hhIn
        hookHangProc.standardOutput = hhOut
        hookHangProc.standardError = Pipe()
        do {
            try hookHangProc.run()
            hhIn.fileHandleForWriting.write(Data(#"{"hook_event_name":"Notification","notification_type":"permission_prompt","session_id":"hang-1"}"#.utf8))
            hhIn.fileHandleForWriting.closeFile()
            hookHangProc.waitUntilExit()
            let elapsed = Date().timeIntervalSince(hookHangStart)
            let stdout = String(data: hhOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            expect(hookHangProc.terminationStatus == 0 && stdout.isEmpty && elapsed >= 0.15 && elapsed < 2.0,
                   "hook script against never-closing receiver must exit 0 within its ~0.25s bound (code=\(hookHangProc.terminationStatus), elapsed=\(String(format: "%.3f", elapsed))s)",
                   &problems)
        } catch {
            problems.append("failed to run hook script against never-closing receiver: \(error)")
        }

        // Bridge sender against never-closing receiver (emits one thread/closed event so no extra disconnect event fires)
        let bridgeHangStart = Date()
        let bridgeHangProc = Process()
        bridgeHangProc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        bridgeHangProc.arguments = [
            bridgeScript.path, "--socket", hangSocketURL.path, "--",
            "/usr/bin/python3", "-c",
            #"import json; print(json.dumps({"method":"thread/closed","params":{"threadId":"hang-t1"}}), flush=True)"#,
        ]
        bridgeHangProc.standardInput = Pipe()
        bridgeHangProc.standardOutput = Pipe()
        bridgeHangProc.standardError = Pipe()
        do {
            try bridgeHangProc.run()
            bridgeHangProc.waitUntilExit()
            let elapsed = Date().timeIntervalSince(bridgeHangStart)
            expect(bridgeHangProc.terminationStatus == 0 && elapsed >= 0.15 && elapsed < 2.0,
                   "codex bridge against never-closing receiver must exit 0 within its ~0.25s bound (code=\(bridgeHangProc.terminationStatus), elapsed=\(String(format: "%.3f", elapsed))s)",
                   &problems)
        } catch {
            problems.append("failed to run codex bridge against never-closing receiver: \(error)")
        }

        hangLock.lock(); let acceptedHangCount = heldClientFDs.count; hangLock.unlock()
        expect(acceptedHangCount >= 2,
               "never-closing receiver should have accepted both hook and bridge connections, got \(acceptedHangCount)",
               &problems)

        return problems
    }
    #endif
}
