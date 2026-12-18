import Foundation
import SwiftUI
import AppKit

/// Settings reads the same to a keyboard, a screen reader and a low-vision
/// reader as it does to the eye. These break if a refused value is quietly
/// accepted, the sidebar's arrows wrap or skip, a page tile's glyph falls
/// under 3:1, or a renamed row can no longer be searched for.
enum SettingsAccessibilityChecks {
    static let tests: [(String, () -> [String])] = [
        ("A custom number of minutes is refused outside 1 to 1,440 or when not whole", customMinutes),
        ("Settings sidebar arrows move one page and stop at either end", sidebarNeighbours),
        ("Every Settings page tile's glyph reaches 3:1 in light and dark", tileGlyphContrast),
        ("Settings search finds the plainly worded rows by their new names", plainWordsSearch),
        ("An archive that needed nothing says so plainly", plainRecovery),
        ("Settings says why the global shortcut is off, and lists the Session keys it answers to",
         keyboardPanel),
        ("A tour left by a quit can be continued at its chapter, and one that ended cannot",
         interruptedTour)
    ]

    private static func interruptedTour() -> [String] {
        MainActor.assumeIsolated {
            var failures: [String] = []
            let suite = "com.prabesh.daybook.interrupted-tour.\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let store = PersistenceStore(defaults: defaults)
            var resumed: FirstRunChapter?
            let settings = SettingsModel(store: store, isTrackingEnabled: true, onChange: {},
                                         onTrackingChanged: { _ in }, replayWelcome: {},
                                         resumeWelcome: { resumed = $0 })
            if settings.interruptedWelcomeChapter != nil {
                failures.append("a Mac that never left a tour was offered to continue one")
            }
            store.welcomeLeftAt = .macSaw
            if settings.interruptedWelcomeChapter != .macSaw {
                failures.append("the chapter a tour was left on was not remembered")
            }
            settings.resumeWelcome()
            if resumed != .macSaw { failures.append("Continue did not start at the chapter left on") }
            let coach = FirstRunCoach()
            coach.begin(at: .macSaw)
            if coach.progress?.chapter != .macSaw || coach.progress?.card != 0 {
                failures.append("the tour did not open at the start of the remembered chapter")
            }
            store.welcomeLeftAt = nil
            if settings.interruptedWelcomeChapter != nil {
                failures.append("a tour that ended was still offered to continue")
            }
            return failures
        }
    }

    private static func keyboardPanel() -> [String] {
        var failures: [String] = []
        let statuses: [HotKeyMonitor.Status] = [.registered, .yieldedToVoiceOver, .unavailable, .off]
        let details = statuses.map { SettingsGroups.globalShortcutDetail($0) }
        if Set(details).count != statuses.count {
            failures.append("two shortcut states read the same: \(details)")
        }
        if !SettingsGroups.globalShortcutDetail(.yieldedToVoiceOver).contains("VoiceOver") {
            failures.append("the VoiceOver state does not say VoiceOver has the keys")
        }
        if !SettingsGroups.globalShortcutDetail(.unavailable).contains("Another app") {
            failures.append("the taken state does not say another app has the keys")
        }
        let listed = Set(SettingsGroups.windowKeys.map(\.keys))
        for shortcut in [SessionShortcut.start, .pauseOrResume, .stepAway, .takeBreak, .stop]
            where !listed.contains(shortcut.glyphs) {
            failures.append("\(shortcut.glyphs) answers a Session command but is not listed")
        }
        for commandKey in ["⌘F", "⌘K"] where !listed.contains(commandKey) {
            failures.append("\(commandKey) answers a Navigate menu command but is not listed")
        }
        for zoomKey in ["⌘+", "⌘−", "⌘0"] where !listed.contains(zoomKey) {
            failures.append("\(zoomKey) answers a View menu zoom command but is not listed")
        }
        for dayKey in ["⌘J", "⌥⌘←", "⌥⌘→"] where !listed.contains(dayKey) {
            failures.append("\(dayKey) answers a Navigate menu command but is not listed")
        }
        // The column and the label font scale together, so fitting at 100%
        // is fitting at every zoom.
        let font = NSFont.monospacedDigitSystemFont(
            ofSize: Tokens.Typography.Role.label.baseSize, weight: .semibold)
        for entry in SettingsGroups.windowKeys {
            let width = NSAttributedString(string: entry.keys, attributes: [.font: font]).size().width
            if width > CGFloat(SettingsGroups.keyColumnWidth) {
                failures.append("\(entry.keys) is \(width) pt wide, past the \(SettingsGroups.keyColumnWidth) pt key column")
            }
        }
        if SettingsSection.matching("Keyboard") != [.keyboard] {
            failures.append("searching Keyboard does not find the Keyboard page's panel")
        }
        return failures
    }

    private static func customMinutes() -> [String] {
        var failures: [String] = []
        for (text, expected) in [("1", 1), ("1440", 1_440), (" 30 ", 30)] {
            if ThresholdControl.minutes(from: text) != expected {
                failures.append("\"\(text)\" was not read as \(expected) minutes")
            }
        }
        for text in ["0", "1441", "2.5", "", "abc", "-5", "1,440"] {
            if let minutes = ThresholdControl.minutes(from: text) {
                failures.append("\"\(text)\" was accepted as \(minutes) minutes")
            }
        }
        if !ThresholdControl.rejection.contains("1,440") {
            failures.append("the refusal no longer states the accepted range")
        }
        return failures
    }

