#if !MAS_BUILD
import CryptoKit
import Darwin
import Foundation

/// Safe, reversible local detector and auto-installer for documented AI coding
/// tool hooks and plugins.
///
/// Safety guarantees:
/// - Never edits any file until the user explicitly chooses to connect a tool.
/// - Detects installed tools by existence and configured hooks by exact entry.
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
        case unsafePath(path: String)
        case conflict(path: String)

        var plainMessage: String {
            switch self {
            case .unsupportedAutomaticSetup:
                return "This tool requires manual setup."
            case .missingBundledHelper:
                return "Daybook's helper file is missing from this build."
            case .unreadableConfig(let path):
                let file = URL(fileURLWithPath: path).lastPathComponent
                return "Could not update \(file) automatically because it has custom formatting. Use manual setup instead."
            case .unsafePath(let path):
                let file = URL(fileURLWithPath: path).lastPathComponent
                return "Daybook can’t safely update \(file). Check for symbolic links or use manual setup."
            case .conflict(let path):
                let file = URL(fileURLWithPath: path).lastPathComponent
                return "\(file) changed or contains a different plugin. Review it before trying again."
            case .writeFailed(let path):
                let file = URL(fileURLWithPath: path).lastPathComponent
                return "Could not save changes to \(file). Check file permissions and try again."
            }
        }

        /// The same failure while disconnecting: the tool still holds
        /// Daybook's entry, so say which file and what to do about it.
        var plainDisconnectMessage: String {
            let path: String
            switch self {
            case .unsupportedAutomaticSetup, .missingBundledHelper: return plainMessage
            case .unreadableConfig(let file), .writeFailed(let file),
                 .unsafePath(let file), .conflict(let file): path = file
            }
            let file = URL(fileURLWithPath: path).lastPathComponent
            return "Not disconnected. Daybook couldn’t remove its entry from \(file). "
                + "Check the file, then try again, or delete the lines that name \(AgentAdapterInstaller.hookScriptName)."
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

    /// The command written into a tool's hooks. The helper lives in Daybook's
    /// data folder, so once that folder is gone the hook answers what the tool
    /// expects and does nothing else. `exec` keeps the tool as the helper's
    /// parent process, which is how one running copy is told from another.
    func guardedHookCommand(for adapterID: String, event: String? = nil) -> String {
        var arguments = "--adapter \(adapterID)"
        if let event { arguments += " --event \(event)" }
        let reply: String
        switch adapterID {
        case "antigravity" where event == "PreToolUse": reply = "echo '{\"decision\":\"allow\"}'"
        case "antigravity", "codex-cli", "gemini-cli": reply = "echo '{}'"
        default: reply = "true"
        }
        let script = Self.shellQuoted(hookScriptURL.path)
        return "[ -x \(script) ] && exec \(script) \(arguments); \(reply)"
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

    // MARK: - Detection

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
            let name = "server.mjs"
            guard let data = try? Target(url.appendingPathComponent(name), create: false)?.data else { return false }
            let receipt = try? pluginReceipt(create: false)
            return ownsPluginFile(name, data: data, receipt: receipt?.hashes ?? [:])
        }
        guard let data = try? Target(url, create: false)?.data,
              let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              let hooks = root[hookKey(adapterID)] as? Object else { return false }
        return hookEntries(for: adapterID).contains { entry in
            guard let list = hooks[entry.event] as? [Any] else { return false }
            return entry.removingOwned(from: list).changed
        }
    }

    // MARK: - Helper Staging

    func resolveBundledFile(relativeResource: String, fallbackRepoRelative: String) -> URL? {
        func regularFile(_ relative: String, in root: URL) -> URL? {
            let parts = relative.components(separatedBy: "/")
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\0") }) else { return nil }
            var file = root
            var info = stat()
            guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            for (index, part) in parts.enumerated() {
                file.appendPathComponent(part, isDirectory: index != parts.count - 1)
                let kind = index == parts.count - 1 ? S_IFREG : S_IFDIR
                guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == kind else { return nil }
            }
            let base = root.resolvingSymlinksInPath()
            let canonical = file.resolvingSymlinksInPath()
            guard canonical.path == base.path + "/" + relative else { return nil }
            return canonical
        }

        #if DAYBOOK_VERIFICATION
        // Only unbundled verification harnesses may explicitly opt into repo fixtures.
        guard let root = bundledResourcesRoot else {
            let cwd = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
            return regularFile(fallbackRepoRelative, in: cwd)
        }
        #else
        guard let resources = Bundle.main.resourceURL?.resolvingSymlinksInPath() else { return nil }
        let root = resources.appendingPathComponent("AgentAdapters", isDirectory: true)
        #endif
        return regularFile(relativeResource, in: root)
    }

    private func bundledData(_ name: String) throws -> Data {
        let fallback = (name.hasPrefix("opencode/") ? "adapters/" : "scripts/") + name
        guard let file = resolveBundledFile(relativeResource: name, fallbackRepoRelative: fallback),
              let parent = try Target.openDirectory(file.deletingLastPathComponent(), create: false) else {
            throw InstallError.missingBundledHelper(name)
        }
        defer { close(parent) }
        let fd = openat(parent, file.lastPathComponent, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw InstallError.missingBundledHelper(name) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd(),
              !data.isEmpty, data.count == info.st_size else { throw InstallError.missingBundledHelper(name) }
        return data
    }

    private static let pluginFiles = ["package.json", "server.mjs"]

    @discardableResult
    func stageBundledHelpers() -> Result<Void, InstallError> {
        do {
            let names = [Self.hookScriptName, Self.codexBridgeName] + Self.pluginFiles.map { "opencode/" + $0 }
            let sources = try names.map { ($0, try bundledData($0)) }
            let copies = try sources.map { name, bytes -> (Target, Data, mode_t) in
                let url = adaptersRoot.appendingPathComponent(name)
                guard let target = try Target(url, create: true) else { throw InstallError.writeFailed(path: url.path) }
                return (target, bytes, name.hasSuffix(".py") ? 0o700 : 0o600)
            }
            for (target, bytes, mode) in copies {
                try target.write(bytes, helperMode: mode)
            }
            return .success(())
        } catch {
            return .failure(error as? InstallError ?? .writeFailed(path: adaptersRoot.path))
        }
    }

    // MARK: - Automatic Install & Uninstall

    func install(adapterID: String) -> Result<Void, InstallError> {
        if adapterID == AgentAdapterRegistry.t3CodeID { return .success(()) }
        guard AgentAdapterRegistry.descriptor(for: adapterID)?.supportsAutomaticSetup == true else {
            return .failure(.unsupportedAutomaticSetup(adapterID))
        }
        if case .failure(let err) = stageBundledHelpers() { return .failure(err) }
        return adapterID == "opencode" ? updateOpenCode(.install) : updateHooks(adapterID, install: true)
    }

    func uninstall(adapterID: String) -> Result<Void, InstallError> {
        if adapterID == AgentAdapterRegistry.t3CodeID { return .success(()) }
        guard AgentAdapterRegistry.descriptor(for: adapterID)?.supportsAutomaticSetup == true else {
            return .success(())
        }
        return adapterID == "opencode" ? updateOpenCode(.remove) : updateHooks(adapterID, install: false)
    }

    /// Whether a tool's settings still name Daybook's helper. A file that can't
    /// be read may, so it counts.
    func mentionsHelper(_ adapterID: String) -> Bool {
        if adapterID == "opencode" { return isConfigured(adapterID: adapterID) }
        guard let path = configURL(for: adapterID)?.path else { return false }
        guard let data = FileManager.default.contents(atPath: path) else {
            return FileManager.default.fileExists(atPath: path)
        }
        return data.range(of: Data(Self.hookScriptName.utf8)) != nil
    }

    // MARK: - Event Lists

    private static let claudeCodeEvents = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
        "PostToolUseFailure", "Notification", "ElicitationResult",
        "Stop", "StopFailure", "Interrupt", "SessionEnd"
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

    // MARK: - OpenCode

    /// Record the exact files installed across app upgrades. Pre-receipt
    /// installations are recognised only by byte equality with this build.
    private func pluginReceipt(create: Bool) throws -> (file: Target?, hashes: [String: Data]) {
        let url = adaptersRoot.appendingPathComponent("opencode-receipt.json")
        let target = try Target(url, create: create)
        guard let bytes = target?.data else { return (target, [:]) }
        guard let hashes = try? JSONDecoder().decode([String: Data].self, from: bytes) else {
            throw InstallError.unreadableConfig(path: url.path)
        }
        return (target, hashes)
    }

    private func ownsPluginFile(_ name: String, data: Data, receipt: [String: Data]) -> Bool {
        if let hash = receipt[name], hash == Data(SHA256.hash(data: data)) { return true }
        // An interrupted upgrade can leave new files beside the previous receipt.
        return data == (try? bundledData("opencode/" + name))
    }

    private enum PluginChange { case install, upgrade, remove }

    private func updateOpenCode(_ change: PluginChange) -> Result<Void, InstallError> {
        guard let dir = configURL(for: "opencode") else { return .failure(.unsupportedAutomaticSetup("opencode")) }
        do {
            let receipt = try pluginReceipt(create: change == .install)
            var updates: [(Target, Data?)] = []
            var hashes: [String: Data] = [:]
            // Inspect both destinations before writing either one.
            for name in Self.pluginFiles {
                let url = dir.appendingPathComponent(name)
                let destination = try Target(url, create: change == .install)
                // At launch only refresh a complete, previously installed
                // plugin. A removed file or receipt is not consent to install.
                if change == .upgrade, destination?.data == nil || receipt.hashes[name] == nil {
                    return .success(())
                }
                guard let target = destination else { continue }
                if let existing = target.data, !ownsPluginFile(name, data: existing, receipt: receipt.hashes) {
                    if change != .remove { throw InstallError.conflict(path: url.path) }
                    continue
                }
                if change != .remove {
                    let data = try bundledData("opencode/" + name)
                    hashes[name] = Data(SHA256.hash(data: data))
                    updates.append((target, data))
                } else if target.data != nil {
                    updates.append((target, nil))
                }
            }
            if change == .upgrade, hashes == receipt.hashes { return .success(()) }
            for (target, bytes) in updates {
                if let bytes { try target.write(bytes) } else { try target.remove() }
            }
            if change != .remove {
                try receipt.file?.write(JSONEncoder().encode(hashes), helperMode: 0o600)
                return .success(())
            }
            try receipt.file?.remove()
            if !updates.isEmpty, let parent = try Target.openDirectory(dir.deletingLastPathComponent(), create: false) {
                defer { close(parent) }
                // rmdir semantics: never enumerate or recursively delete user files.
                if unlinkat(parent, dir.lastPathComponent, AT_REMOVEDIR) != 0 && errno != ENOTEMPTY && errno != ENOENT {
                    throw InstallError.writeFailed(path: dir.path)
                }
            }
        } catch {
            return .failure(error as? InstallError ?? .writeFailed(path: dir.path))
        }
        let legacy = homeDirectory.appendingPathComponent(".config/opencode/opencode.json")
        let cleanup = updateJSONObject(at: legacy, createIfMissing: false) { root in
            guard var plugins = root["plugins"] as? [Any] else { return .success(false) }
            let before = plugins.count
            plugins.removeAll { item in
                guard let path = item as? String else { return false }
                return path == openCodePluginURL.path || path == openCodePluginURL.path + "/"
            }
            guard before != plugins.count else { return .success(false) }
            root["plugins"] = plugins
            return .success(true)
        }
        // OpenCode accepts JSONC. Leave an unparseable legacy document intact
        // without failing removal of the independently installed plugin.
        if case .failure(.unreadableConfig) = cleanup { return .success(()) }
        return cleanup
    }

    // MARK: - Hook ownership

    /// Installation, detection and removal share the same event and exact
    /// handlers. A name, a command substring or a customised entry isn't ours.
    private struct HookEntry {
        let event: String
        let handler: Object
        /// The handler Daybook wrote up to 1.17, which called the helper
        /// without checking it was still there.
        let earlier: Object
        let nested: Bool
        let matcher: Bool

        var item: Object { item(handler) }

        func item(_ handler: Object) -> Object {
            guard nested else { return handler }
            var group: Object = ["hooks": [handler]]
            if matcher { group["matcher"] = "*" }
            return group
        }

        func removingOwned(from entries: [Any]) -> (list: [Any], changed: Bool) {
            let current = removing(handler, from: entries)
            let both = removing(earlier, from: current.list)
            return (both.list, current.changed || both.changed)
        }

        func removing(_ handler: Object, from entries: [Any]) -> (list: [Any], changed: Bool) {
            var changed = false
            let remaining = entries.compactMap { entry -> Any? in
                guard var group = entry as? Object else { return entry }
                if !nested {
                    guard sameJSON(group, handler) else { return entry }
                    changed = true
                    return nil
                }
                guard let handlers = group["hooks"] as? [Any] else { return entry }
                let kept = handlers.filter { !sameJSON($0, handler) }
                guard kept.count != handlers.count else { return entry }
                changed = true
                group["hooks"] = kept
                if kept.isEmpty && group.keys.count == (matcher ? 2 : 1)
                    && (!matcher || group["matcher"] as? String == "*") { return nil }
                return group
            }
            return (remaining, changed)
        }

        /// Swaps the earlier handler for the current one where it stands, so
        /// an edited matcher and the handlers beside it stay as they are.
        func renewing(_ entries: [Any]) -> (list: [Any], changed: Bool) {
            var changed = false
            func renewed(_ item: Any) -> Any {
                guard sameJSON(item, earlier) else { return item }
                changed = true
                return handler
            }
            let list = entries.map { entry -> Any in
                guard nested else { return renewed(entry) }
                guard var group = entry as? Object, let handlers = group["hooks"] as? [Any] else { return entry }
                group["hooks"] = handlers.map { renewed($0) }
                return group
            }
            return (list, changed)
        }
    }

    // Unlike NSNumber equality, JSON distinguishes false from 0 and true from 1.
    private static func sameJSON(_ lhs: Any, _ rhs: Object) -> Bool {
        guard let dict = lhs as? Object, dict.keys == rhs.keys,
              let left = try? JSONSerialization.data(withJSONObject: dict, options: .sortedKeys),
              let right = try? JSONSerialization.data(withJSONObject: rhs, options: .sortedKeys) else { return false }
        return left == right
    }

    private func hookKey(_ id: String) -> String {
        id == "antigravity" ? Self.antigravityHookKey : "hooks"
    }

    private func hookEntries(for id: String) -> [HookEntry] {
        let events: [String]
        let matchers: Set<String>
        switch id {
        case "claude-code": events = Self.claudeCodeEvents; matchers = []
        case "codex-cli": events = Self.codexCLIEvents; matchers = ["PreToolUse", "PostToolUse"]
        case "gemini-cli": events = Self.geminiCLIEvents; matchers = ["BeforeTool", "AfterTool"]
        case "antigravity":
            events = ["SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "PostInvocation", "Stop"]
            matchers = ["PreToolUse", "PostToolUse"]
        case "cursor": events = Self.cursorEvents; matchers = []
        case "copilot": events = Self.copilotEvents; matchers = []
        default: return []
        }
        return events.map { event in
            let matcher = matchers.contains(event)
            let named = id == "antigravity" && event == "PreToolUse" ? event : nil
            func handler(_ cmd: String) -> Object {
                switch id {
                case "copilot": return ["type": "command", "bash": cmd]
                case "cursor": return ["command": cmd, "timeout": 5, "failClosed": false]
                case "gemini-cli":
                    return ["type": "command", "command": cmd, "timeout": 5_000, "name": Self.antigravityHookKey]
                default: return ["type": "command", "command": cmd, "timeout": 5]
                }
            }
            let nested = matcher || (id != "cursor" && id != "copilot" && id != "antigravity")
            return HookEntry(event: event,
                             handler: handler(guardedHookCommand(for: id, event: named)),
                             earlier: handler(hookCommand(for: id) + (named.map { " --event \($0)" } ?? "")),
                             nested: nested, matcher: matcher)
        }
    }

    /// Brings a tool connected by an earlier version up to the current entries.
    /// Does nothing unless one of the earlier entries is still there. Codex is
    /// left alone: it asks the person to approve any hook that changes.
    func upgradeEarlierHooks(adapterID: String) -> Result<Void, InstallError> {
        if adapterID == "opencode" { return updateOpenCode(.upgrade) }
        guard adapterID != "codex-cli", let url = configURL(for: adapterID),
              let data = try? Target(url, create: false)?.data,
              let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              let hooks = root[hookKey(adapterID)] as? Object,
              hookEntries(for: adapterID).contains(where: { entry in
                  (hooks[entry.event] as? [Any]).map { entry.removing(entry.earlier, from: $0).changed } ?? false
              }) else { return .success(()) }
        return updateHooks(adapterID, install: true)
    }

    private func updateHooks(_ id: String, install: Bool) -> Result<Void, InstallError> {
        let entries = hookEntries(for: id)
        guard let url = configURL(for: id), !entries.isEmpty else { return .failure(.unsupportedAutomaticSetup(id)) }
        let key = hookKey(id)
        return updateJSONObject(at: url, createIfMissing: install) { root in
            guard var hooks = (root[key] ?? Object()) as? Object else { return .failure(.unreadableConfig(path: url.path)) }
            if !install && (id == "copilot" || id == "antigravity") {
                for earlier in [false, true] {
                    var owned: Object = [:]
                    for entry in entries { owned[entry.event] = [earlier ? entry.item(entry.earlier) : entry.item] }
                    if id == "copilot" && Self.sameJSON(root, ["version": 1, key: owned]) {
                        root.removeAll()
                        return .success(true)
                    }
                    owned["enabled"] = true
                    if id == "antigravity" && Self.sameJSON(hooks, owned) {
                        root.removeValue(forKey: key)
                        return .success(true)
                    }
                }
            }
            var changed = false
            for entry in entries {
                guard var list = (hooks[entry.event] ?? [Any]()) as? [Any] else {
                    return .failure(.unreadableConfig(path: url.path))
                }
                if install {
                    let kept = entry.removing(entry.earlier, from: list)
                    let present = entry.removing(entry.handler, from: list).changed
                    guard kept.changed || !present else { continue }
                    if present {
                        list = kept.list
                    } else {
                        list = kept.changed ? entry.renewing(list).list : list + [entry.item]
                    }
                } else {
                    let cleaned = entry.removingOwned(from: list)
                    guard cleaned.changed else { continue }
                    list = cleaned.list
                }
                changed = true
                hooks[entry.event] = list.isEmpty ? nil : list
            }
            guard changed else { return .success(false) }
            if install && (id == "copilot" || id == "cursor") && root["version"] == nil {
                root["version"] = 1
            }
            if install && id == "antigravity" && root[key] == nil {
                hooks["enabled"] = true
            }
            // Preserve shared documents even if the last owned handler is gone.
            root[key] = hooks.isEmpty && id != "copilot" && id != "antigravity" ? nil : hooks
            return .success(true)
        }
    }

    // MARK: - Descriptor-relative reads, writes and removals

    /// Keep the parent pinned across the whole read/modify/write. Walk one
    /// component at a time so even a swapped ancestor cannot redirect a write.
    private final class Target {
        let url: URL
        let parent: Int32
        private let original: Snapshot?
        var data: Data? { original?.data }

        init?(_ url: URL, create: Bool) throws {
            guard let directory = try Self.openDirectory(url.deletingLastPathComponent(), create: create) else { return nil }
            do {
                original = try Self.snapshot(url, in: directory)
            } catch {
                close(directory)
                throw error
            }
            self.url = url
            parent = directory
        }

        deinit { close(parent) }

        static func openDirectory(_ directory: URL, create: Bool) throws -> Int32? {
            var parts = directory.pathComponents
            guard parts.first == "/", !parts.contains("..") else { throw InstallError.unsafePath(path: directory.path) }
            parts.removeFirst()
            // macOS spells its system temporary directories both ways.
            if parts.first == "var" || parts.first == "tmp" { parts.insert("private", at: 0) }
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            var fd = open("/", flags)
            guard fd >= 0 else { throw InstallError.unreadableConfig(path: directory.path) }
            for part in parts {
                var child = openat(fd, part, flags)
                if child < 0 && errno == ENOENT {
                    guard create else { close(fd); return nil }
                    guard mkdirat(fd, part, 0o700) == 0 || errno == EEXIST else {
                        close(fd)
                        throw InstallError.writeFailed(path: directory.path)
                    }
                    child = openat(fd, part, flags)
                }
                close(fd)
                guard child >= 0 else { throw InstallError.unsafePath(path: directory.path) }
                fd = child
            }
            return fd
        }

        private struct Snapshot: Equatable {
            let device: dev_t
            let inode: ino_t
            let mode: mode_t
            let modified: timespec
            let changed: timespec
            let data: Data

            static func == (lhs: Snapshot, rhs: Snapshot) -> Bool {
                lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.mode == rhs.mode
                    && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
                    && lhs.changed.tv_sec == rhs.changed.tv_sec && lhs.changed.tv_nsec == rhs.changed.tv_nsec
                    && lhs.data == rhs.data
            }
        }

        private static func snapshot(_ url: URL, in parent: Int32) throws -> Snapshot? {
            let name = url.lastPathComponent
            var entry = stat()
            // fstatat with AT_SYMLINK_NOFOLLOW is lstat relative to the pinned directory.
            guard fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return nil }
                throw InstallError.unreadableConfig(path: url.path)
            }
            guard entry.st_mode & S_IFMT == S_IFREG, entry.st_nlink == 1 else {
                throw InstallError.unsafePath(path: url.path)
            }
            let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw InstallError.unreadableConfig(path: url.path) }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_dev == entry.st_dev, info.st_ino == entry.st_ino, info.st_nlink == 1,
                  info.st_uid == geteuid() else { throw InstallError.unsafePath(path: url.path) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            let bytes = try handle.readToEnd() ?? Data()
            guard bytes.count == info.st_size else { throw InstallError.conflict(path: url.path) }
            return Snapshot(device: info.st_dev, inode: info.st_ino, mode: info.st_mode & 0o7777,
                            modified: info.st_mtimespec, changed: info.st_ctimespec, data: bytes)
        }

        private func checkUnchanged() throws {
            guard let current = try Self.openDirectory(url.deletingLastPathComponent(), create: false) else {
                throw InstallError.conflict(path: url.path)
            }
            defer { close(current) }
            var pinned = stat(), live = stat()
            guard fstat(parent, &pinned) == 0, fstat(current, &live) == 0,
                  pinned.st_dev == live.st_dev, pinned.st_ino == live.st_ino,
                  try Self.snapshot(url, in: parent) == original else { throw InstallError.conflict(path: url.path) }
        }

        func remove() throws {
            guard original != nil else { return }
            try checkUnchanged()
            guard unlinkat(parent, url.lastPathComponent, 0) == 0 else { throw InstallError.writeFailed(path: url.path) }
        }

        func write(_ bytes: Data, helperMode: mode_t? = nil) throws {
            let mode = helperMode ?? ((original?.mode ?? 0o600) & 0o666)
            if helperMode != nil {
                var directory = stat()
                guard fstat(parent, &directory) == 0, directory.st_uid == geteuid(),
                      directory.st_mode & 0o077 == 0 || fchmod(parent, 0o700) == 0 else {
                    throw InstallError.unsafePath(path: url.deletingLastPathComponent().path)
                }
            }
            if original?.mode == mode && data == bytes { return try checkUnchanged() }
            let temporary = ".daybook-\(UUID().uuidString)"
            let fd = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
            guard fd >= 0 else { throw InstallError.writeFailed(path: url.path) }
            defer { unlinkat(parent, temporary, 0) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: bytes)
            guard fchmod(fd, mode) == 0 else { throw InstallError.writeFailed(path: url.path) }
            try handle.close()
            try checkUnchanged()
            let flags = original == nil ? UInt32(RENAME_EXCL) : 0
            guard renameatx_np(parent, temporary, parent, url.lastPathComponent, flags) == 0 else {
                if errno == EEXIST { throw InstallError.conflict(path: url.path) }
                throw InstallError.writeFailed(path: url.path)
            }
        }
    }

    // MARK: - Safe JSON File I/O

    private typealias Object = [String: Any]

    func updateJSONObject(at url: URL, createIfMissing: Bool,
                          mutate: (inout [String: Any]) -> Result<Bool, InstallError>) -> Result<Void, InstallError> {
        do {
            guard let target = try Target(url, create: createIfMissing) else { return .success(()) }
            var root: Object = [:]
            if let data = target.data {
                guard let object = try? JSONSerialization.jsonObject(with: data) as? Object else {
                    return .failure(.unreadableConfig(path: url.path))
                }
                root = object
            } else if !createIfMissing {
                return .success(())
            }
            guard try mutate(&root).get() else { return .success(()) }
            if !createIfMissing && root.isEmpty && url == configURL(for: "copilot") {
                try target.remove()
            } else {
                var bytes = try JSONSerialization.data(withJSONObject: root,
                                                       options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                bytes.append(UInt8(ascii: "\n"))
                try target.write(bytes)
            }
            return .success(())
        } catch {
            return .failure(error as? InstallError ?? .writeFailed(path: url.path))
        }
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
}
#endif
