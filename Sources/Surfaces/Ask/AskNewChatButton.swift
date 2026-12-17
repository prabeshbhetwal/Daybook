import SwiftUI

/// "New Chat", in the header beside the close button, in the sheet as in the
/// side panel. It stands once the chat has a turn. The chat empties and
/// forgets what was typed (`AskChatView` watches for it).
struct AskNewChatButton: View {
    @ObservedObject var model: AskModel

    var body: some View {
        if !model.turns.isEmpty {
            IconButton(systemImage: "square.and.pencil",
                       help: model.isAnswering
                           ? "Stop answering before starting a new chat"
                           : "New Chat (⌘N)",
                       label: "New Chat") {
                model.newChat()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(model.isAnswering)
            .storyRenderEvidence(.askNewChat)
        }
    }
}
