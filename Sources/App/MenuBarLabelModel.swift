import Combine
import Foundation

/// Pomodoro fields projected into `MenuBarDisplay`. Pure value type so
/// `MenuBarLabelModel` only republishes when visible text or glyph state changes.
struct MenuBarPomodoroSnapshot: Equatable {
    let phase: PomodoroPhase
    let isPaused: Bool
    let remaining: TimeInterval
    let overtime: TimeInterval
    let remainingShare: Double
    let mode: PomodoroMenuBarMode
    let format: PomodoroMenuBarFormat
    let icon: PomodoroMenuBarIcon
    let overtimeDisplay: PomodoroOvertimeDisplay
    let isBreakPomodoro: Bool
}

/// Everything the status item shows, reduced to what a person can see. The
/// store publishes every second while anything is in front; the menu bar only
/// changes when a minute ticks over or the ring moves by a visible amount.
struct MenuBarDisplay: Equatable {
    let isIdle: Bool
    let isPaused: Bool
    let needsAttention: Bool
    /// Number of opted-in AI coding agents genuinely waiting for human action.
    let agentWaitingCount: Int
    /// Goal share, rounded to steps far below a pixel of the 16pt ring.
    let progress: Double
    let isMet: Bool
    /// The elapsed minutes beside the ring, or nil when none are shown.
    let time: String?
    /// A break is under way, with a session or without one.
    let isOnBreak: Bool
    /// The break's time left beside the cup, or nil when the setting hides it
    /// (or no break is running). It changes once a minute until the last.
    let breakText: String?
    /// The time until the next meeting, in its last 5 minutes only. It takes the
    /// place of the session's, the break's or Pomodoro's time; the glyph stays.
    let meetingText: String?
    /// Active Pomodoro text in the menu bar, or nil when hidden / inactive / on break.
    let pomodoroText: String?
    /// Order / visibility preference governing how Pomodoro and session time sit together.
    let pomodoroPlacement: PomodoroMenuBarMode
    /// True when Pomodoro replaces the daily-goal ring with a depleting timer ring.
    let pomodoroUsesDepletingRing: Bool
    /// Remaining share of the active Pomodoro block, quantised to 100 steps.
    let pomodoroRingProgress: Double
    /// True when the compact timer symbol sits beside `pomodoroText`.
    let pomodoroShowsTimerMark: Bool
    let isPomodoroPaused: Bool
    let isPomodoroOvertime: Bool
    let accessibilityLabel: String

    static let progressSteps = 1_000.0
    static let pomodoroRingSteps = 100.0

    /// `breakRemaining` is nil unless a break is under way. The break takes
    /// the place of the session's time: a paused session's frozen minutes
    /// beside a cup would read as the break's.
    init(state: SessionState, elapsed: TimeInterval, needsAttention: Bool,
         goal: GoalProgress, showsTime: Bool, dailyTargetsMet: Bool = true,
         breakRemaining: TimeInterval? = nil, showsBreakCountdown: Bool = true,
         agentWaitingCount: Int = 0,
         pomodoro: MenuBarPomodoroSnapshot? = nil,
         meetingMinutes: Int? = nil) {
        // Never its title: the menu bar is on screen while a screen is shared.
        meetingText = meetingMinutes.map { "Meeting \($0)m" }
        isIdle = state == .idle
        isPaused = state.isPaused
        self.agentWaitingCount = max(0, agentWaitingCount)
        self.needsAttention = needsAttention || self.agentWaitingCount > 0
        progress = (min(1, max(0, goal.share)) * Self.progressSteps).rounded() / Self.progressSteps
        isMet = goal.goal > 0 && goal.isMet && dailyTargetsMet
        isOnBreak = breakRemaining != nil

        let visiblePomodoro: MenuBarPomodoroSnapshot? = {
            guard breakRemaining == nil, let pomodoro, pomodoro.mode.showsPomodoro else { return nil }
            if case .onBreak = pomodoro.phase { return nil }
            return pomodoro
        }()

        let placement = visiblePomodoro?.mode ?? .sessionOnly
        pomodoroPlacement = placement
        if let vp = visiblePomodoro {
            switch vp.phase {
            case .working:
                pomodoroText = PomodoroCountdown.workText(remaining: vp.remaining, format: vp.format)
            case .workOvertime:
                pomodoroText = PomodoroCountdown.overtimeText(overtime: vp.overtime,
                                                              display: vp.overtimeDisplay,
                                                              format: vp.format)
            case .awaitingNextRound:
                pomodoroText = "Next"
            case .onBreak:
                pomodoroText = nil
            }
            pomodoroUsesDepletingRing = vp.icon == .depletingPomodoroRing
            pomodoroRingProgress = pomodoroUsesDepletingRing
                ? (min(1, max(0, vp.remainingShare)) * Self.pomodoroRingSteps).rounded() / Self.pomodoroRingSteps
                : 0
            pomodoroShowsTimerMark = pomodoroText != nil && !pomodoroUsesDepletingRing
            isPomodoroPaused = vp.isPaused
            isPomodoroOvertime = vp.phase == .workOvertime
        } else {
            pomodoroText = nil
            pomodoroUsesDepletingRing = false
            pomodoroRingProgress = 0
            pomodoroShowsTimerMark = false
            isPomodoroPaused = false
            isPomodoroOvertime = false
        }

        let hidesSessionForPomodoro = visiblePomodoro?.mode == .pomodoroOnly
        time = !isIdle && showsTime && breakRemaining == nil && !hidesSessionForPomodoro
            ? Tokens.duration(elapsed) : nil

        if let breakRemaining {
            if showsBreakCountdown {
                if let pomodoro, pomodoro.isBreakPomodoro {
                    breakText = PomodoroCountdown.breakText(remaining: breakRemaining, format: pomodoro.format)
                } else {
                    breakText = Self.breakText(remaining: breakRemaining)
                }
            } else {
                breakText = nil
            }
        } else {
            breakText = nil
        }

        // Says what the glyph shows: the waiting dot, the pause mark and a
        // met goal were drawn but never spoken.
        var spoken = ["Daybook"]
        if needsAttention { spoken.append("Away question waiting") }
        if self.agentWaitingCount > 0 {
            spoken.append(self.agentWaitingCount == 1
                          ? "1 agent needs your attention"
                          : "\(self.agentWaitingCount) agents need your attention")
        }
        if let meetingMinutes {
            spoken.append("Next meeting in \(meetingMinutes) minute\(meetingMinutes == 1 ? "" : "s")")
        }
        if let breakRemaining {
            let left = BreakCountdown.spoken(remaining: breakRemaining)
            spoken.append(breakRemaining > 0 ? "On a break, \(left)" : left)
        } else {
            if let pomodoro {
                switch pomodoro.phase {
                case .working:
                    let left = PomodoroCountdown.spokenWork(remaining: pomodoro.remaining)
                    spoken.append(pomodoro.isPaused ? "Pomodoro paused, \(left)" : "Pomodoro, \(left)")
                case .workOvertime:
                    spoken.append(PomodoroCountdown.spokenOvertime(overtime: pomodoro.overtime))
                case .awaitingNextRound:
                    spoken.append("Pomodoro ready for next round")
                case .onBreak:
                    break
                }
            }
            if isIdle {
                spoken.append("\(DurationText.percent(goal.share, spoken: true)) "
                              + "of today's goal, no session running")
            } else {
                let elapsedText = Tokens.spokenElapsed(elapsed)
                switch state {
                case .running: spoken.append("Running, \(elapsedText)")
                case .paused: spoken.append("Paused, \(elapsedText)")
                default: spoken.append("\(elapsedText) so far")
                }
                if isMet { spoken.append("Daily goal met") }
            }
        }
        accessibilityLabel = spoken.joined(separator: ". ")
    }

