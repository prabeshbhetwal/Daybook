import Foundation

/// Built-in Pomodoro pacing presets. Pure values and copy; Settings, the
/// popover quick menu and `PomodoroEngine` all read from here.
enum PomodoroPreset: String, Codable, CaseIterable {
    case classic
    case extended
    case sprint
    case custom

    var title: String {
        switch self {
        case .classic: return "Classic"
        case .extended: return "Extended"
        case .sprint: return "Short sprint"
        case .custom: return "Custom"
        }
    }

    var pickerTitle: String {
        switch self {
        case .classic: return "Classic · 25/5"
        case .extended: return "Extended · 50/10"
        case .sprint: return "Short sprint · 15/3"
        case .custom: return "Custom"
        }
    }

    /// Plain summary of the cadence, shown beneath the preset picker in Settings.
    var summaryNote: String {
        switch self {
        case .classic: return "25 minutes of focus, 5-minute breaks, 15-minute long break every 4 rounds."
        case .extended: return "50 minutes of focus, 10-minute breaks, 20-minute long break every 4 rounds."
        case .sprint: return "15 minutes of focus, 3-minute breaks, 10-minute long break every 4 rounds."
        case .custom: return "Your own work, break and long-break lengths, set below."
        }
    }
}

/// User-defined minutes for the Custom Pomodoro preset.
struct PomodoroCustomConfig: Codable, Equatable {
    var workMinutes: Int = 25
    var shortBreakMinutes: Int = 5
    /// Every this many completed rounds uses the long break; nil disables long breaks.
    var longBreakEvery: Int? = 4
    var longBreakMinutes: Int = 15

    func clamped() -> PomodoroCustomConfig {
        let work = min(max(workMinutes, 1), 180)
        let shortBreak = min(max(shortBreakMinutes, 1), 30)
        let every = longBreakEvery.map { min(max($0, 2), 8) }
        let longBreak = min(max(longBreakMinutes, max(shortBreak, 5)), 60)
        return PomodoroCustomConfig(workMinutes: work,
                                    shortBreakMinutes: shortBreak,
                                    longBreakEvery: every,
                                    longBreakMinutes: longBreak)
    }
}

/// Whether Pomodoro keeps cycling after a break or stops after one work block.
enum PomodoroCycleMode: String, Codable, CaseIterable {
    case repeating
    case singleBlock

    var title: String {
        switch self {
        case .repeating: return "Repeating rounds"
        case .singleBlock: return "Single block"
        }
    }

    /// Compact form for narrow surfaces such as the menu-bar popover row.
    var shortTitle: String {
        switch self {
        case .repeating: return "Repeating"
        case .singleBlock: return "Single"
        }
    }
}

/// Resolved Pomodoro durations in seconds for one run.
struct PomodoroConfig: Codable, Equatable {
    let preset: PomodoroPreset
    let workLength: TimeInterval
    let shortBreakLength: TimeInterval
    let longBreakEvery: Int?
    let longBreakLength: TimeInterval?
    let cycleMode: PomodoroCycleMode

    static let extensionStep: TimeInterval = 300

    init(preset: PomodoroPreset,
         workLength: TimeInterval,
         shortBreakLength: TimeInterval,
         longBreakEvery: Int?,
         longBreakLength: TimeInterval?,
         cycleMode: PomodoroCycleMode = .repeating) {
        self.preset = preset
        let safeWork = workLength.isFinite ? workLength : 1_500
        let safeShort = shortBreakLength.isFinite ? shortBreakLength : 300
        self.workLength = min(max(safeWork, 60), BreakLength.maximum)
        self.shortBreakLength = min(max(safeShort, 60), BreakLength.maximum)
        self.longBreakEvery = longBreakEvery.map { min(max($0, 2), 8) }
        if self.longBreakEvery != nil, let rawLong = longBreakLength {
            let safeLong = rawLong.isFinite ? rawLong : self.shortBreakLength
            self.longBreakLength = min(max(safeLong, self.shortBreakLength), BreakLength.maximum)
        } else {
            self.longBreakLength = nil
        }
        self.cycleMode = cycleMode
    }

