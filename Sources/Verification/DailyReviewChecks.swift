import AppKit
import Foundation
import SwiftUI

/// The optional daily review: what it reads, that Finish never waits, that
/// next actions stay on Focus's own list, and that onboarding's fast path
/// still leaves the full tour and its replay intact.
enum DailyReviewChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Review opens existing notes and preserves a changed draft when collapsing", reviewExistingNote),
        ("An empty day still lets the review finish, with no unanswered items", emptyDayFinishes),
        ("A finished session's figures match the day's note line", figuresMatchNoteLine),
        ("An unnamed session is listed and can be named from the review", unnamedSessionIsListed),
        ("A saved session note appears on the review", savedNoteAppears),
        ("Each annotated stretch of a merged session is its own note row", mergedNotesKeepRecordIDs),
        ("A correction made today is listed and can be undone from the review model", correctionIsListed),
        ("A removed session stays on the review with its Undo", removalStaysOnReview),
        ("Undoing a logged session with a note is refused", additionUndoKeepsNotes),
        ("A waiting away question is unanswered and points at the story", pendingAwayIsListed),
        ("A pending away decision does not promise pause or stop", pendingAwayHidesRunningControls),
        ("Next actions reuse Focus continuations and write no new preference", nextActionsReuseFocus),
        ("A stale next action does not replace a session that started later", staleNextActionIsRefused),
        ("The review stays optional while a session is running", runningSessionKeepsReviewOptional),
        ("Start a session jumps to the first-session start card", fastPathLandsOnStart),
        ("The full tour still walks from the opener, and skip still ends it", fullTourAndSkipRemain),
        ("The daily review draws at 160% zoom", drawsAtHundredSixty),
        ("Recovery names the failed operation, not the newest correction", recoveryBindsToFailedOperation),
        ("Unreadable notes refuse Undo of a logged session", unreadableNotesRefuseAdditionUndo),
        ("A split Undo refuses a tail draft", splitUndoKeepsTailDraft),
        ("A correction links only to the stretch it edited", correctionLinksToEditedRecords),
        ("Review Undo follows Edit Undo when an away answer is newer", undoFollowsLastUndo),
        ("Quick Start leaves learned category choices unchanged", quickStartKeepsCategoryChoices),
        ("Yesterday's unresolved away receipt does not offer an empty today", historicalAwayDoesNotOfferEmptyToday),
        ("Same-named next actions carry category and time", nextActionsAreDistinguishable),
        ("The fast path completes when a session is already running", fastPathCompletesRunningSession),
    ]

    static let comparisonAndNamingTests: [(String, () -> [String])] = [
        ("Today's review compares logged focus at the same local time, including late starts", byNow),
        ("Review names only completed ten-minute stretches, even in a joined row", namingStretches),
    ]

    private static func byNow() -> [String] {
        withStore { store, engine, clock, problems in
            let calendar = store.periodCalendar
            // In Sydney the first sample falls on a 23-hour day.
            guard let morning = calendar.date(from: DateComponents(year: 2024, month: 10, day: 7,
                                                                     hour: 9, minute: 13, second: 20)) else {
                problems.append("missing fixture morning")
                return
            }
            clock.value = morning
            engine.start(workType: .deepWork, intent: "Today")
            clock.advance(1_200)
            store.refresh()
            // No usage evidence. The three earlier days reach 10, 0 and 30
            // logged minutes by this clock time, but 60 minutes each in total.
            for (index, minutes) in [10, 0, 30].enumerated() {
                guard let cutoff = calendar.date(byAdding: .day, value: -(index + 1), to: clock.value) else {
                    problems.append("missing earlier day")
                    return
                }
                let pause = index == 0 ? 300.0 : 0
                let start = cutoff.addingTimeInterval(-Double(minutes * 60) - pause)
                let record = SessionRecord(name: "Earlier", workType: .deepWork, start: start,
                                           end: start.addingTimeInterval(3_600 + pause), workSeconds: 3_600,
                                           pausedSpans: pause > 0 ? [DateInterval(start: start, duration: pause)] : [])
                expect(engine.archive.append(record) == nil, "could not seed earlier focus", &problems)
                if index < 2 {
                    expect(store.dailyReviewSnapshot().recap?.delta == nil, "too few days supplied a comparison", &problems)
                }
            }
            let place = store.notePlace(forDayContaining: clock.value)
            let day = store.storyDayProjection(on: clock.value, calendar: calendar)
            expect(day.focused == 1_200 && day.goalCredit == 0, "fixture did not separate log and credit", &problems)
            let delta = store.dailyReviewSnapshot().recap?.delta
            expect(delta?.text == "10m above your typical 10m logged by now" && delta?.isAbove == true,
                   "expected logged focus by now, got \(String(describing: delta))", &problems)
            expect(store.noteRecap(for: place)?.delta == delta, "recap and review differ", &problems)
            engine.stop()
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: clock.value) else { return }
            clock.value = tomorrow
            store.refresh()
            let finished = store.dailyReviewSnapshot(on: place.start).recap?.delta
            expect(finished?.text == "40m below your typical 1h logged",
                   "finished day lost its full comparison: \(String(describing: finished))", &problems)
        }
    }

    private static func namingStretches() -> [String] {
        withStore { store, engine, clock, problems in
            let thread = UUID()
            func append(_ worked: TimeInterval) -> UUID {
                let start = clock.value
                clock.advance(900)
                let record = SessionRecord(name: " ", workType: .deepWork, start: start,
                                           end: clock.value, workSeconds: worked, threadID: thread)
                engine.archive.append(record)
                return record.id
            }
            _ = append(599)
            _ = append(300)
            store.refresh()
            expect(!store.dailyReviewSnapshot().unanswered.contains { $0.kind == .unnamedSession },
                   "two short stretches triggered a naming prompt", &problems)
            let target = append(600)
            store.refresh()
            let prompts = store.dailyReviewSnapshot().unanswered.filter { $0.kind == .unnamedSession }
            guard prompts.count == 1, case .rename(let stretch) = prompts.first?.link,
                  stretch.recordIDs == [target] else {
                problems.append("expected only the ten-minute record, got \(prompts.map(\.id))")
                return
            }
            expect(store.renameSession(stretch, to: "Named"), "could not name the stretch", &problems)
            expect(engine.archive.records.filter { $0.name == "Named" }.map(\.id) == [target],
                   "naming changed a sibling stretch", &problems)
            engine.start(workType: .deepWork, intent: "")
            clock.advance(600)
            store.refresh()
            expect(!store.dailyReviewOffered, "short or running stretches offered Review", &problems)
        }
    }

    private static func emptyDayFinishes() -> [String] {
        withStore { store, _, _, problems in
            let review = store.dailyReviewSnapshot()
            expect(review.canFinish, "Finish was withheld on an empty day", &problems)
            expect(review.unanswered.isEmpty, "an empty day listed unanswered items: \(review.unanswered.map(\.id))", &problems)
            expect(review.figuresLine.isEmpty, "an empty day invented figures: \(review.figuresLine)", &problems)
            expect(!store.dailyReviewOffered, "the review was offered on an empty idle day", &problems)
        }
    }

    private static func figuresMatchNoteLine() -> [String] {
        withStore { store, engine, clock, problems in
            engine.start(workType: .deepWork, intent: "Review")
            clock.advance(10 * 60)
            store.refresh()
            expect(store.dailyReviewSnapshot().canFinish, "Finish was withheld while a session ran", &problems)
            expect(engine.stop(), "the session did not stop", &problems)
            store.refresh()
            let review = store.dailyReviewSnapshot()
            let line = store.noteFiguresLine(for: store.notePlace(forDayContaining: store.now()))
            expect(review.figuresLine == line, "review figures “\(review.figuresLine)” differ from the note line “\(line)”", &problems)
            expect(store.dailyReviewOffered, "the review was not offered after today's session", &problems)
            expect(review.canFinish, "Finish was withheld after a finished session", &problems)
        }
    }

    private static func reviewExistingNote() -> [String] {
        withStore { store, engine, clock, problems in
            engine.start(workType: .deepWork, intent: "Review")
            clock.advance(600)
            engine.stop()
            store.refresh()
            guard let id = engine.archive.records.last?.id else {
                problems.append("missing completed review session")
                return
            }
            _ = store.metadataArchive.saveNote("An existing note", for: id)
            store.beginNoteEditing(for: id)
            expect(store.noteDraft(for: id) == "An existing note", "the editor hid the saved note", &problems)
            store.setNoteDraft("New draft", for: id)
            expect(!store.cancelNoteEditing(for: id), "collapsing should keep unsaved text", &problems)
            store.beginNoteEditing(for: id)
            expect(store.noteDraft(for: id) == "New draft", "opening again replaced the draft", &problems)
            expect(store.saveNote(for: id) && !store.expandedNoteEditorIDs.contains(id),
                   "saving should close the editor", &problems)
        }
    }

    private static func unnamedSessionIsListed() -> [String] {
        withStore { store, engine, clock, problems in
            engine.start(workType: .deepWork, intent: "")
            clock.advance(10 * 60)
            store.refresh()
            engine.stop()
            store.refresh()
            let review = store.dailyReviewSnapshot()
            let unnamed = review.unanswered.filter { $0.kind == .unnamedSession }
            expect(unnamed.count == 1, "expected one unnamed session, got \(unnamed.count)", &problems)
            if case .rename(let session) = unnamed.first?.link {
                expect(session.name.allSatisfy(\.isWhitespace), "the unnamed link carried a name “\(session.name)”", &problems)
                expect(store.renameSession(session, to: "Named here"), "the review rename did not save", &problems)
                store.refresh()
                expect(store.dailyReviewSnapshot().unanswered.contains { $0.kind == .unnamedSession } == false,
                       "the session stayed unnamed after the review rename", &problems)
            } else {
                problems.append("the unnamed session did not open the inline name editor")
            }
        }
    }

    private static func savedNoteAppears() -> [String] {
        withStore { store, engine, clock, problems in
            engine.start(workType: .deepWork, intent: "Notes")
            clock.advance(10 * 60)
            store.refresh()
            engine.stop()
            store.refresh()
            guard let record = store.dailyReviewSnapshot().sessions.first?.recordIDs.first else {
                problems.append("no session record to note")
                return
            }
            store.setNoteDraft("Shipped the review.", for: record)
            expect(store.saveNote(for: record), "the note did not save", &problems)
            store.refresh()
            let notes = store.dailyReviewSnapshot().notes
            expect(notes.contains { $0.text == "Shipped the review." },
                   "the saved note was missing from \(notes.map(\.text))", &problems)
        }
    }

    private static func correctionIsListed() -> [String] {
        withStore { store, engine, clock, problems in
            engine.start(workType: .deepWork, intent: "Draft")
            clock.advance(10 * 60)
            store.refresh()
            engine.stop()
            store.refresh()
            guard let session = store.dailyReviewSnapshot().sessions.first else {
                problems.append("no session to correct")
                return
            }
            expect(store.applyCorrection(threadID: session.threadID, correction: .rename("Renamed")),
                   "the rename did not apply", &problems)
            store.refresh()
            let listed = store.dailyReviewSnapshot().corrections
            expect(listed.contains { $0.title.contains("Renamed") },
                   "the rename was missing from \(listed.map(\.title))", &problems)
            expect(listed.last?.canUndo == true, "the newest correction was not undoable", &problems)
        }
    }

    private static func mergedNotesKeepRecordIDs() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-daily-review-notes-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let thread = UUID()
            let first = SessionRecord(name: "Merged", workType: .deepWork, start: SelfTest.base,
                                      end: SelfTest.base.addingTimeInterval(10 * 60), workSeconds: 10 * 60,
                                      threadID: thread)
            let second = SessionRecord(name: "Merged", workType: .deepWork,
                                       start: SelfTest.base.addingTimeInterval(10 * 60),
                                       end: SelfTest.base.addingTimeInterval(20 * 60), workSeconds: 10 * 60,
                                       threadID: thread)
            clock.advance(30 * 60)
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                       archive: SelfTest.makeArchive(clock, records: [first, second]),
                                       ownBundleID: "fc.daily-review.notes", schedulesDwell: false,
                                       now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.setNoteDraft("Later stretch.", for: second.id)
            expect(store.saveNote(for: second.id), "the later note did not save", &problems)
            store.refresh()
            let notes = store.dailyReviewSnapshot().notes
            expect(notes.contains { $0.id == second.id && $0.text == "Later stretch." },
                   "the later stretch note was missing or used the wrong id: \(notes.map { "\($0.id) \($0.text)" })",
                   &problems)
            expect(!notes.contains { $0.id == first.id },
                   "an unannotated first stretch appeared as a note", &problems)
            return problems
        }
    }

    private static func removalStaysOnReview() -> [String] {
        withStore { store, engine, clock, problems in
            engine.start(workType: .deepWork, intent: "Gone")
            clock.advance(10 * 60)
            store.refresh()
            engine.stop()
            store.refresh()
            guard let session = store.dailyReviewSnapshot().sessions.first else {
                problems.append("no session to remove")
                return
            }
            expect(store.removeSession(session), "the session was not removed: \(store.correctionError ?? "no reason")",
                   &problems)
            store.refresh()
            let listed = store.dailyReviewSnapshot().corrections
            expect(listed.contains { $0.title == "Session removed" && $0.canUndo },
                   "the removal and its Undo disappeared from \(listed.map(\.title))", &problems)
        }
    }

    private static func additionUndoKeepsNotes() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-daily-review-addition-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                       archive: SelfTest.makeArchive(clock),
                                       ownBundleID: "fc.daily-review.addition", schedulesDwell: false,
                                       now: { clock.value })
            let usage = SelfTest.makeUsageArchive(clock, sessions: [
                AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                start: SelfTest.base, end: SelfTest.base.addingTimeInterval(10 * 60))
            ], accurateFrom: SelfTest.base)
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.daily-review.addition",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)
            clock.advance(11 * 60)
            store.refresh()
            let span = DateInterval(start: SelfTest.base, end: SelfTest.base.addingTimeInterval(10 * 60))
            expect(store.logLooseAppUse(span: span, workType: .deepWork, name: "Logged"),
                   "logging outside use failed: \(store.correctionError ?? "no reason")", &problems)
            store.refresh()
            guard let record = engine.archive.records.first else {
                problems.append("logging wrote no record")
                return problems
            }
            store.setNoteDraft("Keep this note.", for: record.id)
            expect(store.saveNote(for: record.id), "the logged session note did not save", &problems)
            guard let undoID = store.corrections.last?.id else {
                problems.append("logging left no correction to undo")
                return problems
            }
            expect(!store.undoCorrection(expectedID: undoID),
                   "Undo of a logged session with a note was allowed", &problems)
            expect(store.correctionError?.contains("note") == true,
                   "the refusal did not mention the note: \(store.correctionError ?? "nil")", &problems)
            expect(engine.archive.records.contains { $0.id == record.id },
                   "the logged session was removed despite its note", &problems)
            expect(store.sessionMetadata(for: record.id)?.note == "Keep this note.",
                   "the note was lost: \(store.sessionMetadata(for: record.id)?.note ?? "nil")", &problems)
            let listed = store.dailyReviewSnapshot().corrections
            expect(listed.contains { $0.id == undoID && $0.canUndo },
                   "the refused Undo disappeared from the review", &problems)
            return problems
        }
    }

    private static func pendingAwayHidesRunningControls() -> [String] {
        withStore { store, engine, clock, problems in
            engine.store.idlePauseThreshold = 5 * 60
            engine.store.breakThreshold = 15 * 60
            engine.start(workType: .deepWork, intent: "Away")
            store.refresh()
            clock.advance(98)
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(18 * 60)
            engine.transition(on: .awayEnded)
            store.refresh()
            let review = store.dailyReviewSnapshot()
            expect(review.pendingAway, "a waiting away question was not marked pending", &problems)
            expect(!review.sessionRunning, "a pending away decision still looked like a running session", &problems)
            expect(review.nextActions.isEmpty, "next actions were offered over a pending away question", &problems)
        }
    }

    private static func pendingAwayIsListed() -> [String] {
        withStore { store, engine, clock, problems in
            engine.store.idlePauseThreshold = 5 * 60
            engine.store.breakThreshold = 15 * 60
            engine.start(workType: .deepWork, intent: "Away")
            store.refresh()
            clock.advance(98)
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(18 * 60)
            engine.transition(on: .awayEnded)
            store.refresh()
            let review = store.dailyReviewSnapshot()
            expect(review.unanswered.contains { $0.kind == .pendingAway && $0.link == .story },
                   "the waiting away question was not listed for the story: \(review.unanswered.map(\.kind))", &problems)
            expect(store.dailyReviewOffered, "the review was not offered while an away question waited", &problems)
            expect(review.nextActions.isEmpty, "next actions were offered over an away question", &problems)
            expect(review.canFinish, "Finish was withheld while an away question waited", &problems)
        }
    }

    private static func nextActionsReuseFocus() -> [String] {
        withStore { store, engine, clock, problems in
            engine.start(workType: .deepWork, intent: "Continue me")
            clock.advance(10 * 60)
            store.refresh()
            engine.stop()
            store.refresh()
            let review = store.dailyReviewSnapshot()
            let focus = store.continuableThreads.prefix(3).map(\.threadID)
            let reviewThreads = review.nextActions.compactMap { action -> UUID? in
                if case .continueThread(let thread) = action { return thread.threadID }
                return nil
            }
            if !focus.isEmpty {
                expect(reviewThreads == Array(focus),
                       "review next actions \(reviewThreads) differ from Focus \(Array(focus))", &problems)
            } else {
                expect(!review.nextActions.isEmpty, "no next action was offered after a finished session", &problems)
            }
            expect(review.canFinish, "Finish waited on a next action", &problems)
        }
    }

    private static func staleNextActionIsRefused() -> [String] {
        withStore { store, engine, clock, problems in
            engine.start(workType: .deepWork, intent: "Continue me")
            clock.advance(10 * 60)
            store.refresh()
            engine.stop()
            store.refresh()
            guard let stale = store.dailyReviewSnapshot().nextActions.first else {
                problems.append("no next action to go stale")
                return
            }
            engine.start(workType: .deepWork, intent: "Already running")
            store.refresh()
            expect(!store.dailyReviewAllows(stale), "a stale action was still allowed after a session started", &problems)
            expect(!store.takeDailyReviewNextAction(stale), "a stale action started or switched work", &problems)
            expect(engine.sessionName == "Already running",
                   "the later session was replaced: \(engine.sessionName)", &problems)
        }
    }

    private static func runningSessionKeepsReviewOptional() -> [String] {
        withStore { store, engine, clock, problems in
            engine.start(workType: .deepWork, intent: "Live")
            clock.advance(10 * 60)
            store.refresh()
            let review = store.dailyReviewSnapshot()
            expect(review.sessionRunning, "a running session was not marked running", &problems)
            expect(review.canFinish, "Finish was withheld while a session ran", &problems)
            expect(review.nextActions.isEmpty, "next actions were offered while a session ran: \(review.nextActions.map(\.id))", &problems)
        }
    }

    private static func fastPathLandsOnStart() -> [String] {
        var problems: [String] = []
        var progress = FirstRunProgress()
        progress.startFirstSession()
        expect(progress.chapter == .firstSession, "fast path landed on \(progress.chapter)", &problems)
        expect(progress.task == .startSession, "fast path did not land on starting a session: \(String(describing: progress.task))", &problems)
        expect(progress.current.effect == .openSessionControls,
               "fast path did not open session controls", &problems)
        var coachWrites = 0
        let coach = FirstRunCoach { coachWrites += 1 }
        coach.begin()
        coach.startFirstSession()
        expect(coach.progress?.task == .startSession, "the coach fast path missed the start card", &problems)
        expect(coachWrites == 0, "the fast path ended the tour", &problems)
        coach.skip()
        expect(coachWrites == 1, "ending after the fast path wrote \(coachWrites) times", &problems)
        return problems
    }

    private static func fullTourAndSkipRemain() -> [String] {
        var problems: [String] = []
        var progress = FirstRunProgress()
        progress.advance()
        expect(progress.chapter == .firstSession && progress.card == 0,
               "Show Me no longer opens the first session chapter: \(progress.chapter) \(progress.card)", &problems)
        var steps = 0
        while !progress.isFinished && steps < 200 { progress.advance(); steps += 1 }
        expect(progress.isFinished, "the full tour no longer ends", &problems)
        var skipped = FirstRunProgress()
        skipped.startFirstSession()
        skipped.skip()
        expect(skipped.isFinished, "skip after the fast path did not end the tour", &problems)
        let coach = FirstRunCoach()
        coach.begin()
        expect(coach.progress?.isFirstCard == true, "replay no longer begins at the welcome", &problems)
        return problems
    }

    private static func drawsAtHundredSixty() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let previous = ZoomModel.shared.percent
            ZoomModel.shared.apply(percent: 160)
            defer { ZoomModel.shared.apply(percent: previous) }
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-daily-review-zoom-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                       archive: SelfTest.makeArchive(clock),
                                       ownBundleID: "fc.daily-review.zoom", schedulesDwell: false,
                                       now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let navigation = MainWindowModel(store: store)
            let view = DailyReviewView(store: store, navigation: navigation)
                .frame(width: 720, height: 640)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 720, height: 640)
            host.layoutSubtreeIfNeeded()
            expect(host.fittingSize.width > 0 && host.fittingSize.height > 0,
                   "the review drew nothing at 160%: \(host.fittingSize)", &problems)
            expect(ZoomModel.shared.percent == 160, "zoom was \(ZoomModel.shared.percent) during the draw", &problems)
            return problems
        }
    }

    private static func recoveryBindsToFailedOperation() -> [String] {
        withStore { store, engine, clock, problems in
            engine.start(workType: .deepWork, intent: "Alpha")
            clock.advance(10 * 60)
            store.refresh()
            engine.stop()
            store.refresh()
            guard let session = store.dailyReviewSnapshot().sessions.first else {
                problems.append("no session to rename")
                return
            }
            expect(store.renameSession(session, to: "Renamed A"), "the rename did not apply", &problems)
            store.publishCorrectionError("The disk is full.")
            store.correctionRetry = .correction(threadID: UUID(), correction: .removed)
            let recovery = store.dailyReviewSnapshot().recovery
            expect(recovery?.retryLabel == "Retry removing the session",
                   "Retry said \(recovery?.retryLabel ?? "nil")", &problems)
            expect(recovery?.canRetry == true, "Retry was hidden while a retry remained", &problems)
            expect(recovery?.canDismiss == false, "Dismiss was offered while Retry remained", &problems)
            expect(store.dailyReviewSnapshot().corrections.contains { $0.title.contains("Renamed A") },
                   "the rename row disappeared under an unrelated failure", &problems)
        }
    }

    private static func unreadableNotesRefuseAdditionUndo() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-daily-review-unreadable-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                       archive: SelfTest.makeArchive(clock),
                                       ownBundleID: "fc.daily-review.unreadable", schedulesDwell: false,
                                       now: { clock.value })
            let usage = SelfTest.makeUsageArchive(clock, sessions: [
                AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                start: SelfTest.base, end: SelfTest.base.addingTimeInterval(10 * 60))
            ], accurateFrom: SelfTest.base)
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.daily-review.unreadable",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)
            clock.advance(11 * 60)
            store.refresh()
            let span = DateInterval(start: SelfTest.base, end: SelfTest.base.addingTimeInterval(10 * 60))
            expect(store.logLooseAppUse(span: span, workType: .deepWork, name: "Logged"),
                   "logging failed: \(store.correctionError ?? "no reason")", &problems)
            guard let record = engine.archive.records.first, let undoID = store.corrections.last?.id else {
                problems.append("logging left nothing to undo")
                return problems
            }
            store.setNoteDraft("Keep me.", for: record.id)
            expect(store.saveNote(for: record.id), "the note did not save", &problems)
            let metadataURL = engine.archive.dataDirectoryURL.appendingPathComponent("session-metadata.json")
            try? Data("not-json".utf8).write(to: metadataURL)
            let broken = SessionMetadataArchive(directory: engine.archive.dataDirectoryURL)
            expect(broken.isReadOnly, "corrupt notes were still treated as readable", &problems)
            let reread = SessionStore(engine: engine, schedulesTicker: false,
                                      metadataArchive: broken, now: { clock.value })
            expect(!reread.undoCorrection(expectedID: undoID),
                   "Undo ran while notes could not be verified", &problems)
            expect(engine.archive.records.contains { $0.id == record.id },
                   "the logged session was removed without verifying its note", &problems)
            return problems
        }
    }

    private static func splitUndoKeepsTailDraft() -> [String] {
        withStore { store, engine, clock, problems in
            engine.start(workType: .deepWork, intent: "Split me")
            clock.advance(20 * 60)
            store.refresh()
            engine.stop()
            store.refresh()
            guard let record = engine.archive.records.first else {
                problems.append("no record to split")
                return
            }
            let tailID = UUID()
            expect(store.splitSession(recordID: record.id, at: record.start.addingTimeInterval(10 * 60),
                                      tail: SplitTail(name: "Tail", workType: .deepWork, source: .user, nameByApp: false),
                                      tailID: tailID),
                   "the split failed: \(store.correctionError ?? "no reason")", &problems)
            store.setNoteDraft("Tail draft", for: tailID)
            guard let undoID = store.corrections.last?.id else {
                problems.append("the split left no correction")
                return
            }
            expect(!store.undoCorrection(expectedID: undoID), "Undo of a split with a tail draft was allowed", &problems)
            expect(engine.archive.records.contains { $0.id == tailID },
                   "the tail was removed despite its draft", &problems)
        }
    }

    private static func correctionLinksToEditedRecords() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-daily-review-link-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let thread = UUID()
            let calendar = Calendar.current
            let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: SelfTest.base))!
            let earlier = SessionRecord(name: "Yesterday", workType: .deepWork,
                                        start: yesterday.addingTimeInterval(10 * 3_600),
                                        end: yesterday.addingTimeInterval(11 * 3_600),
                                        workSeconds: 3_600, threadID: thread)
            let later = SessionRecord(name: "Today", workType: .deepWork, start: SelfTest.base,
                                      end: SelfTest.base.addingTimeInterval(20 * 60),
                                      workSeconds: 20 * 60, threadID: thread)
            clock.advance(30 * 60)
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                       archive: SelfTest.makeArchive(clock, records: [earlier, later]),
                                       ownBundleID: "fc.daily-review.link", schedulesDwell: false,
                                       now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            expect(store.applyCorrection(threadID: thread, targetRecordIDs: [earlier.id],
                                         correction: .rename("Edited yesterday")),
                   "the stretch rename failed: \(store.correctionError ?? "no reason")", &problems)
            store.refresh()
            let today = store.dailyReviewSnapshot()
            let listed = today.corrections.first { $0.title.contains("Edited yesterday") }
            expect(listed != nil, "today's review omitted the rename made today", &problems)
            expect(listed?.session?.recordIDs.contains(later.id) != true,
                   "the rename of yesterday's stretch linked to today's untouched stretch", &problems)
            expect(listed?.session == nil || listed?.session?.recordIDs.contains(earlier.id) == true,
                   "the rename linked to a stretch it did not edit", &problems)
            return problems
        }
    }

    private static func undoFollowsLastUndo() -> [String] {
        withStore { store, engine, clock, problems in
            engine.store.idlePauseThreshold = 5 * 60
            engine.store.breakThreshold = 15 * 60
            engine.start(workType: .deepWork, intent: "Order")
            clock.advance(10 * 60)
            store.refresh()
            engine.stop()
            store.refresh()
            guard let session = store.dailyReviewSnapshot().sessions.first else {
                problems.append("no session to rename")
                return
            }
            expect(store.renameSession(session, to: "Renamed"), "rename failed", &problems)
            engine.start(workType: .deepWork, intent: "Away later")
            clock.advance(98)
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(18 * 60)
            engine.transition(on: .awayEnded)
            store.refresh()
            expect(store.resolve(.continueSession), "the away answer failed: \(store.correctionError ?? "no reason")",
                   &problems)
            store.refresh()
            expect(store.dailyReviewSnapshot().corrections.allSatisfy { !$0.canUndo },
                   "the review still offered field Undo while Edit Undo owns the away answer", &problems)
        }
    }

    private static func quickStartKeepsCategoryChoices() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-daily-review-quick-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.rememberCategoryChoice(.admin, for: "com.apple.dt.Xcode")
            let before = persistence.categoryChoices
            let engine = SessionEngine(store: persistence,
                                       archive: SelfTest.makeArchive(clock),
                                       ownBundleID: "fc.daily-review.quick", schedulesDwell: false,
                                       now: { clock.value })
            let usage = SelfTest.makeUsageArchive(clock, sessions: [], accurateFrom: SelfTest.base)
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.daily-review.quick",
                                          idle: .disabled, now: { clock.value })
            tracker.appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode")
            persistence.rememberActivity(name: "Coding", workType: .deepWork)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)
            store.refresh()
            guard let quick = store.quickStarts.first else {
                problems.append("no Quick Start was offered")
                return problems
            }
            expect(store.takeDailyReviewNextAction(.quickStart(quick)),
                   "Quick Start did not start: \(store.correctionError ?? "no reason")", &problems)
            expect(persistence.categoryChoices == before,
                   "Quick Start changed learned choices from \(before) to \(persistence.categoryChoices)", &problems)
            expect(engine.state != .idle, "Quick Start left the store idle", &problems)
            return problems
        }
    }

    private static func historicalAwayDoesNotOfferEmptyToday() -> [String] {
        withStore { store, engine, clock, problems in
            engine.store.idlePauseThreshold = 5 * 60
            engine.store.breakThreshold = 15 * 60
            engine.start(workType: .deepWork, intent: "Yesterday")
            clock.advance(98)
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(18 * 60)
            engine.transition(on: .awayEnded)
            store.refresh()
            expect(store.resolve(.continueSession), "yesterday's away answer failed", &problems)
            expect(store.undoAwayDecision(), "undoing yesterday's away answer failed", &problems)
            clock.value = Calendar.current.date(byAdding: .day, value: 1, to: clock.value) ?? clock.value
            store.refresh()
            let today = store.dailyReviewSnapshot()
            expect(!today.unanswered.contains { $0.kind == .unansweredAway },
                   "today listed yesterday's unanswered receipt: \(today.unanswered.map(\.id))", &problems)
            if !store.hasUnresolvedAwayDecision && !store.wrapUpOffered && today.unanswered.isEmpty
                && today.corrections.isEmpty {
                expect(!store.dailyReviewOffered,
                       "an empty today was offered because of yesterday's receipt", &problems)
            }
        }
    }

    private static func nextActionsAreDistinguishable() -> [String] {
        var problems: [String] = []
        let coding = DailyReviewNextAction.quickStart(QuickStart(id: "a", name: "Notes", workType: .deepWork))
        let admin = DailyReviewNextAction.quickStart(QuickStart(id: "b", name: "Notes", workType: .admin))
        expect(coding.title == admin.title, "the fixture names were not the same", &problems)
        expect(coding.accessibilityTitle != admin.accessibilityTitle,
               "same-named activities shared an accessibility title: \(coding.accessibilityTitle)", &problems)
        expect(coding.accessibilityTitle.contains(WorkType.deepWork.displayName),
               "the coding action omitted its category", &problems)
        return problems
    }

    private static func fastPathCompletesRunningSession() -> [String] {
        var problems: [String] = []
        var progress = FirstRunProgress()
        progress.startFirstSession(observing: FirstRunSignals(sessionRunning: true))
        expect(progress.phase == .done, "a running session left the start card waiting", &problems)
        expect(progress.performed.contains(.startSession), "the running session was not recorded as started", &problems)
        let coach = FirstRunCoach()
        coach.observe(FirstRunSignals(sessionRunning: true))
        coach.begin()
        coach.startFirstSession()
        expect(coach.progress?.phase == .done, "replay with a running session did not complete the start card", &problems)
        return problems
    }

    private static func withStore(_ body: (SessionStore, SessionEngine, TestClock, inout [String]) -> Void) -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-daily-review-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                       archive: SelfTest.makeArchive(clock),
                                       ownBundleID: "fc.daily-review.test", schedulesDwell: false,
                                       now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            body(store, engine, clock, &problems)
            return problems
        }
    }
}
