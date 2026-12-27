import AppKit
import SwiftUI

/// Enforces single-active-recorder mutual exclusion across all global and
/// window shortcut recorders so two `.keyDown` monitors can never compete.
final class ShortcutRecordingCoordinator {
    static let shared = ShortcutRecordingCoordinator()

    private(set) var activeID: UUID? {
        didSet {
            let recording = activeID != nil
            if recording != (oldValue != nil) { onRecordingChanged?(recording) }
        }
    }
    private var cancelActive: (() -> Void)?
    /// Told when the keyboard starts and stops being read for a new shortcut,
    /// so the global one can be let go meanwhile.
    var onRecordingChanged: ((Bool) -> Void)?

    func begin(id: UUID, cancel: @escaping () -> Void) {
        if let currentID = activeID, currentID != id {
            let previousCancel = cancelActive
            activeID = nil
            cancelActive = nil
            previousCancel?()
        }
        activeID = id
        cancelActive = cancel
    }

    func end(id: UUID) {
        guard activeID == id else { return }
        activeID = nil
        cancelActive = nil
    }

    func cancelCurrent() {
        guard activeID != nil else { return }
        let cancel = cancelActive
        activeID = nil
        cancelActive = nil
        cancel?()
    }
}

/// Manages local key/mouse event monitors and window/app focus observers for a
/// single shortcut recorder pill. Stops recording cleanly on click outside,
/// window key resignation, app deactivation, or another recorder starting.
final class ShortcutRecorderSession: ObservableObject {
    let id = UUID()
    let coordinator: ShortcutRecordingCoordinator
    weak var hostView: NSView?

    private(set) var isActive = false
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var onCancel: (() -> Void)?

    init(coordinator: ShortcutRecordingCoordinator = .shared) {
        self.coordinator = coordinator
    }

    deinit {
        tearDownObservers()
        coordinator.end(id: id)
    }

    func start(onCancel: @escaping () -> Void, onKeyDown: @escaping (NSEvent) -> NSEvent?) {
        coordinator.begin(id: id) { [weak self] in
            self?.cancel()
        }
        tearDownObservers()
        self.onCancel = onCancel
        isActive = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isActive else { return event }
            if let hostWindow = self.hostView?.window,
               let eventWindow = event.window,
               eventWindow !== hostWindow {
                self.cancel()
                return event
            }
            return onKeyDown(event)
        }

        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self, self.isActive else { return event }
            _ = self.handleMouseDown(window: event.window, locationInWindow: event.locationInWindow)
            return event
        }

        let hostWindow = hostView?.window
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: hostWindow,
            queue: .main
        ) { [weak self] _ in
            self?.cancel()
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.cancel()
        }
    }

    /// Returns true if the click landed outside this recorder and cancelled it.
    /// Clicks inside this recorder stay active so the pill's Button toggle runs.
    @discardableResult
    func handleMouseDown(window: NSWindow?, locationInWindow: NSPoint) -> Bool {
        guard isActive else { return false }
        if isClickInsideHost(window: window, locationInWindow: locationInWindow) {
            return false
        }
        cancel()
        return true
    }

    func isClickInsideHost(window: NSWindow?, locationInWindow: NSPoint) -> Bool {
        guard let hostView, let hostWindow = hostView.window,
              let window, window === hostWindow else {
            return false
        }
        let point = hostView.convert(locationInWindow, from: nil)
        return hostView.bounds.contains(point)
    }

    func stop() {
        tearDownObservers()
        onCancel = nil
        isActive = false
        coordinator.end(id: id)
    }

    func cancel() {
        guard isActive else { return }
        let cancelHandler = onCancel
        stop()
        cancelHandler?()
    }

    private func tearDownObservers() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        resignKeyObserver = nil
        if let resignActiveObserver { NotificationCenter.default.removeObserver(resignActiveObserver) }
        resignActiveObserver = nil
    }
}

/// Captures the backing NSView of a recorder button so click-outside checks
/// measure hit bounds accurately in window coordinates.
private struct RecorderHostAnchor: NSViewRepresentable {
    let onAttach: (NSView) -> Void

    final class Probe: NSView {
        var onAttach: ((NSView) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onAttach?(self)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onAttach = onAttach
        onAttach(view)
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.onAttach = onAttach
        onAttach(view)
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
    @StateObject private var session = ShortcutRecorderSession()

    var body: some View {
        Button {
            isRecording ? stop() : start()
        } label: {
            ShortcutKeycapPill(tokens: shortcut?.keycapTokens ?? [],
                               placeholder: "Record Shortcut",
                               isRecording: isRecording)
        }
        .buttonStyle(.plain)
        .background(RecorderHostAnchor { session.hostView = $0 })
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
        session.start(onCancel: {
            isRecording = false
        }, onKeyDown: { event in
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
        })
    }

    private func stop() {
        session.stop()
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
    @StateObject private var session = ShortcutRecorderSession()

    var body: some View {
        Button {
            onToggleRecording(!isRecording)
        } label: {
            ShortcutKeycapPill(tokens: shortcut?.keycapTokens ?? [],
                               placeholder: "Not Set",
                               isRecording: isRecording)
        }
        .buttonStyle(.plain)
        .background(RecorderHostAnchor { session.hostView = $0 })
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
        session.start(onCancel: {
            onToggleRecording(false)
        }, onKeyDown: { event in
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
        })
    }

    private func removeMonitor() {
        session.stop()
    }
}
