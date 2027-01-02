import SwiftUI
import AppKit
import Combine
import Observation

enum AppTab: String, CaseIterable, Identifiable {
    case focus
    case today
    case story
    case review
    case insights
    case awards
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .focus: return "Focus"
        case .today: return "Today"
        case .review: return "Review"
        case .story: return "Today"
        case .insights: return "Insights"
        case .awards: return "Awards"
        case .settings: return "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .focus: return "target"
        case .today: return "calendar"
        case .review: return "chart.bar"
        case .story: return "book.pages"
        case .insights: return "sparkles"
        case .awards: return "rosette"
        case .settings: return "gearshape"
        }
    }

    var commandNumber: Int {
        switch self {
        case .focus: return 1
        case .today: return 2
        case .story: return 3
        case .review: return 4
        case .insights: return 5
        case .awards: return 6
        case .settings: return 7
        }
    }

    func moved(by delta: Int) -> AppTab {
        let tabs = Array(Self.allCases)
        guard !tabs.isEmpty else { return self }
        let index = tabs.firstIndex(of: self) ?? 0
        let offset = ((index + (delta % tabs.count)) + tabs.count) % tabs.count
        return tabs[offset]
    }
}

/// The groupings the period projections read at. There is no Year: a year is
/// twelve months, so a separate grouping would have been the same evidence at
/// lower resolution under a second name.
enum InsightRange: String, CaseIterable {
    case day
    case week
    case month
}

/// What fills the window below the chrome: the story, or History's journal
/// of the past.
enum MainReadingWorkspace: String, CaseIterable {
    case story
    case history
}

enum HistoryPage: String, CaseIterable, Identifiable {
    case timeline = "Timeline"
    case projects = "Projects"
    case agents = "Agents"

    var id: Self { self }
}

enum MainWindowFocusTarget: Equatable {
    case sessionControls
    case settings
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case focus
    case categories
    case away
    case breaks
    case pomodoro
    case automatic
    case activities
    case appCategories
    case tracking
    case appearance
    case data
    case updates
    case advanced
    case labs
    case permissions
    case keyboard
    case haptics
    case aiAgents
    case story

    var id: String { rawValue }
}

enum InterfaceDensity: String, CaseIterable {
    case comfortable
    case compact
}

enum AppearancePreference: String, CaseIterable {
    case system
    case light
    case dark
    case oled

    var isOLED: Bool { self == .oled }

    /// Light, Dark and OLED are intentional application-wide overrides. System
    /// is represented by nil so the app returns to AppKit's inherited
    /// appearance and continues following a live macOS appearance change.
    func apply(to application: NSApplication) {
        OLEDAppearanceModel.shared.apply(isOLED: isOLED)
        let appearanceName: NSAppearance.Name?
        switch self {
        case .system: appearanceName = nil
        case .light: appearanceName = .aqua
        case .dark, .oled: appearanceName = .darkAqua
        }
        application.appearance = appearanceName.flatMap(NSAppearance.init(named:))
    }
}

/// The panels attached over the story. History is a reading workspace and
/// session controls are an in-window strip, so neither is a sheet.
enum StorySheetKind: String, CaseIterable, Identifiable {
    case awards, settings, ask, dailyReview, patterns

    static let readingPanels: [Self] = [.dailyReview, .patterns]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .awards: return "Awards"
        case .settings: return "Settings"
        case .ask: return "Ask Daybook"
        case .dailyReview: return "Day Review"
        case .patterns: return "Insights"
        }
    }
}

/// A session picked in History: its thread on that day.
struct HistorySessionPick: Hashable {
    let thread: UUID
    let day: Date

    /// The scroll id of the session's card on that day. A session continued
    /// past midnight has a card on each day it touched, and cards sharing an
    /// id leave all but one of them blank.
    var scrollID: String { "session-\(thread.uuidString)-" + JournalEntry.dayID(day) }
}

