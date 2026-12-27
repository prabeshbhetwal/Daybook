import Foundation

/// Periods built from other periods: "October and November", "1 to 5
/// October", "since Monday", "before 2022".
extension SearchGrammar {
    /// The longest period that begins at word `i`.
    func period(_ t: SearchTokens, _ i: Int) -> SearchMatch? {
        [open(t, i), between(periods: t, i), joined(t, i), single(t, i)]
            .compactMap { $0 }
            .reduce(nil as SearchMatch?) { best, next in next.count > (best?.count ?? 0) ? next : best }
    }

    /// "since Monday", "after 3 October", "before September", "until last week".
    private func open(_ t: SearchTokens, _ i: Int) -> SearchMatch? {
        let edges: [String: SearchPeriod.Edge] = ["since": .since, "after": .after, "before": .before,
                                                  "until": .until, "till": .until]
        guard let edge = t.word(i).flatMap({ edges[$0] }), let inner = single(t, i + 1),
              case let .period(period) = inner.effect else { return nil }
        return SearchMatch(count: inner.count + 1, effect: .period(.open(edge, period)))
    }

    /// "from X to Y" and "between X and Y".
    private func between(periods t: SearchTokens, _ i: Int) -> SearchMatch? {
        let word = t.word(i)
        guard word == "from" || word == "between",
              let pair = self.pair(t, i + 1, joinedBy: word == "from" ? Self.toWords : ["and"]) else { return nil }
        return SearchMatch(count: pair.used + 1, effect: .period(.range(pair.first, pair.second)))
    }

    /// "X to Y", or "X and Y", "X, Y or Z": any of them.
    private func joined(_ t: SearchTokens, _ i: Int) -> SearchMatch? {
        if let range = self.pair(t, i, joinedBy: Self.toWords) {
            return SearchMatch(count: range.used, effect: .period(.range(range.first, range.second)))
        }
        if let days = self.days(t, i, joinedBy: Self.andWords) {
            return SearchMatch(count: days.used, effect: .period(.anyOf([days.first, days.second])))
        }
        guard let first = single(t, i), case let .period(start) = first.effect else { return nil }
        var parts = [start]
        var end = i + first.count
        while true {
            let word = t.word(end).map(Self.andWords.contains) == true
            let comma = t.items[end - 1].commaAfter
            guard word || comma, let next = single(t, word ? end + 1 : end),
                  case let .period(part) = next.effect else { break }
            // "Monday, 5 October" and "3 October, last year" say one thing twice, not two things.
            if !word, !part.isLike(parts[parts.count - 1]) { break }
            parts.append(part)
            end += (word ? 1 : 0) + next.count
        }
        return parts.count > 1 ? SearchMatch(count: end - i, effect: .period(.anyOf(parts))) : nil
    }

    private static let toWords: Set<String> = ["to", "until", "till", "through", "-", "–", "—"]
    private static let andWords: Set<String> = ["and", "or", "&"]

    private func pair(_ t: SearchTokens, _ i: Int, joinedBy words: Set<String>)
        -> (first: SearchPeriod, second: SearchPeriod, used: Int)? {
        if let first = single(t, i), t.word(i + first.count).map(words.contains) == true,
           let second = single(t, i + first.count + 1),
           case let .period(from) = first.effect, case let .period(to) = second.effect {
            return (from, to, first.count + 1 + second.count)
        }
        return days(t, i, joinedBy: words)
    }

