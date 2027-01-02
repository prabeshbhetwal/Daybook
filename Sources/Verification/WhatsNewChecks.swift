import Foundation

enum WhatsNewChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Release notes read into versions, areas and items, newest first", parsing),
        ("What's New is due once after an update, never on a new install or going back", due),
        ("Closing What's New is what marks it read, and the app carries its own notes", reading),
    ]

    private static let sample = """
    # Changelog

    Words before the first version.

    ## [Unreleased]

    - Not out yet.

    ## [1.10.0] - 2026-12-12

    - Before any heading.

    ### Calendar
    - **One** tap
      carries on.
    - Two.

    ## [1.9.1]

    ### Fixes
    - Three.

    ## [1.9.0] - 2026-12-08
    """

    private static func parsing() -> [String] {
        var problems: [String] = []
        for text in [sample, sample.replacingOccurrences(of: "\n", with: "\r\n")] {
            let notes = ReleaseNote.parse(text)
            expect(notes.map(\.version) == ["1.10.0", "1.9.1"],
                   "only released versions with notes, got \(notes.map(\.version))", &problems)
            guard let first = notes.first else { continue }
            expect(first.sections == [.init(title: "", items: ["Before any heading."]),
                                      .init(title: "Calendar", items: ["**One** tap carries on.", "Two."])],
                   "got \(first.sections)", &problems)
            let day = first.date.map { Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: $0) }
            expect(day?.year == 2026 && day?.month == 12 && day?.day == 12, "got \(String(describing: day))", &problems)
            expect(notes.last?.date == nil, "a version without a date has none", &problems)
            let reading = WhatsNew(version: "1.10.0", notes: notes)
            expect(reading?.current.version == "1.10.0" && reading?.earlier.map(\.version) == ["1.9.1"],
                   "the history holds what came before", &problems)
            expect(WhatsNew(version: "1.9.1", notes: notes)?.earlier.isEmpty == true,
                   "an older version does not list a newer one", &problems)
            expect(WhatsNew(version: "2.0.0", notes: notes) == nil, "a version without notes shows nothing", &problems)
        }
        return problems
    }

    private static func due() -> [String] {
        var problems: [String] = []
        func isDue(_ version: String, _ last: String?, existing: Bool = true) -> Bool {
            WhatsNew.isDue(version: version, lastRead: last, isExistingInstall: existing)
        }
        expect(isDue("1.10.0", "1.9.1"), "1.10 comes after 1.9", &problems)
        expect(!isDue("1.10.0", "1.10.0"), "read once is read", &problems)
        expect(!isDue("1.9.1", "1.10.0"), "an older copy has nothing new", &problems)
        expect(isDue("1.10.0", nil), "the first update that remembers still tells an existing user", &problems)
        expect(!isDue("1.10.0", nil, existing: false), "a new install was told about an update", &problems)
        expect(!isDue("", nil), "a build without a version", &problems)
        return problems
    }

    private static func reading() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-whats-new-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let persistence = PersistenceStore(defaults: defaults)
            guard let whatsNew = WhatsNew(version: "1.10.0", notes: ReleaseNote.parse(sample)) else { return ["no notes"] }
            let navigation = MainWindowModel(opening: .story, store: FixtureFactory.store(for: .firstRun))
            navigation.onWhatsNewRead = { persistence.whatsNewReadVersion = $0 }
            navigation.showWhatsNew(whatsNew)
            navigation.open(tab: .review)
            expect(navigation.whatsNew == whatsNew && persistence.whatsNewReadVersion == nil,
                   "opening a page must not count as reading it", &problems)
            navigation.closeWhatsNew()
            expect(navigation.whatsNew == nil && PersistenceStore(defaults: defaults).whatsNewReadVersion == "1.10.0",
                   "closing it remembers the version", &problems)
            persistence.removeAll()
            expect(persistence.whatsNewReadVersion == nil, "erasing settings forgets it", &problems)
            expect(ReleaseNoteSymbol.name(for: "Tasks") == "sparkles" && ReleaseNoteSymbol.name(for: "Breaks") == "cup.and.saucer",
                   "a picture was chosen from the middle of a word", &problems)
            #if !MAS_BUILD
            let bundled = WhatsNew(version: AppCoordinator.runningVersion, notes: AppCoordinator.bundledReleaseNotes)
            expect(bundled != nil, "the app carries no notes for \(AppCoordinator.runningVersion)", &problems)
            expect(bundled?.earlier.isEmpty == false, "the app carries no version history", &problems)
            #endif
            return problems
        }
    }
}
