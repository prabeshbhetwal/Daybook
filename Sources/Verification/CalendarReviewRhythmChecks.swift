import Foundation

enum CalendarReviewRhythmChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Day Review offers tomorrow's longest clear stretch from fifteen minutes", tomorrowClearTime),
        ("Rhythm counts only remaining meeting time once across today's columns", rhythmMeetingTime),
        ("Rhythm describes upcoming meetings on the recorded time scale", rhythmReadout),
    ]

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private static func at(_ hour: Int, _ minute: Int = 0, day: Int = 10) -> Date {
        let components = DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute)
        return calendar.date(from: components) ?? SelfTest.base
    }

    private static func event(_ title: String, _ start: Date, _ end: Date) -> CalendarEvent {
        CalendarEvent(title: title, start: start, end: end, calendarID: "work")
    }

    private static func tomorrowClearTime() -> [String] {
        var problems: [String] = []
        let start = at(9, day: 11), end = at(11, day: 11)
        func glance(resumesAt minute: Int) -> CalendarGlance {
            CalendarPlan.glance(events: [
                event("Trail briefing", start, at(10, day: 11)),
                event("Map review", at(10, minute, day: 11), end),
            ], excludedCalendarIDs: [], now: at(19), finishLine: nil,
            tomorrowFinishLine: end, calendar: calendar)
        }
        let clear = glance(resumesAt: 15)
        expect(clear.tomorrow?.busy.count == 2, "the bar has two meeting blocks", &problems)
        expect(clear.tomorrowClearTime == DateInterval(start: at(10, day: 11), end: at(10, 15, day: 11)),
               "the gap is visible at exactly fifteen minutes", &problems)
        let tooShort = glance(resumesAt: 14)
        expect(tooShort.tomorrow?.longestClear?.duration == 14 * 60 && tooShort.tomorrowClearTime == nil,
               "a shorter gap reads as no clear time", &problems)
        expect(CalendarGlance().tomorrow == nil, "a day without a meeting has no calendar bar", &problems)
        return problems
    }

    private static func rhythmMeetingTime() -> [String] {
        var problems: [String] = []
        let events = [
            event("Morning notes", at(8, 30), at(10, 45)),
            event("Field notes", at(11), at(11, 50)),
            event("Map review", at(11, 30), at(12, 30)),
            event("Route planning", at(12, 15), at(12, 45)),
            event("Trail handoff", at(23, 45), at(0, 30, day: 11)),
            event("Tomorrow's briefing", at(9, day: 11), at(10, day: 11)),
        ]
        let now = at(11, 15).addingTimeInterval(25)
        let glance = CalendarPlan.glance(events: events, excludedCalendarIDs: [], now: now,
                                         finishLine: nil, tomorrowFinishLine: nil, calendar: calendar)
        let expected: [Date: TimeInterval] = [at(9): 45 * 60, at(12): 45 * 60, at(21): 15 * 60]
        expect(glance.rhythmMeetingSeconds == expected,
               "the remaining union is 45m on each side of noon and 15m before midnight", &problems)
        let atNoon = CalendarPlan.rhythmMeetingSeconds(in: glance.meetings, from: at(12), calendar: calendar)
        expect(atNoon[at(9)] == nil && atNoon[at(12)] == 45 * 60,
               "a column disappears from the meeting reading when its end arrives", &problems)
        return problems
    }

    private static func rhythmReadout() -> [String] {
        var problems: [String] = []
        let recorded: TimeInterval = 75 * 60
        let booked: TimeInterval = 45 * 60
        let current = RhythmBlock(start: at(9), end: at(12), seconds: recorded,
                                  focusSeconds: recorded, isAhead: false)
        let ahead = RhythmBlock(start: at(12), end: at(15), seconds: 0, focusSeconds: 0, isAhead: true)
        let past = RhythmBlock(start: at(12, day: 9), end: at(15, day: 9),
                               seconds: 0, focusSeconds: 0, isAhead: false)
        let meetings = [current.id: booked, ahead.id: booked]
        expect(TimeOfDayChart.readout(ahead, meetings: booked) == "still to come · 45m of meetings",
               "the upcoming readout includes the meeting duration", &problems)
        let spoken = DurationText.spoken(in: TimeOfDayChart.detail(current, meetings: booked))
        expect(spoken.contains("1 hour 15 minutes focus") && spoken.contains("45 minutes of meetings"),
               "the current column speaks both recorded and meeting time", &problems)
        expect(TimeOfDayChart.scaleLabel([current, ahead], meetingSeconds: meetings) == "Up to 2h",
               "the chart scale holds both recorded and upcoming time in a column", &problems)
        expect(TimeOfDayChart.scaleLabel([past], meetingSeconds: meetings) == nil,
               "today's meetings have no effect on a past day", &problems)
        return problems
    }
}
