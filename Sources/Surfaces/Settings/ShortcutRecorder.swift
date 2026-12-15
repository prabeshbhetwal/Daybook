import AppKit
import SwiftUI

/// Keeps only one shortcut recorder active at a time and cancels recording if
/// the user clicks outside the active recorder or leaves the window/app.
/// Always accessed on the main thread (SwiftUI actions, AppKit event monitors,
/// and `.main` notification queue).
final class ShortcutRecordingCoordinator {
    static let shared = ShortcutRecordingCoordinator()

    private var activeID: UUID?
    private var cancelActive: (() -> Void)?
    private var mouseMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    func begin(id: UUID, anchor: @escaping () -> NSView?, onCancel: @escaping () -> Void) {
        if activeID != id {
            cancelActive?()
        }
        teardownMonitors()
        activeID = id
        cancelActive = onCancel

        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.activeID == id else { return event }
            if let view = anchor(), let window = view.window, event.window === window {
                let point = view.convert(event.locationInWindow, from: nil)
                if view.bounds.contains(point) { return event }
            }
            self.cancel(id: id)
            return event
        }

        let center = NotificationCenter.default
        let appObserver = center.addObserver(forName: NSApplication.didResignActiveNotification,
                                             object: nil, queue: .main) { [weak self] _ in
            self?.cancel(id: id)
        }
        let windowObserver = center.addObserver(forName: NSWindow.didResignKeyNotification,
                                                object: nil, queue: .main) { [weak self] notification in
            guard let self, self.activeID == id else { return }
            if let view = anchor(), let window = view.window,
               let resigned = notification.object as? NSWindow, resigned !== window {
                return
            }
            self.cancel(id: id)
        }
        observers = [appObserver, windowObserver]
    }

    func end(id: UUID) {
        guard activeID == id else { return }
        teardownMonitors()
        activeID = nil
        cancelActive = nil
    }

    private func cancel(id: UUID) {
        guard activeID == id else { return }
        let callback = cancelActive
        teardownMonitors()
        activeID = nil
        cancelActive = nil
        callback?()
    }

    private func teardownMonitors() {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }
}

private final class RecorderAnchorBox {
    weak var view: NSView?
}

private struct RecorderAnchorProbe: NSViewRepresentable {
    let box: RecorderAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

/// A keycap button that shows the global chord and, pressed, takes the next one
/// typed. Escape cancels; bare Delete clears when `onClear` is provided. The keys
/// are read by a local monitor and swallowed, so the window's own shortcuts do not
/// answer them while recording.
struct ShortcutRecorder: View {
    let shortcut: GlobalShortcut?
    let onRecord: (GlobalShortcut) -> Void
    var onClear: (() -> Void)? = nil
    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var recorderID = UUID()
    @State private var anchorBox = RecorderAnchorBox()

    var body: some View {
        Button {
            isRecording ? stop() : start()
        } label: {
            ShortcutKeycapPill(tokens: shortcut?.keycapTokens ?? [],
                               placeholder: "Record Shortcut",
                               isRecording: isRecording)
        }
        .buttonStyle(.plain)
        .background(RecorderAnchorProbe(box: anchorBox))
        .help(isRecording
              ? (onClear != nil
                 ? "Press a key combination, Delete to turn off, or Escape to cancel"
                 : "Press a key combination, or Escape to cancel")
              : "Click to record a global shortcut")
        .accessibilityLabel(isRecording
            ? (onClear != nil
               ? "Recording. Type the keys, Delete to turn off, or Escape to cancel."
               : "Recording. Type the keys; Escape cancels.")
            : "Shortcut, \(shortcut?.spoken ?? "off"). Press to record a new one.")
        .onDisappear(perform: stop)
    }

    private func start() {
        isRecording = true
        ShortcutRecordingCoordinator.shared.begin(
            id: recorderID,
            anchor: { anchorBox.view },
            onCancel: { stop() }
        )
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var modifiers: UInt32 = 0
            if flags.contains(.command) { modifiers |= GlobalShortcut.command }
            if flags.contains(.shift) { modifiers |= GlobalShortcut.shift }
            if flags.contains(.option) { modifiers |= GlobalShortcut.option }
            if flags.contains(.control) { modifiers |= GlobalShortcut.control }
            if modifiers == 0, (event.keyCode == 51 || event.keyCode == 117), let onClear {
                stop()
                onClear()
                return nil
            }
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
        ShortcutRecordingCoordinator.shared.end(id: recorderID)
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
    var onUnsupportedKey: ((String) -> Void)? = nil
    @State private var monitor: Any?
    @State private var recorderID = UUID()
    @State private var anchorBox = RecorderAnchorBox()

    var body: some View {
        Button {
            onToggleRecording(!isRecording)
        } label: {
            ShortcutKeycapPill(tokens: shortcut?.keycapTokens ?? [],
                               placeholder: "Not Set",
                               isRecording: isRecording)
        }
        .buttonStyle(.plain)
        .background(RecorderAnchorProbe(box: anchorBox))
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
        ShortcutRecordingCoordinator.shared.begin(
            id: recorderID,
            anchor: { anchorBox.view },
            onCancel: {
                removeMonitor()
                onToggleRecording(false)
            }
        )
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
                onUnsupportedKey?("That key can't be used as a shortcut. Try a letter, number, arrow or Space with a modifier.")
                return nil
            }
            removeMonitor()
            onToggleRecording(false)
            onRecord(recorded)
            return nil
        }
    }

    private func removeMonitor() {
        ShortcutRecordingCoordinator.shared.end(id: recorderID)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
