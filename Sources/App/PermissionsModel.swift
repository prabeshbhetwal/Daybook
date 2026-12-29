import AppKit
import AVFoundation
import ServiceManagement
import Speech
import SwiftUI

/// Live macOS permission checks, request triggers and verification for
/// onboarding and Settings. Every OS boundary is injected so self-checks test
/// every path without touching real TCC, microphone or System Settings.
final class PermissionsModel: ObservableObject {
    @Published private(set) var statuses: [DaybookPermission: PermissionStatus] = [:]
    @Published private(set) var mxMaster4Connected = false
    @Published private(set) var mouseVerifyResult: MouseLinkStatus?
    @Published private(set) var isVerifyingMouse = false
    @Published private(set) var siteSignalState: SiteSignalState = .unavailable

    private let checkInputMonitoring: () -> PermissionStatus
    private let requestInputMonitoring: () -> Bool
    private let checkMicrophone: () -> PermissionStatus
    private let requestMicrophone: (@escaping () -> Void) -> Void
    private let checkSpeech: () -> PermissionStatus
    private let requestSpeech: (@escaping () -> Void) -> Void
    private let checkLoginItem: () -> PermissionStatus
    private let registerLoginItem: () -> Void
    private let checkCalendar: () -> PermissionStatus
    private let isCalendarEnabled: () -> Bool
    private let checkSiteSignalState: () -> SiteSignalState
    private let isMouseConnected: () -> Bool
    private let isHapticsEnabled: () -> Bool
    private let enableHaptics: () -> Void
    private let verifyMousePulse: (@escaping (MouseLinkStatus) -> Void) -> Void
    private let openURL: (URL) -> Void
    private let openLoginItemsPane: () -> Void

    init(
        checkInputMonitoring: @escaping () -> PermissionStatus,
        requestInputMonitoring: @escaping () -> Bool,
        checkMicrophone: @escaping () -> PermissionStatus,
        requestMicrophone: @escaping (@escaping () -> Void) -> Void,
        checkSpeech: @escaping () -> PermissionStatus,
        requestSpeech: @escaping (@escaping () -> Void) -> Void,
        checkLoginItem: @escaping () -> PermissionStatus,
        registerLoginItem: @escaping () -> Void,
        checkCalendar: @escaping () -> PermissionStatus = { .notEnabled },
        isCalendarEnabled: @escaping () -> Bool = { false },
        checkSiteSignalState: @escaping () -> SiteSignalState = { .unavailable },
        isMouseConnected: @escaping () -> Bool,
        isHapticsEnabled: @escaping () -> Bool,
        enableHaptics: @escaping () -> Void,
        verifyMousePulse: @escaping (@escaping (MouseLinkStatus) -> Void) -> Void,
        openURL: @escaping (URL) -> Void,
        openLoginItemsPane: @escaping () -> Void
    ) {
        self.checkInputMonitoring = checkInputMonitoring
        self.requestInputMonitoring = requestInputMonitoring
        self.checkMicrophone = checkMicrophone
        self.requestMicrophone = requestMicrophone
        self.checkSpeech = checkSpeech
        self.requestSpeech = requestSpeech
        self.checkLoginItem = checkLoginItem
        self.registerLoginItem = registerLoginItem
        self.checkCalendar = checkCalendar
        self.isCalendarEnabled = isCalendarEnabled
        self.checkSiteSignalState = checkSiteSignalState
        self.isMouseConnected = isMouseConnected
        self.isHapticsEnabled = isHapticsEnabled
        self.enableHaptics = enableHaptics
        self.verifyMousePulse = verifyMousePulse
        self.openURL = openURL
        self.openLoginItemsPane = openLoginItemsPane
        refresh()
    }

    /// Inert model for offscreen snapshots, previews and checks that do not
    /// supply their own probes. Never calls TCC, IOKit or System Settings.
    static let preview = PermissionsModel(
        checkInputMonitoring: { .notRequested },
        requestInputMonitoring: { false },
        checkMicrophone: { .notRequested },
        requestMicrophone: { $0() },
        checkSpeech: { .notRequested },
        requestSpeech: { $0() },
        checkLoginItem: { .notEnabled },
        registerLoginItem: {},
        isMouseConnected: { false },
        isHapticsEnabled: { false },
        enableHaptics: {},
        verifyMousePulse: { $0(.noMouse) },
        openURL: { _ in },
        openLoginItemsPane: {}
    )

