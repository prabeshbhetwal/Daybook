import Foundation

/// Exercise real files under a synthetic home. No AI tool or signing identity is needed.
enum WaveA2InstallerSafetyChecks: CheckSuite {
    #if MAS_BUILD
    static let tests: [(String, () -> [String])] = []
    #else
    static let tests: [(String, () -> [String])] = [
        ("Connecting or disconnecting refuses linked files and parent directories", linkedPaths),
        ("New configs are private and existing permissions never gain access", configPermissions),
        ("Unexpected hook shapes survive a refused install byte for byte", malformedHooks),
        ("Copilot keeps unrelated hooks, settings and customised commands", copilot),
        ("Antigravity keeps disabled groups, nested hooks and unknown keys", antigravity),
        ("OpenCode leaves unrelated files and modified plugin files alone", openCode),
        ("OpenCode does not partially install over a conflicting plugin", openCodeCollision),
        ("A concurrent replacement, edit or creation supersedes a pending write", conflicts),
        ("Missing or escaping helpers cannot be staged from an unrelated directory", resourceBoundary),
        ("Staged helpers have private modes and reject linked destinations", staging),
    ]

    private typealias Installer = AgentAdapterInstaller
    private typealias Object = [String: Any]
    private static let fm = FileManager.default

    private static func fixture(_ check: (Installer, inout [String]) throws -> Void) -> [String] {
        let scratch = SelfTest.scratchDirectory()
        defer { try? fm.removeItem(at: scratch) }
        var problems: [String] = []
        do {
            let resources = scratch.appendingPathComponent("resources", isDirectory: true)
            for name in [Installer.hookScriptName, Installer.codexBridgeName, "opencode/package.json", "opencode/server.mjs"] {
                try put(name, at: resources.appendingPathComponent(name))
            }
            try check(Installer(homeDirectory: scratch.appendingPathComponent("home", isDirectory: true),
                                adaptersRoot: scratch.appendingPathComponent("data/adapters", isDirectory: true),
                                bundledResourcesRoot: resources, searchPaths: []), &problems)
        } catch {
            problems.append("installer fixture failed: \(error)")
        }
        return problems
    }

