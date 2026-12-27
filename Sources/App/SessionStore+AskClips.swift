import Foundation

/// A search hit's part of a range: the work of its records that falls
/// inside it, the days that work lands on, and the stretches of the
/// records inside the range.
struct AskClip {
    let hit: HistorySearchHit
    let worked: TimeInterval
    /// The part of `worked` in stretches whose category counts toward focus: a hit is named by its newest stretch,
    /// whatever the others were filed under.
    let focusWorked: TimeInterval
    let days: Set<Date>
    /// The days those counting stretches fall on.
    let focusDays: Set<Date>
    let spans: [DateInterval]
    /// Clipped spans of stretches whose category counts toward focus.
    let focusSpans: [DateInterval]
    /// Earliest clipped start among stretches that both count toward focus and
    /// have positive work inside the range.
    let workingFocusStart: Date?
}

/// Ask Daybook's session lists and the pieces every lookup shares: the
/// sessions a range holds, clipped to it, and how its dates are named.
extension SessionStore {
    // MARK: - Sessions

    /// The newest ten sessions in the range that match the words, or every
    /// session in it when there are none, so "what did I do yesterday?"
    /// needs no word to search for. One day asked about whole lists all it holds.
    func askSessions(_ range: AskRange, words: String) -> AskLookupResult {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = words.isEmpty ? nil : askProject(words)?.name
        let found = words.isEmpty ? askHits(matching: nil, in: range) : askMatches(words, in: range)
        // Asked what a note said about something, with no period named, the
        // model searched today alone and said there was nothing (probe,
        // 2026-10-10), so a search that finds nothing in a shorter range says
        // what the whole record holds as well.
        let everywhere = found.isEmpty && !words.isEmpty && range != .allTime ? askMatches(words, in: .allTime) : []
        // The period asked about comes first, whether or not the search had to leave it.
        let anchor = askPeriodLink(range, role: .totals)
        guard !everywhere.isEmpty else {
            let listed = askListing(found, limit: range.isOneDay && words.isEmpty ? 40 : 10)
            let running = askSessionIsMissed(range)
            let shown = AskFacts.sessionsShown(range, words: words, lines: listed.lines, matched: found.count,
                                               sessionRunning: running)
            return AskLookupResult(
                text: AskFacts.sessions(range, words: words, lines: listed.lines, matched: found.count,
                                        sessionRunning: running, project: project),
                links: [anchor] + listed.links.prefix(shown), named: listed.named)
        }
        let listed = askListing(everywhere, limit: 10)
        let running = askSessionIsMissed(.allTime)
        let shown = AskFacts.sessionsShown(.allTime, words: words, lines: listed.lines, matched: everywhere.count,
                                           sessionRunning: running,
                                           lead: AskFacts.elsewhereLead(range, words: words, project: project))
        return AskLookupResult(
            text: AskFacts.sessionsElsewhere(range, words: words, lines: listed.lines, matched: everywhere.count,
                                             sessionRunning: running, project: project),
            links: [anchor] + listed.links.prefix(shown), named: listed.named)
    }

    /// The newest `limit`, each dated by the first day of the range it has work
    /// on, so a session begun last night is not listed under yesterday's date
    /// for today, and timed from where it enters that day: one begun at 11pm
    /// and paused until midnight reads 12:00am on the day it has work.
    /// Each line has its place beside it, under the day it is dated by.
    private func askListing(_ found: [AskClip], limit: Int)
        -> (lines: [AskSessionLine], links: [AskLink], named: [AskNamedTime]) {
        var lines: [AskSessionLine] = []
        var links: [AskLink] = []
        for clip in found.prefix(limit) {
            let day = clip.days.min() ?? clip.hit.day
            let start = clip.spans.map(\.start).min().map { max($0, day) }
            let end = clip.spans.map(\.end).max()
            lines.append(AskSessionLine(day: askDay(day), time: start.map(askTime) ?? "",
                                        endTime: end.map(askTime) ?? "",
                                        name: clip.hit.name, worked: clip.worked, note: askNote(for: clip.hit)))
            links.append(askSessionLink(thread: clip.hit.threadID, name: clip.hit.name, day: day, role: .session))
        }
        let named = lines.flatMap { line -> [AskNamedTime] in
            [AskNamedTime(name: line.name, seconds: [line.worked]), .period(line.day, [line.worked])]
        }
        return (lines, links, named)
    }

