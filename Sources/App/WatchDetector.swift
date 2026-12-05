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
            if let bundleID, let raw = overrides[bundleID],
               let overridden = AppPurpose(rawValue: raw) {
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

    /// Resolves a process (or a WebKit/Chromium helper subprocess) to its
    /// owning regular Dock application, walking up `pbi_ppid` when needed.
    private static func owningRegularApp(for pid: Int32) -> NSRunningApplication? {
        var current = pid
        for _ in 0..<16 {
            if let app = NSRunningApplication(processIdentifier: current),
               app.activationPolicy == .regular {
                return app
            }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
            let parent = Int32(info.pbi_ppid)
            if parent <= 1 || parent == current { break }
            current = parent
        }
        return nil
    }

    static func read(overrides: [String: String] = [:]) -> Reading {
        var reading = Reading()
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let byProcess = raw?.takeRetainedValue() as? [AnyHashable: Any] else { return reading }
        let own = ProcessInfo.processInfo.processIdentifier
        for (key, value) in byProcess {
            guard let pid = (key as? NSNumber)?.int32Value ?? (key as? Int).map(Int32.init),
                  pid != own,
                  let assertions = value as? [[String: Any]] else { continue }
            let matching = assertions.filter {
                displayTypes.contains(($0["AssertType"] as? String) ?? "")
            }
            guard !matching.isEmpty else { continue }
            let assertNames = matching.compactMap { $0["AssertName"] as? String }
            if let app = owningRegularApp(for: pid),
               classifiesAsWatching(bundleID: app.bundleIdentifier,
                                    assertNames: assertNames,
                                    overrides: overrides) {
                reading.watching = true
                if let bundleID = app.bundleIdentifier { reading.watchedApps.insert(bundleID) }
            } else {
                reading.keptAwake = true
            }
        }
        return reading
    }
}
