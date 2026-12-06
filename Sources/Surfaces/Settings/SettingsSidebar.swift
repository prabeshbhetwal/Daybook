import SwiftUI

/// The twelve logical sections keep control ownership precise; seven pages make
/// the native sheet small enough to read without a second, unreachable pane.
/// A setting lives on the page named for what it changes: how a session runs is
/// Sessions, what Daybook keeps and reads is Privacy & Data, and every way
/// Daybook looks, sounds or sits on the Mac is General.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case sessions
    case activities
    case away
    case breaks
    case privacy
    case about
    case labs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .sessions: return "Sessions"
        case .activities: return "Activities"
        case .away: return "Away"
        case .breaks: return "Breaks"
        case .privacy: return "Privacy & Data"
        case .about: return "About & Updates"
        case .labs: return "Labs"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .sessions: return "target"
        case .activities: return "app.badge.checkmark"
        case .away: return "moon.zzz"
        case .breaks: return "cup.and.saucer"
        case .privacy: return "lock.shield"
        case .about: return "arrow.down.circle"
        case .labs: return "flask"
        }
    }

    /// The colour of the page's sidebar icon: the system's own way of
    /// telling settings pages apart at a glance.
    var hue: WorkTypeHue {
        switch self {
        case .general: return .grey
        case .sessions: return .blue
        case .activities: return .purple
        case .away: return .indigo
        case .breaks: return .pink
        case .privacy: return .green
        case .about: return .teal
        case .labs: return .yellow
        }
    }

    /// The glyph drawn on the page's tile. White reaches 3:1 only on the
    /// darker hues; on grey, orange and green it fell to 2 to 2.9:1, so those
    /// take a near-black glyph.
    var glyphColour: Color {
        [.grey, .green, .teal, .pink, .yellow].contains(hue) ? Color(white: 0.06) : .white
    }

    /// The page `delta` rows away in `pages`, or nil past either end: a
    /// sidebar stops at its first and last page rather than wrapping.
    func neighbour(in pages: [SettingsPage], by delta: Int) -> SettingsPage? {
        guard let index = pages.firstIndex(of: self), pages.indices.contains(index + delta) else { return nil }
        return pages[index + delta]
    }

    var sections: [SettingsSection] {
        switch self {
        case .general: return [.general, .appearance]
        case .sessions: return [.focus, .categories, .automatic]
        case .activities: return [.appCategories, .activities]
        case .away: return [.away]
        case .breaks: return [.breaks]
        case .privacy: return [.tracking, .data]
        case .about: return [.updates, .advanced]
        case .labs: return [.labs]
        }
    }

    init(section: SettingsSection) {
        switch section {
        case .general, .appearance: self = .general
        case .focus, .categories, .automatic: self = .sessions
        case .activities, .appCategories: self = .activities
        case .away: self = .away
        case .breaks: self = .breaks
        case .tracking, .data: self = .privacy
        case .updates, .advanced: self = .about
        case .labs: self = .labs
        }
    }

    static func matching(_ query: String) -> [SettingsPage] {
        let matchingSections = Set(SettingsSection.matching(query))
        return allCases.filter { !$0.sections.filter(matchingSections.contains).isEmpty }
    }

    func sections(matching query: String) -> [SettingsSection] {
        let matchingSections = Set(SettingsSection.matching(query))
        return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? sections
            : sections.filter(matchingSections.contains)
    }
}

extension SettingsSection {
    var title: String {
        switch self {
        case .general: return "General"
        case .focus: return "Sessions"
        case .categories: return "Categories"
        case .away: return "Away"
        case .breaks: return "Breaks"
        case .automatic: return "Automatic sessions"
        case .activities: return "Activity rules"
        case .appCategories: return "App categories"
        case .tracking: return "Recording"
        case .appearance: return "Appearance"
        case .data: return "Privacy and data"
        case .updates: return "Updates"
        case .advanced: return "Advanced"
        case .labs: return "Labs"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .focus: return "target"
        case .categories: return "tag"
        case .away: return "moon.zzz"
        case .breaks: return "cup.and.saucer"
        case .automatic: return "wand.and.stars"
        case .activities: return "app.badge.checkmark"
        case .appCategories: return "square.grid.2x2"
        case .tracking: return "rectangle.stack.badge.play"
        case .appearance: return "circle.lefthalf.filled"
        case .data: return "lock.shield"
        case .updates: return "arrow.down.circle"
        case .advanced: return "wrench.and.screwdriver"
        case .labs: return "flask"
        }
    }

