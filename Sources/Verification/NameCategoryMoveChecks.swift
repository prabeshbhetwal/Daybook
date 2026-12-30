import Foundation
import ServiceManagement

/// A tidy-up edits both fields together, and its notice follows the saved
/// sessions and rules even when a batch stops partway through.
enum NameCategoryMoveChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Refusing the first or second category move keeps the failed name, error and rule", refusedMoves),
        ("A refused category Undo retains the remaining edits and protects a newer rule", refusedUndo),
        ("A category change awaiting journal completion keeps one receipt and retries only the journal", pendingJournal),
        ("A live category tidy has one receipt and protects a newer name on Undo", liveTidy)
    ]

    private final class Writes {
        var attempts = 0
        var refuse: Int?
        var journalAttempts = 0
        var refuseJournal: Int?
        func save() -> String? {
            attempts += 1
            return attempts == refuse ? "Refused category edit" : nil
        }
        func saveJournal() -> String? {
            journalAttempts += 1
            return journalAttempts == refuseJournal ? "Refused category journal" : nil
        }
    }

    private static func withBatch(_ check: @MainActor (SessionStore, SettingsModel, NameCategoryTidy, Writes) -> [String]) -> [String] {
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base), writes = Writes()
            let suite = "fc-selftest-category-move-\(UUID())"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["No isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let directory = SelfTest.scratchDirectory()
            let archive = SessionArchive(directory: directory, now: { clock.value }, writeOverride: { _ in writes.save() })
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults), archive: archive,
                                       schedulesDwell: false, correctionWriteOverride: writes.saveJournal,
                                       now: { clock.value })
            for offset: TimeInterval in [-7_200, -3_600] {
                let start = clock.value.addingTimeInterval(offset)
                archive.append(SessionRecord(name: "Admin", workType: .deepWork, start: start,
                                             end: start.addingTimeInterval(3_000), workSeconds: 3_000))
            }
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let settings = SettingsModel(store: engine.store, isTrackingEnabled: true, onChange: {},
                                         onTrackingChanged: { _ in }, readLoginItemStatus: { .notRegistered },
                                         dataDirectory: directory, backupRoot: directory, now: { clock.value })
            settings.activityRules = [ActivityRule(name: "Admin", workType: .deepWork, bundleIDs: ["test.mail"])]
            guard let tidy = store.nameCategoryTidies(rules: settings.activityRules).first,
                  tidy.threads.count == 2, tidy.rules.count == 1 else { return ["Missing category tidy fixture"] }
            writes.attempts = 0
            return check(store, settings, tidy, writes)
        }
    }

    private static func refusedMoves() -> [String] {
        [1, 2].flatMap { refusal in
            withBatch { store, settings, tidy, writes in
                var problems: [String] = []
                writes.refuse = refusal
                let result = store.fileSessionsUnderTheirNamedCategory(tidy, settings: settings)
                let records = store.engine.archive.records
                let moved = records.filter { $0.workType == .admin && $0.name.isEmpty }
                let kept = records.filter { $0.workType == .deepWork && $0.name == "Admin" }
                expect(writes.attempts == refusal && moved.count == refusal - 1 && kept.count == 3 - refusal,
                       "Refusal \(refusal) made \(writes.attempts) attempts, moved \(moved.count), kept \(kept.count)", &problems)
                expect(result.corrections.count == moved.count && result.rules.isEmpty && settings.activityRules == tidy.rules,
                       "Refusal \(refusal) reported \(result.sentence) or changed the rule", &problems)
                expect(store.correctionError != nil && store.canRetryCorrection,
                       "Refusal \(refusal) left \(store.correctionError ?? "no error") without Retry", &problems)
                expect(store.retryLastCorrection() && store.engine.archive.records.filter {
                    $0.workType == .admin && $0.name.isEmpty
                }.count == refusal, "Retry did not save both fields for session \(refusal)", &problems)
                return problems
            }
        }
    }

    private static func refusedUndo() -> [String] {
        withBatch { store, settings, tidy, writes in
            var problems: [String] = []
            var changes = store.fileSessionsUnderTheirNamedCategory(tidy, settings: settings)
            expect(changes.sentence == "Moved 2 sessions and the rule to Admin." && writes.attempts == 2,
                   "Move took \(writes.attempts) writes and said \(changes.sentence)", &problems)
            writes.refuse = writes.attempts + 2
            expect(!store.undoNameCategoryTidy(&changes, settings: settings) && store.correctionError != nil,
                   "A refused Undo reported success or lost the error", &problems)
            expect(changes.corrections.count == 1 && changes.rules == tidy.rules &&
                   settings.activityRules.first?.workType == .admin,
                   "Undo kept the wrong items: \(changes.sentence)", &problems)
            guard store.retryLastCorrection(), let remaining = changes.standing(in: store.corrections),
                  remaining.corrections.isEmpty, remaining.rules == tidy.rules else {
                return problems + ["Retry should leave only the rule to restore"]
            }
            changes = remaining
            guard var edited = settings.activityRules.first else { return problems + ["The moved rule disappeared"] }
            edited.name = "Revised rule"
            settings.saveActivityRule(edited)
            expect(!store.undoNameCategoryTidy(&changes, settings: settings) &&
                   settings.activityRules.first?.name == "Revised rule",
                   "Undo silently replaced a later edit to the rule", &problems)
            expect(store.engine.archive.records.allSatisfy { $0.name == "Admin" && $0.workType == .deepWork },
                   "Retry left a session partly moved", &problems)
            return problems
        }
    }

    private static func pendingJournal() -> [String] {
        withBatch { store, settings, tidy, writes in
            var problems: [String] = []
            writes.refuseJournal = writes.journalAttempts + 2
            var changes = store.fileSessionsUnderTheirNamedCategory(tidy, settings: settings)
            expect(changes.sentence == "Moved 1 session to Admin." && store.correctionError != nil
                   && settings.activityRules == tidy.rules && writes.attempts == 1,
                   "Pending move reported \(changes.sentence) after \(writes.attempts) archive writes", &problems)
            expect(store.retryLastCorrection() && store.corrections.count == 1 && writes.attempts == 1,
                   "Finalising the change wrote the archive \(writes.attempts) times", &problems)
            writes.refuseJournal = writes.journalAttempts + 2
            expect(!store.undoNameCategoryTidy(&changes, settings: settings) && changes.isEmpty
                   && store.correctionError != nil && writes.attempts == 2,
                   "Pending Undo left \(changes.sentence) after \(writes.attempts) archive writes", &problems)
            expect(store.retryLastCorrection() && store.corrections.isEmpty && writes.attempts == 2,
                   "Finalising Undo left \(store.corrections.count) receipts and \(writes.attempts) writes", &problems)
            return problems
        }
    }

    private static func liveTidy() -> [String] {
        withBatch { store, settings, _, _ in
            let engine = store.engine
            engine.start(workType: .deepWork, intent: "Admin")
            let thread = engine.activeThreadID
            let tidy = NameCategoryTidy(target: .admin, threads: [thread], filedUnder: [.deepWork], rules: [])
            var changes = store.fileSessionsUnderTheirNamedCategory(tidy, settings: settings)
            guard changes.corrections.count == 1, engine.activeWorkType == .admin, engine.sessionName.isEmpty else {
                return ["Live move left \(engine.sessionName) / \(engine.activeWorkType) with \(changes.corrections.count) receipts"]
            }
            guard store.applyCorrection(threadID: thread, correction: .rename("Later")),
                  !store.undoNameCategoryTidy(&changes, settings: settings),
                  engine.sessionName == "Later", engine.activeWorkType == .admin,
                  store.undoLastCorrection(), store.undoNameCategoryTidy(&changes, settings: settings),
                  engine.sessionName == "Admin", engine.activeWorkType == .deepWork else {
                return ["Live Undo lost a newer edit or restored only one field: \(engine.sessionName) / \(engine.activeWorkType)"]
            }
            return []
        }
    }
}
