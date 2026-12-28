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
    /// Every record folded into this result. A break lists as its records'
    /// rows, so the journal finds it by these rather than by its thread.
    var recordIDs: [UUID] = []
}

/// A result and the prepared session-day it was found in.
struct HistorySearchMatch {
    let entry: HistorySearchEntry
    let hit: HistorySearchHit
}

/// A search's matches, with what they were found from.
struct HistorySearchMatchesCache {
    let key: SearchJournalKey
    let indexBuild: Int
    let mark: HistorySearchUsageMark
    let matches: [HistorySearchMatch]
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
        historySearchMatches(filter, limit: limit, listingAll: listingAll).map(\.hit)
    }

    /// What History is showing the matches of, found once while the search and
    /// the evidence behind it stay the same: the days, their count and the
    /// apps beside them are all read from the one list. When only app use has
    /// moved, the days it reached are looked through again and the rest stand.
    func historySearchMatches() -> [HistorySearchMatch] {
        let key = searchJournalKey
        if let cached = historySearchMatchesCache, cached.key == key { return cached.matches }
        historySearchMatchCount &+= 1
        // Gathered first, so the count below names the entries the matches hold.
        _ = historySearchEntries(Self.historySearchShape(historyFilter, listingAll: false))
        let indexBuild = historySearchIndexBuildCount
        let usage = historySearchUsage()
        let matches: [HistorySearchMatch]
        if let held = historySearchMatchesCache, held.indexBuild == indexBuild,
           held.key.withoutAppUse == key.withoutAppUse {
            let mark = held.mark
            let changed = historySearchMatches(historyFilter, limit: .max, listingAll: false,
                                               while: { usage.hasChanged(since: mark, for: $0.bounds) })
            let standing = held.matches.drop(while: { usage.hasChanged(since: mark, for: $0.entry.bounds) })
            matches = changed + Array(standing)
        } else {
            matches = historySearchMatches(historyFilter, limit: .max, listingAll: false)
        }
        historySearchMatchesCache = HistorySearchMatchesCache(key: key, indexBuild: indexBuild, mark: usage.mark,
                                                              matches: matches)
        return matches
    }

    /// The entries a filter looks through.
    private static func historySearchShape(_ filter: HistoryFilter, listingAll: Bool) -> HistorySearchIndex.Shape {
        HistorySearchIndex.Shape(workType: filter.workType, everyStretch: filter.appBundleID != nil || listingAll)
    }

    /// The same list with the prepared session-day each result was found in.
    /// With `isWanted`, it stops at the first session-day that is not.
    func historySearchMatches(_ filter: HistoryFilter, limit: Int, listingAll: Bool,
                              while isWanted: ((HistorySearchEntry) -> Bool)? = nil) -> [HistorySearchMatch] {
        let calendar = periodCalendar
        let words = SearchWords.words(in: filter.query)
        guard !filter.noOverlap else { return [] }
        guard listingAll || !words.isEmpty || filter.appBundleID != nil || filter.workType != nil
                || filter.hasPhrases else { return [] }
        let needles = words.map(SearchNeedle.init)
        let entries = historySearchEntries(Self.historySearchShape(filter, listingAll: listingAll))
        let today = calendar.startOfDay(for: now())
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        var relativeDays: [(day: Date, text: SearchText)] = [(today, SearchText("today"))]
        if let yesterday { relativeDays.append((yesterday, SearchText("yesterday"))) }
        let formerNames = needles.isEmpty ? [:]
            : formerSessionNames().mapValues { SearchText($0.joined(separator: " ")) }
        var usage = historySearchUsage()
        var dates: (day: Date, text: String)?

        var matches: [HistorySearchMatch] = []
        for entry in entries {
            if let isWanted, !isWanted(entry) { break }
            historySearchLookCount &+= 1
            let first = entry.records[0]
            let day = entry.day
            guard filter.holds(day: day, in: calendar) else { continue }
            if let hours = filter.hours, !Self.isUnderWay(entry.active, in: hours, calendar: calendar) { continue }
            if filter.minLength != nil || filter.maxLength != nil {
                if entry.isBreak || entry.worked < filter.minLength ?? 0
                    || entry.worked > filter.maxLength ?? .infinity { continue }
            }
            if entry.isBreak, needles.isEmpty, filter.workType != first.workType { continue }
            if let app = filter.appBundleID, !searchApps(of: entry, from: &usage).counts(app) { continue }
            var noteSnippet: String?
            if !needles.isEmpty {
                let relative = relativeDays.first { $0.day == day }?.text
                // The apps last: they are the dearest to read, and most words are found before them.
                let isKnown = needles.allSatisfy { needle in
                    if searchWords(of: entry, calendar: calendar, dates: &dates).holds(needle) { return true }
                    if relative?.holds(needle) == true { return true }
                    if searchExtras(of: entry).text.holds(needle) { return true }
                    if formerNames[first.threadID]?.holds(needle) == true { return true }
                    return !entry.isBreak && searchApps(of: entry, from: &usage).names.holds(needle)
                }
                guard isKnown else { continue }
                let (notes, extras) = searchExtras(of: entry)
                if !notes.isEmpty, needles.contains(where: extras.holds) {
                    noteSnippet = notes.lazy.flatMap { $0.split(whereSeparator: \.isNewline) }
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .first { line in
                            let line = SearchText(line)
                            return needles.contains(where: line.holds)
                        }
                }
            }
            let hitStart = entry.spans.map(\.start).min() ?? day
            let hitID = entry.bounds.start <= first.start && first.start < entry.bounds.end
                ? first.id : Self.deterministicDayHitID(recordID: first.id, day: day)
            let hit = HistorySearchHit(id: hitID, threadID: first.threadID,
                                       name: first.workType.sessionTitle(named: first.name),
                                       workType: first.workType,
                                       start: hitStart,
                                       end: entry.spans.map(\.end).max() ?? hitStart,
                                       worked: entry.worked,
                                       focusWorked: entry.focusWorked,
                                       day: day,
                                       noteSnippet: noteSnippet,
                                       recordIDs: entry.records.map(\.id))
            matches.append(HistorySearchMatch(entry: entry, hit: hit))
            if matches.count >= limit { break }
        }
        return matches
    }

    /// Whether any part of the session ran inside one of the clock hours.
    static func isUnderWay(_ spans: [DateInterval], in hours: Set<Int>, calendar: Calendar) -> Bool {
        spans.contains { span in
            var at = span.start
            // A day has at most 25 clock hours; the count only bounds a calendar that will not move on.
            for _ in 0..<26 {
                if hours.contains(calendar.component(.hour, from: at)) { return true }
                guard let next = calendar.dateInterval(of: .hour, for: at)?.end, next > at, next < span.end else { break }
                at = next
            }
            return false
        }
    }

    /// The names each thread carried before a rename, so a session is still
    /// found by what it used to be called.
    func formerSessionNames() -> [UUID: [String]] {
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