/// The window's route. `AppTab` is only the vocabulary callers use to ask for
/// a place; what is showing is `workspace`, `sheet` and the session strip.
@MainActor final class MainWindowModel: ObservableObject, Observable {
    @Published private(set) var workspace: MainReadingWorkspace = .story
    @Published private(set) var historyPage: HistoryPage = .timeline
    @Published private(set) var agentHistoryScope: AgentHistoryScope = .today
    @Published private(set) var requestedDate: Date?
    /// Bumped when the journal should bring the selection into view.
    @Published private(set) var historyScrollRequest = 0
    /// The rows open in History, root first. One row per level; opening a
    /// sibling folds the row that was open there.
    @Published private(set) var historyOpen: [HistoryPlace] = [] {
        willSet { historySelectionObservation.willSet(self, keyPath: \.historySelection) }
        didSet { historySelectionObservation.didSet(self, keyPath: \.historySelection) }
    }
    /// The session the rail describes, under an open day.
    @Published private(set) var historySession: HistorySessionPick? {
        willSet { historySelectionObservation.willSet(self, keyPath: \.historySelection) }
        didSet { historySelectionObservation.didSet(self, keyPath: \.historySelection) }
    }

    private let historySelectionObservation = ObservationRegistrar()

    /// The rail tracks only the published path and session.
    var historySelection: (open: [HistoryPlace], session: HistorySessionPick?) {
        historySelectionObservation.access(self, keyPath: \.historySelection)
        return (historyOpen, historySession)
    }

    /// The row the keyboard stands on.
    @Published private(set) var historyFocus: HistoryFocus?

    /// Published supplies its current value synchronously. Reading historyFocus
    /// directly in a row initializer subscribes its parent to every key press.
    var historyFocusedRowSnapshot: HistoryPlace? {
        var current: HistoryPlace?
        _ = $historyFocus.first().sink { focus in
            if case .row(let place) = focus { current = place }
        }
        return current
    }

    /// The row to bring into view when `historyScrollRequest` bumps.
    @Published private(set) var historyScrollTarget: String?
    /// The filter active when `historyScrollRequest` was issued. Not published:
    /// it travels with the request so a later filter change cannot restamp it.
    private(set) var historyScrollFilter = HistoryFilter()
    private var historyPrepared = false