    init(_ store: SessionStore) {
        let pomoSnapshot: MenuBarPomodoroSnapshot? = store.activePomodoro.map { pomo in
            MenuBarPomodoroSnapshot(
                phase: pomo.phase,
                isPaused: pomo.isPaused,
                remaining: store.pomodoroRemaining,
                overtime: store.pomodoroOvertime,
                remainingShare: store.pomodoroRemainingShare,
                mode: store.pomodoroMenuBarMode,
                format: store.pomodoroMenuBarFormat,
                icon: store.pomodoroMenuBarIcon,
                overtimeDisplay: store.pomodoroOvertimeDisplay,
                isBreakPomodoro: store.activeBreakIsPomodoro
            )
        }
        let goal = store.goal
        // Use the same current-day targets as the popover. Skip reading their
        // credit until today's overall focus goal is met.
        let dailyTargetsMet = goal.isMet && store.unifiedGoalTargets(on: store.now()).allSatisfy(\.isMet)
        self.init(state: store.state,
                  elapsed: store.elapsed,
                  needsAttention: store.pendingAway != nil,
                  goal: goal,
                  showsTime: store.menuBarShowsTime,
                  dailyTargetsMet: dailyTargetsMet,
                  breakRemaining: store.isOnBreak ? store.breakRemaining : nil,
                  showsBreakCountdown: store.menuBarShowsBreakCountdown,
                  agentWaitingCount: store.agentWaitingCount,
                  pomodoro: pomoSnapshot,
                  meetingMinutes: store.beforeMeetingMenuMinutes)
    }

    /// "5m" while more than a minute is left, "45s" in the last, "Over", then
    /// "+3m". The rules are `BreakCountdown`'s, shared with the break card.
    static func breakText(remaining: TimeInterval) -> String {
        BreakCountdown.text(remaining: remaining)
    }
}

extension Tokens {
    /// Elapsed time as VoiceOver says it: whole minutes, and "under a
    /// minute" before the first. Read to the second, a live clock changes
    /// while it is being spoken, and in the first minute it changed every
    /// second.
    static func spokenElapsed(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "under a minute" : spent(seconds)
    }
}

/// The status item's own observable. It follows the store but republishes
/// only a changed `MenuBarDisplay`, so an unchanged second does not rebuild
/// the item's image and title on every menu bar replica.
final class MenuBarLabelModel: ObservableObject {
    @Published private(set) var display: MenuBarDisplay
    private var subscription: AnyCancellable?
    private var updateScheduled = false

    init(store: SessionStore) {
        display = MenuBarDisplay(store)
        // `objectWillChange` fires before the new value lands; one hop on the
        // main queue reads it after, and coalesces a burst of writes into one.
        // Observe both `store` (state/preference changes) and `store.clock`
        // (1 Hz elapsed/break/goal ticks).
        subscription = store.objectWillChange
            .merge(with: store.clock.objectWillChange)
            .sink { [weak self, weak store] _ in
            guard let self, !self.updateScheduled else { return }
            self.updateScheduled = true
            DispatchQueue.main.async { [weak self, weak store] in
                guard let self else { return }
                self.updateScheduled = false
                guard let store else { return }
                let next = MenuBarDisplay(store)
                if next != self.display { self.display = next }
            }
        }
    }
}
