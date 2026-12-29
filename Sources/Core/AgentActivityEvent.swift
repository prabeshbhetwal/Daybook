import Foundation

/// How an AI coding agent is being run. Support in one mode never implies
/// support in another: CLI interactive, CLI headless, IDE, desktop, app-server,
/// RPC and remote/cloud sessions have distinct observable surfaces.
enum AgentMode: String, Codable, Hashable, CaseIterable {
    case cliInteractive = "cli_interactive"
    case cliHeadless = "cli_headless"
    case ide = "ide"
    case desktop = "desktop"
    case appServer = "app_server"
    case rpc = "rpc"
    case remoteCloud = "remote_cloud"
    case unknown = "unknown"

    var displayName: String {
        switch self {
        case .cliInteractive: return "Terminal"
        case .cliHeadless: return "Background"
        case .ide: return "IDE"
        case .desktop: return "Desktop"
        case .appServer: return "App server"
        case .rpc: return "External tool"
        case .remoteCloud: return "Remote"
        case .unknown: return "Other"
        }
    }
}

/// Why an agent is genuinely blocked on a human. Only emitted when an adapter
/// proves the prompt is actually waiting on human action.
enum AgentWaitKind: String, Codable, Hashable, CaseIterable {
    case approval
    case input
    case review

    var displayName: String {
        switch self {
        case .approval: return "Waiting for approval"
        case .input: return "Waiting for input"
        case .review: return "Waiting for review"
        }
    }

    var shortLabel: String {
        switch self {
        case .approval: return "Approval"
        case .input: return "Input"
        case .review: return "Review"
        }
    }
}

/// How a pending human wait ended, when known.
enum AgentWaitResolution: String, Codable, Hashable, CaseIterable {
    case approved
    case rejected
    case cancelled
    case superseded
    case unknown
}

/// How an agent session ended.
enum AgentEndReason: String, Codable, Hashable, CaseIterable {
    case normal
    case interrupted
    case abrupt
    case deleted
    case unknown
}

/// Why a session moved to `unknown` rather than resolved or ended.
enum AgentUnknownReason: String, Codable, Hashable, CaseIterable {
    case sourceDisconnected = "source_disconnected"
    case staleTimeout = "stale_timeout"
    case appRestarted = "app_restarted"
    case sleepWake = "sleep_wake"
    case clockDiscontinuity = "clock_discontinuity"
}

/// Normalized, provider-agnostic event kinds in schema v1.
enum AgentEventType: String, Codable, Hashable, CaseIterable {
    case sessionStarted = "session_started"
    case working = "working"
    case waitOpened = "wait_opened"
    case waitResolved = "wait_resolved"
    case turnIdle = "turn_idle"
    case sessionEnded = "session_ended"
    case heartbeat = "heartbeat"
    case sourceDisconnected = "source_disconnected"
}

/// Which side of one tool call a working event reports, when the tool says.
enum AgentStepPhase: String, Codable, Hashable {
    case began, finished
}

/// Support status recorded in the compatibility matrix and Settings UI.
/// Never label fixture-only or limited support as verified live.
enum AgentSupportStatus: String, Codable, Hashable, CaseIterable {
    case verifiedLive = "verified_live"
    case limited = "limited"
    case fixtureOnly = "fixture_only"
    case unsupported = "unsupported"

    var displayName: String {
        switch self {
        case .verifiedLive: return "Verified live"
        case .limited: return "Limited"
        case .fixtureOnly: return "Fixture only"
        case .unsupported: return "Unsupported"
        }
    }
}

/// Capabilities proven by an adapter for a given provider + mode. The engine
/// refuses to open a wait for any `AgentWaitKind` not present in
/// `provenWaitKinds`, preventing lifecycle-only adapters from inventing waits.
struct AgentCapabilities: Codable, Equatable, Hashable {
    var provenWaitKinds: Set<AgentWaitKind>
    /// True when the source maintains a live stream and reliably correlates
    /// individual pending request IDs across parallel prompts.
    var supportsParallelRequests: Bool

    init(provenWaitKinds: Set<AgentWaitKind> = [],
         supportsParallelRequests: Bool = false) {
        self.provenWaitKinds = provenWaitKinds
        self.supportsParallelRequests = supportsParallelRequests
    }

