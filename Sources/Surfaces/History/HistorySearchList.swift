import SwiftUI

/// The days a search matched, newest first, with the month named between
/// months. Each day lists its matching sessions as cards on the spine; a
/// picked app also lists its use outside every session where it fell.
///
/// The list holds only which days matched. A day reads its story when it
/// scrolls into view: a search over years of days once built every matching
/// day's cards each time the page drew.
struct HistorySearchList: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var navigation: MainWindowModel
    let entries: [JournalEntry]
    let lens: HistoryAppLens?
    let appName: String?
    var onTakeFocus: (() -> Void)? = nil

    private enum Row: Identifiable {
        case month(Date)
        case day(HistorySearchDay)
        /// The id a chart bar and the rail scroll to. It is the row's own, so
        /// a day not built yet is found too.
        var id: String {
            switch self {
            case .month(let start): return JournalEntry.monthID(start)
            case .day(let day): return JournalEntry.dayID(day.date)
            }
        }
    }

    var body: some View {
        let calendar = SessionStore.historyCalendar
        let filter = store.historyFilter
        let selectedPick = navigation.historySession
        let focusedSession: HistorySessionPick? = {
            if case .session(let thread, let day) = navigation.historyFocus {
                return HistorySessionPick(thread: thread, day: day)
            }
            return nil
        }()
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                switch row {
                case .month(let start):
                    Text(HistoryMonthHeader.title(start, in: store.periodCalendar.timeZone))
                        .font(Tokens.Typography.label)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .padding(.top, Tokens.Space.l)
                        .accessibilityAddTraits(.isHeader)
                case .day(let day):
                    let normalizedDay = calendar.startOfDay(for: day.date)
                    let pickedThread = selectedPick.flatMap { $0.day == normalizedDay ? $0.thread : nil }
                    let focusedThread = focusedSession.flatMap { $0.day == normalizedDay ? $0.thread : nil }
                    HistorySearchDayRow(store: store, navigation: navigation, day: day, appName: appName,
                                        filter: filter, pickedThread: pickedThread, focusedThread: focusedThread,
                                        onTakeFocus: onTakeFocus)
                        .equatable()
                }
            }
        }
    }

    private var rows: [Row] {
        var result: [Row] = []
        let calendar = store.periodCalendar
        var month: Date?
        for day in Self.days(entries: entries, lens: lens) {
            let start = calendar.dateInterval(of: .month, for: day.date)?.start ?? day.date
            if start != month { result.append(.month(start)); month = start }
            result.append(.day(day))
        }
        return result
    }

    /// The days the results list, newest first, from the search alone.
    static func days(entries: [JournalEntry], lens: HistoryAppLens?) -> [HistorySearchDay] {
        guard let lens else {
            return entries.compactMap { entry in
                if case .day(let day) = entry { return .matches(day) } else { return nil }
            }
        }
        var byDay: [Date: HistorySearchDay.AppUse] = [:]
        for use in lens.sessions { byDay[use.day, default: .init()].sessions.append(use) }
        for use in lens.outside { byDay[use.day, default: .init()].outside.append(use) }
        for use in lens.passing { byDay[use.day, default: .init()].passing.append(use) }
        // Every day in the headline's count and the chart gets its line, even
        // one whose sessions the journal no longer lists.
        for day in lens.days where day.inSession + day.outside > 0 {
            byDay[day.day, default: .init()].figure += day.inSession + day.outside
        }
        return byDay.keys.sorted(by: >).map { .appUse($0, byDay[$0] ?? .init()) }
    }

    /// `40s in passing, across 3 sessions, under 10 seconds in each`.
    static func passingLine(_ use: HistoryAppLens.PassingUse, appName: String) -> String {
        let sessions = use.sessions == 1 ? "1 session" : "\(use.sessions) sessions"
        return "\(Tokens.preciseDuration(use.seconds)) of \(appName) in passing, across \(sessions), "
            + "under \(Int(HistoryAppLens.minimumUse)) seconds in each"
    }

    /// The session ↑ or ↓ moves to from `current`, in the order the list shows
    /// them: the first or last when nothing listed is picked. It reads the
    /// story of the days it steps over, never of every day that matched.
    static func pick(after current: HistorySessionPick?, by delta: Int, store: SessionStore,
                     entries: [JournalEntry], lens: HistoryAppLens?) -> HistorySessionPick? {
        let calendar = SessionStore.historyCalendar
        let listed = Self.days(entries: entries, lens: lens)
        func picks(_ day: HistorySearchDay) -> [HistorySessionPick] {
            if case .appUse(_, let use) = day, use.sessions.isEmpty { return [] }
            let normalized = calendar.startOfDay(for: day.date)
            return day.items(in: store).compactMap { item in
                guard case .session(let session, _) = item else { return nil }
                return HistorySessionPick(thread: session.threadID, day: normalized)
            }
        }
        func edge(_ days: some Sequence<HistorySearchDay>) -> HistorySessionPick? {
            for day in days {
                let found = picks(day)
                if let pick = delta > 0 ? found.first : found.last { return pick }
            }
            return nil
        }
        if let current, let at = listed.firstIndex(where: { calendar.startOfDay(for: $0.date) == current.day }) {
            let here = picks(listed[at])
            if let index = here.firstIndex(of: current) {
                if here.indices.contains(index + delta) { return here[index + delta] }
                return (delta > 0 ? edge(listed[(at + 1)...]) : edge(listed[..<at].reversed())) ?? current
            }
        }
        return delta > 0 ? edge(listed) : edge(listed.reversed())
    }

    /// `28m · 1 session`, then `· 2 breaks` when breaks matched.
    static func searchFacts(_ day: JournalDay) -> String {
        var parts: [String] = []
        if day.focused > 0 { parts.append(Tokens.duration(day.focused)) }
        let sessions = day.matchingSessions
        if sessions > 0 { parts.append(sessions == 1 ? "1 session" : "\(sessions) sessions") }
        if day.breaks > 0 { parts.append(day.breaks == 1 ? "1 break" : "\(day.breaks) breaks") }
        return parts.joined(separator: " · ")
    }
}

