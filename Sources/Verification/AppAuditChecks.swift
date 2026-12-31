import Foundation

/// App-layer fixes from the production audit of 13 November 2026: what keeps
/// the ticker, what a quit saves, what the shortcut and the detector report,
/// what the power queue keeps, and how Ask and the name suggester end.
enum AppAuditChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("An idle or watching pause keeps the ticker with recording off, until the cap ends it",
         unattendedPauseKeepsTicker),
        ("A quit saves notes being written, and never empties or creates a blank one", quitSavesNoteDrafts),
        ("An answer that ends with no words is a failure that can be tried again", wordlessAnswerFails),
        ("A name question that timed out or met a passing error is asked again on the next refresh",
         unansweredNameIsAskedAgain),
        ("A shortcut press that did not save says so, with the store's error", hotKeyFailuresAreShown),
        ("An automatic start or end reports whether it happened", automaticStartAndEndReport),
        ("The power readings kept for a refused sidecar stop at 200, and keep their error",
         powerQueueIsCapped),
    ]

    private static func hotKeyFailuresAreShown() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = BreakStoreChecks.make(prepare: BreakStoreChecks.running) else {
                return ["could not create isolated preferences"]
            }
            defer { f.close() }
            f.gate.refuses = true
            let refused = f.store.performSessionHotKeyAction()
            expect(refused == .saveFailed && refused.failureTitle != nil,
                   "a refused stop is a failure with a title, got \(refused)", &problems)
            expect(f.store.correctionError != nil, "the store holds the error the HUD shows", &problems)
            expect(SessionHotKeyActionResult.stoppedPendingFinalisation.failureTitle != nil,
                   "a stop whose ending is not finalised is not reported as a success", &problems)
            f.gate.refuses = false
            let stopped = f.store.performSessionHotKeyAction()
            expect(stopped == .stopped && stopped.failureTitle == nil, "a saved stop is a success, got \(stopped)",
                   &problems)
            let started = f.store.performSessionHotKeyAction()
            expect(started == .started && started.failureTitle == nil, "a start is a success, got \(started)",
                   &problems)
            return problems
        }
    }

    private static func automaticStartAndEndReport() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = BreakStoreChecks.make() else { return ["could not create isolated preferences"] }
            defer { f.close() }
            f.store.startBreak()
            expect(!f.store.startAutomatically(workType: .deepWork, name: "Detected",
                                               backdatedTo: f.clock.value, because: "check"),
                   "a start refused for a break reports false", &problems)
            f.store.endBreak()
            expect(f.store.startAutomatically(workType: .deepWork, name: "Detected",
                                              backdatedTo: f.clock.value.addingTimeInterval(-120), because: "check")
                   && f.engine.state.isRunning, "a start reports true, got \(f.engine.state)", &problems)
            f.clock.advance(1_200)
            let end = f.clock.value.addingTimeInterval(-300)
            f.gate.refuses = true
            expect(!f.store.stopAutomatically(endingAt: end), "a refused end reports false", &problems)
            expect(f.engine.state != .idle && f.store.correctionError != nil,
                   "a refused end leaves the session running and shows why, got \(f.engine.state)", &problems)
            f.gate.refuses = false
            expect(f.store.stopAutomatically(endingAt: end) && f.engine.state == .idle,
                   "an end reports true, got \(f.engine.state)", &problems)
            expect(f.store.correctionError == nil,
                   "the end that saved clears the earlier failure, got \(String(describing: f.store.correctionError))",
                   &problems)
            expect(f.engine.archive.records.last?.end == end,
                   "the session ends where its work stopped, got \(String(describing: f.engine.archive.records.last?.end))",
                   &problems)
            return problems
        }
    }

    private static func powerQueueIsCapped() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-audit-power-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let store = noteStore(failing: true, suite: suite)?.0 else {
                return ["could not create isolated preferences"]
            }
            let record = UUID()
            let readings = (0..<250).map {
                PowerObservation(timestamp: SelfTest.base.addingTimeInterval(TimeInterval($0) * 60), source: .external,
                                 percentage: 64, charging: .notCharging)
            }
            for reading in readings { store.enqueuePowerObservation(reading, for: record) }
            let kept = store.pendingPowerObservations
            expect(kept.count == 200, "200 readings are kept, got \(kept.count)", &problems)
            expect(kept.first?.observation == readings[50] && kept.last?.observation == readings[249],
                   "the oldest go and the newest stay", &problems)
            expect(store.engine.store.pendingPowerObservations.count == 200,
                   "the saved queue is capped too, got \(store.engine.store.pendingPowerObservations.count)", &problems)
            expect(store.powerMetadataError != nil, "the refusal is still shown", &problems)
            return problems
        }
    }

    private static func unansweredNameIsAskedAgain() -> [String] {
        var problems = NameSuggesterChecks.pair { f, a, _, problems in
            let calls = NameSuggesterChecks.Calls()
            // Both sessions meet an error that is the Mac's, not theirs; then the model is back.
            let s = NameSuggesterChecks.make(f, calls) { n in
                if n <= 2 { throw NameSuggesterChecks.Refused() }
                return .earlier(1)
            }
            NameSuggesterChecks.run(s)
            expect(calls.facts.count == 2 && s.current == nil && !s.isAsking,
                   "each session is asked once, got \(calls.facts.count) questions", &problems)
            NameSuggesterChecks.run(s)
            expect(calls.facts.count == 3 && s.current?.session.threadID == a,
                   "the next refresh asks again, got \(calls.facts.count) questions and \(String(describing: s.current))",
                   &problems)
        }
        problems += NameSuggesterChecks.pair { f, a, b, problems in
            let calls = NameSuggesterChecks.Calls()
            let s = NameSuggesterChecks.make(f, calls) { n in
                if n == 1 { await NameSuggesterChecks.pause(0.5) }
                return .earlier(1)
            }
            guard mainQueueReady(&problems) else { return }
            s.timeout = .milliseconds(150)
            NameSuggesterChecks.run(s)
            expect(calls.facts.count == 2 && s.current?.session.threadID == b,
                   "a timeout moves on to the next session, got \(String(describing: s.current))", &problems)
            NameSuggesterChecks.run(s)
            expect(calls.facts.count == 3 && s.current?.session.threadID == a,
                   "the next refresh asks the timed-out session again, got \(String(describing: s.current))", &problems)
        }
        return problems
    }

    private static func wordlessAnswerFails() -> [String] {
        guard #available(macOS 26, *) else { return [] }
        return AskThreadChecks.withModel { _, model, problems in
            for (label, words) in [("nothing", nil), ("only spaces", "  \n")] as [(String, String?)] {
                model.responder = { _, show in if let words { show(words) } }
                model.ask("How long this week?")
                InstalledAppCatalog.turnRunLoop(until: { !model.isAnswering }, timeout: 5)
                guard let turn = model.turns.last else { problems.append("\(label): no turn"); continue }
                expect(turn.state == .failed(AskModel.cannotAnswer),
                       "a stream of \(label) ends as \(turn.state)", &problems)
                expect(model.offersTryAgain(turn.id), "a stream of \(label) offers no Try Again", &problems)
            }
        }
    }

    /// A store over its own engine, metadata sidecar and preferences.
    @MainActor
    private static func noteStore(failing: Bool, suite: String) -> (SessionStore, SessionMetadataArchive)? {
        let folder = SelfTest.scratchDirectory()
        guard let engine = SessionMetadataChecks.engine(at: SelfTest.base, directory: folder, suite: suite) else {
            return nil
        }
        let metadata = SessionMetadataArchive(directory: folder,
                                              writeOverride: failing ? { _ in "The note could not be saved." } : nil)
        return (SessionStore(engine: engine, schedulesTicker: false, metadataArchive: metadata,
                             now: { SelfTest.base }), metadata)
    }

    private static func quitSavesNoteDrafts() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-audit-notes-\(UUID().uuidString)"
            let failingSuite = "fc-selftest-audit-notes-failing-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite); MemoryDefaults.remove(named: failingSuite) }
            guard let good = noteStore(failing: false, suite: suite),
                  let failing = noteStore(failing: true, suite: failingSuite)?.0
            else { return ["could not create isolated preferences"] }
            let (store, metadata) = good

            let written = UUID(), emptied = UUID(), blank = UUID(), unchanged = UUID()
            _ = metadata.saveNote("Kept note", for: emptied)
            _ = metadata.saveNote("Same note", for: unchanged)
            store.beginNoteEditing(for: written)
            store.setNoteDraft("Written before quitting", for: written)
            store.beginNoteEditing(for: emptied)
            store.setNoteDraft("  ", for: emptied)
            store.beginNoteEditing(for: blank)
            store.beginNoteEditing(for: unchanged)
            expect(store.saveNoteDraftsBeforeQuit(), "every draft saves", &problems)
            expect(metadata.metadata(for: written)?.note == "Written before quitting",
                   "the draft is saved, got \(String(describing: metadata.metadata(for: written)?.note))", &problems)
            expect(store.noteDraft(for: written).isEmpty, "a saved draft is closed", &problems)
            expect(metadata.metadata(for: emptied)?.note == "Kept note",
                   "a blank draft leaves the saved note, got \(String(describing: metadata.metadata(for: emptied)?.note))",
                   &problems)
            expect(metadata.metadata(for: blank) == nil, "a blank draft creates no note", &problems)
            expect(metadata.metadata(for: unchanged)?.note == "Same note", "an unchanged draft stays as it was", &problems)

            let lost = UUID()
            failing.beginNoteEditing(for: lost)
            failing.setNoteDraft("Cannot be written", for: lost)
            expect(!failing.saveNoteDraftsBeforeQuit(), "a refused write reports false", &problems)
            expect(failing.noteDraft(for: lost) == "Cannot be written" && failing.noteError(for: lost) != nil,
                   "a refused draft keeps its text and error, got \(failing.noteDraft(for: lost))", &problems)
            return problems
        }
    }

    private static func unattendedPauseKeepsTicker() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            // No tracker: app-use recording is off, so only the session can keep the ticker.
            guard let f = BreakStoreChecks.make(ticker: true, prepare: BreakStoreChecks.running) else {
                return ["could not create isolated preferences"]
            }
            defer { f.close() }
            let threshold = f.persistence.idlePauseThreshold, cap = f.persistence.longAwayCap
            f.engine.transition(on: .idleObserved(seconds: threshold))
            f.store.refresh()
            expect(f.engine.state == .paused(reason: .idle), "quiet pauses the session, got \(f.engine.state)", &problems)
            expect(f.store.hasScheduledTicker, "an idle pause keeps the ticker that resumes it", &problems)
            f.engine.transition(on: .idleObserved(seconds: 1))
            f.store.refresh()
            expect(f.engine.state.isRunning, "input resumes the idle pause, got \(f.engine.state)", &problems)

            // Nobody comes back: past the cap the session ends, and nothing is left to tick for.
            f.engine.transition(on: .idleObserved(seconds: threshold))
            f.clock.advance(cap)
            f.engine.transition(on: .idleObserved(seconds: threshold + cap))
            f.store.refresh()
            expect(f.engine.state == .idle, "the cap ends an abandoned idle pause, got \(f.engine.state)", &problems)
            expect(!f.store.hasScheduledTicker, "the ticker stops once the session has ended", &problems)

            guard let g = BreakStoreChecks.make(ticker: true, prepare: BreakStoreChecks.running) else {
                return problems + ["could not create isolated preferences"]
            }
            defer { g.close() }
            g.engine.transition(on: .watchingObserved(seconds: threshold))
            g.store.refresh()
            expect(g.engine.state == .paused(reason: .watching), "a film pauses the session, got \(g.engine.state)", &problems)
            expect(g.store.hasScheduledTicker, "a watching pause keeps the ticker that ends it", &problems)
            return problems
        }
    }
}
