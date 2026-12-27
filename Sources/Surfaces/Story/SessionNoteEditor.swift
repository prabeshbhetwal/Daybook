import SwiftUI
import AppKit

final class SessionNoteEditorState: ObservableObject {
    /// The destructive action belongs to one request regardless of when
    /// SwiftUI resets the dialog's presentation flag.
    struct DeleteRequest {
        fileprivate let id = UUID()
        fileprivate let recordID: UUID
        fileprivate let saved: String
        fileprivate let draft: String
    }

    @Published var confirmsDiscard = false
    @Published var confirmsDelete = false
    private(set) var pendingDelete: DeleteRequest?
    /// The note as it stood when the first words arrived (not when the button
    /// was pressed: permission can take a while); the transcript is added
    /// after it, not typed over it, and a note typed into since is left alone.
    var dictatedNote: DictationNote?

    /// First click on Delete asks for explicit confirmation rather than
    /// deleting a saved note on a single accidental click.
    func requestDelete(for recordID: UUID, in store: SessionStore) {
        guard let saved = store.sessionMetadata(for: recordID)?.note else {
            cancelDelete()
            return
        }
        confirmsDiscard = false
        pendingDelete = DeleteRequest(recordID: recordID, saved: saved, draft: store.noteDraft(for: recordID))
        confirmsDelete = true
    }

    /// Saves the note draft, routing a cleared or whitespace-only draft on an
    /// existing saved note through the delete confirmation dialog so Save and
    /// Command-Return cannot bypass explicit deletion confirmation.
    @discardableResult
    func requestSave(for recordID: UUID, in store: SessionStore) -> Bool {
        let hasSavedNote = store.sessionMetadata(for: recordID)?.note != nil
        let isBlankDraft = store.noteDraft(for: recordID)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasSavedNote && isBlankDraft {
            requestDelete(for: recordID, in: store)
            return false
        }
        cancelDelete()
        confirmsDiscard = false
        return store.saveNote(for: recordID)
    }

    /// Cancels a pending delete confirmation, leaving both the saved note and
    /// any in-progress draft text untouched.
    func cancelDelete() {
        pendingDelete = nil
        confirmsDelete = false
    }

    /// Consume the exact request once. A stale dialog cannot erase later edits.
    @discardableResult
    func confirmDelete(_ request: DeleteRequest?, in store: SessionStore) -> Bool {
        guard let request, pendingDelete?.id == request.id else { return false }
        cancelDelete()
        let recordID = request.recordID
        guard store.expandedNoteEditorIDs.contains(recordID),
              store.sessionMetadata(for: recordID)?.note == request.saved,
              store.noteDraft(for: recordID) == request.draft else { return false }
        store.setNoteDraft("", for: recordID)
        if store.saveNote(for: recordID) {
            Announcement.post("Note deleted")
            return true
        } else {
            store.setNoteDraft(request.draft, for: recordID)
            return false
        }
    }

    /// Attempts to cancel editing; opens the discard confirmation when the
    /// draft differs from the saved note.
    @discardableResult
    func requestCancel(for recordID: UUID, in store: SessionStore) -> Bool {
        cancelDelete()
        if store.cancelNoteEditing(for: recordID) {
            confirmsDiscard = false
            return true
        }
        confirmsDiscard = true
        return false
    }

    /// Discards unsaved note edits after the user confirms.
    @discardableResult
    func confirmDiscard(for recordID: UUID, in store: SessionStore) -> Bool {
        confirmsDiscard = false
        return store.cancelNoteEditing(for: recordID, discardingChanges: true)
    }
}

/// A record-scoped plain-text editor. Draft ownership remains in SessionStore,
/// so collapsing the row or navigating away cannot silently erase the text.
struct SessionNoteEditor: View {
    private enum Field: Hashable { case editor, save, cancel, delete, dictate }

    @ObservedObject var store: SessionStore
    let recordID: UUID
    @FocusState private var focus: Field?
    @StateObject private var state = SessionNoteEditorState()
    @StateObject private var dictation = SpeechDictation()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasFocus: Bool { focus != nil }
    private var hasSavedNote: Bool { store.sessionMetadata(for: recordID)?.note != nil }

