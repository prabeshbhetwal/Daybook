import SwiftUI

extension ProjectHistoryView {
    private func entryHeading(_ title: String, add: String, at place: Place, field: Field,
                              readOnly: Bool) -> some View {
        HStack {
            Text(title).font(Tokens.Typography.heading).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button(add) {
                editorSections.insert(place)
                focus = field
            }
            .buttonStyle(StoryLinkStyle())
            .disabled(readOnly || editorSections.contains(place))
        }
    }

    func datedWork(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            entryHeading("Finished work", add: "Add Work", at: .work,
                         field: .workTitle, readOnly: model.isReadOnly)
            if editorSections.contains(.work) || draft.workEdit != nil
                || !draft.workTitle.isEmpty || !draft.workDetail.isEmpty {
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
                    Button("Save") {
                        guard let projectID = selectedProjectID else { return }
                        let added = store.addProjectWork(projectID: projectID, date: draft.workDate,
                                                         title: draft.workTitle, detail: draft.workDetail)
                        if added {
                            updateDraft { $0.workTitle = ""; $0.workDetail = "" }
                            editorSections.remove(.work)
                        }
                        attempt(.work, added)
                    }
                    .disabled(model.isReadOnly || selectedProjectID == nil
                              || ProjectHistoryText.cleaned(draft.workTitle, limit: ProjectHistoryLimits.title) == nil
                              || ProjectHistoryText.exceeds(draft.workDetail, limit: ProjectHistoryLimits.body))
                    .accessibilityLabel("Add dated work")
                }
                if draft.workEdit == nil {
                    Button("Cancel") {
                        updateDraft { $0.workTitle = ""; $0.workDetail = "" }
                        editorSections.remove(.work)
                    }
                    .buttonStyle(StoryLinkStyle())
                }
                failure(at: .work)
            }
            accomplishmentEditor(model)
            ForEach(ProjectFinishedWork.ordered(work: model.work, accomplishments: model.accomplishments)) { entry in
                finishedRow(entry, readOnly: model.isReadOnly)
            }
        }
    }

    private func finishedRow(_ entry: ProjectFinishedWork, readOnly: Bool) -> some View {
        let actions: [ProjectHistoryRowAction]
        switch entry {
        case .work(let item):
            actions = [
                editAction(\.workEdit, field: .workTitle,
                           edit: ProjectHistoryEdit(id: item.id, date: item.date,
                                                    title: item.title, detail: item.detail),
                           readOnly: readOnly),
                ProjectHistoryRowAction(title: "Remove…", enabled: !readOnly) {
                    pendingRemoval = .work(item.id, item.title)
                }
            ]
        case .accomplishment(let item):
            actions = [
                editAction(\.accomplishmentEdit, field: .accomplishment,
                           edit: ProjectHistoryEdit(id: item.id, date: item.date, title: item.title),
                           readOnly: readOnly),
                ProjectHistoryRowAction(title: "Remove…", enabled: !readOnly) {
                    pendingRemoval = .accomplishment(item.id, item.title)
                }
            ]
        }
        return ProjectHistoryActionRow(actions: actions) {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text(entry.title).font(Tokens.Typography.rowTitle)
                Text(Tokens.dayLabel(entry.date))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                if case .work(let item) = entry, !item.detail.isEmpty {
                    Text(item.detail)
                        .font(Tokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    func notes(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            entryHeading("Notes", add: "Add Note", at: .notes,
                         field: .note, readOnly: model.isReadOnly)
            if editorSections.contains(.notes) || draft.noteEdit != nil
                || !draft.note.isEmpty {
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
                    Button("Save") {
                        guard let projectID = selectedProjectID else { return }
                        let added = store.addProjectNote(projectID: projectID, date: draft.noteDate, text: draft.note)
                        if added {
                            updateDraft { $0.note = "" }
                            editorSections.remove(.notes)
                        }
                        attempt(.notes, added)
                    }
                    .disabled(model.isReadOnly || selectedProjectID == nil
                              || ProjectHistoryText.cleaned(draft.note, limit: ProjectHistoryLimits.body) == nil)
                    .accessibilityLabel("Add note")
                }
                if draft.noteEdit == nil {
                    Button("Cancel") {
                        updateDraft { $0.note = "" }
                        editorSections.remove(.notes)
                    }
                    .buttonStyle(StoryLinkStyle())
                }
                failure(at: .notes)
            }
            ForEach(model.notes) { note in
                ProjectHistoryActionRow(actions: [
                    editAction(\.noteEdit, field: .note,
                               edit: ProjectHistoryEdit(id: note.id, date: note.date, title: note.text),
                               readOnly: model.isReadOnly),
                    ProjectHistoryRowAction(title: "Remove…", enabled: !model.isReadOnly) {
                        pendingRemoval = .note(note.id, Tokens.dayLabel(note.date))
                    }
                ]) {
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Text(Tokens.dayLabel(note.date))
                            .font(Tokens.Typography.label)
                            .foregroundStyle(StoryStyle.supportingInk)
                        Text(note.text).privacySensitive()
                            .font(Tokens.Typography.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder private func accomplishmentEditor(_ model: ProjectHistorySnapshot) -> some View {
        if draft.accomplishmentEdit != nil || !draft.accomplishment.isEmpty {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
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
                    Button("Save", action: submitAccomplishment)
                        .disabled(model.isReadOnly || selectedProjectID == nil
                                  || ProjectHistoryText.cleaned(draft.accomplishment, limit: ProjectHistoryLimits.title) == nil)
                        .accessibilityLabel("Add accomplishment")
                }
                if draft.accomplishmentEdit == nil {
                    Button("Cancel") {
                        updateDraft { $0.accomplishment = "" }
                        editorSections.remove(.accomplishments)
                    }
                    .buttonStyle(StoryLinkStyle())
                }
                failure(at: .accomplishments)
            }
        }
    }

    private func editAction(_ slot: WritableKeyPath<ProjectHistoryDraft, ProjectHistoryEdit?>,
                            field: Field, edit: ProjectHistoryEdit,
                            readOnly: Bool) -> ProjectHistoryRowAction {
        let other = draft[keyPath: slot].map { $0.isChanged && $0.id != edit.id } ?? false
        return ProjectHistoryRowAction(title: "Edit", enabled: !readOnly && !other) {
            if draft[keyPath: slot]?.id != edit.id { updateDraft { $0[keyPath: slot] = edit } }
            focus = field
        }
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
}
