import SwiftUI

// Why the chrome is a hand-built row and not a native `.toolbar`
// (assessed on macOS 14; revisit if any of these stops being true):
//
// - Zoom. The interface zoom (80-160%) scales every length here through
//   `N.zoomed`. An NSToolbar keeps its own height and item sizes, so at 160%
//   the controls would outgrow it, and at 80% they would float in it.
// - The welcome tour finds the activity field, the session control, the
//   settings button and the period control by `coachAnchor`, a preference
//   that travels up the SwiftUI view tree. Toolbar items live in the window's
//   titlebar, outside that tree, so the tour could not point at them.
// - Custom controls. The activity field (with its suggestions), the Start
//   Focus capsule and the History button that drops its word before it
//   truncates (`ViewThatFits`) are not toolbar items. AppKit lays out and
//   overflows a toolbar itself, into a ">>" menu, and cannot do either.
// - The look. The row sits in the full-size content under a hidden title
//   bar, in the story's canvas colour. A native toolbar needs a visible title
//   bar and system toolbar material, and the offscreen captures that build
//   `MainWindowView` without an NSWindow toolbar would lose the row.
//
// The part of a native toolbar worth having is a menu command behind every
// item, and each chrome action has one:
//   Back to Story ......... Navigate > Story (⌘1)
//   History ............... Navigate > History (⌘2)
//   Activity field, Start Focus, session pill
//                           Navigate > Session Controls (⌘7), and the
//                           Session menu (⌥⌘N, P, A, B, S)
//   Ask ................... Navigate > Ask Daybook… (⌘K)
//   Settings .............. Settings… (⌘,)
//   Go to Date… ........... Navigate > Go to Date… (⌘J)
// Navigate > Previous Day and Next Day (⌥⌘← and ⌥⌘→) have no chrome control.

enum StoryChromeFocus: Hashable {
    case session
    case settings
}

enum ChromeSessionControl {
    /// The story's chrome holds the full controls, so it has no small pill;
    /// History's chrome holds its own centre, so the pill is its way back to
    /// the session.
    static func isShown(workspace: MainReadingWorkspace) -> Bool { workspace == .history }
}

