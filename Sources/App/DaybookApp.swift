import Combine
import Darwin
import SwiftUI

/// Entry point. A separate `@main` type is required: defining `static func main()`
/// on the `App` struct itself would shadow the implementation the `App` protocol
/// provides, leaving no way to actually start the scene phase.
@main
enum Entry {
    static func main() {
        #if DAYBOOK_VERIFICATION
        if CommandLine.arguments.contains("--history-performance") {
            let passed = MainActor.assumeIsolated { HistoryPerformance.run() }
            exit(passed ? 0 : 1)
        }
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
        // Before anything moves or picks a data folder:
        // `InstanceLock.acquireAuthoritative` takes a non-blocking exclusive
        // lock (`LOCK_EX | LOCK_NB`), falling back to a verified user-private
        // temp lock only on benign unavailability, so a second copy starting
        // at the same time immediately hands off and exits instead of racing
        // on a folder the first is about to move or open.
        guard holdLaunchLock() else { return }
        quitLegacyApp()
        guard NameMigration.run(legacyAppIsRunning: { legacyAppIsRunning() }) else {
            reportMigrationBlocked(legacyRunning: legacyAppIsRunning())
            return
        }
        #endif
        guard holdInstanceLock() else { return }
        DaybookApp.main()
    }

    /// Held, never closed, for the life of the process.
    private static var instanceLock: Int32 = -1
    #if !MAS_BUILD
    /// Held for the life of the process while starting or running, so no later
    /// copy runs the migration while this one is using a data folder; released
    /// before any blocking pre-launch modal so a relaunch is never wedged.
    private static var launchLock: Int32 = -1

    private static func releaseLaunchLock() {
        if launchLock >= 0 {
            close(launchLock)
            launchLock = -1
        }
    }

    private static func holdLaunchLock() -> Bool {
        let outcome = InstanceLock.acquireAuthoritative(
            in: SessionArchive.supportDirectory,
            fileName: InstanceLock.launchFileName
        )
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let checkPeers = needsPeerCheck(outcome)
        let selfStartTime = checkPeers
            ? processStartTime(pid: ownPID, fallbackLaunchDate: NSRunningApplication.current.launchDate)
            : nil
        let peers = checkPeers ? livePeers() : []
        let decision = InstanceLock.decideLaunch(
            outcome: outcome,
            ownPID: ownPID,
            selfStartTime: selfStartTime,
            livePeers: peers,
            legacyAppIsRunning: outcome == .unavailable ? legacyAppIsRunning() : false
        )
        switch decision {
        case .proceedWithLock(let descriptor):
            launchLock = descriptor
            return true
        case .handOff(let targetPID):
            closeIfAcquired(outcome)
            handOffToRunningCopy(targetPID: targetPID)
            return false
        case .deferToLegacyApp:
            closeIfAcquired(outcome)
            reportMigrationBlocked(legacyRunning: true)
            return false
        case .refuseUnsafe:
            closeIfAcquired(outcome)
            Diagnostics.log("refusing to launch: the launch lock path is unsafe")
            return false
        case .refuseUnavailable:
            closeIfAcquired(outcome)
            Diagnostics.log("refusing to launch: neither the primary nor fallback launch lock could be acquired")
            return false
        }
    }
    #endif

    /// A second copy, from any folder, brings the running one's window
    /// forward and quits before it reads or writes anything.
    private static func holdInstanceLock() -> Bool {
        let outcome = InstanceLock.acquireAuthoritative(in: SessionArchive.defaultDirectory)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let checkPeers = needsPeerCheck(outcome)
        let selfStartTime = checkPeers
            ? processStartTime(pid: ownPID, fallbackLaunchDate: NSRunningApplication.current.launchDate)
            : nil
        let peers = checkPeers ? livePeers() : []
        let legacyRunning: Bool
        #if !MAS_BUILD
        legacyRunning = outcome == .unavailable ? legacyAppIsRunning() : false
        #else
        legacyRunning = false
        #endif
        let decision = InstanceLock.decideLaunch(
            outcome: outcome,
            ownPID: ownPID,
            selfStartTime: selfStartTime,
            livePeers: peers,
            legacyAppIsRunning: legacyRunning
        )
        switch decision {
        case .proceedWithLock(let descriptor):
            instanceLock = descriptor
            return true
        case .handOff(let targetPID):
            closeIfAcquired(outcome)
            #if !MAS_BUILD
            releaseLaunchLock()
            #endif
            handOffToRunningCopy(targetPID: targetPID)
            return false
        case .deferToLegacyApp:
            closeIfAcquired(outcome)
            #if !MAS_BUILD
            reportMigrationBlocked(legacyRunning: true)
            #endif
            return false
        case .refuseUnsafe:
            closeIfAcquired(outcome)
            #if !MAS_BUILD
            releaseLaunchLock()
            #endif
            Diagnostics.log("refusing to launch: the instance lock path is unsafe")
            return false
        case .refuseUnavailable:
            closeIfAcquired(outcome)
            #if !MAS_BUILD
            releaseLaunchLock()
            #endif
            Diagnostics.log("refusing to launch: neither the primary nor fallback instance lock could be acquired")
            return false
        }
    }

