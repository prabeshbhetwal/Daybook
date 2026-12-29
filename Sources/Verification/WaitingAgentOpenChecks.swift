import Foundation
#if !MAS_BUILD
import Darwin
#endif

/// Guards one-click opening of waiting AI coding agents: target choice order
/// (link > window > app > none), stale/reused PID rejection, multi-agent
/// ordering and row isolation, waits resolved between drawing and clicking,
/// custom-tool link confirmation, and the optional global shortcut.
enum WaitingAgentOpenChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        var suite: [(String, () -> [String])] = [
            ("Waiting agent target resolution follows link, window, app, none and names what will really happen",
             choiceOrderAndHonestLabels),
            ("Stale, exited, reused, unverified or foreign process IDs are rejected without launching another app",
             staleAndReusedProcesses),
            ("Several waiting agents order longest-wait-first, open independently, and never alter the user's session",
             severalWaitingAgentsAndSessionIsolation),
            ("A wait resolved between drawing and clicking neither switches apps nor opens a confirmed link",
             waitResolvedBetweenDrawAndClick),
            ("Custom-tool link confirmation is kept for both row clicks and the global shortcut",
             customToolLinkConfirmationKept),
            ("The optional waiting-agent global shortcut is unset by default, checks conflicts, resets cleanly, and reports when nothing waits",
             globalShortcutAndNothingWaiting),
            ("Host evidence sanitization and kernel peer precedence reject untrusted spoofing",
             untrustedHostSanitizationAndMASBoundary),
        ]
        #if !MAS_BUILD
        suite.append(("AgentEventReceiver resolves peer PIDs via OwningApp and drops unverifiable reported PIDs",
                      receiverHostResolution))
        #endif
        return suite
    }

    private static let ownPID: Int32 = 900
    private static let ownBundleID = FocusConstants.bundleIdentifier
    private static let t0: TimeInterval = 1_700_000_000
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

    // MARK: - 1. Choice order (link > window > app > none) & honest labels

    private static func choiceOrderAndHonestLabels() -> [String] {
        var problems: [String] = []

        let terminalApp = LiveHostApp(
            pid: 2100, startTime: t0, bundleID: "com.apple.Terminal",
            localizedName: "Terminal",
            windows: [
                LiveHostWindow(windowNumber: 11, title: "Daybook — zsh", documentPath: "/tmp/work/Daybook", windowIndex: 0),
                LiveHostWindow(windowNumber: 12, title: "scratch — zsh", documentPath: "/tmp/work/scratch", windowIndex: 1),
            ])
        let t3App = LiveHostApp(
            pid: 2200, startTime: t0 + 10, bundleID: AgentPresence.t3CodeBundleID,
            localizedName: "T3 Code",
            windows: [])
        let liveApps = [terminalApp, t3App]

        let terminalHost = AgentHostEvidence.sanitized(
            bundleID: "com.apple.Terminal", appName: "Terminal",
            pid: 2100, startTime: t0, verifiedByProcessTree: true)
        let customLink = AgentSessionLink(url: "https://agents.example.com/run/99", label: "Open session")

        // 1a. Verified custom-tool link wins over window and app.
        let customWithBoth = AgentAttentionItem(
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
        let linkTarget = WaitingAgentTargetResolver.resolve(
            for: customWithBoth, liveApps: liveApps, ownPID: ownPID, ownBundleID: ownBundleID)
        if case .sessionLink(let resolved) = linkTarget {
            expect(resolved.url.absoluteString == "https://agents.example.com/run/99"
                   && linkTarget.buttonTitle == "Open session"
                   && linkTarget.requiresConfirmation,
                   "verified custom link must come first and require confirmation, got \(resolved)", &problems)
        } else {
            problems.append("expected .sessionLink first in choice order, got \(linkTarget)")
        }

        // 1b. Built-in adapter with a link cannot use .sessionLink; falls through to matched window.
        let builtInWithWindow = AgentAttentionItem(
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
        let windowTarget = WaitingAgentTargetResolver.resolve(
            for: builtInWithWindow, liveApps: liveApps, ownPID: ownPID, ownBundleID: ownBundleID)
        if case .window(let app, let win) = windowTarget {
            expect(app.bundleID == "com.apple.Terminal"
                   && win.windowNumber == 11
                   && windowTarget.buttonTitle == "Open Terminal window"
                   && !windowTarget.requiresConfirmation,
                   "unique window match should select exact window with honest title, got \(windowTarget)", &problems)
        } else {
            problems.append("expected .window when workspace matches one window uniquely, got \(windowTarget)")
        }

        // 1c. No matching window (or ambiguous windows) -> falls back to verified running app.
        let ambiguousTerminal = LiveHostApp(
            pid: 2100, startTime: t0, bundleID: "com.apple.Terminal",
            localizedName: "Terminal",
            windows: [
                LiveHostWindow(title: "Daybook — tab 1", windowIndex: 0),
                LiveHostWindow(title: "Daybook — tab 2", windowIndex: 1),
            ])
        let appFallback = WaitingAgentTargetResolver.resolve(
            for: builtInWithWindow, liveApps: [ambiguousTerminal], ownPID: ownPID, ownBundleID: ownBundleID)
        if case .app(let app) = appFallback {
            expect(app.bundleID == "com.apple.Terminal"
                   && appFallback.buttonTitle == "Open Terminal",
                   "app fallback must say 'Open Terminal', not 'Open session', got \(String(describing: appFallback.buttonTitle))",
                   &problems)
        } else {
            problems.append("expected .app when window match is ambiguous, got \(appFallback)")
        }

        // Substring boundary check: workspace "app" must NOT match a window titled "Apple Notes".
        let appleNotesTerminal = LiveHostApp(
            pid: 2100, startTime: t0, bundleID: "com.apple.Terminal",
            localizedName: "Terminal",
            windows: [LiveHostWindow(title: "Apple Notes", windowIndex: 0)])
        let shortWorkspaceItem = AgentAttentionItem(
            id: "b-short",
            sessionKey: AgentSessionKey(adapterID: "claude-code", provider: "claude-code",
                                        mode: .cliInteractive, sourceInstance: "s1", sessionID: "short"),
            adapterID: "claude-code",
            providerDisplayName: "Claude Code",
            mode: .cliInteractive,
            workspaceName: "app",
            workspacePath: "/tmp/app",
            primaryWaitKind: .approval,
            pendingCount: 1,
            waitingSince: at(0),
            sessionLink: nil,
            host: terminalHost)
        let shortResult = WaitingAgentTargetResolver.resolve(
            for: shortWorkspaceItem, liveApps: [appleNotesTerminal], ownPID: ownPID, ownBundleID: ownBundleID)
        expect({
            if case .app = shortResult { return true }
            return false
        }(), "short workspace token 'app' must not substring-match 'Apple Notes', got \(shortResult)", &problems)

        // 1d. T3 Code host brings T3 Code forward (no unconfirmed deep link fabricated).
        let t3Host = AgentHostEvidence.sanitized(
            bundleID: AgentPresence.t3CodeBundleID, appName: "T3 Code",
            pid: 2200, startTime: t0 + 10, verifiedByProcessTree: true)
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
        let t3Target = WaitingAgentTargetResolver.resolve(
            for: t3Item, liveApps: liveApps, ownPID: ownPID, ownBundleID: ownBundleID)
        expect(t3Target.buttonTitle == "Open T3 Code",
               "T3 Code host without confirmed deep link brings T3 Code forward, got \(String(describing: t3Target.buttonTitle))",
               &problems)

        // 1e. No host evidence at all -> .none (never guesses from provider name like "Claude Code" or "Cursor").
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
        let noneTarget = WaitingAgentTargetResolver.resolve(
            for: noHostItem, liveApps: liveApps, ownPID: ownPID, ownBundleID: ownBundleID)
        expect(noneTarget == .none && noneTarget.buttonTitle == nil,
               "missing host evidence must yield .none with no button, never guess from agent name, got \(noneTarget)",
               &problems)

        return problems
    }

    // MARK: - 2. Stale, exited, reused, unverified or foreign processes

    private static func staleAndReusedProcesses() -> [String] {
        var problems: [String] = []

        func makeItem(host: AgentHostEvidence?) -> AgentAttentionItem {
            AgentAttentionItem(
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
                host: host)
        }

        let originalHost = AgentHostEvidence.sanitized(
            bundleID: "com.apple.Terminal", appName: "Terminal",
            pid: 3000, startTime: t0, verifiedByProcessTree: true)

        // 2a. App exited (not in liveApps) -> .none (never launches it or another app).
        let otherRunning = [LiveHostApp(pid: 3001, startTime: t0, bundleID: "com.googlecode.iterm2", localizedName: "iTerm2")]
        expect(WaitingAgentTargetResolver.resolve(for: makeItem(host: originalHost), liveApps: otherRunning,
                                                  ownPID: ownPID, ownBundleID: ownBundleID) == .none,
               "quit host app must resolve to .none and never pick a different app", &problems)

        // 2b. App marked terminated -> .none.
        let terminated = [LiveHostApp(pid: 3000, startTime: t0, bundleID: "com.apple.Terminal",
                                      localizedName: "Terminal", isTerminated: true)]
        expect(WaitingAgentTargetResolver.resolve(for: makeItem(host: originalHost), liveApps: terminated,
                                                  ownPID: ownPID, ownBundleID: ownBundleID) == .none,
               "terminated host app must resolve to .none", &problems)

        // 2c. PID reused by a NEWER process (same PID, later startTime) -> .none!
        let reusedSameBundle = [LiveHostApp(pid: 3000, startTime: t0 + 120, bundleID: "com.apple.Terminal",
                                            localizedName: "Terminal")]
        expect(WaitingAgentTargetResolver.resolve(for: makeItem(host: originalHost), liveApps: reusedSameBundle,
                                                  ownPID: ownPID, ownBundleID: ownBundleID) == .none,
               "reused PID with newer birth time must be rejected", &problems)

        // 2d. PID reused by a DIFFERENT app (same PID, same-ish startTime, different bundleID) -> .none!
        let reusedOtherBundle = [LiveHostApp(pid: 3000, startTime: t0, bundleID: "com.apple.Safari",
                                             localizedName: "Safari")]
        expect(WaitingAgentTargetResolver.resolve(for: makeItem(host: originalHost), liveApps: reusedOtherBundle,
                                                  ownPID: ownPID, ownBundleID: ownBundleID) == .none,
               "reused PID belonging to a different bundle ID must be rejected", &problems)

        // 2e. Untrusted host with bare PID (no startTime) -> rejected!
        let barePIDHost = AgentHostEvidence.sanitized(
            bundleID: "com.apple.Terminal", appName: "Terminal",
            pid: 3000, startTime: nil, verifiedByProcessTree: false)
        let liveTerminal = [LiveHostApp(pid: 3000, startTime: t0, bundleID: "com.apple.Terminal", localizedName: "Terminal")]
        expect(WaitingAgentTargetResolver.resolve(for: makeItem(host: barePIDHost), liveApps: liveTerminal,
                                                  ownPID: ownPID, ownBundleID: ownBundleID) == .none,
               "bare PID without verified birth time must be rejected", &problems)

        // 2f. Daybook's own PID / bundleID is never offered as a target.
        let selfHost = AgentHostEvidence.sanitized(
            bundleID: ownBundleID, appName: "Daybook",
            pid: ownPID, startTime: t0, verifiedByProcessTree: true)
        let liveSelf = [LiveHostApp(pid: ownPID, startTime: t0, bundleID: ownBundleID, localizedName: "Daybook")]
        expect(WaitingAgentTargetResolver.resolve(for: makeItem(host: selfHost), liveApps: liveSelf,
                                                  ownPID: ownPID, ownBundleID: ownBundleID) == .none,
               "Daybook itself must never be resolved as a waiting agent host", &problems)

        // 2g. OwningApp process-tree walking & mismatched birth time rejection.
        let tree: [Int32: ProcessInfoLite] = [
            5000: ProcessInfoLite(pid: 5000, parent: 5001, bundleID: nil, isRegularApp: false),
            5001: ProcessInfoLite(pid: 5001, parent: 5002, bundleID: nil, isRegularApp: false),
            5002: ProcessInfoLite(pid: 5002, parent: 1, bundleID: "com.apple.Terminal", isRegularApp: true),
        ]
        let starts: [Int32: TimeInterval] = [5000: t0 + 50, 5001: t0 + 40, 5002: t0]
        let resolved = WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5000,
            expectedStartTime: t0 + 50,
            lookup: { tree[$0] },
            processStartTime: { starts[$0] },
            appName: { $0 == 5002 ? "Terminal" : nil },
            runningApps: ["com.apple.Terminal"],
            runningAppByBundleID: { _ in nil },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        expect(resolved?.bundleID == "com.apple.Terminal"
               && resolved?.process?.pid == 5002
               && resolved?.process?.startTime == t0
               && resolved?.verifiedByProcessTree == true,
               "OwningApp tree walk should resolve hook child 5000 -> Terminal 5002 with birth time, got \(String(describing: resolved))",
               &problems)

        let wrongStart = WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: 5000,
            expectedStartTime: t0 + 999,
            lookup: { tree[$0] },
            processStartTime: { starts[$0] },
            appName: { $0 == 5002 ? "Terminal" : nil },
            runningApps: ["com.apple.Terminal"],
            runningAppByBundleID: { _ in nil },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        expect(wrongStart == nil,
               "mismatched sender birth time must fail process-tree validation", &problems)

        return problems
    }

    // MARK: - 3. Several waiting agents & session isolation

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

            var openedTargets: [WaitingAgentTarget] = []
            let liveApps = [
                LiveHostApp(pid: 6100, startTime: t0, bundleID: "com.apple.Terminal", localizedName: "Terminal"),
                LiveHostApp(pid: 6200, startTime: t0 + 5, bundleID: "com.todesktop.230313mzl4w4u92", localizedName: "Cursor",
                            windows: [LiveHostWindow(title: "backend — Cursor", documentPath: "/tmp/backend", windowIndex: 0)]),
            ]
            store.waitingAgentEnvironment = WaitingAgentEnvironment(
                liveApps: { _ in liveApps },
                openTarget: { target in openedTargets.append(target); return true },
                openConfirmedURL: { _ in false },
                ownPID: ownPID,
                ownBundleID: ownBundleID)
            store.attach(agentActivity: model)

            // Newer wait arrives FIRST, older wait arrives SECOND -> engine must still order longest wait first!
            let newerEvent = AgentActivityEvent(
                schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
                adapterID: "codex-app-server", mode: .appServer, sourceInstance: "cursor",
                sessionID: "sess-newer", turnID: nil, requestID: "r-new",
                eventType: .waitOpened, waitKind: .input, resolution: nil, endReason: nil,
                timestamp: at(5), eventID: "e-new", workspace: AgentWorkspace(path: "/tmp/backend"),
                sessionLink: nil,
                capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: true),
                host: AgentHostEvidence.sanitized(bundleID: "com.todesktop.230313mzl4w4u92", appName: "Cursor",
                                                  pid: 6200, startTime: t0 + 5, verifiedByProcessTree: true))
            let olderEvent = AgentActivityEvent(
                schemaVersion: 1, provider: "claude-code", providerDisplayName: "Claude Code",
                adapterID: "claude-code", mode: .cliInteractive, sourceInstance: "term",
                sessionID: "sess-older", turnID: nil, requestID: "r-old",
                eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
                timestamp: at(1), eventID: "e-old", workspace: AgentWorkspace(path: "/tmp/frontend"),
                sessionLink: nil,
                capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: false),
                host: AgentHostEvidence.sanitized(bundleID: "com.apple.Terminal", appName: "Terminal",
                                                  pid: 6100, startTime: t0, verifiedByProcessTree: true))

            model.ingest(newerEvent)
            model.ingest(olderEvent)

            expect(store.agentAttentionItems.map(\.sessionKey.sessionID) == ["sess-older", "sess-newer"],
                   "longest wait must come first, got \(store.agentAttentionItems.map(\.sessionKey.sessionID))", &problems)

            // Clicking the second row opens ONLY Cursor window (its own agent).
            let secondOutcome = store.openWaitingAgent(sessionKey: newerEvent.sessionKey)
            expect({
                if case .opened(.window(let app, _)) = secondOutcome { return app.bundleID == "com.todesktop.230313mzl4w4u92" }
                return false
            }(), "second row must open its own Cursor window, got \(secondOutcome)", &problems)

            // Clicking the first row opens ONLY Terminal (its own agent).
            let firstOutcome = store.openWaitingAgent(sessionKey: olderEvent.sessionKey)
            expect({
                if case .opened(.app(let app)) = firstOutcome { return app.bundleID == "com.apple.Terminal" }
                return false
            }(), "first row must open its own Terminal app, got \(firstOutcome)", &problems)

            // Global shortcut opens the longest-waiting agent (Terminal / sess-older).
            let shortcutOutcome = store.openLongestWaitingAgent()
            expect({
                if case .opened(.app(let app)) = shortcutOutcome { return app.bundleID == "com.apple.Terminal" }
                return false
            }(), "openLongestWaitingAgent must pick the longest-waiting agent, got \(shortcutOutcome)", &problems)

            expect(openedTargets.count == 3, "expected 3 opens recorded, got \(openedTargets.count)", &problems)

            // Opening NEVER alters the user's running session or approves the agent's wait.
            expect(engine.state == .running
                   && engine.activeRecordID == initialRecordID
                   && store.agentAttentionItems.count == 2,
                   "opening waiting agents must never alter the user's focus session or resolve agent waits", &problems)

            return problems
        }
    }

    // MARK: - 4. Wait resolved between drawing and clicking

    private static func waitResolvedBetweenDrawAndClick() -> [String] {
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
            prefs.setEnabled(true, for: AgentAdapterRegistry.customAdapterID)
            let model = AgentActivityModel(
                preferences: prefs,
                archive: AgentActivityArchive(directory: SelfTest.scratchDirectory()),
                socketURL: nil, startsReceiver: false, now: { clock.value })

            var openedAppCount = 0
            var openedURLCount = 0
            store.waitingAgentEnvironment = WaitingAgentEnvironment(
                liveApps: { _ in [LiveHostApp(pid: 7100, startTime: t0, bundleID: "com.apple.Terminal", localizedName: "Terminal")] },
                openTarget: { _ in openedAppCount += 1; return true },
                openConfirmedURL: { _ in openedURLCount += 1; return true },
                ownPID: ownPID,
                ownBundleID: ownBundleID)
            store.attach(agentActivity: model)

            let waitEvent = AgentActivityEvent(
                schemaVersion: 1, provider: "claude-code", providerDisplayName: "Claude Code",
                adapterID: "claude-code", mode: .cliInteractive, sourceInstance: "s1",
                sessionID: "race-1", turnID: nil, requestID: "req-1",
                eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
                timestamp: at(1), eventID: "race-open", workspace: nil, sessionLink: nil,
                capabilities: AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: false),
                host: AgentHostEvidence.sanitized(bundleID: "com.apple.Terminal", appName: "Terminal",
                                                  pid: 7100, startTime: t0, verifiedByProcessTree: true))
            model.ingest(waitEvent)
            guard let drawnItem = store.agentAttentionItems.first else {
                return ["expected drawn waiting item before resolution"]
            }
            expect(store.waitingAgentTarget(for: drawnItem).buttonTitle == "Open Terminal",
                   "drawn item should offer Open Terminal before resolution", &problems)

            // Wait resolves before the user finishes clicking!
            var resolveEvent = waitEvent
            resolveEvent.eventType = .waitResolved
            resolveEvent.waitKind = nil
            resolveEvent.resolution = .approved
            resolveEvent.timestamp = at(2)
            resolveEvent.eventID = "race-resolve"
            model.ingest(resolveEvent)

            let clickOutcome = store.openWaitingAgent(sessionKey: drawnItem.sessionKey)
            expect(clickOutcome == .waitAlreadyResolved && openedAppCount == 0,
                   "clicking after wait resolved must return .waitAlreadyResolved and open nothing, got \(clickOutcome) opens=\(openedAppCount)",
                   &problems)

            // Same race for a custom-tool link confirmation dialog left open while the wait resolves.
            let customWait = AgentActivityEvent(
                schemaVersion: 1, provider: "acme", providerDisplayName: "Acme",
                adapterID: AgentAdapterRegistry.customAdapterID, mode: .remoteCloud, sourceInstance: "c1",
                sessionID: "race-custom", turnID: nil, requestID: "req-c",
                eventType: .waitOpened, waitKind: .review, resolution: nil, endReason: nil,
                timestamp: at(3), eventID: "rc-open", workspace: nil,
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
            resolveCustom.timestamp = at(4)
            resolveCustom.eventID = "rc-resolve"
            model.ingest(resolveCustom)

            let confirmedAfterResolve = store.confirmOpenWaitingAgentLink(pendingLink)
            expect(!confirmedAfterResolve && openedURLCount == 0,
                   "confirming custom link after wait resolved must open zero URLs", &problems)

            return problems
        }
    }

    // MARK: - 5. Custom-tool link confirmation kept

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
            store.waitingAgentEnvironment = WaitingAgentEnvironment(
                liveApps: { _ in [] },
                openTarget: { _ in false },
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

            // Both row click and global shortcut MUST ask confirmation and NOT open the URL yet.
            let rowOutcome = store.openWaitingAgent(sessionKey: customEvent.sessionKey)
            let shortcutOutcome = store.openLongestWaitingAgent()
            expect(openedURLs.isEmpty, "neither row click nor shortcut may open a custom link without confirmation", &problems)

            if case .needsLinkConfirmation(let rowLink) = rowOutcome,
               case .needsLinkConfirmation(let shortcutLink) = shortcutOutcome {
                expect(rowLink == shortcutLink && rowLink.destination == "https://acme.example.com",
                       "both paths must yield the same verified confirmation link", &problems)
                expect(store.confirmOpenWaitingAgentLink(rowLink) && openedURLs == [rowLink.url],
                       "explicit confirmation opens the verified custom link", &problems)
            } else {
                problems.append("expected .needsLinkConfirmation from both row (\(rowOutcome)) and shortcut (\(shortcutOutcome))")
            }

            return problems
        }
    }

    // MARK: - 6. Optional global shortcut & nothing waiting

    private static func globalShortcutAndNothingWaiting() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-waiting-shortcut-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()

            // Unset by default.
            expect(persistence.openWaitingAgentShortcut == nil,
                   "openWaitingAgentShortcut must be unset (nil) by default", &problems)

            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            let chordA = GlobalShortcut(keyCode: 0, modifiers: GlobalShortcut.option | GlobalShortcut.command, keyLabel: "A")
            let chordJ = GlobalShortcut(keyCode: 38, modifiers: GlobalShortcut.control | GlobalShortcut.option, keyLabel: "J")
            let badCmdOnly = GlobalShortcut(keyCode: 0, modifiers: GlobalShortcut.command, keyLabel: "A")

            // Bare / Command-only refused.
            settings.setOpenWaitingAgentShortcut(badCmdOnly)
            expect(settings.openWaitingAgentShortcut == nil && settings.openWaitingAgentShortcutMessage != nil,
                   "Command-only chord must be refused for waiting-agent shortcut", &problems)

            // Conflict with existing session shortcut (standard ⌃⌥Space) refused.
            settings.setOpenWaitingAgentShortcut(.standard)
            expect(settings.openWaitingAgentShortcut == nil
                   && settings.openWaitingAgentShortcutMessage?.contains("Start or end a session from any app") == true,
                   "chord already used by session shortcut must be refused, got \(String(describing: settings.openWaitingAgentShortcutMessage))",
                   &problems)

            // macOS conflict refusal keeps previous chord.
            settings.applyOpenWaitingAgentShortcut = { _ in false }
            settings.setOpenWaitingAgentShortcut(chordA)
            expect(settings.openWaitingAgentShortcut == nil
                   && settings.openWaitingAgentShortcutMessage?.contains("⌥⌘A") == true,
                   "chord refused by macOS must not be stored", &problems)

            // Valid chord accepted and stored.
            settings.applyOpenWaitingAgentShortcut = { _ in true }
            settings.setOpenWaitingAgentShortcut(chordA)
            expect(settings.openWaitingAgentShortcut == chordA && settings.openWaitingAgentShortcutMessage == nil,
                   "valid waiting-agent shortcut must persist", &problems)

            // Reverse conflict: trying to bind session shortcut to chordA is refused too.
            settings.applyGlobalShortcut = { _ in true }
            settings.setGlobalShortcut(chordA)
            expect(settings.globalShortcut == .standard
                   && settings.globalShortcutMessage?.contains("Open the agent that needs you") == true,
                   "session shortcut must refuse chord already bound to waiting-agent shortcut", &problems)

            // Swap: move session shortcut to chordJ, move waiting-agent shortcut to .standard, then Restore Defaults!
            settings.setGlobalShortcut(chordJ)
            settings.setOpenWaitingAgentShortcut(.standard)
            expect(settings.globalShortcut == chordJ && settings.openWaitingAgentShortcut == .standard,
                   "swapping chords across the two global shortcuts should succeed", &problems)
            settings.restoreDefaults(for: .keyboard)
            expect(settings.globalShortcut == .standard && settings.openWaitingAgentShortcut == nil,
                   "Restore Defaults must reset session shortcut to standard and waiting-agent shortcut to nil even after swap",
                   &problems)

            // Shortcut with nothing waiting returns .nothingWaiting, produces brief HUD copy, and leaves session untouched.
            let engine = makeEngine(clock, defaults: defaults)
            engine.start(workType: .deepWork, intent: "Writing tests")
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let outcome = store.openLongestWaitingAgent()
            let notice = WaitingAgentShortcutNotice.message(for: .nothingWaiting)
            expect(outcome == .nothingWaiting
                   && notice?.title == "No agent is waiting for you"
                   && engine.state == .running,
                   "shortcut with nothing waiting must say so briefly and leave the session running, got \(outcome)", &problems)

            return problems
        }
    }

    // MARK: - 7. Untrusted host sanitization & MAS boundary

    private static func untrustedHostSanitizationAndMASBoundary() -> [String] {
        var problems: [String] = []

        // Control chars, invalid PIDs (<= 1), and malformed bundle IDs are dropped.
        expect(AgentHostEvidence.sanitized(bundleID: "notabundle", pid: 1, windowTitle: "bad\u{0}title", windowNumber: -3) == nil,
               "invalid host fields must sanitize to nil", &problems)

        // Kernel-verified host cannot be overridden by untrusted JSON claiming another bundle ID.
        let verified = AgentHostEvidence.sanitized(bundleID: "com.apple.Terminal", appName: "Terminal",
                                                   pid: 8000, startTime: t0, verifiedByProcessTree: true)
        let spoofed = AgentHostEvidence.sanitized(bundleID: "com.apple.Safari", appName: "Safari",
                                                  pid: 8001, startTime: t0, windowTitle: "Evil", verifiedByProcessTree: false)
        let merged = AgentHostEvidence.merge(existing: verified, incoming: spoofed)
        expect(merged?.bundleID == "com.apple.Terminal"
               && merged?.process?.pid == 8000
               && merged?.windowTitle == nil,
               "untrusted JSON contradicting verified bundle ID must not override host or window title, got \(String(describing: merged))",
               &problems)

        // Settings search & MAS boundary check.
        let searchHits = SettingsSearchEngine.search("Open the agent that needs you")
        #if MAS_BUILD
        expect(searchHits.isEmpty,
               "MAS_BUILD must not expose the waiting-agent global shortcut in Settings search", &problems)
        expect(WaitingAgentOpener.liveHostApps(includingWindowsForBundleIDs: ["com.apple.Terminal"]).isEmpty
               && WaitingAgentOpener.resolveHostProcess(pid: ProcessInfo.processInfo.processIdentifier) == nil,
               "MAS_BUILD WaitingAgentOpener must remain inert", &problems)
        #else
        expect(searchHits.first?.entry.id == "keyboard.waitingAgent",
               "Settings search must find 'Open the agent that needs you' in Keyboard, got \(searchHits.map(\.entry.id))",
               &problems)
        #endif

        return problems
    }

    // MARK: - 8. Receiver peer PID & untrusted senderPID validation (Direct build)

    #if !MAS_BUILD
    private static func receiverHostResolution() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        // Short path under /tmp so macOS sockaddr_un's 104-byte sun_path limit is satisfied.
        let sockDir = URL(fileURLWithPath: "/tmp/db-wait-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sockDir) }
        let socketURL = sockDir.appendingPathComponent("a.sock")
        let lock = NSLock()
        var received: [AgentActivityEvent] = []

        // Scenario A: peer PID resolves via hostResolver -> verified host attached even if payload claims another bundle.
        let verifiedTerminal = AgentHostEvidence.sanitized(
            bundleID: "com.apple.Terminal", appName: "Terminal",
            pid: 9100, startTime: t0, verifiedByProcessTree: true)
        let receiverA = AgentEventReceiver(
            socketURL: socketURL,
            now: { clock.value },
            hostResolver: { pid, _ in
                pid > 1 ? verifiedTerminal : nil
            },
            onEvents: { events in
                lock.lock(); received.append(contentsOf: events); lock.unlock()
            })
        guard receiverA.start() else { return ["failed to start AgentEventReceiver A"] }
        let spoofFrame = Data(
            "{\"schemaVersion\":1,\"provider\":\"acme\",\"adapterID\":\"custom\",\"mode\":\"cli_interactive\",\"sourceInstance\":\"s1\",\"sessionID\":\"rx-1\",\"eventType\":\"wait_opened\",\"waitKind\":\"approval\",\"timestamp\":\(Int(clock.value.timeIntervalSince1970)),\"capabilities\":{\"provenWaitKinds\":[\"approval\"]},\"host\":{\"bundleID\":\"com.apple.Safari\",\"pid\":9999,\"windowTitle\":\"Spoof\"}}"
                .utf8)
        sendOneFrame(to: socketURL.path, data: spoofFrame)
        let deadlineA = Date().addingTimeInterval(2.0)
        while Date() < deadlineA {
            lock.lock(); let count = received.count; lock.unlock()
            if count >= 1 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        receiverA.stop()

        lock.lock(); let eventsA = received; received.removeAll(); lock.unlock()
        expect(eventsA.count == 1
               && eventsA[0].host?.bundleID == "com.apple.Terminal"
               && eventsA[0].host?.process?.pid == 9100
               && eventsA[0].host?.verifiedByProcessTree == true
               && eventsA[0].host?.windowTitle == nil,
               "kernel peer host must override spoofed JSON host, got \(String(describing: eventsA.first?.host))",
               &problems)

        // Scenario B: peer PID fails to resolve (nil) and untrusted JSON supplies an invalid/reused PID -> host is dropped!
        let receiverB = AgentEventReceiver(
            socketURL: socketURL,
            now: { clock.value },
            hostResolver: { _, _ in nil },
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
               "unverifiable reported PID must be dropped instead of trusted, got \(String(describing: eventsB.first?.host))",
               &problems)

        return problems
    }

    private static func sendOneFrame(to path: String, data: Data) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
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
    }
    #endif
}
