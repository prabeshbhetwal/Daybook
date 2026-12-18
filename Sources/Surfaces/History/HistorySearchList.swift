import SwiftUI

/// The days a search matched, newest first, with the month named between
/// months. Each day lists its matching sessions as cards on the spine; a
/// picked app also lists its use outside every session where it fell.
struct HistorySearchList: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var navigation: MainWindowModel
    let entries: [JournalEntry]
    let lens: HistoryAppLens?
    let appName: String?
    var onTakeFocus: (() -> Void)? = nil

    private enum Row: Identifiable {
        case month(Date)
        case day(Date, facts: String, items: [Item])
        var id: String {
            switch self {
            // Not the scroll ids: those go on the headers themselves.
            case .month(let start): return "row-" + JournalEntry.monthID(start)
            case .day(let date, _, _): return "row-" + JournalEntry.dayID(date)
            }
        }
    }

    private enum Item: Identifiable {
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

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                switch row {
                case .month(let start):
                    Text(HistoryMonthHeader.title(start, in: store.periodCalendar.timeZone))
                        .font(Tokens.Typography.label)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .padding(.top, Tokens.Space.l)
                        .accessibilityAddTraits(.isHeader)
                case .day(let date, let facts, let items):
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
                    }
                    .padding(.top, Tokens.Space.m)
                    .padding(.bottom, Tokens.Space.s)
                    .id(JournalEntry.dayID(date))
                    ForEach(items) { item in self.item(item, on: date) }
                }
            }
        }
    }

    @ViewBuilder private func item(_ item: Item, on day: Date) -> some View {
        switch item {
        case .session(let session, let use):
            let normalizedDay = SessionStore.historyCalendar.startOfDay(for: day)
            let pick = HistorySessionPick(thread: session.threadID, day: normalizedDay)
            let isPicked = navigation.historySession == pick
            let isFocused = navigation.historyFocus == .session(thread: session.threadID, day: normalizedDay)
            HistorySessionRow(session: session, day: normalizedDay,
                              apps: store.storyDayProjection(on: day).sessionDetails[session.id]?.apps ?? [],
                              note: use == nil ? store.journalNoteLine(for: session) : nil,
                              use: use, appName: appName, bundleID: store.historyFilter.appBundleID,
                              isSelected: isPicked || isFocused,
                              isKeyboardFocused: isFocused,
                              onSelect: {
                                  if isPicked {
                                      navigation.navigateHistory(to: navigation.historyOpen.last)
                                  } else {
                                      navigation.selectHistory(session: session.threadID, on: day)
                                      onTakeFocus?()
                                  }
                              },
                              onOpenDay: {
                                  store.clearHistoryFilters()
                                  navigation.openHistory(day: day)
                              })
        case .outside(let use):
            HistorySpineItem(time: Tokens.timeOfDayOnly(use.span.start), dot: .hollow(Tokens.Palette.appUse)) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                    if let bundleID = store.historyFilter.appBundleID {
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
                Text(durations: Self.passingLine(use, appName: appName ?? "the app"))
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

    private var rows: [Row] {
        var result: [Row] = []
        let calendar = store.periodCalendar
        var month: Date?
        func open(_ date: Date) {
            let start = calendar.dateInterval(of: .month, for: date)?.start ?? date
            if start != month { result.append(.month(start)); month = start }
        }
        if let lens {
            for (day, items, figure) in lensDays(lens) {
                open(day)
                result.append(.day(day, facts: lensFacts(day: day, figure: figure, items: items), items: items))
            }
            return result
        }
        for case .day(let day) in entries {
            open(day.date)
            let items: [Item] = store.journalRows(on: day.date, only: day.threads).map { entry in
                switch entry {
                case .session(let session): return .session(session, use: nil)
                case .rest(let rest): return .rest(rest)
                }
            }
            result.append(.day(day.date, facts: Self.searchFacts(day), items: items))
        }
        return result
    }

    private func lensDays(_ lens: HistoryAppLens) -> [(Date, [Item], TimeInterval)] {
        var byDay: [Date: [Item]] = [:]
        for use in lens.sessions {
            guard let session = store.journalSession(thread: use.threadID, on: use.day) else { continue }
            byDay[use.day, default: []].append(.session(session, use: use))
        }
        for use in lens.outside { byDay[use.day, default: []].append(.outside(use)) }
        for use in lens.passing { byDay[use.day, default: []].append(.passing(use)) }
        let figures = Dictionary(lens.days.map { ($0.day, $0.inSession + $0.outside) }, uniquingKeysWith: +)
        // Every day in the headline's count and the chart gets its line, even
        // one whose sessions the journal no longer lists.
        let days = Set(byDay.keys).union(figures.filter { $0.value > 0 }.keys)
        return days.sorted(by: >).map { day in
            (day, (byDay[day] ?? []).sorted { $0.start > $1.start }, figures[day] ?? 0)
        }
    }

    /// `3m of Qwen · 1 of 8 sessions used it`.
    private func lensFacts(day: Date, figure: TimeInterval, items: [Item]) -> String {
        let used = items.filter { if case .session = $0 { return true } else { return false } }.count
        let all = HistoryJournalBuilder.rows(store.storyDayProjection(on: day), only: nil)
            .filter { if case .session = $0 { return true } else { return false } }.count
        let head = "\(HistorySessionRow.figure(figure)) of \(appName ?? "the app")"
        if all == 0 { return head + " · outside sessions" }
        if used == 0 { return head + " · none of \(all == 1 ? "1 session" : "\(all) sessions") used it" }
        return head + " · \(used) of \(all == 1 ? "1 session" : "\(all) sessions") used it"
    }

    /// `40s in passing, across 3 sessions, under 10 seconds in each`.
    static func passingLine(_ use: HistoryAppLens.PassingUse, appName: String) -> String {
        let sessions = use.sessions == 1 ? "1 session" : "\(use.sessions) sessions"
        return "\(Tokens.preciseDuration(use.seconds)) of \(appName) in passing, across \(sessions), "
            + "under \(Int(HistoryAppLens.minimumUse)) seconds in each"
    }

    /// Ordered selectable session picks matching what the list renders, for ↑/↓ navigation.
    static func sessionPicks(store: SessionStore, entries: [JournalEntry],
                             lens: HistoryAppLens?) -> [HistorySessionPick] {
        let calendar = SessionStore.historyCalendar
        if let lens {
            var byDay: [Date: [(start: Date, thread: UUID)]] = [:]
            for use in lens.sessions {
                guard let session = store.journalSession(thread: use.threadID, on: use.day) else { continue }
                byDay[use.day, default: []].append((session.start, session.threadID))
            }
            return byDay.keys.sorted(by: >).flatMap { day in
                let normalized = calendar.startOfDay(for: day)
                return (byDay[day] ?? []).sorted { $0.start > $1.start }.map {
                    HistorySessionPick(thread: $0.thread, day: normalized)
                }
            }
        }
        var picks: [HistorySessionPick] = []
        for case .day(let day) in entries {
            let normalized = calendar.startOfDay(for: day.date)
            for entry in store.journalRows(on: day.date, only: day.threads) {
                if case .session(let session) = entry {
                    picks.append(HistorySessionPick(thread: session.threadID, day: normalized))
                }
            }
        }
        return picks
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
