import SwiftUI
import AppKit

/// Native focus/action target over the existing SwiftUI answer visuals. This
/// keeps Return and Space local to the focused answer on macOS 13 and avoids a
/// window-scoped default shortcut that could fire from History search.
final class AwayAnswerNSButton: NSButton {
    var onHoverChange: ((Bool) -> Void)?
    var onPressChange: ((Bool) -> Void)?
    private var hoverArea: NSTrackingArea?

    // AppKit asks separately whether Tab can visit a control. A button
    // that accepts direct focus can still be skipped with Keyboard
    // Navigation off. Keep all visible, enabled answers in the key loop.
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }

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

    /// Show the ring for keyboard focus only, as with the scope control.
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
    var compact: Bool = false
    var context = AwayAnswerContext()
    var error: String?
    var onRetry: (() -> Void)?
    let onAnswer: (UserDecision) -> Bool
    /// A name for the break, in the user's words — "dinner", "a call" — so it
    /// reaches the record. Nil hides the field. At most 24 characters: it has
    /// to fit on a timeline label.
    var onReason: ((String) -> Bool)?
    /// Saves the meeting the calendar has for this time. Nil hides it.
    var onMeeting: ((AwayMeeting) -> Bool)?
    /// The quick panel reserves space beside the time instead of overlaying it.
    var onLater: (() -> Void)?
    /// Counts the toolbar's asks to be taken to this question.
    var focusRequest = 0
    /// Answers true once for each ask.
    var takesFocus: (() -> Bool)? = nil
    @StateObject private var reason = AwayReasonDraft()
    @FocusState private var reasonFocused: Bool
    @AccessibilityFocusState private var readerOnQuestion: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// SF Rounded, as the hero numerals already are. SF Pro's lowercase t is
    /// short with a slant-cut top, which at button size reads as a chopped
    /// letter — it is the typeface, not clipping (verified against plain
    /// AppKit), and Rounded's terminals make the same glyph read whole.
    private var controlFont: Font {
        Tokens.Typography.answer(compact: compact)
    }
    private var controlVerticalPadding: CGFloat {
        compact ? Tokens.Space.s : Tokens.Space.m
    }
    private var controlHorizontalPadding: CGFloat { compact ? Tokens.Space.m : Tokens.Space.l }

    private var offeredMeeting: AwayMeeting? { onMeeting == nil ? nil : context.meeting }
    private var offersReason: Bool { onReason != nil && away >= context.minimumBreak }

    private struct Answer {
        let decision: UserDecision
        let title: String
        let prominent: Bool
    }

    private static let answers = [
        Answer(decision: .tookBreak, title: "It Was a Break", prominent: true),
        Answer(decision: .mergeTime, title: "I Was Working", prominent: false),
        Answer(decision: .continueSession, title: "I Was Away", prominent: false),
        Answer(decision: .resetTimer, title: "Start Fresh", prominent: false)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? Tokens.Space.s : Tokens.Space.m) {
            header
            if let error {
                VStack(alignment: .leading, spacing: 6.zoomed) {
                    Text(error).font(Tokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                    if let onRetry {
                        Button("Retry Saving", action: onRetry)
                            .buttonStyle(StoryLinkStyle())
                            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                            .sessionControlFrame(.retry)
                    }
                }
                .failureNotice("Answer not saved")
            }
            Text(durations: context.note ?? "This time hasn't been counted yet.")
                .font(compact ? Tokens.Typography.meta : Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: Tokens.Space.s) {
                if let meeting = offeredMeeting { meetingButton(meeting) }
                // Each row is as tall as its taller answer and no taller, so
                // a caption that wraps does not leave its neighbour short.
                HStack(spacing: Tokens.Space.s) {
                    button(Self.answers[0])
                    button(Self.answers[1])
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Tokens.Space.s) {
                    button(Self.answers[2])
                    if !context.sessionEnded { button(Self.answers[3]) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if offersReason { reasonField.sessionControlFrame(.reason) }
        }
        .onChange(of: range?.start, initial: true) { reason.text = context.retainedReason ?? "" }
        .onChange(of: context.retainedReason) { _, retained in
            if let retained, reason.text.isEmpty { reason.text = retained }
        }
        .onChange(of: focusRequest, initial: true) {
            guard takesFocus?() == true else { return }
            // After the scroll that brought the card on screen.
            DispatchQueue.main.async {
                reasonFocused = offersReason
                readerOnQuestion = true
            }
        }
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
                TextField("Name the break: dinner, a walk", text: $reason.text)
                    .textFieldStyle(.plain)
                    .font(Tokens.Typography.answer(compact: compact, field: true))
                    .focused($reasonFocused)
                    .onSubmit(submitReason)
                    .accessibilityLabel("Break name")
            }
            .padding(.leading, controlHorizontalPadding)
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
        HStack(spacing: Tokens.Space.s) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) { heading }
                    .fixedSize()
                VStack(alignment: .leading, spacing: Tokens.Space.xs) { heading }
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($readerOnQuestion)
            Spacer(minLength: 0)
            if let onLater {
                Button("Later", action: onLater)
                    .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                    .fixedSize()
                    .sessionControlFrame(.later)
                    .help("Dismiss for now and keep the question in Daybook (Esc)")
                    .accessibilityHint("Keeps the question available for later")
            }
        }
    }

    @ViewBuilder private var heading: some View {
        let duration = AwayAnswerContext.duration(away)
        Label("Away \(duration)", systemImage: "moon.zzz.fill")
            .font(compact ? Tokens.Typography.rowTitle : Tokens.Typography.heading)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(StoryStyle.attentionInk)
            .accessibilityLabel("Away \(DurationText.spoken(in: duration))")
        if let range {
            Text(Tokens.timeRange(range.start, range.end))
                .font(compact ? Tokens.Typography.meta : Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
        }
    }

    /// The likeliest answer when the calendar has one: the meeting, across the grid.
    private func meetingButton(_ meeting: AwayMeeting) -> some View {
        AwayAnswerCard(
            title: meeting.name,
            caption: "In your calendar, \(Tokens.timeRange(meeting.start, meeting.end))",
            prominent: true,
            compact: compact,
            controlFont: controlFont,
            horizontalPadding: controlHorizontalPadding,
            verticalPadding: controlVerticalPadding,
            titleLines: 2,
            onActivate: {
                if onMeeting?(meeting) == true { reason.text = "" }
            }
        )
        .fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ answer: Answer) -> some View {
        AwayAnswerCard(
            title: answer.title,
            caption: context.caption(for: answer.decision, away: away),
            // The calendar's answer, when there is one, is the likelier one.
            prominent: answer.prominent && offeredMeeting == nil,
            compact: compact,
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
    let compact: Bool
    let controlFont: Font
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    var titleLines: Int?
    let onActivate: () -> Void
    @StateObject private var hovered = BoolBox()
    @StateObject private var pressed = BoolBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
        VStack(alignment: .leading, spacing: 2.zoomed) {
            Text(title)
                .font(controlFont)
                .lineLimit(titleLines)
                .fixedSize(horizontal: false, vertical: true)
            Text(caption)
                .font(compact ? Tokens.Typography.meta : Tokens.Typography.body)
                .foregroundStyle(prominent ? AnyShapeStyle(Tokens.Colour.onFocus)
                                           : AnyShapeStyle(StoryStyle.supportingInk))
                .fixedSize(horizontal: false, vertical: true)
                .sessionControlFrame(.caption(title))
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
                label: DurationText.spoken(in: prominent ? "\(title), recommended. \(caption)"
                                                         : "\(title). \(caption)"),
                onHoverChange: { hovered.value = $0 },
                onPressChange: { pressed.value = $0 },
                action: onActivate)
        )
        .sessionControlFrame(.answer(title))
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