    /// The day History is inspecting: an open day, or a picked session's day.
    var reviewSelectedDate: Date? {
        historySession?.day ?? historyOpen.last(where: { $0.level == .day })?.start
    }
    /// The sheet over the story, if any. The story itself is always a day.
    @Published private(set) var sheet: StorySheetKind? {
        // A placement changed in Settings takes effect as Settings comes down,
        // however it does (a menu command, a link, the close button). Without
        // this the flag outlived the choice, and choosing the side panel again
        // showed a panel nobody had asked for.
        didSet { if askPlacement != .panel { askPanelOpen = false } }
    }
    /// Whether the reader has put the cursor in the bar's activity field,
    /// by clicking it or by ⌘7. The welcome's first step waits on it.
    @Published private(set) var activityFieldEngaged = false
    @Published private(set) var focusRestorationRequest: MainWindowFocusTarget?
    /// Asks History's search field for the cursor (⌘F). The field is always
    /// shown; the journal narrows to matches while a query or filter is active.
    @Published private(set) var historySearchFocusRequest = 0
    private var consumedHistorySearchFocusRequest = 0
    /// Asks History's chrome to open its calendar (⌘J, Go to Date…). Counted,
    /// so asking twice is two requests.
    @Published private(set) var historyCalendarRequest = 0
    @Published var settingsSection: SettingsSection = .general
    /// The most recent ask to open a category for editing, or a blank form.
    /// A counter travels with it so the same ask made twice — Add, close,
    /// Add — is two events and not one.
    @Published private(set) var categoryEditorRequest: CategoryEditorTicket?
    /// The session whose full report is open over the story, or nil.
    @Published private(set) var reportSession: DaySession?
    /// What's New, over the blurred window until it is closed: opening a page
    /// behind it does not count as having read it.
    @Published private(set) var whatsNew: WhatsNew?
    /// Told the version whose What's New was just closed.
    var onWhatsNewRead: ((String) -> Void)?
    @Published var settingsQuery: String = ""
    /// Panel title briefly pulse-highlighted after jumping from a smart search result.
    @Published var highlightedSettingsPanel: String?
    /// Counter bumped on every jump-to-panel request so repeated jumps re-scroll cleanly.
    @Published private(set) var settingsHighlightToken: UInt64 = 0
    /// Counter bumped when ⌘F asks the Settings top search bar for focus.
    @Published private(set) var settingsSearchFocusRequest: UInt64 = 0
    /// Counter bumped when another flow asks the Settings window to close.
    @Published private(set) var settingsCloseRequest: UInt64 = 0
    /// Pre-filled search text for Settings › App categories when jumped to from
    /// a timeline app row or session report.
    @Published var appCategorySearch: String = ""
    /// Bumped on every `openAppCategories(search:)` request so clicking the
    /// same app twice still applies the search and focuses App categories.
    @Published private(set) var appCategorySearchRequest: UInt64 = 0
    /// Read by `MainWindowModel+Ask.swift`, which cannot see a private one.
    private(set) weak var store: SessionStore?
    /// Live settings model, wired by `AppCoordinator` so Ask confirmation cards
    /// apply changes through the exact same path as the Settings window.
    private(set) weak var settings: SettingsModel?
    /// Ask Daybook's model, built the first time Ask is opened, so with Ask
    /// never used nothing of it exists. Set only in `MainWindowModel+Ask.swift`.
    var askModel: AskModel?
    /// Whether Ask's side panel is open, beside Story and History. It starts
    /// closed at each launch. Set only in `MainWindowModel+Ask.swift` and when
    /// `sheet` changes while the choice is not the side panel.
    @Published var askPanelOpen = false
    /// Whether the window's screen can hold the side panel at the current
    /// zoom, as the window last said. Assumed so until it says otherwise. Set
    /// only in `MainWindowModel+Ask.swift`.
    var askPanelHasRoom = true

    private var noteWriter: NoteWriter?

    /// History's review note writer, built on first read.
    var notes: NoteWriter? {
        if noteWriter == nil, let store { noteWriter = NoteWriter(store: store) }
        return noteWriter
    }

    private var rescue: SearchRescue?

    /// History's search rescue, built on first read.
    var searchRescue: SearchRescue? {
        if rescue == nil, let store { rescue = SearchRescue(store: store) }
        return rescue
    }

    private var nameSuggesterStore: NameSuggester?

    /// The unnamed-session name suggester, built on first read. Nothing in it
    /// runs until the notice asks for a refresh.
    var nameSuggester: NameSuggester? {
        if nameSuggesterStore == nil, let store { nameSuggesterStore = NameSuggester(store: store) }
        return nameSuggesterStore
    }

    init(opening route: AppTab = .story,
         requestedDate: Date? = nil,
         store: SessionStore? = nil,
         settings: SettingsModel? = nil) {
        self.requestedDate = requestedDate
        self.settings = settings
        // A model built on a sheet's route is already presenting that sheet, or
        // restoring one would show the story with no sign of what was asked for.
        switch route {
        case .focus:
            self.workspace = .story
            self.sheet = nil
            self.focusRestorationRequest = .sessionControls
        case .review, .insights:
            self.workspace = .history
            self.sheet = nil
        case .awards:
            self.workspace = .story
            self.sheet = .awards
        case .settings:
            self.workspace = .story
            self.sheet = .settings
        case .story, .today:
            self.workspace = .story
            self.sheet = nil
        }
        if let store { connect(to: store) }
    }

