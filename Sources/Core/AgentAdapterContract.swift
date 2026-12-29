import Foundation

/// Metadata describing one documented agent adapter mode for Settings, docs
/// and opt-in toggling. Neither `AgentActivityEngine` nor Daybook's status UI
/// hard-codes providers: everything flows through this data-driven contract.
struct AgentAdapterDescriptor: Identifiable, Equatable {
    let id: String
    let provider: String
    let displayName: String
    let mode: AgentMode
    let testedVersion: String?
    let supportStatus: AgentSupportStatus
    let capabilities: AgentCapabilities
    let officialDocsURL: String
    let summary: String
    let setupInstructions: String
    let removalInstructions: String
    let limitationsNote: String

    /// True when Daybook can safely install and remove its read-only observer
    /// in the tool's official local config file on a single click.
    var supportsAutomaticSetup: Bool {
        switch id {
        case "opencode", "claude-code", "codex-cli", "antigravity", "cursor", "gemini-cli", "copilot", "t3-code":
            return true
        default:
            return false
        }
    }

    /// Plain-English tool name for everyday users.
    var plainTitle: String {
        switch id {
        case "opencode": return "OpenCode"
        case "claude-code": return "Claude Code"
        case "codex-cli": return "Codex"
        case "antigravity": return "Google Antigravity"
        case "cursor": return "Cursor"
        case "gemini-cli": return "Gemini CLI"
        case "copilot": return "GitHub Copilot CLI"
        case "codex-app-server": return "Codex App Server"
        case "pi": return "Pi"
        case "custom": return "Other or custom tool"
        default: return displayName
        }
    }

    /// Plain-English capability line without technical jargon.
    var plainCapabilitySummary: String {
        if id == "t3-code" { return "Uses only local run status for focus time" }
        if capabilities.provenWaitKinds.isEmpty {
            return "Shows when working or idle"
        }
        if capabilities.provenWaitKinds.contains(.input) {
            return "Shows when working or waiting for approval or reply"
        }
        return "Shows when working or waiting for approval"
    }

    /// Plain-English reason why manual setup is needed when `supportsAutomaticSetup` is false.
    var plainManualReason: String {
        switch id {
        case "codex-app-server":
            return "Used by apps or editors that launch Codex themselves. Adds approval and reply alerts for Codex."
        case "pi":
            return "Used when Pi runs inside another app or host launcher."
        case "custom":
            return "For any other coding tool or script that can send Daybook's simple status events."
        default:
            return "Use these steps if automatic setup could not update this tool's settings file."
        }
    }

    #if !MAS_BUILD
    /// Ready-to-copy command pointing at Daybook's staged local helper.
    func manualCopyCommand(installer: AgentAdapterInstaller) -> String {
        switch id {
        case "codex-app-server":
            return installer.codexBridgeCommand()
        case "pi":
            return installer.hookCommand(for: "pi", mode: .rpc)
        case "custom":
            return installer.normalizedPipeCommand()
        case "opencode":
            return installer.openCodePluginURL.path
        default:
            return installer.guardedHookCommand(for: id)
        }
    }

    /// Short, plain numbered steps shown only for manual tools or fallback recovery.
    func plainManualSteps(installer: AgentAdapterInstaller) -> [String] {
        switch id {
        case "codex-app-server":
            return [
                "Turn on Codex App Server here so Daybook listens for it.",
                "In the app that launches Codex, replace `codex app-server` with the command below.",
                "To disconnect later, turn it off here and switch back to `codex app-server`."
            ]
        case "pi":
            return [
                "Turn on Pi here so Daybook listens for it.",
                "In your Pi extension or launcher, forward status events to the command below.",
                "To disconnect later, turn it off here and remove the extension."
            ]
        case "custom":
            return [
                "Turn on Other or custom tool here so Daybook listens on this Mac.",
                "Send Daybook status events (one JSON line per event, no prompts or secrets) into the command below.",
                "To disconnect later, turn it off here and stop sending events."
            ]
        case "opencode":
            return [
                "Add the plugin folder path below to the plugins list in OpenCode's config file (~/.config/opencode/opencode.json).",
                "Restart OpenCode so the read-only plugin loads."
            ]
        default:
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let rawPath = installer.configURL(for: id)?.path
            let displayPath = rawPath.map { path in
                path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
            } ?? "your tool's hook settings"
            return [
                "Open \(displayPath) and add a read-only command hook running the command below.",
                "Start a new session in \(plainTitle) to see live status in Daybook."
            ]
        }
    }
    #endif
}

/// Envelope accepted over Daybook's local Unix socket when a lightweight hook
/// script forwards a provider-shaped payload to be normalized at the boundary.
/// Sensitive fields are dropped immediately during normalization and never
/// stored or persisted.
struct AgentAdapterRawEnvelope {
    let adapterID: String
    let mode: AgentMode?
    let sourceInstance: String
    let timestamp: Date
    let payload: [String: Any]

