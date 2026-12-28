import Foundation

/// The last review's findings on name suggestions, kept apart from the other
/// name suites so their numbers hold: what Name it hands back for Undo, a tie
/// that a later name breaks, an offer the store refused, and an answer kept
/// after the earlier names were ranked again, a key that reads the same on
/// every call, and an undone name a rename elsewhere does not bring back.
enum NameFinalFixChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Name it hands back the rename's correction; Undo with it restores the name and the session is not offered again", nameItUndo),
        ("A session whose earlier names tied is offered once another name breaks the tie", tieBreaks),
        ("A Name it the store refuses leaves the session on offer", refusedStaysOffered),
        ("A cached name is dropped when renames tie or overturn the earlier names' ranking", rankingChanges),
        ("The facts' key reads the same on every call, whatever order the apps are summed in", stableKey),
        ("A name undone after Name it is not offered again when a rename elsewhere moves the ranking", undoSurvivesRanking),
    ]

    private typealias Checks = NameSuggestionStoreChecks
    private typealias Support = NameSuggesterChecks

    private static func nameItUndo() -> [String] {
        Support.pair { f, a, b, problems in
            let s = Support.make(f, Support.Calls())
            Support.run(s)
            guard s.current?.session.threadID == a else { return problems.append("today's session was not offered first") }
            let done = s.accept()
            Support.settle(s)
            expect(done?.name == "Daybook" && done?.correctionID == f.store.lastCorrection?.id,
                   "Name it returned \(String(describing: done)), not the name and the rename's correction", &problems)
            guard let done else { return }
            expect(Checks.target(f, a) == nil, "Name it did not name the session", &problems)
            expect(f.store.undoCorrection(expectedID: done.correctionID), "Undo with the returned correction failed", &problems)
            expect(Checks.target(f, a) != nil, "Undo did not put the empty name back", &problems)
            Support.run(s)
            expect(s.current?.session.threadID == b, "after Undo, offered \(String(describing: s.current)), not yesterday's", &problems)
            // Yesterday's session has no card on today's Story: its answer must come back too.
            let yesterday = s.accept()
            expect(yesterday?.correctionID == f.store.lastCorrection?.id && yesterday?.correctionID != done.correctionID,
                   "Name it on yesterday's session returned \(String(describing: yesterday))", &problems)
            // Switching off with nothing on offer must still tell the notice, which then drops its confirmation.
            let before = s.stops
            s.cancelAll()
            expect(s.stops != before, "stopping the suggester did not change `stops`", &problems)
        }
    }

    /// Today 7:00–7:30 (B) in Xcode and Terminal: "Daybook" used Xcode only and
    /// "Thesis" Terminal only, so they tie. Yesterday's C used Terminal, which
    /// only Thesis shares. Naming C "Daybook" gives Daybook Terminal time too.
    private static func tieBreaks() -> [String] {
        let (b, c) = (UUID(), UUID())
        return Checks.withFixture(records: { days in [
            Checks.record(days.at(0, 7), days.at(0, 7, 30), thread: b),
            Checks.record(days.at(1, 14), days.at(1, 14, 45), thread: c),
            Checks.record(days.at(3, 9), days.at(3, 10), name: "Daybook"),
            Checks.record(days.at(4, 9), days.at(4, 10), name: "Thesis"),
        ] }, usage: { days in [
            Checks.app("Xcode", days.at(0, 7), 15 * 60), Checks.app("Terminal", days.at(0, 7, 15), 15 * 60),
            Checks.app("Terminal", days.at(1, 14), 40 * 60),
            Checks.app("Xcode", days.at(3, 9), 50 * 60), Checks.app("Terminal", days.at(4, 9), 50 * 60),
        ] }) { f, _, problems in
            guard let first = Checks.target(f, b), let second = Checks.target(f, c) else {
                return problems.append("the sessions are not offered")
            }
            let tied = f.store.nameFacts(for: first)?.candidates
            expect(tied?.count == 2 && !NameCandidates.isClearLead(tied ?? []),
                   "B should tie, got \(String(describing: tied?.map { "\($0.name) \($0.score)" }))", &problems)
            let calls = Support.Calls()
            let s = Support.make(f, calls)
            Support.run(s)
            expect(s.current?.session.threadID == c && calls.facts.count == 1,
                   "B was asked or offered while tied: offered \(String(describing: s.current?.session.threadID)), asked \(calls.facts.count)",
                   &problems)
            expect(f.store.acceptNameSuggestion("Daybook", for: second), "naming C failed", &problems)
            Support.run(s)
            expect(s.current?.session.threadID == b && s.current?.name == "Daybook" && calls.facts.count == 2,
                   "once Daybook led, B was offered \(String(describing: s.current?.name)) after \(calls.facts.count) questions",
                   &problems)
        }
    }

    /// The archive folder is read-only, so the store cannot save the rename.
    private static func refusedStaysOffered() -> [String] {
        Support.pair { f, a, _, problems in
            let s = Support.make(f, Support.Calls())
            Support.run(s)
            let folder = f.engine.archive.dataDirectoryURL.path
            try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
            let refused = s.accept()
            Support.settle(s)
            guard refused == nil else { return problems.append("the store accepted the rename, so nothing was refused") }
            expect(s.current?.session.threadID == a && s.current?.name == "Daybook",
                   "after a refusal, offered \(String(describing: s.current)), not the same session again", &problems)
            expect(Checks.target(f, a) != nil, "a refused Name it left the session named", &problems)
        }
    }

    /// Today 7:00–7:30 (B) in Xcode and Terminal. "Daybook" used Xcode and
    /// Mail, so it alone fits B and is offered. Naming yesterday's C, Terminal
    /// only, "Thesis" brings Thesis within 0.05 of Daybook: a tie. Naming D,
    /// Xcode and Terminal, "Thesis" too puts Thesis well ahead.
    private static func rankingChanges() -> [String] {
        let (b, c, d) = (UUID(), UUID(), UUID())
        return Checks.withFixture(records: { days in [
            Checks.record(days.at(0, 7), days.at(0, 7, 30), thread: b),
            Checks.record(days.at(1, 14), days.at(1, 14, 45), thread: c),
            Checks.record(days.at(1, 16), days.at(1, 16, 45), thread: d),
            Checks.record(days.at(3, 9), days.at(3, 11), name: "Daybook"),
        ] }, usage: { days in [
            Checks.app("Xcode", days.at(0, 7), 15 * 60), Checks.app("Terminal", days.at(0, 7, 15), 15 * 60),
            Checks.app("Terminal", days.at(1, 14), 40 * 60),
            Checks.app("Xcode", days.at(1, 16), 20 * 60), Checks.app("Terminal", days.at(1, 16, 20), 20 * 60),
            Checks.app("Xcode", days.at(3, 9), 45 * 60), Checks.app("Mail", days.at(3, 9, 45), 55 * 60),
        ] }) { f, _, problems in
            let calls = Support.Calls()
            let s = Support.make(f, calls)
            Support.run(s)
            guard s.current?.session.threadID == b, s.current?.name == "Daybook",
                  let second = Checks.target(f, c), let third = Checks.target(f, d) else {
                return problems.append("B was not offered Daybook first: \(String(describing: s.current))")
            }
            expect(f.store.acceptNameSuggestion("Thesis", for: second), "naming C failed", &problems)
            Support.run(s)
            let tied = Checks.target(f, b).flatMap { f.store.nameFacts(for: $0)?.candidates } ?? []
            expect(tied.count == 2 && !NameCandidates.isClearLead(tied),
                   "B should tie, got \(tied.map { "\($0.name) \($0.score)" })", &problems)
            expect(s.current?.session.threadID != b && calls.facts.count == 1,
                   "B was offered \(String(describing: s.current?.name)) while tied, after \(calls.facts.count) questions",
                   &problems)
            expect(f.store.acceptNameSuggestion("Thesis", for: third), "naming D failed", &problems)
            Support.run(s)
            expect(s.current?.session.threadID == b && s.current?.name == "Thesis" && calls.facts.count == 2,
                   "once Thesis led, B was offered \(String(describing: s.current?.name)) after \(calls.facts.count) questions",
                   &problems)
        }
    }

    /// Five apps with fractional seconds, against names with three and four:
    /// sums whose result hangs on the order the apps are added in.
    private static func stableKey() -> [String] {
        let b = UUID()
        return Checks.withFixture(records: { days in [
            Checks.record(days.at(0, 7), days.at(0, 8), thread: b),
            Checks.record(days.at(3, 9), days.at(3, 11), name: "Daybook"),
            Checks.record(days.at(4, 9), days.at(4, 11), name: "Thesis"),
        ] }, usage: { days in [
            Checks.app("Xcode", days.at(0, 7), 601.3), Checks.app("Terminal", days.at(0, 7, 11), 437.7),
            Checks.app("Safari", days.at(0, 7, 20), 523.9), Checks.app("Mail", days.at(0, 7, 30), 311.1),
            Checks.app("Notes", days.at(0, 7, 40), 289.4),
            Checks.app("Xcode", days.at(3, 9), 1201.7), Checks.app("Terminal", days.at(3, 9, 25), 733.3),
            Checks.app("Safari", days.at(3, 9, 40), 911.9), Checks.app("Mail", days.at(3, 10), 401.1),
            Checks.app("Safari", days.at(4, 9), 1500.3), Checks.app("Notes", days.at(4, 9, 30), 700.7),
            Checks.app("Terminal", days.at(4, 9, 45), 333.3),
        ] }) { f, _, problems in
            guard let session = Checks.target(f, b) else { return problems.append("the session is not offered") }
            let facts = (0..<50).compactMap { _ in f.store.nameFacts(for: session) }
            expect(facts.first?.candidates.count == 2, "candidates \(String(describing: facts.first?.candidates))", &problems)
            let keys = Set(facts.map(\.cacheKey))
            expect(facts.count == 50 && keys.count == 1, "50 calls gave \(keys.count) keys: \(keys.sorted())", &problems)
        }
    }

    /// Today 7:00–7:30 (B) in Xcode and Terminal; "Daybook" used Xcode and
    /// Mail, so it alone fits B. Yesterday's C used Terminal only. B is named
    /// Daybook and undone; naming C "Daybook" then gives Daybook Terminal time,
    /// which raises its score for B while it stays the only candidate.
    private static func undoSurvivesRanking() -> [String] {
        let (b, c) = (UUID(), UUID())
        return Checks.withFixture(records: { days in [
            Checks.record(days.at(0, 7), days.at(0, 7, 30), thread: b),
            Checks.record(days.at(1, 14), days.at(1, 14, 45), thread: c),
            Checks.record(days.at(3, 9), days.at(3, 11), name: "Daybook"),
        ] }, usage: { days in [
            Checks.app("Xcode", days.at(0, 7), 15 * 60), Checks.app("Terminal", days.at(0, 7, 15), 15 * 60),
            Checks.app("Terminal", days.at(1, 14), 40 * 60),
            Checks.app("Xcode", days.at(3, 9), 45 * 60), Checks.app("Mail", days.at(3, 9, 45), 55 * 60),
        ] }) { f, _, problems in
            let calls = Support.Calls()
            let s = Support.make(f, calls)
            Support.run(s)
            guard s.current?.session.threadID == b, s.current?.name == "Daybook" else {
                return problems.append("B was not offered Daybook first: \(String(describing: s.current))")
            }
            guard let done = s.accept() else { return problems.append("Name it on B failed") }
            Support.settle(s)
            expect(f.store.undoCorrection(expectedID: done.correctionID), "Undo failed", &problems)
            guard let first = Checks.target(f, b), let second = Checks.target(f, c),
                  let before = f.store.nameFacts(for: first) else {
                return problems.append("Undo did not put B back on offer")
            }
            expect(f.store.acceptNameSuggestion("Daybook", for: second), "naming C failed", &problems)
            let after = Checks.target(f, b).flatMap { f.store.nameFacts(for: $0) }
            expect(after?.cacheKey != before.cacheKey && after?.sessionKey == before.sessionKey
                       && after.map { NameCandidates.isClearLead($0.candidates) } == true,
                   "naming C should move B's ranking only, with Daybook still clear: \(String(describing: after?.cacheKey))",
                   &problems)
            Support.run(s)
            let asked = calls.facts.filter { $0.sessionKey == before.sessionKey }.count
            expect(s.current?.session.threadID != b && asked == 1,
                   "after Undo and a rename elsewhere, B was offered \(String(describing: s.current?.name)) after \(asked) questions",
                   &problems)
        }
    }
}