    func open(tab: AppTab) {
        if tab == .focus {
            focusSessionControls()
            return
        }
        if tab == .review || tab == .insights {
            showHistory(.timeline)
            return
        }
        animated(Tokens.Motion.swap) {
            reportSession = nil
            switch tab {
            case .story:
                workspace = .story
                sheet = nil
            case .awards:
                sheet = .awards
            case .settings:
                sheet = .settings
            case .today, .focus, .review, .insights:
                sheet = nil
            }
        }
        if tab == .today {
            openToday(date: store?.now() ?? Date())
        }
    }

    func openToday(date: Date) {
        consumeHistorySearchFocus()
        requestedDate = date
        animated(Tokens.Motion.swap) {
            reportSession = nil
            workspace = .story
            sheet = nil
            store?.selectDay(offset: 0)
        }
    }

    func showHistory(_ page: HistoryPage) {
        animated(Tokens.Motion.swap) {
            reportSession = nil
            sheet = nil
            historyPage = page
            workspace = .history
            if page == .timeline {
                store?.setReviewVisible(true)
                prepareHistory()
            } else {
                consumeHistorySearchFocus()
            }
        }
    }

    func showAgentHistory(scope: AgentHistoryScope) {
        agentHistoryScope = scope
        if workspace != .history || historyPage != .agents { showHistory(.agents) }
    }

    func showProjectSession(_ session: ProjectHistorySessionFact) {
        guard !session.missing else { return }
        store?.clearHistoryFilters()
        showHistory(.timeline)
        openHistory(day: session.start)
        selectHistory(session: session.threadID, on: session.start)
        if let pick = historySession {
            revealHistory(target: pick.scrollID, focus: .session(thread: pick.thread, day: pick.day))
        }
    }

    // MARK: - History's tree

    /// The first time History shows: unfold to this week. Later openings
    /// keep whatever the reader left open, as does a day opened before
    /// History was ever shown, by a search or a Jump to date.
    func prepareHistory() {
        guard !historyPrepared else { reconcileHistory(); return }
        historyPrepared = true
        store?.refoldHistorySearch()
        guard historyOpen.isEmpty, let store else { return }
        historyOpen = HistoryTreeBuilder.pathToToday(top: store.historyTop(), calendar: SessionStore.historyCalendar)
    }

    /// The tree moved under the open path — midnight, or a record that
    /// stepped the top up a level: each open place becomes the row now drawn
    /// for it, and a place no longer in the record folds away.
    func reconcileHistory() {
        // A day or a zone moved: a typed "yesterday" or "this week" moves with it.
        store?.refoldHistorySearch()
        guard let store, !historyOpen.isEmpty else { return }
        let open = HistoryTreeBuilder.reconcile(open: historyOpen, top: store.historyTop(),
                                                calendar: SessionStore.historyCalendar)
        guard open != historyOpen else { return }
        historyOpen = open
        if let pick = historySession, open.last?.level != .day || open.last?.start != pick.day { historySession = nil }
        if case .row(let place) = historyFocus, !open.contains(place) { historyFocus = open.last.map(HistoryFocus.row) }
    }

    private func historyDepth(of place: HistoryPlace) -> Int? {
        guard let store else { return nil }
        let depth = place.level.rawValue - store.historyTop().rootLevel.rawValue
        // A row is only on screen when every level above it is open.
        return depth >= 0 && depth <= historyOpen.count ? depth : nil
    }

    private func issueHistoryScroll(target: String) {
        if historyScrollTarget != target { historyScrollTarget = target }
        historyScrollFilter = store?.historyFilter ?? HistoryFilter()
        historyScrollRequest &+= 1
    }