    /// The note line a listed session shows: the line that matched the
    /// words when there is one, else the first line of the first note saved
    /// against any stretch of the session, read as `journalNote(for:)` reads it.
    private func askNote(for hit: HistorySearchHit) -> String? {
        if let snippet = hit.noteSnippet { return snippet }
        for id in hit.recordIDs {
            if let line = askFirstNoteLine(of: id) { return line }
        }
        return nil
    }

    // MARK: - Shared

    /// Whether a search over the range misses a session still going: one is
    /// in progress and overlaps the range. A search reads saved sessions,
    /// and the running one is saved when it ends. Overlap, not "the range
    /// holds today": a session begun at 11pm and still going at 12:30am has
    /// work in yesterday, and "what did I do yesterday?" must say so.
    func askSessionIsMissed(_ range: AskRange) -> Bool {
        guard engine.state != .idle else { return false }
        let interval = askInterval(range)
        return engine.sessionStartDate < interval.end && now() > interval.start
    }

    func askInterval(_ range: AskRange) -> DateInterval {
        range.interval(now: now(), firstDay: historyTop().firstDay, calendar: periodCalendar)
    }

    /// The sessions a search finds that touch the range, each clipped to it:
    /// one that crosses midnight is found by the part inside, not by the day
    /// it began, and brings only that part's work. A nil filter finds every
    /// session. The range is half-open: `DateInterval.contains` takes its
    /// end, which would count Monday's session in last week. The search is
    /// not capped: it lists newest first and stops at its limit before the
    /// range is applied, so any cap would drop the oldest sessions from a
    /// long range's count. A session with no work inside the range, paused
    /// all through it, is not a hit for word totals and lists
    /// (`needingWork`); an app's session count keeps it, as History's app
    /// filter does, since the app was in front inside it.
    func askHits(matching filter: HistoryFilter?, in range: AskRange, needingWork: Bool = true) -> [AskClip] {
        askHits(matching: filter, within: askInterval(range), needingWork: needingWork)
    }

