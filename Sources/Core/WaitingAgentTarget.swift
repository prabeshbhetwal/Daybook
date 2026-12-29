import Foundation

/// Exact kernel process identity pairing a PID with its microsecond birth time
/// (`pbi_start_tvsec`, `pbi_start_tvusec`). Compared with zero tolerance so PID
/// reuse after exit is always refused.
struct AgentProcessIdentity: Codable, Equatable, Hashable {
    let pid: Int32
    let startTimeSec: UInt64
    let startTimeUsec: UInt64

    init?(pid: Int32, startTimeSec: UInt64, startTimeUsec: UInt64) {
        guard pid > 1,
              (startTimeSec > 0 || startTimeUsec > 0),
              startTimeUsec < 1_000_000 else {
            return nil
        }
        self.pid = pid
        self.startTimeSec = startTimeSec
        self.startTimeUsec = startTimeUsec
    }

    /// Exact equality on PID and microsecond kernel birth time (zero tolerance).
    func matchesExact(_ live: AgentProcessIdentity) -> Bool {
        pid == live.pid
            && startTimeSec == live.startTimeSec
            && startTimeUsec == live.startTimeUsec
    }
}

/// Kernel-proven evidence of the local regular app hosting an agent wait,
/// derived solely by walking the socket peer PID's parents at connection time.
/// Ephemeral only: never persisted to `AgentActivityArchive`.
struct AgentHostEvidence: Codable, Equatable, Hashable {
    static let maxBundleIDChars = 128

    /// Hosting regular application's bundle identifier (e.g. "com.apple.Terminal").
    let bundleID: String
    /// Hosting application's display name (e.g. "Terminal").
    let appName: String
    /// Exact kernel process identity of the hosting application.
    let process: AgentProcessIdentity

    init?(bundleID: String?, appName: String?, process: AgentProcessIdentity?) {
        guard let cleanBundle = Self.cleanBundleID(bundleID),
              let cleanApp = AgentEventValidator.cleanDisplayName(appName),
              let process else {
            return nil
        }
        self.bundleID = cleanBundle
        self.appName = cleanApp
        self.process = process
    }

    static func cleanBundleID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.count <= maxBundleIDChars else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              trimmed.contains(".") else { return nil }
        return trimmed
    }
}

/// Host binding state attached to one open wait.
/// Conflicting proven hosts within an open wait clear the app button; the next
/// wait starts clean without inheriting anything from earlier waits.
enum AgentHostBinding: Codable, Equatable, Hashable {
    case proven(AgentHostEvidence)
    case conflicted

    var provenHost: AgentHostEvidence? {
        if case .proven(let host) = self { return host }
        return nil
    }
}

/// One single-read snapshot of a process for waiting-agent host resolution.
/// Parent PID, owner UID, exact kernel start time, and kernel process name all
/// come from the same single kernel read (`sysctl` `KERN_PROC_PID`).
struct WaitingAgentProcessNode: Equatable {
    let identity: AgentProcessIdentity
    let parent: Int32?
    let ownerUID: UInt32
    let executablePath: String?
    let kernelProcessName: String?
    let bundleID: String?
    let appName: String?
    let isRegularApp: Bool

    init(identity: AgentProcessIdentity,
         parent: Int32?,
         ownerUID: UInt32,
         executablePath: String? = nil,
         kernelProcessName: String? = nil,
         bundleID: String? = nil,
         appName: String? = nil,
         isRegularApp: Bool = false) {
        self.identity = identity
        self.parent = parent
        self.ownerUID = ownerUID
        self.executablePath = executablePath
        self.kernelProcessName = kernelProcessName
        self.bundleID = bundleID
        self.appName = appName
        self.isRegularApp = isRegularApp
    }

    /// Root-owned `/usr/bin/login` intermediary spawned by Apple Terminal and
    /// other terminals between the terminal app and the user's shell.
    /// - When the executable path is readable, it must be exactly `/usr/bin/login`.
    /// - When the path cannot be read (e.g. `EPERM`), accept only when owner is
    ///   root (`0`) and the kernel process name is `login`.
    var isAllowedRootLoginIntermediary: Bool {
        guard ownerUID == 0 else { return false }
        if let path = executablePath {
            return path == "/usr/bin/login"
        }
        return kernelProcessName == "login"
    }
}

/// Single-process live probe result read at click time for one PID only.
struct LiveHostProcess: Equatable, Hashable {
    let identity: AgentProcessIdentity
    let bundleID: String
    let localizedName: String
    let isRegularApp: Bool
    let isTerminated: Bool