    /// Convenience for tests and local helpers: parses JSON bytes (strictly
    /// capped at `AgentEventValidator.maxPayloadBytes`) into either a normalized
    /// schema v1 event OR a raw adapter envelope, dropping sensitive keys first.
    static func normalizeIncoming(_ data: Data,
                                  fallbackTimestamp: Date = Date())
        -> Result<[AgentActivityEvent], AgentEventValidationError> {
        guard data.count <= AgentEventValidator.maxPayloadBytes else {
            return .failure(.payloadTooLarge(bytes: data.count))
        }
        guard !data.isEmpty, String(data: data, encoding: .utf8) != nil else {
            return .failure(.invalidUTF8)
        }
        guard let rawObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.invalidJSON)
        }
        // Path 1: Already a normalized schema v1 event (custom adapter only).
        if rawObject["schemaVersion"] != nil {
            switch AgentEventValidator.decodeAndValidate(
                data,
                fallbackTimestamp: fallbackTimestamp,
                requireExplicitCustomAdapter: true
            ) {
            case .success(let event):
                guard event.effectiveAdapterID == AgentAdapterRegistry.customAdapterID else {
                    return .failure(.invalidField("adapterID"))
                }
                return .success([event])
            case .failure(let error):
                return .failure(error)
            }
        }
        // Path 2: Provider-shaped raw envelope `{ "adapter": "...", "sourceInstance": "...", "payload": { ... } }`.
        guard let adapterRaw = rawObject["adapter"] as? String,
              let adapterID = AgentEventValidator.cleanSlug(adapterRaw, maxChars: AgentEventValidator.maxProviderChars) else {
            return .failure(.missingRequiredField("adapter"))
        }
        guard let payloadDict = rawObject["payload"] as? [String: Any] else {
            return .failure(.missingRequiredField("payload"))
        }
        let mode = (rawObject["mode"] as? String).flatMap(AgentMode.init(rawValue:))
        let sourceInstance = AgentEventValidator.cleanIdentifier(rawObject["sourceInstance"] as? String) ?? "local"
        let timestamp: Date
        if let tsStr = rawObject["timestamp"] as? String, let parsed = AgentTimestampParser.parse(tsStr),
           parsed.timeIntervalSince1970 > 0, parsed.timeIntervalSince1970 <= AgentEventValidator.maxUnixTimestampSeconds {
            timestamp = parsed
        } else if let tsNum = rawObject["timestamp"] as? Double, tsNum.isFinite, tsNum > 0 {
            let seconds = tsNum > 100_000_000_000 ? tsNum / 1000.0 : tsNum
            timestamp = (seconds.isFinite && seconds > 0 && seconds <= AgentEventValidator.maxUnixTimestampSeconds)
                ? Date(timeIntervalSince1970: seconds) : fallbackTimestamp
        } else {
            timestamp = fallbackTimestamp
        }
        let sanitizedPayload = stripSensitiveFields(from: payloadDict)
        let reportedHost = extractHostEvidence(from: rawObject)
        let envelope = AgentAdapterRawEnvelope(
            adapterID: adapterID,
            mode: mode,
            sourceInstance: sourceInstance,
            timestamp: timestamp,
            payload: sanitizedPayload)
        switch AgentAdapterNormalizer.normalize(envelope) {
        case .success(let events):
            guard let reportedHost else { return .success(events) }
            let enriched = events.map { event -> AgentActivityEvent in
                var copy = event
                copy.host = AgentHostEvidence.merge(existing: copy.host, incoming: reportedHost)
                return copy
            }
            return .success(enriched)
        case .failure(let error):
            return .failure(error)
        }
    }

    private static func extractHostEvidence(from rawObject: [String: Any]) -> AgentHostEvidence? {
        let hostDict = rawObject["host"] as? [String: Any]
        let senderPID = int32Value(rawObject["senderPID"]) ?? int32Value(hostDict?["pid"])
        let startTime: TimeInterval? = {
            if let num = hostDict?["processStartTime"] as? Double, num.isFinite, num > 0 {
                return num > 100_000_000_000 ? num / 1000.0 : num
            }
            if let num = hostDict?["processStartTime"] as? Int, num > 0 {
                let d = Double(num)
                return d > 100_000_000_000 ? d / 1000.0 : d
            }
            return nil
        }()
        let windowNumber: Int? = {
            if let n = hostDict?["windowNumber"] as? Int { return n }
            if let n = hostDict?["windowNumber"] as? Double, let exact = Int(exactly: n) { return exact }
            return nil
        }()
        return AgentHostEvidence.sanitized(
            bundleID: hostDict?["bundleID"] as? String,
            appName: hostDict?["appName"] as? String,
            pid: senderPID,
            startTime: startTime,
            windowTitle: hostDict?["windowTitle"] as? String,
            windowNumber: windowNumber,
            verifiedByProcessTree: false)
    }

    private static func int32Value(_ raw: Any?) -> Int32? {
        if let n = raw as? Int, let exact = Int32(exactly: n) { return exact }
        if let n = raw as? Int32 { return n }
        if let n = raw as? Int64, let exact = Int32(exactly: n) { return exact }
        if let n = raw as? Double, let exact = Int32(exactly: n) { return exact }
        return nil
    }

    /// Recursively strips sensitive keys (prompts, commands, tool inputs/outputs,
    /// transcripts, credentials, screenshots) before any provider normalizer
    /// even inspects the dictionary.
    static func stripSensitiveFields(from dict: [String: Any], depth: Int = 0) -> [String: Any] {
        guard depth < 6 else { return [:] }
        var clean: [String: Any] = [:]
        for (key, value) in dict {
            let lower = key.lowercased()
            if AgentEventValidator.forbiddenSensitiveKeys.contains(lower) {
                continue
            }
            if let nested = value as? [String: Any] {
                clean[key] = stripSensitiveFields(from: nested, depth: depth + 1)
            } else if let array = value as? [Any] {
                clean[key] = array.prefix(32).compactMap { elem -> Any? in
                    if let d = elem as? [String: Any] {
                        return stripSensitiveFields(from: d, depth: depth + 1)
                    }
                    if elem is String || elem is Int || elem is Double || elem is Bool {
                        return elem
                    }
                    return nil
                }
            } else if value is String || value is Int || value is Double || value is Bool || value is NSNull {
                clean[key] = value
            }
        }
        return clean
    }
}

/// Pure provider normalizers mapping documented hook/plugin/JSON-RPC payloads
/// into versioned schema v1 `AgentActivityEvent` values.
///
/// Key safety rules enforced per provider:
/// - Pre-permission hooks that run BEFORE policy evaluation or user prompting
///   (Copilot `permissionRequest`, Codex CLI `PermissionRequest`, Claude Code
///   `PermissionRequest`, OpenCode `permission.evaluate`, `PreToolUse`,
///   `beforeShellExecution`) NEVER emit `.waitOpened`.
/// - Ordinary completed turns (`Stop`, `AfterAgent`, `turn/completed`,
///   `session.idle`, `Notification(idle_prompt)`) ALWAYS emit `.turnIdle`,
///   never a human wait.
/// - Lifecycle-only providers (Antigravity, Cursor, VS Code) declare empty
///   `provenWaitKinds` and never invent waits.
enum AgentAdapterNormalizer {

    static func normalize(_ envelope: AgentAdapterRawEnvelope)
        -> Result<[AgentActivityEvent], AgentEventValidationError> {
        switch envelope.adapterID {
        case "codex-app-server":
            return normalizeCodexAppServer(envelope)
        case "codex-cli":
            return normalizeCodexCLI(envelope)
        case "claude-code":
            return normalizeClaudeCode(envelope)
        case "opencode":
            return normalizeOpenCode(envelope)
        case "gemini-cli":
            return normalizeGeminiCLI(envelope)
        case "antigravity":
            return normalizeAntigravity(envelope)
        case "cursor":
            return normalizeCursor(envelope)
        case "pi":
            return normalizePi(envelope)
        case "copilot", "vscode":
            return normalizeCopilotOrVSCode(envelope)
        default:
            return .failure(.invalidField("adapter"))
        }
    }

    // MARK: - 1. Codex App-Server (JSON-RPC v2 structured protocol)

    private static let codexAppServerCapabilities = AgentCapabilities(
        provenWaitKinds: [.approval, .input],
        supportsParallelRequests: true)

