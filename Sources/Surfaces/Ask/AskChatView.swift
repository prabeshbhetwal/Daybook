import AppKit
import SwiftUI

/// Ask Daybook as a conversation: the transcript, and under it the composer.
/// The view only shows `AskModel`'s state and hands what is typed to
/// `model.ask`; a lookup can start nowhere else. The sheet and the side panel
/// both show it.
struct AskChatView: View {
    @ObservedObject var model: AskModel
    /// What a source, in the text or in the list, opens.
    let onFollow: (AskLink) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var fieldFocused: Bool
    /// Whether the cursor was in the field when the question in progress was
    /// asked, and has not left it since. Only then does it come back to the
    /// field with the answer: beside History, a finished answer must not pull
    /// the cursor out of History.
    @State private var askedFromField = false
    /// Tracks whether this chat surface is mounted and visible so background
    /// completions after dismiss do not speak aloud unprompted.
    @State private var isVisible = false

    private static let bottomAnchorID = "ask-bottom"

    init(model: AskModel, onFollow: @escaping (AskLink) -> Void) {
        self.model = model
        self.onFollow = onFollow
    }

    /// What Ask says aloud when an answer finishes: the answer, then its sources.
    nonisolated static func announcement(for turn: AskTurn) -> String {
        let answer = DurationText.spoken(in: turn.answer)
        let count = turn.sources.count
        return count == 0 ? answer : "\(answer) \(count) \(count == 1 ? "source" : "sources")."
    }

    var body: some View {
        VStack(spacing: 0) {
            transcript
            Divider()
            composer
        }
        .onAppear {
            isVisible = true
            model.prepare()
            focusField()
        }
        .onDisappear {
            isVisible = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard isVisible, !model.canAsk || model.notice != nil else { return }
            model.prepare()
        }
        // A new chat, from outside this view (the header's button), forgets
        // what was typed and leaves the cursor where the next question goes.
        .onChange(of: model.turns.isEmpty) { _, isEmpty in
            guard isEmpty else { return }
            focusField()
        }
        // The cursor moved on while the answer was worked out, to History say: it stays there.
        .onChange(of: fieldFocused) { _, focused in
            if !focused, model.isAnswering { askedFromField = false }
        }
        .onChange(of: model.isAnswering) { wasAnswering, isAnswering in
            guard wasAnswering, !isAnswering else { return }
            if isVisible, askedFromField { fieldFocused = true }
            if isVisible, let last = model.turns.last, last.state == .answered {
                Announcement.post(Self.announcement(for: last))
            }
        }
    }

    // MARK: Transcript