    static func live(haptics: HapticPlayer,
                     isHapticsEnabled: @escaping () -> Bool,
                     enableHaptics: @escaping () -> Void,
                     siteSignalState: @escaping () -> SiteSignalState = { .unavailable },
                     calendarStatus: @escaping () -> PermissionStatus = { .notEnabled },
                     isCalendarEnabled: @escaping () -> Bool = { false }) -> PermissionsModel {
        #if MAS_BUILD
        let checkInput: () -> PermissionStatus = { .notRequested }
        let requestInput: () -> Bool = { false }
        let checkMouse: () -> Bool = { false }
        #else
        let checkInput: () -> PermissionStatus = { MXMaster4Link.inputMonitoringAccess() }
        let requestInput: () -> Bool = { MXMaster4Link.requestInputMonitoringAccess() }
        let checkMouse: () -> Bool = { MXMaster4Link.isMouseConnected() }
        #endif
        return PermissionsModel(
            checkInputMonitoring: checkInput,
            requestInputMonitoring: requestInput,
            checkMicrophone: {
                switch AVCaptureDevice.authorizationStatus(for: .audio) {
                case .authorized: return .granted
                case .denied: return .denied
                case .restricted: return .restricted
                case .notDetermined: return .notRequested
                @unknown default: return .notRequested
                }
            },
            requestMicrophone: { done in
                AVCaptureDevice.requestAccess(for: .audio) { _ in
                    DispatchQueue.main.async { done() }
                }
            },
            checkSpeech: {
                switch SFSpeechRecognizer.authorizationStatus() {
                case .authorized: return .granted
                case .denied: return .denied
                case .restricted: return .restricted
                case .notDetermined: return .notRequested
                @unknown default: return .notRequested
                }
            },
            requestSpeech: { done in
                SFSpeechRecognizer.requestAuthorization { _ in
                    DispatchQueue.main.async { done() }
                }
            },
            checkLoginItem: {
                switch SMAppService.mainApp.status {
                case .enabled: return .granted
                case .requiresApproval: return .needsApproval
                case .notRegistered, .notFound: return .notEnabled
                @unknown default: return .notEnabled
                }
            },
            registerLoginItem: {
                do { try SMAppService.mainApp.register() }
                catch { Diagnostics.log("login item registration failed: \(error.localizedDescription)", level: .info) }
            },
            checkCalendar: calendarStatus,
            isCalendarEnabled: isCalendarEnabled,
            checkSiteSignalState: siteSignalState,
            isMouseConnected: checkMouse,
            isHapticsEnabled: isHapticsEnabled,
            enableHaptics: enableHaptics,
            verifyMousePulse: { completion in
                haptics.tryPulse(for: .breakDue, completion: completion)
            },
            openURL: { NSWorkspace.shared.open($0) },
            openLoginItemsPane: { SMAppService.openSystemSettingsLoginItems() }
        )
    }

    func status(for permission: DaybookPermission) -> PermissionStatus {
        statuses[permission] ?? .notRequested
    }

    var visiblePermissions: [DaybookPermission] {
        DaybookPermissions.visiblePermissions(siteSignalAvailable: siteSignalState != .unavailable)
    }

    var inputMonitoringNeedsAttention: Bool {
        #if MAS_BUILD
        return false
        #else
        return DaybookPermissions.inputMonitoringNeedsAttention(
            hapticsEnabled: isHapticsEnabled(),
            mouseConnected: mxMaster4Connected,
            status: status(for: .inputMonitoring),
            mouseBlocked: mouseVerifyResult?.isPermissionBlocked == true)
        #endif
    }

    var accessibilityNeedsAttention: Bool {
        #if MAS_BUILD
        return false
        #else
        return DaybookPermissions.accessibilityNeedsAttention(siteSignalState: siteSignalState)
        #endif
    }

    var calendarNeedsAttention: Bool {
        DaybookPermissions.calendarNeedsAttention(
            calendarEnabled: isCalendarEnabled(),
            status: status(for: .calendar))
    }

    var needsAttention: Bool {
        inputMonitoringNeedsAttention || accessibilityNeedsAttention || calendarNeedsAttention
    }

    var showsInputMonitoringFixGuide: Bool {
        #if MAS_BUILD
        return false
        #else
        return DaybookPermissions.showsInputMonitoringFixGuide(
            status: status(for: .inputMonitoring),
            mouseBlocked: mouseVerifyResult?.isPermissionBlocked == true)
        #endif
    }

    var showsAccessibilityFixGuide: Bool {
        #if MAS_BUILD
        return false
        #else
        return DaybookPermissions.showsAccessibilityFixGuide(siteSignalState: siteSignalState)
        #endif
    }

