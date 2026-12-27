import Foundation

/// Phase of an active Pomodoro run.
enum PomodoroPhase: Codable, Equatable {
    case working
    case workOvertime
    case onBreak(isLong: Bool)
    case awaitingNextRound
}

/// Why a Pomodoro work or overtime clock is currently paused.
enum PomodoroPauseReason: String, Codable, Equatable {
    case manual
    case sessionPaused
    case systemAbsent
}

/// One closed pause span during the current round (covering both `.working`
/// and `.workOvertime`). Keeping exact spans lets `"I was working"` credit a
/// specific away interval back without corrupting earlier pauses.
struct PomodoroPauseSpan: Codable, Equatable {
    let start: Date
    let end: Date
    let reason: PomodoroPauseReason
    var awayRange: DateInterval?

    var isCredible: Bool {
        guard start.timeIntervalSinceReferenceDate.isFinite,
              end.timeIntervalSinceReferenceDate.isFinite,
              end >= start else { return false }
        if let awayRange {
            guard awayRange.start.timeIntervalSinceReferenceDate.isFinite,
                  awayRange.end.timeIntervalSinceReferenceDate.isFinite,
                  awayRange.end >= awayRange.start else { return false }
        }
        return true
    }
}

/// Persisted snapshot of an active Pomodoro run. Restored cleanly across app
/// relaunches without touching `SessionEngine`'s snapshot.
struct ActivePomodoro: Codable, Equatable {
    let id: UUID
    let config: PomodoroConfig
    /// 1-based round inside the current long-break cycle.
    var round: Int
    /// Total rounds completed in this Pomodoro run.
    var completedRounds: Int
    var phase: PomodoroPhase
    var phaseStartedAt: Date
    /// Target work duration for the current round (may increase via "+5 min").
    var targetDuration: TimeInterval
    /// Closed pause spans during the current round.
    var pausedSpans: [PomodoroPauseSpan]
    /// Non-nil while the current work/overtime clock is frozen.
    var pauseStart: Date?
    var pauseReason: PomodoroPauseReason?
    /// When `.working` first reached 0:00.
    var workReachedZeroAt: Date?
    /// Whether the work-complete HUD/sound has already fired for this block.
    var workDoneNoticed: Bool
    /// Session thread attached while layered on a session; nil when standalone.
    var attachedThreadID: UUID?
    /// ID of the `ActiveBreak` currently serving `.onBreak`.
    var linkedBreakID: UUID?
    /// True when started standalone or detached after the session stopped.
    var isStandalone: Bool
    /// Log entry ID created when this round reached `.workOvertime`, updated on
    /// `+5 min` or exit so one round is never logged twice.
    var currentRoundEntryID: UUID?
    /// Last persist / heartbeat timestamp, used on relaunch to bank closed-app gaps.
    var savedAt: Date

    var isPaused: Bool { pauseStart != nil }

    var isNextBreakLong: Bool { config.isLongBreak(forRound: round) }

    var nextBreakLength: TimeInterval { config.breakLength(forRound: round) }

    var breakLabel: String {
        isNextBreakLong ? "Long Pomodoro break" : "Pomodoro break"
    }

    var roundBadge: String {
        switch config.cycleMode {
        case .singleBlock:
            return "Single block"
        case .repeating:
            if let every = config.longBreakEvery {
                return "Round \(round) of \(every)"
            }
            return "Round \(round)"
        }
    }

    var compactRoundBadge: String {
        switch config.cycleMode {
        case .singleBlock:
            return "1/1"
        case .repeating:
            if let every = config.longBreakEvery {
                return "\(round)/\(every)"
            }
            return "#\(round)"
        }
    }

    /// Rejects non-finite dates, impossible durations, extreme round counters,
    /// or malformed spans/config so a damaged snapshot can never trap launch or render.
    var isCredible: Bool {
        guard config.isCredible,
              phaseStartedAt.timeIntervalSinceReferenceDate.isFinite,
              savedAt.timeIntervalSinceReferenceDate.isFinite,
              targetDuration.isFinite,
              (1...BreakLength.maximum + 1).contains(targetDuration),
              (1...10_000).contains(round),
              (0...100_000).contains(completedRounds),
              pausedSpans.allSatisfy(\.isCredible) else { return false }
        if let pauseStart, !pauseStart.timeIntervalSinceReferenceDate.isFinite { return false }
        if let workReachedZeroAt, !workReachedZeroAt.timeIntervalSinceReferenceDate.isFinite { return false }
        return true
    }

