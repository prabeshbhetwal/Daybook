import AppKit
import Observation
import SwiftUI

/// The same cards stay mounted while editing. Each keeps its own layout
/// slot, and the drag changes only the offset of the held card and of any
/// neighbours that need to make room.
struct RailArrangeList<Card: View>: View {
    let kinds: [StoryTileKind]
    let spacing: CGFloat
    let isEditing: Bool
    let canEdit: Bool
    let title: (StoryTileKind) -> String
    let place: (StoryTileKind, Int) -> Void
    let begin: () -> Void
    let finish: () -> Void
    @ViewBuilder let card: (StoryTileKind) -> Card

    private nonisolated static var space: String { "rail-cards" }
    @State private var localDrag = RailCardDrag()
    @FocusState private var focused: StoryTileKind?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.storyShowsHeldCard) private var showsHeldCard
    #if DAYBOOK_VERIFICATION
    @Environment(\.railDragForVerification) private var railDragForVerification
    #endif

    private var drag: RailCardDrag {
        #if DAYBOOK_VERIFICATION
        if let railDragForVerification { return railDragForVerification }
        #endif
        return localDrag
    }

    var body: some View {
        // The stack sets the layer order. Only picking up or setting down a
        // card changes it, while pointer motion stays in RailCardPosition.
        let lifted = drag.lifted
        return VStack(spacing: spacing) {
            ForEach(kinds, id: \.self) { kind in
                RailCardPosition(motion: drag.position(of: kind)) {
                    card(kind)
                        .disabled(isEditing)
                        .allowsHitTesting(!isEditing)
                        .accessibilityHidden(isEditing)
                        .environment(\.railEditingCards, isEditing)
                        .contextMenu {
                            if canEdit && !isEditing { Button("Edit Cards", action: begin) }
                        }
                        .accessibilityActions {
                            if canEdit && !isEditing { Button("Edit Cards", action: begin) }
                        }
                        .overlay {
                            if isEditing, let index = kinds.firstIndex(of: kind) {
                                RailCardHandle(kind: kind, name: title(kind), index: index, kinds: kinds,
                                               drag: drag, focused: $focused, place: move, escape: escape)
                            }
                        }
                }
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(Self.space)) }) {
                    drag.measure(kind, frame: $0)
                }
                .zIndex(lifted == kind ? 1 : 0)
            }
        }
        .background(alignment: .topLeading) { RailDropWell(drag: drag) }
        .background { RailScrollReference(drag: drag).allowsHitTesting(false).accessibilityHidden(true) }
        .coordinateSpace(.named(Self.space))
        .onChange(of: kinds, initial: true) { _, kinds in drag.configure(kinds, spacing: spacing) }
        .onChange(of: spacing) { drag.configure(kinds, spacing: spacing) }
        .onChange(of: isEditing, initial: true) {
            if isEditing {
                focused = kinds.first
                if showsHeldCard { drag.showHeldCard() }
            } else {
                drag.reset()
            }
        }
        .background {
            if isEditing {
                Button("Done", action: escape)
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
            }
        }
        .onDisappear {
            if isEditing {
                drag.reset()
                NSCursor.arrow.set()
            }
        }
    }

    private func move(_ kind: StoryTileKind, to index: Int) {
        withAnimation(Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion)) {
            place(kind, index)
        }
    }

    private func escape() {
        if !drag.cancel() { finish() }
    }
}

/// Keeps the transform outside the card's content and inside its measured
/// slot. Pointer motion invalidates just this presentation layer.
private struct RailCardPosition<Content: View>: View {
    let motion: RailCardMotion
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let held = motion.isHeld
        let settle = Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion)
        return ZStack {
            content
                .overlay {
                    if held {
                        RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
                            .strokeBorder(StoryStyle.action, lineWidth: 1.5.zoomed)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .shadow(color: held ? .black.opacity(0.22) : .clear, radius: 8.zoomed, y: 4.zoomed)
                .offset(y: motion.offset)
                .animation(held ? nil : settle, value: motion.offset)
        }
    }
}