    init(preset: PomodoroPreset,
         custom: PomodoroCustomConfig = PomodoroCustomConfig(),
         cycleMode: PomodoroCycleMode = .repeating) {
        switch preset {
        case .classic:
            self.init(preset: .classic, workLength: 1_500, shortBreakLength: 300,
                      longBreakEvery: 4, longBreakLength: 900, cycleMode: cycleMode)
        case .extended:
            self.init(preset: .extended, workLength: 3_000, shortBreakLength: 600,
                      longBreakEvery: 4, longBreakLength: 1_200, cycleMode: cycleMode)
        case .sprint:
            self.init(preset: .sprint, workLength: 900, shortBreakLength: 180,
                      longBreakEvery: 4, longBreakLength: 600, cycleMode: cycleMode)
        case .custom:
            let c = custom.clamped()
            self.init(preset: .custom,
                      workLength: TimeInterval(c.workMinutes * 60),
                      shortBreakLength: TimeInterval(c.shortBreakMinutes * 60),
                      longBreakEvery: c.longBreakEvery,
                      longBreakLength: c.longBreakEvery == nil ? nil : TimeInterval(c.longBreakMinutes * 60),
                      cycleMode: cycleMode)
        }
    }

    func isLongBreak(forRound round: Int) -> Bool {
        guard cycleMode == .repeating, let every = longBreakEvery, longBreakLength != nil else { return false }
        return round >= every
    }

    func breakLength(forRound round: Int) -> TimeInterval {
        isLongBreak(forRound: round) ? (longBreakLength ?? shortBreakLength) : shortBreakLength
    }

    /// Rejects non-finite or out-of-range decoded values (e.g. `1e300` or `NaN`
    /// from hand-edited JSON) so downstream integer rounding can never trap.
    var isCredible: Bool {
        guard workLength.isFinite, (60...BreakLength.maximum + 1).contains(workLength),
              shortBreakLength.isFinite, (60...BreakLength.maximum + 1).contains(shortBreakLength) else {
            return false
        }
        if let every = longBreakEvery, !(2...8).contains(every) { return false }
        if let longLength = longBreakLength {
            guard longLength.isFinite, (60...BreakLength.maximum + 1).contains(longLength) else { return false }
        }
        return true
    }

    /// Bounded whole minutes (>= 1), safe against NaN / Infinity / 1e300.
    static func wholeMinutes(_ seconds: TimeInterval) -> Int {
        guard seconds.isFinite else { return 1 }
        let clamped = min(max(seconds, 0), BreakLength.maximum)
        return max(1, Int((clamped / 60).rounded()))
    }

    var shortLabel: String {
        let workMin = Self.wholeMinutes(workLength)
        let breakMin = Self.wholeMinutes(shortBreakLength)
        return "\(preset.title) · \(workMin)/\(breakMin)"
    }
}

// MARK: - User Preferences

/// How Pomodoro and the ongoing focus session share the menu bar.
enum PomodoroMenuBarMode: String, Codable, CaseIterable {
    case pomodoroOnly
    case pomodoroLeftSessionRight
    case sessionLeftPomodoroRight
    case sessionOnly

    var title: String {
        switch self {
        case .pomodoroOnly: return "Pomodoro only"
        case .pomodoroLeftSessionRight: return "Pomodoro · Session"
        case .sessionLeftPomodoroRight: return "Session · Pomodoro"
        case .sessionOnly: return "Session only"
        }
    }

    var showsPomodoro: Bool { self != .sessionOnly }
    var showsSession: Bool { self != .pomodoroOnly }
}

/// Precision of the Pomodoro countdown in the menu bar and pills.
enum PomodoroMenuBarFormat: String, Codable, CaseIterable {
    case minutesAndSeconds
    case calmMinutes