    var summaryText: String {
        DaybookPermissions.summary(
            statuses: statuses,
            hapticsEnabled: isHapticsEnabled(),
            mouseConnected: mxMaster4Connected,
            mouseBlocked: mouseVerifyResult?.isPermissionBlocked == true,
            siteSignalState: siteSignalState,
            calendarEnabled: isCalendarEnabled())
    }

    /// Reads every permission status without prompting. Called on appear and
    /// when Daybook becomes active again after visiting System Settings.
    /// A concrete `.notPermitted` failure from testing the mouse overrides a
    /// stale Input Monitoring probe until a subsequent mouse test succeeds.
    func refresh() {
        #if MAS_BUILD
        siteSignalState = .unavailable
        statuses = [
            .calendar: checkCalendar(),
            .microphone: checkMicrophone(),
            .speechRecognition: checkSpeech(),
            .loginItem: checkLoginItem()
        ]
        mxMaster4Connected = false
        #else
        let probedInput = checkInputMonitoring()
        let currentSiteState = checkSiteSignalState()
        siteSignalState = currentSiteState
        let accessibilityStatus: PermissionStatus
        switch currentSiteState {
        case .on: accessibilityStatus = .granted
        case .awaitingPermission: accessibilityStatus = .needsApproval
        case .off, .unavailable: accessibilityStatus = .notEnabled
        }
        statuses = [
            .inputMonitoring: mouseVerifyResult == .notPermitted ? .denied : probedInput,
            .accessibility: accessibilityStatus,
            .calendar: checkCalendar(),
            .microphone: checkMicrophone(),
            .speechRecognition: checkSpeech(),
            .loginItem: checkLoginItem()
        ]
        mxMaster4Connected = isMouseConnected()
        #endif
    }

    /// Requests one permission using macOS's native prompt, or opens the right
    /// System Settings pane when macOS does not allow prompting again.
    /// Accessibility never prompts blindly here: opt-in flows through `SiteSignalConsentSheet`.
    func request(_ permission: DaybookPermission) {
        switch permission {
        #if !MAS_BUILD
        case .inputMonitoring:
            let current = checkInputMonitoring()
            if current == .notRequested {
                let granted = requestInputMonitoring()
                refresh()
                if !granted {
                    openSettings(for: .inputMonitoring)
                }
            } else if current != .granted {
                openSettings(for: .inputMonitoring)
            }
        case .accessibility:
            refresh()
            if siteSignalState == .awaitingPermission {
                openSettings(for: .accessibility)
            }
        #endif
        case .calendar:
            // Never prompt for calendar access here; opt-in goes through
            // Settings › Sessions & Goals › Calendar. Only open System Settings
            // when access was refused or revoked.
            refresh()
            if status(for: .calendar).needsSystemSettings {
                openSettings(for: .calendar)
            }
        case .microphone:
            if checkMicrophone() == .notRequested {
                requestMicrophone { [weak self] in self?.refresh() }
            } else {
                openSettings(for: .microphone)
            }
        case .speechRecognition:
            if checkSpeech() == .notRequested {
                requestSpeech { [weak self] in self?.refresh() }
            } else {
                openSettings(for: .speechRecognition)
            }
        case .loginItem:
            let current = checkLoginItem()
            if current == .notEnabled {
                registerLoginItem()
                refresh()
                if status(for: .loginItem) == .needsApproval {
                    openSettings(for: .loginItem)
                }
            } else if current == .needsApproval {
                openSettings(for: .loginItem)
            }
        }
    }

    func openSettings(for permission: DaybookPermission) {
        if permission == .loginItem {
            openLoginItemsPane()
            return
        }
        guard let url = URL(string: permission.settingsURLString) else { return }
        openURL(url)
    }

    func verifyMouse(enableHapticsFirst: Bool = false) {
        if enableHapticsFirst, !isHapticsEnabled() {
            enableHaptics()
        }
        isVerifyingMouse = true
        verifyMousePulse { [weak self] result in
            let finish = {
                guard let self else { return }
                self.isVerifyingMouse = false
                self.mouseVerifyResult = result
                self.refresh()
                #if !MAS_BUILD
                if result == .notPermitted {
                    self.statuses[.inputMonitoring] = .denied
                } else if result == .ready || result == .hapticsOff {
                    self.statuses[.inputMonitoring] = .granted
                }
                #endif
            }
            if Thread.isMainThread { finish() } else { DispatchQueue.main.async(execute: finish) }
        }
    }
}

private struct PermissionsModelKey: EnvironmentKey {
    static let defaultValue = PermissionsModel.preview
}

extension EnvironmentValues {
    var permissions: PermissionsModel {
        get { self[PermissionsModelKey.self] }
        set { self[PermissionsModelKey.self] = newValue }
    }
}