    /// Click or Return on a row: open it, folding the sibling that was open
    /// at its level; or fold it and everything under it.
    func toggleHistory(_ place: HistoryPlace) {
        guard let store, let depth = historyDepth(of: place) else { return }
        let parent = depth == 0 ? nil : historyOpen[depth - 1]
        let closing = historyOpen.indices.contains(depth) && historyOpen[depth] == place
        guard closing || store.historyRows(under: parent).contains(where: { $0.place == place && !$0.isEmpty }) else { return }
        animated(Tokens.Motion.reveal) {
            let newOpen = Array(historyOpen.prefix(depth)) + (closing ? [] : [place])
            if historySession != nil { historySession = nil }
            if historyOpen != newOpen { historyOpen = newOpen }
            // Closing a day restores the overview above the tree. Keep the
            // row in view, including an empty day reached through the grid.
            issueHistoryScroll(target: place.id)
            if historyFocus != .row(place) { historyFocus = .row(place) }
        }
    }

    /// The path bar: bring a place on the open path back into view, with the
    /// keyboard on it. Nothing folds; the path is where the reader already is.
    func revealHistory(target: String, focus: HistoryFocus?) {
        if let focus, historyFocus != focus {
            animated(Tokens.Motion.selection) {
                historyFocus = focus
                issueHistoryScroll(target: target)
            }
        } else {
            issueHistoryScroll(target: target)
        }
    }

    /// A place on the path bar clicked: go there, as a file browser goes to a
    /// folder on its path. Everything under it folds; nil is the top period.
    func navigateHistory(to place: HistoryPlace?) {
        let depth: Int
        if let place {
            guard let index = historyOpen.firstIndex(of: place) else { return }
            depth = index + 1
        } else {
            depth = 0
        }
        // Instant, as a file browser changes folder: an animated fold of a
        // long day kept shrinking under the scroll that followed it.
        let newOpen = Array(historyOpen.prefix(depth))
        let newFocus = place.map(HistoryFocus.row)
        let newTarget = place?.id ?? HistoryPath.topID
        if historySession != nil { historySession = nil }
        if historyOpen != newOpen { historyOpen = newOpen }
        if historyFocus != newFocus { historyFocus = newFocus }
        issueHistoryScroll(target: newTarget)
    }

    /// Escape: fold the deepest open row. False when nothing was open.
    @discardableResult
    func foldDeepestHistory() -> Bool {
        guard let last = historyOpen.last else { return false }
        animated(Tokens.Motion.dismiss) {
            historySession = nil
            historyOpen.removeLast()
            historyFocus = .row(last)
        }
        return true
    }

    /// Jump to date and search: unfold down to the day and open it.
    func openHistory(day: Date) {
        let calendar = SessionStore.historyCalendar
        let path: [HistoryPlace]
        if let store {
            path = HistoryTreeBuilder.path(to: day, top: store.historyTop(), calendar: calendar)
        } else {
            // No store yet: the day is still the one History is inspecting.
            let start = calendar.startOfDay(for: day)
            path = [HistoryPlace(level: .day, span: DateInterval(start: start,
                                                                   end: HistoryTreeBuilder.dayAfter(start, calendar: calendar)))]
        }
        animated(Tokens.Motion.reveal) {
            if historySession != nil { historySession = nil }
            if historyOpen != path { historyOpen = path }
            if let last = path.last {
                if historyFocus != .row(last) { historyFocus = .row(last) }
                issueHistoryScroll(target: last.id)
            }
        }
    }

    /// A source that names a week, month or year: unfold History down to that
    /// row and put the keyboard on it. A lookup lists the whole calendar period,
    /// while History draws its row only from the first day recorded and only to
    /// today, so the row is the one of that level on the path to the period's
    /// first recorded day. A period wholly before the record has no row, and
    /// History opens at the top.
    func openHistory(place: HistoryPlace) {
        guard let store else { return }
        let top = store.historyTop()
        let reachable = max(place.start, top.firstDay)
        let path = HistoryTreeBuilder.path(to: reachable, top: top, calendar: SessionStore.historyCalendar)
        guard place.span.end > top.firstDay, let index = path.firstIndex(where: { $0.level == place.level }) else {
            navigateHistory(to: nil)
            return
        }
        animated(Tokens.Motion.reveal) {
            let newOpen = Array(path.prefix(through: index))
            let newFocus = HistoryFocus.row(path[index])
            if historySession != nil { historySession = nil }
            if historyOpen != newOpen { historyOpen = newOpen }
            if historyFocus != newFocus { historyFocus = newFocus }
            issueHistoryScroll(target: path[index].id)
        }
    }