private struct RailCardHandle: View {
    let kind: StoryTileKind
    let name: String
    let index: Int
    let kinds: [StoryTileKind]
    let drag: RailCardDrag
    let focused: FocusState<StoryTileKind?>.Binding
    let place: (StoryTileKind, Int) -> Void
    let escape: () -> Void
    @GestureState private var isPressed = false
    @Environment(\.haptics) private var haptics

    var body: some View {
        Color.clear
            .overlay(alignment: .topLeading) {
                Image(systemName: "line.3.horizontal")
                    .font(Tokens.Typography.micro)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .padding(.top, 3.zoomed)
                    .padding(.leading, 3.zoomed)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous))
            .onHover { inside in
                if !drag.isHolding { (inside ? NSCursor.openHand : .arrow).set() }
            }
            .gesture(gesture)
            .help("Drag to move \(name)")
            .focusable()
            .focused(focused, equals: kind)
            .onKeyPress(.escape) {
                escape()
                return .handled
            }
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                let next = index + (press.key == .upArrow ? -1 : 1)
                guard kinds.indices.contains(next), !drag.isHolding else { return .handled }
                if press.modifiers.contains(.option) {
                    place(kind, next)
                } else {
                    focused.wrappedValue = kinds[next]
                }
                return .handled
            }
            .contextMenu {
                Button("Move Up") { move(to: index - 1) }.disabled(index == 0)
                Button("Move Down") { move(to: index + 1) }.disabled(index == kinds.count - 1)
                Divider()
                Button("Move to Top") { move(to: 0) }.disabled(index == 0)
                Button("Move to Bottom") { move(to: kinds.count - 1) }.disabled(index == kinds.count - 1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityValue("Position \(index + 1) of \(kinds.count)")
            .accessibilityActions {
                if index > 0 { Button("Move Up") { move(to: index - 1) } }
                if index < kinds.count - 1 { Button("Move Down") { move(to: index + 1) } }
            }
            .onChange(of: isPressed) { _, pressed in
                if !pressed { drag.release(kind) }
            }
            .task(id: isPressed) {
                guard isPressed else { return }
                // Only runs for the held gesture. Re-evaluate the landing
                // when the rail scrolls under a stationary pointer too.
                while !Task.isCancelled, drag.isHolding {
                    drag.scrollAtEdge()
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
    }

    private func move(to index: Int) {
        if !drag.isHolding { place(kind, index) }
    }

    private var gesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                if drag.update(kind, travel: value.translation.height) { NSCursor.closedHand.set() }
            }
            .onEnded { value in
                NSCursor.arrow.set()
                // Use the release event itself, which can cross another
                // midpoint after the final movement event.
                drag.drop(kind, travel: value.translation.height) { index in
                    place(kind, index)
                    haptics(.tileDropped)
                }
            }
    }
}

@Observable final class RailCardMotion {
    fileprivate(set) var offset: CGFloat = 0
    fileprivate(set) var isHeld = false
}

private struct RailDropWell: View {
    let drag: RailCardDrag
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
        Color.clear.overlay(alignment: .topLeading) {
            if let frame = drag.well {
                shape.fill(StoryStyle.action.opacity(0.12))
                    .overlay(shape.strokeBorder(StoryStyle.action.opacity(0.45), lineWidth: 1))
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
            }
        }
        .animation(Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion), value: drag.well)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Untransformed SwiftUI frames supply the slots. AppKit supplies the
/// pointer and scroll viewport in the same window even outside the rail.
@MainActor @Observable final class RailCardDrag {
    private struct Held {
        let kind: StoryTileKind
        let grab: CGFloat
        var point: NSPoint
    }