    /// Literal labels used by visible controls. Search does not promise a
    /// preference that cannot be reached from the page it returns.
    var controlLabels: [String] {
        switch self {
        case .general: return ["Open at login", "Show the icon in the menu bar",
                               "Show the session time in the menu bar", "Dock icon", "Keyboard",
                               "Start or end a session from any app", "Confirmations",
                               "Ask before changing how a break counts", "Ask before removing a session",
                               "Ask Daybook", "Show Ask in the toolbar", "Open Ask", "Open Ask in",
                               "Haptic feedback", "Strength", "Style", "Length", "Try haptic feedback",
                               "Permissions"]
        case .focus: return ["Daily goal", "Daily goals", "Add Goal", "App limit", "Usual pace compares with",
                             "Streak counts a day after", "Celebrate milestones", "New sessions start as",
                             "Suggest activities from", "Keep sessions longer than", "Offer to continue for"]
        case .categories: return ["Categories", "New Category", "Category name", "Icon", "Colour", "Retire", "Restore",
                                  "Remind me to take breaks during this category", "Counts while watching", "Reset to Default",
                                  "Let AI assign categories to automatic sessions"]
        case .away:
            return ["Pause after no input for", "Ask me after", "Stop session after",
                    "Full-screen prompt after", "Agent at work", "Unattended agent time counts for",
                    "Notice apps working for you by themselves",
                    "Let your agent tell Daybook when it works"]
        case .breaks:
            return ["Remind me to take breaks", "Rhythm", "Work", "Break", "Long break every", "Long break length",
                    "Weekday plan", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
                    "Usual rhythm", "No reminders", "Overrides", "Today", "This week", "This month", "Dates",
                    "Working hours", "Eyes", "Long-stretch guard", "Guard comes after",
                    "Play a sound when a break is over", "Show break countdown in the menu bar"]
        case .automatic:
            return ["Guess sessions from the app in front", "Stop a paused automatic session after"]
        case .activities:
            return ["Use my activity rules", "Activity rules", "New Rule", "Activity name",
                    "Start after", "Use this rule", "Running now", "All apps", "Add App…", "Delete Rule"]
        case .appCategories:
            return ["App categories", "Search apps", "Recently used", "Changed by you", "All apps",
                    "Use Daybook's choice"] + AppPurpose.allCases.map(\.displayName)
        case .tracking: return ["Record app use"]
        case .appearance:
            return ["Appearance", "Interface density", "Zoom", "Show Story timestamps",
                    "Expand entry details by default", "Fold quiet stretches after",
                    "Apps shown in a card", "Recent app visits"]
        case .data:
            // The upgrade copy's row may be absent, so it is not listed; on-device AI only where it shows.
            return ["Privacy", "Storage", "Backups", "Back up automatically",
                    "Back up to", "Keep automatic backups", "Last backup", "Next backup", "Back Up Now",
                    "Show Backups", "Reveal Data Folder", "Site signal", "Read the kind of site in the front browser tab",
                    "Remember sites"] + (ModelGate.modelAvailable ? ["Use on-device AI"] : [])
        case .updates: return ["Check for updates automatically", "How often", "When an update is found",
                               "Check for Updates"]
        case .advanced: return ["Version", "Build", "Recovery", "App use measured precisely since"]
        case .labs: return ["Labs", "Hand off to agent"]
        }
    }

    var mutableControlKeys: [SettingsControlKey] {
        switch self {
        case .general: return [.openAtLogin, .menuBarIcon, .menuBarTime, .dockIcon, .confirmations, .askButton,
                              .askPlacement, .haptics, .hapticStrength, .hapticStyle, .hapticDuration]
        case .focus: return [.dailyGoal, .paceWindow, .suggestionWindow, .streakMinimum, .rewards, .defaultCategory,
                             .minimumSession, .continueWindow]
        case .categories: return [.categories]
        case .away: return [.idlePause, .breakThreshold, .longAwayCap, .fullPromptAfter, .agentQuiet,
                            .agentLimit, .appsAtWork]
        case .breaks: return [.reminders, .breakRhythm, .breakWeekdays, .breakOverrides, .workingHours, .breakEyes,
                              .breakGuard, .breakOverSound, .menuBarShowsBreakCountdown]
        case .automatic: return [.automaticSessions, .automaticGap]
        case .activities: return [.activityRuleAutomation, .activityRules]
        case .appCategories: return [.appCategories]
        case .tracking: return [.usageRecording]
        case .appearance: return [.appearance, .density, .zoom, .timelineLabels, .entryDetails, .quietFold, .railApps,
                                   .sessionsPerApp]
        case .updates: return [.updateChecks, .updateFrequency, .updateInstall]
        case .data: return [.appleIntelligence, .backupSchedule, .backupDestination, .backupRetention]
        case .advanced: return []
        case .labs: return [.handOff]
        }
    }

