import Foundation

/// What the on-device model chose for a session with no name.
enum NameChoice: Equatable {
    /// One of the offered earlier names, numbered from 1.
    case earlier(Int)
    /// A name the model worded itself.
    case fresh(String)
    case none
}

/// Checks the model's choice before anything is shown: an earlier name comes
/// back as the exact text offered, a fresh one only when it looks like a name
/// a person would type.
enum NameAudit {
    static let maxWords = 4, maxCharacters = 30

    private static let placeholders: Set<String> = [
        "none", "new", "null", "n/a", "untitled", "untitled session", "no title", "no name", "unknown"
    ]

    /// The words joined by single spaces: the form a name is checked, matched
    /// and returned in, so a stray newline or double space changes nothing.
    private static func tidy(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// 1 to `maxWords` words, at most `maxCharacters` characters, no digits or
    /// quote marks, and neither a category's name nor exactly an app's name.
    static func accepts(_ name: String, appNames: [String]) -> Bool {
        let text = tidy(name)
        let words = text.split(separator: " ").count
        guard (1...maxWords).contains(words), text.count <= maxCharacters,
              text.first?.isLetter == true,
              text.allSatisfy({ $0.isLetter || " -–&+#/".contains($0) }),
              LabelAudit.formatCharactersAreJoins(text) else { return false }
        let visible = LabelAudit.visible(text)
        let key = SearchWords.fold(visible)
        return !placeholders.contains(key) && SessionNaming.category(named: text) == nil
            && (visible == text || SessionNaming.category(named: visible) == nil)
            && !appNames.contains { SearchWords.fold(LabelAudit.visible(tidy($0))) == key }
    }

    /// The name to offer, or nil. A fresh name that equals an earlier one,
    /// ignoring case, accents and spacing, takes the earlier spelling; any
    /// other starts with a capital, as a break's name does, so the name shown
    /// is the name saved. A first word that already has a capital inside it
    /// (iOS, macOS, eBay) is a brand's spelling and is left alone.
    static func resolve(_ choice: NameChoice, candidates: [NameCandidate], earlierNames: @autoclosure () -> [String],
                        appNames: [String]) -> String? {
        switch choice {
        case .earlier(let number):
            guard number > 0, number <= candidates.count else { return nil }
            return candidates[number - 1].name
        case .fresh(let name):
            guard accepts(name, appNames: appNames) else { return nil }
            let text = tidy(name)
            let key = SearchWords.fold(LabelAudit.visible(text))
            if let earlier = earlierNames().first(where: { SearchWords.fold(LabelAudit.visible(tidy($0))) == key }) {
                return tidy(earlier)
            }
            let brand = text.prefix { $0 != " " }.dropFirst().contains(where: \.isUppercase)
            return brand ? text : text.prefix(1).uppercased() + text.dropFirst()
        case .none:
            return nil
        }
    }
}
