import Foundation

/// Outcome of trying to jump to a waiting AI coding agent from a row button,
/// menu bar command, or global shortcut.
enum WaitingAgentOpenOutcome: Equatable {
    case opened(WaitingAgentTarget)
    case needsLinkConfirmation(WaitingAgentTarget.VerifiedCustomLink)
    case waitAlreadyResolved
    case nothingWaiting
    case unavailable(AgentAttentionItem)
}

/// Bridges `WaitingAgentTargetResolver` and `WaitingAgentEnvironment` onto
/// `SessionStore` so surfaces read precomputed targets without querying live
/// processes or windows inside SwiftUI view bodies.
extension SessionStore {

    /// Recomputes proven Open targets for every currently waiting agent.
    func refreshWaitingAgentTargets() {
        let items = agentAttentionItems
        guard !items.isEmpty else {
            if !waitingAgentTargets.isEmpty { waitingAgentTargets = [:] }
            return
        }
        let bundleIDs = Set(items.compactMap { $0.host?.bundleID })
        let liveApps = waitingAgentEnvironment.liveApps(bundleIDs)
        var next: [String: WaitingAgentTarget] = [:]
        next.reserveCapacity(items.count)
        for item in items {
            next[item.id] = WaitingAgentTargetResolver.resolve(
                for: item,
                liveApps: liveApps,
                ownPID: waitingAgentEnvironment.ownPID,
                ownBundleID: waitingAgentEnvironment.ownBundleID)
        }
        if waitingAgentTargets != next {
            waitingAgentTargets = next
        }
    }

    /// Precomputed target for a waiting agent row in SwiftUI views.
    func waitingAgentTarget(for item: AgentAttentionItem) -> WaitingAgentTarget {
        waitingAgentTargets[item.id] ?? .none
    }

    /// Longest-waiting agent that currently has a proven Open target, for menu bar
    /// actions and status summaries.
    var primaryWaitingAgentAction: (item: AgentAttentionItem, target: WaitingAgentTarget)? {
        for item in agentAttentionItems {
            let target = waitingAgentTarget(for: item)
            if target.isActionable {
                return (item, target)
            }
        }
        return nil
    }

    /// Opens the specific waiting agent for `sessionKey` after re-checking that
    /// the wait is still active and its target is still live.
    /// Never approves anything for the agent and never modifies the user's session.
    @discardableResult
    func openWaitingAgent(sessionKey: AgentSessionKey) -> WaitingAgentOpenOutcome {
        let items = agentAttentionItems
        let bundleIDs = Set(items.compactMap { $0.host?.bundleID })
        let liveApps = waitingAgentEnvironment.liveApps(bundleIDs)
        let resolution = WaitingAgentTargetResolver.resolveForClick(
            sessionKey: sessionKey,
            in: items,
            liveApps: liveApps,
            ownPID: waitingAgentEnvironment.ownPID,
            ownBundleID: waitingAgentEnvironment.ownBundleID)
        return executeOpenResolution(resolution)
    }

    /// Opens the longest-waiting agent (global shortcut & menu bar command).
    /// Returns `.nothingWaiting` when no agent needs attention.
    /// Never approves anything for the agent and never modifies the user's session.
    @discardableResult
    func openLongestWaitingAgent() -> WaitingAgentOpenOutcome {
        let items = agentAttentionItems
        guard !items.isEmpty else { return .nothingWaiting }
        let bundleIDs = Set(items.compactMap { $0.host?.bundleID })
        let liveApps = waitingAgentEnvironment.liveApps(bundleIDs)
        let resolution = WaitingAgentTargetResolver.resolveLongestWaiting(
            in: items,
            liveApps: liveApps,
            ownPID: waitingAgentEnvironment.ownPID,
            ownBundleID: waitingAgentEnvironment.ownBundleID)
        switch resolution {
        case .nothingWaiting:
            return .nothingWaiting
        case .unavailable(let item):
            refreshWaitingAgentTargets()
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
            refreshWaitingAgentTargets()
            return .waitAlreadyResolved
        case .unavailable(let item):
            refreshWaitingAgentTargets()
            return .unavailable(item)
        case .resolved(let item, let target):
            return performTargetOpen(target, for: item)
        }
    }

    private func performTargetOpen(_ target: WaitingAgentTarget, for item: AgentAttentionItem) -> WaitingAgentOpenOutcome {
        switch target {
        case .sessionLink(let link):
            return .needsLinkConfirmation(link)
        case .window, .app:
            let opened = waitingAgentEnvironment.openTarget(target)
            if !opened {
                refreshWaitingAgentTargets()
                return .unavailable(item)
            }
            return .opened(target)
        case .none:
            refreshWaitingAgentTargets()
            return .unavailable(item)
        }
    }
}
