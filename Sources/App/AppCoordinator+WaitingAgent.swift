import AppKit
import Combine
import Foundation

/// Wires the optional global "Open the agent that needs you" shortcut and the
/// named Session menu item without changing the user's session or bypassing
/// custom-tool link confirmation.
extension AppCoordinator {
    #if !MAS_BUILD
    func wireWaitingAgentShortcut() {
        waitingAgentHotKey.register(engine.store.openWaitingAgentShortcut) { [weak self] in
            self?.openWaitingAgentFromShortcut()
        }
        settings.applyOpenWaitingAgentShortcut = { [weak self] chord in
            self?.waitingAgentHotKey.apply(chord) ?? false
        }
        waitingAgentHotKey.$status
            .receive(on: DispatchQueue.main)
            .assign(to: &settings.$openWaitingAgentShortcutStatus)
    }
    #endif

    /// Triggered ONLY by the global shortcut: picks the longest-waiting agent at
    /// press time. Never changes the user's session and never opens a custom-tool
    /// link without explicit confirmation.
    func openWaitingAgentFromShortcut() {
        #if !MAS_BUILD
        let outcome = store.openLongestWaitingAgent()
        handleWaitingAgentOpenOutcome(outcome, showUnavailableNotice: true)
        #endif
    }

    /// Triggered by the Session menu item: acts ONLY on the exact session and
    /// target the menu item named. If that wait is gone or changed, does nothing.
    func openNamedWaitingAgentFromMenu(_ action: NamedWaitingAgentAction) {
        #if !MAS_BUILD
        let outcome = store.openNamedWaitingAgent(action)
        handleWaitingAgentOpenOutcome(outcome, showUnavailableNotice: false)
        #else
        _ = action
        #endif
    }

    #if !MAS_BUILD
    private func handleWaitingAgentOpenOutcome(_ outcome: WaitingAgentOpenOutcome,
                                               showUnavailableNotice: Bool) {
        switch outcome {
        case .opened, .waitAlreadyResolved:
            break
        case .needsLinkConfirmation(let link):
            Task { @MainActor [weak self] in
                self?.confirmAndOpenCustomAgentLink(link)
            }
        case .nothingWaiting:
            if showUnavailableNotice,
               let notice = WaitingAgentShortcutNotice.message(for: .nothingWaiting) {
                Task { @MainActor [weak self] in
                    self?.showBriefNotice(title: notice.title,
                                          detail: notice.detail,
                                          symbolName: notice.symbolName,
                                          duration: 2.5)
                }
            }
        case .unavailable(let item):
            if showUnavailableNotice,
               let notice = WaitingAgentShortcutNotice.message(for: .unavailable(item: item)) {
                Task { @MainActor [weak self] in
                    self?.showBriefNotice(title: notice.title,
                                          detail: notice.detail,
                                          symbolName: notice.symbolName,
                                          duration: 3.0)
                }
            }
        }
    }

    @MainActor
    private func confirmAndOpenCustomAgentLink(_ link: WaitingAgentTarget.VerifiedCustomLink) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Open \(link.destination)?"
        alert.informativeText = "This custom adapter link opens \(link.destination).\n\(link.url.absoluteString)"
        alert.addButton(withTitle: "Open \(link.destination)")
        alert.addButton(withTitle: "Cancel")
        alert.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            _ = store.confirmOpenWaitingAgentLink(link)
        }
    }
    #endif
}
