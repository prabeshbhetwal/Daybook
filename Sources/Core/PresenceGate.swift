import Foundation

/// A pure interpretation of the HID idle counter. macOS resets that counter
/// when the machine wakes, so a low value immediately after wake is not, by
/// itself, evidence that a person returned.
enum PresenceObservation {
    case active(since: Date)
    case quiet(seconds: TimeInterval)
}

struct PresenceGate {
    private static let activeThreshold: TimeInterval = 5
    /// After this much quiet, an idle timer that drops with no counted input
    /// behind it is not a person: the quiet is carried across the reset until
    /// the counters move. On 20 November 2026 the timer reset at 11:10:26 with
    /// no key, click or pointer move, hours into an absence, and was taken for
    /// a return. Short, so a timer reset every minute or so is caught too.
    private static let resetNeedsInputAfter: TimeInterval = 10

    private var lastConfirmedActive: Date?
    /// Last instant counted human input (or an explicit unlock/confirm) moved.
    /// Used so periodic `< 10s` uncounted HID resets cannot defeat idle forever
    /// and pre-sleep HID resets cannot hide real idle time.
    private var lastInputMovedAt: Date?
    private var suppressingWakeReset = false
    private var lastPostWakeIdle: TimeInterval?
    /// A drop after a wake with no counted input yet: input landing between the
    /// two reads is counted on the next sample, and that confirms it.
    private var wakeDropAwaitingCount = false
    private var lastInputCount: UInt64?
    private var lastRawIdle: TimeInterval = 0
    /// Quiet carried across idle resets nobody made; nil once input is counted.
    private var carriedQuiet: TimeInterval?

    /// True between a machine wake and independent evidence that a person
    /// returned. Workspace activation notifications obey the same gate as HID
    /// resets; macOS may activate an app while nobody is present.
    var isAwaitingConfirmation: Bool { suppressingWakeReset }

    /// The quiet the latest sample reported; 0 after a person.
    private(set) var latestQuiet: TimeInterval = 0
    /// Minimum quiet before an automatic display sleep or lock backdates the
    /// absence to the last confirmed input. Manual locks (`Cmd+Ctrl+Q`, Apple
    /// menu → Sleep) move input counters or reset HID idle under this threshold.
    static let backdateSleepAfter: TimeInterval = 60
    /// Counted input is being read and none has come since the quiet began.
    /// An app can bring itself to the front with nobody there (an assistant
    /// finishing its task); such an activation is not a return.
    var isQuietWithoutInput: Bool { lastInputCount != nil && latestQuiet >= Self.activeThreshold }

    /// Live read-only check for when the ticker is stopped (e.g. during Step Away)
    /// so `latestQuiet` may still be 0 from before the user stepped away.
    func isQuietWithoutInput(rawIdleSeconds raw: TimeInterval,
                             inputCount: UInt64?,
                             at moment: Date) -> Bool {
        guard let previousCount = lastInputCount else { return false }
        if let inputCount, inputCount != previousCount { return false }
        if latestQuiet >= Self.activeThreshold { return true }
        let idle = max(0, raw)
        let carried = (carriedQuiet ?? 0) + idle
        let sinceInput = (lastInputMovedAt ?? lastConfirmedActive).map { max(0, moment.timeIntervalSince($0)) } ?? 0
        return max(carried, sinceInput) >= Self.activeThreshold
    }

    /// Read-only check when macOS delivers a screen lock or sleep notice: if no
    /// new human input arrived (e.g. an automatic display sleep/lock after the
    /// user walked away) and quiet is at least `backdateSleepAfter`, returns the
    /// honest timestamp of the last input so idle pre-sleep minutes are not
    /// silently counted as focus.
    func quietStartBeforeSystemAway(rawIdleSeconds raw: TimeInterval,
                                    inputCount: UInt64?,
                                    at moment: Date) -> Date? {
        if let inputCount, let previousCount = lastInputCount, inputCount != previousCount {
            return nil
        }
        let idle = max(0, raw)
        var quiet = (carriedQuiet ?? 0) + idle
        if inputCount != nil, lastInputCount != nil,
           let lastInput = lastInputMovedAt ?? lastConfirmedActive {
            quiet = max(quiet, max(0, moment.timeIntervalSince(lastInput)))
        }
        guard quiet >= Self.backdateSleepAfter else { return nil }
        return moment.addingTimeInterval(-quiet)
    }

    /// Snapshots the live input counter when macOS enters lock or sleep so the
    /// click or keystroke that triggered sleep cannot later look like post-wake
    /// human input on the first tick after an unlocked dark wake.
    mutating func noteSystemAwayBegan(inputCount: UInt64?, at moment: Date) {
        guard let inputCount else { return }
        if let previous = lastInputCount, inputCount != previous {
            lastInputMovedAt = moment
        }
        lastInputCount = inputCount
    }

    mutating func noteMachineWake(inputCount: UInt64? = nil) {
        suppressingWakeReset = true
        lastPostWakeIdle = nil
        wakeDropAwaitingCount = false
        if let inputCount { lastInputCount = inputCount }
    }

    /// Cold-launch restoration into an unattended pause (Step Away or idle
    /// pause) starts with no prior tick history. Establishes the live counted-
    /// input baseline and arms presence confirmation so a machine-generated
    /// activation with zero human input cannot bypass the unattended guard.
    mutating func noteRestoredUnattendedPause(inputCount: UInt64?, at moment: Date) {
        suppressingWakeReset = true
        lastPostWakeIdle = nil
        wakeDropAwaitingCount = false
        if let inputCount {
            lastInputCount = inputCount
            if lastInputMovedAt == nil {
                lastInputMovedAt = moment.addingTimeInterval(-Self.activeThreshold)
            }
        }
        latestQuiet = max(latestQuiet, Self.activeThreshold)
    }

