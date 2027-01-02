import SwiftUI
import AppKit

enum SnapshotScenario: String, CaseIterable, Identifiable, Hashable {
    case focusFirstRun, focusRunning, focusPaused, focusAwaitingDecision, focusSaveFailure, focusAutomatic, focusOnBreak
    case focusAgentLane, focusWaitingAgents
    case todayHistory, todayHistoryExpanded
    case reviewHistorySelection, historySession, historySearch, historyApp, historySparse
    case historyFrontMonths, historyFrontYears, historyFrontMonth
    case insightsEnough, insightsEmpty, awardsEarned, awardsEmpty, awardsOpened, awardsOLED
    case askEmpty, askAnswered, askFailed, askStopped, askGoals, askPanelStory, askPanelHistory, askPanelGoals
    case reviewNotesHistory, storyDay, storyDayEntry
    case storyShape, storyMeeting, storyLive, storyAgents, storyAgentsBusy, storyAgentsBusyOpen
    case storyDecision, storyReport, storyNameSuggestion, storyNameSuggestionEarlier
    case welcomeOpening, welcomeStep
    case settingsGeneral, settingsFocus, settingsCategories, settingsAway, settingsBreaks, settingsPomodoro, settingsAutomatic
    case settingsActivityRules, settingsAppCategories, settingsTracking, settingsAppearance, settingsData, settingsUpdates, settingsAdvanced
    case activityRuleAmbiguity, activityRuleAutomatic
    case awayQuick, awayFull, awayQuickFailure, awayFullFailure, rewardEarned, settingsHelp, storyPhases
    case storyOrigin, storySplit, storyAI
    case focusHandedOff, settingsLabs
    case settingsPermissions, settingsKeyboard, settingsHaptics, settingsAIAgents, settingsStory

    case workPatterns, workPatternsDetails, workPatternsSparse, dailyReview, projects, agentHistory, syncAndSharing
    case storyArrangeCards, storyBriefing, workPatternsEmpty, historyRail
    case storyArrangeHeld, storyGoalDetail, storyAppDetail
    case storyDayMidday, storyDayEvening, dailyReviewPast, dailyReviewSparse, dailyReviewNarrow
    case projectHistoryDetail, projectsEmpty, projectSuggestions, agentHistoryWeek, agentHistoryQuarter, agentHistoryEmpty
    case finishLineRibbon, finishLineQuiet, finishLineMoment, finishLineReview, finishLineMorning
    case focusParking, focusParked, focusParkedMultiple
    case beforeMeetingSuggestion, beforeMeetingFreeTimeOnly, beforeMeetingRunningSoon, beforeMeetingSettingsDenied
    case beforeMeetingSettingsCalendars, beforeMeetingPomodoro
    case meetingUnderWay, meetingAway, meetingAwayFull, meetingGoalPlan
    case reviewTomorrowCalendar, rhythmUpcomingMeetings
    case whatsNew

    var id: String { rawValue }

