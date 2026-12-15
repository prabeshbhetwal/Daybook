import SwiftUI

/// The bar's way into Ask Daybook. ⌘K alone is found only by someone who
/// already knows it is there, so the bar shows the sparkles assistants use
/// and the word "Ask", and the help tag teaches the key. Apple's own glyph
/// for Apple Intelligence may only stand beside that name, and the app says
/// "on-device AI" instead, so the app never draws it. When the
/// bar is short of room the word goes and the sparkles stay. While Ask's side
/// panel is open the button looks pressed, and the same press closes it.
struct AskChromeButton: View {
    /// Whether the side panel is open.
    var isActive = false
    let action: () -> Void
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared

    /// In the bar when Ask can run on this Mac and the Settings switch is on.
    /// A Mac that can never run Ask is not shown a way into it.
    static func isShown(switchOn: Bool, offered: Bool = AskModel.isOffered) -> Bool { switchOn && offered }

    var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                label(withWord: true)
                label(withWord: false)
            }
        }
        .buttonStyle(PressableStyle())
        .help(shortcuts.tooltip(isActive ? "Close Ask" : "Ask Daybook about your focus", for: .askDaybook))
        .accessibilityLabel("Ask Daybook")
        .accessibilityHint(isActive ? "Closes the Ask panel" : "Ask a question about your focus history")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func label(withWord: Bool) -> some View {
        HStack(spacing: Tokens.Space.xs) {
            Image(systemName: "sparkles")
                .font(Tokens.Typography.control)
                // One ink like every other toolbar symbol; the active state carries the accent.
                .foregroundStyle(isActive ? AnyShapeStyle(Tokens.Colour.focus) : AnyShapeStyle(StoryStyle.supportingInk))
            if withWord {
                Text("Ask")
                    .font(Tokens.Typography.label)
                    .fixedSize()
            }
        }
        .padding(.horizontal, withWord ? Tokens.Space.m : 0)
        .frame(minWidth: AccessibilityMetrics.minimumTargetSize,
               minHeight: AccessibilityMetrics.minimumTargetSize)
        .background {
            Capsule().fill(Tokens.Colour.elevated)
            // Pressed in: the fill a step darker (lighter in the dark), and
            // ringed in the action colour. The fill alone was 1.15:1 against
            // the resting one, which is what a hover looks like.
            if isActive {
                Capsule().fill(Tokens.Colour.line)
                    .storyRenderEvidence(.askButtonActive)
            }
        }
        .overlay {
            if isActive { Capsule().strokeBorder(StoryStyle.action, lineWidth: 1.zoomed) }
        }
        .contentShape(Capsule())
        .foregroundStyle(.primary)
        .storyRenderEvidence(withWord ? .askButtonWithWord : .askButton)
    }
}