    var title: String {
        switch self {
        case .minutesAndSeconds: return "24:35"
        case .calmMinutes: return "25m"
        }
    }
}

/// What icon the menu bar draws while Pomodoro is active.
enum PomodoroMenuBarIcon: String, Codable, CaseIterable {
    case goalRingAndTimerMark
    case depletingPomodoroRing

    var title: String {
        switch self {
        case .goalRingAndTimerMark: return "Goal ring + timer"
        case .depletingPomodoroRing: return "Pomodoro ring"
        }
    }
}

/// What the countdown displays after reaching 0:00 when auto-start breaks is off.
enum PomodoroOvertimeDisplay: String, Codable, CaseIterable {
    case countUp
    case holdAtZero

    var title: String {
        switch self {
        case .countUp: return "Count overtime (+1m)"
        case .holdAtZero: return "Hold at 00:00"
        }
    }
}

/// What starting Pomodoro does when no focus session is currently running.
enum PomodoroIdleStartBehavior: String, Codable, CaseIterable {
    case startFocusSession
    case standalone
    case requireRunningSession

    var title: String {
        switch self {
        case .startFocusSession: return "Start a focus session"
        case .standalone: return "Run standalone"
        case .requireRunningSession: return "Only during a session"
        }
    }
}

/// What happens to an attached Pomodoro when the focus session explicitly stops.
enum PomodoroOnSessionStop: String, Codable, CaseIterable {
    case endPomodoro
    case continueStandalone

    var title: String {
        switch self {
        case .endPomodoro: return "End Pomodoro"
        case .continueStandalone: return "Keep Pomodoro running"
        }
    }
}

/// Whether Pomodoro freezes with session pauses or runs on an independent wall clock.
enum PomodoroPauseBehavior: String, Codable, CaseIterable {
    case pauseWithSession
    case independentWallClock

    var title: String {
        switch self {
        case .pauseWithSession: return "Pause with session"
        case .independentWallClock: return "Keep ticking"
        }
    }
}

/// How a session-linked Pomodoro handles answers to "What happened while you were away?".
enum PomodoroAwayBehavior: String, Codable, CaseIterable {
    case followSessionHonestly
    case excludeAwayAutoResume
    case requireManualResume

    var title: String {
        switch self {
        case .followSessionHonestly: return "Follow your answer"
        case .excludeAwayAutoResume: return "Exclude away, resume"
        case .requireManualResume: return "Wait to resume"
        }
    }
}

/// How a session-linked Pomodoro behaves while the session is handed off to an AI agent.
enum PomodoroHandOffBehavior: String, Codable, CaseIterable {
    case pauseWhileHandedOff
    case keepTicking

    var title: String {
        switch self {
        case .pauseWhileHandedOff: return "Pause while handed off"
        case .keepTicking: return "Keep ticking"
        }
    }
}

/// How Daybook's passive Break Reminders behave while an active Pomodoro is running.
enum PomodoroBreakReminderPolicy: String, Codable, CaseIterable {
    case muteMainRhythm
    case muteAll
    case keepRunning

    var title: String {
        switch self {
        case .muteMainRhythm: return "Mute main rhythm"
        case .muteAll: return "Mute all reminders"
        case .keepRunning: return "Keep running"
        }
    }
}

// MARK: - Countdown Formatting

/// Pure countdown text shared by the menu bar, popover, chrome pill and VoiceOver
/// so no two surfaces ever disagree on rounding or wording.
enum PomodoroCountdown {
    private static func boundedNonNegative(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite else { return 0 }
        return min(max(seconds, 0), BreakLength.maximum)
    }

    private static func boundedSigned(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite else { return 0 }
        return min(max(seconds, -BreakLength.maximum), BreakLength.maximum)
    }

