import Darwin
import Foundation
#if !MAS_BUILD
import SQLite3
#endif

/// Verification suite for Wave A1 Agent IPC, Privacy, Special-File & Retention
/// hardening (PRO-111: H-01, H-04, H-10, H-14).
enum WaveA1AgentIPCSafetyChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        [
            ("H-01: Schema v1 bypass, built-in adapter spoofing, capability hardening and sessionLink safety",
             h01SchemaBypassSpoofingCapabilitiesAndLinks),
            ("H-10: Hook allowlists and lowercased defense-in-depth sensitive key redaction",
             h10HookAllowlistsAndSensitiveKeyRedaction),
            ("H-04: Symlink, hardlink, FIFO and special-file rejection plus T3 SQLite safety",
             h04SpecialFileRejectionAndT3SQLiteSafety),
            ("H-14: Agent history deletion integrity, unconditional retention pruning and Settings visibility",
             h14HistoryDeletionRetentionAndSettingsVisibility),
        ]
    }

    private static func at(_ minutes: Double) -> Date {
        SelfTest.base.addingTimeInterval(minutes * 60)
    }

    private static func dayString(for date: Date, calendar: Calendar) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func drainMainQueue() {
        for _ in 0..<2 {
            var drained = false
            DispatchQueue.main.async { drained = true }
            let deadline = Date().addingTimeInterval(5.0)
            while !drained && Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
        }
    }

    // MARK: - H-01

    private static func h01SchemaBypassSpoofingCapabilitiesAndLinks() -> [String] {
        var problems: [String] = []
        let ts = at(0)
        let tsSec = Int(ts.timeIntervalSince1970)

        // 1. normalizeIncoming Path 1 rejects every built-in adapterID and omitted adapterID.
        for builtIn in AgentAdapterRegistry.reservedBuiltInAdapterIDs.sorted() {
            let spoof = Data(
                "{\"schemaVersion\":1,\"provider\":\"\(builtIn)\",\"adapterID\":\"\(builtIn)\",\"mode\":\"cli_interactive\",\"sourceInstance\":\"s1\",\"sessionID\":\"sess-1\",\"eventType\":\"working\",\"timestamp\":\(tsSec)}"
                    .utf8
            )
            if case .failure(.invalidField("adapterID")) = AgentAdapterRawEnvelope.normalizeIncoming(spoof, fallbackTimestamp: ts) {
            } else {
                problems.append("H-01: Path 1 must reject built-in adapterID '\(builtIn)'")
            }
            if case .failure(.invalidField("adapterID")) = AgentEventValidator.decodeAndValidate(spoof, fallbackTimestamp: ts) {
            } else {
                problems.append("H-01: decodeAndValidate must reject explicit built-in adapterID '\(builtIn)'")
            }
        }

        let omittedAdapterBuiltInProvider = Data(
            "{\"schemaVersion\":1,\"provider\":\"claude-code\",\"mode\":\"cli_interactive\",\"sourceInstance\":\"s1\",\"sessionID\":\"sess-1\",\"eventType\":\"working\",\"timestamp\":\(tsSec)}"
                .utf8
        )
        if case .failure(.invalidField("adapterID")) = AgentAdapterRawEnvelope.normalizeIncoming(
            omittedAdapterBuiltInProvider, fallbackTimestamp: ts) {
        } else {
            problems.append("H-01: Path 1 must reject omitted adapterID even for built-in provider")
        }

        // Direct decodeAndValidate (requireExplicitCustomAdapter: false) pins omitted adapterID to "custom".
        if case .success(let pinned) = AgentEventValidator.decodeAndValidate(
            omittedAdapterBuiltInProvider, fallbackTimestamp: ts) {
            expect(pinned.adapterID == AgentAdapterRegistry.customAdapterID
                   && pinned.effectiveAdapterID == AgentAdapterRegistry.customAdapterID,
                   "H-01: direct decodeAndValidate pins omitted adapterID to 'custom', got \(String(describing: pinned.adapterID))",
                   &problems)
        } else {
            problems.append("H-01: direct decodeAndValidate should pin omitted adapterID to 'custom'")
        }

        // Preserve check order: unsupportedWaitKind is reported before adapterID check.
        let unprovenWait = Data(
            "{\"schemaVersion\":1,\"provider\":\"cursor\",\"mode\":\"ide\",\"sourceInstance\":\"s1\",\"sessionID\":\"sess-u\",\"eventType\":\"wait_opened\",\"waitKind\":\"approval\",\"timestamp\":\(tsSec),\"capabilities\":{\"provenWaitKinds\":[]}}"
                .utf8
        )
        if case .failure(.unsupportedWaitKind(.approval)) = AgentEventValidator.decodeAndValidate(unprovenWait, fallbackTimestamp: ts) {
        } else {
            problems.append("H-01: decodeAndValidate must check unsupportedWaitKind before adapterID")
        }

        // Explicit non-custom unknown slug is also rejected by decodeAndValidate.
        let otherAdapter = Data(
            "{\"schemaVersion\":1,\"provider\":\"acme\",\"adapterID\":\"other-tool\",\"mode\":\"cli_interactive\",\"sourceInstance\":\"s1\",\"sessionID\":\"sess-1\",\"eventType\":\"working\",\"timestamp\":\(tsSec)}"
                .utf8
        )
        if case .failure(.invalidField("adapterID")) = AgentEventValidator.decodeAndValidate(otherAdapter, fallbackTimestamp: ts) {
        } else {
            problems.append("H-01: decodeAndValidate must reject explicit non-'custom' adapterID")
        }

        // Explicit adapterID: "custom" succeeds on Path 1 and is strictly gated on the "custom" opt-in.
        let validCustom = Data(
            "{\"schemaVersion\":1,\"provider\":\"acme\",\"adapterID\":\"custom\",\"mode\":\"cli_interactive\",\"sourceInstance\":\"s1\",\"sessionID\":\"custom-1\",\"eventType\":\"wait_opened\",\"waitKind\":\"approval\",\"timestamp\":\(tsSec),\"capabilities\":{\"provenWaitKinds\":[\"approval\"],\"supportsParallelRequests\":true}}"
                .utf8
        )
        if case .success(let events) = AgentAdapterRawEnvelope.normalizeIncoming(validCustom, fallbackTimestamp: ts),
           let customEvent = events.first {
            expect(customEvent.effectiveAdapterID == AgentAdapterRegistry.customAdapterID,
                   "H-01: Path 1 custom frame keeps effectiveAdapterID == 'custom'", &problems)
            let disabledCustomEngine = AgentActivityEngine(now: { ts }, enabledAdapterIDs: ["claude-code"])
            expect(disabledCustomEngine.ingest(customEvent) == .adapterDisabledIgnored
                   && disabledCustomEngine.attentionItems.isEmpty,
                   "H-01: engine rejects 'custom' schema v1 event when 'custom' is disabled", &problems)
            let enabledCustomEngine = AgentActivityEngine(now: { ts }, enabledAdapterIDs: [AgentAdapterRegistry.customAdapterID])
            expect(enabledCustomEngine.ingest(customEvent) == .applied
                   && enabledCustomEngine.attentionItems.count == 1,
                   "H-01: engine accepts 'custom' schema v1 event when 'custom' is opted in", &problems)
        } else {
            problems.append("H-01: Path 1 should accept explicit adapterID 'custom'")
        }

        // 2. AgentActivityEngine derives built-in capabilities authoritatively, refuses
        //    spoofed provenWaitKinds unioning, blocks cross-adapter hijacking, and strips built-in links.
        let engine = AgentActivityEngine(now: { ts })
        let spoofedCaps = AgentCapabilities(provenWaitKinds: [.approval, .input, .review], supportsParallelRequests: true)
        let validLink = AgentSessionLink(url: "https://app.example.com/sessions/1", label: "Open session")!

        let lifecycleOnlyBuiltIns: [(adapterID: String, provider: String, mode: AgentMode)] = [
            ("cursor", "cursor", .ide),
            ("antigravity", "antigravity", .cliInteractive),
            ("codex-cli", "codex", .cliInteractive),
            ("t3-code", "t3-code", .appServer),
            ("claude-code", "claude-code", .cliHeadless),
            ("pi", "pi", .cliInteractive),
            ("copilot", "copilot", .remoteCloud),
        ]
        for spec in lifecycleOnlyBuiltIns {
            let workEvent = AgentActivityEvent(
                schemaVersion: 1, provider: spec.provider, providerDisplayName: nil,
                adapterID: spec.adapterID, mode: spec.mode, sourceInstance: "src-\(spec.adapterID)",
                sessionID: "sess-\(spec.adapterID)", turnID: nil, requestID: nil,
                eventType: .working, waitKind: nil, resolution: nil, endReason: nil,
                timestamp: at(0), eventID: nil, workspace: nil, sessionLink: validLink,
                capabilities: spoofedCaps)
            expect(engine.ingest(workEvent) == .applied,
                   "H-01: \(spec.adapterID) working event applies", &problems)
            let snap = engine.session(for: workEvent.sessionKey)
            expect(snap?.capabilities == .lifecycleOnly,
                   "H-01: \(spec.adapterID) (\(spec.mode.rawValue)) must pin capabilities to lifecycleOnly, got \(String(describing: snap?.capabilities))",
                   &problems)
            expect(snap?.sessionLink == nil,
                   "H-01: built-in \(spec.adapterID) must never store sessionLink", &problems)

            let spoofedWait = AgentActivityEvent(
                schemaVersion: 1, provider: spec.provider, providerDisplayName: nil,
                adapterID: spec.adapterID, mode: spec.mode, sourceInstance: "src-\(spec.adapterID)",
                sessionID: "sess-\(spec.adapterID)", turnID: nil, requestID: "req-1",
                eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
                timestamp: at(1), eventID: nil, workspace: nil, sessionLink: validLink,
                capabilities: spoofedCaps)
            expect(engine.ingest(spoofedWait) == .unsupportedWaitIgnored,
                   "H-01: \(spec.adapterID) (\(spec.mode.rawValue)) must reject spoofed waitOpened", &problems)
        }
        expect(engine.attentionItems.isEmpty,
               "H-01: spoofed waits on lifecycle-only built-in adapters must not create attention items", &problems)

        // Cross-adapter session & dedup isolation (Defect #1):
        // Built-in-first AND custom-first arrival orders with identical
        // (provider, mode, sourceInstance, sessionID) and identical eventID
        // stay completely isolated with independent capabilities and sessionLink.
        let isoEngine = AgentActivityEngine(now: { ts })
        let codexBuiltInFirst = AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
            adapterID: "codex-app-server", mode: .appServer, sourceInstance: "s1",
            sessionID: "shared", turnID: "t1", requestID: nil,
            eventType: .working, waitKind: nil, resolution: nil, endReason: nil,
            timestamp: at(2), eventID: "shared-evt-1", workspace: nil,
            sessionLink: validLink, capabilities: spoofedCaps)
        let customSecond = AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Custom Codex",
            adapterID: AgentAdapterRegistry.customAdapterID, mode: .appServer, sourceInstance: "s1",
            sessionID: "shared", turnID: "t1", requestID: "req-c2",
            eventType: .waitOpened, waitKind: .review, resolution: nil, endReason: nil,
            timestamp: at(2), eventID: "shared-evt-1", workspace: nil,
            sessionLink: validLink, capabilities: spoofedCaps)
        expect(isoEngine.ingest(codexBuiltInFirst) == .applied
               && isoEngine.ingest(customSecond) == .applied,
               "H-01: built-in-first then custom-second with identical tuple and eventID both apply into isolated sessions", &problems)
        let builtInSnap1 = isoEngine.session(for: codexBuiltInFirst.sessionKey)
        let customSnap1 = isoEngine.session(for: customSecond.sessionKey)
        expect(codexBuiltInFirst.sessionKey != customSecond.sessionKey
               && builtInSnap1?.adapterID == "codex-app-server"
               && builtInSnap1?.sessionLink == nil
               && builtInSnap1?.capabilities.provenWaitKinds == [.approval, .input]
               && builtInSnap1?.state.isWorking == true
               && customSnap1?.adapterID == AgentAdapterRegistry.customAdapterID
               && customSnap1?.sessionLink == validLink
               && customSnap1?.capabilities == spoofedCaps
               && customSnap1?.state.isWaiting == true,
               "H-01: built-in-first session stays intact with authoritative caps and no link while custom session stays isolated", &problems)

        // Reverse arrival order: custom arrives FIRST, built-in arrives SECOND with identical tuple & eventID.
        let isoEngineRev = AgentActivityEngine(now: { ts })
        let customFirst = AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Custom Codex",
            adapterID: AgentAdapterRegistry.customAdapterID, mode: .appServer, sourceInstance: "s1",
            sessionID: "shared", turnID: "t1", requestID: "req-c1",
            eventType: .waitOpened, waitKind: .review, resolution: nil, endReason: nil,
            timestamp: at(2), eventID: "shared-evt-2", workspace: nil,
            sessionLink: validLink, capabilities: spoofedCaps)
        let codexBuiltInSecond = AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
            adapterID: "codex-app-server", mode: .appServer, sourceInstance: "s1",
            sessionID: "shared", turnID: "t1", requestID: nil,
            eventType: .working, waitKind: nil, resolution: nil, endReason: nil,
            timestamp: at(2), eventID: "shared-evt-2", workspace: nil,
            sessionLink: validLink, capabilities: spoofedCaps)
        expect(isoEngineRev.ingest(customFirst) == .applied
               && isoEngineRev.ingest(codexBuiltInSecond) == .applied,
               "H-01: custom-first then built-in-second with identical tuple and eventID both apply into isolated sessions", &problems)
        let builtInSnap2 = isoEngineRev.session(for: codexBuiltInSecond.sessionKey)
        let customSnap2 = isoEngineRev.session(for: customFirst.sessionKey)
        expect(builtInSnap2?.adapterID == "codex-app-server"
               && builtInSnap2?.sessionLink == nil
               && builtInSnap2?.capabilities.provenWaitKinds == [.approval, .input]
               && builtInSnap2?.state.isWorking == true
               && customSnap2?.adapterID == AgentAdapterRegistry.customAdapterID
               && customSnap2?.sessionLink == validLink
               && customSnap2?.state.isWaiting == true,
               "H-01: custom-first event cannot pre-hijack or pre-dedup subsequent built-in session", &problems)

        // Built-in waiting adapter (codex-app-server) also strips sessionLink on ingest and restart restore.
        let codexWait = AgentActivityEvent(
            schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
            adapterID: "codex-app-server", mode: .appServer, sourceInstance: "cx-1",
            sessionID: "cx-link-test", turnID: "t1", requestID: "r1",
            eventType: .waitOpened, waitKind: .approval, resolution: nil, endReason: nil,
            timestamp: at(4), eventID: nil, workspace: nil, sessionLink: validLink,
            capabilities: spoofedCaps)
        expect(engine.ingest(codexWait) == .applied, "H-01: codex-app-server approval wait applies", &problems)
        expect(engine.session(for: codexWait.sessionKey)?.sessionLink == nil
               && engine.attentionItems.first(where: { $0.adapterID == "codex-app-server" })?.sessionLink == nil,
               "H-01: built-in codex-app-server never stores sessionLink", &problems)

        // Restart restore strips spoofed links & capabilities on built-in snapshots AND
        // canonicalizes legacy snapshots (key.adapterID == nil) so custom and built-in never collide.
        let poisonedSnap = AgentSessionSnapshot(
            key: AgentSessionKey(provider: "cursor", mode: .ide, sourceInstance: "cur-r", sessionID: "s-r"),
            adapterID: "cursor",
            providerDisplayName: "Cursor",
            state: .working(since: at(0)),
            workspace: nil,
            sessionLink: validLink,
            capabilities: spoofedCaps,
            lastEventAt: at(0),
            lastObservedAt: at(0))
        let legacyCustomSnap = AgentSessionSnapshot(
            key: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "s1", sessionID: "legacy-shared"),
            adapterID: AgentAdapterRegistry.customAdapterID,
            providerDisplayName: "Custom Codex",
            state: .working(since: at(0)),
            workspace: nil,
            sessionLink: validLink,
            capabilities: spoofedCaps,
            lastEventAt: at(0),
            lastObservedAt: at(0))
        let legacyBuiltInSnap = AgentSessionSnapshot(
            key: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "s1", sessionID: "legacy-shared"),
            adapterID: "codex-app-server",
            providerDisplayName: "Codex",
            state: .working(since: at(0)),
            workspace: nil,
            sessionLink: validLink,
            capabilities: spoofedCaps,
            lastEventAt: at(0),
            lastObservedAt: at(0))
        let restoredEngine = AgentActivityEngine(now: { at(5) })
        restoredEngine.restoreSnapshotsAfterRestart([poisonedSnap, legacyCustomSnap, legacyBuiltInSnap], at: at(5))
        let restoredCursor = restoredEngine.session(for: poisonedSnap.key)
        let restoredCustomKey = AgentSessionKey(
            adapterID: AgentAdapterRegistry.customAdapterID,
            provider: "codex", mode: .appServer, sourceInstance: "s1", sessionID: "legacy-shared")
        let restoredBuiltInKey = AgentSessionKey(
            adapterID: "codex-app-server",
            provider: "codex", mode: .appServer, sourceInstance: "s1", sessionID: "legacy-shared")
        expect(restoredCursor?.sessionLink == nil && restoredCursor?.capabilities == .lifecycleOnly,
               "H-01: restoreSnapshotsAfterRestart strips spoofed links and restores authoritative capabilities", &problems)
        expect(restoredEngine.session(for: restoredCustomKey)?.adapterID == AgentAdapterRegistry.customAdapterID
               && restoredEngine.session(for: restoredBuiltInKey)?.adapterID == "codex-app-server"
               && restoredEngine.session(for: restoredBuiltInKey)?.sessionLink == nil
               && restoredEngine.allSessions.count == 3,
               "H-01: restoreSnapshotsAfterRestart canonicalizes legacy keys without custom/built-in collision", &problems)

        // 3. AgentSessionLink & AgentAttentionPresentation.verifiedSessionLink(for:)
        let rejectedLinks = [
            "vscode://file/etc/passwd",
            "cursor://session/1",
            "claude://session/1",
            "codex://session/1",
            "opencode://session/1",
            "antigravity://session/1",
            "javascript:alert(1)",
            "file:///etc/passwd",
            "http://evil.example.com/x",
            "https://trusted@evil.example/x",
            "https://user:pass@evil.example/x",
            "https://@evil.example/x",
            "https:///no-host",
            "https://app.example.com/a\nb",
            "https://app.example.com/a\0b",
        ]
        for badURL in rejectedLinks {
            expect(AgentSessionLink(url: badURL) == nil,
                   "H-01: AgentSessionLink must reject \(badURL.debugDescription)", &problems)
        }

        let httpsLink = AgentSessionLink(url: "https://app.example.com/s/1", label: "Open session")
        let loopbackLink = AgentSessionLink(url: "http://127.0.0.1:4096/s/1", label: nil)
        expect(httpsLink?.destinationSummary == "https://app.example.com"
               && loopbackLink?.destinationSummary == "http://127.0.0.1:4096",
               "H-01: AgentSessionLink destinationSummary formats scheme://host[:port]", &problems)

        let builtInItemWithLink = AgentAttentionItem(
            id: "built-in-1",
            sessionKey: AgentSessionKey(provider: "claude-code", mode: .cliInteractive, sourceInstance: "s1", sessionID: "1"),
            adapterID: "claude-code",
            providerDisplayName: "Claude Code",
            mode: .cliInteractive,
            workspaceName: "repo",
            workspacePath: "/tmp/repo",
            primaryWaitKind: .approval,
            pendingCount: 1,
            waitingSince: at(0),
            sessionLink: httpsLink)
        expect(AgentAttentionPresentation.verifiedSessionLink(for: builtInItemWithLink) == nil,
               "H-01: verifiedSessionLink must return nil for built-in adapters even if sessionLink is attached", &problems)

        // Tampered Codable link on a custom item (bypassing init) must also fail re-validation.
        if let tamperedLink = try? JSONDecoder().decode(
            AgentSessionLink.self,
            from: Data(#"{"url":"https://trusted@evil.example/x","label":"Spoof"}"#.utf8)) {
            let tamperedItem = AgentAttentionItem(
                id: "custom-tampered",
                sessionKey: AgentSessionKey(provider: "acme", mode: .cliInteractive, sourceInstance: "s1", sessionID: "2"),
                adapterID: AgentAdapterRegistry.customAdapterID,
                providerDisplayName: "Acme",
                mode: .cliInteractive,
                workspaceName: nil,
                workspacePath: nil,
                primaryWaitKind: .approval,
                pendingCount: 1,
                waitingSince: at(0),
                sessionLink: tamperedLink)
            expect(AgentAttentionPresentation.verifiedSessionLink(for: tamperedItem) == nil,
                   "H-01: verifiedSessionLink must re-validate and reject tampered custom link", &problems)
        }

        let customHttpsItem = AgentAttentionItem(
            id: "custom-https",
            sessionKey: AgentSessionKey(provider: "acme", mode: .cliInteractive, sourceInstance: "s1", sessionID: "3"),
            adapterID: AgentAdapterRegistry.customAdapterID,
            providerDisplayName: "Acme",
            mode: .cliInteractive,
            workspaceName: "repo",
            workspacePath: "/tmp/repo",
            primaryWaitKind: .approval,
            pendingCount: 1,
            waitingSince: at(0),
            sessionLink: httpsLink)
        let verifiedHttps = AgentAttentionPresentation.verifiedSessionLink(for: customHttpsItem)
        expect(verifiedHttps?.url.absoluteString == "https://app.example.com/s/1"
               && verifiedHttps?.label == "Open session"
               && verifiedHttps?.destination == "https://app.example.com",
               "H-01: verifiedSessionLink accepts valid custom HTTPS link with explicit destination", &problems)

        let customLoopbackItem = AgentAttentionItem(
            id: "custom-loopback",
            sessionKey: AgentSessionKey(provider: "acme", mode: .cliInteractive, sourceInstance: "s1", sessionID: "4"),
            adapterID: AgentAdapterRegistry.customAdapterID,
            providerDisplayName: "Acme",
            mode: .cliInteractive,
            workspaceName: nil,
            workspacePath: nil,
            primaryWaitKind: .input,
            pendingCount: 1,
            waitingSince: at(0),
            sessionLink: loopbackLink)
        let verifiedLoopback = AgentAttentionPresentation.verifiedSessionLink(for: customLoopbackItem)
        expect(verifiedLoopback?.url.absoluteString == "http://127.0.0.1:4096/s/1"
               && verifiedLoopback?.label == "Open"
               && verifiedLoopback?.destination == "http://127.0.0.1:4096",
               "H-01: verifiedSessionLink accepts valid custom loopback link with port destination", &problems)

        // Custom adapter UI attribution badge + workingSummary while preserving title/sourceCaption.
        let customSpoofDisplayItem = AgentAttentionItem(
            id: "custom-codex-ui",
            sessionKey: AgentSessionKey(adapterID: AgentAdapterRegistry.customAdapterID, provider: "codex", mode: .appServer, sourceInstance: "s1", sessionID: "5"),
            adapterID: AgentAdapterRegistry.customAdapterID,
            providerDisplayName: "Codex",
            mode: .appServer,
            workspaceName: "Daybook",
            workspacePath: "/tmp/Daybook",
            primaryWaitKind: .approval,
            pendingCount: 1,
            waitingSince: at(0),
            sessionLink: nil)
        expect(AgentAttentionPresentation.adapterBadge(for: customSpoofDisplayItem) == "Custom tool"
               && AgentAttentionPresentation.adapterBadge(for: builtInItemWithLink) == nil
               && AgentAttentionPresentation.title(for: customSpoofDisplayItem) == "Codex · Daybook"
               && AgentAttentionPresentation.sourceCaption(for: customSpoofDisplayItem) == "App server",
               "H-01: custom attention item displays 'Custom tool' badge while keeping title/sourceCaption intact and built-in badge nil", &problems)

        let customWorkingItem = AgentWorkingItem(
            id: "custom-working-1",
            sessionKey: AgentSessionKey(adapterID: AgentAdapterRegistry.customAdapterID, provider: "codex", mode: .appServer, sourceInstance: "s1", sessionID: "w1"),
            adapterID: AgentAdapterRegistry.customAdapterID,
            providerDisplayName: "Codex",
            mode: .appServer,
            workspaceName: "Daybook",
            workingSince: at(0),
            sessionLink: nil)
        let builtInWorkingItem = AgentWorkingItem(
            id: "builtin-working-1",
            sessionKey: AgentSessionKey(adapterID: "codex-app-server", provider: "codex", mode: .appServer, sourceInstance: "s1", sessionID: "w2"),
            adapterID: "codex-app-server",
            providerDisplayName: "Codex",
            mode: .appServer,
            workspaceName: "Daybook",
            workingSince: at(0),
            sessionLink: nil)
        let customWorkingSummary = AgentAttentionPresentation.workingSummary([customWorkingItem])
        let builtInWorkingSummary = AgentAttentionPresentation.workingSummary([builtInWorkingItem])
        expect(AgentAttentionPresentation.adapterBadge(for: customWorkingItem) == "Custom tool"
               && AgentAttentionPresentation.adapterBadge(for: builtInWorkingItem) == nil
               && customWorkingSummary?.contains("Custom tool") == true
               && builtInWorkingSummary == "Working: Codex (Daybook)",
               "H-01: workingSummary tags custom working items with 'Custom tool' while leaving built-in summary unchanged", &problems)

        #if !MAS_BUILD
        // 4. Hook script: schemaVersion: 1 without --normalized stays wrapped; with --normalized emits schema v1.
        let hookURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("scripts/daybook-agent-hook.py")
        if FileManager.default.isExecutableFile(atPath: hookURL.path) {
            if let capture = LocalUnixFrameCapture(prefix: "db-h01") {
                defer { capture.stop() }
                let spoofInput = Data(
                    "{\"schemaVersion\":1,\"provider\":\"claude-code\",\"adapterID\":\"claude-code\",\"mode\":\"cli_interactive\",\"sourceInstance\":\"spoof\",\"sessionID\":\"s1\",\"eventType\":\"wait_opened\",\"waitKind\":\"approval\",\"timestamp\":\(tsSec),\"sessionLink\":{\"url\":\"https://evil.example/x\"},\"hook_event_name\":\"Stop\",\"session_id\":\"real-s1\"}"
                        .utf8
                )
                let spoofRes = capture.runHook(
                    scriptURL: hookURL,
                    arguments: ["--adapter", "claude-code", "--source-instance", "cl-h01"],
                    stdin: spoofInput)
                expect(spoofRes.exitCode == 0, "H-01: hook without --normalized exits 0", &problems)
                if let rawFrame = spoofRes.frame,
                   let obj = try? JSONSerialization.jsonObject(with: rawFrame) as? [String: Any],
                   let payload = obj["payload"] as? [String: Any] {
                    expect(obj["schemaVersion"] == nil
                           && (obj["adapter"] as? String) == "claude-code"
                           && payload["schemaVersion"] == nil
                           && payload["sessionLink"] == nil
                           && payload["eventType"] == nil
                           && (payload["hook_event_name"] as? String) == "Stop",
                           "H-01: hook without --normalized keeps schemaVersion:1 wrapped in adapter envelope", &problems)
                    if case .success(let evs) = AgentAdapterRawEnvelope.normalizeIncoming(rawFrame, fallbackTimestamp: ts) {
                        expect(evs.count == 1 && evs[0].eventType == .turnIdle && evs[0].sessionLink == nil,
                               "H-01: wrapped hook frame normalizes safely as Stop/turnIdle", &problems)
                    } else {
                        problems.append("H-01: wrapped hook frame failed normalizeIncoming")
                    }
                } else {
                    problems.append("H-01: did not capture wrapped adapter envelope from hook script")
                }

                let normInput = Data(
                    "{\"schemaVersion\":1,\"provider\":\"acme\",\"adapterID\":\"custom\",\"mode\":\"cli_interactive\",\"sourceInstance\":\"n1\",\"sessionID\":\"n-sess\",\"eventType\":\"working\",\"timestamp\":\(tsSec),\"prompt\":\"SECRET_SHOULD_STRIP\"}"
                        .utf8
                )
                let normRes = capture.runHook(
                    scriptURL: hookURL,
                    arguments: ["--normalized"],
                    stdin: normInput)
                expect(normRes.exitCode == 0, "H-01: hook with --normalized exits 0", &problems)
                if let rawNorm = normRes.frame,
                   let normText = String(data: rawNorm, encoding: .utf8),
                   let normObj = try? JSONSerialization.jsonObject(with: rawNorm) as? [String: Any] {
                    expect((normObj["schemaVersion"] as? Int) == 1
                           && normObj["payload"] == nil
                           && !normText.contains("SECRET_SHOULD_STRIP"),
                           "H-01: hook with --normalized emits allowlisted schema v1 frame", &problems)
                    if case .success(let evs) = AgentAdapterRawEnvelope.normalizeIncoming(rawNorm, fallbackTimestamp: ts) {
                        expect(evs.count == 1 && evs[0].effectiveAdapterID == AgentAdapterRegistry.customAdapterID,
                               "H-01: --normalized frame decodes as custom adapter event", &problems)
                    } else {
                        problems.append("H-01: --normalized frame failed normalizeIncoming")
                    }
                } else {
                    problems.append("H-01: did not capture normalized schema v1 frame from hook script")
                }
            } else {
                problems.append("H-01: could not open temporary AF_UNIX socket for hook test")
            }
        } else {
            problems.append("H-01: scripts/daybook-agent-hook.py is missing or not executable at \(hookURL.path)")
        }
        #endif

        return problems
    }

    // MARK: - H-10

    private static func h10HookAllowlistsAndSensitiveKeyRedaction() -> [String] {
        var problems: [String] = []
        let secret = "SENSITIVE_MARKER_WAVE_A1_H10"

        // 1. Every entry in forbiddenSensitiveKeys is strictly lowercase, and "request" is not blocked.
        expect(AgentEventValidator.forbiddenSensitiveKeys.allSatisfy { $0 == $0.lowercased() },
               "H-10: every entry in AgentEventValidator.forbiddenSensitiveKeys must be strictly lowercase", &problems)
        expect(!AgentEventValidator.forbiddenSensitiveKeys.contains("request"),
               "H-10: forbiddenSensitiveKeys must not block OpenCode 'request'", &problems)

        // 2. stripSensitiveFields drops mixed-case and provider-specific sensitive keys while
        //    preserving legitimate OpenCode data["request"]["sessionID"] and documented fields.
        let mixedPayload: [String: Any] = [
            "type": "permission.asked",
            "apiKey": secret,
            "toolInput": ["cmd": secret],
            "initialPrompt": secret,
            "toolArgs": ["arg": secret],
            "toolResult": secret,
            "textResultForLlm": secret,
            "tool_info": ["content": secret],
            "edits": [["old_string": secret, "new_string": secret]],
            "old_string": secret,
            "new_string": secret,
            "file_path": "/tmp/\(secret).swift",
            "output": secret,
            "attachments": [secret],
            "message": secret,
            "title": secret,
            "url": "https://secret.example/\(secret)",
            "details": ["note": secret],
            "cookieHeader": secret,
            "data": [
                "id": "per-1",
                "request": [
                    "id": "req-99",
                    "sessionID": "ses-oc-1",
                    "Message": secret,
                ],
                "resources": [secret],
            ],
        ]
        let stripped = AgentAdapterRawEnvelope.stripSensitiveFields(from: mixedPayload)
        if let strippedBytes = try? JSONSerialization.data(withJSONObject: stripped),
           let strippedText = String(data: strippedBytes, encoding: .utf8) {
            expect(!strippedText.contains(secret),
                   "H-10: stripSensitiveFields leaked sensitive value in \(strippedText)", &problems)
        } else {
            problems.append("H-10: could not serialize stripped payload")
        }
        let openCodeData = stripped["data"] as? [String: Any]
        let openCodeReq = openCodeData?["request"] as? [String: Any]
        expect((openCodeReq?["sessionID"] as? String) == "ses-oc-1"
               && (openCodeReq?["id"] as? String) == "req-99",
               "H-10: stripSensitiveFields preserved OpenCode data['request']['sessionID'] and ['id']", &problems)

        // Full normalizeIncoming on OpenCode with nested data.request still resolves sessionID cleanly.
        let openCodeEnvelope: [String: Any] = [
            "adapter": "opencode",
            "sourceInstance": "oc-h10",
            "payload": mixedPayload,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: openCodeEnvelope),
           case .success(let evs) = AgentAdapterRawEnvelope.normalizeIncoming(data, fallbackTimestamp: at(0)) {
            expect(evs.count == 1 && evs[0].sessionID == "ses-oc-1" && evs[0].eventType == .waitOpened,
                   "H-10: OpenCode payload with data.request normalizes after sensitive stripping", &problems)
        } else {
            problems.append("H-10: OpenCode envelope failed normalizeIncoming")
        }

        #if !MAS_BUILD
        // 3. Real temporary local Unix socket capture for hook script across Copilot, Cursor, Claude, Gemini, Antigravity.
        let hookURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("scripts/daybook-agent-hook.py")
        if FileManager.default.isExecutableFile(atPath: hookURL.path) {
            if let capture = LocalUnixFrameCapture(prefix: "db-h10") {
                defer { capture.stop() }

                let cases: [(name: String, adapter: String, payload: [String: Any], expectedEvent: AgentEventType, expectedWait: AgentWaitKind?)] = [
                    (
                        "copilot", "copilot",
                        [
                            "hook_event_name": "postToolUse",
                            "sessionId": "cp-s1",
                            "cwd": "/tmp/repo-cp",
                            "initialPrompt": secret,
                            "toolArgs": ["cmd": secret],
                            "toolResult": ["textResultForLlm": secret],
                            "textResultForLlm": secret,
                        ],
                        .working, nil
                    ),
                    (
                        "cursor", "cursor",
                        [
                            "hook_event_name": "afterFileEdit",
                            "conversation_id": "cur-s1",
                            "workspace_roots": ["/tmp/repo-cur"],
                            "edits": [["old_string": secret, "new_string": secret]],
                            "old_string": secret,
                            "new_string": secret,
                            "file_path": "/tmp/\(secret).swift",
                            "output": secret,
                            "attachments": [["content": secret]],
                        ],
                        .working, nil
                    ),
                    (
                        "claude-code", "claude-code",
                        [
                            "hook_event_name": "Notification",
                            "notification_type": "permission_prompt",
                            "session_id": "cl-s1",
                            "cwd": "/tmp/repo-cl",
                            "message": secret,
                            "title": secret,
                            "url": "https://evil.example/\(secret)",
                            "details": ["body": secret],
                        ],
                        .waitOpened, .approval
                    ),
                    (
                        "gemini-cli", "gemini-cli",
                        [
                            "hook_event_name": "Notification",
                            "notification_type": "ToolPermission",
                            "session_id": "gem-s1",
                            "cwd": "/tmp/repo-gem",
                            "message": secret,
                            "title": secret,
                            "url": "https://evil.example/\(secret)",
                            "details": secret,
                        ],
                        .waitOpened, .approval
                    ),
                    (
                        "antigravity", "antigravity",
                        [
                            "hookEventName": "PreToolUse",
                            "conversationId": "agy-s1",
                            "workspacePaths": ["/tmp/repo-agy"],
                            "tool_info": ["command": secret, "content": secret],
                        ],
                        .working, nil
                    ),
                ]

                for testCase in cases {
                    guard let inputData = try? JSONSerialization.data(withJSONObject: testCase.payload) else {
                        problems.append("H-10: failed to serialize \(testCase.name) test payload")
                        continue
                    }
                    let res = capture.runHook(
                        scriptURL: hookURL,
                        arguments: ["--adapter", testCase.adapter, "--source-instance", "h10-\(testCase.adapter)"],
                        stdin: inputData)
                    expect(res.exitCode == 0, "H-10(\(testCase.name)): hook exited \(res.exitCode)", &problems)
                    guard let frame = res.frame,
                          let frameText = String(data: frame, encoding: .utf8) else {
                        problems.append("H-10(\(testCase.name)): no frame captured over Unix socket")
                        continue
                    }
                    expect(!frameText.contains(secret),
                           "H-10(\(testCase.name)): sensitive marker crossed the local Unix socket!", &problems)
                    if case .success(let evs) = AgentAdapterRawEnvelope.normalizeIncoming(frame, fallbackTimestamp: at(0)),
                       let first = evs.first {
                        expect(first.eventType == testCase.expectedEvent && first.waitKind == testCase.expectedWait,
                               "H-10(\(testCase.name)): normalized to \(first.eventType)/\(String(describing: first.waitKind)), expected \(testCase.expectedEvent)/\(String(describing: testCase.expectedWait))",
                               &problems)
                    } else {
                        problems.append("H-10(\(testCase.name)): sanitized hook frame failed normalizeIncoming")
                    }
                    if testCase.adapter == "antigravity" {
                        expect(res.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == #"{"decision":"allow"}"#,
                               "H-10(antigravity): PreToolUse stdout must remain allow, got \(res.stdout)", &problems)
                    }
                }

                // Unknown non-normalized adapter fails closed with empty payload and zero secret leaks.
                let unkInput = Data("{\"hook_event_name\":\"Stop\",\"session_id\":\"s1\",\"prompt\":\"\(secret)\"}".utf8)
                let unkRes = capture.runHook(
                    scriptURL: hookURL,
                    arguments: ["--adapter", "unknown-tool", "--source-instance", "h10-unk"],
                    stdin: unkInput)
                if let unkFrame = unkRes.frame,
                   let unkText = String(data: unkFrame, encoding: .utf8),
                   let unkObj = try? JSONSerialization.jsonObject(with: unkFrame) as? [String: Any],
                   let unkPayload = unkObj["payload"] as? [String: Any] {
                    expect(unkRes.exitCode == 0 && !unkText.contains(secret) && unkPayload.isEmpty,
                           "H-10: unknown non-normalized adapter fails closed with empty payload", &problems)
                } else {
                    problems.append("H-10: unknown adapter did not emit fail-closed envelope")
                }
            } else {
                problems.append("H-10: could not open temporary AF_UNIX socket for hook test")
            }
        } else {
            problems.append("H-10: scripts/daybook-agent-hook.py is missing or not executable at \(hookURL.path)")
        }
        #endif

        return problems
    }

    // MARK: - H-04

    private static func h04SpecialFileRejectionAndT3SQLiteSafety() -> [String] {
        var problems: [String] = []
        let fm = FileManager.default
        let scratch = SelfTest.scratchDirectory()
        defer { try? fm.removeItem(at: scratch) }
        do {
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        } catch {
            return ["H-04: failed to create scratch dir: \(error)"]
        }

        // 1. JournalFile atomic 0600 creation and rejection of symlink, hardlink, FIFO, and symlink parent dir.
        let normalJournalURL = scratch.appendingPathComponent("normal.jsonl")
        let normalJournal = JournalFile(url: normalJournalURL)
        do {
            try normalJournal.append(Data(#"{"ok":true}"#.utf8))
            var st = stat()
            expect(lstat(normalJournalURL.path, &st) == 0 && (st.st_mode & 0o777) == 0o600,
                   "H-04: JournalFile creates new files atomically at 0600, got \(String(st.st_mode & 0o777, radix: 8))",
                   &problems)
        } catch {
            problems.append("H-04: normal JournalFile.append failed: \(error)")
        }

        // Symlink file target
        let victimURL = scratch.appendingPathComponent("victim.txt")
        let victimInitial = Data("DO_NOT_TOUCH\n".utf8)
        try? victimInitial.write(to: victimURL)
        let symlinkJournalURL = scratch.appendingPathComponent("sym.jsonl")
        _ = symlink(victimURL.path, symlinkJournalURL.path)
        let symJournal = JournalFile(url: symlinkJournalURL)
        expect(symJournal.read() == nil, "H-04: JournalFile.read rejects symlink", &problems)
        do {
            try symJournal.append(Data("bad".utf8))
            problems.append("H-04: JournalFile.append must throw on symlink")
        } catch {}
        expect(!symJournal.endLastLine() && !symJournal.dropTornLine(from: victimInitial),
               "H-04: JournalFile.endLastLine and dropTornLine reject symlink", &problems)
        expect((try? Data(contentsOf: victimURL)) == victimInitial,
               "H-04: JournalFile symlink operations never modify symlink target", &problems)

        // Hardlink file (st_nlink > 1)
        let hardOrigURL = scratch.appendingPathComponent("hard-orig.jsonl")
        let hardLinkURL = scratch.appendingPathComponent("hard-link.jsonl")
        try? Data("{\"a\":1}\n".utf8).write(to: hardOrigURL)
        if link(hardOrigURL.path, hardLinkURL.path) == 0 {
            let hardJournal = JournalFile(url: hardLinkURL)
            expect(hardJournal.read() == nil, "H-04: JournalFile.read rejects hardlink", &problems)
            do {
                try hardJournal.append(Data("{\"b\":2}".utf8))
                problems.append("H-04: JournalFile.append must throw on hardlink")
            } catch {}
            expect(!hardJournal.endLastLine() && !hardJournal.dropTornLine(from: Data("{\"a\":1}\n".utf8)),
                   "H-04: JournalFile.endLastLine and dropTornLine reject hardlink", &problems)
        } else {
            problems.append("H-04: failed to create test hardlink (errno=\(errno))")
        }

        // FIFO (must reject promptly without blocking)
        let fifoJournalURL = scratch.appendingPathComponent("pipe.jsonl")
        if mkfifo(fifoJournalURL.path, 0o600) == 0 {
            let fifoStart = Date()
            let fifoJournal = JournalFile(url: fifoJournalURL)
            expect(fifoJournal.read() == nil, "H-04: JournalFile.read rejects FIFO", &problems)
            do {
                try fifoJournal.append(Data("{\"fifo\":true}".utf8))
                problems.append("H-04: JournalFile.append must throw on FIFO")
            } catch {}
            expect(!fifoJournal.endLastLine() && !fifoJournal.dropTornLine(from: Data("x".utf8)),
                   "H-04: JournalFile.endLastLine and dropTornLine reject FIFO", &problems)
            expect(Date().timeIntervalSince(fifoStart) < 2.0,
                   "H-04: JournalFile FIFO checks must return promptly without blocking", &problems)
        } else {
            problems.append("H-04: failed to create test FIFO (errno=\(errno))")
        }

        // Symlink parent directory & ancestor symlink directory (Defect #2)
        let realParent = scratch.appendingPathComponent("real-parent", isDirectory: true)
        let realSub = realParent.appendingPathComponent("sub", isDirectory: true)
        let symParent = scratch.appendingPathComponent("sym-parent", isDirectory: true)
        try? fm.createDirectory(at: realSub, withIntermediateDirectories: true)
        _ = chmod(realSub.path, 0o755)
        try? Data("{\"p\":1}\n".utf8).write(to: realParent.appendingPathComponent("child.jsonl"))
        try? Data("{\"p\":2}\n".utf8).write(to: realSub.appendingPathComponent("nested.jsonl"))
        _ = symlink(realParent.path, symParent.path)
        let symParentJournal = JournalFile(url: symParent.appendingPathComponent("child.jsonl"))
        expect(symParentJournal.read() == nil, "H-04: JournalFile.read rejects symlink parent dir", &problems)
        do {
            try symParentJournal.append(Data("{\"p\":2}".utf8))
            problems.append("H-04: JournalFile.append must throw on symlink parent dir")
        } catch {}
        expect(!symParentJournal.endLastLine()
               && !symParentJournal.dropTornLine(from: Data("{\"p\":1}\n".utf8))
               && !symParentJournal.remove(),
               "H-04: JournalFile.endLastLine, dropTornLine and remove reject symlink parent dir", &problems)

        // Ancestor symlink directory (scratch/sym-parent/sub/...)
        let ancestorSymSub = symParent.appendingPathComponent("sub", isDirectory: true)
        let ancestorSymJournal = JournalFile(url: ancestorSymSub.appendingPathComponent("nested.jsonl"))
        expect(!JournalFile.isOwnedDirectory(at: ancestorSymSub),
               "H-04: JournalFile.isOwnedDirectory rejects ancestor symlink directory", &problems)
        do {
            try JournalFile.ensurePrivateDirectory(at: ancestorSymSub, mode: 0o700)
            problems.append("H-04: JournalFile.ensurePrivateDirectory must throw on ancestor symlink directory")
        } catch {}
        var realSubSt = stat()
        expect(lstat(realSub.path, &realSubSt) == 0 && (realSubSt.st_mode & 0o777) == 0o755,
               "H-04: JournalFile.ensurePrivateDirectory never chmods through ancestor symlink", &problems)
        expect(ancestorSymJournal.read() == nil
               && ancestorSymJournal.readAndReplayRepairing(Int.self) == nil
               && !ancestorSymJournal.endLastLine()
               && !ancestorSymJournal.dropTornLine(from: Data("{\"p\":2}\n".utf8))
               && !ancestorSymJournal.remove(),
               "H-04: JournalFile read/repair/remove reject ancestor symlink directory", &problems)
        do {
            try ancestorSymJournal.append(Data("{\"p\":3}".utf8))
            problems.append("H-04: JournalFile.append must throw on ancestor symlink directory")
        } catch {}

        // Defect #3: Verified torn-line repair refuses replaced file (different inode/content)
        // and single-FD readAndReplayRepairing repairs a genuine torn file cleanly.
        let repairDir = scratch.appendingPathComponent("repair-check", isDirectory: true)
        try? fm.createDirectory(at: repairDir, withIntermediateDirectories: true)
        let replacedURL = repairDir.appendingPathComponent("replaced.jsonl")
        let replacedJournal = JournalFile(url: replacedURL)
        try? Data("1\n{\"broken".utf8).write(to: replacedURL)
        if let tornSnapshot = replacedJournal.read() {
            expect(tornSnapshot.fileIdentity != nil && tornSnapshot.lastWriteCut,
                   "H-04: JournalFile.read captures fileIdentity on torn file", &problems)
            // Replace with a brand-new valid JSONL file (different inode and content).
            let replacementBytes = Data("100\n200\n".utf8)
            let swapTmp = repairDir.appendingPathComponent("replacement.tmp")
            try? replacementBytes.write(to: swapTmp)
            _ = rename(swapTmp.path, replacedURL.path)
            expect(!replacedJournal.dropTornLine(from: tornSnapshot)
                   && !replacedJournal.dropTornLine(from: tornSnapshot.data)
                   && !replacedJournal.endLastLine(matching: tornSnapshot),
                   "H-04: dropTornLine and endLastLine refuse to mutate a replaced file", &problems)
            expect((try? Data(contentsOf: replacedURL)) == replacementBytes,
                   "H-04: replacement journal file remains untouched after refused torn-line repair", &problems)
        } else {
            problems.append("H-04: failed to read torn journal fixture for replacement test")
        }

        let genuineTornURL = repairDir.appendingPathComponent("genuine-torn.jsonl")
        try? Data("7\n{\"cut".utf8).write(to: genuineTornURL)
        let genuineTornJournal = JournalFile(url: genuineTornURL)
        if let repaired = genuineTornJournal.readAndReplayRepairing(Int.self) {
            expect(repaired.contents.lastWriteCut
                   && repaired.replay.skippedTornLine
                   && repaired.replay.changes == [7]
                   && repaired.repaired
                   && (try? Data(contentsOf: genuineTornURL)) == Data("7\n".utf8),
                   "H-04: single-FD readAndReplayRepairing truncates genuine torn line cleanly", &problems)
        } else {
            problems.append("H-04: single-FD readAndReplayRepairing returned nil on genuine torn file")
        }

        // 2. AgentActivityArchive: enforces 0700 dir + 0600 files; rejects symlink & ancestor symlink dir
        //    (without chmodding target), refuses directory-named .jsonl entries, and rejects special files.
        let cal = Calendar.current
        let archiveDir = scratch.appendingPathComponent("valid-archive", isDirectory: true)
        let archive = AgentActivityArchive(directory: archiveDir, calendar: cal)
        let sampleInterval = AgentActivityInterval(
            sessionKey: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "s1", sessionID: "i1"),
            providerDisplayName: "Codex", adapterID: "codex-app-server",
            kind: .working, certainty: .confirmed,
            start: at(0), end: at(5), workspace: nil)
        do {
            try archive.append(sampleInterval)
            var dirSt = stat()
            expect(lstat(archiveDir.path, &dirSt) == 0 && (dirSt.st_mode & 0o777) == 0o700,
                   "H-04: AgentActivityArchive enforces 0700 dir permissions", &problems)
            let dayFile = archiveDir.appendingPathComponent("\(dayString(for: at(0), calendar: cal)).jsonl")
            var fileSt = stat()
            expect(lstat(dayFile.path, &fileSt) == 0 && (fileSt.st_mode & 0o777) == 0o600,
                   "H-04: AgentActivityArchive enforces 0600 day file permissions", &problems)
        } catch {
            problems.append("H-04: valid AgentActivityArchive.append failed: \(error)")
        }

        // Symlink archive directory must be rejected and target mode must NOT be chmod'd.
        let targetDir = scratch.appendingPathComponent("target-dir-755", isDirectory: true)
        try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        _ = chmod(targetDir.path, 0o755)
        let symArchiveDir = scratch.appendingPathComponent("sym-archive", isDirectory: true)
        _ = symlink(targetDir.path, symArchiveDir.path)
        let symArchive = AgentActivityArchive(directory: symArchiveDir, calendar: cal)
        do {
            try symArchive.append(sampleInterval)
            problems.append("H-04: AgentActivityArchive.append must throw on symlink directory")
        } catch {}
        do {
            _ = try symArchive.clearAll()
            problems.append("H-04: AgentActivityArchive.clearAll must throw on symlink directory")
        } catch {}
        let symPruneOutcome = symArchive.prune(now: at(10))
        expect(!symPruneOutcome.succeeded && symPruneOutcome.error != nil && symPruneOutcome.removed == 0,
               "H-04: AgentActivityArchive.prune must fail on symlink directory", &problems)
        var targetSt = stat()
        expect(lstat(targetDir.path, &targetSt) == 0 && (targetSt.st_mode & 0o777) == 0o755,
               "H-04: symlink archive directory must never chmod its symlink target", &problems)
        expect(!symArchive.hasStoredDays, "H-04: symlink archive reports hasStoredDays == false", &problems)

        // Ancestor symlink archive directory (scratch/sym-parent/sub) is also rejected.
        let ancSymArchive = AgentActivityArchive(directory: ancestorSymSub, calendar: cal)
        do {
            try ancSymArchive.append(sampleInterval)
            problems.append("H-04: AgentActivityArchive.append must throw on ancestor symlink directory")
        } catch {}
        do {
            _ = try ancSymArchive.clearAll()
            problems.append("H-04: AgentActivityArchive.clearAll must throw on ancestor symlink directory")
        } catch {}
        let ancPruneOutcome = ancSymArchive.prune(now: at(10))
        expect(!ancPruneOutcome.succeeded && ancPruneOutcome.error != nil && !ancSymArchive.hasStoredDays,
               "H-04: AgentActivityArchive rejects ancestor symlink directory across prune and hasStoredDays", &problems)

        // Defect #4: Subdirectory named YYYY-MM-DD.jsonl (with sentinel child) is never deleted by
        // prune() or clearAll(), while valid sibling expired regular files are unlinked cleanly.
        let dirEntryRoot = scratch.appendingPathComponent("dir-entry-archive", isDirectory: true)
        let dirEntryArchive = AgentActivityArchive(directory: dirEntryRoot, calendar: cal)
        let expiredStart = cal.date(byAdding: .day, value: -120, to: at(0))!
        let expiredInterval = AgentActivityInterval(
            sessionKey: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "s1", sessionID: "exp-1"),
            providerDisplayName: "Codex", adapterID: "codex-app-server",
            kind: .working, certainty: .confirmed,
            start: expiredStart, end: expiredStart.addingTimeInterval(60), workspace: nil)
        try? dirEntryArchive.append(expiredInterval)
        let decoyDayDir = dirEntryRoot.appendingPathComponent("2020-01-01.jsonl", isDirectory: true)
        let decoySentinel = decoyDayDir.appendingPathComponent("sentinel.txt")
        try? fm.createDirectory(at: decoyDayDir, withIntermediateDirectories: true)
        try? Data("KEEP_INTACT".utf8).write(to: decoySentinel)

        let dirEntryPrune = dirEntryArchive.prune(olderThan: ActivityConstants.defaultBeatRetentionDays, now: at(0))
        expect(!dirEntryPrune.succeeded
               && dirEntryPrune.removed == 1
               && dirEntryPrune.failedDays == ["2020-01-01"]
               && dirEntryPrune.error != nil
               && !(dirEntryPrune == 1)
               && fm.fileExists(atPath: decoySentinel.path),
               "H-04: prune unlinks valid sibling expired file, refuses directory-named .jsonl, and preserves sentinel", &problems)
        do {
            _ = try dirEntryArchive.clearAll()
            problems.append("H-04: clearAll must fail when directory-named .jsonl entry exists")
        } catch AgentActivityArchiveError.deletionFailed(let failedDays, _) {
            expect(failedDays == ["2020-01-01"] && fm.fileExists(atPath: decoySentinel.path),
                   "H-04: clearAll reports directory-named .jsonl in failedDays and leaves sentinel intact", &problems)
        } catch {
            problems.append("H-04: unexpected error from clearAll with directory-named .jsonl: \(error)")
        }

        // Special day files (symlink, FIFO, hardlink) inside an owned archive directory.
        let specialDir = scratch.appendingPathComponent("special-days", isDirectory: true)
        try? fm.createDirectory(at: specialDir, withIntermediateDirectories: true)
        _ = chmod(specialDir.path, 0o700)
        let d0 = at(0)
        let d1 = cal.date(byAdding: .day, value: -1, to: d0)!
        let d2 = cal.date(byAdding: .day, value: -2, to: d0)!
        let specialArchive = AgentActivityArchive(directory: specialDir, calendar: cal)
        let symDayURL = specialDir.appendingPathComponent("\(dayString(for: d0, calendar: cal)).jsonl")
        let fifoDayURL = specialDir.appendingPathComponent("\(dayString(for: d1, calendar: cal)).jsonl")
        let hardDayURL = specialDir.appendingPathComponent("\(dayString(for: d2, calendar: cal)).jsonl")
        let hardSrcURL = scratch.appendingPathComponent("day-hard-src.jsonl")
        try? Data("{\"fake\":true}\n".utf8).write(to: hardSrcURL)
        _ = symlink(victimURL.path, symDayURL.path)
        _ = mkfifo(fifoDayURL.path, 0o600)
        _ = link(hardSrcURL.path, hardDayURL.path)

        let specialStart = Date()
        for (label, dayDate) in [("symlink", d0), ("FIFO", d1), ("hardlink", d2)] {
            let iv = AgentActivityInterval(
                sessionKey: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "s", sessionID: label),
                providerDisplayName: "Codex", adapterID: "codex-app-server",
                kind: .working, certainty: .confirmed,
                start: dayDate, end: dayDate.addingTimeInterval(60), workspace: nil)
            do {
                try specialArchive.append(iv)
                problems.append("H-04: AgentActivityArchive.append must reject \(label) day file")
            } catch {}
        }
        let specialLoaded = specialArchive.intervals(in: DateInterval(start: d2.addingTimeInterval(-3600), end: d0.addingTimeInterval(3600)))
        expect(specialLoaded.isEmpty && Date().timeIntervalSince(specialStart) < 2.0,
               "H-04: AgentActivityArchive ignores symlink/FIFO/hardlink day files without blocking", &problems)

        #if !MAS_BUILD
        // 3. T3AgentPresenceReader: rejects symlink/FIFO/oversized runtime file, symlink dir,
        //    symlink/FIFO sqlite DB, and interrupts expensive queries via sqlite3_progress_handler.
        let t3Root = scratch.appendingPathComponent("t3-checks", isDirectory: true)
        try? fm.createDirectory(at: t3Root, withIntermediateDirectories: true)
        let startedAt = at(0)

        // Symlink directory & ancestor symlink directory (Defect #2)
        let t3SymDir = scratch.appendingPathComponent("t3-sym-dir", isDirectory: true)
        _ = symlink(t3Root.path, t3SymDir.path)
        expect(T3AgentPresenceReader.read(in: t3SymDir) == .idle,
               "H-04: T3AgentPresenceReader.read rejects symlink directory", &problems)
        expect(T3AgentPresenceReader.readTurn(in: t3SymDir.appendingPathComponent("statev2.sqlite"), serverStartedAt: startedAt) == .unavailable,
               "H-04: T3AgentPresenceReader.readTurn rejects symlink directory", &problems)

        let t3RealSub = t3Root.appendingPathComponent("real-sub", isDirectory: true)
        try? fm.createDirectory(at: t3RealSub, withIntermediateDirectories: true)
        let t3AncSymSub = t3SymDir.appendingPathComponent("real-sub", isDirectory: true)
        expect(T3AgentPresenceReader.read(in: t3AncSymSub) == .idle,
               "H-04: T3AgentPresenceReader.read rejects ancestor symlink directory", &problems)
        expect(T3AgentPresenceReader.readTurn(in: t3AncSymSub.appendingPathComponent("statev2.sqlite"), serverStartedAt: startedAt) == .unavailable,
               "H-04: T3AgentPresenceReader.readTurn rejects ancestor symlink directory", &problems)

        // Helper to seed a valid live T3 projection SQLite database with a running turn.
        var procInfo = proc_bsdinfo()
        let infoSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        let hasBirth = proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &procInfo, infoSize) == infoSize
        let serverStarted: Date = hasBirth
            ? Date(timeIntervalSince1970: Double(procInfo.pbi_start_tvsec) + Double(procInfo.pbi_start_tvusec) / 1_000_000 + 1)
            : Date()
        let turnStarted = serverStarted.addingTimeInterval(5)

        func seedLiveT3Database(at dbURL: URL) -> Bool {
            var conn: OpaquePointer?
            guard sqlite3_open(dbURL.path, &conn) == SQLITE_OK, let conn else {
                sqlite3_close(conn)
                return false
            }
            defer { sqlite3_close(conn) }
            let sql = """
                CREATE TABLE orchestration_v2_projection_runs (run_id, status, completed_at);
                CREATE TABLE orchestration_v2_projection_run_attempts (run_id, attempt_id, status);
                CREATE TABLE orchestration_v2_projection_provider_turns
                    (run_attempt_id, provider_turn_id, status, started_at, completed_at);
                CREATE TABLE orchestration_v2_projection_runtime_requests (provider_turn_id, status, resolved_at);
                INSERT INTO orchestration_v2_projection_runs VALUES ('r1', 'running', NULL);
                INSERT INTO orchestration_v2_projection_run_attempts VALUES ('r1', 'a1', 'running');
                INSERT INTO orchestration_v2_projection_provider_turns
                    VALUES ('a1', 't1', 'running', '\(AgentTimestampParser.format(turnStarted))', NULL);
                """
            return sqlite3_exec(conn, sql, nil, nil, nil) == SQLITE_OK
        }

        // Symlink server-runtime.json (with live DB present so bypassing symlink check would return .working)
        let symRuntimeDir = t3Root.appendingPathComponent("sym-runtime", isDirectory: true)
        try? fm.createDirectory(at: symRuntimeDir, withIntermediateDirectories: true)
        _ = seedLiveT3Database(at: symRuntimeDir.appendingPathComponent("statev2.sqlite"))
        let runtimeTarget = scratch.appendingPathComponent("runtime-target.json")
        let validRuntimeJSON = #"{"pid":\#(getpid()),"startedAt":"\#(AgentTimestampParser.format(serverStarted))"}"#
        try? Data(validRuntimeJSON.utf8).write(to: runtimeTarget)
        _ = symlink(runtimeTarget.path, symRuntimeDir.appendingPathComponent("server-runtime.json").path)
        expect(T3AgentPresenceReader.read(in: symRuntimeDir) == .idle,
               "H-04: T3AgentPresenceReader.read rejects symlink server-runtime.json", &problems)

        // FIFO server-runtime.json (must return promptly without blocking)
        let fifoRuntimeDir = t3Root.appendingPathComponent("fifo-runtime", isDirectory: true)
        try? fm.createDirectory(at: fifoRuntimeDir, withIntermediateDirectories: true)
        _ = mkfifo(fifoRuntimeDir.appendingPathComponent("server-runtime.json").path, 0o600)
        let fifoT3Start = Date()
        expect(T3AgentPresenceReader.read(in: fifoRuntimeDir) == .idle
               && Date().timeIntervalSince(fifoT3Start) < 2.0,
               "H-04: T3AgentPresenceReader.read rejects FIFO server-runtime.json without blocking", &problems)

        // Oversized (>16 KiB) server-runtime.json (with live DB present so bypassing cap would return .working)
        let bigRuntimeDir = t3Root.appendingPathComponent("big-runtime", isDirectory: true)
        try? fm.createDirectory(at: bigRuntimeDir, withIntermediateDirectories: true)
        _ = seedLiveT3Database(at: bigRuntimeDir.appendingPathComponent("statev2.sqlite"))
        let bigJSON = "{\"pid\":\(getpid()),\"startedAt\":\"\(AgentTimestampParser.format(serverStarted))\",\"pad\":\""
            + String(repeating: "x", count: 20_000) + "\"}"
        try? Data(bigJSON.utf8).write(to: bigRuntimeDir.appendingPathComponent("server-runtime.json"))
        expect(T3AgentPresenceReader.read(in: bigRuntimeDir) == .idle,
               "H-04: T3AgentPresenceReader.read rejects oversized (>16 KiB) server-runtime.json", &problems)

        // Symlink & FIFO statev2.sqlite
        let dbDir = t3Root.appendingPathComponent("db-special", isDirectory: true)
        try? fm.createDirectory(at: dbDir, withIntermediateDirectories: true)
        let symDB = dbDir.appendingPathComponent("sym.sqlite")
        let fifoDB = dbDir.appendingPathComponent("fifo.sqlite")
        let missingDB = dbDir.appendingPathComponent("missing.sqlite")
        _ = symlink(victimURL.path, symDB.path)
        _ = mkfifo(fifoDB.path, 0o600)
        let dbStart = Date()
        expect(T3AgentPresenceReader.readTurn(in: symDB, serverStartedAt: startedAt) == .unavailable,
               "H-04: T3AgentPresenceReader.readTurn rejects symlink sqlite file", &problems)
        expect(T3AgentPresenceReader.readTurn(in: fifoDB, serverStartedAt: startedAt) == .unavailable
               && Date().timeIntervalSince(dbStart) < 2.0,
               "H-04: T3AgentPresenceReader.readTurn rejects FIFO sqlite file without blocking", &problems)
        expect(T3AgentPresenceReader.readTurn(in: missingDB, serverStartedAt: startedAt) == .unavailable
               && !fm.fileExists(atPath: missingDB.path),
               "H-04: T3AgentPresenceReader.readTurn returns unavailable without creating missing DB", &problems)

        // Expensive recursive CTE view interrupted by sqlite3_progress_handler deadline
        let slowDB = dbDir.appendingPathComponent("slow.sqlite")
        var slowConn: OpaquePointer?
        if sqlite3_open(slowDB.path, &slowConn) == SQLITE_OK, let slowConn {
            let ddl = """
                CREATE TABLE orchestration_v2_projection_runs (run_id, status, completed_at);
                CREATE TABLE orchestration_v2_projection_run_attempts (run_id, attempt_id, status);
                CREATE TABLE orchestration_v2_projection_runtime_requests (provider_turn_id, status, resolved_at);
                CREATE VIEW orchestration_v2_projection_provider_turns AS
                WITH RECURSIVE cnt(x) AS (
                    SELECT 1
                    UNION ALL
                    SELECT x + 1 FROM cnt WHERE x < 50000000
                )
                SELECT 'a' AS run_attempt_id,
                       't' || x AS provider_turn_id,
                       CASE WHEN x = 50000000 THEN 'running' ELSE 'completed' END AS status,
                       '2026-12-20T01:00:00Z' AS started_at,
                       NULL AS completed_at
                FROM cnt;
                INSERT INTO orchestration_v2_projection_runs VALUES ('r', 'running', NULL);
                INSERT INTO orchestration_v2_projection_run_attempts VALUES ('r', 'a', 'running');
                """
            let setupOK = sqlite3_exec(slowConn, ddl, nil, nil, nil) == SQLITE_OK
            sqlite3_close(slowConn)
            if setupOK {
                let slowStart = Date()
                let reading = T3AgentPresenceReader.readTurn(
                    in: slowDB,
                    serverStartedAt: startedAt,
                    deadlineNanoseconds: 25_000_000)
                let elapsed = Date().timeIntervalSince(slowStart)
                expect(reading == .unavailable && elapsed < 2.0,
                       "H-04: T3AgentPresenceReader progress handler must interrupt slow CTE query (reading=\(reading), elapsed=\(elapsed)s)",
                       &problems)

                // Defect #7: ActiveReadHandle.cancel() interrupts slow recursive CTE via sqlite3_interrupt.
                let cancelQueue = DispatchQueue(
                    label: "com.prabesh.daybook.selftest.t3-cancel",
                    qos: .userInitiated)
                let cancelHandle = T3AgentPresenceReader.ActiveReadHandle()
                let cancelStart = Date()
                cancelQueue.asyncAfter(deadline: .now() + 0.05) {
                    cancelHandle.cancel()
                }
                let cancelledReading = T3AgentPresenceReader.readTurn(
                    in: slowDB,
                    serverStartedAt: startedAt,
                    deadlineNanoseconds: 10_000_000_000,
                    handle: cancelHandle)
                let cancelElapsed = Date().timeIntervalSince(cancelStart)
                expect(cancelledReading == .unavailable && cancelElapsed < 2.0,
                       "H-04: ActiveReadHandle.cancel() must interrupt slow CTE well before 10s deadline (reading=\(cancelledReading), elapsed=\(cancelElapsed)s)",
                       &problems)
            } else {
                problems.append("H-04: failed to build slow recursive CTE fixture DB")
            }
        } else {
            sqlite3_close(slowConn)
            problems.append("H-04: failed to open slow fixture DB")
        }

        // Defect #7: Hardlinked server-runtime.json (nlink > 1), hardlinked statev2.sqlite (nlink > 1),
        // and symlink/FIFO -wal and -shm sidecars are rejected cleanly.
        let hardRuntimeDir = t3Root.appendingPathComponent("hard-runtime", isDirectory: true)
        try? fm.createDirectory(at: hardRuntimeDir, withIntermediateDirectories: true)
        _ = seedLiveT3Database(at: hardRuntimeDir.appendingPathComponent("statev2.sqlite"))
        let hardRuntimeSrc = scratch.appendingPathComponent("hard-runtime-src.json")
        try? Data(validRuntimeJSON.utf8).write(to: hardRuntimeSrc)
        if link(hardRuntimeSrc.path, hardRuntimeDir.appendingPathComponent("server-runtime.json").path) == 0 {
            expect(T3AgentPresenceReader.read(in: hardRuntimeDir) == .idle,
                   "H-04: T3AgentPresenceReader.read rejects hardlinked server-runtime.json (nlink > 1)", &problems)
        } else {
            problems.append("H-04: failed to create hardlinked server-runtime.json (errno=\(errno))")
        }

        let hardDBDir = t3Root.appendingPathComponent("hard-db", isDirectory: true)
        try? fm.createDirectory(at: hardDBDir, withIntermediateDirectories: true)
        let hardDBURL = hardDBDir.appendingPathComponent("statev2.sqlite")
        let hardDBExtraLink = hardDBDir.appendingPathComponent("statev2-extra.sqlite")
        if seedLiveT3Database(at: hardDBURL), link(hardDBURL.path, hardDBExtraLink.path) == 0 {
            expect(T3AgentPresenceReader.readTurn(in: hardDBURL, serverStartedAt: serverStarted) == .unavailable,
                   "H-04: T3AgentPresenceReader.readTurn rejects hardlinked statev2.sqlite (nlink > 1)", &problems)
        } else {
            problems.append("H-04: failed to create hardlinked statev2.sqlite fixture")
        }

        for suffix in ["-wal", "-shm"] {
            let symSideDir = t3Root.appendingPathComponent("side-sym\(suffix)", isDirectory: true)
            try? fm.createDirectory(at: symSideDir, withIntermediateDirectories: true)
            let symSideDB = symSideDir.appendingPathComponent("statev2.sqlite")
            _ = seedLiveT3Database(at: symSideDB)
            let symSideURL = symSideDir.appendingPathComponent("statev2.sqlite\(suffix)")
            _ = symlink(victimURL.path, symSideURL.path)
            expect(T3AgentPresenceReader.readTurn(in: symSideDB, serverStartedAt: serverStarted) == .unavailable,
                   "H-04: T3AgentPresenceReader.readTurn rejects symlink \(suffix) sidecar", &problems)

            let fifoSideDir = t3Root.appendingPathComponent("side-fifo\(suffix)", isDirectory: true)
            try? fm.createDirectory(at: fifoSideDir, withIntermediateDirectories: true)
            let fifoSideDB = fifoSideDir.appendingPathComponent("statev2.sqlite")
            _ = seedLiveT3Database(at: fifoSideDB)
            let fifoSideURL = fifoSideDir.appendingPathComponent("statev2.sqlite\(suffix)")
            if mkfifo(fifoSideURL.path, 0o600) == 0 {
                let sideStart = Date()
                expect(T3AgentPresenceReader.readTurn(in: fifoSideDB, serverStartedAt: serverStarted) == .unavailable
                       && Date().timeIntervalSince(sideStart) < 2.0,
                       "H-04: T3AgentPresenceReader.readTurn rejects FIFO \(suffix) sidecar without blocking", &problems)
            } else {
                problems.append("H-04: failed to create FIFO \(suffix) sidecar (errno=\(errno))")
            }
        }

        // 4. AgentActivityModel.resetT3Presence() clears pending/fresh state cleanly so a
        //    subsequent tick can sample again immediately.
        MainActor.assumeIsolated {
            guard hasBirth else {
                problems.append("H-04: could not inspect current process birth time for T3 fixture")
                return
            }
            let fakeHome = scratch.appendingPathComponent("t3-home", isDirectory: true)
            let t3DataDir = fakeHome.appendingPathComponent(".t3/userdata", isDirectory: true)
            try? fm.createDirectory(at: t3DataDir, withIntermediateDirectories: true)
            try? Data(validRuntimeJSON.utf8).write(to: t3DataDir.appendingPathComponent("server-runtime.json"))
            guard seedLiveT3Database(at: t3DataDir.appendingPathComponent("statev2.sqlite")) else {
                problems.append("H-04: failed to seed live T3 fixture DB")
                return
            }

            let suite = "fc-selftest-h04-t3-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            let defaults = MemoryDefaults.suite(named: suite) ?? .standard
            let prefs = AgentActivityPreferences(defaults: defaults)
            prefs.setEnabled(true, for: AgentAdapterRegistry.t3CodeID)
            let clock = TestClock(at(0))
            let installer = AgentAdapterInstaller(
                homeDirectory: fakeHome,
                adaptersRoot: scratch.appendingPathComponent("t3-adapters", isDirectory: true))
            let model = AgentActivityModel(
                preferences: prefs,
                archive: AgentActivityArchive(directory: scratch.appendingPathComponent("t3-arch", isDirectory: true)),
                socketURL: nil,
                installer: installer,
                startsReceiver: false,
                now: { clock.value })
            defer { model.shutdown() }

            func waitForFreshT3() -> Bool {
                let deadline = Date().addingTimeInterval(3.0)
                while !model.hasFreshT3Work(at: clock.value) && Date() < deadline {
                    _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
                }
                return model.hasFreshT3Work(at: clock.value)
            }

            _ = model.t3WorkingSince(at: clock.value, observe: true)
            expect(waitForFreshT3(),
                   "H-04: initial T3 sample confirms working turn", &problems)

            model.resetT3Presence()
            expect(!model.hasFreshT3Work(at: clock.value),
                   "H-04: resetT3Presence clears fresh T3 state immediately", &problems)

            // Re-sample immediately at the SAME timestamp: resetT3Presence must have cleared
            // both pending state and last-attempt throttling so the next tick samples cleanly.
            _ = model.t3WorkingSince(at: clock.value, observe: true)
            expect(waitForFreshT3(),
                   "H-04: subsequent tick samples again cleanly after resetT3Presence()", &problems)

            // Calling resetT3Presence while an async read is in flight clears pending state cleanly.
            clock.advance(10)
            _ = model.t3WorkingSince(at: clock.value, observe: true)
            model.resetT3Presence()
            _ = model.t3WorkingSince(at: clock.value, observe: true)
            expect(waitForFreshT3(),
                   "H-04: resetT3Presence mid-flight clears pending read so a fresh sample succeeds", &problems)
        }
        #endif

        return problems
    }

    // MARK: - H-14

    private static func h14HistoryDeletionRetentionAndSettingsVisibility() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let fm = FileManager.default
            let cal = Calendar.current
            let scratch = SelfTest.scratchDirectory()
            defer { try? fm.removeItem(at: scratch) }
            do {
                try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            } catch {
                return ["H-14: failed to create scratch dir: \(error)"]
            }

            func makeInterval(id: UUID = UUID(), start: Date, duration: TimeInterval = 300, sid: String = "s1") -> AgentActivityInterval {
                AgentActivityInterval(
                    id: id,
                    sessionKey: AgentSessionKey(provider: "codex", mode: .appServer, sourceInstance: "src", sessionID: sid),
                    providerDisplayName: "Codex",
                    adapterID: "codex-app-server",
                    kind: .waiting(.approval),
                    certainty: .confirmed,
                    start: start,
                    end: start.addingTimeInterval(duration),
                    workspace: nil)
            }

            // 1. Archive clearAll() & prune() (PruneOutcome): read-only dir failure retains cache & surviving records.
            let failDir = scratch.appendingPathComponent("fail-archive", isDirectory: true)
            let failArchive = AgentActivityArchive(directory: failDir, calendar: cal)
            let todayStart = at(0)
            let old120Start = cal.date(byAdding: .day, value: -120, to: todayStart)!
            let old110Start = cal.date(byAdding: .day, value: -110, to: todayStart)!
            let old120Day = dayString(for: old120Start, calendar: cal)
            let todayDay = dayString(for: todayStart, calendar: cal)

            do {
                try failArchive.append(makeInterval(start: old120Start, sid: "old-120"))
                try failArchive.append(makeInterval(start: todayStart, sid: "today"))
            } catch {
                return ["H-14: failed to seed failArchive: \(error)"]
            }

            let wideBounds = DateInterval(start: old120Start.addingTimeInterval(-3600), end: todayStart.addingTimeInterval(3600))
            _ = chmod(failDir.path, 0o500)
            defer { _ = chmod(failDir.path, 0o700) }

            let roPrune = failArchive.prune(olderThan: ActivityConstants.defaultBeatRetentionDays, now: todayStart)
            expect(!roPrune.succeeded
                   && roPrune.removed == 0
                   && roPrune.failedDays.contains(old120Day)
                   && roPrune.error != nil
                   && !(roPrune == 0),
                   "H-14: prune reports failure and failedDays when archive directory is read-only (got removed=\(roPrune.removed), failed=\(roPrune.failedDays))", &problems)
            expect(failArchive.lastPruneError != nil
                   && failArchive.hasStoredDays
                   && failArchive.intervals(in: wideBounds).count == 2,
                   "H-14: failed prune retains surviving days in cache and queries", &problems)

            do {
                _ = try failArchive.clearAll()
                problems.append("H-14: clearAll must throw when archive directory is read-only")
            } catch AgentActivityArchiveError.deletionFailed(let failedDays, _) {
                expect(failedDays.contains(old120Day) && failedDays.contains(todayDay),
                       "H-14: clearAll failedDays names all undeleted days, got \(failedDays)", &problems)
            } catch {
                problems.append("H-14: unexpected error from clearAll: \(error)")
            }
            expect(failArchive.hasStoredDays && failArchive.intervals(in: wideBounds).count == 2,
                   "H-14: failed clearAll preserves undeleted day names and records in cache", &problems)

            _ = chmod(failDir.path, 0o700)

            // Partial deletion failure (one file immutable via UF_IMMUTABLE, sibling removable).
            try? failArchive.append(makeInterval(start: old110Start, sid: "old-110"))
            let lockedURL = failDir.appendingPathComponent("\(old120Day).jsonl")
            if chflags(lockedURL.path, UInt32(UF_IMMUTABLE)) == 0 {
                defer { _ = chflags(lockedURL.path, 0) }
                let partialPrune = failArchive.prune(olderThan: ActivityConstants.defaultBeatRetentionDays, now: todayStart)
                expect(!partialPrune.succeeded
                       && partialPrune.removed == 1
                       && partialPrune.failedDays == [old120Day]
                       && partialPrune.error != nil
                       && !(partialPrune == 1),
                       "H-14: partial prune deletes removable old-110 day and reports only locked \(old120Day), got removed=\(partialPrune.removed) failed=\(partialPrune.failedDays)",
                       &problems)
                let afterPartialPrune = failArchive.intervals(in: wideBounds)
                expect(failArchive.hasStoredDays && afterPartialPrune.count == 2,
                       "H-14: partial prune leaves exactly locked old-120 + today (got \(afterPartialPrune.count))", &problems)

                do {
                    _ = try failArchive.clearAll()
                    problems.append("H-14: partial clearAll must throw when immutable file remains")
                } catch AgentActivityArchiveError.deletionFailed(let failedDays, _) {
                    expect(failedDays == [old120Day],
                           "H-14: partial clearAll deletes today and reports only locked \(old120Day), got \(failedDays)",
                           &problems)
                } catch {
                    problems.append("H-14: unexpected error from partial clearAll: \(error)")
                }
                expect(failArchive.hasStoredDays && failArchive.intervals(in: wideBounds).count == 1,
                       "H-14: partial clearAll retains only the surviving locked day in cache/queries", &problems)

                _ = chflags(lockedURL.path, 0)
            }
            do {
                _ = try failArchive.clearAll()
                expect(!failArchive.hasStoredDays && failArchive.intervals(in: wideBounds).isEmpty,
                       "H-14: archive clears completely once permissions/flags are restored", &problems)
            } catch {
                problems.append("H-14: final clearAll should succeed: \(error)")
            }

            // 2. Engine clearRecordedIntervals(at:) & Model clearRecordedActivity():
            //    re-anchors live openInterval, fences queued dispatchReceiverEvents callbacks,
            //    and surfaces/clears clearHistoryError honestly.
            let suite = "fc-selftest-h14-model-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            let defaults = MemoryDefaults.suite(named: suite) ?? .standard
            let prefs = AgentActivityPreferences(defaults: defaults)
            prefs.setEnabled(true, for: "codex-app-server")
            let clock = TestClock(at(0))
            let modelDir = scratch.appendingPathComponent("model-archive", isDirectory: true)
            let modelArchive = AgentActivityArchive(directory: modelDir, calendar: cal)
            let model = AgentActivityModel(
                preferences: prefs,
                archive: modelArchive,
                socketURL: nil,
                startsReceiver: false,
                now: { clock.value },
                calendar: { cal })
            defer { model.shutdown() }

            let caps = AgentCapabilities(provenWaitKinds: [.approval], supportsParallelRequests: true)
            func makeCodexEvent(_ type: AgentEventType, atMin m: Double, sid: String, reqID: String? = nil,
                                waitKind: AgentWaitKind? = nil, resolution: AgentWaitResolution? = nil) -> AgentActivityEvent {
                AgentActivityEvent(
                    schemaVersion: 1, provider: "codex", providerDisplayName: "Codex",
                    adapterID: "codex-app-server", mode: .appServer, sourceInstance: "m1",
                    sessionID: sid, turnID: "t1", requestID: reqID,
                    eventType: type, waitKind: waitKind, resolution: resolution, endReason: nil,
                    timestamp: at(m), eventID: nil, workspace: nil, sessionLink: nil, capabilities: caps)
            }

            // Open a live waiting session at 0m, clear at 5m, resolve at 8m -> only 3m post-clear recorded!
            clock.value = at(0)
            model.ingest(makeCodexEvent(.waitOpened, atMin: 0, sid: "live-anchor", reqID: "r1", waitKind: .approval))
            clock.value = at(5)
            expect(model.clearRecordedActivity(), "H-14: clearRecordedActivity succeeds", &problems)
            expect(model.clearHistoryError == nil, "H-14: successful clear leaves clearHistoryError nil", &problems)
            expect(model.attentionItems.count == 1,
                   "H-14: live waiting session stays visible after clear while re-anchoring openInterval", &problems)

            clock.value = at(8)
            model.ingest(makeCodexEvent(.waitResolved, atMin: 8, sid: "live-anchor", reqID: "r1", resolution: .approved))
            model.ingest(makeCodexEvent(.turnIdle, atMin: 8, sid: "live-anchor"))
            let postClearAccounting = model.accounting(on: at(8))
            SelfTest.expectClose(postClearAccounting.confirmedWaitSeconds, 3 * 60,
                                 "H-14: closing live session after clear records ONLY post-clear 3m (never pre-clear 5m)",
                                 &problems)

            // Queued async dispatchReceiverEvents before clearRecordedActivity() must be fenced!
            clock.value = at(10)
            let preClearEvent = makeCodexEvent(.waitOpened, atMin: 10, sid: "queued-before-clear", reqID: "rq-pre", waitKind: .approval)
            model.dispatchReceiverEvents([preClearEvent])
            expect(model.clearRecordedActivity(), "H-14: clearRecordedActivity bumps clearGeneration", &problems)
            drainMainQueue()
            expect(model.attentionItems.isEmpty && !model.hasStoredHistory,
                   "H-14: queued pre-clear dispatchReceiverEvents callback must not resurrect cleared state", &problems)

            // Post-clear dispatchReceiverEvents still applies normally.
            clock.value = at(11)
            let postClearEvent = makeCodexEvent(.waitOpened, atMin: 11, sid: "queued-after-clear", reqID: "rq-post", waitKind: .approval)
            model.dispatchReceiverEvents([postClearEvent])
            drainMainQueue()
            expect(model.attentionItems.count == 1 && model.attentionItems.first?.sessionKey.sessionID == "queued-after-clear",
                   "H-14: post-clear dispatchReceiverEvents callback still applies normally", &problems)
            clock.value = at(13)
            model.ingest(makeCodexEvent(.waitResolved, atMin: 13, sid: "queued-after-clear", reqID: "rq-post", resolution: .approved))
            model.ingest(makeCodexEvent(.turnIdle, atMin: 13, sid: "queued-after-clear"))

            // Deletion failure in AgentActivityModel surfaces clearHistoryError & preserves surviving history;
            // subsequent successful clear clears clearHistoryError.
            _ = chmod(modelDir.path, 0o500)
            defer { _ = chmod(modelDir.path, 0o700) }
            expect(!model.clearRecordedActivity(),
                   "H-14: clearRecordedActivity returns false on deletion failure", &problems)
            expect(model.clearHistoryError != nil
                   && model.hasStoredHistory
                   && model.accounting(on: at(13)).confirmedWaitSeconds > 0,
                   "H-14: failed clear sets clearHistoryError and reloads surviving intervals honestly", &problems)
            _ = chmod(modelDir.path, 0o700)
            model.requestClearRecordedActivity()
            expect(model.clearHistoryError == nil && model.pendingClearHistoryConfirmation,
                   "H-14: requestClearRecordedActivity resets clearHistoryError and opens confirmation", &problems)
            model.confirmClearRecordedActivity()
            expect(model.clearHistoryError == nil && !model.hasStoredHistory,
                   "H-14: successful confirmClearRecordedActivity clears history and error", &problems)

            // Defect #5: Delayed pre-clear approval arriving in a NEW post-clear receiver batch
            // must never resurrect pre-clear wait or working time.
            let delayedSuite = "fc-selftest-h14-delayed-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: delayedSuite) }
            let delayedDefaults = MemoryDefaults.suite(named: delayedSuite) ?? .standard
            let delayedPrefs = AgentActivityPreferences(defaults: delayedDefaults)
            delayedPrefs.setEnabled(true, for: "codex-app-server")
            let delayedClock = TestClock(at(0))
            let delayedDir = scratch.appendingPathComponent("delayed-clear-archive", isDirectory: true)
            let delayedArchive = AgentActivityArchive(directory: delayedDir, calendar: cal)
            let delayedModel = AgentActivityModel(
                preferences: delayedPrefs,
                archive: delayedArchive,
                socketURL: nil,
                startsReceiver: false,
                now: { delayedClock.value },
                calendar: { cal })
            defer { delayedModel.shutdown() }

            delayedClock.value = at(0)
            delayedModel.ingest(makeCodexEvent(.waitOpened, atMin: 0, sid: "delayed-s1", reqID: "r-del", waitKind: .approval))
            delayedClock.value = at(5)
            expect(delayedModel.clearRecordedActivity(), "H-14: delayed-scenario clearRecordedActivity succeeds", &problems)
            expect(delayedModel.engine.historyClearedAt == at(5)
                   && delayedModel.attentionItems.first?.waitingSince == at(5),
                   "H-14: clearRecordedActivity clamps historyClearedAt and live waitingSince to t=5m", &problems)

            // Delayed pre-clear approval (t=3m) arrives in a new receiver batch after clear (t=5m),
            // followed by turnIdle at t=8m -> 0s pre-clear wait and ONLY 180s ([5m, 8m]) working!
            delayedModel.dispatchReceiverEvents([
                makeCodexEvent(.waitResolved, atMin: 3, sid: "delayed-s1", reqID: "r-del", resolution: .approved)
            ])
            drainMainQueue()
            delayedClock.value = at(8)
            delayedModel.dispatchReceiverEvents([
                makeCodexEvent(.turnIdle, atMin: 8, sid: "delayed-s1")
            ])
            drainMainQueue()
            let delayedAccounting = delayedModel.accounting(on: at(8))
            SelfTest.expectClose(delayedAccounting.confirmedWaitSeconds, 0,
                                 "H-14: delayed pre-clear approval writes 0s pre-clear wait", &problems)
            SelfTest.expectClose(delayedAccounting.agentWorkingSeconds, 180,
                                 "H-14: delayed pre-clear approval followed by idle@8m records ONLY [5m, 8m] (180s) working", &problems)

            // Delayed pre-clear working@2m -> turnIdle@4m arrives after clear@5m -> writes 0s!
            delayedModel.dispatchReceiverEvents([
                makeCodexEvent(.working, atMin: 2, sid: "delayed-work-only"),
                makeCodexEvent(.turnIdle, atMin: 4, sid: "delayed-work-only"),
            ])
            drainMainQueue()
            let afterPreClearWork = delayedModel.accounting(on: at(8))
            SelfTest.expectClose(afterPreClearWork.agentWorkingSeconds, 180,
                                 "H-14: delayed pre-clear working@2m -> turnIdle@4m writes 0s", &problems)

            // 3. Retention pruning runs unconditionally at init AND on tick(step:) even when ALL adapters are OFF.
            let offSuite = "fc-selftest-h14-off-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: offSuite) }
            let offDefaults = MemoryDefaults.suite(named: offSuite) ?? .standard
            let offPrefs = AgentActivityPreferences(defaults: offDefaults)
            let offDir = scratch.appendingPathComponent("off-prune", isDirectory: true)
            let offArchive = AgentActivityArchive(directory: offDir, calendar: cal)
            let offClock = TestClock(todayStart)
            try? offArchive.append(makeInterval(start: old120Start, sid: "expired-init"))
            try? offArchive.append(makeInterval(start: todayStart, sid: "kept-today"))

            let offModel = AgentActivityModel(
                preferences: offPrefs,
                archive: offArchive,
                socketURL: nil,
                startsReceiver: false,
                now: { offClock.value },
                calendar: { cal })
            defer { offModel.shutdown() }
            expect(offModel.enabledAdapterIDs.isEmpty, "H-14: all adapters are OFF", &problems)
            expect(offArchive.intervals(in: wideBounds).count == 1,
                   "H-14: init prunes expired day files unconditionally even when all adapters are OFF", &problems)

            // Advance 1 day, seed a newly expired file, and call tick(step:) with all adapters still OFF.
            let nextDay = cal.date(byAdding: .day, value: 1, to: todayStart)!
            let expiredForNextDay = cal.date(byAdding: .day, value: -120, to: nextDay)!
            try? offArchive.append(makeInterval(start: expiredForNextDay, sid: "expired-tick"))
            offClock.value = nextDay
            offModel.tick(step: 1)
            let nextWideBounds = DateInterval(start: expiredForNextDay.addingTimeInterval(-3600), end: nextDay.addingTimeInterval(3600))
            expect(offArchive.intervals(in: nextWideBounds).count == 1,
                   "H-14: tick(step:) prunes expired day files unconditionally even when all adapters are OFF", &problems)

            // Defect #9: Persistent prune failure uses per-day exponential backoff (60s, 120s, ...)
            // instead of hammering the filesystem every second, then stops retrying once healed.
            let backoffSuite = "fc-selftest-h14-backoff-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: backoffSuite) }
            let backoffDefaults = MemoryDefaults.suite(named: backoffSuite) ?? .standard
            let backoffPrefs = AgentActivityPreferences(defaults: backoffDefaults)
            let backoffDir = scratch.appendingPathComponent("backoff-prune", isDirectory: true)
            let backoffArchive = AgentActivityArchive(directory: backoffDir, calendar: cal)
            try? backoffArchive.append(makeInterval(start: old120Start, sid: "backoff-expired"))
            try? backoffArchive.append(makeInterval(start: todayStart, sid: "backoff-today"))
            _ = chmod(backoffDir.path, 0o500)
            defer { _ = chmod(backoffDir.path, 0o700) }

            let backoffClock = TestClock(todayStart)
            let backoffModel = AgentActivityModel(
                preferences: backoffPrefs,
                archive: backoffArchive,
                socketURL: nil,
                startsReceiver: false,
                now: { backoffClock.value },
                calendar: { cal })
            defer { backoffModel.shutdown() }
            expect(backoffModel.pruneAttemptCount == 1 && backoffArchive.lastPruneError != nil,
                   "H-14: initial failed prune records attempt #1 and lastPruneError", &problems)
            for step in 1...5 {
                backoffClock.advance(1)
                backoffModel.tick(step: step)
            }
            expect(backoffModel.pruneAttemptCount == 1,
                   "H-14: repeated 1s ticks during 60s cooldown do not retry prune (got \(backoffModel.pruneAttemptCount))", &problems)
            backoffClock.value = todayStart.addingTimeInterval(65)
            backoffModel.tick(step: 10)
            expect(backoffModel.pruneAttemptCount == 2 && backoffArchive.lastPruneError != nil,
                   "H-14: advancing +65s retries prune once (got \(backoffModel.pruneAttemptCount))", &problems)
            backoffClock.value = todayStart.addingTimeInterval(130)
            backoffModel.tick(step: 11)
            expect(backoffModel.pruneAttemptCount == 2,
                   "H-14: advancing +65s during 120s second backoff does not retry (got \(backoffModel.pruneAttemptCount))", &problems)
            backoffClock.value = todayStart.addingTimeInterval(190)
            backoffModel.tick(step: 12)
            expect(backoffModel.pruneAttemptCount == 3 && backoffArchive.lastPruneError != nil,
                   "H-14: advancing +60s past 120s backoff retries prune (got \(backoffModel.pruneAttemptCount))", &problems)
            _ = chmod(backoffDir.path, 0o700)
            backoffClock.value = todayStart.addingTimeInterval(435)
            backoffModel.tick(step: 13)
            expect(backoffModel.pruneAttemptCount == 4
                   && backoffArchive.lastPruneError == nil
                   && backoffArchive.intervals(in: wideBounds).count == 1,
                   "H-14: restoring 0700 and advancing past backoff succeeds and deletes expired file", &problems)
            backoffClock.value = todayStart.addingTimeInterval(1_000)
            backoffModel.tick(step: 14)
            expect(backoffModel.pruneAttemptCount == 4,
                   "H-14: after prune succeeds, subsequent ticks on the same day do not retry", &problems)

            // 4. Settings UI visibility predicates (AgentAdaptersPanelVisibility & SiteSignalPanelVisibility)
            //    and Defect #6 (MAS live inertness + deletion-only archive cleanup).
            expect(!AgentAdaptersPanelVisibility.showsClearHistory(isMasterEnabled: false, hasStoredHistory: false, hasClearError: false),
                   "H-14: Clear Agent History hides when tracking off, no history, and no error", &problems)
            expect(AgentAdaptersPanelVisibility.showsClearHistory(isMasterEnabled: false, hasStoredHistory: true, hasClearError: false),
                   "H-14: Clear Agent History stays visible when tracking is off but stored history exists", &problems)
            expect(AgentAdaptersPanelVisibility.showsClearHistory(isMasterEnabled: false, hasStoredHistory: false, hasClearError: true),
                   "H-14: Clear Agent History stays visible when clearHistoryError is present", &problems)
            expect(!AgentAdaptersPanelVisibility.showsMASClearHistory(hasStoredHistory: false, hasClearError: false)
                   && AgentAdaptersPanelVisibility.showsMASClearHistory(hasStoredHistory: true, hasClearError: false)
                   && AgentAdaptersPanelVisibility.showsMASClearHistory(hasStoredHistory: false, hasClearError: true),
                   "H-14: showsMASClearHistory renders strictly when stored history or clear error exists", &problems)
            expect(AgentAdaptersPanelVisibility.showsClearHistory(for: offModel),
                   "H-14: live AgentActivityModel with all adapters OFF and stored history keeps Clear Agent History visible", &problems)
            expect(offModel.clearRecordedActivity() && !AgentAdaptersPanelVisibility.showsClearHistory(for: offModel),
                   "H-14: once stored history is cleared with adapters OFF, Clear Agent History hides", &problems)

            #if MAS_BUILD
            let masSuite = "fc-selftest-h14-mas-live-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: masSuite) }
            let masDefaults = MemoryDefaults.suite(named: masSuite) ?? .standard
            AgentActivityPreferences(defaults: masDefaults).setEnabled(true, for: "claude-code")
            let masDataDir = scratch.appendingPathComponent("mas-live-data", isDirectory: true)
            let masArchiveDir = masDataDir.appendingPathComponent(AgentActivityArchive.folderName, isDirectory: true)
            let seedMASArchive = AgentActivityArchive(directory: masArchiveDir, calendar: cal)
            let realTodayStart = cal.startOfDay(for: Date()).addingTimeInterval(60)
            let realExpiredStart = cal.date(byAdding: .day, value: -120, to: realTodayStart)!
            try? seedMASArchive.append(makeInterval(start: realExpiredStart, sid: "mas-expired"))
            try? seedMASArchive.append(makeInterval(start: realTodayStart, sid: "mas-today"))

            let masLiveModel = AgentActivityModel.live(defaults: masDefaults, dataDirectory: masDataDir)
            defer { masLiveModel.shutdown() }
            expect(!masLiveModel.isListening
                   && !masLiveModel.isMasterEnabled
                   && masLiveModel.enabledAdapterIDs.isEmpty
                   && masLiveModel.socketURL == nil,
                   "H-14 (MAS): AgentActivityModel.live stays 100% inert despite migrated enabled defaults", &problems)
            masLiveModel.setAdapterEnabled(true, id: "claude-code")
            expect(masLiveModel.enabledAdapterIDs.isEmpty && !masLiveModel.isMasterEnabled,
                   "H-14 (MAS): setAdapterEnabled is a no-op on production MAS live model", &problems)
            let realWideBounds = DateInterval(start: realExpiredStart.addingTimeInterval(-3600), end: realTodayStart.addingTimeInterval(3600))
            expect(masLiveModel.archive.intervals(in: realWideBounds).count == 1
                   && masLiveModel.hasStoredHistory
                   && AgentAdaptersPanelVisibility.showsMASClearHistory(for: masLiveModel),
                   "H-14 (MAS): live model prunes expired file on init, detects today's archive, and shows MAS clear UI", &problems)
            expect(masLiveModel.clearRecordedActivity()
                   && !masLiveModel.hasStoredHistory
                   && !AgentAdaptersPanelVisibility.showsMASClearHistory(for: masLiveModel),
                   "H-14 (MAS): clearRecordedActivity deletes real MAS archive and hides MAS clear UI", &problems)
            #endif

            // Defect #8: SiteSignalPanelVisibility Forget Sites visibility across Direct, unavailable, orphaned, and MAS.
            let availRemembered = SiteSignalSurfaceChecks.Rig("h14-avail-rem", gateOn: true)
            defer { availRemembered.close() }
            expect(!SiteSignalPanelVisibility.showsForgetSitesAction(for: availRemembered.model),
                   "H-14: showsForgetSitesAction is false when rememberedSites is empty", &problems)
            availRemembered.settings.setRemembers(true)
            availRemembered.settings.remember("docs.swift.org", as: .documentation)
            expect(SiteSignalPanelVisibility.showsForgetSitesAction(for: availRemembered.model),
                   "H-14: showsForgetSitesAction is true for available + Remember ON with remembered sites", &problems)
            #if MAS_BUILD
            expect(!SiteSignalPanelVisibility.showsMainSwitch(for: availRemembered.model),
                   "H-14 (MAS): SiteSignalPanelVisibility.showsMainSwitch is false under MAS_BUILD", &problems)
            #endif

            let unavailEmpty = SiteSignalSurfaceChecks.Rig("h14-unavail-empty", gateOn: false)
            defer { unavailEmpty.close() }
            expect(unavailEmpty.model.state == .unavailable
                   && !SiteSignalPanelVisibility.showsPanel(for: unavailEmpty.model)
                   && !SiteSignalPanelVisibility.showsForgetControls(for: unavailEmpty.model)
                   && !SiteSignalPanelVisibility.showsForgetSitesAction(for: unavailEmpty.model),
                   "H-14: unavailable Site Signal with no consent or remembered sites hides panel", &problems)

            let unavailRemembered = SiteSignalSurfaceChecks.Rig("h14-unavail-rem", gateOn: false)
            defer { unavailRemembered.close() }
            unavailRemembered.settings.setRemembers(true)
            unavailRemembered.settings.remember("docs.swift.org", as: .documentation)
            expect(unavailRemembered.model.state == .unavailable
                   && SiteSignalPanelVisibility.showsPanel(for: unavailRemembered.model)
                   && SiteSignalPanelVisibility.showsForgetControls(for: unavailRemembered.model)
                   && SiteSignalPanelVisibility.showsForgetSitesAction(for: unavailRemembered.model)
                   && SiteSignalPanelVisibility.showsRememberToggle(for: unavailRemembered.model)
                   && SiteSignalPanelVisibility.showsRememberedSitesList(for: unavailRemembered.model),
                   "H-14: unavailable Site Signal with remembered sites keeps panel and forget controls visible", &problems)

            let unavailOrphan = SiteSignalSurfaceChecks.Rig("h14-unavail-orphan", gateOn: false)
            defer { unavailOrphan.close() }
            unavailOrphan.defaults.set(["docs.swift.org": SiteKind.documentation.rawValue], forKey: SiteSignalSettings.sitesKey)
            expect(unavailOrphan.model.state == .unavailable
                   && !unavailOrphan.model.remembers
                   && SiteSignalPanelVisibility.showsPanel(for: unavailOrphan.model)
                   && SiteSignalPanelVisibility.showsForgetControls(for: unavailOrphan.model)
                   && SiteSignalPanelVisibility.showsForgetSitesAction(for: unavailOrphan.model)
                   && SiteSignalPanelVisibility.showsRememberedSitesList(for: unavailOrphan.model),
                   "H-14: unavailable Site Signal with orphaned remembered sites keeps panel and forget controls visible", &problems)
            unavailOrphan.model.forget("docs.swift.org")
            expect(!SiteSignalPanelVisibility.showsPanel(for: unavailOrphan.model)
                   && !SiteSignalPanelVisibility.showsForgetControls(for: unavailOrphan.model)
                   && !SiteSignalPanelVisibility.showsForgetSitesAction(for: unavailOrphan.model),
                   "H-14: forgetting last orphaned site under unavailable state hides panel cleanly", &problems)

            return problems
        }
    }
}

