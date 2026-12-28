import Foundation

/// The trackpad's three feedback patterns, named here because Core cannot
/// import AppKit; the App layer maps them to `NSHapticFeedbackManager`'s.
enum TrackpadPattern: Equatable {
    case generic, levelChange, alignment
}

/// MX Master 4 waveform ids (Solaar's `HapticWaveForms`). Every id here sits
/// inside the mouse's verified capability mask (`0x08007FFF`: bits 0–14 and 27).
enum MouseWaveform {
    static let sharpStateChange: UInt8 = 0
    static let dampStateChange: UInt8 = 1
    static let sharpCollision: UInt8 = 2
    static let dampCollision: UInt8 = 3
    static let subtleCollision: UInt8 = 4
    static let happyAlert: UInt8 = 5
    static let angryAlert: UInt8 = 6
    static let completed: UInt8 = 7
    static let square: UInt8 = 8
    static let wave: UInt8 = 9
    static let firework: UInt8 = 10
    static let knock: UInt8 = 12
    static let jingle: UInt8 = 13
    static let ringing: UInt8 = 14
    static let whisperCollision: UInt8 = 27
}

/// How gentle or firm Daybook's haptic pulses feel. Selected through the
/// mouse's own waveforms rather than overwriting its global strength register,
/// so Logi Options+ and OpenLogi stay the owners of mouse-wide intensity.
enum HapticStrength: String, CaseIterable, Equatable {
    case subtle
    case medium
    case strong

    var title: String {
        switch self {
        case .subtle: return "Subtle"
        case .medium: return "Balanced"
        case .strong: return "Strong"
        }
    }
}

/// The shape of an alert pulse: one crisp tap, a quick double tap, or a longer
/// rolling vibration.
enum HapticStyle: String, CaseIterable, Equatable {
    case tap
    case doubleTap
    case longRoll

    var title: String {
        switch self {
        case .tap: return "Single tap"
        case .doubleTap: return "Double tap"
        case .longRoll: return "Long roll"
        }
    }
}

/// How long an alert cue lasts across repeated beats.
enum HapticDuration: String, CaseIterable, Equatable {
    case short
    case medium
    case long

    var title: String {
        switch self {
        case .short: return "Short"
        case .medium: return "Medium"
        case .long: return "Long"
        }
    }
}

/// The user's chosen haptic feel: strength, style and length.
struct HapticProfile: Equatable {
    var strength: HapticStrength = .medium
    var style: HapticStyle = .tap
    var duration: HapticDuration = .short

    static let standard = HapticProfile()
}

/// One scheduled pulse in a haptic cue, relative to the moment it began.
struct HapticPulseStep: Equatable {
    let delay: TimeInterval
    let mouseWaveform: UInt8
    let trackpadPattern: TrackpadPattern
}

/// A moment that pulses. Asking for you plays happy alert; good news,
/// completed; for your information or confirming an action, damp state
/// change; a small step under your hand, subtle collision.
enum HapticMoment: CaseIterable, Equatable {
    case breakDue, breakOver, awayQuestion, goalReached, notice, sessionToggled, zoomStep, tileDropped, awardEarned

    /// The daily goal has its own pulse; every other reward is a notice.
    init(reward: RewardKind) {
        self = reward == .goalReached ? .goalReached : .notice
    }

    /// Notices and breaks use the person's full style and length settings.
    /// Direct UI ticks (zoom drag, tile drop, shortcut confirmation) always
    /// stay a single crisp tap so dragging never triggers a long rumble.
    var isAlert: Bool {
        switch self {
        case .breakDue, .breakOver, .awayQuestion, .goalReached, .notice:
            return true
        case .sessionToggled, .zoomStep, .tileDropped, .awardEarned:
            return false
        }
    }

    var mouseWaveform: UInt8 {
        switch self {
        case .breakDue, .breakOver, .awayQuestion: return MouseWaveform.happyAlert
        case .goalReached: return MouseWaveform.completed
        case .notice, .sessionToggled: return MouseWaveform.dampStateChange
        case .zoomStep, .tileDropped, .awardEarned: return MouseWaveform.subtleCollision
        }
    }

    var trackpadPattern: TrackpadPattern {
        switch self {
        case .zoomStep: return .levelChange
        case .tileDropped, .awardEarned: return .alignment
        default: return .generic
        }
    }

    /// Expands this moment into one or more timed pulses according to `profile`.
    /// Pure and deterministic so tests verify timing and waveforms without hardware.
    func steps(profile: HapticProfile) -> [HapticPulseStep] {
        guard isAlert else {
            return [HapticPulseStep(delay: 0,
                                    mouseWaveform: interactionWaveform(strength: profile.strength),
                                    trackpadPattern: trackpadPattern)]
        }
        let waveform = alertWaveform(strength: profile.strength, style: profile.style)
        let pattern: TrackpadPattern = profile.strength == .subtle ? .alignment : .generic
        return Self.alertDelays(style: profile.style, duration: profile.duration).map {
            HapticPulseStep(delay: $0, mouseWaveform: waveform, trackpadPattern: pattern)
        }
    }

    private func interactionWaveform(strength: HapticStrength) -> UInt8 {
        switch (self, strength) {
        case (.awardEarned, _): return MouseWaveform.subtleCollision
        case (.sessionToggled, .subtle): return MouseWaveform.subtleCollision
        case (.sessionToggled, .medium): return MouseWaveform.dampStateChange
        case (.sessionToggled, .strong): return MouseWaveform.sharpStateChange
        case (_, .subtle): return MouseWaveform.whisperCollision
        case (_, .medium): return MouseWaveform.subtleCollision
        case (_, .strong): return MouseWaveform.sharpCollision
        }
    }