    private static func pad2(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    /// Live `MM:SS` (or `H:MM:SS` at an hour or above) from whole seconds.
    static func clockString(wholeSeconds: Int) -> String {
        let clamped = max(0, wholeSeconds)
        let hours = clamped / 3_600
        let minutes = (clamped % 3_600) / 60
        let seconds = clamped % 60
        if hours > 0 {
            return "\(hours):\(pad2(minutes)):\(pad2(seconds))"
        }
        return "\(pad2(minutes)):\(pad2(seconds))"
    }

    /// Menu-bar and compact pill text for an active work countdown.
    static func workText(remaining unchecked: TimeInterval, format: PomodoroMenuBarFormat) -> String {
        let remaining = boundedNonNegative(unchecked)
        switch format {
        case .minutesAndSeconds:
            return clockString(wholeSeconds: Int(ceil(remaining)))
        case .calmMinutes:
            if remaining > 60 { return "\(Int(ceil(remaining / 60)))m" }
            if remaining > 0 { return "\(Int(ceil(remaining)))s" }
            return "0s"
        }
    }

    /// Menu-bar and pill text once the work block reached 0:00 and waits in overtime.
    static func overtimeText(overtime unchecked: TimeInterval,
                             display: PomodoroOvertimeDisplay,
                             format: PomodoroMenuBarFormat) -> String {
        let overtime = boundedNonNegative(unchecked)
        switch display {
        case .holdAtZero:
            return format == .minutesAndSeconds ? "00:00" : "Done"
        case .countUp:
            if overtime < 60 { return "Over" }
            return "+\(Int(overtime / 60))m"
        }
    }

    /// Menu-bar text during a Pomodoro-linked break.
    static func breakText(remaining unchecked: TimeInterval, format: PomodoroMenuBarFormat) -> String {
        let remaining = boundedSigned(unchecked)
        switch format {
        case .minutesAndSeconds:
            if remaining > 0 {
                return clockString(wholeSeconds: Int(ceil(remaining)))
            }
            if remaining > -60 { return "Over" }
            return "+\(Int(-remaining / 60))m"
        case .calmMinutes:
            if remaining > 60 { return "\(Int(ceil(remaining / 60)))m" }
            if remaining > 0 { return "\(Int(ceil(remaining)))s" }
            if remaining > -60 { return "Over" }
            return "+\(Int(-remaining / 60))m"
        }
    }

    /// Popover card headline figure.
    static func cardText(phase: PomodoroPhase,
                         remaining: TimeInterval,
                         overtime: TimeInterval,
                         format: PomodoroMenuBarFormat,
                         overtimeDisplay: PomodoroOvertimeDisplay) -> String {
        switch phase {
        case .working:
            return workText(remaining: remaining, format: format)
        case .workOvertime:
            let ot = boundedNonNegative(overtime)
            switch overtimeDisplay {
            case .holdAtZero:
                return format == .minutesAndSeconds ? "00:00" : "Done"
            case .countUp:
                if ot < 60 { return "Round complete" }
                return "+\(Int(ot / 60))m over"
            }
        case .onBreak:
            return "On break"
        case .awaitingNextRound:
            return "Ready"
        }
    }

    /// Whole-minute VoiceOver label for a work block so speech never stutters each second.
    static func spokenWork(remaining unchecked: TimeInterval) -> String {
        let remaining = boundedNonNegative(unchecked)
        if remaining > 60 {
            let minutes = Int(ceil(remaining / 60))
            return minutes == 1 ? "1 minute left" : "\(minutes) minutes left"
        }
        if remaining > 0 { return "under a minute left" }
        return "Pomodoro complete"
    }

    /// Whole-minute VoiceOver label for overtime.
    static func spokenOvertime(overtime unchecked: TimeInterval) -> String {
        let overtime = boundedNonNegative(unchecked)
        if overtime < 60 { return "Pomodoro complete" }
        let minutes = Int(overtime / 60)
        return minutes == 1 ? "Pomodoro over by 1 minute" : "Pomodoro over by \(minutes) minutes"
    }
}
