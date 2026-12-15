import AppKit
import Combine

extension AppCoordinator {
    /// A Dock icon and the app's menus while they are wanted; a menu bar
    /// agent otherwise. The bundle launches as an agent (`LSUIElement`), so a
    /// login start never flashes a Dock icon before the setting is read.
    func applyPresence() {
        let regular = AppPresence.showsDockIcon(mode: settings.dockIconMode,
                                                mainWindowOpen: mainWindowOpen,
                                                settingsWindowOpen: settingsWindowOpen,
                                                menuBarIconShown: settings.showsMenuBarIcon)
        let policy: NSApplication.ActivationPolicy = regular ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Menus appear only once a regular app is active again.
        if regular, anyWindowOpen { NSApp.activate(ignoringOtherApps: true) }
    }

    /// What opens the window without the menu bar icon's help: the welcome
    /// beginning (nothing else is on screen at first launch), and the app
    /// opened again from Finder, Spotlight or the Dock.
    func observeWindowRequests() {
        firstRun.$progress
            .map { $0 != nil }
            .removeDuplicates()
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.firstRun.progress?.current.effect != .showHistory {
                        self.mainWindow.returnToStory()
                    }
                    self.windowOpener?.open(nil)
                }
            }
            .store(in: &windowRequests)
        reopenRequests
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.windowOpener?.reopen() }
            .store(in: &windowRequests)
    }

    /// Closes Settings, puts the main window on Story (unless the requested
    /// chapter itself demonstrates History), starts or repositions the tour,
    /// and brings the main window forward even when the tour was already open.
    @MainActor func presentWelcomeTour(from chapter: FirstRunChapter? = nil) {
        Self.presentWelcomeTour(
            from: chapter,
            mainWindow: mainWindow,
            firstRun: firstRun,
            windowOpener: windowOpener)
    }

    @MainActor static func presentWelcomeTour(
        from chapter: FirstRunChapter? = nil,
        mainWindow: MainWindowModel,
        firstRun: FirstRunCoach,
        windowOpener: WindowOpener?,
        closeSettings: @MainActor () -> Void = { SettingsWindow.close() }
    ) {
        mainWindow.closeSettingsWindow()
        closeSettings()
        mainWindow.returnToStory()
        if firstRun.isActive {
            firstRun.jump(to: chapter ?? .welcome)
        } else {
            firstRun.begin(at: chapter)
        }
        if firstRun.progress?.current.effect == .showHistory {
            mainWindow.open(tab: .review)
        }
        windowOpener?.open(nil)
    }
}

