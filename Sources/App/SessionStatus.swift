import Foundation

/// What the session under way is doing, in the one set of words the timeline
/// and the toolbar share: read side by side, two phrases for one state looked
/// like two states.
enum SessionStatus: String, CaseIterable {
    case waiting = "Waiting for your answer"
    case handedOff = "Handed off"
    case onBreak = "On a break"
    case away = "Away"
    case watching = "Watching"
    case paused = "Paused"
    case running = "Running now"

    var words: String { rawValue }
}

extension SessionStore {
    /// The first that holds. A break and a time away are pauses to the engine,
    /// and a hand-off keeps running, so each is asked before the plain word.
    var sessionStatus: SessionStatus {
        if hasUnresolvedAwayDecision { return .waiting }
        if isHandedOff { return .handedOff }
        if isOnBreak { return .onBreak }
        if isAway { return .away }
        if case .paused(reason: .watching) = state { return .watching }
        return isPaused ? .paused : .running
    }

    /// Whether the session under way has been given no name.
    var activeSessionIsUnnamed: Bool { engine.sessionName.allSatisfy(\.isWhitespace) }

    /// What stands under the title: the category, or, where the category is
    /// already the title, that no name has been given.
    var activeSessionDetail: String {
        activeSessionIsUnnamed ? "No name yet" : activeWorkType.displayName
    }
}
