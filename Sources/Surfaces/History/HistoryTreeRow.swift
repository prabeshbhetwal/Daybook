import SwiftUI

/// One row on the spine, and under it, when open, its children one step in.
struct HistoryTreeRow: View, Equatable {
    /// Narrowed navigation inputs for one row so unrelated focus steps,
    /// scroll requests, and path edits leave closed rows and open days alone.
    struct RowNavigation: Equatable {
        let isOpen: Bool
        let isDeepestOpen: Bool
        let pickedThread: UUID?
        /// Populated only for open container rows (non-day).
        let openPath: [HistoryPlace]
        let pickedSession: HistorySessionPick?

        static func forRow(
            place: HistoryPlace,
            depth: Int,
            openPath: [HistoryPlace],
            pickedSession: HistorySessionPick?
        ) -> RowNavigation {
            let isOpen = openPath.indices.contains(depth) && openPath[depth] == place
            let isContainer = isOpen && place.level != .day
            return RowNavigation(
                isOpen: isOpen,
                isDeepestOpen: isOpen && openPath.count == depth + 1,
                pickedThread: isOpen && place.level == .day
                    ? pickedSession.flatMap { $0.day == place.start ? $0.thread : nil } : nil,
                openPath: isContainer ? openPath : [],
                pickedSession: isContainer ? pickedSession : nil
            )
        }
    }

    /// Observed directly so all store-driven updates (live ticks, beats,
    /// settings, notes, agents, edits/Undo, midnight) stay exact.
    @ObservedObject var store: SessionStore
    /// The tree passes the open path. The publisher below supplies focus per row.
    let navigation: MainWindowModel
    let row: HistoryRow
    let depth: Int
    /// Not observed: a row only writes what it points at, for the grid to read.
    let link: HistoryGridLink
    /// What stands out about a first-view period row; nested rows have none.
    var facts: HistoryRowFacts = .none
    /// Narrowed navigation state, always populated (legacy callers snapshot on init).
    let nav: RowNavigation
    /// The span this row put on the link, so it releases that one even if the
    /// row's own span has grown since (the period holding today, at a refresh).
    @State private var pointedSpan: DateInterval?
    @State private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var indent: CGFloat { Tokens.Space.l }
    static var dotSize: CGFloat { 8.zoomed }

    init(
        store: SessionStore,
        navigation: MainWindowModel,
        row: HistoryRow,
        depth: Int,
        link: HistoryGridLink,
        facts: HistoryRowFacts = .none,
        nav: RowNavigation? = nil
    ) {
        self.store = store
        self.navigation = navigation
        self.row = row
        self.depth = depth
        self.link = link
        self.facts = facts
        _isFocused = State(initialValue: navigation.historyFocusedRowSnapshot == row.place)
        self.nav = nav ?? RowNavigation.forRow(
            place: row.place,
            depth: depth,
            openPath: navigation.historyOpen,
            pickedSession: navigation.historySession
        )
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store
            && lhs.navigation === rhs.navigation
            && lhs.link === rhs.link
            && lhs.row == rhs.row
            && lhs.depth == rhs.depth
            && lhs.facts == rhs.facts
            && lhs.nav == rhs.nav
    }

    private var canToggle: Bool { nav.isOpen || !row.isEmpty }
    private var today: Date { store.now() }