    /// Total paused seconds inside `[interval.start, interval.end]`, merging
    /// overlapping spans so no paused second is ever subtracted twice.
    func pausedSeconds(in interval: DateInterval, openNow moment: Date) -> TimeInterval {
        guard interval.duration > 0 else { return 0 }
        var clipped: [(Date, Date)] = []
        clipped.reserveCapacity(pausedSpans.count + 1)
        for span in pausedSpans {
            let low = max(interval.start, span.start)
            let high = min(interval.end, span.end)
            if high > low { clipped.append((low, high)) }
        }
        if let pauseStart {
            let low = max(interval.start, pauseStart)
            let high = min(interval.end, max(pauseStart, moment))
            if high > low { clipped.append((low, high)) }
        }
        guard !clipped.isEmpty else { return 0 }
        clipped.sort { $0.0 < $1.0 }
        var total: TimeInterval = 0
        var curStart = clipped[0].0
        var curEnd = clipped[0].1
        for (s, e) in clipped.dropFirst() {
            if s <= curEnd {
                if e > curEnd { curEnd = e }
            } else {
                total += curEnd.timeIntervalSince(curStart)
                curStart = s
                curEnd = e
            }
        }
        total += curEnd.timeIntervalSince(curStart)
        return total
    }

    /// Active work seconds accumulated in the current round (covers `.working`
    /// and `.workOvertime`, excluding all closed and open pauses).
    func elapsedWork(at moment: Date) -> TimeInterval {
        guard moment > phaseStartedAt else { return 0 }
        let span = DateInterval(start: phaseStartedAt, end: moment)
        let paused = pausedSeconds(in: span, openNow: moment)
        return max(0, span.duration - paused)
    }

    /// The most work one round is logged with: a round left open in overtime
    /// after its card was missed takes one more work length and no more.
    var longestLoggedWork: TimeInterval { targetDuration + config.workLength }

    /// When the round's work first came to `seconds`, no later than `moment`.
    func instant(ofWork seconds: TimeInterval, by moment: Date) -> Date {
        var at = phaseStartedAt.addingTimeInterval(seconds)
        var edge = phaseStartedAt
        var pauses = pausedSpans.map { ($0.start, $0.end) }
        if let pauseStart { pauses.append((pauseStart, max(pauseStart, moment))) }
        for (start, end) in pauses.sorted(by: { $0.0 < $1.0 }) {
            let low = max(start, edge)
            guard end > low, low < at else { continue }
            at = at.addingTimeInterval(end.timeIntervalSince(low))
            edge = end
        }
        return min(at, moment)
    }

    /// Remaining seconds in `.working`; 0 in other phases.
    func remaining(at moment: Date) -> TimeInterval {
        guard phase == .working else { return 0 }
        return max(0, targetDuration - elapsedWork(at: moment))
    }

    /// Active work seconds past `targetDuration` while waiting in `.workOvertime`.
    func overtime(at moment: Date) -> TimeInterval {
        guard phase == .workOvertime else { return 0 }
        return max(0, elapsedWork(at: moment) - targetDuration)
    }

    /// Remaining fraction `0…1` for the depleting Pomodoro menu bar ring.
    func remainingShare(at moment: Date) -> Double {
        guard phase == .working, targetDuration > 0 else { return 0 }
        return min(1, max(0, remaining(at: moment) / targetDuration))
    }

    /// Completion fraction `0…1` for progress hairlines.
    func progressShare(at moment: Date) -> Double {
        switch phase {
        case .working:
            guard targetDuration > 0 else { return 0 }
            return min(1, max(0, elapsedWork(at: moment) / targetDuration))
        case .workOvertime:
            return 1
        case .onBreak, .awaitingNextRound:
            return 0
        }
    }
}

/// Exact Pomodoro state captured immediately before an away decision is
/// applied, allowing `Undo` to roll back credited work, overtime transitions,
/// round resets, and `PomodoroLog` mutations cleanly.
struct PomodoroAwayUndoSnapshot: Equatable {
    let decisionID: UUID
    let awayRange: DateInterval?
    let appliedAt: Date
    let activeBefore: ActivePomodoro
    let endedActiveOnDecision: Bool
    let activeAfterRound: Int?
    let logEntryBefore: PomodoroRoundEntry?
    let createdLogEntryIDs: [UUID]
}

