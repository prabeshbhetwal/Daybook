import AppKit
import Foundation
import SwiftUI

/// Guards Mac App Store compliance and App Sandbox readiness across both build
/// flavors: security-scoped backup bookmarks, WatchDetector sandbox fallback,
/// LaunchEvidence sandbox wording, Settings window Dock/menu presence, clean
/// public policy/support links, graduated hand-off wording, and MAS_BUILD
/// feature/copy contracts.
enum MASComplianceChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Custom backup folders persist and resolve security-scoped bookmarks across reloads",
         securityScopedBackupBookmarks),
        ("WatchDetector classifies explicit media wake locks as watching when parent-PID lookup is unavailable",
         watchDetectorSandboxFallback),
        ("LaunchEvidence reports ended unexpectedly instead of power loss when diagnostic reports are unreadable",
         launchEvidenceSandboxWording),
        ("Keeping Settings open without the main window preserves Dock and menu bar presence",
         settingsWindowPreservesPresence),
        ("App Store compliance contracts hold for links, graduated copy, no-op mouse haptics and MAS_BUILD boundaries",
         masBuildAndStoreContracts),
    ]

    private static func securityScopedBackupBookmarks() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-mas-bookmarks-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let scratch = SelfTest.scratchDirectory()
            let dataDir = scratch.appendingPathComponent("data", isDirectory: true)
            let customDir = scratch.appendingPathComponent("custom-backups", isDirectory: true)
            let cloudDir = scratch.appendingPathComponent("cloud", isDirectory: true)
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
                try fm.createDirectory(at: customDir, withIntermediateDirectories: true)
                try fm.createDirectory(at: cloudDir, withIntermediateDirectories: true)
                try Data("{\"sessions\":[]}".utf8).write(to: dataDir.appendingPathComponent("sessions.json"))
            } catch {
                return ["failed to create bookmark test fixture: \(error)"]
            }

            // 1. Direct helper round-trip: create, resolve, and scoped access.
            do {
                let bookmark = try DataBackup.createBookmark(for: customDir)
                expect(!bookmark.isEmpty, "bookmarkData should be non-empty", &problems)
                if let resolved = DataBackup.resolveBookmark(bookmark) {
                    expect(resolved.url.resolvingSymlinksInPath().standardizedFileURL.path
                           == customDir.resolvingSymlinksInPath().standardizedFileURL.path,
                           "resolved bookmark path \(resolved.url.path) did not match \(customDir.path)", &problems)
                    let sawFolder = DataBackup.withScopedAccess(to: resolved.url) { scoped in
                        fm.fileExists(atPath: scoped.path)
                    }
                    expect(sawFolder, "withScopedAccess must reach the resolved backup folder", &problems)
                } else {
                    problems.append("resolveBookmark returned nil for freshly created bookmark")
                }
            } catch {
                problems.append("createBookmark threw for writable scratch folder: \(error)")
            }

            // 2. SettingsModel persists bookmark on chooseBackupFolder, backs up via it after reload,
            //    omits bookmark blob from backupSnapshot, and clears it when returning to iCloud Drive.
            let store = PersistenceStore(defaults: defaults)
            let settings = SettingsModel(
                store: store,
                isTrackingEnabled: true,
                onChange: {},
                onTrackingChanged: { _ in },
                dataDirectory: dataDir,
                backupRoot: cloudDir,
                backupWork: { $0() }
            )
            settings.chooseBackupFolder(customDir)
            expect(store.backupDestination == .folder(customDir),
                   "chooseBackupFolder did not persist custom destination", &problems)
            expect(store.backupFolderBookmark != nil,
                   "chooseBackupFolder did not persist a security-scoped bookmark", &problems)
            expect(store.backupSnapshot["fc.backupFolderBookmark"] == nil,
                   "backupSnapshot must exclude machine-specific security-scoped bookmark data", &problems)

            // Reload fresh SettingsModel over the same defaults and verify backup succeeds using stored bookmark.
            let reloadedStore = PersistenceStore(defaults: defaults)
            let reloaded = SettingsModel(
                store: reloadedStore,
                isTrackingEnabled: true,
                onChange: {},
                onTrackingChanged: { _ in },
                dataDirectory: dataDir,
                backupRoot: cloudDir,
                backupWork: { $0() }
            )
            reloaded.backUp(at: SelfTest.base, automatic: false)
            expect(reloadedStore.backupLog.lastSuccess == SelfTest.base
                   && reloadedStore.backupLog.failure == nil,
                   "backup through persisted bookmark should succeed, log=\(reloadedStore.backupLog)", &problems)
            if let folderPath = reloadedStore.backupLog.folderPath {
                let expectedParent = customDir.appendingPathComponent(DataBackup.folderName).resolvingSymlinksInPath().path
                let actualParent = URL(fileURLWithPath: folderPath).deletingLastPathComponent().resolvingSymlinksInPath().path
                expect(actualParent == expectedParent,
                       "backup landed in \(actualParent) instead of \(expectedParent)", &problems)
            } else {
                problems.append("backupLog.folderPath was nil after successful bookmarked backup")
            }

            // Switching back to iCloud Drive clears the custom folder bookmark.
            reloaded.backupDestination = .iCloudDrive
            expect(reloadedStore.backupFolderBookmark == nil,
                   "switching back to iCloud Drive must clear stored custom folder bookmark", &problems)

            // removeAll clears persisted bookmarks too.
            reloaded.chooseBackupFolder(customDir)
            reloadedStore.removeAll()
            expect(reloadedStore.backupFolderBookmark == nil,
                   "PersistenceStore.removeAll must clear backupFolderBookmark", &problems)
            return problems
        }
    }

    private static func watchDetectorSandboxFallback() -> [String] {
        var problems: [String] = []

        // 1. Sandbox denied proc_pidinfo (owningAppBundleID == nil), explicit Video Wake Lock while Safari is frontmost.
        let browserVideo = WatchDetector.classify(
            owningAppBundleID: nil,
            assertNames: ["Video Wake Lock"],
            frontmostRegularBundleID: "com.apple.Safari"
        )
        expect(browserVideo.watching && browserVideo.watchedBundleID == "com.apple.Safari",
               "explicit Video Wake Lock without parent PID should classify as watching Safari, got \(browserVideo)",
               &problems)

        // 2. Explicit Media Playback while a non-watchable coding app (Xcode) is frontmost (e.g. PiP):
        //    still counts as watching without miscrediting Xcode in watchedApps.
        let pipWhileCoding = WatchDetector.classify(
            owningAppBundleID: nil,
            assertNames: ["Media Playback"],
            frontmostRegularBundleID: "com.apple.dt.Xcode"
        )
        expect(pipWhileCoding.watching && pipWhileCoding.watchedBundleID == nil,
               "explicit media assertion with Xcode frontmost should watch without crediting Xcode, got \(pipWhileCoding)",
               &problems)

        // 3. Keep-awake daemons / Electron powerSaveBlocker without owning Dock app remain keptAwake, never watching.
        let caffeinate = WatchDetector.classify(
            owningAppBundleID: nil,
            assertNames: ["caffeinate command-line tool"],
            frontmostRegularBundleID: "com.apple.Safari"
        )
        expect(!caffeinate.watching && caffeinate.watchedBundleID == nil,
               "caffeinate without explicit media assertion must never classify as watching, got \(caffeinate)",
               &problems)

        let electronBlocker = WatchDetector.classify(
            owningAppBundleID: nil,
            assertNames: ["powerSaveBlocker"],
            frontmostRegularBundleID: "com.apple.Safari"
        )
        expect(!electronBlocker.watching && electronBlocker.watchedBundleID == nil,
               "generic powerSaveBlocker without owning app must never classify as watching, got \(electronBlocker)",
               &problems)

        // 4. Direct owning app resolution still obeys normal purpose rules.
        let directVLC = WatchDetector.classify(
            owningAppBundleID: "org.videolan.vlc",
            assertNames: ["VLC media playback"],
            frontmostRegularBundleID: "com.apple.dt.Xcode"
        )
        expect(directVLC.watching && directVLC.watchedBundleID == "org.videolan.vlc",
               "direct VLC assertion should classify as watching VLC, got \(directVLC)",
               &problems)

        return problems
    }

    private static func launchEvidenceSandboxWording() -> [String] {
        var problems: [String] = []
        let launched = SelfTest.base
        let lastSeen = SelfTest.base.addingTimeInterval(1_800)
        let booted = SelfTest.base.addingTimeInterval(3_600)
        let now = SelfTest.base.addingTimeInterval(4_200)
        let marker = RunMarker(bootSessionID: "boot-1", launchedAt: launched, heartbeat: lastSeen, exit: nil, pid: 100)

        // Container-scoped DiagnosticReports path is never treated as readable host crash logs.
        let containerPath = URL(fileURLWithPath: "/tmp/example/Library/Containers/com.prabesh.daybook/Data/Library/Logs/DiagnosticReports")
        expect(!LaunchEvidence.canReadDiagnosticReports(at: containerPath),
               "container DiagnosticReports path must report unreadable", &problems)

        // Unreadable reports across a reboot report endedUnexpectedly, never falsely claiming powerLost.
        let sandboxReboot = LaunchEvidence(
            bootSessionID: "boot-2",
            bootTime: booted,
            crashReports: [],
            panicReports: [],
            now: now,
            diagnosticReportsReadable: false
        )
        let rebootEvents = RunMarker.previousRun(marker, sandboxReboot)
        expect(rebootEvents.map(\.kind) == [.endedUnexpectedly, .macStarted, .daybookStarted],
               "unreadable reports across reboot should record endedUnexpectedly + macStarted, got \(rebootEvents.map(\.kind))",
               &problems)
        expect(rebootEvents.first?.title == "Daybook ended unexpectedly",
               "endedUnexpectedly title must read plainly, got \(rebootEvents.first?.title ?? "nil")", &problems)

        // Unreadable reports on the same boot also report endedUnexpectedly rather than guessing forceQuit.
        let sandboxSameBoot = LaunchEvidence(
            bootSessionID: "boot-1",
            bootTime: launched,
            crashReports: [],
            panicReports: [],
            now: now,
            diagnosticReportsReadable: false
        )
        let sameBootEvents = RunMarker.previousRun(marker, sandboxSameBoot)
        expect(sameBootEvents.map(\.kind) == [.endedUnexpectedly, .daybookStarted],
               "unreadable reports on same boot should record endedUnexpectedly, got \(sameBootEvents.map(\.kind))",
               &problems)

        // Gap explanation and run-ending sets recognise endedUnexpectedly cleanly.
        let gap = DateInterval(start: lastSeen, end: now)
        let gapReason = StoryChronology.gapReason(for: gap, usage: [], events: sameBootEvents)
        expect(gapReason.title == "Daybook ended unexpectedly",
               "gap reason should read Daybook ended unexpectedly, got \(gapReason.title)", &problems)
        expect(MachineEvent.Kind.runEndings.contains(.endedUnexpectedly)
               && GapAnatomy.found.contains(.endedUnexpectedly),
               "endedUnexpectedly must be registered in runEndings and GapAnatomy.found", &problems)
        return problems
    }

    private static func settingsWindowPreservesPresence() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // Pure policy: Settings open alone keeps Dock icon & menu bar in .whileWindowOpen mode.
            expect(AppPresence.showsDockIcon(mode: .whileWindowOpen, mainWindowOpen: false,
                                             settingsWindowOpen: true, menuBarIconShown: true),
                   "Settings open without main window must keep Dock icon in .whileWindowOpen mode", &problems)
            expect(AppPresence.showsDockIcon(mode: .whileWindowOpen, mainWindowOpen: true,
                                             settingsWindowOpen: false, menuBarIconShown: true),
                   "Main window open without Settings must keep Dock icon in .whileWindowOpen mode", &problems)
            expect(!AppPresence.showsDockIcon(mode: .whileWindowOpen, mainWindowOpen: false,
                                              settingsWindowOpen: false, menuBarIconShown: true),
                   "Both windows closed must drop Dock icon in .whileWindowOpen mode", &problems)
            expect(!AppPresence.showsDockIcon(mode: .never, mainWindowOpen: false,
                                              settingsWindowOpen: true, menuBarIconShown: true),
                   "Never mode must keep Dock icon hidden even with Settings open", &problems)

            // Live NSWindow probe: SettingsWindowContent reports open on show and closed only on close.
            let suite = "fc-selftest-settings-presence-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let store = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }
            let settings = SettingsModel(store: PersistenceStore(defaults: defaults), isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            let nav = MainWindowModel(store: store)
            var events: [Bool] = []
            let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 640),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsWindowContent(
                settings: settings, navigation: nav, store: store,
                onOpenChange: { events.append($0) }))
            func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            spin()
            window.orderFront(nil); spin()
            window.orderOut(nil); spin()
            window.orderFront(nil); spin()
            window.close(); spin()
            expect(events.first == true,
                   "showing Settings window did not report it open: \(events)", &problems)
            expect(events.last == false,
                   "closing Settings window did not report it closed: \(events)", &problems)
            expect(!events.dropLast().contains(false),
                   "hiding Settings window must not report it closed: \(events)", &problems)
            return problems
        }
    }

    private static func masBuildAndStoreContracts() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // Hosted public links are clean HTTPS URLs with zero direct .dmg or /releases download paths.
            for (name, url) in [("privacyPolicyURL", DaybookLinks.privacyPolicyURL),
                                ("supportURL", DaybookLinks.supportURL)] {
                expect(url.scheme == "https" && !url.absoluteString.contains(".dmg")
                       && !url.absoluteString.contains("/releases"),
                       "\(name) must be a clean HTTPS docs URL without download links, got \(url)", &problems)
            }

            // No-op mouse link leaves Force Touch trackpad haptics working without any HID/permission block.
            var trackpadPatterns: [TrackpadPattern] = []
            let player = HapticPlayer(
                isEnabled: { true },
                mouse: NoOpMouseHapticLink(),
                profile: { .standard },
                trackpad: { trackpadPatterns.append($0) },
                schedule: { _, work in work() }
            )
            var tryStatus: MouseLinkStatus?
            player.tryPulse(for: .goalReached) { tryStatus = $0 }
            expect(!trackpadPatterns.isEmpty && tryStatus == .closed && tryStatus?.isPermissionBlocked == false,
                   "NoOpMouseHapticLink must play trackpad haptics cleanly with no permission block", &problems)

            // Graduated Hand off to agent copy contains no Experimental (Labs) / beta language in user-facing surfaces.
            expect(!SettingsPage.aiAgents.subtitle.localizedCaseInsensitiveContains("experimental"),
                   "AI & Agents subtitle must not call hand-off experimental: \(SettingsPage.aiAgents.subtitle)", &problems)
            let store = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }
            let handOffProposal = AskSettingCatalog.evaluate(setting: "hand off", value: "on", store: store)
            expect(!handOffProposal.text.contains("Experimental (Labs)"),
                   "AskSettingCatalog must not mention Experimental (Labs): \(handOffProposal.text)", &problems)

            #if MAS_BUILD
            // Mac App Store flavor invariants.
            expect(SignalGate.passing.isEmpty && !SignalGate.isOn(.siteKind, macOSMajor: 27),
                   "MAS_BUILD must unconditionally close SignalGate", &problems)
            expect(DaybookPermission.allCases == [.calendar, .microphone, .speechRecognition, .loginItem],
                   "MAS_BUILD must expose only Calendars, Microphone, Speech Recognition and Login Item, got \(DaybookPermission.allCases)",
                   &problems)
            expect(SettingsPage.about.title == "About" && !SettingsPage.about.supportsRestoreDefaults,
                   "MAS_BUILD About page must be titled About with no update defaults reset", &problems)
            let disclosure = SettingsPrivacyDisclosure.current
            expect(disclosure.sections.map(\.id) == ["stored-locally", "learning-and-files", "leaves-this-mac", "calendar"],
                   "MAS_BUILD privacy disclosure must omit Site signal and AI coding tools, got \(disclosure.sections.map(\.id))",
                   &problems)
            expect(disclosure.sections.first(where: { $0.id == "leaves-this-mac" })?.subtitle == "Four things, each optional"
                   && !disclosure.storageDetail.contains("GitHub")
                   && !disclosure.storageDetail.contains("Sparkle"),
                   "MAS_BUILD privacy disclosure must list four things with zero GitHub/Sparkle mentions", &problems)
            let tourText = FirstRunScript.chapters.flatMap(\.cards)
                .map { [$0.sentence, $0.body, $0.note ?? ""].joined(separator: " ") }
                .joined(separator: " ")
            expect(!tourText.contains("GitHub") && !tourText.contains("MX Master 4")
                   && !FirstRunScript.chapters.flatMap(\.cards).contains(where: \.showsAgentSetup),
                   "MAS_BUILD onboarding tour must omit GitHub updates, MX Master 4 and AI tool auto-installer",
                   &problems)
            let liveAgent = AgentActivityModel.live()
            expect(!liveAgent.isListening && !liveAgent.isMasterEnabled,
                   "MAS_BUILD AgentActivityModel.live must stay inert without Unix socket or installer", &problems)
            expect(SettingsSearchEngine.search("automatic updates").isEmpty
                   && SettingsSearchEngine.search("check for updates").isEmpty
                   && SettingsSearchEngine.search("input monitoring").isEmpty
                   && SettingsSearchEngine.search("accessibility").isEmpty
                   && SettingsSearchEngine.search("mx master").isEmpty,
                   "MAS_BUILD Settings search must not surface Automatic updates, Input Monitoring, Accessibility or MX Master 4",
                   &problems)
            expect(MouseLinkStatus.closed.tryMessage == "Sent to the trackpad: rest a finger on it to feel the pulse.",
                   "MAS_BUILD haptics try message must describe trackpad only", &problems)
            #endif

            return problems
        }
    }
}
