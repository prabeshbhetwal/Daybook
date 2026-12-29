import SwiftUI
import AppKit

/// What a button does. The words are the copy's; the doing is the caller's.
enum BreakHUDAction: Equatable {
    case start, later, skip, resume, extend, done
}

struct BreakHUDButton {
    let title: String
    let isPrimary: Bool
    let action: () -> Void
}

struct BreakHUDContent {
    let title: String
    let detail: String
    let symbolName: String
    let buttons: [BreakHUDButton]
    let duration: TimeInterval
    /// Runs when the HUD goes away with no button pressed.
    let onTimeout: (() -> Void)?
    /// Whether VoiceOver is told the menu bar can take or end a break. False
    /// where Take a break is not on offer, so it names nothing that is off.
    var mentionsMenuBar = true
}

/// The words on the break HUD, apart from the panel so they are checked
/// without a screen. A button's position here is its position in the row; the
/// coordinator pairs each with what it does.
enum BreakHUDCopy {
    typealias Choice = (title: String, action: BreakHUDAction)

    /// `canStart` is false where a break would be refused (watching): the
    /// reminder then keeps only its Later and Skip.
    static func reminder(_ prompt: BreakPrompt, canStart: Bool = true) -> (title: String, detail: String, buttons: [Choice]) {
        var buttons: [Choice] = canStart ? [("Start Break", .start)] : []
        switch prompt.tier {
        case .micro: buttons = []
        case .cognitive:
            if prompt.canLater { buttons.append((laterTitle(for: prompt.tier), .later)) }
            buttons.append(("Skip", .skip))
        case .ultradian:
            // The long-stretch prompt is put off for 15 minutes, never skipped.
            if prompt.canLater { buttons.append((laterTitle(for: prompt.tier), .later)) }
        }
        return (prompt.title, prompt.body, buttons)
    }

    static func laterTitle(for tier: BreakTier) -> String {
        tier == .ultradian ? "Remind Me in 15 min" : "Later"
    }

    /// Whether the reminder waiting for an answer has this button. The menu
    /// bar and the Session menu offer the same answers the card does.
    static func offers(_ action: BreakHUDAction, for prompt: BreakPrompt?) -> Bool {
        prompt.map { reminder($0).buttons.contains { $0.action == action } } ?? false
    }

    /// `threadName` is the session the break paused, or nil when none was.
    static func breakOver(threadName: String?) -> (title: String, detail: String, buttons: [Choice]) {
        ("Break's over", threadName.map { "Back to \($0)?" } ?? "",
         [threadName == nil ? ("Done", .done) : ("Resume", .resume), ("+5 min", .extend)])
    }
}

@MainActor
private final class BreakHUDModel: ObservableObject {
    @Published var content: BreakHUDContent?
}

