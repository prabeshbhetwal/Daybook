import SwiftUI

/// Settings → App → Keyboard: global shortcut and customisable in-app keyboard
/// commands grouped cleanly by area.
extension SettingsGroups {
    var keyboard: some View {
        VStack(alignment: .leading, spacing: layout.panelSpacing) {
            SurfacePanel(title: "Global shortcut", layout: layout) {
                globalShortcutRow
                rowDivider
                parkGlobalShortcutRow
                #if !MAS_BUILD
                rowDivider
                openWaitingAgentShortcutRow
                #endif
            }
            SurfacePanel(title: "Window shortcuts", layout: layout) {
                WindowShortcutsSection(model: model)
            }
        }
    }

    /// The chord, a keycap recorder, and the way back to the standard chord or
    /// to none. The line under it says whether it is held.
    private var globalShortcutRow: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(alignment: .center, spacing: Tokens.Space.m) {
                Text("Start or end a session from any app")
                    .font(Tokens.Typography.settingsRow)
                Spacer(minLength: Tokens.Space.m)
                HStack(spacing: Tokens.Space.xs) {
                    ShortcutRecorder(shortcut: model.globalShortcut,
                                     onRecord: { model.setGlobalShortcut($0) },
                                     onClear: { model.setGlobalShortcut(nil) })
                    if model.globalShortcut != .standard {
                        Button("Reset") { model.setGlobalShortcut(.standard) }
                            .buttonStyle(.zoomedBordered)
                            .accessibilityLabel("Reset the shortcut to Control-Option-Space")
                    }
                    if model.globalShortcut != nil {
                        Button("Turn Off") { model.setGlobalShortcut(nil) }
                            .buttonStyle(.zoomedBordered)
                            .accessibilityLabel("Turn Off")
                            .accessibilityHint("Turns the global shortcut off")
                    }
                }
            }
            explanation(Self.globalShortcutDetail(model.globalShortcutStatus, shortcut: model.globalShortcut))
            if let message = model.globalShortcutMessage {
                Text(message)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: layout.rowHeight)
        .announcesChanges(to: model.globalShortcutMessage)
    }

    static func globalShortcutDetail(_ status: HotKeyMonitor.Status,
                                     shortcut: GlobalShortcut? = .standard) -> String {
        let chord = shortcut?.spoken ?? "The shortcut"
        switch status {
        case .registered:
            return "\(chord) works in any app and opens a waiting away card."
        case .yieldedToVoiceOver:
            return "Off while VoiceOver is on. Record a chord without Control-Option to use it now."
        case .unavailable:
            return "Another app is using \(chord). Record a different one."
        case .off:
            return "Off. Record a shortcut to turn it on."
        }
    }

    private var parkGlobalShortcutRow: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(alignment: .center, spacing: Tokens.Space.m) {
                Text("Park running work from any app")
                    .font(Tokens.Typography.settingsRow)
                Spacer(minLength: Tokens.Space.m)
                HStack(spacing: Tokens.Space.xs) {
                    ShortcutRecorder(shortcut: model.parkGlobalShortcut,
                                     onRecord: { model.setParkGlobalShortcut($0) },
                                     onClear: { model.setParkGlobalShortcut(nil) })
                    if model.parkGlobalShortcut != nil {
                        Button("Turn Off") { model.setParkGlobalShortcut(nil) }
                            .buttonStyle(.zoomedBordered)
                            .accessibilityLabel("Turn Off park shortcut")
                            .accessibilityHint("Turns the park global shortcut off")
                    }
                }
            }
            explanation(Self.parkGlobalShortcutDetail(model.parkGlobalShortcutStatus,
                                                      shortcut: model.parkGlobalShortcut))
            if let message = model.parkGlobalShortcutMessage {
                Text(message)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: layout.rowHeight)
        .announcesChanges(to: model.parkGlobalShortcutMessage)
    }

    static func parkGlobalShortcutDetail(_ status: HotKeyMonitor.Status,
                                         shortcut: GlobalShortcut?) -> String {
        let chord = shortcut?.spoken ?? "The shortcut"
        switch status {
        case .registered:
            return "\(chord) opens the park field from any app while a session runs."
        case .yieldedToVoiceOver:
            return "Off while VoiceOver is on. Record a chord without Control-Option to use it now."
        case .unavailable:
            return "Another app is using \(chord). Record a different one."
        case .off:
            return "Off by default. Record a shortcut to park running work from any app."
        }
    }
    #if !MAS_BUILD
    private var openWaitingAgentShortcutRow: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(alignment: .center, spacing: Tokens.Space.m) {
                Text("Open the agent that needs you")
                    .font(Tokens.Typography.settingsRow)
                Spacer(minLength: Tokens.Space.m)
                HStack(spacing: Tokens.Space.xs) {
                    ShortcutRecorder(shortcut: model.openWaitingAgentShortcut,
                                     onRecord: { model.setOpenWaitingAgentShortcut($0) },
                                     onClear: { model.setOpenWaitingAgentShortcut(nil) })
                    if model.openWaitingAgentShortcut != nil {
                        Button("Turn Off") { model.setOpenWaitingAgentShortcut(nil) }
                            .buttonStyle(.zoomedBordered)
                            .accessibilityLabel("Turn Off")
                            .accessibilityHint("Turns off the shortcut to open the agent that needs you")
                    }
                }
            }
            explanation(Self.openWaitingAgentShortcutDetail(model.openWaitingAgentShortcutStatus,
                                                            shortcut: model.openWaitingAgentShortcut))
            if let message = model.openWaitingAgentShortcutMessage {
                Text(message)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: layout.rowHeight)
        .announcesChanges(to: model.openWaitingAgentShortcutMessage)
    }

    static func openWaitingAgentShortcutDetail(_ status: HotKeyMonitor.Status,
                                               shortcut: GlobalShortcut? = nil) -> String {
        let chord = shortcut?.spoken ?? "The shortcut"
        switch status {
        case .registered:
            return "\(chord) brings the longest-waiting coding agent forward from any app."
        case .yieldedToVoiceOver:
            return "Off while VoiceOver is on. Record a chord without Control-Option to use it now."
        case .unavailable:
            return "Another app is using \(chord). Record a different one."
        case .off:
            return "Off by default. Record a shortcut to jump to a waiting coding agent from any app."
        }
    }
    #endif

    /// Pause and Away sit side by side on the bar and read as one thing
    /// until pressed; the keyboard list is where the difference is written down.
    static let pauseOrAwayNote = "Pause: you're at the Mac, apps still recorded. "
        + "Away: you've left, nothing recorded."

    /// The key column's width in points at 100%. It holds the widest default
    /// chord, ⌥⇧⌘T and ⌥⌘←, at any zoom, because the label font and the column
    /// scale together; a check measures the chords against it.
    static let keyColumnWidth = 64

    /// Every window shortcut in its default binding, derived directly from
    /// `AppShortcutAction` so this list cannot drift from the command menus.
    static let windowKeys: [KeyEntry] = AppShortcutAction.allCases.map { action in
        KeyEntry(keys: action.defaultShortcut.glyphs,
                 spoken: action.defaultShortcut.spoken,
                 action: action.title)
    }

    struct KeyEntry: Hashable {
        let keys: String
        /// How VoiceOver should say the keys; it reads the glyphs poorly.
        let spoken: String
        let action: String
    }
}

