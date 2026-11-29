import Foundation

extension SessionEngine {
    // MARK: - Derived values (D1, D2)

    /// `elapsed = (now - sessionStart) - totalPaused - currentPauseSoFar`.
    /// The in-flight pause is subtracted live; it only lands in
    /// `totalPausedDuration` on exit from the paused state.
    var elapsed: TimeInterval {
        let gross = interval(from: sessionStartDate)
        let live = pauseStartDate.map { interval(from: $0) } ?? 0
        return max(0, gross - totalPausedDuration - live)
    }

    func elapsed(endingAt end: Date) -> TimeInterval {
        let clampedEnd = min(max(end, sessionStartDate), now())
        let gross = max(0, clampedEnd.timeIntervalSince(sessionStartDate))
        let livePause: TimeInterval
        if let pauseStartDate, clampedEnd > pauseStartDate {
            livePause = clampedEnd.timeIntervalSince(pauseStartDate)
        } else {
            livePause = 0
        }
        return max(0, gross - totalPausedDuration - livePause)
    }

    /// Counts the running session. Showing "42m focused" beside "0 sessions" is
    /// two truths on one screen.
    /// Sessions today, a session being a thread. The running stretch is a new
    /// session only when its thread has nothing in the archive today; after a
    /// break it continues one that is already counted.
    var sessionsToday: Int {
        let today = now()
        let dayStart = Calendar.current.startOfDay(for: today)
        let archived = archive.threadCount(on: today)
        guard state != .idle, activeWorkType.countsAsFocus,
              sessionStartDate >= dayStart || elapsedToday() > 0 else { return archived }
        return archived + (archive.threadWork(activeThreadID, on: today) > 0 ? 0 : 1)
    }

    /// Today's completed work plus the part of the running session that happened
    /// today.
    var todayTotal: TimeInterval {
        archive.todayTotal() + elapsedToday()
    }

    /// The current streak as the menu publishes it: the running session's work
    /// counts toward every day it covers (including yesterday across midnight),
    /// so the number agrees with `streakDays` and does not read 0 mid-session.
    func currentStreak(includingToday inFlight: TimeInterval? = nil) -> Int {
        archive.currentStreak(includingToday: inFlight ?? elapsedToday(), liveByDay: liveWorkByDay())
    }

    /// The best streak as every screen shows it beside the current one: the
    /// running session's work counts here too, so a record being set
    /// reads as the record rather than one day past it.
    func bestStreak(includingToday inFlight: TimeInterval? = nil) -> Int {
        archive.bestStreak(includingToday: inFlight ?? elapsedToday(), liveByDay: liveWorkByDay())
    }

    /// Per-day clipped focus seconds for a live session that began before
    /// today's midnight. Empty for same-day, idle, or non-focus sessions.
    private func liveWorkByDay(calendar: Calendar = .current) -> [Date: TimeInterval] {
        guard state != .idle, activeWorkType.countsAsFocus else { return [:] }
        let moment = now()
        let today = calendar.startOfDay(for: moment)
        let startDay = calendar.startOfDay(for: sessionStartDate)
        guard startDay < today else { return [:] }
        var byDay: [Date: TimeInterval] = [:]
        var cursor = startDay
        var steps = 0
        while cursor < today && steps < HistoryStats.maximumCalendarDaysPerRecord {
            steps += 1
            if let bounds = SessionRecord.dayBounds(cursor, calendar: calendar) {
                let worked = elapsed(in: (start: bounds.start, end: bounds.end))
                if worked > 0 { byDay[cursor] = worked }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            let nextDay = calendar.startOfDay(for: next)
            if nextDay <= cursor { break }
            cursor = nextDay
        }
        return byDay
    }

    /// The running session's work that belongs to today. A session begun before
    /// midnight must not donate last night's hours to this morning's goal bar —
    /// that is how a session left open across a night showed "18h 51m of 4h,
    /// goal met" before anyone had done a minute's work.
    /// The running session's span, for figures that intersect it with something
    /// else. Nil when idle.
    var runningSpan: (start: Date, end: Date)? {
        state == .idle ? nil : (start: sessionStartDate, end: now())
    }

    /// The running session's pauses so far, the open one included, when they
    /// add up to its paused total. Nil when idle or not known exactly.
    var runningPausedSpans: [DateInterval]? {
        state == .idle ? nil : trustedPausedSpans(until: now())
    }

    /// When the pending absence was, for the card and the prompts. Derived from
    /// the return moment already stamped in `decisionStartDate` and the length
    /// in the state, so it cannot disagree with the figure beside it.
    /// Whether answering "break" or "away" continues the running thread, or
    /// starts a new one because the user came back into different work. True
    /// outside a pending question.
    var returnKeepsThread: Bool {
        guard case .awaitingUserDecision = state else { return true }
        guard let returnedTo = currentAppBundleID, let left = departureApp,
              returnedTo != left else { return true }
        return threadContextMatcher?(returnedTo) ?? true
    }

    var pendingAwayRange: (start: Date, end: Date)? {
        guard case .awaitingUserDecision(let away, _) = state,
              let returnedAt = awayReturnedAt ?? decisionStartDate else { return nil }
        return (start: returnedAt.addingTimeInterval(-away), end: returnedAt)
    }

    func elapsedToday(calendar: Calendar = .current) -> TimeInterval {
        guard state != .idle, activeWorkType.countsAsFocus else { return 0 }
        let moment = now()
        let dayStart = calendar.startOfDay(for: moment)
        guard sessionStartDate < dayStart else { return elapsed }
        return elapsed(in: (start: dayStart, end: moment))
    }

    func elapsed(in range: (start: Date, end: Date)) -> TimeInterval {
        guard state != .idle, activeWorkType.countsAsFocus else { return 0 }
        return elapsedInStretch(in: range)
    }

    /// Pause-aware clipped work for the running stretch regardless of whether
    /// its category counts toward focus goals (used by Story, thread totals,
    /// and Session Report).
    func elapsedInStretch(in range: (start: Date, end: Date)) -> TimeInterval {
        guard state != .idle else { return 0 }
        let moment = now()
        let span = moment.timeIntervalSince(sessionStartDate)
        guard span > 0 else { return 0 }
        var spans = pausedSpans
        if let pauseStartDate, moment > pauseStartDate {
            spans.append(DateInterval(start: pauseStartDate, end: moment))
        }
        if let allocated = PauseAllocation.workSeconds(elapsed, start: sessionStartDate, end: moment,
                                                       range: range,
                                                       pausedSpans: spans,
                                                       pausedTotal: totalPausedDuration
                                                        + (pauseStartDate.map { interval(from: $0) } ?? 0)) {
            return allocated
        }
        let low = max(sessionStartDate, range.start), high = min(moment, range.end)
        guard high > low else { return 0 }
        return elapsed * min(1, max(0, high.timeIntervalSince(low) / span))
    }

    /// Wall-clock interval with backwards-skew clamping (D1).
    func interval(from date: Date) -> TimeInterval {
        let raw = now().timeIntervalSince(date)
        if raw < 0 {
            Diagnostics.log("clock skew: negative interval \(raw)s clamped to 0")
            return 0
        }
        return raw
    }
}
