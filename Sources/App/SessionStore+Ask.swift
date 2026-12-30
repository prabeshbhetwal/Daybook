import Foundation

/// Ask Daybook's lookups. Every figure is read through the store methods
/// History and Insights draw from, so an answer cannot differ from the
/// screen; `AskFacts` only words it. Nothing here writes: no file, no
/// preference, and not the search filter History is showing. The one change a
/// lookup makes is to History's in-memory day index, when it is behind.
extension SessionStore {
    func askLookup(_ request: AskRequest) -> String {
        askLookupResult(request).text
    }

    /// The text of a lookup and the places its figures come from, in the
    /// order the text reaches them. A refusal has no places.
    func askLookupResult(_ request: AskRequest) -> AskLookupResult {
        askBringHistoryUpToDate()
        switch request {
        case let .focusTotals(range, words):
            if let future = askStillToCome(range) { return future }
            return words.map { askMatchingTotals(range, words: $0) } ?? askTotals(range)
        case let .bestHours(range):
            return askStillToCome(range) ?? AskLookupResult(
                text: askBestHours(range), links: [askPeriodLink(range, role: .bestHours)])
        case let .findSessions(words, range):
            return askStillToCome(range) ?? askSessions(range, words: words)
        case let .appTime(range, app):
            return askStillToCome(range) ?? askAppTime(range, app: app)
        case let .compare(first, second, words):
            return askStillToCome(first) ?? askStillToCome(second) ?? askCompare(first, second, words: words)
        case let .dayEvents(range):
            return askStillToCome(range) ?? askDayEvents(range)
        case let .sessionDetail(range, words):
            return askStillToCome(range) ?? askSessionDetail(range, words: words)
        case let .goals(range):
            return range.flatMap(askStillToCome) ?? askGoals(range)
        case let .guide(topic):
            return AskDaybookGuide.lookup(topic: topic, store: self)
        case let .proposeSetting(setting, value):
            return AskSettingCatalog.evaluate(setting: setting, value: value, store: self)
        }
    }

    /// History's day index is built while History is open. The Ask sheet is
    /// not History, so a lookup brings the index up to date itself when the
    /// store says it is behind: a refresh pending, evidence that moved since
    /// the last build, or a session running, whose day grows by the second.
    /// It is the refresh History runs on opening, chosen by the same rule,
    /// and History stays hidden. Otherwise it does nothing.
    private func askBringHistoryUpToDate() {
        ensureHistoryIndexUpToDate()
    }

    /// History's day index is built lazily while History is visible. Any
    /// surface outside History (Ask, Awards) can call this so `historyDays`
    /// reflects the latest evidence without marking History visible.
    func ensureHistoryIndexUpToDate() {
        let revision = evidenceRevision
        let pending = reviewRefreshPending || reviewLiveTailRefreshPending
        guard pending || reviewEvidenceRevision != revision || engine.state != .idle else { return }
        refreshReview(rebuildingHistory: reviewRefreshPending
                      || reviewEvidenceRevision?.sameArchive(as: revision) != true)
    }

    /// What a lookup says about a period that begins after today, which has
    /// nothing to count yet; nil for any other.
    private func askStillToCome(_ range: AskRange) -> AskLookupResult? {
        askInterval(range).start > periodCalendar.startOfDay(for: now())
            ? AskLookupResult(text: AskFacts.stillToCome(range), links: []) : nil
    }

    // MARK: - Focus totals

    /// History's headline for the range: its total, sessions and focused days.
    private func askSummary(_ range: AskRange) -> HistorySummary {
        historySummary(for: range.level.map { HistoryPlace(level: $0, span: askInterval(range)) })
    }