    private static func normalizeCodexAppServer(_ env: AgentAdapterRawEnvelope)
        -> Result<[AgentActivityEvent], AgentEventValidationError> {
        let p = env.payload
        guard let method = stringValue(p["method"]) else {
            return .failure(.missingRequiredField("method"))
        }
        let params = (p["params"] as? [String: Any]) ?? [:]
        let threadDict = params["thread"] as? [String: Any]
        let turnDict = params["turn"] as? [String: Any]

        let threadID = stringValue(params["threadId"])
            ?? stringValue(threadDict?["id"])
        guard let sessionID = AgentEventValidator.cleanIdentifier(threadID) else {
            // Non-thread server notifications (account, rateLimits, skills) are safely ignored.
            return .success([])
        }
        let turnID = AgentEventValidator.cleanIdentifier(
            stringValue(params["turnId"]) ?? stringValue(turnDict?["id"]))
        let cwd = stringValue(params["cwd"]) ?? stringValue(threadDict?["cwd"])
        let workspace = AgentWorkspace(path: cwd)
        let ts = extractTimestamp(from: params, fallback: env.timestamp)
        let mode = env.mode ?? .appServer

        func make(_ type: AgentEventType,
                  requestID: String? = nil,
                  waitKind: AgentWaitKind? = nil,
                  resolution: AgentWaitResolution? = nil,
                  endReason: AgentEndReason? = nil) -> AgentActivityEvent {
            AgentActivityEvent(
                schemaVersion: 1,
                provider: "codex",
                providerDisplayName: "Codex",
                adapterID: "codex-app-server",
                mode: mode,
                sourceInstance: env.sourceInstance,
                sessionID: sessionID,
                turnID: turnID,
                requestID: requestID,
                eventType: type,
                waitKind: waitKind,
                resolution: resolution,
                endReason: endReason,
                timestamp: ts,
                eventID: nil,
                workspace: workspace,
                sessionLink: nil,
                capabilities: codexAppServerCapabilities)
        }

        switch method {
        case "thread/started":
            return .success([make(.sessionStarted)])
        case "turn/started":
            return .success([make(.working)])
        case "turn/completed":
            return .success([make(.turnIdle)])
        case "thread/closed", "thread/archived", "thread/deleted":
            return .success([make(.sessionEnded, endReason: method == "thread/deleted" ? .deleted : .normal)])
        case "item/commandExecution/requestApproval",
             "item/fileChange/requestApproval",
             "item/permissions/requestApproval",
             "applyPatchApproval",
             "execCommandApproval":
            let reqID = AgentEventValidator.cleanIdentifier(
                idString(p["id"]) ?? stringValue(params["approvalId"]) ?? stringValue(params["itemId"]))
            return .success([make(.waitOpened, requestID: reqID, waitKind: .approval)])
        case "item/tool/requestUserInput":
            // Only blocking user-input requests represent a human wait.
            if let blocking = params["isBlocking"] as? Bool, !blocking {
                return .success([])
            }
            let reqID = AgentEventValidator.cleanIdentifier(
                idString(p["id"]) ?? stringValue(params["itemId"]))
            return .success([make(.waitOpened, requestID: reqID, waitKind: .input)])
        case "mcpServer/elicitation/request":
            let reqID = AgentEventValidator.cleanIdentifier(idString(p["id"]))
            return .success([make(.waitOpened, requestID: reqID, waitKind: .input)])
        case "serverRequest/resolved":
            let reqID = AgentEventValidator.cleanIdentifier(idString(params["requestId"]))
            let resolution = mapCodexResolution(stringValue(params["decision"]))
            return .success([make(.waitResolved, requestID: reqID, resolution: resolution)])
        case "thread/status/changed":
            guard let status = params["status"] as? [String: Any],
                  let statusType = stringValue(status["type"]) else { return .success([]) }
            switch statusType {
            case "idle":
                return .success([make(.turnIdle)])
            case "active":
                let flags = (status["activeFlags"] as? [String]) ?? []
                if flags.isEmpty { return .success([make(.working)]) }
                return .success([make(.heartbeat)])
            case "notLoaded":
                return .success([make(.sessionEnded, endReason: .normal)])
            case "systemError":
                return .success([make(.turnIdle)])
            default:
                return .success([])
            }
        case "source/disconnected":
            return .success([make(.sourceDisconnected)])
        default:
            return .success([])
        }
    }

    private static func mapCodexResolution(_ decision: String?) -> AgentWaitResolution {
        switch decision?.lowercased() {
        case "accept", "acceptforsession", "allow", "approved": return .approved
        case "decline", "deny", "rejected": return .rejected
        case "cancel", "cancelled": return .cancelled
        default: return .unknown
        }
    }

    // MARK: - 2. Codex CLI Hooks (Working / Idle / Ended lifecycle only)

    private static func normalizeCodexCLI(_ env: AgentAdapterRawEnvelope)
        -> Result<[AgentActivityEvent], AgentEventValidationError> {
        let p = env.payload
        guard let hookEvent = stringValue(p["hook_event_name"]) else {
            return .failure(.missingRequiredField("hook_event_name"))
        }
        guard let sessionID = AgentEventValidator.cleanIdentifier(stringValue(p["session_id"])) else {
            return .failure(.missingRequiredField("session_id"))
        }
        let turnID = AgentEventValidator.cleanIdentifier(stringValue(p["turn_id"]))
        let workspace = AgentWorkspace(path: stringValue(p["cwd"]))
        let ts = extractTimestamp(from: p, fallback: env.timestamp)
        let mode = env.mode ?? .cliInteractive

        func make(_ type: AgentEventType, endReason: AgentEndReason? = nil) -> AgentActivityEvent {
            AgentActivityEvent(
                schemaVersion: 1,
                provider: "codex",
                providerDisplayName: "Codex CLI",
                adapterID: "codex-cli",
                mode: mode,
                sourceInstance: env.sourceInstance,
                sessionID: sessionID,
                turnID: turnID,
                requestID: nil,
                eventType: type,
                waitKind: nil,
                resolution: nil,
                endReason: endReason,
                timestamp: ts,
                eventID: nil,
                workspace: workspace,
                sessionLink: nil,
                capabilities: .lifecycleOnly)
        }

        switch hookEvent {
        case "SessionStart":
            return .success([make(.sessionStarted)])
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "PreModelRequest", "PostModelRequest":
            return .success([make(.working)])
        case "PermissionRequest":
            // Codex CLI PermissionRequest runs BEFORE other hooks may auto-allow/deny
            // and Codex CLI has no post-decision resolution hook. Never invent a wait.
            return .success([make(.heartbeat)])
        case "Stop", "Interrupt":
            return .success([make(.turnIdle)])
        case "SessionEnd":
            return .success([make(.sessionEnded, endReason: .normal)])
        default:
            return .success([])
        }
    }

    // MARK: - 3. Claude Code Hooks & Notifications

    private static let claudeCodeCapabilities = AgentCapabilities(
        provenWaitKinds: [.approval, .input],
        supportsParallelRequests: false)

