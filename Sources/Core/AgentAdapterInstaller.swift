#if !MAS_BUILD
import Foundation

/// Safe, reversible local detector and auto-installer for documented AI coding
/// tool hooks and plugins.
///
/// Safety guarantees:
/// - Never edits any file until the user explicitly chooses to connect a tool.
/// - Never reads transcripts, credentials, prompts, or private config values
///   during detection (checks only binary/folder existence).
/// - Stages Daybook's bundled read-only helpers into a stable per-user folder
///   (`~/Library/Application Support/Daybook/adapters/`) with `0700` directory
///   permissions so app updates never break configured paths.
/// - Preserves every existing user hook, plugin, and setting when merging JSON;
///   refuses to touch malformed or non-JSON files rather than overwriting them.
/// - Removes only Daybook's own tagged entries when a tool is turned off.
struct AgentAdapterInstaller {
    static let folderName = "adapters"
    static let hookScriptName = "daybook-agent-hook.py"
    static let codexBridgeName = "daybook-codex-bridge.py"
    static let antigravityHookKey = "daybook-agent-activity"

    enum InstallError: Error, Equatable {
        case unsupportedAutomaticSetup(String)
        case missingBundledHelper(String)
        case unreadableConfig(path: String)
        case writeFailed(path: String)

        var plainMessage: String {
            switch self {
            case .unsupportedAutomaticSetup:
                return "This tool requires manual setup."
            case .missingBundledHelper:
                return "Daybook's helper file is missing from this build."
            case .unreadableConfig(let path):
                let file = URL(fileURLWithPath: path).lastPathComponent
                return "Could not update \(file) automatically because it has custom formatting. Use manual setup instead."
            case .writeFailed(let path):
                let file = URL(fileURLWithPath: path).lastPathComponent
                return "Could not save changes to \(file). Check file permissions and try again."
            }
        }
    }

    struct DetectedTool: Identifiable, Equatable {
        let id: String
        let installed: Bool
        let supportsAutomaticSetup: Bool
        let configuredInTool: Bool
        let configPath: String?
    }

    let homeDirectory: URL
    let adaptersRoot: URL
    let bundledResourcesRoot: URL?
    let searchPaths: [String]
    let applicationsDirectory: URL
    let fileManager: FileManager