    /// The words of a filter are matched as `AskWords` does, not as History's search box does.
    func askHits(matching filter: HistoryFilter?, within interval: DateInterval,
                 needingWork: Bool = true) -> [AskClip] {
        let touching = engine.archive.records.filter { askTouches($0, interval) }
        guard !touching.isEmpty else { return [] }
        if let filter {
            var scoped = filter
            let terms = AskWords.terms(in: filter.query)
            scoped.query = AskWords.wideQuery(terms)
            if let existing = scoped.span {
                let start = max(existing.start, interval.start)
                let end = min(existing.end, interval.end)
                guard end > start else { return [] }
                scoped.span = DateInterval(start: start, end: end)
            } else {
                scoped.span = interval
            }
            let records = Dictionary(touching.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let matches = historySearchMatches(scoped, limit: .max, listingAll: false)
            var usage = historySearchUsage()
            let formerNames = terms.isEmpty ? [:] : formerSessionNames()
            return matches.compactMap { match in
                let apps = terms.isEmpty || match.entry.isBreak ? []
                    : searchApps(of: match.entry, from: &usage).byApp
                        .filter { $0.value.total >= HistoryAppLens.minimumUse }.keys.sorted().map(historyAppName(for:))
                return askKnown(match.hit, by: terms, apps: apps, records: records, formerNames: formerNames)
                    .flatMap { makeAskClip(for: $0, in: interval, records: records, needingWork: needingWork) }
            }
        }
        return askAllClips(from: touching, in: interval, needingWork: needingWork)
    }

    /// The part of the interval's sessions in the stretches given: a project's.
    func askHits(ownedBy recordIDs: Set<UUID>, within interval: DateInterval) -> [AskClip] {
        askAllClips(from: engine.archive.records.filter { recordIDs.contains($0.id) && askTouches($0, interval) },
                    in: interval, needingWork: true)
    }

    /// The hit when the terms are words the session is known by: its name now
    /// and before a rename, its category, notes and apps, and the weekday,
    /// month and part of the day it fell in. With the note line that holds one.
    private func askKnown(_ hit: HistorySearchHit, by terms: [String], apps used: [String], records: [UUID: SessionRecord],
                          formerNames: [UUID: [String]]) -> HistorySearchHit? {
        guard !terms.isEmpty else { return hit }
        let calendar = periodCalendar
        let stretches = hit.recordIDs.compactMap { records[$0] }
        let notes = stretches.compactMap { metadataArchive.metadata(for: $0.id)?.note }
        var parts = [hit.name, hit.workType.displayName, askText("EEEE MMMM yyyy", hit.day)]
        parts += stretches.map(\.name) + (formerNames[hit.threadID] ?? []) + notes
        parts += stretches.map { Self.timeOfDay(max($0.start, hit.day), calendar: calendar) }
        let apps = used + stretches.compactMap(\.detectedApp).map(historyAppName(for:))
        // Asked for by how it started, which is no word of the session's own: "started" alone finds no session by it.
        let named = stretches.contains(where: \.isAuto) ? terms.filter { !AskWords.startedByItself.contains($0) } : terms
        guard AskWords.all(named, in: AskWords.text(parts, apps: apps)) else { return nil }
        let lines = notes.flatMap { $0.split(whereSeparator: \.isNewline) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let line = lines.first { line in
            let text = AskWords.text([line])
            return terms.contains { AskWords.holds($0, in: text) }
        }
        return HistorySearchHit(id: hit.id, threadID: hit.threadID, name: hit.name, workType: hit.workType,
                                start: hit.start, end: hit.end, worked: hit.worked, focusWorked: hit.focusWorked,
                                day: hit.day, noteSnippet: line, recordIDs: hit.recordIDs)
    }

    /// Fast path for `askHits(matching: nil, in:)` over only records touching `interval`,
    /// avoiding a full-archive sort, formatter build, and history scan on multi-year archives.
    private func askAllClips(from touching: [SessionRecord],
                             in interval: DateInterval,
                             needingWork: Bool) -> [AskClip] {
        let calendar = periodCalendar
        struct ThreadDay: Hashable { let thread: UUID; let day: Date }
        struct DayGroup {
            let day: Date
            var records: [SessionRecord]
            var newestClippedStart: Date
        }
        var groups: [DayGroup] = []
        var groupIndex: [ThreadDay: Int] = [:]
        for record in touching.sorted(by: { $0.start > $1.start }) {
            let startDay = calendar.startOfDay(for: max(record.start, interval.start))
            let duration = record.end.timeIntervalSince(record.start)
            let probe = duration > 0 ? record.end.addingTimeInterval(-min(0.001, duration / 2)) : record.end
            let endDay = max(startDay, calendar.startOfDay(for: min(probe, interval.end)))
            var cursor = startDay
            var steps = 0
            while cursor <= endDay && steps < HistoryStats.maximumCalendarDaysPerRecord {
                steps += 1
                if interval.holds(cursor), let bounds = SessionRecord.dayBounds(cursor, calendar: calendar) {
                    let clippedStart = max(record.start, bounds.start)
                    let key = ThreadDay(thread: record.threadID, day: cursor)
                    if let index = groupIndex[key] {
                        groups[index].records.append(record)
                        if clippedStart > groups[index].newestClippedStart {
                            groups[index].newestClippedStart = clippedStart
                        }
                    } else {
                        groupIndex[key] = groups.count
                        groups.append(DayGroup(day: cursor, records: [record], newestClippedStart: clippedStart))
                    }
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                let nextDay = calendar.startOfDay(for: next)
                if nextDay <= cursor { break }
                cursor = nextDay
            }
        }
        groups.sort {
            $0.day == $1.day ? $0.newestClippedStart > $1.newestClippedStart : $0.day > $1.day
        }
        var clips: [AskClip] = []
        clips.reserveCapacity(groups.count)
        for group in groups {
            let records = group.records
            let first = records[0]
            if first.workType.isBreak { continue }
            let day = group.day
            guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { continue }
            let clippedStart = max(bounds.start, interval.start)
            let clippedEnd = min(bounds.end, interval.end)
            guard clippedEnd > clippedStart else { continue }
            let clipped = DateInterval(start: clippedStart, end: clippedEnd)
            let inside = records.filter { askTouches($0, clipped) }
            let worked = inside.reduce(0) { $0 + $1.workSeconds(in: (clipped.start, clipped.end)) }
            guard !inside.isEmpty, !needingWork || worked > 0 else { continue }
            let counting = inside.filter(\.countsAsFocus)
            let dayWorked = records.reduce(0) { $0 + $1.workSeconds(on: day, calendar: calendar) }
            let dayCounting = records.filter(\.countsAsFocus)
                .map { $0.workSeconds(on: day, calendar: calendar) }
                .filter { $0 > 0 }
            let clippedSpans = inside.map {
                let start = max($0.start, clipped.start)
                return DateInterval(start: start, end: max(start, min($0.end, clipped.end)))
            }
            let focusSpans = counting.map {
                let start = max($0.start, clipped.start)
                return DateInterval(start: start, end: max(start, min($0.end, clipped.end)))
            }
            let workingFocusStart = counting
                .filter { $0.workSeconds(in: (clipped.start, clipped.end)) > 0 }
                .map { max($0.start, clipped.start) }
                .min()
            let hitStart = clippedSpans.map(\.start).min() ?? day
            let hitEnd = clippedSpans.map(\.end).max() ?? hitStart
            let hitID = calendar.isDate(first.start, inSameDayAs: day)
                ? first.id : Self.askDeterministicDayHitID(recordID: first.id, day: day)
            let hit = HistorySearchHit(id: hitID, threadID: first.threadID,
                                       name: first.workType.sessionTitle(named: first.name),
                                       workType: first.workType,
                                       start: hitStart, end: hitEnd,
                                       worked: dayWorked,
                                       focusWorked: dayCounting.isEmpty ? nil : dayCounting.reduce(0, +),
                                       day: day,
                                       noteSnippet: nil,
                                       recordIDs: records.map(\.id))
            clips.append(AskClip(hit: hit, worked: worked,
                                 focusWorked: counting.reduce(0) { $0 + $1.workSeconds(in: (clipped.start, clipped.end)) },
                                 days: askClipDays(inside, within: clipped),
                                 focusDays: askClipDays(counting, within: clipped),
                                 spans: clippedSpans,
                                 focusSpans: focusSpans,
                                 workingFocusStart: workingFocusStart))
        }
        return clips
    }

    private func makeAskClip(for hit: HistorySearchHit,
                             in interval: DateInterval,
                             records: [UUID: SessionRecord],
                             needingWork: Bool) -> AskClip? {
        // Each search hit already belongs to one local day (`hit.day`).
        // Intersecting with that day ensures a cross-midnight record split
        // across two day hits is counted once per day rather than twice.
        guard let dayBounds = SessionRecord.dayBounds(hit.day, calendar: periodCalendar) else { return nil }
        let clippedStart = max(dayBounds.start, interval.start)
        let clippedEnd = min(dayBounds.end, interval.end)
        guard clippedEnd > clippedStart else { return nil }
        let clipped = DateInterval(start: clippedStart, end: clippedEnd)
        let inside = hit.recordIDs.compactMap { records[$0] }.filter { askTouches($0, clipped) }
        let worked = inside.reduce(0) { $0 + $1.workSeconds(in: (clipped.start, clipped.end)) }
        guard !inside.isEmpty, !needingWork || worked > 0 else { return nil }
        let counting = inside.filter(\.countsAsFocus)
        let spans = inside.map {
            let start = max($0.start, clipped.start)
            return DateInterval(start: start, end: max(start, min($0.end, clipped.end)))
        }
        let focusSpans = counting.map {
            let start = max($0.start, clipped.start)
            return DateInterval(start: start, end: max(start, min($0.end, clipped.end)))
        }
        let workingFocusStart = counting
            .filter { $0.workSeconds(in: (clipped.start, clipped.end)) > 0 }
            .map { max($0.start, clipped.start) }
            .min()
        return AskClip(hit: hit, worked: worked,
                       focusWorked: counting.reduce(0) { $0 + $1.workSeconds(in: (clipped.start, clipped.end)) },
                       days: askClipDays(inside, within: clipped),
                       focusDays: askClipDays(counting, within: clipped),
                       spans: spans,
                       focusSpans: focusSpans,
                       workingFocusStart: workingFocusStart)
    }

    private func askClipDays(_ stretches: [SessionRecord], within span: DateInterval) -> Set<Date> {
        stretches.reduce(into: Set<Date>()) { $0.formUnion(askDays(of: $1, in: span)) }
    }

    private static func askDeterministicDayHitID(recordID: UUID, day: Date) -> UUID {
        var bytes = recordID.uuid
        let stamp = UInt64(bitPattern: Int64(day.timeIntervalSinceReferenceDate.rounded())).bigEndian
        withUnsafeBytes(of: stamp) { raw in
            bytes.8 ^= raw[0]; bytes.9 ^= raw[1]; bytes.10 ^= raw[2]; bytes.11 ^= raw[3]
            bytes.12 ^= raw[4]; bytes.13 ^= raw[5]; bytes.14 ^= raw[6]; bytes.15 ^= raw[7]
        }
        return UUID(uuid: bytes)
    }

    /// Whether a record overlaps the range; one with no length, by the
    /// instant it happened, as `workSeconds(in:)` places it.
    func askTouches(_ record: SessionRecord, _ interval: DateInterval) -> Bool {
        record.span > 0 ? record.start < interval.end && record.end > interval.start
                        : record.end >= interval.start && record.end < interval.end
    }

    /// The days of the range that hold some of a record's work, as History
    /// attributes it to days.
    private func askDays(of record: SessionRecord, in interval: DateInterval) -> Set<Date> {
        let calendar = periodCalendar
        var days: Set<Date> = []
        var day = calendar.startOfDay(for: max(record.start, interval.start))
        let last = min(record.end, interval.end)
        for _ in 0..<HistoryStats.maximumCalendarDaysPerRecord {
            if record.workSeconds(on: day, calendar: calendar) > 0 { days.insert(calendar.startOfDay(for: day)) }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = calendar.startOfDay(for: next)
            if day >= last { break }
        }
        return days
    }

    // MARK: - Names

    /// A date named in the calendar the period was worked out in.
    private func askText(_ format: String, _ date: Date) -> String {
        DateFormats.australian(format, in: periodCalendar.timeZone).string(from: date)
    }

    /// `Tue 14 Nov`, with the year when it is not this year's, so a best day
    /// over all time cannot be read as this year's.
    func askDay(_ date: Date, weekday: Bool = true) -> String {
        let calendar = periodCalendar
        let thisYear = calendar.component(.year, from: date) == calendar.component(.year, from: now())
        return askText((weekday ? "EEE " : "") + "d MMM" + (thisYear ? "" : " yyyy"), date)
    }

    /// The dates a relative range covers: `Sat 10 Oct`, `5 Oct – 11 Oct`,
    /// `September 2026`, `2026`; nil for all time and for a range named by
    /// its date already.
    func askDates(_ range: AskRange) -> String? {
        let interval = askInterval(range)
        switch range {
        case .allTime, .day, .month, .year: return nil
        case .last30Days, .span:
            let last = periodCalendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
            return "\(askDay(interval.start, weekday: false)) – \(askDay(last, weekday: false))"
        default:
            return range.level.map { askLabel(HistoryPlace(level: $0, span: interval)) }
        }
    }

    /// `9:10am`; `midnight` at exactly 0:00, which the model read as 12:00am
    /// of the next morning. Every clock time a fact words comes through here.
    func askTime(_ date: Date) -> String {
        let clock = periodCalendar.dateComponents([.hour, .minute], from: date)
        return clock.hour == 0 && clock.minute == 0 ? AskFacts.midnight : askText("h:mma", date).lowercased()
    }

    /// A History row's period: `Tue 14 Nov`, `13 Nov – 19 Nov`, `November 2023`, `2023`.
    func askLabel(_ place: HistoryPlace) -> String {
        switch place.level {
        case .year: return askText("yyyy", place.start)
        case .month: return askText("MMMM yyyy", place.start)
        case .week:
            let last = periodCalendar.date(byAdding: .day, value: -1, to: place.span.end) ?? place.start
            return "\(askDay(place.start, weekday: false)) – \(askDay(last, weekday: false))"
        case .day: return askDay(place.start)
        }
    }
}