    private static func normalizeClaudeCode(_ env: AgentAdapterRawEnvelope)
        -> Result<[AgentActivityEvent], AgentEventValidationError> {
        let p = env.payload
        guard let hookEvent = stringValue(p["hook_event_name"]) else {
            return .failure(.missingRequiredField("hook_event_name"))
        }
        guard let sessionID = AgentEventValidator.cleanIdentifier(stringValue(p["session_id"])) else {
            return .failure(.missingRequiredField("session_id"))
        }
        let workspace = AgentWorkspace(path: stringValue(p["cwd"]))
        let ts = extractTimestamp(from: p, fallback: env.timestamp)
        let mode = env.mode ?? .cliInteractive
        let caps: AgentCapabilities = (mode == .cliHeadless) ? .lifecycleOnly : claudeCodeCapabilities

        func make(_ type: AgentEventType,
                  requestID: String? = nil,
                  waitKind: AgentWaitKind? = nil,
                  resolution: AgentWaitResolution? = nil,
                  endReason: AgentEndReason? = nil,
                  step: AgentStepPhase? = nil) -> AgentActivityEvent {
            AgentActivityEvent(
                schemaVersion: 1,
                provider: "claude-code",
                providerDisplayName: "Claude Code",
                adapterID: "claude-code",
                mode: mode,
                sourceInstance: env.sourceInstance,
                sessionID: sessionID,
                turnID: nil,
                requestID: requestID,
                eventType: type,
                waitKind: waitKind,
                resolution: resolution,
                endReason: endReason,
                timestamp: ts,
                eventID: nil,
                workspace: workspace,
                sessionLink: nil,
                capabilities: caps,
                step: step)
        }

        switch hookEvent {
        case "SessionStart":
            return .success([make(.sessionStarted)])
        case "UserPromptSubmit":
            return .success([make(.working)])
        // Claude Code says when a call waits for a person, so an unfinished one
        // with no such notice was running.
        case "PreToolUse":
            return .success([make(.working, step: .began)])
        case "PostToolUse", "PostToolUseFailure":
            return .success([make(.working, step: .finished)])
        case "PermissionRequest", "PermissionDenied":
            // Pre-permission hook (another hook or policy may auto-allow/deny) or
            // auto-mode classifier denial: NEVER opens a human wait on its own.
            return .success([make(.heartbeat)])
        case "Notification":
            let notifType = stringValue(p["notification_type"]) ?? ""
            switch notifType {
            case "permission_prompt":
                guard mode != .cliHeadless else { return .success([]) }
                return .success([make(.waitOpened, waitKind: .approval)])
            case "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input":
                guard mode != .cliHeadless else { return .success([]) }
                let reqID = AgentEventValidator.cleanIdentifier(stringValue(p["elicitation_id"]))
                return .success([make(.waitOpened, requestID: reqID, waitKind: .input)])
            case "elicitation_response", "elicitation_complete":
                let reqID = AgentEventValidator.cleanIdentifier(stringValue(p["elicitation_id"]))
                return .success([make(.waitResolved, requestID: reqID, resolution: .approved)])
            case "idle_prompt":
                // Ordinary finished turn after ~60s idle: NEVER a blocked human wait!
                return .success([make(.turnIdle)])
            default:
                return .success([])
            }
        case "Elicitation":
            // Pre-elicitation hook can be answered programmatically by another hook;
            // wait for confirmed Notification(elicitation_dialog) instead of inventing a wait.
            return .success([make(.heartbeat)])
        case "ElicitationResult":
            let reqID = AgentEventValidator.cleanIdentifier(stringValue(p["elicitation_id"]))
            let action = stringValue(p["action"])?.lowercased()
            let res: AgentWaitResolution = action == "accept" ? .approved
                : action == "decline" ? .rejected
                : action == "cancel" ? .cancelled : .unknown
            return .success([make(.waitResolved, requestID: reqID, resolution: res)])
        case "Stop", "StopFailure", "Interrupt":
            return .success([make(.turnIdle)])
        case "SessionEnd":
            let reason = stringValue(p["reason"])?.lowercased()
            let endReason: AgentEndReason = reason == "prompt_input_exit" ? .interrupted : .normal
            return .success([make(.sessionEnded, endReason: endReason)])
        default:
            return .success([])
        }
    }

    // MARK: - 4. OpenCode Server Plugin / V2 Event Stream

    private static let openCodeCapabilities = AgentCapabilities(
        provenWaitKinds: [.approval, .input],
        supportsParallelRequests: true)

    private static func normalizeOpenCode(_ env: AgentAdapterRawEnvelope)
        -> Result<[AgentActivityEvent], AgentEventValidationError> {
        let p = env.payload
        guard let eventType = stringValue(p["type"]) else {
            return .failure(.missingRequiredField("type"))
        }
        let data = (p["data"] as? [String: Any])
            ?? (p["properties"] as? [String: Any])
            ?? [:]
        let loc = p["location"] as? [String: Any]
        let workspace = AgentWorkspace(
            path: stringValue(loc?["directory"]) ?? stringValue(data["directory"]),
            worktreeID: stringValue(loc?["workspaceID"]))
        let ts = extractTimestamp(from: p, fallback: env.timestamp)
        let eventID = AgentEventValidator.cleanIdentifier(stringValue(p["id"]))
        let mode = env.mode ?? .cliInteractive

        // Location shutdown disconnects the source instance (handled without a single sessionID).
        if eventType == "location.shutdown" {
            if let sid = AgentEventValidator.cleanIdentifier(
                stringValue(data["sessionID"]) ?? stringValue(p["sessionID"])) {
                return .success([AgentActivityEvent(
                    schemaVersion: 1, provider: "opencode", providerDisplayName: "OpenCode",
                    adapterID: "opencode", mode: mode, sourceInstance: env.sourceInstance,
                    sessionID: sid, turnID: nil, requestID: nil, eventType: .sourceDisconnected,
                    waitKind: nil, resolution: nil, endReason: nil, timestamp: ts,
                    eventID: eventID, workspace: workspace, sessionLink: nil,
                    capabilities: openCodeCapabilities)])
            }
            return .success([])
        }

        // Pre-policy `permission.evaluate` hook MUST NOT open a human wait.
        if eventType == "permission.evaluate" {
            return .success([])
        }

        let infoDict = data["info"] as? [String: Any]
        let reqDict = data["request"] as? [String: Any]
        let rawSessionID = stringValue(data["sessionID"])
            ?? stringValue(reqDict?["sessionID"])
            ?? stringValue(infoDict?["id"])
            ?? stringValue(p["sessionID"])
        guard let sessionID = AgentEventValidator.cleanIdentifier(rawSessionID) else {
            return .success([])
        }

        func make(_ type: AgentEventType,
                  requestID: String? = nil,
                  waitKind: AgentWaitKind? = nil,
                  resolution: AgentWaitResolution? = nil,
                  endReason: AgentEndReason? = nil) -> AgentActivityEvent {
            AgentActivityEvent(
                schemaVersion: 1,
                provider: "opencode",
                providerDisplayName: "OpenCode",
                adapterID: "opencode",
                mode: mode,
                sourceInstance: env.sourceInstance,
                sessionID: sessionID,
                turnID: AgentEventValidator.cleanIdentifier(stringValue(data["assistantMessageID"])),
                requestID: requestID,
                eventType: type,
                waitKind: waitKind,
                resolution: resolution,
                endReason: endReason,
                timestamp: ts,
                eventID: eventID,
                workspace: workspace,
                sessionLink: nil,
                capabilities: openCodeCapabilities)
        }

        switch eventType {
        case "session.created":
            return .success([make(.sessionStarted)])
        case "session.execution.started", "session.step.started":
            return .success([make(.working)])
        case "session.status":
            let statusType = stringValue((data["status"] as? [String: Any])?["type"])
                ?? stringValue(data["status"])
            switch statusType?.lowercased() {
            case "busy", "running", "active", "retry":
                return .success([make(.working)])
            case "idle":
                return .success([make(.turnIdle)])
            default:
                return .success([])
            }
        case "permission.asked":
            let reqID = AgentEventValidator.cleanIdentifier(
                idString(data["id"])
                ?? idString(data["requestID"])
                ?? idString(data["permissionID"])
                ?? idString(reqDict?["id"]))
            return .success([make(.waitOpened, requestID: reqID, waitKind: .approval)])
        case "permission.replied":
            let reqID = AgentEventValidator.cleanIdentifier(
                idString(data["requestID"])
                ?? idString(data["permissionID"])
                ?? idString(data["id"])
                ?? idString(reqDict?["id"]))
            let reply = (stringValue(data["reply"]) ?? stringValue(data["decision"]) ?? stringValue(data["effect"]))?.lowercased()
            let res: AgentWaitResolution = (reply == "once" || reply == "always" || reply == "allow") ? .approved
                : (reply == "reject" || reply == "deny") ? .rejected : .unknown
            return .success([make(.waitResolved, requestID: reqID, resolution: res)])
        case "form.created", "question.asked":
            let reqID = AgentEventValidator.cleanIdentifier(
                idString(data["id"]) ?? idString(data["formID"]) ?? idString(data["requestID"]))
            return .success([make(.waitOpened, requestID: reqID, waitKind: .input)])
        case "form.replied", "question.replied":
            let reqID = AgentEventValidator.cleanIdentifier(
                idString(data["formID"]) ?? idString(data["requestID"]) ?? idString(data["id"]))
            return .success([make(.waitResolved, requestID: reqID, resolution: .approved)])
        case "form.cancelled", "question.rejected":
            let reqID = AgentEventValidator.cleanIdentifier(
                idString(data["formID"]) ?? idString(data["requestID"]) ?? idString(data["id"]))
            return .success([make(.waitResolved, requestID: reqID, resolution: .cancelled)])
        case "session.idle", "session.execution.succeeded", "session.execution.failed", "session.execution.interrupted":
            return .success([make(.turnIdle)])
        case "session.deleted":
            return .success([make(.sessionEnded, endReason: .deleted)])
        default:
            return .success([])
        }
    }