    var title: String {
        switch self {
        case .workPatterns: return "Insights — recorded work patterns"
        case .workPatternsDetails: return "Insights — comparisons and experiment"
        case .workPatternsSparse: return "Insights — too little evidence"
        case .dailyReview: return "Day Review — today compared with recent days"
        case .dailyReviewPast: return "Day Review — a past day"
        case .dailyReviewSparse: return "Day Review — too little history"
        case .dailyReviewNarrow: return "Day Review — stacked columns"
        case .storyDayMidday: return "Today — midday with no recap card"
        case .storyDayEvening: return "Today — the evening recap"
        case .finishLineRibbon: return "Today — finish flag on the day strip"
        case .finishLineQuiet: return "Today — quiet after the finish line"
        case .finishLineMoment: return "Finish line — calm end-of-day moment"
        case .finishLineReview: return "Day Review — First thing tomorrow after the line"
        case .finishLineMorning: return "Today — First thing today at the start of the morning"
        case .projects: return "Projects — project history"
        case .agentHistory: return "Agents — work and waits today"
        case .projectHistoryDetail: return "Projects — Field Guide"
        case .projectsEmpty: return "Projects — no recorded sessions"
        case .projectSuggestions: return "Projects — suggested projects"
        case .agentHistoryWeek: return "Agents — work this week"
        case .agentHistoryQuarter: return "Agents — work over 90 days"
        case .agentHistoryEmpty: return "Agents — no activity recorded"
        case .beforeMeetingSuggestion: return "Before meeting — free time and fitting suggestion"
        case .beforeMeetingFreeTimeOnly: return "Before meeting — under 10 minutes, free time alone"
        case .beforeMeetingRunningSoon: return "Before meeting — quiet line during a session"
        case .beforeMeetingSettingsDenied: return "Settings — Calendar access blocked"
        case .beforeMeetingSettingsCalendars: return "Settings — Calendars with the same name"
        case .reviewTomorrowCalendar: return "Day Review — tomorrow's clear time"
        case .rhythmUpcomingMeetings: return "Today — upcoming meetings in Time of day"
        case .whatsNew: return "What's New — after an update, over the blurred window"
        case .beforeMeetingPomodoro: return "Before meeting — Pomodoro rounds that fit"
        case .syncAndSharing: return "Settings — Sync and Sharing"
        case .storyArrangeCards: return "Story — arranging cards"
        case .storyArrangeHeld: return "Story — a card held while arranging"
        case .storyGoalDetail: return "Story — what counted towards the goal"
        case .storyAppDetail: return "Story — an app’s visits over the day"
        case .storyBriefing: return "Today — yesterday at five in the morning"
        case .workPatternsEmpty: return "Insights — no focus recorded"
        case .historyRail: return "History — a selected day's cards"
        case .focusFirstRun: return "Focus — first run"
        case .focusRunning: return "Focus — running"
        case .focusPaused: return "Focus — paused"
        case .focusAwaitingDecision: return "Focus — awaiting decision"
        case .focusSaveFailure: return "Focus — answer not saved"
        case .focusAutomatic: return "Focus — automatic session, naming open"
        case .focusOnBreak: return "Focus — on a break"
        case .focusParking: return "Focus — parking running work"
        case .focusParked: return "Focus — parked work ready to resume"
        case .focusParkedMultiple: return "Focus — multiple parked sessions"
        case .focusAgentLane: return "Focus — an agent worked while you were away"
        case .focusWaitingAgents: return "Focus — waiting agents with honest Open actions"
        case .focusHandedOff: return "Focus — handed off to an agent"
        case .settingsLabs: return "Settings — Labs"
        case .settingsPermissions: return "Settings — Permissions"
        case .settingsKeyboard: return "Settings — Keyboard"
        case .settingsHaptics: return "Settings — Haptics"
        case .settingsAIAgents: return "Settings — AI & Agents"
        case .settingsStory: return "Settings — Story & History"
        case .todayHistory: return "Today — history"
        case .todayHistoryExpanded: return "Today — history expanded recap"
        case .reviewHistorySelection: return "History — a day open"
        case .historySession: return "History — a day open and a session picked"
        case .historySearch: return "History — searching"
        case .historyApp: return "History — one app picked"
        case .historySparse: return "History — three recorded days"
        case .historyFrontMonths: return "History — a few months this year"
        case .historyFrontYears: return "History — over a year, across two"
        case .historyFrontMonth: return "History — this month only"
        case .insightsEnough: return "Insights — enough evidence"
        case .insightsEmpty: return "Insights — insufficient evidence"
        case .awardsEarned: return "Awards — earned and in progress"
        case .awardsEmpty: return "Awards — nothing earned yet"
        case .awardsOpened: return "Awards — an opened medal"
        case .awardsOLED: return "Awards — medal collection in OLED"
        case .askEmpty: return "Ask — questions to try before the first"
        case .askAnswered: return "Ask — two answers, each with its sources"
        case .askFailed: return "Ask — an answer that failed"
        case .askStopped: return "Ask — an answer stopped part way"
        case .askGoals: return "Ask — an answer whose sources open History and Awards"
        case .askPanelStory: return "Ask — the side panel beside Story"
        case .askPanelHistory: return "Ask — the side panel beside History"
        case .askPanelGoals: return "Ask — the side panel with an answer whose sources open History and Awards"
        case .reviewNotesHistory: return "Review notes — a History day open under its week and month"
        case .storyDay: return "Story — the day"
        case .storyDayEntry: return "Story — an entry opened"
        case .storyShape: return "Story — recorded shape and session actions"
        case .storyMeeting: return "Story — meeting evidence"
        case .storyLive: return "Story — current work first"
        case .storyAgents: return "Story — a day with agents"
        case .storyAgentsBusy: return "Story — a busy day with agents"
        case .storyAgentsBusyOpen: return "Story — an open group of agents"
        case .storyDecision: return "Story — contextual decision and Undo"
        case .storyReport: return "Story — full session report"
        case .storyNameSuggestion: return "Story — name suggestion"
        case .storyNameSuggestionEarlier: return "Story — name suggestion from earlier names"
        case .welcomeOpening: return "Welcome — what this is"
        case .welcomeStep: return "Welcome — a step waiting on the reader"
        case .settingsGeneral: return "Settings — General"
        case .settingsFocus: return "Settings — Focus sessions"
        case .settingsCategories: return "Settings — Categories"
        case .settingsAway: return "Settings — Away"
        case .settingsBreaks: return "Settings — Breaks"
        case .settingsPomodoro: return "Settings — Pomodoro"
        case .settingsAutomatic: return "Settings — Automatic and rewards"
        case .settingsTracking: return "Settings — Tracking and apps"
        case .settingsAppearance: return "Settings — Appearance"
        case .settingsData: return "Settings — Data and privacy"
        case .settingsUpdates: return "Settings — Updates"
        case .settingsAdvanced: return "Settings — Advanced"
        case .settingsActivityRules: return "Settings — Activity rules"
        case .settingsAppCategories: return "Settings — App categories"
        case .activityRuleAmbiguity: return "Activity rules — quiet shared-app choice"
        case .activityRuleAutomatic: return "Activity rules — automatic start"
        case .awayQuick: return "Away — quick prompt"
        case .meetingUnderWay: return "Focus — a meeting under way, ready to start"
        case .meetingAway: return "Away — the calendar names the meeting"
        case .meetingAwayFull: return "Away — full prompt with the meeting"
        case .meetingGoalPlan: return "Story — the rest of the goal round the day's meetings"
        case .awayFull: return "Away — full prompt"
        case .awayQuickFailure: return "Away — quick prompt save failure"
        case .awayFullFailure: return "Away — full prompt save failure"
        case .rewardEarned: return "Reward — earned"
        case .settingsHelp: return "Settings — every panel's explanation, as its info mark opens it"
        case .storyPhases: return "Story — phase strips of four traced sessions, and one's report"
        case .storyOrigin, .storySplit, .storyAI: return reviewTitle
        }
    }

    var settingsSection: SettingsSection? {
        switch self {
        case .settingsGeneral: return .general
        case .settingsFocus: return .focus
        case .settingsCategories: return .categories
        case .settingsAway: return .away
        case .settingsBreaks: return .breaks
        case .settingsPomodoro: return .pomodoro
        case .settingsAutomatic: return .automatic
        case .settingsTracking: return .tracking
        case .settingsAppearance: return .appearance
        case .settingsData: return .data
        case .settingsUpdates: return .updates
        case .settingsAdvanced: return .advanced
        case .settingsLabs: return .labs
        case .settingsActivityRules: return .activities
        case .settingsAppCategories: return .appCategories
        case .settingsPermissions: return .permissions
        case .settingsKeyboard: return .keyboard
        case .settingsHaptics: return .haptics
        case .settingsAIAgents: return .aiAgents
        case .settingsStory: return .story
        default: return nil
        }
    }

    var opensStoryEntry: Bool {
        switch self {
        case .storyDayEntry, .storyShape, .storyMeeting, .storyAgents: return true
        default: return false
        }
    }