/// Pure, headless Core state machine for Daybook's Pomodoro layer.
/// Injects its clock (`now`) and persists independently of `SessionEngine`.
final class PomodoroEngine {
    private let store: PersistenceStore
    private let log: PomodoroLog?
    private let now: () -> Date

    private(set) var active: ActivePomodoro?

    init(store: PersistenceStore,
         log: PomodoroLog? = nil,
         now: @escaping () -> Date = Date.init) {
        self.store = store
        self.log = log
        self.now = now
    }

    // MARK: - Lifecycle

    /// Begins a new Pomodoro run (round 1 in `.working`).
    /// No-op if a Pomodoro is already running outside `.awaitingNextRound`.
    @discardableResult
    func start(config: PomodoroConfig,
               attachedThreadID: UUID?,
               isStandalone: Bool,
               initiallyPausedReason: PomodoroPauseReason? = nil,
               initiallyPausedAt: Date? = nil) -> Bool {
        if let existing = active, existing.phase != .awaitingNextRound {
            return false
        }
        let moment = now()
        let pauseAt = initiallyPausedReason != nil ? min(initiallyPausedAt ?? moment, moment) : nil
        active = ActivePomodoro(
            id: UUID(),
            config: config,
            round: 1,
            completedRounds: 0,
            phase: .working,
            phaseStartedAt: moment,
            targetDuration: config.workLength,
            pausedSpans: [],
            pauseStart: pauseAt,
            pauseReason: initiallyPausedReason,
            workReachedZeroAt: nil,
            workDoneNoticed: false,
            attachedThreadID: isStandalone ? nil : attachedThreadID,
            linkedBreakID: nil,
            isStandalone: isStandalone,
            currentRoundEntryID: nil,
            savedAt: moment
        )
        persist()
        return true
    }

    /// Evaluates the current clock once per second. Returns `true` on the tick
    /// that transitions `.working` → `.workOvertime`.
    @discardableResult
    func tick() -> Bool {
        guard var current = active, current.phase == .working, current.pauseStart == nil else {
            return false
        }
        let moment = now()
        guard current.remaining(at: moment) <= 0 else { return false }
        return transitionWorkingToOvertime(&current, at: moment)
    }

    /// Freezes the active work or overtime clock. `.manual` upgrades automatic
    /// pauses; automatic pauses never overwrite `.manual`. Never backdates past
    /// an earlier closed pause span.
    func pause(reason: PomodoroPauseReason, at timestamp: Date? = nil) {
        guard var current = active else { return }
        guard current.phase == .working || current.phase == .workOvertime else { return }
        let moment = now()
        let floor = max(current.phaseStartedAt, current.pausedSpans.map(\.end).max() ?? current.phaseStartedAt)
        let clampedAt = min(max(timestamp ?? moment, floor), moment)
        if let existingReason = current.pauseReason, current.pauseStart != nil {
            if reason == .manual && existingReason != .manual {
                current.pauseReason = .manual
                current.savedAt = moment
                active = current
                persist()
            }
            return
        }
        current.pauseStart = clampedAt
        current.pauseReason = reason
        reopenRoundLeftEarly(&current, at: moment)
        current.savedAt = moment
        active = current
        persist()
    }

    /// Resumes from a pause. `.manual` resumes any pause; automatic reasons
    /// only lift their own pause (never overriding a manual pause).
    func resume(for reason: PomodoroPauseReason,
                at timestamp: Date? = nil,
                awayRange: DateInterval? = nil) {
        guard var current = active,
              let start = current.pauseStart,
              let currentReason = current.pauseReason else { return }
        guard reason == .manual || currentReason == reason else { return }
        let moment = now()
        let end = max(start, min(timestamp ?? moment, moment))
        if end > start {
            current.pausedSpans.append(PomodoroPauseSpan(start: start, end: end,
                                                         reason: currentReason,
                                                         awayRange: awayRange))
        }
        current.pauseStart = nil
        current.pauseReason = nil
        current.savedAt = moment
        active = current
        persist()
    }

    /// Upgrades an automatic pause to `.manual` (used by `.requireManualResume`
    /// so resuming the session after an away prompt does not auto-resume Pomodoro).
    func upgradePauseToManual() {
        guard var current = active, current.pauseStart != nil else { return }
        current.pauseReason = .manual
        current.savedAt = now()
        active = current
        persist()
    }

