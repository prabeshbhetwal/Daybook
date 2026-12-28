import Foundation

/// How Ask matches the words of a question with a session. History's search box
/// finds letters anywhere, which is right while someone types and looks at the
/// rows; Ask answers with a total alone, so "Art" must not count every
/// session marked "auto-started", nor "Go" every one that used Google Chrome.
/// A word must begin a word, and one of three letters or fewer must be a whole
/// word, or its plural.
enum AskWords {
    /// The question's words, folded. The app is called "Code" in one place and
    /// "Visual Studio Code" or "VS Code" in another, so every way of writing it
    /// is the one word `vscode`.
    static func terms(in query: String) -> [String] {
        SearchWords.words(in: editorNames.reduce(SearchWords.fold(query)) {
            $0.replacingOccurrences(of: $1, with: editor)
        })
    }

    /// A query for History's search that finds at least every session the terms match.
    static func wideQuery(_ terms: [String]) -> String {
        terms.map { $0 == editor ? "code" : $0 }.joined(separator: " ")
    }

    /// What a session is known by, folded: `apps` are app names.
    static func text(_ parts: [String], apps: [String] = []) -> String {
        let text = SearchWords.fold((parts + apps).joined(separator: "\n"))
        let isEditor = editorNames.contains { text.contains($0) } || apps.contains { SearchWords.fold($0) == "code" }
        return isEditor ? text + "\n" + editor : text
    }

    /// `text` must already be folded.
    static func all(_ terms: [String], in text: String) -> Bool {
        terms.allSatisfy { holds($0, in: text) }
    }

    /// Whether the folded text has a word the term begins or is.
    static func holds(_ term: String, in text: String) -> Bool {
        guard let first = term.first, let last = term.last else { return false }
        // Written without spaces between words, so any place may begin one.
        if term.unicodeScalars.contains(where: isUnspaced) { return text.contains(term) }
        var from = text.startIndex
        while from < text.endIndex, let hit = text.range(of: term, range: from..<text.endIndex) {
            let begins = !isWord(first) || hit.lowerBound == text.startIndex
                || !isWord(text[text.index(before: hit.lowerBound)])
            if begins, term.count > 3 || !isWord(last) || endsAWord(text[hit.upperBound...]) { return true }
            from = text.index(after: hit.lowerBound)
        }
        return false
    }

    /// The words for a session the app started, as History's search knows them.
    static let startedByItself: Set<String> = ["auto", "automatic", "auto-started"]

    private static let editor = "vscode"
    private static let editorNames = ["visual studio code", "vs code", "vs-code"]

    private static func endsAWord(_ rest: Substring) -> Bool {
        guard let next = rest.first, isWord(next) else { return true }
        return next == "s" && rest.dropFirst().first.map(isWord) != true
    }

    private static func isWord(_ character: Character) -> Bool { character.isLetter || character.isNumber }

    /// Thai, Lao, Burmese and Khmer, and everything from the Chinese and Japanese scripts up.
    private static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF: return true
        case let value: return value >= 0x2E80
        }
    }
}
