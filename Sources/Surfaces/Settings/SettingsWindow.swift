import AppKit
import SwiftUI

/// Settings in a window of its own, the way Mac apps keep them: its own title
/// bar and close button, beside the main window rather than over it. The
/// navigation model still owns whether it is showing (`sheet == .settings`),
/// so every route that opened the old sheet opens this window.
enum SettingsWindow {
    static let id = "settings"

    /// Weak reference to the live Settings NSWindow registered by
    /// `SettingsWindowChrome`, so contextual commands (⌘F) and tour replay
    /// can identify or close Settings reliably without relying on SwiftUI's
    /// internal window identifier naming.
    @MainActor private static weak var hostedWindow: NSWindow?

    @MainActor static func register(_ window: NSWindow) {
        hostedWindow = window
    }

    @MainActor static func isKeyWindow() -> Bool {
        isKeyWindow(NSApp?.keyWindow)
    }

    @MainActor static func isKeyWindow(_ keyWindow: NSWindow?) -> Bool {
        guard let keyWindow else { return false }
        if let hostedWindow, keyWindow === hostedWindow { return true }
        return keyWindow.identifier?.rawValue == id
    }

    /// Closes the Settings window when another flow (such as replaying the
    /// welcome tour over Story) asks to dismiss it.
    @MainActor static func close() {
        hostedWindow?.close()
        for window in NSApp?.windows ?? []
            where window !== hostedWindow && window.identifier?.rawValue == id {
            window.close()
        }
    }

    /// Brings the window forward from anywhere: a menu, the menu bar panel or
    /// the main window. An app without a Dock icon opens it behind the front
    /// app unless it activates first.
    @MainActor static func open(_ openWindow: OpenWindowAction) {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: id)
    }
}

/// Settings has no green button and no full screen, as Mac settings windows
/// do: the page is one column at a fixed measure, so a larger window shows
/// nothing more, and with the width capped the button could only shrink it.
/// The edges still resize it, and the page scrolls when it is short.
private struct SettingsWindowChrome: NSViewRepresentable {
    let isOLED: Bool
    var onOpenChange: ((Bool) -> Void)?

    final class Probe: NSView {
        private var clearedInitialFocus = false
        var isOLED = false
        private weak var observedWindow: NSWindow?
        private var visibilityObservation: NSKeyValueObservation?
        private var closeObserver: NSObjectProtocol?
        var onOpenChange: ((Bool) -> Void)?

        deinit {
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            observeWindowLifecycle()
            guard !clearedInitialFocus, let window else { return }
            clearedInitialFocus = true
            DispatchQueue.main.async { [weak window] in
                guard let window,
                      let editor = window.firstResponder as? NSTextView,
                      editor.string.isEmpty else { return }
                window.makeFirstResponder(nil)
            }
        }

        private func observeWindowLifecycle() {
            guard let window, window !== observedWindow else { return }
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
            visibilityObservation?.invalidate()
            observedWindow = window
            if window.isVisible { onOpenChange?(true) }
            visibilityObservation = window.observe(\.isVisible, options: [.new]) { [weak self] window, _ in
                if window.isVisible { self?.onOpenChange?(true) }
            }
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                self?.onOpenChange?(false)
            }
        }

        /// Again on every update: SwiftUI can re-enable the button when it
        /// resets the window's size limits.
        func apply() {
            guard let window else { return }
            SettingsWindow.register(window)
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
            }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.backgroundColor = isOLED ? .black : .windowBackgroundColor
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            window.collectionBehavior.remove(.fullScreenPrimary)
            window.collectionBehavior.insert(.fullScreenNone)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.isOLED = isOLED
        probe.onOpenChange = onOpenChange
        return probe
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.isOLED = isOLED
        view.onOpenChange = onOpenChange
        view.apply()
    }
}

/// The window's content: the Settings page with the environment the main
/// window gives its own views, so menus, editors and zoom behave the same.
struct SettingsWindowContent: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var navigation: MainWindowModel
    let store: SessionStore
    @Environment(\.dismissWindow) private var dismissWindow
    var onOpenChange: ((Bool) -> Void)? = nil

    var body: some View {
        SettingsView(model: settings, navigation: navigation)
            // Fills the window whatever its size. The window's maximum width
            // is this one (`.contentSize` in DaybookApp), so a zoomed window
            // grows taller and never wider than the page, with no bare bands.
            .frame(minWidth: SettingsLayout.minimumWindowWidth, idealWidth: SettingsLayout.maximumWindowWidth,
                   maxWidth: SettingsLayout.maximumWindowWidth,
                   minHeight: SettingsLayout.minimumWindowHeight, idealHeight: SettingsLayout.sheetHeight,
                   maxHeight: .infinity)
            .background(StoryStyle.canvas)
            .background(SettingsWindowChrome(isOLED: OLEDAppearanceModel.shared.isOLED, onOpenChange: onOpenChange))
            .ignoresSafeArea(.container, edges: .top)
            .environment(\.focusInterfaceDensity, settings.interfaceDensity)
            .zoomRoot()
            .environment(\.focusShowsTimelineLabels, settings.showsTimelineLabels)
            .environment(\.confirmationPolicy, settings.confirmationPolicy)
            .environment(\.openActivityEditor) { request in
                ActivityEditorPanel.shared.show(request, store: store)
            }
            // A category added here becomes the one the next session uses,
            // as it does from any other menu.
            .environment(\.openCategoryEditor) { request in
                CategoryEditorPanel.shared.show(request, model: settings) { definition, wasNew in
                    if wasNew { store.workType = definition.workType }
                }
            }
            .environment(\.haptics) { moment in settings.playHaptic(moment) }
            .tint(OLEDAppearanceModel.shared.isOLED ? StoryStyle.action : nil)
            // Keep native neutral macOS button bezels and segmented pickers in Light/Dark;
            // OLED tints controls in refined platinum so system blue never bleeds through.
            .onChange(of: navigation.settingsCloseRequest) { _, _ in
                SettingsWindow.close()
                dismissWindow(id: SettingsWindow.id)
            }
            // Closing the window is closing Settings. A sheet the main window
            // opened since is not this window's to take down.
            .onDisappear { if navigation.sheet == .settings { navigation.closeSheet() } }
    }
}
