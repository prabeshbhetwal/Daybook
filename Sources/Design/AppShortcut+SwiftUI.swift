import SwiftUI

extension AppShortcut {
    /// Converts the Core shortcut model into SwiftUI's `KeyboardShortcut`.
    var swiftUIShortcut: KeyboardShortcut? {
        guard let equivalent = keyEquivalent else { return nil }
        return KeyboardShortcut(equivalent, modifiers: eventModifiers)
    }

    private var keyEquivalent: KeyEquivalent? {
        switch key {
        case Self.leftArrow: return .leftArrow
        case Self.rightArrow: return .rightArrow
        case Self.upArrow: return .upArrow
        case Self.downArrow: return .downArrow
        case Self.space: return .space
        case Self.returnKey: return .return
        case Self.tab: return .tab
        case Self.deleteKey: return .delete
        case Self.home: return .home
        case Self.end: return .end
        case Self.pageUp: return .pageUp
        case Self.pageDown: return .pageDown
        default:
            guard let char = key.first else { return nil }
            return KeyEquivalent(char)
        }
    }

    private var eventModifiers: EventModifiers {
        var result: EventModifiers = []
        if modifiers & GlobalShortcut.command != 0 { result.insert(.command) }
        if modifiers & GlobalShortcut.shift != 0 { result.insert(.shift) }
        if modifiers & GlobalShortcut.option != 0 { result.insert(.option) }
        if modifiers & GlobalShortcut.control != 0 { result.insert(.control) }
        return result
    }
}

extension AppShortcutCatalog {
    func swiftUIShortcut(for action: AppShortcutAction) -> KeyboardShortcut? {
        shortcut(for: action)?.swiftUIShortcut
    }

    /// Formats a tooltip with the active shortcut glyphs when bound, or just
    /// the plain label when the user cleared that shortcut (never empty `()`).
    func tooltip(_ label: String, for action: AppShortcutAction) -> String {
        guard let glyphs = shortcut(for: action)?.glyphs, !glyphs.isEmpty else { return label }
        return "\(label) (\(glyphs))"
    }
}

extension View {
    /// Applies a keyboard shortcut only when one is configured (nil disables it).
    @ViewBuilder
    func optionalKeyboardShortcut(_ shortcut: KeyboardShortcut?) -> some View {
        if let shortcut {
            self.keyboardShortcut(shortcut)
        } else {
            self
        }
    }
}

/// Crisp macOS-style keycap cluster used in Settings › Keyboard for both
/// the global shortcut and customisable window commands.
struct ShortcutKeycapPill: View {
    let tokens: [String]
    let placeholder: String
    var isRecording: Bool = false
    @StateObject private var hovered = BoolBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
        HStack(spacing: 3.zoomed) {
            if isRecording {
                Text("Type keys…")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(Tokens.Colour.focus)
                    .padding(.horizontal, Tokens.Space.xs)
            } else if tokens.isEmpty {
                Text(placeholder)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .padding(.horizontal, Tokens.Space.xs)
            } else {
                ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                    Text(token)
                        .font(Tokens.Typography.caption.monospacedDigit())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, token.count > 1 ? 6.zoomed : 4.zoomed)
                        .padding(.vertical, 2.zoomed)
                        .frame(minWidth: 20.zoomed)
                        .background(Tokens.Colour.surface,
                                    in: RoundedRectangle(cornerRadius: Tokens.Radius.mark, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Tokens.Radius.mark, style: .continuous)
                                .strokeBorder(Tokens.Colour.line, lineWidth: 1)
                        )
                }
            }
        }
        .padding(.horizontal, Tokens.Space.xs)
        .padding(.vertical, 3.zoomed)
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
        .background(
            shape.fill(isRecording ? Tokens.Colour.focus.opacity(0.10) : StoryStyle.well)
                .shadow(color: StoryStyle.focus.opacity(isRecording ? 0.24 : 0), radius: 5.zoomed)
        )
        .overlay(
            shape.fill(!isRecording && hovered.value ? Tokens.Colour.hover : Color.clear)
                .allowsHitTesting(false)
        )
        .overlay(
            shape.strokeBorder(isRecording ? Tokens.Colour.focus : Tokens.Colour.line,
                               lineWidth: isRecording ? 1.5.zoomed : 1)
        )
        .animation(Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion),
                   value: isRecording)
        .animation(Tokens.Motion.animation(Tokens.Motion.hover, reduceMotion: reduceMotion),
                   value: hovered.value)
        .onHover { hovered.value = $0 }
        .contentShape(shape)
        .contentShape(.focusEffect, shape)
        .accessibilityElement(children: .combine)
    }
}
