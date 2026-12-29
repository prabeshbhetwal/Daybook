import SwiftUI

/// The compact strip and the menu-bar hero offer the same explicit actions.
/// Neither showing a reminder nor entering the editor touches the Start field.
struct FocusNextSteps: View {
    @ObservedObject var store: SessionStore
    let surface: ParkCaptureSurface
    let compact: Bool

    var body: some View {
        if store.isIdle, !store.automationWaits, !store.visibleParkedWork(on: surface).isEmpty {
            ParkedWorkCard(store: store, surface: surface, compact: compact)
        }
        if let record = store.nextStepPrompt {
            NextStepControl(store: store, recordID: record.id, title: record.workType.sessionTitle(named: record.name),
                            prompt: true, compact: compact)
                .id(record.id)
        }
        if let offer = store.focusNextStep {
            NextStepControl(store: store, recordID: offer.source.id,
                            title: offer.source.workType.sessionTitle(named: offer.source.name),
                            offer: offer, compact: compact)
                .id(offer.source.id)
        }
    }
}

/// Drafts stay with the surface that opened them (`InlineDrafts`). Another one
/// sees only the last successful save. The text is never a tooltip or an
/// announcement.
struct NextStepControl: View {
    @ObservedObject var store: SessionStore
    let recordID: UUID
    let title: String
    var prompt = false
    var offer: FocusNextStep?
    var compact = false

    @ObservedObject private var draft: NextStepDraft
    @FocusState private var fieldFocused: Bool
    @FocusState private var buttonFocused: Bool

    init(store: SessionStore, recordID: UUID, title: String, prompt: Bool = false,
         offer: FocusNextStep? = nil, compact: Bool = false) {
        self.store = store
        self.recordID = recordID
        self.title = title
        self.prompt = prompt
        self.offer = offer
        self.compact = compact
        draft = store.inlineDrafts.nextStep(NextStepPlace(recordID: recordID, isPrompt: prompt,
                                                          isOffer: offer != nil, compact: compact))
    }

