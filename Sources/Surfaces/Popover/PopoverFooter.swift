import SwiftUI
import AppKit

/// Text-labelled destinations keep the compact footer explicit. The callbacks
/// reveal the Story or explicitly select Settings before window activation.
/// Three destinations fit the panel at every zoom; a fourth, Check for
/// Updates, truncated to "Check for Upd…". It lives in Settings, About &
/// Updates, and in the Daybook menu.
/// The break reminder with Take a Break beside it: the panel's one place for
/// breaks, so the hero keeps to Pause, Step Away and Stop.
struct PopoverBreakRow: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        let offersTakeBreak = store.focusSurfaceComposition.offersTakeBreak
        if !store.isOnBreak || offersTakeBreak {
            HStack(spacing: Tokens.Space.s) {
                // The countdown keeps its number; the button gives way first.
                FocusBreakLine(store: store)
                    .layoutPriority(1)
                Spacer(minLength: Tokens.Space.s)
                if offersTakeBreak {
                    FocusTakeBreakMenu(store: store)
                }
            }
        }
    }
}

struct PopoverFooter: View {
    var onOpenApplication: () -> Void
    var onOpenSettings: () -> Void
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared

    var body: some View {
        HStack(spacing: Tokens.Space.xs) {
            footerButton("Open Daybook", help: "Open the Daybook window", action: onOpenApplication)
            Spacer(minLength: Tokens.Space.s)
            footerButton("Settings",
                         help: shortcuts.tooltip("Open Settings", for: .openSettings),
                         action: onOpenSettings)
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .openSettings))
            footerButton("Quit", help: "Quit Daybook") { NSApp.terminate(nil) }
        }
        .font(Tokens.Typography.meta)
    }

    private func footerButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .foregroundStyle(StoryStyle.supportingInk)
                // A button's name is never broken inside a word.
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Tokens.Space.s)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
        .padding(.horizontal, -Tokens.Space.xs)
        .help(help)
        .accessibilityLabel(title)
    }
}
