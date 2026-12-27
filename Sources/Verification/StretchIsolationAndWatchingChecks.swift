import Foundation

/// Regression checks for:
/// 1. Fresh sessions (idle activation, long-away restart, reset) rotating threadID & clearing stale name.
/// 2. Stretch-scoped rename & category edits detaching cleanly without rewriting other stretches/days, with Undo.
/// 3. WatchDetector ignoring IDE/coding/AI/Electron display-sleep assertions while keeping browsers/media/calls.
/// 4. ActivityCredit & Phases never drawing coding/work icons inside uncounted watch-pause gaps.
/// 5. SessionDigest trimming leading/trailing paused spans from clipped day bounds.
enum StretchIsolationAndWatchingChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Fresh sessions after idle, long-away, and reset start their own thread",
         freshSessionsRotateThreadID),
        ("Renaming or recategorising one stretch leaves other stretches untouched and Undo re-attaches",
         stretchScopedEditsAndUndo),
        ("WatchDetector ignores coding/AI/Electron keep-awake assertions and keeps media/browsers/calls",
         watchDetectorFiltersWorkApps),
        ("Uncounted watch pauses held by a coding app never label Phases as Coding",
         uncountedWatchPauseNeverLabelsCoding),
        ("SessionDigest trims leading and trailing paused spans from clipped day bounds",
         sessionDigestTrimsPausedBookends),
        ("Live analysing indicator and phase breakdown helpers stay honest across states",
         liveAnalysingAndPhaseHelpers),
        ("Away-time credit stays undoable after renaming or recategorising splits an archived stretch from its thread",
         awayCreditUndoAcrossStretchDetach),
    ]

    private static func makeFixture(_ clock: TestClock)
        -> (store: SessionStore, engine: SessionEngine, archive: SessionArchive,
            suite: String, directory: URL)? {
        let suite = "fc-selftest-stretch-iso-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: suite) else { return nil }
        let directory = SelfTest.scratchDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let persistence = PersistenceStore(defaults: defaults)
        let archive = SessionArchive(directory: directory)
        let engine = SessionEngine(store: persistence, archive: archive,
                                   now: { clock.value })
        let store = MainActor.assumeIsolated {
            SessionStore(engine: engine, now: { clock.value })
        }
        return (store, engine, archive, suite, directory)
    }

    private static func freshSessionsRotateThreadID() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            guard let f = makeFixture(clock) else { return ["fixture setup failed"] }
            defer {
                MemoryDefaults.remove(named: f.suite)
                try? FileManager.default.removeItem(at: f.directory)
            }
            f.engine.store.autoSessionsEnabled = true
            f.engine.store.longAwayCap = 4 * 3_600

            // 1. Start a named manual session, work 10m, then stop.
            let firstThread = UUID()
            f.engine.start(workType: .deepWork, intent: "Yesterday work", threadID: firstThread)
            clock.advance(600)
            f.engine.stop()

            // 2. An automatic start from idle must start a brand-new thread and empty name.
            clock.advance(300)
            f.engine.start(workType: .deepWork, intent: "", isAuto: true)
            expect(f.engine.state == .running, "an automatic start should start running", &problems)
            let secondThread = f.engine.activeThreadID
            expect(secondThread != firstThread,
                   "an automatic start from idle reused the previous session's threadID", &problems)
            expect(f.engine.sessionName.isEmpty,
                   "an automatic start from idle inherited stale sessionName \"\(f.engine.sessionName)\"", &problems)

            // 3. Reset session must start a brand-new thread too.
            clock.advance(600)
            f.engine.transition(on: .resetSession)
            let thirdThread = f.engine.activeThreadID
            expect(thirdThread != secondThread,
                   ".resetSession reused the previous session's threadID", &problems)

            // 4. Overnight absence past longAwayCap ends the session; the work app in front starts nothing,
            // and the session begun after it has a thread of its own.
            clock.advance(600)
            f.engine.transition(on: .manualPause)
            clock.advance(5 * 3_600)
            f.engine.transition(on: .appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
            expect(f.engine.state == .idle, "a work app in front after a long absence started a session", &problems)
            f.engine.start(workType: .deepWork, intent: "")
            let fourthThread = f.engine.activeThreadID
            expect(fourthThread != thirdThread,
                   "post-longAway fresh session reused yesterday's threadID", &problems)

            // 5. Explicit continuation via start(threadID:) still honours the requested threadID and name.
            f.engine.stop()
            let continuedThread = UUID()
            f.engine.start(workType: .deepWork, intent: "Continued job", threadID: continuedThread)
            expect(f.engine.activeThreadID == continuedThread && f.engine.sessionName == "Continued job",
                   "explicit start(threadID:) should preserve its requested thread and name", &problems)
            return problems
        }
    }

    private static func stretchScopedEditsAndUndo() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: SelfTest.base)
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else {
                return ["could not build yesterday"]
            }
            let clock = TestClock(today.addingTimeInterval(12 * 3_600 + 46 * 60))
            guard let f = makeFixture(clock) else { return ["fixture setup failed"] }
            defer {
                MemoryDefaults.remove(named: f.suite)
                try? FileManager.default.removeItem(at: f.directory)
            }

            // Three stretches sharing one legacy glued thread across yesterday and today.
            let sharedThread = UUID()
            let yesterdayRecord = SessionRecord(name: "", workType: .deepWork,
                                                start: yesterday.addingTimeInterval(14 * 3_600),
                                                end: yesterday.addingTimeInterval(18 * 3_600),
                                                workSeconds: 4 * 3_600, threadID: sharedThread)
            let nightRecord = SessionRecord(name: "", workType: .deepWork,
                                            start: today.addingTimeInterval(3_600),
                                            end: today.addingTimeInterval(2 * 3_600 + 30 * 60),
                                            workSeconds: 90 * 60, threadID: sharedThread)
            f.archive.append(yesterdayRecord)
            f.archive.append(nightRecord)
            f.engine.start(workType: .deepWork, intent: "", threadID: sharedThread)
            clock.advance(5 * 60)
            f.store.refresh()

            // A. Recategorise the live running stretch to Learning: only live changes; archived stretches stay Deep work.
            let liveSession = DaySession(id: f.engine.activeRecordID, threadID: sharedThread,
                                         name: "", workType: .deepWork,
                                         start: f.engine.sessionStartDate, end: clock.value,
                                         worked: 300, stretches: 1,
                                         spans: [DateInterval(start: f.engine.sessionStartDate, end: clock.value)],
                                         recordIDs: [f.engine.activeRecordID], isRunning: true)
            expect(f.store.setWorkType(.learning, for: liveSession),
                   "live stretch category edit was refused", &problems)
            expect(f.engine.activeWorkType == .learning, "live stretch did not update to Learning", &problems)
            expect(f.engine.activeThreadID != sharedThread,
                   "live stretch should detach from shared thread when other stretches exist", &problems)
            expect(f.archive.records.first(where: { $0.id == yesterdayRecord.id })?.workType == .deepWork,
                   "editing today's live stretch rewrote yesterday's category", &problems)
            expect(f.archive.records.first(where: { $0.id == nightRecord.id })?.workType == .deepWork,
                   "editing today's live stretch rewrote earlier today's stretch category", &problems)
            let liveCatUndoID = f.store.lastCorrection?.id

            // Undo re-attaches the live stretch back to sharedThread and restores Deep work.
            expect(liveCatUndoID.map { f.store.undoCorrection(expectedID: $0) } == true,
                   "undo of detached live category edit failed", &problems)
            expect(f.engine.activeWorkType == .deepWork && f.engine.activeThreadID == sharedThread,
                   "undo did not restore live workType and re-attach threadID", &problems)

            // B. Rename ONLY the archived nightRecord: yesterday and live stay untouched.
            let nightRow = DaySession(id: nightRecord.id, threadID: sharedThread,
                                      name: "", workType: .deepWork,
                                      start: nightRecord.start, end: nightRecord.end,
                                      worked: nightRecord.workSeconds, stretches: 1,
                                      spans: [DateInterval(start: nightRecord.start, end: nightRecord.end)],
                                      recordIDs: [nightRecord.id], isRunning: false)
            expect(f.store.renameSession(nightRow, to: "Night work"),
                   "archived stretch rename was refused", &problems)
            let updatedNight = f.archive.records.first(where: { $0.id == nightRecord.id })
            let unchangedYesterday = f.archive.records.first(where: { $0.id == yesterdayRecord.id })
            expect(updatedNight?.name == "Night work" && updatedNight?.threadID != sharedThread,
                   "edited archived stretch did not rename and detach", &problems)
            expect(unchangedYesterday?.name == "" && unchangedYesterday?.threadID == sharedThread,
                   "renaming today's archived stretch mutated yesterday's record", &problems)
            expect(f.engine.sessionName == "" && f.engine.activeThreadID == sharedThread,
                   "renaming an archived stretch mutated the live running stretch", &problems)
            let nightUndoID = f.store.lastCorrection?.id
            expect(nightUndoID.map { f.store.undoCorrection(expectedID: $0) } == true,
                   "undo of detached archived rename failed", &problems)
            let restoredNight = f.archive.records.first(where: { $0.id == nightRecord.id })
            expect(restoredNight?.name == "" && restoredNight?.threadID == sharedThread,
                   "undo did not restore archived name and original threadID", &problems)

            // C. Rename live stretch (detaches), then stop/archive it, then Undo: archived stretch reverts & re-attaches.
            let liveForStop = DaySession(id: f.engine.activeRecordID, threadID: sharedThread,
                                         name: "", workType: .deepWork,
                                         start: f.engine.sessionStartDate, end: clock.value,
                                         worked: 300, stretches: 1,
                                         spans: [DateInterval(start: f.engine.sessionStartDate, end: clock.value)],
                                         recordIDs: [f.engine.activeRecordID], isRunning: true)
            let stoppedID = f.engine.activeRecordID
            expect(f.store.renameSession(liveForStop, to: "Working on Daybook"),
                   "live rename before stop was refused", &problems)
            let renameBeforeStopID = f.store.lastCorrection?.id
            f.engine.stop()
            expect(renameBeforeStopID.map { f.store.undoCorrection(expectedID: $0) } == true,
                   "undo after stopping detached live stretch failed", &problems)
            let stoppedRecord = f.archive.records.first(where: { $0.id == stoppedID })
            expect(stoppedRecord?.name == "" && stoppedRecord?.threadID == sharedThread,
                   "undo after stop did not restore archived name and threadID", &problems)
            return problems
        }
    }

    private static func watchDetectorFiltersWorkApps() -> [String] {
        var problems: [String] = []
        // Coding, AI, design, and explicit utilities never classify as Watching.
        expect(!WatchDetector.classifiesAsWatching(bundleID: "com.google.antigravity",
                                                   assertNames: ["Electron"]),
               "Antigravity Electron assertion should not classify as Watching", &problems)
        expect(!WatchDetector.classifiesAsWatching(bundleID: "com.microsoft.VSCode",
                                                   assertNames: ["Electron"]),
               "VS Code assertion should not classify as Watching", &problems)
        expect(!WatchDetector.classifiesAsWatching(bundleID: "com.anthropic.claudefordesktop",
                                                   assertNames: ["Electron"]),
               "Claude assertion should not classify as Watching", &problems)
        expect(!WatchDetector.classifiesAsWatching(bundleID: "com.example.unknown-electron",
                                                   assertNames: ["Electron"]),
               "Unknown app holding only generic Electron assertion should not classify as Watching", &problems)
        // Browsers, media players, video calls, and unknown native media players still classify as Watching.
        expect(WatchDetector.classifiesAsWatching(bundleID: "company.thebrowser.dia",
                                                  assertNames: ["Video Wake Lock"]),
               "Dia video wake lock should classify as Watching", &problems)
        expect(WatchDetector.classifiesAsWatching(bundleID: "org.videolan.vlc",
                                                  assertNames: ["VLC media playback"]),
               "VLC playback should classify as Watching", &problems)
        expect(WatchDetector.classifiesAsWatching(bundleID: "us.zoom.xos",
                                                  assertNames: ["Zoom Meeting"]),
               "Zoom call should classify as Watching", &problems)
        expect(WatchDetector.classifiesAsWatching(bundleID: "com.colliderli.iina",
                                                  assertNames: ["IINA playback"]),
               "Unmapped video player (IINA) should still classify as Watching", &problems)
        // User overrides take precedence.
        expect(WatchDetector.classifiesAsWatching(bundleID: "com.example.custom",
                                                  assertNames: ["Electron"],
                                                  overrides: ["com.example.custom": AppPurpose.media.rawValue]),
               "User media override should classify as Watching", &problems)
        return problems
    }

    private static func uncountedWatchPauseNeverLabelsCoding() -> [String] {
        var problems: [String] = []
        let start = SelfTest.base
        let counted = [DateInterval(start: start, end: start.addingTimeInterval(600))]
        // Historical beats where Antigravity erroneously held watchPause for 20 minutes.
        var beats: [Beat] = []
        for step in 0..<20 {
            let t = start.addingTimeInterval(Double(step) * 30)
            beats.append(Beat(start: t,
                              slices: [BeatSlice(app: "com.apple.dt.Xcode", seconds: 30, keys: 10, clicks: 1, scrolls: 0)],
                              presence: .input, watchedApps: nil))
        }
        for step in 20..<60 {
            let t = start.addingTimeInterval(Double(step) * 30)
            beats.append(Beat(start: t,
                              slices: [BeatSlice(app: "com.apple.Terminal", seconds: 30, keys: 0, clicks: 0, scrolls: 0)],
                              presence: .watchPause, watchedApps: ["com.google.antigravity"]))
        }
        let pauses = ActivityCredit.watchPauses(beats, counted: counted, overrides: [:])
        expect(pauses.count == 1 && pauses[0].purpose == nil,
               "coding app watchPause must carry nil purpose (not .coding), got \(String(describing: pauses.first?.purpose))",
               &problems)

        // Contrast: VLC watchPause still carries .media.
        let vlcBeats = beats.map { beat in
            beat.presence == .watchPause
                ? Beat(start: beat.start, slices: beat.slices,
                       presence: .watchPause, watchedApps: ["org.videolan.vlc"])
                : beat
        }
        let mediaPauses = ActivityCredit.watchPauses(vlcBeats, counted: counted, overrides: [:])
        expect(mediaPauses.count == 1 && mediaPauses[0].purpose == .media,
               "media player watchPause should still carry .media, got \(String(describing: mediaPauses.first?.purpose))",
               &problems)
        return problems
    }

    private static func sessionDigestTrimsPausedBookends() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: SelfTest.base)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else {
            return ["could not build yesterday"]
        }
        // Record from yesterday 20:00 to today 04:04 with leading pause 19:30..01:16 and trailing pause 02:50..04:04.
        let recordStart = yesterday.addingTimeInterval(20 * 3_600)
        let leadPauseEnd = today.addingTimeInterval(76 * 60)          // 01:16
        let trailPauseStart = today.addingTimeInterval(170 * 60)      // 02:50
        let recordEnd = today.addingTimeInterval(244 * 60)            // 04:04
        let pauses = [
            DateInterval(start: yesterday.addingTimeInterval(21 * 3_600), end: leadPauseEnd),
            DateInterval(start: trailPauseStart, end: recordEnd),
        ]
        let worked = 3_600 + trailPauseStart.timeIntervalSince(leadPauseEnd) // 1h yesterday + 1h34m today
        let record = SessionRecord(name: "Deep work", workType: .deepWork,
                                   start: recordStart, end: recordEnd, workSeconds: worked,
                                   pausedSpans: pauses)

        let todaySessions = SessionDigest.entries(records: [record], running: nil,
                                                  now: recordEnd, day: today, calendar: calendar)
            .compactMap { entry -> DaySession? in
                if case .session(let session) = entry { return session }
                return nil
            }
        expect(todaySessions.count == 1, "expected 1 session on today, got \(todaySessions.count)", &problems)
        if let s = todaySessions.first {
            expect(s.start == leadPauseEnd,
                   "leading midnight pause should be trimmed to 01:16, got \(s.start)", &problems)
            expect(s.end == trailPauseStart,
                   "trailing pause should be trimmed to 02:50, got \(s.end)", &problems)
            SelfTest.expectClose(s.worked, 94 * 60,
                                 "worked seconds should remain 1h 34m, got \(s.worked)", &problems)
        }

        // Untrusted pausedSpans (mismatched with workSeconds, e.g. after an undone Away answer)
        // must NOT trim the displayed day bounds.
        let untrusted = SessionRecord(name: "Deep work", workType: .deepWork,
                                      start: today.addingTimeInterval(3_600),
                                      end: today.addingTimeInterval(3 * 3_600),
                                      workSeconds: 2 * 3_600,
                                      pausedSpans: [DateInterval(start: today.addingTimeInterval(3_600),
                                                                 end: today.addingTimeInterval(2 * 3_600))])
        let untrustedRows = SessionDigest.entries(records: [untrusted], running: nil,
                                                  now: untrusted.end, day: today, calendar: calendar)
            .compactMap { entry -> DaySession? in
                if case .session(let session) = entry { return session }
                return nil
            }
        expect(untrustedRows.first?.start == untrusted.start && untrustedRows.first?.end == untrusted.end,
               "untrusted pausedSpans must not trim active day bounds", &problems)
        return problems
    }

    private static func liveAnalysingAndPhaseHelpers() -> [String] {
        var problems: [String] = []
        let start = SelfTest.base
        let fresh = DaySession(id: UUID(), threadID: UUID(), name: "", workType: .deepWork,
                               start: start, end: start.addingTimeInterval(90), worked: 90,
                               stretches: 1, spans: [DateInterval(start: start, end: start.addingTimeInterval(90))],
                               recordIDs: [UUID()], isRunning: true)
        let settled = SessionActivityShape(algorithmVersion: ActivityConstants.algorithmVersion, fidelity: .beats,
                                           bounds: DateInterval(start: start, end: start.addingTimeInterval(600)),
                                           countedSeconds: 600, signals: [], phases: [], depth: .light,
                                           label: .activity(.coding), credited: [:], fingerprint: nil, splitCandidates: [])
        let unsorted = SessionActivityShape(algorithmVersion: ActivityConstants.algorithmVersion, fidelity: .beats,
                                            bounds: DateInterval(start: start, end: start.addingTimeInterval(90)),
                                            countedSeconds: 90, signals: [], phases: [], depth: nil,
                                            label: .unsorted, credited: [:], fingerprint: nil, splitCandidates: [])

        expect(SessionEntryCard.isAnalysing(session: fresh, isRunningLive: true, phases: nil,
                                            isPaused: false, hasPendingAway: false),
               "fresh unnamed live session should show Analysing", &problems)
        expect(SessionEntryCard.isAnalysing(session: fresh, isRunningLive: true, phases: unsorted,
                                            isPaused: false, hasPendingAway: false),
               "unsorted live session should show Analysing", &problems)
        expect(!SessionEntryCard.isAnalysing(session: fresh, isRunningLive: true, phases: settled,
                                             isPaused: false, hasPendingAway: false),
               "settled live session should stop showing Analysing", &problems)
        expect(!SessionEntryCard.isAnalysing(session: fresh, isRunningLive: true, phases: nil,
                                             isPaused: true, hasPendingAway: false),
               "paused session should not show Analysing", &problems)
        let named = DaySession(id: fresh.id, threadID: fresh.threadID, name: "Daybook", workType: .deepWork,
                               start: fresh.start, end: fresh.end, worked: fresh.worked,
                               stretches: 1, spans: fresh.spans, recordIDs: fresh.recordIDs, isRunning: true)
        expect(!SessionEntryCard.isAnalysing(session: named, isRunningLive: true, phases: nil,
                                             isPaused: false, hasPendingAway: false),
               "user-named live session should not show Analysing", &problems)
        let longCollapsed = DaySession(id: fresh.id, threadID: fresh.threadID, name: "", workType: .deepWork,
                                       start: start, end: start.addingTimeInterval(1_200), worked: 1_200,
                                       stretches: 1, spans: fresh.spans, recordIDs: fresh.recordIDs, isRunning: true)
        expect(!SessionEntryCard.isAnalysing(session: longCollapsed, isRunningLive: true, phases: nil,
                                             isPaused: false, hasPendingAway: false),
               "collapsed long session with nil phases should not falsely claim Analysing", &problems)
        expect(SessionEntryCard.phaseSymbol(.browsing) == "globe"
               && SessionEntryCard.phaseSymbol(.away) == "pause.circle"
               && SessionEntryCard.phaseSymbol(.purpose(.coding)) == AppPurpose.coding.symbolName,
               "phase symbols should map cleanly for purpose, browsing, and away", &problems)
        return problems
    }

    private static func awayCreditUndoAcrossStretchDetach() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            guard let f = makeFixture(clock) else { return ["fixture setup failed"] }
            defer {
                MemoryDefaults.remove(named: f.suite)
                try? FileManager.default.removeItem(at: f.directory)
            }

            func row(for record: SessionRecord) -> DaySession {
                DaySession(id: record.id, threadID: record.threadID,
                           name: record.name, workType: record.workType,
                           start: record.start, end: record.end,
                           worked: record.workSeconds, stretches: 1,
                           spans: [DateInterval(start: record.start, end: record.end)],
                           recordIDs: [record.id], isRunning: false)
            }

            func addAbsenceAndCredit(workBefore: TimeInterval = 600, away: TimeInterval = 1_200) -> UUID? {
                clock.advance(workBefore)
                f.engine.transition(on: .awayBegan(trigger: .screenLock))
                clock.advance(away)
                f.engine.transition(on: .awayEnded)
                guard f.store.resolve(.mergeTime) else { return nil }
                return f.engine.lastAwayDecision?.id
            }

            // 1. Exact repro: credited archived stretch splits from its thread on rename ->
            //    away credit stays undoable, neighbour stays untouched, and undoing rename afterward works.
            let groupThread = UUID()
            f.engine.start(workType: .deepWork, intent: "Drafting", threadID: groupThread)
            guard let creditID = addAbsenceAndCredit() else {
                return ["setup failed: could not credit 20m away time"]
            }
            f.engine.stop()
            guard let credited = f.archive.records.first else { return ["credited stretch was not archived"] }
            let neighbour = SessionRecord(name: "Drafting", workType: .deepWork,
                                          start: clock.value.addingTimeInterval(600),
                                          end: clock.value.addingTimeInterval(1_800),
                                          workSeconds: 1_200, threadID: groupThread)
            f.archive.append(neighbour)
            let beforeCreditSeconds = credited.workSeconds // 10m work + 20m credit = 1800s

            expect(f.store.renameSession(row(for: credited), to: "Solo stretch"),
                   "renaming credited stretch to split it from its group failed", &problems)
            let renameUndoID = f.store.lastCorrection?.id
            let detached = f.archive.records.first(where: { $0.id == credited.id })
            expect(detached?.name == "Solo stretch" && detached?.threadID != groupThread,
                   "renamed stretch did not detach onto a new thread", &problems)
            expect(f.archive.records.first(where: { $0.id == neighbour.id })?.name == "Drafting"
                   && f.archive.records.first(where: { $0.id == neighbour.id })?.threadID == groupThread,
                   "neighbour stretch should stay untouched on original thread", &problems)
            expect(f.store.undoAwayDecision(expectedID: creditID),
                   "undoing away credit after splitting archived stretch was refused: \(f.store.correctionError ?? "nil")",
                   &problems)
            let afterCreditUndo = f.archive.records.first(where: { $0.id == credited.id })
            SelfTest.expectClose(afterCreditUndo?.workSeconds ?? -1, beforeCreditSeconds - 1_200,
                                 "20m away credit should be removed after split", &problems)
            expect(afterCreditUndo?.name == "Solo stretch",
                   "undoing away credit should preserve the detached stretch's new name", &problems)
            expect(renameUndoID.map { f.store.undoCorrection(expectedID: $0) } == true,
                   "undoing the rename after undoing the away credit failed", &problems)
            let reattached = f.archive.records.first(where: { $0.id == credited.id })
            expect(reattached?.name == "Drafting" && reattached?.threadID == groupThread,
                   "undoing rename did not re-attach stretch to original thread", &problems)
            SelfTest.expectClose(reattached?.workSeconds ?? -1, beforeCreditSeconds - 1_200,
                                 "undoing rename must keep the away credit undone", &problems)
            expect(f.engine.lastAwayDecision?.threadID == groupThread,
                   "reopened away receipt should follow re-attached stretch back to original thread", &problems)

            // 2. Reverse order + multi-credit: stretch with TWO credits splits on category change ->
            //    undo category (re-attaches), then detach again via rename, then undo BOTH credits.
            clock.advance(3_600)
            let multiThread = UUID()
            f.engine.start(workType: .deepWork, intent: "Spec", threadID: multiThread)
            guard let firstCreditID = addAbsenceAndCredit(workBefore: 600, away: 1_200),
                  let secondCreditID = addAbsenceAndCredit(workBefore: 600, away: 1_200) else {
                return problems + ["multi-credit setup failed"]
            }
            f.engine.stop()
            guard let multi = f.archive.records.last else { return problems + ["multi-credit record missing"] }
            let multiNeighbour = SessionRecord(name: "Spec", workType: .deepWork,
                                               start: clock.value.addingTimeInterval(600),
                                               end: clock.value.addingTimeInterval(1_200),
                                               workSeconds: 600, threadID: multiThread)
            f.archive.append(multiNeighbour)

            expect(f.store.setWorkType(.learning, for: row(for: multi)),
                   "category split on multi-credit stretch failed", &problems)
            let catUndoID = f.store.lastCorrection?.id
            expect(catUndoID.map { f.store.undoCorrection(expectedID: $0) } == true,
                   "undo of category split failed", &problems)
            guard let reattachedMulti = f.archive.records.first(where: { $0.id == multi.id }) else {
                return problems + ["reattached multi-credit record missing"]
            }
            expect(f.store.renameSession(row(for: reattachedMulti), to: "Detached spec"),
                   "second split via rename on multi-credit stretch failed", &problems)
            expect(f.store.undoAwayDecision(expectedID: firstCreditID),
                   "first credit Undo after split failed: \(f.store.correctionError ?? "nil")", &problems)
            expect(f.store.undoAwayDecision(expectedID: secondCreditID),
                   "second credit Undo after split failed (linkCreditRecords drift): \(f.store.correctionError ?? "nil")",
                   &problems)
            let finalMulti = f.archive.records.first(where: { $0.id == multi.id })
            SelfTest.expectClose(finalMulti?.workSeconds ?? -1, 1_200,
                                 "both 20m credits should be removed leaving 20m real work", &problems)

            // 3. Live credited stretch detaches while live -> stops/archives -> Undo rename -> Undo credit.
            clock.advance(3_600)
            let liveGroup = UUID()
            let earlier = SessionRecord(name: "Build", workType: .deepWork,
                                        start: clock.value.addingTimeInterval(-1_200),
                                        end: clock.value.addingTimeInterval(-600),
                                        workSeconds: 600, threadID: liveGroup)
            f.archive.append(earlier)
            f.engine.start(workType: .deepWork, intent: "Build", threadID: liveGroup)
            guard let liveCreditID = addAbsenceAndCredit(workBefore: 600, away: 1_200) else {
                return problems + ["live credit setup failed"]
            }
            let liveID = f.engine.activeRecordID
            let liveRow = DaySession(id: liveID, threadID: liveGroup, name: "Build", workType: .deepWork,
                                     start: f.engine.sessionStartDate, end: clock.value,
                                     worked: f.engine.elapsed, stretches: 1,
                                     spans: [DateInterval(start: f.engine.sessionStartDate, end: clock.value)],
                                     recordIDs: [liveID], isRunning: true)
            expect(f.store.renameSession(liveRow, to: "Live solo"),
                   "detaching live credited stretch failed", &problems)
            let liveRenameUndoID = f.store.lastCorrection?.id
            f.engine.stop()
            expect(liveRenameUndoID.map { f.store.undoCorrection(expectedID: $0) } == true,
                   "undoing live detach after stop failed", &problems)
            expect(f.store.undoAwayDecision(expectedID: liveCreditID),
                   "undoing away credit after stop + undo-detach failed: \(f.store.correctionError ?? "nil")",
                   &problems)
            let restoredLive = f.archive.records.first(where: { $0.id == liveID })
            SelfTest.expectClose(restoredLive?.workSeconds ?? -1, 600,
                                 "live credited stretch should keep only its 10m real work", &problems)
            return problems
        }
    }
}
