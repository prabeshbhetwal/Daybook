import AppKit
import Darwin
import Foundation
import SwiftUI

/// Guards the five polish & capability upgrades:
/// 1. Backup succeeds even when a live UNIX domain socket (`agent-events.sock`) exists.
/// 2. Pomodoro popover & Settings dropdowns fit cleanly without clipping or width overflow.
/// 3. In-app keyboard shortcuts are customisable, validated, persisted and resettable.
/// 4. Categories are named Session Categories while keeping search compatibility.
/// 5. Custom App Categories work end-to-end across overrides, Focus Score, goals, limits and deletion.
enum PolishAndCustomTaxonomyChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("DataBackup skips live UNIX domain sockets in both clone and make without failing",
         backupSkipsLiveUnixSockets),
        ("Pomodoro dropdown titles and popover controls fit cleanly at every zoom without overflow",
         pomodoroCopyAndPopoverFit),
        ("Window shortcuts validate, persist, sync to commands and reset with Restore Defaults",
         customWindowShortcutsLifecycle),
        ("Session Categories rename and custom App Categories integrate with goals, Focus Score and deletion",
         sessionRenameAndCustomAppCategories),
    ]

    // MARK: - 1. Backup with live UNIX socket

    private static func bindUnixSocket(at url: URL) -> Int32? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let fullBytes = Array(url.path.utf8CString)
        let useRelative = fullBytes.count > maxLen
        let bytes = useRelative ? Array(url.lastPathComponent.utf8CString) : fullBytes
        guard bytes.count <= maxLen else {
            Darwin.close(fd)
            return nil
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dest in
                for (index, byte) in bytes.enumerated() {
                    dest[index] = byte
                }
            }
        }
        let savedDir = useRelative ? Darwin.open(".", O_RDONLY) : -1
        if useRelative {
            guard savedDir >= 0, Darwin.chdir(url.deletingLastPathComponent().path) == 0 else {
                if savedDir >= 0 { Darwin.close(savedDir) }
                Darwin.close(fd)
                return nil
            }
        }
        defer {
            if savedDir >= 0 {
                _ = Darwin.fchdir(savedDir)
                Darwin.close(savedDir)
            }
        }
        let len = socklen_t(MemoryLayout.size(ofValue: addr))
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, len)
            }
        }
        guard result == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    private static func backupSkipsLiveUnixSockets() -> [String] {
        var problems: [String] = []
        let fm = FileManager.default
        // Use the process's writable temporary directory (inside the App Sandbox
        // container when sandboxed); bindUnixSocket falls back to a relative bind
        // whenever the full path exceeds macOS's 104-byte sockaddr_un limit.
        let base = fm.temporaryDirectory.appendingPathComponent("dbk-sock-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let data = base.appendingPathComponent("data", isDirectory: true)
        let nested = data.appendingPathComponent("nested", isDirectory: true)
        let root = base.appendingPathComponent("root", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        do {
            try fm.createDirectory(at: nested, withIntermediateDirectories: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try Data("[]".utf8).write(to: data.appendingPathComponent("sessions.json"))
            try Data("ok".utf8).write(to: nested.appendingPathComponent("note.txt"))
        } catch {
            return ["could not prepare socket backup fixture: \(error)"]
        }

        let agentSock = data.appendingPathComponent(AgentAdapterRegistry.socketFileName)
        let nestedSock = nested.appendingPathComponent("extra.sock")
        let fd1 = bindUnixSocket(at: agentSock)
        let fd2 = bindUnixSocket(at: nestedSock)
        defer {
            if let fd1 { Darwin.close(fd1) }
            if let fd2 { Darwin.close(fd2) }
        }
        guard fd1 != nil, fd2 != nil else {
            return ["could not bind live UNIX domain sockets in \(base.path)"]
        }

        do {
            guard let cloned = try DataBackup.clone(of: data) else {
                problems.append("DataBackup.clone returned nil for existing data folder")
                return problems
            }
            defer { try? fm.removeItem(at: cloned) }
            expect(fm.fileExists(atPath: cloned.appendingPathComponent("sessions.json").path),
                   "clone keeps sessions.json alongside a live socket", &problems)
            expect(fm.fileExists(atPath: cloned.appendingPathComponent("nested/note.txt").path),
                   "clone keeps regular files in subdirectories", &problems)
            expect(!fm.fileExists(atPath: cloned.appendingPathComponent(AgentAdapterRegistry.socketFileName).path),
                   "clone omits agent-events.sock", &problems)
            expect(!fm.fileExists(atPath: cloned.appendingPathComponent("nested/extra.sock").path),
                   "clone omits nested UNIX sockets", &problems)
        } catch {
            problems.append("DataBackup.clone failed with live agent-events.sock: \(error)")
        }

        do {
            let backup = try DataBackup.make(from: data, preferences: ["fc.test": true],
                                             into: root, at: SelfTest.base, isICloudDrive: false)
            expect(fm.fileExists(atPath: backup.appendingPathComponent("sessions.json").path),
                   "DataBackup.make copies sessions.json when a live socket is present", &problems)
            expect(!fm.fileExists(atPath: backup.appendingPathComponent(AgentAdapterRegistry.socketFileName).path),
                   "DataBackup.make omits agent-events.sock", &problems)
        } catch {
            problems.append("DataBackup.make failed with live agent-events.sock: \(error)")
        }
        return problems
    }

    // MARK: - 2. Pomodoro copy & popover width

    private static func pomodoroCopyAndPopoverFit() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            expect(PomodoroCycleMode.repeating.shortTitle == "Repeating"
                   && PomodoroCycleMode.singleBlock.shortTitle == "Single",
                   "cycle mode provides concise popover short titles", &problems)

            var menuTitles: [String] = []
            menuTitles.append(contentsOf: PomodoroPreset.allCases.map(\.pickerTitle))
            menuTitles.append(contentsOf: PomodoroMenuBarMode.allCases.map(\.title))
            menuTitles.append(contentsOf: PomodoroOvertimeDisplay.allCases.map(\.title))
            menuTitles.append(contentsOf: PomodoroIdleStartBehavior.allCases.map(\.title))
            menuTitles.append(contentsOf: PomodoroOnSessionStop.allCases.map(\.title))
            menuTitles.append(contentsOf: PomodoroPauseBehavior.allCases.map(\.title))
            menuTitles.append(contentsOf: PomodoroAwayBehavior.allCases.map(\.title))
            menuTitles.append(contentsOf: PomodoroHandOffBehavior.allCases.map(\.title))
            menuTitles.append(contentsOf: PomodoroBreakReminderPolicy.allCases.map(\.title))

            for percent in [80, 100] {
                InterfaceZoomChecks.withZoom(percent) {
                    let controlSize = max(11, Tokens.Typography.Role.control.baseSize * ZoomModel.shared.scale)
                    let font = NSFont.systemFont(ofSize: controlSize, weight: .regular)
                    // RowMenu label holds text + Space.xs (4) + chevron (~12).
                    let available = Tokens.Control.rowMenuLabelWidth - Tokens.Space.xs - 14.zoomed
                    for title in menuTitles {
                        let width = NSAttributedString(string: title, attributes: [.font: font]).size().width
                        expect(width <= available,
                               "at \(percent)% Pomodoro menu option “\(title)” is \(Int(width.rounded())) pt, past \(Int(available.rounded())) pt",
                               &problems)
                    }
                }
            }

            let store = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }

            // Propose the available width without forcing the result to that width.
            func contentWidth<V: View>(_ view: V, available: CGFloat) -> CGFloat {
                NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: available, height: 2_000)).width
            }
            expect(contentWidth(Color.clear.frame(minWidth: 350), available: 310) >= 350,
                   "The width probe failed to catch an oversized control", &problems)

            func checkPopoverWidth(store targetStore: SessionStore, label: String) {
                for percent in InterfaceZoom.percents {
                    let (menuNeeded, menuRoom, chromeNeeded, chromeRoom) = InterfaceZoomChecks.withZoom(percent) { () -> (CGFloat, CGFloat, CGFloat, CGFloat) in
                        let metrics = PopoverMetrics.fitting(CGSize(width: 1_440, height: 900))
                        let available = metrics.width - metrics.outerPadding * 2
                        let menuView = PopoverPomodoroSection(store: targetStore, dense: metrics.dense)
                        let chromeWidth = 310.zoomed
                        let chromeView = PopoverPomodoroSection(store: targetStore, dense: true, showsCardChrome: false)
                        return (contentWidth(menuView, available: available), available,
                                contentWidth(chromeView, available: chromeWidth), chromeWidth)
                    }
                    expect(menuNeeded <= menuRoom + 1,
                           "at \(percent)% Pomodoro \(label) needs \(Int(menuNeeded.rounded())) pt, popover has \(Int(menuRoom.rounded())) pt",
                           &problems)
                    expect(chromeNeeded <= chromeRoom + 1,
                           "at \(percent)% chrome Pomodoro popover \(label) needs \(Int(chromeNeeded.rounded())) pt, container has \(Int(chromeRoom.rounded())) pt",
                           &problems)
                }
            }

            checkPopoverWidth(store: store, label: "inactive")
            store.startPomodoro()
            checkPopoverWidth(store: store, label: "active working")
            store.togglePausePomodoro()
            checkPopoverWidth(store: store, label: "paused")
            store.togglePausePomodoro()
            store.startPomodoroBreak()
            checkPopoverWidth(store: store, label: "on break")
            store.endBreak()
            store.stopPomodoro()

            // Verify overtime and awaiting-next-round states with an isolated TestClock store.
            let pomoDir = SelfTest.scratchDirectory()
            let pomoSuite = "fc-selftest-pomo-fit-\(UUID().uuidString)"
            if let pomoDefaults = MemoryDefaults.suite(named: pomoSuite) {
                defer {
                    MemoryDefaults.remove(named: pomoSuite)
                    try? FileManager.default.removeItem(at: pomoDir)
                }
                let persistence = PersistenceStore(defaults: pomoDefaults)
                persistence.removeAll()
                persistence.pomodoroAutoStartNextRound = false
                let clock = TestClock(SelfTest.base)
                let now: () -> Date = { clock.value }
                let archive = SessionArchive(directory: pomoDir, calendar: SelfTest.gregorian, now: now)
                let engine = SessionEngine(store: persistence, archive: archive, now: now)
                let pomoStore = SessionStore(engine: engine,
                                             schedulesTicker: false,
                                             pomodoroLog: PomodoroLog(directory: pomoDir),
                                             now: now)
                pomoStore.start()
                pomoStore.startPomodoro(presetOverride: .classic, cycleModeOverride: .repeating)
                clock.advance(25 * 60 + 120)
                pomoStore.runTick()
                expect(pomoStore.activePomodoro?.phase == .workOvertime,
                       "isolated Pomodoro reaches workOvertime for popover width check", &problems)
                checkPopoverWidth(store: pomoStore, label: "overtime")
                pomoStore.startPomodoroBreak()
                pomoStore.endBreak()
                expect(pomoStore.activePomodoro?.phase == .awaitingNextRound,
                       "isolated Pomodoro reaches awaitingNextRound for popover width check", &problems)
                checkPopoverWidth(store: pomoStore, label: "awaiting next round")
                pomoStore.stopPomodoro()
            } else {
                problems.append("could not create isolated Pomodoro popover fit defaults")
            }
            return problems
        }
    }

    // MARK: - 3. Customisable window shortcuts

    private static func customWindowShortcutsLifecycle() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-app-shortcuts-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer {
                AppShortcutCatalog.shared.apply(overrides: [:])
                MemoryDefaults.remove(named: suite)
            }

            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let model = SettingsModel(store: persistence, isTrackingEnabled: true,
                                      onChange: {}, onTrackingChanged: { _ in })

            // Both Pomodoro shortcuts are listed in SettingsGroups.windowKeys.
            let listed = Set(SettingsGroups.windowKeys.map(\.keys))
            expect(listed.contains("⌥⌘T") && listed.contains("⌥⇧⌘T"),
                   "Pomodoro shortcuts appear in SettingsGroups.windowKeys, got \(listed)", &problems)

            // Validation rejects bare keys, macOS-reserved chords, and duplicates.
            let bare = AppShortcut(key: "n", modifiers: 0)
            expect(model.setAppShortcut(bare, for: .startFocus) != nil,
                   "bare key without modifiers is refused", &problems)

            let quit = AppShortcut(key: "q", modifiers: GlobalShortcut.command)
            expect(model.setAppShortcut(quit, for: .startFocus)?.contains("reserved") == true,
                   "Command-Q is refused as reserved by macOS", &problems)

            let duplicate = AppShortcutAction.askDaybook.defaultShortcut
            expect(model.setAppShortcut(duplicate, for: .findInHistory)?.contains("Ask Daybook") == true,
                   "duplicate shortcut names the conflicting command", &problems)

            // Valid custom shortcut saves, persists, and syncs live glyphs.
            let custom = AppShortcut(key: "r", modifiers: GlobalShortcut.option | GlobalShortcut.command)
            expect(model.setAppShortcut(custom, for: .startFocus) == nil,
                   "valid custom shortcut is accepted", &problems)
            expect(model.appShortcut(for: .startFocus) == custom
                   && SessionShortcut.start.glyphs == "⌥⌘R",
                   "custom shortcut syncs to SessionShortcut.start.glyphs, got \(SessionShortcut.start.glyphs)", &problems)
            expect(model.hasCustomAppShortcuts && model.isAppShortcutCustomized(.startFocus),
                   "customised state is tracked per action", &problems)

            // Clearing disables the binding cleanly.
            expect(model.setAppShortcut(nil, for: .showAwards) == nil,
                   "clearing a shortcut succeeds", &problems)
            expect(model.appShortcut(for: .showAwards) == nil,
                   "cleared shortcut resolves to nil", &problems)

            // Reloading from persistence keeps both custom and cleared bindings.
            let reloaded = PersistenceStore(defaults: defaults)
            expect(AppShortcutCatalog.shared.shortcut(for: .startFocus) == custom
                   && AppShortcutCatalog.shared.shortcut(for: .showAwards) == nil,
                   "custom and cleared shortcuts survive reload", &problems)
            _ = reloaded

            // Restore Defaults for Keyboard resets both global and window shortcuts.
            model.setGlobalShortcut(nil)
            model.restoreDefaults(for: .keyboard)
            expect(model.globalShortcut == .standard
                   && !model.hasCustomAppShortcuts
                   && SessionShortcut.start.glyphs == "⌥⌘N"
                   && model.appShortcut(for: .showAwards) == AppShortcutAction.showAwards.defaultShortcut,
                   "Restore Defaults resets both global and custom window shortcuts", &problems)
            return problems
        }
    }

    // MARK: - 4. Session Categories rename & Custom App Categories

    private static func sessionRenameAndCustomAppCategories() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-custom-appcat-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer {
                AppPurposeCatalog.shared.apply(customisations: [])
                MemoryDefaults.remove(named: suite)
            }

            expect(SettingsPage.categories.title == "Session Categories"
                   && SettingsSection.categories.title == "Session categories",
                   "Categories renamed cleanly to Session Categories", &problems)
            expect(SettingsPage.matching("categories").contains(.categories)
                   && SettingsPage.matching("new category").first == .categories,
                   "searching categories or new category still reaches Session Categories", &problems)

            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let model = SettingsModel(store: persistence, isTrackingEnabled: true,
                                      onChange: {}, onTrackingChanged: { _ in })

            // Create a custom focused App Category and assign an app directly.
            let videoID = AppPurposeCatalog.newCustomID()
            let videoDef = AppPurposeDefinition(id: videoID, name: "Video Editing",
                                                symbolName: "film.fill", hue: .teal,
                                                isFocused: true, canBeWatched: false)
            model.saveAppPurpose(videoDef, assignedBundleIDs: ["com.blackmagic-design.DaVinciResolve"])

            guard let videoPurpose = AppPurpose(rawValue: videoID) else {
                return ["custom AppPurpose failed to resolve via AppPurpose(rawValue:)"]
            }
            expect(AppPurpose.allCases.contains(videoPurpose) && AppPurpose.allCases.last == .utility,
                   "custom App Category appears in allCases before Everything else", &problems)
            expect(videoPurpose.displayName == "Video Editing" && videoPurpose.isFocused && !videoPurpose.canBeWatched,
                   "custom focused App Category exposes its configured metadata and role", &problems)
            expect(PurposeMap.shownPurpose(for: "com.blackmagic-design.DaVinciResolve",
                                           overrides: model.purposeOverrides) == videoPurpose,
                   "assigned app resolves to the custom App Category", &problems)
            expect(DailyGoalList.targetablePurposes.contains(videoPurpose)
                   && !DailyGoalList.limitablePurposes.contains(videoPurpose),
                   "focused custom App Category can carry a daily goal and not a limit", &problems)

            // FocusScorer & AutoSessionDetector recognise the custom focused App Category.
            let now = SelfTest.base
            let seg = AppUsageSession(bundleID: "com.blackmagic-design.DaVinciResolve",
                                      appName: "DaVinci Resolve",
                                      start: now.addingTimeInterval(-600),
                                      end: now,
                                      endReason: .appSwitch)
            let score = FocusScorer(purposeOverrides: model.purposeOverrides)
                .score(segments: [seg], activity: .active,
                       window: (now.addingTimeInterval(-600), now))
            expect(score.signals.focusedShare == 1.0 && score.signals.dominantPurpose == videoPurpose,
                   "FocusScorer counts custom focused App Category as focused work, got share=\(score.signals.focusedShare)", &problems)
            expect(AutoSessionDetector.sessionName(forApp: seg.bundleID, purpose: videoPurpose) == "Video Editing",
                   "AutoSessionDetector names sessions from a focused custom App Category", &problems)

            // ActivityFingerprint stays fixed at 7 built-in buckets.
            let fp = ActivityDerivation.fingerprint([], [videoPurpose: 600])
            expect(fp.shares.count == AppPurpose.builtIn.count,
                   "ActivityFingerprint stays fixed at 7 built-in buckets, got \(fp.shares.count)", &problems)

            // Create a non-focused custom App Category with a daily limit.
            let socialID = AppPurposeCatalog.newCustomID()
            let socialDef = AppPurposeDefinition(id: socialID, name: "Social Media",
                                                 symbolName: "bubble.left.fill", hue: .orange,
                                                 isFocused: false, canBeWatched: true)
            model.saveAppPurpose(socialDef, assignedBundleIDs: ["com.example.SocialApp"])
            let socialPurpose = AppPurpose(rawValue: socialID)
            expect(socialPurpose != nil
                   && DailyGoalList.limitablePurposes.contains(socialPurpose!)
                   && !DailyGoalList.targetablePurposes.contains(socialPurpose!)
                   && socialPurpose!.canBeWatched,
                   "non-focused custom App Category can carry a daily limit and watch flag", &problems)
            let limitGoal = DailyGoalItem(target: .activity(socialID), kind: .limit, seconds: 1_800)
            model.addGoal(limitGoal)
            let status = DailyGoalList.activityLimitStatus(
                model.dailyGoalItems,
                apps: [("com.example.SocialApp", 900)],
                overrides: model.purposeOverrides
            )
            expect(status.first?.purpose == socialPurpose && abs((status.first?.used ?? 0) - 900) < 1,
                   "custom App Category daily limit tracks assigned app time accurately", &problems)

            // Editing and resetting a built-in App Category preserves assigned apps.
            let renamedCoding = AppPurposeDefinition(id: AppPurpose.coding.rawValue, name: "Engineering",
                                                     symbolName: "hammer.fill", hue: .indigo,
                                                     isFocused: true, canBeWatched: false)
            model.saveAppPurpose(renamedCoding, assignedBundleIDs: ["com.example.CustomIDE"])
            expect(AppPurpose.coding.displayName == "Engineering",
                   "built-in App Category can be renamed", &problems)
            model.resetAppPurpose(id: AppPurpose.coding.rawValue)
            expect(AppPurpose.coding.displayName == "Coding"
                   && PurposeMap.shownPurpose(for: "com.example.CustomIDE",
                                              overrides: model.purposeOverrides) == .coding,
                   "resetting built-in restores defaults while keeping assigned apps", &problems)

            // Deleting a custom App Category clears its overrides and daily goals cleanly.
            model.deleteAppPurpose(id: socialID)
            expect(AppPurpose(rawValue: socialID) == nil,
                   "deleted custom App Category is removed from catalogue", &problems)
            expect(PurposeMap.shownPurpose(for: "com.example.SocialApp",
                                           overrides: model.purposeOverrides) == .utility,
                   "apps from a deleted custom category return to Daybook's default", &problems)
            expect(!model.dailyGoalItems.contains(where: { $0.id == limitGoal.id }),
                   "daily limit targeting a deleted custom category is removed cleanly", &problems)

            return problems
        }
    }
}
