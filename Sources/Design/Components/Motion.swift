import SwiftUI

/// The feedback every control in the app gives, so that pressing anything
/// feels like pressing the same material. Two styles, one vocabulary:
/// `StoryPressStyle` dims (rows, cards, text actions); `PressableStyle` shades
/// (filled and iconic controls). Both give a little under the press and pop
/// back on release; under Reduce Motion neither changes size.
struct PressableStyle: ButtonStyle {
    /// Set to `false` when the label already carries its own `.hoverHighlight`,
    /// avoiding doubled hover effects on transparent circular icons.
    var hovers = true

    func makeBody(configuration: Configuration) -> some View {
        PressableLabel(label: configuration.label, pressed: configuration.isPressed, hovers: hovers)
    }
}

private struct PressableLabel<Label: View>: View {
    let label: Label
    let pressed: Bool
    let hovers: Bool
    @StateObject private var hovered = BoolBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @Environment(\.railEditingCards) private var editingCards

    var body: some View {
        label
            // A hover lifts a filled control a shade; a press settles it.
            .brightness(!enabled ? 0 : pressed ? -0.08 : (hovers && hovered.value) ? 0.05 : 0)
            .opacity(enabled || editingCards ? 1 : 0.45)
            .scaleEffect(pressed && enabled && !reduceMotion ? 0.96 : 1)
            // Down is instant; up is the spring. The click is over before a
            // symmetric ease could show anything.
            .animation(Tokens.Motion.animation(pressed ? Tokens.Motion.press : Tokens.Motion.release,
                                               reduceMotion: reduceMotion),
                       value: pressed)
            .animation(Tokens.Motion.animation(Tokens.Motion.hover, reduceMotion: reduceMotion),
                       value: hovered.value)
            .onHover { hovered.value = $0 }
    }
}

extension View {
    /// A hover tint over a row, card or text action. Drawn as a non-hitting
    /// overlay so opaque fills inside the control never occlude it; under
    /// Reduce Motion it snaps cleanly without animation.
    func hoverHighlight(cornerRadius: CGFloat? = nil) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius))
    }

    /// A figure that rolls to its next value instead of being replaced: a
    /// timer's seconds, a total after a refresh, the ring's percentage.
    func rollingDigits<Value: Equatable>(_ value: Value) -> some View {
        modifier(RollingDigits(value: value))
    }

    /// A glyph that becomes another glyph: pencil to tick, pin to pinned.
    /// macOS 14 crossfades symbols; 13, and Reduce Motion, swap them, which is
    /// still correct.
    func symbolSwap() -> some View {
        modifier(SymbolSwap())
    }
}

private struct SymbolSwap: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 14.0, *), !reduceMotion {
            content.contentTransition(.symbolEffect(.replace))
        } else {
            content
        }
    }
}

private struct HoverHighlight: ViewModifier {
    let cornerRadius: CGFloat?
    @StateObject private var hovered = BoolBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        let radius = cornerRadius ?? Tokens.Radius.control
        content
            // A disabled control does not light up: it would promise a click.
            // Drawn as an overlay so opaque card/button backgrounds never hide it.
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(hovered.value && enabled ? Tokens.Colour.hover : Color.clear)
                    .allowsHitTesting(false)
            )
            .animation(Tokens.Motion.animation(Tokens.Motion.hover, reduceMotion: reduceMotion),
                       value: hovered.value)
            .onHover { hovered.value = $0 }
    }
}

private struct RollingDigits<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(Tokens.Motion.animation(Tokens.Motion.tick, reduceMotion: reduceMotion),
                       value: value)
    }
}

/// The live clock: hours and minutes roll to their next value, the seconds
/// swap plainly. Not one `Text` on purpose: text under
/// `.contentTransition(.numericText())` that changes every second grew glyph
/// memory by about 5 MB a minute per clock on macOS 27 (measured 2026-09-30
/// with a probe; plain text stayed flat), and two such clocks are on screen
/// while the window shows a running session.
struct ClockText: View {
    let seconds: TimeInterval

    var body: some View {
        let parts = Self.parts(seconds)
        HStack(spacing: 0) {
            Text(parts.rolling).rollingDigits(parts.rolling)
            Text(parts.plain)
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Tokens.clock(seconds))
    }

    /// `("00:45", ":12")`; `("—", "")` when the value cannot be shown. Joined,
    /// it is exactly `Tokens.clock`.
    static func parts(_ seconds: TimeInterval) -> (rolling: String, plain: String) {
        guard let total = DurationText.wholeSeconds(seconds) else { return ("—", "") }
        return (String(format: "%02d:%02d", total / 3600, (total % 3600) / 60),
                String(format: ":%02d", total % 60))
    }
}
