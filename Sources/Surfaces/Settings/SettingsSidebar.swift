import SwiftUI

/// Optional visual subcategory inside a top-level Settings sidebar group.
struct SettingsSidebarSubgroup: Identifiable, Equatable {
    let id: String
    let title: String?
    let pages: [SettingsPage]
}

/// Sidebar groups following native macOS Settings conventions:
/// App (with Appearance right after General) → Focus (Tracking / Rhythm) → Intelligence → Daybook (Permissions, Privacy, Updates).
enum SettingsSidebarGroup: String, CaseIterable, Identifiable {
    case app
    case focus
    case intelligence
    case daybook

    var id: String { rawValue }

    var title: String {
        switch self {
        case .app: return "App"
        case .focus: return "Focus"
        case .intelligence: return "Intelligence"
        case .daybook: return "Daybook"
        }
    }

    var subgroups: [SettingsSidebarSubgroup] {
        switch self {
        case .app:
            return [SettingsSidebarSubgroup(id: "app", title: nil,
                                            pages: [.general, .appearance, .story, .keyboard, .haptics])]
        case .focus:
            return [
                SettingsSidebarSubgroup(id: "focus.tracking", title: "Tracking",
                                        pages: [.sessions, .categories, .appCategories, .automation]),
                SettingsSidebarSubgroup(id: "focus.rhythm", title: "Rhythm",
                                        pages: [.away, .breaks, .pomodoro]),
            ]
        case .intelligence:
            return [SettingsSidebarSubgroup(id: "intelligence", title: nil,
                                            pages: [.aiAgents])]
        case .daybook:
            return [SettingsSidebarSubgroup(id: "daybook", title: nil,
                                            pages: [.permissions, .privacy, .about])]
        }
    }

    var pages: [SettingsPage] {
        subgroups.flatMap(\.pages)
    }
}