    init(identity: AgentProcessIdentity,
         bundleID: String,
         localizedName: String,
         isRegularApp: Bool = true,
         isTerminated: Bool = false) {
        self.identity = identity
        self.bundleID = bundleID
        self.localizedName = localizedName
        self.isRegularApp = isRegularApp
        self.isTerminated = isTerminated
    }
}

/// What clicking Open (or pressing the global shortcut) will actually do for a
/// waiting coding agent: verified custom link, verified running host app, or none.
enum WaitingAgentTarget: Equatable, Hashable {
    struct VerifiedCustomLink: Equatable, Hashable {
        let sessionKey: AgentSessionKey
        let url: URL
        let label: String
        let destination: String
    }

    struct VerifiedHostApp: Equatable, Hashable {
        /// Stored kernel identity captured at connection time (never replaced by a
        /// newly read timestamp before the final activation check).
        let process: AgentProcessIdentity
        let bundleID: String
        let name: String
    }

    /// A verified custom-tool web/loopback session link (always asks confirmation).
    case sessionLink(VerifiedCustomLink)
    /// A verified running hosting app (brought forward; never launches a quit app).
    case app(VerifiedHostApp)
    /// Nothing can be proven, hosts conflicted, or the hosting process exited / was reused.
    case none

    var isActionable: Bool {
        if case .none = self { return false }
        return true
    }

    var requiresConfirmation: Bool {
        if case .sessionLink = self { return true }
        return false
    }

    /// Plain, honest button title describing what will really happen.
    var buttonTitle: String? {
        switch self {
        case .sessionLink(let link):
            return link.label
        case .app(let app):
            return "Open \(app.name)"
        case .none:
            return nil
        }
    }

    var helpText: String? {
        switch self {
        case .sessionLink(let link):
            return "Open \(link.destination) (\(link.url.absoluteString))"
        case .app(let app):
            return "Bring \(app.name) forward"
        case .none:
            return nil
        }
    }

    func accessibilityHint(for providerDisplayName: String) -> String? {
        switch self {
        case .sessionLink(let link):
            return "Asks before opening \(link.destination) for \(providerDisplayName)"
        case .app(let app):
            return "Brings \(app.name) forward for \(providerDisplayName)"
        case .none:
            return nil
        }
    }
}

/// Specific session and target named by a menu item (e.g. Session menu).
/// Clicking it acts only on this exact session and target; if gone, it does nothing.
struct NamedWaitingAgentAction: Equatable, Hashable {
    let sessionKey: AgentSessionKey
    let target: WaitingAgentTarget

    var buttonTitle: String? { target.buttonTitle }
}

/// Pure Core resolver deciding how close Daybook can honestly jump to a waiting
/// coding agent: verified custom link -> verified hosting app -> none.
enum WaitingAgentTargetResolver {

    enum ClickResolution: Equatable {
        case resolved(item: AgentAttentionItem, target: WaitingAgentTarget)
        case waitAlreadyResolved
        case unavailable(item: AgentAttentionItem)
    }

    enum ShortcutResolution: Equatable {
        case nothingWaiting
        case resolved(item: AgentAttentionItem, target: WaitingAgentTarget)
        case unavailable(item: AgentAttentionItem)
    }

    /// Resolves a verified custom-tool session link, rejecting built-in adapters
    /// and any link that fails `AgentSessionLink` re-validation.
    static func verifiedCustomLink(for item: AgentAttentionItem) -> WaitingAgentTarget.VerifiedCustomLink? {
        guard AgentAdapterRegistry.isCustomAdapterID(item.adapterID),
              let link = item.sessionLink,
              let validated = AgentSessionLink(url: link.url, label: link.label),
              let url = URL(string: validated.url) else {
            return nil
        }
        return WaitingAgentTarget.VerifiedCustomLink(
            sessionKey: item.sessionKey,
            url: url,
            label: validated.label ?? "Open",
            destination: validated.destinationSummary)
    }

