import SwiftUI
import AppKit

/// History's column: the top period's headline, the search, and the tree
/// of rows that unfolds in place. A search replaces the tree with the days
/// that matched, each open to its matching sessions.
struct HistoryTree: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var navigation: MainWindowModel
    @Environment(\.focusInterfaceDensity) private var density
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Rows are buttons, and a clicked button never takes focus on macOS,
    /// so a click hands focus to the tree itself: ↑, ↓, ←, →, Return and
    /// Escape then reach it. The search field keeps its own cursor.
    @FocusState private var treeFocused: Bool
    /// Non-observed mount generation so disappearing cancels pending deferred
    /// scrolls without triggering extra body evaluations.
    private final class ScrollLifecycle {
        var generation = 0
    }

    /// What the pointer picks out, in the grid or on a row; held, not observed.
    @State private var link: HistoryGridLink
    @State private var scrollLifecycle = ScrollLifecycle()
    var scrolls: Bool

    init(store: SessionStore, navigation: MainWindowModel, scrolls: Bool = true) {
        self.store = store
        self.navigation = navigation
        self.scrolls = scrolls
        let initialLink = HistoryGridLink()
        if case .row(let place) = navigation.historyFocus {
            initialLink.focusedSpan = place.span
        }
        _link = State(initialValue: initialLink)
    }

    /// Captures the exact conditions under which a deferred scroll may run.
    struct ScrollTicket {
        let generation: Int
        let request: Int
        let target: String
        let filter: HistoryFilter
        let session: HistorySessionPick?

        // A chart or rail day jump moves the list without selecting a result.
        var takesKeyboardFocus: Bool { !filter.isActive || !target.hasPrefix("day-") }

        @MainActor
        func isCurrent(generation currentGeneration: Int, navigation: MainWindowModel, store: SessionStore) -> Bool {
            guard currentGeneration == generation,
                  navigation.workspace == .history,
                  navigation.historyPage == .timeline,
                  navigation.historyScrollRequest == request,
                  navigation.historyScrollTarget == target,
                  navigation.historyScrollFilter == filter,
                  store.historyFilter == filter else {
                return false
            }
            if target.hasPrefix("session-") {
                guard let session, session.scrollID == target, navigation.historySession == session else { return false }
                return store.historyShowsSession(session)
            }
            return !filter.isActive || target.hasPrefix("day-")
        }
    }

    static let keyboardHint = "Up and down arrows move through the rows; Return opens or folds one; "
        + "left and right fold and open; Escape folds the deepest open row"

    private var isEmptyArchive: Bool { !store.historyFilter.isActive && !store.hasHistoryTimelineEvidence }

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("tree.body")
        #endif
        let insets = StoryStyle.columnInsets(for: density)
        let searched = store.historyFilter.isActive ? store.historyJournal() : nil
        let lens = searched == nil ? nil : store.historyAppLens()
        let path = searched == nil && !isEmptyArchive ? crumbs : []
        let summary = searched.map { $0.isEmpty ? nil : Self.matchSummary($0) } ?? nil
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                // The count is in the field; the headline below adds it up.
                HistoryFindBar(store: store,
                               focusRequest: navigation.historySearchFocusRequest,
                               hasPendingFocus: navigation.hasPendingHistorySearchFocus,
                               onConsumeFocusRequest: { navigation.consumeHistorySearchFocus() },
                               matchCount: searched.map { Self.fieldCount($0, lens: lens) },
                               rescue: navigation.searchRescue)
                    .coachAnchor(.search)
                // A search replaces the tree, so there is no path to show; and
                // with nothing open the path is only the headline's own name.
                if path.count > 1 {
                    HistoryPathBar(crumbs: path) { crumb in
                        switch crumb.focus {
                        case .row(let place): navigation.navigateHistory(to: place)
                        case nil: navigation.navigateHistory(to: nil)
                        // The session is the place already; bring it back into view.
                        case .session: navigation.revealHistory(target: crumb.target, focus: crumb.focus)
                        }
                    }
                }
            }
            .padding(EdgeInsets(top: insets.top, leading: insets.leading,
                                bottom: Tokens.Space.m, trailing: insets.trailing))
            Divider()
            ScrollViewReader { proxy in
                pane { content(searched: searched, lens: lens, insets: insets) }
                    // Key focus lives on a point-sized proxy off the left edge:
                    // ↑, ↓, ←, →, Return and Escape reach both the tree and
                    // active search results without drawing a frame around the pane.
                    .overlay(alignment: .topLeading) {
                        Color.clear
                            .frame(width: 0, height: 0)
                            .offset(x: -4_000) // zoom: fixed, far enough off the left edge at any zoom
                            .focusable()
                            .focused($treeFocused)
                            .accessibilityHidden(true)
                    }
                    .onMoveCommand { direction in
                        handleMove(direction, searched: searched, lens: lens)
                    }
                    .onCommand(#selector(NSStandardKeyBindingResponding.insertNewline(_:))) {
                        handleActivate(searched: searched, lens: lens)
                    }
                    .onExitCommand {
                        handleEscape(searched: searched)
                    }
                    .onChange(of: navigation.historyScrollRequest) {
                        #if DAYBOOK_VERIFICATION
                        HistoryPerformance.count("scroll.request")
                        #endif
                        guard let target = navigation.historyScrollTarget else { return }
                        let ticket = ScrollTicket(
                            generation: scrollLifecycle.generation,
                            request: navigation.historyScrollRequest,
                            target: target,
                            filter: navigation.historyScrollFilter,
                            session: target.hasPrefix("session-") ? navigation.historySession : nil
                        )
                        let isValid = {
                            ticket.isCurrent(generation: scrollLifecycle.generation,
                                             navigation: navigation,
                                             store: store)
                        }
                        guard isValid() else { return }
                        if ticket.takesKeyboardFocus && !treeFocused { treeFocused = true }
                        // A frame later, once the rows that opened or folded are
                        // laid out: measured against the old layout, a scroll after
                        // a long day folded stopped where the day had been, below
                        // the end of the list, and the column showed blank.
                        // No animation: it follows the arrow keys, like a file browser.
                        DispatchQueue.main.async {
                            guard isValid() else { return }
                            if ticket.filter.isActive, let session = ticket.session {
                                // A result's day is built only near the view: bring the
                                // day there first, then the session's card inside it.
                                proxy.scrollTo(JournalEntry.dayID(session.day))
                                proxy.scrollTo(ticket.target, anchor: .center)
                                DispatchQueue.main.async {
                                    guard isValid() else { return }
                                    proxy.scrollTo(ticket.target, anchor: .center)
                                }
                            } else {
                                proxy.scrollTo(ticket.target, anchor: ticket.target.hasPrefix("session-") ? .center : .top)
                            }
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StoryStyle.canvas)
        .announcesChanges(to: summary.map(DurationText.spoken(in:)))
        .onAppear { navigation.prepareHistory() }
        .onDisappear { scrollLifecycle.generation &+= 1 }
        // Keyboard movement changes the spotlight. Keep the navigation
        // subscription here so the month buttons survive a focus or scroll.
        .onChange(of: navigation.historyFocus, initial: true) { _, focus in
            let next: DateInterval?
            if case .row(let place) = focus { next = place.span } else { next = nil }
            if link.focusedSpan != next { link.focusedSpan = next }
        }
        // Midnight re-clips the rows holding today, and a longer record can
        // step the top up: the open path is re-read as the rows now drawn.
        .onChange(of: store.historyTop()) { navigation.reconcileHistory() }
        .storyRenderEvidence(isEmptyArchive ? .historyEmpty : .historyTree)
    }

    @ViewBuilder private func pane<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if scrolls {
            ScrollView { content() }
        } else {
            content().frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func content(searched: [JournalEntry]?, lens: HistoryAppLens?, insets: EdgeInsets) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Above every branch: a History emptied by omitted records still
            // says why, rather than reading as "Nothing recorded yet".
            HistoryIntegrityNotices(notices: store.historyIntegrityNotices, insets: insets)
            // An app used only outside sessions has no matching session, but
            // still has a story to tell.
            if let searched, searched.isEmpty, lens?.days.isEmpty ?? true {
                VStack(spacing: Tokens.Space.m) {
                    EmptyState("No matching sessions", detail: HistorySearchChips.emptyDetail(store.historyParsedSearch,
                                                                                      runningMatches: store.runningSessionMatchesSearch),
                               icon: "magnifyingglass")
                    Button("Clear all filters") {
                        store.clearHistoryFilters()
                    }
                    .buttonStyle(StoryActionStyle())
                    .help("Clear search text and all active filters")
                }
                .frame(maxWidth: .infinity)
                .padding(insets)
            } else if isEmptyArchive {
                emptyArchive.padding(insets)
            } else {
                VStack(alignment: .leading, spacing: Tokens.Space.xl) {
                    if let searched {
                        // The record's headline describes the record, not the
                        // matches: a search opens with its own.
                        HistorySearchColumn(store: store, navigation: navigation, entries: searched, lens: lens,
                                            onTakeFocus: { treeFocused = true })
                    } else {
                        // The open day has its own headline and a path back to All History.
                        if navigation.historyOpen.last?.level != .day {
                            headline
                            #if DAYBOOK_VERIFICATION
                            if HistoryPerformance.omission != .grid {
                                overview
                            }
                            #else
                            overview
                            #endif
                        }
                        #if DAYBOOK_VERIFICATION
                        if HistoryPerformance.omission != .rows { tree }
                        #else
                        tree
                        #endif
                    }
                }
                .padding(EdgeInsets(top: insets.top, leading: insets.leading - HistoryRowLayout.inset,
                                    bottom: insets.bottom, trailing: insets.trailing - HistoryRowLayout.inset))
            }
        }
    }

    @ViewBuilder private var overview: some View {
        if let data = store.historyOverview() {
            HistoryOverviewGrid(data: data, navigation: navigation, link: link)
                .equatable()
        }
    }

    private var crumbs: [HistoryCrumb] {
        let session = navigation.historySession.flatMap { pick in
            store.journalSession(thread: pick.thread, on: pick.day).map {
                (thread: pick.thread, day: pick.day, title: $0.workType.sessionTitle(named: $0.name))
            }
        }
        return HistoryPath.crumbs(top: store.historyTop(), open: navigation.historyOpen, session: session,
                                  today: store.now(), calendar: SessionStore.historyCalendar)
    }

    private var headline: some View {
        let summary = store.historySummary()
        let line = HistoryRowText.headline(top: store.historyTop(), summary: summary,
                                           calendar: SessionStore.historyCalendar)
        return StoryHeadline(eyebrow: line.eyebrow, sentence: line.sentence, facts: line.facts,
                             highlight: line.highlight)
            .padding(.horizontal, HistoryRowLayout.inset)
            .id(HistoryPath.topID)
    }

    /// The root spine's leading edge, so it runs through the root rows' dots:
    /// past the gutter, then the 2-point line centred on the dot.
    static func spineLeading(for rootLevel: HistoryLevel) -> CGFloat {
        HistoryPeriodRow.gutterWidth(for: rootLevel) + HistoryRowLayout.inset + HistoryTreeRow.dotSize / 2 - 1.zoomed
    }

    private var tree: some View {
        // One pass over the root rows, not one per row at every redraw.
        let facts = store.historyRowFacts()
        let openPath = navigation.historyOpen
        let focus = navigation.historyFocus
        let pickedSession = navigation.historySession
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(store.historyRows(under: nil)) { row in
                let nav = HistoryTreeRow.RowNavigation.forRow(
                    place: row.place,
                    depth: 0,
                    openPath: openPath,
                    focus: focus,
                    pickedSession: pickedSession
                )
                HistoryTreeRow(store: store, navigation: navigation, row: row, depth: 0, link: link,
                               facts: facts[row.id] ?? .none, nav: nav)
                    .equatable()
            }
        }
        // The spine the top cards hang from, through their dots.
        .background(alignment: .leading) {
            Rectangle()
                .fill(StoryStyle.line)
                .frame(width: 2.zoomed)
                .padding(.leading, Self.spineLeading(for: store.historyTop().rootLevel))
                .padding(.vertical, Tokens.Space.l)
                .accessibilityHidden(true)
        }
        // Once the tree leaves, as when a search takes over, no cell stays lowered.
        .onDisappear(perform: link.clear)
        .coachAnchor(.journal)
    }

    private func handleMove(_ direction: MoveCommandDirection, searched: [JournalEntry]?, lens: HistoryAppLens?) {
        if let searched {
            guard direction == .up || direction == .down else { return }
            let current: HistorySessionPick? = navigation.historySession ?? {
                if case .session(let thread, let day) = navigation.historyFocus {
                    return HistorySessionPick(thread: thread, day: day)
                }
                return nil
            }()
            guard let next = HistorySearchList.pick(after: current, by: direction == .down ? 1 : -1, store: store,
                                                    entries: searched, lens: lens) else { return }
            navigation.selectHistory(session: next.thread, on: next.day)
            navigation.revealHistory(target: next.scrollID, focus: .session(thread: next.thread, day: next.day))
            if let spoken = Self.spoken(.session(thread: next.thread, day: next.day), store: store,
                                        open: navigation.historyOpen) {
                Announcement.post(spoken)
            }
            return
        }
        switch direction {
        case .up: navigation.stepHistoryFocus(by: -1)
        case .down: navigation.stepHistoryFocus(by: 1)
        case .left: navigation.moveHistoryFocus(open: false)
        case .right: navigation.moveHistoryFocus(open: true)
        @unknown default: return
        }
        if let spoken = Self.spoken(navigation.historyFocus, store: store, open: navigation.historyOpen) {
            Announcement.post(spoken)
        }
    }

    private func handleActivate(searched: [JournalEntry]?, lens: HistoryAppLens?) {
        if let searched {
            if let pick = navigation.historySession, store.historyShowsSession(pick) {
                store.clearHistoryFilters()
                navigation.openHistory(day: pick.day)
            } else if let first = HistorySearchList.pick(after: nil, by: 1, store: store,
                                                            entries: searched, lens: lens) {
                navigation.selectHistory(session: first.thread, on: first.day)
                navigation.revealHistory(target: first.scrollID, focus: .session(thread: first.thread, day: first.day))
            }
            return
        }
        navigation.activateHistoryFocus()
    }

    private func handleEscape(searched: [JournalEntry]?) {
        if searched != nil {
            if navigation.historySession != nil {
                navigation.navigateHistory(to: navigation.historyOpen.last)
            } else {
                store.clearHistoryFilters()
            }
            return
        }
        navigation.foldDeepestHistory()
    }

    /// `12 sessions match · 8h 20m of focus`, then `· 2 breaks` when breaks
    /// matched too; `2 breaks match` when only breaks did.
    static func matchSummary(_ entries: [JournalEntry]) -> String {
        let (sessions, breaks, worked) = tally(entries)
        let breakCount = breaks == 1 ? "1 break" : "\(breaks) breaks"
        if sessions == 0 && breaks > 0 { return breakCount + (breaks == 1 ? " matches" : " match") }
        let noun = sessions == 1 ? "session matches" : "sessions match"
        let summary = "\(sessions) \(noun) · \(Tokens.duration(worked)) of focus"
        return breaks > 0 ? summary + " · " + breakCount : summary
    }

    /// `12 sessions`, `12 sessions · 2 breaks`, `2 breaks` or `No matches`:
    /// the count in the field while a search runs.
    static func matchCount(_ entries: [JournalEntry]) -> String {
        let (sessions, breaks, _) = tally(entries)
        let sessionCount = sessions == 1 ? "1 session" : "\(sessions) sessions"
        let breakCount = breaks == 1 ? "1 break" : "\(breaks) breaks"
        switch (sessions, breaks) {
        case (0, 0): return "No matches"
        case (0, _): return breakCount
        case (_, 0): return sessionCount
        default: return sessionCount + " · " + breakCount
        }
    }

    /// The field's count. A picked app counts the sessions its story lists,
    /// the running one included, and one used only outside sessions says so
    /// rather than "No matches" over its own story.
    static func fieldCount(_ entries: [JournalEntry], lens: HistoryAppLens?) -> String {
        guard let lens else { return matchCount(entries) }
        switch lens.sessions.count {
        case 0: return lens.outsideTotal > 0 ? "Outside sessions only" : "No sessions"
        case 1: return "1 session"
        case let count: return "\(count) sessions"
        }
    }

    static func tally(_ entries: [JournalEntry]) -> (sessions: Int, breaks: Int, worked: TimeInterval) {
        var sessions = 0
        var breaks = 0
        var worked: TimeInterval = 0
        for case .day(let day) in entries {
            sessions += day.matchingSessions
            breaks += day.breaks
            worked += day.focused
        }
        return (sessions, breaks, worked)
    }

    /// What a row says when the keyboard lands on it: its VoiceOver label,
    /// with whether it is open. Nothing for a place the tree no longer draws.
    static func spoken(_ focus: HistoryFocus?, store: SessionStore, open: [HistoryPlace]) -> String? {
        switch focus {
        case .row(let place):
            let top = store.historyTop()
            let depth = place.level.rawValue - top.rootLevel.rawValue
            guard depth >= 0 else { return nil }
            var parent: HistoryPlace?
            if depth > 0 {
                let path = HistoryTreeBuilder.path(to: place.start, top: top, calendar: SessionStore.historyCalendar)
                guard path.indices.contains(depth - 1) else { return nil }
                parent = path[depth - 1]
            }
            guard let row = store.historyRows(under: parent).first(where: { $0.place == place }) else { return nil }
            let isOpen = open.indices.contains(depth) && open[depth] == place
            // A top row is read with the line under its sentence, as its label is.
            let facts = depth == 0 ? store.historyRowFacts()[row.id] ?? .none : .none
            return DurationText.spoken(in: HistoryRowText.spoken(row, today: store.now(), isOpen: isOpen, depth: depth,
                                                                calendar: SessionStore.historyCalendar, facts: facts))
        case .session(let thread, let day):
            return store.journalSession(thread: thread, on: day).map(HistorySessionRow.spokenLabel)
        case nil:
            return nil
        }
    }

    private var emptyArchive: some View {
        StoryTile(title: "Nothing recorded yet", trailing: nil) {
            Text("Days you record appear here, newest first.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            StartButton(title: "Start Focus", fills: false) {
                navigation.focusSessionControls()
            }
            .fixedSize()
            .accessibilityHint("Returns to Today, with the cursor in the activity field")
        }
        .frame(maxWidth: 520.zoomed, alignment: .leading)
    }
}
