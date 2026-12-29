import Foundation

/// SettingsModel support for the optional "Open the agent that needs you" global
/// shortcut (unset by default), sharing Daybook's global shortcut validation and
/// conflict checks with "Start or end a session from any app".
extension SettingsModel {
    static let sessionShortcutTitle = "Start or end a session from any app"
    static let openWaitingAgentShortcutTitle = "Open the agent that needs you"

    var openWaitingAgentShortcut: GlobalShortcut? { store.openWaitingAgentShortcut }

    /// Records a chord for "Open the agent that needs you", or nil to turn it off.
    /// Refuses bare/Command-only chords, conflicts with the session global shortcut,
    /// and chords macOS reports as held by another app, keeping the prior chord intact.
    func setOpenWaitingAgentShortcut(_ shortcut: GlobalShortcut?) {
        if let shortcut,
           let reason = GlobalShortcut.refusal(for: shortcut,
                                               conflictingWith: store.globalShortcut,
                                               otherActionName: Self.sessionShortcutTitle) {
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