private struct BreakHUDView: View {
    @ObservedObject var model: BreakHUDModel
    let onButton: (BreakHUDButton) -> Void
    let onDismiss: () -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        if let content = model.content {
            HStack(alignment: .top, spacing: Tokens.Space.m) {
                Image(systemName: content.symbolName)
                    .font(Tokens.Typography.heading)
                    .foregroundStyle(StoryStyle.successInk)
                    .frame(width: Tokens.Space.xl)
                    // The card's label already says it.
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text(content.title)
                        .font(Tokens.Typography.label)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if !content.detail.isEmpty {
                        Text(content.detail)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .lineLimit(6)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !content.buttons.isEmpty {
                        ChipFlow(spacing: Tokens.Space.s) {
                            ForEach(Array(content.buttons.enumerated()), id: \.offset) { _, button in
                                Button(button.title) { onButton(button) }
                                    .buttonStyle(StoryActionStyle(tint: button.isPrimary ? StoryStyle.action : nil))
                                    .accessibilityLabel(spokenLabel(for: button.title))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, Tokens.Space.xs)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(width: AccessibilityMetrics.minimumTargetSize,
                               height: AccessibilityMetrics.minimumTargetSize)
                        .contentShape(Circle())
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.capsule))
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
            .padding(Tokens.Space.m)
            .frame(width: Tokens.popoverWidth, alignment: .leading)
            .background(Tokens.Colour.surface,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.Radius.panel)
                    .strokeBorder(Tokens.Colour.progress.opacity(0.38), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .onTapGesture {
                if content.buttons.isEmpty { onDismiss() }
            }
            .onHover(perform: onHover)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(DurationText.spoken(in: "\(content.title). \(content.detail)"))
            .accessibilityAction(.escape, onDismiss)
            .zoomRoot()
        }
    }

    private func spokenLabel(for title: String) -> String {
        if title == BreakChoice.extend.title { return BreakChoice.extend.spoken }
        return DurationText.spoken(in: title)
    }
}

/// A break reminder, or the moment a break is over, with the buttons that
/// answer it. Never takes focus, like the reward HUD it is built beside: the
/// panel cannot become key, so a click is a first-mouse click.
@MainActor
final class BreakHUD {
    private let panel: NonActivatingHUDPanel
    private let hostingView: FirstMouseHostingView<BreakHUDView>
    private let model = BreakHUDModel()
    private var dismissWorkItem: DispatchWorkItem?
    /// Bumped on every show and dismiss, so a fade-out scheduled for an earlier
    /// content cannot hide the one that replaced it.
    private var generation = 0
    /// What to run if the content on screen goes away unanswered.
    private var pendingTimeout: (() -> Void)?
    /// Cleared by `show`, set by the first press: the panel is still under the
    /// pointer while it fades, and a second click must not answer twice.
    private var answered = false
    /// Pauses auto-dismiss while the pointer hovers over the HUD.
    private var isHovered = false
    private var zoomFollower: ZoomFollower?
    var isVisible: Bool { panel.isVisible }

    init() {
        let panel = NonActivatingHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: Int(Tokens.popoverWidth), height: Int(80.zoomed)),
            styleMask: [.nonactivatingPanel, .hudWindow, .borderless],
            backing: .buffered,
            defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.alphaValue = 0
        let hostingView = FirstMouseHostingView(
            rootView: BreakHUDView(model: model, onButton: { _ in }, onDismiss: {}, onHover: { _ in }))
        panel.contentView = hostingView
        self.panel = panel
        self.hostingView = hostingView
        hostingView.rootView = BreakHUDView(
            model: model,
            onButton: { [weak self] in self?.pressed($0) },
            onDismiss: { [weak self] in self?.userDismissed() },
            onHover: { [weak self] in self?.setHovered($0) })
        zoomFollower = ZoomFollower { [weak self] in
            if self?.panel.isVisible == true { self?.reposition() }
        }
    }

    func show(_ content: BreakHUDContent) {
        // Content replaced before it was answered went away unanswered.
        let replaced = pendingTimeout
        pendingTimeout = nil
        replaced?()
        generation += 1
        let thisGeneration = generation
        dismissWorkItem?.cancel()
        answered = false
        isHovered = false
        panel.ignoresMouseEvents = false
        model.content = content
        pendingTimeout = content.onTimeout
        reposition()
        panel.orderFrontRegardless()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 1
        } else {
            panel.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                panel.animator().alphaValue = 1
            }
        }
        Announcement.post(Self.spoken(content))
        // VoiceOver cannot move into a panel that is never key: a listener
        // hears it once and needs time to act elsewhere.
        let shownFor = NSWorkspace.shared.isVoiceOverEnabled ? content.duration * 3 : content.duration
        scheduleTimeout(after: shownFor, generation: thisGeneration)
    }

    private func scheduleTimeout(after delay: TimeInterval, generation thisGeneration: Int) {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        guard !isHovered else { return }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, thisGeneration == self.generation else { return }
            let timeout = self.pendingTimeout
            self.pendingTimeout = nil
            self.dismiss()
            timeout?()
        }
        dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        if hovered {
            dismissWorkItem?.cancel()
            dismissWorkItem = nil
        } else if panel.isVisible && !answered {
            let grace: TimeInterval = NSWorkspace.shared.isVoiceOverEnabled ? 9.0 : 3.0
            scheduleTimeout(after: grace, generation: generation)
        }
    }

    private func userDismissed() {
        guard !answered else { return }
        answered = true
        let timeout = pendingTimeout
        pendingTimeout = nil
        dismiss()
        timeout?()
    }

    /// What VoiceOver says. The buttons cannot be reached from a panel that is
    /// never key, so a listener is told where the same answers are: the menu
    /// bar's panel takes, puts off, skips or ends a break.
    static func spoken(_ content: BreakHUDContent) -> String {
        let said = RewardHUD.spoken(title: content.title, detail: content.detail, hasUndo: false)
        guard !content.buttons.isEmpty, content.mentionsMenuBar else { return said }
        return said + " You can also answer from Daybook in the menu bar."
    }

    /// Takes the HUD away without running its timeout: whoever calls it has
    /// already dealt with what it asked.
    func dismiss() {
        panel.ignoresMouseEvents = true
        isHovered = false
        generation += 1
        pendingTimeout = nil
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        FloatingHUDStack.shared.unregister(panel)
        fadeOutAndOrderOut(generation: generation)
    }

    /// The first press answers; any later one, while the panel fades, is ignored.
    func pressed(_ button: BreakHUDButton) {
        guard !answered else { return }
        answered = true
        dismiss()
        button.action()
    }

    private func fadeOutAndOrderOut(generation: Int) {
        guard panel.isVisible, generation == self.generation else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 0
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            // Leaving is quicker than arriving (0.2 s).
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.generation else { return }
                self.panel.orderOut(nil)
            }
        })
    }

    /// Measures the rendered `BreakHUDView` fitting size for `content` at the
    /// current interface zoom, and reports whether `panel` is currently shown.
    static func measuredFittingSize(for content: BreakHUDContent) -> CGSize {
        let model = BreakHUDModel()
        model.content = content
        let host = NSHostingView(
            rootView: BreakHUDView(model: model, onButton: { _ in }, onDismiss: {}, onHover: { _ in }))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    /// Top-right of the screen the pointer is on: that is the one being looked at.
    private func reposition() {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) })
                ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let width = max(fitting.width, Tokens.popoverWidth)
        let height = fitting.height > 0 ? fitting.height : 80.zoomed
        let stackOffset = FloatingHUDStack.shared.topOffset(for: panel, on: screen, height: height) { [weak self] in
            if self?.panel.isVisible == true { self?.reposition() }
        }
        let origin = NSPoint(x: visible.maxX - width - Tokens.Space.l,
                             y: visible.maxY - height - Tokens.Space.l - stackOffset)
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)),
                       display: false)
    }
}
