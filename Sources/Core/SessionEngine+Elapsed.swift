import Foundation

extension SessionEngine {
    // MARK: - Derived values (D1, D2)

    /// Start of any open pause or lock/sleep away interval, or nil when active.
    var currentNonCountingStart: Date? {
        openNonCountingInterval(until: now())?.start
    }

    /// Open non-counting interval (in-flight pause and/or open away interval),
    /// merged so overlapping pause + lock intervals are never subtracted twice.
    func openNonCountingInterval(until end: Date) -> DateInterval? {
        let start: Date?
        switch (pauseStartDate, awayInterval?.start) {
        case (let p?, let a?): start = min(p, a)
        case (let p?, nil): start = p
        case (nil, let a?): start = a
        case (nil, nil): start = nil
        }
        guard let start, end > start else { return nil }
        let floor = max(sessionStartDate,
                        pausedSpans.map(\.end).max() ?? sessionStartDate,
                        shadowAwaySpans.map(\.end).max() ?? sessionStartDate)
        let clampedStart = max(start, floor)
        return end > clampedStart ? DateInterval(start: clampedStart, end: end) : nil
    }

    /// All known non-counting intervals up to `end`, including closed pauses,
    /// shadow absences banked while awaiting a decision, and any open pause/away.
    func allNonCountingSpans(until end: Date) -> [DateInterval] {
        var spans = pausedSpans + shadowAwaySpans
        if let open = openNonCountingInterval(until: end) {
            spans.append(open)
        }
        return spans
    }

    /// Total non-counting seconds up to `end`, matching `allNonCountingSpans`.
    func allNonCountingTotal(until end: Date) -> TimeInterval {
        totalPausedDuration + shadowAway + (openNonCountingInterval(until: end)?.duration ?? 0)
    }

    /// `elapsed = (now - sessionStart) - totalPaused - shadowAway - openPauseOrAway`.
    /// In-flight pauses, shadow absences, and open lock/sleep intervals are
    /// excluded live so clocks, goals, and Story never over-report work.
    var elapsed: TimeInterval {
        let moment = now()
        let gross = interval(from: sessionStartDate)
        return max(0, gross - allNonCountingTotal(until: moment))
    }

    func elapsed(endingAt end: Date) -> TimeInterval {
        let moment = now()
        let clampedEnd = min(max(end, sessionStartDate), moment)
        let gross = max(0, clampedEnd.timeIntervalSince(sessionStartDate))
        guard gross > 0 else { return 0 }
        let fullSpans = allNonCountingSpans(until: moment)
        let fullPaused = allNonCountingTotal(until: moment)
        if PauseAllocation.isTrusted(fullSpans, start: sessionStartDate, end: moment,
                                     pausedTotal: fullPaused) {
            let pausedBeforeEnd = fullSpans.reduce(0.0) { total, span in
                let low = max(sessionStartDate, span.start)
                let high = min(clampedEnd, span.end)
                return total + max(0, high.timeIntervalSince(low))
            }
            return max(0, gross - pausedBeforeEnd)
        }
        let livePause = openNonCountingInterval(until: clampedEnd)?.duration ?? 0
        return max(0, gross - totalPausedDuration - shadowAway - livePause)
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
        guard state != .idle, activeCountsAsFocus,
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
        guard state != .idle, activeCountsAsFocus else { return [:] }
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

    /// Whether the session in hand counts as focus, by the rule its category had on the day it began: the rule
    /// its record is counted by once saved, so ending it moves no figure.
    var activeCountsAsFocus: Bool {
        state == .idle ? activeWorkType.countsAsFocus : activeWorkType.countsAsFocus(on: sessionStartDate)
    }

    /// The running session's pauses so far, the open one included, when they
    /// add up to its paused total. Nil when idle or not known exactly.
    var runningPausedSpans: [DateInterval]? {
        state == .idle ? nil : trustedPausedSpans(until: now())
    }

    /// The earlier question can still be answered, but the session can no
    /// longer continue once a second absence has reached the cap.
    var pendingAnswerEndsSession: Bool { secondAbsenceOutgrewCap() != nil }

    /// Whether answering "break" or "away" continues the running thread, or
    /// starts a new one because the user came back into different work. True
    /// outside a pending question.
    var returnKeepsThread: Bool {
        guard case .awaitingUserDecision = state, store.isUsageTrackingEnabled else { return true }
        guard let returnedTo = currentAppBundleID, let left = departureApp,
              returnedTo != left else { return true }
        return threadContextMatcher?(returnedTo) ?? true
    }

    /// The original departure and return, even after a restore.
    var pendingAwayRange: (start: Date, end: Date)? {
        guard case .awaitingUserDecision(let away, _) = state,
              let returnedAt = awayReturnedAt ?? decisionStartDate else { return nil }
        return (start: returnedAt.addingTimeInterval(-away), end: returnedAt)
    }

    func elapsedToday(calendar: Calendar = .current) -> TimeInterval {
        guard state != .idle, activeCountsAsFocus else { return 0 }
        let moment = now()
        let dayStart = calendar.startOfDay(for: moment)
        guard sessionStartDate < dayStart else { return elapsed }
        return elapsed(in: (start: dayStart, end: moment))
    }

    func elapsed(in range: (start: Date, end: Date)) -> TimeInterval {
        guard state != .idle, activeCountsAsFocus else { return 0 }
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
        let spans = allNonCountingSpans(until: moment)
        if let allocated = PauseAllocation.workSeconds(elapsed, start: sessionStartDate, end: moment,
                                                       range: range,
                                                       pausedSpans: spans,
                                                       pausedTotal: allNonCountingTotal(until: moment)) {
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
