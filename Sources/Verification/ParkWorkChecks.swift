import AppKit
import Foundation
import SwiftUI

/// Guards Feature B (Park work when interrupted): capture timing, Escape cancel,
/// wordless parking, metadata versioning, idle card & Resume continuation rules,
/// save-failure preservation, short sessions, automatic-start hold, midnight,
/// breaks, away questions, Pomodoro, Undo/removal/erasure, relaunch, two windows,
/// optional global shortcut, and Feature D's read-only `parkedWork` list.
enum ParkWorkChecks: CheckSuite {
    private typealias Fixture = ContinuationChecks.Fixture

    static let tests: [(String, () -> [String])] = [
        ("Parking ends at press time, keeps words in nextStep, and Escape leaves the session untouched",
         parkTimingAndCancel),
        ("Wordless parking stays resumable and protects metadata from older Daybook versions",
         wordlessAndVersioning),
        ("Idle parked work replaces nextStep, exposes parkedWork newest first, and resumes by continuation rules",
         resumeOrderingAndDeduplication),
        ("A refused metadata write keeps both the ended session and typed words for retry",
         refusedMetadataWrite),
        ("Very short sessions refuse to park without losing work, and parking holds automatic restarts",
         shortSessionsAndAutoHold),
        ("Parking across midnight ends before midnight and stays resumable after",
         midnightBoundary),
        ("Away questions, breaks and Pomodoro rounds stay safe around parking",
         awayBreaksAndPomodoro),
        ("Removal, Undo, erasure, relaunch and two open windows keep parked work honest",
         lifecycleRelaunchAndTwoWindows),
        ("The optional Park global shortcut defaults off, guards conflicts, and appears in Settings",
         globalShortcutAndSettings),
        ("Park capture and parked work cards fit Focus and the popover across zoom levels",
         layoutFitsAcrossZoom),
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

    private static func parkTimingAndCancel() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []
            let start = f.clock.value
            f.engine.start(workType: .deepWork, intent: "Parser refactor")
            let recordID = f.engine.activeRecordID
            f.store.refresh()

            // Open Park, type, then cancel: session must remain running untouched.
            f.clock.advance(180)
            expect(f.store.canPark && f.store.beginParking(on: .focus), "could not open Park field", &problems)
            f.store.parkDraft?.text = "Wait, false alarm"
            f.clock.advance(45)
            f.store.cancelParking()
            expect(!f.store.isParking && f.engine.state == .running && f.engine.activeRecordID == recordID
                   && f.archive.records.isEmpty,
                   "cancelling Park touched the running session or wrote a record", &problems)

            // Press Park at T_park, type for 30s, confirm at T_confirm: session must end at T_park.
            let parkPressedAt = f.clock.value
            expect(f.store.beginParking(on: .focus), "could not reopen Park field", &problems)
            f.store.parkDraft?.text = "  Check line 42 in parser  "
            f.clock.advance(30)
            let result = f.store.confirmParking()
            expect(result == .parked(recordID), "expected .parked, got \(result)", &problems)
            expect(f.engine.state == .idle && !f.store.isParking && f.store.nextStepPrompt == nil,
                   "parking did not return cleanly to idle without a duplicate next-step prompt", &problems)
            let saved = f.archive.records.first { $0.id == recordID }
            expect(saved?.end == parkPressedAt,
                   "session ended at \(String(describing: saved?.end)) instead of Park press \(parkPressedAt)", &problems)
            expect(saved?.start == start && saved?.workSeconds == 225,
                   "worked time included typing seconds: got \(String(describing: saved?.workSeconds))", &problems)
            let step = f.store.sessionMetadata(for: recordID)?.nextStep
            expect(step?.text == "Check line 42 in parser" && step?.parkedAt == parkPressedAt,
                   "parked words were not stored in SessionMetadata.nextStep: \(String(describing: step))", &problems)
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

            // Ordinary note stays at version 2.
            let ordinary = f.record(name: "Ordinary", start: f.clock.value.addingTimeInterval(-300),
                                    end: f.clock.value.addingTimeInterval(-120), worked: 180)
            expect(f.store.metadataArchive.saveNote("Just a note", for: ordinary.id) == .saved
                   && diskVersion() == 2,
                   "ordinary note did not stay at version 2 (got \(String(describing: diskVersion())))", &problems)

            // Park a session with NO typed words.
            f.engine.start(workType: .admin, intent: "Inbox triage")
            let parkedID = f.engine.activeRecordID
            f.clock.advance(120)
            let pressedAt = f.clock.value
            f.store.refresh()
            expect(f.store.beginParking(on: .popover), "could not open Park in popover", &problems)
            f.store.parkDraft?.text = "   "
            f.clock.advance(10)
            expect(f.store.confirmParking() == .parked(parkedID), "wordless park failed", &problems)
            expect(diskVersion() == 4,
                   "parked metadata was not upgraded to version 4 (got \(String(describing: diskVersion())))", &problems)

            // Reload from disk and confirm wordless parked work survives and is resumable.
            let reopened = reload(f, at: f.directory)
            expect(reopened.parkedWork.count == 1
                   && reopened.parkedWork[0].recordID == parkedID
                   && reopened.parkedWork[0].title == "Inbox triage"
                   && reopened.parkedWork[0].stepText == nil
                   && reopened.parkedWork[0].parkedAt == pressedAt,
                   "reloaded wordless parked work mismatch: \(reopened.parkedWork)", &problems)
            expect(reopened.focusNextStep == nil,
                   "wordless parked session also appeared as ordinary focusNextStep", &problems)
            expect(reopened.dailyReviewSnapshot(on: f.clock.value).openSteps.isEmpty,
                   "wordless parked session leaked a blank open step into Day Review", &problems)

            // Resume wordless parked work.
            reopened.resumeParkedWork(reopened.parkedWork[0])
            expect(reopened.engine.state == .running && reopened.engine.sessionName == "Inbox triage",
                   "resuming wordless parked work did not start the session", &problems)
            expect(reopened.parkedWork.isEmpty, "active resumed session still listed in parkedWork", &problems)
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

            // Order is newest parkedAt first; ordinary nextStep is separate and parked items never duplicate.
            let parked = f.store.parkedWork
            expect(parked.map(\.recordID) == [second.id, first.id],
                   "parkedWork not newest first: \(parked.map(\.title))", &problems)
            expect(parked.map(\.title) == ["API cleanup", "Docs"]
                   && parked.map(\.stepText) == ["Check error codes", "Finish section 2"],
                   "parkedWork fields mismatch: \(parked)", &problems)
            expect(f.store.focusNextStep?.source.id == ordinary.id,
                   "ordinary focusNextStep was hidden or replaced by parked session", &problems)

            // FocusContinuationSource excludes both parked items and featured step.
            let rows = FocusContinuationSource.rows(
                threads: f.store.continuableThreads,
                quickStarts: [QuickStart(id: "q1", name: "API cleanup", workType: .deepWork),
                              QuickStart(id: "q2", name: "Docs", workType: .learning)],
                limit: 3, featured: f.store.focusNextStep, parked: parked
            )
            expect(rows.isEmpty, "FocusContinuationSource duplicated parked or featured items: \(rows)", &problems)

            // Resume newest within 60 minutes -> continues same thread without launching apps.
            guard let withinOffer = f.store.parkedWorkOffer(for: second.id) else {
                return problems + ["missing offer for newest parked item"]
            }
            expect(withinOffer.action == .continueThread, "expected continueThread within 60m", &problems)
            f.store.startFromNextStep(withinOffer)
            expect(f.engine.activeThreadID == second.threadID && !activated,
                   "Resume within 60m lost thread or activated an app", &problems)
            // While second is running, first is still parked (for Feature D), second is not.
            expect(f.store.parkedWork.map(\.recordID) == [first.id],
                   "while running second, parkedWork should keep only first: \(f.store.parkedWork.map(\.title))", &problems)
            f.clock.advance(120)
            f.store.stop()
            expect(f.store.parkedWork.map(\.recordID) == [first.id],
                   "after completing resumed stretch of second, second stayed in parkedWork", &problems)

            // Advance past 60m expiry for `first`: stale continueThread offer rejected; fresh offer starts new thread.
            guard let preExpiry = f.store.parkedWorkOffer(for: first.id), preExpiry.action == .continueThread else {
                return problems + ["first should still be continuable before expiry"]
            }
            f.clock.advance(3_600)
            f.store.startFromNextStep(preExpiry)
            expect(f.engine.state == .idle, "stale pre-expiry offer started work after 60m deadline", &problems)
            guard let postExpiry = f.store.parkedWorkOffer(for: first.id), postExpiry.action == .startAgain else {
                return problems + ["expired parked item did not switch to startAgain"]
            }
            f.store.startFromNextStep(postExpiry)
            expect(f.engine.state == .running && f.engine.activeThreadID != first.threadID && !activated,
                   "expired Resume kept old thread or launched an app", &problems)
            return problems
        }
    }

    private static func refusedMetadataWrite() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []
            var refuse = true
            let metadata = SessionMetadataArchive(directory: f.directory,
                                                  writeOverride: { _ in refuse ? "Disk full" : nil })
            let store = SessionStore(engine: f.engine, schedulesTicker: false, metadataArchive: metadata,
                                     now: { f.clock.value }, frontmostApplication: { nil })
            f.engine.start(workType: .deepWork, intent: "Migration")
            let recordID = f.engine.activeRecordID
            f.clock.advance(180)
            let parkedAt = f.clock.value
            store.refresh()

            expect(store.beginParking(on: .focus), "could not begin parking", &problems)
            store.parkDraft?.text = "Verify schema check"
            f.clock.advance(15)

            let firstAttempt = store.confirmParking()
            expect(firstAttempt == .failed("Disk full"), "expected failed write, got \(firstAttempt)", &problems)
            expect(f.archive.records.contains { $0.id == recordID && $0.end == parkedAt },
                   "session record was lost when metadata save failed", &problems)
            expect(store.parkDraft?.sessionEnded == true
                   && store.parkDraft?.text == "Verify schema check"
                   && store.parkDraft?.error == "Disk full",
                   "typed words or error were lost after metadata save failure", &problems)
            expect(store.holdsUnsavedWork, "holdsUnsavedWork was false with pending failed park note", &problems)

            // Quit pre-flight retries and reports failure while storage is still refusing.
            let quitFail = store.saveNoteDraftsForQuit()
            expect(!quitFail.allSaved && quitFail.failedNextSteps == 1,
                   "quit pre-flight did not report unsaved parked step: \(quitFail)", &problems)

            // Once storage is writable again, retrying saves cleanly onto the archived record.
            refuse = false
            let retry = store.confirmParking()
            expect(retry == .parked(recordID) && store.parkDraft == nil,
                   "retry after writable storage failed: \(retry)", &problems)
            expect(store.parkedWork.first?.recordID == recordID
                   && store.parkedWork.first?.stepText == "Verify schema check"
                   && store.parkedWork.first?.parkedAt == parkedAt,
                   "retried parked work did not appear with preserved text and timestamp", &problems)
            return problems
        }
    }

    private static func shortSessionsAndAutoHold() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []
            f.engine.store.minimumRecordedSession = 60

            // 20-second session: parking refuses without stopping or losing typed words.
            f.engine.start(workType: .deepWork, intent: "Quick fix")
            let recordID = f.engine.activeRecordID
            f.clock.advance(20)
            f.store.refresh()
            expect(f.store.beginParking(on: .focus), "could not open Park on short session", &problems)
            f.store.parkDraft?.text = "Line 9"
            let shortResult = f.store.confirmParking()
            if case .failed = shortResult {
            } else {
                problems.append("short session unexpectedly parked: \(shortResult)")
            }
            expect(f.engine.state == .running && f.engine.activeRecordID == recordID
                   && f.store.parkDraft?.text == "Line 9" && f.store.parkDraft?.sessionEnded == false,
                   "refusing short session lost the session or typed words", &problems)

            // Once past minimumRecordedSession, re-opening Park succeeds and holds automatic starts.
            f.store.cancelParking()
            f.clock.advance(60)
            f.store.refresh()
            expect(f.store.beginParking(on: .focus), "could not reopen Park after reaching minimum", &problems)
            f.store.parkDraft?.text = "Line 9"
            expect(f.store.confirmParking() == .parked(recordID), "valid session failed to park", &problems)
            expect(f.engine.store.automaticStartsHeldSince != nil,
                   "parking did not hold automatic starts", &problems)
            let usage = AppUsageSnapshot(archive: AppUsageArchive(directory: f.directory, now: { f.clock.value }),
                                         tracker: nil)
            expect(f.store.automaticStartsHeld(at: f.clock.value.addingTimeInterval(60), usage: usage),
                   "automatic starts were not held immediately after parking", &problems)
            return problems
        }
    }

    private static func midnightBoundary() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []
            let midnight = Calendar.current.startOfDay(for: f.clock.value)
            f.clock.value = midnight.addingTimeInterval(-600) // 11:50 pm
            f.engine.start(workType: .deepWork, intent: "Late deploy")
            let id = f.engine.activeRecordID
            f.clock.advance(480) // 11:58 pm
            let pressedAt = f.clock.value
            f.store.refresh()
            expect(f.store.beginParking(on: .focus), "could not press Park before midnight", &problems)
            f.store.parkDraft?.text = "Finish smoke check"
            f.clock.advance(180) // 12:01 am next day
            expect(f.store.confirmParking() == .parked(id), "parking across midnight failed", &problems)
            let saved = f.archive.records.first { $0.id == id }
            expect(saved?.end == pressedAt && Calendar.current.isDate(saved!.end, inSameDayAs: saved!.start),
                   "midnight park spilled into the next day: \(String(describing: saved))", &problems)
            expect(f.store.parkedWork.first?.recordID == id,
                   "parked work from before midnight did not show after midnight", &problems)
            f.store.resumeParkedWork(f.store.parkedWork[0])
            expect(f.engine.state == .running && f.engine.activeThreadID == saved?.threadID,
                   "resuming within 60m across midnight did not continue the thread", &problems)
            return problems
        }
    }

    private static func awayBreaksAndPomodoro() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []

            // Break blocks Park.
            f.engine.start(workType: .deepWork, intent: "Spec")
            f.clock.advance(120)
            f.store.refresh()
            f.store.startBreak()
            expect(!f.store.canPark && !f.store.beginParking(on: .focus),
                   "Park was allowed while on a break", &problems)
            f.store.endBreak()
            f.store.refresh()

            // Pomodoro: while Park field is open, auto-start break is held; confirming stops Pomodoro per setting.
            f.engine.store.pomodoroOnSessionStop = .endPomodoro
            f.engine.store.pomodoroAutoStartBreak = true
            f.engine.store.pomodoroPreset = .custom
            f.engine.store.pomodoroCustom = PomodoroCustomConfig(workMinutes: 2, shortBreakMinutes: 1,
                                                                 longBreakEvery: 4, longBreakMinutes: 5)
            expect(f.store.startPomodoro(), "could not start Pomodoro", &problems)
            // Advance past minimumRecordedSession so the resumed stretch after the break is recordable.
            f.clock.advance(70)
            f.store.refresh()
            expect(f.store.beginParking(on: .focus), "could not open Park during Pomodoro", &problems)
            f.store.parkDraft?.text = "Before round ended"
            f.clock.advance(60)
            f.store.runTick()
            expect(!f.store.isOnBreak && f.engine.state == .running,
                   "Pomodoro auto-started a break while Park field was open", &problems)
            let parkedID = f.engine.activeRecordID
            expect(f.store.confirmParking() == .parked(parkedID), "parking during Pomodoro failed", &problems)
            expect(f.store.activePomodoro == nil,
                   "Pomodoro did not end on park when pomodoroOnSessionStop == .endPomodoro", &problems)

            // Away question blocks opening and confirming Park (preserving typed words).
            f.engine.start(workType: .deepWork, intent: "Review")
            f.clock.advance(120)
            f.store.refresh()
            expect(f.store.beginParking(on: .focus), "could not open Park before away", &problems)
            f.store.parkDraft?.text = "Keep these words"
            f.engine.transition(on: .awayBegan(trigger: .screenLock))
            f.clock.advance(1_200)
            f.engine.transition(on: .awayEnded)
            _ = f.store.catchUpWithEngine()
            expect(f.store.hasUnresolvedAwayDecision && !f.store.canPark,
                   "away question did not block canPark", &problems)
            if case .failed = f.store.confirmParking() {
            } else {
                problems.append("confirmParking bypassed an unresolved away question")
            }
            expect(f.store.parkDraft?.text == "Keep these words",
                   "away question wiped typed Park words", &problems)
            return problems
        }
    }

    private static func lifecycleRelaunchAndTwoWindows() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []

            // Two windows: moving capture between surfaces keeps parkedAt and typed words.
            f.engine.start(workType: .deepWork, intent: "Client bug")
            let id = f.engine.activeRecordID
            f.clock.advance(180)
            let pressedAt = f.clock.value
            f.store.refresh()
            expect(f.store.beginParking(on: .focus), "could not open Park on focus", &problems)
            f.store.parkDraft?.text = "Check logs"
            f.clock.advance(10)
            expect(f.store.beginParking(on: .popover), "could not hand off Park to popover", &problems)
            expect(f.store.showsParkCapture(on: .popover) && !f.store.showsParkCapture(on: .focus)
                   && f.store.parkDraft?.parkedAt == pressedAt && f.store.parkDraft?.text == "Check logs",
                   "two-surface handoff duplicated capture or lost timestamp/text", &problems)
            expect(f.store.holdsUnsavedWork, "open Park field did not hold automatic update relaunch", &problems)

            // Relaunch with Park field open (before confirming): running session restores untouched, no parked item.
            f.engine.persist()
            let relaunched = reload(f, at: f.directory)
            if let snapshot = relaunched.engine.launchSnapshot() {
                relaunched.engine.restore(from: snapshot, awayAtLaunch: false)
                relaunched.refresh()
            }
            expect(relaunched.engine.state == .running && relaunched.engine.activeRecordID == id
                   && !relaunched.isParking && relaunched.parkedWork.isEmpty,
                   "relaunch with open Park field lost the running session or invented parked work", &problems)

            // Confirm park, then test removal -> Undo -> erasure past Undo period.
            expect(f.store.confirmParking() == .parked(id), "could not park session", &problems)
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

            // Another window stops a session while Park draft has typed words: refuse without touching new session.
            f.engine.start(workType: .deepWork, intent: "First task")
            f.clock.advance(120)
            f.store.refresh()
            expect(f.store.beginParking(on: .focus), "could not open Park on First task", &problems)
            f.store.parkDraft?.text = "Unsaved note"
            f.store.stop()
            f.engine.start(workType: .learning, intent: "Second task")
            let secondID = f.engine.activeRecordID
            f.store.refresh()
            if case .failed = f.store.confirmParking() {
            } else {
                problems.append("stale Park draft stopped a different session")
            }
            expect(f.engine.state == .running && f.engine.activeRecordID == secondID
                   && f.store.parkDraft?.text == "Unsaved note",
                   "stale Park confirm disturbed the new session or dropped typed words", &problems)
            return problems
        }
    }

    private static func globalShortcutAndSettings() -> [String] {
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

            // Refuses Command-only and refuses colliding with Start/Stop shortcut.
            model.setParkGlobalShortcut(GlobalShortcut(keyCode: 35, modifiers: GlobalShortcut.command, keyLabel: "P"))
            expect(model.parkGlobalShortcut == nil && model.parkGlobalShortcutMessage != nil,
                   "Command-only park shortcut was not refused", &problems)
            model.setParkGlobalShortcut(.standard)
            expect(model.parkGlobalShortcut == nil && model.parkGlobalShortcutMessage?.contains("⌃⌥Space") == true,
                   "colliding park shortcut was not refused", &problems)

            let parkChord = GlobalShortcut(keyCode: 35, modifiers: GlobalShortcut.control | GlobalShortcut.option,
                                           keyLabel: "P")
            model.setParkGlobalShortcut(parkChord)
            expect(model.parkGlobalShortcut == parkChord && model.parkGlobalShortcutMessage == nil,
                   "valid park global shortcut did not save", &problems)

            // Setting Start/Stop to the same chord as Park is refused.
            model.setGlobalShortcut(parkChord)
            expect(model.globalShortcut == .standard && model.globalShortcutMessage != nil,
                   "Start/Stop shortcut did not reject collision with Park shortcut", &problems)

            // Restore Defaults clears Park shortcut back to nil and restores Start/Stop to standard.
            model.restoreDefaults(for: .keyboard)
            expect(model.parkGlobalShortcut == nil && model.globalShortcut == .standard,
                   "Restore Defaults on Keyboard did not clear Park shortcut", &problems)

            // Search catalogue, controlLabels and help text stay in sync.
            expect(SettingsSearchEngine.catalog.contains { $0.id == "keyboard.park" && $0.section == .keyboard },
                   "Settings search catalogue is missing keyboard.park", &problems)
            expect(SettingsSection.keyboard.controlLabels.contains("Park running work from any app"),
                   "SettingsSection.keyboard.controlLabels is missing Park shortcut label", &problems)
            expect(SettingsHelpText.globalShortcutHelp.contains { $0.name == "Park running work from any app" },
                   "SettingsHelpText is missing Park global shortcut entry", &problems)
            return problems
        }
    }

    private static func layoutFitsAcrossZoom() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            var problems: [String] = []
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
                        let card = VStack { ParkedWorkCard(store: f.store, compact: compact) }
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
