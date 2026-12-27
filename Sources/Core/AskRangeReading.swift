import Foundation

/// The days of a period that is no calendar day, month or year of its own,
/// such as the last 7 days or the week before last: its first and last day,
/// and the words a sentence calls it by.
struct AskSpan: Equatable, Sendable {
    struct Day: Equatable, Sendable {
        let year: Int
        let month: Int
        let day: Int
    }

    let first: Day
    let last: Day
    /// `last 7 days`, `this weekend`, `the week before last`.
    let name: String
    /// Counted back from today, so today is its last day and it is never “so far”.
    var rolling = false
}

extension AskRange {
    /// Whether the range is counted back from today rather than a calendar period.
    var isRolling: Bool {
        if case let .span(span) = self { return span.rolling }
        return self == .last30Days
    }

    /// A period as a question says it. `resolving` reads names, ISO dates,
    /// weekdays and months; everything else is read here and by the phrases
    /// History's search box knows, so the dates of "last tuesday", "last 7
    /// days" and "the week before last" are worked out in code and never by the
    /// model. Nil when any word is left unread: a period half understood would
    /// answer another question.
    static func asked(_ raw: String, now: Date, calendar: Calendar) -> AskRange? {
        if let range = resolving(raw, now: now, calendar: calendar) { return range }
        let words = periodWords(raw)
        guard !words.isEmpty else { return nil }
        let text = words.joined(separator: " ")
        if let range = resolving(text, now: now, calendar: calendar) { return range }
        let grammar = SearchGrammar(now: now, calendar: calendar, apps: [:], categories: [],
                                    dayFirst: DateFormats.dayComesFirst())
        if let range = coming(words, now: now, calendar: calendar, grammar: grammar) { return range }

        let tokens = SearchTokens(text)
        if words[0] == "last", let number = tokens.count(1), words.count == 2 + number.used {
            let unit = words[words.count - 1]
            let component: Calendar.Component? = unit.hasPrefix("month") ? .month : unit.hasPrefix("year") ? .year : nil
            if let component {
                let today = calendar.startOfDay(for: now)
                guard let back = calendar.date(byAdding: component, value: -number.value, to: today),
                      let start = calendar.date(byAdding: .day, value: 1, to: back),
                      let end = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
                return covering(DateInterval(start: calendar.startOfDay(for: start), end: calendar.startOfDay(for: end)),
                                name: text, rolling: true, now: now, calendar: calendar)
            }
        }

        let parsed = SearchQuery.parse(text, now: now, calendar: calendar, apps: [:], categories: [],
                                       dayFirst: DateFormats.dayComesFirst())
        // Two periods with a gap between them, such as October and December, are no one range.
        guard let interval = parsed.span, parsed.pieces == nil, parsed.leftover.isEmpty, parsed.weekdays == nil,
              parsed.phrases.allSatisfy({ $0.kind == .period }) else { return nil }
        if text == "last fortnight" {
            return covering(interval, name: "last 14 days", rolling: true, now: now, calendar: calendar)
        }
        let name = text.hasSuffix(" before last") ? "the " + text : text
        return covering(interval, name: name, rolling: words[0] == "last" && tokens.count(1) != nil,
                        now: now, calendar: calendar)
    }