    /// Retroactively credits an away interval back into the Pomodoro countdown
    /// (used when `awayBehavior == .followSessionHonestly` and user picks
    /// `"I was working"` / `.mergeTime`). Never strips explicit `.manual` pauses.
    /// Returns `true` if crediting completed the work block into `.workOvertime`.
    @discardableResult
    func creditAwayRange(_ range: DateInterval) -> Bool {
        guard var current = active,
              current.phase == .working || current.phase == .workOvertime else { return false }
        let moment = now()
        // If still paused automatically for this away, close out only the non-credited tail if any.
        if let start = current.pauseStart,
           let reason = current.pauseReason,
           reason != .manual {
            let full = DateInterval(start: start, end: max(start, moment))
            current.pauseStart = nil
            current.pauseReason = nil
            if full.duration > 0 {
                current.pausedSpans.append(PomodoroPauseSpan(start: full.start, end: full.end,
                                                             reason: reason, awayRange: range))
            }
        }
        var updated: [PomodoroPauseSpan] = []
        for span in current.pausedSpans {
            if span.reason == .manual {
                updated.append(span)
                continue
            }
            // Subtract `range` from this automatic pause span.
            if span.end <= range.start || span.start >= range.end {
                updated.append(span)
            } else {
                if span.start < range.start {
                    updated.append(PomodoroPauseSpan(start: span.start, end: range.start,
                                                     reason: span.reason, awayRange: nil))
                }
                if span.end > range.end {
                    updated.append(PomodoroPauseSpan(start: range.end, end: span.end,
                                                     reason: span.reason, awayRange: nil))
                }
            }
        }
        current.pausedSpans = updated
        current.savedAt = moment
        active = current
        if current.phase == .working, current.pauseStart == nil, current.remaining(at: moment) <= 0 {
            return transitionWorkingToOvertime(&current, at: moment)
        }
        persist()
        return false
    }

    /// Resets or advances the current work round after an away prompt answered
    /// `"It was a break"` whose duration was at least a Pomodoro short break.
    /// Finalises the round at the pause/absence start (never across the break into
    /// the successor stretch), finishes a completed single block cleanly, advances
    /// `round` when completing `.workOvertime`, and respects `autoStartNext`.
    func resetCurrentRoundAfterAwayBreak(awayDuration: TimeInterval,
                                         awayStart: Date? = nil,
                                         autoStartNext: Bool = true) {
        guard var current = active,
              current.phase == .working || current.phase == .workOvertime else { return }
        let moment = now()
        let wasWorkOvertime = current.phase == .workOvertime
        let rawEnd = [current.pauseStart, awayStart].compactMap { $0 }.min() ?? moment
        let endAt = min(moment, max(current.phaseStartedAt, rawEnd))
        finaliseRoundIfNeeded(current, at: endAt, outcomeIfWorking: .stoppedEarly)

        if wasWorkOvertime, current.config.cycleMode == .singleBlock {
            active = nil
            persist()
            return
        }

        if let longLen = current.config.longBreakLength, awayDuration >= longLen {
            current.round = 1
        } else if wasWorkOvertime {
            current.round = current.isNextBreakLong ? 1 : min(current.round + 1, 10_000)
        }

        if wasWorkOvertime, !autoStartNext {
            current.phase = .awaitingNextRound
            current.phaseStartedAt = moment
            current.pausedSpans = []
            current.pauseStart = nil
            current.pauseReason = nil
            current.workReachedZeroAt = nil
            current.workDoneNoticed = false
            current.currentRoundEntryID = nil
            current.savedAt = moment
            active = current
            persist()
            return
        }

        beginWorkRound(&current, at: moment)
    }

