import Foundation

/// A stretch of a day with the meetings in it, and what they leave clear.
struct CalendarStretch: Equatable {
    let range: DateInterval
    /// Meetings cut to the stretch and joined where they overlap, earliest first.
    let busy: [DateInterval]
    /// What the meetings leave, earliest first.
    let clear: [DateInterval]

    var clearSeconds: TimeInterval { clear.reduce(0) { $0 + $1.duration } }
    /// The longest time with no meeting; the earlier of two the same.
    var longestClear: DateInterval? {
        clear.reduce(nil) { best, next in next.duration > (best?.duration ?? 0) ? next : best }
    }

    init(range: DateInterval, meetings: [UpcomingMeeting]) {
        self.range = range
        busy = AgentLane.merged(meetings.compactMap { meeting in
            let start = max(range.start, meeting.start), end = min(range.end, meeting.end)
            return end > start ? DateInterval(start: start, end: end) : nil
        })
        clear = range.duration > 0 ? AgentLane.subtracting(busy, from: [range]).filter { $0.duration > 0 } : []
    }
}

/// What the calendar says about today and tomorrow, for the surfaces that plan
/// around it. In memory only.
struct CalendarGlance: Equatable {
    /// Every meeting read, from the calendars left on, earliest first.
    var meetings: [UpcomingMeeting] = []
    /// The meeting going on now.
    var underWay: UpcomingMeeting?
    /// Whole minutes since it began.
    var underWayMinutes: Int?
    /// The next meeting within the three hours Focus looks ahead.
    var next: UpcomingMeeting?
    /// From now to today's finish line, when one is set and still ahead.
    var untilFinish: CalendarStretch?
    /// Tomorrow's working day, when it holds a meeting.
    var tomorrow: CalendarStretch?
    /// Today's remaining meeting seconds, keyed by the start of each Rhythm column.
    var rhythmMeetingSeconds: [Date: TimeInterval] = [:]

    var tomorrowClearTime: DateInterval? {
        guard let longest = tomorrow?.longestClear, longest.duration >= 15 * 60 else { return nil }
        return longest
    }
}

/// Pure rules for planning around meetings. A meeting here is at most three
/// hours long: a longer event is a block of the day, such as a shift, that
/// holds other work.
enum CalendarPlan {
    /// Tomorrow's bar runs from nine to the finish line, or to five without
    /// one, and reaches further for a meeting outside them.
    static let dayStartMinute = 9 * 60
    static let dayEndMinute = 17 * 60