    var presentations: [SnapshotPresentation] {
        switch self {
        case .focusFirstRun, .focusRunning, .focusPaused, .focusAwaitingDecision, .focusSaveFailure,
             .focusAutomatic, .focusOnBreak, .focusParking, .focusParked, .focusParkedMultiple,
             .focusAgentLane, .focusWaitingAgents, .focusHandedOff, .activityRuleAmbiguity, .activityRuleAutomatic,
             .beforeMeetingSuggestion, .beforeMeetingFreeTimeOnly, .beforeMeetingRunningSoon, .meetingUnderWay,
             .beforeMeetingPomodoro:
            return [.minimum, .comfortable, .popover]
        case .meetingAway, .meetingAwayFull, .awayQuick, .awayFull, .awayQuickFailure, .awayFullFailure, .rewardEarned, .awardsOpened, .settingsHelp, .storyPhases,
             .dailyReviewNarrow, .finishLineMoment:
            return [.compact]
        default:
            return isReviewCard ? [.compact] : [.minimum, .comfortable]
        }
    }

    var appearances: [SnapshotAppearance] {
        self == .awardsOLED ? [.dark] : SnapshotAppearance.allCases
    }

    /// Internal rather than fileprivate: the visual-matrix test asserts that
    /// every global tab owns a rendered surface.
    var tab: AppTab? {
        switch self {
        case .focusFirstRun, .focusRunning, .focusPaused, .focusAwaitingDecision, .focusSaveFailure,
             .focusAutomatic, .focusOnBreak, .focusParking, .focusParked, .focusParkedMultiple,
             .focusAgentLane, .focusWaitingAgents, .focusHandedOff, .activityRuleAmbiguity, .activityRuleAutomatic,
             .beforeMeetingSuggestion, .beforeMeetingFreeTimeOnly, .beforeMeetingRunningSoon, .meetingUnderWay,
             .beforeMeetingPomodoro:
            return .focus
        case .todayHistory, .todayHistoryExpanded:
            return .today
        case .projects, .projectHistoryDetail, .projectsEmpty, .projectSuggestions,
             .agentHistory, .agentHistoryWeek, .agentHistoryQuarter, .agentHistoryEmpty,
             .reviewHistorySelection, .historyRail, .historySession, .historySearch, .historyApp, .historySparse,
             .historyFrontMonths, .historyFrontYears, .historyFrontMonth, .askPanelHistory, .reviewNotesHistory:
            return .review
        case .insightsEnough, .insightsEmpty, .workPatterns, .workPatternsDetails, .workPatternsSparse, .workPatternsEmpty:
            return .insights
        case .awardsEarned, .awardsEmpty, .awardsOLED:
            return .awards
        case .storyDay, .storyDayEntry, .askEmpty, .askAnswered, .askFailed, .askStopped, .askGoals, .askPanelStory,
             .askPanelGoals, .storyShape, .storyMeeting, .storyLive, .storyAgents,
             .storyAgentsBusy, .storyAgentsBusyOpen, .storyDecision, .storyReport,
             .storyNameSuggestion, .storyNameSuggestionEarlier, .welcomeOpening, .welcomeStep,
             .dailyReview, .dailyReviewPast, .dailyReviewSparse,
             .storyArrangeCards, .storyArrangeHeld, .storyGoalDetail, .storyAppDetail,
             .storyBriefing, .storyDayMidday, .storyDayEvening,
             .finishLineRibbon, .finishLineQuiet, .finishLineReview, .finishLineMorning, .meetingGoalPlan,
             .reviewTomorrowCalendar, .rhythmUpcomingMeetings, .whatsNew:
            return .story
        case .settingsGeneral, .settingsFocus, .settingsCategories, .settingsAway, .settingsBreaks, .settingsPomodoro, .settingsAutomatic,
             .settingsTracking, .settingsAppearance, .settingsData, .settingsUpdates, .settingsAdvanced,
             .settingsActivityRules, .settingsAppCategories, .settingsLabs,
             .settingsPermissions, .settingsKeyboard, .settingsHaptics, .settingsAIAgents, .settingsStory, .syncAndSharing,
             .beforeMeetingSettingsDenied, .beforeMeetingSettingsCalendars:
            return .settings
        case .awayQuick, .awayFull, .awayQuickFailure, .awayFullFailure, .rewardEarned, .awardsOpened, .settingsHelp, .storyPhases,
             .storyOrigin, .storySplit, .storyAI, .dailyReviewNarrow, .finishLineMoment, .meetingAway, .meetingAwayFull:
            return nil
        }
    }
}

/// The three acceptance appearances: the two forced schemes and the system
/// default, where no scheme is forced so the host's own appearance is
/// exercised. Reduce Motion is not an appearance a still capture can show and
/// the system flag cannot be forced through the environment; its contract is
/// verified on `Tokens.Motion` directly.
enum SnapshotAppearance: String, CaseIterable, Hashable {
    case light, dark, system

    /// Nil for `.system`: the scheme is then whatever the host applies.
    fileprivate var scheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
    fileprivate var preference: AppearancePreference {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return .system
        }
    }
}

private extension View {
    func snapshotRailDetail() -> some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.nested)
        return clipShape(shape)
            .overlay(shape.strokeBorder(StoryStyle.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.2), radius: 12.zoomed, y: 5.zoomed)
            .padding(.top, 110.zoomed)
            .padding(.trailing, StoryLayout.railWidth + Tokens.Space.s)
    }
}

enum SnapshotPresentation: String, CaseIterable, Hashable {
    case minimum, comfortable, popover, compact

    var title: String {
        switch self {
        case .minimum: return "Minimum-width shell — 980 pt"
        case .comfortable: return "Comfortable shell — 1,160 pt"
        case .popover: return "Compact menu-bar popover"
        case .compact: return "Compact production surface"
        }
    }
}

struct SnapshotRender: Hashable, Identifiable {
    let scenario: SnapshotScenario
    let appearance: SnapshotAppearance
    let presentation: SnapshotPresentation

    var id: String {
        "\(scenario.rawValue)-\(presentation.rawValue)-\(appearance.rawValue)"
    }