/// One day of a search's results: which sessions matched, or what the picked
/// app did there. Its cards are read from the day's story by `items`.
enum HistorySearchDay: Equatable {
    struct AppUse: Equatable {
        var sessions: [HistoryAppLens.SessionUse] = []
        var outside: [HistoryAppLens.OutsideUse] = []
        var passing: [HistoryAppLens.PassingUse] = []
        /// The app's time on the day, in and out of sessions.
        var figure: TimeInterval = 0
    }

    case matches(JournalDay)
    case appUse(Date, AppUse)

    var date: Date {
        switch self {
        case .matches(let day): return day.date
        case .appUse(let date, _): return date
        }
    }

    enum Item: Identifiable {
        case session(DaySession, use: HistoryAppLens.SessionUse?)
        case outside(HistoryAppLens.OutsideUse)
        case passing(HistoryAppLens.PassingUse)
        case rest(RestEntry)
        var id: String {
            switch self {
            case .session(let session, _): return "item-session-\(session.threadID.uuidString)"
            case .outside(let use): return "outside-\(use.span.start.timeIntervalSinceReferenceDate)"
            case .passing(let use): return "passing-\(use.day.timeIntervalSinceReferenceDate)"
            case .rest(let rest): return "rest-\(rest.id.uuidString)"
            }
        }
        var start: Date {
            switch self {
            case .session(let session, _): return session.start
            case .outside(let use): return use.span.start
            // Glances have no one time; they close the day's list.
            case .passing(let use): return use.day
            case .rest(let rest): return rest.start
            }
        }
    }

    /// The day's cards, newest first.
    func items(in store: SessionStore) -> [Item] {
        items(in: store.storyDayProjection(on: date))
    }

