import Foundation

/// One evidence-backed calendar day in History. Tracked time is authoritative
/// app usage; focused time and session count come from the session archive.
/// Their sources remain separate so a historical qualification never becomes a
/// silent reconciliation.
struct HistoryDay: Identifiable, Equatable {
    let date: Date
    let tracked: TimeInterval
    let focused: TimeInterval
    let sessions: Int
    let appBundleIDs: Set<String>
    let workTypes: Set<WorkType>
    /// Focused seconds by category, so a period can name the category it
    /// spent most of its focus in. Sums to `focused`.
    var focusByWorkType: [WorkType: TimeInterval] = [:]
    /// Distinct focus session threads that contributed work on this day, so
    /// multi-day periods deduplicate cross-midnight or multi-day sessions.
    var threadIDs: Set<UUID> = []
    /// Used by the History timeline's presentation index for agent-only days.
    var hasAgentActivity = false

    var id: Date { date }
}

/// History is a derived presentation index. Source records whose decoded span
/// exceeds the defensive day-walk bound stay byte-identical in their archives,
/// but the omission must travel with the derived rows so the UI can disclose it.
struct HistoryBuildResult: Equatable {
    let days: [HistoryDay]
    let droppedUsageSpans: Int
    let droppedFocusSpans: Int
    let droppedRestSpans: Int
    /// Focus, rest and app-usage records left out for starting before 2001.
    var droppedBeforeFirstDay = 0
    /// How many times the calendar was asked for a day's bounds. Verification
    /// reads it: the cost of a build is mostly this.
    var calendarLookups = 0
}

/// A local day's bounds, asked of the calendar once per run of dates in the
/// same day. Stored visits and sessions arrive in time order, so nearly every
/// one falls in the day of the one before it.
struct DayBoundsMemo {
    let calendar: Calendar
    private var last: (start: Date, end: Date)?
    private(set) var lookups = 0

    init(calendar: Calendar) { self.calendar = calendar }

    /// The day holding `date`, exactly as `SessionRecord.dayBounds` gives it.
    mutating func day(holding date: Date) -> (start: Date, end: Date)? {
        if let last, date >= last.start, date < last.end { return last }
        lookups += 1
        last = SessionRecord.dayBounds(date, calendar: calendar)
        return last
    }
}

/// How History reads a query: each word must turn up somewhere in what a
/// thing is known by, in any order, ignoring case and accents. So
/// "cafe tuesday" finds the break named "Café" on a Tuesday, and
/// "parser notes" finds the session called Parser whose note says "notes".
enum SearchWords {
    /// Lower-cased, accents dropped: the form both sides are compared in.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The query's words, folded, with quotes and sentence punctuation at
    /// their edges dropped so "parser," and “parser” still find Parser.
    /// Anything else stays: "2026-09-28" and "28/9" are one word each, and
    /// "C++", "C#" and ".NET" are not cut down to a letter that is in almost
    /// every session.
    static func words(in query: String) -> [String] {
        fold(query).split(whereSeparator: \.isWhitespace)
            .map { raw -> String in
                var word = Substring(raw)
                while let first = word.first, leading.contains(first) { word = word.dropFirst() }
                while let last = word.last, trailing.contains(last) { word = word.dropLast() }
                return String(word)
            }
            // A dash or a plus on its own is in nearly every session's text.
            .filter { word in word.contains { $0.isLetter || $0.isNumber } }
    }

    private static let leading = Set("\"'“‘«([{-–—/@…")
    private static let trailing = Set("\"'”’»)]},.;:!?…-–—/%")

    /// True when every word is in `text`. `text` must already be folded.
    static func all(_ words: [String], in text: String) -> Bool {
        let text = SearchText(folded: text)
        return words.allSatisfy { text.holds(SearchNeedle($0)) }
    }

    /// The ways a time of day is typed: "9:13 am", "9:13am" and "09:13".
    static func clockText(hour: Int, minute: Int) -> String {
        let minutes = minute < 10 ? "0\(minute)" : "\(minute)"
        let short = "\(hour % 12 == 0 ? 12 : hour % 12):\(minutes)"
        let half = hour < 12 ? "am" : "pm"
        return "\(short) \(half) \(short)\(half) \(hour < 10 ? "0" : "")\(hour):\(minutes)"
    }
}

/// A folded word of a search, ready to be looked for in many texts.
struct SearchNeedle {
    fileprivate let bytes: ContiguousArray<UInt8>
    /// A date or a time is found only from its first figure: "1/9" is not in
    /// "11/9/2026", nor "1:30" in "11:30".
    fileprivate let isFigure: Bool

    /// `word` must already be folded, as `SearchWords.words` returns it.
    init(_ word: String) {
        bytes = ContiguousArray(word.precomposedStringWithCanonicalMapping.utf8)
        isFigure = bytes.first.map(SearchText.isDigit) ?? false && word.contains { $0 == "/" || $0 == ":" }
    }
}

/// Folded text kept as bytes. A search looks through every session for each
/// letter typed, and reading the characters out of a `String` each time was
/// most of what that cost.
struct SearchText {
    private let bytes: ContiguousArray<UInt8>