/// Interactive, grouped window-shortcut editor inside Settings › Keyboard.
/// Holds ephemeral recording focus and inline validation feedback per action.
private struct WindowShortcutsSection: View {
    @ObservedObject var model: SettingsModel
    @State private var recordingAction: AppShortcutAction?
    @State private var errorAction: AppShortcutAction?
    @State private var errorMessage: String?
    @State private var confirmingResetAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
                Text("Click any shortcut to change it. Press Escape to cancel, or Delete to clear.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Tokens.Space.s)
                if model.hasCustomAppShortcuts {
                    Button("Reset All…") {
                        confirmingResetAll = true
                    }
                    .buttonStyle(.zoomedBordered)
                    .accessibilityLabel("Reset all window shortcuts to defaults")
                }
            }

            ForEach(Array(AppShortcutGroup.allCases.enumerated()), id: \.element.id) { index, group in
                if index > 0 { Divider() }
                groupBlock(group)
            }
        }
        .confirmationDialog("Reset all window shortcuts?",
                            isPresented: $confirmingResetAll,
                            titleVisibility: .visible) {
            Button("Reset All", role: .destructive) {
                recordingAction = nil
                errorAction = nil
                errorMessage = nil
                model.resetAllAppShortcuts()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Returns every customised window shortcut back to Daybook's defaults.")
        }
        .announcesChanges(to: errorMessage)
    }

    private func groupBlock(_ group: AppShortcutGroup) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(group.title)
                .font(Tokens.Typography.groupLabel)
                .foregroundStyle(StoryStyle.supportingInk)
                .padding(.top, Tokens.Space.xs)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 0) {
                let actions = group.actions
                ForEach(Array(actions.enumerated()), id: \.element.id) { idx, action in
                    if idx > 0 {
                        Divider().opacity(0.6)
                    }
                    actionRow(action)
                }
            }

            if group == .session {
                Text(SettingsGroups.pauseOrAwayNote)
                    .font(Tokens.Typography.meta)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Tokens.Space.xs)
            }
        }
    }

    private func actionRow(_ action: AppShortcutAction) -> some View {
        let current = model.appShortcut(for: action)
        let customized = model.isAppShortcutCustomized(action)
        let isRecording = recordingAction == action
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(alignment: .center, spacing: Tokens.Space.m) {
                Text(action.title)
                    .font(Tokens.Typography.settingsRow)
                Spacer(minLength: Tokens.Space.m)
                HStack(spacing: Tokens.Space.xs) {
                    if customized {
                        Button {
                            recordingAction = nil
                            if errorAction == action {
                                errorAction = nil
                                errorMessage = nil
                            }
                            model.resetAppShortcut(for: action)
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(Tokens.Typography.caption)
                                .foregroundStyle(StoryStyle.supportingInk)
                                .frame(width: AccessibilityMetrics.minimumTargetSize,
                                       height: AccessibilityMetrics.minimumTargetSize)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
                        .help("Reset to \(action.defaultShortcut.glyphs)")
                        .accessibilityLabel("Reset \(action.title) to \(action.defaultShortcut.spoken)")
                    }

                    AppShortcutRecorder(
                        actionTitle: action.title,
                        shortcut: current,
                        isRecording: isRecording,
                        onToggleRecording: { active in
                            if active {
                                recordingAction = action
                            } else if recordingAction == action {
                                recordingAction = nil
                            }
                            if active && errorAction == action {
                                errorAction = nil
                                errorMessage = nil
                            }
                        },
                        onRecord: { recorded in
                            if let problem = model.setAppShortcut(recorded, for: action) {
                                errorAction = action
                                errorMessage = problem
                            } else {
                                errorAction = nil
                                errorMessage = nil
                            }
                        },
                        onUnsupportedKey: { problem in
                            errorAction = action
                            errorMessage = problem
                        }
                    )
                }
            }
            .frame(minHeight: 36.zoomed)

            if errorAction == action, let errorMessage {
                Text(errorMessage)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, Tokens.Space.xs)
            }
        }
    }
}