    /// Rolls back a Pomodoro change produced by an away decision when the user
    /// clicks Undo. Removes any log entry created by that decision, restores an
    /// updated entry to its prior values, and — when `restoreActive` is true and
    /// the same Pomodoro run is still in place — restores the pre-decision clock
    /// with the away interval paused cleanly.
    func rollbackAwayDecision(_ snapshot: PomodoroAwayUndoSnapshot, restoreActive: Bool) {
        for createdID in snapshot.createdLogEntryIDs {
            log?.remove(id: createdID)
        }
        if let beforeEntry = snapshot.logEntryBefore {
            log?.record(beforeEntry)
        }
        guard restoreActive else { return }
        let canRestore: Bool
        if snapshot.endedActiveOnDecision {
            canRestore = (active == nil)
        } else if let current = active, current.id == snapshot.activeBefore.id {
            if case .onBreak = current.phase {
                canRestore = false
            } else {
                canRestore = (snapshot.activeAfterRound == nil || current.round == snapshot.activeAfterRound)
            }
        } else {
            canRestore = false
        }
        guard canRestore else {
            if var current = active,
               current.id == snapshot.activeBefore.id,
               !snapshot.createdLogEntryIDs.isEmpty,
               current.completedRounds > snapshot.activeBefore.completedRounds {
                current.completedRounds = snapshot.activeBefore.completedRounds
                current.savedAt = now()
                active = current
                persist()
            }
            return
        }
        var restored = snapshot.activeBefore
        let moment = now()
        if let pauseStart = restored.pauseStart,
           let reason = restored.pauseReason,
           reason != .manual {
            let pauseEnd = max(pauseStart, min(snapshot.appliedAt, moment))
            if pauseEnd > pauseStart {
                restored.pausedSpans.append(PomodoroPauseSpan(start: pauseStart,
                                                              end: pauseEnd,
                                                              reason: reason,
                                                              awayRange: snapshot.awayRange))
            }
            restored.pauseStart = nil
            restored.pauseReason = nil
        }
        restored.savedAt = moment
        active = restored
        persist()
    }

    /// Adds time (`+5 min` by default) to the active work block. In overtime,
    /// gives `seconds` full minutes from now and re-arms the completion alert.
    @discardableResult
    func extendWork(by seconds: TimeInterval = PomodoroConfig.extensionStep) -> Bool {
        guard var current = active, seconds.isFinite, seconds > 0 else { return false }
        guard current.phase == .working || current.phase == .workOvertime else { return false }
        let moment = now()
        if current.phase == .workOvertime {
            let worked = current.elapsedWork(at: moment)
            let nextTarget = min(worked + seconds, BreakLength.maximum)
            guard nextTarget > worked else { return false }
            current.targetDuration = nextTarget
            current.phase = .working
            current.workReachedZeroAt = nil
            current.workDoneNoticed = false
        } else {
            let nextTarget = min(current.targetDuration + seconds, BreakLength.maximum)
            guard nextTarget > current.targetDuration else { return false }
            current.targetDuration = nextTarget
            current.workDoneNoticed = false
        }
        current.savedAt = moment
        active = current
        persist()
        return true
    }

    func markWorkDoneNoticed() {
        guard var current = active, !current.workDoneNoticed else { return }
        current.workDoneNoticed = true
        current.savedAt = now()
        active = current
        persist()
    }

    /// Moves `.working` or `.workOvertime` into `.onBreak`, linked to `breakID`.
    func enterBreak(breakID: UUID, isLong: Bool) {
        guard var current = active,
              current.phase == .working || current.phase == .workOvertime else { return }
        let moment = now()
        finaliseRoundIfNeeded(current, at: moment, outcomeIfWorking: .stoppedEarly)
        current.phase = .onBreak(isLong: isLong)
        current.phaseStartedAt = moment
        current.pausedSpans = []
        current.pauseStart = nil
        current.pauseReason = nil
        current.workReachedZeroAt = nil
        current.workDoneNoticed = false
        current.linkedBreakID = breakID
        current.currentRoundEntryID = nil
        current.savedAt = moment
        active = current
        persist()
    }

    /// Handles the end of a Daybook break. Reacts only when `breakID` matches
    /// `linkedBreakID` during `.onBreak`.
    func handleBreakEnded(breakID: UUID, byPerson: Bool, autoStartNext: Bool) {
        guard var current = active,
              case .onBreak(let isLong) = current.phase,
              current.linkedBreakID == breakID else { return }
        let moment = now()
        current.linkedBreakID = nil
        // Never auto-start a new round unattended after a cap-expired break,
        // and finish cleanly after a single-block run.
        guard byPerson, current.config.cycleMode == .repeating else {
            active = nil
            persist()
            return
        }
        current.round = isLong ? 1 : min(current.round + 1, 10_000)
        if autoStartNext {
            beginWorkRound(&current, at: moment)
        } else {
            current.phase = .awaitingNextRound
            current.phaseStartedAt = moment
            current.pausedSpans = []
            current.pauseStart = nil
            current.pauseReason = nil
            current.workReachedZeroAt = nil
            current.workDoneNoticed = false
            current.currentRoundEntryID = nil
            current.savedAt = moment
            active = current
            persist()
        }
    }