    private static func needsPeerCheck(_ outcome: InstanceLock.Outcome) -> Bool {
        switch outcome {
        case .acquired, .acquiredFallback, .unavailable:
            return true
        case .heldElsewhere, .unsafe:
            return false
        }
    }

    private static func closeIfAcquired(_ outcome: InstanceLock.Outcome) {
        if let descriptor = outcome.acquiredDescriptor, descriptor >= 0 {
            close(descriptor)
        }
    }

    /// Reads the process start timestamp from Darwin's `PROC_PIDTBSDINFO` on
    /// Direct builds, falling back to `NSRunningApplication.launchDate` (and
    /// using only public `NSRunningApplication.launchDate` on MAS builds).
    private static func processStartTime(pid: pid_t, fallbackLaunchDate: Date?) -> TimeInterval? {
        #if !MAS_BUILD
        if pid > 0 {
            var info = proc_bsdinfo()
            let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
            let actualSize = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expectedSize)
            if actualSize == expectedSize,
               (info.pbi_start_tvsec > 0 || info.pbi_start_tvusec > 0),
               info.pbi_start_tvusec < 1_000_000 {
                let timestamp = TimeInterval(info.pbi_start_tvsec)
                    + (TimeInterval(info.pbi_start_tvusec) / 1_000_000.0)
                if timestamp.isFinite {
                    return timestamp
                }
            }
        }
        #else
        _ = pid
        #endif
        if let fallback = fallbackLaunchDate?.timeIntervalSince1970, fallback.isFinite {
            return fallback
        }
        return nil
    }

    /// Live copies matching this bundle identifier (excluding terminated
    /// copies), from any folder, paired with their start timestamps.
    private static func livePeers() -> [InstanceLock.LivePeer] {
        NSRunningApplication.runningApplications(withBundleIdentifier: FocusConstants.bundleIdentifier)
            .filter { !$0.isTerminated }
            .map { app in
                InstanceLock.LivePeer(
                    pid: app.processIdentifier,
                    startTime: processStartTime(pid: app.processIdentifier, fallbackLaunchDate: app.launchDate)
                )
            }
    }

    private static func handOffToRunningCopy(targetPID: pid_t? = nil) {
        DistributedNotificationCenter.default().postNotificationName(
            InstanceLock.reopenNotification, object: nil, userInfo: nil, deliverImmediately: true)
        let own = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: FocusConstants.bundleIdentifier)
            .filter { $0.processIdentifier != own && !$0.isTerminated }
        if let targetPID, let target = running.first(where: { $0.processIdentifier == targetPID }) {
            target.activate()
            return
        }
        let preferred = running.min { lhs, rhs in
            let lhsStart = processStartTime(pid: lhs.processIdentifier, fallbackLaunchDate: lhs.launchDate)
            let rhsStart = processStartTime(pid: rhs.processIdentifier, fallbackLaunchDate: rhs.launchDate)
            switch (lhsStart, rhsStart) {
            case let (a?, b?) where a != b:
                return a < b
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return lhs.processIdentifier < rhs.processIdentifier
            }
        }
        preferred?.activate()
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
    private static func reportMigrationBlocked(legacyRunning: Bool) {
        releaseLaunchLock()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = legacyRunning ? NameMigration.legacyStillRunningTitle : "Daybook couldn't verify the history folder"
        alert.informativeText = legacyRunning ? NameMigration.legacyStillRunningDetail
            : "The folder may be in use or may have changed during migration. Quit any other copy and reopen Daybook."
        alert.window.level = .floating
        app.activate(ignoringOtherApps: true)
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
            .environment(\.calendarAccess, coordinator.calendarAccess)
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
                            state: coordinator.sessionCommandState,
                            onOpenWaitingAgent: { coordinator.openNamedWaitingAgentFromMenu($0) })
            EditCommands(store: coordinator.store, state: editCommands)
            ZoomCommands(settings: coordinator.settings)
            #if !MAS_BUILD
            UpdateCommands(updater: coordinator.updater)
            #endif
            HelpCommands(onShowWelcomeTour: { coordinator.replayWelcome() },
                         onShowWhatsNew: { coordinator.showWhatsNew() })
        }

        Window("Settings", id: SettingsWindow.id) {
            SettingsWindowContent(settings: coordinator.settings, navigation: coordinator.mainWindow,
                                  store: coordinator.store,
                                  onOpenChange: { coordinator.settingsWindowOpen = $0 })
                .environment(\.siteSignal, coordinator.siteSignal)
                .environment(\.agentActivity, coordinator.agentActivity)
                .environment(\.permissions, coordinator.permissions)
                .environment(\.calendarAccess, coordinator.calendarAccess)
        }
        .windowResizability(.contentSize)
        // Without this the window first opens at its smallest height.
        .defaultSize(width: SettingsLayout.maximumWindowWidth, height: SettingsLayout.sheetHeight)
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
        let onShowWhatsNew: () -> Void

        var body: some Commands {
            CommandGroup(replacing: .help) {
                #if !MAS_BUILD
                Button("What's New in Daybook") { onShowWhatsNew() }
                #endif
                Button("Show Welcome Tour") { onShowWelcomeTour() }
                Divider()
                Button("Daybook Support") { NSWorkspace.shared.open(DaybookLinks.supportURL) }
                Button("Privacy Policy") { NSWorkspace.shared.open(DaybookLinks.privacyPolicyURL) }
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
