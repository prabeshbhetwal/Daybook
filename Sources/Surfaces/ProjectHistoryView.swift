import AppKit
import Combine
import SwiftUI

/// A grid of projects and the open project's recorded history.
struct ProjectHistoryView: View {
    enum Field: Hashable {
        case newProject, rename, workTitle, workDetail, note, accomplishment
    }

    @ObservedObject var store: SessionStore
    @ObservedObject private var form: ProjectHistoryFormDraft
    let openSession: (ProjectHistorySessionFact) -> Void
    @State private var confirmingDelete = false
    @State var addingSessions = false
    @State var addingProject = false
    @State var editorSections: Set<Place> = []
    @State var renaming = false
    /// Projects opened on text left unsaved last time.
    @State private var openedOnDraft = false
    @State private var confirmingDiscard = false
    @State private var showsRecentUndo = false
    @State var sessionQuery = ""
    @State var sessionLimit = ProjectHistorySessionList.pageSize
    @State var assignedSessionLimit = ProjectHistoryView.initialAssignedSessions

    static let initialAssignedSessions = 3
    @State var pendingRemoval: PendingRemoval?
    @State var model = ProjectHistorySnapshot(
        projects: [], selectedProjectID: nil, assigned: [], unassigned: [], suggestions: [],
        work: [], notes: [], accomplishments: [], totals: .empty, loadFailure: nil,
        saveFailure: nil, integrityFailure: nil, undoTitle: nil, canUndo: false,
        isReadOnly: false, selectedProjectArchived: false)
    @FocusState var focus: Field?

    /// Where the last action was asked for, so a failure is said beside it
    /// rather than at the top of a long page.
    enum Place: Hashable {
        case header, suggestions, work, notes, accomplishments, session(UUID), footer
    }
    @State var failedAt: Place?

    enum PendingRemoval: Equatable {
        case work(UUID, String)
        case note(UUID, String)
        case accomplishment(UUID, String)
    }

    init(store: SessionStore, openSession: @escaping (ProjectHistorySessionFact) -> Void) {
        self.store = store
        self.openSession = openSession
        form = store.projectHistoryForm
    }

    private func refresh() {
        model = store.projectHistorySnapshot(selectedProjectID: form.selectedProjectID)
        form.syncProjects(model.projects, pruneRemoved: !model.isReadOnly)
    }

    var selectedProjectID: UUID? {
        form.selectedProjectID
    }

    var draft: ProjectHistoryDraft {
        form.draft
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Space.l) {
                header(model)
                if let failure = model.loadFailure {
                    errorText(failure)
                }
                if let failure = model.saveFailure, failedAt == nil {
                    errorText(failure)
                }
                if let failure = model.integrityFailure {
                    errorText(failure)
                }
                if let project = selectedProject {
                    projectDetail(project, model: model)
                } else {
                    projectList(model)
                }
            }
            .padding(Tokens.Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(selectedProjectID)
        .background(StoryStyle.canvas)
        .onAppear {
            showsRecentUndo = false
            form.attach(to: store)
            refresh()
            openedOnDraft = form.hasUnsavedEdits
            select(form.selectedProjectID, projects: model.projects)
        }
        .onDisappear {
            form.disappear()
        }
        .onChange(of: [store.projectHistoryArchive.lastWriteError,
                       store.projectHistoryArchive.integrityFailure]) { _, _ in refresh() }
        .onChange(of: form.selectedProjectID) { _, _ in
            failedAt = nil
            sessionQuery = ""
            sessionLimit = ProjectHistorySessionList.pageSize
            assignedSessionLimit = Self.initialAssignedSessions
            addingSessions = false
            renaming = false
            editorSections = []
            refresh()
        }
        .onChange(of: store.projectHistoryRevisions) { _, _ in refresh() }
        .onChange(of: store.projectHistoryWeekStart) { _, week in
            if model.weekStart != week { refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification))) { _ in
            if model.weekStart != store.projectHistoryWeekStart { refresh() }
        }
        .onExitCommand {
            focus = nil
        }
        .confirmationDialog(deleteTitle, isPresented: $confirmingDelete) {
            Button("Delete Project", role: .destructive, action: confirmDelete)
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
            HStack(spacing: Tokens.Space.m) {
                if let project = selectedProject {
                    IconButton(systemImage: "chevron.left", help: "Back to Projects", label: "Back to Projects") {
                        select(nil, projects: model.projects)
                    }
                    Text(project.name)
                        .font(Tokens.Typography.title)
                        .accessibilityAddTraits(.isHeader)
                    projectActions(project)
                } else {
                    Text("Projects")
                        .font(Tokens.Typography.title)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                if showsRecentUndo, let title = model.undoTitle {
                    Button(title, action: undoProjectChange)
                        .buttonStyle(StoryLinkStyle())
                        .disabled(!canUndo)
                }
                if selectedProject == nil, model.canUndo, !showsRecentUndo {
                    projectActions(nil)
                }
                if selectedProject == nil {
                    IconButton(systemImage: "plus", help: "New Project", prominent: true, label: "New Project") {
                        addingProject = true
                        focus = .newProject
                    }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(model.isReadOnly)
                }
            }
            if openedOnDraft, form.hasUnsavedEdits { keptDraftNote }
            if selectedProject == nil, addingProject || !form.newProjectName.isEmpty {
                newProjectEditor(model)
            }
            failure(at: .header)
        }
    }