    // MARK: - 5. Gemini CLI Hooks

    private static let geminiCLICapabilities = AgentCapabilities(
        provenWaitKinds: [.approval],
        supportsParallelRequests: false)

    private static func normalizeGeminiCLI(_ env: AgentAdapterRawEnvelope)
        -> Result<[AgentActivityEvent], AgentEventValidationError> {
        let p = env.payload
        guard let hookEvent = stringValue(p["hook_event_name"]) else {
            return .failure(.missingRequiredField("hook_event_name"))
        }
        guard let sessionID = AgentEventValidator.cleanIdentifier(stringValue(p["session_id"])) else {
            return .failure(.missingRequiredField("session_id"))
        }
        let workspace = AgentWorkspace(path: stringValue(p["cwd"]))
        let ts = extractTimestamp(from: p, fallback: env.timestamp)
        let mode = env.mode ?? .cliInteractive
        let caps: AgentCapabilities = (mode == .cliHeadless) ? .lifecycleOnly : geminiCLICapabilities

        func make(_ type: AgentEventType,
                  waitKind: AgentWaitKind? = nil,
                  endReason: AgentEndReason? = nil) -> AgentActivityEvent {
            AgentActivityEvent(
                schemaVersion: 1,
                provider: "gemini-cli",
                providerDisplayName: "Gemini CLI",
                adapterID: "gemini-cli",
                mode: mode,
                sourceInstance: env.sourceInstance,
                sessionID: sessionID,
                turnID: nil,
                requestID: nil,
                eventType: type,
                waitKind: waitKind,
                resolution: nil,
                endReason: endReason,
                timestamp: ts,
                eventID: nil,
                workspace: workspace,
                sessionLink: nil,
                capabilities: caps)
        }

        switch hookEvent {
        case "SessionStart":
            return .success([make(.sessionStarted)])
        case "BeforeAgent", "BeforeTool", "AfterTool":
            return .success([make(.working)])
        case "Notification":
            guard mode != .cliHeadless,
                  stringValue(p["notification_type"]) == "ToolPermission" else {
                return .success([])
            }
            return .success([make(.waitOpened, waitKind: .approval)])
        case "AfterAgent":
            // Ordinary turn completion is idle, NEVER a human wait.
            return .success([make(.turnIdle)])
        case "SessionEnd":
            let reason = stringValue(p["reason"])?.lowercased()
            let endReason: AgentEndReason = reason == "prompt_input_exit" ? .interrupted : .normal
            return .success([make(.sessionEnded, endReason: endReason)])
        default:
            return .success([])
        }
    }

    // MARK: - 6. Google Antigravity Hooks (Lifecycle only — no proven wait signal)

    private static func normalizeAntigravity(_ env: AgentAdapterRawEnvelope)
        -> Result<[AgentActivityEvent], AgentEventValidationError> {
        let p = env.payload
        guard let hookEvent = stringValue(p["hookEventName"]) else {
            return .failure(.missingRequiredField("hookEventName"))
        }
        guard let sessionID = AgentEventValidator.cleanIdentifier(stringValue(p["conversationId"])) else {
            return .failure(.missingRequiredField("conversationId"))
        }
        let paths = p["workspacePaths"] as? [String]
        let cwd = stringValue(p["cwd"]) ?? paths?.first
        let workspace = AgentWorkspace(path: cwd)
        let ts = extractTimestamp(from: p, fallback: env.timestamp)
        let mode = env.mode ?? .cliInteractive

        func make(_ type: AgentEventType) -> AgentActivityEvent {
            AgentActivityEvent(
                schemaVersion: 1,
                provider: "antigravity",
                providerDisplayName: "Antigravity",
                adapterID: "antigravity",
                mode: mode,
                sourceInstance: env.sourceInstance,
                sessionID: sessionID,
                turnID: nil,
                requestID: nil,
                eventType: type,
                waitKind: nil,
                resolution: nil,
                endReason: nil,
                timestamp: ts,
                eventID: nil,
                workspace: workspace,
                sessionLink: nil,
                capabilities: .lifecycleOnly)
        }

        switch hookEvent {
        case "SessionStart":
            return .success([make(.sessionStarted)])
        case "PreInvocation", "PreToolUse", "PostToolUse", "PostInvocation":
            return .success([make(.working)])
        case "Stop":
            return .success([make(.turnIdle)])
        default:
            return .success([])
        }
    }

    // MARK: - 7. Cursor Hooks (Lifecycle only — no proven post-policy wait signal)

    private static func normalizeCursor(_ env: AgentAdapterRawEnvelope)
        -> Result<[AgentActivityEvent], AgentEventValidationError> {
        let p = env.payload
        guard let hookEvent = stringValue(p["hook_event_name"]) ?? stringValue(p["event"]) else {
            return .failure(.missingRequiredField("hook_event_name"))
        }
        let rawSID = stringValue(p["conversation_id"])
            ?? stringValue(p["session_id"])
            ?? stringValue(p["generation_id"])
        guard let sessionID = AgentEventValidator.cleanIdentifier(rawSID) else {
            return .failure(.missingRequiredField("conversation_id"))
        }
        let workspaceRoots = p["workspace_roots"] as? [String]
        let workspace = AgentWorkspace(path: stringValue(p["cwd"]) ?? workspaceRoots?.first)
        let ts = extractTimestamp(from: p, fallback: env.timestamp)
        let mode = env.mode ?? .ide

        func make(_ type: AgentEventType) -> AgentActivityEvent {
            AgentActivityEvent(
                schemaVersion: 1,
                provider: "cursor",
                providerDisplayName: "Cursor",
                adapterID: "cursor",
                mode: mode,
                sourceInstance: env.sourceInstance,
                sessionID: sessionID,
                turnID: nil,
                requestID: nil,
                eventType: type,
                waitKind: nil,
                resolution: nil,
                endReason: nil,
                timestamp: ts,
                eventID: nil,
                workspace: workspace,
                sessionLink: nil,
                capabilities: .lifecycleOnly)
        }

        switch hookEvent {
        case "beforeSubmitPrompt", "beforeShellExecution", "afterShellExecution", "afterFileEdit",
             "beforeMCPExecution", "afterMCPExecution":
            return .success([make(.working)])
        case "stop":
            return .success([make(.turnIdle)])
        default:
            return .success([])
        }
    }

