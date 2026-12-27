import AppKit
import SwiftUI

/// The rail's cards while they are being put in order: each folds to one
/// solid row of the same height, so all of them are in view and every place
/// is the same distance from the next.
///
/// A picked-up card lifts and follows the pointer, the others move aside, and
/// a well shows where it will land. It is a gesture inside the rail rather
/// than a system drag: a system drag left the card behind, had no place for
/// "after this one", and could be dropped into any text field as a word.
struct RailArrangeList: View {
    let kinds: [StoryTileKind]
    let title: (StoryTileKind) -> String
    /// The card and the place it was given, counted among `kinds`.
    let place: (StoryTileKind, Int) -> Void
    /// Escape with no card in hand.
    let finish: () -> Void

    private struct Held: Equatable {
        let kind: StoryTileKind
        let start: Int
        var offset: CGFloat
    }

    private static let space = "rail-arrange"

    @State private var held: Held?
    /// Set when Escape puts a card back while the button is still down, so the
    /// rest of that drag moves nothing.
    @State private var isCancelled = false
    /// SwiftUI resets this however the drag ends, including the ends that
    /// never reach `onEnded`.
    @GestureState private var isPressed = false
    @FocusState private var focused: StoryTileKind?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.haptics) private var haptics

    static var rowHeight: CGFloat { 46.zoomed }
    private static var stride: CGFloat { rowHeight + Tokens.Space.s }

    private func landing(from start: Int, offset: CGFloat) -> Int {
        StoryTileKind.landing(from: start, offset: Double(offset),
                              stride: Double(Self.stride), count: kinds.count)
    }

    var body: some View {
        ScrollViewReader { scroller in
            list
                // On a short window the next place can be out of sight, and a
                // held card cannot be let go to scroll to it.
                .onChange(of: held.map { landing(from: $0.start, offset: $0.offset) }) { old, new in
                    guard let new, let from = old ?? held?.start, new != from else { return }
                    let next = min(max(new + (new > from ? 1 : -1), 0), kinds.count - 1)
                    withAnimation(settle) { scroller.scrollTo(Place(index: next)) }
                }
        }
    }

    /// Names a place in the list, whichever card is in it.
    private struct Place: Hashable { let index: Int }

    private var list: some View {
        let landing = held.map { self.landing(from: $0.start, offset: $0.offset) }
        let order = held.map { StoryTileKind.placing($0.kind, at: landing ?? $0.start, among: kinds, in: kinds) } ?? kinds
        return ZStack(alignment: .top) {
            // The cards are drawn at an offset, which scrolling cannot find,
            // so each place also has a clear mark in the layout.
            VStack(spacing: Tokens.Space.s) {
                ForEach(kinds.indices, id: \.self) { index in
                    Color.clear.frame(height: Self.rowHeight).id(Place(index: index))
                }
            }
            .accessibilityHidden(true)
            if let landing {
                RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
                    .fill(StoryStyle.action.opacity(0.12))
                    .overlay(RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
                        .strokeBorder(StoryStyle.action.opacity(0.45), lineWidth: 1))
                    .frame(height: Self.rowHeight)
                    .offset(y: CGFloat(landing) * Self.stride)
                    .animation(settle, value: landing)
                    .accessibilityHidden(true)
            }
            ForEach(kinds, id: \.self) { kind in
                card(kind, index: order.firstIndex(of: kind) ?? 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .frame(height: max(0, CGFloat(kinds.count) * Self.stride - Tokens.Space.s), alignment: .top)
        .coordinateSpace(.named(Self.space))
        .onChange(of: isPressed) { _, pressed in
            guard !pressed else { return }
            held = nil
            isCancelled = false
        }
        // A card can come or go while one is held (a Pomodoro starts); the
        // places it was measured against are no longer there.
        .onChange(of: kinds) { putBack() }
        .background {
            Button("Done Arranging") { held == nil ? finish() : putBack() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onDisappear { NSCursor.arrow.set() }
    }

    private var settle: Animation? {
        Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion)
    }

    private func putBack() {
        guard held != nil else { return }
        held = nil
        isCancelled = isPressed
    }

    // MARK: - One card

    private func card(_ kind: StoryTileKind, index: Int) -> some View {
        let isHeld = held?.kind == kind
        let rest = CGFloat(index) * Self.stride
        let y = isHeld ? CGFloat(held?.start ?? 0) * Self.stride + (held?.offset ?? 0) : rest
        let shape = RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
        let isFirst = index == 0
        let isLast = index == kinds.count - 1
        let name = title(kind)
        return HStack(spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.s) {
                Image(systemName: "line.3.horizontal")
                    .font(Tokens.Typography.control)
                    .foregroundStyle(StoryStyle.supportingInk)
                Image(systemName: kind.symbolName)
                    .font(Tokens.Typography.control)
                    .foregroundStyle(StoryStyle.action)
                    .frame(width: 20.zoomed)
                Text(name)
                    .font(Tokens.Typography.rowTitle)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active: (held == nil ? NSCursor.openHand : .closedHand).set()
                case .ended: if held == nil { NSCursor.arrow.set() }
                }
            }
            .gesture(drag(kind))
            .help("Drag to move \(name)")
            // The arrows are the same move for a pointer that cannot hold.
            arrow("chevron.up", "Move \(name) up", disabled: isFirst) { place(kind, index - 1) }
            arrow("chevron.down", "Move \(name) down", disabled: isLast) { place(kind, index + 1) }
        }
        .padding(.leading, Tokens.Space.m)
        .padding(.trailing, Tokens.Space.s)
        .frame(height: Self.rowHeight)
        .background(StoryStyle.card, in: shape)
        .overlay(shape.strokeBorder(isHeld ? StoryStyle.action : StoryStyle.line, lineWidth: 1))
        .shadow(color: .black.opacity(isHeld ? 0.22 : 0), radius: 10.zoomed, y: 4.zoomed)
        .scaleEffect(isHeld && !reduceMotion ? 1.03 : 1)
        .animation(settle, value: isHeld)
        .contentShape(.focusEffect, shape)
        .focusable()
        .focused($focused, equals: kind)
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            let step = press.key == .upArrow ? -1 : 1
            guard kinds.indices.contains(index + step) else { return .handled }
            if press.modifiers.contains(.option) {
                place(kind, index + step)
            } else {
                focused = kinds[index + step]
            }
            return .handled
        }
        .contextMenu {
            Button("Move Up") { place(kind, index - 1) }.disabled(isFirst)
            Button("Move Down") { place(kind, index + 1) }.disabled(isLast)
            Divider()
            Button("Move to Top") { place(kind, 0) }.disabled(isFirst)
            Button("Move to Bottom") { place(kind, kinds.count - 1) }.disabled(isLast)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue("Position \(index + 1) of \(kinds.count)")
        // Offered only where they can act, so VoiceOver never lists a move
        // that would do nothing.
        .accessibilityActions {
            if !isFirst { Button("Move Up") { place(kind, index - 1) } }
            if !isLast { Button("Move Down") { place(kind, index + 1) } }
        }
        // Not animated while held: the card stays under the pointer.
        .offset(y: y)
        .animation(isHeld ? nil : settle, value: y)
        .zIndex(isHeld ? 1 : 0)
    }

    private func arrow(_ symbol: String, _ label: String, disabled: Bool,
                       action: @escaping () -> Void) -> some View {
        IconButton(systemImage: symbol, help: label, action: action)
            .disabled(disabled)
            .opacity(disabled ? 0.3 : 1)
    }

    /// No minimum distance, so the card lifts as soon as it is pressed.
    private func drag(_ kind: StoryTileKind) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                guard !isCancelled else { return }
                if held?.kind == kind {
                    held?.offset = value.translation.height
                } else if held == nil, let start = kinds.firstIndex(of: kind) {
                    held = Held(kind: kind, start: start, offset: value.translation.height)
                }
                NSCursor.closedHand.set()
            }
            .onEnded { value in
                NSCursor.openHand.set()
                guard !isCancelled, let held, held.kind == kind else { return }
                // Where it was let go, not the last movement before that: a
                // quick drop can cross into another place in between.
                let landing = self.landing(from: held.start, offset: value.translation.height)
                self.held = nil
                guard landing != held.start else { return }
                place(kind, landing)
                haptics(.tileDropped)
            }
    }
}