/// The window's one chrome row, in the design's order: clearance for the native
/// traffic lights, the way back, the workspace's controls, the live session,
/// Ask and Settings. It never scrolls and it is the only global navigation.
/// Full screen hides the traffic lights, so their clearance goes with them.
struct StoryChromeBar: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var navigation: MainWindowModel
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared
    /// Whether Ask's button is in the bar: Ask can run on this Mac and the
    /// Settings switch is on.
    var showsAsk = false
    @FocusState private var focusedControl: StoryChromeFocus?
    /// The activity field in the bar, so ⌘7 and the tour can hand it the cursor.
    @FocusState private var intentFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A scope pill is the target floor plus the container's 3pt inset each side.
    static var controlRowHeight: CGFloat { AccessibilityMetrics.minimumTargetSize + 6.zoomed }
    var body: some View {
        HStack(spacing: Tokens.Space.l) {
            // The real window controls live here; the bar must not draw its own.
            TrafficLightGap()
            backSlot
            workspaceControls
            if ChromeSessionControl.isShown(workspace: navigation.workspace) {
                StorySessionControl(store: store,
                                    focus: $focusedControl,
                                    onDetails: { navigation.focusSessionControls() })
                    .transition(Tokens.Motion.transition(
                        .opacity.combined(with: .scale(scale: 0.9)), reduceMotion: reduceMotion))
                    .coachAnchor(.sessionControl)
            }
            PomodoroChromeControl(store: store) {
                navigation.openSettings(section: .pomodoro)
            }
            if showsAsk {
                AskChromeButton(isActive: navigation.askPanelOpen && navigation.askPlacement == .panel) {
                    navigation.openAsk()
                }
            }
            Button { navigation.openSheet(.settings) } label: {
                // A borderless toolbar symbol, like every Mac toolbar's.
                Image(systemName: "gearshape")
                    .font(Tokens.Typography.control)
                    .frame(width: AccessibilityMetrics.minimumTargetSize,
                           height: AccessibilityMetrics.minimumTargetSize)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .contentShape(Circle())
                    .hoverHighlight(cornerRadius: Tokens.Radius.capsule)
            }
            .buttonStyle(PressableStyle())
            .focused($focusedControl, equals: .settings)
            .help(shortcuts.tooltip("Open Settings", for: .openSettings))
            .accessibilityLabel("Settings")
            .coachAnchor(.settings)
        }
        // The row is as tall as the scope control whether or not the scope
        // control is in it. History has none, and the bar shrank by six
        // points on entry, taking the divider and the page with it.
        .frame(minHeight: Self.controlRowHeight)
        .padding(.horizontal, Tokens.Space.l)
        .padding(.vertical, Tokens.Space.s)
        .background(StoryStyle.canvas)
        // The window buttons sit level with the row's middle, at any zoom.
        .background(GeometryReader { TrafficLightCentre(height: $0.size.height) })
        .animation(Tokens.Motion.animation(Tokens.Motion.swap, reduceMotion: reduceMotion),
                   value: navigation.workspace)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Toolbar")
        .onChange(of: navigation.workspace) { _, workspace in
            if workspace != .story { intentFocused = false }
        }
        .onChange(of: navigation.focusRestorationRequest, initial: true) { _, target in
            guard let target else { return }
            navigation.consumeFocusRestorationRequest()
            // Switching from History mounts FocusHero on this pass; wait one
            // run-loop turn so its activity field exists before taking focus.
            DispatchQueue.main.async {
                switch target {
                case .sessionControls:
                    // The field is only in the story's bar; History has the pill.
                    if navigation.workspace == .story { intentFocused = true } else { focusedControl = .session }
                case .settings: focusedControl = .settings
                }
            }
        }
        .onChange(of: intentFocused) { _, focused in if focused { navigation.noteActivityFieldEngaged() } }
        // ⌘J: the calendar is on History's chrome, which this request has
        // just brought up if the story was showing.
        .onChange(of: navigation.historyCalendarRequest) {
            DispatchQueue.main.async {
                if navigation.workspace == .history { historyCalendarShown.value = true }
            }
        }
        .onChange(of: navigation.workspace) { _, workspace in
            if workspace != .history, historyCalendarShown.value {
                historyCalendarShown.value = false
            }
        }
    }

    /// The way back, in a slot that exists in every workspace. "‹ Story" used
    /// to be inserted in front of the scope pills on History, so
    /// the pills — and everything after them — moved right by its width and
    /// back again on return. The slot is the width of one round button; Story
    /// leaves it empty, and the pills sit in the same place in every view.
    private var backSlot: some View {
        ZStack {
            if navigation.workspace != .story {
                IconButton(systemImage: "chevron.left",
                           help: shortcuts.tooltip("Back to Story", for: .showStory),
                           label: "Back to Story") {
                    navigation.returnToStory()
                }
                .transition(Tokens.Motion.transition(
                    .opacity.combined(with: .scale(scale: 0.9)), reduceMotion: reduceMotion))
            }
        }
        .frame(width: AccessibilityMetrics.minimumTargetSize,
               height: AccessibilityMetrics.minimumTargetSize)
    }

    /// Every workspace lays out the same three columns — context, period,
    /// links — between the same spacers, and the links sit against the session
    /// control, so a change of workspace changes words, not positions. The bar
    /// holds controls and the way back; a workspace names itself in its page.
    @ViewBuilder private var workspaceControls: some View {
        switch navigation.workspace {
        case .story:
            // The story is today, and the bar is where a session begins,
            // pauses and ends: the controls are its centre.
            Group {
                FocusHero(store: store, intentFocused: $intentFocused, compact: true, wide: true,
                          showsGoal: false, chromePart: .row)
                    .coachAnchor(.activityField)
            }
            .coachAnchor(.sessionControl)
            .storyRenderEvidence(.storyChromeControls)
            crossLinks
        case .history:
            // History is one list, newest first: the bar names it and offers
            // the calendar. Scrolling replaces paging, so there are no arrows.
            Text("History")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Tokens.Space.s)
            jumpToDate
                .coachAnchor(.periodNav)
            Spacer(minLength: Tokens.Space.s)
        }
    }

    /// The way to History, as a toolbar button rather than a web-style link.
    /// Navigation belongs in the chrome; it sat below every rail card, so
    /// reaching it meant scrolling past the content first. History's own bar
    /// has the back button instead.
    private var crossLinks: some View {
        Button { navigation.open(tab: .review) } label: {
            // The word goes before it would wrap or truncate; the symbol and
            // the help tag stay.
            ViewThatFits(in: .horizontal) {
                Label("History", systemImage: "clock.arrow.circlepath").fixedSize()
                Label("History", systemImage: "clock.arrow.circlepath").labelStyle(.iconOnly)
            }
                .font(Tokens.Typography.label)
                .padding(.horizontal, Tokens.Space.s)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
        .help(shortcuts.tooltip("History", for: .showHistory))
    }

    @StateObject private var historyCalendarShown = BoolBox()

    /// History's calendar: pick a day and the journal selects it and scrolls
    /// there. Each date shows its focus, so the calendar is also a map.
    private var jumpToDate: some View {
        Button { historyCalendarShown.value.toggle() } label: {
            Label("Go to Date…", systemImage: "calendar")
                .font(Tokens.Typography.label)
                .padding(.horizontal, Tokens.Space.s)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
        .help(shortcuts.tooltip("Go to Date", for: .goToDate))
        .accessibilityHint("Opens the calendar; the day you pick is selected in the list")
        .popover(isPresented: Binding(get: { historyCalendarShown.value },
                                      set: { historyCalendarShown.value = $0 }),
                 arrowEdge: .bottom) {
            DayPickerCalendar(
                selected: navigation.reviewSelectedDate ?? store.periodCalendar.startOfDay(for: store.now()),
                earliest: store.earliestSelectableDay,
                goal: store.goal.goal,
                calendar: store.periodCalendar,
                facts: { store.dayFacts(inMonthOf: $0) }) { day in
                    navigation.openHistory(day: day)
                    historyCalendarShown.value = false
                }
        }
    }
}

/// The live session in the chrome. Running, it shows the clock and pauses on
/// click; idle, it starts one — the window must be able to begin work, not only
/// describe it.
struct StorySessionControl: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var clock: SessionClockModel
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared
    var focus: FocusState<StoryChromeFocus?>.Binding
    var onDetails: () -> Void

    init(store: SessionStore, focus: FocusState<StoryChromeFocus?>.Binding, onDetails: @escaping () -> Void = {}) {
        self.store = store
        self.clock = store.clock
        self.focus = focus
        self.onDetails = onDetails
    }

    private var liveHelp: String {
        let base: String
        if store.pendingAway != nil {
            base = "Review away question"
        } else if store.isPaused {
            base = "Resume or manage paused session"
        } else {
            base = "Open session controls"
        }
        return shortcuts.tooltip(base, for: .showSessionControls)
    }

    var body: some View {
        if store.isIdle {
            Button(action: onDetails) {
                HStack(spacing: Tokens.Space.xs) {
                    Image(systemName: "play.fill").font(Tokens.Typography.caption)
                    Text("Start Focus…").font(Tokens.Typography.label)
                }
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Tokens.Space.m)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .background(Tokens.Colour.focus, in: Capsule())
                .contentShape(Capsule())
                .foregroundStyle(Tokens.Colour.onFocus)
            }
            .buttonStyle(PressableStyle())
            .focused(focus, equals: .session)
            .help(shortcuts.tooltip("Start Focus…", for: .showSessionControls))
            .accessibilityLabel("Start Focus…")
            .accessibilityHint("Opens the session controls to choose an activity")
        } else {
            Button(action: onDetails) {
                HStack(spacing: Tokens.Space.s) {
                    // The story's focus ink: system blue on its own tint was
                    // 3.3:1 in the light appearance.
                    Circle()
                        .fill(StoryStyle.focus)
                        .frame(width: 7.zoomed, height: 7.zoomed)
                        .opacity(store.isPaused ? 0.4 : 1)
                    // Seconds swap plainly; only a new minute rolls, so the
                    // corner of the window is not in motion every second.
                    ClockText(seconds: clock.elapsed)
                        .font(Tokens.Typography.label)
                        .foregroundStyle(StoryStyle.focus)
                    if store.pendingAway != nil {
                        Divider().frame(height: 12.zoomed)
                        Text("Review away")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                    } else if store.isPaused {
                        // A dimmer dot was the only sign the clock had stopped.
                        Divider().frame(height: 12.zoomed)
                        Text("Paused")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                }
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Tokens.Space.m)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .background(StoryStyle.focus.opacity(0.12), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(PressableStyle())
            .focused(focus, equals: .session)
            .help(liveHelp)
            .accessibilityLabel("Session, \(Tokens.spokenElapsed(clock.elapsed)), "
                                + (store.pendingAway != nil ? "away question waiting"
                                   : store.isPaused ? "paused" : "running"))
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityHint("Open session controls, including pause, resume and end")
        }
    }
}