    private(set) var well: CGRect?
    private(set) var lifted: StoryTileKind?
    private let positions = Dictionary(uniqueKeysWithValues:
        StoryTileKind.allCases.map { ($0, RailCardMotion()) })
    @ObservationIgnored private var frames: [StoryTileKind: CGRect] = [:]
    @ObservationIgnored private var kinds: [StoryTileKind] = []
    @ObservationIgnored private var spacing: CGFloat = 0
    @ObservationIgnored private var held: Held?
    @ObservationIgnored private var completeDrop: ((Int) -> Void)?
    @ObservationIgnored private var shownLanding: Int?
    @ObservationIgnored private var cancelled: StoryTileKind?
    @ObservationIgnored private var snapshotsHoldCard = false
    @ObservationIgnored weak var reference: NSView?

    var isHolding: Bool { held != nil }

    func position(of kind: StoryTileKind) -> RailCardMotion { positions[kind]! }

    #if DAYBOOK_VERIFICATION
    func measuredFrame(of kind: StoryTileKind) -> CGRect? { frames[kind] }
    #endif

    func configure(_ kinds: [StoryTileKind], spacing: CGFloat) {
        self.kinds = kinds
        self.spacing = spacing
        if let held, !kinds.contains(held.kind) { reset() }
        frames = frames.filter { kinds.contains($0.key) }
        refresh(layoutChanged: true)
    }

    func measure(_ kind: StoryTileKind, frame: CGRect) {
        frames[kind] = frame
        refresh(layoutChanged: true)
    }

    func showHeldCard() {
        snapshotsHoldCard = true
        refresh(layoutChanged: true)
    }

    func update(_ kind: StoryTileKind, travel: CGFloat) -> Bool {
        guard let point = pointerInWindow() else { return false }
        return update(kind, at: point, travel: travel)
    }

    private func pointerInWindow() -> NSPoint? {
        guard let window = reference?.window else { return nil }
        let event = NSApp.currentEvent
        let mouse: NSPoint? = event.flatMap { event in
            event.window == window && [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type)
                ? event.locationInWindow : nil
        }
        return mouse ?? window.mouseLocationOutsideOfEventStream
    }

    func update(_ kind: StoryTileKind, at point: NSPoint, travel: CGFloat) -> Bool {
        guard cancelled != kind, let reference, let frame = frames[kind] else { return false }
        if held == nil {
            let grab = reference.convert(point, from: nil).y - travel - frame.minY
            held = Held(kind: kind, grab: grab, point: point)
            lifted = kind
        } else if held?.kind == kind {
            held?.point = point
        } else {
            return false
        }
        refresh()
        return true
    }

    func drop(_ kind: StoryTileKind, travel: CGFloat, place: @escaping (Int) -> Void) {
        guard let point = pointerInWindow() else { return }
        drop(kind, at: point, travel: travel, place: place)
    }

    func drop(_ kind: StoryTileKind, at point: NSPoint, travel: CGFloat, place: @escaping (Int) -> Void) {
        guard held?.kind == kind, update(kind, at: point, travel: travel) else { return }
        // If release and a layout change arrive together, use the first
        // complete set of fresh frames to settle the card.
        completeDrop = place
        refresh()
    }

    func cancel() -> Bool {
        guard let held else { return false }
        let mouseStillDown = completeDrop == nil
        reset()
        if mouseStillDown { cancelled = held.kind }
        NSCursor.arrow.set()
        return true
    }

    func reset() {
        held = nil
        if lifted != nil { lifted = nil }
        completeDrop = nil
        shownLanding = nil
        snapshotsHoldCard = false
        clearOffsets()
    }

    func release(_ kind: StoryTileKind) {
        if held?.kind == kind, completeDrop == nil { reset() }
        if cancelled == kind { cancelled = nil }
    }

    private var measured: [CGRect]? {
        let measured = kinds.compactMap { frames[$0] }
        // A card may be inserted while measuring. Wait for the new layout
        // instead of using stale frames that overlap or are out of order.
        guard measured.count == kinds.count,
              zip(measured, measured.dropFirst()).allSatisfy({ previous, next in previous.maxY <= next.minY }) else {
            return nil
        }
        return measured
    }

