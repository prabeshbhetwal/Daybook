import Foundation

/// One searchable setting or panel in Daybook Settings, indexed with its exact
/// target page, section, panel title, plain subtitle, and rich user synonyms.
struct SettingsSearchEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let panelTitle: String
    let section: SettingsSection
    let keywords: [String]

    var page: SettingsPage { SettingsPage(section: section) }
}

/// Ranked match produced by `SettingsSearchEngine`.
struct SettingsSearchHit: Identifiable, Equatable {
    let entry: SettingsSearchEntry
    let score: Int

    var id: String { entry.id }
}

/// Dynamic, multi-token, synonym-aware, typo-tolerant search engine for Settings.
enum SettingsSearchEngine {

    static func search(_ rawQuery: String,
                       siteSignalAvailable: Bool = currentSiteSignalAvailable) -> [SettingsSearchHit] {
        let tokens = tokenise(rawQuery)
        guard !tokens.isEmpty else { return [] }
        let fullFolded = normalise(rawQuery)
        let entries = catalog(siteSignalAvailable: siteSignalAvailable)

        var hits: [SettingsSearchHit] = []
        for entry in entries {
            if let score = score(entry: entry, fullQuery: fullFolded, tokens: tokens, includeHelpProse: false) {
                hits.append(SettingsSearchHit(entry: entry, score: score))
            }
        }
        // Fall back to searching info-popover prose only when primary metadata has no match,
        // keeping short queries ("goal", "sound", "backup") crisp and focused.
        if hits.isEmpty {
            for entry in entries {
                if let score = score(entry: entry, fullQuery: fullFolded, tokens: tokens, includeHelpProse: true) {
                    hits.append(SettingsSearchHit(entry: entry, score: score))
                }
            }
        }

        let pageOrder = Dictionary(uniqueKeysWithValues: SettingsPage.allCases.enumerated().map { ($1, $0) })
        return hits.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let lo = pageOrder[lhs.entry.page] ?? 99
            let ro = pageOrder[rhs.entry.page] ?? 99
            if lo != ro { return lo < ro }
            return lhs.entry.title.localizedCaseInsensitiveCompare(rhs.entry.title) == .orderedAscending
        }
    }

    static func matchingSections(_ query: String,
                                 siteSignalAvailable: Bool = currentSiteSignalAvailable) -> [SettingsSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return SettingsSection.allCases }
        let hits = search(trimmed, siteSignalAvailable: siteSignalAvailable)
        var seen = Set<SettingsSection>()
        var ordered: [SettingsSection] = []
        for hit in hits where seen.insert(hit.entry.section).inserted {
            ordered.append(hit.entry.section)
        }
        return ordered
    }

    static func matchingPages(_ query: String,
                              siteSignalAvailable: Bool = currentSiteSignalAvailable) -> [SettingsPage] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return SettingsPage.allCases }
        var seen = Set<SettingsPage>()
        var ordered: [SettingsPage] = []
        for hit in search(trimmed, siteSignalAvailable: siteSignalAvailable)
            where seen.insert(hit.entry.page).inserted {
            ordered.append(hit.entry.page)
        }
        return ordered
    }

    static func matchCounts(for hits: [SettingsSearchHit]) -> [SettingsPage: Int] {
        var counts: [SettingsPage: Int] = [:]
        for hit in hits {
            counts[hit.entry.page, default: 0] += 1
        }
        return counts
    }

    // MARK: - Scoring

    private static func score(entry: SettingsSearchEntry,
                              fullQuery: String,
                              tokens: [String],
                              includeHelpProse: Bool) -> Int? {
        let titleFold = normalise(entry.title)
        let subtitleFold = normalise(entry.subtitle)
        let panelFold = normalise(entry.panelTitle)
        let pageFold = normalise(entry.page.title)
        let keywordFolds = entry.keywords.map(normalise)
        let helpFold = includeHelpProse ? helpText(for: entry) : ""

        let titleWords = tokenise(entry.title)
        let keywordWords = entry.keywords.flatMap(tokenise)
        let panelWords = tokenise(entry.panelTitle) + tokenise(entry.page.title)
        let subtitleWords = tokenise(entry.subtitle)

        var total = 0
        if titleFold == fullQuery {
            total += 1_000
        } else if titleFold.hasPrefix(fullQuery) {
            total += 650
        } else if titleFold.contains(fullQuery) {
            total += 450
        } else if keywordFolds.contains(fullQuery) {
            total += 520
        } else if keywordFolds.contains(where: { $0.contains(fullQuery) }) {
            total += 320
        } else if panelFold == fullQuery || pageFold == fullQuery {
            total += 400
        }

        for token in tokens {
            guard let tokenScore = scoreToken(
                token,
                titleFold: titleFold,
                titleWords: titleWords,
                keywordFolds: keywordFolds,
                keywordWords: keywordWords,
                panelFold: panelFold,
                pageFold: pageFold,
                subtitleFold: subtitleFold,
                panelWords: panelWords,
                subtitleWords: subtitleWords,
                helpFold: helpFold) else {
                return nil
            }
            total += tokenScore
        }

        return total
    }

    private static func scoreToken(
        _ token: String,
        titleFold: String,
        titleWords: [String],
        keywordFolds: [String],
        keywordWords: [String],
        panelFold: String,
        pageFold: String,
        subtitleFold: String,
        panelWords: [String],
        subtitleWords: [String],
        helpFold: String
    ) -> Int? {
        if titleWords.contains(token) { return 500 }
        if titleWords.contains(where: { $0.hasPrefix(token) }) { return 360 }
        if titleFold.contains(token) { return 280 }

        if keywordWords.contains(token) || keywordFolds.contains(token) { return 300 }
        if keywordWords.contains(where: { $0.hasPrefix(token) }) || keywordFolds.contains(where: { $0.contains(token) }) {
            return 220
        }

        if panelFold.contains(token) || pageFold.contains(token) { return 180 }
        if subtitleFold.contains(token) { return 150 }
        if !helpFold.isEmpty, helpFold.contains(token) { return 100 }

        if token.count >= 4 {
            let tiers: [([String], Int)] = [
                (titleWords, 120),
                (panelWords, 105),
                (keywordWords, 95),
                (subtitleWords, 70),
            ]
            for (candidates, tierScore) in tiers {
                for candidate in candidates where abs(candidate.count - token.count) <= 1 && candidate.count >= 4 {
                    if damerauDistanceAtMostOne(token, candidate) {
                        return tierScore
                    }
                }
            }
        }
        return nil
    }

    private static func helpText(for entry: SettingsSearchEntry) -> String {
        guard let helpEntries = SettingsHelpText.groups[entry.panelTitle] else { return "" }
        if let exact = helpEntries.first(where: { $0.name.caseInsensitiveCompare(entry.title) == .orderedSame }) {
            return normalise(exact.text)
        }
        return normalise(helpEntries.map(\.text).joined(separator: " "))
    }

    static func normalise(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "–", with: " ")
            .replacingOccurrences(of: "—", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func tokenise(_ text: String) -> [String] {
        normalise(text)
            .split { ch in !(ch.isLetter || ch.isNumber || ch == "⌘" || ch == "⌥") }
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    /// Fast exact check for Damerau-Levenshtein edit distance <= 1 (one insertion,
    /// deletion, substitution, or adjacent transposition).
    static func damerauDistanceAtMostOne(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let lhs = Array(a)
        let rhs = Array(b)
        let n = lhs.count
        let m = rhs.count
        if abs(n - m) > 1 { return false }

        if n == m {
            var diffs: [Int] = []
            for i in 0..<n where lhs[i] != rhs[i] {
                diffs.append(i)
                if diffs.count > 2 { return false }
            }
            if diffs.count == 1 { return true }
            if diffs.count == 2 {
                let i = diffs[0], j = diffs[1]
                return j == i + 1 && lhs[i] == rhs[j] && lhs[j] == rhs[i]
            }
            return false
        }

        let (shorter, longer) = n < m ? (lhs, rhs) : (rhs, lhs)
        var i = 0
        var j = 0
        var skipped = false
        while i < shorter.count && j < longer.count {
            if shorter[i] == longer[j] {
                i += 1
                j += 1
            } else if skipped {
                return false
            } else {
                skipped = true
                j += 1
            }
        }
        return true
    }
}