    /// Skips the break from `.workOvertime` (or after cancelling `.onBreak`) and
    /// moves immediately into the next work round (or ends if single-block).
    func skipBreakAndStartNextRound() {
        guard var current = active, current.phase != .awaitingNextRound else { return }
        let moment = now()
        if current.phase == .workOvertime {
            finaliseRoundIfNeeded(current, at: moment, outcomeIfWorking: .skipped)
        } else if current.phase == .working {
            finaliseRoundIfNeeded(current, at: moment, outcomeIfWorking: .skipped)
        }
        guard current.config.cycleMode == .repeating else {
            active = nil
            persist()
            return
        }
        let wasLong: Bool
        if case .onBreak(let isLong) = current.phase {
            wasLong = isLong
        } else {
            wasLong = current.isNextBreakLong
        }
        current.linkedBreakID = nil
        current.round = wasLong ? 1 : min(current.round + 1, 10_000)
        beginWorkRound(&current, at: moment)
    }

    /// Begins the waiting next work round from `.awaitingNextRound`.
    func startNextRound() {
        guard var current = active, current.phase == .awaitingNextRound else { return }
        beginWorkRound(&current, at: now())
    }

    /// Follows a session switch without interrupting or resetting the countdown.
    func rebindAttachedSession(threadID: UUID?) {
        guard var current = active, !current.isStandalone else { return }
        guard current.attachedThreadID != threadID else { return }
        current.attachedThreadID = threadID
        current.savedAt = now()
        active = current
        persist()
    }

    /// Detaches Pomodoro into standalone mode when the session stops under
    /// `continueStandalone`. Expires stale pauses past `cap` first, and when
    /// `preservePauseAsSystemAbsent` is true keeps an existing `.sessionPaused`
    /// pause open at its original `pauseStart` as `.systemAbsent` instead of
    /// unpausing an unattended timer or clamping its pause start forward.
    func detachFromSession(cap: TimeInterval? = nil, preservePauseAsSystemAbsent: Bool = false) {
        if let cap, expireIfStale(cap: cap) { return }
        guard var current = active, !current.isStandalone else { return }
        let moment = now()
        current.isStandalone = true
        current.attachedThreadID = nil
        if current.pauseReason == .sessionPaused, let start = current.pauseStart {
            if preservePauseAsSystemAbsent {
                current.pauseReason = .systemAbsent
            } else {
                if moment > start {
                    current.pausedSpans.append(PomodoroPauseSpan(start: start, end: moment,
                                                                 reason: .sessionPaused, awayRange: nil))
                }
                current.pauseStart = nil
                current.pauseReason = nil
            }
        }
        current.savedAt = moment
        active = current
        persist()
    }

    /// Ends the Pomodoro run cleanly without touching `SessionEngine`.
    func stop() {
        guard let current = active else { return }
        let moment = now()
        if current.phase == .working || current.phase == .workOvertime {
            finaliseRoundIfNeeded(current, at: moment, outcomeIfWorking: .stoppedEarly)
        }
        active = nil
        persist()
    }

    /// Updates `savedAt` on the 60 s heartbeat and before termination so relaunch
    /// bounds closed-app time accurately.
    func heartbeat() {
        guard var current = active else { return }
        current.savedAt = now()
        active = current
        persist()
    }

    /// The Mac's clock was changed. The round moves with it, so its countdown
    /// neither jumps nor starts over.
    func clockMoved(by delta: TimeInterval) {
        guard var current = active, delta.isFinite else { return }
        current.phaseStartedAt.addTimeInterval(delta)
        current.pauseStart?.addTimeInterval(delta)
        current.workReachedZeroAt?.addTimeInterval(delta)
        current.pausedSpans = current.pausedSpans.map { span in
            PomodoroPauseSpan(start: span.start.addingTimeInterval(delta),
                              end: span.end.addingTimeInterval(delta), reason: span.reason,
                              awayRange: span.awayRange.map {
                                  DateInterval(start: $0.start.addingTimeInterval(delta), duration: $0.duration)
                              })
        }
        current.savedAt = now()
        active = current
        persist()
    }