    /// Two days of one month that is named once: "1 to 5 October 2025",
    /// "1–5 October", "October 1 to 5", "3 and 5 October".
    private func days(_ t: SearchTokens, _ i: Int, joinedBy words: Set<String>)
        -> (first: SearchPeriod, second: SearchPeriod, used: Int)? {
        /// The two days at word `at`, in one word when a dash joins them.
        func two(_ at: Int) -> (Int, Int, used: Int)? {
            guard let word = t.word(at) else { return nil }
            if words.contains("to"),
               let dashed = word.wholeMatch(of: #/(\d{1,2})(?:st|nd|rd|th)?[-–—](\d{1,2})(?:st|nd|rd|th)?/#),
               let a = Int(dashed.1), let b = Int(dashed.2) { return (a, b, 1) }
            guard let a = day(word), t.word(at + 1).map(words.contains) == true,
                  let b = t.word(at + 2).flatMap(day) else { return nil }
            return (a, b, 3)
        }
        let monthFirst = t.word(i).flatMap(part) == .month
        guard let days = two(monthFirst ? i + 1 : i), days.0 < days.1,
              let month = t.word(monthFirst ? i : i + days.used), part(month) == .month else { return nil }
        var used = days.used + 1
        var year = ""
        if let word = t.word(i + used), part(word) == .year {
            year = " " + word
            used += 1
        }
        func period(_ day: Int) -> SearchPeriod? {
            let words = "\(day) \(month)"
            guard let range = AskRange.resolving(words + year, now: now, calendar: calendar) else { return nil }
            return year.isEmpty ? .yearless(words: words, fallback: range) : .named(range)
        }
        guard let first = period(days.0), let second = period(days.1) else { return nil }
        return (first, second, used)
    }

    private func day(_ word: String) -> Int? {
        guard part(word) == .day else { return nil }
        return Int(word.prefix(while: \.isNumber))
    }

    // MARK: Quarters

    /// "Q3", "Q3 2025", "this quarter" and "last quarter": quarters of the calendar year.
    func quarter(_ t: SearchTokens, _ i: Int) -> SearchMatch? {
        guard let word = t.word(i) else { return nil }
        if word == "this" || word == "last", t.word(i + 1) == "quarter" {
            let months = calendar.component(.month, from: now) - 1
            let (year, number) = (calendar.component(.year, from: now), months / 3 + (word == "this" ? 1 : 0))
            guard let interval = self.interval(quarter: number == 0 ? 4 : number, year: number == 0 ? year - 1 : year) else { return nil }
            return SearchMatch(count: 2, effect: .period(.relative(interval, name: word == "this" ? "This quarter" : "Last quarter")))
        }
        guard let number = ["q1", "q2", "q3", "q4"].firstIndex(of: word).map({ $0 + 1 }) else { return nil }
        if let next = t.word(i + 1), part(next) == .year, let year = Int(next) {
            return SearchMatch(count: 2, effect: .period(.quarter(number, year: year)))
        }
        return SearchMatch(count: 1, effect: .period(.quarter(number, year: nil)))
    }

    private func interval(quarter number: Int, year: Int) -> DateInterval? {
        let (first, last) = (AskRange.month(year: year, month: number * 3 - 2), AskRange.month(year: year, month: number * 3))
        return DateInterval(start: first.interval(now: now, firstDay: now, calendar: calendar).start,
                            end: last.interval(now: now, firstDay: now, calendar: calendar).end)
    }

    // MARK: Settling

    /// A period typed without its year, in `year`; nil when it names its own
    /// dates, or the year lacks the day.
    func placed(_ period: SearchPeriod, in year: Int) -> SettledPeriod? {
        switch period {
        case let .yearless(words, _):
            guard let range = AskRange.resolving("\(words) \(year)", now: now, calendar: calendar) else { return nil }
            return SettledPeriod(range.interval(now: now, firstDay: now, calendar: calendar), range.title)
        case .quarter(let number, nil):
            return interval(quarter: number, year: year).map { SettledPeriod($0, "Q\(number) · \(datesLabel($0))") }
        default: return nil
        }
    }

    /// "Q3 2025", or with no year and nothing to say which, the latest Q3 begun.
    func settle(quarter number: Int, year: Int?) -> SettledPeriod? {
        let this = calendar.component(.year, from: now)
        let begun = interval(quarter: number, year: this).map { $0.start <= now } == true
        return placed(.quarter(number, year: nil), in: year ?? (begun ? this : this - 1))
    }

    /// From the start of one period to the end of the other. A year typed at
    /// one end places the other beside it; with neither, the first is the
    /// latest there was and the second follows it.
    func settle(from first: SearchPeriod, to second: SearchPeriod, within pinned: DateInterval?) -> SettledPeriod {
        var from: SettledPeriod
        var to: SettledPeriod
        if first.namesDates || !second.namesDates {
            from = settle(first, within: pinned)
            to = earliest(second, from: from.hull.start) ?? settle(second, within: pinned)
        } else {
            to = settle(second, within: pinned)
            from = latest(first, upTo: to.hull.start) ?? settle(first, within: pinned)
        }
        if from.hull.start > to.hull.start { swap(&from, &to) }
        let interval = DateInterval(start: from.hull.start, end: max(from.hull.end, to.hull.end))
        return SettledPeriod(interval, datesLabel(interval))
    }

    /// Any of the periods. One typed before a part with a year takes that
    /// year, or for "December and January 2026" the one just before it.
    func settle(anyOf parts: [SearchPeriod], within pinned: DateInterval?) -> SettledPeriod {
        let settled = parts.enumerated().map { index, part -> SettledPeriod in
            guard pinned == nil, !part.namesDates,
                  let named = parts[(index + 1)...].first(where: \.namesYear) else { return settle(part, within: pinned) }
            let anchor = settle(named, within: nil).hull.start
            let year = calendar.component(.year, from: anchor)
            if let before = placed(part, in: year - 1), before.hull.end == anchor { return before }
            return placed(part, in: year) ?? settle(part, within: nil)
        }
        return SettledPeriod(pieces: settled.flatMap(\.pieces).merged(), label: settled.map(\.label).joined(separator: ", "))
    }

    /// Everything on one side of a period, up to the end of today or from the first record there could be.
    func settle(_ edge: SearchPeriod.Edge, of period: SearchPeriod, within pinned: DateInterval?) -> SettledPeriod {
        let inner = settle(period, within: pinned).hull
        let interval = opened(edge, of: inner)
        let lastDay = calendar.date(byAdding: .second, value: -1, to: inner.end) ?? inner.start
        func label(_ word: String, _ date: Date) -> String {
            "\(word) \(datesLabel(calendar.dateInterval(of: .day, for: date) ?? inner))"
        }
        switch edge {
        case .since: return SettledPeriod(interval, label("Since", inner.start))
        case .after: return SettledPeriod(interval, label("After", lastDay))
        case .before: return SettledPeriod(interval, label("Before", inner.start))
        case .until: return SettledPeriod(interval, label("Until", lastDay))
        }
    }

    func opened(_ edge: SearchPeriod.Edge, of inner: DateInterval) -> DateInterval {
        switch edge {
        case .since, .after:
            let start = edge == .since ? inner.start : inner.end
            let tomorrow = calendar.dateInterval(of: .day, for: now)?.end ?? now
            return DateInterval(start: start, end: max(start, tomorrow))
        case .before, .until:
            let end = edge == .before ? inner.start : inner.end
            // 2001: before any record this app could hold.
            return DateInterval(start: min(Date(timeIntervalSinceReferenceDate: 0), end), end: end)
        }
    }

    /// The first time a period that waits for its year, or a weekday, comes round from `start` on.
    private func earliest(_ period: SearchPeriod, from start: Date) -> SettledPeriod? {
        if case let .weekday(day, _) = period { return settle(weekday: day, onOrAfter: start) }
        let year = calendar.component(.year, from: start)
        return (year...year + 8).lazy.compactMap { placed(period, in: $0) }.first { $0.hull.start >= start }
    }

    /// The last time it came round by `end`.
    private func latest(_ period: SearchPeriod, upTo end: Date) -> SettledPeriod? {
        if case let .weekday(day, fallback) = period {
            let inside = DateInterval(start: .distantPast, end: end.addingTimeInterval(1))
            return SettledPeriod(settle(weekday: day, fallback: fallback, within: inside))
        }
        let year = calendar.component(.year, from: end)
        return stride(from: year, through: year - 8, by: -1).lazy.compactMap { placed(period, in: $0) }
            .first { $0.hull.start <= end }
    }
}

/// A period's dates, more than one stretch when the parts named leave a gap, and its chip.
struct SettledPeriod {
    var pieces: [DateInterval]
    var label: String

