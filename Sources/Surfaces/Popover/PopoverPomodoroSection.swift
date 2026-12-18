import SwiftUI

/// Compact Pomodoro control surface for the menu-bar popover.
/// Visually framed as a lightweight pacing bar beneath `HeroCard` so Pomodoro
/// actions (`Pause`, `End`) are never confused with the focus session's own controls.
struct PopoverPomodoroSection: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared
    var dense = false
    var showsCardChrome = true
    var onOpenSettings: () -> Void = {}

    var body: some View {
        let _ = shortcuts
        let content = Group {
            if let pomo = store.activePomodoro {
                activeView(pomo)
            } else {
                inactiveBar
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if showsCardChrome {
            content
                .card(padding: dense ? Tokens.Space.m : Tokens.Space.l,
                      radius: Tokens.Radius.popoverCard)
        } else {
            content
                .padding(dense ? Tokens.Space.m : Tokens.Space.l)
        }
    }

    // MARK: - Inactive start row

    private var inactiveBar: some View {
        let config = store.currentPomodoroConfig
        let workMinutes = PomodoroConfig.wholeMinutes(config.workLength)
        return HStack(spacing: Tokens.Space.s) {
            HStack(spacing: Tokens.Space.s) {
                Image(systemName: "timer")
                    .font(Tokens.Typography.rowTitle)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text("Pomodoro")
                        .font(Tokens.Typography.label)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(workMinutes)m · \(config.cycleMode.shortTitle)")
                        .font(Tokens.Typography.meta.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Tokens.Space.xs)
            HStack(spacing: Tokens.Space.xs) {
                ZStack {
                    FocusActionButton(title: "Start \(workMinutes)m", symbol: "play.fill") {
                        store.startPomodoro()
                    }
                    .disabled(!store.canStartPomodoro)
                }
                .help(store.pomodoroStartDisabledReason ?? shortcuts.tooltip("Starts Pomodoro", for: .togglePomodoro))

                PomodoroQuickMenu(store: store, onOpenSettings: onOpenSettings)
            }
        }
    }

    // MARK: - Active states

    @ViewBuilder private func activeView(_ pomo: ActivePomodoro) -> some View {
        if case .onBreak(let isLong) = pomo.phase {
            onBreakFooter(pomo, isLong: isLong)
        } else {
            VStack(alignment: .leading, spacing: dense ? 10.zoomed : Tokens.Space.m) {
                headerRow(pomo)
                if pomo.phase == .working || pomo.phase == .workOvertime {
                    LivePomodoroCountdownBlock(store: store, pomo: pomo) {
                        countdownAccessory(pomo)
                    }
                }
                actionRow(pomo)
            }
        }
    }

    private func headerRow(_ pomo: ActivePomodoro) -> some View {
        let status = store.pomodoroStatusText
        let roundSummary = [pomo.roundBadge, pomo.isStandalone ? "Standalone" : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
        let headerHelp = ["Pomodoro", pomo.roundBadge, pomo.isStandalone ? "Standalone" : nil, status]
            .compactMap { $0 }
            .joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 2.zoomed) {
            HStack(spacing: Tokens.Space.xs) {
                HStack(spacing: Tokens.Space.xs) {
                    Image(systemName: "timer")
                        .font(Tokens.Typography.label)
                        .foregroundStyle(pomo.phase == .workOvertime ? StoryStyle.attentionInk : StoryStyle.supportingInk)
                        .accessibilityHidden(true)
                    Text("Pomodoro")
                        .font(Tokens.Typography.label)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize()
                    Text("·")
                        .font(Tokens.Typography.meta)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityHidden(true)
                    Text(roundSummary)
                        .font(Tokens.Typography.meta)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .help(headerHelp)
                Spacer(minLength: Tokens.Space.xs)
                PomodoroLayoutMenu(store: store, onOpenSettings: onOpenSettings)
            }
            if let status {
                Text(status)
                    .font(pomo.phase == .awaitingNextRound ? Tokens.Typography.body : Tokens.Typography.pill)
                    .foregroundStyle(pomo.phase == .workOvertime && !pomo.isPaused
                                     ? StoryStyle.attentionInk
                                     : StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func countdownAccessory(_ pomo: ActivePomodoro) -> some View {
        switch pomo.phase {
        case .working:
            let paused = pomo.isPaused
            ZStack {
                Button {
                    store.togglePausePomodoro()
                } label: {
                    Image(systemName: paused ? "play.fill" : "pause.fill")
                        .font(Tokens.Typography.label)
                        .symbolSwap()
                        .offset(x: paused ? 1 : 0)
                        .frame(width: 32.zoomed, height: 32.zoomed)
                        .background(paused ? AnyShapeStyle(Tokens.Colour.focus)
                                           : AnyShapeStyle(Tokens.Colour.elevated),
                                    in: Circle())
                        .foregroundStyle(paused ? AnyShapeStyle(Tokens.Colour.onFocus)
                                                : AnyShapeStyle(.primary))
                        .contentShape(Circle())
                        .contentShape(.focusEffect, Circle())
                }
                .buttonStyle(PressableStyle())
                .disabled(!store.canTogglePausePomodoro)
                .accessibilityLabel(paused ? "Resume Pomodoro" : "Pause Pomodoro")
            }
            .help(paused
                  ? (store.canResumePomodoro
                     ? shortcuts.tooltip("Resumes the Pomodoro timer", for: .pausePomodoro)
                     : "Resume your focus session to continue Pomodoro")
                  : shortcuts.tooltip("Pauses only Pomodoro; your session keeps running", for: .pausePomodoro))
        case .workOvertime:
            if store.canTakeBreak {
                let breakMin = PomodoroConfig.wholeMinutes(pomo.nextBreakLength)
                FocusActionButton(title: "Break \(breakMin)m", symbol: "cup.and.saucer.fill",
                                  spoken: "Start \(breakMin)-minute Pomodoro break",
                                  prominent: true) {
                    store.startPomodoroBreak()
                }
                .help("Starts your \(breakMin)-minute Pomodoro break")
            }
        case .awaitingNextRound, .onBreak:
            EmptyView()
        }
    }

    @ViewBuilder private func actionRow(_ pomo: ActivePomodoro) -> some View {
        switch pomo.phase {
        case .working:
            EqualWidthRow(spacing: 6.zoomed) {
                FocusActionButton(title: "5m", symbol: "plus",
                                  spoken: "Add 5 minutes to Pomodoro",
                                  fillsWidth: true) {
                    store.extendPomodoro()
                }
                .help("Adds 5 minutes to this Pomodoro block")

                if store.canTakeBreak {
                    FocusActionButton(title: "Break", symbol: "cup.and.saucer",
                                      spoken: "Take Pomodoro break now",
                                      fillsWidth: true) {
                        store.startPomodoroBreak()
                    }
                    .help("Starts your Pomodoro break now")
                }

                FocusActionButton(title: "End", symbol: "xmark",
                                  spoken: "End Pomodoro",
                                  fillsWidth: true) {
                    store.stopPomodoro()
                }
                .help(shortcuts.tooltip("Ends Pomodoro; your focus session keeps running", for: .togglePomodoro))
            }
        case .workOvertime:
            EqualWidthRow(spacing: 6.zoomed) {
                FocusActionButton(title: "5m", symbol: "plus",
                                  spoken: "Add 5 minutes to Pomodoro",
                                  fillsWidth: true) {
                    store.extendPomodoro()
                }
                .help("Adds 5 more minutes to this work block")

                if pomo.config.cycleMode == .repeating {
                    FocusActionButton(title: "Skip", symbol: "forward.end",
                                      spoken: "Skip break and start next round",
                                      fillsWidth: true) {
                        store.skipPomodoroBreak()
                    }
                    .help("Skips the break and starts the next round")
                }

                FocusActionButton(title: "End", symbol: "xmark",
                                  spoken: "End Pomodoro",
                                  fillsWidth: true) {
                    store.stopPomodoro()
                }
                .help(shortcuts.tooltip("Ends Pomodoro; your focus session keeps running", for: .togglePomodoro))
            }
        case .awaitingNextRound:
            HStack(spacing: 6.zoomed) {
                FocusActionButton(title: "Start Round \(pomo.round)", symbol: "play.fill",
                                  prominent: true, fillsWidth: true) {
                    store.startNextPomodoroRound()
                }
                .help("Starts round \(pomo.round)")
                FocusActionButton(title: "End", symbol: "xmark",
                                  spoken: "End Pomodoro") {
                    store.stopPomodoro()
                }
                .help(shortcuts.tooltip("Ends Pomodoro; your focus session keeps running", for: .togglePomodoro))
            }
        case .onBreak:
            EmptyView()
        }
    }

    private func onBreakFooter(_ pomo: ActivePomodoro, isLong: Bool) -> some View {
        let nextText: String = {
            if pomo.config.cycleMode == .singleBlock { return "Single block break" }
            let nextRound = isLong ? 1 : (pomo.round + 1)
            if let every = pomo.config.longBreakEvery {
                return "Round \(nextRound) of \(every) next"
            }
            return "Round \(nextRound) next"
        }()
        return HStack(spacing: Tokens.Space.s) {
            HStack(spacing: Tokens.Space.xs) {
                Image(systemName: "timer")
                    .font(Tokens.Typography.meta)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
                Text("Pomodoro · \(nextText)")
                    .font(Tokens.Typography.meta)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .help("Pomodoro · \(nextText)")
            Spacer(minLength: Tokens.Space.xs)
            Button("End Pomodoro") { store.stopPomodoro() }
                .buttonStyle(StoryLinkStyle())
                .help("Ends the Pomodoro cycle while letting your current break finish")
        }
    }
}

/// Isolated 1 Hz leaf inside the popover card so sibling views never redraw every second.
private struct LivePomodoroCountdownBlock<Accessory: View>: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var clock: SessionClockModel
    let pomo: ActivePomodoro
    let accessory: () -> Accessory

    init(store: SessionStore, pomo: ActivePomodoro, @ViewBuilder accessory: @escaping () -> Accessory) {
        self.store = store
        self.clock = store.clock
        self.pomo = pomo
        self.accessory = accessory
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .center, spacing: Tokens.Space.s) {
                Text(PomodoroCountdown.cardText(phase: pomo.phase,
                                                remaining: clock.pomodoroRemaining,
                                                overtime: clock.pomodoroOvertime,
                                                format: store.pomodoroMenuBarFormat,
                                                overtimeDisplay: store.pomodoroOvertimeDisplay))
                    .font(Tokens.Typography.clock.monospacedDigit())
                    .foregroundStyle(pomo.phase == .workOvertime
                                     ? StoryStyle.attentionInk
                                     : (pomo.isPaused ? StoryStyle.supportingInk : .primary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .accessibilityLabel("Pomodoro timer")
                    .accessibilityValue(spokenValue)
                    .accessibilityAddTraits(.updatesFrequently)

                Spacer(minLength: Tokens.Space.xs)

                accessory()
            }

            GeometryReader { proxy in
                let width = max(0, proxy.size.width)
                let fill = width * min(1, max(0, clock.pomodoroProgress))
                ZStack(alignment: .leading) {
                    Capsule().fill(Tokens.Colour.elevated)
                    Capsule()
                        .fill(pomo.phase == .workOvertime ? Tokens.Colour.attention : Tokens.Colour.focus)
                        .frame(width: fill)
                }
            }
            .frame(height: 4.zoomed)
            .accessibilityHidden(true)
        }
    }

    private var spokenValue: String {
        switch pomo.phase {
        case .working:
            return PomodoroCountdown.spokenWork(remaining: clock.pomodoroRemaining)
        case .workOvertime:
            return PomodoroCountdown.spokenOvertime(overtime: clock.pomodoroOvertime)
        case .onBreak:
            return "On break"
        case .awaitingNextRound:
            return "Ready for next round"
        }
    }
}

/// Quick preset, single-block, standalone, and menu-bar layout dropdown beside Start Pomodoro.
private struct PomodoroQuickMenu: View {
    @ObservedObject var store: SessionStore
    var onOpenSettings: () -> Void

    var body: some View {
        let config = store.currentPomodoroConfig
        Menu {
            Section("Presets") {
                ForEach(PomodoroPreset.allCases, id: \.self) { preset in
                    Button {
                        store.startPomodoro(presetOverride: preset)
                    } label: {
                        if config.preset == preset {
                            Label(preset.pickerTitle, systemImage: "checkmark")
                        } else {
                            Text(preset.pickerTitle)
                        }
                    }
                    .disabled(!store.canStartPomodoro)
                }
            }
            Section("Run mode") {
                Button {
                    store.startPomodoro(cycleModeOverride: .singleBlock)
                } label: {
                    if config.cycleMode == .singleBlock {
                        Label("Start Single Block", systemImage: "checkmark")
                    } else {
                        Text("Start Single Block")
                    }
                }
                .disabled(!store.canStartPomodoro)

                Button {
                    store.startPomodoro(cycleModeOverride: .repeating)
                } label: {
                    if config.cycleMode == .repeating {
                        Label("Start Repeating Cycle", systemImage: "checkmark")
                    } else {
                        Text("Start Repeating Cycle")
                    }
                }
                .disabled(!store.canStartPomodoro)

                if store.isIdle && store.canStartStandalonePomodoro {
                    Button("Start Standalone (No Session)") {
                        store.startPomodoro(standaloneOverride: true)
                    }
                }
            }
            Section("Menu bar display") {
                ForEach(PomodoroMenuBarMode.allCases, id: \.self) { mode in
                    Button {
                        store.setPomodoroMenuBarMode(mode)
                    } label: {
                        if store.pomodoroMenuBarMode == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            }
            Divider()
            Button("Pomodoro Settings…", action: onOpenSettings)
        } label: {
            Image(systemName: "chevron.down")
                .font(Tokens.Typography.label)
                .padding(.horizontal, Tokens.Space.xs)
                .frame(minWidth: AccessibilityMetrics.minimumTargetSize,
                       minHeight: AccessibilityMetrics.minimumTargetSize)
                .background(Tokens.Colour.elevated,
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
                .foregroundStyle(.primary)
                .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
                .contentShape(.focusEffect, RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(PressableStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Pomodoro options and presets")
        .accessibilityLabel("Pomodoro options")
    }
}

/// Compact layout-switcher menu while Pomodoro is running.
private struct PomodoroLayoutMenu: View {
    @ObservedObject var store: SessionStore
    var onOpenSettings: () -> Void

    var body: some View {
        Menu {
            Section("Menu bar display") {
                ForEach(PomodoroMenuBarMode.allCases, id: \.self) { mode in
                    Button {
                        store.setPomodoroMenuBarMode(mode)
                    } label: {
                        if store.pomodoroMenuBarMode == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            }
            Divider()
            Button("Pomodoro Settings…", action: onOpenSettings)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(Tokens.Typography.control)
                .foregroundStyle(StoryStyle.supportingInk)
                .frame(width: AccessibilityMetrics.minimumTargetSize,
                       height: AccessibilityMetrics.minimumTargetSize)
                .contentShape(Circle())
                .contentShape(.focusEffect, Circle())
        }
        .menuStyle(.button)
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.capsule))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Menu bar layout and Pomodoro settings")
        .accessibilityLabel("Pomodoro layout options")
    }
}

// MARK: - Main Window Chrome Control

/// Compact Pomodoro control in `StoryChromeBar`.
/// When off, stays a single toolbar-sized timer icon opening a lightweight
/// quick-start popover; when active, renders a compact live countdown pill
/// observing `store.clock` in its own leaf view so the toolbar stays off 1 Hz.
struct PomodoroChromeControl: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared
    var onOpenSettings: () -> Void
    @State private var popoverOpen = false

    var body: some View {
        let _ = shortcuts
        ZStack {
            if let pomo = store.activePomodoro {
                LivePomodoroChromePillButton(store: store, pomo: pomo, isOpen: popoverOpen) {
                    popoverOpen.toggle()
                }
            } else {
                Button { popoverOpen.toggle() } label: {
                    Image(systemName: "timer")
                        .font(Tokens.Typography.control)
                        .frame(width: AccessibilityMetrics.minimumTargetSize,
                               height: AccessibilityMetrics.minimumTargetSize)
                        .foregroundStyle(popoverOpen
                                         ? AnyShapeStyle(StoryStyle.action)
                                         : AnyShapeStyle(StoryStyle.supportingInk))
                        .background(popoverOpen ? StoryStyle.well : Color.clear,
                                    in: Circle())
                        .overlay(Circle()
                            .strokeBorder(popoverOpen ? StoryStyle.action : Color.clear, lineWidth: 1))
                        .hoverHighlight(cornerRadius: Tokens.Radius.capsule)
                        .contentShape(Circle())
                        .contentShape(.focusEffect, Circle())
                }
                .buttonStyle(PressableStyle(hovers: false))
                .accessibilityLabel("Start Pomodoro")
                .accessibilityValue(popoverOpen ? "Expanded" : "Collapsed")
            }
        }
        .help(shortcuts.tooltip(store.isPomodoroActive ? "Pomodoro controls" : "Start Pomodoro",
                                for: .togglePomodoro))
        .popover(isPresented: $popoverOpen, arrowEdge: .bottom) {
            PopoverPomodoroSection(store: store, dense: true, showsCardChrome: false, onOpenSettings: {
                popoverOpen = false
                onOpenSettings()
            })
            .frame(width: 310.zoomed)
            .padding(Tokens.Space.xs)
            .zoomRoot()
            .onExitCommand { popoverOpen = false }
        }
    }
}

private struct LivePomodoroChromePillButton: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var clock: SessionClockModel
    let pomo: ActivePomodoro
    let isOpen: Bool
    let action: () -> Void

    init(store: SessionStore, pomo: ActivePomodoro, isOpen: Bool, action: @escaping () -> Void) {
        self.store = store
        self.clock = store.clock
        self.pomo = pomo
        self.isOpen = isOpen
        self.action = action
    }

    private var pillText: String {
        switch pomo.phase {
        case .working:
            return PomodoroCountdown.workText(remaining: clock.pomodoroRemaining,
                                              format: store.pomodoroMenuBarFormat)
        case .workOvertime:
            return PomodoroCountdown.overtimeText(overtime: clock.pomodoroOvertime,
                                                  display: store.pomodoroOvertimeDisplay,
                                                  format: store.pomodoroMenuBarFormat)
        case .onBreak:
            return PomodoroCountdown.breakText(remaining: clock.breakRemaining,
                                               format: store.pomodoroMenuBarFormat)
        case .awaitingNextRound:
            return "Next"
        }
    }

    private var spokenValue: String {
        let phaseText: String
        switch pomo.phase {
        case .working:
            phaseText = PomodoroCountdown.spokenWork(remaining: clock.pomodoroRemaining)
        case .workOvertime:
            phaseText = PomodoroCountdown.spokenOvertime(overtime: clock.pomodoroOvertime)
        case .onBreak:
            phaseText = "On break, \(BreakCountdown.spoken(remaining: clock.breakRemaining))"
        case .awaitingNextRound:
            phaseText = "Ready for next round"
        }
        let pausedSuffix = pomo.isPaused ? ", paused" : ""
        return "\(phaseText), \(pomo.roundBadge)\(pausedSuffix)"
    }

    private var foregroundStyle: AnyShapeStyle {
        if pomo.phase == .workOvertime { return AnyShapeStyle(StoryStyle.attentionInk) }
        if pomo.isPaused { return AnyShapeStyle(StoryStyle.supportingInk) }
        return AnyShapeStyle(.primary)
    }

    var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                pillLabel(showsRound: true)
                pillLabel(showsRound: false)
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Pomodoro controls")
        .accessibilityValue(spokenValue)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var pillSymbol: String {
        if case .onBreak = pomo.phase { return "cup.and.saucer.fill" }
        return "timer"
    }

    private func pillLabel(showsRound: Bool) -> some View {
        HStack(spacing: Tokens.Space.xs) {
            Image(systemName: pillSymbol)
                .font(Tokens.Typography.pill)
                .accessibilityHidden(true)
            Text(pillText)
                .font(Tokens.Typography.label.monospacedDigit())
            if showsRound {
                Text(pomo.compactRoundBadge)
                    .font(Tokens.Typography.pill.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, showsRound ? 10.zoomed : Tokens.Space.s)
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
        .background(Tokens.Colour.elevated, in: Capsule())
        .overlay(Capsule().strokeBorder(isOpen ? StoryStyle.action : Color.clear, lineWidth: 1.5.zoomed))
        .foregroundStyle(foregroundStyle)
        .contentShape(Capsule())
        .contentShape(.focusEffect, Capsule())
    }
}