/// Actions use the same evidence that produced the offer. Ask and recap only
/// see names committed by the person, including edits to automatic sessions.
extension NameFinalFixChecks {
    static let validationTests: [(String, () -> [String])] = [
        ("A changed note, category or AI switch invalidates a pending name action", staleActions),
        ("New app evidence and new categories invalidate cached name suggestions", changedEvidence),
        ("A personal rename of an automatic session joins earlier names until Undo", editedAutomatic),
        ("Live titles fall back when blank and retain manual edits without an AI offer", liveTitle),
        ("Ask and recap follow a blank title, Name It, Undo and a manual edit", savedTitles),
    ]

    private static func staleActions() -> [String] {
        Support.pair { f, a, _, problems in
            let s = Support.make(f, Support.Calls()) { n in n == 1 ? .fresh("Parser") : .fresh("Outline") }
            Support.run(s)
            guard let row = s.current?.session, row.threadID == a else { return problems.append("no first offer") }
            _ = f.metadata.saveNote("Changed to outlining", for: row.recordIDs[0])
            expect(s.accept() == nil && f.store.lastCorrection == nil, "a stale name was saved", &problems)
            Support.settle(s)
            expect(s.current?.name == "Outline", "after the note, offered \(String(describing: s.current))", &problems)

            expect(f.store.setWorkType(.learning, for: row), "the category change failed", &problems)
            s.keep()
            Support.settle(s)
            expect(f.persistence.nameSuggestionKept.isEmpty && s.current?.session.workType == .learning,
                   "a stale Keep suppressed the new offer: \(String(describing: s.current))", &problems)
            f.persistence.useAppleIntelligence = false
            expect(s.accept() == nil && s.current == nil && Checks.target(f, a) != nil,
                   "an offer survived disabling on-device AI", &problems)
        }
    }

