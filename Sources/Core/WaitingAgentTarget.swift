import Foundation

/// Process identity pairing a PID with its kernel creation timestamp so PID reuse
/// after a process exits can never be mistaken for the original host.
struct AgentProcessIdentity: Codable, Equatable, Hashable {
    let pid: Int32
    /// Process birth timestamp in Unix seconds when observed.
    let startTime: TimeInterval?

    /// Tolerance when comparing kernel `proc_bsdinfo` timestamps against
    /// `NSRunningApplication.launchDate` (1.5 seconds).
    static let startTimeTolerance: TimeInterval = 1.5

    init?(pid: Int32, startTime: TimeInterval? = nil) {
        guard pid > 1 else { return nil }
        if let startTime {
            guard startTime.isFinite,
                  startTime > 0,
                  startTime <= AgentEventValidator.maxUnixTimestampSeconds else {
                return nil
            }
        }
        self.pid = pid
        self.startTime = startTime
    }

    /// True only when `live` has the exact same PID and a verified matching birth
    /// time. A missing birth time on either side is rejected so an unverified PID
    /// cannot silently match a reused process.
    func matchesVerified(live: AgentProcessIdentity) -> Bool {
        guard pid == live.pid,
              let expected = startTime,
              let actual = live.startTime else {
            return false
        }
        return abs(expected - actual) <= Self.startTimeTolerance
    }
}

/// Evidence about the local app or window hosting an agent session.
/// Treated as untrusted until verified against live running applications and
/// process birth times. Ephemeral only: never persisted to AgentActivityArchive.
struct AgentHostEvidence: Codable, Equatable, Hashable {
    static let maxBundleIDChars = 128
    static let maxWindowTitleChars = 160

    /// Hosting regular application's bundle identifier (e.g. "com.apple.Terminal").
    var bundleID: String?
    /// Hosting application's display name when known.
    var appName: String?
    /// Verified or reported hosting process identity.
    var process: AgentProcessIdentity?
    /// Optional window title hint used only to pick a unique window inside the
    /// already-proven hosting app.
    var windowTitle: String?
    /// Optional window number hint matched only within the proven hosting app.
    var windowNumber: Int?
    /// True when `bundleID`/`process` came from kernel-verified peer process
    /// lineage (`OwningApp`) rather than untrusted event JSON.
    var verifiedByProcessTree: Bool = false

    static func sanitized(bundleID: String? = nil,
                          appName: String? = nil,
                          pid: Int32? = nil,
                          startTime: TimeInterval? = nil,
                          windowTitle: String? = nil,
                          windowNumber: Int? = nil,
                          verifiedByProcessTree: Bool = false) -> AgentHostEvidence? {
        let cleanBundle = cleanBundleID(bundleID)
        let cleanApp = AgentEventValidator.cleanDisplayName(appName)
        let cleanTitle = cleanWindowTitle(windowTitle)
        let cleanWindowNum = windowNumber.flatMap { $0 > 0 ? $0 : nil }
        let process = pid.flatMap { AgentProcessIdentity(pid: $0, startTime: startTime) }

        guard cleanBundle != nil || process != nil || cleanTitle != nil || cleanWindowNum != nil else {
            return nil
        }
        return AgentHostEvidence(
            bundleID: cleanBundle,
            appName: cleanApp,
            process: process,
            windowTitle: cleanTitle,
            windowNumber: cleanWindowNum,
            verifiedByProcessTree: verifiedByProcessTree)
    }