    private static func put(_ text: String, at url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private static func object(_ url: URL) throws -> Object {
        let value = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        guard let result = value as? Object else { throw Installer.InstallError.unreadableConfig(path: url.path) }
        return result
    }

    private static func mode(_ url: URL) -> Int {
        var info = stat()
        return lstat(url.path, &info) == 0 ? Int(info.st_mode & 0o7777) : -1
    }

    private static func linkedPaths() -> [String] {
        fixture { installer, problems in
            let url = installer.configURL(for: "claude-code")!
            let target = installer.homeDirectory.appendingPathComponent("private.json")
            try put("{}", at: target)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: url, withDestinationURL: target)
            for action in [installer.install, installer.uninstall] {
                if case .success = action("claude-code") { problems.append("linked config accepted") }
                expect((try? fm.destinationOfSymbolicLink(atPath: url.path)) == target.path,
                       "config link replaced (mode \(mode(url)))", &problems)
                expect(mode(target) == 0o600 && (try? Data(contentsOf: target)) == Data("{}".utf8),
                       "linked secret changed, mode \(mode(target))", &problems)
            }
            let folder = installer.homeDirectory.appendingPathComponent(".copilot", isDirectory: true)
            try fm.createSymbolicLink(at: folder, withDestinationURL: url.deletingLastPathComponent())
            if case .success = installer.install(adapterID: "copilot") { problems.append("linked parent accepted") }
            expect(!fm.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("hooks").path),
                   "created directories through parent link", &problems)
        }
    }

    private static func configPermissions() -> [String] {
        fixture { installer, problems in
            let url = installer.configURL(for: "cursor")!
            try installer.install(adapterID: "cursor").get()
            expect(mode(url) == 0o600 && mode(url.deletingLastPathComponent()) == 0o700,
                   "new file/parent modes \(mode(url))/\(mode(url.deletingLastPathComponent()))", &problems)
            for original in [0o600, 0o640, 0o751] {
                try fm.setAttributes([.posixPermissions: original], ofItemAtPath: url.path)
                try installer.uninstall(adapterID: "cursor").get()
                try installer.install(adapterID: "cursor").get()
                expect(mode(url) == original & 0o666, "mode \(original) became \(mode(url))", &problems)
            }
        }
    }

    private static func malformedHooks() -> [String] {
        fixture { installer, problems in
            for (id, event) in [("claude-code", "Stop"), ("codex-cli", "SessionEnd"),
                                ("gemini-cli", "BeforeTool"), ("cursor", "stop"), ("copilot", "agentStop")] {
                let url = installer.configURL(for: id)!
                let original = #"{"hooks":{"\#(event)":{"custom":true}}}"#
                try put(original, at: url)
                guard case .failure(.unreadableConfig) = installer.install(adapterID: id),
                      try Data(contentsOf: url) == Data(original.utf8) else {
                    problems.append("\(id) overwrote or accepted a non-array event")
                    continue
                }
            }
        }
    }

    private static func copilot() -> [String] {
        fixture { installer, problems in
            let url = installer.configURL(for: "copilot")!
            let mine: Object = ["type": "command", "bash": installer.hookCommand(for: "copilot"), "custom": true]
            let similar = ["bash": "echo daybook-agent-hook.py --adapter copilot"]
            let original: Object = ["version": 2, "hooks": ["agentStop": [mine, similar]], "extra": 9]
            try put("{}", at: url)
            try JSONSerialization.data(withJSONObject: original).write(to: url)
            expect(!installer.isConfigured(adapterID: "copilot"), "substring claimed the file", &problems)
            try installer.install(adapterID: "copilot").get()
            try installer.install(adapterID: "copilot").get()
            let hooks = try object(url)["hooks"] as? Object
            expect((hooks?["agentStop"] as? [Any])?.count == 3, "expected two user entries and one observer", &problems)
            try installer.uninstall(adapterID: "copilot").get()
            let restored = try object(url)
            expect(NSDictionary(dictionary: restored).isEqual(to: original), "lost Copilot user entries", &problems)
            try fm.removeItem(at: url)
            try installer.install(adapterID: "copilot").get()
            try installer.uninstall(adapterID: "copilot").get()
            expect(!fm.fileExists(atPath: url.path), "left a standalone Copilot file", &problems)
            try put("{ invalid", at: url)
            if case .success = installer.install(adapterID: "copilot") { problems.append("accepted malformed Copilot config") }
            expect((try? Data(contentsOf: url)) == Data("{ invalid".utf8), "overwrote malformed file", &problems)
        }
    }

    private static func antigravity() -> [String] {
        fixture { installer, problems in
            let key = Installer.antigravityHookKey
            let url = installer.configURL(for: "antigravity")!
            let original = #"{"daybook-agent-activity":{"enabled":false,"custom":9,"Stop":[{"command":"echo keep"}],"PreToolUse":[{"matcher":"*","hooks":[{"command":"echo user"}]}]}}"#
            try put(original, at: url)
            let before = try object(url)
            try installer.install(adapterID: "antigravity").get()
            try installer.install(adapterID: "antigravity").get()
            var root = try object(url)
            guard var group = root[key] as? Object, var pre = group["PreToolUse"] as? [Object],
                  pre.count == 2, var handlers = pre[0]["hooks"] as? [Object],
                  let owned = pre[1]["hooks"] as? [Object] else { return problems.append("lost user matcher") }
            expect((group["Stop"] as? [Any])?.count == 2 && group["enabled"] as? Bool == false,
                   "disabled group or user command was replaced", &problems)
            // A user combines their own and Daybook's handlers in one matcher.
            handlers.append(contentsOf: owned)
            pre[0]["hooks"] = handlers
            group["PreToolUse"] = [pre[0]]
            root[key] = group
            try JSONSerialization.data(withJSONObject: root).write(to: url)
            try installer.uninstall(adapterID: "antigravity").get()
            let after = try object(url)
            expect(NSDictionary(dictionary: after).isEqual(to: before), "changed user-owned Antigravity group", &problems)
        }
    }

    private static func openCode() -> [String] {
        fixture { installer, problems in
            let dir = installer.configURL(for: "opencode")!
            let extra = dir.appendingPathComponent("user/notes")
            let server = dir.appendingPathComponent("server.mjs")
            try put("mine", at: extra)
            try installer.install(adapterID: "opencode").get()
            let resources = installer.bundledResourcesRoot!
            try put("updated", at: resources.appendingPathComponent("opencode/server.mjs"))
            try installer.install(adapterID: "opencode").get()
            expect((try? Data(contentsOf: server)) == Data("updated".utf8), "could not upgrade the owned server", &problems)
            try put("next", at: resources.appendingPathComponent("opencode/package.json"))
            let legacy = installer.homeDirectory.appendingPathComponent(".config/opencode/opencode.json")
            let other = "/other/Daybook/adapters/opencode"
            try JSONSerialization.data(withJSONObject: ["plugins": [other, installer.openCodePluginURL.path]]).write(to: legacy)
            try put("edited", at: server)
            if case .success = installer.install(adapterID: "opencode") { problems.append("replaced modified server") }
            try installer.uninstall(adapterID: "opencode").get()
            expect((try? Data(contentsOf: extra)) == Data("mine".utf8) &&
                   (try? Data(contentsOf: server)) == Data("edited".utf8), "deleted user plugin content", &problems)
            expect(!fm.fileExists(atPath: dir.appendingPathComponent("package.json").path), "left owned package", &problems)
            let plugins = try object(legacy)["plugins"] as? [String]
            expect(plugins == [other], "removed another plugin with the same suffix", &problems)
        }
    }

    private static func openCodeCollision() -> [String] {
        fixture { installer, problems in
            let dir = installer.configURL(for: "opencode")!
            let server = dir.appendingPathComponent("server.mjs")
            try put("user", at: server)
            if case .success = installer.install(adapterID: "opencode") { problems.append("claimed unowned plugin") }
            expect(!fm.fileExists(atPath: dir.appendingPathComponent("package.json").path) &&
                   (try? Data(contentsOf: server)) == Data("user".utf8), "partially overwrote unowned plugin", &problems)
        }
    }

    private static func conflicts() -> [String] {
        fixture { installer, problems in
            let url = installer.configURL(for: "cursor")!
            for change in ["create", "edit", "replace", "parent"] {
                if change != "create" { try put(#"{"value":1}"#, at: url) }
                let external = #"{"value":2}"#
                let result = installer.updateJSONObject(at: url, createIfMissing: true) { root in
                    do {
                        if change == "parent" {
                            let dir = url.deletingLastPathComponent()
                            try fm.moveItem(at: dir, to: installer.homeDirectory.appendingPathComponent("moved"))
                        }
                        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try Data(external.utf8).write(to: url, options: change == "replace" ? .atomic : [])
                    } catch { problems.append("fixture write failed: \(error)") }
                    root["stale"] = true
                    return .success(true)
                }
                if case .success = result { problems.append("accepted stale write after \(change)") }
                expect((try? Data(contentsOf: url)) == Data(external.utf8), "lost \(change)", &problems)
            }
        }
    }

    private static func resourceBoundary() -> [String] {
        fixture { installer, problems in
            let root = installer.bundledResourcesRoot!
            let other = root.deletingLastPathComponent().appendingPathComponent("outside")
            try put("untrusted", at: other)
            try fm.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: other)
            try fm.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: other.deletingLastPathComponent())
            for name in ["../outside", "linked", "escape/outside", "missing", "opencode"] {
                expect(installer.resolveBundledFile(relativeResource: name, fallbackRepoRelative: "scripts/daybook-agent-hook.py") == nil,
                       "accepted resource \(name) or fell back to the working directory", &problems)
            }
            try fm.removeItem(at: root.appendingPathComponent("opencode/server.mjs"))
            if case .success = installer.stageBundledHelpers() { problems.append("staged incomplete bundle") }
            expect(!fm.fileExists(atPath: installer.hookScriptURL.path), "partially staged missing helpers", &problems)
        }
    }

    private static func staging() -> [String] {
        fixture { installer, problems in
            try installer.stageBundledHelpers().get()
            for file in [installer.hookScriptURL, installer.codexBridgeURL] {
                expect(mode(file) == 0o700, "staged helper mode \(mode(file))", &problems)
            }
            expect(mode(installer.adaptersRoot) == 0o700 && mode(installer.openCodePluginURL) == 0o700 &&
                   mode(installer.openCodePluginURL.appendingPathComponent("package.json")) == 0o600,
                   "staged plugin or helper directories are not private", &problems)
            let target = installer.adaptersRoot.appendingPathComponent("private")
            try put(Installer.hookScriptName, at: target)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            try fm.removeItem(at: installer.hookScriptURL)
            try fm.createSymbolicLink(at: installer.hookScriptURL, withDestinationURL: target)
            if case .success = installer.stageBundledHelpers() { problems.append("accepted linked staged helper") }
            expect(mode(target) == 0o600, "changed link target mode to \(mode(target))", &problems)
        }
    }
    #endif
}
