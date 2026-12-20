import SwiftUI

/// Owns the unsaved text drafts of `ProjectHistoryView` and registers with
/// `SessionStore.openForms`, so automatic updates wait rather than relaunch
/// and drop unsaved project write-ups.
final class ProjectHistoryFormDraft: ObservableObject, FormDraft {
    @Published var selectedProjectID: UUID?
    @Published var newProjectName = ""
    @Published private(set) var drafts = ProjectHistoryDraftBag()

    private weak var store: SessionStore?
    private var trackedProjectIDs: Set<UUID> = []
    private var savedProjectNames: [UUID: String] = [:]
    private var isActive = true

    var draft: ProjectHistoryDraft {
        drafts.draft(for: selectedProjectID)
    }

    /// True while this sheet is active and any field holds unsaved text:
    /// `newProjectName`, or a dirty rename, dated work, note or accomplishment
    /// on any project in `drafts`.
    var isOpen: Bool {
        isActive && hasUnsavedEdits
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
            || Self.hasText(entry.note) || Self.hasText(entry.accomplishment) {
            return true
        }
        let trimmedRename = entry.rename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRename.isEmpty else { return false }
        guard let saved = savedName(for: projectID) else { return true }
        return trimmedRename != saved
    }

    func attach(to store: SessionStore) {
        self.store = store
        isActive = true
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

    /// Marks the surface closed and deregisters from `SessionStore.openForms`.
    func disappear() {
        isActive = false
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

/// Standalone scrollable project history. The coordinator wires this into a
/// sheet; this view owns no surrounding chrome and no navigation of its own.
struct ProjectHistoryView: View {
    private enum Field: Hashable {
        case newProject, rename, workTitle, workDetail, note, accomplishment
    }

    @ObservedObject var store: SessionStore
    @StateObject private var form = ProjectHistoryFormDraft()
    @State private var confirmingDelete = false
    @State private var pendingRemoval: PendingRemoval?
    @State private var model = ProjectHistorySnapshot(
        projects: [], selectedProjectID: nil, assigned: [], unassigned: [], suggestions: [],
        work: [], notes: [], accomplishments: [], totals: .empty, loadFailure: nil,
        saveFailure: nil, integrityFailure: nil, undoTitle: nil, canUndo: false,
        isReadOnly: false, selectedProjectArchived: false)
    @FocusState private var focus: Field?

    private enum PendingRemoval: Equatable {
        case work(UUID, String)
        case note(UUID, String)
        case accomplishment(UUID, String)
    }

    init(store: SessionStore) {
        self.store = store
    }

    private func refresh() {
        model = store.projectHistorySnapshot(selectedProjectID: form.selectedProjectID)
        form.syncProjects(model.projects, pruneRemoved: !model.isReadOnly)
    }

    private var selectedProjectID: UUID? {
        form.selectedProjectID
    }

    private var draft: ProjectHistoryDraft {
        form.draft
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Space.l) {
                header(model)
                if let failure = model.loadFailure {
                    errorText(failure)
                }
                if let failure = model.saveFailure {
                    errorText(failure)
                }
                if let failure = model.integrityFailure {
                    errorText(failure)
                }
                projectList(model)
                if let project = model.projects.first(where: { $0.id == selectedProjectID }) {
                    projectDetail(project, model: model)
                } else {
                    emptySelection(model)
                }
            }
            .padding(Tokens.Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tokens.Colour.ground)
        .zoomRoot()
        .onAppear {
            form.attach(to: store)
            refresh()
            if form.selectedProjectID == nil {
                select(model.projects.first(where: { !$0.archived })?.id ?? model.projects.first?.id,
                       projects: model.projects)
            }
        }
        .onDisappear {
            form.disappear()
        }
        .onChange(of: [store.projectHistoryArchive.lastWriteError,
                       store.projectHistoryArchive.integrityFailure]) { _, _ in refresh() }
        .onChange(of: form.selectedProjectID) { _, _ in refresh() }
        .onChange(of: [store.engine.archive.revision, store.metadataArchive.revision,
                       store.projectHistoryArchive.revision]) { _, _ in refresh() }
        .onExitCommand {
            focus = nil
        }
        .confirmationDialog(deleteTitle, isPresented: $confirmingDelete) {
            Button("Delete project", role: .destructive, action: confirmDelete)
            Button("Keep", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
        .confirmationDialog(removalTitle, isPresented: removalPresented) {
            Button("Remove", role: .destructive, action: confirmRemoval)
            Button("Keep", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("Undo can restore this entry.")
        }
    }

    private var removalPresented: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }

    private var removalTitle: String {
        switch pendingRemoval {
        case .work(_, let title): return "Remove work “\(title)”?"
        case .note(_, let day): return "Remove the note from \(day)?"
        case .accomplishment(_, let title): return "Remove accomplishment “\(title)”?"
        case nil: return "Remove this entry?"
        }
    }

    private var selectedProject: ProjectHistoryProject? {
        model.projects.first { $0.id == selectedProjectID }
    }

    private var deleteTitle: String {
        "Delete “\(selectedProject?.name ?? "this project")”?"
    }

    private var deleteMessage: String {
        "This removes the project and its assignments, dated work, notes and accomplishments. Recorded sessions stay in History."
    }

    private func header(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Projects")
                .font(Tokens.Typography.title)
                .accessibilityAddTraits(.isHeader)
            Text("Optional. Assign recorded sessions by the stretch identity that survives a rename. Personal focus, agent time and shared time stay apart.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Tokens.Space.s) {
                TextField("New project name", text: $form.newProjectName)
                    .textFieldStyle(.roundedBorder)
                    .font(Tokens.Typography.control)
                    .focused($focus, equals: .newProject)
                    .accessibilityLabel("New project name")
                    .onSubmit(createProject)
                Button("Create project", action: createProject)
                    .keyboardShortcut("n", modifiers: [.command])
                    .disabled(model.isReadOnly || ProjectHistoryText.cleaned(form.newProjectName, limit: ProjectHistoryLimits.name) == nil)
                    .accessibilityLabel("Create project")
                if model.canUndo {
                    Button(model.undoTitle ?? "Undo", action: { _ = store.undoProjectHistory(); refresh() })
                        .disabled(model.isReadOnly)
                        .accessibilityLabel(model.undoTitle ?? "Undo last project history change")
                }
            }
            if ProjectHistoryText.exceeds(form.newProjectName, limit: ProjectHistoryLimits.name) {
                errorText("A project name can be at most \(ProjectHistoryLimits.name) characters.")
            }
        }
    }

    private func projectList(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Your projects")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            if model.projects.isEmpty {
                Text("No projects yet. Create one when a piece of work needs its own history.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(model.projects) { project in
                    Button {
                        select(project.id, projects: model.projects)
                    } label: {
                        HStack(spacing: Tokens.Space.s) {
                            Text(project.name)
                                .font(Tokens.Typography.rowTitle)
                                .foregroundStyle(.primary)
                            if project.archived {
                                Text("Archived")
                                    .font(Tokens.Typography.label)
                                    .foregroundStyle(StoryStyle.supportingInk)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(Tokens.Space.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(selectedProjectID == project.id ? Tokens.Colour.elevated : Tokens.Colour.surface,
                                    in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(project.archived ? "\(project.name), archived" : project.name)
                    .accessibilityAddTraits(selectedProjectID == project.id ? [.isSelected] : [])
                    .accessibilityHint("Shows this project's sessions, work, notes and totals")
                }
            }
        }
    }

    private func emptySelection(_ model: ProjectHistorySnapshot) -> some View {
        Text(model.projects.isEmpty
             ? "Recorded sessions stay in History until you create a project and assign them."
             : "Select a project to see its sessions, dated work, notes and totals.")
            .font(Tokens.Typography.body)
            .foregroundStyle(StoryStyle.supportingInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func projectDetail(_ project: ProjectHistoryProject, model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.l) {
            totalsCard(model.totals)
            renameRow(project, readOnly: model.isReadOnly)
            suggestions(model)
            assignedSessions(model)
            unassignedSessions(model)
            datedWork(model)
            notes(model)
            accomplishments(model)
            projectActions(project, readOnly: model.isReadOnly)
        }
    }

    private func totalsCard(_ totals: ProjectHistoryTotals) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Totals")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            Text(totalsLine(totals))
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(totalsSpoken(totals))
            if totals.missingCount > 0 {
                Text(totals.missingCount == 1
                     ? "1 assigned session is no longer in history and is left out of the totals."
                     : "\(totals.missingCount) assigned sessions are no longer in history and are left out of the totals.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Tokens.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colour.surface,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel, style: .continuous)
            .strokeBorder(Tokens.Colour.line))
    }

    private func renameRow(_ project: ProjectHistoryProject, readOnly: Bool) -> some View {
        HStack(spacing: Tokens.Space.s) {
            TextField("Project name", text: renameBinding)
                .textFieldStyle(.roundedBorder)
                .font(Tokens.Typography.control)
                .focused($focus, equals: .rename)
                .accessibilityLabel("Project name")
                .onSubmit { renameProject(project) }
            Button("Rename") { renameProject(project) }
                .disabled(readOnly || ProjectHistoryText.cleaned(draft.rename, limit: ProjectHistoryLimits.name) == nil)
                .accessibilityLabel("Rename project")
        }
    }

    private func suggestions(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Suggestions")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            if model.suggestions.isEmpty {
                Text("No name matches waiting. Suggestions never assign a session on their own.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(model.suggestions) { suggestion in
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Text("\(suggestion.sessionName) matches \(suggestion.projectName)")
                            .font(Tokens.Typography.rowTitle)
                        Text("\(Tokens.dayLabel(suggestion.sessionStart)) · \(Tokens.timeOfDayOnly(suggestion.sessionStart))")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                        HStack(spacing: Tokens.Space.s) {
                            Button("Accept") { _ = store.acceptProjectSuggestion(suggestion) }
                                .disabled(model.isReadOnly || model.selectedProjectArchived)
                                .accessibilityLabel(suggestionSpoken(suggestion, action: "Accept"))
                            Button("Dismiss") { _ = store.dismissProjectSuggestion(suggestion) }
                                .disabled(model.isReadOnly)
                                .accessibilityLabel(suggestionSpoken(suggestion, action: "Dismiss"))
                        }
                    }
                    .padding(Tokens.Space.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Tokens.Colour.surface,
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
                    .accessibilityElement(children: .contain)
                }
            }
        }
    }

    private func assignedSessions(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Assigned sessions")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            if model.assigned.isEmpty {
                Text("No sessions assigned yet.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            } else {
                ForEach(model.assigned) { fact in
                    sessionRow(fact, assigned: true, model: model)
                }
            }
        }
    }

    private func unassignedSessions(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Unassigned sessions")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            if model.selectedProjectArchived {
                Text("Unarchive this project to assign sessions.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.unassigned.isEmpty {
                Text("Every recorded session is already on a project, or none have been recorded.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(model.unassigned) { fact in
                    sessionRow(fact, assigned: false, model: model)
                }
            }
        }
    }

    private func sessionRow(_ fact: ProjectHistorySessionFact, assigned: Bool, model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(fact.name)
                .font(Tokens.Typography.rowTitle)
                .accessibilityLabel(sessionSpoken(fact, assigned: assigned))
            if fact.missing {
                Text("This session is no longer in history.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            } else {
                Text("\(Tokens.dayLabel(fact.start)) · \(Tokens.timeOfDayOnly(fact.start)) · \(DurationText.compact(fact.worked))")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                Text(laneLine(fact))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityLabel(DurationText.spoken(in: laneLine(fact)))
                ForEach(fact.recordIDs, id: \.self) { id in
                    if let step = store.sessionMetadata(for: id)?.nextStep, !step.dismissed {
                        Label(step.text, systemImage: "arrow.turn.down.right")
                            .privacySensitive()
                            .font(Tokens.Typography.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Next step, \(step.text)")
                    }
                }
                if let note = store.projectHistorySessionNote(for: fact) {
                    Text(note).privacySensitive()
                        .font(Tokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: Tokens.Space.s) {
                if assigned {
                    Button("Unassign") {
                        _ = store.unassignSession(threadID: fact.threadID, in: model.selectedProjectID,
                                                  expecting: fact.recordIDs)
                    }
                        .disabled(model.isReadOnly)
                        .accessibilityLabel("Unassign \(sessionSpoken(fact, assigned: true))")
                } else if let projectID = selectedProjectID {
                    Button("Assign") { _ = store.assignSession(threadID: fact.threadID, to: projectID) }
                        .disabled(model.isReadOnly || model.selectedProjectArchived)
                        .accessibilityLabel("Assign \(sessionSpoken(fact, assigned: false)) to this project")
                }
            }
        }
        .padding(Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colour.surface,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func datedWork(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Dated work")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            DatePicker("Work date", selection: workDateBinding, displayedComponents: .date)
                .font(Tokens.Typography.control)
                .accessibilityLabel("Work date")
            TextField("What was done", text: workTitleBinding)
                .textFieldStyle(.roundedBorder)
                .font(Tokens.Typography.control)
                .focused($focus, equals: .workTitle)
                .accessibilityLabel("Work title")
            TextField("Detail, optional", text: workDetailBinding)
                .textFieldStyle(.roundedBorder)
                .font(Tokens.Typography.control)
                .focused($focus, equals: .workDetail)
                .accessibilityLabel("Work detail")
            if ProjectHistoryText.exceeds(draft.workTitle, limit: ProjectHistoryLimits.title) {
                errorText("A work title can be at most \(ProjectHistoryLimits.title) characters.")
            }
            if ProjectHistoryText.exceeds(draft.workDetail, limit: ProjectHistoryLimits.body) {
                errorText("Work detail can be at most \(ProjectHistoryLimits.body) characters.")
            }
            Button("Add work") {
                guard let projectID = selectedProjectID else { return }
                if store.addProjectWork(projectID: projectID, date: draft.workDate,
                                        title: draft.workTitle, detail: draft.workDetail) {
                    updateDraft { $0.workTitle = ""; $0.workDetail = "" }
                }
            }
            .disabled(model.isReadOnly || selectedProjectID == nil
                      || ProjectHistoryText.cleaned(draft.workTitle, limit: ProjectHistoryLimits.title) == nil
                      || ProjectHistoryText.exceeds(draft.workDetail, limit: ProjectHistoryLimits.body))
            .accessibilityLabel("Add dated work")
            ForEach(model.work) { item in
                HStack(alignment: .top, spacing: Tokens.Space.s) {
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Text(item.title).font(Tokens.Typography.rowTitle)
                        Text(Tokens.dayLabel(item.date))
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                        if !item.detail.isEmpty {
                            Text(item.detail)
                                .font(Tokens.Typography.body)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                    Button("Remove") { pendingRemoval = .work(item.id, item.title) }
                        .disabled(model.isReadOnly)
                        .accessibilityLabel("Remove work \(item.title)")
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private func notes(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Notes")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            DatePicker("Note date", selection: noteDateBinding, displayedComponents: .date)
                .font(Tokens.Typography.control)
                .accessibilityLabel("Note date")
            TextEditor(text: noteBinding)
                .font(Tokens.Typography.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 64.zoomed, maxHeight: 112.zoomed)
                .padding(Tokens.Space.s)
                .background(StoryStyle.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.well))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.well)
                    .strokeBorder(focus == .note ? Color.accentColor : StoryStyle.line, lineWidth: focus == .note ? 2 : 1))
                .privacySensitive()
                .focused($focus, equals: .note)
                .accessibilityLabel("Project note")
            if ProjectHistoryText.exceeds(draft.note, limit: ProjectHistoryLimits.body) {
                errorText("A note can be at most \(ProjectHistoryLimits.body) characters.")
            }
            Button("Add note") {
                guard let projectID = selectedProjectID else { return }
                if store.addProjectNote(projectID: projectID, date: draft.noteDate, text: draft.note) {
                    updateDraft { $0.note = "" }
                }
            }
            .disabled(model.isReadOnly || selectedProjectID == nil
                      || ProjectHistoryText.cleaned(draft.note, limit: ProjectHistoryLimits.body) == nil)
            .accessibilityLabel("Add note")
            ForEach(model.notes) { note in
                HStack(alignment: .top, spacing: Tokens.Space.s) {
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Text(Tokens.dayLabel(note.date))
                            .font(Tokens.Typography.label)
                            .foregroundStyle(StoryStyle.supportingInk)
                        Text(note.text).privacySensitive()
                            .font(Tokens.Typography.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button("Remove") { pendingRemoval = .note(note.id, Tokens.dayLabel(note.date)) }
                        .disabled(model.isReadOnly)
                        .accessibilityLabel("Remove note from \(Tokens.dayLabel(note.date))")
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private func accomplishments(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Accomplishments")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            DatePicker("Accomplishment date", selection: accomplishmentDateBinding, displayedComponents: .date)
                .font(Tokens.Typography.control)
                .accessibilityLabel("Accomplishment date")
            TextField("What was finished", text: accomplishmentBinding)
                .textFieldStyle(.roundedBorder)
                .font(Tokens.Typography.control)
                .focused($focus, equals: .accomplishment)
                .accessibilityLabel("Accomplishment")
                .onSubmit(addAccomplishment)
            if ProjectHistoryText.exceeds(draft.accomplishment, limit: ProjectHistoryLimits.title) {
                errorText("An accomplishment can be at most \(ProjectHistoryLimits.title) characters.")
            }
            Button("Add accomplishment", action: addAccomplishment)
                .disabled(model.isReadOnly || selectedProjectID == nil
                          || ProjectHistoryText.cleaned(draft.accomplishment, limit: ProjectHistoryLimits.title) == nil)
                .accessibilityLabel("Add accomplishment")
            ForEach(model.accomplishments) { item in
                HStack(alignment: .top, spacing: Tokens.Space.s) {
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Text(item.title).font(Tokens.Typography.rowTitle)
                        Text(Tokens.dayLabel(item.date))
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                    Spacer(minLength: 0)
                    Button("Remove") { pendingRemoval = .accomplishment(item.id, item.title) }
                        .disabled(model.isReadOnly)
                        .accessibilityLabel("Remove accomplishment \(item.title)")
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private func projectActions(_ project: ProjectHistoryProject, readOnly: Bool) -> some View {
        HStack(spacing: Tokens.Space.s) {
            Button(project.archived ? "Unarchive" : "Archive") {
                _ = store.setProjectArchived(id: project.id, archived: !project.archived)
            }
            .disabled(readOnly)
            .accessibilityLabel(project.archived ? "Unarchive \(project.name)" : "Archive \(project.name)")
            Button("Delete project") { confirmingDelete = true }
                .disabled(readOnly)
                .accessibilityLabel("Delete project \(project.name)")
        }
    }

    private func createProject() {
        guard let created = store.createProject(named: form.newProjectName) else { return }
        form.newProjectName = ""
        refresh()
        select(created.id, projects: model.projects)
        focus = nil
    }

    private func renameProject(_ project: ProjectHistoryProject) {
        let candidate = draft.rename
        guard store.renameProject(id: project.id, to: candidate) else { return }
        let saved = store.projectHistoryArchive.project(id: project.id)?.name
            ?? ProjectHistoryText.cleaned(candidate, limit: ProjectHistoryLimits.name)
            ?? candidate
        form.markRenamed(projectID: project.id, to: saved)
        refresh()
    }

    private func confirmDelete() {
        guard let id = selectedProjectID else { return }
        if store.deleteProject(id: id) {
            form.remove(id)
            refresh()
            select(model.projects.first(where: { !$0.archived })?.id ?? model.projects.first?.id,
                   projects: model.projects)
        }
    }

    private func confirmRemoval() {
        switch pendingRemoval {
        case .work(let id, _): _ = store.deleteProjectWork(id: id)
        case .note(let id, _): _ = store.deleteProjectNote(id: id)
        case .accomplishment(let id, _): _ = store.deleteProjectAccomplishment(id: id)
        case nil: break
        }
        pendingRemoval = nil
        refresh()
    }

    private func addAccomplishment() {
        guard let projectID = selectedProjectID else { return }
        if store.addProjectAccomplishment(projectID: projectID, date: draft.accomplishmentDate,
                                          title: draft.accomplishment) {
            updateDraft { $0.accomplishment = "" }
        }
    }

    private func select(_ id: UUID?, projects: [ProjectHistoryProject]) {
        form.select(id, projects: projects, now: store.now())
        refresh()
    }

    private func updateDraft(_ change: (inout ProjectHistoryDraft) -> Void) {
        form.updateDraft(change)
    }

    private var renameBinding: Binding<String> {
        draftBinding(\.rename)
    }
    private var workTitleBinding: Binding<String> { draftBinding(\.workTitle) }
    private var workDetailBinding: Binding<String> { draftBinding(\.workDetail) }
    private var noteBinding: Binding<String> { draftBinding(\.note) }
    private var accomplishmentBinding: Binding<String> { draftBinding(\.accomplishment) }
    private var workDateBinding: Binding<Date> { draftBinding(\.workDate) }
    private var noteDateBinding: Binding<Date> { draftBinding(\.noteDate) }
    private var accomplishmentDateBinding: Binding<Date> { draftBinding(\.accomplishmentDate) }

    private func draftBinding<Value>(_ keyPath: WritableKeyPath<ProjectHistoryDraft, Value>) -> Binding<Value> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { value in updateDraft { $0[keyPath: keyPath] = value } }
        )
    }

    private func errorText(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Typography.body)
            .foregroundStyle(Tokens.Colour.danger)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text)
    }

    private func totalsLine(_ totals: ProjectHistoryTotals) -> String {
        let sessions = totals.sessionCount == 1 ? "1 session" : "\(totals.sessionCount) sessions"
        var line = "\(sessions) · Personal focus \(DurationText.compact(totals.personalFocus))"
        if totals.agent > 0 {
            line += " · Agent \(DurationText.compact(totals.agent))"
        }
        if totals.shared > 0 {
            line += " · Shared \(DurationText.compact(totals.shared))"
        }
        return line
    }

    private func totalsSpoken(_ totals: ProjectHistoryTotals) -> String {
        var parts = [
            totals.sessionCount == 1 ? "1 session" : "\(totals.sessionCount) sessions",
            "personal focus \(DurationText.compact(totals.personalFocus))"
        ]
        if totals.agent > 0 { parts.append("agent \(DurationText.compact(totals.agent))") }
        if totals.shared > 0 { parts.append("shared \(DurationText.compact(totals.shared))") }
        if totals.missingCount > 0 {
            parts.append("\(totals.missingCount) missing from history")
        }
        return DurationText.spoken(in: parts.joined(separator: ", "))
    }

    private func laneLine(_ fact: ProjectHistorySessionFact) -> String {
        var parts = ["Personal focus \(DurationText.compact(fact.personalFocus))"]
        let human = max(0, fact.worked - fact.agent + fact.together)
        if abs(human - fact.personalFocus) >= 1 {
            parts.append("Human activity \(DurationText.compact(human))")
        }
        if fact.agent > 0 {
            parts.append("Agent \(DurationText.compact(fact.agent))")
        }
        if fact.together > 0 {
            parts.append("Shared \(DurationText.compact(fact.together))")
        }
        return parts.joined(separator: " · ")
    }

    private func sessionSpoken(_ fact: ProjectHistorySessionFact, assigned: Bool) -> String {
        if fact.missing {
            return "\(fact.name), no longer in history, \(assigned ? "assigned" : "unassigned")"
        }
        var line = "\(fact.name), \(Tokens.dayLabel(fact.start)), \(Tokens.timeOfDayOnly(fact.start)), \(DurationText.compact(fact.worked))"
        line += ", \(laneLine(fact))"
        return DurationText.spoken(in: line)
    }

    private func suggestionSpoken(_ suggestion: ProjectHistorySuggestion, action: String) -> String {
        "\(action) suggestion to assign \(suggestion.sessionName), \(Tokens.dayLabel(suggestion.sessionStart)), \(Tokens.timeOfDayOnly(suggestion.sessionStart)) to \(suggestion.projectName)"
    }
}