    /// A session row clicked: the rail describes it. Its day is opened if
    /// it was not, so the row is on screen.
    func selectHistory(session thread: UUID, on day: Date) {
        let day = SessionStore.historyCalendar.startOfDay(for: day)
        if historyOpen.last?.level != .day || historyOpen.last?.start != day { openHistory(day: day) }
        let pick = HistorySessionPick(thread: thread, day: day)
        let focus = HistoryFocus.session(thread: thread, day: day)
        guard historySession != pick || historyFocus != focus else { return }
        animated(Tokens.Motion.selection) {
            if historySession != pick { historySession = pick }
            if historyFocus != focus { historyFocus = focus }
        }
    }

    private func historyVisible() -> [HistoryFocus] {
        guard let store else { return [] }
        // An open day is the dashboard's day story; its cards are reached
        // with Tab and VoiceOver, as they are on the dashboard.
        return HistoryTreeBuilder.visible(open: historyOpen, rows: { store.historyRows(under: $0) },
                                          threads: { _ in [] })
    }

    /// ↑ and ↓: one visible row at a time. With no focus, ↓ lands on the
    /// first row and ↑ on the last.
    func stepHistoryFocus(by delta: Int) {
        let stops = historyVisible()
        guard !stops.isEmpty else { return }
        let next: HistoryFocus
        if let current = historyFocus, let index = stops.firstIndex(of: current) {
            next = stops[max(0, min(stops.count - 1, index + delta))]
        } else {
            next = delta > 0 ? stops[0] : stops[stops.count - 1]
        }
        // A key press moves at once: motion on an action repeated
        // hundreds of times a day reads as lag.
        if historyFocus != next { historyFocus = next }
        if case .session(let thread, let day) = next {
            let pick = HistorySessionPick(thread: thread, day: day)
            if historySession != pick { historySession = pick }
        }
        let target: String
        switch next {
        case .row(let place): target = place.id
        case .session(let thread, let day): target = HistorySessionPick(thread: thread, day: day).scrollID
        }
        issueHistoryScroll(target: target)
    }

    /// Return: open or fold the focused row; select the focused session.
    func activateHistoryFocus() {
        switch historyFocus {
        case .row(let place): toggleHistory(place)
        case .session(let thread, let day): selectHistory(session: thread, on: day)
        case nil: stepHistoryFocus(by: 1)
        }
    }

    /// → opens a folded row; ← folds an open one, or moves to its parent.
    func moveHistoryFocus(open: Bool) {
        guard case .row(let place) = historyFocus, let depth = historyDepth(of: place) else {
            if !open, case .session(_, let day) = historyFocus,
               let dayPlace = historyOpen.last, dayPlace.level == .day, dayPlace.start == day {
                historyFocus = .row(dayPlace)
            }
            return
        }
        let isOpen = historyOpen.indices.contains(depth) && historyOpen[depth] == place
        if open, !isOpen { toggleHistory(place) }
        if !open {
            if isOpen { toggleHistory(place) } else if depth > 0 {
                historyFocus = .row(historyOpen[depth - 1])
            }
        }
    }

