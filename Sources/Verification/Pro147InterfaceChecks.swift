import AppKit
import ServiceManagement
import SwiftUI

/// Typed words that stay, what is heard and seen of the interface, and editors
/// that save only what the person changed.
enum Pro147InterfaceChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Removing a session says how much it takes, on every day", removalNamesEveryDay),
        ("A session keeps its row and its typed words when it ends", typedWordsOutliveTheRow),
        ("A half-typed next step is saved at quit", nextStepSavedAtQuit),
        ("A refused new session leaves the Start field alone", refusedStartKeepsNothing),
        ("An unnamed session is called by its category", unnamedSessionUsesCategory),
        ("The bar fits a small screen at the largest zoom", barFitsAtLargestZoom),
        ("Moving through lists says what is highlighted", highlightsAreSpoken),
        ("Session cards say durations in words", durationsAreSpokenInWords),
        ("The review's next buttons say what they do", nextButtonsSayTheirAction),
        ("Offers of one name are one card, taken and undone together", offersGroupAndUndoTogether),
        ("A project says the time worked and its entries can be edited", projectTotalsAndEdits),
        ("Saving a category keeps what changed elsewhere", editorsSaveOnlyWhatChanged),
        ("A custom duration follows a value changed elsewhere", customDurationFollows),
        ("The global shortcut lets go while a new one is recorded", shortcutLetsGoWhileRecording),
        ("A tour step already done is ticked, not asked for", tourTicksWhatIsDone),
        ("Open at login is offered once, after a first session", loginIsOfferedOnce),
        ("Increase Contrast strengthens lines and the focus ramp", increaseContrastIsHonoured),
        ("Split bars can be told apart without colour", barPartsHaveTheirOwnMarks),
        ("The words say session and Today", retiredWordsAreGone),
    ]

    private static func removalNamesEveryDay() -> [String] {
        withStore { store, engine, clock, problems in
            let calendar = SelfTest.gregorian
            let today = calendar.startOfDay(for: clock.value)
            let thread = UUID()
            let earlier = ActivitySnapshotChecks.record(from: today.addingTimeInterval(-3 * 3_600),
                                                        seconds: 3_600, thread: thread)
            let later = ActivitySnapshotChecks.record(from: today.addingTimeInterval(8 * 3_600),
                                                      seconds: 3_600, thread: thread)
            engine.archive.append(earlier)
            engine.archive.append(later)
            let scope = store.removalScope(for: ActivitySnapshotChecks.daySession([later]), calendar: calendar)
            expect(scope.stretches == 2, "Remove should count both stretches, got \(scope.stretches)", &problems)
            expect(scope.days.count == 2 && scope.reachesAnotherDay,
                   "Remove should name both days, got \(scope.days)", &problems)
            let sentence = scope.sentence(name: "Parser", now: clock.value)
            expect(sentence.contains("2 stretches") && sentence.contains("2 hours"),
                   "the confirmation should give stretches and time, got \(sentence)", &problems)
        }
    }

    private static func typedWordsOutliveTheRow() -> [String] {
        withStore { store, _, clock, problems in
            let id = UUID()
            func row(running: Bool) -> StoryMoment {
                .entry(.session(DaySession(id: id, threadID: id, name: "Parser", workType: .deepWork,
                                           start: clock.value, end: clock.value.addingTimeInterval(600),
                                           worked: 600, stretches: 1, spans: [], isRunning: running)))
            }
            expect(row(running: true).id == row(running: false).id,
                   "ending a session should not make a new row: \(row(running: true).id), "
                   + "\(row(running: false).id)", &problems)
            let draft = store.inlineDrafts.rename(id)
            draft.begin(with: "Parser")
            expect(!draft.isOpen, "an editor nobody typed in should not hold an update", &problems)
            draft.text = "Parser tests"
            expect(store.inlineDrafts.rename(id).text == "Parser tests" && draft.isOpen,
                   "the name being typed should still be there for the next view of the card", &problems)
            expect(store.inlineDrafts.isWriting(sessionID: id, recordIDs: []),
                   "a card holding an open editor should know it", &problems)
        }
    }

    private static func nextStepSavedAtQuit() -> [String] {
        withStore { store, engine, clock, problems in
            let record = ActivitySnapshotChecks.record(from: clock.value.addingTimeInterval(-3_600), seconds: 600)
            engine.archive.append(record)
            let draft = store.inlineDrafts.nextStep(NextStepPlace(recordID: record.id))
            draft.isOpen = true
            draft.text = "Write the tests"
            let attempt = store.saveNoteDraftsForQuit()
            let saved = store.sessionMetadata(for: record.id)?.nextStep?.text
            expect(attempt.allSaved && saved == "Write the tests",
                   "quitting should save the typed next step, got \(saved ?? "nothing")", &problems)
        }
    }

    private static func refusedStartKeepsNothing() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-pro147-refused-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            var refuses = false
            let archive = SessionArchive(directory: SelfTest.scratchDirectory(), now: { clock.value },
                                         writeOverride: { _ in refuses ? "Disk full" : nil })
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults), archive: archive,
                                       ownBundleID: "fc.pro147", schedulesDwell: false, now: { clock.value })
            engine.start(workType: .deepWork, intent: "Coding")
            var snapshot = engine.snapshot()
            snapshot.isAuto = true
            engine.restore(from: snapshot)
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.isNamingAutomaticSession = true
            clock.advance(600)
            refuses = true
            let before = store.workType
            let saved = store.applyAutomaticSessionCorrection(intent: "Standup", workType: .meetings)
            expect(!saved, "a start the archive refused should be reported as not saved", &problems)
            expect(store.intent.isEmpty && store.workType == before,
                   "the Start field should be left as it was, got “\(store.intent)”", &problems)
            expect(store.isNamingAutomaticSession, "the naming row should stay open", &problems)
            return problems
        }
    }

    private static func unnamedSessionUsesCategory() -> [String] {
        withStore { store, engine, _, problems in
            engine.start(workType: .meetings, intent: "")
            expect(store.activeIntent == WorkType.meetings.displayName,
                   "an unnamed session should be called by its category, got \(store.activeIntent)", &problems)
        }
    }

    private static func barFitsAtLargestZoom() -> [String] {
        MainActor.assumeIsolated {
            final class AnchorBox {
                var frames: [CoachAnchor: CGRect] = [:]
            }
            var problems: [String] = []
            let previous = ZoomModel.shared.percent
            ZoomModel.shared.apply(percent: 160)
            defer {
                ZoomModel.shared.apply(percent: previous)
                FixtureFactory.cleanUp()
            }
            let width: CGFloat = 1_280
            for state in [FixtureState.idleWithHistory, .running] {
                let store = FixtureFactory.store(for: state)
                let navigation = MainWindowModel(store: store)
                let box = AnchorBox()
                let host = NSHostingView(rootView:
                    StoryChromeBar(store: store, navigation: navigation, showsAsk: true)
                        .frame(width: width)
                        .overlayPreferenceValue(CoachAnchorKey.self) { values in
                            GeometryReader { proxy in
                                let frames = values.mapValues { proxy[$0] }
                                Color.clear.onChange(of: frames, initial: true) { _, rects in
                                    box.frames = rects
                                }
                            }
                        })
                let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: 600),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                host.frame = NSRect(x: 0, y: 0, width: width, height: 600)
                window.orderFront(nil)
                defer {
                    window.orderOut(nil)
                    window.contentView = nil
                    window.close()
                }
                host.layoutSubtreeIfNeeded()
                window.layoutIfNeeded()
                // The bar measures itself, then draws again for that width.
                _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.3)
                host.layoutSubtreeIfNeeded()
                if let settings = box.frames[.settings] {
                    expect(settings.maxX <= width + 1,
                           "the \(state.rawValue) bar should end inside \(Int(width))pt, "
                           + "Settings ends at \(Int(settings.maxX))", &problems)
                } else {
                    problems.append("the \(state.rawValue) bar never placed its Settings button")
                }
            }
            return problems
        }
    }

    private static func highlightsAreSpoken() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let picked = ActivityChooser.spokenHighlight(name: "Refactor", category: "Deep work",
                                                         isPinned: true, position: 2, count: 12)
            expect(picked == "Refactor, Deep work, pinned, 2 of 12", "the picker said \(picked)", &problems)
            expect(SettingsSearchResultsView.spokenCount(1) == "1 matching setting",
                   "one result was counted as \(SettingsSearchResultsView.spokenCount(1))", &problems)
            if let hit = SettingsSearchEngine.search("backup").first {
                let spoken = SettingsSearchResultsView.spokenHighlight(hit, position: 1, count: 4)
                expect(spoken.hasPrefix(hit.entry.title) && spoken.hasSuffix("1 of 4"),
                       "the highlighted setting was said as \(spoken)", &problems)
            } else {
                problems.append("no setting matched backup")
            }
            return problems
        }
    }

    private static func durationsAreSpokenInWords() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let id = UUID()
            let session = DaySession(id: id, threadID: id, name: "Parser", workType: .deepWork,
                                     start: SelfTest.base, end: SelfTest.base.addingTimeInterval(7_500),
                                     worked: 7_500, stretches: 1, spans: [], isRunning: false,
                                     agent: 900, together: 300)
            let label = HistorySessionRow.spokenLabel(session)
            expect(label.contains("2 hours"), "the card should say its length in words: \(label)", &problems)
            expect(label.range(of: #"\b\d+[hms]\b"#, options: .regularExpression) == nil,
                   "a short unit is read as metres or seconds of arc: \(label)", &problems)
            return problems
        }
    }

    private static func nextButtonsSayTheirAction() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let quick = DailyReviewNextAction.quickStart(QuickStart(id: "a", name: "Notes", workType: .deepWork))
            expect(quick.buttonTitle == "Start Notes", "the button said \(quick.buttonTitle)", &problems)
            let thread = DailyReviewNextAction.continueThread(
                ThreadSummary(threadID: UUID(), name: "Parser", workType: .deepWork, totalWorked: 60, segments: 1,
                              firstStart: SelfTest.base, lastEnd: SelfTest.base, isRunning: false))
            expect(thread.buttonTitle == "Continue Parser", "the button said \(thread.buttonTitle)", &problems)
            return problems
        }
    }

    private static func offersGroupAndUndoTogether() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let alpha = UUID(), beta = UUID()
            let offers = [alpha, beta, alpha].map {
                ProjectHistorySuggestion(projectID: $0, threadID: UUID(), projectName: "P",
                                         sessionName: "P", sessionStart: SelfTest.base)
            }
            let groups = ProjectHistorySuggestionGroup.grouped(offers)
            expect(groups.map(\.suggestions.count) == [2, 1], "offers grouped as \(groups.map(\.suggestions.count))",
                   &problems)

            let directory = SelfTest.scratchDirectory()
            let archive = ProjectHistoryArchive(directory: directory, now: { SelfTest.base })
            guard let project = archive.createProject(name: "Parser") else { return ["no project"] }
            let sessions = [(threadID: UUID(), recordIDs: [UUID()]), (threadID: UUID(), recordIDs: [UUID()])]
            expect(archive.assignAll(sessions, to: project.id), "both sessions should be filed", &problems)
            let reopened = ProjectHistoryArchive(directory: directory, now: { SelfTest.base })
            expect(reopened.undoTitle == "Undo 2 assignments",
                   "Undo should offer both after a relaunch, got \(reopened.undoTitle ?? "nothing")", &problems)
            if let undo = reopened.document.lastUndo {
                expect(reopened.applyUndo(undo) && reopened.document.assignments.isEmpty,
                       "one Undo should take back both, left \(reopened.document.assignments.count)", &problems)
            }
            return problems
        }
    }

    private static func projectTotalsAndEdits() -> [String] {
        var problems: [String] = []
        let meeting = ProjectHistorySessionFact(
            threadID: UUID(), recordIDs: [UUID()], name: "Review", workType: .meetings, start: SelfTest.base,
            end: SelfTest.base.addingTimeInterval(3_600), worked: 3_600, agent: 0, together: 0,
            personalFocus: 0, missing: false)
        let totals = ProjectHistoryAccounting.totals(for: [meeting])
        expect(totals.worked == 3_600, "an hour of meetings should total an hour, got \(totals.worked)", &problems)

        let archive = ProjectHistoryArchive(directory: SelfTest.scratchDirectory(), now: { SelfTest.base })
        guard let project = archive.createProject(name: "Parser"),
              let work = archive.addWork(projectID: project.id, date: SelfTest.base,
                                         title: "Draft", detail: "First pass") else { return ["no work item"] }
        var edit = ProjectHistoryEdit(id: work.id, date: work.date, title: work.title, detail: work.detail)
        expect(!edit.isChanged, "an edit nobody typed in should not count", &problems)
        edit.title = "Final"
        // The detail changes elsewhere while the editor is open.
        expect(archive.updateWork(id: work.id, date: nil, title: nil, detail: "Second pass"),
               "the detail should save", &problems)
        expect(archive.updateWork(id: edit.id, date: edit.changedDate, title: edit.changedTitle,
                                  detail: edit.changedDetail), "the edit should save", &problems)
        let saved = archive.document.work.first
        expect(saved?.title == "Final" && saved?.detail == "Second pass",
               "only the typed title should be written, got \(saved?.title ?? "-"), \(saved?.detail ?? "-")",
               &problems)

        problems += MainActor.assumeIsolated { () -> [String] in
            var found: [String] = []
            let store = FixtureFactory.store(for: .firstRun)
            defer { FixtureFactory.cleanUp() }
            guard let project = store.createProject(named: "Alpha") else { return ["no project"] }
            let form = ProjectHistoryFormDraft()
            form.attach(to: store)
            form.select(project.id, projects: store.projectHistoryArchive.projects, now: SelfTest.base)
            var typed = ProjectHistoryEdit(id: UUID(), date: SelfTest.base, title: "Old")
            typed.title = "New"
            form.updateDraft { $0.noteEdit = typed }
            form.disappear()
            expect(form.draft(for: project.id).noteEdit?.title == "New",
                   "a half-made edit should still be there when Projects opens again", &found)
            return found
        }
        return problems
    }

    private static func editorsSaveOnlyWhatChanged() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let id = WorkTypeCatalog.newCustomID()
            let opened = WorkTypeDefinition(id: id, name: "Writing", symbolName: WorkTypeSymbols.fallback,
                                            hue: .blue, countsWhileWatching: false, isRetired: false,
                                            dailyGoal: nil, remindsBreaks: true, countsTowardFocus: true)
            let form = CategoryEditorState()
            form.edit(opened)
            form.hue = .green
            var newer = opened
            newer.name = "Drafting"
            newer.dailyGoal = 3_600
            WorkTypeCatalog.shared.apply(customisations: [newer])
            defer { WorkTypeCatalog.shared.apply(customisations: []) }
            let saved = form.definitionForSaving(existing: [newer])
            expect(saved?.hue == .green && saved?.name == "Drafting" && saved?.dailyGoal == 3_600,
                   "only the colour was changed here, saved \(saved?.name ?? "-"), goal \(saved?.dailyGoal ?? 0)",
                   &problems)

            guard let utility = AppPurposeCatalog.builtInDefinition(for: AppPurpose.utility.rawValue) else {
                return ["no built-in app category"]
            }
            let apps = AppCategoryEditorState()
            apps.edit(utility, assigned: ["a", "b"])
            apps.assignedBundleIDs = ["b", "c"]
            // Meanwhile "b" was moved out and "d" moved in.
            let merged = apps.bundleIDsForSaving(current: ["a", "d"])
            expect(merged == ["c", "d"], "only this form's moves should be applied, got \(merged.sorted())", &problems)
            return problems
        }
    }

    private static func customDurationFollows() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let after = ThresholdControl.redraft("45", from: 2_700, to: 1_500, isNever: false, focused: false)
            expect(after == "25", "the field should show the new value, got \(after ?? "no change")", &problems)
            let typing = ThresholdControl.redraft("50", from: 2_700, to: 1_500, isNever: false, focused: true)
            expect(typing == nil, "a number being typed should be left, got \(typing ?? "-")", &problems)
            return problems
        }
    }

    private static func shortcutLetsGoWhileRecording() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let coordinator = ShortcutRecordingCoordinator.shared
            let previous = coordinator.onRecordingChanged
            defer { coordinator.onRecordingChanged = previous }
            let hotKey = HotKeyMonitor()
            coordinator.onRecordingChanged = { hotKey.setSuspended($0) }
            let id = UUID()
            coordinator.begin(id: id, cancel: {})
            expect(hotKey.isSuspended, "the shortcut should be let go while recording", &problems)
            coordinator.end(id: id)
            expect(!hotKey.isSuspended, "the shortcut should be taken back afterwards", &problems)
            return problems
        }
    }

    private static func tourTicksWhatIsDone() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let coach = FirstRunCoach()
            coach.observe(FirstRunSignals(sessionRunning: true, otherAppRecorded: true))
            coach.begin()
            coach.jump(to: .firstSession)
            coach.advance()
            expect(coach.progress?.task == .startSession && coach.progress?.phase == .done,
                   "a running session should tick the start card", &problems)
            coach.jump(to: .macSaw)
            expect(coach.progress?.task == .useAnotherApp && coach.progress?.phase == .done,
                   "recorded apps should tick the other-app card", &problems)
            return problems
        }
    }

    private static func loginIsOfferedOnce() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-pro147-login-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let store = PersistenceStore(defaults: defaults)
            store.settleLoginOffer()
            var status = SMAppService.Status.notRegistered
            let model = SettingsModel(store: store, isTrackingEnabled: true,
                                      onChange: {}, onTrackingChanged: { _ in },
                                      readLoginItemStatus: { status },
                                      setLoginItemEnabled: { status = $0 ? .enabled : .notRegistered },
                                      dataDirectory: SelfTest.scratchDirectory())
            expect(model.loginOfferPending, "a new install should be offered Open at login", &problems)
            model.answerLoginOffer(open: true)
            expect(status == .enabled, "Open at Login should register the app", &problems)
            expect(!store.loginOfferPending, "the answer should end the offer", &problems)
            store.settleLoginOffer()
            expect(!store.loginOfferPending, "a later launch should not ask again", &problems)
            return problems
        }
    }

    private static func increaseContrastIsHonoured() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            func resolved(_ colour: () -> NSColor, _ name: NSAppearance.Name) -> NSColor {
                NSColor.matchInChecks = name
                defer { NSColor.matchInChecks = nil }
                let paired = colour()
                return paired.usingColorSpace(.sRGB) ?? paired
            }
            let lines: [(String, () -> NSColor)] = [("shared", { Tokens.Colour.nsColour(.line, oled: false) }),
                                                    ("story", { StoryStyle.nsLine(oled: false) })]
            for (name, line) in lines {
                let everyday = resolved(line, .aqua).alphaComponent
                let strong = resolved(line, .accessibilityHighContrastAqua).alphaComponent
                expect(strong >= everyday + 0.2,
                       "the \(name) hairline should strengthen, \(everyday) to \(strong)", &problems)
            }
            let pages: [(NSAppearance.Name, UInt32)] = [(.accessibilityHighContrastAqua, 0xFFFFFF),
                                                        (.accessibilityHighContrastDarkAqua, 0x2C2C2E)]
            for (appearance, page) in pages {
                let tint = resolved({ FocusRamp.tint(.under2h) }, appearance)
                func mix(_ top: CGFloat, _ shift: UInt32) -> UInt32 {
                    let under = CGFloat((page >> shift) & 0xFF)
                    let value = top * 255 * tint.alphaComponent + under * (1 - tint.alphaComponent)
                    return UInt32(value.rounded()) << shift
                }
                let drawn = mix(tint.redComponent, 16) | mix(tint.greenComponent, 8) | mix(tint.blueComponent, 0)
                let ratio = SelfTest.contrastRatio(drawn, page)
                expect(ratio >= 3, "the faintest focus step should hold 3:1 with Increase Contrast, got \(ratio)",
                       &problems)
            }
            return problems
        }
    }

    private static func barPartsHaveTheirOwnMarks() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let box = CGRect(x: 0, y: 0, width: 40, height: 8)
            let marks = (0..<5).map { PartPattern(kind: $0, step: 4).path(in: box) }
            for first in 0..<marks.count {
                for second in (first + 1)..<marks.count where marks[first] == marks[second] {
                    problems.append("parts \(first) and \(second) are marked alike")
                }
            }
            return problems
        }
    }

    private static func retiredWordsAreGone() -> [String] {
        MainActor.assumeIsolated {
            var words = AppTab.allCases.map(\.title) + AppShortcutAction.allCases.map(\.title)
                + SettingsSection.allCases.map(\.title) + [ContinuationPolicy.explanation]
            for chapter in FirstRunScript.chapters {
                for card in chapter.cards {
                    words += [card.sentence, card.body, card.note ?? "", card.result ?? ""]
                }
            }
            return words.filter {
                $0.range(of: #"\b[Tt]hreads?\b|\bStory\b|day's story"#, options: .regularExpression) != nil
            }.map { "this should say session or Today: \($0)" }
        }
    }

    private static func withStore(_ body: (SessionStore, SessionEngine, TestClock, inout [String]) -> Void) -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-pro147-interface-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                       archive: SelfTest.makeArchive(clock),
                                       ownBundleID: "fc.pro147.test", schedulesDwell: false,
                                       now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     metadataArchive: SessionMetadataArchive(directory: SelfTest.scratchDirectory()),
                                     now: { clock.value })
            body(store, engine, clock, &problems)
            return problems
        }
    }
}
