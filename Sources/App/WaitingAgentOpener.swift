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
/// (`sysctl` `KERN_PROC_PID`), probes a single stored PID at click time with
/// exact microsecond birth-time matching, and activates that verified app.
///
/// Limits enforced here:
/// - Zero Accessibility reads or prompts.
/// - Zero Apple Events or AppleScript.
/// - Zero process-list scans or bundle-ID prefix matching.
/// - Allows walking through root-owned `/usr/bin/login` (Apple Terminal / login shells)
///   while requiring the connecting peer and final app to belong to this user.
/// - Never launches a quit or different app.
/// - Never sends input, keystrokes, or approvals to an agent.
/// - Under `MAS_BUILD`, omits all process-inspection symbols entirely.
enum WaitingAgentOpener {

    /// Resolves a socket peer PID by walking its parent chain via single-read
    /// `sysctl` `KERN_PROC_PID` queries on the receiver's background queue at
    /// connection time.
    static func resolveHostProcess(pid: Int32) -> AgentHostEvidence? {
        #if MAS_BUILD
        _ = pid
        return nil
        #else
        let currentUID = UInt32(geteuid())
        return WaitingAgentTargetResolver.resolveHostFromProcessTree(
            senderPID: pid,
            currentUID: currentUID,
            lookup: { readProcessNode(pid: $0, currentUID: currentUID) },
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
        let currentUID = UInt32(geteuid())
        guard pid > 1,
              pid != ProcessInfo.processInfo.processIdentifier,
              let kproc = readKernelProcess(pid: pid),
              kproc.ownerUID == currentUID,
              let running = NSRunningApplication(processIdentifier: pid),
              let bundleID = running.bundleIdentifier,
              !bundleID.isEmpty,
              let name = running.localizedName,
              !name.isEmpty,
              let confirmed = readKernelProcess(pid: pid),
              confirmed.ownerUID == currentUID,
              confirmed.identity.matchesExact(kproc.identity) else {
            return nil
        }
        return LiveHostProcess(
            identity: kproc.identity,
            bundleID: bundleID,
            localizedName: name,
            isRegularApp: running.activationPolicy == .regular,
            isTerminated: running.isTerminated)
        #endif
    }

    /// Brings a verified running app forward after re-checking its exact stored
    /// kernel birth time, owner UID, and bundle ID. Never launches an app that has quit.
    @discardableResult
    static func open(_ expected: WaitingAgentTarget.VerifiedHostApp) -> Bool {
        #if MAS_BUILD
        _ = expected
        return false
        #else
        let currentUID = UInt32(geteuid())
        guard expected.process.pid > 1,
              expected.process.pid != ProcessInfo.processInfo.processIdentifier,
              expected.bundleID != FocusConstants.bundleIdentifier,
              let live = readKernelProcess(pid: expected.process.pid),
              live.ownerUID == currentUID,
              expected.process.matchesExact(live.identity),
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
    private struct KernelProcessRead {
        let identity: AgentProcessIdentity
        let parent: Int32?
        let ownerUID: UInt32
        let kernelName: String?
    }

    /// Reads PID, parent PID, exact microsecond start time, owner UID, and kernel
    /// process name in one single `sysctl` `KERN_PROC_PID` call (works without
    /// privileges on root-owned `/usr/bin/login` as well as this user's processes).
    private static func readKernelProcess(pid: Int32) -> KernelProcessRead? {
        guard pid > 1 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        let status = mib.withUnsafeMutableBufferPointer { buf in
            sysctl(buf.baseAddress, UInt32(buf.count), &info, &size, nil, 0)
        }
        guard status == 0,
              size == MemoryLayout<kinfo_proc>.size,
              info.kp_proc.p_pid == pid,
              Int32(info.kp_proc.p_stat) != SZOMB else {
            return nil
        }
        let start = info.kp_proc.p_un.__p_starttime
        guard start.tv_sec >= 0,
              start.tv_usec >= 0,
              let identity = AgentProcessIdentity(
                  pid: pid,
                  startTimeSec: UInt64(start.tv_sec),
                  startTimeUsec: UInt64(start.tv_usec)) else {
            return nil
        }
        let parent = info.kp_eproc.e_ppid > 1 ? Int32(info.kp_eproc.e_ppid) : nil
        let ownerUID = UInt32(info.kp_eproc.e_ucred.cr_uid)
        let kernelName: String? = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
            let bytes = raw.prefix { $0 != 0 }
            guard !bytes.isEmpty else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }
        return KernelProcessRead(
            identity: identity,
            parent: parent,
            ownerUID: ownerUID,
            kernelName: kernelName)
    }

    private static func readProcessNode(pid: Int32, currentUID: UInt32) -> WaitingAgentProcessNode? {
        guard let kproc = readKernelProcess(pid: pid) else { return nil }

        var executablePath: String?
        if kproc.ownerUID == 0, let path = readExecutablePath(pid: pid) {
            guard let confirmed = readKernelProcess(pid: pid),
                  confirmed.ownerUID == 0,
                  confirmed.identity.matchesExact(kproc.identity) else {
                return nil
            }
            executablePath = path
        }

        var bundleID: String?
        var appName: String?
        var isRegularApp = false
        if kproc.ownerUID == currentUID,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated,
           app.activationPolicy == .regular {
            guard let confirmed = readKernelProcess(pid: pid),
                  confirmed.ownerUID == currentUID,
                  confirmed.identity.matchesExact(kproc.identity) else {
                return nil
            }
            bundleID = app.bundleIdentifier
            appName = app.localizedName
            isRegularApp = bundleID != nil
        }

        return WaitingAgentProcessNode(
            identity: kproc.identity,
            parent: kproc.parent,
            ownerUID: kproc.ownerUID,
            executablePath: executablePath,
            kernelProcessName: kproc.kernelName,
            bundleID: bundleID,
            appName: appName,
            isRegularApp: isRegularApp)
    }

    private static func readExecutablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let bytes = buffer.prefix(Int(length)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        guard !bytes.isEmpty else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
    #endif
}