    // MARK: - 8. Pi Extensions & RPC Mode

    private static let piRPCCapabilities = AgentCapabilities(
        provenWaitKinds: [.approval, .input],
        supportsParallelRequests: true)

    private static func normalizePi(_ env: AgentAdapterRawEnvelope)
        -> Result<[AgentActivityEvent], AgentEventValidationError> {
        let p = env.payload
        guard let eventType = stringValue(p["type"]) ?? stringValue(p["event"]) else {
            return .failure(.missingRequiredField("type"))
        }
        guard let sessionID = AgentEventValidator.cleanIdentifier(
            stringValue(p["sessionId"]) ?? stringValue(p["session_id"])) else {
            return .failure(.missingRequiredField("sessionId"))
        }
        let workspace = AgentWorkspace(path: stringValue(p["cwd"]))
        let ts = extractTimestamp(from: p, fallback: env.timestamp)
        let mode = env.mode ?? .cliInteractive
        // Only explicit RPC mode emits observable UI dialog waits.
        let caps: AgentCapabilities = (mode == .rpc) ? piRPCCapabilities : .lifecycleOnly

        func make(_ type: AgentEventType,
                  requestID: String? = nil,
                  waitKind: AgentWaitKind? = nil,
                  resolution: AgentWaitResolution? = nil,
                  endReason: AgentEndReason? = nil) -> AgentActivityEvent {
            AgentActivityEvent(
                schemaVersion: 1,
                provider: "pi",
                providerDisplayName: "Pi",
                adapterID: "pi",
                mode: mode,
                sourceInstance: env.sourceInstance,
                sessionID: sessionID,
                turnID: nil,
                requestID: requestID,
                eventType: type,
                waitKind: waitKind,
                resolution: resolution,
                endReason: endReason,
                timestamp: ts,
                eventID: nil,
                workspace: workspace,
                sessionLink: nil,
                capabilities: caps)
        }

        switch eventType {
        case "session_start":
            return .success([make(.sessionStarted)])
        case "before_agent_start", "agent_start", "turn_start", "tool_call", "tool_execution_start", "tool_execution_end", "tool_result":
            return .success([make(.working)])
        case "turn_end", "agent_end":
            return .success([make(.turnIdle)])
        case "session_shutdown":
            return .success([make(.sessionEnded, endReason: .normal)])
        case "extension_ui_request":
            guard mode == .rpc else { return .success([]) }
            let method = stringValue(p["method"])?.lowercased() ?? ""
            let reqID = AgentEventValidator.cleanIdentifier(idString(p["id"]))
            switch method {
            case "confirm":
                return .success([make(.waitOpened, requestID: reqID, waitKind: .approval)])
            case "select", "input", "editor":
                return .success([make(.waitOpened, requestID: reqID, waitKind: .input)])
            default:
                return .success([])
            }
        case "extension_ui_response":
            guard mode == .rpc else { return .success([]) }
            let reqID = AgentEventValidator.cleanIdentifier(idString(p["id"]))
            let cancelled = (p["cancelled"] as? Bool) ?? false
            let confirmed = p["confirmed"] as? Bool
            let res: AgentWaitResolution = cancelled ? .cancelled
                : (confirmed == false ? .rejected : .approved)
            return .success([make(.waitResolved, requestID: reqID, resolution: res)])
        default:
            return .success([])
        }
    }

    // MARK: - 9. GitHub Copilot CLI & VS Code Hooks

    private static let copilotCLICapabilities = AgentCapabilities(
        provenWaitKinds: [.approval, .input],
        supportsParallelRequests: false)

    private static func normalizeCopilotOrVSCode(_ env: AgentAdapterRawEnvelope)
        -> Result<[AgentActivityEvent], AgentEventValidationError> {
        let p = env.payload
        guard let hookEvent = stringValue(p["hook_event_name"]) ?? stringValue(p["event"]) else {
            return .failure(.missingRequiredField("hook_event_name"))
        }
        guard let sessionID = AgentEventValidator.cleanIdentifier(
            stringValue(p["sessionId"]) ?? stringValue(p["session_id"])) else {
            return .failure(.missingRequiredField("sessionId"))
        }
        let workspace = AgentWorkspace(path: stringValue(p["cwd"]))
        let ts = extractTimestamp(from: p, fallback: env.timestamp)
        let isVSCode = env.adapterID == "vscode"
        let mode = env.mode ?? (isVSCode ? .ide : .cliInteractive)
        // Cloud mode and VS Code IDE mode have no proven human wait signal;
        // Copilot CLI `permissionRequest` runs BEFORE policy checks and NEVER opens a wait.
        let caps: AgentCapabilities = (!isVSCode && mode == .cliInteractive)
            ? copilotCLICapabilities : .lifecycleOnly

        func make(_ type: AgentEventType,
                  waitKind: AgentWaitKind? = nil,
                  endReason: AgentEndReason? = nil) -> AgentActivityEvent {
            AgentActivityEvent(
                schemaVersion: 1,
                provider: isVSCode ? "vscode" : "copilot",
                providerDisplayName: isVSCode ? "VS Code" : "GitHub Copilot",
                adapterID: env.adapterID,
                mode: mode,
                sourceInstance: env.sourceInstance,
                sessionID: sessionID,
                turnID: nil,
                requestID: nil,
                eventType: type,
                waitKind: waitKind,
                resolution: nil,
                endReason: endReason,
                timestamp: ts,
                eventID: nil,
                workspace: workspace,
                sessionLink: nil,
                capabilities: caps)
        }

        switch hookEvent {
        case "sessionStart", "SessionStart":
            return .success([make(.sessionStarted)])
        case "userPromptSubmitted", "UserPromptSubmit",
             "preToolUse", "PreToolUse",
             "postToolUse", "PostToolUse",
             "postToolUseFailure", "PostToolUseFailure":
            return .success([make(.working)])
        case "permissionRequest", "PermissionRequest":
            // CRITICAL: Copilot's permissionRequest runs BEFORE rule checks, session
            // approvals, auto-allow/auto-deny and user prompting. It MUST NEVER open a wait.
            return .success([make(.heartbeat)])
        case "notification", "Notification":
            guard !isVSCode, mode == .cliInteractive else { return .success([]) }
            switch stringValue(p["notification_type"]) {
            case "permission_prompt":
                return .success([make(.waitOpened, waitKind: .approval)])
            case "elicitation_dialog":
                return .success([make(.waitOpened, waitKind: .input)])
            case "agent_idle":
                return .success([make(.turnIdle)])
            default:
                return .success([])
            }
        case "agentStop", "Stop", "errorOccurred", "ErrorOccurred":
            return .success([make(.turnIdle)])
        case "sessionEnd", "SessionEnd":
            return .success([make(.sessionEnded, endReason: .normal)])
        default:
            return .success([])
        }
    }

    // MARK: - Helpers

