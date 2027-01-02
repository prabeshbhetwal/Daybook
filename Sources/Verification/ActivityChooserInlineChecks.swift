import AppKit
import Foundation
import QuartzCore
import SwiftUI

/// Guards the inline activity chooser used in self-sizing popovers
/// (`PopoverNewSessionButton` and the idle menu-bar `HeroCard`): expanding,
/// pinning/unpinning, and collapsing must keep the text field anchored in
/// place, clear retiring list rows immediately on collapse, and render the
/// expanded card visibly in still snapshots.
enum ActivityChooserInlineChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Expanding and collapsing the inline activity chooser keeps the field anchored and clears the list on close",
         inlineExpandCollapseKeepsFieldAnchoredAndClearsList),
        ("The expanded inline activity chooser draws visibly in still renders",
         inlineListVisibleInStillRender),
    ]

    private final class ProbeState: ObservableObject {
        @Published var isOpen = false
        @Published var draftIntent = ""
        @Published var draftWorkType: WorkType = .deepWork
    }

    private struct PopoverProbeView: View {
        @ObservedObject var store: SessionStore
        @ObservedObject var probe: ProbeState
        @FocusState private var nameFocused: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Text("New session")
                    .font(Tokens.Typography.rowTitle)
                ActivityChooser(store: store,
                                intentFocused: $nameFocused,
                                compact: true,
                                inlinePicker: true,
                                intentOverride: $probe.draftIntent,
                                workTypeOverride: $probe.draftWorkType,
                                pickerOpenOverride: $probe.isOpen) {}
                HStack(spacing: Tokens.Space.s) {
                    WorkTypePicker(selection: $probe.draftWorkType)
                    StartButton(title: "Start Focus", fills: true,
                                height: Tokens.Control.compactHeight) {}
                }
            }
            .padding(Tokens.Space.l)
            .frame(width: 300.zoomed)
            .zoomRoot()
        }
    }

    private static let sampleActivities: [(String, WorkType)] = [
        ("Browsing", .deepWork),
        ("Multiple Projects", .deepWork),
        ("Designing Apps", .deepWork),
        ("Writing & AI", .learning),
        ("Research", .learning),
        ("Code Refinement", .deepWork),
    ]

    @MainActor
    private static func seededStore() -> SessionStore {
        let store = FixtureFactory.store(for: .firstRun)
        for (name, workType) in sampleActivities {
            store.engine.store.rememberActivity(name: name, workType: workType)
        }
        store.refresh()
        return store
    }

    private static func inlineExpandCollapseKeepsFieldAnchoredAndClearsList() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = seededStore()
            defer { FixtureFactory.cleanUp() }

            let probe = ProbeState()
            let host = NSHostingView(rootView: PopoverProbeView(store: store, probe: probe))
            host.wantsLayer = true
            let topY: CGFloat = -9_000
            let initialFit = host.fittingSize
            let window = NSWindow(
                contentRect: NSRect(x: -10_000, y: topY - initialFit.height,
                                    width: max(1, initialFit.width), height: max(1, initialFit.height)),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
            defer {
                window.orderOut(nil)
                window.contentView = nil
                window.close()
            }

            func snapTopAnchored() {
                host.layoutSubtreeIfNeeded()
                let fit = host.fittingSize
                let nextFrame = NSRect(x: -10_000, y: topY - fit.height,
                                       width: max(1, fit.width), height: max(1, fit.height))
                window.setFrame(nextFrame, display: true)
                host.frame = NSRect(origin: .zero, size: nextFrame.size)
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }

            snapTopAnchored()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            snapTopAnchored()

            guard let textField = firstDescendant(in: host, matching: { $0 is NSTextField }) else {
                return ["inline ActivityChooser did not mount an NSTextField"]
            }

            let collapsedHeight = host.fittingSize.height
            let baselineTop = topOffset(of: textField, in: host)
            let initialRows = rowViews(in: host).count
            expect(initialRows == 0,
                   "collapsed inline chooser should mount 0 list rows, got \(initialRows)", &problems)

            @MainActor
            func sampleFieldStability(phase: String, requireRowsBelowField: Bool) {
                for delay in [0.0, 0.016, 0.035, 0.07] {
                    if delay > 0 {
                        RunLoop.main.run(until: Date().addingTimeInterval(delay))
                    }
                    host.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()

                    let frameTop = topOffset(of: textField, in: host)
                    expect(abs(frameTop - baselineTop) <= 2.0,
                           "\(phase) shifted the field frame from top \(baselineTop)pt to \(frameTop)pt", &problems)

                    if let presentedTop = presentedTopOffset(of: textField, in: host) {
                        expect(abs(presentedTop - baselineTop) <= 2.0,
                               "\(phase) animated the field layer from top \(baselineTop)pt to \(presentedTop)pt",
                               &problems)
                    }

                    if requireRowsBelowField {
                        let fieldBottom = bottomOffset(of: textField, in: host)
                        for row in rowViews(in: host) {
                            let rowTop = topOffset(of: row, in: host)
                            expect(rowTop >= fieldBottom - 2.0,
                                   "\(phase) placed a list row at \(rowTop)pt above field bottom \(fieldBottom)pt",
                                   &problems)
                        }
                    }
                }
            }

            // Expand inside a synchronously resized popover frame.
            probe.isOpen = true
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            snapTopAnchored()
            let expandedHeight = host.fittingSize.height
            expect(expandedHeight > collapsedHeight + 80,
                   "expanding inline chooser should grow the popover, got \(collapsedHeight)pt -> \(expandedHeight)pt",
                   &problems)
            let expandedRows = rowViews(in: host).count
            expect(expandedRows == sampleActivities.count,
                   "expanded inline chooser should mount \(sampleActivities.count) rows, got \(expandedRows)",
                   &problems)
            sampleFieldStability(phase: "expand", requireRowsBelowField: true)

            // Pinning the first activity adds the Pinned header + divider; unpinning removes them.
            if let item = store.recentActivities.first(where: { $0.name == "Designing Apps" }) {
                expect(store.pinActivity(item), "pinning Designing Apps should succeed", &problems)
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                snapTopAnchored()
                sampleFieldStability(phase: "pin", requireRowsBelowField: true)

                if let pinnedID = store.savedActivities.first?.id {
                    store.removeSavedActivity(id: pinnedID)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    snapTopAnchored()
                    sampleFieldStability(phase: "unpin", requireRowsBelowField: true)
                }
            }

            // Collapse: rows must leave immediately (no retiring list bleeding beneath the buttons)
            // and the field must remain anchored at its baseline top offset.
            probe.isOpen = false
            RunLoop.main.run(until: Date().addingTimeInterval(0.015))
            snapTopAnchored()
            let recollapsedHeight = host.fittingSize.height
            expect(abs(recollapsedHeight - collapsedHeight) <= 1.5,
                   "collapsing inline chooser should restore height \(collapsedHeight)pt, got \(recollapsedHeight)pt",
                   &problems)
            let lingeringRows = rowViews(in: host).count
            expect(lingeringRows == 0,
                   "collapsing inline chooser left \(lingeringRows) retiring list rows mounted", &problems)
            sampleFieldStability(phase: "collapse", requireRowsBelowField: false)

            return problems
        }
    }

    private static func inlineListVisibleInStillRender() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = seededStore()
            defer { FixtureFactory.cleanUp() }

            let probe = ProbeState()
            probe.isOpen = true
            let view = PopoverProbeView(store: store, probe: probe)
                .environment(\.rendersStill, true)
            let frame = StoryWorkspaceChecks.renderFrame(view, width: 320, height: 420)
            guard let bitmap = frame.bitmap,
                  let ground = bitmap.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB) else {
                return ["expanded inline chooser produced no bitmap"]
            }
            // The inline list card occupies roughly the middle third of the 420pt canvas.
            let yStart = bitmap.pixelsHigh / 3
            let yEnd = (bitmap.pixelsHigh * 2) / 3
            let xStart = bitmap.pixelsWide / 6
            let xEnd = (bitmap.pixelsWide * 5) / 6
            var painted = 0
            for y in stride(from: yStart, to: yEnd, by: 4) {
                for x in stride(from: xStart, to: xEnd, by: 4) {
                    guard let px = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if abs(px.redComponent - ground.redComponent) > 0.04
                        || abs(px.greenComponent - ground.greenComponent) > 0.04
                        || abs(px.blueComponent - ground.blueComponent) > 0.04 {
                        painted += 1
                    }
                }
            }
            expect(painted > 40,
                   "expanded inline chooser list should draw visibly in still renders, found \(painted) painted samples",
                   &problems)
            return problems
        }
    }

    @MainActor
    private static func firstDescendant(in view: NSView, matching: (NSView) -> Bool) -> NSView? {
        if matching(view) { return view }
        for subview in view.subviews {
            if let hit = firstDescendant(in: subview, matching: matching) { return hit }
        }
        return nil
    }

    @MainActor
    private static func rowViews(in view: NSView) -> [NSView] {
        var result: [NSView] = []
        if view is RevealWhenHighlighted.RowView {
            result.append(view)
        }
        for subview in view.subviews {
            result += rowViews(in: subview)
        }
        return result
    }

    @MainActor
    private static func topOffset(of view: NSView, in host: NSView) -> CGFloat {
        let rect = view.convert(view.bounds, to: host)
        return host.isFlipped ? rect.minY : (host.bounds.height - rect.maxY)
    }

    @MainActor
    private static func bottomOffset(of view: NSView, in host: NSView) -> CGFloat {
        let rect = view.convert(view.bounds, to: host)
        return host.isFlipped ? rect.maxY : (host.bounds.height - rect.minY)
    }

    @MainActor
    private static func presentedTopOffset(of view: NSView, in host: NSView) -> CGFloat? {
        guard let viewLayer = view.layer?.presentation(),
              let hostLayer = host.layer?.presentation() else {
            return nil
        }
        let rect = hostLayer.convert(viewLayer.bounds, from: viewLayer)
        return hostLayer.isGeometryFlipped ? rect.minY : (hostLayer.bounds.height - rect.maxY)
    }
}