    private var saved: SessionNextStep? { store.sessionMetadata(for: recordID)?.nextStep }
    private var isSession: Bool { !prompt && offer == nil }
    private var isBlank: Bool { draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            if store.sessionMetadata(for: recordID)?.hasUnreadableNextStep == true {
                Text("Daybook couldn't read this next step. The original data was kept.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if draft.isOpen {
                editor
            } else if let step = saved {
                let layout = compact
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: Tokens.Space.xs))
                    : AnyLayout(HStackLayout(spacing: Tokens.Space.m))
                let prefix = step.isParked ? "Parked" : "Next step"
                let state = step.completedAt != nil ? " · Completed" : step.dismissed ? " · Dismissed" : ""
                let fitReason = offer.flatMap {
                    BeforeMeetingPresentation.nextStepFitReason(card: store.beforeMeetingCard, featured: $0)
                }
                layout {
                    VStack(alignment: .leading, spacing: 2.zoomed) {
                        HStack(spacing: 0) {
                            Text(verbatim: "\(prefix) · \(title)\(state)")
                                .lineLimit(1)
                            if let fitReason {
                                Text(verbatim: " · \(fitReason)")
                                    .fixedSize()
                            }
                        }
                        .font(Tokens.Typography.label)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityElement(children: .combine)
                        if step.hasText {
                            Text(verbatim: step.text)
                                .font(Tokens.Typography.body)
                                .lineLimit(isSession ? nil : 2)
                                .fixedSize(horizontal: false, vertical: true)
                                .privacySensitive()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    ChipFlow(spacing: Tokens.Space.m) {
                        if let offer {
                            Button(offer.action.rawValue) { store.startFromNextStep(offer) }
                                .buttonStyle(StoryActionStyle(tint: StoryStyle.ink(.blue)))
                                .accessibilityLabel("\(offer.action.rawValue) \(title)")
                                .accessibilityHint(offer.action == .continueThread
                                    ? "Adds a stretch to the same session from now"
                                    : "Starts a new session from now")
                                .help(ContinuationPolicy.explanation)
                        }
                        editButton
                        if !step.dismissed {
                            IconButton(systemImage: "xmark", help: "Hide from Focus and keep on the session",
                                       label: "Dismiss next step for \(title)") {
                                commit(.dismiss, expecting: step)
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: Tokens.Space.m) {
                    editButton
                    if prompt {
                        Text(verbatim: title)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        IconButton(systemImage: "xmark", help: "Dismiss without adding a next step",
                                   label: "Dismiss next step prompt") {
                            store.dismissNextStepPrompt(for: recordID)
                        }
                    }
                }
            }
            if let message = draft.error {
                Text(message)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .preference(key: OpenInlineFormKey.self,
                    value: draft.isOpen ? OpenInlineForm(name: "Next step", cancel: finish) : nil)
        .announcesChanges(to: draft.error)
        .disabled(store.hasUnresolvedAwayDecision)
        .confirmationDialog("Clear this next step?", isPresented: $draft.confirmingClear) {
            Button("Clear Next Step", role: .destructive) { commit(.clear, expecting: draft.original) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The session and its notes will stay.")
        }
    }

    private var editButton: some View {
        Button(saved == nil ? "Add Next Step" : "Edit") {
            draft.original = saved
            draft.text = saved?.text ?? ""
            draft.error = nil
            store.openForms.track(draft)
            draft.isOpen = true
        }
        .buttonStyle(StoryLinkStyle())
        .focused($buttonFocused)
        .accessibilityLabel(saved == nil ? "Add next step for \(title)" : "Edit next step for \(title)")
        .help("Save a reminder for Focus and the menu bar, separate from session notes")
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text(verbatim: "Next step for \(title)")
                .font(Tokens.Typography.label)
                .lineLimit(2)
            TextField("Where will you pick up?", text: $draft.text)
                .textFieldStyle(.roundedBorder)
                .font(Tokens.Typography.body)
                .privacySensitive()
                .focused($fieldFocused)
                .accessibilityLabel("Next step")
                .accessibilityHint("Return saves. Escape cancels.")
                .onSubmit { save() }
                .submitScope()
                .onAppear {
                    DispatchQueue.main.async {
                        if draft.isOpen && !store.hasUnresolvedAwayDecision { fieldFocused = true }
                    }
                }
            Text(store.currentContinuationIndex.latestWork(recordID, now: store.now()) == nil
                 ? "Kept on this session. A later stretch takes priority in Focus."
                 : "Shown in Focus and the menu bar until you dismiss it or finish another stretch of this activity.")
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            ChipFlow(spacing: Tokens.Space.m) {
                Button("Save", action: save)
                    .buttonStyle(StoryActionStyle(tint: StoryStyle.ink(.blue)))
                    .disabled(isBlank)
                    .accessibilityLabel("Save next step")
                Button("Cancel", action: finish)
                    .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                if draft.original != nil {
                    Button("Clear…") { draft.confirmingClear = true }
                        .buttonStyle(StoryLinkStyle(tint: Tokens.Colour.danger))
                        .accessibilityLabel("Clear next step")
                }
            }
        }
        .onExitCommand(perform: finish)
    }

    private func save() {
        guard draft.isOpen, !isBlank else { return }
        commit(.save(draft.text), expecting: draft.original)
    }

    private func commit(_ change: NextStepChange, expecting original: SessionNextStep?) {
        switch store.changeNextStep(change, for: recordID, expecting: original) {
        case .saved: finish()
        case .failed(let message): draft.error = message
        }
    }

    private func finish() {
        draft.close()
        DispatchQueue.main.async {
            if !draft.isOpen && !store.hasUnresolvedAwayDecision { buttonFocused = true }
        }
    }
}