    private static func stringValue(_ any: Any?) -> String? {
        if let s = any as? String, !s.isEmpty { return s }
        return nil
    }

    private static func idString(_ any: Any?) -> String? {
        if let s = any as? String, !s.isEmpty { return s }
        if let n = any as? Int { return String(n) }
        if let n = any as? Int64 { return String(n) }
        if let n = any as? Double, let exact = Int64(exactly: n) { return String(exact) }
        return nil
    }

    private static func extractTimestamp(from dict: [String: Any], fallback: Date) -> Date {
        if let str = dict["timestamp"] as? String, let parsed = AgentTimestampParser.parse(str),
           parsed.timeIntervalSince1970 > 0, parsed.timeIntervalSince1970 <= AgentEventValidator.maxUnixTimestampSeconds {
            return parsed
        }
        for key in ["timestamp", "created", "startedAtMs"] {
            if let num = dict[key] as? Double, num.isFinite, num > 0 {
                let seconds = num > 100_000_000_000 ? num / 1000.0 : num
                if seconds.isFinite, seconds > 0, seconds <= AgentEventValidator.maxUnixTimestampSeconds {
                    return Date(timeIntervalSince1970: seconds)
                }
            }
            if let num = dict[key] as? Int, num > 0 {
                let d = Double(num)
                let seconds = d > 100_000_000_000 ? d / 1000.0 : d
                if seconds.isFinite, seconds > 0, seconds <= AgentEventValidator.maxUnixTimestampSeconds {
                    return Date(timeIntervalSince1970: seconds)
                }
            }
        }
        return fallback
    }
}

/// Data-driven catalog of documented adapters for Settings UI and setup copy.
/// Adding a new provider requires only an entry here (or emitting schema v1 directly
/// via the `"custom"` adapter) without modifying accounting or UI logic.
enum AgentAdapterRegistry {
    static let socketFileName = "agent-events.sock"
    static let t3CodeID = "t3-code"
    static let customAdapterID = "custom"

    static let reservedBuiltInAdapterIDs: Set<String> = [
        "t3", "t3-code", "claude", "claude-code", "codex", "codex-cli",
        "codex-app-server", "cursor", "gemini", "gemini-cli", "copilot",
        "vscode", "opencode", "antigravity", "pi"
    ]

    static func isCustomAdapterID(_ adapterID: String) -> Bool {
        adapterID == customAdapterID
    }

    /// Authoritative capabilities for built-in adapters, strictly derived from
    /// `AgentAdapterRegistry` (and mode constraints). Returns `nil` ONLY for
    /// `"custom"`, whose capabilities come from validated schema v1 frames.
    static func authoritativeCapabilities(forAdapterID adapterID: String, mode: AgentMode) -> AgentCapabilities? {
        switch adapterID {
        case customAdapterID:
            return nil
        case "codex-app-server":
            return descriptor(for: "codex-app-server")?.capabilities ?? .lifecycleOnly
        case "opencode":
            return descriptor(for: "opencode")?.capabilities ?? .lifecycleOnly
        case "claude-code":
            return mode == .cliHeadless ? .lifecycleOnly : (descriptor(for: "claude-code")?.capabilities ?? .lifecycleOnly)
        case "gemini-cli":
            return mode == .cliHeadless ? .lifecycleOnly : (descriptor(for: "gemini-cli")?.capabilities ?? .lifecycleOnly)
        case "pi":
            return mode == .rpc ? (descriptor(for: "pi")?.capabilities ?? .lifecycleOnly) : .lifecycleOnly
        case "copilot":
            return mode == .cliInteractive ? (descriptor(for: "copilot")?.capabilities ?? .lifecycleOnly) : .lifecycleOnly
        default:
            return .lifecycleOnly
        }
    }

    static var defaultSocketPath: String {
        SessionArchive.defaultDirectory.appendingPathComponent(socketFileName).path
    }

