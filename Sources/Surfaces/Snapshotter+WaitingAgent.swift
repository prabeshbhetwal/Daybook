import Foundation

extension Snapshotter {
    /// Fixture showing several waiting AI coding agents ordered longest-wait-first
    /// with honest per-row Open actions: peer-proven apps ("Open Terminal",
    /// "Open Cursor"), custom-tool link ("Open session"), and an unprovable peer
    /// (no button).
    static func waitingAgentStore() -> SessionStore {
        let store = FixtureFactory.store(for: .running)
        let now = store.now()
        let defaults = FixtureFactory.fixtureDefaults("waiting-agents")
        let prefs = AgentActivityPreferences(defaults: defaults)
        for id in ["claude-code", "codex-app-server", "gemini-cli", AgentAdapterRegistry.customAdapterID] {
            prefs.setEnabled(true, for: id)
        }
        let archive = AgentActivityArchive(directory: FixtureFactory.scratchDirectory())
        let model = AgentActivityModel(
            preferences: prefs,
            archive: archive,
            socketURL: nil,
            startsReceiver: false,
            now: { now })

        let terminalID = AgentProcessIdentity(pid: 4100, startTimeSec: 1_700_000_000, startTimeUsec: 123_456)
        let cursorID = AgentProcessIdentity(pid: 4200, startTimeSec: 1_700_000_010, startTimeUsec: 654_321)

        store.waitingAgentEnvironment = WaitingAgentEnvironment(
            probeProcess: { _ in nil },
            openApp: { _ in true },
            openConfirmedURL: { _ in true },
            ownPID: 999,
            ownBundleID: FocusConstants.bundleIdentifier)

        store.attach(agentActivity: model)

        // 1. Longest wait (6m): Claude Code hosted in Terminal -> "Open Terminal"
        model.ingest(AgentActivityEvent(
            schemaVersion: 1,
            provider: "claude-code",
            providerDisplayName: "Claude Code",
            adapterID: "claude-code",
            mode: .cliInteractive,
            sourceInstance: "snap-term",
            sessionID: "claude-daybook",
            turnID: nil,
            requestID: "req-claude-1",
            eventType: .waitOpened,
            waitKind: .approval,
            resolution: nil,
            endReason: nil,
            timestamp: now.addingTimeInterval(-6 * 60),
            eventID: "snap-evt-1",
            workspace: AgentWorkspace(path: "/Users/you/Projects/Daybook"),
            sessionLink: nil,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: false),
            host: AgentHostEvidence(
                bundleID: "com.apple.Terminal",
                appName: "Terminal",
                process: terminalID)))

        // 2. Second wait (2m): Codex hosted in Cursor -> "Open Cursor"
        model.ingest(AgentActivityEvent(
            schemaVersion: 1,
            provider: "codex",
            providerDisplayName: "Codex",
            adapterID: "codex-app-server",
            mode: .appServer,
            sourceInstance: "snap-cursor",
            sessionID: "codex-api",
            turnID: nil,
            requestID: "req-codex-1",
            eventType: .waitOpened,
            waitKind: .input,
            resolution: nil,
            endReason: nil,
            timestamp: now.addingTimeInterval(-2 * 60),
            eventID: "snap-evt-2",
            workspace: AgentWorkspace(path: "/Users/you/Projects/api-server"),
            sessionLink: nil,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: true),
            host: AgentHostEvidence(
                bundleID: "com.todesktop.230313mzl4w4u92",
                appName: "Cursor",
                process: cursorID)))

        // 3. Third wait (1m): Custom adapter with verified HTTPS session link -> "Open session"
        model.ingest(AgentActivityEvent(
            schemaVersion: 1,
            provider: "acme",
            providerDisplayName: "Acme",
            adapterID: AgentAdapterRegistry.customAdapterID,
            mode: .remoteCloud,
            sourceInstance: "snap-custom",
            sessionID: "acme-web",
            turnID: nil,
            requestID: "req-acme-1",
            eventType: .waitOpened,
            waitKind: .review,
            resolution: nil,
            endReason: nil,
            timestamp: now.addingTimeInterval(-65),
            eventID: "snap-evt-3",
            workspace: AgentWorkspace(path: "/Users/you/Projects/web-app"),
            sessionLink: AgentSessionLink(url: "https://agents.example.com/sessions/42", label: "Open session"),
            capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input, .review], supportsParallelRequests: true),
            host: nil))

        // 4. Shortest wait (20s): Gemini CLI with no provable peer host -> no Open button
        model.ingest(AgentActivityEvent(
            schemaVersion: 1,
            provider: "gemini-cli",
            providerDisplayName: "Gemini CLI",
            adapterID: "gemini-cli",
            mode: .cliInteractive,
            sourceInstance: "snap-tmux",
            sessionID: "gemini-scratch",
            turnID: nil,
            requestID: "req-gemini-1",
            eventType: .waitOpened,
            waitKind: .approval,
            resolution: nil,
            endReason: nil,
            timestamp: now.addingTimeInterval(-20),
            eventID: "snap-evt-4",
            workspace: AgentWorkspace(path: "/Users/you/Projects/scratch"),
            sessionLink: nil,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: false),
            host: nil))

        store.syncAgentActivityReadModels()
        return store
    }
}
