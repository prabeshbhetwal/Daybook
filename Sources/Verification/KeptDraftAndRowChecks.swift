import Foundation

/// What a click or a restart of a surface must not lose or misname: a break's
/// row, a project's draft, an open sheet, the Undo on a card, and the words
/// for a day, a category and a session that does not count.
enum KeptDraftAndRowChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A renamed break keeps its row, its length and an Undo", renamedBreakKeepsItsRow),
        ("A folded quiet run keeps its place and its start as the day grows", quietRunIsStable),
        ("Expand All opens every gap card that can open", expandAllReachesIdleGaps),
        ("A day with focus and no app use is not called empty", focusWithoutAppUse),
        ("The longest stretch ignores a length the clock could not hold", impossibleStretch),
        ("A celebration waits while the card on screen offers Undo", undoCardIsNotReplaced),
        ("Open Daybook leaves an open sheet alone", openKeepsTheSheet),
        ("Adding sessions to a project lists the newest few and searches the rest", projectSessionList),
        ("Categories and uncounted time are named in words people use", plainNames),
        ("Searching Settings for notifications finds the reminders", notificationsAreFound),
    ]

    private static func renamedBreakKeepsItsRow() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let now = SelfTest.gregorian.date(from: DateComponents(year: 2026, month: 8, day: 31, hour: 18))!
            let walk = SessionRecord(name: "Break", workType: .breakTime, start: now.addingTimeInterval(-7_200),
                                     end: now.addingTimeInterval(-5_400), workSeconds: 1_800)
            let directory = SelfTest.scratchDirectory()
            let suite = "fc-selftest-break-row-\(UUID().uuidString)"
            defer {
                MemoryDefaults.remove(named: suite)
                try? FileManager.default.removeItem(at: directory)
            }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let data = try? JSONEncoder().encode([walk]),
                  (try? data.write(to: directory.appendingPathComponent("sessions.json"))) != nil,
                  let defaults = MemoryDefaults.suite(named: suite) else { return ["could not write the fixture archive"] }
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                       archive: SessionArchive(directory: directory, now: { now }),
                                       ownBundleID: "com.test.self", schedulesDwell: false, now: { now })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     applicationIsRunning: { _ in false }, activateApplication: { _, _ in },
                                     now: { now })
            func rests() -> [RestEntry] {
                store.storyTimelineItems(on: now).compactMap {
                    if case .moment(.entry(.rest(let rest))) = $0 { return rest }
                    return nil
                }
            }
            func notices() -> [String] {
                store.storyTimelineItems(on: now).compactMap {
                    if case .correction(_, let title, _) = $0 { return title }
                    return nil
                }
            }
            expect(rests().map(\.name) == ["Break"], "the fixture shows one break, got \(rests().map(\.name))", &problems)
            expect(store.breakRenameCorrectionID(recordID: walk.id) == nil, "an untouched break offers Undo", &problems)
            expect(store.renameBreak(recordID: walk.id, to: "walk"), "the rename was refused", &problems)
            expect(rests().map(\.name) == ["Walk"] && rests().first?.length == 1_800,
                   "the renamed break is still a break row, got \(rests())", &problems)
            expect(notices().isEmpty, "no notice stands in for it, got \(notices())", &problems)
            guard let undo = store.breakRenameCorrectionID(recordID: walk.id) else {
                return problems + ["the renamed break offers no Undo"]
            }
            expect(store.undoCorrection(expectedID: undo) && rests().map(\.name) == ["Break"],
                   "Undo gives the old name back, got \(rests().map(\.name))", &problems)
            return problems
        }
    }

    private static func quietRunIsStable() -> [String] {
        var problems: [String] = []
        func gap(_ from: Double, _ to: Double) -> StoryMoment {
            .unrecorded(DateInterval(start: SelfTest.base.addingTimeInterval(from * 60),
                                     end: SelfTest.base.addingTimeInterval(to * 60)), reason: .unknown)
        }
        // Newest first, as the story lists them.
        let before = StoryQuietGrouping.run(from: [gap(30, 60), gap(0, 20)])
        let after = StoryQuietGrouping.run(from: [gap(90, 120), gap(30, 60), gap(0, 20)])
        expect(before.id == after.id, "a newer stretch renamed the run: \(before.id) became \(after.id)", &problems)
        expect(after.span?.start == SelfTest.base, "the run starts at its first stretch", &problems)
        return problems
    }

    private static func expandAllReachesIdleGaps() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            func idle(_ from: Double, _ to: Double) -> StoryMoment {
                .unrecorded(DateInterval(start: SelfTest.base.addingTimeInterval(from * 60),
                                         end: SelfTest.base.addingTimeInterval(to * 60)), reason: .idle)
            }
            let explained = idle(0, 20), plain = idle(40, 50)
            let ids = DayStory.expandableIDs(in: [.moment(plain), .moment(explained)], fold: 0,
                                             isExplained: { $0.start == SelfTest.base })
            expect(ids == [StoryTimelineItem.moment(explained).id],
                   "only the idle gap the log explains opens, got \(ids)", &problems)
            return problems
        }
    }

    private static func focusWithoutAppUse() -> [String] {
        var problems: [String] = []
        let length: (TimeInterval) -> String = { "\(Int($0 / 60))m" }
        let logged = DayFacts(tracked: 0, focused: 3_600, sessions: 1)
        expect(logged.isActive && logged.recorded(length) == ["60m focused", "app use not recorded", "1 session"],
               "a logged hour reads \(logged.recorded(length))", &problems)
        let usual = DayFacts(tracked: 7_200, focused: 3_600, sessions: 2)
        expect(usual.recorded(length) == ["60m focused", "120m at the Mac", "2 sessions"],
               "a usual day reads \(usual.recorded(length))", &problems)
        expect(!DayFacts().isActive && DayFacts().recorded(length) == ["nothing recorded"],
               "an empty day reads \(DayFacts().recorded(length))", &problems)
        return problems
    }

    private static func impossibleStretch() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let start = SelfTest.base
            func record(_ worked: TimeInterval) -> SessionRecord {
                SessionRecord(name: "Parser", workType: .deepWork, start: start,
                              end: start.addingTimeInterval(6_000), workSeconds: worked)
            }
            expect(record(5_700).hasPossibleWork && record(6_000.5).hasPossibleWork,
                   "a real stretch counts, rounding and all", &problems)
            for worked in [1e300, .infinity, .nan, 0, -60, 6_100] {
                expect(!record(worked).hasPossibleWork, "\(worked) s in a 6000 s span was believed", &problems)
            }

            let clock = TestClock(start.addingTimeInterval(20_000))
            let directory = SelfTest.scratchDirectory()
            let suite = "fc-selftest-longest-\(UUID().uuidString)"
            defer {
                MemoryDefaults.remove(named: suite)
                try? FileManager.default.removeItem(at: directory)
            }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let data = try? JSONEncoder().encode([record(5_700), record(1e300)]),
                  (try? data.write(to: directory.appendingPathComponent("sessions.json"))) != nil,
                  let defaults = MemoryDefaults.suite(named: suite) else { return ["could not write the fixture archive"] }
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                       archive: SessionArchive(directory: directory, now: { clock.value }),
                                       ownBundleID: "com.test.self", schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            expect(store.awardFacts.longestStretch?.seconds == 5_700,
                   "the longest stretch is the real one, got \(store.awardFacts.longestStretch?.seconds ?? -1)", &problems)
            return problems
        }
    }

    private static func undoCardIsNotReplaced() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let hud = RewardHUD()
            expect(!hud.offersUndo, "nothing on screen offers Undo", &problems)
            hud.show(title: "Parser session started", detail: "", symbolName: "play.circle.fill", undo: {})
            expect(hud.offersUndo, "the automatic session's card offers Undo", &problems)
            hud.dismiss()
            expect(!hud.offersUndo, "a dismissed card still held celebrations back", &problems)
            hud.show(title: "1h focused today", detail: "", symbolName: "sparkles", undo: nil)
            expect(!hud.offersUndo, "a celebration claims an Undo", &problems)
            hud.dismiss()

            // An eyes reminder due behind the Undo is neither shown nor
            // counted, and comes once the card has gone.
            guard let eyes = BreakStoreChecks.make(prepare: { engine, _ in
                engine.store.breakEyes = true
                engine.store.breakGuardEnabled = false
                engine.store.breakSchedule.weekdays = Array(repeating: .off, count: 7)
            }) else { return problems + ["could not create isolated preferences"] }
            defer { eyes.close() }
            var asked = 0
            var shown = 0
            eyes.work(-25, 0)
            eyes.store.onBreakDue = { prompt in
                asked += 1
                return AppCoordinator.deliverBreakReminder(prompt, reachesScreen: true, hud: hud) { shown += 1 }
            }
            hud.show(title: "Parser session started", detail: "", symbolName: "play.circle.fill", undo: {})
            eyes.store.refresh()
            expect(asked == 1 && shown == 0, "the eyes reminder replaced the Undo: asked \(asked), shown \(shown)", &problems)
            expect(eyes.persistence.lastBreakNotice == nil, "a reminder nobody saw was counted as given", &problems)
            hud.dismiss()
            eyes.clock.advance(5)
            eyes.store.refresh()
            expect(shown == 1, "the eyes reminder comes once the card has gone, got \(shown)", &problems)
            expect(eyes.persistence.lastBreakNotice?.tier == .micro, "and only then is it counted", &problems)
            return problems
        }
    }

    private static func openKeepsTheSheet() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }
            let navigation = MainWindowModel(store: store)
            navigation.showHistory(.projects)
            navigation.revealApplication()
            expect(navigation.workspace == .history && navigation.historyPage == .projects, "Open Daybook closed Projects", &problems)
            navigation.openSheet(.settings)
            navigation.revealApplication()
            expect(navigation.sheet == nil, "the Settings route outlived Open Daybook", &problems)
            return problems
        }
    }

    private static func projectSessionList() -> [String] {
        var problems: [String] = []
        func fact(_ name: String, _ type: WorkType, agent: TimeInterval = 0) -> ProjectHistorySessionFact {
            ProjectHistorySessionFact(threadID: UUID(), recordIDs: [], name: name, workType: type,
                                      start: SelfTest.base, end: SelfTest.base.addingTimeInterval(600), worked: 600,
                                      agent: agent, together: 0, personalFocus: 600 - agent, missing: false)
        }
        let facts = (1...12).map { fact("Parser \($0)", .deepWork) } + [fact("Café plan", .meetings)]
        let first = ProjectHistorySessionList(facts, matching: "  ", limit: 5)
        expect(first.shown == Array(facts.prefix(5)) && first.hidden == 8,
               "the newest five, with \(first.hidden) more", &problems)
        let named = ProjectHistorySessionList(facts, matching: "plan cafe", limit: 5)
        expect(named.shown.map(\.name) == ["Café plan"] && named.hidden == 0,
               "both words, any order or accent, got \(named.shown.map(\.name))", &problems)
        let category = ProjectHistorySessionList(facts, matching: WorkType.meetings.displayName, limit: 5)
        expect(category.shown.map(\.name) == ["Café plan"], "a category finds its sessions", &problems)
        expect(!facts[0].splitsWorkedTime && fact("Agent run", .deepWork, agent: 300).splitsWorkedTime,
               "the time is repeated only when it divides", &problems)
        return problems
    }

    private static func plainNames() -> [String] {
        var problems: [String] = []
        let name = SharingWorkspace.categoryName(WorkType.deepWork.rawValue)
        expect(name == WorkType.deepWork.displayName && name != "deepWork", "the preview reads \(name)", &problems)
        expect(SessionReportView.workedLabel(.deepWork) == "focused"
               && !SessionReportView.workedLabel(.unsorted).hasPrefix("focus"),
               "uncounted time reads \(SessionReportView.workedLabel(.unsorted))", &problems)
        return problems
    }

    private static func notificationsAreFound() -> [String] {
        var problems: [String] = []
        for query in ["notifications", "notification"] {
            let pages = SettingsSearchEngine.search(query).map(\.entry.page)
            expect(pages.contains(.breaks), "\(query) finds the break reminders, got \(pages)", &problems)
        }
        return problems
    }
}
