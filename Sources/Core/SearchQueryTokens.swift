import Foundation

/// One whitespace-separated word of a search, and where it sits in the text.
struct SearchToken {
    let range: Range<String.Index>
    /// As typed, which is what a word that stays a word is kept as.
    let text: String
    /// Without the punctuation around it, in the case typed: a name's first
    /// letter is compared by case.
    let bare: String
    /// `bare`, lowercased: what the phrase matchers read.
    let word: String
    let commaAfter: Bool
    /// Inside double quotes: never part of a phrase.
    let literal: Bool

    /// The word without the punctuation around it; a "." that starts a number
    /// stays, so ".5h" is half an hour and not five.
    static func trimmed(_ text: String) -> String {
        let marks = Set(",;:.!?()")
        var body = Substring(text)
        while let first = body.first, marks.contains(first),
              !(first == "." && body.dropFirst().first?.isNumber == true) {
            body.removeFirst()
        }
        while let last = body.last, marks.contains(last) { body.removeLast() }
        return String(body)
    }
}

/// A search split into words, quoted ones marked.
struct SearchTokens {
    private static let quotes: Set<Character> = ["\"", "\u{201C}", "\u{201D}"]

    let items: [SearchToken]

    /// Whether `piece` opens or closes a quoted run, ignoring surrounding punctuation
    /// (such as `"Mondays",` or `"last week".`) so following tokens are never trapped
    /// inside an unclosed quote. Shared with `SearchRescue`.
    static func quoteStep(piece: Substring, inQuote: Bool) -> (opens: Bool, closes: Bool) {
        let bare = SearchToken.trimmed(String(piece))
        let opens = !inQuote && bare.first.map(quotes.contains) == true
        let literal = inQuote || opens
        let closes = literal && bare.last.map(quotes.contains) == true && (inQuote || bare.count > 1)
        return (opens, closes)
    }

    init(_ text: String) {
        var inQuote = false
        items = text.split(whereSeparator: \.isWhitespace).map { piece in
            let bare = SearchToken.trimmed(String(piece))
            let opens = !inQuote && bare.first.map(Self.quotes.contains) == true
            let literal = inQuote || opens
            if literal {
                // A quote closes on a word ending in one (ignoring trailing punctuation); a lone quote mark opens.
                inQuote = !(bare.last.map(Self.quotes.contains) == true && (inQuote || bare.count > 1))
            }
            return SearchToken(range: piece.startIndex..<piece.endIndex, text: String(piece), bare: bare,
                               word: bare.lowercased(), commaAfter: piece.hasSuffix(","), literal: literal)
        }
    }

    /// The lowercased word at `i`; nil past the end or inside quotes.
    func word(_ i: Int) -> String? {
        items.indices.contains(i) && !items[i].literal ? items[i].word : nil
    }

    /// The words from `i`, `count` of them, as one space-separated string.
    func phrase(_ i: Int, _ count: Int) -> String {
        (i..<i + count).compactMap(word).joined(separator: " ")
    }

    /// A whole number from `i` of 1 to 1000: digits, number words ("twenty
    /// one", "forty-six") and, when `article` is set, "a" or "an".
    func count(_ i: Int, article: Bool = false) -> (value: Int, used: Int)? {
        guard let first = word(i) else { return nil }
        if Self.isDigits(first) { return Int(first).flatMap { (1...1_000).contains($0) ? ($0, 1) : nil } }
        if article, first == "a" || first == "an" { return (1, 1) }
        var reader = NoteNumberWords()
        var used = 0
        while let piece = word(i + used) {
            // The caller checks what follows the number, so a lone "one" is a number here.
            var trial = reader
            let parts = piece.split(separator: "-", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.allSatisfy({ trial.add(String($0), next: "hours") }) else { break }
            reader = trial
            used += 1
        }
        guard let value = reader.finish(), (1...1_000).contains(value) else { return nil }
        return (value, used)
    }

    static func isDigits(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { ("0"..."9").contains($0) }
    }
}
