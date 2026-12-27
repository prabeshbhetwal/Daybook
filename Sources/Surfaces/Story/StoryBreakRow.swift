import SwiftUI

private final class BreakChangeDraft: ObservableObject {
    @Published var confirming = false
    var decision: UserDecision = .continueSession
    var target: SessionRecord?
    var original: SessionRecord?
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

/// Every recorded break, one row, whichever way it was recorded: its name and
/// length, a way to name it, a way to change how it counts, and Undo when the
/// break was an answer to the away question. Rest is not work, so it is a
/// quiet row rather than a card, and never coloured like a session.
///
/// A break the away question recorded is changed by re-answering that
/// question: counted into the session the absence interrupted, or left
/// uncounted. Any other break is reclassified in place, into any of its
/// day's sessions, with the real break kept as the reversible before-state.
///
/// The store publishes every second while anything is live, and a menu whose
/// view is redrawn while it is open loses the item under the pointer. So the
/// store is held, not observed, and the row redraws only when what it shows
/// changes. Place it with `.equatable()`.
struct StoryBreakRow: View, Equatable {
    let store: SessionStore
    let rest: RestEntry
    /// The away answer that recorded this break, when it was one.
    let receipt: AwayDecisionReceipt?
    /// The archive's revision, so the targets and names follow a change to it.
    let archiveRevision: Int
    /// The category catalogue revision, so category renames redraw the reclassification menu.
    let catalogueGeneration: UInt64
    let isBlocked: Bool
    let canUndo: Bool
    /// The rename this row can undo, for a break no away answer recorded.
    let renameUndoID: UUID?
    @StateObject private var draft = BreakChangeDraft()
    @StateObject private var dontAsk = DontAskAgain(.changeBreak)
    @Environment(\.confirmationPolicy) private var confirmations
    @StateObject private var nameDraft = BreakNameDraft()
    @FocusState private var nameFocused: Bool
    @FocusState private var nameButtonFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.focusInterfaceDensity) private var density

    init(store: SessionStore, rest: RestEntry, receipt: AwayDecisionReceipt? = nil) {
        self.store = store
        self.rest = rest
        self.receipt = receipt
        archiveRevision = store.evidenceRevision.sessions
        catalogueGeneration = store.evidenceRevision.catalogue
        isBlocked = store.hasUnresolvedAwayDecision
        canUndo = receipt.map { store.engine.canUndoAwayDecision(expectedID: $0.id) } ?? false
        renameUndoID = receipt == nil ? store.breakRenameCorrectionID(recordID: rest.id) : nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store && lhs.rest == rhs.rest && lhs.receipt == rhs.receipt
            && lhs.archiveRevision == rhs.archiveRevision
            && lhs.catalogueGeneration == rhs.catalogueGeneration
            && lhs.isBlocked == rhs.isBlocked
            && lhs.canUndo == rhs.canUndo
            && lhs.renameUndoID == rhs.renameUndoID
    }

    /// The second line: when it happened and what it counts as.
    static func detail(_ rest: RestEntry) -> String {
        Tokens.timeRange(rest.start, rest.end) + " · Not counted as focus"
    }

    /// What VoiceOver reads. An unnamed break is already called one; only a
    /// name the user gave is worth putting before the explanation.
    static func label(_ name: String) -> String {
        name.allSatisfy(\.isWhitespace) || name == "Break"
            ? "Recorded break, not counted as focus"
            : "\(name) · recorded break, not counted as focus"
    }

    /// The name the user gave, or nil while it is the default.
    private var name: String? {
        let trimmed = rest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "Break" ? nil : trimmed
    }

