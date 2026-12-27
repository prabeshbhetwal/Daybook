import Foundation

/// A session's name being written in its card.
final class RenameDraft: ObservableObject, FormDraft {
    @Published var isEditing = false
    @Published var text = ""
    @Published var error = ""
    /// A category picked in the open editor, which is saved as it is picked.
    @Published var appliedCategory = false
    /// The name the editor opened on. A save writes only what was typed here,
    /// so an editor left open never puts an old name back over a newer one.
    private(set) var original = ""

    /// Only typed text is lost by a relaunch; an editor opened and left is not.
    var isOpen: Bool { isEditing && text != original }

    func begin(with name: String) {
        original = name
        text = name
        error = ""
        appliedCategory = false
        isEditing = true
    }

    func close() {
        isEditing = false
        error = ""
        appliedCategory = false
    }
}

/// A break's name being written. A relaunch would lose it, so an update's
/// countdown waits while the field is open, as it does for a note.
final class BreakNameDraft: ObservableObject, FormDraft {
    @Published var isEditing = false
    @Published var text = ""
    @Published var error: String?

    var isOpen: Bool { isEditing }

    func begin(with name: String, in store: SessionStore) {
        store.openForms.track(self)
        text = name
        error = nil
        isEditing = true
    }
}

/// A next step being written.
final class NextStepDraft: ObservableObject, FormDraft {
    @Published var isOpen = false
    @Published var text = ""
    @Published var error: String?
    @Published var confirmingClear = false
    /// The saved step the editor opened on; a save is refused if it changed.
    var original: SessionNextStep?

    /// Typed words that a save would still have to write.
    var unsavedText: String? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return isOpen && !typed.isEmpty && typed != original?.text ? typed : nil
    }

    func close() {
        isOpen = false
        text = ""
        original = nil
        error = nil
    }
}

/// Where a next step is being written. Each surface keeps its own draft, so
/// another one shows only what was last saved.
struct NextStepPlace: Hashable {
    let recordID: UUID
    var isPrompt = false
    var isOffer = false
    var compact = false
}

/// Text being written in a row of the day. The store keeps it, not the row, so
/// closing the card, ending the session, changing page or passing midnight
/// cannot take it away.
final class InlineDrafts {
    private var renames: [UUID: RenameDraft] = [:]
    private var breakNames: [UUID: BreakNameDraft] = [:]
    private(set) var nextSteps: [NextStepPlace: NextStepDraft] = [:]

    func rename(_ sessionID: UUID) -> RenameDraft {
        if let draft = renames[sessionID] { return draft }
        let draft = RenameDraft()
        renames[sessionID] = draft
        return draft
    }

    func breakName(_ recordID: UUID) -> BreakNameDraft {
        if let draft = breakNames[recordID] { return draft }
        let draft = BreakNameDraft()
        breakNames[recordID] = draft
        return draft
    }

    func nextStep(_ place: NextStepPlace) -> NextStepDraft {
        if let draft = nextSteps[place] { return draft }
        let draft = NextStepDraft()
        nextSteps[place] = draft
        return draft
    }

    /// Whether a session's card holds an editor that is still open, so the
    /// card opens itself rather than hiding the words.
    func isWriting(sessionID: UUID, recordIDs: [UUID]) -> Bool {
        renames[sessionID]?.isEditing == true
            || recordIDs.contains { nextSteps[NextStepPlace(recordID: $0)]?.isOpen == true }
    }
}
