import AppKit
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
    /// non-media apps routinely hold while idle.
    private static let keepAwakeAssertNames: Set<String> = [
        "electron", "powersaveblocker"
    ]

    /// Whether a regular (Dock) app holding a display-sleep assertion represents
    /// watching/attending (video, call, presentation) rather than a work tool
    /// keeping the screen awake (such as Antigravity, VS Code, or Cursor holding
    /// an `"Electron"` `NoDisplaySleepAssertion`).
    static func classifiesAsWatching(bundleID: String?,
                                     assertNames: [String],
                                     overrides: [String: String] = [:]) -> Bool {
        guard let bundleID, !bundleID.isEmpty else {
            return !isOnlyKeepAwakeAssertion(assertNames)
        }
        let knownPurpose: AppPurpose?
        if let override = PurposeMap.override(for: bundleID, in: overrides) {
            knownPurpose = override
        } else if let rule = PurposeMap.rule(for: bundleID) {
            switch rule {
            case .fixed(let purpose): knownPurpose = purpose
            case .ambiguous(_, let passive): knownPurpose = passive
            }
        } else {
            knownPurpose = PurposeMap.categoryFallback(PurposeMap.declaredCategory(bundleID))
        }
        if let knownPurpose {
            return knownPurpose.canBeWatched
        }
        return !isOnlyKeepAwakeAssertion(assertNames)
    }

    private static func isOnlyKeepAwakeAssertion(_ assertNames: [String]) -> Bool {
        let trimmed = assertNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !trimmed.isEmpty else { return false }
        return trimmed.allSatisfy { keepAwakeAssertNames.contains($0) }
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
            let app = NSRunningApplication(processIdentifier: pid)
            if app?.activationPolicy == .regular,
               classifiesAsWatching(bundleID: app?.bundleIdentifier,
                                    assertNames: assertNames,
                                    overrides: overrides) {
                reading.watching = true
                if let bundleID = app?.bundleIdentifier { reading.watchedApps.insert(bundleID) }
            } else {
                reading.keptAwake = true
            }
        }
        return reading
    }
}
