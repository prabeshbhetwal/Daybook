import AppKit
import Darwin
import IOKit.pwr_mgt

/// Who is holding the display awake right now, read from powerd's public
/// assertion list: no permission involved, nothing about *what* is playing.
///
/// A visible (Dock) app holding it is something being watched — a video, a
/// call, a presentation; a browser playing a film holds exactly this ("Video
/// Wake Lock"). Anything else holding it is a keep-awake utility: menu bar apps
/// such as Amphetamine, Caffeine or KeepingYouAwake, and `caffeinate`. That is
/// the machine kept on, not a person in front of it, so it is never presence.
enum WatchDetector {
    struct Reading: Equatable {
        var watching = false
        var keptAwake = false
        /// The apps being watched. A call or a film uploads and decodes; that
        /// is watching, and must not read as work going on.
        var watchedApps: Set<String> = []
    }

    private static let displayTypes: Set<String> = [
        "NoDisplaySleepAssertion", "PreventUserIdleDisplaySleep"
    ]

    /// Generic Electron / Chromium power-save blocker assertion names that
    /// non-media apps (IDEs, chat apps, browsers) routinely hold while idle.
    private static let keepAwakeAssertNames: Set<String> = [
        "electron", "powersaveblocker"
    ]

    /// Explicit media-playback assertion substrings (browsers, WebKit, players)
    /// that indicate active video playback even if the user overrode the app's
    /// default purpose to coding or utility.
    private static let mediaAssertSubstrings: [String] = [
        "video wake lock", "playing video", "video playback", "media playback"
    ]

    /// Whether a regular (Dock) app holding a display-sleep assertion represents
    /// watching/attending (video, call, presentation) rather than a work tool or
    /// idle Electron app keeping the screen awake.
    static func classifiesAsWatching(bundleID: String?,
                                     assertNames: [String],
                                     overrides: [String: String] = [:]) -> Bool {
        if hasExplicitMediaAssertion(assertNames) {
            return true
        }
        // Check generic keep-awake assertion names before built-in purposes so
        // idle Slack/Discord/browser Electron powerSaveBlockers never count as
        // watching; explicit user media overrides still win.
        if isOnlyKeepAwakeAssertion(assertNames) {
            if let bundleID,
               let overridden = PurposeMap.override(for: bundleID, in: overrides) {
                return overridden.canBeWatched
            }
            return false
        }
        if let known = PurposeMap.knownPurpose(for: bundleID, activity: .passive, overrides: overrides) {
            return known.canBeWatched
        }
        return true
    }

    private static func hasExplicitMediaAssertion(_ assertNames: [String]) -> Bool {
        assertNames.contains { raw in
            let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return mediaAssertSubstrings.contains { lowered.contains($0) }
        }
    }

    private static func isOnlyKeepAwakeAssertion(_ assertNames: [String]) -> Bool {
        let trimmed = assertNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !trimmed.isEmpty else { return false }
        return trimmed.allSatisfy { keepAwakeAssertNames.contains($0) }
    }

    /// Classifies one process's display-sleep assertions into watching vs
    /// kept-awake. When `owningAppBundleID` is nil (for example when App
    /// Sandbox denies `proc_pidinfo` parent-PID traversal on a browser helper
    /// subprocess), explicit media-playback assertions ("Video Wake Lock",
    /// "Media Playback", etc.) still classify as watching and credit the
    /// frontmost regular application when it is watchable.
    static func classify(owningAppBundleID: String?,
                         assertNames: [String],
                         frontmostRegularBundleID: String?,
                         overrides: [String: String] = [:]) -> (watching: Bool, watchedBundleID: String?) {
        if let owningAppBundleID {
            let watching = classifiesAsWatching(bundleID: owningAppBundleID,
                                                assertNames: assertNames,
                                                overrides: overrides)
            return (watching, watching ? owningAppBundleID : nil)
        }
        // Sandbox-safe fallback when parent-PID lookup cannot resolve a browser
        // or media helper subprocess to its owning Dock application.
        if hasExplicitMediaAssertion(assertNames) {
            let credited: String?
            if let frontmost = frontmostRegularBundleID,
               PurposeMap.knownPurpose(for: frontmost, activity: .passive, overrides: overrides)?.canBeWatched != false {
                credited = frontmost
            } else {
                credited = nil
            }
            return (true, credited)
        }
        return (false, nil)
    }

    /// One process as `OwningApp` sees it.
    private static func processEntry(_ pid: Int32) -> ProcessInfoLite? {
        let app = NSRunningApplication(processIdentifier: pid)
        return ProcessInfoLite(pid: pid, parent: parentPID(of: pid), bundleID: app?.bundleIdentifier,
                               isRegularApp: app?.activationPolicy == .regular)
    }

    /// App Sandbox cannot walk to a parent, so there the resolver has only the
    /// process and its name.
    private static func parentPID(of pid: Int32) -> Int32? {
        #if MAS_BUILD
        return nil
        #else
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(info.pbi_ppid)
        #endif
    }

    static func read(overrides: [String: String] = [:]) -> Reading {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let byProcess = raw?.takeRetainedValue() as? [AnyHashable: Any] else { return Reading() }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let regularApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier)
        return reading(byProcess: byProcess,
                       ownPID: ProcessInfo.processInfo.processIdentifier,
                       lookup: processEntry,
                       regularApps: Set(regularApps),
                       frontmostRegularBundleID: frontmost?.activationPolicy == .regular
                           ? frontmost?.bundleIdentifier : nil,
                       overrides: overrides)
    }

    /// The reading for powerd's assertions, with every question about the
    /// running processes handed in.
    static func reading(byProcess: [AnyHashable: Any], ownPID: Int32,
                        lookup: (Int32) -> ProcessInfoLite?, regularApps: Set<String>,
                        frontmostRegularBundleID: String?,
                        overrides: [String: String] = [:]) -> Reading {
        var reading = Reading()
        for (key, value) in byProcess {
            guard let pid = (key as? NSNumber)?.int32Value ?? (key as? Int).map(Int32.init),
                  pid != ownPID,
                  let assertions = value as? [[String: Any]] else { continue }
            let matching = assertions.filter {
                displayTypes.contains(($0["AssertType"] as? String) ?? "")
            }
            guard !matching.isEmpty else { continue }
            let assertNames = matching.compactMap { $0["AssertName"] as? String }
            let owner = lookup(pid).flatMap {
                OwningApp.resolve($0, lookup: lookup, runningApps: regularApps)
            }
            let verdict = classify(owningAppBundleID: owner,
                                   assertNames: assertNames,
                                   frontmostRegularBundleID: frontmostRegularBundleID,
                                   overrides: overrides)
            if verdict.watching {
                reading.watching = true
                if let bundleID = verdict.watchedBundleID { reading.watchedApps.insert(bundleID) }
            } else {
                reading.keptAwake = true
            }
        }
        return reading
    }
}
