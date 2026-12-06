import Foundation

/// Every optional macOS permission Daybook can use. Core tracking, idle time,
/// break timers, global shortcuts and trackpad haptics need none of these.
enum DaybookPermission: String, CaseIterable, Identifiable, Equatable {
    case inputMonitoring
    case microphone
    case speechRecognition
    case loginItem

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inputMonitoring: return "Input Monitoring"
        case .microphone: return "Microphone"
        case .speechRecognition: return "Speech Recognition"
        case .loginItem: return "Open at Login"
        }
    }

    var feature: String {
        switch self {
        case .inputMonitoring: return "MX Master 4 mouse haptics"
        case .microphone: return "Dictating session notes"
        case .speechRecognition: return "Turning voice notes into text"
        case .loginItem: return "Starting automatically when you sign in"
        }
    }

    var purpose: String {
        switch self {
        case .inputMonitoring:
            return "Lets Daybook send haptic pulses to a Logitech MX Master 4 over Bluetooth. Trackpad haptics work without this."
        case .microphone:
            return "Used only while you press the microphone button to dictate a session note."
        case .speechRecognition:
            return "Turns spoken session notes into text, on-device wherever macOS supports your language."
        case .loginItem:
            return "Opens Daybook in the menu bar when you sign in so tracking starts automatically."
        }
    }

    var settingsPath: String {
        switch self {
        case .inputMonitoring: return "System Settings › Privacy & Security › Input Monitoring"
        case .microphone: return "System Settings › Privacy & Security › Microphone"
        case .speechRecognition: return "System Settings › Privacy & Security › Speech Recognition"
        case .loginItem: return "System Settings › General › Login Items"
        }
    }

    var settingsURLString: String {
        switch self {
        case .inputMonitoring:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        case .microphone:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .speechRecognition:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
        case .loginItem:
            return "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        }
    }

    /// Concrete recovery steps shown when macOS blocks or ignores a grant.
    /// Input Monitoring has a well-known macOS quirk after app updates: an old
    /// entry still looks turned on even though macOS rejects the new build.
    var fixSteps: [String] {
        switch self {
        case .inputMonitoring:
            return [
                "Open System Settings › Privacy & Security › Input Monitoring.",
                "If Daybook is already listed (even if its switch looks on after an update), select it and click − to remove the old entry.",
                "Click + and add Daybook from /Applications/Daybook.app.",
                "Quit and reopen Daybook, then click Test Mouse."
            ]
        case .microphone:
            return [
                "Open System Settings › Privacy & Security › Microphone.",
                "Turn on the switch beside Daybook."
            ]
        case .speechRecognition:
            return [
                "Open System Settings › Privacy & Security › Speech Recognition.",
                "Turn on the switch beside Daybook."
            ]
        case .loginItem:
            return [
                "Open System Settings › General › Login Items.",
                "Allow Daybook under Allow in the Background or Open at Login."
            ]
        }
    }
}

/// Live permission status reported by macOS, normalised across frameworks.
enum PermissionStatus: String, Equatable {
    case granted
    case notRequested
    case denied
    case needsApproval
    case restricted
    case notEnabled

    var isReady: Bool { self == .granted }

    var needsSystemSettings: Bool {
        switch self {
        case .denied, .needsApproval: return true
        case .granted, .notRequested, .restricted, .notEnabled: return false
        }
    }

    var label: String {
        switch self {
        case .granted: return "Allowed"
        case .notRequested: return "Not set up"
        case .denied: return "Blocked"
        case .needsApproval: return "Needs approval"
        case .restricted: return "Restricted"
        case .notEnabled: return "Off"
        }
    }
}

/// Pure helpers deciding when permission guidance should surface so both
/// onboarding and Settings follow the same rules without touching real TCC.
enum DaybookPermissions {
    /// True when Input Monitoring is blocking mouse haptics or needs setup
    /// while Haptic feedback is turned on.
    static func inputMonitoringNeedsAttention(hapticsEnabled: Bool,
                                              mouseConnected: Bool,
                                              status: PermissionStatus,
                                              mouseBlocked: Bool) -> Bool {
        if mouseBlocked { return true }
        guard hapticsEnabled else { return false }
        if status == .denied { return true }
        return mouseConnected && !status.isReady
    }

    /// True when the Input Monitoring troubleshooting steps (remove −, re-add +,
    /// reopen) should be shown directly without making the person hunt for them.
    static func showsInputMonitoringFixGuide(status: PermissionStatus, mouseBlocked: Bool) -> Bool {
        mouseBlocked || status == .denied
    }

    /// Short plain-language summary for the permissions checklist header.
    static func summary(statuses: [DaybookPermission: PermissionStatus],
                        hapticsEnabled: Bool,
                        mouseConnected: Bool,
                        mouseBlocked: Bool) -> String {
        let inputStatus = statuses[.inputMonitoring] ?? .notRequested
        if inputMonitoringNeedsAttention(hapticsEnabled: hapticsEnabled,
                                         mouseConnected: mouseConnected,
                                         status: inputStatus,
                                         mouseBlocked: mouseBlocked) {
            return "Input Monitoring needs attention before Daybook can nudge your MX Master 4."
        }
        if DaybookPermission.allCases.allSatisfy({ statuses[$0] == .granted }) {
            return "Every optional permission is allowed."
        }
        return "Core tracking, breaks and trackpad taps need no permissions. Allow any below that you plan to use."
    }
}
