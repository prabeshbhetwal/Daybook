import SwiftUI
import AppKit

/// Native focus/action target over the existing SwiftUI answer visuals. This
/// keeps Return and Space local to the focused answer on macOS 13 and avoids a
/// window-scoped default shortcut that could fire from History search.
final class AwayAnswerNSButton: NSButton {
    var onHoverChange: ((Bool) -> Void)?
    var onPressChange: ((Bool) -> Void)?
    private var hoverArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChange?(false)
    }

    /// Accepting first responder unconditionally lets Tab reach an answer
    /// without Full Keyboard Access; it also means a click focuses it. The
    /// ring is for keyboard-arrived focus only, as with the scope control.
    override func mouseDown(with event: NSEvent) {
        focusRingType = .none
        onPressChange?(true)
        defer { onPressChange?(false) }
        super.mouseDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        focusRingType = .default
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        focusRingType = .default
        let commandModifiers: NSEvent.ModifierFlags = [.command, .option, .control]
        if event.modifierFlags.intersection(commandModifiers).isEmpty,
           event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 49 {
            // A key still held from before was pressed for something else.
            if !event.isARepeat { performClick(nil) }
        } else {
            super.keyDown(with: event)
        }
    }
}

private struct AwayAnswerNativeButton: NSViewRepresentable {
    let label: String
    let onHoverChange: (Bool) -> Void
    let onPressChange: (Bool) -> Void
    let action: () -> Void

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func activate() { action() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeNSView(context: Context) -> AwayAnswerNSButton {
        let button = AwayAnswerNSButton(title: "", target: context.coordinator,
                                        action: #selector(Coordinator.activate))
        button.isBordered = false
        button.isTransparent = true
        button.focusRingType = .default
        configure(button, coordinator: context.coordinator)
        return button
    }

    func updateNSView(_ button: AwayAnswerNSButton, context: Context) {
        configure(button, coordinator: context.coordinator)
    }

    private func configure(_ button: AwayAnswerNSButton, coordinator: Coordinator) {
        coordinator.action = action
        button.onHoverChange = onHoverChange
        button.onPressChange = onPressChange
        button.setAccessibilityRole(.button)
        // The label already ends with the caption; help repeating it made
        // VoiceOver read every answer's caption twice.
        button.setAccessibilityLabel(label)
    }
}

/// The four answers to "what was that?", as one grid used by every surface that
/// asks: the popover card, the dashboard card, the quick prompt, the full
/// prompt. Header says how long and when; the recommended answer is filled.
struct AwayAnswerGrid: View {
    let away: TimeInterval
    var range: (start: Date, end: Date)?
    var showsCaptions: Bool = false
    var compact: Bool = false
    /// What answering means for the work in hand — "Deep work continues — 2h
    /// 14m so far." Falls back to the bare fact when the caller has none.
    var note: String?
    var error: String?
    var onRetry: (() -> Void)?
    let onAnswer: (UserDecision) -> Bool
    /// A name for the break, in the user's words — "dinner", "a call" — so it
    /// reaches the record. Nil hides the field. At most 24 characters: it has
    /// to fit on a timeline label.
    var onReason: ((String) -> Bool)?
    @StateObject private var reason = AwayReasonDraft()
    @FocusState private var reasonFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One set of metrics for the buttons and the field, so the field is the
    /// same height as the row above it and the text sits with air below it.
    /// SF Rounded, as the hero numerals already are. SF Pro's lowercase t is
    /// short with a slant-cut top, which at button size reads as a chopped
    /// letter — it is the typeface, not clipping (verified against plain
    /// AppKit), and Rounded's terminals make the same glyph read whole.
    private var controlFont: Font {
        Tokens.Typography.answer(compact: compact)
    }
    private var controlVerticalPadding: CGFloat {
        compact ? 9.zoomed : (showsCaptions ? Tokens.Space.m : 11.zoomed)
    }
    private var controlHorizontalPadding: CGFloat { compact ? Tokens.Space.m : Tokens.Space.l }

    private struct Answer: Identifiable {
        let decision: UserDecision
        let title: String
        let caption: String
        let prominent: Bool
        var id: String { decision.rawValue }
    }

    private var answers: [Answer] {
        [
            // "Not counted" is the header's to say, once; each caption says
            // what its answer leaves behind.
            Answer(decision: .tookBreak, title: "It Was a Break",
                   caption: "Saved as a break in your day", prominent: true),
            Answer(decision: .mergeTime, title: "I Was Working",
                   caption: "Count it as work on this session", prominent: false),
            Answer(decision: .continueSession, title: "I Was Away",
                   caption: "Left uncounted in your day", prominent: false),
            Answer(decision: .resetTimer, title: "Start Fresh",
                   caption: "End that session where you left, begin a new one",
                   prominent: false)
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? Tokens.Space.s : Tokens.Space.m) {
            header
            Text(note ?? "Not counted. Your session is still running.")
                .font(compact ? Tokens.Typography.caption : Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: Tokens.Space.s) {
                // Each row is as tall as its taller answer and no taller, so
                // a caption that wraps does not leave its neighbour short.
                HStack(spacing: Tokens.Space.s) {
                    button(answers[0])
                    button(answers[1])
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Tokens.Space.s) {
                    button(answers[2])
                    button(answers[3])
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if onReason != nil { reasonField }
            if let error {
                let errorShape = RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
                VStack(alignment: .leading, spacing: 6.zoomed) {
                    Label("Answer not saved", systemImage: "exclamationmark.triangle")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(Tokens.Colour.danger)
                    Text(error).font(Tokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                    if let onRetry {
                        Button("Retry Saving", action: onRetry)
                            .buttonStyle(StoryLinkStyle())
                            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                    }
                }
                .padding(Tokens.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tokens.Colour.danger.opacity(0.10), in: errorShape)
                .overlay(errorShape.strokeBorder(Tokens.Colour.danger.opacity(0.28), lineWidth: 1))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Answer not saved")
            }
        }
        .onChange(of: range?.start) { reason.text = "" }
        .announcesChanges(to: error.map { "Answer not saved. \($0)" })
    }

    /// One line: a word or three for what the break was. Return logs it as a
    /// break under that name; the field empties for next time.
    private var reasonField: some View {
        let hasText = !reason.text.trimmingCharacters(in: .whitespaces).isEmpty
        let normalisedLength = reason.text.split(whereSeparator: \.isWhitespace).joined(separator: " ").count
        let topPad = hasText ? max(1.zoomed, controlVerticalPadding - 3.zoomed)
                             : controlVerticalPadding - 1.zoomed
        let bottomPad = hasText ? max(3.zoomed, controlVerticalPadding - 1.zoomed)
                                : controlVerticalPadding + 1.zoomed
        return HStack(spacing: Tokens.Space.s) {
            HStack(spacing: Tokens.Space.s) {
                Image(systemName: "pencil.line")
                    .font(compact ? Tokens.Typography.label : Tokens.Typography.control)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
                TextField("Name it: dinner, a call, a walk", text: $reason.text)
                    .textFieldStyle(.plain)
                    .font(Tokens.Typography.answer(compact: compact, field: true))
                    .focused($reasonFocused)
                    .onSubmit(submitReason)
                    .accessibilityLabel("Break name")
            }
            .padding(.leading, controlHorizontalPadding)
            // Same vertical room as the buttons (and the same optical shift), less
            // the submit circle's overhang, so the field matches the row above.
            .padding(.top, topPad)
            .padding(.bottom, bottomPad)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { reasonFocused = true }

            if normalisedLength >= 20 {
                Text("\(normalisedLength)/24")
                    .font(Tokens.Typography.meta.monospacedDigit())
                    .foregroundStyle(normalisedLength > 24
                                     ? AnyShapeStyle(Tokens.Colour.danger)
                                     : AnyShapeStyle(StoryStyle.supportingInk))
                    .fixedSize()
                    .help("Break names keep up to 24 characters.")
                    .accessibilityLabel("\(normalisedLength) of 24 characters")
            }

            // Appears with the first character; Return does the same thing.
            if hasText {
                SubmitArrowButton(help: "Save Reason (Return)", label: "Save the reason", action: submitReason)
                    .transition(Tokens.Motion.transition(.scale(scale: 0.9).combined(with: .opacity), reduceMotion: reduceMotion))
            }
        }
        .padding(.trailing, controlHorizontalPadding)
        .animation(Tokens.Motion.animation(Tokens.Motion.reveal, reduceMotion: reduceMotion),
                   value: hasText)
        .fieldFocusChrome(reasonFocused)
        .help("Name the break and it is written down under that name")
    }

    private func submitReason() {
        guard let onReason else { return }
        reason.submit(using: onReason)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            Label("Away \(Tokens.duration(away))", systemImage: "moon.zzz.fill")
                .font(compact ? Tokens.Typography.rowTitle : Tokens.Typography.heading)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(StoryStyle.attentionInk)
                .accessibilityLabel("Away \(DurationText.spoken(in: Tokens.duration(away)))")
            if let range {
                Text(Tokens.timeRange(range.start, range.end))
                    .font(compact ? Tokens.Typography.caption : Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func button(_ answer: Answer) -> some View {
        AwayAnswerCard(
            title: answer.title,
            caption: answer.caption,
            prominent: answer.prominent,
            showsCaptions: showsCaptions,
            controlFont: controlFont,
            horizontalPadding: controlHorizontalPadding,
            verticalPadding: controlVerticalPadding,
            onActivate: {
                if onAnswer(answer.decision) { reason.text = "" }
            }
        )
    }
}

private struct AwayAnswerCard: View {
    let title: String
    let caption: String
    let prominent: Bool
    let showsCaptions: Bool
    let controlFont: Font
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let onActivate: () -> Void
    @StateObject private var hovered = BoolBox()
    @StateObject private var pressed = BoolBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
        VStack(alignment: .leading, spacing: 2.zoomed) {
            Text(title)
                .font(controlFont)
            if showsCaptions {
                Text(caption)
                    .font(Tokens.Typography.body)
                    // Keep recommended caption above 4.5:1 WCAG AA contrast on focus blue.
                    .opacity(prominent ? 0.96 : 0.85)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
        .padding(.horizontal, horizontalPadding)
        // Optically centred: SF's line box carries more headroom than
        // descent, so equal padding leaves the glyphs sitting low and the
        // tails reading as tight against the edge. Measured at 2×: 23 px
        // above the ink, 20 px below — hence a point shifted downward.
        .padding(.top, verticalPadding - 1.zoomed)
        .padding(.bottom, verticalPadding + 1.zoomed)
        // Bounded by the row's fixed height, so this fills the row and
        // not the window.
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack {
                shape.fill(prominent ? AnyShapeStyle(Tokens.Colour.focus)
                                     : AnyShapeStyle(Tokens.Colour.elevated))
                if hovered.value {
                    shape.fill(Tokens.Colour.hover)
                }
            }
        }
        .foregroundStyle(prominent ? AnyShapeStyle(Tokens.Colour.onFocus)
                                   : AnyShapeStyle(.primary))
        .brightness(pressed.value ? -0.08 : 0)
        .scaleEffect(pressed.value && !reduceMotion ? 0.985 : 1)
        .animation(Tokens.Motion.animation(Tokens.Motion.hover, reduceMotion: reduceMotion),
                   value: hovered.value)
        .animation(Tokens.Motion.animation(pressed.value ? Tokens.Motion.press : Tokens.Motion.release,
                                           reduceMotion: reduceMotion),
                   value: pressed.value)
        .contentShape(shape)
        .accessibilityHidden(true)
        // An overlay is sized by what it covers. A ZStack sibling asking
        // for infinite height would instead let one card absorb whatever
        // the window offered, which is how a resized prompt spread its
        // answers down a whole display.
        .overlay(
            // The fill marks the recommended answer for sighted readers;
            // this says it to everyone else.
            AwayAnswerNativeButton(
                label: prominent ? "\(title), recommended. \(caption)"
                                 : "\(title). \(caption)",
                onHoverChange: { hovered.value = $0 },
                onPressChange: { pressed.value = $0 },
                action: onActivate)
        )
        .help(showsCaptions ? "" : caption)
    }
}

/// A submitted label stays editable unless the owning answer is saved.
final class AwayReasonDraft: ObservableObject {
    @Published var text = ""

    @discardableResult
    func submit(using answer: (String) -> Bool) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let trimmed = String(words.prefix(24)).trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        guard answer(trimmed) else { return false }
        text = ""
        return true
    }
}