    static let lifecycleOnly = AgentCapabilities(provenWaitKinds: [], supportsParallelRequests: false)
}

/// Reliably mapped workspace identity reported by the adapter itself.
/// Daybook never guesses a workspace from whichever window happens to be frontmost.
struct AgentWorkspace: Codable, Equatable, Hashable {
    /// Canonicalised directory or repository path when reliably supplied by the adapter.
    var path: String
    /// Compact repo/folder display label derived safely from `path` or adapter metadata.
    var displayName: String
    /// Optional git worktree or workspace identifier to distinguish sibling worktrees.
    var worktreeID: String?

    init?(path: String?, displayName: String? = nil, worktreeID: String? = nil) {
        guard let rawPath = path?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty,
              rawPath.utf8.count <= AgentEventValidator.maxWorkspacePathBytes,
              !rawPath.contains("\u{0}"),
              !rawPath.contains("\n"),
              !rawPath.contains("\r") else {
            return nil
        }
        let cleanedPath = Self.normalisePath(rawPath)
        guard !cleanedPath.isEmpty else { return nil }
        self.path = cleanedPath
        if let explicit = displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            self.displayName = String(explicit.prefix(AgentEventValidator.maxDisplayNameChars))
        } else {
            let leaf = URL(fileURLWithPath: cleanedPath).lastPathComponent
            self.displayName = leaf.isEmpty || leaf == "/"
                ? cleanedPath
                : String(leaf.prefix(AgentEventValidator.maxDisplayNameChars))
        }
        if let wt = worktreeID?.trimmingCharacters(in: .whitespacesAndNewlines), !wt.isEmpty {
            self.worktreeID = String(wt.prefix(AgentEventValidator.maxIdentifierChars))
        } else {
            self.worktreeID = nil
        }
    }

    /// Stable grouping key for workspace-scoped attribution; distinct worktrees
    /// with distinct paths never collapse into one bucket.
    var canonicalKey: String {
        if let worktreeID, !worktreeID.isEmpty {
            return "\(path)#\(worktreeID)"
        }
        return path
    }

    private static func normalisePath(_ raw: String) -> String {
        var trimmed = raw
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }
}

/// Optional documented deep link back to a session. Validated against safe
/// schemes; never fabricated when the provider does not supply one.
struct AgentSessionLink: Codable, Equatable, Hashable {
    var url: String
    var label: String?

    /// Schemes allowed for documented custom-adapter session links. Excludes
    /// local IDE/app URI handlers (`vscode`, `cursor`, `claude`, `codex`,
    /// `opencode`, `antigravity`), `file`, `javascript`, `data` and arbitrary
    /// executable schemes.
    static let allowedSchemes: Set<String> = ["https", "http"]

    private static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]

    init?(url: String?, label: String? = nil) {
        guard let raw = url?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.utf8.count <= AgentEventValidator.maxLinkBytes,
              !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
              let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              Self.allowedSchemes.contains(scheme),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              URL(string: raw) != nil else {
            return nil
        }
        if scheme == "http" {
            // Plain HTTP is only permitted for loopback local web UIs.
            guard Self.loopbackHosts.contains(host) else { return nil }
        }
        self.url = raw
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines),
           !label.isEmpty,
           !label.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            self.label = String(label.prefix(64))
        } else {
            self.label = nil
        }
    }

    /// Concise `scheme://host` (plus `:port` when present) summary for clear UI
    /// display and link-opening confirmations.
    var destinationSummary: String {
        guard let components = URLComponents(string: url),
              let scheme = components.scheme?.lowercased(),
              let rawHost = components.host?.lowercased(),
              !rawHost.isEmpty else {
            return url
        }
        let host: String
        if rawHost.contains(":") && !(rawHost.hasPrefix("[") && rawHost.hasSuffix("]")) {
            host = "[\(rawHost)]"
        } else {
            host = rawHost
        }
        if let port = components.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }
}