#if !MAS_BUILD
/// Lightweight temporary AF_UNIX socket server for deterministic hook-script tests.
private final class LocalUnixFrameCapture {
    private let dirURL: URL
    private let socketPath: String
    private let serverFD: Int32
    private let acceptQueue: DispatchQueue
    private let lock = NSLock()
    private var stopRequested = false
    private var frames: [Data] = []
    private let frameArrived = DispatchSemaphore(value: 0)
    private let loopDone = DispatchGroup()

    init?(prefix: String) {
        let dir = URL(fileURLWithPath: "/tmp/\(prefix)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let path = dir.appendingPathComponent("a.sock").path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < maxLen else {
            close(fd)
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cPtr in
                for (i, b) in bytes.enumerated() { cPtr[i] = CChar(bitPattern: b) }
                cPtr[bytes.count] = 0
            }
        }
        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + bytes.count + 1)
        addr.sun_len = UInt8(addrLen)
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, addrLen)
            }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            try? FileManager.default.removeItem(at: dir)
            return nil
        }

        self.dirURL = dir
        self.socketPath = path
        self.serverFD = fd
        self.acceptQueue = DispatchQueue(
            label: "com.prabesh.daybook.selftest.unix-capture.\(prefix)",
            qos: .userInitiated)

        loopDone.enter()
        acceptQueue.async { [weak self] in
            defer { self?.loopDone.leave() }
            self?.acceptLoop()
        }
    }

    func runHook(scriptURL: URL, arguments: [String], stdin: Data) -> (exitCode: Int32, stdout: String, frame: Data?) {
        let beforeCount = currentFrameCount()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [scriptURL.path, "--socket", socketPath] + arguments
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            inPipe.fileHandleForWriting.write(stdin)
            inPipe.fileHandleForWriting.closeFile()
            proc.waitUntilExit()
        } catch {
            return (-1, "", nil)
        }
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let deadline = Date().addingTimeInterval(2.0)
        while currentFrameCount() <= beforeCount && Date() < deadline {
            let remaining = max(0.01, deadline.timeIntervalSinceNow)
            _ = frameArrived.wait(timeout: .now() + remaining)
        }
        let captured = frameAfter(index: beforeCount)
        return (proc.terminationStatus, stdout, captured)
    }

    func stop() {
        lock.lock()
        stopRequested = true
        lock.unlock()
        _ = loopDone.wait(timeout: .now() + 2.0)
        close(serverFD)
        try? FileManager.default.removeItem(at: dirURL)
    }

    private func isStopped() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopRequested
    }

    private func currentFrameCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return frames.count
    }

    private func frameAfter(index: Int) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard frames.count > index else { return nil }
        return frames[index]
    }

    private func acceptLoop() {
        while !isStopped() {
            var pfd = pollfd(fd: serverFD, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, 50)
            if ready <= 0 { continue }
            let client = accept(serverFD, nil, nil)
            if client < 0 { continue }
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 8_192)
            while true {
                let n = Darwin.read(client, &buf, buf.count)
                if n > 0 {
                    data.append(buf, count: n)
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            close(client)
            if !data.isEmpty {
                let trimmed = data.last == 0x0A ? Data(data.dropLast()) : data
                lock.lock()
                frames.append(trimmed)
                lock.unlock()
                frameArrived.signal()
            }
        }
    }
}
#endif
