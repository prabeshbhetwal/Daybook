import Foundation

/// A period as a search phrase gave it.
indirect enum SearchPeriod {
    case relative(DateInterval, name: String)
    case named(AskRange)
    /// A month or day typed without its year: its year waits for the other
    /// periods in the text, and `fallback` is the latest one not in the future.
    case yearless(words: String, fallback: AskRange)
    /// A weekday typed alone, 1 = Sunday: its day waits for the other periods
    /// in the text, and `fallback` is the latest one up to today.
    case weekday(Int, fallback: DateInterval)
    /// A quarter of the calendar year, which waits for its year when typed without one.
    case quarter(Int, year: Int?)
    /// "October and November": any of them.
    case anyOf([SearchPeriod])
    /// "1 to 5 October": from the start of the first to the end of the second.
    case range(SearchPeriod, SearchPeriod)
    /// "since Monday": everything on one side.
    case open(Edge, SearchPeriod)

    enum Edge { case since, after, before, until }
}

/// What one phrase asks for, and how many words it took.
struct SearchMatch {
    enum Effect {
        case period(SearchPeriod)
        case weekdays(Set<Int>)
        case length(min: TimeInterval?, max: TimeInterval?)
        case hour(Int)
        case app(String)
        case category(WorkType)

        var kind: SearchPhrase.Kind {
            switch self {
            case .period: return .period
            case .weekdays: return .weekdays
            case .length: return .length
            case .hour: return .hour
            case .app: return .app
            case .category: return .category
            }
        }
    }

    let count: Int
    let effect: Effect
    /// The chip's text. A period is labelled once the other periods are known.
    var label = ""
}

/// The phrases of spec §2, each read from the words at one position.
struct SearchGrammar {
    let now: Date
    let calendar: Calendar
    /// Whether "1/9" is 1 September: the region's order.
    let dayFirst: Bool
    private let names: [Name]

    private struct Name {
        let words: [String]
        let initial: Character
        let label: String
        let effect: SearchMatch.Effect
    }

    enum Part { case day, month, year }
    private static let dateForms: [[Part]] = [[.day, .month, .year], [.month, .day, .year], [.day, .month],
                                              [.month, .day], [.month, .year], [.month], [.year]]
    static let weekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let overWords = [["over"], ["longer", "than"], ["more", "than"], ["at", "least"]]
    private static let underWords = [["under"], ["shorter", "than"], ["less", "than"], ["at", "most"]]

    /// `apps` maps a bundle ID to its display name. Longer names are tried first.
    init(now: Date, calendar: Calendar, apps: [String: String], categories: [WorkType], dayFirst: Bool) {
        self.now = now
        self.calendar = calendar
        self.dayFirst = dayFirst
        let entries: [(label: String, effect: SearchMatch.Effect)] = apps.sorted { $0.key < $1.key }.map { ($0.value, .app($0.key)) }
            + categories.map { ($0.displayName, .category($0)) }
        let built: [Name] = entries.compactMap { entry in
            let words = entry.label.split(whereSeparator: \.isWhitespace).map { SearchToken.trimmed(String($0)).lowercased() }
            guard let initial = SearchToken.trimmed(entry.label).first, words.allSatisfy({ !$0.isEmpty }) else { return nil }
            return Name(words: words, initial: initial, label: entry.label, effect: entry.effect)
        }
        names = built.enumerated().sorted { ($0.element.words.count, $1.offset) > ($1.element.words.count, $0.offset) }.map(\.element)
    }

    /// The longest phrase that begins at word `i`, skipping a kind of name that is already taken.
    func match(_ t: SearchTokens, at i: Int, excluding taken: [SearchPhrase.Kind]) -> SearchMatch? {
        var best: SearchMatch?
        for found in [period(t, i), weekdays(t, i), length(t, i), hour(t, i), name(t, i, excluding: taken)] {
            if let found, found.count > (best?.count ?? 0) { best = found }
        }
        return best
    }

    // MARK: Periods

    /// One period on its own; `period(_:_:)` also reads those built from others.
    func single(_ t: SearchTokens, _ i: Int) -> SearchMatch? {
        relative(t, i) ?? quarter(t, i) ?? weekdayDay(t, i) ?? numericDay(t, i) ?? dated(t, i)
    }