    init(pieces: [DateInterval], label: String) { (self.pieces, self.label) = (pieces, label) }
    init(_ interval: DateInterval, _ label: String) { self.init(pieces: [interval], label: label) }
    init(_ settled: (interval: DateInterval, label: String)) { self.init(settled.interval, settled.label) }

    /// From the first piece's start to the last one's end. There is always a piece.
    var hull: DateInterval { DateInterval(start: pieces[0].start, end: pieces[pieces.count - 1].end) }
}

extension SearchPeriod {
    /// Its dates are its own, whatever stands beside it.
    var namesDates: Bool {
        switch self {
        case .relative, .named, .quarter(_, year: .some): return true
        case .yearless, .weekday, .quarter(_, year: nil), .anyOf, .range, .open: return false
        }
    }

    /// Typed with its year.
    var namesYear: Bool {
        switch self {
        case .named, .quarter(_, year: .some): return true
        default: return false
        }
    }

    /// The same sort of period: two months, two days, two weekdays.
    func isLike(_ other: SearchPeriod) -> Bool { sort == other.sort }

    private var sort: String {
        switch self {
        case .weekday: return "weekday"
        case .quarter: return "quarter"
        case .relative: return "relative"
        case .named(let range), .yearless(_, let range):
            switch range {
            case .day: return "day"
            case .month: return "month"
            default: return "year"
            }
        case .anyOf, .range, .open: return "built"
        }
    }
}

extension Array where Element == DateInterval {
    /// In order, with those that touch or overlap made one.
    func merged() -> [DateInterval] {
        sorted { $0.start < $1.start }.reduce(into: []) { result, next in
            if let last = result.last, next.start <= last.end {
                result[result.count - 1] = DateInterval(start: last.start, end: Swift.max(last.end, next.end))
            } else {
                result.append(next)
            }
        }
    }

    /// The parts both lists hold, half-open: two that only touch share nothing.
    func shared(with others: [DateInterval]) -> [DateInterval] {
        flatMap { one in
            others.compactMap { other in
                let (start, end) = (Swift.max(one.start, other.start), Swift.min(one.end, other.end))
                return start < end ? DateInterval(start: start, end: end) : nil
            }
        }.merged()
    }
}