/// Scoped session identity: two adapters, providers or source instances emitting
/// the exact same opaque `sessionID` never collide.
struct AgentSessionKey: Codable, Equatable, Hashable {
    let adapterID: String?
    let provider: String
    let mode: AgentMode
    let sourceInstance: String
    let sessionID: String

    init(adapterID: String? = nil,
         provider: String,
         mode: AgentMode,
         sourceInstance: String,
         sessionID: String) {
        self.adapterID = adapterID
        self.provider = provider
        self.mode = mode
        self.sourceInstance = sourceInstance
        self.sessionID = sessionID
    }

    var effectiveAdapterNamespace: String {
        if let adapterID, !adapterID.isEmpty { return adapterID }
        return provider
    }

    // Opaque identifiers can contain any separator. Frame each field by its
    // byte count after normalization so equal Swift strings have the same ID.
    fileprivate static func framed(_ value: String) -> String {
        let normalized = value.precomposedStringWithCanonicalMapping
        return "\(normalized.utf8.count):\(normalized)"
    }

    var storageKey: String {
        [effectiveAdapterNamespace, provider, mode.rawValue, sourceInstance, sessionID]
            .map(Self.framed).joined()
    }

    static func == (lhs: AgentSessionKey, rhs: AgentSessionKey) -> Bool {
        lhs.effectiveAdapterNamespace == rhs.effectiveAdapterNamespace
            && lhs.provider == rhs.provider
            && lhs.mode == rhs.mode
            && lhs.sourceInstance == rhs.sourceInstance
            && lhs.sessionID == rhs.sessionID
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(effectiveAdapterNamespace)
        hasher.combine(provider)
        hasher.combine(mode)
        hasher.combine(sourceInstance)
        hasher.combine(sessionID)
    }
}

/// Versioned normalized event consumed by `AgentActivityEngine`.
/// Contains zero prompts, commands, tool inputs/outputs, transcripts,
/// screenshots or credentials — sensitive fields are dropped before this type
/// can even be constructed.
struct AgentActivityEvent: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    /// Opaque provider slug (e.g. "claude-code", "codex", "opencode", "custom").
    var provider: String
    /// Optional adapter-supplied human label; UI never hard-codes provider names.
    var providerDisplayName: String?
    /// Adapter identifier used for opt-in gating (defaults to `provider` if omitted).
    var adapterID: String?
    var mode: AgentMode
    var sourceInstance: String
    var sessionID: String
    var turnID: String?
    var requestID: String?
    var eventType: AgentEventType
    var waitKind: AgentWaitKind?
    var resolution: AgentWaitResolution?
    var endReason: AgentEndReason?
    var timestamp: Date
    var eventID: String?
    var workspace: AgentWorkspace?
    var sessionLink: AgentSessionLink?
    var capabilities: AgentCapabilities?
    /// Set only when the event opens or closes one tool call.
    var step: AgentStepPhase? = nil
    /// Ephemeral local host app/window evidence (never persisted to AgentActivityArchive).
    var host: AgentHostEvidence? = nil

    var effectiveAdapterID: String {
        if let adapterID, !adapterID.isEmpty { return adapterID }
        return provider
    }

    var effectiveProviderName: String {
        if let providerDisplayName, !providerDisplayName.isEmpty { return providerDisplayName }
        return Self.formatProviderSlug(provider)
    }

    var sessionKey: AgentSessionKey {
        AgentSessionKey(
            adapterID: effectiveAdapterID,
            provider: provider,
            mode: mode,
            sourceInstance: sourceInstance,
            sessionID: sessionID)
    }

    /// Deterministic deduplication key so duplicate delivery never adds time or
    /// opens duplicate waits even when `eventID` is omitted.
    var deduplicationFingerprint: String {
        if let eventID, !eventID.isEmpty {
            return "id|\(sessionKey.storageKey)|\(eventID)"
        }
        let rawMs = (timestamp.timeIntervalSince1970 * 1000.0).rounded()
        let msText: String
        if let exact = Int64(exactly: rawMs) {
            msText = String(exact)
        } else if rawMs.isNaN {
            msText = "nan"
        } else {
            msText = rawMs > 0 ? "max" : "min"
        }
        return [
            "fp",
            sessionKey.storageKey,
            eventType.rawValue,
            AgentSessionKey.framed(turnID ?? ""),
            AgentSessionKey.framed(requestID ?? ""),
            waitKind?.rawValue ?? "",
            resolution?.rawValue ?? "",
            endReason?.rawValue ?? "",
            step?.rawValue ?? "",
            msText
        ].joined(separator: "|")
    }

    static func formatProviderSlug(_ slug: String) -> String {
        slug.split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map { part in
                let lower = part.lowercased()
                if lower == "cli" || lower == "ide" || lower == "rpc" || lower == "mcp" {
                    return lower.uppercased()
                }
                return lower.prefix(1).uppercased() + lower.dropFirst()
            }
            .joined(separator: " ")
    }
}

