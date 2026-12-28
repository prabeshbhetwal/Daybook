import Foundation

/// One session on one day, as History's search reads it. What a search asks
/// of a session changes far less often than the letters typed, so each answer
/// is kept with whatever it was read from and read again only when that moves.
final class HistorySearchEntry {
    let day: Date
    let bounds: (start: Date, end: Date)
    /// The session's stretches that reach the day, newest first.
    let records: [SessionRecord]
    /// Each stretch's part of the day, in the same order.
    let spans: [DateInterval]
    let worked: TimeInterval
    /// The work in stretches whose category counts toward focus, or nil when none does.
    let focusWorked: TimeInterval?
    /// `spans` less the pauses known to the second, for what asks when work happened.
    private(set) lazy var active: [DateInterval] = zip(records, spans).flatMap { record, span -> [DateInterval] in
        HistorySearchEntry.active(span, paused: record.exactPausedSpans)
    }

    /// Its names, category, dates and times.
    fileprivate var words: SearchText?
    fileprivate var extras: (revision: Int, metadata: [SessionMetadata?], notes: [String], text: SearchText)?
    fileprivate var apps: (stamp: HistorySearchUsageStamp, use: HistorySearchAppUse)?

    init(day: Date, bounds: (start: Date, end: Date), records: [SessionRecord]) {
        self.day = day
        self.bounds = bounds
        self.records = records
        spans = records.map {
            let start = max($0.start, bounds.start)
            return DateInterval(start: start, end: max(start, min($0.end, bounds.end)))
        }
        let work = records.map { $0.workSeconds(in: bounds) }
        worked = work.reduce(0, +)
        let counting = zip(records, work).filter { $0.0.countsAsFocus && $0.1 > 0 }.map { $0.1 }
        focusWorked = counting.isEmpty ? nil : counting.reduce(0, +)
    }

    var isBreak: Bool { records[0].workType.isBreak }

    /// The parts of a stretch that were worked. One with no length, or with
    /// pauses not known exactly, is taken whole.
    static func active(_ span: DateInterval, paused: [DateInterval]?) -> [DateInterval] {
        guard span.duration > 0, let paused, !paused.isEmpty else { return [span] }
        return AgentLane.subtracting(paused, from: [span])
    }
}

/// The apps in front during one session on one day.
struct HistorySearchAppUse {
    let byApp: [String: (name: String, total: TimeInterval, longest: TimeInterval)]
    /// The names of those in front long enough to count for the session.
    let names: SearchText

    func counts(_ bundleID: String) -> Bool {
        (byApp[bundleID]?.total ?? 0) >= HistoryAppLens.minimumUse
    }
}

/// The app use a day was read from: the last change that reached the day, and
/// the open stretch only where that touches it too.
struct HistorySearchUsageStamp: Equatable {
    let reach: Int
    let overlay: Int
    let minute: Int?
}

/// How far app use had come when something was worked out from it.
struct HistorySearchUsageMark {
    let revision: Int
    let overlay: Int
    let overlayStart: Date?
    let minute: Int?
}

/// Every session-day a search looks through, newest first, held until a
/// session, an app's name, a category or the time zone changes.
struct HistorySearchIndex {
    struct Key: Equatable {
        let archive: Int
        let timeZone: TimeZone
        let catalogue: UInt64
        let usageID: ObjectIdentifier?
        let appNames: [String: String]
    }
    /// A category narrows a session to its own stretches, and an app or a list
    /// of everything takes the days a session was paused all through.
    struct Shape: Hashable {
        let workType: WorkType?
        let everyStretch: Bool
    }
    let key: Key
    var entries: [Shape: [HistorySearchEntry]] = [:]
}

/// App use as one search reads it: a day's visits are gathered once for all
/// the sessions on it, and only for days whose own use has changed.
struct HistorySearchUsage {
    let archive: AppUsageArchive?
    let snapshot: AppUsageSnapshot?
    let overlayStart: Date?
    let overlayRevision: Int
    let liveMinute: Int?
    private var gathered: (day: Date, usage: SortedUsage)?

