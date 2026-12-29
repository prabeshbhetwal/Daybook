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

/// "First thing tomorrow" text being written in Day Review, keyed by the
/// reviewed day so midnight cannot detach it and quit handling can save it.
final class TomorrowIntentionDraft: ObservableObject, FormDraft {
    let reviewedDay: Date
    @Published var isLoaded = false
    @Published var text = ""
    @Published var error = ""
    @Published var savedNotice = false
    var savedText = ""

    init(reviewedDay: Date) {
        self.reviewedDay = reviewedDay
    }

    var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isDirty: Bool { isLoaded && trimmedText != savedText }

    var isOpen: Bool { isDirty }

    /// Changed text (including an intentional blank clear) that a quit save
    /// still needs to write.
    var unsavedText: String? {
        guard isDirty else { return nil }
        return trimmedText
    }

    func syncIfClean(saved: String) {
        guard !isLoaded || !isDirty else { return }
        savedText = saved
        text = saved
        isLoaded = true
    }

    func edit(_ value: String, in store: SessionStore) {
        isLoaded = true
        text = value
        error = ""
        savedNotice = false
        store.openForms.track(self)
    }

    func markSaved(_ cleaned: String) {
        isLoaded = true
        savedText = cleaned
        text = cleaned
        error = ""
        savedNotice = true
    }

    func resetToSaved(_ saved: String) {
        isLoaded = true
        savedText = saved
        text = saved
        error = ""
        savedNotice = false
    }
}

/// Text being written in a row of the day. The store keeps it, not the row, so
/// closing the card, ending the session, changing page or passing midnight
/// cannot take it away.
final class InlineDrafts {
    private var renames: [UUID: RenameDraft] = [:]
    private var breakNames: [UUID: BreakNameDraft] = [:]
    private(set) var nextSteps: [NextStepPlace: NextStepDraft] = [:]
    private(set) var tomorrowIntentions: [CalendarDay: TomorrowIntentionDraft] = [:]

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

    func tomorrowIntention(for day: Date, calendar: Calendar) -> TomorrowIntentionDraft {
        let key = CalendarDay(day, calendar: calendar)
        if let draft = tomorrowIntentions[key] { return draft }
        let draft = TomorrowIntentionDraft(reviewedDay: calendar.startOfDay(for: day))
        tomorrowIntentions[key] = draft
        return draft
    }

    /// Discards unsaved drafts for target days earlier than `target`, and syncs
    /// any draft for `target` itself so saving a reminder clears stale drafts.
    func clearTomorrowIntentionDrafts(through target: CalendarDay, savedForTarget: String, calendar: Calendar) {
        for (key, draft) in tomorrowIntentions {
            guard let draftTarget = FinishLine.nextDay(after: draft.reviewedDay, calendar: calendar),
                  draftTarget <= target else { continue }
            if draftTarget < target {
                draft.isLoaded = false
                draft.error = ""
                tomorrowIntentions.removeValue(forKey: key)
            } else {
                draft.resetToSaved(savedForTarget)
            }
        }
    }

    /// Whether a session's card holds an editor that is still open, so the
    /// card opens itself rather than hiding the words.
    func isWriting(sessionID: UUID, recordIDs: [UUID]) -> Bool {
        renames[sessionID]?.isEditing == true
            || recordIDs.contains { nextSteps[NextStepPlace(recordID: $0)]?.isOpen == true }
    }
}
