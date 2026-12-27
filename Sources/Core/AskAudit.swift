import Foundation

/// What one answer's lookups returned, and whether the answer says only that.
///
/// The on-device model is asked to copy figures and does not always: it gave a
/// four-hour session as "2h", and answered a repeated question from memory. So
/// every duration, time, date, count and percentage in an answer must be one a
/// lookup of that same answer returned, compared by what it means and not by
/// its digits (`NoteFigure`), or the lookups' own wording is shown instead. The
/// question and today's date lend the answer dates and nothing more: a figure
/// the reader typed is not a fact. A time beside a name or a period must also be
/// one the lookups give to it, when they give that time to another.
struct AskEvidence {
    private(set) var texts: [String] = []
    /// What the lookups hold, and what the question and today's date may lend.
    private var figures: Set<NoteFigure>
    private var words: Set<String>
    /// The times the lookups give each session, app and category, and each period, by how an answer may write it.
    private var names: [String: Set<Double>] = [:]
    private var periods: [String: Set<Double>] = [:]

    /// `today` as the model is told it: `Wednesday 15 November 2023`.
    init(question: String = "", today: String = "") {
        let lent = question + ". " + today
        figures = NoteFigure.held(in: Self.dayFirst(lent)).filter { $0.kind == .date || $0.kind == .year }
        // "Q4" is a name the reader used; "5h" is an amount, which is not lent.
        for token in question.split(whereSeparator: \.isWhitespace)
        where token.contains(where: \.isLetter) && token.contains(where: \.isNumber) {
            figures.formUnion(NoteFigure.held(in: String(token)).filter { $0.kind == .bare })
        }
        words = Self.words(in: lent)
    }

    var isEmpty: Bool { texts.isEmpty }

    /// The lookups' own wording, each said once: what is shown for an answer that strays from it.
    var wording: String {
        var said: [String] = []
        for text in texts where !said.contains(text) { said.append(text) }
        return said.joined(separator: "\n")
    }

    mutating func add(_ text: String, named: [AskNamedTime] = []) {
        guard !text.isEmpty else { return }
        texts.append(text)
        figures.formUnion(NoteFigure.held(in: Self.dayFirst(text)))
        words.formUnion(Self.words(in: text))
        for entry in named {
            // As the text shows them, in whole minutes.
            let shown = entry.seconds.compactMap { NoteFigure.duration(DurationText.compact($0)) }
            for spelling in entry.spellings where spelling.count > 1 {
                if entry.isPeriod {
                    periods[spelling, default: []].formUnion(shown)
                } else {
                    names[spelling, default: []].formUnion(shown)
                }
            }
        }
        // The sessions of a whole list may be counted, as its lines are.
        let lines = text.split(separator: "\n").filter { $0.contains(" \u{00B7} ") }.count
        if lines > 0, !text.contains("Newest ") {
            figures.insert(NoteFigure(kind: .count, value: Double(lines), noun: "session"))
        }
    }

    /// What the answer states that nothing it looked up holds, as it would read in a report.
    func unheld(in answer: String) -> [String] {
        let mentions = NoteFigure.read(Self.dayFirst(answer))
        let namesAClock = mentions.contains { $0.contains { $0.kind == .clock } }
        let strays = mentions.filter { mention in
            guard mention.isDisjoint(with: figures) else { return false }
            if mention.contains(where: { $0.kind == .phrase }) { return mention.contains(where: Self.statesAnAmount) }
            // The first hour of "9–11 am" stands without its am.
            if namesAClock, mention.contains(where: isClockHour) { return false }
            return true
        }
        let days = Self.words(in: answer).filter { word in
            Self.weekdays.contains(word) && !words.contains { $0.count >= 3 && word.hasPrefix($0) }
        }
        return strays.map { $0.map(\.description).sorted().joined(separator: " or ") } + days.sorted()
            + misplaced(in: answer)
    }

    /// The names and periods the answer gives another's time. A sentence that
    /// names a session or an app is about its time, not the whole period's.
    private func misplaced(in answer: String) -> [String] {
        guard !names.isEmpty || !periods.isEmpty else { return [] }
        func strays(_ held: [String: Set<Double>], in sentence: String) -> [String] {
            NamedFigures.pairs(of: Array(held.keys), in: sentence).filter { pair in
                held[pair.name]?.contains(pair.seconds) != true && held.values.contains { $0.contains(pair.seconds) }
            }.map { "\($0.name) beside another's time" }
        }
        return NamedFigures.sentences(answer).flatMap { sentence -> [String] in
            guard NamedFigures.places(of: Array(names.keys), in: sentence.lowercased()).isEmpty else {
                return strays(names, in: sentence)
            }
            return strays(periods, in: Self.dayFirst(sentence))
        }
    }

    private func isClockHour(_ figure: NoteFigure) -> Bool {
        guard figure.kind == .bare, (1...12).contains(figure.value) else { return false }
        let hour = figure.value.truncatingRemainder(dividingBy: 12) * 60
        return [hour, hour + 720].contains { figures.contains(NoteFigure(kind: .clock, value: $0)) }
    }

    /// "Your best hours" states no amount; "an hour", "half an hour" and "twice" do.
    private static func statesAnAmount(_ figure: NoteFigure) -> Bool {
        let amounts: Set<Substring> = ["a", "an", "half", "quarter", "couple", "few", "several", "many", "twice", "thrice"]
        return figure.noun.split(separator: " ").contains(where: amounts.contains)
    }

    private static let weekdays: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]

    /// Lower-cased words, a plural weekday as its singular.
    private static func words(in text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter }.map { word -> String in
            let one = String(word.dropLast())
            return word.hasSuffix("s") && weekdays.contains(one) ? one : String(word)
        })
    }

    /// "November 14" as "14 November", the order `NoteFigure` reads a date in.
    private static func dayFirst(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"\b(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|June?|July?|Aug(?:ust)?|Sept?(?:ember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?) (\d{1,2})(?:st|nd|rd|th)?(?![\d:.a-z%]| ?(?:am|pm|h|m|min|hours?|minutes?|sessions?|days?|weeks?|months?)\b)"#,
            with: "$2 $1", options: [.regularExpression, .caseInsensitive])
    }

    /// An earlier answer as a new session is told it: its amounts, times and
    /// counts left out, since they may have changed, and its names and dates kept.
    static func withoutFigures(_ answer: String) -> String {
        let unit = #"(?:h|hrs?|hours?|m|mins?|minutes?|s|secs?|seconds?)"#
        let patterns = [#"\b\d+(?:\.\d+)?\s?"# + unit + #"\b(?:(?:,| and)?\s?\d+(?:\.\d+)?\s?"# + unit + #"\b)*"#,
                        #"\b\d{1,2}:\d{2}(?:\s?[ap]m\b)?"#, #"\b\d{1,2}\s?[ap]m\b"#,
                        #"\b\d+(?:\.\d+)?\s?(?:%|percent\b)"#, #"\b\d+(?= (?:sessions?|stretch(?:es)?|breaks?)\b)"#]
        return patterns.reduce(answer) {
            $0.replacingOccurrences(of: $1, with: "…", options: [.regularExpression, .caseInsensitive])
        }
    }
}