    /// A month, a day and month, or a year, read by `AskRange.resolving`.
    private func dated(_ t: SearchTokens, _ i: Int) -> SearchMatch? {
        let parts = (0..<3).map { t.word(i + $0).flatMap(part) }
        for form in Self.dateForms where parts.starts(with: form.map { Optional($0) }) {
            let words = t.phrase(i, form.count)
            guard let range = AskRange.resolving(words, now: now, calendar: calendar) else { continue }
            let period: SearchPeriod = form.contains(.year) ? .named(range) : .yearless(words: words, fallback: range)
            return SearchMatch(count: form.count, effect: .period(period))
        }
        return nil
    }

    func part(_ word: String) -> Part? {
        if word.count == 4, SearchTokens.isDigits(word) { return (1900...2100).contains(Int(word) ?? 0) ? .year : nil }
        let digits = ["st", "nd", "rd", "th"].contains { word.hasSuffix($0) } ? String(word.dropLast(2)) : word
        if digits.count <= 2, SearchTokens.isDigits(digits), (1...31).contains(Int(digits) ?? 0) { return .day }
        if word.count >= 3, word.allSatisfy(\.isLetter), case .month? = AskRange.resolving(word, now: now, calendar: calendar) {
            return .month
        }
        return nil
    }

    // MARK: Weekdays

    /// "Mondays", "on Mondays", "Mondays and Fridays", "weekends".
    private func weekdays(_ t: SearchTokens, _ i: Int) -> SearchMatch? {
        var j = t.word(i) == "on" ? i + 1 : i
        var days = Set<Int>()
        var labels: [String] = []
        while let item = Self.plural(t.word(j)) {
            days.formUnion(item.days)
            labels.append(item.name)
            j += 1
            let comma = t.items[j - 1].commaAfter
            let next = t.word(j) == "and" ? j + 1 : j
            guard comma || next > j, Self.plural(t.word(next)) != nil else { break }
            j = next
        }
        guard !labels.isEmpty else { return nil }
        return SearchMatch(count: j - i, effect: .weekdays(days), label: labels.joined(separator: ", "))
    }

    /// A plural weekday, or three letters of one and an "s": "mons", "tues".
    // ponytail: "thus" is a word, not Thursdays; the other abbreviations ("suns", "sats") read as plurals.
    private static func plural(_ word: String?) -> (days: Set<Int>, name: String)? {
        guard let word, word.hasSuffix("s") else { return nil }
        if word == "weekends" { return ([1, 7], "Weekends") }
        if word == "weekdays" { return ([2, 3, 4, 5, 6], "Weekdays") }
        let stem = String(word.dropLast())
        guard stem.count >= 3, word != "thus", let index = weekdayNames.firstIndex(where: { $0.hasPrefix(stem) }) else { return nil }
        return ([index + 1], weekdayNames[index].capitalized + "s")
    }

    // MARK: Lengths

    private func length(_ t: SearchTokens, _ i: Int) -> SearchMatch? {
        if t.word(i) == "between", let range = between(t, i + 1) {
            let (lower, upper) = (Swift.min(range.low, range.high), Swift.max(range.low, range.high))
            return SearchMatch(count: 1 + range.used, effect: .length(min: lower, max: upper),
                               label: "\(DurationText.compact(lower))–\(DurationText.compact(upper))")
        }
        for (words, isLower) in Self.overWords.map({ ($0, true) }) + Self.underWords.map({ ($0, false) }) {
            guard words.indices.allSatisfy({ t.word(i + $0) == words[$0] }),
                  let found = duration(t, i + words.count) else { continue }
            let text = DurationText.compact(found.seconds)
            return SearchMatch(count: words.count + found.used,
                               effect: isLower ? .length(min: found.seconds, max: nil) : .length(min: nil, max: found.seconds),
                               label: (isLower ? "Over " : "Under ") + text)
        }
        return nil
    }

    /// "1h and 2h", or "1 and 2 hours", whose unit follows the second number
    /// only: the words after "between", the two lengths and how many words.
    private func between(_ t: SearchTokens, _ i: Int) -> (low: TimeInterval, high: TimeInterval, used: Int)? {
        if let low = duration(t, i), t.word(i + low.used) == "and", let high = duration(t, i + low.used + 1) {
            return (low.seconds, high.seconds, low.used + 1 + high.used)
        }
        guard let first = t.count(i), t.word(i + first.used) == "and", let second = t.count(i + first.used + 1),
              let unit = t.word(i + first.used + 1 + second.used).flatMap(Self.unitSeconds),
              let high = duration(t, i + first.used + 1) else { return nil }
        return (Double(first.value) * unit, high.seconds, first.used + 1 + high.used)
    }

