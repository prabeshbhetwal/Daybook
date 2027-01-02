import SwiftUI

/// The single action that dominates a Focus hero. Awaiting a decision has no
/// ordinary primary action because the evidence-preserving answer grid takes
/// over the whole control area.
enum FocusPrimaryAction: Equatable {
    case start
    case pause
    case resume
}

/// Presentation-level Focus state. Watching is intentionally distinct from a
/// manual pause even though both are represented by `SessionState.paused` in
/// Core: the user needs to know why the clock stopped without reinterpreting
/// any accounting state inside a view.
enum FocusSurfaceMode: Equatable {
    case idle
    case running
    case paused
    case watching
    case awaitingDecision
    /// A break is under way, with a session paused under it or none at all.
    /// `FocusSurfaceComposition` chooses it from the store, since an idle
    /// engine on a break is still `SessionState.idle`.
    case onBreak

    init(state: SessionState) {
        switch state {
        case .idle:
            self = .idle
        case .running:
            self = .running
        case .paused(reason: .onBreak):
            self = .onBreak
        case .paused(reason: .watching):
            self = .watching
        case .paused:
            self = .paused
        case .awaitingUserDecision:
            self = .awaitingDecision
        }
    }

    var primaryPrompt: String {
        switch self {
        case .idle: return "No session running"
        case .running: return "Focus in progress"
        case .paused: return "Paused"
        case .watching: return "Watching"
        case .awaitingDecision: return "What happened while you were away?"
        case .onBreak: return "On a break"
        }
    }

    var primaryAction: FocusPrimaryAction? {
        switch self {
        case .idle: return .start
        case .running: return .pause
        case .paused, .watching: return .resume
        // End break and +5 min are the break card's own; Pause and Resume
        // have nothing to pause.
        case .awaitingDecision, .onBreak: return nil
        }
    }

    var showsOrdinaryControls: Bool { self != .awaitingDecision }
}

/// One composition decision for every Focus consumer. This guards the content
/// outside the hero as well as the hero itself, so an unresolved away question
/// cannot be bypassed through a continuation or automatic-session correction.
struct FocusSurfaceComposition: Equatable {
    let mode: FocusSurfaceMode
    let showsContinuationSection: Bool
    let showsAutomaticSessionControls: Bool
    /// Whether a Take a break control is offered: wherever the store says a
    /// break may begin (`canTakeBreak`, which leaves out watching), and not on
    /// the away question or the break card. The hero's button and the Session
    /// menu's item both read this, so they agree.
    let offersTakeBreak: Bool

    /// A break comes first: it is shown with or without a session, and the
    /// engine does not begin one while the away question waits.
    init(state: SessionState,
         hasPendingDecision: Bool,
         isAutomatic: Bool,
         isOnBreak: Bool = false,
         canTakeBreak: Bool = false) {
        mode = isOnBreak ? .onBreak
            : hasPendingDecision ? .awaitingDecision : FocusSurfaceMode(state: state)
        showsContinuationSection = mode.showsOrdinaryControls
        // The break card is not a place to name or discard a session.
        showsAutomaticSessionControls = isAutomatic
            && mode != .idle
            && mode != .onBreak
            && mode.showsOrdinaryControls
        offersTakeBreak = canTakeBreak && mode.showsOrdinaryControls && mode != .onBreak
    }
}

extension SessionStore {
    /// Every Focus surface reads this same presentation boundary. `pendingAway`
    /// also covers the preview path whose engine state remains running.
    var focusSurfaceComposition: FocusSurfaceComposition {
        FocusSurfaceComposition(state: state,
                                hasPendingDecision: hasUnresolvedAwayDecision,
                                isAutomatic: isAutoSession,
                                isOnBreak: isOnBreak,
                                canTakeBreak: canTakeBreak)
    }

    var focusOperationFailure: FocusOperationFailureState? {
        guard pendingAwaySaveError == nil, let correctionError else { return nil }
        // History kept read-only refuses every write, so a retry can only
        // fail again; the message itself says where to look instead.
        return FocusOperationFailureState(message: correctionError,
                                          hasOriginBoundRetry: canRetryCorrection)
    }

    /// What VoiceOver hears when `focusOperationFailure` appears or changes.
    /// The card itself cannot say it: it mounts with the failure, and
    /// `announcesChanges` needs a view that is already there to see the change.
    var focusOperationFailureAnnouncement: String? {
        focusOperationFailure.map { "Change not saved. \($0.message)" }
    }

    /// Executes the tested state-to-primary-action contract. The hero's
    /// filled button and the Session menu both run this, so a command from
    /// the keyboard does exactly what the visible button does.
    func performFocusPrimaryAction() {
        switch focusSurfaceComposition.mode.primaryAction {
        case .start:
            start()
        case .pause:
            togglePause()
        case .resume:
            isAway ? endAway() : togglePause()
        case nil:
            break
        }
    }
}

struct FocusOperationFailureState: Equatable {
    let message: String
    let hasOriginBoundRetry: Bool
}

struct CompactGoalPresentation: Equatable {
    let visible: String
    let short: String
    let bare: String
    let accessibility: String
    /// The figures and the pace in full, for the roomy hero. One builder, so
    /// the strip and the hero round and word them the same way.
    let achieved: String
    let target: String
    let paceLine: String

    init(_ goal: GoalProgress, quiet: Bool = false) {
        let achieved = Tokens.preciseDuration(goal.achieved)
        let target = Tokens.preciseDuration(goal.goal)
        self.achieved = achieved
        self.target = target
        // Nil where there is nothing to compare against: a line reading
        // "Pace unavailable" states an absence the reader cannot act on.
        let shortPace: String?
        let fullPace: String
        if goal.isMet {
            shortPace = "Goal met"
            fullPace = "Daily goal met"
        } else if quiet {
            shortPace = nil
            fullPace = ""
        } else if let ahead = goal.aheadBy {
            if ahead >= 60 {
                let duration = Tokens.preciseDuration(ahead)
                shortPace = "\(duration) ahead"
                fullPace = "\(duration) ahead of your usual pace"
            } else if ahead <= -60 {
                let duration = Tokens.preciseDuration(-ahead)
                shortPace = "\(duration) behind"
                fullPace = "\(duration) behind your usual pace"
            } else {
                shortPace = "Usual pace"
                fullPace = "On your usual pace"
            }
        } else {
            shortPace = nil
            fullPace = "No pace yet. It needs more history."
        }
        visible = shortPace.map { "Today · \(achieved) / \(target) · \($0)" }
            ?? "Today · \(achieved) / \(target)"
        // The same line with less room: first without the day, then without
        // the pace. The strip is today by definition, and the pace is in the
        // spoken label whichever is drawn.
        short = shortPace.map { "\(achieved) / \(target) · \($0)" } ?? "\(achieved) / \(target)"
        bare = "\(achieved) / \(target)"
        accessibility = DurationText.spoken(
            in: fullPace.isEmpty
                ? "Daily goal. \(achieved) of \(target)."
                : "Daily goal. \(achieved) of \(target). \(fullPace)")
        paceLine = fullPace
    }
}