    /// Only a zoomed render has its zoom in its name, so 100% keeps the name
    /// every comparison against an earlier run expects.
    func filename(atZoom percent: Int) -> String {
        let zoom = percent == InterfaceZoom.defaultPercent ? "" : "-zoom\(percent)"
        return "\(id)\(zoom).png"
    }
}

/// A configured product root. Keeping the exact SettingsModel beside the view
/// makes its independently persisted appearance and density lifetime explicit:
/// Gallery cards coexist instead of consulting one mutable shared domain.
struct SnapshotSurface: View {
    let settings: SettingsModel?
    private let root: AnyView

    init(settings: SettingsModel?, root: AnyView) {
        self.settings = settings
        self.root = root
    }

    var body: some View { root }
}

/// One product-surface matrix drives both the live Gallery and PNG output. No
/// legacy Dashboard root or fixture catalogue has a separate rendering path.
@MainActor
enum Snapshotter {
    /// The one made category the Settings — Categories card shows.
    static let fixtureCategoryID = "custom.snapshot.calls"

    /// The data folder every settings card names. Never created: Settings —
    /// Data prints its path, and a fresh scratch name in each run wrapped that
    /// line differently in every capture. A made-up user's folder: no real path.
    static let settingsDataDirectory = URL(fileURLWithPath: "/Users/you/Library/Application Support/Daybook",
                                           isDirectory: true)

    /// The zoom `run` renders at, as a scale; nil leaves the zoom alone, as
    /// the Gallery and the checks need.
    private static var renderZoom: Double?

    /// True while `run` draws PNGs. Its stills never ask the live model for a
    /// review note: whether it is ready, and when it answers, differ from run
    /// to run ("Writing…" in some stills of one build). The Gallery and the
    /// checks leave notes to the model as before.
    static var rendersStills = false

    static let matrix: [SnapshotRender] = SnapshotScenario.allCases.flatMap { scenario in
        scenario.presentations.flatMap { presentation in
            scenario.appearances.map { appearance in
                SnapshotRender(scenario: scenario,
                               appearance: appearance,
                               presentation: presentation)
            }
        }
    }

    /// The screen the compact popover harness pretends to be on. The minimum
    /// desktop screen keeps the rendered panel honest without depending on the
    /// display attached to the build host.
    static let popoverScreen = CGSize(width: 1_000, height: 680) // zoom: fixed, a screen's size

    /// The production minimum-width Focus shell, used by structural checks for
    /// the compact app mark and tab row together.
    static func narrowFocusSnapshot(scheme: ColorScheme) -> some View {
        let appearance: SnapshotAppearance = scheme == .light ? .light : .dark
        let item = SnapshotRender(scenario: .focusRunning,
                                  appearance: appearance,
                                  presentation: .minimum)
        let settings = snapshotSettings(for: item, density: .compact)
        return mainShell(for: item, settings: settings)
    }