    init(_ text: String) { self.init(folded: SearchWords.fold(text)) }

    /// `text` must already be folded.
    init(folded text: String) {
        bytes = ContiguousArray(text.precomposedStringWithCanonicalMapping.utf8)
    }

    func holds(_ needle: SearchNeedle) -> Bool {
        bytes.withUnsafeBytes { text in
            needle.bytes.withUnsafeBytes { word in
                guard let base = text.baseAddress, let sought = word.baseAddress, !word.isEmpty else {
                    return word.isEmpty
                }
                var from = 0
                while from + word.count <= text.count,
                      let found = memmem(base + from, text.count - from, sought, word.count) {
                    let at = base.distance(to: UnsafeRawPointer(found))
                    if !needle.isFigure || at == 0 || !Self.isDigit(text[at - 1]) { return true }
                    from = at + 1
                }
                return false
            }
        }
    }

    fileprivate static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
}

/// Every non-nil condition must match. A query searches the date plus the
/// canonical app and work-type identifiers carried by `HistoryDay`; the
/// optional app and work-type controls then narrow that result by intersection.
struct HistoryFilter: Equatable {
    var query = ""
    var appBundleID: String?
    var workType: WorkType?
    /// Read from phrases typed into the search (`SearchQuery`). The span is
    /// half-open; weekdays are `Calendar` weekday numbers, 1 = Sunday; lengths
    /// are focused seconds, both ends included. Disjoint periods set
    /// `noOverlap`: nothing matches.
    var span: DateInterval?
    /// The parts of `span` that were named, when they leave a gap between
    /// them: "October and December". Nil when all of `span` was.
    var pieces: [DateInterval]?
    var noOverlap = false
    var weekdays: Set<Int>?
    /// Clock hours, 0 to 23, a session was under way in. A session's figure,
    /// as length is.
    var hours: Set<Int>?
    var minLength: TimeInterval?
    var maxLength: TimeInterval?

    /// Whether a typed period, weekday, hour or length narrows the search.
    var hasPhrases: Bool {
        span != nil || noOverlap || weekdays != nil || hours != nil || minLength != nil || maxLength != nil
    }

    /// Whether a day, in `calendar`, is in the periods and on the weekdays asked for.
    func holds(day: Date, in calendar: Calendar) -> Bool {
        !noOverlap && (span?.holds(day) ?? true)
            && (pieces?.contains { $0.holds(day) } ?? true)
            && (weekdays?.contains(calendar.component(.weekday, from: day)) ?? true)
    }

    /// Length and the hour are a session's figures, so days do not take them.
    func apply(to days: [HistoryDay], appNamesByBundleID: [String: String] = [:],
               calendar: Calendar = .current) -> [HistoryDay] {
        let words = SearchWords.words(in: query)
        let descriptive = DateFormats.australian("EEEE d MMMM yyyy", in: calendar.timeZone)
        let stable = DateFormats.isoDay(in: calendar.timeZone)

        return days.filter { day in
            guard holds(day: day.date, in: calendar) else { return false }
            let queryMatches = words.isEmpty
                || SearchWords.all(words, in: Self.searchText(for: day, appNamesByBundleID: appNamesByBundleID,
                                                              descriptive: descriptive, stable: stable))
            let appMatches = appBundleID.map(day.appBundleIDs.contains) ?? true
            let workTypeMatches = workType.map(day.workTypes.contains) ?? true
            return queryMatches && appMatches && workTypeMatches
        }
    }

    var isActive: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || appBundleID != nil || workType != nil || hasPhrases
    }

    private static func searchText(for day: HistoryDay,
                                   appNamesByBundleID: [String: String],
                                   descriptive: DateFormatter,
                                   stable: DateFormatter) -> String {
        let apps = day.appBundleIDs.sorted().joined(separator: " ")
        let appNames = day.appBundleIDs.compactMap { appNamesByBundleID[$0] }
            .sorted()
            .joined(separator: " ")
        let types = day.workTypes
            .sorted { $0.rawValue < $1.rawValue }
            .flatMap { [$0.rawValue, $0.displayName] }
            .joined(separator: " ")
        return SearchWords.fold([descriptive.string(from: day.date), stable.string(from: day.date),
                                 apps, appNames, types]
            .joined(separator: " "))
    }
}

/// Canonical History aggregation over the same authoritative in-memory usage
/// snapshot consumed by Today and period rollups. Days without either usage or
/// archive evidence are omitted; existing evidence is never rewritten.
enum HistoryStats {
    /// Presentation refuses any one decoded record that touches more than this
    /// many local days. Four hundred matches the archive's existing defensive
    /// day-walk horizon and comfortably exceeds any legitimate focus/app stretch.
    /// The source record remains byte-identical and available for inspection.
    static let maximumCalendarDaysPerRecord = 400

    private struct DayAccumulator {
        var tracked: TimeInterval = 0
        var focused: TimeInterval = 0
        var threadIDs: Set<UUID> = []
        var appBundleIDs: Set<String> = []
        var workTypes: Set<WorkType> = []
        var focusByWorkType: [WorkType: TimeInterval] = [:]
    }