    private var heldTop: CGFloat? {
        guard let held, let reference else { return nil }
        return reference.convert(held.point, from: nil).y - held.grab
    }

    private func refresh(layoutChanged: Bool = false) {
        guard let measured else {
            // Still follow the pointer while SwiftUI measures a new layout.
            if let held, let top = heldTop, let frame = frames[held.kind] {
                setPosition(held.kind, offset: top - frame.minY, held: true)
            }
            return
        }
        if let held, let start = kinds.firstIndex(of: held.kind), let top = heldTop {
            let landing = StoryTileKind.landing(from: start, top: top, frames: measured)
            if let completeDrop {
                reset()
                if landing != start { completeDrop(landing) }
            } else if layoutChanged || shownLanding != landing {
                preview(start: start, top: top, landing: landing, frames: measured)
            } else {
                setPosition(held.kind, offset: top - measured[start].minY, held: true)
            }
        } else if snapshotsHoldCard, let start = kinds.firstIndex(of: .mac),
                  measured.indices.contains(start + 1) {
            let top = measured[start + 1].midY - measured[start].height * 0.65
            let landing = StoryTileKind.landing(from: start, top: top, frames: measured)
            preview(start: start, top: top, landing: landing, frames: measured)
        }
    }

    private func preview(start: Int, top: CGFloat, landing: Int, frames: [CGRect]) {
        if lifted != kinds[start] { lifted = kinds[start] }
        shownLanding = landing
        var order = Array(kinds.indices)
        order.remove(at: start)
        order.insert(start, at: landing)
        var y = frames[0].minY
        for index in order {
            let frame = frames[index]
            let isHeld = index == start
            if isHeld {
                let next = CGRect(x: frame.minX, y: y, width: frame.width, height: frame.height)
                if well != next { well = next }
            }
            setPosition(kinds[index], offset: (isHeld ? top : y) - frame.minY, held: isHeld)
            y += frame.height + spacing
        }
    }

    private func clearOffsets() {
        if well != nil { well = nil }
        for kind in StoryTileKind.allCases { setPosition(kind, offset: 0, held: false) }
    }

    private func setPosition(_ kind: StoryTileKind, offset: CGFloat, held: Bool) {
        let motion = position(of: kind)
        if motion.isHeld != held { motion.isHeld = held }
        // Avoid invalidating neighbours due to subpixel layout differences.
        let y = held || abs(offset) > 0.5 ? offset : 0
        if motion.offset != y { motion.offset = y }
    }

    func scrollAtEdge() {
        guard let held, let scroll = reference?.enclosingScrollView,
              let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let pointer = clip.convert(held.point, from: nil)
        let bounds = clip.bounds
        let edge = min(40.zoomed, bounds.height / 4)
        let distance = min(edge, pointer.y - bounds.minY) - min(edge, bounds.maxY - pointer.y)
        let step = 14.zoomed * min(1, max(-1, distance / max(1, edge)))
        guard step != 0 else { return }
        let low = document.frame.minY
        let high = max(low, document.frame.maxY - bounds.height)
        let next = min(high, max(low, bounds.minY + step))
        guard next != bounds.minY else { return }
        clip.scroll(to: NSPoint(x: bounds.minX, y: next))
        scroll.reflectScrolledClipView(clip)
        refresh()
    }
}

private struct RailScrollReference: NSViewRepresentable {
    let drag: RailCardDrag

    func makeNSView(context: Context) -> NSView {
        let view = ReferenceView()
        drag.reference = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class ReferenceView: NSView {
        override var isFlipped: Bool { true }
    }
}

#if DAYBOOK_VERIFICATION
private struct RailDragForVerificationKey: EnvironmentKey {
    static let defaultValue: RailCardDrag? = nil
}

extension EnvironmentValues {
    var railDragForVerification: RailCardDrag? {
        get { self[RailDragForVerificationKey.self] }
        set { self[RailDragForVerificationKey.self] = newValue }
    }
}
#endif
