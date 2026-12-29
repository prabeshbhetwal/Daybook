import AppKit
#if !MAS_BUILD
import ApplicationServices
import Darwin
#endif
import Foundation

/// Injectable App-layer boundary for inspecting live apps/windows and opening a
/// waiting agent's target. Keeps `SessionStore` and tests free of live workspace
/// side effects.
struct WaitingAgentEnvironment {
    var liveApps: (_ windowBundleIDs: Set<String>) -> [LiveHostApp]
    var openTarget: (WaitingAgentTarget) -> Bool
    var openConfirmedURL: (URL) -> Bool
    var ownPID: Int32
    var ownBundleID: String

    static let live = WaitingAgentEnvironment(
        liveApps: { WaitingAgentOpener.liveHostApps(includingWindowsForBundleIDs: $0) },
        openTarget: { WaitingAgentOpener.open($0) },
        openConfirmedURL: { NSWorkspace.shared.open($0) },
        ownPID: ProcessInfo.processInfo.processIdentifier,
        ownBundleID: FocusConstants.bundleIdentifier)
}

/// Resolves hosting apps from process lineage (`OwningApp`), reads live running
/// apps (and windows only when Accessibility is already granted without asking),
/// and brings a verified running window or app forward.
///
/// Limits enforced here:
/// - Never requests a new macOS permission (never calls `AXIsProcessTrustedWithOptions`).
/// - Never sends Apple Events or AppleScript.
/// - Never launches a quit or different app.
/// - Never sends input, keystrokes, or approvals to an agent.
/// - Under `MAS_BUILD`, omits process-tree inspection and Accessibility symbols entirely.
enum WaitingAgentOpener {
    #if !MAS_BUILD
    private static let maxInspectedWindows = 32
    private static let axTimeoutSeconds: Float = 0.15
    #endif