    private func askTotals(_ range: AskRange) -> AskLookupResult {
        let today = periodCalendar.startOfDay(for: now())
        let interval = askInterval(range)
        let summary = askSummary(range)
        var totals = AskTotals(dates: askDates(range), focused: summary.focused, sessions: summary.sessions,
                               focusedDays: summary.focusedDays)
        var bests: [AskLink] = []
        let clips = askHits(matching: nil, in: range)
        if range.isOneDay {
            totals.firstStart = askFirstStart(range, clips: clips)
        } else {
            // A day is its own best and has no breakdown. A longer range
            // names its best day, and its best week and month when it holds
            // them, whatever unit History's headline happens to pick: asked
            // for the best day of the year, the model was handed a month.
            // Days counted back from today cut a month short, so none is the best one.
            let units: [HistoryLevel] = range.level == .week ? [.day]
                : range.level == .month || range.isRolling ? [.day, .week] : [.day, .week, .month]
            for unit in units {
                guard let best = historyBest(unit, in: interval) else { continue }
                let current = best.place.span.holds(today)
                let label = askLabel(best.place)
                let now = unit == .day ? "today" : "this \(unit.spokenName)"
                totals.best.append(AskBest(unit: unit.spokenName, label: current ? "\(now) (\(label))" : label,
                                           focused: best.focused, isCurrent: current))
                bests.append(askPlaceLink(best.place, role: askBestRole(unit)))
            }
            // Rows are newest first in History; here they read oldest first, and
            // run from the first recorded day to today, not from the start of the
            // period, which may be days before anything was recorded.
            let first = historyTop().firstDay
            let place = range.level.map { HistoryPlace(level: $0, span: interval) }
            let rows = historyRows(under: place).filter { $0.place.start <= today && $0.place.span.end > first }
            if let level = rows.first?.place.level {
                totals.parts = (level.spokenName, rows.reversed().map { row in
                    // A month the range begins inside of is named by its days.
                    let cut = range.isRolling && level == .month
                        && periodCalendar.component(.day, from: row.place.start) != 1
                    return (label: askLabel(cut ? HistoryPlace(level: .week, span: row.place.span) : row.place),
                            focused: row.focused)
                })
            }
        }
        askAddExtras(range, to: &totals)
        totals.top = askTopSessions(clips, in: interval)
        let longest = askLongest(clips, into: &totals)
        // With no session in the range the text says only that no focus was recorded.
        return AskLookupResult(text: AskFacts.focusTotals(range, words: nil, totals),
                               links: [askPeriodLink(range, role: .totals)] + (totals.sessions > 0 ? bests : [])
                                   + longest,
                               named: totals.named(range))
    }

    private func askMatchingTotals(_ range: AskRange, words: String) -> AskLookupResult {
        let interval = askInterval(range)
        let project = askProject(words)
        let found = askHits(matching: HistoryFilter(query: words), within: interval).filter { $0.focusWorked > 0 }
        // A project's time is its assigned sessions', whatever they are called.
        let clips = project.map { askHits(ownedBy: $0.recordIDs, within: interval).filter { $0.focusWorked > 0 } } ?? found
        var totals = AskTotals(dates: askDates(range), focused: clips.reduce(0) { $0 + $1.focusWorked },
                               sessions: Set(clips.map(\.hit.threadID)).count,
                               focusedDays: Set(clips.flatMap(\.focusDays)).count)
        if let project {
            let beside = found.filter { project.recordIDs.isDisjoint(with: $0.hit.recordIDs) }
            totals.project = project.name
            totals.besideProject = (focused: beside.reduce(0) { $0 + $1.focusWorked },
                                    sessions: Set(beside.map(\.hit.threadID)).count)
        }
        let longest = askLongest(clips, into: &totals)
        // Asked how long Safari was used, the model searched for the word
        // and gave the time of the sessions Safari was used in (probe,
        // 2026-10-10), so words that name an app bring the app's own time.
        let matches = askAppCandidates(words)
        if matches.count > 1 { return askWhichApp(matches) }
        let app = matches.first
        totals.app = app.map { (name: $0.name, total: historySortedUsage().uniqueUse(within: [interval])[$0.id]?.total ?? 0) }
        totals.appHours = app.flatMap { AskFacts.hoursPhrase(askAppHours(bundleID: $0.id, in: interval)) }
        totals.noteLine = found.first { clip in
            clip.hit.noteSnippet != nil && project.map { !$0.recordIDs.isDisjoint(with: clip.hit.recordIDs) } ?? true
        }?.hit.noteSnippet
        return AskLookupResult(
            text: AskFacts.focusTotals(range, words: words, totals, sessionRunning: askSessionIsMissed(range)),
            links: [askPeriodLink(range, role: .totals)] + longest, named: totals.named(range))
    }