    /// Pure O(1) display projection from stored item evidence alone (zero process
    /// inspection). Custom links resolve first; otherwise uses the peer-proven
    /// host bound to the wait unless previously found stale.
    static func displayTarget(for item: AgentAttentionItem,
                              ownPID: Int32,
                              ownBundleID: String,
                              staleProcesses: Set<AgentProcessIdentity> = []) -> WaitingAgentTarget {
        if let link = verifiedCustomLink(for: item) {
            return .sessionLink(link)
        }
        guard let host = item.host,
              host.process.pid != ownPID,
              host.bundleID != ownBundleID,
              !staleProcesses.contains(host.process) else {
            return .none
        }
        return .app(WaitingAgentTarget.VerifiedHostApp(
            process: host.process,
            bundleID: host.bundleID,
            name: host.appName))
    }

    /// Resolves one waiting agent at click time.
    /// 1. Custom link first, without probing any process.
    /// 2. Otherwise probes ONLY the single stored host PID and compares its exact
    ///    microsecond birth time and bundle ID, passing the stored identity forward.
    static func resolveForExecution(for item: AgentAttentionItem,
                                    probeProcess: (Int32) -> LiveHostProcess?,
                                    ownPID: Int32,
                                    ownBundleID: String) -> WaitingAgentTarget {
        if let link = verifiedCustomLink(for: item) {
            return .sessionLink(link)
        }
        guard let host = item.host,
              host.process.pid != ownPID,
              host.bundleID != ownBundleID,
              let live = probeProcess(host.process.pid),
              !live.isTerminated,
              live.isRegularApp,
              live.bundleID == host.bundleID,
              host.process.matchesExact(live.identity) else {
            return .none
        }
        // Pass the stored process identity (never a newly read one) to the final check.
        return .app(WaitingAgentTarget.VerifiedHostApp(
            process: host.process,
            bundleID: host.bundleID,
            name: host.appName))
    }

    /// Re-verifies at click time that the session is still waiting and its target
    /// is still live.
    static func resolveForClick(sessionKey: AgentSessionKey,
                                in currentItems: [AgentAttentionItem],
                                probeProcess: (Int32) -> LiveHostProcess?,
                                ownPID: Int32,
                                ownBundleID: String) -> ClickResolution {
        guard let current = currentItems.first(where: { $0.sessionKey == sessionKey }) else {
            return .waitAlreadyResolved
        }
        let target = resolveForExecution(for: current,
                                         probeProcess: probeProcess,
                                         ownPID: ownPID,
                                         ownBundleID: ownBundleID)
        guard target.isActionable else {
            return .unavailable(item: current)
        }
        return .resolved(item: current, target: target)
    }

    /// Re-verifies a named Session menu action: acts ONLY on the exact session and
    /// target it named. If that wait resolved or its target changed, does nothing:
    /// `.unavailable` is only for the named app failing its own check, because
    /// the caller then stops offering that app.
    static func resolveForNamedAction(_ action: NamedWaitingAgentAction,
                                      in currentItems: [AgentAttentionItem],
                                      probeProcess: (Int32) -> LiveHostProcess?,
                                      ownPID: Int32,
                                      ownBundleID: String) -> ClickResolution {
        guard let current = currentItems.first(where: { $0.sessionKey == action.sessionKey }) else {
            return .waitAlreadyResolved
        }
        switch action.target {
        case .sessionLink(let expectedLink):
            guard let liveLink = verifiedCustomLink(for: current), liveLink == expectedLink else {
                return .waitAlreadyResolved
            }
            return .resolved(item: current, target: .sessionLink(expectedLink))
        case .app(let expectedApp):
            // Ensure no custom link replaced the target and the wait is still bound to the exact host.
            guard verifiedCustomLink(for: current) == nil,
                  let host = current.host,
                  host.process == expectedApp.process,
                  host.bundleID == expectedApp.bundleID else {
                return .waitAlreadyResolved
            }
            guard host.process.pid != ownPID,
                  host.bundleID != ownBundleID,
                  let live = probeProcess(expectedApp.process.pid),
                  !live.isTerminated,
                  live.isRegularApp,
                  live.bundleID == expectedApp.bundleID,
                  expectedApp.process.matchesExact(live.identity) else {
                return .unavailable(item: current)
            }
            return .resolved(item: current, target: .app(expectedApp))
        case .none:
            return .unavailable(item: current)
        }
    }

