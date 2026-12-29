import Foundation

/// Read models for the Projects page.
struct ProjectHistorySnapshot: Equatable {
    var projects: [ProjectHistoryProject]
    var selectedProjectID: UUID?
    var assigned: [ProjectHistorySessionFact]
    var unassigned: [ProjectHistorySessionFact]
    var suggestions: [ProjectHistorySuggestion]
    var work: [ProjectHistoryWorkItem]
    var notes: [ProjectHistoryNote]
    var accomplishments: [ProjectHistoryAccomplishment]
    var totals: ProjectHistoryTotals
    var loadFailure: String?
    var saveFailure: String?
    var integrityFailure: String?
    var undoTitle: String?
    var canUndo: Bool
    var isReadOnly: Bool
    var selectedProjectArchived: Bool
    var cards: [UUID: ProjectHistoryCard] = [:]
    var offers: [ProjectHistoryOffer] = []
    var addedSuggestedProject: UUID?
    var undoSteps: [ProjectHistoryUndo] = []
    var weekStart: Date? = nil
}

extension SessionStore {
    func projectHistorySnapshot(selectedProjectID: UUID?) -> ProjectHistorySnapshot {
        let archive = projectHistoryArchive
        let records = engine.archive.records
        _ = archive.reconcile(records: records)
        let cached = archive.cachedFacts(records: records,
                                         sessionRevision: engine.archive.revision,
                                         catalogue: WorkTypeCatalog.shared.generation)
        let facts = cached.facts
        let recordsByID = ProjectHistoryAccounting.recordsByID(records) ?? [:]
        let grouped = ProjectHistoryAccounting.grouped(records)

        var assignedThreads: Set<UUID> = []
        var ownedByProject: [UUID: [UUID]] = [:]
        var claimed = Set(archive.document.assignments.flatMap(\.recordIDs))
        for assignment in archive.document.assignments {
            let owned = ProjectHistoryAccounting.ownedRecordIDs(
                for: assignment, recordsByID: recordsByID, grouped: grouped, claimed: claimed)
            claimed.formUnion(owned)
            ownedByProject[assignment.projectID, default: []].append(contentsOf: owned)
            assignedThreads.formUnion(ProjectHistoryAccounting.threads(of: owned, recordsByID: recordsByID))
            if owned.isEmpty { assignedThreads.insert(assignment.threadID) }
        }

        var assigned: [ProjectHistorySessionFact] = []
        if let selectedProjectID {
            let owned = ownedByProject[selectedProjectID] ?? []
            assigned = ProjectHistoryAccounting.facts(owning: owned, records: records)
            for assignment in archive.assignments(for: selectedProjectID) {
                let live = assignment.recordIDs.filter { recordsByID[$0] != nil }
                if live.isEmpty {
                    assigned.append(ProjectHistoryAccounting.missingFact(
                        threadID: assignment.threadID, recordIDs: assignment.recordIDs))
                }
            }
            assigned.sort {
                if $0.missing != $1.missing { return !$0.missing && $1.missing }
                return $0.end == $1.end ? $0.threadID.uuidString < $1.threadID.uuidString : $0.end > $1.end
            }
        }

        let unassigned = facts.filter { !assignedThreads.contains($0.threadID) }
        let suggestions = ProjectHistoryAccounting.suggestions(
            projects: archive.projects,
            facts: facts,
            assignedThreads: assignedThreads,
            dismissed: archive.dismissed,
            foldedNames: cached.folded
        ).filter { selectedProjectID == nil || $0.projectID == selectedProjectID }

        let projects = archive.projects
        let moment = now()
        let calendar = periodCalendar
        let cards = Dictionary(projects.lazy
            .filter { selectedProjectID == nil || $0.id == selectedProjectID }
            .map { project in
                let records = (ownedByProject[project.id] ?? []).compactMap { recordsByID[$0] }
                return (project.id, ProjectHistoryCard(records: records, now: moment, calendar: calendar))
            }, uniquingKeysWith: { first, _ in first })
        return ProjectHistorySnapshot(
            projects: archive.projects,
            selectedProjectID: selectedProjectID,
            assigned: assigned,
            unassigned: unassigned,
            suggestions: suggestions,
            work: selectedProjectID.map { archive.work(for: $0) } ?? [],
            notes: selectedProjectID.map { archive.notes(for: $0) } ?? [],
            accomplishments: selectedProjectID.map { archive.accomplishments(for: $0) } ?? [],
            totals: ProjectHistoryAccounting.totals(for: assigned),
            loadFailure: archive.loadFailure,
            saveFailure: archive.lastWriteError,
            integrityFailure: archive.integrityFailure,
            undoTitle: archive.undoTitle,
            canUndo: archive.undoTitle != nil,
            isReadOnly: archive.isReadOnly,
            selectedProjectArchived: selectedProjectID.flatMap { archive.project(id: $0)?.archived } ?? false,
            cards: cards,
            offers: selectedProjectID == nil ? projectOffers(unassigned: unassigned, projects: projects) : [],
            addedSuggestedProject: archive.document.addedSuggestedProject,
            undoSteps: archive.undoSteps,
            weekStart: ProjectHistoryCard.weekStart(at: moment, calendar: calendar)
        )
    }

