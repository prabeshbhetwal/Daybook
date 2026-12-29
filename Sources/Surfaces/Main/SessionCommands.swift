import Combine
import SwiftUI

/// The Session menu's shortcuts, backed by `AppShortcutCatalog` so tooltips
/// and menus always follow the reader's chosen bindings.
enum SessionShortcut {
    case start
    case pauseOrResume
    case stepAway
    case takeBreak
    case laterBreak
    case skipBreak
    case pomodoro
    case pausePomodoro
    case stop

    var action: AppShortcutAction {
        switch self {
        case .start: return .startFocus
        case .pauseOrResume: return .pauseOrResume
        case .stepAway: return .stepAway
        case .takeBreak: return .takeBreak
        case .laterBreak: return .laterBreak
        case .skipBreak: return .skipBreak
        case .pomodoro: return .togglePomodoro
        case .pausePomodoro: return .pausePomodoro
        case .stop: return .stopSession
        }
    }

    var shortcut: KeyboardShortcut {
        AppShortcutCatalog.shared.swiftUIShortcut(for: action)
            ?? action.defaultShortcut.swiftUIShortcut
            ?? KeyboardShortcut("n", modifiers: [.command, .option])
    }

    /// As the menu draws it, for tooltips (empty when cleared by the user).
    var glyphs: String {
        AppShortcutCatalog.shared.shortcut(for: action)?.glyphs ?? ""
    }

    /// Formatted suffix for tooltips (`" (⌥⌘N)"`), or `""` when cleared.
    var tooltipSuffix: String {
        let g = glyphs
        return g.isEmpty ? "" : " (\(g))"
    }
}

/// What the Session menu needs, republished only when it changes. The store
/// publishes every second while a session runs; observed directly, it would
/// rebuild the menu bar's items every second for nothing.
final class SessionCommandState: ObservableObject {
    struct Snapshot: Equatable {
        let mode: FocusSurfaceMode
        let isAway: Bool
        let isHandedOff: Bool
        let canPark: Bool
        /// The hero's own question: is a Take a break control shown?
        let offersTakeBreak: Bool
        /// The reminder waiting for an answer, for its Later and Skip.
        let pendingBreak: BreakPrompt?
        let isPomodoroActive: Bool
        let isPomodoroPaused: Bool
        let canStartPomodoro: Bool
        let canPausePomodoro: Bool
        let canFinishDayEarly: Bool
        let waitingAgentAction: NamedWaitingAgentAction?

        init(_ store: SessionStore) {
            let composition = store.focusSurfaceComposition
            mode = composition.mode
            isAway = store.isAway
            isHandedOff = store.isHandedOff
            canPark = store.canPark
            offersTakeBreak = composition.offersTakeBreak
            pendingBreak = store.pendingBreakPrompt
            isPomodoroActive = store.isPomodoroActive
            isPomodoroPaused = store.activePomodoro?.isPaused == true
            canStartPomodoro = store.canStartPomodoro
            canPausePomodoro = store.canTogglePausePomodoro
            canFinishDayEarly = store.canFinishEarlyToday
            #if MAS_BUILD
            waitingAgentAction = nil
            #else
            waitingAgentAction = store.primaryNamedWaitingAgentAction
            #endif
        }

        /// The item is enabled exactly where the hero shows its button, and
        /// while a break runs, where it ends it.
        var takeBreakEnabled: Bool { mode == .onBreak || offersTakeBreak }
    }

    @Published private(set) var snapshot: Snapshot
    private var subscription: AnyCancellable?
    private var updateScheduled = false

    init(store: SessionStore) {
        snapshot = Snapshot(store)
        // `objectWillChange` fires before the new value lands; one hop on the
        // main queue reads it after, and coalesces a burst of writes into one.
        subscription = store.objectWillChange.sink { [weak self, weak store] _ in
            guard let self, !self.updateScheduled else { return }
            self.updateScheduled = true
            DispatchQueue.main.async { [weak self, weak store] in
                guard let self else { return }
                self.updateScheduled = false
                guard let store else { return }
                let next = Snapshot(store)
                if next != self.snapshot { self.snapshot = next }
            }
        }
    }
}