    /// When the first session of a day began: a saved one, or the one
    /// running now, which is saved only when it ends. One begun the night
    /// before began, as far as this day goes, at midnight.
    private func askFirstStart(_ range: AskRange, clips: [AskClip]? = nil) -> String? {
        let interval = askInterval(range)
        var starts = (clips ?? askHits(matching: nil, in: range))
            .compactMap(\.workingFocusStart)
        if engine.state != .idle, engine.activeCountsAsFocus,
           engine.sessionStartDate < interval.end, now() > interval.start,
           storyRunningFocusSeconds(in: interval) > 0 {
            starts.append(max(engine.sessionStartDate, interval.start))
        }
        return starts.min().map(askTime)
    }

    /// The finished session with the most work inside the range. A session
    /// continued on another day is one session, as the session count has it,
    /// though the search lists each of its days apart; it is named by its
    /// first day in the range. On a tie, the newest. It is set in `totals`,
    /// and returned as a place when the text names it.
    private func askLongest(_ clips: [AskClip], into totals: inout AskTotals) -> [AskLink] {
        let sessions = Dictionary(grouping: clips.filter { $0.focusWorked > 0 }, by: \.hit.threadID)
        let longest = sessions.values.compactMap { parts -> (thread: UUID, name: String, day: Date, worked: TimeInterval)? in
            guard let first = parts.first else { return nil }
            return (thread: first.hit.threadID, name: first.hit.name, day: parts.flatMap(\.focusDays).min() ?? first.hit.day,
                    worked: parts.reduce(0) { $0 + $1.focusWorked })
        }.max { ($0.worked, $0.day, $0.name, $0.thread.uuidString) < ($1.worked, $1.day, $1.name, $1.thread.uuidString) }
        guard let longest else { return [] }
        totals.longest = (name: longest.name, day: askDay(longest.day), worked: longest.worked)
        return totals.namesLongest
            ? [askSessionLink(thread: longest.thread, name: longest.name, day: longest.day, role: .longestSession)] : []
    }

    // MARK: - Comparison

