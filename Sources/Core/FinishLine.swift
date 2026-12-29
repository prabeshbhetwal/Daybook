import Foundation

/// One short reminder for the start of the next workday, written in Day Review
/// after the finish line and shown once the next morning.
struct TomorrowIntention: Codable, Equatable {
    let text: String
    /// Local calendar day on which this reminder is meant to appear.
    let forDay: CalendarDay
    var dismissed: Bool = false
}

/// Pure rules for the workday finish line: when the line sits on a local day,
/// whether it has been crossed, whether the calm end-of-day moment may show
/// right now, and whether yesterday's "First thing tomorrow" reminder is active
/// this morning.
enum FinishLine {
    /// Same-day finish times run from 06:00 to 23:59 so a day's finish line
    /// never crosses midnight into the next calendar day.
    static let minimumMinute = 6 * 60
    static let maximumMinute = 23 * 60 + 59
    static let allowedMinutes = minimumMinute...maximumMinute
    static let defaultMinute = 18 * 60
    static let intentionCharacterLimit = 120

    static func clampedMinute(_ minute: Int) -> Int {
        min(max(minute, minimumMinute), maximumMinute)
    }

    /// Suggests the end of daytime working hours when already configured and
    /// within the same-day finish-line range; otherwise falls back to 18:00.
    /// Does not duplicate or mutate working hours.
    static func suggestedMinute(workingHours: WorkingHours?) -> Int {
        guard let hours = workingHours,
              hours.fromMinute < hours.toMinute,
              allowedMinutes.contains(hours.toMinute) else {
            return defaultMinute
        }
        return hours.toMinute
    }

    /// The exact local wall-clock instant for `minute` on `date`'s calendar
    /// day, safe across time zones and 23-hour / 25-hour daylight-saving days.
    static func finishDate(for minute: Int, on date: Date, calendar: Calendar) -> Date {
        let clamped = clampedMinute(minute)
        let day = CalendarDay(date, calendar: calendar)
        let components = DateComponents(year: day.year, month: day.month, day: day.day,
                                        hour: clamped / 60, minute: clamped % 60, second: 0)
        if let resolved = calendar.date(from: components) { return resolved }
        let start = day.start(in: calendar) ?? calendar.startOfDay(for: date)
        return calendar.nextDate(after: start,
                                 matching: DateComponents(hour: clamped / 60, minute: clamped % 60),
                                 matchingPolicy: .nextTime) ?? start
    }

    /// Whether the workday's finish line has been crossed at `now` in
    /// `calendar`, either because the clock reached the chosen time or because
    /// the user chose Finish Day earlier on the same local day.
    static func isCrossed(finishMinute: Int?,
                          at now: Date,
                          calendar: Calendar,
                          finishedEarlyDay: CalendarDay?) -> Bool {
        guard let finishMinute else { return false }
        let today = CalendarDay(now, calendar: calendar)
        if finishedEarlyDay == today { return true }
        return now >= finishDate(for: finishMinute, on: now, calendar: calendar)
    }

    /// Whether "Finish Day" earlier can be offered right now: the feature is on
    /// and today's line has not yet been crossed.
    static func canFinishEarly(finishMinute: Int?,
                               at now: Date,
                               calendar: Calendar,
                               finishedEarlyDay: CalendarDay?) -> Bool {
        guard finishMinute != nil else { return false }
        return !isCrossed(finishMinute: finishMinute, at: now, calendar: calendar,
                          finishedEarlyDay: finishedEarlyDay)
    }

    /// Everything needed to decide whether the finish-line moment may appear.
    struct MomentInput: Equatable {
        let finishMinute: Int?
        let now: Date
        let calendar: Calendar
        let finishedEarlyDay: CalendarDay?
        let settledDay: CalendarDay?
        let focusedToday: TimeInterval
        let rewardsEnabled: Bool
        let isSessionActive: Bool
        let isInCall: Bool
        let isOnBreak: Bool
        let hasBreakDecision: Bool
        let isAbsent: Bool
        let hasHUD: Bool
    }

    enum MomentDecision: Equatable {
        /// Nothing to show (feature off, not crossed, already settled today, or
        /// no recorded focus today).
        case none
        /// Crossed with focus, but a session, call, break, break decision,
        /// absence, or another HUD is currently under way — wait until clear.
        case wait
        /// Crossed with focus while celebrations ("Celebrate milestones") are
        /// off — mark today settled silently so turning celebrations on later
        /// does not replay it.
        case settleSilently
        /// Crossed, focused, clear, and celebrations on — show the calm moment
        /// once and settle today.
        case show
    }

    /// Pure decision: has today's finish line been crossed, and may we show
    /// "That's the day" right now?
    static func evaluateMoment(_ input: MomentInput) -> MomentDecision {
        guard isCrossed(finishMinute: input.finishMinute,
                        at: input.now,
                        calendar: input.calendar,
                        finishedEarlyDay: input.finishedEarlyDay) else {
            return .none
        }
        let today = CalendarDay(input.now, calendar: input.calendar)
        guard input.settledDay != today else { return .none }
        guard input.focusedToday > 0 else { return .none }
        guard input.rewardsEnabled else { return .settleSilently }
        if input.isSessionActive || input.isInCall || input.isOnBreak
            || input.hasBreakDecision || input.isAbsent || input.hasHUD {
            return .wait
        }
        return .show
    }

    /// Detail copy for the calm end-of-day moment: focused time plus one true
    /// highlight from the existing Day Review reading.
    static func momentDetail(focused: TimeInterval, highlight: String) -> String {
        let amount = focused < 60 ? DurationText.precise(focused) : DurationText.compact(focused)
        let trimmed = highlight.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "\(amount) focused." }
        return "\(amount) focused. \(trimmed)"
    }

    /// Trims and validates the "First thing tomorrow" text. Never truncates.
    static func cleanedIntention(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= intentionCharacterLimit else { return nil }
        return trimmed
    }

    static func intentionExceedsLimit(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).count > intentionCharacterLimit
    }

    /// The calendar day after `day`, used when saving "First thing tomorrow"
    /// from Day Review.
    static func nextDay(after day: Date, calendar: Calendar) -> CalendarDay? {
        let start = calendar.startOfDay(for: day)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return CalendarDay(tomorrow, calendar: calendar)
    }

    /// Returns the reminder to show once at the start of the target morning, or
    /// nil when absent, dismissed, for another day, once work has begun, after
    /// today's finish line, or while an away question waits.
    static func activeMorningIntention(_ intention: TomorrowIntention?,
                                       at now: Date,
                                       calendar: Calendar,
                                       focusedToday: TimeInterval,
                                       isSessionActive: Bool,
                                       isAfterFinishLine: Bool,
                                       hasPendingDecision: Bool) -> TomorrowIntention? {
        guard let intention, !intention.dismissed else { return nil }
        let today = CalendarDay(now, calendar: calendar)
        guard intention.forDay == today else { return nil }
        guard focusedToday <= 0, !isSessionActive, !isAfterFinishLine, !hasPendingDecision else {
            return nil
        }
        return intention
    }
}
