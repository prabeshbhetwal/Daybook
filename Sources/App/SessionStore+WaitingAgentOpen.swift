import Foundation

/// Outcome of trying to jump to a waiting AI coding agent from a row button,
/// named Session menu item, or global shortcut.
enum WaitingAgentOpenOutcome: Equatable {
    case opened(WaitingAgentTarget)
    case needsLinkConfirmation(WaitingAgentTarget.VerifiedCustomLink)
    case waitAlreadyResolved
    case nothingWaiting
    case unavailable(AgentAttentionItem)
}

/// Bridges `WaitingAgentTargetResolver` and `WaitingAgentEnvironment` onto
/// `SessionStore`. Display targets are pure O(1) projections from peer-proven
/// wait evidence (zero process scans in views, ticks, or refreshes); clicking
/// checks only the single stored host PID.
extension SessionStore {

    /// Drops stale-process entries that no longer correspond to any waiting agent.
    func pruneStaleWaitingAgentProcesses() {
        guard !staleWaitingAgentProcesses.isEmpty else { return }
        let active = Set(agentAttentionItems.compactMap { $0.host?.process })
        let pruned = staleWaitingAgentProcesses.intersection(active)
        if pruned != staleWaitingAgentProcesses {
            staleWaitingAgentProcesses = pruned
        }
    }

    /// Pure O(1) target for rendering a waiting agent row (never inspects processes).
    func waitingAgentTarget(for item: AgentAttentionItem) -> WaitingAgentTarget {
        WaitingAgentTargetResolver.displayTarget(
            for: item,
            ownPID: waitingAgentEnvironment.ownPID,
            ownBundleID: waitingAgentEnvironment.ownBundleID,
            staleProcesses: staleWaitingAgentProcesses)
    }

    /// Specific session and target to offer in the Session menu bar item.
    var primaryNamedWaitingAgentAction: NamedWaitingAgentAction? {
        for item in agentAttentionItems {
            let target = waitingAgentTarget(for: item)
            if target.isActionable {
                return NamedWaitingAgentAction(sessionKey: item.sessionKey, target: target)
            }
        }
        return nil
    }

    /// Opens the specific waiting agent for `sessionKey` after re-checking that
    /// the wait is still active. Custom links resolve first with zero process probes;
    /// app targets probe ONLY that single stored PID.
    /// Never approves anything for the agent and never modifies the user's session.
    @discardableResult
    func openWaitingAgent(sessionKey: AgentSessionKey) -> WaitingAgentOpenOutcome {
        let resolution = WaitingAgentTargetResolver.resolveForClick(
            sessionKey: sessionKey,
            in: agentAttentionItems,
            probeProcess: waitingAgentEnvironment.probeProcess,
            ownPID: waitingAgentEnvironment.ownPID,
            ownBundleID: waitingAgentEnvironment.ownBundleID)
        return executeOpenResolution(resolution)
    }

    /// Opens ONLY the exact session and target named by a Session menu item.
    /// If that wait resolved or its target changed, does nothing.
    @discardableResult
    func openNamedWaitingAgent(_ action: NamedWaitingAgentAction) -> WaitingAgentOpenOutcome {
        let resolution = WaitingAgentTargetResolver.resolveForNamedAction(
            action,
            in: agentAttentionItems,
            probeProcess: waitingAgentEnvironment.probeProcess,
            ownPID: waitingAgentEnvironment.ownPID,
            ownBundleID: waitingAgentEnvironment.ownBundleID)
        return executeOpenResolution(resolution)
    }

    /// Global shortcut action: picks the longest-waiting actionable agent at press time.
    /// Returns `.nothingWaiting` when no agent needs attention.
    /// Never approves anything for the agent and never modifies the user's session.
    @discardableResult
    func openLongestWaitingAgent() -> WaitingAgentOpenOutcome {
        let items = agentAttentionItems
        guard !items.isEmpty else { return .nothingWaiting }
        let resolution = WaitingAgentTargetResolver.resolveLongestWaiting(
            in: items,
            probeProcess: waitingAgentEnvironment.probeProcess,
            ownPID: waitingAgentEnvironment.ownPID,
            ownBundleID: waitingAgentEnvironment.ownBundleID)
        switch resolution {
        case .nothingWaiting:
            return .nothingWaiting
        case .unavailable(let item):
            markHostStaleIfPresent(for: item)
            return .unavailable(item)
        case .resolved(let item, let target):
            return performTargetOpen(target, for: item)
        }
    }

    /// Opens a custom-tool session link ONLY after explicit user confirmation,
    /// re-checking that the wait is still active and the link has not changed.
    @discardableResult
    func confirmOpenWaitingAgentLink(_ link: WaitingAgentTarget.VerifiedCustomLink) -> Bool {
        guard let url = WaitingAgentTargetResolver.confirmedCustomURL(link, in: agentAttentionItems) else {
            return false
        }
        return waitingAgentEnvironment.openConfirmedURL(url)
    }

    // MARK: - Private

    private func executeOpenResolution(_ resolution: WaitingAgentTargetResolver.ClickResolution) -> WaitingAgentOpenOutcome {
        switch resolution {
        case .waitAlreadyResolved:
            return .waitAlreadyResolved
        case .unavailable(let item):
            markHostStaleIfPresent(for: item)
            return .unavailable(item)
        case .resolved(let item, let target):
            return performTargetOpen(target, for: item)
        }
    }

    private func performTargetOpen(_ target: WaitingAgentTarget, for item: AgentAttentionItem) -> WaitingAgentOpenOutcome {
        switch target {
        case .sessionLink(let link):
            return .needsLinkConfirmation(link)
        case .app(let app):
            let opened = waitingAgentEnvironment.openApp(app)
            if !opened {
                staleWaitingAgentProcesses.insert(app.process)
                return .unavailable(item)
            }
            return .opened(target)
        case .none:
            markHostStaleIfPresent(for: item)
            return .unavailable(item)
        }
    }

    private func markHostStaleIfPresent(for item: AgentAttentionItem) {
        if let process = item.host?.process {
            staleWaitingAgentProcesses.insert(process)
        }
    }
}
