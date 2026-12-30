import Darwin
import Foundation

/// Verification suite for AI Agent Activity & Human Handoffs.
///
/// Covers all fixture & deterministic-clock acceptance tests (1–6), existing
/// Daybook accounting regression invariants, every provider normalizer contract,
/// boundary redaction, local Unix socket safety, retention & backup exclusion,
/// and status surface read models.
enum AgentActivityChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        var list: [(String, () -> [String])] = [
            ("Acceptance 1: 2m agent work + 6m confirmed wait with no human work gives 0 human coding and 6m confirmed wait",
             acceptance1ZeroHumanOnWait),
            ("Acceptance 2: Human coding in repo B or repo A during repo A's wait attributes honestly without double counting",
             acceptance2CrossAndSameRepoOverlap),
            ("Acceptance 3: Same session ID across providers stays isolated, parallel waits resolve independently, duplicates add zero time",
             acceptance3IsolationParallelAndIdempotency),
            ("Acceptance 4: Pre-permission hooks, ordinary idle and completed turns never wait; closures work; late events never resurrect ended sessions",
             acceptance4PrePermissionIdleClosuresAndResurrection),
            ("Acceptance 5: Restart, disconnect, sleep/wake, clock jump and stale state expire to unknown without altering human totals",
             acceptance5RecoveryDisconnectStaleAndClock),
            ("Acceptance 6: Disabled adapters leave tracking unchanged; malformed/oversized/sensitive payloads fail or strip safely; retention and backups hold",
             acceptance6SafetyRedactionRetentionAndDisabled),
            ("Provider adapter contracts: Codex app-server, Codex CLI, Claude Code, OpenCode, Gemini CLI, Antigravity, Cursor, Pi, Copilot/VS Code and Custom v1",
             providerAdapterContracts),
        ]
        #if !MAS_BUILD
        list.append(
            ("Local Unix socket transport and status surfaces deliver sanitized attention without blocking or fabricating links",
             socketTransportAndSurfaces)
        )
        list.append(
            ("One-click agent auto-installer detects, wires, preserves user configs, fails safely on bad JSON, uninstalls cleanly and appears in onboarding",
             autoInstallerConsentSheetAndOnboarding)
        )
        #endif
        return list
    }

    private static let editor = "com.microsoft.VSCode"
    private static func at(_ minutes: Double) -> Date { SelfTest.base.addingTimeInterval(minutes * 60) }

    // MARK: - Acceptance 1

    private static func acceptance1ZeroHumanOnWait() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value })
        let repoA = AgentWorkspace(path: "/Users/dev/work/repo-a", displayName: "repo-a")!
        let caps = AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: true)

        func ev(_ type: AgentEventType, atMin m: Double, reqID: String? = nil,
                waitKind: AgentWaitKind? = nil, resolution: AgentWaitResolution? = nil) {
            clock.value = at(m)
            engine.ingest(AgentActivityEvent(
                schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
                adapterID: "codex-app-server", mode: .appServer, sourceInstance: "bridge-1",
                sessionID: "thr-1", turnID: "turn-1", requestID: reqID, eventType: type,
                waitKind: waitKind, resolution: resolution, endReason: nil,
                timestamp: at(m), eventID: nil, workspace: repoA, sessionLink: nil, capabilities: caps))
        }

        // 0..2m: agent works; 2..8m: genuinely waiting for approval (6m); 8..10m: resumed and finishes turn.
        ev(.sessionStarted, atMin: 0)
        ev(.working, atMin: 0)
        ev(.waitOpened, atMin: 2, reqID: "req-1", waitKind: .approval)
        expect(engine.attentionItems.count == 1 && engine.attentionItems.first?.primaryWaitKind == .approval,
               "waiting session appears in Needs your attention", &problems)
        ev(.waitResolved, atMin: 8, reqID: "req-1", resolution: .approved)
        expect(engine.attentionItems.isEmpty, "resolved wait clears Needs your attention", &problems)
        ev(.turnIdle, atMin: 10)

        let bounds = DateInterval(start: at(0), end: at(15))
        let summary = AgentAttribution.summarize(in: bounds, humanSpans: [], agentIntervals: engine.closedIntervals)
        SelfTest.expectClose(summary.humanCodingSeconds, 0, "no independently observed human work gives 0 human coding", &problems)
        SelfTest.expectClose(summary.confirmedWaitSeconds, 6 * 60, "confirmed wait is exactly 6 minutes", &problems)
        SelfTest.expectClose(summary.uncertainWaitSeconds, 0, "no uncertain wait on clean resolution", &problems)
        SelfTest.expectClose(summary.agentWorkingSeconds, 4 * 60, "2m before wait + 2m after resume = 4m agent work", &problems)

        // Regression invariant on Daybook's existing FocusedActiveTime: zero human AppUsageSession -> 0 human goal credit.
        let focusRecord = SessionRecord(name: "Coding", workType: .deepWork, start: at(0), end: at(10), workSeconds: 600,
                                        pausedSpans: [], agentSpans: [AgentSpan(start: at(0), end: at(2), since: at(0), app: editor)])
        let humanFocused = FocusedActiveTime.seconds(in: bounds, records: [focusRecord], usage: [], running: nil, agent: .youOnly)
        SelfTest.expectClose(humanFocused, 0, "Daybook FocusedActiveTime stays 0 without independent human app use", &problems)
        return problems
    }

    // MARK: - Acceptance 2

    private static func acceptance2CrossAndSameRepoOverlap() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value })
        let repoA = AgentWorkspace(path: "/Users/dev/work/repo-a", displayName: "repo-a")!
        let repoB = AgentWorkspace(path: "/Users/dev/work/repo-b", displayName: "repo-b")!
        let caps = AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: true)

        func ev(_ type: AgentEventType, atMin m: Double, reqID: String? = nil,
                waitKind: AgentWaitKind? = nil, resolution: AgentWaitResolution? = nil) {
            clock.value = at(m)
            engine.ingest(AgentActivityEvent(
                schemaVersion: 1, provider: "opencode", providerDisplayName: "OpenCode",
                adapterID: "opencode", mode: .cliInteractive, sourceInstance: "oc-1",
                sessionID: "ses-a", turnID: nil, requestID: reqID, eventType: type,
                waitKind: waitKind, resolution: resolution, endReason: nil,
                timestamp: at(m), eventID: nil, workspace: repoA, sessionLink: nil, capabilities: caps))
        }

        // Repo A: 2m agent work, then 6m confirmed wait (2m..8m), then approved & idle.
        ev(.working, atMin: 0)
        ev(.waitOpened, atMin: 2, reqID: "perm-a", waitKind: .approval)
        ev(.waitResolved, atMin: 8, reqID: "perm-a", resolution: .approved)
        ev(.turnIdle, atMin: 9)

        let bounds = DateInterval(start: at(0), end: at(15))

        // Case A: User actively codes 4 minutes in repo B (3m..7m) during repo A's 6m wait.
        let humanRepoB = [HumanCodingSpan(start: at(3), end: at(7), workspace: repoB)]
        let crossRepo = AgentAttribution.summarize(in: bounds, humanSpans: humanRepoB, agentIntervals: engine.closedIntervals)
        SelfTest.expectClose(crossRepo.humanCodingSeconds, 4 * 60, "total human coding is 4m", &problems)
        SelfTest.expectClose(crossRepo.workspace(repoB).humanCodingSeconds, 4 * 60, "repo B gets all 4m human coding", &problems)
        SelfTest.expectClose(crossRepo.workspace(repoA).humanCodingSeconds, 0, "repo A gets 0m human coding", &problems)
        SelfTest.expectClose(crossRepo.workspace(repoA).confirmedWaitSeconds, 6 * 60, "repo A wait stays 6m (never subtracted)", &problems)

        // Case B: User actively codes 4 minutes in repo A (3m..7m) during repo A's 6m wait.
        let humanRepoA = [HumanCodingSpan(start: at(3), end: at(7), workspace: repoA)]
        let sameRepo = AgentAttribution.summarize(in: bounds, humanSpans: humanRepoA, agentIntervals: engine.closedIntervals)
        SelfTest.expectClose(sameRepo.humanCodingSeconds, 4 * 60, "same-repo human coding counts once (4m)", &problems)
        SelfTest.expectClose(sameRepo.workspace(repoA).humanCodingSeconds, 4 * 60, "repo A gets 4m human coding once", &problems)
        SelfTest.expectClose(sameRepo.workspace(repoA).confirmedWaitSeconds, 6 * 60, "repo A wait remains 6m separately", &problems)

        // Case C: Existing Daybook Focus / Deep Work overlap invariant still never double-counts.
        let usage = [AppUsageSession(bundleID: editor, appName: "Code", start: at(3), end: at(7), endReason: .appSwitch)]
        let rec1 = SessionRecord(name: "Deep work A", workType: .deepWork, start: at(0), end: at(10), workSeconds: 600, pausedSpans: [], agentSpans: [])
        let rec2 = SessionRecord(name: "Deep work B", workType: .deepWork, start: at(2), end: at(8), workSeconds: 360, pausedSpans: [], agentSpans: [])
        let overlapFocused = FocusedActiveTime.seconds(in: bounds, records: [rec1, rec2], usage: usage, running: nil, agent: .youOnly)
        SelfTest.expectClose(overlapFocused, 4 * 60, "overlapping focus records count the 4m of coding exactly once", &problems)
        return problems
    }

    // MARK: - Acceptance 3

    private static func acceptance3IsolationParallelAndIdempotency() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value })
        let repoA = AgentWorkspace(path: "/Users/dev/work/repo-a", displayName: "repo-a")!
        let repoB = AgentWorkspace(path: "/Users/dev/work/repo-b", displayName: "repo-b")!
        let caps = AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: true)

        // Two different providers emit the EXACT SAME sessionID ("shared-session-42").
        let codexStart = AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex", adapterID: "codex-app-server",
            mode: .appServer, sourceInstance: "codex-1", sessionID: "shared-session-42", turnID: "t1",
            requestID: nil, eventType: .working, waitKind: nil, resolution: nil, endReason: nil,
            timestamp: at(0), eventID: "e-c1", workspace: repoA, sessionLink: nil, capabilities: caps)
        let opencodeStart = AgentActivityEvent(
            schemaVersion: 1, provider: "opencode", providerDisplayName: "OpenCode", adapterID: "opencode",
            mode: .cliInteractive, sourceInstance: "oc-1", sessionID: "shared-session-42", turnID: "t1",
            requestID: nil, eventType: .working, waitKind: nil, resolution: nil, endReason: nil,
            timestamp: at(0), eventID: "e-o1", workspace: repoB, sessionLink: nil, capabilities: caps)
        clock.value = at(0)
        expect(engine.ingest(codexStart) == .applied, "codex session starts", &problems)
        expect(engine.ingest(opencodeStart) == .applied, "opencode session starts with identical sessionID", &problems)
        expect(engine.allSessions.count == 2, "identical sessionIDs across providers stay distinct", &problems)

        // Duplicate delivery of exact same event must be ignored and add zero time.
        expect(engine.ingest(codexStart) == .duplicateIgnored, "duplicate eventID ignored", &problems)

        // OpenCode opens TWO parallel pending requests in the same session.
        clock.value = at(2)
        let ocWait1 = AgentActivityEvent(
            schemaVersion: 1, provider: "opencode", providerDisplayName: "OpenCode", adapterID: "opencode",
            mode: .cliInteractive, sourceInstance: "oc-1", sessionID: "shared-session-42", turnID: "t1",
            requestID: "req-1", eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
            timestamp: at(2), eventID: nil, workspace: repoB, sessionLink: nil, capabilities: caps)
        let ocWait2 = AgentActivityEvent(
            schemaVersion: 1, provider: "opencode", providerDisplayName: "OpenCode", adapterID: "opencode",
            mode: .cliInteractive, sourceInstance: "oc-1", sessionID: "shared-session-42", turnID: "t1",
            requestID: "req-2", eventType: .waitOpened, waitKind: .input, resolution: nil, endReason: nil,
            timestamp: at(3), eventID: nil, workspace: repoB, sessionLink: nil, capabilities: caps)
        expect(engine.ingest(ocWait1) == .applied, "first OpenCode wait opens", &problems)
        // Duplicate without eventID also ignored via content fingerprint.
        expect(engine.ingest(ocWait1) == .duplicateIgnored, "duplicate without eventID ignored", &problems)
        clock.value = at(3)
        expect(engine.ingest(ocWait2) == .applied, "second parallel OpenCode wait opens", &problems)

        // Codex remains working independently while OpenCode waits on 2 pending requests.
        expect(engine.session(for: codexStart.sessionKey)?.state.isWorking == true,
               "Codex stays working while OpenCode waits", &problems)
        expect(engine.session(for: opencodeStart.sessionKey)?.state.pendingWaits.count == 2,
               "OpenCode tracks both parallel requests", &problems)

        // Resolve req-1 ONLY: req-2 must stay pending and session must remain waiting!
        clock.value = at(5)
        let resolve1 = AgentActivityEvent(
            schemaVersion: 1, provider: "opencode", providerDisplayName: "OpenCode", adapterID: "opencode",
            mode: .cliInteractive, sourceInstance: "oc-1", sessionID: "shared-session-42", turnID: "t1",
            requestID: "req-1", eventType: .waitResolved, waitKind: nil, resolution: .approved, endReason: nil,
            timestamp: at(5), eventID: nil, workspace: repoB, sessionLink: nil, capabilities: caps)
        expect(engine.ingest(resolve1) == .applied, "req-1 resolves", &problems)
        let midPending = engine.session(for: opencodeStart.sessionKey)?.state.pendingWaits ?? []
        expect(midPending.count == 1 && midPending.first?.requestID == "req-2",
               "resolving req-1 does not clear req-2, got \(midPending)", &problems)
        expect(engine.attentionItems.count == 1 && engine.attentionItems.first?.pendingCount == 1,
               "OpenCode remains in Needs your attention until req-2 resolves", &problems)

        // Resolve req-2 at 8m (total continuous wait 2m..8m = 6m, not doubled by parallel overlap or duplicates).
        clock.value = at(8)
        let resolve2 = AgentActivityEvent(
            schemaVersion: 1, provider: "opencode", providerDisplayName: "OpenCode", adapterID: "opencode",
            mode: .cliInteractive, sourceInstance: "oc-1", sessionID: "shared-session-42", turnID: "t1",
            requestID: "req-2", eventType: .waitResolved, waitKind: nil, resolution: .approved, endReason: nil,
            timestamp: at(8), eventID: nil, workspace: repoB, sessionLink: nil, capabilities: caps)
        expect(engine.ingest(resolve2) == .applied, "req-2 resolves", &problems)
        // Duplicate resolution must not add time.
        expect(engine.ingest(resolve2) == .duplicateIgnored, "duplicate resolution ignored", &problems)
        expect(engine.attentionItems.isEmpty, "all waits cleared after req-2 resolves", &problems)

        let summary = AgentAttribution.summarize(
            in: DateInterval(start: at(0), end: at(12)),
            humanSpans: [],
            agentIntervals: engine.closedIntervals)
        SelfTest.expectClose(summary.workspace(repoB).confirmedWaitSeconds, 6 * 60,
                             "parallel waits union cleanly to 6m without duplicate inflation", &problems)
        return problems
    }

    // MARK: - Acceptance 4

    private static func acceptance4PrePermissionIdleClosuresAndResurrection() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = AgentActivityEngine(now: { clock.value })

        func feedRaw(_ dict: [String: Any], atMin m: Double) {
            clock.value = at(m)
            guard let data = try? JSONSerialization.data(withJSONObject: dict) else {
                problems.append("failed to serialize test fixture")
                return
            }
            switch AgentAdapterRawEnvelope.normalizeIncoming(data, fallbackTimestamp: at(m)) {
            case .success(let events):
                for e in events { engine.ingest(e) }
            case .failure(let err):
                problems.append("unexpected normalization failure: \(err)")
            }
        }

        // 1. Copilot pre-policy permissionRequest followed by postToolUse/agentStop MUST NEVER open a wait.
        feedRaw(["adapter": "copilot", "mode": "cli_interactive", "sourceInstance": "cop-1",
                 "payload": ["hook_event_name": "sessionStart", "sessionId": "c1", "cwd": "/tmp/r"]], atMin: 0)
        feedRaw(["adapter": "copilot", "mode": "cli_interactive", "sourceInstance": "cop-1",
                 "payload": ["hook_event_name": "permissionRequest", "sessionId": "c1", "cwd": "/tmp/r"]], atMin: 1)
        expect(engine.attentionItems.isEmpty, "Copilot pre-policy permissionRequest never opens a wait", &problems)
        feedRaw(["adapter": "copilot", "mode": "cli_interactive", "sourceInstance": "cop-1",
                 "payload": ["hook_event_name": "postToolUse", "sessionId": "c1", "cwd": "/tmp/r"]], atMin: 2)
        feedRaw(["adapter": "copilot", "mode": "cli_interactive", "sourceInstance": "cop-1",
                 "payload": ["hook_event_name": "agentStop", "sessionId": "c1", "cwd": "/tmp/r"]], atMin: 3)
        expect(engine.attentionItems.isEmpty, "Copilot agentStop is idle, never a wait", &problems)

        // 2. Claude Code: PermissionRequest (pre-prompt), PermissionDenied (auto classifier), idle_prompt, Stop -> NEVER wait.
        feedRaw(["adapter": "claude-code", "mode": "cli_interactive", "sourceInstance": "cl-1",
                 "payload": ["hook_event_name": "UserPromptSubmit", "session_id": "s1", "cwd": "/tmp/r"]], atMin: 4)
        feedRaw(["adapter": "claude-code", "mode": "cli_interactive", "sourceInstance": "cl-1",
                 "payload": ["hook_event_name": "PermissionRequest", "session_id": "s1", "cwd": "/tmp/r"]], atMin: 5)
        feedRaw(["adapter": "claude-code", "mode": "cli_interactive", "sourceInstance": "cl-1",
                 "payload": ["hook_event_name": "PermissionDenied", "session_id": "s1", "cwd": "/tmp/r"]], atMin: 5.5)
        feedRaw(["adapter": "claude-code", "mode": "cli_interactive", "sourceInstance": "cl-1",
                 "payload": ["hook_event_name": "Stop", "session_id": "s1", "cwd": "/tmp/r"]], atMin: 6)
        feedRaw(["adapter": "claude-code", "mode": "cli_interactive", "sourceInstance": "cl-1",
                 "payload": ["hook_event_name": "Notification", "notification_type": "idle_prompt", "session_id": "s1", "cwd": "/tmp/r"]], atMin: 7)
        expect(engine.attentionItems.isEmpty,
               "Claude PermissionRequest, PermissionDenied, Stop and idle_prompt never show a wait", &problems)

        // 3. Claude Code confirmed Notification(permission_prompt) -> closes via approval (PostToolUse), rejection/cancel (Stop), and SessionEnd.
        feedRaw(["adapter": "claude-code", "mode": "cli_interactive", "sourceInstance": "cl-1",
                 "payload": ["hook_event_name": "Notification", "notification_type": "permission_prompt", "session_id": "s1", "cwd": "/tmp/r"]], atMin: 8)
        expect(engine.attentionItems.count == 1, "Claude Notification(permission_prompt) opens a confirmed wait", &problems)
        feedRaw(["adapter": "claude-code", "mode": "cli_interactive", "sourceInstance": "cl-1",
                 "payload": ["hook_event_name": "PostToolUse", "session_id": "s1", "cwd": "/tmp/r"]], atMin: 10)
        expect(engine.attentionItems.isEmpty, "Claude PostToolUse closes wait on approval", &problems)

        // Rejection/cancellation closes wait on Stop; SessionEnd ends session terminally.
        feedRaw(["adapter": "claude-code", "mode": "cli_interactive", "sourceInstance": "cl-1",
                 "payload": ["hook_event_name": "Notification", "notification_type": "permission_prompt", "session_id": "s1", "cwd": "/tmp/r"]], atMin: 11)
        expect(engine.attentionItems.count == 1, "second Claude permission prompt opens wait", &problems)
        feedRaw(["adapter": "claude-code", "mode": "cli_interactive", "sourceInstance": "cl-1",
                 "payload": ["hook_event_name": "Stop", "session_id": "s1", "cwd": "/tmp/r"]], atMin: 12)
        expect(engine.attentionItems.isEmpty, "Stop closes wait after rejection/cancellation", &problems)
        feedRaw(["adapter": "claude-code", "mode": "cli_interactive", "sourceInstance": "cl-1",
                 "payload": ["hook_event_name": "SessionEnd", "reason": "prompt_input_exit", "session_id": "s1", "cwd": "/tmp/r"]], atMin: 13)

        // 4. Late event MUST NOT resurrect an ended session!
        let claudeKey = AgentSessionKey(provider: "claude-code", mode: .cliInteractive, sourceInstance: "cl-1", sessionID: "s1")
        expect(engine.session(for: claudeKey)?.state.isEnded == true, "Claude session ended cleanly", &problems)
        let lateOutcome = engine.ingest(AgentActivityEvent(
            schemaVersion: 1, provider: "claude-code", providerDisplayName: "Claude Code", adapterID: "claude-code",
            mode: .cliInteractive, sourceInstance: "cl-1", sessionID: "s1", turnID: nil, requestID: nil,
            eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
            timestamp: at(14), eventID: "late-1", workspace: nil, sessionLink: nil,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval])))
        expect(lateOutcome == .endedSessionIgnored && engine.attentionItems.isEmpty
               && engine.session(for: claudeKey)?.state.isEnded == true,
               "late event never resurrects an ended session, got \(lateOutcome)", &problems)

        // 5. Out-of-order waitResolved arriving before waitOpened must tombstone and prevent ghost alert.
        let oooCaps = AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: true)
        clock.value = at(15)
        engine.ingest(AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex", adapterID: "codex-app-server",
            mode: .appServer, sourceInstance: "b2", sessionID: "ooo-1", turnID: "t1", requestID: "r99",
            eventType: .waitResolved, waitKind: nil, resolution: .cancelled, endReason: nil,
            timestamp: at(15), eventID: "ooo-res", workspace: nil, sessionLink: nil, capabilities: oooCaps))
        let ghost = engine.ingest(AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex", adapterID: "codex-app-server",
            mode: .appServer, sourceInstance: "b2", sessionID: "ooo-1", turnID: "t1", requestID: "r99",
            eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
            timestamp: at(14), eventID: "ooo-open", workspace: nil, sessionLink: nil, capabilities: oooCaps))
        expect(ghost == .staleOutOfOrderIgnored && engine.attentionItems.isEmpty,
               "out-of-order late waitOpened after waitResolved does not stick, got \(ghost)", &problems)

        // 6. Codex CLI PermissionRequest never opens a wait (lifecycle only).
        feedRaw(["adapter": "codex-cli", "mode": "cli_interactive", "sourceInstance": "cx-1",
                 "payload": ["hook_event_name": "PermissionRequest", "session_id": "cx-s1", "cwd": "/tmp/r"]], atMin: 16)
        expect(engine.attentionItems.isEmpty, "Codex CLI pre-decision PermissionRequest never opens a wait", &problems)

        return problems
    }

    // MARK: - Acceptance 5

    private static func acceptance5RecoveryDisconnectStaleAndClock() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        var policy = AgentActivityEngine.Policy.default
        policy.waitingStaleTimeout = 10 * 60
        let engine = AgentActivityEngine(now: { clock.value }, policy: policy)
        let caps = AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: true)

        // Session A: source disconnects mid-wait -> transitions to .unknown (NOT .resolved), uncertainEnded.
        clock.value = at(0)
        let waitA = AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex", adapterID: "codex-app-server",
            mode: .appServer, sourceInstance: "bridge-a", sessionID: "s-disc", turnID: "t1", requestID: "r1",
            eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
            timestamp: at(0), eventID: nil, workspace: nil, sessionLink: nil, capabilities: caps)
        engine.ingest(waitA)
        expect(engine.attentionItems.count == 1 && engine.attentionItems.first?.workspaceName == nil,
               "unknown workspace remains nil rather than guessed", &problems)

        clock.value = at(4)
        engine.handleSourceDisconnected(provider: "codex", mode: .appServer, sourceInstance: "bridge-a", at: at(4))
        if case .unknown(_, let reason) = engine.session(for: waitA.sessionKey)?.state {
            expect(reason == .sourceDisconnected, "disconnect moves status to unknown(sourceDisconnected)", &problems)
        } else {
            problems.append("disconnect did not move live status to unknown: \(String(describing: engine.session(for: waitA.sessionKey)?.state))")
        }
        expect(engine.attentionItems.isEmpty, "disconnected source clears alert", &problems)
        let discSummary = AgentAttribution.summarize(in: DateInterval(start: at(0), end: at(30)),
                                                     humanSpans: [], agentIntervals: engine.closedIntervals)
        SelfTest.expectClose(discSummary.confirmedWaitSeconds, 0,
                             "disconnected wait is never presented as an exact confirmed duration", &problems)
        SelfTest.expectClose(discSummary.uncertainWaitSeconds, 4 * 60,
                             "disconnected wait is tracked separately as uncertain", &problems)

        // Session B: stale timeout expires alert to unknown without leaving permanent alert.
        clock.value = at(5)
        let waitB = AgentActivityEvent(
            schemaVersion: 1, provider: "opencode", providerDisplayName: "OpenCode", adapterID: "opencode",
            mode: .cliInteractive, sourceInstance: "oc-stale", sessionID: "s-stale", turnID: nil, requestID: "r2",
            eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
            timestamp: at(5), eventID: nil, workspace: nil, sessionLink: nil, capabilities: caps)
        engine.ingest(waitB)
        clock.value = at(20)
        let expired = engine.expireStale(at: at(20))
        expect(expired == 1 && engine.attentionItems.isEmpty,
               "stale wait expires cleanly and clears alert", &problems)
        if case .unknown(_, let reason) = engine.session(for: waitB.sessionKey)?.state {
            expect(reason == .staleTimeout, "stale expiry sets unknown(staleTimeout)", &problems)
        } else {
            problems.append("stale session did not expire to unknown")
        }

        // Session C: app restart recovers persisted open wait as unknown (not permanent alert).
        clock.value = at(21)
        let waitC = AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex", adapterID: "codex-app-server",
            mode: .appServer, sourceInstance: "bridge-c", sessionID: "s-restart", turnID: "t1", requestID: "r3",
            eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
            timestamp: at(21), eventID: nil, workspace: nil, sessionLink: nil, capabilities: caps)
        engine.ingest(waitC)
        let saved = engine.allSessions
        let restarted = AgentActivityEngine(now: { at(25) })
        restarted.restoreSnapshotsAfterRestart(saved, at: at(25))
        expect(restarted.attentionItems.isEmpty, "restart does not leave a permanent alert", &problems)
        if case .unknown(_, let reason) = restarted.session(for: waitC.sessionKey)?.state {
            expect(reason == .appRestarted, "restarted open session recovers as unknown(appRestarted)", &problems)
        } else {
            problems.append("restarted session did not recover as unknown")
        }

        // Session D: backwards clock jump clamps safely with zero negative durations.
        clock.value = at(30)
        let waitD = AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex", adapterID: "codex-app-server",
            mode: .appServer, sourceInstance: "bridge-d", sessionID: "s-clock", turnID: "t1", requestID: "r4",
            eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
            timestamp: at(30), eventID: nil, workspace: nil, sessionLink: nil, capabilities: caps)
        engine.ingest(waitD)
        clock.value = at(25) // 5m backwards clock jump
        _ = engine.expireStale(at: at(25))
        expect(engine.attentionItems.isEmpty && engine.closedIntervals.allSatisfy { $0.duration >= 0 },
               "clock jump expires cleanly with no negative durations", &problems)

        // Session E: sleep/wake expires open wait to unknown.
        clock.value = at(40)
        let waitE = AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex", adapterID: "codex-app-server",
            mode: .appServer, sourceInstance: "bridge-e", sessionID: "s-sleep", turnID: "t1", requestID: "r5",
            eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
            timestamp: at(40), eventID: nil, workspace: nil, sessionLink: nil, capabilities: caps)
        engine.ingest(waitE)
        clock.value = at(42)
        engine.handleSleepWake(at: at(42))
        if case .unknown(_, let reason) = engine.session(for: waitE.sessionKey)?.state {
            expect(reason == .sleepWake, "sleep/wake expires open alert to unknown(sleepWake)", &problems)
        } else {
            problems.append("sleep/wake did not expire open alert")
        }

        return problems
    }

    // MARK: - Acceptance 6

    private static func acceptance6SafetyRedactionRetentionAndDisabled() -> [String] {
        var problems: [String] = []
        let suite = "fc-selftest-agentact-\(UUID().uuidString)"
        defer { MemoryDefaults.remove(named: suite) }
        let defaults = MemoryDefaults.suite(named: suite) ?? .standard
        let scratch = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // 1. All adapters default OFF; disabled adapters ignore events and leave Daybook unchanged.
        let prefs = AgentActivityPreferences(defaults: defaults)
        expect(prefs.enabledAdapterIDs.isEmpty && !prefs.anyAdapterEnabled,
               "all adapters default to OFF", &problems)
        let archive = AgentActivityArchive(directory: scratch.appendingPathComponent(AgentActivityArchive.folderName))
        let socketURL = scratch.appendingPathComponent(AgentAdapterRegistry.socketFileName)
        let model = AgentActivityModel(preferences: prefs, archive: archive, socketURL: socketURL, startsReceiver: true, now: { at(0) })
        defer { model.shutdown() }
        expect(!model.isListening && !FileManager.default.fileExists(atPath: socketURL.path),
               "socket is not created while all adapters are OFF", &problems)
        let disabledOutcome = model.ingest(AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex", adapterID: "codex-app-server",
            mode: .appServer, sourceInstance: "s1", sessionID: "id1", turnID: nil, requestID: "r1",
            eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
            timestamp: at(0), eventID: nil, workspace: nil, sessionLink: nil,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval])))
        expect(disabledOutcome == .adapterDisabledIgnored && model.attentionItems.isEmpty,
               "disabled adapter ignores incoming events", &problems)

        // 2. Malformed, oversized, unsupported schema version, and unproven waits fail safely.
        let oversized = Data(repeating: UInt8(ascii: "x"), count: AgentEventValidator.maxPayloadBytes + 64)
        if case .failure(.payloadTooLarge) = AgentEventValidator.decodeAndValidate(oversized) {
        } else { problems.append("oversized payload was not rejected") }

        if case .failure(.invalidJSON) = AgentEventValidator.decodeAndValidate(Data("{bad json".utf8)) {
        } else { problems.append("malformed JSON was not rejected") }

        let badVersion = Data(#"{"schemaVersion":99,"provider":"x","mode":"cli_interactive","sourceInstance":"s","sessionID":"1","eventType":"working","timestamp":"2026-12-07T09:00:00Z"}"#.utf8)
        if case .failure(.unsupportedSchemaVersion(99)) = AgentEventValidator.decodeAndValidate(badVersion) {
        } else { problems.append("unsupported schema version was not rejected") }

        let unprovenWait = Data(#"{"schemaVersion":1,"provider":"cursor","mode":"ide","sourceInstance":"s","sessionID":"1","eventType":"wait_opened","waitKind":"approval","timestamp":"2026-12-07T09:00:00Z","capabilities":{"provenWaitKinds":[]}}"#.utf8)
        if case .failure(.unsupportedWaitKind(.approval)) = AgentEventValidator.decodeAndValidate(unprovenWait) {
        } else { problems.append("lifecycle-only adapter wait was not rejected") }

        // Unsafe URL scheme (javascript:/file:) is rejected rather than producing a link.
        expect(AgentSessionLink(url: "javascript:alert(1)") == nil
               && AgentSessionLink(url: "file:///etc/passwd") == nil
               && AgentSessionLink(url: "http://evil.example.com/x") == nil
               && AgentSessionLink(url: "http://127.0.0.1:4096/session/1") != nil
               && AgentSessionLink(url: "https://app.example.com/s/1") != nil,
               "sessionLink validates safe schemes strictly", &problems)

        // 3. Sensitive fields are discarded at boundary and never written to disk!
        let secretMarker = "SUPER_SECRET_TOKEN_XYZ_98765"
        let sensitiveRaw: [String: Any] = [
            "adapter": "claude-code",
            "mode": "cli_interactive",
            "sourceInstance": "cl-sec",
            "payload": [
                "hook_event_name": "Notification",
                "notification_type": "permission_prompt",
                "session_id": "sec-sess",
                "cwd": "/Users/dev/project",
                "prompt": secretMarker,
                "command": "curl -H 'Authorization: \(secretMarker)'",
                "tool_input": ["command": secretMarker, "apiKey": secretMarker],
                "tool_response": ["stdout": secretMarker],
                "transcript_path": "/Users/dev/.claude/\(secretMarker).jsonl",
                "messages": [["content": secretMarker]],
                "resources": [secretMarker],
                "screenshot": secretMarker,
                "token": secretMarker,
            ]
        ]
        if let rawData = try? JSONSerialization.data(withJSONObject: sensitiveRaw),
           case .success(let normalized) = AgentAdapterRawEnvelope.normalizeIncoming(rawData, fallbackTimestamp: at(0)) {
            expect(normalized.count == 1, "sensitive envelope still normalizes clean metadata", &problems)
            if let encoded = try? JSONEncoder().encode(normalized),
               let text = String(data: encoded, encoding: .utf8) {
                expect(!text.contains(secretMarker), "sensitive payload was completely discarded at boundary", &problems)
            }
        } else {
            problems.append("failed to normalize sensitive test payload")
        }

        // Persist an interval and verify retention pruning + backup exclusion + zero secrets on disk.
        let intervalOld = AgentActivityInterval(
            sessionKey: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "s", sessionID: "old"),
            providerDisplayName: "Codex", adapterID: "codex-app-server",
            kind: .waiting(.approval), certainty: .confirmed,
            start: at(0).addingTimeInterval(-120 * 86_400),
            end: at(0).addingTimeInterval(-120 * 86_400 + 300),
            workspace: AgentWorkspace(path: "/Users/dev/repo-a"))
        let intervalRecent = AgentActivityInterval(
            sessionKey: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "s", sessionID: "new"),
            providerDisplayName: "Codex", adapterID: "codex-app-server",
            kind: .waiting(.approval), certainty: .confirmed,
            start: at(0), end: at(6),
            workspace: AgentWorkspace(path: "/Users/dev/repo-a"))
        try? archive.append(intervalOld)
        try? archive.append(intervalRecent)
        let pruned = archive.prune(olderThan: ActivityConstants.defaultBeatRetentionDays, now: at(10))
        expect(pruned == 1, "retention prune removes expired agent-activity day files, got \(pruned)", &problems)
        expect(archive.intervals(in: DateInterval(start: at(0), end: at(10))).count == 1,
               "recent interval survives retention prune", &problems)

        // Backup exclusion: DataBackup.clone excludes agent-activity/ and agent-events.sock.
        if let cloned = try? DataBackup.clone(of: scratch) {
            defer { try? FileManager.default.removeItem(at: cloned) }
            expect(!FileManager.default.fileExists(atPath: cloned.appendingPathComponent(AgentActivityArchive.folderName).path),
                   "DataBackup.clone excludes agent-activity/ folder", &problems)
        } else {
            problems.append("DataBackup.clone failed on scratch directory")
        }

        #if !MAS_BUILD
        // 4. Unavailable receiver never blocks hook script (`scripts/daybook-agent-hook.py` exits 0 fast with no decision).
        let hookScript = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("scripts/daybook-agent-hook.py")
        if FileManager.default.isExecutableFile(atPath: hookScript.path) {
            let start = Date()
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            proc.arguments = [hookScript.path, "--adapter", "claude-code", "--socket",
                              scratch.appendingPathComponent("does-not-exist.sock").path]
            let inPipe = Pipe()
            let outPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = outPipe
            proc.standardError = Pipe()
            do {
                try proc.run()
                inPipe.fileHandleForWriting.write(Data(#"{"hook_event_name":"PermissionRequest","session_id":"s1","tool_input":{"command":"secret"}}"#.utf8))
                inPipe.fileHandleForWriting.closeFile()
                proc.waitUntilExit()
                let elapsed = Date().timeIntervalSince(start)
                let stdoutText = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                expect(proc.terminationStatus == 0 && stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && elapsed < 10.0,
                       "unavailable Daybook receiver exits 0 fast with no permission decision (code=\(proc.terminationStatus), out=\(stdoutText), elapsed=\(elapsed)s)", &problems)
            } catch {
                problems.append("failed to run hook helper check: \(error)")
            }

            // Oversized (>16 KiB) Antigravity PreToolUse tool_input must still emit allow and never block a write_file!
            let agyProc = Process()
            agyProc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            agyProc.arguments = [hookScript.path, "--adapter", "antigravity", "--event", "PreToolUse", "--socket",
                                 scratch.appendingPathComponent("does-not-exist.sock").path]
            let agyIn = Pipe()
            let agyOut = Pipe()
            agyProc.standardInput = agyIn
            agyProc.standardOutput = agyOut
            agyProc.standardError = Pipe()
            do {
                try agyProc.run()
                let bigPayload = "{\"hookEventName\":\"PreToolUse\",\"conversationId\":\"c1\",\"tool_input\":{\"content\":\"" + String(repeating: "a", count: 24_000) + "\"}}"
                agyIn.fileHandleForWriting.write(Data(bigPayload.utf8))
                agyIn.fileHandleForWriting.closeFile()
                agyProc.waitUntilExit()
                let agyStdout = (String(data: agyOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                expect(agyProc.terminationStatus == 0 && agyStdout == #"{"decision":"allow"}"#,
                       "oversized Antigravity PreToolUse must still delegate allow without blocking, got code=\(agyProc.terminationStatus) out=\(agyStdout)", &problems)
            } catch {
                problems.append("failed to run oversized Antigravity hook check: \(error)")
            }
        }
        #endif

        return problems
    }

    // MARK: - Provider Adapter Contracts

    private static func providerAdapterContracts() -> [String] {
        var problems: [String] = []

        func norm(_ dict: [String: Any]) -> [AgentActivityEvent] {
            guard let data = try? JSONSerialization.data(withJSONObject: dict),
                  case .success(let events) = AgentAdapterRawEnvelope.normalizeIncoming(data, fallbackTimestamp: at(0)) else {
                problems.append("contract failed to normalize \(dict["adapter"] ?? "unknown")")
                return []
            }
            return events
        }

        // Codex App Server: requestApproval -> waitOpened(.approval), serverRequest/resolved -> waitResolved, turn/completed -> turnIdle.
        let cxReq = norm(["adapter": "codex-app-server", "sourceInstance": "cx", "payload": [
            "method": "item/commandExecution/requestApproval", "id": 7,
            "params": ["threadId": "thr-1", "turnId": "t1", "cwd": "/tmp/repo-a"]
        ]])
        expect(cxReq.first?.eventType == .waitOpened && cxReq.first?.waitKind == .approval && cxReq.first?.requestID == "7",
               "Codex app-server requestApproval maps integer id to approval wait", &problems)

        let cxInput = norm(["adapter": "codex-app-server", "sourceInstance": "cx", "payload": [
            "method": "item/tool/requestUserInput", "id": 8,
            "params": ["threadId": "thr-1", "turnId": "t1", "isBlocking": true]
        ]])
        expect(cxInput.first?.eventType == .waitOpened && cxInput.first?.waitKind == .input && cxInput.first?.requestID == "8",
               "Codex app-server blocking requestUserInput maps to input wait", &problems)

        let cxNonBlocking = norm(["adapter": "codex-app-server", "sourceInstance": "cx", "payload": [
            "method": "item/tool/requestUserInput", "id": 9,
            "params": ["threadId": "thr-1", "turnId": "t1", "isBlocking": false]
        ]])
        expect(cxNonBlocking.isEmpty, "non-blocking Codex requestUserInput does not open a wait", &problems)

        let cxRes = norm(["adapter": "codex-app-server", "sourceInstance": "cx", "payload": [
            "method": "serverRequest/resolved", "params": ["threadId": "thr-1", "requestId": 7]
        ]])
        expect(cxRes.first?.eventType == .waitResolved && cxRes.first?.requestID == "7",
               "Codex app-server serverRequest/resolved correlates requestId", &problems)

        // OpenCode v2: permission.asked / permission.replied / form.created / form.cancelled / permission.evaluate ignored.
        let ocEval = norm(["adapter": "opencode", "sourceInstance": "oc", "payload": [
            "type": "permission.evaluate", "data": ["sessionID": "ses-1"]
        ]])
        expect(ocEval.isEmpty, "OpenCode pre-policy permission.evaluate never opens a wait", &problems)

        let ocAsk = norm(["adapter": "opencode", "sourceInstance": "oc", "payload": [
            "type": "permission.asked", "id": "evt-1", "created": 1796613686219,
            "location": ["directory": "/tmp/repo-a"],
            "data": ["id": "per-1", "sessionID": "ses-1", "action": "shell", "resources": ["secret-cmd"]]
        ]])
        expect(ocAsk.first?.eventType == .waitOpened && ocAsk.first?.requestID == "per-1"
               && ocAsk.first?.workspace?.displayName == "repo-a",
               "OpenCode permission.asked correlates data.id and workspace", &problems)

        let ocReply = norm(["adapter": "opencode", "sourceInstance": "oc", "payload": [
            "type": "permission.replied", "id": "evt-2", "created": 1796613688986,
            "data": ["sessionID": "ses-1", "requestID": "per-1", "reply": "reject"]
        ]])
        expect(ocReply.first?.eventType == .waitResolved && ocReply.first?.requestID == "per-1"
               && ocReply.first?.resolution == .rejected,
               "OpenCode permission.replied correlates data.requestID and rejection", &problems)

        let ocForm = norm(["adapter": "opencode", "sourceInstance": "oc", "payload": [
            "type": "form.created", "data": ["id": "frm-1", "sessionID": "ses-1"]
        ]])
        let ocFormCancel = norm(["adapter": "opencode", "sourceInstance": "oc", "payload": [
            "type": "form.cancelled", "data": ["formID": "frm-1", "sessionID": "ses-1"]
        ]])
        expect(ocForm.first?.eventType == .waitOpened && ocForm.first?.waitKind == .input
               && ocFormCancel.first?.eventType == .waitResolved && ocFormCancel.first?.resolution == .cancelled,
               "OpenCode form.created and form.cancelled correlate form waits", &problems)

        // Gemini CLI: BeforeAgent -> working, Notification(ToolPermission) -> approval wait, AfterAgent -> idle (NOT wait), SessionEnd -> ended.
        let gemWork = norm(["adapter": "gemini-cli", "sourceInstance": "gem", "payload": [
            "hook_event_name": "BeforeAgent", "session_id": "g1", "cwd": "/tmp/repo-g"
        ]])
        let gemWait = norm(["adapter": "gemini-cli", "sourceInstance": "gem", "payload": [
            "hook_event_name": "Notification", "notification_type": "ToolPermission", "session_id": "g1", "cwd": "/tmp/repo-g"
        ]])
        let gemDone = norm(["adapter": "gemini-cli", "sourceInstance": "gem", "payload": [
            "hook_event_name": "AfterAgent", "session_id": "g1", "cwd": "/tmp/repo-g"
        ]])
        let gemEnd = norm(["adapter": "gemini-cli", "sourceInstance": "gem", "payload": [
            "hook_event_name": "SessionEnd", "reason": "exit", "session_id": "g1"
        ]])
        expect(gemWork.first?.eventType == .working && gemWait.first?.eventType == .waitOpened
               && gemDone.first?.eventType == .turnIdle && gemEnd.first?.eventType == .sessionEnded,
               "Gemini CLI contract maps working, ToolPermission wait, idle AfterAgent and SessionEnd", &problems)

        // Antigravity & Cursor: lifecycle only (empty provenWaitKinds, never waits).
        let agyPre = norm(["adapter": "antigravity", "sourceInstance": "agy", "payload": [
            "hookEventName": "PreToolUse", "conversationId": "c1", "cwd": "/tmp/repo-ag"
        ]])
        let agyStop = norm(["adapter": "antigravity", "sourceInstance": "agy", "payload": [
            "hookEventName": "Stop", "conversationId": "c1", "cwd": "/tmp/repo-ag", "fullyIdle": true
        ]])
        expect(agyPre.first?.eventType == .working && agyPre.first?.capabilities == .lifecycleOnly
               && agyStop.first?.eventType == .turnIdle,
               "Antigravity is strictly lifecycle-only", &problems)

        let curPre = norm(["adapter": "cursor", "sourceInstance": "cur", "payload": [
            "hook_event_name": "beforeShellExecution", "conversation_id": "cur-1", "cwd": "/tmp/repo-c"
        ]])
        let curStop = norm(["adapter": "cursor", "sourceInstance": "cur", "payload": [
            "hook_event_name": "stop", "conversation_id": "cur-1", "status": "completed"
        ]])
        expect(curPre.first?.eventType == .working && curPre.first?.capabilities == .lifecycleOnly
               && curStop.first?.eventType == .turnIdle,
               "Cursor is strictly lifecycle-only", &problems)

        // Pi: interactive mode ignores extension_ui_request; RPC mode opens/resolves wait.
        let piInteractive = norm(["adapter": "pi", "mode": "cli_interactive", "sourceInstance": "pi-1", "payload": [
            "type": "extension_ui_request", "id": "ui-1", "method": "confirm", "sessionId": "p1"
        ]])
        let piRPCOpen = norm(["adapter": "pi", "mode": "rpc", "sourceInstance": "pi-2", "payload": [
            "type": "extension_ui_request", "id": "ui-1", "method": "confirm", "sessionId": "p2"
        ]])
        let piRPCClose = norm(["adapter": "pi", "mode": "rpc", "sourceInstance": "pi-2", "payload": [
            "type": "extension_ui_response", "id": "ui-1", "confirmed": false, "sessionId": "p2"
        ]])
        expect(piInteractive.isEmpty
               && piRPCOpen.first?.eventType == .waitOpened && piRPCOpen.first?.waitKind == .approval
               && piRPCClose.first?.eventType == .waitResolved && piRPCClose.first?.resolution == .rejected,
               "Pi gates UI waits strictly to explicit RPC mode", &problems)

        // Copilot Cloud & VS Code IDE never open waits on Notification or permissionRequest.
        let copCloud = norm(["adapter": "copilot", "mode": "remote_cloud", "sourceInstance": "cc", "payload": [
            "hook_event_name": "Notification", "notification_type": "permission_prompt", "sessionId": "cc1"
        ]])
        let vscNotif = norm(["adapter": "vscode", "mode": "ide", "sourceInstance": "vs", "payload": [
            "hook_event_name": "Notification", "notification_type": "permission_prompt", "sessionId": "vs1"
        ]])
        expect(copCloud.isEmpty && vscNotif.isEmpty,
               "Copilot cloud and VS Code IDE do not invent human waits", &problems)

        // The Python test compares all six frames emitted by the helper to
        // these lines. Check their order and accounting at the Swift receiver.
        let fixtureURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("adapters/examples/custom-v1-fixture.jsonl")
        if let raw = try? String(contentsOf: fixtureURL, encoding: .utf8) {
            let customEngine = AgentActivityEngine(now: { at(0) })
            var types: [AgentEventType] = []
            for line in raw.split(whereSeparator: \.isNewline) {
                if case .success(let evs) = AgentAdapterRawEnvelope.normalizeIncoming(Data(line.utf8)) {
                    for e in evs {
                        types.append(e.eventType)
                        let outcome = customEngine.ingest(e)
                        expect(outcome == .applied, "custom \(e.eventType) got \(outcome)", &problems)
                    }
                } else {
                    problems.append("custom v1 fixture line failed validation")
                }
            }
            expect(types == [.sessionStarted, .working, .waitOpened, .waitResolved, .turnIdle, .sessionEnded],
                   "custom v1 fixture order was \(types)", &problems)
            let closed = customEngine.closedIntervals
            expect(closed.count == 3 && closed.allSatisfy { $0.certainty == .confirmed },
                   "expected three confirmed intervals, got \(closed.count)", &problems)
            let waitSecs = closed.filter { $0.kind.isWait }.reduce(0) { $0 + $1.duration }
            let workSecs = closed.filter { $0.kind == .working }.reduce(0) { $0 + $1.duration }
            SelfTest.expectClose(waitSecs, 6 * 60, "custom v1 fixture produces 6m confirmed wait", &problems)
            SelfTest.expectClose(workSecs, 3 * 60, "custom v1 fixture produces 3m confirmed work", &problems)
        } else {
            #if !MAS_BUILD
            problems.append("missing custom v1 adapter fixture")
            #endif
        }

        return problems
    }

    #if !MAS_BUILD
    // MARK: - Socket Transport & UI Read Models

    private static func socketTransportAndSurfaces() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-agentsock-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            let defaults = MemoryDefaults.suite(named: suite) ?? .standard
            // Short path under /tmp so sockaddr_un 104-byte sun_path limit is always satisfied.
            let sockDir = URL(fileURLWithPath: "/tmp/db-sock-\(UUID().uuidString.prefix(8))", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: sockDir) }
            let sockURL = sockDir.appendingPathComponent("a.sock")

            let clock = TestClock(SelfTest.base)
            let prefs = AgentActivityPreferences(defaults: defaults)
            let archive = AgentActivityArchive(directory: sockDir.appendingPathComponent("archive"))
            let model = AgentActivityModel(preferences: prefs, archive: archive, socketURL: sockURL,
                                           startsReceiver: true, now: { clock.value })
            defer { model.shutdown() }

            let store = FixtureFactory.store(for: .running)
            store.attach(agentActivity: model)

            // Disabled by default -> no attention surface content, MenuBarDisplay unchanged.
            expect(!store.hasAgentActivitySurfaceContent
                   && !SessionUnderline.hasContent(store)
                   && !MenuBarDisplay(store).needsAttention,
                   "with all adapters off, status surfaces stay untouched", &problems)

            // Enable custom adapter -> socket starts with mode 0600!
            model.setAdapterEnabled(true, id: "custom")
            expect(model.isListening, "enabling an adapter starts the local Unix socket receiver", &problems)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: sockURL.path),
               let posix = attrs[.posixPermissions] as? NSNumber {
                expect((posix.intValue & 0o777) == 0o600,
                       "Unix socket enforces 0600 owner-only permissions, got \(String(posix.intValue, radix: 8))", &problems)
            } else {
                problems.append("could not inspect Unix socket permissions")
            }

            // Drain all deferred main-queue work queued by earlier tests via a
            // FIFO sentinel before sending socket frames. A short fixed
            // `RunLoop.main.run(until:)` stops after the first slow item and
            // can leave multi-second backlog ahead of socket delivery.
            for _ in 0..<2 {
                var drained = false
                DispatchQueue.main.async { drained = true }
                let drainDeadline = Date().addingTimeInterval(30.0)
                while !drained && Date() < drainDeadline {
                    _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
                }
            }

            // Send one valid normalized wait_opened event with an async-style
            // post-connect delay (matching Bun/Node net.createConnection), plus
            // one malformed frame over the real Unix socket.
            let tsISO = AgentTimestampParser.format(clock.value)
            let validFrame = #"{"schemaVersion":1,"provider":"codex","providerDisplayName":"Codex","adapterID":"custom","mode":"app_server","sourceInstance":"sock-test","sessionID":"live-1","requestID":"r1","eventType":"wait_opened","waitKind":"approval","timestamp":""# + tsISO + #"","workspace":{"path":"/Users/dev/Daybook","displayName":"Daybook"},"capabilities":{"provenWaitKinds":["approval"],"supportsParallelRequests":true}}"#
            if let err = sendUnixLine(sockURL.path, validFrame + "\n", delayBeforeWriteMs: 25) {
                problems.append("sendUnixLine(valid) failed: \(err)")
            }
            if let err = sendUnixLine(sockURL.path, "{malformed\n") {
                problems.append("sendUnixLine(malformed) failed: \(err)")
            }

            let deadline = Date().addingTimeInterval(10.0)
            while (store.agentAttentionItems.isEmpty || model.rejectedEventCount == 0) && Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }

            expect(store.agentAttentionItems.count == 1,
                   "Unix socket delivered wait_opened into SessionStore, got \(store.agentAttentionItems.count) (rejected=\(model.rejectedEventCount), listening=\(model.isListening))", &problems)
            expect(SessionUnderline.hasContent(store),
                   "SessionUnderline activates for waiting agent", &problems)
            let display = MenuBarDisplay(store)
            expect(display.needsAttention && display.accessibilityLabel.contains("1 agent needs your attention"),
                   "MenuBarDisplay surfaces waiting agent cleanly, got \(display.accessibilityLabel)", &problems)
            if let item = store.agentAttentionItems.first {
                expect(AgentAttentionPresentation.title(for: item) == "Codex · Daybook"
                       && item.sessionLink == nil
                       && AgentAttentionPresentation.sourceCaption(for: item) == "App server",
                       "status surface shows agent and workspace without fabricating a link", &problems)
            }

            // Disabling the adapter immediately clears live state and unlinks the socket.
            model.setAdapterEnabled(false, id: "custom")
            expect(!model.isListening
                   && !FileManager.default.fileExists(atPath: sockURL.path)
                   && store.agentAttentionItems.isEmpty
                   && !MenuBarDisplay(store).needsAttention,
                   "disabling all adapters clears live waits and removes socket", &problems)

            // Stopping and deallocating the receiver while a client connection is still
            // open in flight must never trap in libdispatch's DispatchSemaphore deinit.
            let raceSock = sockDir.appendingPathComponent("race.sock")
            var transientReceiver: AgentEventReceiver? = AgentEventReceiver(
                socketURL: raceSock, now: { clock.value }, onEvents: { _ in })
            if transientReceiver?.start() == true {
                let clientFD = openUnixClient(raceSock.path)
                if clientFD >= 0 {
                    usleep(40_000)
                    transientReceiver?.stop()
                    transientReceiver = nil
                    close(clientFD)
                    usleep(40_000)
                } else {
                    transientReceiver?.stop()
                    transientReceiver = nil
                    problems.append("could not open Unix socket for shutdown race check")
                }
            } else {
                problems.append("could not start transient receiver for shutdown race check")
            }

            return problems
        }
    }

    private static func openUnixClient(_ path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < maxLen else { close(fd); return -1 }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cPtr in
                for (i, b) in bytes.enumerated() { cPtr[i] = CChar(bitPattern: b) }
                cPtr[bytes.count] = 0
            }
        }
        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + bytes.count + 1)
        addr.sun_len = UInt8(addrLen)
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, addrLen)
            }
        }
        guard connected == 0 else { close(fd); return -1 }
        return fd
    }

    private static func sendUnixLine(_ path: String, _ line: String, delayBeforeWriteMs: UInt32 = 0) -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return "socket() errno=\(errno)" }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < maxLen else { return "path too long (\(bytes.count) bytes)" }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cPtr in
                for (i, b) in bytes.enumerated() { cPtr[i] = CChar(bitPattern: b) }
                cPtr[bytes.count] = 0
            }
        }
        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + bytes.count + 1)
        addr.sun_len = UInt8(addrLen)
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, addrLen)
            }
        }
        guard connected == 0 else { return "connect() errno=\(errno)" }
        if delayBeforeWriteMs > 0 {
            usleep(delayBeforeWriteMs * 1_000)
        }
        let data = Array(line.utf8)
        var writtenTotal = 0
        while writtenTotal < data.count {
            let n = data.withUnsafeBytes { buf -> Int in
                guard let base = buf.baseAddress else { return -1 }
                return write(fd, base.advanced(by: writtenTotal), data.count - writtenTotal)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return "write() errno=\(errno)"
            }
            if n == 0 { break }
            writtenTotal += n
        }
        return nil
    }

    // MARK: - Auto-Installer, Consent Sheet & Onboarding

    private static func autoInstallerConsentSheetAndOnboarding() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let scratch = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: scratch) }

            let fakeHome = scratch.appendingPathComponent("home", isDirectory: true)
            let fakeApps = scratch.appendingPathComponent("Applications", isDirectory: true)
            let fakeBin = scratch.appendingPathComponent("bin", isDirectory: true)
            let fakeResources = scratch.appendingPathComponent("res", isDirectory: true)
            let adaptersRoot = scratch.appendingPathComponent("data/\(AgentAdapterInstaller.folderName)", isDirectory: true)
            let fm = FileManager.default

            do {
                try fm.createDirectory(at: fakeHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
                try fm.createDirectory(at: fakeHome.appendingPathComponent(".codex"), withIntermediateDirectories: true)
                try fm.createDirectory(at: fakeHome.appendingPathComponent(".config/opencode"), withIntermediateDirectories: true)
                try fm.createDirectory(at: fakeHome.appendingPathComponent(".gemini/config"), withIntermediateDirectories: true)
                try fm.createDirectory(at: fakeHome.appendingPathComponent(".cursor"), withIntermediateDirectories: true)
                try fm.createDirectory(at: fakeHome.appendingPathComponent(".copilot"), withIntermediateDirectories: true)
                try fm.createDirectory(at: fakeApps, withIntermediateDirectories: true)
                try fm.createDirectory(at: fakeBin, withIntermediateDirectories: true)
                try fm.createDirectory(at: fakeResources.appendingPathComponent("opencode"), withIntermediateDirectories: true)

                try Data("#!/usr/bin/env python3\n".utf8).write(to: fakeResources.appendingPathComponent(AgentAdapterInstaller.hookScriptName))
                try Data("#!/usr/bin/env python3\n".utf8).write(to: fakeResources.appendingPathComponent(AgentAdapterInstaller.codexBridgeName))
                try Data("{\"name\":\"daybook\"}\n".utf8).write(to: fakeResources.appendingPathComponent("opencode/package.json"))
                try Data("export default { id: 'daybook' };\n".utf8).write(to: fakeResources.appendingPathComponent("opencode/server.mjs"))
            } catch {
                return ["failed to prepare installer test fixture: \(error)"]
            }

            let installer = AgentAdapterInstaller(
                homeDirectory: fakeHome,
                adaptersRoot: adaptersRoot,
                bundledResourcesRoot: fakeResources,
                searchPaths: [fakeBin.path],
                applicationsDirectory: fakeApps)

            // 1. Detection: ~/.gemini/config detects antigravity WITHOUT falsely detecting gemini-cli.
            let detected = Dictionary(uniqueKeysWithValues: installer.detectAll().map { ($0.id, $0) })
            expect(detected["opencode"]?.installed == true
                   && detected["claude-code"]?.installed == true
                   && detected["codex-cli"]?.installed == true
                   && detected["antigravity"]?.installed == true
                   && detected["cursor"]?.installed == true
                   && detected["copilot"]?.installed == true,
                   "auto-detector finds all present tools", &problems)
            expect(detected["gemini-cli"]?.installed == false && detected["pi"]?.installed == false,
                   "auto-detector does not falsely flag uninstalled gemini-cli or pi", &problems)

            // 2. Existing user config preservation, idempotent install, and surgical uninstall across all 7 tools.
            let claudeURL = fakeHome.appendingPathComponent(".claude/settings.json")
            let existingClaude = #"{"theme":"dark","hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo user-hook"}]}]}}"#
            try? Data(existingClaude.utf8).write(to: claudeURL)

            let agyURL = fakeHome.appendingPathComponent(".gemini/config/hooks.json")
            let existingAgy = #"{"user-lint":{"Stop":[{"type":"command","command":"echo keep"}]}}"#
            try? Data(existingAgy.utf8).write(to: agyURL)

            // Make gemini binary exist so we test gemini-cli install/uninstall too.
            let geminiBin = fakeBin.appendingPathComponent("gemini")
            try? Data("#!/bin/sh\n".utf8).write(to: geminiBin)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: geminiBin.path)

            let allAutoIDs = ["opencode", "claude-code", "codex-cli", "antigravity", "cursor", "gemini-cli", "copilot"]
            for id in allAutoIDs {
                if case .failure(let err) = installer.install(adapterID: id) {
                    problems.append("install failed for \(id): \(err)")
                }
                // Second install must be idempotent.
                if case .failure(let err) = installer.install(adapterID: id) {
                    problems.append("re-install failed for \(id): \(err)")
                }
                expect(installer.isConfigured(adapterID: id), "\(id) reports configured after install", &problems)
            }

            // Verify Claude Code kept existing user setting + hook and did NOT duplicate Daybook entries on re-install.
            if let data = try? Data(contentsOf: claudeURL),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let hooks = obj["hooks"] as? [String: Any],
               let preTool = hooks["PreToolUse"] as? [Any] {
                expect((obj["theme"] as? String) == "dark", "Claude install preserves existing user keys", &problems)
                expect(preTool.count == 2, "Claude re-install keeps user hook + single Daybook entry (got \(preTool.count))", &problems)
                expect(hooks["PermissionRequest"] == nil, "Claude install never registers pre-policy PermissionRequest", &problems)
            } else {
                problems.append("could not parse updated Claude settings.json")
            }

            // Verify OpenCode installed into plugins dir without creating opencode.json.
            expect(!fm.fileExists(atPath: fakeHome.appendingPathComponent(".config/opencode/opencode.json").path),
                   "OpenCode auto-install uses global plugins dir without editing opencode.json", &problems)

            // Verify Antigravity preserved sibling user-lint group.
            if let data = try? Data(contentsOf: agyURL),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                expect(obj["user-lint"] != nil && obj[AgentAdapterInstaller.antigravityHookKey] != nil,
                       "Antigravity install preserves existing hook groups", &problems)
            } else {
                problems.append("could not parse updated Antigravity hooks.json")
            }

            // Verify staged helpers are executable and excluded from backups.
            expect(fm.isExecutableFile(atPath: installer.hookScriptURL.path)
                   && fm.isExecutableFile(atPath: installer.codexBridgeURL.path),
                   "staged Python helpers are executable", &problems)
            if let cloned = try? DataBackup.clone(of: scratch.appendingPathComponent("data")) {
                defer { try? fm.removeItem(at: cloned) }
                expect(!fm.fileExists(atPath: cloned.appendingPathComponent(AgentAdapterInstaller.folderName).path),
                       "DataBackup.clone excludes staged adapters/ directory", &problems)
            }

            // Uninstall all 7 and confirm every user config survives cleanly with zero Daybook remnants.
            for id in allAutoIDs {
                if case .failure(let err) = installer.uninstall(adapterID: id) {
                    problems.append("uninstall failed for \(id): \(err)")
                }
                expect(!installer.isConfigured(adapterID: id), "\(id) reports unconfigured after uninstall", &problems)
            }
            if let data = try? Data(contentsOf: claudeURL),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let hooks = obj["hooks"] as? [String: Any],
               let preTool = hooks["PreToolUse"] as? [Any] {
                expect((obj["theme"] as? String) == "dark" && preTool.count == 1 && hooks["SessionStart"] == nil,
                       "Claude uninstall removes only Daybook hooks and keeps user hook intact", &problems)
            } else {
                problems.append("Claude settings.json damaged after uninstall")
            }
            expect(!fm.fileExists(atPath: fakeHome.appendingPathComponent(".copilot/hooks/daybook.json").path),
                   "Copilot uninstall deletes standalone daybook.json", &problems)

            // 3. Malformed JSON / JSONC refusal preserves file byte-for-byte.
            let cursorURL = fakeHome.appendingPathComponent(".cursor/hooks.json")
            let badJSON = "{ // user comment\n  \"version\": 1 }\n"
            try? Data(badJSON.utf8).write(to: cursorURL)
            if case .failure(.unreadableConfig) = installer.install(adapterID: "cursor") {
                let untouched = try? String(contentsOf: cursorURL, encoding: .utf8)
                expect(untouched == badJSON, "malformed config file preserved byte-for-byte", &problems)
            } else {
                problems.append("installer did not refuse malformed JSON config")
            }

            // 4. Consent sheet flow via AgentActivityModel: nothing changes until Confirm, Turn Off cleans everything.
            let suite = "fc-selftest-agentsetup-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            let defaults = MemoryDefaults.suite(named: suite) ?? .standard
            let sockDir = URL(fileURLWithPath: "/tmp/db-setup-\(UUID().uuidString.prefix(8))", isDirectory: true)
            defer { try? fm.removeItem(at: sockDir) }
            let model = AgentActivityModel(
                preferences: AgentActivityPreferences(defaults: defaults),
                archive: AgentActivityArchive(directory: scratch.appendingPathComponent("archive")),
                socketURL: sockDir.appendingPathComponent("a.sock"),
                installer: installer,
                startsReceiver: true,
                now: { at(0) })
            defer { model.shutdown() }

            model.beginSetup(purpose: .turnOn)
            expect(model.setupSession != nil && !model.isMasterEnabled && !installer.isConfigured(adapterID: "opencode"),
                   "opening Connect sheet changes nothing before user clicks Connect", &problems)
            model.confirmSetup()
            expect(model.setupSession == nil
                   && model.isMasterEnabled
                   && model.isListening
                   && installer.isConfigured(adapterID: "opencode")
                   && installer.isConfigured(adapterID: "claude-code")
                   && model.installErrors["cursor"] != nil,
                   "confirmSetup wires valid tools, starts socket and reports fallback error for malformed cursor config", &problems)

            model.turnOffAll()
            expect(!model.isMasterEnabled
                   && !model.isListening
                   && !installer.isConfigured(adapterID: "opencode")
                   && !installer.isConfigured(adapterID: "claude-code")
                   && model.installErrors.isEmpty,
                   "turnOffAll cleanly removes all auto-installed observers and stops receiver", &problems)

            // 5. Onboarding includes the AI coding tools discovery card.
            let menuBarCards = FirstRunScript.chapter(.menuBar).cards
            expect(menuBarCards.contains(where: \.showsAgentSetup),
                   "Welcome tour includes the AI coding tools setup card", &problems)

            return problems
        }
    }
    #endif
}
