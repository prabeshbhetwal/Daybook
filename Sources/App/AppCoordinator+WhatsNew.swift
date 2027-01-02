import Foundation

/// What's New after an update. The notes are CHANGELOG.md, which the build
/// puts in the app and every release must have an entry in, so each update
/// brings its own.
extension AppCoordinator {
    static let bundledReleaseNotes: [ReleaseNote] = {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return ReleaseNote.parse(text)
    }()

    static var runningVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// At launch: waiting in the main window for whenever it is next on
    /// screen, and remembered as read only once closed. A new install starts
    /// from this version and hears about the next.
    @MainActor func offerWhatsNew(isExistingInstall: Bool) {
        let version = Self.runningVersion
        let store = engine.store
        mainWindow.onWhatsNewRead = { store.whatsNewReadVersion = $0 }
        guard WhatsNew.isDue(version: version, lastRead: store.whatsNewReadVersion,
                             isExistingInstall: isExistingInstall) else {
            if store.whatsNewReadVersion == nil, !version.isEmpty { store.whatsNewReadVersion = version }
            return
        }
        guard let whatsNew = WhatsNew(version: version, notes: Self.bundledReleaseNotes) else { return }
        mainWindow.showWhatsNew(whatsNew)
    }

    /// Asked for, from Settings or the Help menu. Settings stays open behind.
    func showWhatsNew() {
        Task { @MainActor in
            guard let whatsNew = WhatsNew(version: Self.runningVersion, notes: Self.bundledReleaseNotes) else { return }
            if self.mainWindow.sheet != nil, self.mainWindow.sheet != .settings { self.mainWindow.closeSheet() }
            self.mainWindow.showWhatsNew(whatsNew)
            self.windowOpener?.reopen()
        }
    }
}