    private func alertWaveform(strength: HapticStrength, style: HapticStyle) -> UInt8 {
        if style == .longRoll {
            switch (self, strength) {
            case (_, .subtle): return MouseWaveform.wave
            case (.goalReached, .medium): return MouseWaveform.jingle
            case (.notice, .medium): return MouseWaveform.wave
            case (_, .medium): return MouseWaveform.ringing
            case (.goalReached, .strong): return MouseWaveform.firework
            case (_, .strong): return MouseWaveform.ringing
            }
        }
        switch (self, strength) {
        case (.notice, .subtle): return MouseWaveform.whisperCollision
        case (_, .subtle): return MouseWaveform.subtleCollision
        case (_, .medium): return mouseWaveform
        case (.goalReached, .strong): return MouseWaveform.firework
        case (.notice, .strong): return MouseWaveform.sharpCollision
        case (_, .strong): return MouseWaveform.knock
        }
    }

    private static func alertDelays(style: HapticStyle, duration: HapticDuration) -> [TimeInterval] {
        switch (style, duration) {
        case (.tap, .short): return [0]
        case (.tap, .medium): return [0, 0.28]
        case (.tap, .long): return [0, 0.28, 0.56, 0.84]
        case (.doubleTap, .short): return [0, 0.14]
        case (.doubleTap, .medium): return [0, 0.14, 0.52, 0.66]
        case (.doubleTap, .long): return [0, 0.14, 0.52, 0.66, 1.04, 1.18]
        case (.longRoll, .short): return [0]
        case (.longRoll, .medium): return [0, 0.36]
        case (.longRoll, .long): return [0, 0.36, 0.72, 1.08]
        }
    }
}

/// HID++ 2.0 long reports, as an MX Master 4 connected over Bluetooth speaks
/// them. Logitech has not published feature 0x19B0 (haptics); the layout
/// follows OpenLogi and Solaar and was checked against the mouse.
enum HIDPP {
    static let longReportID: UInt8 = 0x11
    static let shortReportID: UInt8 = 0x10
    /// The device index for a device paired directly rather than through a receiver.
    static let directDevice: UInt8 = 0xFF
    static let reportLength = 20
    static let hapticFeature: (UInt8, UInt8) = (0x19, 0xB0)

    /// `[0x11, 0xFF, feature, function << 4 | softwareID, parameters…]`, zero-padded.
    /// The software id tells our replies from those of other HID++ clients,
    /// such as Logi Options+.
    static func request(feature: UInt8, function: UInt8, softwareID: UInt8,
                        parameters: [UInt8] = []) -> [UInt8] {
        var report = [longReportID, directDevice, feature, function << 4 | (softwareID & 0x0F)]
        report += parameters.prefix(reportLength - report.count)
        return report + [UInt8](repeating: 0, count: reportLength - report.count)
    }

    enum Reply: Equatable {
        /// The bytes after the function byte.
        case answer([UInt8])
        case error(UInt8)
        /// Mouse movement, another client's reply, or anything too short.
        case unrelated
    }

    static func reply(_ report: [UInt8], to request: [UInt8]) -> Reply {
        guard report.count >= 7, request.count >= 4,
              report[0] == shortReportID || report[0] == longReportID,
              report[1] == directDevice else { return .unrelated }
        let feature = request[2], function = request[3]
        if (report[2] == 0x8F || report[2] == 0xFF) && report[3] == feature && report[4] == function {
            return .error(report[5])
        }
        if report[2] == feature && report[3] == function { return .answer(Array(report[4...])) }
        return .unrelated
    }
}

/// Function 1 of feature 0x19B0: whether the mouse plays haptics, and how strongly.
struct HapticConfiguration: Equatable {
    /// Bit 0 of the first byte. The byte is a bit field: the tested mouse
    /// reports 3 with haptics on, so comparing the whole byte to 1 would
    /// refuse a mouse that is switched on.
    let isEnabled: Bool
    /// 0–100, set in Logi Options+. Daybook never writes it.
    let intensity: UInt8

    init?(payload: [UInt8]) {
        guard payload.count >= 2 else { return nil }
        isEnabled = payload[0] & 1 == 1
        intensity = payload[1]
    }
}

/// Function 0 of feature 0x19B0: which waveforms this mouse can play.
struct HapticCapabilities: Equatable {
    /// Bit n set: waveform n is offered. Bytes 4–7 of the payload, big-endian.
    let waveformMask: UInt32

    init?(payload: [UInt8]) {
        guard payload.count >= 8 else { return nil }
        waveformMask = payload[4...7].reduce(0) { $0 << 8 | UInt32($1) }
    }

    func supports(_ waveform: UInt8) -> Bool {
        waveform < 32 && waveformMask & (1 << UInt32(waveform)) != 0
    }
}

enum MouseHaptics {
    /// Only send a play the mouse will act on: haptics on, a strength above
    /// zero, and a waveform it offers.
    static func playable(configuration: HapticConfiguration, capabilities: HapticCapabilities,
                         waveform: UInt8) -> Bool {
        configuration.isEnabled && configuration.intensity > 0 && capabilities.supports(waveform)
    }

    /// A send that fails usually means the mouse slept and came back as a new
    /// device. Find it again and send once more, so the first pulse after a
    /// return (the away question, as often as not) is not the one lost.
    static func sendRetryingOnce(_ attempt: () -> Bool, reconnect: () -> Bool) -> Bool {
        attempt() || (reconnect() && attempt())
    }
}