    private var canName: Bool {
        receipt.map(store.canNameBreak(for:)) ?? (store.legacyBreakRecord(id: rest.id) != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text(name ?? "Break")
                        .font(Tokens.Typography.label)
                        .lineLimit(2)
                    Text(Self.detail(rest))
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Tokens.Space.s)
                // Before the length, which ends in the column every row's does;
                // held in, so their click areas do not push the title down.
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
                    if canName, !nameDraft.isEditing { nameButton }
                    changeMenu
                    if receipt != nil { undoButton }
                    if let renameUndoID, !nameDraft.isEditing { renameUndoButton(renameUndoID) }
                }
                .fixedSize()
                .padding(.vertical, -Tokens.Space.s)
                StoryRowDuration(text: Tokens.preciseDuration(rest.length))
            }
            if nameDraft.isEditing {
                nameField
                    .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
            }
        }
        .padding(StoryStyle.entryInsets(for: density))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.quietCard,
                    in: RoundedRectangle(cornerRadius: StoryStyle.entryRadius, style: .continuous))
        .contextMenu { breakContextMenu }
        .onExitCommand { if nameDraft.isEditing { closeNameField() } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(Self.label(rest.name)), \(Tokens.spent(rest.length)), "
                            + Tokens.timeRange(rest.start, rest.end))
        .confirmationDialog("Change this recorded stretch?", isPresented: $draft.confirming,
                            titleVisibility: .visible) {
            Button(draft.decision == .mergeTime ? "Count as Focus" : "Leave Uncounted") {
                perform()
                dontAsk.confirm(confirmations)
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(scopeMessage)
        }
        .dialogSuppressionToggle("Don't ask again", isSuppressed: dontAsk.tick(confirmations))
    }

    // MARK: - Name

    private var nameButton: some View {
        Button(name == nil ? "Name It" : "Rename") {
            withAnimation(Tokens.Motion.animation(Tokens.Motion.reveal, reduceMotion: reduceMotion)) {
                nameDraft.begin(with: name ?? "", in: store)
            }
        }
        .buttonStyle(StoryLinkStyle())
        .font(Tokens.Typography.label)
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
        .disabled(isBlocked)
        .help(isBlocked ? StoryDecisionRow.awayQuestionFirst : "")
        .accessibilityLabel(name == nil ? "Name this break" : "Rename \(name ?? "this break")")
        .focused($nameButtonFocused)
    }

    /// The away prompt's own field, for a break that was answered without it.
    private var nameField: some View {
        let isBlank = nameDraft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.s) {
                Image(systemName: "pencil.line")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
                TextField("Name the break: dinner, a walk", text: $nameDraft.text)
                    .textFieldStyle(.plain)
                    .font(Tokens.Typography.body)
                    .onChange(of: nameDraft.text) { nameDraft.error = nil }
                    .onSubmit(saveName)
                    .focused($nameFocused)
                    .onAppear {
                        // The field must be installed before it can take focus;
                        // the "Name it" button that had it has just gone.
                        DispatchQueue.main.async {
                            if nameDraft.isEditing { nameFocused = true }
                        }
                    }
                    .accessibilityLabel("Break name")
                ZStack {
                    Button("Save", action: saveName)
                        .buttonStyle(StoryLinkStyle())
                        .disabled(isBlank)
                }
                .padding(.leading, Tokens.Space.s)
                .help(isBlank ? "Enter a break name first" : "Save break name")
                Button("Cancel", action: closeNameField)
                    .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                    .padding(.leading, Tokens.Space.s)
                    .help("Discard changes (Esc)")
            }
            .padding(.horizontal, Tokens.Space.m)
            .frame(minHeight: 30.zoomed)
            .background(StoryStyle.canvas,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
                .strokeBorder(nameFocused ? StoryStyle.action : Tokens.Colour.line,
                              lineWidth: nameFocused ? 1.5.zoomed : 1))
            if let error = nameDraft.error {
                Text(error)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func saveName() {
        let text = nameDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let saved = receipt.map { store.nameBreak(for: $0, to: text) }
            ?? store.renameBreak(recordID: rest.id, to: text)
        if saved || text == name {
            closeNameField()
        } else {
            nameDraft.error = store.correctionError ?? "Could not save break name."
        }
    }

    /// Focus goes back to the button that opened the field, so a keyboard
    /// reader is not dropped at the top of the window.
    private func closeNameField() {
        nameFocused = false
        nameDraft.error = nil
        nameDraft.isEditing = false
        DispatchQueue.main.async { nameButtonFocused = true }
    }

    // MARK: - Change how it counts

    @ViewBuilder private var changeMenuItems: some View {
        Button("Leave Uncounted") { choose(.continueSession) }
        if let receipt {
            Button("Count as Focus in \(receipt.name.allSatisfy(\.isWhitespace) ? "Unnamed session" : receipt.name) · "
                   + receipt.workType.displayName) {
                choose(.mergeTime)
            }
        } else {
            let targets = store.legacyFocusTargets(for: rest)
            if targets.isEmpty {
                Text("No focus session was recorded on this day.")
                Text("You can still leave this stretch uncounted.")
            } else {
                Menu("Count as Focus in…") {
                    ForEach(targets) { record in
                        Button(SessionStore.legacyFocusTargetLabel(record)) {
                            choose(.mergeTime, target: record)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var breakContextMenu: some View {
        if canName, !nameDraft.isEditing {
            Button(name == nil ? "Name It…" : "Rename…") {
                withAnimation(Tokens.Motion.animation(Tokens.Motion.reveal, reduceMotion: reduceMotion)) {
                    nameDraft.begin(with: name ?? "", in: store)
                }
            }
            .disabled(isBlocked)
            Divider()
        }
        changeMenuItems
            .disabled(isBlocked)
        if let receipt {
            Divider()
            Button("Undo") { store.undoAwayDecision(expectedID: receipt.id) }
                .disabled(!canUndo)
        }
        if let renameUndoID {
            Divider()
            Button("Undo Rename") { store.undoCorrection(expectedID: renameUndoID) }
                .disabled(isBlocked)
        }
    }

    private var changeMenu: some View {
        Menu {
            changeMenuItems
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(Tokens.Typography.control)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(StoryStyle.supportingInk)
                .frame(width: AccessibilityMetrics.minimumTargetSize,
                       height: AccessibilityMetrics.minimumTargetSize)
                .hoverHighlight(cornerRadius: Tokens.Radius.well)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isBlocked)
        .help(isBlocked ? StoryDecisionRow.awayQuestionFirst : "Change How This Counts")
        .accessibilityLabel(name.map { "Change how \($0) counts" } ?? "Change how this break counts")
        .accessibilityHint(isBlocked ? StoryDecisionRow.awayQuestionFirst : "")
    }

    private func choose(_ decision: UserDecision, target: SessionRecord? = nil) {
        draft.decision = decision
        draft.target = target
        draft.original = store.legacyBreakRecord(id: rest.id)
        // Undo reverses either answer, so the reader may have turned the
        // question off.
        if confirmations.asks(.changeBreak) {
            dontAsk.reset()
            draft.confirming = true
        } else {
            perform()
        }
    }

    private func perform() {
        if let receipt {
            store.changeBreak(receipt, to: draft.decision)
        } else {
            store.reclassifyLegacyBreak(recordID: rest.id, decision: draft.decision, focusTargetID: draft.target?.id,
                                        expectedRecord: draft.original, expectedTarget: draft.target)
        }
    }

    private var scopeMessage: String {
        guard let record = store.legacyBreakRecord(id: rest.id) else { return "This record is no longer available. Reopen the day to see what is there now." }
        let full = receipt?.range ?? DateInterval(start: record.start, end: record.end)
        var text = "Changes the full \(Tokens.preciseDuration(full.duration)) recorded stretch. "
        if draft.decision == .mergeTime {
            let sessionName = draft.target?.name ?? receipt?.name ?? ""
            if let type = draft.target?.workType ?? receipt?.workType {
                text += "Count it in \(sessionName.isEmpty ? "the unnamed session" : sessionName) "
                    + "as \(type.displayName). "
            }
        } else { text += "Its break label will be removed, with no focus time added. " }
        if let note = StoryDecisionScope.note(visible: DateInterval(start: rest.start, end: rest.end), full: full) {
            text += note + " "
        }
        let undo = receipt == nil ? "Undo restores the original recorded break."
            : "Undo reopens the question for this stretch, where you can call it a break again."
        return text + undo + " Recorded app use is unchanged."
    }

    // MARK: - Undo

    private func renameUndoButton(_ id: UUID) -> some View {
        Button("Undo") { store.undoCorrection(expectedID: id) }
            .buttonStyle(StoryLinkStyle())
            .font(Tokens.Typography.label)
            .frame(minWidth: 36.zoomed, minHeight: AccessibilityMetrics.minimumTargetSize)
            .disabled(isBlocked)
            .help(isBlocked ? StoryDecisionRow.awayQuestionFirst : "Undo the new name")
            .accessibilityLabel("Undo renaming this break")
    }

    private var undoButton: some View {
        Button("Undo") {
            if let receipt { store.undoAwayDecision(expectedID: receipt.id) }
        }
        .buttonStyle(StoryLinkStyle())
        .font(Tokens.Typography.label)
        .foregroundStyle(StoryStyle.action)
        .frame(minWidth: 36.zoomed, minHeight: AccessibilityMetrics.minimumTargetSize)
        .disabled(!canUndo)
        .help(canUndo ? "" : StoryDecisionRow.awayQuestionFirst)
        .accessibilityLabel("Undo recorded as a break")
        .accessibilityHint(canUndo ? "Reopens the question for this stretch; later work is unchanged."
                           : StoryDecisionRow.awayQuestionFirst)
    }
}