    static func run(directory: URL) -> Bool {
        defer { FixtureFactory.cleanUp() }
        pinStillScrollers()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("cannot create \(directory.path)\n".utf8))
            return false
        }

        var wrote = 0
        setupFailures = 0
        // FC_SNAPSHOT_ONLY=welcomeStep renders one scenario; the matrix is
        // six minutes, and a change to one surface needs one look. Success is
        // judged against what was asked for: measured against the whole
        // matrix, a one-scenario run that wrote every image still failed.
        let only = ProcessInfo.processInfo.environment["FC_SNAPSHOT_ONLY"]
        let selected = matrix.filter { only == nil || $0.scenario.rawValue == only }
        guard !selected.isEmpty else {
            FileHandle.standardError.write(Data("no snapshot scenario named \(only ?? "")\n".utf8))
            return false
        }
        // FC_SNAPSHOT_ZOOM=1.4 renders at 140%, snapped to a step like any
        // other request. Each item's settings take it the way the slider
        // does, so the zoom every view reads and the zoom Settings shows
        // agree. 100% (or no value) changes nothing.
        let raw = ProcessInfo.processInfo.environment["FC_SNAPSHOT_ZOOM"]
        let requested = raw.flatMap(Double.init)
        if let raw, requested == nil {
            FileHandle.standardError.write(Data("FC_SNAPSHOT_ZOOM is not a number: \(raw); rendering at 100%\n".utf8))
        }
        let percent = requested.map { InterfaceZoom.nearestPercent(toScale: $0) }
            ?? InterfaceZoom.defaultPercent
        renderZoom = percent == InterfaceZoom.defaultPercent ? nil : Double(percent) / 100
        rendersStills = true
        defer { renderZoom = nil; rendersStills = false }
        for item in selected {
            let name = item.filename(atZoom: percent)
            let output = directory.appendingPathComponent(name)
            let wroteOne = autoreleasepool {
                if item.scenario == .awardsOLED {
                    OLEDAppearanceModel.withOLED(true) { render(view(for: item), appearance: .dark, to: output) }
                } else {
                    render(view(for: item), appearance: item.appearance, to: output)
                }
            }
            if wroteOne {
                wrote += 1
                print("  wrote \(name)")
            } else {
                print("  FAILED \(name)")
            }
        }
        print("\(wrote)/\(selected.count) product snapshots written to \(directory.path)")
        return wrote == selected.count && setupFailures == 0
    }

    static func view(for item: SnapshotRender) -> SnapshotSurface {
        switch item.presentation {
        case .minimum, .comfortable:
            let density: InterfaceDensity = item.presentation == .minimum
                ? .compact : .comfortable
            let settings = snapshotSettings(for: item, density: density)
            return SnapshotSurface(settings: settings,
                                   root: AnyView(mainShell(for: item, settings: settings)))
        case .popover:
            let settings = snapshotSettings(for: item, density: .compact)
            return SnapshotSurface(settings: settings,
                                   root: focusPopover(for: item, settings: settings))
        case .compact:
            // These surfaces read no settings, but a zoomed run reaches them
            // through a settings model's zoom all the same.
            let settings = renderZoom == nil ? nil : snapshotSettings(for: item, density: .compact)
            return SnapshotSurface(settings: settings, root: compactSurface(for: item))
        }
    }

    private static func mainShell(
        for item: SnapshotRender,
        settings: SettingsModel
    ) -> some View {
        let store = store(for: item.scenario)
        let navigation = navigation(for: item.scenario, store: store)
        let size = shellSize(for: item)
        return MainWindowView(store: store,
                              settings: settings,
                              navigation: navigation,
                              firstRun: coach(for: item.scenario),
                              presentsNativeSheets: false)
            .environment(\.storyEntryInitiallyOpen, item.scenario.opensStoryEntry)
            .environment(\.storyAgentGroupsInitiallyOpen, item.scenario == .storyAgentsBusyOpen)
            .environment(\.storyStartsArrangingCards, item.scenario == .storyArrangeCards || item.scenario == .storyArrangeHeld)
            .environment(\.storyShowsHeldCard, item.scenario == .storyArrangeHeld)
            .environment(\.workPatternsScrollAnchor, item.scenario == .workPatternsDetails ? .bottom : nil)
            .environment(\.parkedWorkInitiallyExpanded, item.scenario == .focusParkedMultiple)
            .environment(\.calendarAccess, beforeMeetingCalendarAccess(for: item.scenario))
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .overlay(alignment: .topTrailing) {
                storyRailDetail(for: item.scenario, store: store, navigation: navigation)
            }
            .snapshotAppearance(item.scenario == .awardsOLED ? .dark : item.appearance)
            .clipped()
            .background(Tokens.Colour.ground)
    }

    /// Still renders host the same contents as the native popovers next to
    /// the rail. The capture window does not open a second native window.
    @ViewBuilder private static func storyRailDetail(for scenario: SnapshotScenario, store: SessionStore,
                                                     navigation: MainWindowModel) -> some View {
        switch scenario {
        case .storyGoalDetail:
            if let reading = store.goalReading(on: store.selectedDay, includeSources: true) {
                GoalExplanation(store: store, reading: reading, onSelectSession: {})
                    .environment(\.openSessionReport) { navigation.openReport(for: $0) }
                    .background(StoryStyle.card)
                    .snapshotRailDetail()
            }
        case .storyAppDetail:
            StoryAppDetail(store: store, bundleID: "com.apple.dt.Xcode", onDismiss: {})
                .environment(\.openAppCategories) { navigation.openAppCategories(search: $0) }
                .snapshotRailDetail()
        default: EmptyView()
        }
    }

    private static func focusPopover(
        for item: SnapshotRender,
        settings: SettingsModel
    ) -> AnyView {
        let metrics = PopoverMetrics.fitting(popoverScreen)
        let store = item.scenario == .focusParking
            ? parkWorkStore(for: .focusParking, presentation: .popover)
            : store(for: item.scenario)
        let view = PopoverView(store: store,
                               settings: settings,
                               metricsOverride: metrics,
                               scrolls: false)
            .environment(\.parkedWorkInitiallyExpanded, item.scenario == .focusParkedMultiple)
            .snapshotAppearance(item.appearance)
            .frame(width: metrics.width)
            .fixedSize(horizontal: false, vertical: true)
            .background(Tokens.Colour.ground)
        return AnyView(view)
    }

    private static func compactSurface(for item: SnapshotRender) -> AnyView {
        let reference = Date(timeIntervalSince1970: 1_700_000_000)
        switch item.scenario {
        case .dailyReviewNarrow:
            let store = dayReadingStore(for: .dailyReview)
            let navigation = MainWindowModel(store: store)
            return AnyView(StorySheet(title: StorySheetKind.dailyReview.title, onClose: {}) {
                DailyReviewView(store: store, navigation: navigation)
            }
            .snapshotAppearance(item.appearance)
            .frame(width: 520.zoomed, height: 1_120.zoomed))
        case .meetingAway, .meetingAwayFull:
            let meeting = AwayMeeting(name: "Design review", workType: .meetings,
                                      start: reference.addingTimeInterval(-50 * 60),
                                      end: reference.addingTimeInterval(-5 * 60))
            let range = (reference.addingTimeInterval(-52 * 60), reference)
            if item.scenario == .meetingAwayFull {
                return AnyView(AwayFullPrompt.snapshotView(away: 52 * 60, range: range, meeting: meeting)
                    .snapshotAppearance(item.appearance))
            }
            return AnyView(AwayQuickPanel.snapshotView(away: 52 * 60, range: range, meeting: meeting)
                .snapshotAppearance(item.appearance)
                .fixedSize(horizontal: false, vertical: true))
        case .awayQuick, .awayQuickFailure:
            let view = AwayQuickPanel.snapshotView(
                away: 22 * 60,
                range: (reference.addingTimeInterval(-22 * 60), reference),
                note: nil,
                error: item.scenario == .awayQuickFailure ? FixtureFactory.decisionSaveError : nil)
                .snapshotAppearance(item.appearance)
                .fixedSize(horizontal: false, vertical: true)
            return AnyView(view)
        case .awayFull, .awayFullFailure:
            let view = AwayFullPrompt.snapshotView(
                away: 72 * 60,
                range: (reference.addingTimeInterval(-72 * 60), reference),
                note: nil,
                error: item.scenario == .awayFullFailure ? FixtureFactory.decisionSaveError : nil)
                .snapshotAppearance(item.appearance)
            return AnyView(view)
        case .rewardEarned:
            let award = openedAward()
            let reward = Reward(kind: .milestone, title: award.title,
                                detail: award.earningLine(asOf: Date()),
                                symbolName: award.symbolName, award: award)
            return AnyView(RewardHUD.snapshotView(for: reward)
                .snapshotAppearance(item.appearance)
                .fixedSize(horizontal: false, vertical: true))
        case .finishLineMoment:
            return AnyView(finishLineMomentView()
                .snapshotAppearance(item.appearance)
                .fixedSize(horizontal: false, vertical: true))
        case .awardsOpened:
            return AnyView(AwardDetailView(award: openedAward()).snapshotAppearance(item.appearance))
        case .settingsHelp:
            return AnyView(settingsHelpCards().snapshotAppearance(item.appearance))
        case .storyPhases:
            return AnyView(phaseStrips().snapshotAppearance(item.appearance))
        default:
            return AnyView(reviewCard(for: item.scenario).snapshotAppearance(item.appearance))
        }
    }

    static func store(for scenario: SnapshotScenario) -> SessionStore {
        switch scenario {
        case .workPatterns, .workPatternsDetails, .workPatternsSparse, .dailyReview, .dailyReviewPast,
             .dailyReviewSparse, .dailyReviewNarrow,
             .projects, .projectHistoryDetail, .projectsEmpty, .projectSuggestions,
             .agentHistory, .agentHistoryWeek, .agentHistoryQuarter, .agentHistoryEmpty, .syncAndSharing,
             .storyArrangeCards, .storyArrangeHeld, .storyGoalDetail, .storyAppDetail,
             .storyBriefing, .storyDayMidday, .storyDayEvening, .workPatternsEmpty,
             .finishLineRibbon, .finishLineQuiet, .finishLineReview, .finishLineMorning:
            return workspaceStore(for: scenario)
        case .beforeMeetingSuggestion, .beforeMeetingFreeTimeOnly, .beforeMeetingRunningSoon, .meetingUnderWay,
             .beforeMeetingPomodoro:
            return beforeMeetingStore(for: scenario)
        case .meetingGoalPlan:
            return meetingGoalPlanStore()
        case .whatsNew:
            return dayReadingStore(for: .storyDayMidday)
        case .reviewTomorrowCalendar, .rhythmUpcomingMeetings:
            return reviewRhythmCalendarStore(for: scenario)
        case .beforeMeetingSettingsDenied, .beforeMeetingSettingsCalendars:
            return FixtureFactory.store(for: .running)
        case .focusFirstRun:
            return FixtureFactory.store(for: .firstRun)
        case .focusRunning:
            return FixtureFactory.store(for: .running)
        case .focusPaused:
            return FixtureFactory.store(for: .paused)
        case .focusAwaitingDecision:
            return FixtureFactory.store(for: .needsResolution)
        case .focusSaveFailure:
            return FixtureFactory.failingDecisionStore()
        case .focusAutomatic:
            // The widest the row gets: Name pressed, so the naming row is open.
            let store = FixtureFactory.store(for: .automatic)
            store.isNamingAutomaticSession = true
            return store
        case .focusOnBreak:
            let store = FixtureFactory.store(for: .running)
            store.startBreak()
            return store
        case .focusParking, .focusParked, .focusParkedMultiple:
            return parkWorkStore(for: scenario)
        case .focusAgentLane:
            // 45 minutes on the clock: 11 typed, then an agent's run to now.
            let store = FixtureFactory.store(for: .running)
            let start = store.engine.sessionStartDate, now = start.addingTimeInterval(2_712)
            store.engine.noteAgentAtWork(first: start.addingTimeInterval(660), signal: now, lastInput: start,
                                         app: "com.apple.Terminal")
            store.refresh()
            return store
        case .focusWaitingAgents:
            return waitingAgentStore()
        case .focusHandedOff:
            let store = FixtureFactory.store(for: .running)
            store.engine.store.offersHandOff = true
            store.handOffToAgent()
            return store
        case .activityRuleAmbiguity:
            return FixtureFactory.activityRuleStore(ambiguous: true)
        case .activityRuleAutomatic:
            return FixtureFactory.activityRuleStore(ambiguous: false)
        case .todayHistory, .todayHistoryExpanded:
            let store = FixtureFactory.store(for: .idleWithHistory, accurateUsage: true)
            store.setDashboardVisible(true)
            return store
        case .reviewHistorySelection, .historyRail, .askPanelHistory:
            let store = FixtureFactory.store(for: .idleWithHistory, accurateUsage: true)
            store.refreshReview(period: .week)
            return store
        case .historySession:
            let store = FixtureFactory.store(for: .idleWithHistory, accurateUsage: true)
            store.refreshReview()
            return store
        case .historySearch:
            let store = FixtureFactory.insightsStore(withEvidence: true)
            store.refreshReview()
            store.setHistoryQuery("Build last week over 30m")
            return store
        case .historyApp:
            let store = FixtureFactory.insightsStore(withEvidence: true)
            store.refreshReview()
            store.setHistoryApp(store.historyAppBundleIDs.first)
            return store
        case .reviewNotesHistory:
            // Two weeks over two months, so a month and a week open above the day.
            let store = FixtureFactory.insightsStore(withEvidence: true)
            store.refreshReview()
            return store
        case .historySparse:
            let store = FixtureFactory.store(for: .firstRun, accurateUsage: true)
            store.refreshReview()
            return store
        case .historyFrontMonths, .historyFrontYears, .historyFrontMonth:
            let store = FixtureFactory.historyFrontStore(for: scenario)
            store.refreshReview()
            return store
        case .insightsEnough:
            return FixtureFactory.insightsStore(withEvidence: true)
        case .insightsEmpty:
            return FixtureFactory.insightsStore(withEvidence: false)
        case .awardsEarned, .awardsOLED:
            return FixtureFactory.awardsStore()
        case .awardsEmpty:
            return FixtureFactory.store(for: .firstRun)
        case .storyDay, .storyDayEntry, .askEmpty, .askAnswered, .askFailed, .askStopped, .askGoals, .askPanelStory,
             .askPanelGoals:
            let store = FixtureFactory.store(for: .idleWithHistory, accurateUsage: true)
            store.setDashboardVisible(true)
            return store
        case .storyShape, .storyMeeting, .storyLive, .storyDecision, .storyReport:
            return FixtureFactory.storyInteractionStore(for: scenario)
        case .storyAgents:
            return FixtureFactory.storyAgentTimelineStore()
        case .storyAgentsBusy, .storyAgentsBusyOpen:
            return FixtureFactory.busyAgentTimeline().store
        case .storyNameSuggestion, .storyNameSuggestionEarlier:
            return nameSuggestionStore(earlier: scenario == .storyNameSuggestionEarlier)
        case .settingsGeneral, .settingsFocus, .settingsCategories, .settingsAway, .settingsBreaks, .settingsPomodoro, .settingsAutomatic,
             .settingsTracking, .settingsAppearance, .settingsData, .settingsUpdates, .settingsAdvanced,
             .settingsActivityRules, .settingsAppCategories, .settingsLabs,
             .settingsPermissions, .settingsKeyboard, .settingsHaptics, .settingsAIAgents, .settingsStory:
            return FixtureFactory.store(for: .running)
        case .awayQuick, .awayFull, .awayQuickFailure, .awayFullFailure, .rewardEarned, .awardsOpened, .settingsHelp, .storyPhases,
             .storyOrigin, .storySplit, .storyAI, .finishLineMoment, .meetingAway, .meetingAwayFull:
            return FixtureFactory.store(for: .firstRun)
        case .welcomeOpening, .welcomeStep:
            // The welcome is read on a day with nothing in it, which is the
            // only day it is ever shown on.
            let store = FixtureFactory.store(for: .firstRun)
            store.setDashboardVisible(true)
            return store
        }
    }

    private static func openedAward() -> Award {
        let store = FixtureFactory.awardsStore()
        guard let award = store.awards.first(where: { $0.id == Awards.tierID(100) && $0.earning != nil }) else {
            preconditionFailure("The awards fixture must reach 100 hours")
        }
        return award
    }

    /// A welcome positioned at one of its cards, reached the way a reader
    /// reaches it — begun, then stepped. Nothing here can produce a state the
    /// flow itself cannot.
    static func coach(for scenario: SnapshotScenario) -> FirstRunCoach {
        let coach = FirstRunCoach()
        switch scenario {
        case .welcomeOpening:
            coach.begin()
        case .welcomeStep:
            coach.begin()
            coach.advance()
        default:
            break
        }
        return coach
    }

    static func navigation(for scenario: SnapshotScenario,
                                   store: SessionStore) -> MainWindowModel {
        let navigation = MainWindowModel(opening: scenario.tab ?? .story, store: store)
        if rendersStills {
            // A note a scenario shows is presented (`presentHistoryNote`); any other
            // fails as it would with the model not ready, and shows nothing.
            navigation.notes?.responder = { _ in throw CocoaError(.featureUnsupported) }
            // The same for a name: only the scenario that shows one is answered.
            navigation.nameSuggester?.responder = { _ in throw CocoaError(.featureUnsupported) }
        }
        if scenario == .whatsNew,
           let whatsNew = WhatsNew(version: AppCoordinator.runningVersion, notes: AppCoordinator.bundledReleaseNotes) {
            navigation.showWhatsNew(whatsNew)
        }
        switch scenario {
        case .workPatterns, .workPatternsDetails, .workPatternsSparse, .dailyReview, .dailyReviewPast,
             .dailyReviewSparse, .dailyReviewNarrow,
             .projects, .projectHistoryDetail, .projectsEmpty, .projectSuggestions,
             .agentHistory, .agentHistoryWeek, .agentHistoryQuarter, .agentHistoryEmpty,
             .syncAndSharing, .workPatternsEmpty, .finishLineReview, .reviewTomorrowCalendar:
            openWorkspace(for: scenario, on: navigation)
        case .reviewHistorySelection, .historyRail, .askPanelHistory:
            navigation.open(tab: .review)
            if let day = store.historyDays.first(where: { $0.sessions > 0 })?.date {
                navigation.openHistory(day: day)
            }
        case .historySession:
            navigation.open(tab: .review)
            if let day = store.historyDays.first(where: { $0.sessions > 0 })?.date,
               let thread = store.journalThreads(on: day, only: nil).first {
                navigation.selectHistory(session: thread, on: day)
            }
        case .insightsEnough, .insightsEmpty, .historySearch, .historyApp, .historySparse:
            navigation.open(tab: .review)
        case .historyFrontMonths, .historyFrontYears, .historyFrontMonth:
            // At the top, nothing open: a first showing otherwise unfolds to this week.
            navigation.open(tab: .review)
            navigation.prepareHistory()
            navigation.navigateHistory(to: nil)
        case .activityRuleAmbiguity, .activityRuleAutomatic:
            navigation.focusSessionControls()
        case .askEmpty:
            navigation.openAsk()
        case .askAnswered, .askFailed, .askStopped, .askGoals:
            navigation.openAsk()
            navigation.askModel?.present(turns: askTurns(for: scenario))
        case .storyNameSuggestion:
            presentNameSuggestion(on: navigation, expecting: .fresh)
        case .storyNameSuggestionEarlier:
            presentNameSuggestion(on: navigation, expecting: .earlier)
        case .reviewNotesHistory:
            navigation.open(tab: .review)
            if let day = presentHistoryNote(on: navigation, store: store)?.start {
                navigation.openHistory(day: day)
            }
        case .settingsActivityRules:
            navigation.settingsSection = .activities
        case .settingsAppCategories:
            navigation.settingsSection = .appCategories
        case .storyReport:
            let sessions = store.daySessions.compactMap { entry -> DaySession? in
                if case .session(let session) = entry { return session }
                return nil
            }
            if let session = sessions.max(by: { $0.recordIDs.count < $1.recordIDs.count }) {
                navigation.openReport(for: session)
            }
        case .settingsCategories:
            // The editor open on the made category, the way "Edit categories…"
            // in a picker lands here.
            navigation.openCategoryEditor(.edit(WorkType(rawValue: Snapshotter.fixtureCategoryID)))
        case .beforeMeetingSettingsDenied, .beforeMeetingSettingsCalendars:
            navigation.jumpToSettingsPanel(section: .focus, panelTitle: "Calendar")
        default:
            if let section = scenario.settingsSection {
                navigation.settingsSection = section
            }
        }
        if scenario.showsAskPanel {
            // The store holds the choice the model reads; the settings model
            // behind the window holds its own copy, made in `snapshotSettings`.
            store.engine.store.askPlacement = .panel
            navigation.openAsk()
            navigation.askModel?.present(turns: askTurns(for: scenario == .askPanelGoals ? .askGoals : .askAnswered))
        }
        return navigation
    }

    private static func shellSize(for item: SnapshotRender) -> CGSize {
        // The window is the same window at any zoom, so its size follows it:
        // the minimum is the shell's own minimum, and a viewport that showed
        // the whole story at 100% shows the whole story at 140%.
        let panel = item.scenario.showsAskPanel ? AskLayout.panelBaseWidth : 0
        let width: CGFloat = item.presentation == .minimum ? (980 + panel).zoomed : (1_160 + panel).zoomed
        let height: CGFloat
        switch item.scenario {
        case .storyBriefing, .storyDayMidday, .storyDayEvening, .dailyReview, .dailyReviewPast, .dailyReviewSparse,
             .finishLineRibbon, .finishLineQuiet, .finishLineReview, .finishLineMorning,
             .reviewTomorrowCalendar, .rhythmUpcomingMeetings, .whatsNew,
             .historyRail, .projects, .projectsEmpty, .projectSuggestions, .agentHistory, .agentHistoryWeek,
             .agentHistoryQuarter, .agentHistoryEmpty:
            return CGSize(width: width, height: 780.zoomed)
        case .storyArrangeHeld, .storyGoalDetail, .storyAppDetail:
            return CGSize(width: width, height: 900.zoomed)
        default: break
        }
        switch item.scenario.tab {
        case .focus: height = item.presentation == .minimum ? 680.zoomed : 780.zoomed
        case .today: height = 1_100.zoomed
        // A taller evidence viewport shows the complete Month grid. The real
        // ScrollViews remain in use: sheets keep their production height and
        // cannot grow with the document behind them.
        case .review: height = 1_100.zoomed
        case .insights: height = 780.zoomed
        case .awards: height = 900.zoomed
        case .story: height = 1_200.zoomed
        case .settings: height = 780.zoomed
        case nil: height = 780.zoomed
        }
        return CGSize(width: width, height: height)
    }

    private static func snapshotSettings(
        for item: SnapshotRender,
        density: InterfaceDensity,
        showsTimelineLabels: Bool = true
    ) -> SettingsModel {
        // Every simultaneously alive product card has a stable persistence
        // domain. Reconstructing the same render is harmless because it writes
        // the same complete configuration; a different card cannot see it.
        let suiteName = "com.prabesh.daybook.snapshot.\(item.id).\(density.rawValue)"
        guard let defaults = MemoryDefaults.suite(named: suiteName) else {
            preconditionFailure("Could not create snapshot defaults domain \(suiteName)")
        }
        let persistence = PersistenceStore(defaults: defaults)
        persistence.removeAll()
        if item.scenario == .settingsActivityRules {
            persistence.activityRules = [
                ActivityRule(name: "Coding", workType: .deepWork,
                    bundleIDs: ["com.example.code", "com.example.shared"], startAfter: 180),
                ActivityRule(name: "Research", workType: .learning,
                    bundleIDs: ["com.example.shared"], startAfter: 300)
            ]
            persistence.activityRuleAutomationEnabled = true
        }
        if item.scenario == .settingsBreaks {
            persistence.breakSchedule = breaksSchedule(calendar: Calendar.current.forPeriods)
        }
        if item.scenario == .settingsCategories {
            persistence.workTypeDefinitions = [
                WorkTypeDefinition(id: Snapshotter.fixtureCategoryID, name: "Client calls",
                                   symbolName: "phone.fill", hue: .green, countsWhileWatching: true)
            ]
        }
        if item.scenario == .beforeMeetingSettingsDenied || item.scenario == .beforeMeetingSettingsCalendars {
            persistence.useCalendar = true
        }
        if item.scenario == .rhythmUpcomingMeetings {
            persistence.storyTileOrderRawValue = StoryTileKind.raw(from: [.rhythm])
        }
        let dataDirectory = settingsDataDirectory
        let diagnostics = SettingsDiagnostics(
            usageAccuracyEpoch: Date(timeIntervalSince1970: 1_700_000_000),
            legacyBackupURL: dataDirectory
                .appendingPathComponent("app-usage-v1-backup-1700000000.json"),
            recoverySummary: "Earlier app use was upgraded only after a copy of the original file was kept.",
            version: "1.0.0",
            build: "1")
        let model = SettingsModel(store: persistence,
                                  isTrackingEnabled: true,
                                  onChange: {},
                                  onTrackingChanged: { _ in },
                                  // The welcome's replay row hides itself where
                                  // it could do nothing, which hid it from every
                                  // capture too. A no-op route is enough to make
                                  // the row real to a still image.
                                  replayWelcome: {},
                                  diagnostics: diagnostics,
                                  dataDirectory: dataDirectory,
                                  backupRoot: dataDirectory,
                                  installedAppCatalog: FixtureFactory.installedAppCatalog(),
                                  now: { settingsNow })
        if item.scenario.showsAskPanel { persistence.askPlacement = .panel }
        model.interfaceDensity = density
        if let renderZoom { model.interfaceZoom = renderZoom }
        model.appearancePreference = item.appearance.preference
        model.showsTimelineLabels = showsTimelineLabels
        #if !MAS_BUILD
        // The Updates page's controls appear only with an updater; this stand-in draws them without Sparkle.
        model.updater = SnapshotUpdater()
        #endif
        FixtureFactory.giveAICategories(to: model)
        return model
    }
}

private extension View {
    /// Forces a scheme only when the appearance names one; `.system` leaves
    /// the host's own.
    @ViewBuilder func snapshotAppearance(_ appearance: SnapshotAppearance) -> some View {
        if let scheme = appearance.scheme {
            self.environment(\.colorScheme, scheme)
        } else {
            self
        }
    }
}

#if !MAS_BUILD
/// Settings' updater in a still image: fixed answers, no Sparkle, no network.
private final class SnapshotUpdater: UpdateControlling {
    let canCheckForUpdates = true
    let lastCheck: Date? = Date(timeIntervalSinceReferenceDate: 811_000_000)
    var automaticallyChecks = true
    var frequency: UpdateFrequency = .weekly
    var installMode: UpdateInstallMode = .askFirst
    func checkForUpdates() {}
}
#endif
