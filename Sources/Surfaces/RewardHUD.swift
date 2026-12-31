import SwiftUI
import AppKit

/// Backing store for the hosted SwiftUI content. `@State`/`@Observable` are
/// unavailable on this toolchain — Command Line Tools ships no SwiftUIMacros
/// plugin, so those two property wrappers don't compile here — so the panel's
/// content lives in a small `ObservableObject` instead, same as `SessionStore`
/// elsewhere in this module.
private final class RewardHUDContentModel: ObservableObject {
    @Published var title: String = ""
    @Published var detail: String = ""
    @Published var symbolName: String = "checkmark.circle.fill"
    @Published var undo: (() -> Void)?
    @Published var actionTitle: String?
    @Published var action: (() -> Void)?
    @Published var medal: MedalDesign?
    @Published var medalSettled = true
}

private struct RewardHUDView: View {
    @ObservedObject var model: RewardHUDContentModel
    let onUndoTapped: () -> Void
    let onActionTapped: () -> Void
    let onBackgroundTapped: () -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        Group {
            if let medal = model.medal {
                celebration(medal)
            } else {
                notice
            }
        }
        .frame(width: Tokens.popoverWidth, alignment: .leading)
        .background(Tokens.Colour.surface,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.Radius.panel)
                .strokeBorder(model.medal == nil ? Tokens.Colour.progress.opacity(0.38) : StoryStyle.line)
        )
        // A tap anywhere dismisses. The deepest hit-tested view receives its
        // own tap first, keeping the notice's Undo button available.
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .onTapGesture(perform: onBackgroundTapped)
        .onHover(perform: onHover)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(RewardHUD.spoken(title: model.title, detail: model.detail, hasUndo: false))
        .accessibilityAction(.escape, onBackgroundTapped)
        .zoomRoot()
    }

    private var notice: some View {
        HStack(alignment: .top, spacing: Tokens.Space.m) {
            Image(systemName: model.symbolName)
                .font(Tokens.Typography.heading)
                .foregroundStyle(StoryStyle.successInk)
                .frame(width: Tokens.Space.xl)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text(model.title)
                    .font(Tokens.Typography.label)
                    .lineLimit(2)
                Text(model.detail)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    // A break prompt carries its reason, which is two sentences.
                    // At two lines the reason was the half that got truncated,
                    // leaving an instruction with no argument behind it.
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
                if model.undo != nil {
                    Button("Undo", action: onUndoTapped)
                        .buttonStyle(StoryLinkStyle())
                        .help("Undo this automatic session")
                }
            }
            Spacer(minLength: 0)
            dismissButton
        }
        .padding(Tokens.Space.m)
    }

    private func celebration(_ medal: MedalDesign) -> some View {
        VStack(spacing: Tokens.Space.s) {
            AwardMedal(design: medal, earned: true, size: 112.zoomed)
                .scaleEffect(model.medalSettled ? 1 : 0.88)
            Text(model.title)
                .font(Tokens.Typography.headline)
                .fixedSize(horizontal: false, vertical: true)
            if !model.detail.isEmpty {
                Text(durations: model.detail)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle = model.actionTitle, model.action != nil {
                Button(actionTitle, action: onActionTapped)
                    .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                    .padding(.top, Tokens.Space.xs)
            }
        }
        .multilineTextAlignment(.center)
        .padding(Tokens.Space.xl)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) { dismissButton.padding(Tokens.Space.s) }
    }

    private var dismissButton: some View {
        Button(action: onBackgroundTapped) {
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
}

/// Coordinates vertical top-right stacking between floating HUD panels
/// (`RewardHUD`, `BreakHUD`) so simultaneous notices stack cleanly instead of
/// drawing on top of one another.
@MainActor
final class FloatingHUDStack {
    static let shared = FloatingHUDStack()

    private struct Entry {
        let id: ObjectIdentifier
        weak var panel: NSPanel?
        var screenFrame: NSRect
        var height: CGFloat
        var onReflow: () -> Void
    }

    private var entries: [Entry] = []

    func topOffset(for panel: NSPanel, on screen: NSScreen, height: CGFloat,
                   onReflow: @escaping () -> Void) -> CGFloat {
        let id = ObjectIdentifier(panel)
        entries.removeAll { $0.panel == nil }
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].screenFrame = screen.frame
            entries[index].height = height
            entries[index].onReflow = onReflow
        } else {
            entries.append(Entry(id: id, panel: panel, screenFrame: screen.frame,
                                 height: height, onReflow: onReflow))
        }
        var offset: CGFloat = 0
        for entry in entries {
            if entry.id == id { break }
            if entry.screenFrame == screen.frame {
                offset += entry.height + Tokens.Space.s
            }
        }
        return offset
    }

    func unregister(_ panel: NSPanel) {
        let id = ObjectIdentifier(panel)
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let screenFrame = entries[index].screenFrame
        entries.remove(at: index)
        entries.removeAll { $0.panel == nil }
        let peers = entries.filter { $0.screenFrame == screenFrame }.map(\.onReflow)
        for reflow in peers { reflow() }
    }
}