    private func projectOffers(unassigned: [ProjectHistorySessionFact],
                               projects: [ProjectHistoryProject]) -> [ProjectHistoryOffer] {
        let intervals = AgentHistory.bounds(scope: .quarter, now: now(), calendar: periodCalendar)
            .map { agentActivity?.archive.intervals(in: $0) ?? [] } ?? []
        return ProjectHistoryOffer.suggestions(sessions: unassigned,
                                               toolNames: ProjectHistoryOffer.toolNames(in: intervals),
                                               projects: projects)
    }

    func addSuggestedProject(_ suggestion: ProjectHistoryOffer) -> Bool {
        let latest = projectHistorySnapshot(selectedProjectID: nil)
        guard let offer = latest.offers.first(where: { $0.id == suggestion.id }),
              !latest.isReadOnly, latest.integrityFailure == nil else { return false }
        let sessions = latest.unassigned.filter { ProjectHistoryText.folded($0.name) == offer.id }
        let saved = projectHistoryArchive.addSuggestedProject(name: offer.name, sessions: sessions)
        objectWillChange.send()
        return saved
    }

    var projectHistoryRevisions: [Int] {
        [engine.archive.revision, metadataArchive.revision, projectHistoryArchive.revision,
         agentActivity?.archive.revision ?? -1]
    }

    var projectHistoryWeekStart: Date { ProjectHistoryCard.weekStart(at: now(), calendar: periodCalendar) }

    @discardableResult
    func createProject(named name: String) -> ProjectHistoryProject? {
        let created = projectHistoryArchive.createProject(name: name)
        objectWillChange.send()
        return created
    }

