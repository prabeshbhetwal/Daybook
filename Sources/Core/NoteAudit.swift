import Foundation

/// Rejects a note that states a figure its facts do not hold.
///
/// Figures are compared by kind and value, not by their digits (`NoteFigure`):
/// a 9:13 start does not let "9h" through, a clock time is not a count, and a
/// duration the facts hold passes whether the note writes it "1h 30m", "90
/// minutes" or "one hour thirty minutes". A number that is no duration, time,
/// date, year, count or percentage is a bare one, and must be a bare number
/// the facts hold: a session name's digits ("Q4 plan v2") are such facts, as
/// long as the note quotes the name.
///
/// It fails closed. An amount worded with no number ("an hour", "half an hour",
/// "a couple of hours", "twice", "Thesis for hours") is a phrase no fact holds,
/// so the note fails; a weekday written beside a date must be the weekday the
/// facts give that date, or the note fails. A right figure beside the wrong
/// session's name, or a comparison turned round, fails too.
enum NoteAudit {
    /// The mentions in the note's story and pattern that no figure in
    /// the facts matches. Each is the readings it has (a time without am or
    /// pm has two).
    static func unmatched(_ note: WrittenNote, facts: NoteFacts) -> [Set<NoteFigure>] {
        let held = NoteFigure.held(in: facts.text)
        return [note.story, note.pattern]
            .flatMap(NoteFigure.read)
            .filter { $0.isDisjoint(with: held) }
    }

    /// Whether every figure in the note's story and pattern is also in the
    /// facts, beside the name the facts give it and the right way round.
    static func passes(_ note: WrittenNote, facts: NoteFacts) -> Bool {
        unmatched(note, facts: facts).isEmpty && !misnames(note, facts: facts) && !reversesComparison(note, facts: facts)
    }

    /// Whether a sentence gives a session another session's time. Only a
    /// duration that touches a name is judged (`NamedFigures`); one the facts
    /// also hold apart from the names, such as the day's total, may stand
    /// beside any.
    static func misnames(_ note: WrittenNote, facts: NoteFacts) -> Bool {
        var held: [String: Set<Double>] = [:]
        var general = Set<Double>()
        for line in facts.lines + facts.observations {
            guard line.hasPrefix(mostTime) else { continue }
            for entry in line.dropFirst(mostTime.count).components(separatedBy: "; ") {
                guard let colon = entry.range(of: ": ", options: .backwards) else { continue }
                held[String(entry[..<colon.lowerBound]).lowercased(), default: []]
                    .formUnion(amounts(in: String(entry[colon.upperBound...])))
            }
        }
        guard held.count > 1 else { return false }
        for line in facts.lines + facts.observations where !line.hasPrefix(mostTime) {
            let values = amounts(in: line)
            // "Longest stretch: 50m in Thesis" is Thesis's; any other line's figure is no session's.
            let named = NamedFigures.places(of: Array(held.keys), in: line.lowercased())
            if named.count == 1 { held[named[0].name, default: []].formUnion(values) } else { general.formUnion(values) }
        }
        return sentences(note).contains { sentence in
            NamedFigures.pairs(of: Array(held.keys), in: sentence).contains { name, time in
                !general.contains(time) && held[name]?.contains(time) != true
                    && held.contains { $0.key != name && $0.value.contains(time) }
            }
        }
    }

    /// Whether the note says "more" where the facts' one comparison says
    /// "less", or the other way: of the same duration, or against what the
    /// facts compare with.
    static func reversesComparison(_ note: WrittenNote, facts: NoteFacts) -> Bool {
        let compared = (facts.lines + facts.observations).filter { $0.contains(" focus than ") }
        guard compared.count == 1, let fact = compared.first,
              let difference = amounts(in: fact).first else { return false }
        let opposite = fact.contains(" more focus than ") ? "less" : "more"
        return sentences(note).contains { sentence in
            let text = sentence.lowercased()
            let against = #"\b"# + opposite + #"\b(?: \w+){0,3} than (?:your |the |a )?(?:typical|usual|(?:week|month|day) before|last (?:week|month))"#
            if text.range(of: against, options: .regularExpression) != nil { return true }
            return durations(in: text).contains { time in
                time.value == difference
                    && time.rest.range(of: #"^ (?:of )?"# + opposite + #"\b"#, options: .regularExpression) != nil
            }
        }
    }

    private static let mostTime = "Most time went to: "

    private static func sentences(_ note: WrittenNote) -> [String] {
        [note.story, note.pattern].flatMap(NamedFigures.sentences)
    }

    /// Every duration the text states, in order, in digits or in words.
    private static func amounts(in text: String) -> [Double] {
        NoteFigure.read(text).compactMap { mention in mention.first { $0.kind == .duration }?.value }
    }

    /// Each duration written with digits, in order, with the text after it.
    private static func durations(in text: String) -> [(value: Double, rest: String)] {
        let unit = #"(?:h|hrs?|hours?|m|mins?|minutes?)\b"#
        let pattern = #"(?i)\b\d+(?:\.\d+)?[ -]?"# + unit + #"(?:(?:,| and)? ?\d+ ?"# + unit + ")?"
        var found: [(value: Double, rest: String)] = []
        var from = text.startIndex
        while let hit = text.range(of: pattern, options: .regularExpression, range: from..<text.endIndex), !hit.isEmpty {
            let value = NoteFigure.held(in: String(text[hit])).first { $0.kind == .duration }?.value
            if let value { found.append((value: value, rest: String(text[hit.upperBound...]))) }
            from = hit.upperBound
        }
        return found
    }
}