    /// Resolves a sender PID and its parent chain through `OwningApp` to a verified
    /// running regular application with its kernel birth time.
    static func resolveHostProcess(pid: Int32, expectedStartTime: TimeInterval? = nil) -> AgentHostEvidence? {
        #if MAS_BUILD
        _ = pid
        _ = expectedStartTime
        return nil
        #else
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = FocusConstants.bundleIdentifier
        let running = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.activationPolicy == .regular
        }
        let regularBundleIDs = Set(running.compactMap(\.bundleIdentifier))
        var byBundleID: [String: [NSRunningApplication]] = [:]
        for app in running {
            if let bid = app.bundleIdentifier {
                byBundleID[bid, default: []].append(app)
            }
        }
        return WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: pid,
            expectedStartTime: expectedStartTime,
            lookup: { processEntry($0) },
            processStartTime: { readProcessStartTime(pid: $0, fallbackLaunchDate: NSRunningApplication(processIdentifier: $0)?.launchDate) },
            appName: { NSRunningApplication(processIdentifier: $0)?.localizedName },
            runningApps: regularBundleIDs,
            runningAppByBundleID: { bundleID in
                guard let matches = byBundleID[bundleID], matches.count == 1, let app = matches.first,
                      let name = app.localizedName else { return nil }
                let start = readProcessStartTime(pid: app.processIdentifier, fallbackLaunchDate: app.launchDate)
                return (pid: app.processIdentifier, startTime: start, name: name)
            },
            ownPID: ownPID,
            ownBundleID: ownBundleID)
        #endif
    }

    /// Reads currently running regular apps, optionally inspecting windows for the
    /// specified bundle IDs when Accessibility is already trusted (never prompting).
    static func liveHostApps(includingWindowsForBundleIDs: Set<String> = []) -> [LiveHostApp] {
        #if MAS_BUILD
        _ = includingWindowsForBundleIDs
        return []
        #else
        let axTrusted = !includingWindowsForBundleIDs.isEmpty && AXIsProcessTrusted()
        return NSWorkspace.shared.runningApplications.compactMap { app -> LiveHostApp? in
            guard !app.isTerminated,
                  app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier,
                  !bundleID.isEmpty,
                  let name = app.localizedName,
                  !name.isEmpty else { return nil }
            let pid = app.processIdentifier
            let startTime = readProcessStartTime(pid: pid, fallbackLaunchDate: app.launchDate)
            let windows: [LiveHostWindow]
            if axTrusted && includingWindowsForBundleIDs.contains(bundleID) {
                windows = readAXWindows(pid: pid)
            } else {
                windows = []
            }
            return LiveHostApp(
                pid: pid,
                startTime: startTime,
                bundleID: bundleID,
                localizedName: name,
                isTerminated: app.isTerminated,
                isRegularApp: true,
                windows: windows)
        }
        #endif
    }

    /// Brings a verified running app or its uniquely matched window forward.
    /// Never opens custom-tool URLs directly (those require confirmation first) and
    /// never launches an app that has quit.
    @discardableResult
    static func open(_ target: WaitingAgentTarget) -> Bool {
        #if MAS_BUILD
        _ = target
        return false
        #else
        switch target {
        case .none, .sessionLink:
            return false
        case .app(let verifiedApp):
            guard let running = verifyRunningApp(verifiedApp) else { return false }
            return running.activate()
        case .window(let verifiedApp, let matchedWindow):
            guard let running = verifyRunningApp(verifiedApp) else { return false }
            if AXIsProcessTrusted() {
                raiseAXWindow(pid: verifiedApp.pid, matching: matchedWindow)
            }
            return running.activate()
        }
        #endif
    }

    #if !MAS_BUILD
    private static func verifyRunningApp(_ expected: WaitingAgentTarget.VerifiedHostApp) -> NSRunningApplication? {
        guard expected.pid > 1,
              expected.pid != ProcessInfo.processInfo.processIdentifier,
              expected.bundleID != FocusConstants.bundleIdentifier,
              let expectedStart = expected.startTime,
              let running = NSRunningApplication(processIdentifier: expected.pid),
              !running.isTerminated,
              running.activationPolicy == .regular,
              running.bundleIdentifier == expected.bundleID,
              let actualStart = readProcessStartTime(pid: running.processIdentifier,
                                                     fallbackLaunchDate: running.launchDate),
              let expectedIdentity = AgentProcessIdentity(pid: expected.pid, startTime: expectedStart),
              let actualIdentity = AgentProcessIdentity(pid: running.processIdentifier, startTime: actualStart),
              expectedIdentity.matchesVerified(live: actualIdentity) else {
            return nil
        }
        return running
    }

    private static func processEntry(_ pid: Int32) -> ProcessInfoLite? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == geteuid(),
              info.pbi_status != SZOMB else {
            return nil
        }
        let app = NSRunningApplication(processIdentifier: pid)
        let parent = info.pbi_ppid > 1 ? Int32(info.pbi_ppid) : nil
        return ProcessInfoLite(
            pid: pid,
            parent: parent,
            bundleID: app?.bundleIdentifier,
            isRegularApp: app?.activationPolicy == .regular && app?.isTerminated == false)
    }

    private static func readProcessStartTime(pid: Int32, fallbackLaunchDate: Date?) -> TimeInterval? {
        if pid > 1 {
            var info = proc_bsdinfo()
            let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
            let actualSize = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expectedSize)
            if actualSize == expectedSize,
               info.pbi_uid == geteuid(),
               info.pbi_status != SZOMB,
               (info.pbi_start_tvsec > 0 || info.pbi_start_tvusec > 0),
               info.pbi_start_tvusec < 1_000_000 {
                let timestamp = TimeInterval(info.pbi_start_tvsec)
                    + (TimeInterval(info.pbi_start_tvusec) / 1_000_000.0)
                if timestamp.isFinite {
                    return timestamp
                }
            }
        }
        if let fallback = fallbackLaunchDate?.timeIntervalSince1970, fallback.isFinite, fallback > 0 {
            return fallback
        }
        return nil
    }

    private static func readAXWindows(pid: Int32) -> [LiveHostWindow] {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, axTimeoutSeconds)
        var rawWindows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &rawWindows) == .success,
              let axWindows = rawWindows as? [AXUIElement] else {
            return []
        }
        var results: [LiveHostWindow] = []
        for (index, axWindow) in axWindows.prefix(maxInspectedWindows).enumerated() {
            AXUIElementSetMessagingTimeout(axWindow, axTimeoutSeconds)
            let title = readAXString(axWindow, attribute: kAXTitleAttribute) ?? ""
            let documentPath = readAXDocumentPath(axWindow)
            if title.isEmpty && documentPath == nil { continue }
            results.append(LiveHostWindow(
                windowNumber: nil,
                title: title,
                documentPath: documentPath,
                windowIndex: index))
        }
        return results
    }

    private static func raiseAXWindow(pid: Int32, matching target: LiveHostWindow) {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, axTimeoutSeconds)
        var rawWindows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &rawWindows) == .success,
              let axWindows = rawWindows as? [AXUIElement] else {
            return
        }
        let limited = Array(axWindows.prefix(maxInspectedWindows))
        let chosen: AXUIElement? = limited.first { axWindow in
            AXUIElementSetMessagingTimeout(axWindow, axTimeoutSeconds)
            let title = readAXString(axWindow, attribute: kAXTitleAttribute) ?? ""
            let doc = readAXDocumentPath(axWindow)
            if let expectedDoc = target.documentPath, let doc, doc == expectedDoc {
                return true
            }
            return !target.title.isEmpty && title == target.title
        } ?? (limited.indices.contains(target.windowIndex) ? limited[target.windowIndex] : nil)

        guard let chosen else { return }
        AXUIElementSetMessagingTimeout(chosen, axTimeoutSeconds)
        _ = AXUIElementSetAttributeValue(chosen, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementPerformAction(chosen, kAXRaiseAction as CFString)
    }

    private static func readAXString(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func readAXDocumentPath(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXDocumentAttribute as CFString, &value) == .success else {
            return nil
        }
        if let url = value as? URL, url.isFileURL {
            return url.path
        }
        if let raw = value as? String, !raw.isEmpty {
            if let url = URL(string: raw), url.isFileURL {
                return url.path
            }
            if raw.hasPrefix("/") {
                return raw
            }
        }
        return nil
    }
    #endif
}