    init(archive: AppUsageArchive?, snapshot: AppUsageSnapshot?, tracker: AppUsageTracker?, liveMinute: Int?) {
        self.archive = archive
        self.snapshot = snapshot
        overlayStart = tracker?.usageOverlaySessions().map(\.start).min()
        overlayRevision = tracker?.overlayRevision ?? -1
        self.liveMinute = liveMinute
    }

    func stamp(for bounds: (start: Date, end: Date)) -> HistorySearchUsageStamp {
        let isOpen = overlayStart.map { $0 < bounds.end } ?? false
        return HistorySearchUsageStamp(reach: archive?.revision(reaching: bounds.end) ?? -1,
                                       overlay: isOpen ? overlayRevision : -1,
                                       minute: isOpen ? liveMinute : nil)
    }

    var mark: HistorySearchUsageMark {
        HistorySearchUsageMark(revision: archive?.revision ?? -1, overlay: overlayRevision,
                               overlayStart: overlayStart, minute: liveMinute)
    }

    /// Whether the day's app use may have moved since `mark`. When one day's
    /// has not, neither has any earlier day's.
    func hasChanged(since mark: HistorySearchUsageMark, for bounds: (start: Date, end: Date)) -> Bool {
        if (archive?.revision(reaching: bounds.end) ?? -1) > mark.revision { return true }
        guard overlayRevision != mark.overlay || liveMinute != mark.minute else { return false }
        return [overlayStart, mark.overlayStart].contains { $0.map { $0 < bounds.end } ?? false }
    }

    mutating func day(_ bounds: (start: Date, end: Date)) -> SortedUsage {
        if let gathered, gathered.day == bounds.start { return gathered.usage }
        let span = DateInterval(start: bounds.start, end: bounds.end)
        let usage = SortedUsage(snapshot?.restricted(to: span).sessions ?? [])
        gathered = (bounds.start, usage)
        return usage
    }
}

extension SessionStore {
    func historySearchUsage() -> HistorySearchUsage {
        HistorySearchUsage(archive: usage, snapshot: effectiveUsageSnapshot, tracker: tracker,
                           liveMinute: usageLiveMinute)
    }

    /// Stretches of one session on one day are one result, as they are one
    /// card in the story, and are searched as one: a name in one stretch and a
    /// word in another's note still find the session. A stretch that crosses
    /// midnight is listed on every local day it worked on, matching
    /// `HistoryStats` and Story.
    func historySearchEntries(_ shape: HistorySearchIndex.Shape) -> [HistorySearchEntry] {
        let calendar = periodCalendar
        let key = HistorySearchIndex.Key(archive: engine.archive.revision, timeZone: calendar.timeZone,
                                         catalogue: WorkTypeCatalog.shared.generation,
                                         usageID: usage.map { ObjectIdentifier($0) }, appNames: historyAppNames)
        if historySearchIndex?.key != key { historySearchIndex = HistorySearchIndex(key: key) }
        if let built = historySearchIndex?.entries[shape] { return built }
        historySearchIndexBuildCount &+= 1
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("search.index")
        defer { HistoryPerformance.end("search.index", measurement) }
        #endif

        struct ThreadDay: Hashable { let thread: UUID; let day: Date }
        struct Group {
            let bounds: (start: Date, end: Date)
            var records: [SessionRecord]
            var newestStart: Date
        }
        var groups: [Group] = []
        var groupIndex: [ThreadDay: Int] = [:]
        var days = DayBoundsMemo(calendar: calendar)
        for record in engine.archive.records.sorted(by: { $0.start > $1.start }) {
            if let type = shape.workType, record.workType != type { continue }
            let duration = record.end.timeIntervalSince(record.start)
            let probe = duration > 0 ? record.end.addingTimeInterval(-min(0.001, duration / 2)) : record.end
            guard var bounds = days.day(holding: record.start) else { continue }
            let startDay = bounds.start
            var steps = 0
            while steps < HistoryStats.maximumCalendarDaysPerRecord {
                steps += 1
                if shape.everyStretch || record.workSeconds(in: bounds) > 0
                    || (duration <= 0 && bounds.start == startDay) {
                    let start = max(record.start, bounds.start)
                    let key = ThreadDay(thread: record.threadID, day: bounds.start)
                    if let index = groupIndex[key] {
                        groups[index].records.append(record)
                        groups[index].newestStart = max(groups[index].newestStart, start)
                    } else {
                        groupIndex[key] = groups.count
                        groups.append(Group(bounds: bounds, records: [record], newestStart: start))
                    }
                }
                guard probe >= bounds.end, let next = days.day(holding: bounds.end),
                      next.start > bounds.start else { break }
                bounds = next
            }
        }
        groups.sort {
            $0.bounds.start == $1.bounds.start ? $0.newestStart > $1.newestStart : $0.bounds.start > $1.bounds.start
        }
        let entries = groups.map { HistorySearchEntry(day: $0.bounds.start, bounds: $0.bounds, records: $0.records) }
        historySearchIndex?.entries[shape] = entries
        return entries
    }

