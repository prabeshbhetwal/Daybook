import Foundation

/// Every optional macOS permission Daybook can use. Core tracking, idle time,
/// break timers, global shortcuts and trackpad haptics need none of these.
enum DaybookPermission: String, CaseIterable, Identifiable, Equatable {
    #if !MAS_BUILD
    case inputMonitoring
    case accessibility
    #endif
    case calendar
    case microphone
    case speechRecognition
    case loginItem

    var id: String { rawValue }

    var title: String {
        switch self {
        #if !MAS_BUILD
        case .inputMonitoring: return "Input Monitoring"
        case .accessibility: return "Accessibility"
        #endif
        case .calendar: return "Calendars"
        case .microphone: return "Microphone"
        case .speechRecognition: return "Speech Recognition"
        case .loginItem: return "Open at Login"
        }
    }

    var feature: String {
        switch self {
        #if !MAS_BUILD
        case .inputMonitoring: return "MX Master 4 mouse haptics"
        case .accessibility: return "Browser site signal"
        #endif
        case .calendar: return "Free time before your next meeting"
        case .microphone: return "Dictating session notes"
        case .speechRecognition: return "Turning voice notes into text"
        case .loginItem: return "Starting automatically when you sign in"
        }
    }

    var purpose: String {
        switch self {
        #if !MAS_BUILD
        case .inputMonitoring:
            return "Lets Daybook send haptic pulses to a Logitech MX Master 4 over Bluetooth. Trackpad haptics work without this."
        case .accessibility:
            return "Reads only the kind of site in the front tab of confirmed browsers and discards the address immediately. Never reads page titles or page content."
        #endif
        case .calendar:
            return "Reads calendar and account names and upcoming event titles, times, status and availability in memory, to show the time your meetings leave. Saves only which calendars you turned off, by identifier, and the name and time of a meeting you choose for a session, never anything else."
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
        #if !MAS_BUILD
        case .inputMonitoring: return "System Settings › Privacy & Security › Input Monitoring"
        case .accessibility: return "System Settings › Privacy & Security › Accessibility"
        #endif
        case .calendar: return "System Settings › Privacy & Security › Calendars"
        case .microphone: return "System Settings › Privacy & Security › Microphone"
        case .speechRecognition: return "System Settings › Privacy & Security › Speech Recognition"
        case .loginItem: return "System Settings › General › Login Items"
        }
    }

    var settingsURLString: String {
        switch self {
        #if !MAS_BUILD
        case .inputMonitoring:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        #endif
        case .calendar:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
        case .microphone:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .speechRecognition:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
        case .loginItem:
            return "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        }
    }

    /// Concrete recovery steps shown when macOS blocks or ignores a grant.
    /// Input Monitoring and Accessibility share a well-known macOS quirk after
    /// app updates: an old entry still looks turned on while macOS rejects the new build.
    var fixSteps: [String] {
        switch self {
        #if !MAS_BUILD
        case .inputMonitoring:
            return [
                "Open System Settings › Privacy & Security › Input Monitoring.",
                "If Daybook is already listed (even if its switch looks on after an update), select it and click − to remove the old entry.",
                "Click + and add Daybook from /Applications/Daybook.app.",
                "Quit and reopen Daybook, then click Test Mouse."
            ]
        case .accessibility:
            return [
                "Open System Settings › Privacy & Security › Accessibility (or System & App Protection Override on macOS 27.3+).",
                "If Daybook is already listed (even if its switch looks on after an update), select it and click − to remove the old entry.",
                "Click + and add Daybook from /Applications/Daybook.app.",
                "Quit and reopen Daybook so macOS recognises the new grant."
            ]
        #endif
        case .calendar:
            return [
                "Open System Settings › Privacy & Security › Calendars.",
                "Allow Full Access for Daybook."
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
        #if MAS_BUILD
        return false
        #else
        if mouseBlocked { return true }
        guard hapticsEnabled else { return false }
        if status == .denied { return true }
        return mouseConnected && !status.isReady
        #endif
    }

    /// True when the Input Monitoring troubleshooting steps (remove −, re-add +,
    /// reopen) should be shown directly without making the person hunt for them.
    static func showsInputMonitoringFixGuide(status: PermissionStatus, mouseBlocked: Bool) -> Bool {
        #if MAS_BUILD
        return false
        #else
        return mouseBlocked || status == .denied
        #endif
    }

    /// Permissions surfaced in the checklist. Accessibility appears only on
    /// macOS majors where the Site signal gate is open.
    static func visiblePermissions(siteSignalAvailable: Bool) -> [DaybookPermission] {
        #if MAS_BUILD
        return DaybookPermission.allCases
        #else
        return siteSignalAvailable
            ? DaybookPermission.allCases
            : DaybookPermission.allCases.filter { $0 != .accessibility }
        #endif
    }

    /// True only when the person consented to Site signal and macOS has not
    /// granted (or has invalidated) Accessibility. Leaving Site signal off is
    /// never an error or warning.
    static func accessibilityNeedsAttention(siteSignalState: SiteSignalState) -> Bool {
        #if MAS_BUILD
        return false
        #else
        return siteSignalState == .awaitingPermission
        #endif
    }

    /// True when the Accessibility stale-grant recovery guide should be offered.
    static func showsAccessibilityFixGuide(siteSignalState: SiteSignalState) -> Bool {
        #if MAS_BUILD
        return false
        #else
        return siteSignalState == .awaitingPermission
        #endif
    }

    /// True only when the person turned on Use my calendar and macOS refused
    /// or revoked calendar access. Leaving Use my calendar off is never a warning.
    static func calendarNeedsAttention(calendarEnabled: Bool, status: PermissionStatus) -> Bool {
        calendarEnabled && (status == .denied || status == .needsApproval)
    }

    /// Short plain-language summary for the permissions checklist header.
    static func summary(statuses: [DaybookPermission: PermissionStatus],
                        hapticsEnabled: Bool,
                        mouseConnected: Bool,
                        mouseBlocked: Bool,
                        siteSignalState: SiteSignalState = .unavailable,
                        calendarEnabled: Bool = false) -> String {
        #if !MAS_BUILD
        let inputStatus = statuses[.inputMonitoring] ?? .notRequested
        if inputMonitoringNeedsAttention(hapticsEnabled: hapticsEnabled,
                                         mouseConnected: mouseConnected,
                                         status: inputStatus,
                                         mouseBlocked: mouseBlocked) {
            return "Input Monitoring needs attention before Daybook can nudge your MX Master 4."
        }
        if accessibilityNeedsAttention(siteSignalState: siteSignalState) {
            return "Accessibility needs attention before Daybook can read browser site kinds."
        }
        #endif
        let calendarStatus = statuses[.calendar] ?? .notEnabled
        if calendarNeedsAttention(calendarEnabled: calendarEnabled, status: calendarStatus) {
            return "Calendar access is blocked. Allow Full Access in System Settings › Privacy & Security › Calendars."
        }
        let shown = visiblePermissions(siteSignalAvailable: siteSignalState != .unavailable)
        if shown.allSatisfy({ statuses[$0] == .granted }) {
            return "Every optional permission is allowed."
        }
        return "Core tracking, breaks and trackpad taps need no permissions. Allow any below that you plan to use."
    }
}
