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

    func accomplishments(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            entryHeading("Accomplishments", add: "Add Accomplishment", at: .accomplishments,
                         field: .accomplishment, readOnly: model.isReadOnly)
            if editorSections.contains(.accomplishments) || draft.accomplishmentEdit != nil
                || !draft.accomplishment.isEmpty {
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