    /// Clears Pomodoro quietly if stuck unattended past `cap` (`longAwayCap`).
    @discardableResult
    func expireIfStale(cap: TimeInterval) -> Bool {
        guard let current = active, cap.isFinite, cap > 0 else { return false }
        let moment = now()
        switch current.phase {
        case .awaitingNextRound:
            if moment.timeIntervalSince(current.phaseStartedAt) >= cap {
                active = nil
                persist()
                return true
            }
        case .working:
            if let pauseStart = current.pauseStart,
               moment.timeIntervalSince(pauseStart) >= cap {
                finaliseRoundIfNeeded(current, at: pauseStart, outcomeIfWorking: .stoppedEarly)
                active = nil
                persist()
                return true
            }
        case .workOvertime:
            let anchor = current.pauseStart ?? current.workReachedZeroAt ?? current.phaseStartedAt
            if moment.timeIntervalSince(anchor) >= cap {
                finaliseRoundIfNeeded(current, at: anchor, outcomeIfWorking: .stoppedEarly)
                active = nil
                persist()
                return true
            }
        case .onBreak:
            break
        }
        return false
    }

    /// Restores a saved Pomodoro snapshot across relaunch.
    /// Under `pauseClosedGap == true` (`pauseWithSession`), the closed gap
    /// `[savedAt, now]` is banked as a `.systemAbsent` pause so quit/crash time
    /// never counts as work or logs a phantom completed round.
    func restore(pauseClosedGap: Bool, cap: TimeInterval) {
        guard var saved = store.activePomodoro, saved.isCredible else {
            active = nil
            store.activePomodoro = nil
            return
        }
        let moment = now()
        let gap = max(0, moment.timeIntervalSince(saved.savedAt))

        switch saved.phase {
        case .awaitingNextRound:
            if gap >= cap || moment.timeIntervalSince(saved.phaseStartedAt) >= cap {
                active = nil
                persist()
                return
            }
        case .working, .workOvertime:
            if pauseClosedGap {
                if gap >= cap {
                    finaliseRoundIfNeeded(saved, at: saved.savedAt, outcomeIfWorking: .stoppedEarly)
                    active = nil
                    persist()
                    return
                }
                if saved.pauseStart == nil, gap > 0, moment > saved.savedAt {
                    saved.pausedSpans.append(PomodoroPauseSpan(start: saved.savedAt, end: moment,
                                                               reason: .systemAbsent, awayRange: nil))
                }
            } else {
                // Independent wall clock: cap closed-app staleness and bound
                // closed-app work at `targetDuration` rather than logging multi-day gaps.
                if let pauseStart = saved.pauseStart {
                    if moment.timeIntervalSince(pauseStart) >= cap {
                        finaliseRoundIfNeeded(saved, at: pauseStart, outcomeIfWorking: .stoppedEarly)
                        active = nil
                        persist()
                        return
                    }
                } else if saved.phase == .working, saved.remaining(at: moment) <= 0 {
                    let remAtSave = saved.remaining(at: saved.savedAt)
                    let zeroAt = min(moment, saved.savedAt.addingTimeInterval(remAtSave))
                    if moment.timeIntervalSince(zeroAt) >= cap {
                        logCompletedAtBoundary(&saved, at: zeroAt, worked: saved.targetDuration)
                        active = nil
                        persist()
                        return
                    }
                    saved.savedAt = moment
                    active = saved
                    _ = transitionWorkingToOvertime(&saved, at: zeroAt, workedOverride: saved.targetDuration,
                                                    savedAtOverride: moment)
                    return
                } else if saved.phase == .workOvertime {
                    let anchor = saved.workReachedZeroAt ?? saved.savedAt
                    if moment.timeIntervalSince(anchor) >= cap {
                        let boundedEnd = min(saved.savedAt, anchor.addingTimeInterval(cap))
                        finaliseRoundIfNeeded(saved, at: boundedEnd, outcomeIfWorking: .stoppedEarly)
                        active = nil
                        persist()
                        return
                    }
                }
            }
        case .onBreak:
            break
        }
        saved.savedAt = moment
        active = saved
        persist()
    }

    func clearAll() {
        active = nil
        store.activePomodoro = nil
    }

    // MARK: - Private