    private static func changedEvidence() -> [String] {
        Checks.withFixture(records: { days in [Checks.record(days.at(0, 7), days.at(0, 8))] },
                           usage: { days in [Checks.app("Xcode", days.at(0, 7), 900)] }) { f, days, problems in
            let calls = Support.Calls()
            let s = Support.make(f, calls) { n in n == 1 ? .fresh("Pages") : .fresh("Outline") }
            Support.run(s)
            expect(s.current?.name == "Pages", "the first name was missing", &problems)
            expect(f.store.usage?.record(Checks.app("Pages", days.at(0, 7, 30), 900)) == true,
                   "could not record new app use", &problems)
            Support.run(s)
            expect(s.current?.name == "Outline", "reused a bare app name after new evidence", &problems)

            let before = f.store.nameSuggestionKey
            f.persistence.workTypeDefinitions = [FocusPropertyFixture.readingDefinition { $0.name = "Outline" }]
            defer { f.persistence.workTypeDefinitions = [] }
            expect(f.store.nameSuggestionKey != before, "the new category did not refresh the rail", &problems)
            Support.run(s)
            expect(s.current == nil && calls.facts.count == 3,
                   "offered a category after \(calls.facts.count) questions: \(String(describing: s.current))", &problems)
        }
    }

    private static func editedAutomatic() -> [String] {
        Checks.withFixture(records: { days in [
            Checks.record(days.at(0, 7), days.at(0, 8), name: "Browsing", auto: true).stamped(.automatic(nameByApp: true)),
        ] }) { f, days, problems in
            let day = f.store.storyDayProjection(on: days.now, calendar: days.calendar)
            guard case .session(let row)? = day.sessions.first else { return problems.append("no automatic session") }
            expect(f.store.renameSession(row, to: "Parser") && f.store.earlierSessionNames() == ["Parser"],
                   "earlier names after editing: \(f.store.earlierSessionNames())", &problems)
            expect(Support.undoLastCorrection(f) && f.store.earlierSessionNames().isEmpty,
                   "earlier names after Undo: \(f.store.earlierSessionNames())", &problems)
        }
    }