    private var draft: Binding<String> {
        Binding(get: { store.noteDraft(for: recordID) },
                set: { store.setNoteDraft($0, for: recordID) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: draft)
                    .font(Tokens.Typography.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 64.zoomed, maxHeight: 112.zoomed)
                    .focused($focus, equals: .editor)
                    .accessibilityLabel("Session note")
                if draft.wrappedValue.isEmpty {
                    Text("Add a note…")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .padding(.top, 2.zoomed)
                        .padding(.leading, 5.zoomed)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(Tokens.Space.xs)
            .background(StoryStyle.canvas,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
                .strokeBorder(focus == .editor ? StoryStyle.action : Tokens.Colour.line,
                              lineWidth: focus == .editor ? 1.5.zoomed : 1))
            if let error = store.noteError(for: recordID) {
                Text(error).font(Tokens.Typography.body).foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = dictation.status.message {
                Label(message, systemImage: "mic.slash.fill")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Dictation error: \(message)")
                if let settings = dictation.status.privacySettings {
                    Button("Open Privacy Settings") { NSWorkspace.shared.open(settings) }
                        .buttonStyle(StoryLinkStyle())
                }
            }
            HStack(spacing: Tokens.Space.s) {
                saveButton
                cancelButton
                if hasSavedNote { deleteButton }
                Spacer(minLength: Tokens.Space.s)
                dictateButton
            }
            .confirmationDialog("Delete this note?", isPresented: $state.confirmsDelete,
                                titleVisibility: .visible, presenting: state.pendingDelete) { request in
                Button("Delete Note", role: .destructive) {
                    _ = state.confirmDelete(request, in: store)
                }
                Button("Keep Note", role: .cancel) {
                    state.cancelDelete()
                }
            } message: { _ in
                Text("This removes the saved note from this session.")
            }
        }
        .announcesChanges(to: store.noteError(for: recordID))
        .announcesChanges(to: dictation.status.message.map { "Dictation error: \($0)" })
        .onAppear {
            DispatchQueue.main.async { focus = .editor }
        }
        .onChange(of: hasFocus) { _, focused in
            if focused { store.focusedNoteEditorID = recordID }
            else if store.focusedNoteEditorID == recordID { store.focusedNoteEditorID = nil }
        }
        .onExitCommand { if hasFocus { cancel() } }
        .confirmationDialog("Discard unsaved note?", isPresented: $state.confirmsDiscard) {
            Button("Discard", role: .destructive) {
                dictation.stop()
                _ = state.confirmDiscard(for: recordID, in: store)
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("This note has not been saved.")
        }
    }

    private var dictateHelp: String {
        if !dictation.isSupported {
            return "Speech recognition is not available for your language on this Mac. Type the note instead."
        }
        if dictation.status == .requesting {
            return "Waiting for speech recognition permission…"
        }
        return dictation.isListening ? "Stop dictating" : "Dictate this note. Press again to stop."
    }

    /// One button that listens or stops. Words land in the note as they are
    /// recognised, after whatever was already written.
    private var dictateButton: some View {
        Button {
            focus = .editor
            if dictation.isBusy {
                dictation.stop()
            } else {
                state.dictatedNote = nil
                dictation.start()
            }
        } label: {
            HStack(spacing: Tokens.Space.xs) {
                if dictation.isListening {
                    Circle()
                        .fill(Tokens.Colour.danger)
                        .frame(width: 7.zoomed, height: 7.zoomed)
                        .modifier(ListeningPulse(reduceMotion: reduceMotion))
                }
                Label(dictation.isListening ? "Stop" : dictation.status == .requesting ? "Starting…" : "Dictate",
                      systemImage: dictation.isListening ? "stop.fill" : "mic.fill")
                    .labelStyle(.titleAndIcon)
            }
        }
        .buttonStyle(StoryActionStyle(tint: dictation.isListening ? Tokens.Colour.danger : nil))
        .focused($focus, equals: .dictate)
        .disabled(!dictation.isSupported || dictation.status == .requesting)
        .help(dictateHelp)
        .accessibilityLabel(dictation.isListening ? "Stop dictating" : "Dictate note")
        .animation(Tokens.Motion.animation(Tokens.Motion.swap, reduceMotion: reduceMotion),
                   value: dictation.isListening)
        .onChange(of: dictation.transcript) { _, transcript in
            guard dictation.isListening else { return }
            // Typed into while listening: the reader's text stands, and the
            // words that would have gone over it end the dictation instead.
            var dictated = state.dictatedNote ?? DictationNote(startingFrom: draft.wrappedValue)
            guard let note = dictated.applying(transcript, to: draft.wrappedValue) else {
                dictation.stop()
                return
            }
            state.dictatedNote = dictated
            store.setNoteDraft(note, for: recordID)
        }
        .onDisappear { dictation.stop() }
    }

    @ViewBuilder private var saveButton: some View {
        if hasFocus {
            Button("Save", action: save)
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                .focused($focus, equals: .save)
                .help("Save note (⌘↩)")
        } else {
            Button("Save", action: save)
                .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                .focused($focus, equals: .save)
                .help("Save note (⌘↩)")
        }
    }

    /// Escape cancels, as Command-Return saves, only in the editor that has
    /// focus: two open notes must not both answer the one key.
    @ViewBuilder private var cancelButton: some View {
        if hasFocus {
            Button("Cancel", action: cancel)
                .keyboardShortcut(.cancelAction)
                .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                .focused($focus, equals: .cancel)
                .help("Cancel editing (Esc)")
        } else {
            Button("Cancel", action: cancel)
                .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                .focused($focus, equals: .cancel)
                .help("Cancel editing (Esc)")
        }
    }

    private var deleteButton: some View {
        Button("Delete", role: .destructive) {
            dictation.stop()
            state.requestDelete(for: recordID, in: store)
        }
        .buttonStyle(StoryLinkStyle(tint: Tokens.Colour.danger))
        .focused($focus, equals: .delete)
        .help("Remove this note")
        .accessibilityLabel("Delete note")
    }

    private func save() {
        if state.requestSave(for: recordID, in: store) || state.confirmsDelete {
            dictation.stop()
        }
    }

    private func cancel() {
        _ = state.requestCancel(for: recordID, in: store)
    }
}

/// A soft breathing dot while the microphone is open. Still under Reduce
/// Motion; the red alone says it.
private struct ListeningPulse: ViewModifier {
    let reduceMotion: Bool
    @StateObject private var phase = BoolBox()

    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion || !phase.value ? 1 : 0.35)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                       value: phase.value)
            .onAppear { phase.value = true }
    }
}
