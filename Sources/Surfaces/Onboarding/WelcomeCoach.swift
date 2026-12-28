import SwiftUI
import AppKit

/// Runs the welcome.
///
/// It owns where the reader is and nothing else. The window state the cards
/// wait on is *observed*, never driven, so every payoff a card points at is
/// the application's real behaviour rather than a rehearsal of it. The few
/// things the app does *for* a card — reveal the strip, show History, raise
/// the sample away card — are declared on the card and applied by the
/// application, which reads this position and never the other way round.
final class FirstRunCoach: ObservableObject {
    @Published private(set) var progress: FirstRunProgress?
    private let onFinish: () -> Void
    /// The last window state the welcome observed, so the fast path can
    /// complete a start that is already running.
    private var lastSignals = FirstRunSignals()

    init(onFinish: @escaping () -> Void = {}) {
        self.onFinish = onFinish
    }

    var isActive: Bool { progress != nil }

    /// From the start, or from the chapter an interrupted tour was on.
    func begin(at chapter: FirstRunChapter? = nil) {
        guard progress == nil else { return }
        var start = FirstRunProgress()
        if let chapter { start.jump(to: chapter) }
        start.observe(lastSignals)
        progress = start
    }

    func observe(_ signals: FirstRunSignals) {
        lastSignals = signals
        guard var next = progress else { return }
        next.observe(signals)
        apply(next)
    }

    func advance() {
        guard var next = progress else { return }
        next.advance()
        apply(next)
    }

    func back() {
        guard var next = progress else { return }
        next.back()
        apply(next)
    }

    func jump(to chapter: FirstRunChapter) {
        guard var next = progress else { return }
        next.jump(to: chapter)
        apply(next)
    }

    func skip() {
        guard var next = progress else { return }
        next.skip()
        apply(next)
    }

    /// Fast path: leave the opener and go straight to starting a session.
    /// The remaining chapters stay on Next, and replay still begins at the
    /// welcome.
    func startFirstSession() {
        guard var next = progress else { return }
        next.startFirstSession(observing: lastSignals)
        apply(next)
    }

    /// However the welcome ends — read through, stepped past or skipped — it is
    /// written down as answered. Skip is an answer, not a postponement.
    private func apply(_ moved: FirstRunProgress) {
        // A card reached by moving asks about what is already true: a step done
        // before the card appeared is ticked, not asked for again.
        var next = moved
        next.observe(lastSignals)
        guard next != progress else { return }
        if next.isFinished {
            progress = nil
            onFinish()
        } else {
            progress = next
        }
    }
}

/// The welcome, laid over the live story.
///
/// Two things are load-bearing here. The card sits at the low leading corner,
/// which is the one place clear of everything the cards point at — the chrome
/// above, the rail to the right, and the sentence at the top of the page that
/// two of the steps ask the reader to watch. And nothing is modal: the window
/// stays fully usable, because the steps are instructions to use it.
struct WelcomeCoachOverlay: View {
    @ObservedObject var coach: FirstRunCoach
    let anchors: [CoachAnchor: Anchor<CGRect>]
    let proxy: GeometryProxy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let progress = coach.progress {
            ZStack(alignment: .bottomLeading) {
                if let anchor = progress.current.anchor, let bounds = anchors[anchor] {
                    CoachRing(rect: proxy[bounds], bounds: proxy.frame(in: .local))
                        .transition(Tokens.Motion.transition(.opacity, reduceMotion: reduceMotion))
                        .id(anchor.rawValue)
                }
                WelcomeCoachCard(progress: progress,
                                 onForward: { coach.advance() },
                                 onBack: { coach.back() },
                                 onJump: { coach.jump(to: $0) },
                                 onSkip: { coach.skip() },
                                 onStartFirstSession: { coach.startFirstSession() },
                                 onFinishEarly: { coach.skip() },
                                 availableSize: proxy.size)
                    .padding(Tokens.Space.xl)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .animation(Tokens.Motion.animation(Tokens.Motion.reveal, reduceMotion: reduceMotion),
                       value: progress)
        }
    }
}

