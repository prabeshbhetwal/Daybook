import SwiftUI

/// Clock hours as History says them: "9 am", "9 am – 11 am", or "09:00 –
/// 11:00" on a 24-hour clock.
enum HistoryHours {
    static func label(_ hour: Int, locale: Locale = .current) -> String {
        DateFormats.wholeHour(hour, locale: locale)
    }

    static func span(from startHour: Int, locale: Locale = .current) -> String {
        "\(label(startHour, locale: locale)) – \(label(startHour + 2, locale: locale))"
    }

    /// The best two hours' figure, and where it mostly fell, said once.
    static func note(seconds: TimeInterval, phrase: String?) -> String {
        var note = "\(Tokens.duration(seconds)) of focus fell here"
        if let phrase { note += ", most of it \(phrase)" }
        return note + "."
    }
}

/// What the rail describes once the selection meets the archive: a session
/// that is gone, or a day or session hidden by a search, reads as the month
/// it was in.
/// What the rail describes: the deepest open row, or the picked session.
enum HistoryRailScope: Equatable {
    /// A year, month or week; nil is the top period itself.
    case period(HistoryPlace?)
    case day(Date)
    case session(DaySession, day: Date)

    var isSession: Bool { if case .session = self { return true } else { return false } }

    /// `session` is the picked session if its day still has it; a pick
    /// whose session is gone, or hidden by a search, reads as its day.
    static func resolve(open: [HistoryPlace], session: DaySession?, pick: HistorySessionPick?) -> HistoryRailScope {
        if let pick, let session, open.last?.level == .day, open.last?.start == pick.day {
            return .session(session, day: pick.day)
        }
        guard let deepest = open.last else { return .period(nil) }
        return deepest.level == .day ? .day(deepest.start) : .period(deepest)
    }
}

/// History's rail: the month, day or session picked in the journal, and
/// nothing from any other time frame.
struct HistoryJournalRail: View {
    @ObservedObject var store: SessionStore
    let navigation: MainWindowModel
    @ObservedObject var settings: SettingsModel
    @Environment(\.focusInterfaceDensity) private var density

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("rail.body", store: store)
        #endif
        let scope = self.scope
        if store.historyFilter.isActive, !scope.isSession {
            // The tree's open day or period is hidden behind the results;
            // the rail describes what is on screen.
            padded(HistorySearchRail(store: store, navigation: navigation, entries: store.historyJournal(),
                                     lens: store.historyAppLens())
                .storyRenderEvidence(.historySearchRail))
        } else {
            scoped(scope)
        }
    }

    @ViewBuilder private func scoped(_ scope: HistoryRailScope) -> some View {
        switch scope {
        case .day(let day):
            // The dashboard's own rail, for this day. It sets its own insets.
            StoryRail(store: store, navigation: navigation, settings: settings, day: day)
                .equatable()
                .storyRenderEvidence(.historyDayRail)
        case .period(let place):
            padded(HistoryPeriodRail(store: store, navigation: navigation, place: place)
                .storyRenderEvidence(.historyPeriodRail))
        case .session(let session, let day):
            padded(HistorySessionRail(store: store, navigation: navigation, session: session, day: day,
                                      apps: store.storyDayProjection(on: day).sessionDetails[session.id]?.apps ?? [],
                                      lens: store.historyAppLens())
                .storyRenderEvidence(.historySessionRail))
        }
    }

    private func padded(_ content: some View) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) { content }
            .padding(StoryStyle.railInsets(for: density))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var scope: HistoryRailScope {
        let selection = navigation.historySelection
        var session: DaySession?
        if let pick = selection.session, store.historyShowsSession(pick) {
            session = store.journalSession(thread: pick.thread, on: pick.day)
        }
        return HistoryRailScope.resolve(open: selection.open, session: session, pick: selection.session)
    }
}

/// The rail's title: which month, day or session it describes.
struct HistoryRailHeading: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2.zoomed) {
            Text(title)
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(durations: detail)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
    }
}