    private func newProjectEditor(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(spacing: Tokens.Space.s) {
                TextField("New project name", text: $form.newProjectName)
                    .textFieldStyle(.roundedBorder)
                    .font(Tokens.Typography.control)
                    .focused($focus, equals: .newProject)
                    .accessibilityLabel("New project name")
                    .onSubmit(createProject)
                Button("Create Project", action: createProject)
                    .disabled(model.isReadOnly || ProjectHistoryText.cleaned(form.newProjectName, limit: ProjectHistoryLimits.name) == nil)
                Button("Cancel") {
                    form.newProjectName = ""
                    addingProject = false
                }
            }
            if ProjectHistoryText.exceeds(form.newProjectName, limit: ProjectHistoryLimits.name) {
                errorText("A project name can be at most \(ProjectHistoryLimits.name) characters.")
            }
        }
        .railCard()
    }

    private var keptDraftNote: some View {
        HStack(spacing: Tokens.Space.s) {
            Label("Unsaved text kept from last time: \(form.unsavedPlaces.joined(separator: ", "))",
                  systemImage: "pencil.line")
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Tokens.Space.s)
            Button("Discard…") { confirmingDiscard = true }
        }
        .padding(Tokens.Space.m)
        .background(Tokens.Colour.elevated,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        .confirmationDialog("Discard your unsaved project text?", isPresented: $confirmingDiscard) {
            Button("Discard", role: .destructive) { form.clear() }
            Button("Keep", role: .cancel) {}
        }
    }

    private func projectDetail(_ project: ProjectHistoryProject, model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.l) {
            if let card = model.cards[project.id] { ProjectHistoryPicture(card: card).railCard() }
            assignedSessions(model)
            if addingSessions {
                if !model.suggestions.isEmpty { suggestions(model) }
                unassignedSessions(model)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Tokens.Space.m) {
                    finishedWork(model)
                        .frame(minWidth: 320.zoomed, maxWidth: .infinity, alignment: .topLeading)
                    notes(model)
                        .railCard()
                        .frame(minWidth: 280.zoomed, maxWidth: .infinity, alignment: .topLeading)
                }
                VStack(alignment: .leading, spacing: Tokens.Space.m) {
                    finishedWork(model)
                    notes(model).railCard()
                }
            }
            if renaming || renameIsDirty(project) { renameRow(project, readOnly: model.isReadOnly) }
            failure(at: .footer)
        }
    }

    private func finishedWork(_ model: ProjectHistorySnapshot) -> some View {
        datedWork(model).railCard()
    }

    private func renameIsDirty(_ project: ProjectHistoryProject) -> Bool {
        !draft.rename.isEmpty && draft.rename != project.name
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
            Button("Cancel") {
                updateDraft { $0.rename = project.name }
                renaming = false
            }
        }
    }

    private func projectActions(_ project: ProjectHistoryProject?) -> some View {
        Menu {
            if let title = model.undoTitle {
                Button(title, action: undoProjectChange)
                    .disabled(!canUndo)
            }
            if let project {
                Button("Rename…") { renaming = true; focus = .rename }
                    .disabled(model.isReadOnly)
                Button(project.archived ? "Unarchive" : "Archive") {
                    attempt(.footer, store.setProjectArchived(id: project.id, archived: !project.archived))
                }
                .disabled(model.isReadOnly)
                Button("Delete Project…", role: .destructive) { confirmingDelete = true }
                    .disabled(model.isReadOnly)
            }
        } label: {
            Image(systemName: "ellipsis").font(Tokens.Typography.control)
                .frame(width: AccessibilityMetrics.minimumTargetSize, height: AccessibilityMetrics.minimumTargetSize)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Project Actions")
    }

    private var canUndo: Bool {
        model.canUndo && !model.isReadOnly && !(model.addedSuggestedProject.map(form.isDirty(projectID:)) ?? false)
    }

    private func undoProjectChange() {
        guard canUndo else { return }
        attempt(.header, store.undoProjectHistory())
    }

    private func createProject() {
        let made = store.createProject(named: form.newProjectName)
        attempt(.header, made != nil)
        guard let created = made else { return }
        form.newProjectName = ""
        addingProject = false
        select(created.id, projects: model.projects)
        focus = nil
    }

    private func renameProject(_ project: ProjectHistoryProject) {
        let candidate = draft.rename
        let renamed = store.renameProject(id: project.id, to: candidate)
        attempt(.footer, renamed)
        guard renamed else { return }
        let saved = store.projectHistoryArchive.project(id: project.id)?.name
            ?? ProjectHistoryText.cleaned(candidate, limit: ProjectHistoryLimits.name)
            ?? candidate
        form.markRenamed(projectID: project.id, to: saved)
        renaming = false
        refresh()
    }

    private func confirmDelete() {
        guard let id = selectedProjectID else { return }
        let deleted = store.deleteProject(id: id)
        attempt(.footer, deleted)
        if deleted {
            form.remove(id)
            refresh()
            select(nil, projects: model.projects)
        }
    }

    private func confirmRemoval() {
        switch pendingRemoval {
        case .work(let id, _):
            let removed = store.deleteProjectWork(id: id)
            if removed, draft.workEdit?.id == id { updateDraft { $0.workEdit = nil } }
            attempt(.work, removed)
        case .note(let id, _):
            let removed = store.deleteProjectNote(id: id)
            if removed, draft.noteEdit?.id == id { updateDraft { $0.noteEdit = nil } }
            attempt(.notes, removed)
        case .accomplishment(let id, _):
            let removed = store.deleteProjectAccomplishment(id: id)
            if removed, draft.accomplishmentEdit?.id == id { updateDraft { $0.accomplishmentEdit = nil } }
            attempt(.accomplishments, removed)
        case nil:
            break
        }
        pendingRemoval = nil
    }

    func submitAccomplishment() {
        guard let projectID = selectedProjectID, !model.isReadOnly else { return }
        let editing = draft.accomplishmentEdit != nil
        guard let done = store.submitProjectAccomplishment(draft, projectID: projectID) else { return }
        if done {
            editorSections.remove(.accomplishments)
            updateDraft { entry in
                if editing { entry.accomplishmentEdit = nil } else { entry.accomplishment = "" }
            }
        }
        attempt(.accomplishments, done)
    }

    /// Reads the page again and, when the action failed, says why beside it.
    func attempt(_ place: Place, _ succeeded: Bool) {
        let previousUndo = model.undoSteps
        let previousProject = model.addedSuggestedProject
        refresh()
        if succeeded && (previousUndo != model.undoSteps || previousProject != model.addedSuggestedProject) {
            showsRecentUndo = model.canUndo
        }
        failedAt = succeeded ? nil : place
        if !succeeded, let message = model.saveFailure { Announcement.post(message) }
    }

    @ViewBuilder func failure(at place: Place) -> some View {
        if failedAt == place, let message = model.saveFailure {
            errorText(message)
        }
    }

    /// Fills the add form above with a saved entry. Another changed edit is
    /// finished first, so it is never thrown away by a click.
    func select(_ id: UUID?, projects: [ProjectHistoryProject]) {
        if id != selectedProjectID, form.hasUnsavedEdits { openedOnDraft = true }
        form.select(id, projects: projects, now: store.now())
        refresh()
    }

    func updateDraft(_ change: (inout ProjectHistoryDraft) -> Void) {
        form.updateDraft(change)
    }

    private var renameBinding: Binding<String> {
        draftBinding(\.rename)
    }
    // Each add field shows the saved entry instead while one is being edited,
    // and keeps what was half typed for a new one.
    private func draftBinding<Value>(_ keyPath: WritableKeyPath<ProjectHistoryDraft, Value>) -> Binding<Value> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { value in updateDraft { $0[keyPath: keyPath] = value } }
        )
    }

    func errorText(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Typography.body)
            .foregroundStyle(Tokens.Colour.danger)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text)
    }

}