/// Focused Settings pages grouped down the floating sidebar.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case appearance
    case story
    case keyboard
    case haptics
    case sessions
    case categories
    case appCategories
    case automation
    case away
    case breaks
    case pomodoro
    case aiAgents
    case permissions
    case privacy
    case about

    var id: String { rawValue }

    var group: SettingsSidebarGroup {
        switch self {
        case .general, .appearance, .story, .keyboard, .haptics: return .app
        case .sessions, .categories, .appCategories, .automation, .away, .breaks, .pomodoro: return .focus
        case .aiAgents: return .intelligence
        case .permissions, .privacy, .about: return .daybook
        }
    }

    var title: String {
        switch self {
        case .general: return "General"
        case .permissions: return "Permissions"
        case .keyboard: return "Keyboard"
        case .haptics: return "Haptics"
        case .sessions: return "Sessions & Goals"
        case .categories: return "Session Categories"
        case .automation: return "Automation"
        case .appCategories: return "App Categories"
        case .away: return "Away"
        case .breaks: return "Breaks"
        case .pomodoro: return "Pomodoro"
        case .aiAgents: return "AI & Agents"
        case .appearance: return "Appearance"
        case .story: return "Story & History"
        case .privacy: return "Privacy & Data"
        case .about:
            #if MAS_BUILD
            return "About"
            #else
            return "About & Updates"
            #endif
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "Startup, menu bar, Dock and confirmations."
        case .permissions:
            #if MAS_BUILD
            return "Optional macOS access for dictation and login."
            #else
            return "Optional macOS access for haptics, dictation and login."
            #endif
        case .keyboard: return "Global shortcut and window keyboard commands."
        case .haptics:
            #if MAS_BUILD
            return "Force Touch trackpad tactile feedback."
            #else
            return "Trackpad and MX Master 4 tactile feedback."
            #endif
        case .sessions: return "Daily goals, streaks, pace and session behaviour."
        case .categories: return "Organise session types, colours, icons and daily goals."
        case .automation: return "Start and pause sessions automatically from your apps."
        case .appCategories: return "Create app categories and choose what kind of work each Mac app belongs to."
        case .away: return "How Daybook handles idle pauses and time away."
        case .breaks: return "Break rhythms, weekday plans, overrides and reminders."
        case .pomodoro: return "Countdown pacing, presets, menu bar layout and session behaviour."
        case .aiAgents:
            #if MAS_BUILD
            return "Agent time rules, on-device AI and agent hand-off."
            #else
            return "AI coding tools, agent time rules, on-device AI and agent hand-off."
            #endif
        case .appearance: return "Theme, interface density and zoom level."
        case .story: return "Timestamps, entry details and card layout."
        case .privacy:
            #if MAS_BUILD
            return "Recording, backups and local files."
            #else
            return "Recording, browser site signal, backups and local files."
            #endif
        case .about:
            #if MAS_BUILD
            return "Version, release notes, support and diagnostics."
            #else
            return "Updates, release notes, version and diagnostics."
            #endif
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .permissions: return "hand.raised"
        case .keyboard: return "command"
        case .haptics: return "waveform.path"
        case .sessions: return "target"
        case .categories: return "tag"
        case .automation: return "wand.and.stars"
        case .appCategories: return "square.grid.2x2"
        case .away: return "moon.zzz"
        case .breaks: return "cup.and.saucer"
        case .pomodoro: return "timer"
        case .aiAgents: return "sparkles"
        case .appearance: return "circle.lefthalf.filled"
        case .story: return "text.alignleft"
        case .privacy: return "lock.shield"
        case .about: return "info.circle"
        }
    }

    var hue: WorkTypeHue {
        switch self {
        case .general: return .grey
        case .permissions: return .blue
        case .keyboard: return .orange
        case .haptics: return .pink
        case .sessions: return .blue
        case .categories: return .purple
        case .automation: return .teal
        case .appCategories: return .indigo
        case .away: return .indigo
        case .breaks: return .green
        case .pomodoro: return .orange
        case .aiAgents: return .purple
        case .appearance: return .teal
        case .story: return .blue
        case .privacy: return .green
        case .about: return .teal
        }
    }

    /// White reaches 3:1 only on darker hues; lighter hues take near-black.
    var glyphColour: Color {
        [.grey, .orange, .green, .teal, .pink, .yellow].contains(hue) ? Color(white: 0.06) : .white
    }

    var supportsRestoreDefaults: Bool {
        switch self {
        case .general, .keyboard, .haptics, .sessions, .automation, .away, .breaks, .pomodoro,
             .aiAgents, .appearance, .story:
            return true
        case .about:
            #if MAS_BUILD
            return false
            #else
            return true
            #endif
        case .permissions, .categories, .appCategories, .privacy:
            return false
        }
    }

    var restoreDefaultsMessage: String {
        switch self {
        case .automation:
            return "Resets automatic session switches and pause limits to defaults. Your saved activity rules stay untouched."
        case .aiAgents:
            #if MAS_BUILD
            return "Resets agent quiet policy, Ask placement, on-device AI and agent hand-off."
            #else
            return "Resets agent quiet policy, Ask placement, on-device AI and agent hand-off. Connected AI coding tool configs stay untouched."
            #endif
        case .sessions:
            return "Resets daily goal, streak, pace and session defaults. Your custom daily goals list and history stay untouched."
        case .about:
            return "Resets automatic update preferences back to Daybook's default values."
        default:
            return "Resets every setting on \(title) back to Daybook's default values."
        }
    }

    func neighbour(in pages: [SettingsPage], by delta: Int) -> SettingsPage? {
        guard let index = pages.firstIndex(of: self), pages.indices.contains(index + delta) else { return nil }
        return pages[index + delta]
    }

    var sections: [SettingsSection] {
        switch self {
        case .general: return [.general]
        case .permissions: return [.permissions]
        case .keyboard: return [.keyboard]
        case .haptics: return [.haptics]
        case .sessions: return [.focus]
        case .categories: return [.categories]
        case .automation: return [.automatic, .activities]
        case .appCategories: return [.appCategories]
        case .away: return [.away]
        case .breaks: return [.breaks]
        case .pomodoro: return [.pomodoro]
        case .aiAgents: return [.aiAgents, .labs]
        case .appearance: return [.appearance]
        case .story: return [.story]
        case .privacy: return [.tracking, .data]
        case .about: return [.updates, .advanced]
        }
    }

    init(section: SettingsSection) {
        switch section {
        case .general: self = .general
        case .permissions: self = .permissions
        case .keyboard: self = .keyboard
        case .haptics: self = .haptics
        case .focus: self = .sessions
        case .categories: self = .categories
        case .automatic, .activities: self = .automation
        case .appCategories: self = .appCategories
        case .away: self = .away
        case .breaks: self = .breaks
        case .pomodoro: self = .pomodoro
        case .aiAgents, .labs: self = .aiAgents
        case .appearance: self = .appearance
        case .story: self = .story
        case .tracking, .data: self = .privacy
        case .updates, .advanced: self = .about
        }
    }

    static func matching(_ query: String,
                         siteSignalAvailable: Bool = SettingsSearchEngine.currentSiteSignalAvailable) -> [SettingsPage] {
        SettingsSearchEngine.matchingPages(query, siteSignalAvailable: siteSignalAvailable)
    }

    func sections(matching query: String) -> [SettingsSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sections }
        let matched = Set(SettingsSearchEngine.matchingSections(trimmed))
        return sections.filter(matched.contains)
    }
}
