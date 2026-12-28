import Combine
import Foundation

/// High-frequency (1 Hz) ticking clock and countdown figures, separated from
/// `SessionStore` so main-window views that do not show live ticking numbers
/// (History, Awards, Settings, Today's ended cards) are not invalidated every
/// second while a session or break runs.
final class SessionClockModel: ObservableObject {
    @Published var elapsed: TimeInterval = 0
    /// Today's clipped portion of the running stretch (matches `elapsed` except
    /// when a session crosses midnight).
    @Published var stretchToday: TimeInterval = 0
    /// The Agent lane's part of `elapsed`: shown beneath the clock as
    /// `You … · Agent …`.
    @Published var agentElapsed: TimeInterval = 0
    @Published var showsAgentLane = false
    @Published var isT3Working = false
    /// The part of `agentElapsed` the person also worked, in another app.
    @Published var agentTogether: TimeInterval = 0
    /// The clock the user sees across stretches of today's active activity.
    @Published var threadElapsed: TimeInterval = 0
    @Published var todayTotal: TimeInterval = 0
    @Published var goal = GoalProgress(
        goal: FocusConstants.defaultDailyGoal, achieved: 0, typical: nil)
    /// The rail changes with local time even when no tracker or session is live.
    @Published var storyMinute: Date?
    /// Time until the next break nudge.
    @Published var breakCountdown: TimeInterval = 0
    /// Time left on the break under way; negative once it is up.
    @Published var breakRemaining: TimeInterval = 0
    /// Remaining seconds in the active Pomodoro work block; 0 outside `.working`.
    @Published var pomodoroRemaining: TimeInterval = 0
    /// Active overtime seconds past 0:00 while waiting in `.workOvertime`.
    @Published var pomodoroOvertime: TimeInterval = 0
    /// Remaining fraction `0...1` of the active Pomodoro work block (depleting ring).
    @Published var pomodoroRemainingShare: Double = 0
    /// Elapsed progress fraction `0...1` of the active Pomodoro work block.
    @Published var pomodoroProgress: Double = 0
}
