import Combine
import SwiftUI

/// Entry point. A separate `@main` type is required: defining `static func main()`
/// on the `App` struct itself would shadow the implementation the `App` protocol
/// provides, leaving no way to actually start the scene phase.
@main
enum Entry {
    static func main() {
        #if DAYBOOK_VERIFICATION
        if CommandLine.arguments.contains("--selftest") {
            exit(SelfTest.run() ? 0 : 1)
        }
        if CommandLine.arguments.contains("--gallery") {
            GalleryApp.main()
            return
        }
        if CommandLine.arguments.contains("--fixture-window") {
            StoryFixtureApp.main()
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--snapshot") {
            let path = CommandLine.arguments.count > index + 1
                ? CommandLine.arguments[index + 1]
                : FileManager.default.currentDirectoryPath + "/snapshots"
            exit(Snapshotter.run(directory: URL(fileURLWithPath: path)) ? 0 : 1)
        }
        #endif
        #if !MAS_BUILD
        // Before anything moves or picks a data folder: a second copy starting
        // at the same time waits its turn here instead of moving a folder the
        // first is about to open.
        guard holdLaunchLock() else { return }
        quitLegacyApp()
        guard NameMigration.run(legacyAppIsRunning: { legacyAppIsRunning() }) else {
            reportLegacyAppStillRunning()
            return
        }
        #endif
        guard holdInstanceLock() else { return }
        DaybookApp.main()
    }

    /// Held, never closed, for the life of the process.
    private static var instanceLock: Int32 = -1
    #if !MAS_BUILD
    /// Held, never closed, for the life of the process, so no later copy
    /// runs the migration while this one is using a data folder.
    private static var launchLock: Int32 = -1

    private static func holdLaunchLock() -> Bool {
        switch InstanceLock.acquire(in: SessionArchive.supportDirectory, fileName: InstanceLock.launchFileName) {
        case .acquired(let descriptor):
            launchLock = descriptor
            return true
        case .unavailable:
            guard !otherCopyIsRunning() else {
                handOffToRunningCopy()
                return false
            }
            Diagnostics.log("could not open the launch lock; no other copy is running, so starting")
            return true
        case .heldElsewhere:
            handOffToRunningCopy()
            return false
        }
    }
    #endif

    /// A second copy, from any folder, brings the running one's window
    /// forward and quits before it reads or writes anything.
    private static func holdInstanceLock() -> Bool {
        switch InstanceLock.acquire(in: SessionArchive.defaultDirectory) {
        case .acquired(let descriptor):
            instanceLock = descriptor
            return true
        case .unavailable:
            // A lock that cannot be opened (or is not a plain file) proves
            // nothing either way, so ask the system whether another copy is
            // running before starting a second writer.
            guard !otherCopyIsRunning() else {
                handOffToRunningCopy()
                return false
            }
            Diagnostics.log("could not open the instance lock; no other copy is running, so starting")
            return true
        case .heldElsewhere:
            handOffToRunningCopy()
            return false
        }
    }

    /// Another live process with this bundle identifier, from any folder.
    private static func otherCopyIsRunning() -> Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: FocusConstants.bundleIdentifier)
            .contains { $0.processIdentifier != own && !$0.isTerminated }
    }

    private static func handOffToRunningCopy() {
        DistributedNotificationCenter.default().postNotificationName(
            InstanceLock.reopenNotification, object: nil, userInfo: nil, deliverImmediately: true)
        let own = ProcessInfo.processInfo.processIdentifier
        NSRunningApplication.runningApplications(withBundleIdentifier: FocusConstants.bundleIdentifier)
            .first { $0.processIdentifier != own }?.activate()
    }

    #if !MAS_BUILD
    /// A copy still running under the old name writes the same history, so it
    /// is asked to quit before the folder moves, and stopped if it will not.
    /// `NameMigration.run` checks again that it is gone before moving anything.
    private static func quitLegacyApp() {
        guard NameMigration.legacyDomain != FocusConstants.bundleIdentifier else { return }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: NameMigration.legacyDomain)
        guard !running.isEmpty else { return }
        running.forEach { $0.terminate() }
        waitUntilGone(running, seconds: 10)
        running.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        waitUntilGone(running, seconds: 2)
    }

    private static func legacyAppIsRunning() -> Bool {
        guard NameMigration.legacyDomain != FocusConstants.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: NameMigration.legacyDomain)
            .contains { !$0.isTerminated }
    }

    /// Said once, before quitting, rather than starting a second writer.
    private static func reportLegacyAppStillRunning() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NameMigration.legacyStillRunningTitle
        alert.informativeText = NameMigration.legacyStillRunningDetail
        NSApplication.shared.activate()
        alert.runModal()
    }

    private static func waitUntilGone(_ apps: [NSRunningApplication], seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while apps.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }
    #endif
}