/// Validation failures returned by `AgentEventValidator`. Every failure is safe
/// and non-fatal: malformed or oversized frames are rejected cleanly.
enum AgentEventValidationError: Error, Equatable {
    case payloadTooLarge(bytes: Int)
    case invalidUTF8
    case invalidJSON
    case unsupportedSchemaVersion(Int)
    case missingRequiredField(String)
    case invalidField(String)
    case unsupportedWaitKind(AgentWaitKind)
}

/// Strict schema validator and boundary sanitizer for normalized schema v1 JSON.
/// Uses an explicit allowlist decoder so unknown/sensitive keys (prompts,
/// commands, tool inputs/outputs, transcripts, credentials, screenshots) are
/// discarded immediately and never enter memory or disk.
enum AgentEventValidator {
    static let maxPayloadBytes = 16_384
    static let maxProviderChars = 64
    static let maxIdentifierChars = 256
    static let maxDisplayNameChars = 128
    static let maxWorkspacePathBytes = 1_024
    static let maxLinkBytes = 512
    /// Upper bound for validated Unix timestamps (year 10000 UTC), well inside
    /// exact IEEE-754 millisecond precision and `Int64` range.
    static let maxUnixTimestampSeconds: TimeInterval = 253_402_300_800

    /// Lowercased keys explicitly stripped and never accepted in any raw
    /// envelope. Every entry is lowercase so `.lowercased()` matching catches
    /// camelCase, snake_case, and mixed-case variants consistently.
    static let forbiddenSensitiveKeys: Set<String> = [
        "prompt", "prompts", "command", "commands", "tool_input", "toolinput",
        "tool_response", "toolresponse", "tool_output", "tooloutput", "args",
        "arguments", "transcript", "transcript_path", "transcriptpath",
        "messages", "content", "last_assistant_message", "lastuserinput",
        "prompt_response", "llm_request", "llm_response", "screenshot",
        "screenshots", "env", "credentials", "credential", "token", "api_key",
        "apikey", "authorization", "password", "secret", "secrets", "cookies",
        "cookie", "cookieheader", "diff", "patch", "stdout", "stderr", "stdin",
        "questions", "fields", "resources", "save",
        "initialprompt", "initial_prompt", "toolargs", "tool_args",
        "toolresult", "tool_result", "textresultforllm", "text_result_for_llm",
        "tool_info", "toolinfo", "edits", "old_string", "new_string",
        "file_path", "filepath", "output", "attachments", "message", "title",
        "url", "details", "input", "body", "headers", "header", "bearer",
        "accesstoken", "access_token", "refreshtoken", "refresh_token",
        "sessiontoken", "session_token", "privatekey", "private_key",
        "passphrase", "raw", "text", "code", "snippet", "response",
        "request_body", "response_body", "error_message", "stack", "stacktrace"
    ]

    /// Wire-format struct decoding ONLY allowlisted fields. Any extra JSON keys
    /// (including sensitive payloads) are ignored by `JSONDecoder`.
    private struct WireEventV1: Decodable {
        let schemaVersion: Int?
        let provider: String?
        let providerDisplayName: String?
        let adapterID: String?
        let mode: String?
        let sourceInstance: String?
        let sessionID: String?
        let turnID: String?
        let requestID: String?
        let eventType: String?
        let waitKind: String?
        let resolution: String?
        let endReason: String?
        let timestamp: FlexibleTimestamp?
        let eventID: String?
        let workspace: WireWorkspace?
        let sessionLink: WireSessionLink?
        let capabilities: WireCapabilities?
        let host: WireHost?
    }