/// Session control from the keyboard. Without Full Keyboard Access the
/// hero's buttons cannot be reached with Tab, so these are the way a
/// keyboard-only reader starts, pauses and ends a session. The app is an
/// LSUIElement and never shows a menu bar, so the menu itself is not seen:
/// it exists for its key equivalents, which the buttons' tooltips name. Each item runs the
/// same store action as its button and is disabled exactly when that button
/// is not shown.
struct SessionCommands: Commands {
    let store: SessionStore
    @ObservedObject var state: SessionCommandState
    var onOpenWaitingAgent: (NamedWaitingAgentAction) -> Void = { _ in }
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared

    private var mode: FocusSurfaceMode { state.snapshot.mode }
    private var isLive: Bool { mode == .running || mode == .paused || mode == .watching }
    private var isOnBreak: Bool { mode == .onBreak }

    var body: some Commands {
        CommandMenu("Session") {
            Button("Start Focus") { store.performFocusPrimaryAction() }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .startFocus))
                .disabled(mode != .idle)
            Button(pauseOrResumeTitle) { store.performFocusPrimaryAction() }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .pauseOrResume))
                .disabled(!isLive)
            Button("Step Away") { store.markAway() }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .stepAway))
                .disabled(mode != .running || state.snapshot.isHandedOff)
            Button("Park") { store.parkRunningWork(on: .focus) }
                .disabled(!state.snapshot.canPark)
            // One item, like Pause and Resume: it ends the break it started.
            Button(isOnBreak ? "End Break" : "Take a Break") {
                if store.isOnBreak { store.endBreak() } else { store.startBreak() }
            }
            .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .takeBreak))
            .disabled(!state.snapshot.takeBreakEnabled)
            // The reminder's other two buttons, which only a click can reach.
            Button("Remind Me Later") {
                if let prompt = store.pendingBreakPrompt { store.laterBreak(prompt) }
            }
            .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .laterBreak))
            .disabled(!BreakHUDCopy.offers(.later, for: state.snapshot.pendingBreak))
            Button("Skip Break") {
                if let prompt = store.pendingBreakPrompt { store.skipBreak(prompt) }
            }
            .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .skipBreak))
            .disabled(!BreakHUDCopy.offers(.skip, for: state.snapshot.pendingBreak))
            Divider()
            Button(state.snapshot.isPomodoroActive ? "End Pomodoro" : "Start Pomodoro") {
                if store.isPomodoroActive { store.stopPomodoro() } else { store.startPomodoro() }
            }
            .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .togglePomodoro))
            .disabled(!state.snapshot.isPomodoroActive && !state.snapshot.canStartPomodoro)
            Button(state.snapshot.isPomodoroPaused ? "Resume Pomodoro" : "Pause Pomodoro") {
                store.togglePausePomodoro()
            }
            .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .pausePomodoro))
            .disabled(!state.snapshot.canPausePomodoro)
            Divider()
            // A break stops with the session it paused, or alone.
            Button("Stop") { store.stop() }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .stopSession))
                .disabled(!isLive && !isOnBreak)
            Divider()
            Button("Finish Day") { store.finishDayEarly() }
                .disabled(!state.snapshot.canFinishDayEarly)
            #if !MAS_BUILD
            if let action = state.snapshot.waitingAgentAction, let openTitle = action.buttonTitle {
                Divider()
                Button(openTitle) { onOpenWaitingAgent(action) }
            }
            #endif
        }
    }

    /// The hero's filled button in the same state says the same word.
    private var pauseOrResumeTitle: String {
        switch mode {
        case .paused, .watching: return state.snapshot.isAway ? "I'm Back" : "Resume"
        default: return "Pause"
        }
    }
}