/// A panel that can be seen but never touched by the window server's notion of
/// "focus". `.nonactivatingPanel` in the style mask keeps `orderFrontRegardless()`
/// from activating the app, but that alone is only a hint — AppKit will still
/// hand a nonactivating panel key status if nothing else claims it first (e.g.
/// right after the last regular window closes). Hardwiring both methods to
/// `false` is the actual OS-level guarantee: this window can never become key
/// or main, full stop, which is what "nothing ever steals focus" requires.
final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The panel is never key, so every click in it is a "first mouse" click, and
/// `NSView` refuses those by default. Without this the Undo button silently
/// swallows its first click — and Undo is the only way to reject a session the
/// app invented.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Earned-moment praise, shown without ever taking focus. One panel is created
/// once and reused for every reward — `NSAlert` was rejected for this project
/// specifically because a modal alert grabs key status; this is its replacement.
@MainActor
final class RewardHUD {
    private let panel: NonActivatingHUDPanel
    private let hostingView: FirstMouseHostingView<RewardHUDView>
    private let model = RewardHUDContentModel()
    private var dismissWorkItem: DispatchWorkItem?
    private var maxDurationWorkItem: DispatchWorkItem?
    /// Total time the finish-line card may stay on screen, hover included.
    nonisolated static let finishLineMaxDisplaySeconds: TimeInterval = 30
    private var displayedAward: Award?
    /// Whether the card on screen still offers Undo. A celebration waits for
    /// it to go rather than take the Undo away with it.
    var offersUndo: Bool { model.undo != nil && !answered && !panel.ignoresMouseEvents && panel.isVisible }
    /// Whether the finish-line moment card is currently on screen.
    var showsFinishLine: Bool { panel.isVisible && !panel.ignoresMouseEvents && model.medal == .finishLine }
    /// The medal currently on screen, if any.
    var displayedMedal: MedalDesign? { panel.isVisible && !panel.ignoresMouseEvents ? model.medal : nil }
    var isVisible: Bool { panel.isVisible }
    /// Bumped on every `show`/`dismiss`. A fade-out's completion handler is
    /// scheduled up to 0.3s in the future; checking this before it acts on the
    /// panel is what stops a stale fade-out from hiding a panel that a later
    /// `show` already replaced the content of and re-shown.
    private var generation = 0
    /// Prevents a rapid second click on Undo while the HUD fades out.
    private var answered = false
    /// Pauses auto-dismiss while the pointer hovers over the HUD.
    private var isHovered = false
    /// Measures a shown panel again when the zoom changes; held for as long as the HUD lives.
    private var zoomFollower: ZoomFollower?