    var body: some View {
        let active = nav
        #if DAYBOOK_VERIFICATION
        let _ = link.recordFocus?(row.place, isFocused)
        let _ = HistoryPerformance.count("row.body", store: store)
        let _ = HistoryPerformance.count(active.isOpen ? "row.open.body" : "row.closed.body", store: store)
        #endif
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if isPeriod {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(HistoryRowText.gutter(row.place, calendar: SessionStore.historyCalendar))
                            .font(Tokens.Typography.body.monospacedDigit())
                            .foregroundStyle(StoryStyle.supportingInk)
                            .lineLimit(1)
                            .frame(width: gutter, alignment: .trailing)
                            // The row's own label names the period.
                            .accessibilityHidden(true)
                        header(nav: active)
                    }
                } else {
                    header(nav: active)
                }
            }
            // The grid keeps this row's days at full strength while it is pointed at.
            // Each clears only its own span, so the next row's arrival is not undone.
            .onHover { inside in
                if inside {
                    pointedSpan = row.place.span
                    link.span = row.place.span
                } else { releaseLink() }
            }
            // Only the old and new highlights change when the selection moves.
            .onReceive(navigation.$historyFocus) { focus in
                let next = focus == .row(row.place)
                if isFocused != next { isFocused = next }
            }
            .onDisappear(perform: releaseLink)
            if active.isOpen {
                children(nav: active)
                    .padding(.leading, Self.indent)
                    .overlay(alignment: .leading) { spine }
                    // Under the row's dot, which the gutter moved along.
                    .padding(.leading, gutter)
                    .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
            }
        }
        .id(row.id)
    }

    /// The periods the record is first divided into: a timeline of weeks,
    /// months or years. A day stays a row, since it opens the day's own story.
    private var isPeriod: Bool { depth == 0 && row.place.level != .day }
    private var gutter: CGFloat { isPeriod ? HistoryPeriodRow.gutterWidth(for: row.place.level) : 0 }

    /// Whether the whole button tints under the pointer. A period row tints
    /// its own card instead (`HistoryPeriodRow`): its button also holds the
    /// dot and the padding around the card, and a tint there overhangs it.
    static func buttonTints(isEmpty: Bool, isPeriod: Bool) -> Bool { !isEmpty && !isPeriod }

    private func releaseLink() {
        if let pointed = pointedSpan, link.span == pointed { link.span = nil }
        pointedSpan = nil
    }

    private func header(nav active: RowNavigation) -> some View {
        let titleText = HistoryRowText.title(row.place, today: today, calendar: SessionStore.historyCalendar)
        let factsText = HistoryRowText.facts(row, today: today)
        let entries = row.place.level == .day ? store.historyStripEntries(on: row.place.start) : []
        let showsFacts = !active.isOpen || showsTotal(for: entries)
        let rowHelp = showsFacts ? "\(titleText) · \(factsText)" : titleText
        return Group {
            Button { navigation.toggleHistory(row.place) } label: {
                if isPeriod {
                    HistoryPeriodRow(store: store, row: row, facts: facts,
                                     isCurrent: row.place.span.holds(store.historyTop().today),
                                     isOpen: active.isOpen, isFocused: isFocused)
                } else {
                    plainHeader(titleText: titleText, factsText: showsFacts ? factsText : nil, entries: entries,
                                isOpen: active.isOpen, isFocused: isFocused)
                }
            }
            .buttonStyle(StoryPressStyle(hovers: Self.buttonTints(isEmpty: !canToggle, isPeriod: isPeriod),
                                         cornerRadius: isPeriod ? StoryStyle.entryRadius : Tokens.Radius.nested))
            .disabled(!canToggle)
            // The label replaces what the button shows; ignoring its children
            // as well took the button's press with them.
            .accessibilityLabel(HistoryRowText.spoken(row, today: today, isOpen: active.isOpen, depth: depth,
                                                      calendar: SessionStore.historyCalendar, facts: facts))
            .accessibilityAddTraits(isFocused ? .isSelected : [])
            .accessibilityHint(canToggle ? HistoryTree.keyboardHint : "")
            // The header's own click, for a reader who looks for it in a menu.
            .contextMenu {
                RowContextMenu(items: HistoryRowMenu.items(isEmpty: row.isEmpty, isOpen: active.isOpen)) { _ in
                    navigation.toggleHistory(row.place)
                }
            }
        }
        .help(isPeriod ? "" : rowHelp)
    }

    private func plainHeader(titleText: String, factsText: String?, entries: [DayEntry],
                             isOpen: Bool, isFocused: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            Self.dot(row)
            Text(titleText)
                .font(row.place.level == .day ? Tokens.Typography.label
                                              : Tokens.Typography.rowTitle)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: Tokens.Space.s)
            if let factsText {
                Text(durations: factsText)
                    .font(Tokens.Typography.body.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            bars(entries)
            // The same chevron the period and session cards end on, so a row
            // that opens says so. An empty row has nothing to open.
            if canToggle {
                Image(systemName: "chevron.right")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
        }
        .padding(.vertical, Tokens.Space.xs)
        .padding(.horizontal, HistoryRowLayout.inset)
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
        .background(isFocused ? Tokens.Colour.focus.opacity(0.12) : Color.clear,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        .keyboardFocusRing(isFocused, cornerRadius: Tokens.Radius.nested)
        .contentShape(Rectangle())
    }

    /// A day of one finished session shows its figure on the session row.
    private func showsTotal(for entries: [DayEntry]) -> Bool {
        guard row.place.level == .day, row.focused > 0 else { return true }
        return HistoryDayHeader.showsTotal(day: JournalDay(date: row.place.start, focused: row.focused,
                                                           tracked: row.tracked, sessions: row.sessions),
                                           rows: entries)
    }

    /// A row's mark on the spine, shared with the first view's period rows.
    static func dot(_ row: HistoryRow) -> some View {
        let colour = dotColour(row)
        return Circle()
            .strokeBorder(colour, lineWidth: row.focused > 0 ? 0 : 1.5.zoomed)
            .background(Circle().fill(row.focused > 0 ? colour : Color.clear))
            .frame(width: dotSize, height: dotSize)
            .accessibilityHidden(true)
    }

    private static func dotColour(_ row: HistoryRow) -> Color {
        if let type = row.mainWorkType { return Tokens.Palette.workType(type) }
        return row.isEmpty ? StoryStyle.line : Tokens.Palette.warmGrey.opacity(0.7)
    }

    @ViewBuilder private func bars(_ entries: [DayEntry]) -> some View {
        if row.place.level == .day {
            HistoryDayStrip(date: row.place.start, entries: entries,
                            height: 6.zoomed, calendar: SessionStore.historyCalendar)
                .frame(maxWidth: 120.zoomed)
        } else if !row.bars.isEmpty {
            HistoryMonthBars(daily: row.bars.map(\.focused))
                .frame(maxWidth: 120.zoomed)
        }
    }

    /// The line the children hang from, under this row's dot.
    private var spine: some View {
        Rectangle()
            .fill(StoryStyle.line)
            .frame(width: 1)
            .padding(.leading, HistoryRowLayout.inset + Self.dotSize / 2)
            .padding(.vertical, Tokens.Space.xs)
            .accessibilityHidden(true)
    }

    /// Building a period note reads every day's Story. Only do that on request,
    /// while keeping written notes visible and past day notes automatic.
    @ViewBuilder private func note(nav active: RowNavigation) -> some View {
        if row.place.level != .year, row.sessions > 0, let writer = navigation.notes,
           active.isDeepestOpen || writer.state(for: row.place) != nil {
            PeriodNote(writer: writer, place: row.place, evidence: store.noteEvidence,
                       trigger: row.place.level == .day && !store.noteIsCurrent(row.place)
                           ? .automatic : .onRequest(label: "Write a Note"),
                       insets: EdgeInsets(top: Tokens.Space.m, leading: Tokens.Space.s, bottom: Tokens.Space.s,
                                          trailing: HistoryRowLayout.inset))
        }
    }

    @ViewBuilder private func children(nav active: RowNavigation) -> some View {
        if row.place.level == .day {
            VStack(alignment: .leading, spacing: 0) {
                note(nav: active)
                // The dashboard's own day, for this date: the same headline, the
                // same timeline, the same cards.
                HistoryOpenDayStory(store: store, navigation: navigation, day: row.place.start,
                                    pickedThread: active.pickedThread)
                    .equatable()
                    .padding(.vertical, Tokens.Space.m)
                    .padding(.leading, Tokens.Space.s)
                    // Every row and card keeps this inset from the column's edge;
                    // without it the day's cards ran past the week card above.
                    .padding(.trailing, HistoryRowLayout.inset)
            }
        } else {
            let rows = store.historyRows(under: row.place)
            // AnyView breaks the recursion in the opaque type; the tree is at
            // most four rows deep, so it costs nothing worth measuring.
            AnyView(Group {
                note(nav: active)
                ForEach(rows) { child in
                    let childNav = RowNavigation.forRow(
                        place: child.place,
                        depth: depth + 1,
                        openPath: active.openPath,
                        pickedSession: active.pickedSession
                    )
                    HistoryTreeRow(store: store, navigation: navigation, row: child, depth: depth + 1, link: link,
                                   nav: childNav)
                        .equatable()
                }
            })
        }
    }
}

/// Keep the open Story mounted while arrow keys move between tree rows.
private struct HistoryOpenDayStory: View, Equatable {
    @ObservedObject var store: SessionStore
    let navigation: MainWindowModel
    let day: Date
    let pickedThread: UUID?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store && lhs.navigation === rhs.navigation
            && lhs.day == rhs.day && lhs.pickedThread == rhs.pickedThread
    }

    var body: some View {
        let projection = store.storyDayProjection(on: day)
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.captureOpenDay(projection.sessions, store: store)
        #endif
        ProjectedDayStoryColumn(store: store, projection: projection,
                                context: .main, isHistory: true, onReview: navigation.openDayReview)
            .environment(\.pickedSessionThread, pickedThread)
    }
}
