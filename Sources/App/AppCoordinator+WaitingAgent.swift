import AppKit
import Combine
import Foundation

/// Wires the optional global "Open the agent that needs you" shortcut and menu
/// bar open action without changing the user's session or bypassing custom-tool
/// link confirmation.
extension AppCoordinator {
    #if !MAS_BUILD
    func wireWaitingAgentShortcut() {
        waitingAgentHotKey.register(engine.store.openWaitingAgentShortcut) { [weak self] in
            self?.openWaitingAgentFromAction()
        }
        settings.applyOpenWaitingAgentShortcut = { [weak self] chord in
            self?.waitingAgentHotKey.apply(chord) ?? false
        }
        waitingAgentHotKey.$status
            .receive(on: DispatchQueue.main)
            .assign(to: &settings.$openWaitingAgentShortcutStatus)
    }
    #endif

    /// Triggered by the global shortcut or the Session menu bar item.
    /// Never changes the user's session and never opens a custom-tool link
    /// without explicit confirmation.
    func openWaitingAgentFromAction() {
        #if !MAS_BUILD
        let outcome = store.openLongestWaitingAgent()
        switch outcome {
        case .opened:
            break
        case .needsLinkConfirmation(let link):
            Task { @MainActor [weak self] in
                self?.confirmAndOpenCustomAgentLink(link)
            }
        case .nothingWaiting:
            if let notice = WaitingAgentShortcutNotice.message(for: .nothingWaiting) {
                Task { @MainActor [weak self] in
                    self?.showBriefNotice(title: notice.title,
                                          detail: notice.detail,
                                          symbolName: notice.symbolName,
                                          duration: 2.5)
                }
            }
        case .unavailable(let item):
            if let notice = WaitingAgentShortcutNotice.message(for: .unavailable(item: item)) {
                Task { @MainActor [weak self] in
                    self?.showBriefNotice(title: notice.title,
                                          detail: notice.detail,
                                          symbolName: notice.symbolName,
                                          duration: 3.0)
                }
            }
        case .waitAlreadyResolved:
            break
        }
        #endif
    }

    #if !MAS_BUILD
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
