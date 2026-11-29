import Foundation

/// One session that matched a History search: the record, its day, and the
/// words that matched, so the result can say why it is here.
struct HistorySearchHit: Identifiable, Equatable {
    let id: UUID
    let threadID: UUID
    let name: String
    let workType: WorkType
    let start: Date
    let end: Date
    let worked: TimeInterval
    /// The part of `worked` in stretches whose category counts toward focus, or nil when none does: a hit is
    /// named by its newest stretch, whatever the others were filed under.
    let focusWorked: TimeInterval?
    let day: Date
    /// The note's text when the note matched, trimmed to a line.
    let noteSnippet: String?
    /// Names of apps used in the session that held a query word.
    let matchedApps: [String]
    /// Every record folded into this result. A break lists as its records'
    /// rows, so the journal finds it by these rather than by its thread.
    var recordIDs: [UUID] = []
}

extension SessionStore {
    /// Sessions and breaks holding every word of the query, newest first.
    /// A session is known by its name and any name it had before a rename,
    /// its category, its notes in full, the app it began in and the apps in
    /// front during it, its date and time of day, whether the app started it,
    /// and what the Mac ran on. A break is known by the name it was given,
    /// where you were, and by its date and time. The app and category menus
    /// narrow the same list; a break joins it only through words or the Break
    /// category. An app counts for a session only when it was in front for
    /// `HistoryAppLens.minimumUse` inside the session itself: matched by the
    /// day, picking an app listed every session of every day it was opened.
    func historySearchHits(limit: Int = 200) -> [HistorySearchHit] {
        historySearchHits(matching: historyFilter, limit: limit)
    }

