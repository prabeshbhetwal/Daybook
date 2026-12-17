import AppKit
import SwiftUI

/// Synchronises the hosting `NSWindow`'s background colour with OLED mode so
/// window corners, titlebar areas and scroll overscroll stay true `#000000`
/// pitch black instead of AppKit's default grey window background.
struct OLEDWindowBackdrop: NSViewRepresentable {
    let isOLED: Bool

    final class Probe: NSView {
        var isOLED = false
        private weak var trackedWindow: NSWindow?
        private var originalBackgroundColor: NSColor?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window !== trackedWindow {
                trackedWindow = window
                originalBackgroundColor = window?.backgroundColor
            }
            apply()
        }

        func apply() {
            guard let window else { return }
            if trackedWindow !== window {
                trackedWindow = window
                originalBackgroundColor = window.backgroundColor
            }
            window.backgroundColor = isOLED ? .black : (originalBackgroundColor ?? .windowBackgroundColor)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.isOLED = isOLED
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.isOLED = isOLED
        view.apply()
    }
}
