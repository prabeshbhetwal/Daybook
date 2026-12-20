import SwiftUI

/// Attach the wrap-up to the actual completed stretch. A running stretch
/// does not yet have a saved record and cannot own a next step.
struct ReviewWrapUp: View {
    @ObservedObject var store: SessionStore
    let sessions: [DaySession]
    @State private var confirmDiscard = false

    private var lastWork: SessionRecord? {
        let index = store.currentContinuationIndex
        let moment = store.now()
        return sessions.lazy
            .filter { $0.workType.countsAsFocus }
            .flatMap(\.recordIDs)
            .compactMap { index.completedWork($0, now: moment) }
            .max { $0.end < $1.end }
    }

    var body: some View {
        if let record = lastWork {
            let name = record.workType.sessionTitle(named: record.name)
            let editing = store.expandedNoteEditorIDs.contains(record.id)
            let requestClose: () -> Void = {
                if !store.cancelNoteEditing(for: record.id) { confirmDiscard = true }
            }
            let expansion = Binding<Bool>(
                get: { store.expandedNoteEditorIDs.contains(record.id) },
                set: { open in
                    if open { store.beginNoteEditing(for: record.id) }
                    else { requestClose() }
                })
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Text("Where you left off")
                    .font(Tokens.Typography.heading)
                    .accessibilityAddTraits(.isHeader)
                Text("\(name) · \(Tokens.timeRange(record.start, record.end))")
                    .foregroundStyle(StoryStyle.supportingInk)
                    .font(Tokens.Typography.body)
                    .fixedSize(horizontal: false, vertical: true)
                StoryDisclosure(title: "Record an accomplishment in this session’s note",
                                isExpanded: expansion) {
                    if editing { SessionNoteEditor(store: store, recordID: record.id).id(record.id) }
                }
                NextStepControl(store: store, recordID: record.id, title: name, compact: true)
                    .id(record.id)
            }
            .transformPreference(OpenInlineFormKey.self) { form in
                if editing && form == nil {
                    form = OpenInlineForm(name: "Session note", cancel: requestClose)
                }
            }
            .confirmationDialog("Discard your unsaved note changes?", isPresented: $confirmDiscard) {
                Button("Discard changes", role: .destructive) {
                    store.cancelNoteEditing(for: record.id, discardingChanges: true)
                }
                Button("Keep editing", role: .cancel) {}
            }
            .onChange(of: record.id) { confirmDiscard = false }
        }
    }
}