/// A year, month, week or the whole record: where its focus went, when,
/// how it compares with today's goals, which apps; for this month, how it is going; for a
/// year or the record, its best month; for a month or week, its best day.
struct HistoryPeriodRail: View {
    @ObservedObject var store: SessionStore
    let navigation: MainWindowModel
    /// nil: the top period.
    let place: HistoryPlace?
    @State private var loadedFacts: (selection: Selection, key: InsightReadingKey, value: InsightRangeFacts)?
    @State private var reload = 0
    @State private var monthClaim = UUID()

    private struct Selection: Equatable {
        let store: ObjectIdentifier
        let place: HistoryPlace?
        let span: DateInterval
    }

    private struct FactsRequest: Equatable {
        let selection: Selection
        let key: InsightReadingKey
        let reload: Int
    }

    /// Which reading covers a place: a week is its own days (a week at the
    /// record's edge, or under one of the two months it straddles, is
    /// shorter than a calendar week), a month one month, a year its months
    /// on record, the record all its months.
    static func reading(for place: HistoryPlace?, top: HistoryTop,
                        calendar: Calendar) -> (scope: InsightRange, anchor: Date, limit: Int) {
        let span = place?.span ?? top.span
        let last = calendar.date(byAdding: .day, value: -1, to: span.end) ?? span.start
        let anchor = min(last, top.today)
        switch place?.level ?? top.place?.level {
        case .week:
            let days = (calendar.dateComponents([.day], from: calendar.startOfDay(for: span.start), to: anchor).day ?? 0) + 1
            return (.day, anchor, max(1, days))
        case .month: return (.month, anchor, 1)
        case .year, .day, .none:
            let first = calendar.dateInterval(of: .month, for: span.start)?.start ?? span.start
            let months = (calendar.dateComponents([.month], from: first, to: anchor).month ?? 0) + 1
            return (.month, anchor, max(1, months))
        }
    }

