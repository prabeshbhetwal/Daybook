import SwiftUI

struct ProjectHistoryRowAction: Identifiable {
    let title: String
    var enabled = true
    let perform: () -> Void

    var id: String { title }
}

/// Keep pointer and keyboard actions in the same row, with a context menu
/// and named VoiceOver actions for readers who never reveal the buttons.
struct ProjectHistoryActionRow<Content: View>: View {
    var open: (() -> Void)?
    let actions: [ProjectHistoryRowAction]
    @ViewBuilder let content: () -> Content

    @State private var hovered = false
    @FocusState private var focus: Target?
    private enum Target: Hashable { case row, action(String) }

    var body: some View {
        HStack(alignment: .top, spacing: Tokens.Space.s) {
            if let open {
                Button(action: open) {
                    HStack(spacing: Tokens.Space.s) {
                        content()
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(StoryPressStyle())
                .focused($focus, equals: .row)
                .accessibilityHint("Opens this session in Timeline")
                .accessibilityActions { actionButtons }
            } else {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusable()
                    .focused($focus, equals: .row)
                    .accessibilityElement(children: .combine)
                    .accessibilityActions { actionButtons }
            }
            HStack(spacing: Tokens.Space.s) {
                ForEach(actions) { action in
                    Button(action.title, action: action.perform)
                        .buttonStyle(StoryLinkStyle())
                        .disabled(!action.enabled)
                        .focused($focus, equals: .action(action.id))
                }
            }
            .opacity(hovered || focus != nil ? 1 : 0)
            .allowsHitTesting(hovered || focus != nil)
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .contextMenu { actionButtons }
    }

    private var actionButtons: some View {
        ForEach(actions) { action in
            Button(action.title, action: action.perform)
                .disabled(!action.enabled)
        }
    }
}
