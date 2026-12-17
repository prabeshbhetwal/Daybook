import SwiftUI

/// Quiet filled controls match the reference while keeping real Button roles,
/// keyboard focus and a complete padded hit area.
struct StoryActionStyle: ButtonStyle {
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        StoryActionLabel(label: configuration.label, tint: tint, pressed: configuration.isPressed)
    }
}

private struct StoryActionLabel<Label: View>: View {
    let label: Label
    let tint: Color?
    let pressed: Bool
    @StateObject private var hovered = BoolBox()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
        label
            .font(Tokens.Typography.label)
            // A button says its whole label. At 80% a row offered "Continue
            // t…" and "Resear…" with room beside them to spare.
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
            .padding(.horizontal, 11.zoomed)
            .padding(.vertical, 5.zoomed)
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .background(fill, in: shape)
            .overlay(shape.fill(untintedOverlay).allowsHitTesting(false))
            .contentShape(shape)
            .contentShape(.focusEffect, shape)
            .opacity(enabled ? 1 : 0.45)
            .animation(Tokens.Motion.animation(Tokens.Motion.hover, reduceMotion: reduceMotion),
                       value: hovered.value)
            .scaleEffect(enabled && pressed && !reduceMotion ? 0.97 : 1)
            .animation(Tokens.Motion.animation(pressed ? Tokens.Motion.press : Tokens.Motion.release,
                                               reduceMotion: reduceMotion),
                       value: pressed)
            .onHover { hovered.value = $0 }
    }

    private var fill: Color {
        if let tint {
            guard enabled else { return tint.opacity(0.13) }
            return tint.opacity(pressed ? 0.24 : hovered.value ? 0.19 : 0.13)
        }
        return StoryStyle.well
    }

    private var untintedOverlay: Color {
        guard tint == nil, enabled else { return .clear }
        if pressed { return Color.primary.opacity(0.10) }
        if hovered.value { return Color.primary.opacity(0.05) }
        return .clear
    }
}