    private static func sidebarNeighbours() -> [String] {
        MainActor.assumeIsolated {
            var failures: [String] = []
            let all = SettingsPage.allCases
            if SettingsPage.general.neighbour(in: all, by: -1) != nil {
                failures.append("up from the first page wrapped or moved")
            }
            if all.last?.neighbour(in: all, by: 1) != nil {
                failures.append("down from the last page wrapped or moved")
            }
            if SettingsPage.general.neighbour(in: all, by: 1) != .appearance {
                failures.append("down from General did not open Appearance")
            }
            // A search that hides pages moves between the pages still listed.
            let filtered: [SettingsPage] = [.general, .breaks, .privacy]
            if SettingsPage.breaks.neighbour(in: filtered, by: -1) != .general
                || SettingsPage.breaks.neighbour(in: filtered, by: 1) != .privacy {
                failures.append("arrows moved to a page the search had hidden")
            }
            if SettingsPage.sessions.neighbour(in: filtered, by: 1) != nil {
                failures.append("a page missing from the list still had a neighbour")
            }
            if SettingsSidebarList.rowAccessibilityLabel(for: .general, matchCount: 0) != "General"
                || SettingsSidebarList.rowAccessibilityLabel(for: .appearance, matchCount: 2) != "Appearance, 2 matches" {
                failures.append("Settings sidebar row accessibility labels changed unexpectedly")
            }
            if SettingsSidebarList.collapsedTooltip(for: .appearance, matchCount: 0) != "Appearance"
                || SettingsSidebarList.collapsedTooltip(for: .appearance, matchCount: 1) != "Appearance (1 match)"
                || SettingsSidebarList.collapsedTooltip(for: .appearance, matchCount: 3) != "Appearance (3 matches)" {
                failures.append("Collapsed icon rail tooltips did not identify pages and match counts cleanly")
            }
            if SettingsSidebarList.footerAccessibilityLabel(appVersion: "1.14.0") != "Daybook version 1.14.0"
                || SettingsSidebarList.footerAccessibilityLabel(appVersion: "") != "Daybook" {
                failures.append("Settings sidebar footer accessibility label changed unexpectedly")
            }
            if SettingsView.sidebarToggleHelp(collapsed: false) != "Collapse Sidebar"
                || SettingsView.sidebarToggleHelp(collapsed: true) != "Expand Sidebar"
                || SettingsView.sidebarToggleAccessibilityLabel(collapsed: false) != "Collapse sidebar"
                || SettingsView.sidebarToggleAccessibilityLabel(collapsed: true) != "Expand sidebar" {
                failures.append("Settings sidebar collapse/expand button labels or tooltips did not match rail semantics")
            }
            return failures
        }
    }

    private static func tileGlyphContrast() -> [String] {
        var failures: [String] = []
        for page in SettingsPage.allCases {
            for dark in [false, true] {
                guard let tile = srgb(Tokens.Palette.hue(page.hue), dark: dark),
                      let glyph = srgb(page.glyphColour, dark: dark) else {
                    failures.append("\(page.title) tile colours could not be resolved")
                    continue
                }
                let ratio = contrast(tile, glyph)
                if ratio < 3 {
                    failures.append("\(page.title) glyph is \(String(format: "%.2f", ratio)):1 in "
                                    + (dark ? "dark" : "light"))
                }
            }
        }
        return failures
    }

    private static func plainWordsSearch() -> [String] {
        var failures: [String] = []
        let expectations: [(String, SettingsPage)] = [
            ("Guess sessions", .automation),
            ("paused automatic session", .automation),
            ("measured precisely", .about),
            ("backup", .privacy)
        ]
        for (query, page) in expectations where SettingsPage.matching(query) != [page] {
            failures.append("searching \"\(query)\" returned \(SettingsPage.matching(query).map(\.title))")
        }
        let jargon = SettingsSection.allCases.flatMap(\.controlLabels).filter {
            $0.localizedCaseInsensitiveContains("legacy") || $0.localizedCaseInsensitiveContains("epoch")
        }
        if !jargon.isEmpty { failures.append("search still lists \(jargon)") }
        return failures
    }

    private static func plainRecovery() -> [String] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-settings-a11y-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let summary = SettingsDiagnostics.live(usage: AppUsageArchive(directory: directory, now: { now }),
                                               sessions: SessionArchive(directory: directory, now: { now }),
                                               dataDirectory: directory).recoverySummary
        return summary == "Nothing needed recovering."
            ? [] : ["a clean archive's recovery reads: \(summary)"]
    }

    // MARK: - Colour

    private static func srgb(_ colour: Color, dark: Bool) -> (Double, Double, Double)? {
        let resolved = NSColor(colour)
        var result: (Double, Double, Double)?
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            if let rgb = resolved.usingColorSpace(.sRGB) {
                result = (Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent))
            }
        }
        return result
    }

    private static func contrast(_ first: (Double, Double, Double), _ second: (Double, Double, Double)) -> Double {
        func channel(_ value: Double) -> Double {
            value <= 0.040_45 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        func luminance(_ rgb: (Double, Double, Double)) -> Double {
            0.2126 * channel(rgb.0) + 0.7152 * channel(rgb.1) + 0.0722 * channel(rgb.2)
        }
        let values = [luminance(first), luminance(second)].sorted()
        return (values[1] + 0.05) / (values[0] + 0.05)
    }
}
