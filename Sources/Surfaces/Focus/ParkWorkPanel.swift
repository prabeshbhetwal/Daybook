import AppKit
import Combine
import SwiftUI

private final class ParkSizeRelay {
    var onSize: ((CGSize) -> Void)?
}

private struct ParkSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

private struct ParkQuickPanelView: View {
    @ObservedObject var store: SessionStore
    let relay: ParkSizeRelay

    var body: some View {
        if store.showsParkCapture(on: .panel) {
            ParkWorkField(store: store, compact: true)
                .frame(width: 320.zoomed, alignment: .leading)
                .background(Tokens.Colour.surface,
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.panel, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel, style: .continuous)
                    .strokeBorder(StoryStyle.line, lineWidth: 1))
                .fixedSize()
                .zoomRoot()
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: ParkSizeKey.self, value: proxy.size)
                })
                .onPreferenceChange(ParkSizeKey.self) { relay.onSize?($0) }
        }
    }
}

private final class FloatingParkPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// Floating non-activating capture panel shown when the optional global Park
/// shortcut is pressed from any app. Anchors under the menu-bar item, takes
/// keyboard focus so the user can type and press Return immediately, and
/// dismisses automatically once saved, closed, or moved to another surface.
@MainActor
final class ParkWorkPanel {
    private let store: SessionStore
    private let panel: FloatingParkPanel
    private let relay = ParkSizeRelay()
    private var draftSubscription: AnyCancellable?
    private var surfaceSubscription: AnyCancellable?
    private var zoomFollower: ZoomFollower?
    private var lastSize: CGSize?

    var isPresented: Bool { panel.isVisible }

    init(store: SessionStore) {
        self.store = store
        let panel = FloatingParkPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 120), // zoom: fixed, a first size
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        self.panel = panel
        panel.contentView = FirstMouseHostingView(
            rootView: ParkQuickPanelView(store: store, relay: relay))
        relay.onSize = { [weak self] size in self?.layout(to: size) }
        panel.onCancel = { [weak self] in self?.store.closeParkField() }
        zoomFollower = ZoomFollower { [weak self] in self?.zoomChanged() }
        draftSubscription = store.$parkDraft.sink { [weak self] draft in
            guard let self else { return }
            self.surfaceSubscription = draft?.$surface.sink { [weak self] surface in
                if surface != .panel { self?.dismiss() }
            }
            if draft?.surface != .panel {
                self.dismiss()
            }
        }
    }

    func show() {
        guard store.showsParkCapture(on: .panel) else { dismiss(); return }
        layout(to: lastSize ?? CGSize(width: 320.zoomed, height: 120.zoomed))
        panel.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }

    private func zoomChanged() {
        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        layout(to: content.fittingSize)
    }

    private func layout(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        lastSize = size
        let origin = Self.anchor(for: size)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private static func anchor(for size: CGSize) -> NSPoint {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1_440, height: 900) // zoom: fixed, a screen's size
        let menuBarTop = screen?.frame.maxY ?? visible.maxY
        if let item = NSApp.windows.first(where: {
            $0.className == "NSStatusBarWindow" && $0.frame.maxY >= menuBarTop - 1
        }) {
            let x = item.frame.midX - size.width / 2
            let clampedX = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
            return NSPoint(x: clampedX, y: item.frame.minY - size.height - 2)
        }
        return NSPoint(x: visible.maxX - size.width - 16, y: visible.maxY - size.height - 8)
    }
}