struct DaybookApp: App {
    @NSApplicationDelegateAdaptor(AppCoordinator.self) private var coordinator
    @Environment(\.openWindow) private var openWindow
    /// Read straight from the defaults so the status item comes and goes as
    /// the setting changes; written only through the settings model.
    @AppStorage(PersistenceStore.showsMenuBarIconKey) private var showsMenuBarIcon = true
    /// Edit > Undo and Redo, which follow focus as well as the store.
    @StateObject private var editCommands = EditCommandState()

    var body: some Scene {
        let _ = coordinator.windowOpener = WindowOpener(
            open: { tab in openMainWindow(on: tab) },
            // Opened again from Finder, Spotlight or the Dock while running:
            // the window comes forward as it was, with any open sheet and
            // unsaved form still in it.
            reopen: {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            })
        // SwiftUI writes this binding back whenever it syncs the status item,
        // unchanged value included. Writing that through saved the default
        // again, which rebuilt the scene, which wrote again: a busy loop.
        MenuBarExtra(isInserted: Binding(get: { showsMenuBarIcon },
                                         set: { if $0 != showsMenuBarIcon { coordinator.settings.showsMenuBarIcon = $0 } })) {
            // Closing the panel only orders it out; this rests its content
            // until it is shown again, so a closed panel costs nothing.
            PanelRest { PopoverView(
                store: coordinator.store,
                settings: coordinator.settings,
                onOpenApplication: { openMainWindow() },
                onOpenSettings: { openSettingsWindow() },
                onOpenPomodoroSettings: { openSettingsWindow(section: .pomodoro) },
                onOpenCategoryEditor: { request in
                    CategoryEditorPanel.shared.show(request, model: coordinator.settings) { definition, wasNew in
                        if wasNew { coordinator.store.workType = definition.workType }
                    }
                },
                onOpenActivityEditor: { request in
                    ActivityEditorPanel.shared.show(request, store: coordinator.store)
                }
            ) }
        } label: {
            MenuBarLabelView(model: coordinator.menuBarLabel)
        }
        .menuBarExtraStyle(.window)

        Window("Daybook", id: "main") {
            MainWindowView(
                store: coordinator.store,
                settings: coordinator.settings,
                navigation: coordinator.mainWindow,
                firstRun: coordinator.firstRun
            )
            .environment(\.siteSignal, coordinator.siteSignal)
            .environment(\.permissions, coordinator.permissions)
            .environment(\.agentActivity, coordinator.agentActivity)
            // A closed window is kept whole by SwiftUI and would go on
            // re-rendering the story every second; it rests until reopened.
            .background(WindowDormancy(onOpenChange: { coordinator.mainWindowOpen = $0 }))
            .background(EditUndoWindowAnchor(state: editCommands))
        }
        .defaultSize(width: 1_160.zoomed, height: 780.zoomed)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            MainWindowCommands(navigation: coordinator.mainWindow)
            SessionCommands(store: coordinator.store,
                            state: coordinator.sessionCommandState)
            EditCommands(store: coordinator.store, state: editCommands)
            ZoomCommands(settings: coordinator.settings)
            #if !MAS_BUILD
            UpdateCommands(updater: coordinator.updater)
            #endif
            HelpCommands(onShowWelcomeTour: { coordinator.replayWelcome() })
        }

        Window("Settings", id: SettingsWindow.id) {
            SettingsWindowContent(settings: coordinator.settings, navigation: coordinator.mainWindow,
                                  store: coordinator.store,
                                  onOpenChange: { coordinator.settingsWindowOpen = $0 })
                .environment(\.siteSignal, coordinator.siteSignal)
                .environment(\.agentActivity, coordinator.agentActivity)
                .environment(\.permissions, coordinator.permissions)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)
        // ⌘, opens it; a second entry in the Window menu would only repeat that.
        .commandsRemoved()
    }

    #if !MAS_BUILD
    /// "Check for Updates…" under About in the Daybook menu, where
    /// Mac apps keep it.
    struct UpdateCommands: Commands {
        @ObservedObject var updater: AppUpdater

        var body: some Commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
        }
    }
    #endif

    /// Replaces the empty default macOS Help item with useful Daybook links.
    struct HelpCommands: Commands {
        let onShowWelcomeTour: () -> Void

        var body: some Commands {
            CommandGroup(replacing: .help) {
                Button("Show Welcome Tour") { onShowWelcomeTour() }
                Divider()
                Button("Daybook Support…") { NSWorkspace.shared.open(DaybookLinks.supportURL) }
                Button("Privacy Policy…") { NSWorkspace.shared.open(DaybookLinks.privacyPolicyURL) }
            }
        }
    }

    private func openMainWindow(on tab: AppTab? = nil) {
        if tab == .settings { return openSettingsWindow() }
        if let tab { coordinator.mainWindow.open(tab: tab) }
        else { coordinator.mainWindow.revealApplication() }
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }

    /// Settings opens in its own window and leaves the main window as it is.
    private func openSettingsWindow(section: SettingsSection? = nil) {
        if let section {
            coordinator.mainWindow.openSettings(section: section)
        } else {
            coordinator.mainWindow.openSettings()
        }
        SettingsWindow.open(openWindow)
    }
}
