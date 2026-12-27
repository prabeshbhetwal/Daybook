import Foundation

/// What Ask's focus totals say beyond the headline: the time in each work
/// type, the sessions that took most time, and the current streak.
/// Every figure is read from the place its screen reads it.
extension SessionStore {
    /// The range's focus by work type, as History's cards split it: largest
    /// first, in the order History keeps.
    func askWorkTypes(_ range: AskRange) -> [AskShare] {
        historyCategories(for: HistoryPlace(level: range.level ?? .year, span: askInterval(range)))
            .map { AskShare(name: $0.workType.displayName, seconds: $0.seconds) }
    }

    /// The current streak and the day it began; nil when there is none. As
    /// the menu counts it, the running session's work counts toward today.
    /// The streak runs back from today when today has reached the minimum
    /// itself, else from yesterday, which a streak ending there still keeps.
    /// - Parameter inFlight: the running session's seconds today, read once by
    ///   a caller that pairs this with another figure; nil reads them here.
    func askStreak(includingToday inFlight: TimeInterval? = nil) -> (days: Int, since: Date)? {
        let seconds = inFlight ?? engine.elapsedToday()
        let days = engine.currentStreak(includingToday: seconds)
        guard days > 0 else { return nil }
        let calendar = periodCalendar
        let today = calendar.startOfDay(for: now())
        let reached = engine.archive.todayTotal() + seconds >= engine.archive.streakMinimum
        guard let last = reached ? today : calendar.date(byAdding: .day, value: -1, to: today),
              let since = calendar.date(byAdding: .day, value: 1 - days, to: last) else { return nil }
        return (days: days, since: since)
    }

    /// The focus of the clips by session name, most first, with the session
    /// running now: a search reads saved sessions, and the headline counts both.
    func askTopSessions(_ clips: [AskClip], in interval: DateInterval) -> [AskShare] {
        var worked: [String: TimeInterval] = [:]
        for clip in clips where clip.focusWorked > 0 { worked[clip.hit.name, default: 0] += clip.focusWorked }
        let running = storyRunningFocusSeconds(in: interval)
        if running > 0, engine.activeWorkType.countsAsFocus {
            worked[engine.activeWorkType.sessionTitle(named: engine.sessionName), default: 0] += running
        }
        return worked.map { AskShare(name: $0.key, seconds: $0.value) }
            .sorted { $0.seconds == $1.seconds ? $0.name < $1.name : $0.seconds > $1.seconds }
    }

    /// The parts of a plain total the headline does not hold: its work types,
    /// Pomodoro summary when non-empty and, for all time, the streak.
    func askAddExtras(_ range: AskRange, to totals: inout AskTotals) {
        totals.workTypes = askWorkTypes(range)
        let pomo = pomodoroStats(in: askInterval(range))
        if !pomo.isEmpty {
            totals.pomodoro = pomo
        }
        if range == .allTime, let streak = askStreak() {
            totals.streak = (days: streak.days, since: askDay(streak.since))
        }
    }
}