    /// Surfaces transition on these values, and a transition runs only
    /// inside an animated transaction. A value animation on a container
    /// animates properties; it does not animate one view being replaced by
    /// another. Every button, key command and AppKit callback that changes
    /// these values comes through here, so the transaction is made here.
    private func animated(_ animation: Animation, _ body: () -> Void) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            body()
        } else {
            withAnimation(animation) { body() }
        }
    }

    /// Incremented whenever `.settings` is requested so clicking the toolbar
    /// gear or opening the category editor still surfaces an already-open
    /// Settings window that fell behind the main window.
    @Published private(set) var settingsOpenRequest = 0

    private(set) var dayReviewDate: Date?

    func openDayReview(_ date: Date) {
        presentSheet(.dailyReview, reviewDate: date)
    }

    func openSheet(_ kind: StorySheetKind) {
        let date = kind == .dailyReview && workspace == .history && historyPage == .timeline
            ? reviewSelectedDate : nil
        presentSheet(kind, reviewDate: date)
    }

    private func presentSheet(_ kind: StorySheetKind, reviewDate: Date? = nil) {
        dayReviewDate = reviewDate
        if reportSession != nil { reportSession = nil }
        sheet = kind
        if kind == .settings { settingsOpenRequest &+= 1 }
    }

    func closeSheet() {
        if sheet == .settings { focusRestorationRequest = .settings }
        dismissSheet()
    }

    /// Takes the sheet down without handing focus back to the control that
    /// opened it, for a caller that moves focus itself (Ask's side panel).
    func dismissSheet() {
        sheet = nil
    }

    func consumeFocusRestorationRequest() {
        focusRestorationRequest = nil
    }

    func revealApplication() {
        // A generic window-open action brings the window forward as it was,
        // as Finder and the Dock do: an open sheet and what is typed in it
        // stay. Settings has a window of its own, so its route is let go.
        if sheet == .settings { closeSheet() }
    }

    /// The navigation model owns the route, while SessionStore owns the day.
    /// Bind once at the production composition root; deferred requests from a
    /// menu before the window exists are consumed here as well.
    func connect(to store: SessionStore) {
        guard self.store !== store else { return }
        self.store = store
        if store.period != .day { store.period = .day }
        // Binding happens at launch, before any window exists. Visibility is
        // the story canvas's to claim when it appears; claiming it here kept
        // the dashboard rebuilding every second behind a window never opened.
        refreshStory()
    }

    /// History's search reads the archive's day index, so the review read
    /// model stays live only while History is showing.
    private func refreshStory() {
        guard let store else { return }
        store.setReviewVisible(workspace == .history && historyPage == .timeline)
        store.refreshDashboard()
    }

    func openSettings() {
        openSheet(.settings)
    }

    func openSettings(section: SettingsSection) {
        settingsSection = section
        settingsQuery = ""
        highlightedSettingsPanel = nil
        openSheet(.settings)
    }

    func jumpToSettingsPanel(section: SettingsSection, panelTitle: String?) {
        settingsSection = section
        settingsQuery = ""
        highlightedSettingsPanel = panelTitle
        settingsHighlightToken &+= 1
        openSheet(.settings)
    }

    func clearHighlightedSettingsPanel() {
        if highlightedSettingsPanel != nil {
            highlightedSettingsPanel = nil
        }
    }

    func focusSettingsSearch() {
        settingsSearchFocusRequest &+= 1
    }

    /// Asks the Settings window to close itself (e.g. before replaying the
    /// welcome tour over Story).
    func closeSettingsWindow() {
        if sheet == .settings { closeSheet() }
        settingsCloseRequest &+= 1
    }

    /// Routes the Find command (⌘F) contextually: when Settings is key it
    /// focuses Search Daybook; otherwise it opens History and focuses History
    /// search. Returns true when the main window should be brought forward.
    @discardableResult
    func performFindCommand(settingsWindowIsKey: Bool) -> Bool {
        if settingsWindowIsKey {
            focusSettingsSearch()
            return false
        }
        findInHistory()
        return true
    }

    /// Opens Settings › Activities on App categories, optionally pre-filling
    /// the app search box so jumping from a timeline or report row lands right
    /// on that app.
    func openAppCategories(search: String? = nil) {
        appCategorySearch = search?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        appCategorySearchRequest &+= 1
        openSettings(section: .appCategories)
    }

    /// Apps observed in usage during the last 14 days, ordered most recently
    /// used first, derived from the store's cached snapshot.
    var recentObservedApps: [InstalledApplication] {
        guard let store, let snapshot = store.effectiveUsageSnapshot else { return [] }
        return Self.recentObservedApps(from: snapshot.sessions, now: store.now())
    }

    nonisolated static func recentObservedApps(from sessions: [AppUsageSession],
                                               now: Date,
                                               windowDays: Int = 14) -> [InstalledApplication] {
        let cutoff = now.addingTimeInterval(-TimeInterval(windowDays) * 86_400)
        var latestByID: [String: (name: String, lastUsed: Date)] = [:]
        for session in sessions where session.end >= cutoff {
            let key = ActivityRule.normalisedBundleID(session.bundleID) ?? session.bundleID.lowercased()
            guard !key.isEmpty else { continue }
            if let existing = latestByID[key] {
                if session.end > existing.lastUsed {
                    latestByID[key] = (session.appName, session.end)
                }
            } else {
                latestByID[key] = (session.appName, session.end)
            }
        }
        return latestByID
            .sorted { lhs, rhs in
                if lhs.value.lastUsed != rhs.value.lastUsed { return lhs.value.lastUsed > rhs.value.lastUsed }
                return lhs.value.name.localizedCaseInsensitiveCompare(rhs.value.name) == .orderedAscending
            }
            .map { InstalledApplication(bundleID: $0.key, name: $0.value.name, url: nil, isInstalled: false) }
    }

    /// Settings, on the Categories section, with the editor already open. The
    /// pickers open the floating `CategoryEditorPanel` instead; this is the
    /// deep link for anything that wants the full list.
    func openReport(for session: DaySession) {
        animated(Tokens.Motion.reveal) { reportSession = session }
    }

    func showWhatsNew(_ notes: WhatsNew) {
        animated(Tokens.Motion.reveal) { whatsNew = notes }
    }

    func closeWhatsNew() {
        guard let version = whatsNew?.current.version else { return }
        animated(Tokens.Motion.dismiss) { whatsNew = nil }
        onWhatsNewRead?(version)
    }

    func closeReport() {
        animated(Tokens.Motion.dismiss) { reportSession = nil }
    }

    func openCategoryEditor(_ request: CategoryEditorRequest) {
        settingsSection = .categories
        settingsQuery = ""
        categoryEditorRequest = CategoryEditorTicket(id: (categoryEditorRequest?.id ?? 0) &+ 1,
                                                     request: request)
        openSheet(.settings)
    }

    /// ⌘7, the Session Controls menu item, History's pill and the tour: the
    /// story, with the cursor in the bar's activity field.
    func focusSessionControls() {
        animated(Tokens.Motion.swap) {
            reportSession = nil
            sheet = nil
            workspace = .story
        }
        focusRestorationRequest = .sessionControls
    }

    func noteActivityFieldEngaged() {
        if !activityFieldEngaged { activityFieldEngaged = true }
    }

    func returnToStory() {
        consumeHistorySearchFocus()
        animated(Tokens.Motion.swap) {
            reportSession = nil
            sheet = nil
            workspace = .story
        }
    }

    /// True when `findInHistory()` was requested before `HistoryFindBar`
    /// mounted, so it can claim focus on mount without stealing focus on later
    /// normal History visits.
    var hasPendingHistorySearchFocus: Bool {
        historySearchFocusRequest != consumedHistorySearchFocusRequest
    }

    func consumeHistorySearchFocus() {
        consumedHistorySearchFocusRequest = historySearchFocusRequest
    }

    /// History, with the cursor in its search field.
    func findInHistory() {
        // Announce Find before a new timeline can restore its saved session.
        // Reopening an active timeline would consume the request mid-command.
        historySearchFocusRequest &+= 1
        if workspace != .history || historyPage != .timeline || sheet != nil || reportSession != nil {
            open(tab: .review)
        }
    }

    /// History, with its calendar open to pick a day.
    func goToDate() {
        open(tab: .review)
        historyCalendarRequest &+= 1
    }
}