/// The shared operational hero. Desktop and menu-bar surfaces use the same
/// state branches and actions; `compact` changes measure and spacing only.
/// Which part of the window's bar a hero draws: the row of controls in the
/// chrome, or the line under it that exists only while there is a question
/// or a note to show.
enum FocusHeroChromePart: Equatable {
    case row
    case underline
}

struct FocusHero: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared
    var intentFocused: FocusState<Bool>.Binding
    var compact = false
    /// Whether this consumer has a window's worth of horizontal room. `compact`
    /// alone cannot say it: the menu-bar popover is compact and 340pt wide,
    /// while the window's session strip is compact and never narrower than
    /// 980pt. The flag existed unread until the strip started using it.
    var wide = true
    /// Whether the strip shows today's goal. The window turns it off where
    /// the rail's goal card already shows the same goal.
    var showsGoal = true
    /// Whether the hero offers Take a Break. The menu-bar panel moves it to
    /// its footer, beside the break reminder.
    var showsTakeBreak = true
    /// nil draws the full hero; a part draws only that part of the chrome.
    var chromePart: FocusHeroChromePart?
    /// False where the story on screen already holds the away question.
    var asksAwayQuestion = true
    /// Start and Pause are one pill that changes its word.
    @Namespace private var primaryPill
    /// Local draft for automatic-session naming so choosing a category never
    /// mutates the live session header or gets wiped by `store.refresh()`.
    @State private var autoDraftIntent = ""
    @State private var autoDraftWorkType: WorkType = .deepWork
    /// Pause, Resume and I'm Back: one button that keeps the keyboard.
    @FocusState private var primaryFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var composition: FocusSurfaceComposition { store.focusSurfaceComposition }
    private var mode: FocusSurfaceMode { composition.mode }
    /// The window's session strip: compact spacing, toolbar layout.
    private var isStrip: Bool { compact && wide }
    private var isQuiet: Bool { mode == .paused || mode == .watching }
    private var captureSurface: ParkCaptureSurface { compact && !wide ? .popover : .focus }

    var body: some View {
        let _ = shortcuts
        switch chromePart {
        case .row: chromeRow
        case .underline: chromeUnderline
        case nil: fullBody
        }
    }

    private var fullBody: some View {
        VStack(alignment: compact ? .leading : .center,
               spacing: compact ? Tokens.Space.s : Tokens.Space.m) {
            if mode.showsOrdinaryControls {
                ordinaryBody
            } else {
                decisionBody
            }
            if store.showsParkCapture(on: captureSurface) {
                ParkWorkField(store: store, compact: compact)
                    .transition(Tokens.Motion.transition(.opacity, reduceMotion: reduceMotion))
            }
            if let failure = store.focusOperationFailure {
                FocusOperationFailure(store: store, failure: failure)
                    .transition(Tokens.Motion.transition(.opacity, reduceMotion: reduceMotion))
            }
        }
        .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
        .announcesChanges(to: store.focusOperationFailureAnnouncement)
        .animation(Tokens.Motion.animation(Tokens.Motion.reveal, reduceMotion: reduceMotion),
                   value: store.focusOperationFailure != nil)
        // Start, pause, resume: the controls for one state give way to the
        // controls for the next rather than snapping.
        .animation(Tokens.Motion.animation(Tokens.Motion.swap, reduceMotion: reduceMotion),
                   value: mode)
    }

    // MARK: - The chrome

    /// The bar's centre: what begins, pauses or ends a session, in one row
    /// that never changes height. Idle, the activity, its category and
    /// Start; live, the clock, the session's name and its controls, in the
    /// same place. Start is the pill that becomes Pause; the field gives way
    /// to the name; the clock slides in from the left.
    private var chromeRow: some View {
        HStack(spacing: Tokens.Space.m) {
            if mode == .idle {
                idleRowLead
                    .transition(Tokens.Motion.transition(
                        .opacity.combined(with: .scale(scale: 0.96)), reduceMotion: reduceMotion))
            } else if mode == .onBreak {
                FocusBreakRowLead(store: store)
            } else {
                liveRowLead
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Tokens.Motion.animation(Tokens.Motion.swap, reduceMotion: reduceMotion), value: mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session controls")
    }

    /// Under the bar, only while there is something the row cannot hold: the
    /// away question, a note the reader is being held to, the automatic
    /// session's Adopt and Undo, a save that failed.
    private var chromeUnderline: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if asksAwayQuestion, !mode.showsOrdinaryControls { decisionBody }
            if store.showsParkCapture(on: .focus) { ParkWorkField(store: store, compact: false) }
            if mode == .idle, let card = store.beforeMeetingCard {
                BeforeMeetingCardView(
                    store: store,
                    card: card,
                    compact: false,
                    showsSuggestionRow: BeforeMeetingPresentation.showsSuggestionRow(
                        card: card, featured: store.focusNextStep, parked: store.parkedWorkInView(on: .focus)
                    )
                )
            }
            if mode == .idle {
                MeetingUnderWayRow(store: store, compact: false)
                FocusNextSteps(store: store, surface: .focus, compact: false)
            }
            stripWrapLines
            if let failure = store.focusOperationFailure {
                FocusOperationFailure(store: store, failure: failure)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Tokens.Motion.animation(Tokens.Motion.swap, reduceMotion: reduceMotion), value: mode)
    }

    /// Whether the underline has anything to draw for this store.
    static func underlineHasContent(_ store: SessionStore, asksAwayQuestion: Bool = true) -> Bool {
        let composition = store.focusSurfaceComposition
        return (asksAwayQuestion && !composition.mode.showsOrdinaryControls)
            || store.showsParkCapture(on: .focus)
            || (composition.mode == .idle
                && (store.beforeMeetingCard != nil || store.startableMeeting != nil || store.nextStepPrompt != nil || store.focusNextStep != nil
                    || !store.visibleParkedWork(on: .focus).isEmpty))
            || (composition.mode != .idle && store.beforeMeetingSessionLine != nil)
            || detail(for: composition.mode, store: store, isStrip: true) != nil
            || showsAutomaticRow(composition, isStrip: true, naming: store.isNamingAutomaticSession)
            || store.focusOperationFailure != nil
    }

    @ViewBuilder private var ordinaryBody: some View {
        if isStrip {
            stripRow
        } else {
            switch mode {
            case .idle:
                idleBody
            case .running, .paused, .watching:
                liveBody
            case .onBreak:
                FocusBreakBody(store: store, compact: compact)
            case .awaitingDecision:
                EmptyView()
            }
        }
    }

    // MARK: - The window strip

    /// The strip is a toolbar, not a page. Stacked, the same content stood
    /// 225pt tall in a 680pt window and left Pin and Close 468pt away from the
    /// controls they govern, with nothing in between. One row spends the width
    /// the window already has instead of height the day's story needs:
    /// the action cluster anchors the leading edge, the day's standing the
    /// trailing one, and the slack falls between them where slack belongs.
    private var stripRow: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.l) {
                if mode == .idle { idleRowLead }
                else if mode == .onBreak { FocusBreakRowLead(store: store) }
                else { liveRowLead }
                Spacer(minLength: Tokens.Space.m)
                if showsGoal { goalSupport }
            }
            stripWrapLines
        }
    }

    @ViewBuilder private var idleRowLead: some View {
        if chromePart == nil {
            Text(mode.primaryPrompt)
                .font(Tokens.Typography.rowTitle)
                .fixedSize()
        }
        // The height of Start beside them; the panel's stacked form is taller.
        ActivityChooser(store: store, intentFocused: intentFocused, compact: true,
                        height: AccessibilityMetrics.minimumTargetSize) {
            performPrimaryAction()
        }
        // A text field's ideal width is not its placeholder's, so the row
        // gave it 236pt and "Choose or type an activity" lost its last
        // letters behind the menu. The ideal fits the prompt; priority makes
        // the row's slack go here before it goes to the spacer. The floor is
        // lower, so at a large zoom the field gives way before the bar's
        // buttons are pushed off the window.
        .frame(minWidth: 180.zoomed, idealWidth: 280.zoomed, maxWidth: Tokens.formMeasure)
        .layoutPriority(1)
        // No visible "Work type" caption: between the activity and Start, a
        // named work type with its own symbol reads as what it is, and the
        // caption was the only 10pt step in the row.
        WorkTypePicker(selection: $store.workType, height: AccessibilityMetrics.minimumTargetSize)
        StartButton(title: "Start Focus", fills: false) { performPrimaryAction() }
            .fixedSize()
            .matchedGeometryEffect(id: "primary", in: primaryPill)
            .help(startHelp)
        takeBreakButton
    }

    @ViewBuilder private var liveRowLead: some View {
        LiveHeroRowClock(clock: store.clock, isQuiet: isQuiet)
            .sessionControlFrame(.clock)
            .transition(Tokens.Motion.transition(
                .move(edge: .leading).combined(with: .opacity), reduceMotion: reduceMotion))
        VStack(alignment: .leading, spacing: 1) {
            Text(store.activeIntent)
                .font(Tokens.Typography.rowTitle)
                .lineLimit(1)
                .help(store.activeIntent)
                .sessionControlFrame(.task)
            if store.pendingAwaySaveError != nil {
                Text("Answer not saved")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(Tokens.Colour.danger)
                    .lineLimit(1)
                    .sessionControlFrame(.failure)
            } else {
                LiveRowSubtitle(clock: store.clock, subtitle: liveSubtitle, thread: store.threadSummaryLine)
                    .sessionControlFrame(.detail)
            }
        }
        // The title and subtitle get their measured width before the optional
        // actions. Even a very short title reserves room for a category.
        .frame(minWidth: 72.zoomed, alignment: .leading)
        .layoutPriority(1)
        .transition(Tokens.Motion.transition(
            .opacity.combined(with: .scale(scale: 0.96)), reduceMotion: reduceMotion))
        HStack(spacing: Tokens.Space.s) { liveControls }
            .transition(Tokens.Motion.transition(.opacity, reduceMotion: reduceMotion))
    }

    private var liveSubtitle: String { Self.liveSubtitle(store: store) }

    /// A running clock says "running" without a caption. A stopped one is
    /// ambiguous, so any other state names itself, in the words the session's
    /// card uses (`SessionStatus`). The day's
    /// total for the activity is not here: this one-line row cut it short in
    /// a narrow window, so it sits on the running card in the story, which wraps.
    static func liveSubtitle(store: SessionStore) -> String {
        let status = store.sessionStatus
        return (status == .running ? "" : status.words + " · ") + store.activeSessionDetail
    }

    /// Labs: hand the session to the agent, or take it back. Only when the
    /// person turned it on in Settings › Labs.
    @ViewBuilder private func handOffButton(fillsWidth: Bool = false) -> some View {
        if store.isHandedOff {
            FocusActionButton(title: "I'm Back", symbol: "person.fill",
                              fillsWidth: fillsWidth) {
                store.takeBackFromAgent()
            }
            .help("Ends the hand-off: your own time runs again")
        } else if store.offersHandOff {
            FocusActionButton(title: "Hand Off", symbol: "sparkles",
                              fillsWidth: fillsWidth) {
                store.handOffToAgent()
            }
            .help("Your agent carries the session while you step back. Any input brings you back.")
        }
    }

    @ViewBuilder private func parkButton(fillsWidth: Bool = false) -> some View {
        if store.canPark {
            // The last 5 minutes before a meeting are when putting work down helps most.
            let meetingSoon = store.beforeMeetingMenuMinutes != nil
            FocusActionButton(title: "Park", symbol: meetingSoon ? "bookmark.fill" : "bookmark",
                              fillsWidth: fillsWidth, highlighted: meetingSoon) {
                store.parkRunningWork(on: captureSurface)
            }
            .help(meetingSoon ? "Your meeting is about to start: end this session and save where you were"
                              : "End this session and save where you were")
        }
    }

    /// Running or stopped, the first button is the same one changing its
    /// word, so pressing it does not send the keyboard somewhere else.
    @ViewBuilder private var liveControls: some View {
        if mode == .running || isQuiet {
            FocusActionButton(title: primaryTimerTitle, symbol: isQuiet ? "play.fill" : "pause.fill",
                              prominent: true, adaptsToWidth: true) {
                performPrimaryAction()
            }
            .matchedGeometryEffect(id: "primary", in: primaryPill)
            .focused($primaryFocused)
            .help(isQuiet ? resumeHelp : pauseHelp)
            .sessionControlFrame(.primary)
            FocusActionButton(title: "Stop", symbol: "stop.fill", adaptsToWidth: true) { store.stop() }
                .help(stopHelp)
                .sessionControlFrame(.stop)
            if mode == .running || offersBreak || composition.showsAutomaticSessionControls {
                ViewThatFits(in: .horizontal) {
                    secondaryActions.fixedSize().sessionControlFrame(.extraActions)
                    moreActions.sessionControlFrame(.more)
                }
            }
        } else if mode == .awaitingDecision, chromePart == .row,
                  store.storyAsksAwayQuestion(on: store.selectedDay) {
            // The story holds the question, and it can be below the fold.
            FocusActionButton(title: "Show Question", symbol: "arrow.down.circle", adaptsToWidth: true) {
                store.revealAwayQuestion()
            }
            .help("Scroll to the away question")
        }
    }

    private var secondaryActions: some View {
        HStack(spacing: Tokens.Space.s) {
            if mode == .running {
                if !store.isHandedOff {
                    FocusActionButton(title: "Step Away", symbol: "door.right.hand.open", action: stepAway)
                        .help(awayHelp)
                }
                handOffButton()
                parkButton()
            }
            takeBreakButton
            automaticNameButton
        }
    }

    /// SessionCommands owns the key equivalents. Show the current bindings
    /// here without installing a second handler for any of them.
    private var moreActions: some View {
        Menu {
            if composition.showsAutomaticSessionControls {
                Button(store.isNamingAutomaticSession ? "Hide Session Name" : "Name Session…") {
                    store.isNamingAutomaticSession.toggle()
                }
            }
            if mode == .running {
                if store.isHandedOff {
                    Button("I'm Back") { store.takeBackFromAgent() }
                } else {
                    Button(shortcuts.tooltip("Step Away", for: .stepAway), action: stepAway)
                    if store.offersHandOff {
                        Button("Hand Off") { store.handOffToAgent() }
                    }
                }
                if store.canPark {
                    Button("Park") { store.parkRunningWork(on: captureSurface) }
                }
            }
            if offersBreak {
                Button(shortcuts.tooltip("Take a Break", for: .takeBreak)) { store.startBreak() }
                Menu("Break Options") { FocusBreakOptions(store: store) }
            }
        } label: {
            FocusActionLabel(title: "More Session Actions", symbol: "ellipsis", iconOnly: true)
        }
        .menuStyle(.button)
        .buttonStyle(PressableStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More Session Actions")
        .help("More Session Actions")
    }

    private var primaryTimerTitle: String {
        guard isQuiet else { return "Pause" }
        return store.isAway ? "I'm Back" : "Resume"
    }

    /// Step Away's button goes with the press. From the keyboard, the focus
    /// lands on I'm Back rather than wherever the system sends it.
    private func stepAway() {
        let byKeyboard = NSApp.currentEvent?.type == .keyDown
        store.markAway()
        if byKeyboard { DispatchQueue.main.async { primaryFocused = true } }
    }

    /// Only the sentences the row cannot carry without truncating them. A
    /// recording rule the user is being held to must never end in an ellipsis.
    private var stripDetail: String? { Self.detail(for: mode, store: store, isStrip: isStrip) }

    /// In the strip the Name button says a session started automatically,
    /// so the caption under the bar would say it twice.
    static func detail(for mode: FocusSurfaceMode, store: SessionStore,
                       isStrip: Bool = false) -> String? {
        switch mode {
        case .running: return store.isAutoSession && !isStrip ? "Started automatically" : nil
        // Pause and Away look alike until one is pressed; the line under the
        // bar then says which it was and what is still being recorded.
        case .paused: return store.isAway ? "Nothing is counted while you are away."
                                          : "The clock is paused. App use is still recorded."
        case .watching:
            return "Focus clock paused. This time counts as Watching."
        // The break row names itself; there is nothing more to say under it.
        case .idle, .awaitingDecision, .onBreak: return nil
        }
    }

    /// The strip keeps the automatic session's row folded until Name is
    /// pressed: a question under the bar all session long was noise once the
    /// name was right. Every other layout has the room and shows it outright.
    static func showsAutomaticRow(_ composition: FocusSurfaceComposition,
                                  isStrip: Bool, naming: Bool) -> Bool {
        composition.showsAutomaticSessionControls && (!isStrip || naming)
    }

    private var showsAutomaticRow: Bool {
        Self.showsAutomaticRow(composition, isStrip: isStrip, naming: store.isNamingAutomaticSession)
    }

    @ViewBuilder private var stripWrapLines: some View {
        // The strip's automatic row says "Started automatically" itself.
        if let stripDetail, !showsAutomaticRow {
            Text(stripDetail)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let meetingLine = store.beforeMeetingSessionLine {
            BeforeMeetingSessionLine(line: meetingLine)
        }
        if showsAutomaticRow { automaticControls }
    }

    // MARK: - Idle

    private var idleBody: some View {
        VStack(alignment: compact ? .leading : .center,
               spacing: compact ? Tokens.Space.s : Tokens.Space.l) {
            VStack(alignment: compact ? .leading : .center, spacing: Tokens.Space.xs) {
                Text(mode.primaryPrompt)
                    .font(compact ? Tokens.Typography.heading
                                  : Tokens.Typography.title)
                // Only a page carries a subtitle. In the popover this sentence
                // restated the field's own placeholder directly above it.
                if !compact {
                    Text("Choose an activity or type a name.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .multilineTextAlignment(.center)
                }
            }
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                ActivityChooser(store: store,
                                intentFocused: intentFocused,
                                compact: compact,
                                inlinePicker: compact && !wide,
                                allowsInnerScroll: !(compact && !wide)) {
                    performPrimaryAction()
                }
                if compact {
                    // The category in the app's own box, so it reads as part
                    // of the panel rather than a greyed AppKit control, with
                    // Start taking the rest of the row.
                    HStack(spacing: Tokens.Space.s) {
                        WorkTypePicker(selection: $store.workType)
                        StartButton(title: "Start Focus", fills: true,
                                    height: Tokens.Control.compactHeight) { performPrimaryAction() }
                            .help(startHelp)
                    }
                } else {
                    HStack(spacing: Tokens.Space.s) {
                        Text("Category")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                        WorkTypePicker(selection: $store.workType)
                        Spacer(minLength: Tokens.Space.s)
                        StartButton(title: "Start Focus", fills: false) {
                            performPrimaryAction()
                        }
                        .fixedSize()
                        .help(startHelp)
                    }
                }
                takeBreakButton
                // A note about what happens after an action the reader has not
                // taken yet belongs on the page that has room to explain, not
                // under the button in a 340pt panel.
                if !compact {
                    Text("Names you start will appear in the activity menu next time.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: Tokens.formMeasure)
            if showsGoal { goalSupport }
        }
    }

    // MARK: - Live and paused states

    private struct PrimaryTimerAction {
        let title: String
        let symbol: String
        let help: String
    }

    /// One view for running, paused and watching, so the primary button and
    /// the clock stay the same controls, and keep the keyboard, as they change.
    private var liveBody: some View {
        let splitsCompactRow = compact && mode == .running && store.offersHandOff && !store.isHandedOff
        return operationalBody(
            title: liveTitle,
            detail: liveDetail,
            quiet: isQuiet,
            primary: PrimaryTimerAction(title: primaryTimerTitle, symbol: isQuiet ? "play.fill" : "pause.fill",
                                        help: isQuiet ? resumeHelp : pauseHelp),
            extraControls: {
                if splitsCompactRow {
                    EqualWidthRow(spacing: 6.zoomed) {
                        parkButton(fillsWidth: true)
                        handOffButton(fillsWidth: true)
                    }
                }
            }
        ) {
            if mode == .running {
                if !store.isHandedOff {
                    FocusActionButton(title: "Step Away", symbol: "door.right.hand.open", fillsWidth: compact) {
                        stepAway()
                    }
                    .help(awayHelp)
                }
                if !splitsCompactRow {
                    handOffButton(fillsWidth: compact)
                    parkButton(fillsWidth: compact)
                }
            }
            FocusActionButton(title: "Stop", symbol: "stop.fill", fillsWidth: compact) {
                store.stop()
            }
            .help(stopHelp)
        }
    }

    private var liveTitle: String {
        if mode == .running, store.isHandedOff { return "Handed off" }
        return mode == .paused && store.isAway ? "Away" : mode.primaryPrompt
    }

    private var liveDetail: String? {
        switch mode {
        case .running: return store.isAutoSession ? "Started automatically" : nil
        case .paused:
            return store.isAway ? "Nothing is counted while you are away."
                                : "The focus clock is paused. App use is still recorded."
        case .watching: return "Focus clock paused. This time counts as Watching."
        case .idle, .awaitingDecision, .onBreak: return nil
        }
    }

    private func operationalBody<ExtraControls: View, Controls: View>(
        title: String,
        detail: String?,
        quiet: Bool,
        primary: PrimaryTimerAction,
        @ViewBuilder extraControls: () -> ExtraControls,
        @ViewBuilder secondaryControls: () -> Controls
    ) -> some View {
        VStack(alignment: compact ? .leading : .center,
               spacing: compact ? Tokens.Space.s : Tokens.Space.m) {
            Text(title)
                .font(Tokens.Typography.label)
                // The focus ink: system blue at this size was under 4.5:1
                // on the panel in both appearances.
                .foregroundStyle(quiet ? AnyShapeStyle(StoryStyle.supportingInk)
                                       : AnyShapeStyle(StoryStyle.focus))
            LiveHeroDisplayClock(clock: store.clock, quiet: quiet, compact: compact) {
                FocusTimerPrimaryButton(title: primary.title, symbol: primary.symbol) {
                    performPrimaryAction()
                }
                .help(primary.help)
            }
            VStack(alignment: compact ? .leading : .center, spacing: 2.zoomed) {
                Text(store.activeIntent)
                    .font(compact && !wide ? Tokens.Typography.compactRowTitle : Tokens.Typography.heading)
                    .lineLimit(2)
                    .multilineTextAlignment(compact ? .leading : .center)
                    .help(store.activeIntent)
                Label(store.activeSessionDetail, systemImage: store.activeWorkType.symbolName)
                    .font(compact && !wide ? Tokens.Typography.meta : Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                LiveHeroThreadSummary(store: store, clock: store.clock, compact: compact)
                if let detail {
                    Text(detail)
                        .font(compact && !wide ? Tokens.Typography.meta : Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .multilineTextAlignment(compact ? .leading : .center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let meetingLine = store.beforeMeetingSessionLine {
                    BeforeMeetingSessionLine(line: meetingLine)
                }
            }
            if compact {
                EqualWidthRow(spacing: 6.zoomed) {
                    secondaryControls()
                }
                extraControls()
            } else {
                HStack(spacing: Tokens.Space.s) {
                    FocusActionButton(title: primary.title, symbol: primary.symbol, prominent: true) {
                        performPrimaryAction()
                    }
                    .focused($primaryFocused)
                    .help(primary.help)
                    secondaryControls()
                }
            }
            // Its own row: Step Away, Hand Off and Stop already fill the popover's.
            takeBreakButton
            if showsGoal { goalSupport }
            if composition.showsAutomaticSessionControls {
                automaticControls
            }
        }
    }

    /// What the controls ask, in one sentence: the strip's row says it to
    /// VoiceOver, the stacked layouts print it.
    private var automaticSentence: String {
        mode == .running ? "Name this session, change its category, or discard it."
                         : "Name this automatic session, change its category, or discard it."
    }

    /// Beside Stop, only in the strip and only for an automatic session:
    /// unfolds the naming row under the bar, and folds it again.
    @ViewBuilder private var automaticNameButton: some View {
        if isStrip && composition.showsAutomaticSessionControls {
            let expanded = store.isNamingAutomaticSession
            FocusActionButton(title: "Name", symbol: "pencil") {
                store.isNamingAutomaticSession.toggle()
            }
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
                .strokeBorder(expanded ? StoryStyle.action : Color.clear, lineWidth: 1.5.zoomed))
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .help("Started automatically. " + automaticSentence)
        }
    }

    @ViewBuilder private var automaticControls: some View {
        Group {
            if isStrip {
                // The window's strip: one row. The field, the category, Adopt
                // and Undo say "name, reclassify or discard" between them; that
                // sentence used to stand on its own line under a divider, with
                // Undo on a third, five lines under the bar for one question.
                HStack(spacing: Tokens.Space.m) {
                    Text("Started automatically")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize()
                    automaticIntentField
                    WorkTypePicker(selection: $autoDraftWorkType,
                                   height: AccessibilityMetrics.minimumTargetSize)
                    automaticAdoptButton
                    automaticUndoButton
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(automaticSentence)
            } else {
                automaticControlsStacked
            }
        }
        .onAppear { resetAutoDraft() }
        .onChange(of: store.isNamingAutomaticSession) { _, naming in
            if naming { resetAutoDraft() }
        }
        .onChange(of: store.activeWorkType) { _, newType in
            if autoDraftIntent.isEmpty { autoDraftWorkType = newType }
        }
    }

    private var automaticControlsStacked: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Divider()
            // While running, "Started automatically" is the line above; paused,
            // nothing else says the session was automatic.
            Text(automaticSentence)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
            if compact {
                automaticIntentField
                HStack(spacing: Tokens.Space.s) {
                    WorkTypePicker(selection: $autoDraftWorkType,
                                   height: AccessibilityMetrics.minimumTargetSize)
                    Spacer(minLength: Tokens.Space.xs)
                    automaticAdoptButton
                }
                automaticUndoButton
            } else {
                HStack(spacing: Tokens.Space.s) {
                    automaticIntentField
                    WorkTypePicker(selection: $autoDraftWorkType,
                                   height: AccessibilityMetrics.minimumTargetSize)
                    automaticAdoptButton
                    automaticUndoButton
                }
            }
        }
        .frame(maxWidth: compact ? .infinity : 620.zoomed, alignment: .leading)
    }

    private var automaticIntentField: some View {
        HStack(spacing: Tokens.Space.xs) {
            IntentField(text: $autoDraftIntent) { applyAutoDraft() }
                .focused(intentFocused)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { intentFocused.wrappedValue = true }
            if !autoDraftIntent.isEmpty {
                Button {
                    autoDraftIntent = ""
                    intentFocused.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(width: AccessibilityMetrics.minimumTargetSize,
                               height: AccessibilityMetrics.minimumTargetSize)
                        .contentShape(Circle())
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.capsule))
                .help("Clear session name")
                .accessibilityLabel("Clear session name")
            }
        }
        .padding(.leading, Tokens.Space.m)
        .padding(.trailing, Tokens.Space.xs)
        .frame(maxWidth: Tokens.formMeasure, minHeight: Tokens.Control.compactHeight)
        .fieldFocusChrome(intentFocused.wrappedValue)
        // Unfolded by Name, the row is there to be typed into.
        .onAppear {
            if isStrip {
                DispatchQueue.main.async { intentFocused.wrappedValue = true }
            }
        }
        .onExitCommand {
            if isStrip { store.isNamingAutomaticSession = false }
        }
    }

    private var automaticAdoptButton: some View {
        let adopts = store.automaticCorrectionAdopts(intent: autoDraftIntent, workType: autoDraftWorkType)
        return FocusActionButton(title: adopts ? "Save" : "Start New",
                                 symbol: adopts ? "checkmark" : "arrow.triangle.branch") {
            applyAutoDraft()
        }
        .help(adopts
              ? "Saves this name on the running automatic session"
              : "Ends the automatic stretch and starts a new \(autoDraftWorkType.displayName) session")
    }

    private var automaticUndoButton: some View {
        Button(compact && !isStrip ? "Undo Automatic Session" : "Undo") {
            store.undoAutomaticSessionCorrection()
        }
        .accessibilityLabel("Undo Automatic Session")
        .help("Discards this automatic session. " + AutomaticStartHold.rule)
        .buttonStyle(StoryLinkStyle())
    }

    private func resetAutoDraft() {
        autoDraftIntent = ""
        autoDraftWorkType = store.activeWorkType
    }

    private func applyAutoDraft() {
        guard store.applyAutomaticSessionCorrection(intent: autoDraftIntent, workType: autoDraftWorkType) else {
            return
        }
        autoDraftIntent = ""
    }

    // MARK: - Awaiting decision

    @ViewBuilder private var decisionBody: some View {
        if let away = store.pendingAway {
            let expectedID = store.engine.pendingDecisionID
            VStack(alignment: .leading, spacing: compact ? Tokens.Space.s : Tokens.Space.m) {
                Text(mode.primaryPrompt)
                    .font(compact ? Tokens.Typography.heading
                                  : Tokens.Typography.title)
                AwayAnswerGrid(away: away,
                               range: store.pendingAwayRange,
                               compact: compact,
                               context: store.awayAnswerContext,
                               error: store.pendingAwaySaveError,
                               onRetry: { store.retryPendingAwayDecision(expectedID: expectedID) },
                               onAnswer: { store.resolve($0, expectedID: expectedID) },
                               onReason: { store.resolve(.tookBreak, label: $0, expectedID: expectedID) },
                               onMeeting: { store.resolveAway(as: $0, expectedID: expectedID) })
            }
            .frame(maxWidth: compact ? .infinity : 720.zoomed, alignment: .leading)
        }
    }

    // MARK: - Goal support

    @ViewBuilder private var goalSupport: some View {
        LiveHeroGoalSupport(clock: store.clock, compact: compact, quiet: store.isPastFinishLine)
    }

    /// Secondary actions stay explicit beside their buttons because they do
    /// not vary by mode.
    private func performPrimaryAction() {
        store.performFocusPrimaryAction()
    }

    // MARK: - Tooltips

    // Each names the Session menu shortcut that does the same thing, so the
    // keyboard route is discoverable from the pointer.

    private var startHelp: String {
        shortcuts.tooltip("Starts a focus session", for: .startFocus)
    }

    private var pauseHelp: String {
        shortcuts.tooltip("Pauses the focus clock; app use is still recorded", for: .pauseOrResume)
    }

    private var resumeHelp: String {
        shortcuts.tooltip(
            store.isAway
                ? "Ends your time away and starts the focus clock again"
                : "Starts the focus clock again",
            for: .pauseOrResume)
    }

    /// Away is Pause that also stops recording app use: nobody is at the Mac.
    private var awayHelp: String {
        shortcuts.tooltip("Stops counting focus and app use until you're back", for: .stepAway)
    }

    /// A secondary action wherever a break may begin: the composition says
    /// where, and the Session menu's item asks the same question.
    private var offersBreak: Bool { composition.offersTakeBreak && showsTakeBreak }

    @ViewBuilder private var takeBreakButton: some View {
        // In the window's bar there is no room for the word.
        if offersBreak {
            FocusTakeBreakMenu(store: store, compact: chromePart == .row || isStrip)
        }
    }

    private var stopHelp: String {
        shortcuts.tooltip(
            "Ends this session and records it. A stretch under "
                + "\(Int(store.engine.store.minimumRecordedSession)) seconds is not kept.",
            for: .stopSession)
    }
}

private extension View {
    /// The live clock, spoken to the minute. Read to the second it changed
    /// while VoiceOver was still saying it; the trait tells VoiceOver the
    /// value moves on its own, so it is not announced as a change each time.
    func elapsedClockAccessibility(_ elapsed: TimeInterval) -> some View {
        accessibilityLabel("Elapsed")
            .accessibilityValue(Tokens.spokenElapsed(elapsed))
            .accessibilityAddTraits(.updatesFrequently)
    }
}

/// General save/finalisation failures stay in every operational Focus
/// consumer. The retry remains bound to SessionStore's retained originating
/// action; this view never reconstructs a target from current state.
private struct FocusOperationFailure: View {
    @ObservedObject var store: SessionStore
    let failure: FocusOperationFailureState

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(failure.message)
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Tokens.Space.m) {
                if failure.hasOriginBoundRetry {
                    Button("Retry Saving") { store.retryLastCorrection() }
                        .buttonStyle(StoryLinkStyle())
                        .help("Try saving the last change again")
                }
                Button("Dismiss") { store.dismissCorrectionError() }
                    .buttonStyle(StoryLinkStyle(tint: failure.hasOriginBoundRetry
                                                ? StoryStyle.supportingInk : StoryStyle.action))
                    .help("Hide this notice")
            }
        }
        .failureNotice("Change not saved")
    }
}

/// A word-labelled action keeps the Focus panel understandable without relying
/// on tooltip-only icon controls. Only the state-appropriate primary action is
/// filled; Away and Stop remain quiet secondary choices.
struct FocusActionButton: View {
    let title: String
    /// Nil where the words say it already ("+5 min").
    let symbol: String?
    /// What VoiceOver says when the title reads badly aloud ("+5 min").
    var spoken: String?
    var prominent = false
    /// A narrow session bar drops the symbol before losing a button's word.
    var adaptsToWidth = false
    /// The symbol alone, where the row has no room for the word; the label
    /// VoiceOver reads is the same.
    var iconOnly = false
    /// Stretches to share a row equally with its neighbours (the menu-bar
    /// popover's secondary action row).
    var fillsWidth = false
    /// A 1 pt line round it, where its fill alone does not show as a button.
    var edged = false
    /// Tinted for a moment when it is the likely next step, without the fill
    /// of the one main action.
    var highlighted = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if adaptsToWidth {
                ViewThatFits(in: .horizontal) {
                    FocusActionLabel(title: title, symbol: symbol, prominent: prominent)
                    FocusActionLabel(title: title, symbol: nil, prominent: prominent, compactPadding: true)
                }
            } else {
                FocusActionLabel(title: title, symbol: symbol, prominent: prominent,
                                 iconOnly: iconOnly, fillsWidth: fillsWidth, edged: edged, highlighted: highlighted)
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(spoken ?? DurationText.spoken(in: title))
    }
}

private struct IconOnlyIf: ViewModifier {
    let iconOnly: Bool
    init(_ iconOnly: Bool) { self.iconOnly = iconOnly }

    @ViewBuilder func body(content: Content) -> some View {
        if iconOnly { content.labelStyle(.iconOnly) } else { content }
    }
}

private struct FixedOrScaled: ViewModifier {
    let fillsWidth: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if fillsWidth {
            content.minimumScaleFactor(0.9)
        } else {
            content.fixedSize()
        }
    }
}

/// Prominent circular play/pause button paired with the popover's live clock.
private struct FocusTimerPrimaryButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Tokens.Typography.heading)
                .symbolSwap()
                .offset(x: symbol == "play.fill" ? 1 : 0)
                .frame(width: 40.zoomed, height: 40.zoomed)
                .background(Tokens.Colour.focus, in: Circle())
                .foregroundStyle(Tokens.Colour.onFocus)
                .contentShape(Circle())
                .accessibilityHidden(true)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
    }
}

