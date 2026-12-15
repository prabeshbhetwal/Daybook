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
            return askStillToCome(range) ?? AskLookupResult(
                text: askAppTime(range, app: app), links: [askPeriodLink(range, role: .appTime)])
        case let .compare(first, second, words):
            return askStillToCome(first) ?? askStillToCome(second) ?? AskLookupResult(
                text: askCompare(first, second, words: words),
                links: [askPeriodLink(first, role: .compared), askPeriodLink(second, role: .compared)])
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
            let units: [HistoryLevel] = range.level == .week ? [.day]
                : range.level == .month ? [.day, .week] : [.day, .week, .month]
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
                totals.parts = (level.spokenName, rows.reversed().map { (label: askLabel($0.place), focused: $0.focused) })
            }
        }
        askAddExtras(range, to: &totals)
        let longest = askLongest(clips, into: &totals)
        // With no session in the range the text says only that no focus was recorded.
        return AskLookupResult(text: AskFacts.focusTotals(range, words: nil, totals),
                               links: [askPeriodLink(range, role: .totals)] + (totals.sessions > 0 ? bests : [])
                                   + longest)
    }

    private func askMatchingTotals(_ range: AskRange, words: String) -> AskLookupResult {
        let clips = askHits(matching: HistoryFilter(query: words), in: range).filter { $0.focusWorked > 0 }
        var totals = AskTotals(dates: askDates(range), focused: clips.reduce(0) { $0 + $1.focusWorked },
                               sessions: Set(clips.map(\.hit.threadID)).count,
                               focusedDays: Set(clips.flatMap(\.focusDays)).count)
        let longest = askLongest(clips, into: &totals)
        // Asked how long Safari was used, the model searched for the word
        // and gave the time of the sessions Safari was used in (probe,
        // 2026-10-10), so words that name an app bring the app's own time.
        let app = askApp(words, among: historySortedUsage().uniqueUse(within: [askInterval(range)]))
        totals.app = app.map { (name: $0.name, total: $0.total) }
        totals.appHours = app.flatMap { AskFacts.hoursPhrase(askAppHours(bundleID: $0.id, in: askInterval(range))) }
        totals.noteLine = askNoteLine(words: words, in: clips)
        return AskLookupResult(
            text: AskFacts.focusTotals(range, words: words, totals, sessionRunning: askSessionIsMissed(range)),
            links: [askPeriodLink(range, role: .totals)] + longest)
    }

    /// When the first session of a day began: a saved one, or the one
    /// running now, which is saved only when it ends. One begun the night
    /// before began, as far as this day goes, at midnight.
    private func askFirstStart(_ range: AskRange, clips: [AskClip]? = nil) -> String? {
        let interval = askInterval(range)
        var starts = (clips ?? askHits(matching: nil, in: range))
            .compactMap(\.workingFocusStart)
        if engine.state != .idle, engine.activeWorkType.countsAsFocus,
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

    private func askCompare(_ first: AskRange, _ second: AskRange, words: String?) -> String {
        let today = periodCalendar.startOfDay(for: now())
        func side(_ range: AskRange) -> AskSide {
            let focused = words.map { words in
                askHits(matching: HistoryFilter(query: words), in: range).reduce(0) { $0 + $1.focusWorked }
            } ?? askSummary(range).focused
            return AskSide(range: range, focused: focused, isCurrent: askInterval(range).holds(today),
                           dates: askDates(range))
        }
        return AskFacts.comparison(side(first), side(second), words: words,
                                   sessionRunning: askSessionIsMissed(first) || askSessionIsMissed(second))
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
                                  strongest: facts.bestWindowPhrase)
    }

    // MARK: - App time

    private func askAppTime(_ range: AskRange, app: String?) -> String {
        let sorted = historySortedUsage()
        let use = sorted.uniqueUse(within: [askInterval(range)])
        guard let query = app else {
            // AskFacts keeps the top five.
            var ranked: [(name: String, total: TimeInterval)] = []
            for (id, entry) in use { ranked.append((name: historyAppName(for: id), total: entry.total)) }
            ranked.sort { $0.total == $1.total ? $0.name < $1.name : $0.total > $1.total }
            // A day also says its busiest hours, as the Story rail draws them.
            let day = askInterval(range).start
            return AskFacts.appTime(range, app: nil, top: ranked, hours: range.isOneDay ? askRailHours(on: day) : nil)
        }
        guard let match = askApp(query, among: use) else {
            return AskFacts.appTime(range, app: (query: query, name: nil, total: 0, sessions: 0), top: [])
        }
        let interval = askInterval(range)
        // A focus session counts when the app was in front for `minimumUse` inside
        // its focus stretches falling in the range, matching History's App Lens
        // (which excludes non-focus sessions while keeping paused stretches of focus sessions).
        var sessionThreads = askFocusThreadsUsing(bundleID: match.id, in: interval, sorted: sorted)
        // Also count the currently running focus session if this app has >= minimumUse inside it,
        // matching `SessionStore.appLens` so appTime never contradicts live usage.
        if engine.state != .idle, engine.activeWorkType.countsAsFocus, let run = engine.runningSpan {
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
        let outsideSessions = max(0, match.total - duringFocus)
        let visits = range.isOneDay ? askAppVisits(bundleID: match.id, in: interval, sorted: sorted) : []
        let includesLive = interval.start <= now() && now() < interval.end
        return AskFacts.appTime(range, app: (query: query, name: match.name, total: match.total, sessions: sessionThreads.count),
                                top: [],
                                hours: askAppHours(bundleID: match.id, in: interval),
                                visits: visits,
                                duringFocus: duringFocus,
                                outsideSessions: outsideSessions,
                                includesLive: includesLive)
    }

    /// Focus-session threads touching `interval` where `bundleID` met `HistoryAppLens.minimumUse`
    /// on at least one local day inside `interval`, filtering strictly to `workType.countsAsFocus`.
    private func askFocusThreadsUsing(bundleID: String,
                                      in interval: DateInterval,
                                      sorted: SortedUsage) -> Set<UUID> {
        let calendar = periodCalendar
        struct ThreadDay: Hashable { let thread: UUID; let day: Date }
        var spansByThreadDay: [ThreadDay: [DateInterval]] = [:]
        for record in engine.archive.records where record.workType.countsAsFocus && askTouches(record, interval) {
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
        for record in engine.archive.records where record.workType.countsAsFocus {
            let start = max(record.start, interval.start)
            let end = min(record.end, interval.end)
            guard end > start else { continue }
            spans += Self.askSubtracting(record.exactPausedSpans, from: DateInterval(start: start, end: end))
        }
        if engine.state != .idle, engine.activeWorkType.countsAsFocus, let run = engine.runningSpan {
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

    /// The app a name means among those used: "safari." finds Safari and "Draw.io"
    /// finds Draw.io, as case, accents and full stops are normalised identically on
    /// both sides. Exact matches beat word/prefix matches, which beat substring
    /// matches; ties break by total duration, then bundle ID.
    private func askApp(_ query: String, among use: [String: (name: String, total: TimeInterval, longest: TimeInterval)])
        -> (id: String, name: String, total: TimeInterval)? {
        let wanted = Self.normalizedAskAppName(query)
        guard !wanted.isEmpty else { return nil }
        var best: (rank: Int, id: String, name: String, total: TimeInterval)?
        for (id, entry) in use {
            let name = historyAppNames[id] ?? entry.name
            let candidate = Self.normalizedAskAppName(name)
            guard !candidate.isEmpty else { continue }
            let rank: Int
            if candidate == wanted {
                rank = 3
            } else if candidate.hasPrefix(wanted)
                        || candidate.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                            .contains(where: { $0 == wanted || $0.hasPrefix(wanted) }) {
                rank = 2
            } else if candidate.contains(wanted) {
                rank = 1
            } else {
                continue
            }
            let better = best.map {
                if rank != $0.rank { return rank > $0.rank }
                if entry.total != $0.total { return entry.total > $0.total }
                return id < $0.id
            } ?? true
            if better { best = (rank: rank, id: id, name: name, total: entry.total) }
        }
        return best.map { (id: $0.id, name: $0.name, total: $0.total) }
    }

    private static func normalizedAskAppName(_ text: String) -> String {
        SearchWords.fold(text)
            .replacingOccurrences(of: ".", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