    private enum SpanResolution {
        case accepted(first: Date, last: Date)
        case invalid
        case exceedsBound
    }

    static func build(sessionRecords: [SessionRecord],
                      usage: [AppUsageSession],
                      calendar: Calendar = .current) -> HistoryBuildResult {
        var buckets: [Date: DayAccumulator] = [:]
        var droppedUsageSpans = 0
        var droppedFocusSpans = 0
        var droppedRestSpans = 0
        var droppedBeforeFirstDay = 0
        let earliest = firstDay(calendar: calendar)
        var bounds = DayBoundsMemo(calendar: calendar)

        // Split each usage stretch only across the calendar days it touches.
        // This is linear in the archive plus cross-midnight spans, rather than
        // rescanning all 20,000 possible usage records once for every day.
        for session in usage where session.end > session.start {
            if session.start < earliest {
                droppedBeforeFirstDay += 1
                continue
            }
            let span: (first: Date, last: Date)
            switch boundedSpan(start: session.start, end: session.end, days: &bounds) {
            case .accepted(let first, let last): span = (first, last)
            case .exceedsBound:
                droppedUsageSpans += 1
                continue
            case .invalid:
                continue
            }
            var cursor = span.first
            let finalDay = span.last
            while cursor <= finalDay {
                guard let day = bounds.day(holding: cursor) else { break }
                let start = max(session.start, day.start)
                let end = min(session.end, day.end)
                if end > start {
                    // In place: a copy of the bucket would copy its sets too.
                    buckets[cursor, default: DayAccumulator()].tracked += end.timeIntervalSince(start)
                    buckets[cursor, default: DayAccumulator()].appBundleIDs.insert(session.bundleID)
                }
                if cursor == finalDay { break }
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = calendar.startOfDay(for: next)
            }
        }

        // Session records keep their established proportional day attribution.
        // Break records add a work-type fact but never focused time or a session.
        for record in sessionRecords {
            if record.start < earliest {
                droppedBeforeFirstDay += 1
                continue
            }
            let span: (first: Date, last: Date)
            switch boundedSpan(start: record.start, end: record.end, days: &bounds) {
            case .accepted(let first, let last): span = (first, last)
            case .exceedsBound:
                if !record.workType.isBreak { droppedFocusSpans += 1 }
                else { droppedRestSpans += 1 }
                continue
            case .invalid:
                continue
            }
            var cursor = span.first
            let finalDay = span.last
            while cursor <= finalDay {
                let worked = bounds.day(holding: cursor).map { record.workSeconds(in: $0) } ?? 0
                if worked > 0 {
                    var bucket = buckets[cursor] ?? DayAccumulator()
                    bucket.workTypes.insert(record.workType)
                    if record.countsAsFocus {
                        bucket.focused += worked
                        bucket.focusByWorkType[record.workType, default: 0] += worked
                        bucket.threadIDs.insert(record.threadID)
                    }
                    buckets[cursor] = bucket
                }
                if cursor == finalDay { break }
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = calendar.startOfDay(for: next)
            }
        }

        let days = buckets.map { date, bucket in
            HistoryDay(date: date, tracked: bucket.tracked,
                       focused: bucket.focused, sessions: bucket.threadIDs.count,
                       appBundleIDs: bucket.appBundleIDs,
                       workTypes: bucket.workTypes,
                       focusByWorkType: bucket.focusByWorkType,
                       threadIDs: bucket.threadIDs)
        }
        .sorted { $0.date > $1.date }
        return HistoryBuildResult(days: days,
                                  droppedUsageSpans: droppedUsageSpans,
                                  droppedFocusSpans: droppedFocusSpans,
                                  droppedRestSpans: droppedRestSpans,
                                  droppedBeforeFirstDay: droppedBeforeFirstDay,
                                  calendarLookups: bounds.lookups)
    }

    /// The first day History shows: 1 January 2001, where stored dates count
    /// from. Nothing real comes before it, so a record that does is malformed;
    /// one dated thousands of years back made History build a row for every
    /// year since.
    static func firstDay(calendar: Calendar) -> Date {
        calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
    }

    private static func boundedSpan(start: Date, end: Date,
                                    days: inout DayBoundsMemo) -> SpanResolution {
        guard end >= start else { return .invalid }
        guard let firstDay = days.day(holding: start) else { return .invalid }
        let first = firstDay.start
        // An exclusive midnight end did not touch the following day. Pull the
        // probe just inside any positive interval before counting local days.
        let duration = end.timeIntervalSince(start)
        let probe = duration > 0
            ? end.addingTimeInterval(-min(0.001, duration / 2))
            : end
        if probe < firstDay.end { return .accepted(first: first, last: first) }
        let last = days.calendar.startOfDay(for: probe)
        guard let distance = days.calendar.dateComponents([.day], from: first, to: last).day,
              distance >= 0 else { return .invalid }
        guard distance < maximumCalendarDaysPerRecord else { return .exceedsBound }
        return .accepted(first: first, last: last)
    }
}