/// Lays a single row of controls out at identical widths across the proposed
/// measure, so trailing edges align cleanly with the timer button above them.
struct EqualWidthRow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let count = CGFloat(subviews.count)
        let gaps = spacing * max(0, count - 1)
        if let width = proposal.width, width.isFinite {
            let cellWidth = max(0, (width - gaps) / count)
            let cellProposal = ProposedViewSize(width: cellWidth, height: proposal.height)
            let height = subviews.map { $0.sizeThatFits(cellProposal).height }.max() ?? 0
            return CGSize(width: width, height: height)
        }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let cellWidth = sizes.map(\.width).max() ?? 0
        let height = sizes.map(\.height).max() ?? 0
        return CGSize(width: cellWidth * count + gaps, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let count = CGFloat(subviews.count)
        let gaps = spacing * max(0, count - 1)
        let cellWidth = max(0, (bounds.width - gaps) / count)
        let cellProposal = ProposedViewSize(width: cellWidth, height: bounds.height)
        for (index, subview) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index) * (cellWidth + spacing)
            subview.place(at: CGPoint(x: x, y: bounds.midY),
                          anchor: .leading,
                          proposal: cellProposal)
        }
    }
}

/// The word-and-symbol pill of a Focus action, for a button or a menu.
struct FocusActionLabel: View {
    let title: String
    let symbol: String?
    var prominent = false
    var iconOnly = false
    var fillsWidth = false
    var edged = false
    var highlighted = false
    var compactPadding = false