    init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
         adaptersRoot: URL = SessionArchive.defaultDirectory.appendingPathComponent(AgentAdapterInstaller.folderName, isDirectory: true),
         bundledResourcesRoot: URL? = Bundle.main.resourceURL?.appendingPathComponent("AgentAdapters", isDirectory: true),
         searchPaths: [String]? = nil,
         applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
         fileManager: FileManager = .default) {
        self.homeDirectory = homeDirectory
        self.adaptersRoot = adaptersRoot
        self.bundledResourcesRoot = bundledResourcesRoot
        self.applicationsDirectory = applicationsDirectory
        self.fileManager = fileManager
        if let searchPaths {
            self.searchPaths = searchPaths
        } else {
            let envPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "")
                .split(separator: ":").map(String.init)
            let common = [
                "/opt/homebrew/bin",
                "/usr/local/bin",
                homeDirectory.appendingPathComponent(".local/bin").path,
                homeDirectory.appendingPathComponent(".opencode/bin").path,
                homeDirectory.appendingPathComponent(".bun/bin").path,
                homeDirectory.appendingPathComponent(".npm-global/bin").path,
            ]
            var seen = Set<String>()
            self.searchPaths = (envPaths + common).filter { !$0.isEmpty && seen.insert($0).inserted }
        }
    }

    // MARK: - Staged Helper Paths

    var t3DataDirectory: URL {
        homeDirectory.appendingPathComponent(".t3/userdata", isDirectory: true)
    }

    var hookScriptURL: URL { adaptersRoot.appendingPathComponent(Self.hookScriptName) }
    var codexBridgeURL: URL { adaptersRoot.appendingPathComponent(Self.codexBridgeName) }
    var openCodePluginURL: URL { adaptersRoot.appendingPathComponent("opencode", isDirectory: true) }

    /// POSIX single-quoted command string safe for paths containing spaces
    /// (such as `~/Library/Application Support/Daybook/adapters/...`).
    static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func hookCommand(for adapterID: String, mode: AgentMode? = nil) -> String {
        var cmd = "\(Self.shellQuoted(hookScriptURL.path)) --adapter \(adapterID)"
        if let mode {
            cmd += " --mode \(mode.rawValue)"
        }
        return cmd
    }

    func codexBridgeCommand() -> String {
        "\(Self.shellQuoted(codexBridgeURL.path)) -- codex app-server"
    }

    func normalizedPipeCommand() -> String {
        "\(Self.shellQuoted(hookScriptURL.path)) --normalized"
    }

    func configURL(for adapterID: String) -> URL? {
        switch adapterID {
        case "opencode":
            return homeDirectory.appendingPathComponent(".config/opencode/plugins/\(Self.antigravityHookKey)", isDirectory: true)
        case "claude-code":
            return homeDirectory.appendingPathComponent(".claude/settings.json")
        case "codex-cli":
            return homeDirectory.appendingPathComponent(".codex/hooks.json")
        case "antigravity":
            return homeDirectory.appendingPathComponent(".gemini/config/hooks.json")
        case "cursor":
            return homeDirectory.appendingPathComponent(".cursor/hooks.json")
        case "gemini-cli":
            return homeDirectory.appendingPathComponent(".gemini/settings.json")
        case "copilot":
            return homeDirectory.appendingPathComponent(".copilot/hooks/daybook.json")
        default:
            return nil
        }
    }

    // MARK: - Detection (Existence Checks Only — Never Reads Private Files)

    func detectAll() -> [DetectedTool] {
        AgentAdapterRegistry.descriptors.map { desc in
            DetectedTool(
                id: desc.id,
                installed: isToolInstalled(desc.id),
                supportsAutomaticSetup: desc.supportsAutomaticSetup,
                configuredInTool: desc.supportsAutomaticSetup ? isConfigured(adapterID: desc.id) : false,
                configPath: configURL(for: desc.id)?.path)
        }
    }

    func isToolInstalled(_ adapterID: String) -> Bool {
        switch adapterID {
        case AgentAdapterRegistry.t3CodeID:
            return fileManager.fileExists(atPath: t3DataDirectory.appendingPathComponent("statev2.sqlite").path)
        case "opencode":
            return binaryExists("opencode") || directoryExists(homeDirectory.appendingPathComponent(".config/opencode"))
        case "claude-code":
            return binaryExists("claude") || directoryExists(homeDirectory.appendingPathComponent(".claude"))
        case "codex-cli", "codex-app-server":
            return binaryExists("codex") || directoryExists(homeDirectory.appendingPathComponent(".codex"))
        case "antigravity":
            return binaryExists("agy")
                || fileManager.fileExists(atPath: applicationsDirectory.appendingPathComponent("Antigravity.app").path)
                || fileManager.fileExists(atPath: applicationsDirectory.appendingPathComponent("Antigravity IDE.app").path)
                || directoryExists(homeDirectory.appendingPathComponent(".gemini/config"))
        case "cursor":
            return binaryExists("cursor")
                || binaryExists("cursor-agent")
                || fileManager.fileExists(atPath: applicationsDirectory.appendingPathComponent("Cursor.app").path)
                || directoryExists(homeDirectory.appendingPathComponent(".cursor"))
        case "gemini-cli":
            // Check binary only: ~/.gemini is also used by Antigravity.
            return binaryExists("gemini")
        case "copilot":
            return binaryExists("copilot") || directoryExists(homeDirectory.appendingPathComponent(".copilot"))
        case "pi":
            return binaryExists("pi")
        case "custom":
            return false
        default:
            return false
        }
    }

    func isConfigured(adapterID: String) -> Bool {
        guard let url = configURL(for: adapterID) else { return false }
        if adapterID == "opencode" {
            return fileManager.fileExists(atPath: url.appendingPathComponent("server.mjs").path)
        }
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            return false
        }
        switch adapterID {
        case "antigravity":
            return text.contains(Self.antigravityHookKey)
        default:
            return text.contains(Self.hookScriptName) && text.contains("--adapter \(adapterID)")
        }
    }

    // MARK: - Helper Staging

    @discardableResult
    func stageBundledHelpers() -> Result<Void, InstallError> {
        do {
            try fileManager.createDirectory(at: adaptersRoot,
                                            withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            try fileManager.createDirectory(at: openCodePluginURL,
                                            withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
        } catch {
            return .failure(.writeFailed(path: adaptersRoot.path))
        }

        let copies: [(source: URL?, dest: URL, executable: Bool)] = [
            (resolveBundledFile(relativeResource: Self.hookScriptName, fallbackRepoRelative: "scripts/\(Self.hookScriptName)"),
             hookScriptURL, true),
            (resolveBundledFile(relativeResource: Self.codexBridgeName, fallbackRepoRelative: "scripts/\(Self.codexBridgeName)"),
             codexBridgeURL, true),
            (resolveBundledFile(relativeResource: "opencode/package.json", fallbackRepoRelative: "adapters/opencode/package.json"),
             openCodePluginURL.appendingPathComponent("package.json"), false),
            (resolveBundledFile(relativeResource: "opencode/server.mjs", fallbackRepoRelative: "adapters/opencode/server.mjs"),
             openCodePluginURL.appendingPathComponent("server.mjs"), false),
        ]

        for item in copies {
            guard let src = item.source, let data = try? Data(contentsOf: src) else {
                return .failure(.missingBundledHelper(item.dest.lastPathComponent))
            }
            if let existing = try? Data(contentsOf: item.dest), existing == data {
                if item.executable {
                    try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.dest.path)
                }
                continue
            }
            do {
                try data.write(to: item.dest, options: .atomic)
                try fileManager.setAttributes([.posixPermissions: item.executable ? 0o755 : 0o644],
                                              ofItemAtPath: item.dest.path)
            } catch {
                return .failure(.writeFailed(path: item.dest.path))
            }
        }
        return .success(())
    }

    // MARK: - Automatic Install & Uninstall

    func install(adapterID: String) -> Result<Void, InstallError> {
        if adapterID == AgentAdapterRegistry.t3CodeID { return .success(()) }
        guard AgentAdapterRegistry.descriptor(for: adapterID)?.supportsAutomaticSetup == true else {
            return .failure(.unsupportedAutomaticSetup(adapterID))
        }
        if case .failure(let err) = stageBundledHelpers() {
            return .failure(err)
        }
        switch adapterID {
        case "opencode": return installOpenCode()
        case "claude-code": return installNestedHooks(adapterID: "claude-code", events: Self.claudeCodeEvents, matcherEvents: [], timeoutMs: nil, includeName: false)
        case "codex-cli": return installNestedHooks(adapterID: "codex-cli", events: Self.codexCLIEvents, matcherEvents: ["PreToolUse", "PostToolUse"], timeoutMs: nil, includeName: false)
        case "antigravity": return installAntigravity()
        case "cursor": return installCursor()
        case "gemini-cli": return installNestedHooks(adapterID: "gemini-cli", events: Self.geminiCLIEvents, matcherEvents: ["BeforeTool", "AfterTool"], timeoutMs: 5_000, includeName: true)
        case "copilot": return installCopilot()
        default: return .failure(.unsupportedAutomaticSetup(adapterID))
        }
    }

    func uninstall(adapterID: String) -> Result<Void, InstallError> {
        guard AgentAdapterRegistry.descriptor(for: adapterID)?.supportsAutomaticSetup == true else {
            return .success(())
        }
        switch adapterID {
        case "opencode": return uninstallOpenCode()
        case "claude-code": return uninstallNestedHooks(adapterID: "claude-code")
        case "codex-cli": return uninstallNestedHooks(adapterID: "codex-cli")
        case "antigravity": return uninstallAntigravity()
        case "cursor": return uninstallCursor()
        case "gemini-cli": return uninstallNestedHooks(adapterID: "gemini-cli")
        case "copilot": return uninstallCopilot()
        default: return .success(())
        }
    }

    // MARK: - Event Lists

    private static let claudeCodeEvents = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
        "PostToolUseFailure", "Notification", "ElicitationResult",
        "Stop", "StopFailure", "SessionEnd"
    ]

    private static let codexCLIEvents = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
        "Stop", "Interrupt", "SessionEnd"
    ]

    private static let geminiCLIEvents = [
        "SessionStart", "BeforeAgent", "BeforeTool", "AfterTool",
        "AfterAgent", "Notification", "SessionEnd"
    ]

    private static let cursorEvents = [
        "beforeSubmitPrompt", "beforeShellExecution", "afterShellExecution",
        "afterFileEdit", "stop"
    ]

    private static let copilotEvents = [
        "sessionStart", "userPromptSubmitted", "preToolUse", "postToolUse",
        "postToolUseFailure", "notification", "agentStop", "errorOccurred", "sessionEnd"
    ]

    // MARK: - Per-Tool Implementations

    /// Installs Daybook's OpenCode v2 read-only server plugin into OpenCode's
    /// auto-discovered global plugins folder (`~/.config/opencode/plugins/daybook-agent-activity/`).
    /// Avoids editing `opencode.json` altogether, so custom JSONC comments are never disturbed.
    private func installOpenCode() -> Result<Void, InstallError> {
        guard let pluginDir = configURL(for: "opencode") else {
            return .failure(.unsupportedAutomaticSetup("opencode"))
        }
        let pkgSrc = openCodePluginURL.appendingPathComponent("package.json")
        let srvSrc = openCodePluginURL.appendingPathComponent("server.mjs")
        guard let pkgData = try? Data(contentsOf: pkgSrc),
              let srvData = try? Data(contentsOf: srvSrc) else {
            return .failure(.missingBundledHelper("opencode/server.mjs"))
        }
        do {
            try fileManager.createDirectory(at: pluginDir, withIntermediateDirectories: true)
            try pkgData.write(to: pluginDir.appendingPathComponent("package.json"), options: .atomic)
            try srvData.write(to: pluginDir.appendingPathComponent("server.mjs"), options: .atomic)
            return .success(())
        } catch {
            return .failure(.writeFailed(path: pluginDir.path))
        }
    }

    private func uninstallOpenCode() -> Result<Void, InstallError> {
        if let pluginDir = configURL(for: "opencode"),
           fileManager.fileExists(atPath: pluginDir.path) {
            do {
                try fileManager.removeItem(at: pluginDir)
            } catch {
                return .failure(.writeFailed(path: pluginDir.path))
            }
        }
        // Also cleanly remove any legacy Daybook entry from opencode.json if present.
        let legacyConfig = homeDirectory.appendingPathComponent(".config/opencode/opencode.json")
        if fileManager.fileExists(atPath: legacyConfig.path) {
            _ = updateJSONObject(at: legacyConfig, createIfMissing: false) { root in
                guard var plugins = root["plugins"] as? [Any] else { return .success(false) }
                let before = plugins.count
                plugins.removeAll { isDaybookOpenCodePlugin($0) }
                guard plugins.count != before else { return .success(false) }
                root["plugins"] = plugins
                return .success(true)
            }
        }
        return .success(())
    }

    private func isDaybookOpenCodePlugin(_ value: Any) -> Bool {
        guard let str = value as? String else { return false }
        return str == openCodePluginURL.path
            || str.hasSuffix("/Daybook/adapters/opencode")
            || str.hasSuffix("/Daybook/adapters/opencode/")
    }

    private func installNestedHooks(adapterID: String,
                                    events: [String],
                                    matcherEvents: Set<String>,
                                    timeoutMs: Int?,
                                    includeName: Bool) -> Result<Void, InstallError> {
        guard let url = configURL(for: adapterID) else { return .failure(.unsupportedAutomaticSetup(adapterID)) }
        let cmd = hookCommand(for: adapterID)
        return updateJSONObject(at: url, createIfMissing: true) { root in
            var hooks: [String: Any]
            if let existing = root["hooks"] {
                guard let dict = existing as? [String: Any] else { return .failure(.unreadableConfig(path: url.path)) }
                hooks = dict
            } else {
                hooks = [:]
            }
            for event in events {
                var groups = (hooks[event] as? [Any]) ?? []
                groups = stripDaybookNestedGroups(from: groups, adapterID: adapterID)
                var handler: [String: Any] = ["type": "command", "command": cmd]
                if let timeoutMs { handler["timeout"] = timeoutMs } else { handler["timeout"] = 5 }
                if includeName { handler["name"] = Self.antigravityHookKey }
                var group: [String: Any] = ["hooks": [handler]]
                if matcherEvents.contains(event) { group["matcher"] = "*" }
                groups.append(group)
                hooks[event] = groups
            }
            root["hooks"] = hooks
            return .success(true)
        }
    }

    private func uninstallNestedHooks(adapterID: String) -> Result<Void, InstallError> {
        guard let url = configURL(for: adapterID) else { return .success(()) }
        return updateJSONObject(at: url, createIfMissing: false) { root in
            guard var hooks = root["hooks"] as? [String: Any] else { return .success(false) }
            var changed = false
            for (event, value) in hooks {
                guard let groups = value as? [Any] else { continue }
                let cleaned = stripDaybookNestedGroups(from: groups, adapterID: adapterID)
                if cleaned.count != groups.count || !jsonArraysEqual(cleaned, groups) {
                    changed = true
                    if cleaned.isEmpty {
                        hooks.removeValue(forKey: event)
                    } else {
                        hooks[event] = cleaned
                    }
                }
            }
            guard changed else { return .success(false) }
            if hooks.isEmpty {
                root.removeValue(forKey: "hooks")
            } else {
                root["hooks"] = hooks
            }
            return .success(true)
        }
    }

    private func stripDaybookNestedGroups(from groups: [Any], adapterID: String) -> [Any] {
        var result: [Any] = []
        for item in groups {
            guard var group = item as? [String: Any],
                  let handlers = group["hooks"] as? [Any] else {
                result.append(item)
                continue
            }
            let remaining = handlers.filter { !isDaybookHookHandler($0, adapterID: adapterID) }
            if !remaining.isEmpty {
                group["hooks"] = remaining
                result.append(group)
            }
        }
        return result
    }

    private func isDaybookHookHandler(_ item: Any, adapterID: String) -> Bool {
        guard let dict = item as? [String: Any] else { return false }
        let cmd = (dict["command"] as? String) ?? (dict["bash"] as? String) ?? ""
        return cmd.contains(Self.hookScriptName) && cmd.contains("--adapter \(adapterID)")
    }

    private func installAntigravity() -> Result<Void, InstallError> {
        guard let url = configURL(for: "antigravity") else { return .failure(.unsupportedAutomaticSetup("antigravity")) }
        let cmd = hookCommand(for: "antigravity")
        let preToolCmd = cmd + " --event PreToolUse"
        let handler: [String: Any] = ["type": "command", "command": cmd, "timeout": 5]
        let preToolGrouped: [[String: Any]] = [["matcher": "*", "hooks": [["type": "command", "command": preToolCmd, "timeout": 5]]]]
        let postToolGrouped: [[String: Any]] = [["matcher": "*", "hooks": [handler]]]
        let groupConfig: [String: Any] = [
            "enabled": true,
            "SessionStart": [handler],
            "PreInvocation": [handler],
            "PreToolUse": preToolGrouped,
            "PostToolUse": postToolGrouped,
            "PostInvocation": [handler],
            "Stop": [handler],
        ]
        return updateJSONObject(at: url, createIfMissing: true) { root in
            root[Self.antigravityHookKey] = groupConfig
            return .success(true)
        }
    }

    private func uninstallAntigravity() -> Result<Void, InstallError> {
        guard let url = configURL(for: "antigravity") else { return .success(()) }
        return updateJSONObject(at: url, createIfMissing: false) { root in
            guard root[Self.antigravityHookKey] != nil else { return .success(false) }
            root.removeValue(forKey: Self.antigravityHookKey)
            return .success(true)
        }
    }

    private func installCursor() -> Result<Void, InstallError> {
        guard let url = configURL(for: "cursor") else { return .failure(.unsupportedAutomaticSetup("cursor")) }
        let cmd = hookCommand(for: "cursor")
        return updateJSONObject(at: url, createIfMissing: true) { root in
            if root["version"] == nil { root["version"] = 1 }
            var hooks: [String: Any]
            if let existing = root["hooks"] {
                guard let dict = existing as? [String: Any] else { return .failure(.unreadableConfig(path: url.path)) }
                hooks = dict
            } else {
                hooks = [:]
            }
            let entry: [String: Any] = ["command": cmd, "timeout": 5, "failClosed": false]
            for event in Self.cursorEvents {
                var list = (hooks[event] as? [Any]) ?? []
                list.removeAll { isDaybookHookHandler($0, adapterID: "cursor") }
                list.append(entry)
                hooks[event] = list
            }
            root["hooks"] = hooks
            return .success(true)
        }
    }

    private func uninstallCursor() -> Result<Void, InstallError> {
        guard let url = configURL(for: "cursor") else { return .success(()) }
        return updateJSONObject(at: url, createIfMissing: false) { root in
            guard var hooks = root["hooks"] as? [String: Any] else { return .success(false) }
            var changed = false
            for (event, value) in hooks {
                guard var list = value as? [Any] else { continue }
                let before = list.count
                list.removeAll { isDaybookHookHandler($0, adapterID: "cursor") }
                if list.count != before {
                    changed = true
                    if list.isEmpty { hooks.removeValue(forKey: event) }
                    else { hooks[event] = list }
                }
            }
            guard changed else { return .success(false) }
            root["hooks"] = hooks
            return .success(true)
        }
    }

    private func installCopilot() -> Result<Void, InstallError> {
        guard let url = configURL(for: "copilot") else { return .failure(.unsupportedAutomaticSetup("copilot")) }
        let cmd = hookCommand(for: "copilot")
        var hooks: [String: Any] = [:]
        for event in Self.copilotEvents {
            hooks[event] = [["type": "command", "bash": cmd]]
        }
        let payload: [String: Any] = ["version": 1, "hooks": hooks]
        return writeJSONObject(payload, to: url)
    }

    private func uninstallCopilot() -> Result<Void, InstallError> {
        guard let url = configURL(for: "copilot"),
              fileManager.fileExists(atPath: url.path) else {
            return .success(())
        }
        // Only remove the file if it belongs to Daybook.
        if let text = try? String(contentsOf: url, encoding: .utf8),
           text.contains(Self.hookScriptName) {
            do {
                try fileManager.removeItem(at: url)
            } catch {
                return .failure(.writeFailed(path: url.path))
            }
        }
        return .success(())
    }

    // MARK: - Safe JSON File I/O

    private func updateJSONObject(at url: URL,
                                  createIfMissing: Bool,
                                  mutate: (inout [String: Any]) -> Result<Bool, InstallError>) -> Result<Void, InstallError> {
        var root: [String: Any]
        if fileManager.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url) else {
                return .failure(.unreadableConfig(path: url.path))
            }
            if data.isEmpty || String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                root = [:]
            } else if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                root = obj
            } else {
                return .failure(.unreadableConfig(path: url.path))
            }
        } else {
            guard createIfMissing else { return .success(()) }
            root = [:]
        }

        switch mutate(&root) {
        case .failure(let err):
            return .failure(err)
        case .success(let dirty):
            guard dirty else { return .success(()) }
            return writeJSONObject(root, to: url)
        }
    }

    private func writeJSONObject(_ object: [String: Any], to url: URL) -> Result<Void, InstallError> {
        let parent = url.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            let existingPerms = (try? fileManager.attributesOfItem(atPath: url.path)[.posixPermissions]) as? NSNumber
            var data = try JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            data.append(UInt8(ascii: "\n"))
            try data.write(to: url, options: .atomic)
            if let existingPerms {
                try? fileManager.setAttributes([.posixPermissions: existingPerms.intValue], ofItemAtPath: url.path)
            }
            return .success(())
        } catch {
            return .failure(.writeFailed(path: url.path))
        }
    }

    private func jsonArraysEqual(_ lhs: [Any], _ rhs: [Any]) -> Bool {
        guard let a = try? JSONSerialization.data(withJSONObject: lhs, options: [.sortedKeys]),
              let b = try? JSONSerialization.data(withJSONObject: rhs, options: [.sortedKeys]) else {
            return false
        }
        return a == b
    }

    // MARK: - Path Helpers

    private func binaryExists(_ name: String) -> Bool {
        for dir in searchPaths {
            let candidate = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name).path
            if fileManager.isExecutableFile(atPath: candidate) {
                return true
            }
        }
        return false
    }

    private func directoryExists(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private func resolveBundledFile(relativeResource: String, fallbackRepoRelative: String) -> URL? {
        if let root = bundledResourcesRoot {
            let candidate = root.appendingPathComponent(relativeResource)
            if fileManager.fileExists(atPath: candidate.path) { return candidate }
        }
        let cwdCandidate = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent(fallbackRepoRelative)
        if fileManager.fileExists(atPath: cwdCandidate.path) { return cwdCandidate }
        return nil
    }
}
#endif