    static func matching(_ query: String) -> [SettingsSection] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return allCases }
        return allCases.filter { section in
            ([section.title] + section.controlLabels + section.mutableControlKeys.flatMap(\.searchTerms)).contains {
                $0.localizedCaseInsensitiveContains(needle)
            }
        }
    }
}

extension SettingsControlKey {
    /// Other words for a row, besides the label its control shows (that one is
    /// in `controlLabels`). Search matches them; no control displays them.
    var searchTerms: [String] {
        switch self {
        case .zoom: return ["Text size", "Bigger", "Smaller", "Scale"]
        case .haptics: return ["MX Master 4", "Mouse", "Trackpad", "Input Monitoring", "Vibration", "Permissions"]
        case .hapticStrength: return ["Subtle", "Balanced", "Strong", "Intensity", "Haptic"]
        case .hapticStyle: return ["Single tap", "Double tap", "Long roll", "Pattern", "Haptic"]
        case .hapticDuration: return ["Short", "Medium", "Long", "Duration", "Haptic"]
        case .confirmations: return ["Don't ask again", "Warnings", "Dialogs"]
        case .agentQuiet: return ["AI", "Agent", "Claude", "Codex", "Cursor", "Gemini", "Antigravity", "Hooks",
                                   "Render", "Export", "Build", "Track separately", "Count with my time"]
        case .agentLimit: return ["Unattended", "Agent limit", "No limit"]
        case .handOff: return ["Experimental", "Agent", "Step back", "Cloud task", "Hand off"]
        case .breakRhythm: return BreakPreset.allCases.map(\.title)
        case .backupSchedule: return ["iCloud", "Schedule", "Copy"]
        case .backupDestination: return ["iCloud Drive", "Folder", "External disk"]
        // Rows say "on-device AI"; Apple's name for its model still finds them.
        case .askButton: return ["Apple Intelligence", "On-device AI", "Question", "Command-K", "Sparkles", // name: Apple's
                                 "Assistant"]
        case .appleIntelligence: return ["Apple Intelligence"] // name: Apple's
        case .askPlacement: return ["Side panel", "Sheet", "Sidebar", "Inspector", "Panel"]
        case .appCategories: return ["Coding", "AI", "Browser", "Messaging", "Communication", "Research", "Media",
                                     "Utility", "Purpose", "Kind of work"]
        default: return []
        }
    }
}

/// The pages down the left, the way System Settings and Xcode list theirs: a
/// tinted icon and a name per row, the open page held. One navigation
/// surface, so search sits above it rather than beside a second one.
struct SettingsSidebarList: View {
    let pages: [SettingsPage]
    @Binding var selected: SettingsPage
    @FocusState private var focused: SettingsPage?

    var body: some View {
        VStack(alignment: .leading, spacing: 2.zoomed) {
            ForEach(pages) { page in
                Button { selected = page } label: {
                    HStack(spacing: Tokens.Space.s) {
                        Image(systemName: page.symbol)
                            .font(Tokens.Typography.label)
                            .foregroundStyle(page.glyphColour)
                            .frame(width: 24.zoomed, height: 24.zoomed)
                            .background(Tokens.Palette.hue(page.hue),
                                        in: RoundedRectangle(cornerRadius: 6.zoomed, style: .continuous))
                            .accessibilityHidden(true)
                        Text(page.title)
                            .font(Tokens.Typography.control.weight(selected == page ? .semibold : .regular))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Tokens.Space.s)
                    .frame(maxWidth: .infinity, minHeight: 34.zoomed, alignment: .leading)
                    .background(selected == page ? Tokens.Colour.focus.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
                    // Keyboard focus follows the row's own rounded shape. The
                    // system ring is a square drawn around the button, and it
                    // sat over the selected row like a broken outline.
                    .keyboardFocusRing(focused == page, cornerRadius: Tokens.Radius.well)
                    .contentShape(Rectangle())
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
                .focusEffectDisabled()
                .focused($focused, equals: page)
                // The trait says "selected"; words in the label said it twice.
                .accessibilityLabel(page.title)
                .accessibilityAddTraits(selected == page ? .isSelected : [])
            }
        }
        // Up and down arrows move between pages from a focused row, as in a
        // native sidebar, and the focus follows the page.
        .onMoveCommand { direction in
            let delta: Int
            switch direction {
            case .up: delta = -1
            case .down: delta = 1
            default: return
            }
            guard let next = (focused ?? selected).neighbour(in: pages, by: delta) else { return }
            selected = next
            focused = next
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings pages")
    }
}