    init() {
        let panel = NonActivatingHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: Int(Tokens.popoverWidth), height: Int(80.zoomed)),
            styleMask: [.nonactivatingPanel, .hudWindow, .borderless],
            backing: .buffered,
            defer: false)
        panel.level = .floating
        // Without `.fullScreenAuxiliary` the panel cannot appear over another
        // app's full-screen space — exactly where deep work happens.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        // Transparent chrome so `.regularMaterial` in the SwiftUI content is
        // what actually paints the panel, not an opaque HUD background behind it.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.alphaValue = 0

        let hostingView = FirstMouseHostingView(rootView: RewardHUDView(model: model,
                                                                  onUndoTapped: {},
                                                                  onActionTapped: {},
                                                                  onBackgroundTapped: {},
                                                                  onHover: { _ in }))
        panel.contentView = hostingView

        self.panel = panel
        self.hostingView = hostingView

        // Deferred until after `self` is fully assigned above — the closures
        // below capture it.
        hostingView.rootView = RewardHUDView(
            model: model,
            onUndoTapped: { [weak self] in self?.handleUndo() },
            onActionTapped: { [weak self] in self?.handleAction() },
            onBackgroundTapped: { [weak self] in self?.dismiss() },
            onHover: { [weak self] in self?.setHovered($0) })
        zoomFollower = ZoomFollower { [weak self] in self?.zoomChanged() }
    }

    /// A panel on screen is measured again at the new zoom; a hidden one is
    /// measured by the next `show`.
    private func zoomChanged() {
        if panel.isVisible { reposition() }
    }

    /// The PNG/gallery harness renders the exact hosted content without
    /// ordering the production non-activating panel or starting its timer.
    static func snapshotView(for reward: Reward) -> some View {
        let model = RewardHUDContentModel()
        model.title = reward.title
        model.detail = reward.detail
        model.symbolName = reward.symbolName
        model.medal = Self.design(for: reward)
        return RewardHUDView(model: model,
                             onUndoTapped: {},
                             onActionTapped: {},
                             onBackgroundTapped: {},
                             onHover: { _ in })
    }

    static func snapshotViewForFinishLine(title: String, detail: String) -> some View {
        let model = RewardHUDContentModel()
        model.title = title
        model.detail = detail
        model.symbolName = "flag.checkered"
        model.medal = .finishLine
        model.actionTitle = "Open Day Review"
        model.action = {}
        return RewardHUDView(model: model,
                             onUndoTapped: {},
                             onActionTapped: {},
                             onBackgroundTapped: {},
                             onHover: { _ in })
    }

    private static func design(for reward: Reward) -> MedalDesign? {
        if let award = reward.award { return MedalDesign(award: award) }
        return reward.kind == .goalReached ? .dailyGoal : nil
    }

    func showCelebration(_ reward: Reward) {
        show(title: reward.title, detail: reward.detail, symbolName: reward.symbolName,
             medal: Self.design(for: reward), undo: nil)
        displayedAward = reward.award
    }

    func showFinishLine(title: String, detail: String,
                        duration: TimeInterval = FocusConstants.breakHUDSeconds,
                        maximumDuration: TimeInterval = RewardHUD.finishLineMaxDisplaySeconds,
                        openReview: @escaping () -> Void) {
        show(title: title, detail: detail, symbolName: "flag.checkered",
             duration: duration, maximumDuration: maximumDuration, medal: .finishLine,
             undo: nil, actionTitle: "Open Day Review", action: openReview)
    }

    func dismissOutdatedStory(resolving resolve: (Award) -> Award) {
        guard panel.isVisible, let award = displayedAward,
              award.earning?.session != resolve(award).earning?.session else { return }
        dismissCelebration()
    }

    /// - Parameter duration: how long it stays up. A break prompt needs longer
    ///   than a congratulation: it is asking for something, and five seconds is
    ///   not enough to read a reason and act on it.
    func show(title: String, detail: String, symbolName: String,
              duration: TimeInterval = FocusConstants.hudDisplaySeconds,
              maximumDuration: TimeInterval? = nil,
              medal: MedalDesign? = nil,
              undo: (() -> Void)?,
              actionTitle: String? = nil,
              action: (() -> Void)? = nil) {
        generation += 1
        let thisGeneration = generation

        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        maxDurationWorkItem?.cancel()
        maxDurationWorkItem = nil
        displayedAward = nil
        answered = false
        isHovered = false
        panel.ignoresMouseEvents = false
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let settlesMedal = medal != nil && !reduceMotion

        model.title = title
        model.detail = detail
        model.symbolName = symbolName
        model.undo = undo
        model.actionTitle = actionTitle
        model.action = action
        model.medal = medal
        model.medalSettled = !settlesMedal

        reposition()

        // Every call restarts the fade from invisible, so a reward that
        // replaces one still on screen gets its own clean 0.2s entrance
        // rather than an ambiguous cross-fade from wherever the old one was.
        if reduceMotion && medal == nil {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            let rest = panel.frame.origin
            panel.alphaValue = 0
            if medal == nil { panel.setFrameOrigin(NSPoint(x: rest.x, y: rest.y + 8.zoomed)) }
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
                panel.animator().alphaValue = 1
                if medal == nil { panel.animator().setFrameOrigin(rest) }
            }
        }
        if settlesMedal {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == thisGeneration, self.panel.isVisible else { return }
                withAnimation(.easeOut(duration: 0.28)) { self.model.medalSettled = true }
            }
        }
        Announcement.post(Self.spoken(title: title, detail: detail, hasUndo: undo != nil))

        // The panel can never be focused, so VoiceOver cannot move into it:
        // a listener hears it once and needs time to act on it elsewhere.
        let shownFor = NSWorkspace.shared.isVoiceOverEnabled ? duration * 3 : duration
        scheduleAutoDismiss(after: shownFor, generation: thisGeneration)
        if let cap = maximumDuration {
            let hardCap = NSWorkspace.shared.isVoiceOverEnabled ? max(cap, shownFor) : cap
            let capItem = DispatchWorkItem { [weak self] in
                self?.fadeOutAndOrderOut(generation: thisGeneration)
            }
            maxDurationWorkItem = capItem
            DispatchQueue.main.asyncAfter(deadline: .now() + hardCap, execute: capItem)
        }
    }

    private func scheduleAutoDismiss(after delay: TimeInterval, generation thisGeneration: Int) {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        guard !isHovered else { return }
        let workItem = DispatchWorkItem { [weak self] in
            self?.fadeOutAndOrderOut(generation: thisGeneration)
        }
        dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    func setHovered(_ hovered: Bool) {
        guard !panel.ignoresMouseEvents, isHovered != hovered else { return }
        isHovered = hovered
        if hovered {
            dismissWorkItem?.cancel()
            dismissWorkItem = nil
        } else if panel.isVisible && !answered {
            let grace: TimeInterval = NSWorkspace.shared.isVoiceOverEnabled ? 9.0 : 3.0
            scheduleAutoDismiss(after: grace, generation: generation)
        }
    }

    /// What VoiceOver says when the panel appears. The Undo here can only be
    /// clicked, so a listener is told where the same Undo is: the menu bar
    /// panel lists it for as long as the session runs. Not ⌘7: a rule starts
    /// the session while another app is in front, which would get the key.
    nonisolated static func spoken(title: String, detail: String, hasUndo: Bool) -> String {
        var sentences = [title, detail].filter { !$0.isEmpty }
        if hasUndo {
            sentences.append("To undo it, open Daybook from the menu bar "
                             + "and choose Undo Automatic Session")
        }
        // "25m" is for the eye; spoken, it was 25 metres.
        return DurationText.spoken(in: sentences
            .map { $0.last.map { ".?!".contains($0) } == true ? $0 : $0 + "." }
            .joined(separator: " "))
    }

    func dismiss() {
        panel.ignoresMouseEvents = true
        isHovered = false
        generation += 1
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        maxDurationWorkItem?.cancel()
        maxDurationWorkItem = nil
        FloatingHUDStack.shared.unregister(panel)
        fadeOutAndOrderOut(generation: generation)
    }

    func dismissCelebration(includingFinishLine: Bool = true) {
        guard let medal = model.medal, panel.isVisible else { return }
        if !includingFinishLine && medal == .finishLine { return }
        dismiss()
        panel.orderOut(nil)
    }

    private func handleUndo() {
        guard !answered else { return }
        answered = true
        let action = model.undo
        model.undo = nil
        dismiss()
        action?()
    }

    private func handleAction() {
        guard !answered else { return }
        answered = true
        let action = model.action
        model.action = nil
        dismiss()
        action?()
    }

    private func fadeOutAndOrderOut(generation: Int) {
        guard panel.isVisible, generation == self.generation else { return }
        panel.ignoresMouseEvents = true
        isHovered = false
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        maxDurationWorkItem?.cancel()
        maxDurationWorkItem = nil
        FloatingHUDStack.shared.unregister(panel)
        // A sleeping display may never finish an AppKit fade.
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            panel.alphaValue = 0
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            // Leaving is quicker than arriving (0.2 s).
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // AppKit's completion block is `@Sendable`, so touching main-actor
            // state has to hop back through a `Task` rather than reading it
            // inline — the block itself still only ever runs on the main
            // thread, this just satisfies the compiler's isolation check.
            Task { @MainActor in
                guard let self, generation == self.generation else { return }
                self.panel.orderOut(nil)
            }
        })
    }

    /// Top-right of the screen holding the menu bar, inset below it.
    private func reposition() {
        // `NSScreen.screens.first` is always the display carrying the menu
        // bar, independent of which window (if any) is key — unlike `.main`,
        // which tracks key-window location and would follow the wrong screen
        // on a multi-monitor setup.
        guard let screen = NSScreen.screens.first ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        // Measured after a layout pass: `fittingSize` read straight after the
        // model changed still describes the previous message, clipping a
        // taller one on its first showing.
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