    /// The Mac's clock was changed. The quiet so far keeps its length.
    mutating func clockMoved(by delta: TimeInterval) {
        lastConfirmedActive?.addTimeInterval(delta)
        lastInputMovedAt?.addTimeInterval(delta)
    }

    mutating func confirm(at moment: Date) {
        lastConfirmedActive = moment
        lastInputMovedAt = moment
        suppressingWakeReset = false
        lastPostWakeIdle = nil
        wakeDropAwaitingCount = false
        carriedQuiet = nil
        // A confirmed return starts the quiet afresh; the idle reading from
        // before it must not be carried again by the next uncounted reset.
        lastRawIdle = 0
        latestQuiet = 0
    }

    mutating func observe(rawIdleSeconds raw: TimeInterval,
                          at moment: Date,
                          displayAwake: Bool,
                          screenLocked: Bool,
                          inputCount: UInt64? = nil) -> PresenceObservation {
        let observation = read(rawIdleSeconds: raw, at: moment, displayAwake: displayAwake,
                               screenLocked: screenLocked, inputCount: inputCount)
        if case .quiet(let seconds) = observation { latestQuiet = seconds } else { latestQuiet = 0 }
        return observation
    }

    private mutating func read(rawIdleSeconds raw: TimeInterval,
                               at moment: Date,
                               displayAwake: Bool,
                               screenLocked: Bool,
                               inputCount: UInt64?) -> PresenceObservation {
        let idle = max(0, raw)
        let previousCount = lastInputCount
        if let inputCount { lastInputCount = inputCount }
        let hasCounters = inputCount != nil && previousCount != nil
        let counterMoved = hasCounters && inputCount != previousCount
        let inputMoved = !hasCounters || counterMoved
        let before = (carriedQuiet ?? 0) + lastRawIdle
        let prevRawIdle = lastRawIdle
        lastRawIdle = idle
        if inputMoved {
            carriedQuiet = nil
            if counterMoved || lastInputMovedAt == nil {
                lastInputMovedAt = moment.addingTimeInterval(-idle)
            }
        } else if idle + 1 < prevRawIdle {
            let sinceInput = lastInputMovedAt.map { max(0, moment.timeIntervalSince($0)) } ?? 0
            if before >= Self.resetNeedsInputAfter || sinceInput >= Self.resetNeedsInputAfter {
                carriedQuiet = max(before, max(0, sinceInput - idle))
            }
        }
        let quiet = (carriedQuiet ?? 0) + idle

        guard displayAwake, !screenLocked else {
            return .quiet(seconds: quietSeconds(raw: quiet, at: moment))
        }

        if suppressingWakeReset {
            // Counted human input after a wake is direct proof of return even on
            // the first post-wake sample or when raw idle did not drop below
            // the previous sample — provided HID idle is genuinely recent.
            // Synthetic events can increment the counter without resetting HID
            // idle and must never confirm presence or backdate hours into sleep.
            if counterMoved, idle < Self.activeThreshold {
                let since = moment.addingTimeInterval(-idle)
                confirm(at: moment)
                return .active(since: since)
            }
            guard let previous = lastPostWakeIdle else {
                lastPostWakeIdle = idle
                return .quiet(seconds: quietSeconds(raw: quiet, at: moment))
            }
            // A second drop is a person only with input behind it: a display
            // wake or an app declaring activity resets the timer with none.
            // The count may arrive one sample after the drop it explains.
            let dropped = idle < previous
            if dropped, !inputMoved {
                wakeDropAwaitingCount = idle < Self.activeThreshold
            } else if !dropped, idle >= Self.activeThreshold {
                wakeDropAwaitingCount = false
            }
            let confirmedDrop = dropped && (!hasCounters || idle < Self.activeThreshold)
            let confirmedLateCount = wakeDropAwaitingCount && idle < Self.activeThreshold
            guard inputMoved, confirmedDrop || confirmedLateCount else {
                lastPostWakeIdle = idle
                return .quiet(seconds: quietSeconds(raw: quiet, at: moment))
            }
            let since = moment.addingTimeInterval(-idle)
            confirm(at: moment)
            return .active(since: since)
        }

        guard quiet < Self.activeThreshold else {
            return .quiet(seconds: quietSeconds(raw: quiet, at: moment))
        }
        let since = moment.addingTimeInterval(-idle)
        let savedInputMovedAt = lastInputMovedAt
        confirm(at: moment)
        // Preserve the real counted-input timestamp when counters exist and
        // did not move, so repeated <10s uncounted resets still accumulate.
        if hasCounters, !counterMoved, let savedInputMovedAt {
            lastInputMovedAt = savedInputMovedAt
        }
        return .active(since: since)
    }

    private func quietSeconds(raw: TimeInterval, at moment: Date) -> TimeInterval {
        let sinceActive = lastConfirmedActive.map { max(0, moment.timeIntervalSince($0)) } ?? 0
        // A quiet sample (locked, asleep, wake-suppressed, or >= 5s idle) must
        // always stay at or above `activeThreshold` so it never triggers the
        // engine's under-five-second human-return branch.
        return max(raw, sinceActive, Self.activeThreshold)
    }
}