    /// The day's cards from an already-built projection, reusing one story
    /// read for items, facts, and session details on displayed result days.
    func items(in projection: StoryDayProjection) -> [Item] {
        switch self {
        case .matches(let day):
            return HistoryJournalBuilder.rows(projection, only: day.threads).map { entry in
                switch entry {
                case .session(let session): return Item.session(session, use: nil)
                case .rest(let rest): return Item.rest(rest)
                }
            }
        case .appUse(_, let use):
            var sessionsByThread: [UUID: DaySession] = [:]
            for entry in projection.sessions {
                if case .session(let session) = entry, sessionsByThread[session.threadID] == nil {
                    sessionsByThread[session.threadID] = session
                }
            }
            var items: [Item] = use.sessions.compactMap { use in
                sessionsByThread[use.threadID].map { Item.session($0, use: use) }
            }
            items += use.outside.map { Item.outside($0) }
            items += use.passing.map { Item.passing($0) }
            return items.sorted { $0.start > $1.start }
        }
    }

    /// The line beside the day's name: `28m · 1 session`, or
    /// `3m of Qwen · 1 of 8 sessions used it`.
    func facts(_ items: [Item], in store: SessionStore, appName: String?, projection: StoryDayProjection? = nil) -> String {
        guard case .appUse(let date, let use) = self else {
            if case .matches(let day) = self { return HistorySearchList.searchFacts(day) }
            return ""
        }
        let used = items.filter { if case .session = $0 { return true } else { return false } }.count
        let all = (projection ?? store.storyDayProjection(on: date)).sessions
            .filter { if case .session = $0 { return true } else { return false } }.count
        let head = "\(HistorySessionRow.figure(use.figure)) of \(appName ?? "the app")"
        if all == 0 { return head + " · outside sessions" }
        if used == 0 { return head + " · none of \(all == 1 ? "1 session" : "\(all) sessions") used it" }
        return head + " · \(used) of \(all == 1 ? "1 session" : "\(all) sessions") used it"
    }
}

/// A day in the results: its name, which opens it in History, its facts and its
/// cards on the spine. One view, so the list builds it only when it is reached.
private struct HistorySearchDayRow: View, Equatable {
    /// Observed directly so note edits, live updates, and query changes stay exact.
    @ObservedObject var store: SessionStore
    /// Not observed: `HistorySearchList` passes only this day's selection/focus.
    let navigation: MainWindowModel
    let day: HistorySearchDay
    let appName: String?
    /// Included so different query words matching the same session update excerpts.
    let filter: HistoryFilter
    let pickedThread: UUID?
    let focusedThread: UUID?
    var onTakeFocus: (() -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store
            && lhs.navigation === rhs.navigation
            && lhs.day == rhs.day
            && lhs.appName == rhs.appName
            && lhs.filter == rhs.filter
            && lhs.pickedThread == rhs.pickedThread
            && lhs.focusedThread == rhs.focusedThread
    }

    var body: some View {
        let date = day.date
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("search.day.body", store: store)
        #endif
        // Read the day's story once and reuse it for items, facts, and session details.
        let projection = store.storyDayProjection(on: date)
        let items = day.items(in: projection)
        VStack(alignment: .leading, spacing: 0) {
            header(date, facts: day.facts(items, in: store, appName: appName, projection: projection))
            ForEach(items) { item in self.item(item, on: date, projection: projection) }
        }
    }