    /// The same list for any filter, so a lookup can search without touching
    /// the one History is showing. An empty filter finds nothing, as an empty
    /// search field does, unless `listingAll` asks for every session.
    func historySearchHits(matching filter: HistoryFilter, limit: Int = 200,
                           listingAll: Bool = false) -> [HistorySearchHit] {
        let calendar = periodCalendar
        let words = SearchWords.words(in: filter.query)
        guard !filter.noOverlap else { return [] }
        guard listingAll || !words.isEmpty || filter.appBundleID != nil || filter.workType != nil
                || filter.hasPhrases else { return [] }
        let formats = ["EEEE d MMMM yyyy", "d/M/yyyy", "h:mm a", "HH:mm"].map { DateFormats.australian($0) }
        let stable = DateFormatter()
        stable.locale = Locale(identifier: "en_US_POSIX")
        stable.dateFormat = "yyyy-MM-dd"
        let usage = historySortedUsage()
        let today = calendar.startOfDay(for: now())
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        let formerNames = formerSessionNames()

        // Stretches of one session on one day are one result, as they are
        // one card in the story, and are searched as one: a name in one
        // stretch and a word in another's note still find the session.
        // Cross-midnight stretches are attributed to every local day they
        // contribute work to, matching HistoryStats and Story.
        struct ThreadDay: Hashable { let thread: UUID; let day: Date }
        struct DayGroup {
            let day: Date
            var records: [SessionRecord]
            var newestClippedStart: Date
        }
        var groups: [DayGroup] = []
        var groupIndex: [ThreadDay: Int] = [:]
        for record in engine.archive.records.sorted(by: { $0.start > $1.start }) {
            if let type = filter.workType, record.workType != type { continue }
            let startDay = calendar.startOfDay(for: record.start)
            let duration = record.end.timeIntervalSince(record.start)
            let probe = duration > 0 ? record.end.addingTimeInterval(-min(0.001, duration / 2)) : record.end
            let endDay = max(startDay, calendar.startOfDay(for: probe))
            var cursor = startDay
            var steps = 0
            while cursor <= endDay && steps < HistoryStats.maximumCalendarDaysPerRecord {
                steps += 1
                let dayWork = record.workSeconds(on: cursor, calendar: calendar)
                let include = dayWork > 0 || (duration <= 0 && cursor == startDay)
                    || filter.appBundleID != nil || listingAll
                if include, let bounds = SessionRecord.dayBounds(cursor, calendar: calendar) {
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

        var hits: [HistorySearchHit] = []
        for group in groups {
            let records = group.records
            let first = records[0]
            let day = group.day
            guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { continue }
            let isBreak = first.workType.isBreak
            guard filter.holds(day: day, in: calendar) else { continue }
            let worked = records.reduce(0) { $0 + $1.workSeconds(on: day, calendar: calendar) }
            if filter.minLength != nil || filter.maxLength != nil {
                if isBreak || worked < filter.minLength ?? 0 || worked > filter.maxLength ?? .infinity { continue }
            }
            if isBreak, words.isEmpty, filter.workType != first.workType { continue }
            let clippedSpans: [DateInterval] = records.map {
                let start = max($0.start, bounds.start)
                let end = max(start, min($0.end, bounds.end))
                return DateInterval(start: start, end: end)
            }
            let used = filter.appBundleID != nil || (!words.isEmpty && !isBreak)
                ? usage.uniqueUse(within: clippedSpans)
                    .mapValues { $0.total }.filter { $0.value >= HistoryAppLens.minimumUse }
                : [:]
            if let app = filter.appBundleID, used[app] == nil { continue }
            var noteSnippet: String?
            var matchedApps: [String] = []
            if !words.isEmpty {
                let notes = records.compactMap { metadataArchive.metadata(for: $0.id)?.note }
                let apps = isBreak ? [] : used.keys.sorted().map(historyAppName(for:))
                var text = [first.workType.sessionTitle(named: first.name), first.workType.displayName]
                text += records.map(\.name) + (formerNames[first.threadID] ?? []) + notes + apps
                text += records.compactMap(\.detectedApp).map(historyAppName(for:))
                for (record, span) in zip(records, clippedSpans) {
                    text += formats.map { $0.string(from: span.start) }
                    text += [stable.string(from: span.start), Self.timeOfDay(span.start, calendar: calendar)]
                    if let power = metadataArchive.metadata(for: record.id)?.power, !power.isEmpty,
                       let summary = PowerContextSummary.make(observations: power, interval: span) {
                        text += [summary.headline, summary.detail ?? ""]
                    }
                }
                if day == today { text.append("today") }
                if day == yesterday { text.append("yesterday") }
                if records.contains(where: \.isAuto) { text.append("automatic auto-started") }
                guard SearchWords.all(words, in: SearchWords.fold(text.joined(separator: " "))) else { continue }
                func holdsAWord(_ text: String) -> Bool {
                    let folded = SearchWords.fold(text)
                    return words.contains { folded.contains($0) }
                }
                noteSnippet = notes.lazy.flatMap { $0.split(whereSeparator: \.isNewline) }
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .first(where: holdsAWord)
                matchedApps = apps.filter(holdsAWord)
            }
            let counting = records.filter(\.workType.countsAsFocus)
                .map { $0.workSeconds(on: day, calendar: calendar) }
                .filter { $0 > 0 }
            let hitStart = clippedSpans.map(\.start).min() ?? day
            let hitEnd = clippedSpans.map(\.end).max() ?? hitStart
            let hitID = calendar.isDate(first.start, inSameDayAs: day)
                ? first.id : Self.deterministicDayHitID(recordID: first.id, day: day)
            hits.append(HistorySearchHit(id: hitID, threadID: first.threadID,
                                         name: first.workType.sessionTitle(named: first.name),
                                         workType: first.workType,
                                         start: hitStart,
                                         end: hitEnd,
                                         worked: worked,
                                         focusWorked: counting.isEmpty ? nil : counting.reduce(0, +),
                                         day: day,
                                         noteSnippet: noteSnippet, matchedApps: matchedApps,
                                         recordIDs: records.map(\.id)))
            if hits.count >= limit { break }
        }
        return hits
    }

    /// The names each thread carried before a rename, so a session is still
    /// found by what it used to be called.
    private func formerSessionNames() -> [UUID: [String]] {
        var names: [UUID: [String]] = [:]
        for correction in corrections {
            guard case .rename = correction.correction else { continue }
            names[correction.threadID, default: []].append(correction.originalFields.name)
            names[correction.threadID, default: []] += correction.archiveSnapshot?.fields.map(\.name) ?? []
        }
        return names
    }

    /// Deterministic per-day hit identity for cross-midnight continuation days,
    /// keeping `HistorySearchHit` `Equatable`-stable and unique in SwiftUI lists.
    private static func deterministicDayHitID(recordID: UUID, day: Date) -> UUID {
        var bytes = recordID.uuid
        let stamp = UInt64(bitPattern: Int64(day.timeIntervalSinceReferenceDate.rounded())).bigEndian
        withUnsafeBytes(of: stamp) { raw in
            bytes.8 ^= raw[0]; bytes.9 ^= raw[1]; bytes.10 ^= raw[2]; bytes.11 ^= raw[3]
            bytes.12 ^= raw[4]; bytes.13 ^= raw[5]; bytes.14 ^= raw[6]; bytes.15 ^= raw[7]
        }
        return UUID(uuid: bytes)
    }

    /// Morning, afternoon, evening or night, as someone would say when a
    /// session began.
    static func timeOfDay(_ date: Date, calendar: Calendar) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: return "morning"
        case 12..<17: return "afternoon"
        case 17..<21: return "evening"
        default: return "night"
        }
    }
}