    private func askCompare(_ first: AskRange, _ second: AskRange, words: String?) -> AskLookupResult {
        let today = periodCalendar.startOfDay(for: now())
        let project = words.flatMap(askProject)
        let sorted = historySortedUsage()
        // The app's own time, as the plain total gives it: a session counts whole
        // once the app was in front for ten seconds of it.
        let matches = words.map { askAppCandidates($0) } ?? []
        if matches.count > 1 { return askWhichApp(matches) }
        let app = matches.first
        func appTime(_ interval: DateInterval) -> TimeInterval {
            app.flatMap { sorted.uniqueUse(within: [interval])[$0.id]?.total } ?? 0
        }
        func focus(_ interval: DateInterval) -> TimeInterval {
            let clips = project.map { askHits(ownedBy: $0.recordIDs, within: interval) }
                ?? askHits(matching: words.map { HistoryFilter(query: $0) }, within: interval)
            return clips.reduce(0) { $0 + $1.focusWorked }
        }
        func side(_ range: AskRange) -> AskSide {
            AskSide(range: range, focused: words == nil ? askSummary(range).focused : focus(askInterval(range)),
                    isCurrent: askInterval(range).holds(today) && !range.isRolling, dates: askDates(range))
        }
        let sides = (first: side(first), second: side(second))
        var pace: AskPace?
        if let (current, earlier, stretch) = askSamePoint(first, second) {
            let now = app == nil ? (current == first ? sides.first : sides.second).focused : appTime(askInterval(current))
            pace = AskPace(currentTitle: current.title, earlierPhrase: earlier.inPhrase,
                           moment: "\(askDay(stretch.end)), \(askTime(stretch.end))", current: now,
                           earlier: app == nil ? focus(stretch) : appTime(stretch))
        }
        let use = app.map { (name: $0.name, first: appTime(askInterval(first)), second: appTime(askInterval(second))) }
        let text = AskFacts.comparison(
            sides.first, sides.second, words: words, project: project?.name, app: use,
            pace: pace, sessionRunning: askSessionIsMissed(first) || askSessionIsMissed(second))
        func named(_ side: AskSide, _ appTime: TimeInterval?) -> [AskNamedTime] {
            var times = [side.focused]
            if let appTime { times.append(appTime) }
            if let pace { times.append(pace.currentTitle == side.range.title ? pace.current : pace.earlier) }
            let title = AskNamedTime.period(side.range.title, times)
            guard let dates = side.dates else { return [title] }
            return [title, .period(dates, times)]
        }
        return AskLookupResult(
            text: text, links: [askPeriodLink(first, role: .compared), askPeriodLink(second, role: .compared)],
            named: named(sides.first, use?.first) + named(sides.second, use?.second))
    }

    /// Of two periods of one kind, this week and last week say, the one still
    /// going, the earlier one, and the earlier one's stretch up to the day and
    /// time the current one has reached. Nil for any other two, and when the
    /// earlier one is over by then: February has no 30th.
    private func askSamePoint(_ first: AskRange, _ second: AskRange)
        -> (current: AskRange, earlier: AskRange, stretch: DateInterval)? {
        let calendar = periodCalendar
        let moment = now()
        let today = calendar.startOfDay(for: moment)
        guard let a = askPlace(first), let b = askPlace(second), a.level == b.level,
              a.span.holds(today) != b.span.holds(today) else { return nil }
        let firstIsCurrent = a.span.holds(today)
        let current = firstIsCurrent ? a : b, earlier = firstIsCurrent ? b : a
        let days = calendar.dateComponents([.day], from: current.start, to: today).day ?? 0
        guard let day = calendar.date(byAdding: .day, value: days, to: earlier.start) else { return nil }
        let end = calendar.startOfDay(for: day).addingTimeInterval(moment.timeIntervalSince(today))
        guard end > earlier.start, end < earlier.span.end else { return nil }
        return (firstIsCurrent ? first : second, firstIsCurrent ? second : first,
                DateInterval(start: earlier.start, end: end))
    }

    // MARK: - Best hours