    /// Merges incoming host evidence into existing session host evidence.
    /// Kernel-verified process-tree evidence always takes precedence over untrusted
    /// JSON hints, while still allowing a newer verified host or window hint to update.
    static func merge(existing: AgentHostEvidence?, incoming: AgentHostEvidence?) -> AgentHostEvidence? {
        guard let incoming else { return existing }
        guard let existing else { return incoming }

        if incoming.verifiedByProcessTree {
            let sameApp = incoming.bundleID != nil && incoming.bundleID == existing.bundleID
            return AgentHostEvidence(
                bundleID: incoming.bundleID ?? existing.bundleID,
                appName: incoming.appName ?? (sameApp ? existing.appName : nil),
                process: incoming.process ?? (sameApp ? existing.process : nil),
                windowTitle: incoming.windowTitle ?? (sameApp ? existing.windowTitle : nil),
                windowNumber: incoming.windowNumber ?? (sameApp ? existing.windowNumber : nil),
                verifiedByProcessTree: true)
        }

        if existing.verifiedByProcessTree {
            // Never let unverified JSON override a kernel-verified hosting app;
            // only accept window hints when they do not contradict the verified bundle ID.
            let contradictsBundle = incoming.bundleID != nil
                && existing.bundleID != nil
                && incoming.bundleID != existing.bundleID
            guard !contradictsBundle else { return existing }
            return AgentHostEvidence(
                bundleID: existing.bundleID,
                appName: existing.appName,
                process: existing.process,
                windowTitle: incoming.windowTitle ?? existing.windowTitle,
                windowNumber: incoming.windowNumber ?? existing.windowNumber,
                verifiedByProcessTree: true)
        }

        return AgentHostEvidence(
            bundleID: incoming.bundleID ?? existing.bundleID,
            appName: incoming.appName ?? existing.appName,
            process: incoming.process ?? existing.process,
            windowTitle: incoming.windowTitle ?? existing.windowTitle,
            windowNumber: incoming.windowNumber ?? existing.windowNumber,
            verifiedByProcessTree: false)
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

    private static func cleanWindowTitle(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return nil
        }
        return String(trimmed.prefix(maxWindowTitleChars))
    }
}

/// Snapshot of one live window inside a verified running application.
struct LiveHostWindow: Equatable, Hashable {
    let windowNumber: Int?
    let title: String
    /// Canonicalised local filesystem path if the window exposes a document URL.
    let documentPath: String?
    /// Index in the app's window list used by the App layer to raise it.
    let windowIndex: Int

    init(windowNumber: Int? = nil,
         title: String,
         documentPath: String? = nil,
         windowIndex: Int = 0) {
        self.windowNumber = windowNumber
        self.title = title
        self.documentPath = documentPath
        self.windowIndex = windowIndex
    }
}

/// Snapshot of one currently running regular (Dock) application, supplied by the App layer.
struct LiveHostApp: Equatable, Hashable {
    let pid: Int32
    let startTime: TimeInterval?
    let bundleID: String
    let localizedName: String
    let isTerminated: Bool
    let isRegularApp: Bool
    /// Populated only when window inspection is already available without asking
    /// for new macOS permissions.
    let windows: [LiveHostWindow]

    init(pid: Int32,
         startTime: TimeInterval?,
         bundleID: String,
         localizedName: String,
         isTerminated: Bool = false,
         isRegularApp: Bool = true,
         windows: [LiveHostWindow] = []) {
        self.pid = pid
        self.startTime = startTime
        self.bundleID = bundleID
        self.localizedName = localizedName
        self.isTerminated = isTerminated
        self.isRegularApp = isRegularApp
        self.windows = windows
    }
}

/// What clicking Open (or pressing the global shortcut) will actually do for a
/// waiting coding agent. Always honest: never claims "Open session" when only
/// an app can be brought forward, and returns `.none` when nothing is proven.
enum WaitingAgentTarget: Equatable {
    struct VerifiedCustomLink: Equatable, Hashable {
        let sessionKey: AgentSessionKey
        let url: URL
        let label: String
        let destination: String
    }

    struct VerifiedHostApp: Equatable, Hashable {
        let pid: Int32
        let startTime: TimeInterval?
        let bundleID: String
        let name: String
    }

    /// A verified custom-tool web/loopback session link (always asks confirmation).
    case sessionLink(VerifiedCustomLink)
    /// One unambiguously matched window inside a verified running hosting app.
    case window(app: VerifiedHostApp, window: LiveHostWindow)
    /// A verified running hosting app (brought forward; never launches a quit app).
    case app(VerifiedHostApp)
    /// Nothing can be proven, or the hosting process/app exited or was reused.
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
        case .window(let app, _):
            return "Open \(app.name) window"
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
        case .window(let app, let window):
            if !window.title.isEmpty {
                return "Bring the \(app.name) window “\(window.title)” forward"
            }
            return "Bring the matching \(app.name) window forward"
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
        case .window(let app, _):
            return "Brings the \(app.name) window hosting \(providerDisplayName) forward"
        case .app(let app):
            return "Brings \(app.name) forward for \(providerDisplayName)"
        case .none:
            return nil
        }
    }
}

