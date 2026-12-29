import AppKit
import Foundation
import SwiftUI

/// Guards Feature B (Park work when interrupted): one-press parking, Escape
/// keeping it parked, shared archive-candidate minimum check with app trips,
/// refused session vs marker writes and retry, unsaved words surviving a new
/// session and Pomodoro round, floating panel dismissal on surface transfer,
/// automatic-split protection, physical keycode shortcut conflicts, cache
/// stability across unchanged refreshes, metadata v4 protection, Resume rules,
/// removal/Undo/erasure, and zoom layout.
enum ParkWorkChecks: CheckSuite {
    private typealias Fixture = ContinuationChecks.Fixture

    static let tests: [(String, () -> [String])] = [
        ("One press parks with no typing, survives relaunch, and Escape keeps it parked",
         onePressAndEscape),
        ("Wordless parking upgrades metadata to version 4 and stays resumable",
         wordlessAndVersioning),
        ("Idle parked work replaces nextStep, exposes parkedWork newest first, and resumes by continuation rules",
         resumeOrderingAndDeduplication),
        ("Minimum-length check accounts for an app trip and keeps the session running when too short",
         minimumLengthWithAppTrip),
        ("A refused marker write keeps the session and typed words for retry, while a refused stop parks nothing",
         refusedWritesAndRetry),
        ("A new session and Pomodoro round run unaffected while unsaved Park words stay protected",
         newSessionPomodoroAndUnsavedWords),
        ("Moving the Park field to Focus closes the floating panel",
         panelClosesWhenFocusTakesOver),
        ("A parked automatic session that qualifies for a split stays whole from the first refresh",
         parkedAutomaticSessionStaysWhole),
        ("Shortcut conflicts compare physical key code and modifiers regardless of label in both directions",
         globalShortcutConflictsAndSettings),
        ("An unchanged refresh does not rebuild the parked-work cache, and lifecycle/layout hold",
         cacheStabilityLifecycleAndLayout),
    ]

    private static func reload(_ f: Fixture, at path: URL, refuseWrites: Bool = false) -> SessionStore {
        let clock = f.clock
        let engine = SessionEngine(store: PersistenceStore(defaults: f.defaults),
                                   archive: SessionArchive(directory: path, now: { clock.value }),
                                   ownBundleID: "fc.park.reload", schedulesDwell: false, now: { clock.value })
        let metadata = SessionMetadataArchive(directory: path, writeOverride: { _ in refuseWrites ? "Refused" : nil })
        return SessionStore(engine: engine, schedulesTicker: false, metadataArchive: metadata,
                            applicationIsRunning: { _ in false }, activateApplication: { _, _ in },
                            now: { clock.value }, frontmostApplication: { nil })
    }

    private static func onePressAndEscape() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []
            let start = f.clock.value
            f.engine.start(workType: .deepWork, intent: "Parser refactor")
            let firstID = f.engine.activeRecordID
            f.clock.advance(240)
            let pressedAt = f.clock.value
            f.store.refresh()

            // One press immediately ends the session at now and saves it as parked with no words.
            let parked = f.store.parkRunningWork(on: .focus)
            expect(parked == .parked(firstID), "expected .parked, got \(parked)", &problems)
            expect(f.engine.state == .idle && f.store.nextStepPrompt == nil,
                   "one press did not end cleanly without a duplicate next-step prompt", &problems)
            expect(f.store.showsParkCapture(on: .focus) && f.store.parkDraft?.markerSaved == true,
                   "Park field did not open after parking", &problems)
            expect(f.archive.records.first { $0.id == firstID }?.end == pressedAt
                   && f.archive.records.first { $0.id == firstID }?.start == start,
                   "session did not end immediately at Park press", &problems)
            expect(f.engine.store.automaticStartsHeldSince != nil,
                   "parking did not hold automatic starts", &problems)

            // Survives a relaunch immediately with no typing and no Return.
            let relaunched = reload(f, at: f.directory)
            expect(relaunched.parkedWork.count == 1
                   && relaunched.parkedWork[0].recordID == firstID
                   && relaunched.parkedWork[0].title == "Parser refactor"
                   && relaunched.parkedWork[0].stepText == nil
                   && relaunched.parkedWork[0].parkedAt == pressedAt,
                   "one-press park did not survive relaunch: \(relaunched.parkedWork)", &problems)