    private struct WireHost: Decodable {
        let pid: Int32?
        let processStartTime: Double?
        let bundleID: String?
        let appName: String?
        let windowTitle: String?
        let windowNumber: Int?
    }

    private struct WireWorkspace: Decodable {
        let path: String?
        let displayName: String?
        let worktreeID: String?
    }

    private struct WireSessionLink: Decodable {
        let url: String?
        let label: String?
    }

    private struct WireCapabilities: Decodable {
        let provenWaitKinds: [String]?
        let supportsParallelRequests: Bool?
    }

    private enum FlexibleTimestamp: Decodable {
        case date(Date)

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let num = try? container.decode(Double.self) {
                guard num.isFinite, num > 0 else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid numeric timestamp")
                }
                // Accept Unix milliseconds (> 1e11) or Unix seconds.
                let seconds = num > 100_000_000_000 ? num / 1000.0 : num
                guard seconds.isFinite, seconds > 0, seconds <= AgentEventValidator.maxUnixTimestampSeconds else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "timestamp out of range")
                }
                self = .date(Date(timeIntervalSince1970: seconds))
                return
            }
            if let text = try? container.decode(String.self) {
                if let parsed = AgentTimestampParser.parse(text) {
                    let seconds = parsed.timeIntervalSince1970
                    guard seconds.isFinite, seconds > 0, seconds <= AgentEventValidator.maxUnixTimestampSeconds else {
                        throw DecodingError.dataCorruptedError(in: container, debugDescription: "timestamp out of range")
                    }
                    self = .date(parsed)
                    return
                }
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid timestamp")
        }

        var value: Date {
            switch self {
            case .date(let d): return d
            }
        }
    }

    static func decodeAndValidate(_ data: Data,
                                  fallbackTimestamp: Date? = nil,
                                  requireExplicitCustomAdapter: Bool = false)
        -> Result<AgentActivityEvent, AgentEventValidationError> {
        guard data.count <= maxPayloadBytes else {
            return .failure(.payloadTooLarge(bytes: data.count))
        }
        guard !data.isEmpty, String(data: data, encoding: .utf8) != nil else {
            return .failure(.invalidUTF8)
        }
        let wire: WireEventV1
        do {
            wire = try JSONDecoder().decode(WireEventV1.self, from: data)
        } catch {
            return .failure(.invalidJSON)
        }
        let version = wire.schemaVersion ?? -1
        guard version == AgentActivityEvent.currentSchemaVersion else {
            return .failure(.unsupportedSchemaVersion(version))
        }
        guard let provider = cleanSlug(wire.provider, maxChars: maxProviderChars) else {
            return .failure(.missingRequiredField("provider"))
        }
        guard let modeRaw = wire.mode, let mode = AgentMode(rawValue: modeRaw) else {
            return .failure(.invalidField("mode"))
        }
        guard let sourceInstance = cleanIdentifier(wire.sourceInstance) else {
            return .failure(.missingRequiredField("sourceInstance"))
        }
        guard let sessionID = cleanIdentifier(wire.sessionID) else {
            return .failure(.missingRequiredField("sessionID"))
        }
        guard let eventTypeRaw = wire.eventType, let eventType = AgentEventType(rawValue: eventTypeRaw) else {
            return .failure(.invalidField("eventType"))
        }
        guard let timestamp = wire.timestamp?.value ?? fallbackTimestamp else {
            return .failure(.missingRequiredField("timestamp"))
        }
        let unixSeconds = timestamp.timeIntervalSince1970
        guard unixSeconds.isFinite, unixSeconds > 0, unixSeconds <= maxUnixTimestampSeconds else {
            return .failure(.invalidField("timestamp"))
        }
        let waitKind: AgentWaitKind?
        if let rawWait = wire.waitKind {
            guard let parsed = AgentWaitKind(rawValue: rawWait) else {
                return .failure(.invalidField("waitKind"))
            }
            waitKind = parsed
        } else {
            waitKind = nil
        }
        if eventType == .waitOpened && waitKind == nil {
            return .failure(.missingRequiredField("waitKind"))
        }
        let resolution: AgentWaitResolution?
        if let rawRes = wire.resolution {
            guard let parsed = AgentWaitResolution(rawValue: rawRes) else {
                return .failure(.invalidField("resolution"))
            }
            resolution = parsed
        } else {
            resolution = nil
        }
        let endReason: AgentEndReason?
        if let rawEnd = wire.endReason {
            guard let parsed = AgentEndReason(rawValue: rawEnd) else {
                return .failure(.invalidField("endReason"))
            }
            endReason = parsed
        } else {
            endReason = nil
        }
        let capabilities: AgentCapabilities?
        if let wireCap = wire.capabilities {
            let kinds = Set((wireCap.provenWaitKinds ?? []).compactMap(AgentWaitKind.init(rawValue:)))
            capabilities = AgentCapabilities(
                provenWaitKinds: kinds,
                supportsParallelRequests: wireCap.supportsParallelRequests ?? false)
        } else {
            capabilities = nil
        }
        if eventType == .waitOpened, let kind = waitKind, let cap = capabilities, !cap.provenWaitKinds.contains(kind) {
            return .failure(.unsupportedWaitKind(kind))
        }

        // Schema v1 frames may only belong to the explicit `"custom"` adapter;
        // built-in adapters must flow through their own raw envelope normalizer.
        let adapterID: String
        if let rawAdapterID = wire.adapterID {
            guard let cleaned = cleanSlug(rawAdapterID, maxChars: maxProviderChars),
                  AgentAdapterRegistry.isCustomAdapterID(cleaned) else {
                return .failure(.invalidField("adapterID"))
            }
            adapterID = cleaned
        } else if requireExplicitCustomAdapter {
            return .failure(.invalidField("adapterID"))
        } else {
            adapterID = AgentAdapterRegistry.customAdapterID
        }

        let workspace = wire.workspace.flatMap {
            AgentWorkspace(path: $0.path, displayName: $0.displayName, worktreeID: $0.worktreeID)
        }
        let sessionLink = wire.sessionLink.flatMap {
            AgentSessionLink(url: $0.url, label: $0.label)
        }
        let host = wire.host.flatMap {
            AgentHostEvidence.sanitized(
                bundleID: $0.bundleID,
                appName: $0.appName,
                pid: $0.pid,
                startTime: $0.processStartTime,
                windowTitle: $0.windowTitle,
                windowNumber: $0.windowNumber,
                verifiedByProcessTree: false)
        }
        let displayName = cleanDisplayName(wire.providerDisplayName)

        return .success(AgentActivityEvent(
            schemaVersion: version,
            provider: provider,
            providerDisplayName: displayName,
            adapterID: adapterID,
            mode: mode,
            sourceInstance: sourceInstance,
            sessionID: sessionID,
            turnID: cleanIdentifier(wire.turnID),
            requestID: cleanIdentifier(wire.requestID),
            eventType: eventType,
            waitKind: waitKind,
            resolution: resolution,
            endReason: endReason,
            timestamp: timestamp,
            eventID: cleanIdentifier(wire.eventID),
            workspace: workspace,
            sessionLink: sessionLink,
            capabilities: capabilities,
            host: host
        ))
    }

    static func cleanSlug(_ raw: String?, maxChars: Int) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty, trimmed.count <= maxChars else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_.")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return trimmed
    }

    static func cleanIdentifier(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.count <= maxIdentifierChars,
              !trimmed.contains("\u{0}"),
              !trimmed.contains("\n"),
              !trimmed.contains("\r") else { return nil }
        return trimmed
    }

    static func cleanDisplayName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains("\u{0}"),
              !trimmed.contains("\n"),
              !trimmed.contains("\r") else { return nil }
        return String(trimmed.prefix(maxDisplayNameChars))
    }
}

/// Thread-safe ISO-8601 timestamp parser supporting fractional and whole seconds.
enum AgentTimestampParser {
    private static let lock = NSLock()
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let standard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return fractional.date(from: trimmed) ?? standard.date(from: trimmed)
    }

    static func format(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return fractional.string(from: date)
    }
}
