import SwiftUI

/// Sidebar groups in Tessera's clean System Settings organisation.
enum SettingsSidebarGroup: String, CaseIterable, Identifiable {
    case app
    case focus
    case intelligence
    case presentation
    case daybook

    var id: String { rawValue }

    var title: String {
        switch self {
        case .app: return "App"
        case .focus: return "Focus"
        case .intelligence: return "Intelligence"
        case .presentation: return "Presentation"
        case .daybook: return "Daybook"
        }
    }

    var pages: [SettingsPage] {
        switch self {
        case .app: return [.general, .permissions, .keyboard, .haptics]
        case .focus: return [.sessions, .categories, .automation, .appCategories, .away, .breaks, .pomodoro]
        case .intelligence: return [.aiAgents]
        case .presentation: return [.appearance, .story]
        case .daybook: return [.privacy, .updates, .labs, .about]
        }
    }
}

/// Focused Settings pages grouped down the floating sidebar.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case permissions
    case keyboard
    case haptics
    case sessions
    case categories
    case automation
    case appCategories
    case away
    case breaks
    case pomodoro
    case aiAgents
    case appearance
    case story
    case privacy
    case updates
    case labs
    case about

    var id: String { rawValue }

    var group: SettingsSidebarGroup {
        switch self {
        case .general, .permissions, .keyboard, .haptics: return .app
        case .sessions, .categories, .automation, .appCategories, .away, .breaks, .pomodoro: return .focus
        case .aiAgents: return .intelligence
        case .appearance, .story: return .presentation
        case .privacy, .updates, .labs, .about: return .daybook
        }
    }

    var title: String {
        switch self {
        case .general: return "General"
        case .permissions: return "Permissions"
        case .keyboard: return "Keyboard"
        case .haptics: return "Haptics"
        case .sessions: return "Sessions & Goals"
        case .categories: return "Categories"
        case .automation: return "Automation"
        case .appCategories: return "App Categories"
        case .away: return "Away"
        case .breaks: return "Breaks"
        case .pomodoro: return "Pomodoro"
        case .aiAgents: return "AI & Agents"
        case .appearance: return "Appearance"
        case .story: return "Story & History"
        case .privacy: return "Privacy & Data"
        case .updates: return "Updates"
        case .labs: return "Labs"
        case .about: return "About"
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "Startup, menu bar, Dock and confirmations."
        case .permissions: return "Optional macOS access for haptics, dictation and login."
        case .keyboard: return "Global shortcut and window keyboard commands."
        case .haptics: return "Trackpad and MX Master 4 tactile feedback."
        case .sessions: return "Daily goals, streaks, pace and session behaviour."
        case .categories: return "Organise work types, colours and icons."
        case .automation: return "Start and pause sessions automatically from your apps."
        case .appCategories: return "Choose what kind of work each Mac app belongs to."
        case .away: return "How Daybook handles idle pauses and time away."
        case .breaks: return "Break rhythms, weekday plans, overrides and reminders."
        case .pomodoro: return "Countdown pacing, presets, menu bar layout and session behaviour."
        case .aiAgents: return "AI coding tools, agent time rules and on-device AI."
        case .appearance: return "Theme, interface density and zoom level."
        case .story: return "Timestamps, entry details and card layout."
        case .privacy: return "Recording, browser site signal, backups and local files."
        case .updates: return "Get new versions of Daybook."
        case .labs: return "Early features still being tried out."
        case .about: return "Version, build and local diagnostics."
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
        case .updates: return "arrow.down.circle"
        case .labs: return "flask"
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
        case .updates: return .teal
        case .labs: return .yellow
        case .about: return .red
        }
    }

    /// White reaches 3:1 only on darker hues; lighter hues take near-black.
    var glyphColour: Color {
        [.grey, .orange, .green, .teal, .pink, .yellow].contains(hue) ? Color(white: 0.06) : .white
    }

    var supportsRestoreDefaults: Bool {
        switch self {
        case .general, .keyboard, .haptics, .sessions, .automation, .away, .breaks, .pomodoro,
             .aiAgents, .appearance, .story, .updates, .labs:
            return true
        case .permissions, .categories, .appCategories, .privacy, .about:
            return false
        }
    }

    var restoreDefaultsMessage: String {
        switch self {
        case .automation:
            return "Resets automatic session switches and pause limits to defaults. Your saved activity rules stay untouched."
        case .aiAgents:
            return "Resets agent quiet policy, Ask placement and on-device AI switches. Connected AI coding tool configs stay untouched."
        case .sessions:
            return "Resets daily goal, streak, pace and session defaults. Your custom daily goals list and history stay untouched."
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
        case .aiAgents: return [.aiAgents]
        case .appearance: return [.appearance]
        case .story: return [.story]
        case .privacy: return [.tracking, .data]
        case .updates: return [.updates]
        case .labs: return [.labs]
        case .about: return [.advanced]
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
        case .aiAgents: self = .aiAgents
        case .appearance: self = .appearance
        case .story: self = .story
        case .tracking, .data: self = .privacy
        case .updates: self = .updates
        case .labs: self = .labs
        case .advanced: self = .about
        }
    }

    static func matching(_ query: String) -> [SettingsPage] {
        SettingsSearchEngine.matchingPages(query)
    }

    func sections(matching query: String) -> [SettingsSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sections }
        let matched = Set(SettingsSearchEngine.matchingSections(trimmed))
        return sections.filter(matched.contains)
    }
}