            // Escape closes the field and leaves the session parked without words.
            f.store.closeParkField()
            expect(!f.store.isParkFieldOpen && f.store.parkedWork.map(\.recordID) == [firstID]
                   && f.store.parkedWork[0].stepText == nil,
                   "Escape did not leave the session parked without words", &problems)

            // Resume carries on, and pressing Return with words adds them onto a parked step.
            f.store.resumeParkedWork(f.store.parkedWork[0])
            expect(f.engine.state == .running && f.engine.sessionName == "Parser refactor",
                   "Resume after Escape did not continue the session", &problems)
            let secondID = f.engine.activeRecordID
            f.clock.advance(180)
            let secondPress = f.clock.value
            f.store.refresh()
            expect(f.store.parkRunningWork(on: .focus) == .parked(secondID), "second park failed", &problems)
            f.store.parkDraft?.text = "  Check line 42 in parser  "
            f.clock.advance(30)
            expect(f.store.saveParkNote() == .parked(secondID) && !f.store.isParkFieldOpen,
                   "Return did not save typed words and close field", &problems)
            let step = f.store.sessionMetadata(for: secondID)?.nextStep
            expect(step?.text == "Check line 42 in parser" && step?.parkedAt == secondPress,
                   "saved words or parked time wrong: \(String(describing: step))", &problems)
            return problems
        }
    }

    private static func wordlessAndVersioning() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []
            let file = f.directory.appendingPathComponent("session-metadata.json")
            struct Stamp: Decodable { let version: Int }
            func diskVersion() -> Int? {
                guard let data = try? Data(contentsOf: file) else { return nil }
                return (try? JSONDecoder().decode(Stamp.self, from: data))?.version
            }

            let ordinary = f.record(name: "Ordinary", start: f.clock.value.addingTimeInterval(-300),
                                    end: f.clock.value.addingTimeInterval(-120), worked: 180)
            expect(f.store.metadataArchive.saveNote("Just a note", for: ordinary.id) == .saved
                   && diskVersion() == 2,
                   "ordinary note did not stay at version 2 (got \(String(describing: diskVersion())))", &problems)

            f.engine.start(workType: .admin, intent: "Inbox triage")
            let parkedID = f.engine.activeRecordID
            f.clock.advance(120)
            f.store.refresh()
            expect(f.store.parkRunningWork(on: .popover) == .parked(parkedID), "wordless park failed", &problems)
            expect(diskVersion() == 4,
                   "parked metadata was not upgraded to version 4 (got \(String(describing: diskVersion())))", &problems)

            let reopened = reload(f, at: f.directory)
            expect(reopened.parkedWork.count == 1
                   && reopened.parkedWork[0].recordID == parkedID
                   && reopened.parkedWork[0].stepText == nil,
                   "reloaded wordless parked work mismatch: \(reopened.parkedWork)", &problems)
            expect(reopened.focusNextStep == nil, "wordless park also appeared as ordinary focusNextStep", &problems)
            expect(reopened.dailyReviewSnapshot(on: f.clock.value).openSteps.isEmpty,
                   "wordless park leaked a blank open step into Day Review", &problems)
            return problems
        }
    }

    private static func resumeOrderingAndDeduplication() -> [String] {
        MainActor.assumeIsolated {
            var activated = false
            let f = Fixture(activate: { _, _ in activated = true }); defer { f.close() }
            var problems: [String] = []
            let t0 = f.clock.value

            let first = f.record(name: "Docs", workType: .learning,
                                 start: t0.addingTimeInterval(-1_800), end: t0.addingTimeInterval(-1_200), worked: 600)
            let second = f.record(name: "API cleanup", workType: .deepWork,
                                  start: t0.addingTimeInterval(-900), end: t0.addingTimeInterval(-300), worked: 600)
            let ordinary = f.record(name: "Budget", workType: .admin,
                                    start: t0.addingTimeInterval(-2_400), end: t0.addingTimeInterval(-2_000), worked: 400)
            expect(f.store.changeNextStep(.park("Finish section 2", at: first.end), for: first.id, expecting: nil) == .saved
                   && f.store.changeNextStep(.park("Check error codes", at: second.end), for: second.id, expecting: nil) == .saved
                   && f.store.changeNextStep(.save("Send spreadsheet"), for: ordinary.id, expecting: nil) == .saved,
                   "could not seed parked and ordinary steps", &problems)

            let parked = f.store.parkedWork
            expect(parked.map(\.recordID) == [second.id, first.id]
                   && parked.map(\.title) == ["API cleanup", "Docs"]
                   && parked.map(\.stepText) == ["Check error codes", "Finish section 2"],
                   "parkedWork order/fields mismatch: \(parked)", &problems)
            expect(f.store.focusNextStep?.source.id == ordinary.id,
                   "ordinary focusNextStep was hidden or replaced by parked session", &problems)

            let rows = FocusContinuationSource.rows(
                threads: f.store.continuableThreads,
                quickStarts: [QuickStart(id: "q1", name: "API cleanup", workType: .deepWork),
                              QuickStart(id: "q2", name: "Docs", workType: .learning)],
                limit: 3, featured: f.store.focusNextStep, parked: parked
            )
            expect(rows.isEmpty, "FocusContinuationSource duplicated parked or featured items: \(rows)", &problems)

            // Resume within 60m continues the same thread without launching apps.
            guard let withinOffer = f.store.parkedWorkOffer(for: second.id),
                  withinOffer.action == .continueThread else {
                return problems + ["missing continueThread offer for newest parked item"]
            }
            f.store.startFromNextStep(withinOffer)
            expect(f.engine.activeThreadID == second.threadID && !activated,
                   "Resume within 60m lost thread or activated an app", &problems)
            expect(f.store.parkedWork.map(\.recordID) == [first.id],
                   "active resumed session stayed in parkedWork", &problems)
            f.clock.advance(120)
            f.store.stop()
            expect(f.store.parkedWork.map(\.recordID) == [first.id],
                   "superseded session stayed in parkedWork", &problems)

            // Past 60m deadline: stale pre-expiry offer rejected; fresh offer starts new thread.
            guard let preExpiry = f.store.parkedWorkOffer(for: first.id),
                  preExpiry.action == .continueThread else {
                return problems + ["first should still be continuable before expiry"]
            }
            f.clock.advance(3_600)
            var redraws = 0
            let watching = f.store.objectWillChange.sink { _ in redraws += 1 }
            f.store.startFromNextStep(preExpiry)
            watching.cancel()
            expect(redraws > 0, "a stale offer was refused without redrawing it", &problems)
            expect(f.engine.state == .idle, "stale pre-expiry offer started work after 60m deadline", &problems)
            guard let postExpiry = f.store.parkedWorkOffer(for: first.id),
                  postExpiry.action == .startAgain else {
                return problems + ["expired parked item did not switch to startAgain"]
            }
            guard let expired = f.store.parkedWork.first(where: { $0.recordID == first.id }) else {
                return problems + ["expired parked work left the list"]
            }
            f.store.resumeParkedWork(expired)
            expect(f.engine.state == .running && f.engine.activeThreadID != first.threadID && !activated,
                   "expired Resume kept old thread or launched an app", &problems)
            return problems
        }
    }

    /// Four minutes of real work plus two minutes in another app on an automatic
    /// session with a five-minute minimum: stop() banks the two-minute trip,
    /// leaving four minutes (< 5m), so Park must refuse BEFORE mutating anything
    /// and leave the session running untouched.
    private static func minimumLengthWithAppTrip() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []
            f.engine.store.minimumRecordedSession = 300 // 5 minutes

            f.engine.start(workType: .deepWork, intent: "Coding", isAuto: true)
            let recordID = f.engine.activeRecordID
            let start = f.engine.sessionStartDate
            // 4 minutes of work + 2 minutes in another app = 6 minutes wall time.
            f.clock.advance(360)
            let tripBegan = start.addingTimeInterval(240)
            f.engine.tripUnderWay = { _ in tripBegan }
            f.store.refresh()

            let pausesBefore = f.engine.runningPausedSpans
            let result = f.store.parkRunningWork(on: .focus)
            if case .tooShort = result {
            } else {
                problems.append("expected .tooShort for 4m work + 2m trip under 5m minimum, got \(result)")
            }
            expect(f.engine.state == .running && f.engine.activeRecordID == recordID
                   && f.archive.records.isEmpty && !f.store.isParkFieldOpen,
                   "refused short session was stopped, discarded, or opened a Park field", &problems)
            expect(f.engine.runningPausedSpans == pausesBefore && f.engine.elapsed == 360,
                   "refused Park mutated pause spans or elapsed time on the running session", &problems)
            expect(f.store.correctionError != nil && f.store.correctionRetry == nil,
                   "refusal did not explain why without an invalid retry", &problems)

            // Once real work passes 5m (e.g. trip ended / work reached 5m+), parking records and banks the trip.
            f.engine.tripUnderWay = { end in end.addingTimeInterval(-30) } // 5m30s work >= 5m
            let ok = f.store.parkRunningWork(on: .focus)
            expect(ok == .parked(recordID), "expected .parked once net work met minimum, got \(ok)", &problems)
            let saved = f.archive.records.first { $0.id == recordID }
            expect(saved?.workSeconds == 330,
                   "expected banked trip to yield 330s worked, got \(String(describing: saved?.workSeconds))", &problems)
            return problems
        }
    }

    private static func refusedWritesAndRetry() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []

            // 1. Metadata write refused after session saved: session stays archived, words kept, retry saves marker only.
            var refuseMetadata = true
            let metadata = SessionMetadataArchive(directory: f.directory,
                                                  writeOverride: { _ in refuseMetadata ? "Disk full" : nil })
            let store = SessionStore(engine: f.engine, schedulesTicker: false, metadataArchive: metadata,
                                     now: { f.clock.value }, frontmostApplication: { nil })
            f.engine.start(workType: .deepWork, intent: "Migration")
            let recordID = f.engine.activeRecordID
            f.clock.advance(180)
            let parkedAt = f.clock.value
            store.refresh()

            let first = store.parkRunningWork(on: .focus)
            expect(first == .markerSaveFailed(recordID, "Disk full"),
                   "expected .markerSaveFailed, got \(first)", &problems)
            expect(f.archive.records.contains { $0.id == recordID && $0.end == parkedAt },
                   "session record was lost when parked marker write failed", &problems)
            expect(store.parkDraft?.markerSaved == false && store.parkDraft?.error == "Disk full",
                   "Park field did not stay open with marker error", &problems)
            store.parkDraft?.text = "Verify schema check"
            expect(store.holdsUnsavedWork, "holdsUnsavedWork was false for failed marker + words", &problems)

            let quitFail = store.saveNoteDraftsForQuit()
            expect(!quitFail.allSaved && quitFail.failedNextSteps == 1,
                   "quit pre-flight did not report unsaved parked marker: \(quitFail)", &problems)

            // Retry saves ONLY the marker onto `recordID` without touching a new running session.
            refuseMetadata = false
            f.engine.start(workType: .learning, intent: "Unrelated")
            let runningID = f.engine.activeRecordID
            let retry = store.saveParkNote()
            expect(retry == .parked(recordID) && !store.isParkFieldOpen,
                   "marker retry failed: \(retry)", &problems)
            expect(f.engine.state == .running && f.engine.activeRecordID == runningID,
                   "retrying parked marker touched the new running session", &problems)
            expect(store.parkedWork.first?.recordID == recordID
                   && store.parkedWork.first?.stepText == "Verify schema check"
                   && store.parkedWork.first?.parkedAt == parkedAt,
                   "retried parked work mismatch: \(store.parkedWork)", &problems)
            f.engine.discard()

            // 2. Session save itself refused: nothing is parked, and Retry parks the session rather than only ending it.
            var refuseArchive = true
            let failDir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: failDir) }
            let failArchive = SessionArchive(directory: failDir, now: { f.clock.value },
                                             writeOverride: { _ in refuseArchive ? "Archive read-only" : nil })
            let failEngine = SessionEngine(store: PersistenceStore(defaults: f.defaults),
                                           archive: failArchive, ownBundleID: "fc.park.fail",
                                           schedulesDwell: false, now: { f.clock.value })
            let failStore = SessionStore(engine: failEngine, schedulesTicker: false,
                                         metadataArchive: SessionMetadataArchive(directory: failDir),
                                         now: { f.clock.value }, frontmostApplication: { nil })
            failEngine.start(workType: .deepWork, intent: "Blocked stop")
            let blockedID = failEngine.activeRecordID
            f.clock.advance(120)
            failStore.refresh()
            let stopFailed = failStore.parkRunningWork(on: .panel)
            if case .failed = stopFailed {
            } else {
                problems.append("refused session save did not fail: \(stopFailed)")
            }
            expect(failEngine.state == .running && !failStore.isParkFieldOpen
                   && failStore.parkedWork.isEmpty && failStore.correctionError != nil
                   && failStore.canRetryCorrection,
                   "refused session stop offered no retry or parked anyway", &problems)
            refuseArchive = false
            _ = failStore.retryLastCorrection()
            expect(failEngine.state == .idle && failStore.parkedWork.map(\.recordID) == [blockedID],
                   "Retry after a refused Park ended the session without parking it", &problems)
            expect(failStore.showsParkCapture(on: .focus),
                   "Retry after a refused shortcut Park left the note field on a panel nobody can see", &problems)

            // 3. An ordinary Stop that is refused still leaves the app trip out, so coming back does not count it.
            let tripDir = SelfTest.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: tripDir) }
            let tripEngine = SessionEngine(store: PersistenceStore(defaults: f.defaults),
                                           archive: SessionArchive(directory: tripDir, now: { f.clock.value },
                                                                   writeOverride: { _ in "Archive read-only" }),
                                           ownBundleID: "fc.park.trip", schedulesDwell: false, now: { f.clock.value })
            tripEngine.start(workType: .deepWork, intent: "Coding", isAuto: true)
            f.clock.advance(360)
            tripEngine.tripUnderWay = { end in end.addingTimeInterval(-120) }
            expect(!tripEngine.stop() && tripEngine.state == .running, "the refused Stop ended the session", &problems)
            tripEngine.tripUnderWay = { _ in nil }
            expect(tripEngine.elapsed == 240,
                   "a refused Stop counted the app trip as work: \(tripEngine.elapsed)", &problems)
            return problems
        }
    }

    private static func newSessionPomodoroAndUnsavedWords() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []
            var refuseMetadata = false
            let metadata = SessionMetadataArchive(directory: f.directory,
                                                  writeOverride: { _ in refuseMetadata ? "Read-only" : nil })
            let store = SessionStore(engine: f.engine, schedulesTicker: false, metadataArchive: metadata,
                                     now: { f.clock.value }, frontmostApplication: { nil })

            // Park session 1 and type unsaved words without pressing Return.
            f.engine.start(workType: .deepWork, intent: "First task")
            let firstID = f.engine.activeRecordID
            f.clock.advance(120)
            store.refresh()
            expect(store.parkRunningWork(on: .focus) == .parked(firstID), "first park failed", &problems)
            store.parkDraft?.text = "Important unfinished detail"

            // Start session 2 + a 1m Pomodoro with auto-start break while the Park field is open.
            f.engine.store.pomodoroAutoStartBreak = true
            f.engine.store.pomodoroPreset = .custom
            f.engine.store.pomodoroCustom = PomodoroCustomConfig(workMinutes: 1, shortBreakMinutes: 1,
                                                                 longBreakEvery: 4, longBreakMinutes: 5)
            f.engine.start(workType: .learning, intent: "Second task")
            let secondID = f.engine.activeRecordID
            store.refresh()
            expect(store.startPomodoro(), "Pomodoro could not start while Park field was open", &problems)
            expect(store.parkDraft?.recordID == firstID
                   && store.parkDraft?.text == "Important unfinished detail",
                   "starting a new session dropped or cleared unsaved Park words", &problems)

            // Pomodoro reaches 0:00 and starts its break completely unaffected by the open Park field.
            f.clock.advance(65)
            store.runTick()
            expect(store.isOnBreak, "open Park field blocked Pomodoro auto-start break", &problems)
            store.endBreak()
            f.clock.advance(70)
            store.refresh()
            let thirdID = f.engine.activeRecordID
            expect(store.parkDraft?.recordID == firstID
                   && store.parkDraft?.text == "Important unfinished detail",
                   "break/Pomodoro lost unsaved Park words", &problems)

            // A later Park while unsaved words fail to save must refuse to open a new field or stop the session.
            refuseMetadata = true
            let blocked = store.parkRunningWork(on: .popover)
            expect(blocked == .failed("Read-only"), "expected refused save of prior words, got \(blocked)", &problems)
            expect(f.engine.state == .running && f.engine.activeRecordID == thirdID
                   && store.parkDraft?.recordID == firstID
                   && store.parkDraft?.text == "Important unfinished detail"
                   && store.parkDraft?.error == "Read-only"
                   && store.showsParkCapture(on: .popover),
                   "failed save of prior words stopped the new session or discarded the words", &problems)

            // Once writable, pressing Park saves the earlier words FIRST, then parks the new session.
            refuseMetadata = false
            let ok = store.parkRunningWork(on: .focus)
            expect(ok == .parked(thirdID), "later Park after writable did not succeed: \(ok)", &problems)
            expect(store.sessionMetadata(for: firstID)?.nextStep?.text == "Important unfinished detail"
                   && store.parkDraft?.recordID == thirdID && secondID != thirdID,
                   "later Park did not save prior words before opening the new field", &problems)
            return problems
        }
    }

    private static func panelClosesWhenFocusTakesOver() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []
            let panel = ParkWorkPanel(store: f.store)
            defer { panel.dismiss() }

            f.engine.start(workType: .deepWork, intent: "Global park")
            let id = f.engine.activeRecordID
            f.clock.advance(120)
            f.store.refresh()

            expect(f.store.parkRunningWork(on: .panel) == .parked(id), "panel park failed", &problems)
            panel.show()
            expect(panel.isPresented && f.store.showsParkCapture(on: .panel)
                   && !f.store.showsParkCapture(on: .focus),
                   "floating ParkWorkPanel did not present on .panel", &problems)

            // A field open elsewhere never hides the card here: that surface may be closed.
            expect(f.store.visibleParkedWork(on: .focus).map(\.recordID) == [id]
                   && f.store.visibleParkedWork(on: .popover).map(\.recordID) == [id],
                   "a field open in the panel hid the parked card in Focus or the menu bar", &problems)

            // Focus takes over ownership of the single field -> floating panel must close immediately.
            f.store.moveParkField(to: .focus)
            expect(!panel.isPresented && !f.store.showsParkCapture(on: .panel)
                   && f.store.showsParkCapture(on: .focus),
                   "floating panel stayed open after Focus took over", &problems)
            expect(f.store.visibleParkedWork(on: .focus).isEmpty,
                   "the session being edited in Focus also showed as a card there", &problems)
            return problems
        }
    }

    /// An automatic session with 30m of editor beats followed by 25m of design
    /// beats qualifies for automatic splitting (`SplitAutomaticChecks`). Parking
    /// it must keep the record whole, including on the very first refresh.
    private static func parkedAutomaticSessionStaysWhole() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let r = SplitAutomaticChecks.rig() else { return ["could not build split rig"] }
            defer { r.close() }

            let steps = [ActivityTraces.step(ActivityTraces.editor, 30, .keys), SplitAutomaticChecks.design]
            let beats = BeatTrace.beats(steps, from: SplitAutomaticChecks.start)
            for beat in beats { try? r.evidence.archive.append(beat) }
            let end = beats.last?.end ?? SplitAutomaticChecks.start

            r.clock.value = SplitAutomaticChecks.start
            r.engine.start(workType: .learning, intent: "Coding", isAuto: true, nameByApp: true)
            let id = r.engine.activeRecordID
            r.clock.value = end
            r.store.refresh()

            let parked = r.store.parkRunningWork(on: .focus)
            expect(parked == .parked(id), "could not park automatic session: \(parked)", &problems)
            expect(r.engine.archive.records.count == 1 && r.engine.archive.records.first?.id == id,
                   "parked automatic session was split on the first refresh after Park", &problems)
            // Advance past the open-beat guard (30s) and run automatic split sweep again.
            r.clock.advance(600)
            r.store.writeActivitySnapshots()
            r.store.refresh()

            expect(r.engine.archive.records.count == 1 && r.engine.archive.records.first?.id == id,
                   "parked automatic session was split into \(r.engine.archive.records.count) records", &problems)
            if let saved = r.engine.archive.records.first {
                expect(saved.splitsItself && r.store.splitMoment(in: saved) != nil,
                       "parked session did not genuinely qualify for an automatic split", &problems)
            }
            expect(r.store.parkedWork.first?.recordID == id,
                   "parked automatic session lost its parkedWork entry", &problems)

            // Splitting it by hand waits too, and works again once it is no longer parked.
            let cut = SplitAutomaticChecks.start.addingTimeInterval(1_800)
            let tail = SplitTail(name: "Design", workType: .admin, source: .user, nameByApp: false)
            expect(!r.store.splitSession(recordID: id, at: cut, tail: tail)
                   && r.engine.archive.records.count == 1,
                   "a parked session was split by hand", &problems)
            if let item = r.store.parkedWork.first { _ = r.store.dismissParkedWork(item) }
            expect(r.store.splitSession(recordID: id, at: cut, tail: tail)
                   && r.engine.archive.records.count == 2,
                   "a dismissed parked session could not be split by hand", &problems)
            return problems
        }
    }

    private static func globalShortcutConflictsAndSettings() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-park-shortcut-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }

            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            expect(persistence.parkGlobalShortcut == nil, "park global shortcut must be unset by default", &problems)

            let model = SettingsModel(store: persistence, isTrackingEnabled: true,
                                      onChange: {}, onTrackingChanged: { _ in })
            model.applyGlobalShortcut = { _ in true }
            model.applyParkGlobalShortcut = { _ in true }

            // Refuses Command-only.
            model.setParkGlobalShortcut(GlobalShortcut(keyCode: 35, modifiers: GlobalShortcut.command, keyLabel: "P"))
            expect(model.parkGlobalShortcut == nil && model.parkGlobalShortcutMessage != nil,
                   "Command-only park shortcut was not refused", &problems)

            // Same physical keyCode + modifiers with a DIFFERENT layout label must conflict in both directions.
            let standardDifferentLabel = GlobalShortcut(
                keyCode: GlobalShortcut.standard.keyCode,
                modifiers: GlobalShortcut.standard.modifiers,
                keyLabel: "Espace"
            )
            model.setParkGlobalShortcut(standardDifferentLabel)
            expect(model.parkGlobalShortcut == nil && model.parkGlobalShortcutMessage != nil,
                   "same keyCode+modifiers with different label bypassed Park conflict check", &problems)

            let parkQWERTY = GlobalShortcut(keyCode: 12, modifiers: GlobalShortcut.control | GlobalShortcut.option,
                                            keyLabel: "Q")
            model.setParkGlobalShortcut(parkQWERTY)
            expect(model.parkGlobalShortcut == parkQWERTY && model.parkGlobalShortcutMessage == nil,
                   "valid park global shortcut did not save", &problems)

            let startAZERTY = GlobalShortcut(keyCode: 12, modifiers: GlobalShortcut.control | GlobalShortcut.option,
                                             keyLabel: "A")
            model.setGlobalShortcut(startAZERTY)
            expect(model.globalShortcut == .standard && model.globalShortcutMessage != nil,
                   "same keyCode+modifiers with different label bypassed Start/Stop conflict check", &problems)

            // Restore Defaults clears Park shortcut back to nil and restores Start/Stop to standard.
            model.restoreDefaults(for: .keyboard)
            expect(model.parkGlobalShortcut == nil && model.globalShortcut == .standard,
                   "Restore Defaults on Keyboard did not clear Park shortcut", &problems)

            expect(SettingsSearchEngine.catalog.contains { $0.id == "keyboard.park" && $0.section == .keyboard },
                   "Settings search catalogue is missing keyboard.park", &problems)
            expect(SettingsSection.keyboard.controlLabels.contains("Park running work from any app"),
                   "SettingsSection.keyboard.controlLabels is missing Park shortcut label", &problems)
            expect(SettingsHelpText.globalShortcutHelp.contains { $0.name == "Park running work from any app" },
                   "SettingsHelpText is missing Park global shortcut entry", &problems)
            return problems
        }
    }

    private static func cacheStabilityLifecycleAndLayout() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []

            // Unchanged refreshes must not rebuild the parked-work cache (empty or populated).
            _ = f.store.parkedWork
            let buildsEmpty = f.store.parkedWorkCacheBuildCount
            f.store.refresh()
            _ = f.store.parkedWork
            f.store.refresh()
            _ = f.store.parkedWork
            expect(f.store.parkedWorkCacheBuildCount == buildsEmpty,
                   "unchanged refresh rebuilt empty parked-work cache (\(buildsEmpty) -> \(f.store.parkedWorkCacheBuildCount))",
                   &problems)

            // Park a session, verify cache builds once and stays stable across unchanged refreshes.
            f.engine.start(workType: .deepWork, intent: "Client bug")
            let id = f.engine.activeRecordID
            f.clock.advance(180)
            f.store.refresh()
            expect(f.store.parkRunningWork(on: .focus) == .parked(id), "could not park session", &problems)
            f.store.parkDraft?.text = "Check logs"
            expect(f.store.saveParkNote() == .parked(id), "could not save park words", &problems)
            _ = f.store.parkedWork
            let buildsPopulated = f.store.parkedWorkCacheBuildCount
            f.store.refresh()
            _ = f.store.parkedWork
            f.store.refresh()
            _ = f.store.parkedWork
            expect(f.store.parkedWorkCacheBuildCount == buildsPopulated,
                   "unchanged refresh rebuilt populated parked-work cache (\(buildsPopulated) -> \(f.store.parkedWorkCacheBuildCount))",
                   &problems)

            // Removal -> Undo -> Erasure past removalUndoPeriod.
            guard let record = f.archive.records.first(where: { $0.id == id }) else {
                return problems + ["parked record missing from archive"]
            }
            expect(f.store.removeSession(f.row(for: record)) && f.store.parkedWork.isEmpty,
                   "removing parked session did not remove it from parkedWork", &problems)
            expect(f.store.undoLastCorrection() && f.store.parkedWork.map(\.recordID) == [id],
                   "Undo did not restore parked work", &problems)
            expect(f.store.removeSession(f.row(for: record)), "could not remove parked session for erasure", &problems)
            f.clock.advance(SessionStoreCorrectionState.removalUndoPeriod + 1)
            f.store.refresh()
            let afterErase = reload(f, at: f.directory)
            expect(afterErase.parkedWork.isEmpty && afterErase.sessionMetadata(for: id)?.nextStep == nil,
                   "erased parked session survived in metadata", &problems)
            let onDisk = ["session-metadata.json", "session-metadata-journal.jsonl"].compactMap {
                try? String(contentsOf: f.directory.appendingPathComponent($0), encoding: .utf8)
            }
            expect(!onDisk.contains { $0.contains("Check logs") },
                   "erased parked words remained on disk", &problems)

            // Layout across 80%, 100%, 160% zoom.
            let end = f.clock.value
            let first = f.record(name: "Long session name for layout verification",
                                 start: end.addingTimeInterval(-900), end: end.addingTimeInterval(-300), worked: 600)
            let second = f.record(name: "Second parked session",
                                  start: end.addingTimeInterval(-1_800), end: end.addingTimeInterval(-1_200), worked: 600)
            _ = f.store.changeNextStep(.park("Finish the parser retry loop and add edge checks", at: first.end),
                                       for: first.id, expecting: nil)
            _ = f.store.changeNextStep(.park("", at: second.end), for: second.id, expecting: nil)

            for percent in [80, 100, 160] {
                InterfaceZoomChecks.withZoom(percent) {
                    let metrics = PopoverMetrics.fitting(CGSize(width: 1_440, height: 900))
                    let menu = metrics.width - 2 * (metrics.outerPadding + Tokens.Space.l)
                    for compact in [true, false] {
                        let budget = compact ? menu : 900.zoomed
                        let card = VStack { ParkedWorkCard(store: f.store, surface: .focus, compact: compact) }
                            .environment(\.parkedWorkInitiallyExpanded, true)
                            .zoomRoot()
                        let size = NSHostingController(rootView: card).sizeThatFits(
                            in: CGSize(width: budget, height: 2_000))
                        if size.width > budget + 1 || size.height < AccessibilityMetrics.minimumTargetSize {
                            problems.append("ParkedWorkCard at \(percent)% compact=\(compact) needed \(size) in \(budget)")
                        }
                    }
                }
            }
            return problems
        }
    }
}