    @ViewBuilder private func header(_ date: Date, facts: String) -> some View {
        let dayTitle = HistoryDayHeader.title(date,
                                              isToday: store.periodCalendar.isDate(date, inSameDayAs: store.now()))
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            Button {
                store.clearHistoryFilters()
                navigation.openHistory(day: date)
            } label: {
                HStack(spacing: Tokens.Space.xs) {
                    Text(dayTitle)
                        .font(Tokens.Typography.heading)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.right")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, Tokens.Space.xs)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
            .padding(.horizontal, -Tokens.Space.xs)
            .help("Open \(dayTitle) in History")
            .accessibilityLabel("Open \(dayTitle) in History")
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Tokens.Space.s)
            Text(durations: facts)
                .font(Tokens.Typography.body.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
                .lineLimit(1)
        }
        .padding(.top, Tokens.Space.m)
        .padding(.bottom, Tokens.Space.s)
    }

    @ViewBuilder private func item(_ item: HistorySearchDay.Item, on day: Date, projection: StoryDayProjection?) -> some View {
        switch item {
        case .session(let session, let use):
            let normalizedDay = SessionStore.historyCalendar.startOfDay(for: day)
            let isPicked = pickedThread == session.threadID
            let isFocused = focusedThread == session.threadID
            HistorySessionRow(session: session, day: normalizedDay,
                              apps: projection?.sessionDetails[session.id]?.apps ?? [],
                              note: use == nil ? store.journalNoteLine(for: session) : nil,
                              use: use, appName: appName, bundleID: filter.appBundleID,
                              isSelected: isPicked || isFocused,
                              isKeyboardFocused: isFocused,
                              onSelect: {
                                  if isPicked {
                                      navigation.navigateHistory(to: navigation.historyOpen.last)
                                  } else {
                                      navigation.selectHistory(session: session.threadID, on: day)
                                  }
                                  onTakeFocus?()
                              },
                              onOpenDay: {
                                  store.clearHistoryFilters()
                                  navigation.openHistory(day: day)
                              })
        case .outside(let use):
            HistorySpineItem(time: Tokens.timeOfDayOnly(use.span.start), dot: .hollow(Tokens.Palette.appUse)) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                    if let bundleID = filter.appBundleID {
                        AppIcon(bundleID: bundleID, size: 16.zoomed, appName: appName ?? "")
                            .alignmentGuide(.firstTextBaseline) { [lift = 3.zoomed] in $0[.bottom] - lift }
                    }
                    Text(durations: HistorySessionRow.figure(use.seconds))
                        .font(Tokens.Typography.label)
                    Text("in \(appName ?? "the app") outside a session · \(Tokens.timeRange(use.span.start, use.span.end))")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, Tokens.Space.s)
            }
            .accessibilityElement(children: .combine)
        case .passing(let use):
            HistorySpineItem(time: "", dot: .hollow(Tokens.Palette.appUse.opacity(0.5))) {
                Text(durations: HistorySearchList.passingLine(use, appName: appName ?? "the app"))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, Tokens.Space.s)
            }
            .accessibilityElement(children: .combine)
        case .rest(let rest):
            HistorySpineItem(time: Tokens.timeOfDayOnly(rest.start), dot: .hollow(Tokens.Palette.warmGrey)) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                    Text(rest.name.isEmpty ? "Break" : rest.name).font(Tokens.Typography.body)
                    Spacer(minLength: Tokens.Space.s)
                    Text(durations: Tokens.duration(rest.length))
                        .font(Tokens.Typography.body.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                .padding(.vertical, Tokens.Space.s)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(Tokens.timeRange(rest.start, rest.end)), \(StoryBreakRow.label(rest.name)), "
                                + Tokens.spent(rest.length))
        }
    }
}

/// A line on the search's spine: its time in the gutter, its dot on the
/// line, and its content beside them.
struct HistorySpineItem<Content: View>: View {
    enum Dot { case filled(Color), hollow(Color) }

    let time: String
    let dot: Dot
    @ViewBuilder let content: Content

    static var gutter: CGFloat { 64.zoomed }
    static var spine: CGFloat { 24.zoomed }
    /// Where the dot's centre sits below the item's top.
    static var dotCentre: CGFloat { 21.zoomed }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(time)
                .font(Tokens.Typography.body.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: Self.gutter, alignment: .trailing)
                .padding(.top, Self.dotCentre - 9.zoomed)
                .accessibilityHidden(true)
            ZStack(alignment: .top) {
                Rectangle().fill(Tokens.Colour.line).frame(width: 2.zoomed)
                marker.padding(.top, Self.dotCentre - 6.zoomed)
            }
            .frame(width: Self.spine)
            .accessibilityHidden(true)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Tokens.Space.s)
        }
    }

    @ViewBuilder private var marker: some View {
        switch dot {
        case .filled(let colour):
            Circle().fill(colour).frame(width: 12.zoomed, height: 12.zoomed)
                .background(Circle().fill(StoryStyle.canvas).frame(width: 18.zoomed, height: 18.zoomed))
        case .hollow(let colour):
            Circle().strokeBorder(colour, lineWidth: 2.zoomed).frame(width: 10.zoomed, height: 10.zoomed)
                .background(Circle().fill(StoryStyle.canvas).frame(width: 16.zoomed, height: 16.zoomed))
                .padding(.top, 1.zoomed)
        }
    }
}
