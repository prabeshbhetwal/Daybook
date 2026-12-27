import SwiftUI

/// Standalone scrollable project history. The coordinator wires this into a
/// sheet; this view owns no surrounding chrome and no navigation of its own.
struct ProjectHistoryView: View {
    private enum Field: Hashable {
        case newProject, rename, workTitle, workDetail, note, accomplishment
    }

    @ObservedObject var store: SessionStore
    @ObservedObject private var form: ProjectHistoryFormDraft
    @State private var confirmingDelete = false
    /// Projects opened on text left unsaved last time.
    @State private var openedOnDraft = false
    @State private var confirmingDiscard = false
    @State private var sessionQuery = ""
    @State private var sessionLimit = ProjectHistorySessionList.pageSize
    @State private var pendingRemoval: PendingRemoval?
    @State private var model = ProjectHistorySnapshot(
        projects: [], selectedProjectID: nil, assigned: [], unassigned: [], suggestions: [],
        work: [], notes: [], accomplishments: [], totals: .empty, loadFailure: nil,
        saveFailure: nil, integrityFailure: nil, undoTitle: nil, canUndo: false,
        isReadOnly: false, selectedProjectArchived: false)
    @FocusState private var focus: Field?

    /// Where the last action was asked for, so a failure is said beside it
    /// rather than at the top of a long page.
    private enum Place: Hashable {
        case header, suggestions, work, notes, accomplishments, session(UUID), footer
    }
    @State private var failedAt: Place?

    private enum PendingRemoval: Equatable {
        case work(UUID, String)
        case note(UUID, String)
        case accomplishment(UUID, String)
    }