    static func meetings(from events: [CalendarEvent],
                         excludedCalendarIDs: Set<String> = []) -> [UpcomingMeeting] {
        events.filter {
            $0.countsAsMeeting && !excludedCalendarIDs.contains($0.calendarID)
                && $0.end.timeIntervalSince($0.start) <= BeforeMeeting.lookahead
        }
        .sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            if lhs.end != rhs.end { return lhs.end < rhs.end }
            return lhs.title < rhs.title
        }
        .map { event in
            let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return UpcomingMeeting(title: title.isEmpty ? "Meeting" : title, start: event.start, end: event.end)
        }
    }

    /// The meeting going on at `moment`; of two, the one that began last, which
    /// is the one just joined.
    static func underWay(in meetings: [UpcomingMeeting], at moment: Date) -> UpcomingMeeting? {
        meetings.last { $0.start <= moment && moment < $0.end }
    }

    /// The meeting an absence most likely was, cut to the absence: the one it
    /// shares the most time with, of those it covers at least half of or that
    /// cover at least half of it. Nil when what is shared is too short to save.
    static func meeting(during absence: DateInterval, in meetings: [UpcomingMeeting],
                        minimum: TimeInterval) -> UpcomingMeeting? {
        var best: UpcomingMeeting?
        for meeting in meetings {
            let start = max(absence.start, meeting.start), end = min(absence.end, meeting.end)
            let shared = end.timeIntervalSince(start)
            guard shared > 0, shared >= minimum,
                  shared * 2 >= min(meeting.end.timeIntervalSince(meeting.start), absence.duration),
                  shared > (best.map { $0.end.timeIntervalSince($0.start) } ?? 0) else { continue }
            best = UpcomingMeeting(title: meeting.title, start: start, end: end)
        }
        return best
    }

    /// Whether `length` ends before the next meeting starts.
    static func fits(_ length: TimeInterval, before next: UpcomingMeeting?, from moment: Date) -> Bool {
        next.map { length <= $0.start.timeIntervalSince(moment) } ?? true
    }

    /// Whole Pomodoro rounds that end before `next`, with breaks between them
    /// only: the last round's break can run into the meeting.
    static func roundsThatFit(before next: UpcomingMeeting?, from moment: Date,
                              work: TimeInterval, rest: TimeInterval,
                              longRest: TimeInterval? = nil, every: Int? = nil) -> Int? {
        guard let next, work > 0 else { return nil }
        let gap = next.start.timeIntervalSince(moment)
        var rounds = 0, used: TimeInterval = 0
        while used + work <= gap {
            rounds += 1
            let isLong = every.map { $0 > 0 && rounds % $0 == 0 } ?? false
            used += work + max(0, isLong ? longRest ?? rest : rest)
        }
        return rounds
    }

    static func rhythmMeetingSeconds(in meetings: [UpcomingMeeting], from minute: Date,
                                     calendar: Calendar) -> [Date: TimeInterval] {
        guard !meetings.isEmpty else { return [:] }
        var seconds: [Date: TimeInterval] = [:]
        for column in Rhythm.blockRanges(on: minute, calendar: calendar) where column.end > minute {
            let range = DateInterval(start: max(column.start, minute), end: column.end)
            let stretch = CalendarStretch(range: range, meetings: meetings)
            let busySeconds = stretch.busy.reduce(0.0) { $0 + $1.duration }
            if busySeconds > 0 { seconds[column.start] = busySeconds }
        }
        return seconds
    }

    static func glance(events: [CalendarEvent], excludedCalendarIDs: Set<String>, now: Date,
                       finishLine: Date?, tomorrowFinishLine: Date?, calendar: Calendar) -> CalendarGlance {
        let meetings = meetings(from: events, excludedCalendarIDs: excludedCalendarIDs)
        // To the minute, so the surfaces are told once a minute and not once a second.
        let minute = calendar.dateInterval(of: .minute, for: now)?.start ?? now
        let current = underWay(in: meetings, at: now)
        // An all-afternoon block is not a meeting to plan around, here as above.
        let planned = events.filter { $0.end.timeIntervalSince($0.start) <= BeforeMeeting.lookahead }
        return CalendarGlance(
            meetings: meetings,
            underWay: current,
            underWayMinutes: current.map { Int(now.timeIntervalSince($0.start) / 60) },
            next: BeforeMeeting.nextMeeting(from: planned, now: now, excludedCalendarIDs: excludedCalendarIDs),
            untilFinish: finishLine.flatMap { finish in
                finish > minute ? CalendarStretch(range: DateInterval(start: minute, end: finish), meetings: meetings) : nil
            },
            tomorrow: tomorrow(after: now, meetings: meetings, finishLine: tomorrowFinishLine, calendar: calendar),
            rhythmMeetingSeconds: rhythmMeetingSeconds(in: meetings, from: minute, calendar: calendar))
    }

    private static func tomorrow(after now: Date, meetings: [UpcomingMeeting], finishLine: Date?,
                                 calendar: Calendar) -> CalendarStretch? {
        guard let day = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)),
              let bounds = calendar.dateInterval(of: .day, for: day) else { return nil }
        let held = meetings.filter { $0.start >= bounds.start && $0.start < bounds.end }
        guard let first = held.first, let last = held.map(\.end).max() else { return nil }
        func at(_ minute: Int) -> Date {
            calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day) ?? day
        }
        let start = min(at(dayStartMinute), first.start)
        let end = min(bounds.end, max(finishLine ?? at(dayEndMinute), last))
        return end > start ? CalendarStretch(range: DateInterval(start: start, end: end), meetings: held) : nil
    }
}