    static let descriptors: [AgentAdapterDescriptor] = [
        AgentAdapterDescriptor(
            id: t3CodeID,
            provider: "t3-code",
            displayName: "T3 Code",
            mode: .appServer,
            testedVersion: "0.1.17",
            supportStatus: .limited,
            capabilities: .lifecycleOnly,
            officialDocsURL: "https://t3.codes/docs",
            summary: "Uses local T3 Code run status for the live focus timer and Agent lane.",
            setupInstructions: "Choose T3 Code in Connect AI coding tools. Daybook reads local run status without changing T3 Code or reading chat content.",
            removalInstructions: "Deselect T3 Code in Choose AI coding tools.",
            limitationsNote: "Uses the default T3 Code server on this Mac. Linked machines and other server data directories are outside this connection."),
        AgentAdapterDescriptor(
            id: "codex-app-server",
            provider: "codex",
            displayName: "Codex (App Server)",
            mode: .appServer,
            testedVersion: "codex-cli 0.174.0",
            supportStatus: .verifiedLive,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: true),
            officialDocsURL: "https://raw.githubusercontent.com/openai/codex/main/codex-rs/app-server/README.md",
            summary: "Tracks structured turn lifecycle, approval requests, blocking user-input prompts and correlated serverRequest/resolved closures for sessions launched through the Daybook Codex bridge.",
            setupInstructions: "Launch Codex app-server clients through scripts/daybook-codex-bridge.py (wraps `codex app-server` transparently over stdio without altering permissions or approvals).",
            removalInstructions: "Turn this adapter off in Daybook and launch `codex app-server` directly instead of the wrapper script.",
            limitationsNote: "Only observes app-server sessions explicitly routed through the bridge; not a passive monitor of all Codex CLI or Desktop sessions."),
        AgentAdapterDescriptor(
            id: "opencode",
            provider: "opencode",
            displayName: "OpenCode",
            mode: .cliInteractive,
            testedVersion: "opencode v2.4.5",
            supportStatus: .verifiedLive,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: true),
            officialDocsURL: "https://opencode.ai/docs/build/plugins/server",
            summary: "Read-only server plugin subscribing to published session, permission.asked/replied and form.created/replied/cancelled events with per-request ID correlation.",
            setupInstructions: "Add the local Daybook plugin folder (adapters/opencode) to `plugins` in your opencode.json. Daybook never edits opencode.json automatically.",
            removalInstructions: "Turn this adapter off in Daybook and remove the Daybook plugin entry from opencode.json.",
            limitationsNote: "Ignores pre-policy permission.evaluate hooks; only published prompts open a waiting state."),
        AgentAdapterDescriptor(
            id: "claude-code",
            provider: "claude-code",
            displayName: "Claude Code",
            mode: .cliInteractive,
            testedVersion: "2.1.332 (Claude Code)",
            supportStatus: .limited,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: false),
            officialDocsURL: "https://code.claude.com/docs/en/hooks",
            summary: "Observes documented lifecycle hooks and Notification(permission_prompt / elicitation_dialog). Ignores pre-prompt PermissionRequest and idle_prompt for wait status.",
            setupInstructions: "Add the read-only Daybook hook command (`scripts/daybook-agent-hook.py --adapter claude-code`) to SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, PostToolUseFailure, Notification, ElicitationResult, Stop, StopFailure, Interrupt and SessionEnd in ~/.claude/settings.json.",
            removalInstructions: "Turn this adapter off in Daybook and remove the Daybook entries from ~/.claude/settings.json.",
            limitationsNote: "Lifecycle hooks verified live on 2.1.332; live permission_prompt end-to-end blocked locally by inactive Claude subscription. Notification(permission_prompt) fires ~6s after prompt display; never returns allow/deny decisions."),
        AgentAdapterDescriptor(
            id: "codex-cli",
            provider: "codex",
            displayName: "Codex CLI (Hooks)",
            mode: .cliInteractive,
            testedVersion: "codex-cli 0.174.0",
            supportStatus: .limited,
            capabilities: .lifecycleOnly,
            officialDocsURL: "https://learn.chatgpt.com/docs/hooks",
            summary: "Tracks working, idle and session end via documented hooks.json events. Does not invent human waits from pre-decision PermissionRequest hooks.",
            setupInstructions: "Add `scripts/daybook-agent-hook.py --adapter codex-cli` to SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, Stop, Interrupt and SessionEnd in ~/.codex/hooks.json.",
            removalInstructions: "Turn this adapter off in Daybook and remove the Daybook hook entries from ~/.codex/hooks.json.",
            limitationsNote: "Working/idle/ended only: Codex CLI hooks lack a post-policy prompt confirmation and denial resolution hook. Use Codex (App Server) for proven approval waits."),
        AgentAdapterDescriptor(
            id: "gemini-cli",
            provider: "gemini-cli",
            displayName: "Gemini CLI",
            mode: .cliInteractive,
            testedVersion: nil,
            supportStatus: .fixtureOnly,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: false),
            officialDocsURL: "https://geminicli.com/docs/hooks/reference/",
            summary: "Maps BeforeAgent, BeforeTool, AfterTool, AfterAgent, SessionEnd and Notification(ToolPermission). Ordinary AfterAgent completion is idle, never blocked.",
            setupInstructions: "Add `scripts/daybook-agent-hook.py --adapter gemini-cli` to SessionStart, BeforeAgent, BeforeTool, AfterTool, AfterAgent, Notification and SessionEnd in ~/.gemini/settings.json.",
            removalInstructions: "Turn this adapter off in Daybook and remove the Daybook entries from ~/.gemini/settings.json.",
            limitationsNote: "Not installed locally (fixture-only). Gemini CLI has no correlated wait-resolution ID when a permission prompt is denied; closure falls back to AfterTool, AfterAgent or SessionEnd."),
        AgentAdapterDescriptor(
            id: "antigravity",
            provider: "antigravity",
            displayName: "Google Antigravity",
            mode: .cliInteractive,
            testedVersion: "agy 1.5.18 / App 2.38.0 / IDE 2.9.0",
            supportStatus: .limited,
            capabilities: .lifecycleOnly,
            officialDocsURL: "https://antigravity.google/docs/hooks/",
            summary: "Tracks working and idle lifecycle via documented hooks.json (SessionStart, PreInvocation, PreToolUse, PostToolUse, PostInvocation, Stop).",
            setupInstructions: "Add a hook group invoking `scripts/daybook-agent-hook.py --adapter antigravity` in ~/.gemini/config/hooks.json or workspace .agents/hooks.json.",
            removalInstructions: "Turn this adapter off in Daybook and remove the Daybook group from hooks.json.",
            limitationsNote: "Working/idle only: Antigravity hooks do not expose a post-policy permission prompt wait or resolution event."),
        AgentAdapterDescriptor(
            id: "cursor",
            provider: "cursor",
            displayName: "Cursor",
            mode: .ide,
            testedVersion: "cursor 3.33.23 / cursor-agent 2026.01.28",
            supportStatus: .limited,
            capabilities: .lifecycleOnly,
            officialDocsURL: "https://cursor.com/docs",
            summary: "Tracks working and idle lifecycle via hooks.json (beforeSubmitPrompt, beforeShellExecution, afterShellExecution, afterFileEdit, stop).",
            setupInstructions: "Add `scripts/daybook-agent-hook.py --adapter cursor` to ~/.cursor/hooks.json (version 1).",
            removalInstructions: "Turn this adapter off in Daybook and remove the Daybook entries from ~/.cursor/hooks.json.",
            limitationsNote: "Working/idle only: beforeShellExecution runs pre-policy and Cursor exposes no proven human-wait or resolution hook across CLI/IDE."),
        AgentAdapterDescriptor(
            id: "pi",
            provider: "pi",
            displayName: "Pi",
            mode: .rpc,
            testedVersion: nil,
            supportStatus: .fixtureOnly,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: true),
            officialDocsURL: "https://github.com/pi0/pi-mono/blob/main/packages/coding-agent/docs/extensions.md",
            summary: "Maps extension lifecycle events and, in explicit RPC mode only, extension_ui_request / extension_ui_response dialogs.",
            setupInstructions: "Load the Daybook Pi extension or forward RPC UI events via `scripts/daybook-agent-hook.py --adapter pi --mode rpc`.",
            removalInstructions: "Turn this adapter off in Daybook and unload the Pi extension.",
            limitationsNote: "Not installed locally (fixture-only). Ordinary interactive terminal sessions do not emit built-in wait events; only RPC UI dialogs produce waits."),
        AgentAdapterDescriptor(
            id: "copilot",
            provider: "copilot",
            displayName: "GitHub Copilot CLI / VS Code",
            mode: .cliInteractive,
            testedVersion: nil,
            supportStatus: .fixtureOnly,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input], supportsParallelRequests: false),
            officialDocsURL: "https://docs.github.com/en/copilot/reference/hooks-reference",
            summary: "Tracks lifecycle hooks and Copilot CLI Notification(permission_prompt / elicitation_dialog). Explicitly ignores pre-policy permissionRequest hooks for wait status.",
            setupInstructions: "Add `scripts/daybook-agent-hook.py --adapter copilot` to ~/.copilot/hooks/daybook.json.",
            removalInstructions: "Turn this adapter off in Daybook and remove ~/.copilot/hooks/daybook.json.",
            limitationsNote: "Not installed locally (fixture-only). Copilot in the cloud and VS Code IDE mode are lifecycle-only; permissionRequest runs before policy checks and never opens a wait."),
        AgentAdapterDescriptor(
            id: "custom",
            provider: "custom",
            displayName: "Custom / External Adapter (Schema v1)",
            mode: .unknown,
            testedVersion: "schema v1",
            supportStatus: .verifiedLive,
            capabilities: AgentCapabilities(provenWaitKinds: [.approval, .input, .review], supportsParallelRequests: true),
            officialDocsURL: "docs/agent-adapter-recipe.md",
            summary: "Accepts any documented local or explicitly authorised adapter emitting normalized schema v1 JSON over Daybook's per-user Unix domain socket.",
            setupInstructions: "Emit sanitized schema v1 JSON lines to ~/Library/Application Support/Daybook/agent-events.sock using scripts/daybook-agent-hook.py --normalized. See docs/agent-adapter-recipe.md.",
            removalInstructions: "Turn this adapter off in Daybook and stop emitting events from your integration.",
            limitationsNote: "Requires explicit opt-in; never polls external accounts, never opens a listening TCP port and drops any sensitive fields at the boundary.")
    ]

    static func descriptor(for id: String) -> AgentAdapterDescriptor? {
        descriptors.first { $0.id == id }
    }
}