    private func beginWorkRound(_ current: inout ActivePomodoro, at moment: Date) {
        current.phase = .working
        current.phaseStartedAt = moment
        current.targetDuration = current.config.workLength
        current.pausedSpans = []
        current.pauseStart = nil
        current.pauseReason = nil
        current.workReachedZeroAt = nil
        current.workDoneNoticed = false
        current.currentRoundEntryID = nil
        current.savedAt = moment
        active = current
        persist()
    }

    @discardableResult
    private func transitionWorkingToOvertime(_ current: inout ActivePomodoro,
                                             at moment: Date,
                                             workedOverride: TimeInterval? = nil,
                                             savedAtOverride: Date? = nil) -> Bool {
        let worked = workedOverride ?? current.elapsedWork(at: moment)
        current.phase = .workOvertime
        current.workReachedZeroAt = moment
        logCompletedAtBoundary(&current, at: moment, worked: worked)
        current.savedAt = savedAtOverride ?? moment
        active = current
        persist()
        return true
    }

    /// A pause dated back to before 0:00 means the person had already left when
    /// the round ran out: it is not finished, and goes on when they return.
    private func reopenRoundLeftEarly(_ current: inout ActivePomodoro, at moment: Date) {
        guard current.phase == .workOvertime, let leftAt = current.pauseStart,
              let reachedZeroAt = current.workReachedZeroAt, leftAt < reachedZeroAt else { return }
        let worked = current.elapsedWork(at: moment)
        guard worked < current.targetDuration else { return }
        current.phase = .working
        current.workReachedZeroAt = nil
        current.workDoneNoticed = false
        guard let entryID = current.currentRoundEntryID else { return }
        if worked >= current.config.workLength {
            // Finished once already, before "+5 min": only its figures go back.
            if var entry = log?.entry(id: entryID) {
                entry.end = leftAt
                entry.actualWorkSeconds = worked
                log?.record(entry)
            }
            return
        }
        // An entry the file will not let go of is kept, and completed later.
        if let log, log.entry(id: entryID) != nil, !log.remove(id: entryID) { return }
        current.currentRoundEntryID = nil
        current.completedRounds = max(0, current.completedRounds - 1)
    }

    private func logCompletedAtBoundary(_ current: inout ActivePomodoro,
                                        at moment: Date,
                                        worked: TimeInterval) {
        let boundedWorked = worked.isFinite ? min(max(worked, 0), BreakLength.maximum) : current.targetDuration
        if let entryID = current.currentRoundEntryID {
            log?.update(id: entryID, end: moment, actualWorkSeconds: boundedWorked, outcome: .completed)
        } else {
            let entryID = UUID()
            current.completedRounds = min(current.completedRounds + 1, 100_000)
            current.currentRoundEntryID = entryID
            log?.record(PomodoroRoundEntry(
                id: entryID,
                start: current.phaseStartedAt,
                end: max(current.phaseStartedAt, moment),
                plannedDuration: current.config.workLength,
                actualWorkSeconds: boundedWorked,
                outcome: .completed,
                roundInCycle: current.round,
                cycleMode: current.config.cycleMode,
                preset: current.config.preset,
                threadID: current.attachedThreadID,
                isStandalone: current.isStandalone
            ))
        }
    }

    private func finaliseRoundIfNeeded(_ current: ActivePomodoro,
                                       at moment: Date,
                                       outcomeIfWorking: PomodoroRoundOutcome) {
        let worked = current.elapsedWork(at: moment)
        if let entryID = current.currentRoundEntryID {
            let longest = current.longestLoggedWork
            log?.update(id: entryID, end: worked > longest ? current.instant(ofWork: longest, by: moment) : moment,
                        actualWorkSeconds: min(worked, longest), outcome: .completed)
        } else if worked >= PomodoroLog.minimumEarlyLogSeconds {
            log?.record(PomodoroRoundEntry(
                id: UUID(),
                start: current.phaseStartedAt,
                end: moment,
                plannedDuration: current.config.workLength,
                actualWorkSeconds: worked,
                outcome: outcomeIfWorking,
                roundInCycle: current.round,
                cycleMode: current.config.cycleMode,
                preset: current.config.preset,
                threadID: current.attachedThreadID,
                isStandalone: current.isStandalone
            ))
        }
    }

    private func persist() {
        store.activePomodoro = active
    }
}
