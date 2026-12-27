import SwiftUI

/// The line under the chrome. The bar's row holds what begins, pauses and
/// ends a session; this holds only what that row cannot — the away
/// question while the story on screen does not hold it, a quiet activity choice, the automatic session's Adopt and
/// Undo, a note the reader is held to, a save that failed — and is not there
/// at all otherwise. Nothing here is dismissable, so there is nothing to pin.
struct SessionUnderline: View {
    @ObservedObject var store: SessionStore
    var asksAwayQuestion = true
    @FocusState private var intentFocused: Bool
    @Environment(\.focusInterfaceDensity) private var density

    static func hasContent(_ store: SessionStore, asksAwayQuestion: Bool = true) -> Bool {
        FocusHero.underlineHasContent(store, asksAwayQuestion: asksAwayQuestion)
            || !store.agentAttentionItems.isEmpty
            || store.pendingActivityChoice != nil
            || store.activityAutomationError != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            FocusHero(store: store, intentFocused: $intentFocused, compact: true, wide: true,
                      showsGoal: false, chromePart: .underline, asksAwayQuestion: asksAwayQuestion)
            if !store.agentAttentionItems.isEmpty {
                AgentAttentionStrip(store: store)
            }
            if let choice = store.pendingActivityChoice {
                ActivityQuietChoiceView(store: store, choice: choice)
            }
            if let error = store.activityAutomationError {
                HStack(alignment: .center, spacing: Tokens.Space.s) {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(Tokens.Colour.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Tokens.Space.xs)
                    IconButton(systemImage: "xmark", help: "Dismiss", label: "Dismiss error") {
                        store.dismissActivityAutomationError()
                    }
                }
            }
        }
        .padding(.horizontal, StoryStyle.columnInsets(for: density).leading)
        .padding(.vertical, Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.rail)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session question")
    }
}

struct ActivityQuietChoiceView: View {
    @ObservedObject var store: SessionStore
    let choice: ActivityQuietChoice

    private var question: String { choice.candidates.map(\.name).joined(separator: " or ") + "?" }

    /// Choosing starts a session of that activity from when the time in the
    /// other app began; the time since, spent here, is left out.
    static let explanation = "Choose the one you were doing. Your time in the other app "
        + "just now becomes a session of it. Time in Daybook isn't counted."

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text(question)
                .font(Tokens.Typography.rowTitle)
            Text(Self.explanation)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            ChipFlow(spacing: Tokens.Space.s) {
                ForEach(choice.candidates, id: \.ruleID) { candidate in
                    // Tinted: the plain fill is the well this notice sits in,
                    // so the choices read as bare words, not buttons.
                    Button(candidate.name) { store.chooseActivity(ruleID: candidate.ruleID) }
                        .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                }
                Button("Neither") { store.dismissPendingActivityChoice() }
                    .buttonStyle(StoryLinkStyle())
                    .help("Dismiss without starting a session")
            }
        }
        .padding(Tokens.Space.m)
        .background(StoryStyle.well, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested))
        // The well alone is nearly the panel's own colour in light.
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.nested)
            .strokeBorder(StoryStyle.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choose activity for recorded app use")
        .storyRenderEvidence(.activityQuietChoice)
        // It arrives on its own, between whatever else is on screen; said
        // aloud, a listener knows there is a question to answer.
        .onAppear { announce() }
        .onChange(of: choice.id) { announce() }
    }

    private func announce() {
        Announcement.post("\(question) \(Self.explanation)")
    }
}
