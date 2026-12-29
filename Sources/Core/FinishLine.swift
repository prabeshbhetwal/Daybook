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
    /// Calendar days from `forDay` (inclusive) that a morning reminder stays
    /// eligible to show (days 0...6 show; day 7+ is hidden).
    static let morningIntentionExpiryDays = 7
    /// Maximum number of settled dates retained in settled order.
    static let settledDayLimit = 14

    /// Records `day` in `existing` in settled order, keeping the most recent
    /// `settledDayLimit` (14) distinct dates.
    static func recordingSettledDay(_ day: CalendarDay, in existing: [CalendarDay]) -> [CalendarDay] {
        var updated = existing.filter { $0 != day }
        updated.append(day)
        if updated.count > settledDayLimit {
            updated.removeFirst(updated.count - settledDayLimit)
        }
        return updated
    }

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
        let settledDays: [CalendarDay]
        let focusedToday: TimeInterval
        let isSessionActive: Bool
        let isInCall: Bool
        let isOnBreak: Bool
        let hasBreakDecision: Bool
        let isAbsent: Bool
        let hasHUD: Bool
    }

    enum MomentDecision: Equatable {
        /// Nothing to show (feature off, not crossed, already settled on this
        /// date, or scheduled crossing with no recorded focus today).
        case none
        /// Crossed, but a session, call, break, active break decision, absence,
        /// or another HUD is currently under way — wait until clear.
        case wait
        /// Crossed and clear — show the calm moment once and settle today.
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
        guard !input.settledDays.contains(today) else { return .none }
        let finishedEarlyToday = input.finishedEarlyDay == today
        guard finishedEarlyToday || input.focusedToday > 0 else { return .none }
        if input.isSessionActive || input.isInCall || input.isOnBreak
            || input.hasBreakDecision || input.isAbsent || input.hasHUD {
            return .wait
        }
        return .show
    }

    /// Detail copy for the calm end-of-day moment: focused time plus one true
    /// highlight from the existing Day Review reading, or neutral wording when
    /// Finish Day was chosen with no focus recorded today.
    static func momentDetail(focused: TimeInterval, highlight: String) -> String {
        guard focused > 0 else { return "No focus recorded today." }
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

    /// Whether Day Review should show the "First thing tomorrow" field for
    /// `reviewedDay`: Finish line must be on, the review must have been opened
    /// for today, and `reviewedDay`'s finish line must have been crossed (so a
    /// sheet opened before the line keeps the field once the line passes and
    /// across midnight, while turning the setting off hides it immediately).
    static func showsTomorrowField(reviewedDay: Date,
                                   openedOnCurrentDay: Bool,
                                   finishMinute: Int?,
                                   at now: Date,
                                   calendar: Calendar,
                                   finishedEarlyDay: CalendarDay?) -> Bool {
        guard let finishMinute, openedOnCurrentDay else { return false }
        let reviewed = CalendarDay(reviewedDay, calendar: calendar)
        if finishedEarlyDay == reviewed { return true }
        return now >= finishDate(for: finishMinute, on: reviewedDay, calendar: calendar)
    }

    /// Returns the reminder to show from `forDay` onwards (hidden after 7
    /// days), or nil when Finish line is off, absent, dismissed, not yet
    /// eligible, past 7 days, while a session is running, after today's finish
    /// line, or while an away question waits.
    static func activeMorningIntention(_ intention: TomorrowIntention?,
                                       finishLineEnabled: Bool,
                                       at now: Date,
                                       calendar: Calendar,
                                       isSessionActive: Bool,
                                       isAfterFinishLine: Bool,
                                       hasPendingDecision: Bool) -> TomorrowIntention? {
        guard finishLineEnabled, let intention, !intention.dismissed else { return nil }
        guard !isSessionActive, !isAfterFinishLine, !hasPendingDecision else { return nil }
        guard let from = intention.forDay.start(in: calendar),
              let to = CalendarDay(now, calendar: calendar).start(in: calendar),
              let days = calendar.dateComponents([.day], from: from, to: to).day,
              days >= 0, days < morningIntentionExpiryDays else {
            return nil
        }
        return intention
    }
}
