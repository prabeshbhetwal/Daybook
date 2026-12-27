import AppKit
import SwiftUI

/// Settings → Pomodoro: countdown presets, menu bar layout, session coupling
/// and break-handoff alerts. All lengths come from Tokens or `N.zoomed`.
extension SettingsGroups {
    var pomodoro: some View {
        VStack(alignment: .leading, spacing: layout.panelSpacing) {
            pomodoroTimerPanel
            pomodoroMenuBarPanel
            pomodoroSessionPanel
            pomodoroBreaksPanel
        }
    }

    // MARK: - Timer & presets

    private var pomodoroTimerPanel: some View {
        SurfacePanel(title: "Timer and presets", layout: layout) {
            preferenceRow("Preset", detail: model.pomodoroPreset.summaryNote) {
                RowMenu("Preset", selection: $model.pomodoroPreset,
                        options: PomodoroPreset.allCases) { $0.pickerTitle }
            }
            if model.pomodoroPreset == .custom {
                pomodoroCustomRows
            }
            rowDivider
            preferenceRow("Cycle mode",
                          detail: "Repeating rounds keep cycling into breaks; single block stops after one round.") {
                Picker("Cycle mode", selection: $model.pomodoroCycleMode) {
                    ForEach(PomodoroCycleMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .accessibilityLabel("Cycle mode")
            }
        }
    }

    @ViewBuilder private var pomodoroCustomRows: some View {
        let custom = model.pomodoroCustom
        rowDivider
        preferenceRow("Work") { pomodoroStepper("Work", \.workMinutes, 5...120, step: 5) }
        rowDivider
        preferenceRow("Short break") { pomodoroStepper("Short break", \.shortBreakMinutes, 1...30, step: 1) }
        rowDivider
        preferenceRow("Long break every",
                      detail: Self.pomodoroLongBreakDetail(every: custom.longBreakEvery)) {
            RowMenu("Long break every", selection: pomodoroCustomBinding(\.longBreakEvery),
                    options: [nil] + (2...8).map { Optional($0) }) { $0.map { "\($0) rounds" } ?? "Off" }
        }
        if custom.longBreakEvery != nil {
            rowDivider
            preferenceRow("Long break length") {
                pomodoroStepper("Long break length", \.longBreakMinutes,
                                max(5, custom.shortBreakMinutes)...60, step: 5)
            }
        }
    }

    private func pomodoroCustomBinding<Value>(_ keyPath: WritableKeyPath<PomodoroCustomConfig, Value>) -> Binding<Value> {
        Binding(get: { model.pomodoroCustom[keyPath: keyPath] },
                set: { value in
                    var custom = model.pomodoroCustom
                    custom[keyPath: keyPath] = value
                    model.pomodoroCustom = custom
                })
    }

    private func pomodoroStepper(_ label: String,
                                 _ keyPath: WritableKeyPath<PomodoroCustomConfig, Int>,
                                 _ range: ClosedRange<Int>,
                                 step: Int) -> some View {
        let minutes = pomodoroCustomBinding(keyPath)
        return Stepper(value: minutes, in: range, step: step) {
            Text("\(minutes.wrappedValue) min").font(Tokens.Typography.control).monospacedDigit()
        }
        .accessibilityLabel(label)
        .accessibilityValue("\(minutes.wrappedValue) minutes")
    }

    private static func pomodoroLongBreakDetail(every: Int?) -> String {
        guard let every else { return "When off, every break is the same length." }
        return "After every \(Ordinal.text(every)) round, the break is the long one."
    }

    // MARK: - Menu bar

    /// Enabled state for each control in the Pomodoro menu bar panel.
    /// `Countdown format` and `When work finishes` stay enabled even when
    /// Pomodoro is hidden from the menu bar because they also govern the
    /// Popover card and Main Window toolbar pill.
    struct PomodoroMenuBarControlsState: Equatable {
        let showInMenuBarEnabled: Bool
        let countdownFormatEnabled: Bool
        let menuBarIconEnabled: Bool
        let whenWorkFinishesEnabled: Bool

        init(showsMenuBarIcon: Bool, mode: PomodoroMenuBarMode) {
            showInMenuBarEnabled = showsMenuBarIcon
            countdownFormatEnabled = true
            menuBarIconEnabled = showsMenuBarIcon && mode.showsPomodoro
            whenWorkFinishesEnabled = true
        }
    }

    private var pomodoroMenuBarPanel: some View {
        let iconOn = model.showsMenuBarIcon
        let controls = PomodoroMenuBarControlsState(showsMenuBarIcon: iconOn,
                                                    mode: model.pomodoroMenuBarMode)
        let menuBarOffHelp = "Turn on Show the icon in the menu bar in General."
        let menuBarIconHelp = !iconOn
            ? menuBarOffHelp
            : (!controls.menuBarIconEnabled ? "Choose a Pomodoro menu bar layout above to customise this." : "")
        return SurfacePanel(title: "Pomodoro in the menu bar", layout: layout) {
            if !iconOn {
                crossPageNotice(
                    "Show the icon in the menu bar is off in General, so the menu bar timer is hidden.",
                    linkTitle: "Open General",
                    destination: .general)
            }
            Group {
                preferenceRow("Show in menu bar",
                              detail: "Choose whether Pomodoro replaces the session timer, sits beside it, or stays quiet.") {
                    RowMenu("Show in menu bar", selection: $model.pomodoroMenuBarMode,
                            options: PomodoroMenuBarMode.allCases) { $0.title }
                }
                .disabled(!controls.showInMenuBarEnabled)
            }
            .help(controls.showInMenuBarEnabled ? "" : menuBarOffHelp)
            rowDivider
            Group {
                preferenceRow("Countdown format") {
                    Picker("Countdown format", selection: $model.pomodoroMenuBarFormat) {
                        ForEach(PomodoroMenuBarFormat.allCases, id: \.self) { format in
                            Text(format.title).tag(format)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .accessibilityLabel("Countdown format")
                }
                .disabled(!controls.countdownFormatEnabled)
            }
            .help(controls.countdownFormatEnabled ? "" : menuBarOffHelp)
            rowDivider
            Group {
                preferenceRow("Menu bar icon") {
                    Picker("Menu bar icon", selection: $model.pomodoroMenuBarIcon) {
                        ForEach(PomodoroMenuBarIcon.allCases, id: \.self) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .accessibilityLabel("Menu bar icon")
                }
                .disabled(!controls.menuBarIconEnabled)
            }
            .help(menuBarIconHelp)
            rowDivider
            Group {
                preferenceRow("When work finishes",
                              detail: "How the countdown reads while waiting for you to start a break.") {
                    RowMenu("When work finishes", selection: $model.pomodoroOvertimeDisplay,
                            options: PomodoroOvertimeDisplay.allCases) { $0.title }
                }
                .disabled(!controls.whenWorkFinishesEnabled)
            }
            .help(controls.whenWorkFinishesEnabled ? "" : menuBarOffHelp)
        }
    }

    // MARK: - Sessions & pauses

    private var pomodoroSessionPanel: some View {
        let followsSession = model.pomodoroPauseBehavior == .pauseWithSession
        return SurfacePanel(title: "Pomodoro sessions and pauses", layout: layout) {
            preferenceRow("Starting while idle") {
                RowMenu("Starting while idle", selection: $model.pomodoroIdleStartBehavior,
                        options: PomodoroIdleStartBehavior.allCases) { $0.title }
            }
            rowDivider
            preferenceRow("When focus session stops",
                          detail: "Switching to another activity keeps Pomodoro running.") {
                RowMenu("When focus session stops", selection: $model.pomodoroOnSessionStop,
                        options: PomodoroOnSessionStop.allCases) { $0.title }
            }
            rowDivider
            preferenceRow("When session pauses",
                          detail: "Covers manual Pause, Step Away, Idle/Lock, Watching and break apps.") {
                RowMenu("When session pauses", selection: $model.pomodoroPauseBehavior,
                        options: PomodoroPauseBehavior.allCases) { $0.title }
            }
            rowDivider
            Group {
                preferenceRow("After returning from away") {
                    RowMenu("After returning from away", selection: $model.pomodoroAwayBehavior,
                            options: PomodoroAwayBehavior.allCases) { $0.title }
                }
                .padding(.leading, Tokens.Space.l)
                .disabled(!followsSession)
            }
            .help(followsSession ? "" : "Only applies when Pomodoro pauses with your session.")
            if model.offersHandOff {
                rowDivider
                Group {
                    preferenceRow("During Agent Hand-Off") {
                        RowMenu("During Agent Hand-Off", selection: $model.pomodoroHandOffBehavior,
                                options: PomodoroHandOffBehavior.allCases) { $0.title }
                    }
                    .padding(.leading, Tokens.Space.l)
                    .disabled(!followsSession)
                }
                .help(followsSession ? "" : "Only applies when Pomodoro pauses with your session.")
            }
        }
    }

    // MARK: - Breaks & alerts

    private var pomodoroBreaksPanel: some View {
        SurfacePanel(title: "Pomodoro breaks and alerts", layout: layout) {
            toggleRow("Auto-start breaks",
                      detail: "Start the Pomodoro break automatically when the work block reaches zero.",
                      isOn: $model.pomodoroAutoStartBreak)
            rowDivider
            toggleRow("Auto-start next round after break",
                      detail: "Begin the next focus round automatically once a Pomodoro break finishes.",
                      isOn: $model.pomodoroAutoStartNextRound)
            rowDivider
            preferenceRow("Play a sound when a round ends") {
                HStack(spacing: Tokens.Space.m) {
                    Button {
                        NSSound(named: FocusConstants.pomodoroWorkEndSoundName)?.play()
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    .buttonStyle(.zoomedBordered)
                    .accessibilityLabel("Play the Pomodoro round-end sound")
                    Toggle("Play a sound when a round ends", isOn: $model.pomodoroWorkEndSound)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Tokens.Colour.focus)
                        .controlSize(Tokens.Zoom.controlSize(.mini))
                }
            }
            rowDivider
            preferenceRow("Break reminders during Pomodoro",
                          detail: "Eyes and the long-stretch guard stay on when only the main rhythm is muted.") {
                RowMenu("Break reminders during Pomodoro", selection: $model.pomodoroBreakReminderPolicy,
                        options: PomodoroBreakReminderPolicy.allCases) { $0.title }
            }
        }
    }
}
