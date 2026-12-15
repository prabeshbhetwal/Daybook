import AppKit
import SwiftUI

/// Keeps a window big enough for the zoom it is open at.
///
/// A view's minimum size follows the zoom by itself, but a window that is
/// already open stays as large as it was, so a zoom-up leaves it too small for
/// its content. This anchor grows its window to the new minimum when the zoom
/// changes, or when its base grows (a side panel opening), keeping the
/// top-left corner and moving the window back onto the screen if the growth
/// pushed it off. It never shrinks one.
///
/// It also reports the visible size of the window's screen, which a view needs
/// to cap its own minimum (see `minimum(base:screenVisible:)`).
struct ZoomWindowFit: NSViewRepresentable {
    /// The window's content minimum at 100%.
    let base: CGSize
    /// Told the visible size of the window's screen when it is found, and
    /// again when the window moves to another.
    let onScreen: (CGSize) -> Void

    /// The content minimum at the current zoom, held to the screen's visible
    /// size (see `visible(screenVisible:)`). Read while a view draws.
    static func minimum(base: CGSize, screenVisible: CGSize = .zero) -> CGSize {
        InterfaceZoom.windowMinimum(base: base, scale: ZoomModel.shared.scale,
                                    visible: visible(screenVisible: screenVisible))
    }

    /// The visible size a view measures its window against: the window's
    /// screen once it is known (`screenVisible` not zero), else the main
    /// screen's, else no limit.
    static func visible(screenVisible: CGSize = .zero) -> CGSize {
        screenVisible == .zero
            ? NSScreen.main?.visibleFrame.size ?? CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
            : screenVisible
    }

    func makeNSView(context: Context) -> ZoomWindowFitAnchor {
        let anchor = ZoomWindowFitAnchor()
        anchor.base = base
        anchor.onScreen = onScreen
        return anchor
    }

    func updateNSView(_ nsView: ZoomWindowFitAnchor, context: Context) {
        nsView.base = base
        nsView.onScreen = onScreen
    }
}

final class ZoomWindowFitAnchor: NSView {
    /// A base that grows (a panel opening) grows the window to hold it, as a
    /// zoom step does. Queued, since the view update that sets this is not the
    /// place to move a window; the first base, set before the view has a
    /// window, grows nothing.
    var base = CGSize.zero {
        didSet {
            guard oldValue != .zero, base.width > oldValue.width || base.height > oldValue.height else { return }
            DispatchQueue.main.async { [weak self] in self?.fit() }
        }
    }
    var onScreen: ((CGSize) -> Void)?
    private weak var host: NSWindow?
    private var reported: CGSize?
    private var follower: ZoomFollower?
    private var screenObserver: NSObjectProtocol?
    private var keyObserver: NSObjectProtocol?
    private var pendingFit = false

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // `WindowDormancy` lifts the content out of its window and back; that
        // is not a new window, and what watches the old one must survive it.
        guard let window, window !== host else { return }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        host = window
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                self?.reportScreen()
        }
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                guard let self, self.pendingFit else { return }
                self.fit()
        }
        follower = follower ?? ZoomFollower { [weak self] in self?.fit() }
        reportScreen()
    }

    /// Outside the view update that is adding this anchor: a change to the
    /// view's own state in the middle of one is not allowed.
    private func reportScreen() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let visible = self.host?.visibleScreenFrame?.size, visible != self.reported else { return }
            self.reported = visible
            self.onScreen?(visible)
        }
    }

    /// The window grown to the zoom's minimum. Only a window on show, and
    /// only on its own screen: a hidden or dormant one defers until it returns
    /// to key so a zoom change made while closed still takes effect.
    private func fit() {
        guard let window = host else { return }
        guard window.isVisible else {
            pendingFit = true
            return
        }
        pendingFit = false
        guard !window.styleMask.contains(.fullScreen),
              let visible = window.screen?.visibleFrame else { return }
        window.growContent(toFit: InterfaceZoom.windowMinimum(
            base: base, scale: ZoomModel.shared.scale, visible: visible.size), within: visible)
    }
}

extension NSWindow {
    /// The visible area of the window's screen, the main screen's when the
    /// window is on none (an ordered-out window may report no screen).
    var visibleScreenFrame: CGRect? { (screen ?? NSScreen.main)?.visibleFrame }

    /// Grown to hold content of at least `minimum`, never shrunk: the
    /// top-left corner stays, and the window ends on `visible` whether it
    /// grew here or not, since AppKit may already have grown it to a new
    /// content minimum and left it hanging off the screen.
    func growContent(toFit minimum: CGSize, within visible: CGRect) {
        let grown = InterfaceZoom.grownFrame(frame, toFit: frameSize(forContent: minimum), within: visible)
        move(to: InterfaceZoom.resized(grown, to: grown.size, within: visible))
    }

    /// Resized to hold `base` content at the current zoom, held to `visible`
    /// less the screen margin by the rule a window's minimum follows, so a
    /// tall panel at a high zoom still fits its screen. The top-left corner
    /// stays, and the window moves onto `visible`.
    func resizeContent(zoomedFrom base: CGSize, within visible: CGRect) {
        let size = InterfaceZoom.windowMinimum(base: base, scale: ZoomModel.shared.scale, visible: visible.size)
        move(to: InterfaceZoom.resized(frame, to: frameSize(forContent: size), within: visible))
    }

    /// Sized for `base` content at the current zoom and centred, a little
    /// high, on the screen the pointer is on: that is where the picker that
    /// opened it was.
    func openZoomed(base: CGSize) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { center(); return }
        resizeContent(zoomedFrom: base, within: visible)
        let size = frame.size
        let centred = CGRect(x: visible.midX - size.width / 2,
                             y: visible.midY - size.height / 2 + visible.height * 0.08,
                             width: size.width, height: size.height)
        move(to: InterfaceZoom.resized(centred, to: size, within: visible))
    }

    /// The window's frame for content of `size`, which carries the title bar
    /// the way `NSWindow(contentRect:)` does.
    private func frameSize(forContent size: CGSize) -> CGSize {
        frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
    }

    private func move(to target: CGRect) {
        if target != frame { setFrame(target, display: true) }
    }
}