    /// The entry's names, category, dates and times, folded once. `dates` is
    /// carried from one entry to the next: sessions of a day share its names.
    func searchWords(of entry: HistorySearchEntry, calendar: Calendar,
                     dates: inout (day: Date, text: String)?) -> SearchText {
        if let words = entry.words { return words }
        historySearchTextBuildCount &+= 1
        let first = entry.records[0]
        var text = [first.workType.sessionTitle(named: first.name), first.workType.displayName]
        text += entry.records.map(\.name)
        text += entry.records.compactMap(\.detectedApp).map(historyAppName(for:))
        if dates?.day != entry.day {
            let written = ["EEEE d MMMM yyyy", "d/M/yyyy", "d/M/yy"].map {
                DateFormats.australian($0, in: calendar.timeZone).string(from: entry.day)
            } + [DateFormats.isoDay(in: calendar.timeZone).string(from: entry.day)]
            dates = (entry.day, written.joined(separator: " "))
        }
        text.append(dates?.text ?? "")
        for span in entry.spans {
            let clock = calendar.dateComponents([.hour, .minute], from: span.start)
            text.append(SearchWords.clockText(hour: clock.hour ?? 0, minute: clock.minute ?? 0))
            text.append(Self.timeOfDay(span.start, calendar: calendar))
        }
        if entry.records.contains(where: \.isAuto) { text.append("automatic auto-started") }
        let words = SearchText(text.joined(separator: " "))
        entry.words = words
        return words
    }

    /// The entry's notes and what the Mac ran on, read again only when its own have changed.
    func searchExtras(of entry: HistorySearchEntry) -> (notes: [String], text: SearchText) {
        let revision = metadataArchive.revision
        if let extras = entry.extras, extras.revision == revision { return (extras.notes, extras.text) }
        let metadata = entry.records.map { metadataArchive.metadata(for: $0.id) }
        if let extras = entry.extras, extras.metadata == metadata {
            entry.extras?.revision = revision
            return (extras.notes, extras.text)
        }
        let notes = metadata.compactMap { $0?.note }
        var text = notes
        for (saved, span) in zip(metadata, entry.spans) {
            if let power = saved?.power, !power.isEmpty,
               let summary = PowerContextSummary.make(observations: power, interval: span) {
                text += [summary.headline, summary.detail ?? ""]
            }
        }
        let folded = SearchText(text.joined(separator: " "))
        entry.extras = (revision, metadata, notes, folded)
        return (notes, folded)
    }

    /// The apps in front inside the session itself, each second once.
    func searchApps(of entry: HistorySearchEntry, from usage: inout HistorySearchUsage) -> HistorySearchAppUse {
        let stamp = usage.stamp(for: entry.bounds)
        if let apps = entry.apps, apps.stamp == stamp { return apps.use }
        historySearchAppReadCount &+= 1
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("search.apps")
        defer { HistoryPerformance.end("search.apps", measurement) }
        #endif
        let byApp = usage.day(entry.bounds).uniqueUse(within: entry.spans)
        let names = byApp.filter { $0.value.total >= HistoryAppLens.minimumUse }.keys.sorted()
            .map(historyAppName(for:))
        let use = HistorySearchAppUse(byApp: byApp, names: SearchText(names.joined(separator: " ")))
        entry.apps = (stamp, use)
        return use
    }
}
