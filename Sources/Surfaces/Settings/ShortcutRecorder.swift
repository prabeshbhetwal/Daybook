import AppKit
import SwiftUI

/// A keycap button that shows the global chord and, pressed, takes the next one
/// typed. Escape cancels. The keys are read by a local monitor and swallowed, so
/// the sheet's own shortcuts do not answer them while recording.
struct ShortcutRecorder: View {
    let shortcut: GlobalShortcut?
    let onRecord: (GlobalShortcut) -> Void
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            isRecording ? stop() : start()
        } label: {
            ShortcutKeycapPill(tokens: shortcut?.keycapTokens ?? [],
                               placeholder: "Record Shortcut",
                               isRecording: isRecording)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording
            ? "Recording. Type the keys; Escape cancels."
            : "Shortcut, \(shortcut?.spoken ?? "off"). Press to record a new one.")
        .onDisappear(perform: stop)
    }

    private func start() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var modifiers: UInt32 = 0
            if flags.contains(.command) { modifiers |= GlobalShortcut.command }
            if flags.contains(.shift) { modifiers |= GlobalShortcut.shift }
            if flags.contains(.option) { modifiers |= GlobalShortcut.option }
            if flags.contains(.control) { modifiers |= GlobalShortcut.control }
            let code = UInt32(event.keyCode)
            let chord = GlobalShortcut(
                keyCode: code, modifiers: modifiers,
                keyLabel: GlobalShortcut.label(keyCode: code, typed: event.charactersIgnoringModifiers ?? ""))
            stop()
            onRecord(chord)
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
    }
}

/// Interactive keycap recorder for an in-app window command.
/// Escape cancels; Delete without modifiers clears the binding; any other key
/// combination is forwarded to `onRecord` for validation and storage.
struct AppShortcutRecorder: View {
    let actionTitle: String
    let shortcut: AppShortcut?
    let isRecording: Bool
    let onToggleRecording: (Bool) -> Void
    let onRecord: (AppShortcut?) -> Void
    @State private var monitor: Any?

    var body: some View {
        Button {
            onToggleRecording(!isRecording)
        } label: {
            ShortcutKeycapPill(tokens: shortcut?.keycapTokens ?? [],
                               placeholder: "Not Set",
                               isRecording: isRecording)
        }
        .buttonStyle(.plain)
        .help(isRecording
              ? "Press a key combination, Delete to clear, or Escape to cancel"
              : "Click to change shortcut for \(actionTitle)")
        .accessibilityLabel(isRecording
            ? "Recording shortcut for \(actionTitle). Type a key combination, Delete to clear, or Escape to cancel."
            : "\(actionTitle) shortcut, \(shortcut?.spoken ?? "off"). Press to change.")
        .onChange(of: isRecording) { _, active in
            if active { installMonitor() } else { removeMonitor() }
        }
        .onAppear {
            if isRecording { installMonitor() }
        }
        .onDisappear(perform: removeMonitor)
    }

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels without changing the binding.
            if event.keyCode == 53 {
                removeMonitor()
                onToggleRecording(false)
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var modifiers: UInt32 = 0
            if flags.contains(.command) { modifiers |= GlobalShortcut.command }
            if flags.contains(.shift) { modifiers |= GlobalShortcut.shift }
            if flags.contains(.option) { modifiers |= GlobalShortcut.option }
            if flags.contains(.control) { modifiers |= GlobalShortcut.control }

            // Bare Delete / Forward Delete clears the shortcut.
            if modifiers == 0 && (event.keyCode == 51 || event.keyCode == 117) {
                removeMonitor()
                onToggleRecording(false)
                onRecord(nil)
                return nil
            }

            let code = UInt32(event.keyCode)
            let typed = event.charactersIgnoringModifiers ?? ""
            guard let recorded = AppShortcut.recorded(keyCode: code,
                                                      charactersIgnoringModifiers: typed,
                                                      modifiers: modifiers) else {
                return nil
            }
            removeMonitor()
            onToggleRecording(false)
            onRecord(recorded)
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
