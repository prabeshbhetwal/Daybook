import AppKit
import SwiftUI

/// Measure production content in a real host. The native answer overlays are
/// invisible to ImageRenderer, while the visible SwiftUI words have no NSView.
@MainActor
final class SessionControlLayout {
    private(set) var frames: [SessionControlPart: CGRect] = [:]
    private(set) var answers: [(label: String, frame: CGRect, focusable: Bool)] = []
    private(set) var hasEditor = false

    init<Content: View>(_ content: Content, size: CGSize) {
        let host = NSHostingView(rootView: content.overlayPreferenceValue(SessionControlFrameKey.self) { values in
            GeometryReader { proxy in
                let measured = values.mapValues { proxy[$0] }
                Color.clear.onChange(of: measured, initial: true) { _, next in
                    self.frames = next
                }
            }
        })
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        _ = InstalledAppCatalog.turnRunLoop(until: { !self.frames.isEmpty }, timeout: 1)
        host.layoutSubtreeIfNeeded()

        func read(_ view: NSView) {
            if let button = view as? AwayAnswerNSButton {
                var frame = button.convert(button.bounds, to: host)
                if !host.isFlipped { frame.origin.y = host.bounds.height - frame.maxY }
                answers.append((button.accessibilityLabel() ?? "", frame,
                                button.acceptsFirstResponder && button.isEnabled && !button.isHiddenOrHasHiddenAncestor))
            }
            if let field = view as? NSTextField, field.isEditable, !field.isHiddenOrHasHiddenAncestor {
                hasEditor = true
            }
            for child in view.subviews { read(child) }
        }
        read(host)
    }
}