    private static func liveTitle() -> [String] {
        Checks.withFixture(records: { _ in [] }) { f, days, problems in
            guard f.engine.start(workType: .deepWork, intent: "") else { return problems.append("start failed") }
            f.persistence.sessionName = " \t "  // A restored value predating input trimming.
            f.clock.advance(900)
            let day = f.store.storyDayProjection(on: days.now, calendar: days.calendar)
            guard case .session(let live)? = day.sessions.first, live.isRunning else {
                return problems.append("the running stretch is missing")
            }
            let place = f.store.notePlace(forDayContaining: days.now)
            expect(live.name.isEmpty && f.store.activeIntent == live.workType.displayName && f.store.nameSuggestionTargets().isEmpty,
                   "the blank running title was offered or shown as “\(f.store.activeIntent)”", &problems)
            expect(f.store.storyLongestFocusStretch(in: place.span)?.name == live.workType.displayName,
                   "the running stretch lost its category title", &problems)
            expect(f.store.renameSession(live, to: "Build v2"), "live rename failed", &problems)
            let detail = f.store.askLookupResult(.sessionDetail(.today, words: "Build"))
            expect(f.store.activeIntent == "Build v2" && detail.links.contains { $0.sessionName == "Build v2" }
                       && f.store.noteRecap(for: place)?.sessions.first?.name == "Build v2",
                   "the live edit did not reach Ask and recap: \(detail.text)", &problems)
        }
    }