    /// Fills the room it is given, from the top, and once it outgrows it stays
    /// at the bottom while an answer streams in.
    private var transcript: some View {
        GeometryReader { geometry in
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: Tokens.Space.xl) {
                        if model.turns.isEmpty {
                            emptyChat
                        } else {
                            ForEach(model.turns) { turn in
                                AskTurnView(turn: turn, onFollow: onFollow, openSettings: model.openIntelligenceSettings,
                                            onTryAgain: { tryAgain(turn) },
                                            offersTryAgain: model.offersTryAgain(turn.id),
                                            canTryAgain: model.canAsk && !model.isAnswering,
                                            onApplyOffer: { model.applyOffer($0, in: turn.id) },
                                            onUndoOffer: { model.undoOffer($0, in: turn.id) },
                                            onDismissOffer: { model.dismissOffer($0, in: turn.id) })
                                    .id(turn.id)
                            }
                            Color.clear
                                .frame(height: 1)
                                .padding(.top, -Tokens.Space.xl)
                                .id(Self.bottomAnchorID)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(Tokens.Space.xl)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .topLeading)
                }
                .defaultScrollAnchor(.bottom)
                // Keep newest question, streaming text, and newly attached offers/sources in view.
                .onChange(of: model.turns.count) { _, _ in
                    scrollToBottom(reader, animated: true)
                }
                .onChange(of: model.turns.last?.state) { _, _ in
                    scrollToBottom(reader, animated: true)
                }
                .onChange(of: model.turns.last?.answer.count) { _, _ in
                    scrollToBottom(reader, animated: false)
                }
            }
        }
    }

    private func scrollToBottom(_ reader: ScrollViewProxy, animated: Bool) {
        guard !model.turns.isEmpty else { return }
        if animated && !reduceMotion {
            withAnimation(Tokens.Motion.reveal) {
                reader.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
        } else {
            reader.scrollTo(Self.bottomAnchorID, anchor: .bottom)
        }
    }

    /// Before the first question: an empty chat does not say what it can
    /// answer, and someone who found Ask by its button has not seen one asked.
    private var emptyChat: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.l) {
            Text("Ask about your focus, apps, how Daybook counts, or your settings. Answers link to the exact place in Daybook.")
                .font(Tokens.Typography.control)
                .fixedSize(horizontal: false, vertical: true)
            if model.canAsk && model.notice == nil {
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text("Try asking")
                        .font(Tokens.Typography.label)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(AskModel.examples, id: \.self) { example in
                        Button { send(example) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                                Image(systemName: "sparkles")
                                    .font(Tokens.Typography.caption)
                                    .foregroundStyle(StoryStyle.action)
                                    .accessibilityHidden(true)
                                Text(example)
                                    .font(Tokens.Typography.label)
                                    .foregroundStyle(StoryStyle.action)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, Tokens.Space.s)
                            .padding(.vertical, Tokens.Space.xs)
                            .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTargetSize, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                        .padding(.horizontal, -Tokens.Space.s)
                        .accessibilityLabel(example)
                        .accessibilityHint("Asks this question")
                    }
                }
            }
        }
    }

    // MARK: Composer

    private var sendDisabled: Bool {
        !model.canAsk || model.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sendHelp: String {
        if !model.canAsk { return "On-device AI isn't available" }
        if model.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Type a question to send"
        }
        return "Send (Return)"
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if let notice = model.notice {
                AskNoticeLine(notice: notice, openSettings: model.openIntelligenceSettings)
            }
            HStack(spacing: Tokens.Space.s) {
                field
                if model.isAnswering {
                    Button { model.stop() } label: { Text("Stop").frame(minWidth: 40.zoomed) }
                        .buttonStyle(StoryActionStyle())
                        .keyboardShortcut(".", modifiers: .command)
                        .help("Stop Answering (⌘.)")
                } else {
                    SubmitArrowButton(help: sendHelp, label: "Send") { send(model.draftText) }
                        .disabled(sendDisabled)
                }
            }
            footer
        }
        .padding(.horizontal, Tokens.Space.xl)
        .padding(.vertical, Tokens.Space.m)
    }

    /// Stays editable while an answer is worked out; Return does nothing until it is done.
    /// Shift-Return adds a new line; plain Return sends. One line high until the question
    /// needs more, then up to four.
    private var field: some View {
        TextField("Question", text: $model.draftText,
                  prompt: Text("Ask about your focus…").foregroundStyle(StoryStyle.supportingInk), axis: .vertical)
            .lineLimit(1...4)
            .textFieldStyle(.plain)
            .focused($fieldFocused)
            .onKeyPress(.return, phases: .down) { press in
                if press.modifiers.contains(.shift) {
                    // The field editor puts the line at the insertion point,
                    // over any selection; the string alone knows neither.
                    if !NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                                         to: nil, from: nil) {
                        model.draftText += "\n"
                    }
                    return .handled
                }
                return .ignored
            }
            .onSubmit { send(model.draftText) }
            .accessibilityLabel("Question")
            .padding(.horizontal, Tokens.Space.m)
            .padding(.vertical, Tokens.Space.xs)
            .frame(minHeight: FilterChip<EmptyView, EmptyView>.height)
            .fieldFocusChrome(fieldFocused)
    }

    private func send(_ question: String) {
        guard !model.isAnswering else { return }
        let fromField = fieldFocused
        model.ask(question)
        if model.isAnswering {
            askedFromField = fromField
        }
    }

    /// Asks the last turn's question again, when it failed or stopped. What is typed in the
    /// field stays, and the cursor is not pulled back when the answer ends.
    private func tryAgain(_ turn: AskTurn) {
        guard !model.isAnswering else { return }
        let preservedDraft = model.draftText
        askedFromField = false
        model.tryAgain(turn.id)
        if model.draftText != preservedDraft { model.draftText = preservedDraft }
    }

    /// The cursor goes to the field whenever the chat opens or starts over. Set
    /// while the view is still going into the window, the focus is lost to the
    /// control that had it (the bar's activity field, when the panel opens), so
    /// it is set a turn later.
    private func focusField() {
        DispatchQueue.main.async { fieldFocused = true }
    }

    /// Who answers. The copy says "on-device AI" rather than naming Apple
    /// Intelligence, so it takes the sparkles: Apple's own glyph may only
    /// stand beside its name.
    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
            Image(systemName: "sparkles")
                .accessibilityHidden(true)
            Text("Answered by on-device AI. Nothing leaves this Mac.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(Tokens.Typography.body)
        .foregroundStyle(StoryStyle.supportingInk)
    }
}