    /// Whether the text is written as a date, so one that cannot be read is a
    /// date the calendar lacks, such as 31 February.
    static func isWrittenAsDate(_ raw: String) -> Bool {
        let text = raw.lowercased()
        if text.firstMatch(of: #/\d{4}-\d{1,2}|\d{1,2}/\d{1,2}/\d{2,4}/#) != nil { return true }
        let words = periodWords(text)
        let numbered = words.contains { $0.wholeMatch(of: #/\d{1,2}(?:st|nd|rd|th)?/#) != nil }
        return numbered && words.contains { word in
            word.count >= 3 && monthNames.contains { $0.hasPrefix(word) }
        }
    }

    /// The words that carry the period, in the one form the readers know:
    /// "over the past 7 days" and "the previous seven days" are "last 7 days".
    private static func periodWords(_ raw: String) -> [String] {
        let fillers: Set<String> = ["in", "on", "during", "over", "for", "of", "the", "whole", "so", "far", "just"]
        var words = raw.lowercased().replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: \.isWhitespace).map { SearchToken.trimmed(String($0)) }
            .filter { !$0.isEmpty && !fillers.contains($0) }
        if let couple = words.firstIndex(of: "couple") {
            words[couple] = "2"
            if couple > 0, words[couple - 1] == "a" { words.remove(at: couple - 1) }
        }
        if words.count > 2, words[0] == "this", words[1] == "past" { words.removeFirst() }
        guard words.count > 1, ["past", "previous"].contains(words[0]) else { return words }
        if words.count == 2, words[0] == "past" {
            switch words[1] {
            case "week": return ["last", "7", "days"]
            case "month": return ["last", "30", "days"]
            case "year": return ["last", "12", "months"]
            default: break
            }
        }
        words[0] = "last"
        return words
    }

    /// Periods that may not be over, or have not begun: this weekend,
    /// tomorrow, next week, next Friday. A lookup says of one that begins after
    /// today that it is still to come.
    private static func coming(_ words: [String], now: Date, calendar: Calendar, grammar: SearchGrammar) -> AskRange? {
        let text = words.joined(separator: " ")
        func made(_ interval: DateInterval?) -> AskRange? {
            interval.flatMap { covering($0, name: text, now: now, calendar: calendar) }
        }
        switch text {
        case "weekend", "this weekend":
            return grammar.weekend(weeksAgo: 0).flatMap {
                covering($0, name: "this weekend", now: now, calendar: calendar)
            }
        case "day before yesterday": return made(grammar.shifted(.day, by: -2))
        case "tomorrow": return made(grammar.shifted(.day, by: 1))
        case "next week": return made(grammar.shifted(.weekOfYear, by: 1))
        case "next month": return made(grammar.shifted(.month, by: 1))
        case "next year": return made(grammar.shifted(.year, by: 1))
        default: break
        }
        guard words.count == 2, words[0] == "next", words[1].count >= 3,
              let index = SearchGrammar.weekdayNames.firstIndex(where: { $0.hasPrefix(words[1]) }) else { return nil }
        let ahead = (index + 1 - calendar.component(.weekday, from: now) + 7) % 7
        return made(grammar.shifted(.day, by: ahead == 0 ? 7 : ahead))
    }

    /// The range that is exactly these days: a week, day, month or year keeps
    /// its own case, so it is worded and opened as one.
    private static func covering(_ interval: DateInterval, name: String, rolling: Bool = false,
                                 now: Date, calendar: Calendar) -> AskRange? {
        let lastMoment = interval.end.addingTimeInterval(-1)
        let from = calendar.dateComponents([.year, .month, .day], from: interval.start)
        let to = calendar.dateComponents([.year, .month, .day], from: lastMoment)
        guard let y1 = from.year, let m1 = from.month, let d1 = from.day,
              let y2 = to.year, let m2 = to.month, let d2 = to.day else { return nil }
        if (y1, m1, d1) == (y2, m2, d2) { return .day(year: y1, month: m1, day: d1) }
        if !rolling {
            if calendar.dateInterval(of: .month, for: interval.start) == interval { return .month(year: y1, month: m1) }
            if calendar.dateInterval(of: .year, for: interval.start) == interval { return .year(y1) }
            for week in [AskRange.thisWeek, .lastWeek]
            where week.interval(now: now, firstDay: now, calendar: calendar) == interval { return week }
        }
        return .span(AskSpan(first: AskSpan.Day(year: y1, month: m1, day: d1),
                             last: AskSpan.Day(year: y2, month: m2, day: d2), name: name, rolling: rolling))
    }
}
