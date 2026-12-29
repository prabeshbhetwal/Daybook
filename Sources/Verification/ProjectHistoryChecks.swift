import Foundation

/// Project history: optional projects, assignment by stretch record identity,
/// reversible suggestions, dated work and notes, accomplishments,
/// personal/agent/shared totals, local persistence, deleted sessions and
/// relaunch. Synthetic fixtures only; never the live Daybook folder.
enum ProjectHistoryChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A created project is still there after the archive is opened again",
         projectSurvivesRelaunch),
        ("A scoped rename that detaches a stretch keeps both stretches on the project, and Undo keeps them",
         assignmentSurvivesScopedRename),
        ("A deleted session stays listed as missing and is left out of the totals",
         deletedSessionIsMissingFromTotals),
        ("Accepting or dismissing a suggestion can be undone",
         suggestionsAreReversible),
        ("Project totals keep personal focus, agent time and shared time apart",
         totalsSplitLanes),
        ("A thread with counting and non-counting stretches counts only the counting hour, in either order",
         mixedCategoryPersonalFocus),
        ("Dated work, notes and accomplishments survive relaunch on their project only",
         datedEntriesStayOnTheirProject),
        ("Unsaved drafts stay on the project they were typed for",
         draftsStayOnTheirProject),
        ("An unreadable project-history file is not overwritten",
         unreadableFileStaysReadOnly),
        ("A newer project-history version stays read-only and is not moved aside",
         newerVersionStaysReadOnly),
        ("Project history writes stay in their own synthetic folder",
         writesStayInScratchDirectory),
        ("Two stores on two folders never share project history",
         storesKeepSeparateArchives),
        ("Undo after unassigning then deleting the project does not stick, and reassignment undo keeps the earlier assignment",
         undoSurvivesProjectDeletionAndKeepsAssignment),
        ("A note longer than the limit is refused and is not truncated",
         overlongNoteIsRefused),
        ("A refused write is reported and does not pretend to save",
         writeFailureIsReported),
        ("An archived project refuses assignment until it is unarchived",
         archivedProjectRefusesAssignment),
        ("Deleting a project clears undo that named it",
         deletingProjectClearsUndo),
        ("Undo after a detach and relaunch unassigns every resulting stretch",
         undoAfterDetachAndRelaunchClearsEveryStretch),
        ("Reuniting stretches owned by two projects leaves both assignments unchanged",
         reunitedThreadsKeepRecordOwnership),
        ("Duplicate session record identities do not crash Projects and do not rewrite assignments",
         duplicateRecordIDsStayRecoverable),
        ("A mixed-category thread with agent time reports eligible focus apart from human activity",
         mixedCategoryLaneFigures),
        ("Removing a note is undoable and does not reverse an earlier assignment",
         noteRemovalUndoRestoresTheNote),
    ]

    private static func projectSurvivesRelaunch() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let archive = SelfTest.makeArchive(clock)
            guard let first = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            guard let project = first.createProject(named: "Daybook") else {
                problems.append("creating a project should succeed")
                return
            }
            guard let second = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            let names = second.projectHistorySnapshot(selectedProjectID: nil).projects.map(\.name)
            expect(names == ["Daybook"],
                   "a relaunch should still list Daybook, got \(names)", &problems)
            expect(second.projectHistorySnapshot(selectedProjectID: project.id).projects.contains(where: { $0.id == project.id }),
                   "the same project identity should survive relaunch", &problems)
        }
        return problems
    }

    private static func assignmentSurvivesScopedRename() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let thread = UUID()
            let first = SessionRecord(name: "Draft", workType: .deepWork,
                                      start: clock.value, end: clock.value.addingTimeInterval(1_800),
                                      workSeconds: 1_800, threadID: thread, pausedSpans: [])
            let second = SessionRecord(name: "Draft", workType: .deepWork,
                                       start: clock.value.addingTimeInterval(2_400),
                                       end: clock.value.addingTimeInterval(4_200),
                                       workSeconds: 1_800, threadID: thread, pausedSpans: [])
            let archive = SelfTest.makeArchive(clock, records: [first, second])
            guard let store = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            guard let project = store.createProject(named: "Daybook") else {
                problems.append("creating a project should succeed")
                return
            }
            expect(store.assignSession(threadID: thread, to: project.id),
                   "assigning by thread identity should succeed", &problems)
            let row = DaySession(id: first.id, threadID: thread, name: "Draft", workType: .deepWork,
                                 start: first.start, end: first.end, worked: 1_800, stretches: 1,
                                 spans: [DateInterval(start: first.start, end: first.end)],
                                 recordIDs: [first.id], isRunning: false)
            expect(store.renameSession(row, to: "Ship notes"),
                   "the production rename should succeed", &problems)
            let renamed = archive.records.first { $0.id == first.id }
            expect(renamed?.threadID != thread,
                   "a scoped rename should detach the stretch onto a new thread, got \(String(describing: renamed?.threadID))",
                   &problems)
            var snapshot = store.projectHistorySnapshot(selectedProjectID: project.id)
            let assignedIDs = Set(snapshot.assigned.flatMap(\.recordIDs))
            expect(assignedIDs == Set([first.id, second.id]),
                   "both stretches should stay on the project after detach, got \(assignedIDs)", &problems)
            SelfTest.expectClose(snapshot.totals.personalFocus, 3_600,
                                 "detached time should stay in the project totals, got \(snapshot.totals.personalFocus)",
                                 &problems)
            expect(store.undoLastCorrection(), "undoing the rename should succeed", &problems)
            snapshot = store.projectHistorySnapshot(selectedProjectID: project.id)
            expect(Set(snapshot.assigned.flatMap(\.recordIDs)) == Set([first.id, second.id]),
                   "undoing the detach should keep both stretches assigned, got \(snapshot.assigned)", &problems)
        }
        return problems
    }

    private static func deletedSessionIsMissingFromTotals() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let thread = UUID()
            let record = SessionRecord(name: "Gone", workType: .deepWork,
                                       start: clock.value, end: clock.value.addingTimeInterval(3_600),
                                       workSeconds: 3_600, threadID: thread, pausedSpans: [])
            let archive = SelfTest.makeArchive(clock, records: [record])
            guard let store = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            guard let project = store.createProject(named: "Daybook") else {
                problems.append("creating a project should succeed")
                return
            }
            expect(store.assignSession(threadID: thread, to: project.id),
                   "assigning the session should succeed", &problems)
            _ = archive.edit(removing: [record])
            let snapshot = store.projectHistorySnapshot(selectedProjectID: project.id)
            expect(snapshot.assigned.count == 1 && snapshot.assigned[0].missing,
                   "a deleted session should stay listed as missing, got \(snapshot.assigned)", &problems)
            expect(snapshot.totals.sessionCount == 0,
                   "a missing session should not count, got \(snapshot.totals.sessionCount)", &problems)
            expect(snapshot.totals.missingCount == 1,
                   "the missing count should be 1, got \(snapshot.totals.missingCount)", &problems)
            SelfTest.expectClose(snapshot.totals.personalFocus, 0,
                                 "missing work should add no personal focus, got \(snapshot.totals.personalFocus)",
                                 &problems)
        }
        return problems
    }

    private static func suggestionsAreReversible() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let thread = UUID()
            let record = SessionRecord(name: "Daybook", workType: .deepWork,
                                       start: clock.value, end: clock.value.addingTimeInterval(600),
                                       workSeconds: 600, threadID: thread, pausedSpans: [])
            let archive = SelfTest.makeArchive(clock, records: [record])
            guard let store = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            guard let project = store.createProject(named: "Daybook") else {
                problems.append("creating a project should succeed")
                return
            }
            var snapshot = store.projectHistorySnapshot(selectedProjectID: project.id)
            expect(snapshot.suggestions.map(\.threadID) == [thread],
                   "an exact name match should be suggested, got \(snapshot.suggestions)", &problems)
            guard let suggestion = snapshot.suggestions.first else { return }
            expect(store.acceptProjectSuggestion(suggestion),
                   "accepting a suggestion should assign the session", &problems)
            snapshot = store.projectHistorySnapshot(selectedProjectID: project.id)
            expect(snapshot.assigned.map(\.threadID) == [thread],
                   "the accepted session should be assigned, got \(snapshot.assigned.map(\.threadID))", &problems)
            expect(store.undoProjectHistory(), "undo after accept should succeed", &problems)
            snapshot = store.projectHistorySnapshot(selectedProjectID: project.id)
            expect(snapshot.assigned.isEmpty,
                   "undo should unassign the accepted session, got \(snapshot.assigned)", &problems)
            expect(snapshot.suggestions.map(\.threadID) == [thread],
                   "undo should offer the suggestion again, got \(snapshot.suggestions)", &problems)
            guard let again = snapshot.suggestions.first else { return }
            expect(store.dismissProjectSuggestion(again), "dismiss should succeed", &problems)
            snapshot = store.projectHistorySnapshot(selectedProjectID: project.id)
            expect(snapshot.suggestions.isEmpty,
                   "a dismissed suggestion should stay hidden, got \(snapshot.suggestions)", &problems)
            expect(store.undoProjectHistory(), "undo after dismiss should succeed", &problems)
            snapshot = store.projectHistorySnapshot(selectedProjectID: project.id)
            expect(snapshot.suggestions.map(\.threadID) == [thread],
                   "undo should restore the dismissed suggestion, got \(snapshot.suggestions)", &problems)
        }
        return problems
    }

    private static func totalsSplitLanes() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let start = clock.value
            let thread = UUID()
            let agent = AgentSpan(start: start.addingTimeInterval(600),
                                  end: start.addingTimeInterval(1_800),
                                  since: start.addingTimeInterval(600),
                                  app: "com.example.agent")
            let shared = AgentSpan(start: start.addingTimeInterval(1_800),
                                   end: start.addingTimeInterval(2_400),
                                   since: start.addingTimeInterval(1_800),
                                   app: "com.example.agent",
                                   alongside: true)
            let record = SessionRecord(name: "Lane", workType: .deepWork,
                                       start: start, end: start.addingTimeInterval(3_600),
                                       workSeconds: 3_600, threadID: thread, pausedSpans: [],
                                       agentSpans: [agent, shared])
            let archive = SelfTest.makeArchive(clock, records: [record])
            guard let store = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            guard let project = store.createProject(named: "Lane") else {
                problems.append("creating a project should succeed")
                return
            }
            expect(store.assignSession(threadID: thread, to: project.id),
                   "assigning the lane session should succeed", &problems)
            let totals = store.projectHistorySnapshot(selectedProjectID: project.id).totals
            SelfTest.expectClose(totals.personalFocus, 2_400,
                                 "personal focus should be 40m, got \(totals.personalFocus)", &problems)
            SelfTest.expectClose(totals.agent, 1_800,
                                 "agent time should be 30m, got \(totals.agent)", &problems)
            SelfTest.expectClose(totals.shared, 600,
                                 "shared time should be 10m, got \(totals.shared)", &problems)
        }
        return problems
    }

    private static func mixedCategoryPersonalFocus() -> [String] {
        var problems: [String] = []
        NonCountingFixture.withNotCounted {
            for (order, types) in [("Deep work then Reading", [WorkType.deepWork, NonCountingFixture.reading]),
                                   ("Reading then Deep work", [NonCountingFixture.reading, WorkType.deepWork])] {
                let thread = UUID()
                let stretches = zip([0, 2], types).map { hour, type in
                    SessionRecord(name: "Thesis", workType: type,
                                  start: SelfTest.base.addingTimeInterval(TimeInterval(hour) * 3_600),
                                  end: SelfTest.base.addingTimeInterval(TimeInterval(hour + 1) * 3_600),
                                  workSeconds: 3_600, threadID: thread, pausedSpans: [])
                }
                guard let fact = ProjectHistoryAccounting.fact(threadID: thread, records: stretches) else {
                    problems.append("\(order): the mixed thread should produce a fact")
                    continue
                }
                SelfTest.expectClose(fact.personalFocus, 3_600,
                                     "\(order): personal focus should be the counting hour, got \(fact.personalFocus)",
                                     &problems)
                SelfTest.expectClose(fact.worked, 7_200,
                                     "\(order): worked time should still include both hours, got \(fact.worked)",
                                     &problems)
            }
        }
        return problems
    }

    private static func datedEntriesStayOnTheirProject() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let archive = SelfTest.makeArchive(clock)
            guard let store = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            guard let first = store.createProject(named: "Alpha"),
                  let second = store.createProject(named: "Beta") else {
                problems.append("creating two projects should succeed")
                return
            }
            expect(store.addProjectWork(projectID: first.id, date: clock.value, title: "Wrote parser", detail: "ISO dates"),
                   "adding work should succeed", &problems)
            expect(store.addProjectNote(projectID: first.id, date: clock.value, text: "Keep the identity stable"),
                   "adding a note should succeed", &problems)
            expect(store.addProjectAccomplishment(projectID: first.id, date: clock.value, title: "Checks landed"),
                   "adding an accomplishment should succeed", &problems)
            guard let relaunched = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            let alpha = relaunched.projectHistorySnapshot(selectedProjectID: first.id)
            let beta = relaunched.projectHistorySnapshot(selectedProjectID: second.id)
            expect(alpha.work.map(\.title) == ["Wrote parser"],
                   "Alpha should keep its work after relaunch, got \(alpha.work.map(\.title))", &problems)
            expect(alpha.notes.map(\.text) == ["Keep the identity stable"],
                   "Alpha should keep its note after relaunch, got \(alpha.notes.map(\.text))", &problems)
            expect(alpha.accomplishments.map(\.title) == ["Checks landed"],
                   "Alpha should keep its accomplishment after relaunch, got \(alpha.accomplishments.map(\.title))",
                   &problems)
            expect(beta.work.isEmpty && beta.notes.isEmpty && beta.accomplishments.isEmpty,
                   "Beta should not see Alpha's entries, got work \(beta.work) notes \(beta.notes)", &problems)
        }
        return problems
    }

    private static func draftsStayOnTheirProject() -> [String] {
        var problems: [String] = []
        let alpha = UUID()
        let beta = UUID()
        var bag = ProjectHistoryDraftBag()
        bag.select(alpha, seed: ProjectHistoryDraft())
        bag.update(alpha) {
            $0.note = "Alpha private note"
            $0.workTitle = "Alpha work"
            $0.accomplishment = "Alpha done"
        }
        bag.select(beta, seed: ProjectHistoryDraft())
        expect(bag.draft(for: beta).note.isEmpty,
               "Beta should not inherit Alpha's note draft, got \(bag.draft(for: beta).note)", &problems)
        expect(bag.draft(for: alpha).note == "Alpha private note",
               "Alpha should keep its note draft, got \(bag.draft(for: alpha).note)", &problems)
        expect(bag.draft(for: beta).workTitle.isEmpty && bag.draft(for: beta).accomplishment.isEmpty,
               "Beta should not inherit Alpha's work or accomplishment drafts", &problems)
        bag.remove(alpha)
        bag.select(beta, seed: ProjectHistoryDraft())
        expect(bag.draft(for: beta).note.isEmpty,
               "deleting Alpha should not move its draft onto Beta", &problems)
        return problems
    }

    private static func unreadableFileStaysReadOnly() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let directory = SelfTest.scratchDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(ProjectHistoryArchive.fileName)
        let garbage = Data("not-json".utf8)
        try? garbage.write(to: file)
        let archive = ProjectHistoryArchive(directory: directory, now: { clock.value })
        if archive.isReadOnly {
            expect(archive.createProject(name: "Should fail") == nil,
                   "a file that could not be moved must refuse writes", &problems)
            let leftover = (try? Data(contentsOf: file)) ?? Data()
            expect(leftover == garbage,
                   "a read-only archive must keep the original bytes", &problems)
        } else {
            let aside = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            expect(aside.contains(where: { $0.lastPathComponent.hasPrefix("project-history-corrupt-") }),
                   "corrupt JSON should be set aside, got \(aside.map(\.lastPathComponent))", &problems)
        }

        let blocked = SelfTest.scratchDirectory()
        try? FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        let blockedFile = blocked.appendingPathComponent(ProjectHistoryArchive.fileName)
        try? FileManager.default.createDirectory(at: blockedFile, withIntermediateDirectories: true)
        let blockedArchive = ProjectHistoryArchive(directory: blocked, now: { clock.value })
        expect(blockedArchive.isReadOnly,
               "a project-history path that cannot be read as a file should stay read-only", &problems)
        expect(blockedArchive.createProject(name: "Blocked") == nil,
               "a read I/O failure must refuse writes", &problems)
        return problems
    }

    private static func newerVersionStaysReadOnly() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let directory = SelfTest.scratchDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(ProjectHistoryArchive.fileName)
        let future = Data(#"{"version":\#(ProjectHistoryArchive.version + 1),"projects":"changed"}"#.utf8)
        try? future.write(to: file)
        let archive = ProjectHistoryArchive(directory: directory, now: { clock.value })
        expect(archive.isReadOnly,
               "a newer version should stay read-only", &problems)
        expect(archive.createProject(name: "Nope") == nil,
               "a newer version must refuse writes", &problems)
        let leftover = (try? Data(contentsOf: file)) ?? Data()
        expect(leftover == future,
               "a newer version must keep its file in place", &problems)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        expect(!names.contains(where: { $0.hasPrefix("project-history-corrupt-") }),
               "a newer version must not be set aside as corrupt, got \(names)", &problems)
        return problems
    }

    private static func writesStayInScratchDirectory() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let first = SelfTest.makeArchive(clock)
            let second = SelfTest.makeArchive(clock)
            guard let store = makeStore(clock, archive: first) else {
                problems.append("memory defaults could not be created")
                return
            }
            _ = store.createProject(named: "Scratch")
            let written = first.dataDirectoryURL.appendingPathComponent(ProjectHistoryArchive.fileName)
            let other = second.dataDirectoryURL.appendingPathComponent(ProjectHistoryArchive.fileName)
            expect(FileManager.default.fileExists(atPath: written.path),
                   "project history should write beside the scratch sessions file", &problems)
            expect(written.path.contains("fc-selftest-"),
                   "the write should stay in a scratch folder, got \(written.path)", &problems)
            expect(written.path != other.path,
                   "two synthetic folders should not share a path", &problems)
            expect(!FileManager.default.fileExists(atPath: other.path),
                   "the other synthetic folder should stay empty", &problems)
        }
        return problems
    }

    private static func storesKeepSeparateArchives() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let firstArchive = SelfTest.makeArchive(clock)
            let secondArchive = SelfTest.makeArchive(clock)
            guard let first = makeStore(clock, archive: firstArchive),
                  let second = makeStore(clock, archive: secondArchive) else {
                problems.append("memory defaults could not be created")
                return
            }
            _ = first.createProject(named: "One")
            expect(first.projectHistorySnapshot(selectedProjectID: nil).projects.map(\.name) == ["One"],
                   "the first store should see its project", &problems)
            expect(second.projectHistorySnapshot(selectedProjectID: nil).projects.isEmpty,
                   "the second store should not see the first store's project", &problems)
        }
        return problems
    }

    private static func undoSurvivesProjectDeletionAndKeepsAssignment() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let thread = UUID()
            let record = SessionRecord(name: "Keep", workType: .deepWork,
                                       start: clock.value, end: clock.value.addingTimeInterval(600),
                                       workSeconds: 600, threadID: thread, pausedSpans: [])
            let archive = SelfTest.makeArchive(clock, records: [record])
            guard let store = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            guard let first = store.createProject(named: "Alpha"),
                  let second = store.createProject(named: "Beta") else {
                problems.append("creating two projects should succeed")
                return
            }
            expect(store.assignSession(threadID: thread, to: first.id),
                   "assigning to Alpha should succeed", &problems)
            let original = store.projectHistoryArchive.assignment(threadID: thread)
            expect(store.assignSession(threadID: thread, to: second.id),
                   "reassigning to Beta should succeed", &problems)
            expect(store.undoProjectHistory(), "undo of reassignment should succeed", &problems)
            let restored = store.projectHistoryArchive.assignment(threadID: thread)
            expect(restored?.projectID == first.id,
                   "undo should restore Alpha, got \(String(describing: restored?.projectID))", &problems)
            expect(restored?.recordIDs == original?.recordIDs,
                   "undo should keep the original record IDs, got \(String(describing: restored?.recordIDs))", &problems)
            expect(restored?.assignedAt == original?.assignedAt,
                   "undo should keep the original assignment time", &problems)

            expect(store.unassignSession(threadID: thread), "unassign should succeed", &problems)
            expect(store.deleteProject(id: first.id), "deleting Alpha should succeed", &problems)
            expect(!store.projectHistorySnapshot(selectedProjectID: second.id).canUndo,
                   "deleting the project named by Undo should clear that Undo", &problems)
            expect(!store.undoProjectHistory(),
                   "Undo should not keep failing after the project is gone", &problems)
        }
        return problems
    }

    private static func overlongNoteIsRefused() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let archive = SelfTest.makeArchive(clock)
            guard let store = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            guard let project = store.createProject(named: "Notes") else {
                problems.append("creating a project should succeed")
                return
            }
            let tooLong = String(repeating: "a", count: ProjectHistoryLimits.body + 1)
            expect(!store.addProjectNote(projectID: project.id, date: clock.value, text: tooLong),
                   "a 4001-character note should be refused", &problems)
            expect(store.projectHistorySnapshot(selectedProjectID: project.id).notes.isEmpty,
                   "a refused note should not be stored truncated", &problems)
            expect(store.projectHistorySnapshot(selectedProjectID: project.id).saveFailure != nil,
                   "a refused note should report why", &problems)
        }
        return problems
    }

    private static func writeFailureIsReported() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let directory = SelfTest.scratchDirectory()
        let archive = ProjectHistoryArchive(directory: directory, now: { clock.value },
                                            writeOverride: { _ in "disk refused the write" })
        expect(archive.createProject(name: "Nope") == nil,
               "a refused write should not create a project", &problems)
        expect(archive.lastWriteError == "disk refused the write",
               "the write error should be kept, got \(String(describing: archive.lastWriteError))", &problems)
        expect(archive.projects.isEmpty, "memory should stay empty after a refused write", &problems)
        return problems
    }

    private static func archivedProjectRefusesAssignment() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let thread = UUID()
            let record = SessionRecord(name: "Wait", workType: .deepWork,
                                       start: clock.value, end: clock.value.addingTimeInterval(600),
                                       workSeconds: 600, threadID: thread, pausedSpans: [])
            let archive = SelfTest.makeArchive(clock, records: [record])
            guard let store = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            guard let project = store.createProject(named: "Later") else {
                problems.append("creating a project should succeed")
                return
            }
            expect(store.setProjectArchived(id: project.id, archived: true),
                   "archiving should succeed", &problems)
            expect(!store.assignSession(threadID: thread, to: project.id),
                   "an archived project should refuse assignment", &problems)
            expect(store.projectHistorySnapshot(selectedProjectID: project.id).selectedProjectArchived,
                   "the snapshot should say the selected project is archived", &problems)
            expect(store.setProjectArchived(id: project.id, archived: false),
                   "unarchiving should succeed", &problems)
            expect(store.assignSession(threadID: thread, to: project.id),
                   "assignment should succeed after unarchive", &problems)
        }
        return problems
    }

    private static func deletingProjectClearsUndo() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let thread = UUID()
            let record = SessionRecord(name: "Daybook", workType: .deepWork,
                                       start: clock.value, end: clock.value.addingTimeInterval(600),
                                       workSeconds: 600, threadID: thread, pausedSpans: [])
            let archive = SelfTest.makeArchive(clock, records: [record])
            guard let store = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            guard let project = store.createProject(named: "Daybook") else {
                problems.append("creating a project should succeed")
                return
            }
            let snapshot = store.projectHistorySnapshot(selectedProjectID: project.id)
            guard let suggestion = snapshot.suggestions.first else {
                problems.append("the matching session should be suggested")
                return
            }
            expect(store.acceptProjectSuggestion(suggestion), "accept should succeed", &problems)
            expect(store.deleteProject(id: project.id), "delete should succeed", &problems)
            expect(!store.projectHistorySnapshot(selectedProjectID: nil).canUndo,
                   "deleting the project should clear Undo that named it", &problems)
        }
        return problems
    }

    private static func undoAfterDetachAndRelaunchClearsEveryStretch() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let thread = UUID()
            let first = SessionRecord(name: "Draft", workType: .deepWork,
                                      start: clock.value, end: clock.value.addingTimeInterval(1_800),
                                      workSeconds: 1_800, threadID: thread, pausedSpans: [])
            let second = SessionRecord(name: "Draft", workType: .deepWork,
                                       start: clock.value.addingTimeInterval(2_400),
                                       end: clock.value.addingTimeInterval(4_200),
                                       workSeconds: 1_800, threadID: thread, pausedSpans: [])
            let archive = SelfTest.makeArchive(clock, records: [first, second])
            guard let store = makeStore(clock, archive: archive),
                  let project = store.createProject(named: "Daybook") else {
                problems.append("fixture setup failed")
                return
            }
            expect(store.assignSession(threadID: thread, to: project.id),
                   "assigning the two-stretch thread should succeed", &problems)
            let row = DaySession(id: first.id, threadID: thread, name: "Draft", workType: .deepWork,
                                 start: first.start, end: first.end, worked: 1_800, stretches: 1,
                                 spans: [DateInterval(start: first.start, end: first.end)],
                                 recordIDs: [first.id], isRunning: false)
            expect(store.renameSession(row, to: "Ship notes"), "scoped rename should succeed", &problems)
            _ = store.projectHistorySnapshot(selectedProjectID: project.id)
            guard let relaunched = makeStore(clock, archive: archive) else {
                problems.append("relaunch fixture failed")
                return
            }
            expect(relaunched.undoProjectHistory(), "undo after relaunch should succeed", &problems)
            let snapshot = relaunched.projectHistorySnapshot(selectedProjectID: project.id)
            expect(snapshot.assigned.isEmpty,
                   "undo should unassign every stretch, including the detached one, got \(snapshot.assigned)",
                   &problems)
            expect(Set(snapshot.unassigned.flatMap(\.recordIDs)) == Set([first.id, second.id]),
                   "both stretches should be unassigned, got \(snapshot.unassigned.flatMap(\.recordIDs))",
                   &problems)
        }
        return problems
    }

    private static func reunitedThreadsKeepRecordOwnership() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let thread = UUID()
            let first = SessionRecord(name: "Draft", workType: .deepWork,
                                      start: clock.value, end: clock.value.addingTimeInterval(1_800),
                                      workSeconds: 1_800, threadID: thread, pausedSpans: [])
            let second = SessionRecord(name: "Draft", workType: .deepWork,
                                       start: clock.value.addingTimeInterval(2_400),
                                       end: clock.value.addingTimeInterval(4_200),
                                       workSeconds: 1_800, threadID: thread, pausedSpans: [])
            let archive = SelfTest.makeArchive(clock, records: [first, second])
            guard let store = makeStore(clock, archive: archive),
                  let alpha = store.createProject(named: "Alpha"),
                  let beta = store.createProject(named: "Beta") else {
                problems.append("fixture setup failed")
                return
            }
            expect(store.assignSession(threadID: thread, to: alpha.id),
                   "assigning the original thread to Alpha should succeed", &problems)
            let row = DaySession(id: first.id, threadID: thread, name: "Draft", workType: .deepWork,
                                 start: first.start, end: first.end, worked: 1_800, stretches: 1,
                                 spans: [DateInterval(start: first.start, end: first.end)],
                                 recordIDs: [first.id], isRunning: false)
            expect(store.renameSession(row, to: "Ship notes"), "scoped rename should succeed", &problems)
            _ = store.projectHistorySnapshot(selectedProjectID: alpha.id)
            guard let detached = archive.records.first(where: { $0.id == first.id })?.threadID else {
                problems.append("the renamed stretch should still exist")
                return
            }
            expect(store.assignSession(threadID: detached, to: beta.id),
                   "assigning the detached stretch to Beta should succeed", &problems)
            expect(store.undoLastCorrection(), "undoing the rename should reunite the thread", &problems)
            let before = store.projectHistoryArchive.document.assignments
            let snapshot = store.projectHistorySnapshot(selectedProjectID: alpha.id)
            expect(snapshot.integrityFailure != nil,
                   "a reunited mixed-ownership thread should report a conflict", &problems)
            expect(store.projectHistoryArchive.document.assignments == before
                   || store.projectHistoryArchive.document.assignments.contains(where: { $0.projectID == alpha.id })
                   && store.projectHistoryArchive.document.assignments.contains(where: { $0.projectID == beta.id }),
                   "both project assignments should survive the conflict, got \(store.projectHistoryArchive.document.assignments)",
                   &problems)
            expect(store.projectHistoryArchive.document.assignments.contains(where: { $0.projectID == beta.id }),
                   "Beta should keep its assignment, got \(store.projectHistoryArchive.document.assignments)",
                   &problems)
        }
        return problems
    }

    private static func duplicateRecordIDsStayRecoverable() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let shared = UUID()
            let first = SessionRecord(id: shared, name: "One", workType: .deepWork,
                                      start: clock.value, end: clock.value.addingTimeInterval(600),
                                      workSeconds: 600, threadID: UUID(), pausedSpans: [])
            let second = SessionRecord(id: shared, name: "Two", workType: .deepWork,
                                       start: clock.value.addingTimeInterval(900),
                                       end: clock.value.addingTimeInterval(1_500),
                                       workSeconds: 600, threadID: UUID(), pausedSpans: [])
            let archive = SelfTest.makeArchive(clock, records: [first, second])
            guard let store = makeStore(clock, archive: archive) else {
                problems.append("memory defaults could not be created")
                return
            }
            let snapshot = store.projectHistorySnapshot(selectedProjectID: nil)
            expect(snapshot.integrityFailure != nil,
                   "duplicate record identities should be reported, got \(String(describing: snapshot.integrityFailure))",
                   &problems)
            expect(store.projectHistoryArchive.document.assignments.isEmpty,
                   "duplicate identities must not invent assignments", &problems)
        }
        return problems
    }

    private static func mixedCategoryLaneFigures() -> [String] {
        var problems: [String] = []
        NonCountingFixture.withNotCounted {
            let thread = UUID()
            let start = SelfTest.base
            let readingStart = start.addingTimeInterval(7_200)
            let agent = AgentSpan(start: readingStart.addingTimeInterval(1_800),
                                  end: readingStart.addingTimeInterval(3_600),
                                  since: readingStart.addingTimeInterval(1_800),
                                  app: "com.example.agent")
            let counting = SessionRecord(name: "Thesis", workType: .deepWork,
                                         start: start, end: start.addingTimeInterval(3_600),
                                         workSeconds: 3_600, threadID: thread, pausedSpans: [])
            let reading = SessionRecord(name: "Thesis", workType: NonCountingFixture.reading,
                                        start: readingStart, end: readingStart.addingTimeInterval(3_600),
                                        workSeconds: 3_600, threadID: thread, pausedSpans: [],
                                        agentSpans: [agent])
            guard let fact = ProjectHistoryAccounting.fact(threadID: thread, records: [counting, reading]) else {
                problems.append("the mixed thread should produce a fact")
                return
            }
            SelfTest.expectClose(fact.personalFocus, 3_600,
                                 "eligible focus should stay the counting hour, got \(fact.personalFocus)",
                                 &problems)
            let human = max(0, fact.worked - fact.agent + fact.together)
            SelfTest.expectClose(human, 5_400,
                                 "human activity should be 1h 30m, got \(human)", &problems)
            SelfTest.expectClose(fact.agent, 1_800,
                                 "agent time should be 30m, got \(fact.agent)", &problems)
        }
        return problems
    }

    private static func noteRemovalUndoRestoresTheNote() -> [String] {
        var problems: [String] = []
        MainActor.assumeIsolated {
            let clock = TestClock(SelfTest.base)
            let thread = UUID()
            let record = SessionRecord(name: "Keep", workType: .deepWork,
                                       start: clock.value, end: clock.value.addingTimeInterval(600),
                                       workSeconds: 600, threadID: thread, pausedSpans: [])
            let archive = SelfTest.makeArchive(clock, records: [record])
            guard let store = makeStore(clock, archive: archive),
                  let project = store.createProject(named: "Notes") else {
                problems.append("fixture setup failed")
                return
            }
            expect(store.assignSession(threadID: thread, to: project.id),
                   "assigning should succeed", &problems)
            expect(store.addProjectNote(projectID: project.id, date: clock.value, text: "Keep me"),
                   "adding a note should succeed", &problems)
            guard let noteID = store.projectHistorySnapshot(selectedProjectID: project.id).notes.first?.id else {
                problems.append("the note should be stored")
                return
            }
            expect(store.deleteProjectNote(id: noteID), "removing the note should succeed", &problems)
            let pending = store.projectHistorySnapshot(selectedProjectID: project.id)
            expect(pending.undoTitle == "Undo note removal",
                   "Undo should name the note removal, got \(String(describing: pending.undoTitle))", &problems)
            expect(store.undoProjectHistory(), "undo should restore the note", &problems)
            let restored = store.projectHistorySnapshot(selectedProjectID: project.id)
            expect(restored.notes.map(\.text) == ["Keep me"],
                   "the note should come back, got \(restored.notes.map(\.text))", &problems)
            expect(restored.assigned.flatMap(\.recordIDs) == [record.id],
                   "undoing the note removal should leave the assignment, got \(restored.assigned)", &problems)
        }
        return problems
    }

    private static func makeStore(_ clock: TestClock, archive: SessionArchive) -> SessionStore? {
        let name = "fc-selftest-project-history-\(UUID().uuidString)"
        guard let defaults = MemoryDefaults.suite(named: name) else { return nil }
        let persistence = PersistenceStore(defaults: defaults)
        persistence.removeAll()
        let engine = SessionEngine(store: persistence,
                                   archive: archive,
                                   ownBundleID: FocusConstants.bundleIdentifier,
                                   schedulesDwell: false,
                                   now: { clock.value })
        return SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
    }
}
