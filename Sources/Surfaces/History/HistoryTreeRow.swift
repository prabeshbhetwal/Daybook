import SwiftUI

/// One row on the spine, and under it, when open, its children one step in.
struct HistoryTreeRow: View, Equatable {
    let store: SessionStore
    let navigation: MainWindowModel
    let row: HistoryRow
    let depth: Int
    /// Not observed: a row only writes what it points at, for the grid to read.
    let link: HistoryGridLink
    /// What stands out about a first-view period row; nested rows have none.
    let facts: HistoryRowFacts
    private let calendar: Calendar
    private let today: Date
    private let periodToday: Date
    /// Open rows also read the live Story and note models during rendering.
    /// Give each new input for an open row a fresh identity.
    private let openRender: UUID?
    private let isFocused: Bool
    private let parts: [HistorySplitPart]
    private let strip: [DayEntry]
    /// The span this row put on the link, so it releases that one even if the
    /// row's own span has grown since (the period holding today, at a refresh).
    @State private var pointedSpan: DateInterval?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var indent: CGFloat { Tokens.Space.l }
    static var dotSize: CGFloat { 8.zoomed }

    init(store: SessionStore, navigation: MainWindowModel, row: HistoryRow, depth: Int,
         link: HistoryGridLink, facts: HistoryRowFacts = .none) {
        self.store = store
        self.navigation = navigation
        self.row = row
        self.depth = depth
        self.link = link
        self.facts = facts
        let calendar = SessionStore.historyCalendar
        self.calendar = calendar
        let now = store.now()
        today = calendar.startOfDay(for: now)
        periodToday = store.periodCalendar.startOfDay(for: now)
        let open = navigation.historyOpen.indices.contains(depth) && navigation.historyOpen[depth] == row.place
        openRender = open ? UUID() : nil
        isFocused = navigation.historyFocus == .row(row.place)
        parts = depth == 0 && row.place.level != .day && row.focused > 0 ? store.historySplit(for: row.place) : []
        strip = !open && row.place.level == .day ? store.historyStripEntries(on: row.place.start) : []
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.openRender == rhs.openRender && lhs.row == rhs.row && lhs.depth == rhs.depth
            && lhs.facts == rhs.facts && lhs.calendar == rhs.calendar
            && lhs.today == rhs.today && lhs.periodToday == rhs.periodToday
            && lhs.isFocused == rhs.isFocused && lhs.parts == rhs.parts && lhs.strip == rhs.strip
            && lhs.store === rhs.store && lhs.navigation === rhs.navigation && lhs.link === rhs.link
    }

    private var isOpen: Bool { openRender != nil }
    private var canToggle: Bool { isOpen || !row.isEmpty }

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("row.body")
        let _ = HistoryPerformance.count(isOpen ? "row.open.body" : "row.closed.body")
        #endif
        // Only the unfolded day needs a full Story. Today's projection is intentionally uncached.
        let projection = isOpen && row.place.level == .day ? store.storyDayProjection(on: row.place.start) : nil
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if isPeriod {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(HistoryRowText.gutter(row.place, calendar: calendar))
                            .font(Tokens.Typography.body.monospacedDigit())
                            .foregroundStyle(StoryStyle.supportingInk)
                            .lineLimit(1)
                            .frame(width: gutter, alignment: .trailing)
                            // The row's own label names the period.
                            .accessibilityHidden(true)
                        header(nil)
                    }
                } else {
                    header(projection)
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
            .onDisappear(perform: releaseLink)
            if isOpen {
                children(projection)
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

    private func header(_ projection: StoryDayProjection?) -> some View {
        let titleText = HistoryRowText.title(row.place, today: today, calendar: calendar)
        let factsText = HistoryRowText.facts(row, today: today)
        let showsFacts = showsTotal(for: projection)
        let rowHelp = showsFacts ? "\(titleText) · \(factsText)" : titleText
        return Group {
            Button { navigation.toggleHistory(row.place) } label: {
                if isPeriod {
                    HistoryPeriodRow(row: row, facts: facts, today: periodToday, calendar: calendar, parts: parts,
                                     isCurrent: row.place.span.holds(periodToday), isOpen: isOpen, isFocused: isFocused)
                } else {
                    plainHeader(titleText: titleText, factsText: showsFacts ? factsText : nil, projection: projection)
                }
            }
            .buttonStyle(StoryPressStyle(hovers: Self.buttonTints(isEmpty: !canToggle, isPeriod: isPeriod),
                                         cornerRadius: isPeriod ? StoryStyle.entryRadius : Tokens.Radius.nested))
            .disabled(!canToggle)
            // The label replaces what the button shows; ignoring its children
            // as well took the button's press with them.
            .accessibilityLabel(HistoryRowText.spoken(row, today: today, isOpen: isOpen, depth: depth,
                                                      calendar: calendar, facts: facts))
            .accessibilityAddTraits(isFocused ? .isSelected : [])
            .accessibilityHint(canToggle ? HistoryTree.keyboardHint : "")
            // The header's own click, for a reader who looks for it in a menu.
            .contextMenu {
                RowContextMenu(items: HistoryRowMenu.items(isEmpty: row.isEmpty, isOpen: isOpen)) { _ in
                    navigation.toggleHistory(row.place)
                }
            }
        }
        .help(isPeriod ? "" : rowHelp)
    }

    private func plainHeader(titleText: String, factsText: String?, projection: StoryDayProjection?) -> some View {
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
            bars(projection)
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
    private func showsTotal(for projection: StoryDayProjection?) -> Bool {
        guard let projection, row.focused > 0 else { return true }
        return HistoryDayHeader.showsTotal(day: JournalDay(date: row.place.start, focused: row.focused,
                                                           tracked: row.tracked, sessions: row.sessions),
                                           rows: projection.sessions)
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

    @ViewBuilder private func bars(_ projection: StoryDayProjection?) -> some View {
        if row.place.level == .day {
            let entries = projection?.sessions ?? strip
            HistoryDayStrip(date: row.place.start, entries: entries,
                            height: 6.zoomed, calendar: calendar)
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
    @ViewBuilder private var note: some View {
        if row.place.level != .year, row.sessions > 0, let writer = navigation.notes,
           navigation.historyOpen.last == row.place || writer.state(for: row.place) != nil {
            PeriodNote(writer: writer, place: row.place, evidence: store.noteEvidence,
                       trigger: row.place.level == .day && !store.noteIsCurrent(row.place)
                           ? .automatic : .onRequest(label: "Write a Note"),
                       insets: EdgeInsets(top: Tokens.Space.m, leading: Tokens.Space.s, bottom: Tokens.Space.s,
                                          trailing: HistoryRowLayout.inset))
        }
    }

    /// The session the sidebar describes, when it is one of this day's.
    private var pickedThread: UUID? {
        navigation.historySession.flatMap { $0.day == row.place.start ? $0.thread : nil }
    }

    @ViewBuilder private func children(_ projection: StoryDayProjection?) -> some View {
        if let projection {
            VStack(alignment: .leading, spacing: 0) {
                note
                // The dashboard's own day, for this date: the same headline, the
                // same timeline, the same cards.
                ProjectedDayStoryColumn(store: store, projection: projection,
                                        context: .main, isHistory: true)
                    .environment(\.pickedSessionThread, pickedThread)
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
                note
                ForEach(rows) { child in
                    HistoryTreeRow(store: store, navigation: navigation, row: child, depth: depth + 1, link: link)
                        .equatable()
                }
            })
        }
    }
}