    private static func savedTitles() -> [String] {
        Checks.withFixture(records: { days in [Checks.record(days.at(0, 7), days.at(0, 8), name: " \t ")] },
                           usage: { days in [Checks.app("Xcode", days.at(0, 7), 900)] }) { f, days, problems in
            let place = f.store.notePlace(forDayContaining: days.now)
            func check(_ title: String) {
                for request in [AskRequest.findSessions(words: "", .today), .sessionDetail(.today, words: nil)] {
                    let answer = f.store.askLookupResult(request)
                    expect(answer.text.contains(title) && answer.links.contains { $0.sessionName == title },
                           "expected \(title) in Ask and its source, got \(answer.text)", &problems)
                }
                let rows = f.store.noteRecap(for: place)?.sessions.map(\.name)
                expect(rows == [title] && f.store.noteFacts(for: place)?.text.contains("\(title): ") == true,
                       "expected \(title) in recap and note facts, got \(String(describing: rows))", &problems)
            }
            let s = Support.make(f, Support.Calls()) { _ in .fresh("parser work") }
            Support.run(s)
            guard let row = s.current?.session else { return problems.append("no offer for a blank title") }
            check(row.workType.displayName)
            expect(s.accept()?.name == "Parser work", "Name It failed", &problems)
            check("Parser work")
            expect(Support.undoLastCorrection(f), "Undo failed", &problems)
            check(row.workType.displayName)
            expect(f.store.renameSession(row, to: "Q4 / v2"), "manual edit failed", &problems)
            check("Q4 / v2")
        }
    }
}
