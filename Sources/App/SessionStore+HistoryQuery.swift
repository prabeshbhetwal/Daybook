import Foundation

/// What History's search field holds, and the filter read out of it. The text
/// is the one source: `SearchQuery` reads its periods, weekdays, lengths and
/// names, and the filter is built from that on every change, so a chip, a
/// menu and the field cannot disagree.
extension SessionStore {
    func setHistoryQuery(_ text: String) {
        // The field can send its existing text back as it gives up keyboard focus.
        // A replay still refolds menu filters without publishing an unchanged string.
        let textChanged = historySearchText != text
        #if DAYBOOK_VERIFICATION
        if !textChanged { HistoryPerformance.count("search.text.replay") }
        #endif
        if textChanged { historySearchText = text }
        foldHistorySearch()
    }

    /// The app menu's pick. A name typed for an app goes from the text, so the
    /// field and the menu never name two apps.
    func setHistoryApp(_ bundleID: String?) {
        historyMenuApp = bundleID
        removeTypedPhrases(of: .app)
    }

    func setHistoryWorkType(_ workType: WorkType?) {
        historyMenuWorkType = workType
        removeTypedPhrases(of: .category)
    }

    /// Takes a chip's words out of the field. A chip from text that has since
    /// changed names a range that is not there, and changes nothing.
    func removeHistoryPhrase(_ phrase: SearchPhrase) {
        guard historyParsedSearch.phrases.contains(phrase) else { return }
        historySearchText = Self.removing(phrase.range, from: historySearchText)
        foldHistorySearch()
    }

    func clearHistoryFilters() {
        historyMenuApp = nil
        historyMenuWorkType = nil
        setHistoryQuery("")
    }

    /// Reads the typed text again with the day, zone and app names as they are
    /// now. A typed "today" or "yesterday", a zone change, an app name typed
    /// before the names loaded and a session since given the typed name all mean
    /// something else than when they were read. Nothing is published when the
    /// reading is unchanged. Not for the ticker: History's own hooks (opening,
    /// midnight, a zone change, names loading, a change to the record).
    func refoldHistorySearch() {
        guard !historySearchText.isEmpty else { return }
        foldHistorySearch()
    }

    /// `text` read as the search field is: the one reading, shared with the
    /// rescue, which checks its rebuilt text against it before committing.
    func parsedHistoryQuery(_ text: String) -> ParsedSearch {
        SearchQuery.parse(text, now: now(), calendar: periodCalendar, apps: historyAppNames,
                          categories: WorkType.allCases, dayFirst: DateFormats.dayComesFirst())
    }

    /// Reads the text and sets the filter: the unread words search; the typed
    /// app or category stands for the menu's while it is typed.
    private func foldHistorySearch() {
        var parsed = parsedHistoryQuery(historySearchText)
        if !parsed.phrases.isEmpty, isSessionName(historySearchText, parsed) {
            let words = historySearchText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            parsed = ParsedSearch(leftover: words, phrases: [], isName: true)
        }
        let filter = historyFilter(for: parsed)
        if historyParsedSearch != parsed { historyParsedSearch = parsed }
        if historyFilter != filter { historyFilter = filter }
    }

    private func historyFilter(for parsed: ParsedSearch) -> HistoryFilter {
        var filter = HistoryFilter()
        filter.query = parsed.leftover
        filter.span = parsed.span
        filter.pieces = parsed.pieces
        filter.noOverlap = parsed.noOverlap
        filter.weekdays = parsed.weekdays
        filter.minLength = parsed.minLength
        filter.maxLength = parsed.maxLength
        filter.hours = parsed.hours
        filter.appBundleID = parsed.appBundleID ?? historyMenuApp
        filter.workType = parsed.workType ?? historyMenuWorkType
        return filter
    }

    /// Whether the text, phrases and all, is what a session is called: its
    /// whole name ("October"), part of one with other words in it ("October
    /// invoices"), or the words of one when the phrases leave nothing to show.
    /// An app or a category typed on its own stays one: its name is the
    /// commonest thing to look for it by. A month or a weekday that is also a
    /// session's whole name loses nothing as words: every date's text holds them.
    private func isSessionName(_ text: String, _ parsed: ParsedSearch) -> Bool {
        let typed = SearchWords.fold(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        let isNameOfOne = parsed.leftover.isEmpty && parsed.phrases.count == 1
        if isNameOfOne, [.app, .category].contains(parsed.phrases[0].kind) { return false }
        let names = foldedSessionNames()
        if names.contains(where: { $0 == typed || (!parsed.leftover.isEmpty && $0.contains(typed)) }) { return true }
        let words = SearchWords.words(in: text)
        guard names.contains(where: { SearchWords.all(words, in: $0) }) else { return false }
        return historySearchHits(matching: historyFilter(for: parsed), limit: 1).isEmpty
    }

    /// Every name in the record once, folded, held until the record changes.
    private func foldedSessionNames() -> Set<String> {
        let revision = evidenceRevision.sessions
        if let held = historySearchNames, held.revision == revision { return held.names }
        var names = Set<String>()
        for name in Set(engine.archive.records.map(\.name)) where !name.isEmpty {
            names.insert(SearchWords.fold(name.split(whereSeparator: \.isWhitespace).joined(separator: " ")))
        }
        historySearchNames = (revision, names)
        return names
    }

    /// Whether the session running now would be listed were it saved: a search
    /// reads saved sessions, so History says when the running one is waiting.
    /// An app's use is counted once the session ends, so with one picked it does not say.
    var runningSessionMatchesSearch: Bool {
        let filter = historyFilter
        guard engine.state != .idle, engine.activeWorkType != .breakTime, filter.isActive, !filter.noOverlap,
              filter.appBundleID == nil, filter.workType == nil || filter.workType == engine.activeWorkType,
              filter.holds(day: periodCalendar.startOfDay(for: now()), in: periodCalendar),
              askRunningMatches(filter.query) else { return false }
        if filter.minLength != nil || filter.maxLength != nil {
            let worked = runningThread()?.worked ?? 0
            guard worked >= filter.minLength ?? 0, worked <= filter.maxLength ?? .infinity else { return false }
        }
        guard let hours = filter.hours else { return true }
        let span = DateInterval(start: engine.sessionStartDate, end: max(engine.sessionStartDate, now()))
        let active = HistorySearchEntry.active(span, paused: engine.runningPausedSpans)
        return Self.isUnderWay(active, in: hours, calendar: periodCalendar)
    }

    /// Removes every typed name of a kind. The parser reads only the first, so
    /// the next one, once uncovered, goes too: otherwise it would stand in for
    /// the pick just made.
    private func removeTypedPhrases(of kind: SearchPhrase.Kind) {
        foldHistorySearch()
        while let phrase = historyParsedSearch.phrases.first(where: { $0.kind == kind }) {
            removeHistoryPhrase(phrase)
        }
    }

    /// `text` without `range` and one of the spaces beside it, so the words
    /// around it stay singly spaced.
    private static func removing(_ range: Range<String.Index>, from text: String) -> String {
        var lower = range.lowerBound, upper = range.upperBound
        if upper < text.endIndex, text[upper].isWhitespace {
            upper = text.index(after: upper)
        } else if lower > text.startIndex, text[text.index(before: lower)].isWhitespace {
            lower = text.index(before: lower)
        }
        return String(text[..<lower]) + String(text[upper...])
    }
}
