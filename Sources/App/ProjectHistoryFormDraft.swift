import Combine
import Foundation

/// Owns the unsaved text drafts of `ProjectHistoryView` and registers with
/// `SessionStore.openForms`, so automatic updates wait rather than relaunch
/// and drop unsaved project write-ups. The store holds it, not the sheet:
/// Escape, Close and every route that swaps the sheet keep what was typed,
/// and it is there when Projects opens again.
final class ProjectHistoryFormDraft: ObservableObject, FormDraft {
    @Published var selectedProjectID: UUID?
    @Published var newProjectName = ""
    @Published private(set) var drafts = ProjectHistoryDraftBag()

    private weak var store: SessionStore?
    private var trackedProjectIDs: Set<UUID> = []
    private var savedProjectNames: [UUID: String] = [:]

    var draft: ProjectHistoryDraft {
        drafts.draft(for: selectedProjectID)
    }

    /// True while any field holds unsaved text, the sheet open or not:
    /// `newProjectName`, or a dirty rename, dated work, note or accomplishment
    /// on any project in `drafts`.
    var isOpen: Bool {
        hasUnsavedEdits
    }

    var hasUnsavedEdits: Bool {
        if Self.hasText(newProjectName) { return true }
        for id in trackedProjectIDs where isDirty(projectID: id) {
            return true
        }
        return false
    }

    func draft(for projectID: UUID?) -> ProjectHistoryDraft {
        drafts.draft(for: projectID)
    }

    func isDirty(projectID: UUID) -> Bool {
        let entry = drafts.draft(for: projectID)
        if Self.hasText(entry.workTitle) || Self.hasText(entry.workDetail)
            || Self.hasText(entry.note) || Self.hasText(entry.accomplishment)
            || [entry.workEdit, entry.noteEdit, entry.accomplishmentEdit].contains(where: { $0?.isChanged == true }) {
            return true
        }
        let trimmedRename = entry.rename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRename.isEmpty else { return false }
        guard let saved = savedName(for: projectID) else { return true }
        return trimmedRename != saved
    }

    func attach(to store: SessionStore) {
        self.store = store
        store.openForms.track(self)
        syncProjects(store.projectHistoryArchive.projects,
                     pruneRemoved: !store.projectHistoryArchive.isReadOnly)
    }

    func syncProjects(_ projects: [ProjectHistoryProject], pruneRemoved: Bool = true) {
        let previousNames = savedProjectNames
        var names: [UUID: String] = [:]
        names.reserveCapacity(projects.count)
        for project in projects {
            names[project.id] = project.name
        }
        savedProjectNames = names
        for (id, newName) in names where trackedProjectIDs.contains(id) {
            if let oldName = previousNames[id], oldName != newName {
                let current = drafts.draft(for: id).rename
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if current.isEmpty || current == oldName {
                    drafts.update(id) { $0.rename = newName }
                }
            }
        }
        guard pruneRemoved else { return }
        let liveIDs = Set(names.keys)
        let stale = trackedProjectIDs.subtracting(liveIDs)
        for id in stale {
            drafts.remove(id)
            trackedProjectIDs.remove(id)
        }
        if let selected = selectedProjectID, !liveIDs.contains(selected) {
            selectedProjectID = nil
        }
    }

    func select(_ id: UUID?, projects: [ProjectHistoryProject], now: Date) {
        syncProjects(projects, pruneRemoved: false)
        selectedProjectID = id
        let name = projects.first { $0.id == id }?.name ?? ""
        drafts.select(id, seed: ProjectHistoryDraft(
            rename: name, workDate: now, noteDate: now, accomplishmentDate: now))
        if let id {
            trackedProjectIDs.insert(id)
            drafts.update(id) { draft in
                if draft.workDate == .distantPast { draft.workDate = now }
                if draft.noteDate == .distantPast { draft.noteDate = now }
                if draft.accomplishmentDate == .distantPast { draft.accomplishmentDate = now }
            }
            if drafts.draft(for: id).rename.isEmpty {
                drafts.update(id) { $0.rename = name }
            }
        }
    }

    func updateDraft(for projectID: UUID? = nil, _ change: (inout ProjectHistoryDraft) -> Void) {
        guard let id = projectID ?? selectedProjectID else { return }
        trackedProjectIDs.insert(id)
        drafts.update(id, change)
    }

    func remove(_ id: UUID) {
        drafts.remove(id)
        trackedProjectIDs.remove(id)
        savedProjectNames.removeValue(forKey: id)
        if selectedProjectID == id { selectedProjectID = nil }
    }

    /// Aligns the draft and saved name after a rename succeeds so the saved
    /// rename no longer counts as unsaved work.
    func markRenamed(projectID: UUID, to savedName: String) {
        savedProjectNames[projectID] = savedName
        if trackedProjectIDs.contains(projectID) {
            drafts.update(projectID) { $0.rename = savedName }
        }
    }

    /// Clears every unsaved draft across `newProjectName` and all projects.
    func clear() {
        newProjectName = ""
        drafts = ProjectHistoryDraftBag()
        trackedProjectIDs.removeAll()
        if let id = selectedProjectID, let saved = savedName(for: id) {
            let now = store?.now() ?? Date()
            drafts.select(id, seed: ProjectHistoryDraft(
                rename: saved, workDate: now, noteDate: now, accomplishmentDate: now))
            trackedProjectIDs.insert(id)
        }
    }

    /// Where unsaved text is waiting, for the note Projects shows when it
    /// opens on a draft from before.
    var unsavedPlaces: [String] {
        let projects = trackedProjectIDs.filter(isDirty(projectID:)).compactMap(savedName(for:)).sorted()
        return projects + (Self.hasText(newProjectName) ? ["New project name"] : [])
    }

    /// The sheet closed. Unsaved text stays, and still holds an update; what
    /// was never written goes, so its dates start from today next time. With
    /// nothing left to save the form leaves `SessionStore.openForms`.
    func disappear() {
        for id in trackedProjectIDs where !isDirty(projectID: id) {
            drafts.remove(id)
            trackedProjectIDs.remove(id)
        }
        // A section with nothing written starts from the day it is next
        // opened, not the day its neighbour's draft was left.
        for id in trackedProjectIDs {
            drafts.update(id) { draft in
                if !Self.hasText(draft.workTitle), !Self.hasText(draft.workDetail) { draft.workDate = .distantPast }
                if !Self.hasText(draft.note) { draft.noteDate = .distantPast }
                if !Self.hasText(draft.accomplishment) { draft.accomplishmentDate = .distantPast }
                if draft.workEdit?.isChanged == false { draft.workEdit = nil }
                if draft.noteEdit?.isChanged == false { draft.noteEdit = nil }
                if draft.accomplishmentEdit?.isChanged == false { draft.accomplishmentEdit = nil }
            }
        }
        guard !hasUnsavedEdits else { return }
        store?.openForms.untrack(self)
        store = nil
    }

    private func savedName(for id: UUID) -> String? {
        if let project = store?.projectHistoryArchive.project(id: id) {
            return project.name
        }
        return savedProjectNames[id]
    }

    private static func hasText(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