    private func askBestHours(_ range: AskRange) -> String {
        let calendar = periodCalendar
        let interval = askInterval(range)
        let facts: InsightRangeFacts
        let span: String
        if interval.duration <= 86_400 * 1.5 {
            facts = insightRangeFacts(scope: .day, anchoredAt: interval.start, limit: 1, calendar: calendar)
            span = range == .today ? "Today" : range == .yesterday ? "Yesterday" : range.title
        } else {
            // Insights reads no further than today, so a range that runs on
            // past it is read to today.
            let last = min(calendar.startOfDay(for: now()),
                           calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start)
            let firstWeek = calendar.dateInterval(of: .weekOfYear, for: interval.start)?.start ?? interval.start
            let days = max(0, calendar.dateComponents([.day], from: firstWeek, to: last).day ?? 0)
            // Insights' rhythm reads at most 14 weeks; a longer range is read
            // for its latest 14 and says so, rather than passing for the whole.
            let wanted = days / 7 + 1
            let weeks = min(14, wanted)
            facts = insightRangeFacts(scope: .week, anchoredAt: last, limit: weeks, calendar: calendar)
            // Insights reads whole weeks: to the Sunday that ends the week
            // holding `last`, or to today when that week is not over.
            let weekEnd = calendar.dateInterval(of: .weekOfYear, for: last)?.end ?? last
            let readTo = min(calendar.startOfDay(for: now()),
                             calendar.date(byAdding: .day, value: -1, to: weekEnd) ?? last)
            span = wanted > weeks
                ? "Over the latest \(weeks) weeks to \(askDay(readTo, weekday: false)), as far back as Insights reads"
                : "Over the \(weeks == 1 ? "week" : "\(weeks) weeks") to \(askDay(readTo, weekday: false))"
        }
        return AskFacts.bestHours(range, span: span, window: facts.bestWindow,
                                  strongest: facts.strongestRow?.phrase)
    }

    // MARK: - App time

    private func askAppTime(_ range: AskRange, app: String?) -> AskLookupResult {
        func result(_ text: String, _ named: [AskNamedTime]) -> AskLookupResult {
            AskLookupResult(text: text, links: [askPeriodLink(range, role: .appTime)], named: named)
        }
        let sorted = historySortedUsage()
        let use = sorted.uniqueUse(within: [askInterval(range)])
        // AskFacts keeps the top five.
        func ranked() -> [(name: String, total: TimeInterval)] {
            use.map { (name: historyAppName(for: $0.key), total: $0.value.total) }
                .sorted { $0.total == $1.total ? $0.name < $1.name : $0.total > $1.total }
        }
        guard let query = app else {
            // A day also says its busiest hours, as the Story rail draws them.
            let day = askInterval(range).start
            let top = ranked()
            return result(AskFacts.appTime(range, app: nil, top: top, hours: range.isOneDay ? askRailHours(on: day) : nil),
                          top.prefix(5).map { AskNamedTime(name: $0.name, seconds: [$0.total]) })
        }
        let matches = askAppCandidates(query, loosely: true)
        if matches.count > 1 { return askWhichApp(matches) }
        guard let match = matches.first else {
            let top = ranked()
            return result(AskFacts.appTime(range, app: (query: query, name: nil, total: 0, sessions: 0), top: top,
                                           isKnown: false),
                          top.prefix(5).map { AskNamedTime(name: $0.name, seconds: [$0.total]) })
        }
        guard let total = use[match.id]?.total else {
            return result(AskFacts.appTime(range, app: (query: query, name: match.name, total: 0, sessions: 0), top: []),
                          [AskNamedTime(name: match.name, seconds: [0])])
        }
        let interval = askInterval(range)
        // A focus session counts when the app was in front for `minimumUse` inside
        // its focus stretches falling in the range, matching History's App Lens
        // (which excludes non-focus sessions while keeping paused stretches of focus sessions).
        var sessionThreads = askFocusThreadsUsing(bundleID: match.id, in: interval, sorted: sorted)
        // Also count the currently running focus session if this app has >= minimumUse inside it,
        // matching `SessionStore.appLens` so appTime never contradicts live usage.
        if engine.state != .idle, engine.activeCountsAsFocus, let run = engine.runningSpan {
            let clippedStart = max(run.start, interval.start)
            let clippedEnd = min(run.end, interval.end)
            if clippedEnd > clippedStart {
                let liveSpan = DateInterval(start: clippedStart, end: clippedEnd)
                if (sorted.uniqueUse(within: [liveSpan])[match.id]?.total ?? 0) >= HistoryAppLens.minimumUse {
                    sessionThreads.insert(engine.activeThreadID)
                }
            }
        }
        // Compute active focus-vs-outside breakdown inside the range (excluding paused spans).
        let focusSpans = askFocusSpans(in: interval)
        let duringFocus = focusSpans.isEmpty ? 0 : (sorted.uniqueUse(within: focusSpans)[match.id]?.total ?? 0)
        let outsideSessions = max(0, total - duringFocus)
        let visits = range.isOneDay ? askAppVisits(bundleID: match.id, in: interval, sorted: sorted) : []
        let includesLive = interval.start <= now() && now() < interval.end
        let text = AskFacts.appTime(
            range, app: (query: query, name: match.name, total: total, sessions: sessionThreads.count), top: [],
            hours: askAppHours(bundleID: match.id, in: interval), visits: visits, duringFocus: duringFocus,
            outsideSessions: outsideSessions, includesLive: includesLive)
        return result(text, [AskNamedTime(name: match.name, seconds: [total, duringFocus, outsideSessions]
                                          + visits.map { $0.duration })])
    }

