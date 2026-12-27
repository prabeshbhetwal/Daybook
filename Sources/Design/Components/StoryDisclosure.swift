import SwiftUI

/// A full-row disclosure target, including its label. The title and content
/// stay in one stack instead of looking like two unrelated cards.
struct StoryDisclosure<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    /// Help beside a figure: its title keeps the weight and ink of supporting
    /// text, so it does not shout over what it explains.
    var isQuiet = false
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Button {
                withAnimation(Tokens.Motion.animation(
                    isExpanded ? Tokens.Motion.dismiss : Tokens.Motion.reveal,
                    reduceMotion: reduceMotion)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6.zoomed) {
                    // One glyph that turns, not two that swap.
                    Image(systemName: "chevron.right")
                        .font(Tokens.Typography.caption)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion),
                                   value: isExpanded)
                        .accessibilityHidden(true)
                    Text(title)
                    Spacer(minLength: 0)
                }
                .font(isQuiet ? Tokens.Typography.body : Tokens.Typography.label)
                .foregroundStyle(isQuiet ? AnyShapeStyle(StoryStyle.supportingInk) : AnyShapeStyle(.primary))
                .padding(.horizontal, Tokens.Space.xs)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
            .padding(.horizontal, -Tokens.Space.xs)
            .accessibilityLabel(title)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            if isExpanded {
                content.transition(Tokens.Motion.transition(Tokens.Motion.unfold,
                                                            reduceMotion: reduceMotion))
            }
        }
    }
}