    @discardableResult
    func renameProject(id: UUID, to name: String) -> Bool {
        let ok = projectHistoryArchive.renameProject(id: id, name: name)
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func setProjectArchived(id: UUID, archived: Bool) -> Bool {
        let ok = projectHistoryArchive.setProjectArchived(id: id, archived: archived)
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func deleteProject(id: UUID) -> Bool {
        let ok = projectHistoryArchive.deleteProject(id: id)
        objectWillChange.send()
        return ok
    }

    /// Binds a recorded session by its stretch record IDs, which survive a
    /// scoped rename that moves the stretch onto a new thread.
    @discardableResult
    func assignSession(threadID: UUID, to projectID: UUID) -> Bool {
        _ = projectHistoryArchive.reconcile(records: engine.archive.records)
        guard projectHistoryArchive.integrityFailure == nil,
              let fact = ProjectHistoryAccounting.fact(threadID: threadID, records: engine.archive.records) else {
            objectWillChange.send()
            return false
        }
        let previous = projectHistoryArchive.assignment(threadID: threadID)
            ?? projectHistoryArchive.assignment(containing: fact.recordIDs)
        let ok = projectHistoryArchive.assign(
            threadID: threadID, to: projectID, recordIDs: fact.recordIDs,
            undo: .assigned(threadID: threadID, recordIDs: fact.recordIDs, previous: previous))
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func unassignSession(threadID: UUID, in projectID: UUID? = nil, expecting expectedIDs: [UUID]? = nil) -> Bool {
        guard projectHistoryArchive.reconcile(records: engine.archive.records) else {
            objectWillChange.send()
            return false
        }
        if let projectID {
            guard let assignment = projectHistoryArchive.assignment(threadID: threadID),
                  assignment.projectID == projectID,
                  expectedIDs.map({ Set($0).isSubset(of: Set(assignment.recordIDs)) }) ?? true else { return false }
        }
        let recordIDs = ProjectHistoryAccounting.fact(threadID: threadID, records: engine.archive.records)?.recordIDs ?? []
        let ok = projectHistoryArchive.unassign(threadID: threadID, recordIDs: recordIDs)
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func acceptProjectSuggestion(_ suggestion: ProjectHistorySuggestion) -> Bool {
        _ = projectHistoryArchive.reconcile(records: engine.archive.records)
        guard projectHistoryArchive.integrityFailure == nil,
              let fact = ProjectHistoryAccounting.fact(threadID: suggestion.threadID,
                                                       records: engine.archive.records) else {
            objectWillChange.send()
            return false
        }
        let previous = projectHistoryArchive.assignment(threadID: suggestion.threadID)
            ?? projectHistoryArchive.assignment(containing: fact.recordIDs)
        let ok = projectHistoryArchive.assign(
            threadID: suggestion.threadID, to: suggestion.projectID, recordIDs: fact.recordIDs,
            undo: .acceptedSuggestion(projectID: suggestion.projectID,
                                      threadID: suggestion.threadID,
                                      recordIDs: fact.recordIDs,
                                      previous: previous))
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func dismissProjectSuggestion(_ suggestion: ProjectHistorySuggestion) -> Bool {
        let ok = projectHistoryArchive.dismissSuggestion(projectID: suggestion.projectID,
                                                         threadID: suggestion.threadID)
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func acceptProjectSuggestions(_ suggestions: [ProjectHistorySuggestion]) -> Bool {
        _ = projectHistoryArchive.reconcile(records: engine.archive.records)
        let sessions = suggestions.compactMap { suggestion in
            ProjectHistoryAccounting.fact(threadID: suggestion.threadID, records: engine.archive.records)
                .map { (threadID: suggestion.threadID, recordIDs: $0.recordIDs) }
        }
        guard projectHistoryArchive.integrityFailure == nil,
              let projectID = suggestions.first?.projectID, !sessions.isEmpty else {
            objectWillChange.send()
            return false
        }
        let ok = projectHistoryArchive.assignAll(sessions, to: projectID)
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func dismissProjectSuggestions(_ suggestions: [ProjectHistorySuggestion]) -> Bool {
        guard let projectID = suggestions.first?.projectID else { return false }
        let ok = projectHistoryArchive.dismissAll(projectID: projectID, threadIDs: suggestions.map(\.threadID))
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func updateProjectWork(_ edit: ProjectHistoryEdit) -> Bool {
        let ok = projectHistoryArchive.updateWork(id: edit.id, date: edit.changedDate,
                                                  title: edit.changedTitle, detail: edit.changedDetail)
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func updateProjectNote(_ edit: ProjectHistoryEdit) -> Bool {
        let ok = projectHistoryArchive.updateNote(id: edit.id, date: edit.changedDate, text: edit.changedTitle)
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func updateProjectAccomplishment(_ edit: ProjectHistoryEdit) -> Bool {
        let ok = projectHistoryArchive.updateAccomplishment(id: edit.id, date: edit.changedDate,
                                                            title: edit.changedTitle)
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func undoProjectHistory() -> Bool {
        if let undone = projectHistoryArchive.undoSuggestedProject() {
            objectWillChange.send()
            return undone
        }
        guard let undo = projectHistoryArchive.document.lastUndo else { return false }
        let ok = projectHistoryArchive.applyUndo(undo)
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func addProjectWork(projectID: UUID, date: Date, title: String, detail: String) -> Bool {
        let ok = projectHistoryArchive.addWork(projectID: projectID, date: date, title: title, detail: detail) != nil
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func deleteProjectWork(id: UUID) -> Bool {
        let ok = projectHistoryArchive.deleteWork(id: id)
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func addProjectNote(projectID: UUID, date: Date, text: String) -> Bool {
        let ok = projectHistoryArchive.addNote(projectID: projectID, date: date, text: text) != nil
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func deleteProjectNote(id: UUID) -> Bool {
        let ok = projectHistoryArchive.deleteNote(id: id)
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func addProjectAccomplishment(projectID: UUID, date: Date, title: String) -> Bool {
        let ok = projectHistoryArchive.addAccomplishment(projectID: projectID, date: date, title: title) != nil
        objectWillChange.send()
        return ok
    }

    @discardableResult
    func deleteProjectAccomplishment(id: UUID) -> Bool {
        let ok = projectHistoryArchive.deleteAccomplishment(id: id)
        objectWillChange.send()
        return ok
    }

    /// What Return in the accomplishment field and its Add button do. The
    /// field shows the entry being edited when there is one, so that is what
    /// is saved; the hidden half-typed new one waits. Nil when nothing to do.
    func submitProjectAccomplishment(_ draft: ProjectHistoryDraft, projectID: UUID) -> Bool? {
        if let edit = draft.accomplishmentEdit {
            guard edit.isChanged,
                  ProjectHistoryText.cleaned(edit.title, limit: ProjectHistoryLimits.title) != nil else { return nil }
            return updateProjectAccomplishment(edit)
        }
        return addProjectAccomplishment(projectID: projectID, date: draft.accomplishmentDate,
                                        title: draft.accomplishment)
    }

    /// Session note already stored against a stretch. Nil when none, so the
    /// sheet never invents text. Reads metadata; does not copy it into the
    /// project file.
    func projectHistorySessionNote(for fact: ProjectHistorySessionFact) -> String? {
        for recordID in fact.recordIDs {
            if let note = metadataArchive.metadata(for: recordID)?.note, !note.isEmpty {
                return note
            }
        }
        return nil
    }
}