    init(store: SessionStore) {
        self.store = store
        form = store.projectHistoryForm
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
                if let failure = model.saveFailure, failedAt == nil {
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
            openedOnDraft = form.hasUnsavedEdits
            select(form.selectedProjectID ?? model.projects.first(where: { !$0.archived })?.id
                       ?? model.projects.first?.id,
                   projects: model.projects)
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
            refresh()
        }
        .onChange(of: [store.engine.archive.revision, store.metadataArchive.revision,
                       store.projectHistoryArchive.revision]) { _, _ in refresh() }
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
            Text("Keep a project's sessions, notes and finished work together.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            if openedOnDraft, form.hasUnsavedEdits { keptDraftNote }
            HStack(spacing: Tokens.Space.s) {
                TextField("New project name", text: $form.newProjectName)
                    .textFieldStyle(.roundedBorder)
                    .font(Tokens.Typography.control)
                    .focused($focus, equals: .newProject)
                    .accessibilityLabel("New project name")
                    .onSubmit(createProject)
                Button("Create Project", action: createProject)
                    .keyboardShortcut("n", modifiers: [.command])
                    .disabled(model.isReadOnly || ProjectHistoryText.cleaned(form.newProjectName, limit: ProjectHistoryLimits.name) == nil)
                    .accessibilityLabel("Create project")
                if model.canUndo {
                    Button(model.undoTitle ?? "Undo", action: { attempt(.header, store.undoProjectHistory()) })
                        .disabled(model.isReadOnly)
                        .accessibilityLabel(model.undoTitle ?? "Undo last project history change")
                }
            }
            if ProjectHistoryText.exceeds(form.newProjectName, limit: ProjectHistoryLimits.name) {
                errorText("A project name can be at most \(ProjectHistoryLimits.name) characters.")
            }
            failure(at: .header)
        }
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
                        .background(selectedProjectID == project.id ? Tokens.Colour.focus.opacity(0.12) : Color.clear)
                        .background(Tokens.Colour.surface)
                        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.nested))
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
            // What the project holds comes first. Every session ever
            // recorded used to sit above the notes.
            totalsCard(model.totals)
            if !model.suggestions.isEmpty { suggestions(model) }
            datedWork(model)
            notes(model)
            accomplishments(model)
            assignedSessions(model)
            unassignedSessions(model)
            renameRow(project, readOnly: model.isReadOnly)
            projectActions(project, readOnly: model.isReadOnly)
            failure(at: .footer)
        }
    }

    private func totalsCard(_ totals: ProjectHistoryTotals) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .top, spacing: Tokens.Space.xl) {
                figure("\(totals.sessionCount)", totals.sessionCount == 1 ? "session" : "sessions")
                figure(DurationText.compact(totals.worked), "worked")
                if focusDiffers(totals) {
                    figure(DurationText.compact(totals.personalFocus), "personal focus")
                }
                if totals.agent > 0 { figure(DurationText.compact(totals.agent), "agent") }
                if totals.shared > 0 { figure(DurationText.compact(totals.shared), "shared") }
            }
            .accessibilityElement(children: .ignore)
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
            ForEach(ProjectHistorySuggestionGroup.grouped(model.suggestions)) { group in
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    if group.suggestions.count == 1, let suggestion = group.suggestions.first {
                        Text("\(suggestion.sessionName) matches \(suggestion.projectName)")
                            .font(Tokens.Typography.rowTitle)
                        Text("\(Tokens.dayLabel(suggestion.sessionStart)) · \(Tokens.timeOfDayOnly(suggestion.sessionStart))")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                        HStack(spacing: Tokens.Space.s) {
                            Button("Accept") { attempt(.suggestions, store.acceptProjectSuggestion(suggestion)) }
                                .disabled(model.isReadOnly || model.selectedProjectArchived)
                                .accessibilityLabel(suggestionSpoken(suggestion, action: "Accept"))
                            Button("Dismiss") { attempt(.suggestions, store.dismissProjectSuggestion(suggestion)) }
                                .disabled(model.isReadOnly)
                                .accessibilityLabel(suggestionSpoken(suggestion, action: "Dismiss"))
                        }
                    } else {
                        Text("\(group.suggestions.count) sessions are named “\(group.sessionName)”")
                            .font(Tokens.Typography.rowTitle)
                        Text(suggestionDays(group))
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                        HStack(spacing: Tokens.Space.s) {
                            Button("Add All") {
                                attempt(.suggestions, store.acceptProjectSuggestions(group.suggestions))
                            }
                            .disabled(model.isReadOnly || model.selectedProjectArchived)
                            .accessibilityLabel("Add all \(group.suggestions.count) sessions named \(group.sessionName)")
                            Button("Dismiss All") {
                                attempt(.suggestions, store.dismissProjectSuggestions(group.suggestions))
                            }
                            .disabled(model.isReadOnly)
                            .accessibilityLabel("Dismiss all \(group.suggestions.count) suggestions named \(group.sessionName)")
                        }
                    }
                }
                .padding(Tokens.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tokens.Colour.surface,
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
                .accessibilityElement(children: .contain)
            }
            failure(at: .suggestions)
        }
    }

    /// The first and last day the grouped sessions were recorded.
    private func suggestionDays(_ group: ProjectHistorySuggestionGroup) -> String {
        let starts = group.suggestions.map(\.sessionStart)
        let first = Tokens.dayLabel(starts.min() ?? .distantPast)
        let last = Tokens.dayLabel(starts.max() ?? .distantPast)
        return first == last ? first : "\(first) to \(last)"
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
            Text("Add sessions")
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
                let list = ProjectHistorySessionList(model.unassigned, matching: sessionQuery, limit: sessionLimit)
                TextField("Search by session or category", text: $sessionQuery)
                    .textFieldStyle(.roundedBorder)
                    .font(Tokens.Typography.control)
                    .accessibilityLabel("Search sessions to add")
                if list.shown.isEmpty {
                    Text("No session matches “\(sessionQuery)”.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(list.shown) { fact in
                    sessionRow(fact, assigned: false, model: model)
                }
                if list.hidden > 0 {
                    Button("Show \(min(list.hidden, ProjectHistorySessionList.pageSize)) More of \(list.hidden)") {
                        sessionLimit += ProjectHistorySessionList.pageSize
                    }
                    .buttonStyle(StoryLinkStyle())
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
                Text(durations: "\(Tokens.dayLabel(fact.start)) · \(Tokens.timeOfDayOnly(fact.start)) · \(DurationText.compact(fact.worked))")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                if fact.splitsWorkedTime {
                    Text(laneLine(fact))
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityLabel(DurationText.spoken(in: laneLine(fact)))
                }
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
                        attempt(.session(fact.threadID),
                                store.unassignSession(threadID: fact.threadID, in: model.selectedProjectID,
                                                      expecting: fact.recordIDs))
                    }
                        .disabled(model.isReadOnly)
                        .accessibilityLabel("Unassign \(sessionSpoken(fact, assigned: true))")
                } else if let projectID = selectedProjectID {
                    Button("Assign") {
                        attempt(.session(fact.threadID), store.assignSession(threadID: fact.threadID, to: projectID))
                    }
                        .disabled(model.isReadOnly || model.selectedProjectArchived)
                        .accessibilityLabel("Assign \(sessionSpoken(fact, assigned: false)) to this project")
                }
            }
            failure(at: .session(fact.threadID))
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
            DatePicker("Date", selection: workDateBinding, displayedComponents: .date)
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
            if ProjectHistoryText.exceeds(draft.workEdit?.title ?? draft.workTitle, limit: ProjectHistoryLimits.title) {
                errorText("A work title can be at most \(ProjectHistoryLimits.title) characters.")
            }
            if ProjectHistoryText.exceeds(draft.workEdit?.detail ?? draft.workDetail, limit: ProjectHistoryLimits.body) {
                errorText("Work detail can be at most \(ProjectHistoryLimits.body) characters.")
            }
            if let edit = draft.workEdit {
                editActions(edit, \.workEdit, limit: ProjectHistoryLimits.title, at: .work,
                            label: "work") { store.updateProjectWork($0) }
            } else {
                Button("Add Work") {
                    guard let projectID = selectedProjectID else { return }
                    let added = store.addProjectWork(projectID: projectID, date: draft.workDate,
                                                     title: draft.workTitle, detail: draft.workDetail)
                    if added { updateDraft { $0.workTitle = ""; $0.workDetail = "" } }
                    attempt(.work, added)
                }
                .disabled(model.isReadOnly || selectedProjectID == nil
                          || ProjectHistoryText.cleaned(draft.workTitle, limit: ProjectHistoryLimits.title) == nil
                          || ProjectHistoryText.exceeds(draft.workDetail, limit: ProjectHistoryLimits.body))
                .accessibilityLabel("Add dated work")
            }
            failure(at: .work)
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
                    editButton(\.workEdit, field: .workTitle, label: "Edit work \(item.title)",
                               edit: ProjectHistoryEdit(id: item.id, date: item.date,
                                                        title: item.title, detail: item.detail),
                               readOnly: model.isReadOnly)
                    Button("Remove…") { pendingRemoval = .work(item.id, item.title) }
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
            DatePicker("Date", selection: noteDateBinding, displayedComponents: .date)
                .font(Tokens.Typography.control)
                .accessibilityLabel("Note date")
            TextEditor(text: noteBinding)
                .font(Tokens.Typography.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 64.zoomed, maxHeight: 112.zoomed)
                .overlay(alignment: .topLeading) {
                    if noteBinding.wrappedValue.isEmpty {
                        Text("Write a note")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            // The editor insets its own text by this much.
                            .padding(.leading, 5.zoomed)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .padding(Tokens.Space.s)
                .background(StoryStyle.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.well))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.well)
                    .strokeBorder(focus == .note ? Color.accentColor : StoryStyle.line, lineWidth: focus == .note ? 2 : 1))
                .privacySensitive()
                .focused($focus, equals: .note)
                .accessibilityLabel("Project note")
            if ProjectHistoryText.exceeds(draft.noteEdit?.title ?? draft.note, limit: ProjectHistoryLimits.body) {
                errorText("A note can be at most \(ProjectHistoryLimits.body) characters.")
            }
            if let edit = draft.noteEdit {
                editActions(edit, \.noteEdit, limit: ProjectHistoryLimits.body, at: .notes,
                            label: "note") { store.updateProjectNote($0) }
            } else {
                Button("Add Note") {
                    guard let projectID = selectedProjectID else { return }
                    let added = store.addProjectNote(projectID: projectID, date: draft.noteDate, text: draft.note)
                    if added { updateDraft { $0.note = "" } }
                    attempt(.notes, added)
                }
                .disabled(model.isReadOnly || selectedProjectID == nil
                          || ProjectHistoryText.cleaned(draft.note, limit: ProjectHistoryLimits.body) == nil)
                .accessibilityLabel("Add note")
            }
            failure(at: .notes)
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
                    editButton(\.noteEdit, field: .note, label: "Edit note from \(Tokens.dayLabel(note.date))",
                               edit: ProjectHistoryEdit(id: note.id, date: note.date, title: note.text),
                               readOnly: model.isReadOnly)
                    Button("Remove…") { pendingRemoval = .note(note.id, Tokens.dayLabel(note.date)) }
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
            DatePicker("Date", selection: accomplishmentDateBinding, displayedComponents: .date)
                .font(Tokens.Typography.control)
                .accessibilityLabel("Accomplishment date")
            TextField("What was finished", text: accomplishmentBinding)
                .textFieldStyle(.roundedBorder)
                .font(Tokens.Typography.control)
                .focused($focus, equals: .accomplishment)
                .accessibilityLabel("Accomplishment")
                .onSubmit(submitAccomplishment)
            if ProjectHistoryText.exceeds(draft.accomplishmentEdit?.title ?? draft.accomplishment,
                                          limit: ProjectHistoryLimits.title) {
                errorText("An accomplishment can be at most \(ProjectHistoryLimits.title) characters.")
            }
            if let edit = draft.accomplishmentEdit {
                editActions(edit, \.accomplishmentEdit, limit: ProjectHistoryLimits.title, at: .accomplishments,
                            label: "accomplishment") { store.updateProjectAccomplishment($0) }
            } else {
                Button("Add Accomplishment", action: submitAccomplishment)
                    .disabled(model.isReadOnly || selectedProjectID == nil
                              || ProjectHistoryText.cleaned(draft.accomplishment, limit: ProjectHistoryLimits.title) == nil)
                    .accessibilityLabel("Add accomplishment")
            }
            failure(at: .accomplishments)
            ForEach(model.accomplishments) { item in
                HStack(alignment: .top, spacing: Tokens.Space.s) {
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Text(item.title).font(Tokens.Typography.rowTitle)
                        Text(Tokens.dayLabel(item.date))
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                    Spacer(minLength: 0)
                    editButton(\.accomplishmentEdit, field: .accomplishment,
                               label: "Edit accomplishment \(item.title)",
                               edit: ProjectHistoryEdit(id: item.id, date: item.date, title: item.title),
                               readOnly: model.isReadOnly)
                    Button("Remove…") { pendingRemoval = .accomplishment(item.id, item.title) }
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
                attempt(.footer, store.setProjectArchived(id: project.id, archived: !project.archived))
            }
            .disabled(readOnly)
            .accessibilityLabel(project.archived ? "Unarchive \(project.name)" : "Archive \(project.name)")
            Button("Delete Project…") { confirmingDelete = true }
                .disabled(readOnly)
                .accessibilityLabel("Delete project \(project.name)")
        }
    }

    private func createProject() {
        let made = store.createProject(named: form.newProjectName)
        attempt(.header, made != nil)
        guard let created = made else { return }
        form.newProjectName = ""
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
        refresh()
    }

    private func confirmDelete() {
        guard let id = selectedProjectID else { return }
        let deleted = store.deleteProject(id: id)
        attempt(.footer, deleted)
        if deleted {
            form.remove(id)
            refresh()
            select(model.projects.first(where: { !$0.archived })?.id ?? model.projects.first?.id,
                   projects: model.projects)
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

    private func submitAccomplishment() {
        guard let projectID = selectedProjectID, !model.isReadOnly else { return }
        let editing = draft.accomplishmentEdit != nil
        guard let done = store.submitProjectAccomplishment(draft, projectID: projectID) else { return }
        if done {
            updateDraft { entry in
                if editing { entry.accomplishmentEdit = nil } else { entry.accomplishment = "" }
            }
        }
        attempt(.accomplishments, done)
    }

    /// Reads the page again and, when the action failed, says why beside it.
    private func attempt(_ place: Place, _ succeeded: Bool) {
        refresh()
        failedAt = succeeded ? nil : place
        if !succeeded, let message = model.saveFailure { Announcement.post(message) }
    }

    @ViewBuilder private func failure(at place: Place) -> some View {
        if failedAt == place, let message = model.saveFailure {
            errorText(message)
        }
    }

    /// Fills the add form above with a saved entry. Another changed edit is
    /// finished first, so it is never thrown away by a click.
    private func editButton(_ slot: WritableKeyPath<ProjectHistoryDraft, ProjectHistoryEdit?>,
                            field: Field, label: String, edit: ProjectHistoryEdit,
                            readOnly: Bool) -> some View {
        let other = draft[keyPath: slot].map { $0.isChanged && $0.id != edit.id } ?? false
        return Button("Edit") {
            if draft[keyPath: slot]?.id != edit.id { updateDraft { $0[keyPath: slot] = edit } }
            focus = field
        }
        .disabled(readOnly || other)
        .help(other ? "Save or cancel the entry you are editing first." : "")
        .accessibilityLabel(label)
    }

    private func editActions(_ edit: ProjectHistoryEdit,
                             _ slot: WritableKeyPath<ProjectHistoryDraft, ProjectHistoryEdit?>,
                             limit: Int, at place: Place, label: String,
                             save: @escaping (ProjectHistoryEdit) -> Bool) -> some View {
        HStack(spacing: Tokens.Space.s) {
            Button("Save Changes") {
                let saved = save(edit)
                if saved { updateDraft { $0[keyPath: slot] = nil } }
                attempt(place, saved)
            }
            .disabled(model.isReadOnly || !edit.isChanged
                      || ProjectHistoryText.cleaned(edit.title, limit: limit) == nil
                      || ProjectHistoryText.exceeds(edit.detail, limit: ProjectHistoryLimits.body))
            .accessibilityLabel("Save changes to \(label)")
            Button("Cancel") { updateDraft { $0[keyPath: slot] = nil } }
                .accessibilityLabel("Cancel editing \(label)")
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
    // Each add field shows the saved entry instead while one is being edited,
    // and keeps what was half typed for a new one.
    private var workTitleBinding: Binding<String> { fieldBinding(\.workEdit, \.title, or: \.workTitle) }
    private var workDetailBinding: Binding<String> { fieldBinding(\.workEdit, \.detail, or: \.workDetail) }
    private var noteBinding: Binding<String> { fieldBinding(\.noteEdit, \.title, or: \.note) }
    private var accomplishmentBinding: Binding<String> {
        fieldBinding(\.accomplishmentEdit, \.title, or: \.accomplishment)
    }
    private var workDateBinding: Binding<Date> { fieldBinding(\.workEdit, \.date, or: \.workDate) }
    private var noteDateBinding: Binding<Date> { fieldBinding(\.noteEdit, \.date, or: \.noteDate) }
    private var accomplishmentDateBinding: Binding<Date> {
        fieldBinding(\.accomplishmentEdit, \.date, or: \.accomplishmentDate)
    }

    private func fieldBinding<Value>(_ slot: WritableKeyPath<ProjectHistoryDraft, ProjectHistoryEdit?>,
                                     _ field: WritableKeyPath<ProjectHistoryEdit, Value>,
                                     or add: WritableKeyPath<ProjectHistoryDraft, Value>) -> Binding<Value> {
        Binding(
            get: { draft[keyPath: slot]?[keyPath: field] ?? draft[keyPath: add] },
            set: { value in
                updateDraft { draft in
                    if var edit = draft[keyPath: slot] {
                        edit[keyPath: field] = value
                        draft[keyPath: slot] = edit
                    } else {
                        draft[keyPath: add] = value
                    }
                }
            }
        )
    }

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

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(durations: value)
                .font(Tokens.Typography.figure)
            Text(label)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
        }
    }

    /// Under a minute apart the two read as the same figure.
    private func focusDiffers(_ totals: ProjectHistoryTotals) -> Bool {
        abs(totals.worked - totals.personalFocus) >= 60
    }

    private func totalsSpoken(_ totals: ProjectHistoryTotals) -> String {
        var parts = [
            totals.sessionCount == 1 ? "1 session" : "\(totals.sessionCount) sessions",
            "\(DurationText.compact(totals.worked)) worked"
        ]
        if focusDiffers(totals) {
            parts.append("personal focus \(DurationText.compact(totals.personalFocus))")
        }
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
        if fact.splitsWorkedTime { line += ", \(laneLine(fact))" }
        return DurationText.spoken(in: line)
    }

    private func suggestionSpoken(_ suggestion: ProjectHistorySuggestion, action: String) -> String {
        "\(action) suggestion to assign \(suggestion.sessionName), \(Tokens.dayLabel(suggestion.sessionStart)), \(Tokens.timeOfDayOnly(suggestion.sessionStart)) to \(suggestion.projectName)"
    }
}
