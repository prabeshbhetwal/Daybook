import Foundation

/// SettingsModel support for the optional "Open the agent that needs you" global
/// shortcut (unset by default), sharing Daybook's global shortcut validation and
/// conflict checks with "Start or end a session from any app".
extension SettingsModel {
    /// The three chords Daybook can hold in every app.
    enum GlobalAction: CaseIterable {
        case session, park, openWaitingAgent

        var title: String {
            switch self {
            case .session: return "Start or end a session from any app"
            case .park: return "Park running work from any app"
            case .openWaitingAgent: return "Open the agent that needs you"
            }
        }
    }

    var openWaitingAgentShortcut: GlobalShortcut? { store.openWaitingAgentShortcut }

    /// Why a chord cannot serve `action`: it could not be global, or another of
    /// Daybook's own actions already has it. The App Store build has no
    /// waiting-agent shortcut, so a chord left in its preferences blocks nothing.
    func refusal(of shortcut: GlobalShortcut, for action: GlobalAction) -> String? {
        #if MAS_BUILD
        let waitingAgent: GlobalShortcut? = nil
        #else
        let waitingAgent = store.openWaitingAgentShortcut
        #endif
        let taken: [(action: GlobalAction, chord: GlobalShortcut?)] = [
            (.session, store.globalShortcut),
            (.park, store.parkGlobalShortcut),
            (.openWaitingAgent, waitingAgent)
        ]
        if let reason = GlobalShortcut.refusal(modifiers: shortcut.modifiers) { return reason }
        for other in taken where other.action != action {
            if let reason = GlobalShortcut.refusal(for: shortcut,
                                                   conflictingWith: other.chord,
                                                   otherActionName: other.action.title) {
                return reason
            }
        }
        return nil
    }

    /// Records a chord for "Open the agent that needs you", or nil to turn it off.
    /// Refuses bare/Command-only chords, conflicts with the other global shortcuts,
    /// and chords macOS reports as held by another app, keeping the prior chord intact.
    func setOpenWaitingAgentShortcut(_ shortcut: GlobalShortcut?) {
        if let shortcut, let reason = refusal(of: shortcut, for: .openWaitingAgent) {
            openWaitingAgentShortcutMessage = reason
            return
        }
        if let shortcut, let apply = applyOpenWaitingAgentShortcut, !apply(shortcut) {
            let kept = store.openWaitingAgentShortcut.map { "\($0.glyphs) is kept." } ?? "The shortcut stays off."
            openWaitingAgentShortcutMessage = "\(shortcut.glyphs) is taken by another app. \(kept)"
            return
        }
        if shortcut == nil { _ = applyOpenWaitingAgentShortcut?(nil) }
        openWaitingAgentShortcutMessage = nil
        write { store.openWaitingAgentShortcut = shortcut }
    }
}
