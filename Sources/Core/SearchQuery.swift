import Foundation

/// One phrase the search box understood: what kind, where it sits in the
/// typed text and what its chip says.
struct SearchPhrase: Equatable {
    enum Kind: Equatable { case period, weekdays, length, hour, app, category }
    let kind: Kind
    let range: Range<String.Index>   // in the parsed text
    let label: String                // chip text
}

/// What a search box's text asks for: filters read from its phrases, and the
/// words left over for the word search.
struct ParsedSearch: Equatable {
    var span: DateInterval?          // intersection of every period phrase
    var pieces: [DateInterval]?      // the parts of `span` that were named, when they leave a gap
    var noOverlap = false            // periods given but disjoint; span is then nil and nothing matches
    var weekdays: Set<Int>?          // Calendar weekday numbers, 1 = Sunday … 7 = Saturday
    var minLength: TimeInterval?
    var maxLength: TimeInterval?
    var hours: Set<Int>?             // clock hours the session was under way in
    var appBundleID: String?
    var workType: WorkType?
    var leftover: String             // every unread word, in order, single-spaced, quotes kept
    var phrases: [SearchPhrase]      // in text order
    /// The text holds phrases but is a session's name, so all of it stayed
    /// words. The store's reading; the parser alone never says so.
    var isName = false
}

/// Reads dates, recurring weekdays, lengths, hours and exact app or category names
/// out of free text (spec §2). Pure: it never reads the clock or the settings.
enum SearchQuery {
    /// Phrases are taken left to right, the longest one that begins at a word
    /// first. Text in double quotes is never read. `apps` maps a bundle ID to
    /// its display name; an app or category is read only when typed with its
    /// own leading capital, and only the first of each is taken. `dayFirst` is
    /// the region's order for a date in figures.
    static func parse(_ text: String, now: Date, calendar: Calendar, apps: [String: String],
                      categories: [WorkType], dayFirst: Bool = true) -> ParsedSearch {
        let tokens = SearchTokens(text)
        let grammar = SearchGrammar(now: now, calendar: calendar, apps: apps, categories: categories, dayFirst: dayFirst)
        var found: [(first: Int, match: SearchMatch)] = []
        var leftover: [String] = []
        var i = 0
        while i < tokens.items.count {
            if let match = grammar.match(tokens, at: i, excluding: found.map { $0.match.effect.kind }) {
                found.append((i, match))
                i += match.count
            } else {
                leftover.append(tokens.items[i].text)
                i += 1
            }
        }

        var result = ParsedSearch(leftover: leftover.joined(separator: " "), phrases: [])
        // The periods that name their year pin the year of a month or day typed without one.
        let pinned = overlap(found.compactMap { grammar.fixedInterval($0.match) })
        // Each period's dates and chip. A lone weekday goes last: its day is the
        // latest inside all the other periods, once their years are settled.
        var settled: [Int: SettledPeriod] = [:]
        for lone in [false, true] {
            let within = lone ? overlap(settled.values.map(\.hull)) : pinned
            for (index, item) in found.enumerated() {
                guard case let .period(period) = item.match.effect, period.isLoneWeekday == lone else { continue }
                settled[index] = grammar.settle(period, within: within)
            }
        }
        var pieces: [DateInterval]?
        for (index, (first, match)) in found.enumerated() {
            var label = match.label
            switch match.effect {
            case .period:
                guard let period = settled[index] else { break }
                pieces = pieces?.shared(with: period.pieces) ?? period.pieces
                label = period.label
            case let .weekdays(days):
                result.weekdays = (result.weekdays ?? []).union(days)
            case let .length(low, high):
                result.minLength = [result.minLength, low].compactMap { $0 }.max()
                result.maxLength = [result.maxLength, high].compactMap { $0 }.min()
            case let .hour(hour):
                result.hours = (result.hours ?? []).union([hour])
            case let .app(bundleID):
                result.appBundleID = bundleID
            case let .category(type):
                result.workType = type
            }
            let last = tokens.items[first + match.count - 1]
            result.phrases.append(SearchPhrase(kind: match.effect.kind,
                                               range: tokens.items[first].range.lowerBound..<last.range.upperBound,
                                               label: label))
        }
        if let pieces {
            result.noOverlap = pieces.isEmpty
            if let first = pieces.first, let last = pieces.last {
                result.span = DateInterval(start: first.start, end: last.end)
                if pieces.count > 1 { result.pieces = pieces }
            }
        }
        return result
    }