    var body: some View {
        words
            .modifier(IconOnlyIf(iconOnly))
            .font(Tokens.Typography.body.weight(prominent ? .semibold : .regular))
            .lineLimit(1)
            .modifier(FixedOrScaled(fillsWidth: fillsWidth))
            .padding(.horizontal, horizontalPadding)
            // Align the minimum to a whole point so a 1× display cannot
            // round the two edges inward (44.8pt became 44pt at 160%).
            .frame(minWidth: iconOnly ? AccessibilityMetrics.minimumTargetSize : nil,
                   maxWidth: fillsWidth ? .infinity : nil,
                   minHeight: AccessibilityMetrics.minimumTargetSize.rounded(.up))
            .background(fill, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
            .foregroundStyle(ink)
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
                .strokeBorder(highlighted ? StoryStyle.ink(.blue) : edged ? StoryStyle.line : Color.clear, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
    }

    private var fill: AnyShapeStyle {
        if prominent { return AnyShapeStyle(Tokens.Colour.focus) }
        return highlighted ? AnyShapeStyle(StoryStyle.focus.opacity(0.12)) : AnyShapeStyle(Tokens.Colour.elevated)
    }

    private var ink: AnyShapeStyle {
        if prominent { return AnyShapeStyle(Tokens.Colour.onFocus) }
        return highlighted ? AnyShapeStyle(StoryStyle.ink(.blue)) : AnyShapeStyle(.primary)
    }

    @ViewBuilder private var words: some View {
        if let symbol {
            Label(title, systemImage: symbol)
        } else {
            Text(title)
        }
    }

    private var horizontalPadding: CGFloat {
        if iconOnly || compactPadding { return Tokens.Space.s }
        return fillsWidth ? Tokens.Space.xs : Tokens.Space.m
    }
}

/// Isolated 1 Hz clock leaves so ticking elapsed/goal figures redraw only
/// these subviews instead of the entire FocusHero or main window.
private struct LiveHeroRowClock: View {
    @ObservedObject var clock: SessionClockModel
    let isQuiet: Bool

    var body: some View {
        ClockText(seconds: clock.elapsed)
            .font(Tokens.Typography.clock)
            .foregroundStyle(isQuiet ? AnyShapeStyle(StoryStyle.supportingInk) : AnyShapeStyle(.primary))
            .fixedSize()
            .elapsedClockAccessibility(clock.elapsed)
    }
}

/// The row's second line. Agent time joins it once the agent has a minute.
struct LiveRowSubtitle: View {
    @ObservedObject var clock: SessionClockModel
    let subtitle: String
    let thread: String?

    var body: some View {
        let line = Self.line(subtitle, clock: clock)
        Text(line)
            .font(Tokens.Typography.body.monospacedDigit())
            .foregroundStyle(StoryStyle.supportingInk)
            .lineLimit(1)
            .help([line, thread].compactMap { $0 }.joined(separator: " · "))
            .accessibilityLabel(DurationText.spoken(in: line))
    }

    static func line(_ subtitle: String, clock: SessionClockModel) -> String {
        let lanes = clock.showsAgentLane
            ? Tokens.laneSplit(worked: clock.elapsed, agent: clock.agentElapsed, together: clock.agentTogether) : nil
        return [subtitle, lanes].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct LiveHeroDisplayClock<Trailing: View>: View {
    @ObservedObject var clock: SessionClockModel
    let quiet: Bool
    let compact: Bool
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: compact ? .leading : .center, spacing: Tokens.Space.xs) {
            if compact {
                HStack(alignment: .center, spacing: Tokens.Space.s) {
                    clockText
                    Spacer(minLength: Tokens.Space.s)
                    trailing()
                }
            } else {
                clockText
            }
            if clock.showsAgentLane {
                let lanes = Tokens.liveLaneSplit(worked: clock.elapsed, agent: clock.agentElapsed,
                                                 together: clock.agentTogether)
                HStack(alignment: .center, spacing: Tokens.Space.xs) {
                    Text(lanes)
                        .font(Tokens.Typography.body.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityLabel(DurationText.spoken(in: lanes.replacingOccurrences(of: "<", with: "less than ")))
                    InfoMark(title: "Agent time",
                             entries: [HelpEntry("You, Agent and at once", AgentPresence.timeBreakdownExplanation)])
                        .heldInTitleLine()
                }
            }
            if !quiet, clock.isT3Working, clock.agentElapsed < 60 {
                Text("T3 Code is working")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
    }

    private var clockText: some View {
        ClockText(seconds: clock.elapsed)
            .font(Tokens.Typography.display)
            .foregroundStyle(quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)) // ink: quiet, large text, 3:1
            .elapsedClockAccessibility(clock.elapsed)
    }
}

private struct LiveHeroThreadSummary: View {
    let store: SessionStore
    @ObservedObject var clock: SessionClockModel
    let compact: Bool

    var body: some View {
        let _ = clock.threadElapsed
        if let summary = store.threadSummaryLine {
            Text(durations: summary)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .multilineTextAlignment(compact ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LiveHeroGoalSupport: View {
    @ObservedObject var clock: SessionClockModel
    let compact: Bool
    var quiet = false

    var body: some View {
        if compact {
            let presentation = CompactGoalPresentation(clock.goal, quiet: quiet)
            // Whichever of the three fits: the full line, the line without
            // "Today", the bare figures. Each is true; none of them is an
            // ellipsis where the pace should be.
            ViewThatFits(in: .horizontal) {
                goalText(presentation.visible)
                goalText(presentation.short)
                goalText(presentation.bare)
            }
            // Outranks the row's spacer. At equal priority the two split the
            // slack, and the goal was starved to its bare figures with 30pt
            // of room going spare beside it.
            .layoutPriority(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(presentation.accessibility)
        } else {
            HStack(spacing: Tokens.Space.s) {
                GoalRing(progress: clock.goal.share,
                         diameter: 58.zoomed,
                         lineWidth: 6.zoomed,
                         label: DurationText.percent(min(clock.goal.share, 9.99)),
                         isMet: clock.goal.isMet)
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    let presentation = CompactGoalPresentation(clock.goal, quiet: quiet)
                    Text(durations: "Today · \(presentation.achieved) of \(presentation.target)")
                        .font(Tokens.Typography.body.monospacedDigit())
                    if !presentation.paceLine.isEmpty {
                        Text(durations: presentation.paceLine)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(clock.goal.isMet
                                             ? AnyShapeStyle(StoryStyle.successInk)
                                             : AnyShapeStyle(StoryStyle.supportingInk))
                    }
                }
            }
            .frame(maxWidth: 360.zoomed, alignment: .center)
            .accessibilityElement(children: .combine)
        }
    }

    private func goalText(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Typography.body.monospacedDigit())
            // The ink, not the swatch: system green text was about 2:1 in
            // the light appearance.
            .foregroundStyle(clock.goal.isMet
                             ? AnyShapeStyle(StoryStyle.successInk)
                             : AnyShapeStyle(StoryStyle.supportingInk))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}