    /// "1h", "1 h", "90 min", "1h 30m", "1.5h", "an hour", "forty minutes",
    /// "half an hour", "an hour and a half", "two and a half hours".
    private func duration(_ t: SearchTokens, _ i: Int) -> (seconds: TimeInterval, used: Int)? {
        guard let first = component(t, i) else { return nil }
        var seconds = first.seconds
        var used = first.used
        if first.isHours, let more = component(t, i + used), !more.isHours {
            seconds += more.seconds
            used += more.used
        }
        return seconds > 0 && seconds <= 3_600_000 ? (seconds, used) : nil
    }

    private func component(_ t: SearchTokens, _ i: Int) -> (seconds: TimeInterval, used: Int, isHours: Bool)? {
        guard let word = t.word(i) else { return nil }
        if word == "half" {
            let used = t.word(i + 1) == "an" ? 2 : 1
            return t.word(i + used) == "hour" ? (1_800, used + 1, false) : nil
        }
        // "1h", "1.5h", ".5h", and "1h30m" in one word.
        if let joined = word.wholeMatch(of: #/(\d*\.?\d+)([a-z]+)(?:(\d+)([a-z]+))?/#), let amount = Double(joined.1),
           let unit = Self.unitSeconds(String(joined.2)) {
            guard let extra = joined.3 else { return (amount * unit, 1, unit == 3_600) }
            guard unit == 3_600, let minutes = Double(extra), joined.4.flatMap({ Self.unitSeconds(String($0)) }) == 60 else { return nil }
            return (amount * unit + minutes * 60, 1, false)
        }
        var amount = 0.0
        var used = 1
        if word.wholeMatch(of: #/\d*\.?\d+/#) != nil, let number = Double(word) {
            amount = number
        } else if let number = t.count(i, article: true) {
            (amount, used) = (Double(number.value), number.used)
        } else {
            return nil
        }
        let halved = hasHalf(t, i + used)
        if halved {
            amount += 0.5
            used += 3
        }
        guard let unitWord = t.word(i + used), let unit = Self.unitSeconds(unitWord) else { return nil }
        used += 1
        // "an hour and a half": the half of an hour, but only when no half came before the unit.
        if unit == 3_600, !halved, hasHalf(t, i + used) {
            amount += 0.5
            used += 3
        }
        return (amount * unit, used, unit == 3_600)
    }

    private func hasHalf(_ t: SearchTokens, _ i: Int) -> Bool {
        t.word(i) == "and" && t.word(i + 1) == "a" && t.word(i + 2) == "half"
    }

    private static func unitSeconds(_ unit: String) -> TimeInterval? {
        switch unit {
        case "h", "hr", "hrs", "hour", "hours": return 3_600
        case "m", "min", "mins", "minute", "minutes": return 60
        default: return nil
        }
    }

    // MARK: Hours

    /// "9am", "9 am" or "at 9am": sessions under way at any time in that hour.
    /// A time with minutes stays a word, which finds the session that began then.
    private func hour(_ t: SearchTokens, _ i: Int) -> SearchMatch? {
        let at = t.word(i) == "at" ? i + 1 : i
        guard let word = t.word(at) else { return nil }
        var (figure, half, used) = (word, "", at + 1 - i)
        if word.hasSuffix("am") || word.hasSuffix("pm") {
            (figure, half) = (String(word.dropLast(2)), String(word.suffix(2)))
        } else if let next = t.word(at + 1), next == "am" || next == "pm" {
            half = next
            used += 1
        }
        guard !half.isEmpty, figure.count <= 2, SearchTokens.isDigits(figure),
              let number = Int(figure), (1...12).contains(number) else { return nil }
        let hour = number % 12 + (half == "pm" ? 12 : 0)
        return SearchMatch(count: used, effect: .hour(hour),
                           label: "\(DateFormats.wholeHour(hour)) – \(DateFormats.wholeHour(hour + 1))")
    }

    // MARK: Names

    /// An app or category written as its name, with the name's own capital.
    private func name(_ t: SearchTokens, _ i: Int, excluding taken: [SearchPhrase.Kind]) -> SearchMatch? {
        guard t.word(i) != nil else { return nil }
        let entry = names.first { entry in
            !taken.contains(entry.effect.kind) && t.items[i].bare.first == entry.initial
                && entry.words.indices.allSatisfy { t.word(i + $0) == entry.words[$0] }
        }
        return entry.map { SearchMatch(count: $0.words.count, effect: $0.effect, label: $0.label) }
    }
}
