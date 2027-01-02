import Foundation

/// One version's notes, as written in CHANGELOG.md: the same words the
/// update window and the release page show.
struct ReleaseNote: Identifiable, Equatable {
    struct Section: Equatable {
        /// Empty for items that come before the first heading.
        let title: String
        let items: [String]
    }

    let version: String
    let date: Date?
    let sections: [Section]
    var id: String { version }

    /// Every released version with notes, in the file's order, newest first.
    static func parse(_ changelog: String) -> [ReleaseNote] {
        var notes: [ReleaseNote] = []
        var version: String?
        var date: Date?
        var sections: [Section] = []
        var title = ""
        var items: [String] = []

        func closeSection() {
            if !items.isEmpty { sections.append(Section(title: title, items: items)) }
            title = ""
            items = []
        }
        func closeVersion() {
            closeSection()
            if let version, version.first?.isNumber == true, !sections.isEmpty {
                notes.append(ReleaseNote(version: version, date: date, sections: sections))
            }
            sections = []
        }

        for raw in changelog.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## [") {
                closeVersion()
                let parts = line.dropFirst(4).split(separator: "]", maxSplits: 1, omittingEmptySubsequences: false)
                version = parts.first.map(String.init)
                date = parts.count > 1 ? day(in: String(parts[1])) : nil
            } else if version == nil || line.isEmpty {
                continue
            } else if line.hasPrefix("### ") {
                closeSection()
                title = String(line.dropFirst(4))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                items.append(String(line.dropFirst(2)))
            } else if let last = items.popLast() {
                // A wrapped item carries on over the line break.
                items.append(last + " " + line)
            } else {
                items.append(line)
            }
        }
        closeVersion()
        return notes
    }

    /// " - 2027-01-02" as that day here, so it reads as the same date in every zone.
    private static func day(in text: String) -> Date? {
        let parts = text.trimmingCharacters(in: CharacterSet(charactersIn: " -")).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}

/// What's New: the version running now, with the ones before it underneath.
struct WhatsNew: Equatable {
    let current: ReleaseNote
    let earlier: [ReleaseNote]

    /// Nil when the notes say nothing about this version, as in a local build
    /// ahead of its notes.
    init?(version: String, notes: [ReleaseNote]) {
        guard let index = notes.firstIndex(where: { $0.version == version }) else { return nil }
        current = notes[index]
        earlier = Array(notes[(index + 1)...])
    }

    /// Whether an update has arrived since What's New was last read. With
    /// nothing remembered, a Mac already using Daybook has just met its first
    /// version that remembers; a new one has nothing to compare with.
    static func isDue(version: String, lastRead: String?, isExistingInstall: Bool) -> Bool {
        guard !version.isEmpty else { return false }
        guard let lastRead else { return isExistingInstall }
        return version.compare(lastRead, options: .numeric) == .orderedDescending
    }
}
