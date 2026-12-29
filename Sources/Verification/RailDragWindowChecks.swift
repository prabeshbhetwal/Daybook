import AppKit
import Observation
import SwiftUI

/// Run the real rail in an isolated window. A headless runner that cannot
/// move SwiftUI's recogniser still exercises the same controller and clip view.
enum RailDragWindowChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("The Story rail settles after moves, Escape, a new card and scrolling at the edge", dragInWindow)
    ]

    private static func dragInWindow() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let base: [StoryTileKind] = [.focus, .mac, .apps, .rhythm, .streak]
            let oneDown: [StoryTileKind] = [.mac, .focus, .apps, .rhythm, .streak]
            let rail = Harness(order: base, height: 540)
            defer { rail.window.close() }
            guard let origin = rail.centre(of: .focus), let next = rail.centre(of: .mac) else {
                return ["The offscreen rail never measured its first two cards"]
            }

            print("  [NOTE] Sending local AppKit mouse events to the offscreen rail.")
            rail.down(at: origin)
            rail.move(to: next)
            let eventLift = rail.drag.lifted
            let eventOffset = rail.drag.position(of: .focus).offset
            rail.up(at: next)
            if eventLift != .focus || eventOffset == 0 {
                print("  [NOTE] Offscreen rail events reached NSApp (\(rail.events)), "
                      + "but SwiftUI reported lifted=\(String(describing: eventLift)), offset=\(eventOffset). "
                      + "Driving RailCardDrag in the hosted rail for every scenario.")
                rail.native = false
                rail.restore(base)
                rail.down(at: origin)
                rail.move(to: next)
                rail.up(at: next)
            } else {
                print("  [NOTE] Offscreen rail picked up and moved a card using AppKit events.")
            }
            assertSettled(rail, order: oneDown, scenario: "one place down", problems: &problems)

            rail.restore(base)
            rail.down(at: origin)
            rail.move(to: next)
            rail.move(to: origin)
            rail.up(at: origin)
            assertSettled(rail, order: base, scenario: "back at its start", problems: &problems)

            rail.down(at: origin)
            rail.move(to: next)
            expect(rail.drag.lifted == .focus && rail.drag.position(of: .focus).offset != 0,
                   "Escape needs a lifted and displaced focus card", &problems)
            rail.escape()
            assertSettled(rail, order: base, scenario: "Escape before mouse up", problems: &problems)
            expect(rail.model.finishCount == 0, "Escape while held should keep editing", &problems)
            rail.move(to: next)
            rail.up(at: next)
            assertSettled(rail, order: base, scenario: "mouse up after Escape", problems: &problems)

            rail.down(at: origin)
            rail.move(to: next)
            let inserted: [StoryTileKind] = [.focus, .pomodoro, .mac, .apps, .rhythm, .streak]
            rail.model.order = inserted
            rail.settle()
            if let newTarget = rail.centre(of: .mac) {
                expect(rail.drag.lifted == .focus, "the focus card should stay held when Pomodoro appears", &problems)
                rail.move(to: newTarget)
                rail.up(at: newTarget)
                assertSettled(rail, order: [.pomodoro, .mac, .focus, .apps, .rhythm, .streak],
                              scenario: "Pomodoro appears during a drag", problems: &problems)
            } else {
                problems.append("the rail never measured the layout with Pomodoro")
                rail.up(at: next)
            }

            let short = Harness(order: base, height: 155)
            short.native = rail.native
            defer { short.window.close() }
            guard let first = short.centre(of: .focus), let clip = short.drag.reference?.enclosingScrollView?.contentView else {
                return problems + ["The short rail did not expose a scroll viewport"]
            }
            let before = clip.bounds.minY
            let bounds = clip.bounds
            let edgeY = clip.isFlipped ? bounds.maxY - 2 : bounds.minY + 2
            let edge = clip.convert(NSPoint(x: bounds.midX, y: edgeY), to: nil)
            short.down(at: first)
            short.move(to: edge)
            expect(short.drag.lifted == .focus, "edge scrolling needs a held card", &problems)
            if short.native {
                short.settle(1)
            } else {
                for _ in 0..<60 { short.drag.scrollAtEdge() }
                short.settle()
            }
            let after = clip.bounds.minY
            expect(abs(after - before) > 12, "the viewport should scroll near its lower edge, got \(before) → \(after)", &problems)
            short.up(at: edge)
            assertSettled(short, order: [.mac, .apps, .rhythm, .streak, .focus],
                          scenario: "drop after edge scrolling", problems: &problems)
            return problems
        }
    }

    @MainActor private static func assertSettled(_ rail: Harness, order: [StoryTileKind], scenario: String,
                                                problems: inout [String]) {
        expect(rail.model.order == order,
               "\(scenario) should give \(order), got \(rail.model.order)", &problems)
        let displacement = StoryTileKind.allCases.filter {
            let motion = rail.drag.position(of: $0)
            return motion.offset != 0 || motion.isHeld
        }
        expect(displacement.isEmpty && !rail.drag.isHolding && rail.drag.lifted == nil && rail.drag.well == nil,
               "\(scenario) left drag state behind: displaced=\(displacement), lifted=\(String(describing: rail.drag.lifted))",
               &problems)
    }

    @MainActor @Observable fileprivate final class Model {
        var order: [StoryTileKind]
        var finishCount = 0

        init(order: [StoryTileKind]) { self.order = order }

        func place(_ kind: StoryTileKind, _ index: Int) {
            order = StoryTileKind.placing(kind, at: index, among: order, in: order)
        }
    }

    private struct HostedRail: View {
        let model: Model
        let drag: RailCardDrag
        let height: CGFloat

        var body: some View {
            ScrollView {
                RailArrangeList(kinds: model.order, spacing: Tokens.Space.s, isEditing: true, canEdit: true,
                                title: { $0.title }, place: model.place, begin: {}, finish: { model.finishCount += 1 }) { kind in
                    Text(kind.title)
                        .frame(maxWidth: .infinity)
                        .frame(height: heightOfCard(kind).zoomed)
                        .background(StoryStyle.card)
                }
            }
            .frame(width: 280.zoomed, height: height)
            .environment(\.railDragForVerification, drag)
            .transaction { $0.disablesAnimations = true }
        }

        private func heightOfCard(_ kind: StoryTileKind) -> CGFloat {
            switch kind {
            case .focus: return 65
            case .pomodoro: return 45
            case .mac: return 105
            case .apps: return 80
            case .rhythm: return 115
            case .streak: return 60
            }
        }
    }

    @MainActor private final class Harness {
        let model: Model
        let drag = RailCardDrag()
        let window: NSWindow
        var native = true
        private(set) var events: [String] = []
        private var source: StoryTileKind = .focus
        private var origin: NSPoint = .zero
        private var sequence = 0

        init(order: [StoryTileKind], height: CGFloat) {
            model = Model(order: order)
            let frame = NSRect(x: -10_000, y: -10_000, width: 280.zoomed, height: height.zoomed)
            window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: HostedRail(model: model, drag: drag, height: frame.height))
            window.makeKeyAndOrderFront(nil)
            window.setFrameOrigin(frame.origin)
            settle(0.18)
        }

        func settle(_ delay: TimeInterval = 0.08) {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
        }

        func restore(_ order: [StoryTileKind]) {
            drag.reset()
            drag.release(source)
            model.order = order
            settle()
        }

        func centre(of kind: StoryTileKind) -> NSPoint? {
            guard let frame = drag.measuredFrame(of: kind), let reference = drag.reference else { return nil }
            return reference.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
        }

        func down(at point: NSPoint) {
            origin = point
            source = .focus
            if native {
                mouse(.leftMouseDown, mask: .leftMouseDown, at: point)
            } else {
                _ = drag.update(source, at: point, travel: 0)
            }
        }

        func move(to point: NSPoint) {
            if native {
                mouse(.leftMouseDragged, mask: .leftMouseDragged, at: point)
            } else {
                _ = drag.update(source, at: point, travel: travel(to: point))
            }
        }

        func up(at point: NSPoint) {
            if native {
                mouse(.leftMouseUp, mask: .leftMouseUp, at: point)
            } else {
                drag.drop(source, at: point, travel: travel(to: point), place: { self.model.place(self.source, $0) })
                drag.release(source)
            }
            settle()
        }

        func escape() {
            if native {
                let escape = "\u{1b}"
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil,
                                              characters: escape, charactersIgnoringModifiers: escape,
                                              isARepeat: false, keyCode: 53)
                dispatch(event, mask: .keyDown)
            } else if !drag.cancel() {
                model.finishCount += 1
            }
        }

        private func travel(to point: NSPoint) -> CGFloat {
            guard let reference = drag.reference else { return 0 }
            return reference.convert(point, from: nil).y - reference.convert(origin, from: nil).y
        }

        private func mouse(_ type: NSEvent.EventType, mask: NSEvent.EventTypeMask, at point: NSPoint) {
            sequence += 1
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           eventNumber: sequence, clickCount: 1,
                                           pressure: type == .leftMouseUp ? 0 : 1)
            dispatch(event, mask: mask)
        }

        private func dispatch(_ event: NSEvent?, mask: NSEvent.EventTypeMask) {
            guard let event else { return }
            NSApp.postEvent(event, atStart: true)
            if let pending = NSApp.nextEvent(matching: mask, until: Date().addingTimeInterval(0.1),
                                              inMode: .default, dequeue: true) {
                events.append("\(pending.type)")
                NSApp.sendEvent(pending)
            }
            settle()
        }
    }
}