    /// Global shortcut target: longest-waiting agent at press time.
    static func resolveLongestWaiting(in currentItems: [AgentAttentionItem],
                                      probeProcess: (Int32) -> LiveHostProcess?,
                                      ownPID: Int32,
                                      ownBundleID: String) -> ShortcutResolution {
        guard !currentItems.isEmpty else { return .nothingWaiting }
        let ordered = currentItems.sorted { lhs, rhs in
            if lhs.waitingSince != rhs.waitingSince { return lhs.waitingSince < rhs.waitingSince }
            return lhs.id < rhs.id
        }
        for item in ordered {
            let target = resolveForExecution(for: item,
                                             probeProcess: probeProcess,
                                             ownPID: ownPID,
                                             ownBundleID: ownBundleID)
            if target.isActionable {
                return .resolved(item: item, target: target)
            }
        }
        return .unavailable(item: ordered[0])
    }

    /// Re-validates a previously offered custom-tool link right after user confirmation.
    /// Returns nil if the wait resolved or the session's link changed in the meantime.
    static func confirmedCustomURL(_ link: WaitingAgentTarget.VerifiedCustomLink,
                                   in currentItems: [AgentAttentionItem]) -> URL? {
        guard let current = currentItems.first(where: { $0.sessionKey == link.sessionKey }),
              verifiedCustomLink(for: current) == link else {
            return nil
        }
        return link.url
    }

    private static let maxHostParents = 16

    /// Walks ONLY the socket peer PID's parent chain using single-read process
    /// snapshots (`WaitingAgentProcessNode`).
    ///
    /// Rules enforced:
    /// - Connecting peer and final regular app must both belong to `currentUID`.
    /// - A root-owned intermediary may be passed through only when its executable
    ///   is `/usr/bin/login` (or, if unreadable, owner is root and kernel name is `login`).
    /// - Never matches by bundle-ID prefix; tmux, SSH, and detached sessions return nil.
    /// - Read consistency: records the peer's exact identity before the walk and
    ///   confirms it is unchanged after; each parent PID and start time come from
    ///   the same single read.
    static func resolveHostFromProcessTree(
        senderPID: Int32,
        currentUID: UInt32,
        lookup: (Int32) -> WaitingAgentProcessNode?,
        ownPID: Int32,
        ownBundleID: String
    ) -> AgentHostEvidence? {
        guard senderPID > 1,
              senderPID != ownPID,
              let sender = lookup(senderPID),
              sender.identity.pid == senderPID,
              sender.ownerUID == currentUID else {
            return nil
        }

        let initialPeerIdentity = sender.identity
        var owner: WaitingAgentProcessNode?

        if sender.isRegularApp, sender.bundleID != nil {
            owner = sender
        } else {
            var seen: Set<Int32> = [senderPID]
            var next = sender.parent
            for _ in 0..<maxHostParents {
                guard let pid = next,
                      pid > 1,
                      seen.insert(pid).inserted,
                      let node = lookup(pid),
                      node.identity.pid == pid else {
                    break
                }
                if node.ownerUID == currentUID {
                    if node.isRegularApp, node.bundleID != nil {
                        owner = node
                        break
                    }
                    next = node.parent
                } else if node.isAllowedRootLoginIntermediary {
                    next = node.parent
                } else {
                    break
                }
            }
        }

        guard let resolvedOwner = owner,
              resolvedOwner.ownerUID == currentUID,
              resolvedOwner.identity.pid > 1,
              resolvedOwner.identity.pid != ownPID,
              let bundleID = resolvedOwner.bundleID,
              bundleID != ownBundleID else {
            return nil
        }

        // Confirm the peer's exact identity is still unchanged after the walk.
        guard let peerAfter = lookup(senderPID),
              peerAfter.ownerUID == currentUID,
              peerAfter.identity.matchesExact(initialPeerIdentity) else {
            return nil
        }

        return AgentHostEvidence(
            bundleID: bundleID,
            appName: resolvedOwner.appName,
            process: resolvedOwner.identity)
    }
}

/// Brief non-activating HUD copy when the global "Open the agent that needs you"
/// shortcut cannot jump to a waiting agent.
enum WaitingAgentShortcutNotice {
    struct Message: Equatable {
        let title: String
        let detail: String
        let symbolName: String
    }

    static func message(for resolution: WaitingAgentTargetResolver.ShortcutResolution) -> Message? {
        switch resolution {
        case .nothingWaiting:
            return Message(
                title: "No agent is waiting for you",
                detail: "Nothing needs your attention right now.",
                symbolName: "checkmark.circle")
        case .unavailable(let item):
            return Message(
                title: "Can’t open \(item.providerDisplayName)",
                detail: "Its app isn’t running or couldn’t be identified.",
                symbolName: "exclamationmark.circle")
        case .resolved:
            return nil
        }
    }
}
