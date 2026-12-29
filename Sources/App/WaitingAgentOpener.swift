import AppKit
#if !MAS_BUILD
import Darwin
#endif
import Foundation

/// Injectable App-layer boundary for probing one host PID at click time and
/// bringing a verified running host app forward. Keeps `SessionStore` and tests
/// free of live workspace side effects.
struct WaitingAgentEnvironment {
    var probeProcess: (Int32) -> LiveHostProcess?
    var openApp: (WaitingAgentTarget.VerifiedHostApp) -> Bool
    var openConfirmedURL: (URL) -> Bool
    var ownPID: Int32
    var ownBundleID: String

    static let live = WaitingAgentEnvironment(
        probeProcess: { WaitingAgentOpener.probeProcess(pid: $0) },
        openApp: { WaitingAgentOpener.open($0) },
        openConfirmedURL: { NSWorkspace.shared.open($0) },
        ownPID: ProcessInfo.processInfo.processIdentifier,
        ownBundleID: FocusConstants.bundleIdentifier)
}

/// Resolves hosting apps solely from kernel socket-peer process lineage
/// (`OwningApp.resolveProcess`), probes a single stored PID at click time with
/// exact microsecond birth-time matching, and activates that verified app.
///
/// Limits enforced here:
/// - Zero Accessibility reads or prompts.
/// - Zero Apple Events or AppleScript.
/// - Zero process-list scans or bundle-ID prefix matching.
/// - Never launches a quit or different app.
/// - Never sends input, keystrokes, or approvals to an agent.
/// - Under `MAS_BUILD`, omits all process-inspection symbols entirely.
enum WaitingAgentOpener {

    /// Resolves a socket peer PID by walking its parent chain via `OwningApp.resolveProcess`
    /// on the receiver's background queue at connection time.
    static func resolveHostProcess(pid: Int32) -> AgentHostEvidence? {
        #if MAS_BUILD
        _ = pid
        return nil
        #else
        return WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: pid,
            lookup: { processEntry($0) },
            processIdentity: { readExactProcessIdentity(pid: $0) },
            appName: { NSRunningApplication(processIdentifier: $0)?.localizedName },
            ownPID: ProcessInfo.processInfo.processIdentifier,
            ownBundleID: FocusConstants.bundleIdentifier)
        #endif
    }

    /// Probes ONLY the single specified PID (never scanning all running apps).
    static func probeProcess(pid: Int32) -> LiveHostProcess? {
        #if MAS_BUILD
        _ = pid
        return nil
        #else
        guard pid > 1,
              pid != ProcessInfo.processInfo.processIdentifier,
              let identity = readExactProcessIdentity(pid: pid),
              let running = NSRunningApplication(processIdentifier: pid),
              let bundleID = running.bundleIdentifier,
              !bundleID.isEmpty,
              let name = running.localizedName,
              !name.isEmpty else {
            return nil
        }
        return LiveHostProcess(
            identity: identity,
            bundleID: bundleID,
            localizedName: name,
            isRegularApp: running.activationPolicy == .regular,
            isTerminated: running.isTerminated)
        #endif
    }

    /// Brings a verified running app forward after re-checking its exact stored
    /// kernel birth time and bundle ID. Never launches an app that has quit.
    @discardableResult
    static func open(_ expected: WaitingAgentTarget.VerifiedHostApp) -> Bool {
        #if MAS_BUILD
        _ = expected
        return false
        #else
        guard expected.process.pid > 1,
              expected.process.pid != ProcessInfo.processInfo.processIdentifier,
              expected.bundleID != FocusConstants.bundleIdentifier,
              let liveIdentity = readExactProcessIdentity(pid: expected.process.pid),
              expected.process.matchesExact(liveIdentity),
              let running = NSRunningApplication(processIdentifier: expected.process.pid),
              !running.isTerminated,
              running.activationPolicy == .regular,
              running.bundleIdentifier == expected.bundleID else {
            return false
        }
        return running.activate()
        #endif
    }

    #if !MAS_BUILD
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

    private static func readExactProcessIdentity(pid: Int32) -> AgentProcessIdentity? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expectedSize) == expectedSize,
              info.pbi_uid == geteuid(),
              info.pbi_status != SZOMB else {
            return nil
        }
        return AgentProcessIdentity(
            pid: pid,
            startTimeSec: UInt64(info.pbi_start_tvsec),
            startTimeUsec: UInt64(info.pbi_start_tvusec))
    }
    #endif
}