    /// Focus-session threads touching `interval` where `bundleID` met `HistoryAppLens.minimumUse`
    /// on at least one local day inside `interval`, filtering strictly to `workType.countsAsFocus`.
    private func askFocusThreadsUsing(bundleID: String,
                                      in interval: DateInterval,
                                      sorted: SortedUsage) -> Set<UUID> {
        let calendar = periodCalendar
        struct ThreadDay: Hashable { let thread: UUID; let day: Date }
        var spansByThreadDay: [ThreadDay: [DateInterval]] = [:]
        for record in engine.archive.records where record.countsAsFocus && askTouches(record, interval) {
            let startDay = calendar.startOfDay(for: max(record.start, interval.start))
            let duration = record.end.timeIntervalSince(record.start)
            let probe = duration > 0 ? record.end.addingTimeInterval(-min(0.001, duration / 2)) : record.end
            let endDay = max(startDay, calendar.startOfDay(for: min(probe, interval.end)))
            var cursor = startDay
            var steps = 0
            while cursor <= endDay && steps < HistoryStats.maximumCalendarDaysPerRecord {
                steps += 1
                if interval.holds(cursor), let bounds = SessionRecord.dayBounds(cursor, calendar: calendar) {
                    let start = max(record.start, max(bounds.start, interval.start))
                    let end = min(record.end, min(bounds.end, interval.end))
                    if end > start {
                        spansByThreadDay[ThreadDay(thread: record.threadID, day: cursor), default: []]
                            .append(DateInterval(start: start, end: end))
                    }
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                let nextDay = calendar.startOfDay(for: next)
                if nextDay <= cursor { break }
                cursor = nextDay
            }
        }
        var threads: Set<UUID> = []
        for (key, spans) in spansByThreadDay where !threads.contains(key.thread) {
            if (sorted.uniqueUse(within: spans)[bundleID]?.total ?? 0) >= HistoryAppLens.minimumUse {
                threads.insert(key.thread)
            }
        }
        return threads
    }

    /// Active (unpaused) focus session spans overlapping `interval` (archived + currently running),
    /// merged so `uniqueUse(within:)` never double-counts overlapping stretches or paused time.
    private func askFocusSpans(in interval: DateInterval) -> [DateInterval] {
        var spans: [DateInterval] = []
        for record in engine.archive.records where record.countsAsFocus {
            let start = max(record.start, interval.start)
            let end = min(record.end, interval.end)
            guard end > start else { continue }
            spans += Self.askSubtracting(record.exactPausedSpans, from: DateInterval(start: start, end: end))
        }
        if engine.state != .idle, engine.activeCountsAsFocus, let run = engine.runningSpan {
            let start = max(run.start, interval.start)
            let end = min(run.end, interval.end)
            if end > start {
                spans += Self.askSubtracting(engine.runningPausedSpans, from: DateInterval(start: start, end: end))
            }
        }
        return HistoryAppLens.merged(spans)
    }

    private static func askSubtracting(_ excluded: [DateInterval]?, from span: DateInterval) -> [DateInterval] {
        guard span.duration > 0 else { return [] }
        guard let excluded, !excluded.isEmpty else { return [span] }
        return HistoryAppLens.split(span, by: HistoryAppLens.merged(excluded)).outside
    }

    /// Up to 4 notable timed visits (`>= 60s`) for one app inside a single-day
    /// interval, deduplicating overlapping stretches before bridging < 60s switches
    /// so Ask cites exact clock windows whose durations never exceed the span.
    private func askAppVisits(bundleID: String, in interval: DateInterval, sorted: SortedUsage)
        -> [(range: String, duration: TimeInterval)] {
        var pieces: [DateInterval] = []
        sorted.forEachOverlap([interval]) { stretch, piece in
            if stretch.bundleID == bundleID { pieces.append(piece) }
        }
        var merged: [(start: Date, end: Date, active: TimeInterval)] = []
        for piece in HistoryAppLens.merged(pieces) {
            if let last = merged.indices.last, piece.start.timeIntervalSince(merged[last].end) <= 60 {
                merged[last].end = piece.end
                merged[last].active += piece.duration
            } else {
                merged.append((start: piece.start, end: piece.end, active: piece.duration))
            }
        }
        let notable = merged.filter { $0.active >= 60 }
        let picked = notable.count <= 4
            ? notable
            : notable.sorted { $0.active > $1.active }.prefix(4).sorted { $0.start < $1.start }
        return picked.map { ("\(askTime($0.start))–\(askTime($0.end))", $0.active) }
    }

    private typealias AskApp = (id: String, name: String)

    private func askWhichApp(_ matches: [AskApp]) -> AskLookupResult {
        let choices = matches.sorted { $0.id < $1.id }.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")
        return AskLookupResult(text: AskFacts.capped("Which app did you mean? Use its bundle identifier. " + choices),
                               links: [])
    }

    /// Match identities across History before reading the requested period.
    /// A busier app or one used more recently cannot break a tie. Only a
    /// dedicated app-time lookup permits substring matches.
    private func askAppCandidates(_ query: String, loosely: Bool = false) -> [AskApp] {
        func words(_ text: String) -> [String] {
            text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        }
        let wanted = Self.normalizedAskAppName(query)
        guard !wanted.isEmpty else { return [] }
        let identifier = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let editorNames: Set<String> = ["vs code", "vscode", "vs-code", "visual studio code", "code"]
        // "The Safari app" and "Microsoft Word" name Safari and Word.
        let spare: Set<String> = ["the", "app", "browser", "editor", "google", "microsoft", "apple", "adobe"]
        let asked = words(wanted).filter { !spare.contains($0) }
        var best: [AskApp] = []
        var bestRank = 0
        for (id, name) in historyAppNames {
            if id.caseInsensitiveCompare(identifier) == .orderedSame { return [(id, name)] }
            let candidate = Self.normalizedAskAppName(name)
            guard !candidate.isEmpty else { continue }
            let own = words(candidate)
            let rank: Int
            if candidate == wanted {
                rank = 5
            } else if editorNames.contains(wanted), editorNames.contains(candidate) {
                rank = 4
            } else if AskWords.holds(wanted, in: candidate)
                        || (loosely && (candidate.hasPrefix(wanted) || own.contains { $0.hasPrefix(wanted) })) {
                rank = 3
            } else if loosely, candidate.contains(wanted) {
                rank = 2
            } else if loosely, !asked.isEmpty,
                      asked.allSatisfy({ word in own.contains { $0.hasPrefix(word) } }) {
                rank = 1
            } else {
                continue
            }
            if rank > bestRank {
                bestRank = rank
                best.removeAll()
            }
            if rank == bestRank { best.append((id, name)) }
        }
        return best
    }

    private static func normalizedAskAppName(_ text: String) -> String {
        SearchWords.fold(text)
            .replacingOccurrences(of: ".", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