    /// The part every interval shares, half-open; nil when there are none or two only touch or are apart.
    fileprivate static func overlap(_ intervals: [DateInterval]) -> DateInterval? {
        guard let first = intervals.first else { return nil }
        return intervals.dropFirst().reduce(first as DateInterval?) { merged, next in
            guard let a = merged, a.holds(next.start) || next.holds(a.start) else { return nil }
            return DateInterval(start: max(a.start, next.start), end: min(a.end, next.end))
        }
    }
}

extension SearchGrammar {
    /// A period whose dates do not depend on the other periods.
    func fixedInterval(_ match: SearchMatch) -> DateInterval? {
        guard case let .period(period) = match.effect else { return nil }
        return fixedInterval(period)
    }

    private func fixedInterval(_ period: SearchPeriod) -> DateInterval? {
        switch period {
        case let .relative(interval, _): return interval
        case let .named(range): return range.interval(now: now, firstDay: now, calendar: calendar)
        case let .quarter(number, year): return year == nil ? nil : settle(quarter: number, year: year)?.hull
        case .yearless, .weekday: return nil
        case let .anyOf(parts): return parts.contains(where: \.namesYear) ? settle(anyOf: parts, within: nil).hull : nil
        case let .range(first, second):
            return first.namesYear || second.namesYear ? settle(from: first, to: second, within: nil).hull : nil
        case let .open(edge, inner): return fixedInterval(inner).map { opened(edge, of: $0) }
        }
    }

    /// A period's dates and chip. A month or day typed without a year takes it
    /// from `pinned`, the periods that give theirs: the latest occurrence, not
    /// in the future, that meets them. With none it is the latest not in the
    /// future. A lone weekday is the latest such day that `pinned` holds;
    /// `parse` passes it the overlap of every other period.
    func settle(_ period: SearchPeriod, within pinned: DateInterval?) -> SettledPeriod {
        switch period {
        case let .weekday(day, fallback):
            return SettledPeriod(settle(weekday: day, fallback: fallback, within: pinned))
        case let .relative(interval, name):
            return SettledPeriod(interval, "\(name) · \(datesLabel(interval))")
        case let .named(range):
            return SettledPeriod(range.interval(now: now, firstDay: now, calendar: calendar), range.title)
        case let .anyOf(parts): return settle(anyOf: parts, within: pinned)
        case let .range(first, second): return settle(from: first, to: second, within: pinned)
        case let .open(edge, inner): return settle(edge, of: inner, within: pinned)
        case .yearless, .quarter:
            if let pinned, let last = calendar.date(byAdding: .second, value: -1, to: pinned.end) {
                let newest = min(calendar.component(.year, from: now), calendar.component(.year, from: last))
                for year in stride(from: newest, through: calendar.component(.year, from: pinned.start), by: -1) {
                    guard let candidate = placed(period, in: year) else { continue }
                    let interval = candidate.hull
                    if interval.start <= now, interval.holds(pinned.start) || pinned.holds(interval.start) { return candidate }
                }
            }
            if case let .yearless(_, fallback) = period {
                return SettledPeriod(fallback.interval(now: now, firstDay: now, calendar: calendar), fallback.title)
            }
            guard case let .quarter(number, year) = period, let quarter = settle(quarter: number, year: year) else {
                return SettledPeriod(DateInterval(start: now, duration: 0), "")
            }
            return quarter
        }
    }

    /// `Sat 10 Oct`, `6 – 12 Oct`, `28 Sep – 4 Oct`; the year follows when the
    /// span is not in this year, on both ends when it crosses New Year.
    func datesLabel(_ interval: DateInterval) -> String {
        let last = calendar.date(byAdding: .second, value: -1, to: interval.end) ?? interval.start
        func text(_ format: String, _ date: Date) -> String { DateFormats.australian(format, in: calendar.timeZone).string(from: date) }
        let (from, to) = (calendar.dateComponents([.year, .month, .day], from: interval.start),
                          calendar.dateComponents([.year, .month, .day], from: last))
        if from.year != to.year { return "\(text("d MMM yyyy", interval.start)) – \(text("d MMM yyyy", last))" }
        let dates: String
        if from.month == to.month, from.day == to.day {
            dates = text("EEE d MMM", interval.start)
        } else if from.month == to.month {
            dates = "\(text("d", interval.start)) – \(text("d MMM", last))"
        } else {
            dates = "\(text("d MMM", interval.start)) – \(text("d MMM", last))"
        }
        return to.year == calendar.component(.year, from: now) ? dates : "\(dates) \(text("yyyy", last))"
    }
}
