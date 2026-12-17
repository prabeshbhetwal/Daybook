import AppKit
import Foundation
import ServiceManagement
import SwiftUI

/// Regression checks for customisable haptic profiles (strength, style, length),
/// break-over haptics, multi-step scheduling/cancellation, macOS permission
/// checks/guidance and onboarding's interactive Permissions card.
enum HapticsAndPermissionsChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Haptic profiles map strength, style and length to verified MX Master 4 waveforms while keeping UI ticks single",
         profileExpansion),
        ("Haptic strength, style and length persist, reset cleanly and are searchable in Settings",
         profileSettingsPersistence),
        ("HapticPlayer schedules multi-step alerts, cancels stale cues and previews the chosen profile on Try",
         playerMultiStepScheduling),
        ("PermissionsModel checks, requests, verifies mouse haptics and surfaces Input Monitoring fix steps when blocked",
         permissionsLifecycleAndFixGuide),
        ("Onboarding includes the interactive Permissions card and renders it beside Settings Haptics cleanly",
         onboardingAndSettingsRender),
    ]

    private static func profileExpansion() -> [String] {
        var problems: [String] = []
        guard let mx4Caps = HapticCapabilities(payload: [0, 0, 0, 0, 0x08, 0x00, 0x7F, 0xFF]),
              let mx4On = HapticConfiguration(payload: [3, 25]) else {
            return ["MX Master 4 capability fixture failed to parse"]
        }

        // Every combination across every moment must emit waveforms supported by MX Master 4.
        for moment in HapticMoment.allCases {
            for strength in HapticStrength.allCases {
                for style in HapticStyle.allCases {
                    for duration in HapticDuration.allCases {
                        let profile = HapticProfile(strength: strength, style: style, duration: duration)
                        let steps = moment.steps(profile: profile)
                        expect(!steps.isEmpty, "\(moment) \(profile) produced no steps", &problems)
                        for step in steps {
                            expect(MouseHaptics.playable(configuration: mx4On, capabilities: mx4Caps,
                                                         waveform: step.mouseWaveform),
                                   "\(moment) \(profile) emitted unsupported waveform \(step.mouseWaveform)",
                                   &problems)
                        }
                        if !moment.isAlert {
                            expect(steps.count == 1 && steps[0].delay == 0,
                                   "non-alert \(moment) must stay a single immediate tap under \(profile), got \(steps)",
                                   &problems)
                        }
                    }
                }
            }
        }

        // Distinct strengths produce distinct waveforms for break alerts.
        let subtleBreak = HapticMoment.breakDue.steps(profile: HapticProfile(strength: .subtle, style: .tap, duration: .short))
        let mediumBreak = HapticMoment.breakDue.steps(profile: HapticProfile(strength: .medium, style: .tap, duration: .short))
        let strongBreak = HapticMoment.breakDue.steps(profile: HapticProfile(strength: .strong, style: .tap, duration: .short))
        expect(Set([subtleBreak[0].mouseWaveform, mediumBreak[0].mouseWaveform, strongBreak[0].mouseWaveform]).count == 3,
               "Subtle, Balanced and Strong must map to distinct waveforms, got \(subtleBreak[0].mouseWaveform), \(mediumBreak[0].mouseWaveform), \(strongBreak[0].mouseWaveform)",
               &problems)
        expect(subtleBreak[0].trackpadPattern == .alignment && strongBreak[0].trackpadPattern == .generic,
               "Subtle uses alignment on trackpad while Strong uses generic", &problems)

        // Double tap ("double dab") and Long roll emit expected cadence and sustained waveforms.
        let doubleShort = HapticMoment.breakDue.steps(profile: HapticProfile(strength: .medium, style: .doubleTap, duration: .short))
        let doubleMedium = HapticMoment.breakDue.steps(profile: HapticProfile(strength: .medium, style: .doubleTap, duration: .medium))
        let doubleLong = HapticMoment.breakDue.steps(profile: HapticProfile(strength: .medium, style: .doubleTap, duration: .long))
        expect(doubleShort.map(\.delay) == [0, 0.14],
               "short double tap should fire at [0, 0.14], got \(doubleShort.map(\.delay))", &problems)
        expect(doubleMedium.count == 4 && doubleLong.count == 6,
               "double tap should grow across short(2)/medium(4)/long(6), got \(doubleShort.count)/\(doubleMedium.count)/\(doubleLong.count)",
               &problems)

        let rollShort = HapticMoment.breakOver.steps(profile: HapticProfile(strength: .medium, style: .longRoll, duration: .short))
        let rollLong = HapticMoment.breakOver.steps(profile: HapticProfile(strength: .medium, style: .longRoll, duration: .long))
        expect(rollShort[0].mouseWaveform == MouseWaveform.ringing && rollLong.count == 4,
               "long roll on breakOver uses sustained ringing waveform and repeats on long duration, got \(rollShort) / \(rollLong.count)",
               &problems)

        return problems
    }

    private static func profileSettingsPersistence() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-haptics-profile-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no memory suite"] }
            let store = PersistenceStore(defaults: defaults)
            expect(store.hapticProfile == .standard,
                   "fresh store defaults to Balanced / Single tap / Short, got \(store.hapticProfile)", &problems)

            let apps = InstalledAppCatalog(discoverStandard: { [] }, discoverSpotlight: { [] }, observed: { [] })
            let model = SettingsModel(store: store, isTrackingEnabled: true,
                                      onChange: {}, onTrackingChanged: { _ in },
                                      installedAppCatalog: apps)
            model.hapticStrength = .strong
            model.hapticStyle = .doubleTap
            model.hapticDuration = .long

            let reloaded = PersistenceStore(defaults: defaults)
            expect(reloaded.hapticStrength == .strong
                   && reloaded.hapticStyle == .doubleTap
                   && reloaded.hapticDuration == .long,
                   "haptic profile must persist across reload, got \(reloaded.hapticProfile)", &problems)

            expect(SettingsControlKey.hapticStrength.modelKeyPath == \SettingsModel.hapticStrength
                   && SettingsControlKey.hapticStyle.modelKeyPath == \SettingsModel.hapticStyle
                   && SettingsControlKey.hapticDuration.modelKeyPath == \SettingsModel.hapticDuration,
                   "new haptic SettingsControlKeys must map to SettingsModel properties", &problems)

            #if MAS_BUILD
            let queries = ["double tap", "long roll", "subtle"]
            #else
            let queries = ["double tap", "long roll", "input monitoring", "subtle"]
            #endif
            for query in queries {
                expect(SettingsSection.matching(query).contains(.haptics),
                       "Settings search for \"\(query)\" must return Haptics", &problems)
            }
            expect(SettingsSection.matching("permissions").contains(.permissions),
                   "Settings search for \"permissions\" must return Permissions", &problems)

            store.removeAll()
            expect(store.hapticProfile == .standard,
                   "removeAll must reset haptic strength, style and duration back to standard", &problems)
            return problems
        }
    }

    private final class RecordingMouseLink: MouseHapticLink {
        var played: [UInt8] = []
        var status: MouseLinkStatus = .ready
        func open() {}
        func close() {}
        func play(_ waveform: UInt8) { played.append(waveform) }
        func rediscover(completion: @escaping (MouseLinkStatus) -> Void) { completion(status) }
    }

    private final class DelayedMouseLink: MouseHapticLink {
        var played: [UInt8] = []
        var pendingCompletions: [(Bool) -> Void] = []
        func open() {}
        func close() {}
        func play(_ waveform: UInt8) { played.append(waveform) }
        func play(_ waveform: UInt8, completion: @escaping (Bool) -> Void) {
            played.append(waveform)
            pendingCompletions.append(completion)
        }
        func rediscover(completion: @escaping (MouseLinkStatus) -> Void) { completion(.ready) }
    }

    private static func playerMultiStepScheduling() -> [String] {
        var problems: [String] = []
        var enabled = true
        var profile = HapticProfile(strength: .strong, style: .doubleTap, duration: .medium)
        var trackpadEvents: [TrackpadPattern] = []
        var scheduled: [(delay: TimeInterval, work: () -> Void)] = []
        let mouse = RecordingMouseLink()
        let player = HapticPlayer(
            isEnabled: { enabled },
            mouse: mouse,
            profile: { profile },
            trackpad: { trackpadEvents.append($0) },
            schedule: { delay, work in scheduled.append((delay, work)) })

        player.play(.breakDue)
        expect(mouse.played == [MouseWaveform.knock] && trackpadEvents == [.generic],
               "first pulse of strong double-tap fires immediately, got \(mouse.played) \(trackpadEvents)",
               &problems)
        expect(scheduled.map(\.delay) == [0.14, 0.52, 0.66, 0.14, 0.52, 0.66],
               "remaining trackpad and mouse pulses scheduled at [0.14, 0.52, 0.66] each, got \(scheduled.map(\.delay))",
               &problems)

        // A zoom drag tick does NOT cancel the active break alert.
        player.play(.zoomStep)
        expect(mouse.played == [MouseWaveform.knock, MouseWaveform.sharpCollision],
               "zoom step fires immediately without cancelling pending break pulses", &problems)

        // Fire second beat of the break alert (trackpad index 0, mouse index 3).
        scheduled[0].work()
        scheduled[3].work()
        expect(mouse.played.count == 3 && mouse.played.last == MouseWaveform.knock && trackpadEvents.count == 3,
               "second beat fires after zoom step, got \(mouse.played) \(trackpadEvents)", &problems)

        // Turning haptics off cancels remaining scheduled beats.
        enabled = false
        player.setEnabled(false)
        scheduled[1].work()
        scheduled[2].work()
        scheduled[4].work()
        scheduled[5].work()
        expect(mouse.played.count == 3 && trackpadEvents.count == 3,
               "disabling haptics must cancel remaining scheduled beats, got \(mouse.played) \(trackpadEvents)",
               &problems)

        // Slow mouse discovery must NOT collapse double-tap beats back-to-back.
        var delayedEnabled = true
        var delayedTrackpad: [TrackpadPattern] = []
        var delayedScheduled: [(delay: TimeInterval, work: () -> Void)] = []
        let delayedMouse = DelayedMouseLink()
        let delayedPlayer = HapticPlayer(
            isEnabled: { delayedEnabled },
            mouse: delayedMouse,
            profile: { HapticProfile(strength: .medium, style: .doubleTap, duration: .short) },
            trackpad: { delayedTrackpad.append($0) },
            schedule: { delay, work in delayedScheduled.append((delay, work)) })
        delayedPlayer.play(.breakDue)
        expect(delayedMouse.played.count == 1
               && delayedMouse.pendingCompletions.count == 1
               && delayedScheduled.map(\.delay) == [0.14],
               "while mouse discovery is in flight, only trackpad's follow-up beat is scheduled, got \(delayedScheduled.map(\.delay))",
               &problems)
        // Trackpad beat 2 fires at 0.14s while mouse discovery is still running.
        delayedScheduled[0].work()
        expect(delayedTrackpad.count == 2 && delayedMouse.played.count == 1,
               "mouse must not enqueue beat 2 before discovery finishes, got \(delayedMouse.played.count)",
               &problems)
        // Mouse finishes discovery and delivers beat 1 -> beat 2 is now scheduled at +0.14s relative to delivery.
        delayedMouse.pendingCompletions.removeFirst()(true)
        expect(delayedScheduled.count == 2 && delayedScheduled[1].delay == 0.14,
               "after discovery delivers beat 1, mouse beat 2 schedules at +0.14s, got \(delayedScheduled.map(\.delay))",
               &problems)
        delayedScheduled[1].work()
        expect(delayedMouse.played.count == 2,
               "firing mouse beat 2 delivers the second pulse, got \(delayedMouse.played.count)", &problems)

        // Failed discovery or disabling mid-discovery schedules zero follow-up mouse beats.
        delayedScheduled = []
        delayedPlayer.play(.breakDue)
        let afterFailStart = delayedScheduled.count
        delayedMouse.pendingCompletions.removeFirst()(false)
        expect(delayedScheduled.count == afterFailStart,
               "failed mouse discovery must not schedule follow-up mouse beats", &problems)

        delayedScheduled = []
        delayedPlayer.play(.breakDue)
        let afterCancelStart = delayedScheduled.count
        delayedEnabled = false
        delayedPlayer.setEnabled(false)
        delayedMouse.pendingCompletions.removeFirst()(true)
        expect(delayedScheduled.count == afterCancelStart,
               "disabling haptics during mouse discovery must cancel follow-up mouse beats", &problems)

        // Try previews the configured profile on both devices even while a new sequence starts.
        mouse.played = []
        trackpadEvents = []
        scheduled = []
        profile = HapticProfile(strength: .subtle, style: .doubleTap, duration: .short)
        var tryStatus: MouseLinkStatus?
        player.tryPulse(for: .breakDue) { tryStatus = $0 }
        expect(tryStatus == .ready
               && mouse.played == [MouseWaveform.subtleCollision]
               && trackpadEvents == [.alignment]
               && scheduled.count == 2,
               "tryPulse fires first beat immediately and schedules second beat for trackpad and mouse",
               &problems)
        scheduled.forEach { $0.work() }
        expect(mouse.played == [MouseWaveform.subtleCollision, MouseWaveform.subtleCollision]
               && trackpadEvents == [.alignment, .alignment],
               "tryPulse completes the full double-tap profile on both devices, got \(mouse.played) \(trackpadEvents)",
               &problems)

        return problems
    }

    private static func permissionsLifecycleAndFixGuide() -> [String] {
        var problems: [String] = []
        var inputStatus: PermissionStatus = .notRequested
        var micStatus: PermissionStatus = .notRequested
        let speechStatus: PermissionStatus = .denied
        var loginStatus: PermissionStatus = .notEnabled
        var requestedInput = 0
        var requestedMic = 0
        var registeredLogin = 0
        var hapticsEnabled = false
        var openedURLs: [String] = []
        var openedLoginItems = 0
        var mouseResult: MouseLinkStatus = .notPermitted

        let model = PermissionsModel(
            checkInputMonitoring: { inputStatus },
            requestInputMonitoring: { requestedInput += 1; return false },
            checkMicrophone: { micStatus },
            requestMicrophone: { done in requestedMic += 1; micStatus = .granted; done() },
            checkSpeech: { speechStatus },
            requestSpeech: { $0() },
            checkLoginItem: { loginStatus },
            registerLoginItem: { registeredLogin += 1; loginStatus = .needsApproval },
            isMouseConnected: { true },
            isHapticsEnabled: { hapticsEnabled },
            enableHaptics: { hapticsEnabled = true },
            verifyMousePulse: { $0(mouseResult) },
            openURL: { openedURLs.append($0.absoluteString) },
            openLoginItemsPane: { openedLoginItems += 1 })

        #if !MAS_BUILD
        // Requesting Input Monitoring when not yet decided invokes prompt and falls back to Input Monitoring pane.
        model.request(.inputMonitoring)
        expect(requestedInput == 1
               && openedURLs == [DaybookPermission.inputMonitoring.settingsURLString],
               "Input Monitoring request should prompt then open Privacy_ListenEvent when not immediately granted, got \(requestedInput) \(openedURLs)",
               &problems)
        #endif

        // Requesting Microphone grants inline; denied Speech opens Privacy_SpeechRecognition.
        model.request(.microphone)
        expect(requestedMic == 1 && model.status(for: .microphone) == .granted,
               "Microphone request should refresh to granted, got \(model.status(for: .microphone))", &problems)
        model.request(.speechRecognition)
        expect(openedURLs.last == DaybookPermission.speechRecognition.settingsURLString,
               "Denied Speech Recognition should open System Settings pane, got \(openedURLs)", &problems)

        // Enabling Login Item that needs approval opens Login Items settings.
        model.request(.loginItem)
        expect(registeredLogin == 1 && openedLoginItems == 1 && model.status(for: .loginItem) == .needsApproval,
               "Login item needing approval should open Login Items settings", &problems)

        #if !MAS_BUILD
        // Stale ad-hoc grant: OS probe reports .granted while opening the mouse returns .notPermitted.
        // Subsequent refresh() calls (e.g. returning from System Settings) must keep the failure and fix guide
        // visible until a later mouse verification succeeds.
        inputStatus = .granted
        mouseResult = .notPermitted
        model.verifyMouse(enableHapticsFirst: true)
        expect(hapticsEnabled
               && model.mouseVerifyResult == .notPermitted
               && model.status(for: .inputMonitoring) == .denied
               && model.inputMonitoringNeedsAttention
               && model.showsInputMonitoringFixGuide,
               "A .notPermitted mouse probe under a stale .granted probe must surface Input Monitoring fix guidance",
               &problems)
        model.refresh()
        expect(model.mouseVerifyResult == .notPermitted
               && model.status(for: .inputMonitoring) == .denied
               && model.inputMonitoringNeedsAttention
               && model.showsInputMonitoringFixGuide,
               "refresh() must preserve a failed mouse verification until a subsequent test succeeds", &problems)
        expect(DaybookPermission.inputMonitoring.fixSteps.count == 4
               && DaybookPermission.inputMonitoring.fixSteps.joined(separator: " ").contains("−"),
               "Input Monitoring fix guide must include the 4-step remove-and-re-add recovery", &problems)

        // Once fixed and verified ready, status flips to granted and attention clears.
        inputStatus = .granted
        mouseResult = .ready
        model.verifyMouse()
        expect(model.mouseVerifyResult == .ready
               && model.status(for: .inputMonitoring) == .granted
               && !model.inputMonitoringNeedsAttention
               && !model.showsInputMonitoringFixGuide,
               "A .ready mouse probe must clear Input Monitoring attention and fix guide", &problems)
        #else
        _ = (inputStatus, requestedInput, hapticsEnabled, mouseResult)
        #endif

        // Toggling SettingsModel.opensAtLogin immediately synchronises PermissionsModel's loginItem row.
        MainActor.assumeIsolated {
            let suite = "fc-selftest-login-sync-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else { return }
            var serviceStatus: SMAppService.Status = .notRegistered
            let syncedPermissions = PermissionsModel(
                checkInputMonitoring: { .notRequested },
                requestInputMonitoring: { false },
                checkMicrophone: { .notRequested },
                requestMicrophone: { $0() },
                checkSpeech: { .notRequested },
                requestSpeech: { $0() },
                checkLoginItem: {
                    switch serviceStatus {
                    case .enabled: return .granted
                    case .requiresApproval: return .needsApproval
                    default: return .notEnabled
                    }
                },
                registerLoginItem: { serviceStatus = .enabled },
                isMouseConnected: { false },
                isHapticsEnabled: { false },
                enableHaptics: {},
                verifyMousePulse: { $0(.noMouse) },
                openURL: { _ in },
                openLoginItemsPane: {})
            let apps = InstalledAppCatalog(discoverStandard: { [] }, discoverSpotlight: { [] }, observed: { [] })
            let settings = SettingsModel(
                store: PersistenceStore(defaults: defaults),
                isTrackingEnabled: true,
                onChange: {},
                onTrackingChanged: { _ in },
                onLoginItemChanged: { syncedPermissions.refresh() },
                readLoginItemStatus: { serviceStatus },
                setLoginItemEnabled: { enable in serviceStatus = enable ? .enabled : .notRegistered },
                installedAppCatalog: apps)
            expect(syncedPermissions.status(for: .loginItem) == .notEnabled,
                   "login item starts notEnabled", &problems)
            settings.opensAtLogin = true
            expect(settings.opensAtLogin && syncedPermissions.status(for: .loginItem) == .granted,
                   "turning Open at login on must refresh PermissionsModel to granted", &problems)
            settings.opensAtLogin = false
            expect(!settings.opensAtLogin && syncedPermissions.status(for: .loginItem) == .notEnabled,
                   "turning Open at login off must refresh PermissionsModel to notEnabled", &problems)

            // Repeated reads during SwiftUI layout reuse the cached status until
            // an explicit refresh or toggle, avoiding repeated SMAppService XPCs.
            var statusReads = 0
            let cachedSettings = SettingsModel(
                store: PersistenceStore(defaults: defaults),
                isTrackingEnabled: true,
                onChange: {},
                onTrackingChanged: { _ in },
                readLoginItemStatus: { statusReads += 1; return serviceStatus },
                setLoginItemEnabled: { enable in serviceStatus = enable ? .enabled : .notRegistered },
                installedAppCatalog: apps)
            _ = cachedSettings.opensAtLogin
            _ = cachedSettings.loginItemNeedsApproval
            _ = cachedSettings.opensAtLogin
            expect(statusReads == 1,
                   "login-item status reads should be cached across layout passes, got \(statusReads)", &problems)
            serviceStatus = .requiresApproval
            cachedSettings.refreshSystemStatus()
            expect(statusReads == 2 && cachedSettings.loginItemNeedsApproval && !cachedSettings.opensAtLogin,
                   "refreshSystemStatus must re-read login-item approval state", &problems)
        }

        return problems
    }

    private static func onboardingAndSettingsRender() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let permissionCards = FirstRunScript.chapters.flatMap { chapter in
                chapter.cards.enumerated().compactMap { index, card in
                    card.showsPermissions ? (chapter.id, index, card) : nil
                }
            }
            expect(permissionCards.count == 1,
                   "Onboarding must include one interactive Permissions card, got \(permissionCards.count)",
                   &problems)

            if let match = permissionCards.first {
                var progress = FirstRunProgress()
                progress.jump(to: match.0)
                for _ in 0..<match.1 { progress.advance() }
                let blockedPermissions = PermissionsModel(
                    checkInputMonitoring: { .denied },
                    requestInputMonitoring: { false },
                    checkMicrophone: { .notRequested },
                    requestMicrophone: { $0() },
                    checkSpeech: { .granted },
                    requestSpeech: { $0() },
                    checkLoginItem: { .notEnabled },
                    registerLoginItem: {},
                    isMouseConnected: { true },
                    isHapticsEnabled: { true },
                    enableHaptics: {},
                    verifyMousePulse: { $0(.notPermitted) },
                    openURL: { _ in },
                    openLoginItemsPane: {})
                let card = WelcomeCoachCard(progress: progress, onForward: {}, onBack: {},
                                            onJump: { _ in }, onSkip: {})
                    .environment(\.permissions, blockedPermissions)
                let host = NSHostingView(rootView: card)
                host.frame = NSRect(x: 0, y: 0, width: 460, height: 560)
                host.layoutSubtreeIfNeeded()
                expect(host.fittingSize.height > 0,
                       "Onboarding Permissions card failed to lay out", &problems)

                // Also confirm Settings › General renders Haptics controls + InputMonitoringFixBox + Permissions panel cleanly.
                let suite = "fc-selftest-haptics-ui-\(UUID().uuidString)"
                defer { MemoryDefaults.remove(named: suite) }
                if let defaults = MemoryDefaults.suite(named: suite) {
                    let store = PersistenceStore(defaults: defaults)
                    store.hapticsEnabled = true
                    let apps = InstalledAppCatalog(discoverStandard: { [] }, discoverSpotlight: { [] }, observed: { [] })
                    let settings = SettingsModel(store: store, isTrackingEnabled: true,
                                                 onChange: {}, onTrackingChanged: { _ in },
                                                 installedAppCatalog: apps)
                    let view = SettingsGroups(model: settings, section: .general)
                        .environment(\.permissions, blockedPermissions)
                        .frame(width: SettingsLayout.detailMeasure)
                    let settingsHost = NSHostingView(rootView: view)
                    settingsHost.frame = NSRect(x: 0, y: 0, width: SettingsLayout.detailMeasure, height: 900)
                    settingsHost.layoutSubtreeIfNeeded()
                    expect(settingsHost.fittingSize.height > 0,
                           "Settings › General with Haptics and Permissions panels failed to lay out", &problems)
                }
            }
            return problems
        }
    }
}