    /// This month's rail also says how the month is going, from the Insights
    /// surfaces. Those are built only while a rail shows them: every app
    /// switch used to rebuild both, for a week's rail that shows neither.
    static func showsThisMonth(place: HistoryPlace?, top: HistoryTop) -> Bool {
        let span = place?.span ?? top.span
        return (place?.level ?? top.place?.level) == .month && span.holds(top.today)
    }

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("periodRail.body", store: store)
        #endif
        let calendar = store.periodCalendar
        let top = store.historyTop()
        let selection = Selection(store: ObjectIdentifier(store), place: place, span: place?.span ?? top.span)
        let read = Self.reading(for: place, top: top, calendar: calendar)
        let key = store.insightCacheKey(scope: read.scope, anchor: read.anchor, limit: read.limit, calendar: calendar)
        let fresh = loadedFacts.flatMap { $0.selection == selection && $0.key == key ? $0.value : nil }
            ?? store.cachedHistoryPeriodFacts(for: key)
        let facts = fresh ?? loadedFacts.flatMap {
            $0.selection == selection && key.canDisplayWhileRefreshing($0.key) ? $0.value : nil
        }
        let isRefreshing = fresh == nil && facts != nil
        let summary = store.historySummary(for: place)
        let title = place.map {
            $0.level == .month ? DateFormats.monthYear($0.start, in: calendar.timeZone)
                : HistoryRowText.title($0, today: top.today, calendar: calendar)
        } ?? HistoryRowText.headline(top: top, summary: summary, calendar: calendar).eyebrow
        let outcome = Self.outcome(summary)
        let pomoStats = store.pomodoroStats(in: place?.span ?? top.span, calendar: calendar)
        let isCurrentMonth = Self.showsThisMonth(place: place, top: top)
        let monthStamp = isCurrentMonth ? store.currentInsightMonthStamp : nil
        let surface = monthStamp.flatMap { store.historyMonthSurface(for: $0) }
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.periodRendered(fresh != nil && (!isCurrentMonth || surface != nil) ? key : nil)
        #endif
        let bestWindow = facts?.bestWindow
        let hasTiles = facts?.categories.isEmpty == false
            || bestWindow != nil
            || (summary.best != nil && summary.focusedDays > 1)
            || !pomoStats.isEmpty
            || facts?.goalRates.isEmpty == false
            || facts?.apps.isEmpty == false
            || isCurrentMonth
        return VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HistoryRailHeading(title: title, detail: outcome)
            if isRefreshing {
                Text("Updating period details…")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            if let facts, !facts.categories.isEmpty {
                StoryTile(title: "Focus by category", trailing: nil) {
                    CategoryShareBar(shares: facts.categories)
                    if let placed = surface?.categories {
                        Text("Where each lands in the day: \(placed.headline).")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let window = bestWindow, let facts {
                StoryTile(title: "Best two hours", trailing: nil) {
                    Text(HistoryHours.span(from: window.startHour))
                        .font(Tokens.Typography.heading)
                    Text(durations: HistoryHours.note(seconds: window.seconds, phrase: facts.bestWindowPhrase))
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            bestTile(summary, calendar: calendar)
            pomodoroPeriodTile(stats: pomoStats)
            if let facts, !facts.goalRates.isEmpty { goalsTile(facts.goalRates) }
            if let facts, !facts.apps.isEmpty { appsTile(facts.apps).disabled(isRefreshing) }
            if let surface { soFar(surface) }
            if fresh != nil && !hasTiles && outcome == nil {
                Text(store.historyDays.isEmpty
                     ? "Your summary, top apps, and rhythms will appear here once you record a session."
                     : "No focus sessions recorded in this period.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: FactsRequest(selection: selection, key: key, reload: reload)) { @MainActor in
            let value = await store.loadHistoryPeriodFacts(for: key)
            guard !Task.isCancelled else { return }
            if let value, store.isCurrentHistoryPeriodKey(key) {
                loadedFacts = (selection, key, value)
            } else {
                // Evidence can move silently. A render rebuilds the current
                // selection and key before SwiftUI schedules another attempt.
                reload &+= 1
            }
        }
        .task(id: monthStamp) { @MainActor in
            if monthStamp != nil { await store.showHistoryMonthInsights(claim: monthClaim) }
        }
        .onChange(of: isCurrentMonth) { _, visible in
            if !visible { store.setHistoryMonthInsightsVisible(false, claim: monthClaim) }
        }
        .onDisappear { store.setHistoryMonthInsightsVisible(false, claim: monthClaim) }
    }

    /// The best month of a year or the record; the best day of a month or week.
    @ViewBuilder private func bestTile(_ summary: HistorySummary, calendar: Calendar) -> some View {
        if let best = summary.best, summary.focusedDays > 1 {
            let isMonth = best.place.level == .month
            let title = isMonth
                ? DateFormats.monthYear(best.place.start, in: calendar.timeZone)
                : DateFormats.longDate(best.place.start, in: calendar.timeZone)
            StoryTile(title: isMonth ? "Best month" : "Best day", trailing: nil) {
                Button {
                    if isMonth {
                        navigation.openHistory(place: best.place)
                    } else {
                        navigation.openHistory(day: best.place.start)
                    }
                } label: {
                    HStack(alignment: .center, spacing: Tokens.Space.s) {
                        VStack(alignment: .leading, spacing: 2.zoomed) {
                            Text(title)
                                .font(Tokens.Typography.heading)
                            Text(durations: "\(Tokens.duration(best.focused)) focused")
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.supportingInk)
                        }
                        Spacer(minLength: Tokens.Space.xs)
                        Image(systemName: "chevron.right")
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTargetSize, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                .help("Open \(title) in History")
                .accessibilityHint(isMonth ? "Opens this month in History" : "Opens this day in History")
            }
        }
    }

    /// Factual Pomodoro totals for the selected History period; hidden when zero.
    @ViewBuilder private func pomodoroPeriodTile(stats: PomodoroStats) -> some View {
        if !stats.isEmpty {
            StoryTile(title: "Pomodoro",
                      trailing: stats.daysWithPomodoro == 1 ? "1 day" : "\(stats.daysWithPomodoro) days") {
                if stats.completedCount > 0 {
                    Text(PomodoroStats.roundsPhrase(stats.completedCount))
                        .font(Tokens.Typography.heading)
                }
                if stats.totalWorkSeconds > 0 {
                    Text(durations: "\(Tokens.duration(stats.totalWorkSeconds)) in Pomodoro rounds")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                if stats.stoppedEarlyCount > 0 {
                    Text(stats.stoppedEarlyCount == 1 ? "1 ended early" : "\(stats.stoppedEarlyCount) ended early")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
            }
        }
    }

    /// Put the outcome above the breakdown, even when the only evidence is app use.
    static func outcome(_ summary: HistorySummary) -> String? {
        var lines: [String] = []
        if summary.focused > 0 {
            lines.append(NoteFacts.figuresLine(focused: summary.focused, sessions: summary.sessions, goal: 0, goalCredit: 0))
        }
        if summary.tracked > 0 { lines.append(appUseLine(tracked: summary.tracked)) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func appUseLine(tracked: TimeInterval) -> String {
        "\(Tokens.duration(tracked)) recorded app use"
    }

    private func goalsTile(_ rates: [InsightGoalRate]) -> some View {
        StoryTile(title: InsightGoalRate.title, trailing: nil) {
            ForEach(rates) { rate in
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    HStack(spacing: Tokens.Space.xs) {
                        Image(systemName: rate.workType.symbolName)
                            .font(Tokens.Typography.caption)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(Tokens.Palette.workType(rate.workType))
                            .frame(width: 14.zoomed)
                            .accessibilityHidden(true)
                        Text(durations: "\(rate.workType.displayName) · \(Tokens.duration(rate.goal))")
                            .font(Tokens.Typography.body)
                        Spacer(minLength: Tokens.Space.s)
                        Text("\(rate.metDays) of \(rate.focusedDays)")
                            .font(Tokens.Typography.body.monospacedDigit())
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                    GeometryReader { geometry in
                        Capsule().fill(StoryStyle.line)
                            .overlay(alignment: .leading) {
                                Capsule().fill(Tokens.Palette.workType(rate.workType))
                                    .frame(width: geometry.size.width * rate.share)
                            }
                    }
                    .frame(height: 3.zoomed)
                }
                .help(rate.comparison(target: Tokens.duration(rate.goal)))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(rate.comparison(target: Tokens.spent(rate.goal)))
            }
        }
    }

    private func appsTile(_ apps: [AppRank]) -> some View {
        let limit = store.engine.store.menuAppCount
        return StoryTile(title: apps.count > limit ? "Top \(limit) apps" : "Apps",
                         trailing: apps.count == 1 ? "1 recorded" : "\(apps.count) recorded") {
            ForEach(Array(apps.prefix(limit).enumerated()), id: \.element.id) { _, app in
                StoryAppRow(app: app, onOpen: {
                    store.setHistoryApp(app.bundleID)
                })
            }
        }
    }

    @ViewBuilder private func soFar(_ surface: InsightSurface) -> some View {
        Text("This month so far")
            .font(Tokens.Typography.label)
            .foregroundStyle(StoryStyle.supportingInk)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, Tokens.Space.s)
        if surface.hasEvidence {
            if let pace = surface.pace { InsightSection(title: "Pace", insight: pace) }
            if let quality = surface.quality { InsightSection(title: "Focus quality", insight: quality) }
            if let continuity = surface.continuity { InsightSection(title: "Continuity", insight: continuity) }
        } else {
            Text(InsightSurface.insufficientEvidenceCopy)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A session: its length and time, each stretch when there were several,
/// its apps, its note in full, and the way into its day.
struct HistorySessionRail: View {
    @ObservedObject var store: SessionStore
    let navigation: MainWindowModel
    let session: DaySession
    let day: Date
    let apps: [AppRank]
    /// The picked app's story, when an app is the filter: the rail then
    /// says what the app was to this session first.
    var lens: HistoryAppLens?
    @Environment(\.openSessionReport) private var openSessionReport

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("sessionRail.body", store: store)
        #endif
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            if store.historyFilter.isActive {
                Button {
                    navigation.navigateHistory(to: navigation.historyOpen.last)
                } label: {
                    Label("Back to Search Summary", systemImage: "chevron.left")
                }
                .buttonStyle(StoryLinkStyle())
                .help("Return to search summary (Esc)")
            }
            HistoryRailHeading(title: session.workType.sessionTitle(named: session.name),
                               detail: DateFormats.longDate(day, in: SessionStore.historyCalendar.timeZone))
            ChipFlow(spacing: Tokens.Space.m) {
                // With no search on, the day is already open beside this.
                if store.historyFilter.isActive {
                    Button("Open Day in History") {
                        store.clearHistoryFilters()
                        navigation.openHistory(day: day)
                    }
                    .buttonStyle(StoryLinkStyle())
                    .help("Open \(DateFormats.longDate(day, in: SessionStore.historyCalendar.timeZone)) in History")
                }
                if let openSessionReport {
                    Button("See Full Report") { openSessionReport(session) }
                        .buttonStyle(StoryLinkStyle())
                        .help("Open the full report for this session")
                }
            }
            if let lens, let use = lens.sessions.first(where: { $0.threadID == session.threadID && $0.day == day }) {
                HistoryAppSessionTile(use: use, lens: lens, appName: store.historyAppName(for: lens.bundleID))
            }
            // An unnamed session's heading is already its category.
            StoryTile(title: session.name.isEmpty ? "Session" : session.workType.displayName,
                      trailing: nil) {
                Text(durations: session.isRunning ? "In progress" : Tokens.preciseDuration(session.worked))
                    .font(Tokens.Typography.figure)
                if let lanes = Tokens.laneSplit(worked: session.worked, agent: session.agent, together: session.together) {
                    Text(durations: lanes)
                        .font(Tokens.Typography.body.monospacedDigit())
                        .accessibilityLabel(DurationText.spoken(in: lanes))
                }
                Text(Tokens.timeRange(session.start, session.end))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                if let pomoSummary = pomodoroSummary {
                    Label(pomoSummary, systemImage: "timer")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                if session.spans.count > 1 {
                    VStack(alignment: .leading, spacing: 2.zoomed) {
                        Text("\(session.spans.count) stretches")
                            .font(Tokens.Typography.label)
                        ForEach(Array(session.spans.enumerated()), id: \.offset) { _, span in
                            Text(Tokens.timeRange(span.start, span.end))
                                .font(Tokens.Typography.body.monospacedDigit())
                                .foregroundStyle(StoryStyle.supportingInk)
                        }
                    }
                }
            }
            if !apps.isEmpty {
                let limit = store.engine.store.menuAppCount
                StoryTile(title: apps.count > limit ? "Top \(limit) apps" : "Apps",
                          trailing: apps.count == 1 ? "1 recorded" : "\(apps.count) recorded") {
                    ForEach(Array(apps.prefix(limit).enumerated()), id: \.element.id) { _, app in
                        StoryAppRow(app: app, onOpen: {
                            navigation.navigateHistory(to: navigation.historyOpen.last)
                            store.setHistoryApp(app.bundleID)
                        })
                    }
                }
            }
            if !notes.isEmpty {
                StoryTile(title: notes.count == 1 ? "Note" : "Notes", trailing: nil) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, text in
                        Text(text)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var pomodoroSummary: String? {
        let intervals: [DateInterval] = {
            let fromSpans = session.spans
                .filter { $0.end > $0.start }
                .map { DateInterval(start: $0.start, end: $0.end) }
            if !fromSpans.isEmpty { return fromSpans }
            return session.end > session.start ? [DateInterval(start: session.start, end: session.end)] : []
        }()
        return store.pomodoroSummary(for: intervals)
    }

    private var notes: [String] {
        session.recordIDs.compactMap { id in
            let text = (store.metadataArchive.metadata(for: id)?.note ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }
}