/// Pure Core resolver deciding how close Daybook can honestly jump to a waiting
/// coding agent: verified link -> exact window -> hosting app -> none.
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

    /// Choice order:
    /// 1. Verified custom-tool session link (always confirmed before opening).
    /// 2. Exact uniquely matched window of the verified running hosting app.
    /// 3. Verified running hosting app itself (never launches a quit or different app).
    /// 4. `.none` when nothing can be proven or the host exited / PID was reused.
    static func resolve(for item: AgentAttentionItem,
                        liveApps: [LiveHostApp],
                        ownPID: Int32,
                        ownBundleID: String) -> WaitingAgentTarget {
        if let link = verifiedCustomLink(for: item) {
            return .sessionLink(link)
        }
        guard let host = item.host,
              let liveApp = verifiedLiveApp(for: host,
                                            in: liveApps,
                                            ownPID: ownPID,
                                            ownBundleID: ownBundleID) else {
            return .none
        }
        let appName = liveApp.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appName.isEmpty else { return .none }
        let verifiedApp = WaitingAgentTarget.VerifiedHostApp(
            pid: liveApp.pid,
            startTime: liveApp.startTime,
            bundleID: liveApp.bundleID,
            name: appName)

        if let matchedWindow = matchUniqueWindow(in: liveApp.windows,
                                                 host: host,
                                                 workspacePath: item.workspacePath,
                                                 workspaceName: item.workspaceName) {
            return .window(app: verifiedApp, window: matchedWindow)
        }
        return .app(verifiedApp)
    }

    /// Re-verifies at click time that the agent is still waiting AND its target is
    /// still valid (protecting against waits resolved or apps quit between drawing
    /// and clicking).
    static func resolveForClick(sessionKey: AgentSessionKey,
                                in currentItems: [AgentAttentionItem],
                                liveApps: [LiveHostApp],
                                ownPID: Int32,
                                ownBundleID: String) -> ClickResolution {
        guard let current = currentItems.first(where: { $0.sessionKey == sessionKey }) else {
            return .waitAlreadyResolved
        }
        let target = resolve(for: current, liveApps: liveApps, ownPID: ownPID, ownBundleID: ownBundleID)
        guard target.isActionable else {
            return .unavailable(item: current)
        }
        return .resolved(item: current, target: target)
    }

    /// Resolves the global shortcut target: longest-waiting agent first.
    /// If several agents are waiting and the oldest has no provable target, falls
    /// forward in longest-wait-first order to the next provable waiting agent.
    static func resolveLongestWaiting(in currentItems: [AgentAttentionItem],
                                      liveApps: [LiveHostApp],
                                      ownPID: Int32,
                                      ownBundleID: String) -> ShortcutResolution {
        guard !currentItems.isEmpty else { return .nothingWaiting }
        let ordered = currentItems.sorted { lhs, rhs in
            if lhs.waitingSince != rhs.waitingSince { return lhs.waitingSince < rhs.waitingSince }
            return lhs.id < rhs.id
        }
        for item in ordered {
            let target = resolve(for: item, liveApps: liveApps, ownPID: ownPID, ownBundleID: ownBundleID)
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

    /// Walks a sender PID through `OwningApp` to identify its running hosting app
    /// and birth time. Rejects PID <= 1, Daybook itself, zombies/unreadable PIDs,
    /// and mismatched birth times.
    static func resolveHostFromProcessTree(
        senderPID: Int32,
        expectedStartTime: TimeInterval? = nil,
        lookup: (Int32) -> ProcessInfoLite?,
        processStartTime: (Int32) -> TimeInterval?,
        appName: (Int32) -> String?,
        runningApps: Set<String>,
        runningAppByBundleID: (String) -> (pid: Int32, startTime: TimeInterval?, name: String)?,
        ownPID: Int32,
        ownBundleID: String
    ) -> AgentHostEvidence? {
        guard senderPID > 1, senderPID != ownPID, let sender = lookup(senderPID) else {
            return nil
        }
        if let expectedStartTime {
            guard let actualStart = processStartTime(senderPID),
                  abs(actualStart - expectedStartTime) <= AgentProcessIdentity.startTimeTolerance else {
                return nil
            }
        }
        if let owner = OwningApp.resolveProcess(sender, lookup: lookup),
           owner.pid > 1,
           owner.pid != ownPID,
           let bundleID = owner.bundleID,
           bundleID != ownBundleID,
           let ownerStart = processStartTime(owner.pid) {
            return AgentHostEvidence.sanitized(
                bundleID: bundleID,
                appName: appName(owner.pid),
                pid: owner.pid,
                startTime: ownerStart,
                verifiedByProcessTree: true)
        }
        if let bundleID = OwningApp.resolve(sender, lookup: lookup, runningApps: runningApps),
           bundleID != ownBundleID,
           let live = runningAppByBundleID(bundleID),
           live.pid > 1,
           live.pid != ownPID,
           let liveStart = live.startTime {
            return AgentHostEvidence.sanitized(
                bundleID: bundleID,
                appName: live.name,
                pid: live.pid,
                startTime: liveStart,
                verifiedByProcessTree: true)
        }
        return nil
    }

    // MARK: - Private Matching

    private static func verifiedLiveApp(for host: AgentHostEvidence,
                                        in liveApps: [LiveHostApp],
                                        ownPID: Int32,
                                        ownBundleID: String) -> LiveHostApp? {
        let candidates = liveApps.filter {
            !$0.isTerminated && $0.isRegularApp && $0.pid > 1 && $0.pid != ownPID && $0.bundleID != ownBundleID
        }

        if let recordedProcess = host.process {
            // A PID without a verified birth time cannot be distinguished from a
            // reused PID after exit, so refuse it.
            guard recordedProcess.startTime != nil else { return nil }
            guard let live = candidates.first(where: { $0.pid == recordedProcess.pid }),
                  let liveIdentity = AgentProcessIdentity(pid: live.pid, startTime: live.startTime),
                  recordedProcess.matchesVerified(live: liveIdentity) else {
                return nil
            }
            if let expectedBundle = host.bundleID, live.bundleID != expectedBundle {
                return nil
            }
            return live
        }

        if let expectedBundle = host.bundleID, expectedBundle != ownBundleID {
            let matches = candidates.filter { $0.bundleID == expectedBundle }
            if matches.count == 1 { return matches[0] }
            // Multiple running instances without a PID: ambiguous.
            return nil
        }

        return nil
    }

    static func matchUniqueWindow(in windows: [LiveHostWindow],
                                  host: AgentHostEvidence,
                                  workspacePath: String?,
                                  workspaceName: String?) -> LiveHostWindow? {
        guard !windows.isEmpty else { return nil }

        if let number = host.windowNumber {
            let matches = windows.filter { $0.windowNumber == number }
            if matches.count == 1 { return matches[0] }
            if matches.count > 1 { return nil }
        }

        if let title = host.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            let matches = windows.filter {
                $0.title.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(title) == .orderedSame
            }
            if matches.count == 1 { return matches[0] }
            if matches.count > 1 { return nil }
        }

        if let rawPath = workspacePath, !rawPath.isEmpty {
            let cleanWorkspace = normalisePath(rawPath)
            let docMatches = windows.filter { window in
                guard let rawDoc = window.documentPath, !rawDoc.isEmpty else { return false }
                let cleanDoc = normalisePath(rawDoc)
                return cleanDoc == cleanWorkspace
                    || cleanDoc.hasPrefix(cleanWorkspace + "/")
                    || cleanWorkspace.hasPrefix(cleanDoc + "/")
            }
            if docMatches.count == 1 { return docMatches[0] }
            if docMatches.count > 1 { return nil }
        }

        let needle = preferredWorkspaceToken(workspaceName: workspaceName, workspacePath: workspacePath)
        if let needle, needle.count >= 2 {
            let titleMatches = windows.filter { containsToken($0.title, token: needle) }
            if titleMatches.count == 1 { return titleMatches[0] }
        }

        return nil
    }

    private static func normalisePath(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private static func preferredWorkspaceToken(workspaceName: String?, workspacePath: String?) -> String? {
        if let name = workspaceName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let path = workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            let leaf = URL(fileURLWithPath: normalisePath(path)).lastPathComponent
            return leaf.isEmpty || leaf == "/" ? nil : leaf
        }
        return nil
    }

    /// Matches `token` inside `text` case-insensitively only at word/path boundaries
    /// so short folder names never match unrelated words.
    static func containsToken(_ text: String, token: String) -> Bool {
        let lowerText = text.lowercased()
        let lowerToken = token.lowercased()
        guard !lowerToken.isEmpty else { return false }
        var searchStart = lowerText.startIndex
        while let range = lowerText.range(of: lowerToken, range: searchStart..<lowerText.endIndex) {
            let leadingOK: Bool
            if range.lowerBound == lowerText.startIndex {
                leadingOK = true
            } else {
                let prev = lowerText[lowerText.index(before: range.lowerBound)]
                leadingOK = isBoundary(prev)
            }
            let trailingOK: Bool
            if range.upperBound == lowerText.endIndex {
                trailingOK = true
            } else {
                let next = lowerText[range.upperBound]
                trailingOK = isBoundary(next)
            }
            if leadingOK && trailingOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    private static func isBoundary(_ ch: Character) -> Bool {
        !ch.isLetter && !ch.isNumber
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