/// One card of the welcome, and the chapter list it can turn into.
struct WelcomeCoachCard: View {
    let progress: FirstRunProgress
    let onForward: () -> Void
    let onBack: () -> Void
    let onJump: (FirstRunChapter) -> Void
    let onSkip: () -> Void
    /// Fast path from the opener to the first session. Defaulted so a still
    /// render of the card needs no extra wiring.
    var onStartFirstSession: () -> Void = {}
    /// Ends the tour after the first session, without walking the remaining
    /// chapters. Skip Tour and a full reading-through stay as they were.
    var onFinishEarly: () -> Void = {}
    /// Available overlay size from `WelcomeCoachOverlay`, or nil in isolated renders.
    var availableSize: CGSize? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.permissions) private var permissions
    @Environment(\.agentActivity) private var agentActivity
    @StateObject private var listShown = BoolBox()
    /// Where the keyboard goes when the card changes: onto the way forward,
    /// or onto the chapter list when it opens. Only Full Keyboard Access
    /// focuses buttons at all, so without it this moves nothing.
    @FocusState private var focus: CardFocus?
    /// VoiceOver's cursor, moved onto the card when the welcome appears so the
    /// listener is not left somewhere in the story below.
    @AccessibilityFocusState private var readerOnCard: Bool

    private enum CardFocus: Hashable {
        case startSession
        case forward
        case chapter(FirstRunChapter)
    }

    static var width: CGFloat { 420.zoomed }

    private var card: FirstRunScript.Card { progress.current }
    private var showsResult: Bool { progress.phase == .done && card.result != nil }
    private var isFinalCard: Bool {
        progress.chapter.next == nil
            && progress.card + 1 >= FirstRunScript.chapter(progress.chapter).cards.count
    }

    /// Once a session has actually started, the reader can leave the rest of
    /// the tour. Next still walks every remaining chapter.
    private var canFinishEarly: Bool {
        !isFinalCard && progress.performed.contains(.startSession)
    }

    private var cardWidth: CGFloat {
        guard let available = availableSize, available.width > 0 else { return Self.width }
        return min(Self.width, max(280.zoomed, available.width - Tokens.Space.xl * 2))
    }

    private var permissionsMaxHeight: CGFloat {
        let base = 280.zoomed
        guard let available = availableSize, available.height > 0 else { return base }
        return min(base, max(120.zoomed, available.height - 260.zoomed))
    }

    private var tightBodyMaxHeight: CGFloat? {
        guard let available = availableSize, available.height > 0, available.height < 540.zoomed else {
            return nil
        }
        return max(120.zoomed, available.height - 190.zoomed)
    }

    @ViewBuilder private var middleSection: some View {
        if listShown.value {
            chapterList
        } else {
            content
                // A new card, or a step being completed, is a new
                // reading and therefore a new view — otherwise the
                // words change under the reader with no sign that
                // anything happened.
                .id("\(progress.chapter.rawValue)-\(progress.card)-\(progress.phase.rawValue)")
                .transition(Tokens.Motion.transition(
                    .opacity.combined(with: .offset(y: 6.zoomed)), reduceMotion: reduceMotion))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            header
            chapterBar
            if let maxBody = tightBodyMaxHeight {
                ScrollView {
                    middleSection
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: maxBody)
            } else {
                middleSection
            }
            controls
        }
        .padding(Tokens.Space.l)
        .frame(width: cardWidth, alignment: .leading)
        .background(StoryStyle.card,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.panel, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Tokens.Radius.panel, style: .continuous)
                .strokeBorder(StoryStyle.line, lineWidth: 1)
        }
        .background {
            if listShown.value {
                Button("Back to Card") { listShown.value = false }
                    .keyboardShortcut(.cancelAction)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        // One shadow for the card. Without the group every line of text and
        // button casts its own, which reads as a halo.
        .compositingGroup()
        .shadow(color: .black.opacity(0.20), radius: 24.zoomed, x: 0, y: 12.zoomed)
        .storyRenderEvidence(.firstRun(progress.chapter))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome, \(FirstRunScript.eyebrow(chapter: progress.chapter, card: progress.card))")
        .accessibilityFocused($readerOnCard)
        .onExitCommand(perform: listShown.value ? { listShown.value = false } : nil)
        .onAppear {
            announce()
            // Once, when the welcome appears. On later cards the listener is
            // on Next already, and pulling them back to the card would throw
            // them off the button they are pressing.
            DispatchQueue.main.async { readerOnCard = true }
            takeFocus()
        }
        .onChange(of: progress) {
            listShown.value = false
            announce()
            takeFocus()
        }
        .onChange(of: listShown.value) { _, shown in
            focus = shown ? .chapter(progress.chapter) : .forward
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            // Sentence case like every other title in the app; spaced
            // capitals at this size were the hardest line on the card to read.
            Text(FirstRunScript.eyebrow(chapter: progress.chapter, card: progress.card))
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.supportingInk)
                .lineLimit(1)
            Spacer(minLength: Tokens.Space.s)
            Button(listShown.value ? "Back to Card" : "Chapters") { listShown.value.toggle() }
                .buttonStyle(StoryLinkStyle())
                .help(listShown.value ? "Return to the current card (Esc)" : "Choose a chapter to jump to")
                .accessibilityHint(listShown.value ? "Back to the card"
                                                   : "Choose a chapter to jump to")
        }
    }

    /// One thin segment per chapter, filled to where the reader is. A tour
    /// this long owes the reader a sense of how far through it they are,
    /// and filling the active chapter proportionally shows every card advance.
    private var chapterBar: some View {
        let currentCards = max(1, FirstRunScript.chapter(progress.chapter).cards.count)
        let currentFraction = CGFloat(progress.card + 1) / CGFloat(currentCards)
        return HStack(spacing: 3.zoomed) {
            ForEach(FirstRunChapter.allCases) { chapter in
                if chapter.number < progress.chapter.number {
                    Capsule()
                        .fill(StoryStyle.focus)
                        .frame(height: 3.zoomed)
                } else if chapter == progress.chapter {
                    GeometryReader { segment in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.secondary.opacity(0.18)) // ink: quiet, a drawn mark
                            Capsule()
                                .fill(StoryStyle.focus)
                                .frame(width: max(3.zoomed, segment.size.width * currentFraction))
                        }
                    }
                    .frame(height: 3.zoomed)
                } else {
                    Capsule()
                        .fill(Color.secondary.opacity(0.18)) // ink: quiet, a drawn mark
                        .frame(height: 3.zoomed)
                }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Chapter list

    private var chapterList: some View {
        VStack(alignment: .leading, spacing: 2.zoomed) {
            ForEach(FirstRunChapter.allCases) { chapter in
                let isCurrent = chapter == progress.chapter
                let seen = progress.visited.contains(chapter) && !isCurrent
                Button {
                    onJump(chapter)
                    listShown.value = false
                } label: {
                    HStack(spacing: Tokens.Space.s) {
                        Text("\(chapter.number)")
                            .font(Tokens.Typography.microFigure)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .frame(width: 18.zoomed, alignment: .trailing)
                        Text(chapter.title)
                            .font(Tokens.Typography.body.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? AnyShapeStyle(StoryStyle.focus)
                                                       : AnyShapeStyle(.primary))
                        Spacer(minLength: 0)
                        if seen {
                            Image(systemName: "checkmark")
                                .font(Tokens.Typography.micro)
                                .foregroundStyle(StoryStyle.supportingInk)
                        }
                    }
                    .padding(.vertical, Tokens.Space.xs)
                    .padding(.horizontal, Tokens.Space.s)
                    .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTargetSize, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                .focused($focus, equals: .chapter(chapter))
                .accessibilityLabel("Chapter \(chapter.number), \(chapter.title)"
                                    + (isCurrent ? ", current" : seen ? ", read" : ""))
            }
        }
        .onMoveCommand { direction in
            let all = FirstRunChapter.allCases
            let current: FirstRunChapter
            if case .chapter(let focused) = focus {
                current = focused
            } else {
                current = progress.chapter
            }
            guard let index = all.firstIndex(of: current) else { return }
            switch direction {
            case .up:
                if index > 0 { focus = .chapter(all[index - 1]) }
            case .down:
                if index + 1 < all.count { focus = .chapter(all[index + 1]) }
            default:
                break
            }
        }
    }

    // MARK: - Body

    @ViewBuilder private var content: some View {
        if showsResult, let result = card.result {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Label("Done", systemImage: "checkmark.circle.fill")
                    .font(Tokens.Typography.rowTitle)
                    .foregroundStyle(StoryStyle.successInk)
                Text(result)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Text(card.sentence)
                    .font(Tokens.Typography.heading)
                    .fixedSize(horizontal: false, vertical: true)
                // The paragraph the whole card exists to say, so it is set
                // for reading: primary ink at control size, not the grey
                // metadata style used for asides.
                Text(card.body)
                    .font(Tokens.Typography.control)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if card.showsPermissions {
                    ScrollView {
                        PermissionsChecklistView(permissions: permissions, compact: true)
                            .padding(.trailing, Tokens.Space.xs)
                    }
                    .frame(maxHeight: permissionsMaxHeight)
                }
                #if !MAS_BUILD
                if card.showsAgentSetup {
                    OnboardingAgentSetupCard(agentActivity: agentActivity)
                }
                #endif
                if let note = card.note { self.note(note) }
            }
        }
    }

    /// A card's second paragraph, set off in a well. On the menu bar card it
    /// carries the menu bar's own glyph: the welcome cannot draw a ring on the
    /// system menu bar, so it shows the reader the shape to look for instead.
    private func note(_ text: String) -> some View {
        HStack(alignment: .top, spacing: Tokens.Space.s) {
            if progress.chapter == .menuBar,
               let glyph = MenuBarGlyph.image(progress: 0.45, paused: false,
                                              attention: false, isMet: false) {
                Image(nsImage: glyph)
                    .renderingMode(.template)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Tokens.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.well,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
    }

    // MARK: - Controls

    /// Escape and Return are left alone: they belong to the activity field
    /// and the Start button that two of these steps send the reader to, and
    /// binding them here would let a cancelled edit dismiss the welcome
    /// mid-sentence. ⌘] and ⌘[ are the page-forward and page-back keys Safari
    /// and Finder use, and nothing in the window already claims them, so a
    /// reader without a mouse can still turn the pages.
    private var controls: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if progress.isFirstCard || canFinishEarly {
                HStack(spacing: Tokens.Space.s) {
                    if progress.isFirstCard {
                        Button("Start a Session", action: onStartFirstSession)
                            .buttonStyle(StoryActionStyle(tint: StoryStyle.focus))
                            .focused($focus, equals: .startSession)
                            .help("Go straight to starting a session")
                            .accessibilityHint("Opens the first session step. Show Me still walks the full tour.")
                    }
                    if canFinishEarly {
                        Button("Start Using Daybook", action: onFinishEarly)
                            .buttonStyle(StoryActionStyle())
                            .help("End the tour and keep working")
                            .accessibilityHint("Ends the tour. Settings › General can replay it.")
                    }
                    Spacer(minLength: 0)
                }
            }
            HStack(spacing: Tokens.Space.s) {
                if !isFinalCard {
                    Button("Skip Tour", action: onSkip)
                        .buttonStyle(StoryLinkStyle())
                        .help("Ends the tour; replay it any time in Settings › General")
                        .accessibilityHint("Ends the tour; replay it any time in Settings › General")
                }
                Spacer(minLength: Tokens.Space.s)
                if !progress.isFirstCard {
                    Button("Back", action: onBack)
                        .buttonStyle(StoryActionStyle())
                        .keyboardShortcut("[", modifiers: .command)
                        .help("Back (⌘[)")
                }
                Button(forwardTitle, action: onForward)
                    // No tint while the card waits for the reader to try the
                    // step: the strongest button must not invite a skip.
                    .buttonStyle(StoryActionStyle(tint: progress.isFirstCard || progress.isWaiting
                                                  ? nil : StoryStyle.focus))
                    .keyboardShortcut("]", modifiers: .command)
                    .focused($focus, equals: .forward)
                    .help(progress.isWaiting
                          ? "Step past this for now (⌘])"
                          : "\(forwardTitle) (⌘])")
            }
        }
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
    }

    private var forwardTitle: String {
        if progress.isWaiting, let waiting = card.waiting { return waiting }
        return card.forward
    }

    private func announce() {
        let spoken = showsResult ? (card.result ?? card.sentence)
            : ([card.sentence, card.body, card.note].compactMap { $0 }.joined(separator: " "))
        Announcement.post(spoken)
    }

    /// A card that is waiting for the reader to act leaves the keyboard where
    /// they will act; anything else puts it on the way forward. The opener
    /// puts it on Start a session, the fast path, while Show Me stays on ⌘].
    private func takeFocus() {
        guard !progress.isWaiting else { return }
        DispatchQueue.main.async { focus = progress.isFirstCard ? .startSession : .forward }
    }
}
