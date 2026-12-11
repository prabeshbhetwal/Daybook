import Combine
import SwiftUI

/// The Session menu's shortcuts, named once so the buttons' tooltips cannot
/// drift from the menu. Option-Command keeps clear of the ⌘-digit and ⌘F
/// routes in Navigate and of the standard ⌘P, ⌘S and ⌘A.
enum SessionShortcut {
    case start
    case pauseOrResume
    case stepAway
    case takeBreak
    case pomodoro
    case pausePomodoro
    case stop

    var shortcut: KeyboardShortcut {
        switch self {
        case .pausePomodoro:
            return KeyboardShortcut(key, modifiers: [.command, .option, .shift])
        default:
            return KeyboardShortcut(key, modifiers: [.command, .option])
        }
    }

    /// As the menu draws it, for tooltips.
    var glyphs: String {
        switch self {
        case .pausePomodoro:
            return "⇧⌥⌘" + String(key.character).uppercased()
        default:
            return "⌥⌘" + String(key.character).uppercased()
        }
    }

    private var key: KeyEquivalent {
        switch self {
        case .start: return "n"
        case .pauseOrResume: return "p"
        case .stepAway: return "a"
        case .takeBreak: return "b"
        case .pomodoro: return "t"
        case .pausePomodoro: return "t"
        case .stop: return "s"
        }
    }
}

/// What the Session menu needs, republished only when it changes. The store
/// publishes every second while a session runs; observed directly, it would
/// rebuild the menu bar's items every second for nothing.
final class SessionCommandState: ObservableObject {
    struct Snapshot: Equatable {
        let mode: FocusSurfaceMode
        let isAway: Bool
        /// The hero's own question: is a Take a break control shown?
        let offersTakeBreak: Bool
        let isPomodoroActive: Bool
        let isPomodoroPaused: Bool
        let canStartPomodoro: Bool
        let canPausePomodoro: Bool

        init(_ store: SessionStore) {
            let composition = store.focusSurfaceComposition
            mode = composition.mode
            isAway = store.isAway
            offersTakeBreak = composition.offersTakeBreak
            isPomodoroActive = store.isPomodoroActive
            isPomodoroPaused = store.activePomodoro?.isPaused == true
            canStartPomodoro = store.canStartPomodoro
            canPausePomodoro = store.canTogglePausePomodoro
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

    private var mode: FocusSurfaceMode { state.snapshot.mode }
    private var isLive: Bool { mode == .running || mode == .paused || mode == .watching }
    private var isOnBreak: Bool { mode == .onBreak }

    var body: some Commands {
        CommandMenu("Session") {
            Button("Start Focus") { store.performFocusPrimaryAction() }
                .keyboardShortcut(SessionShortcut.start.shortcut)
                .disabled(mode != .idle)
            Button(pauseOrResumeTitle) { store.performFocusPrimaryAction() }
                .keyboardShortcut(SessionShortcut.pauseOrResume.shortcut)
                .disabled(!isLive)
            Button("Step Away") { store.markAway() }
                .keyboardShortcut(SessionShortcut.stepAway.shortcut)
                .disabled(mode != .running)
            // One item, like Pause and Resume: it ends the break it started.
            Button(isOnBreak ? "End Break" : "Take a Break") {
                if store.isOnBreak { store.endBreak() } else { store.startBreak() }
            }
            .keyboardShortcut(SessionShortcut.takeBreak.shortcut)
            .disabled(!state.snapshot.takeBreakEnabled)
            Divider()
            Button(state.snapshot.isPomodoroActive ? "End Pomodoro" : "Start Pomodoro") {
                if store.isPomodoroActive { store.stopPomodoro() } else { store.startPomodoro() }
            }
            .keyboardShortcut(SessionShortcut.pomodoro.shortcut)
            .disabled(!state.snapshot.isPomodoroActive && !state.snapshot.canStartPomodoro)
            Button(state.snapshot.isPomodoroPaused ? "Resume Pomodoro" : "Pause Pomodoro") {
                store.togglePausePomodoro()
            }
            .keyboardShortcut(SessionShortcut.pausePomodoro.shortcut)
            .disabled(!state.snapshot.canPausePomodoro)
            Divider()
            // A break stops with the session it paused, or alone.
            Button("Stop") { store.stop() }
                .keyboardShortcut(SessionShortcut.stop.shortcut)
                .disabled(!isLive && !isOnBreak)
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
