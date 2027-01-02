import Foundation

/// The rules every surface that plans around meetings shares.
enum CalendarPlanChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Meetings leave the right time clear, before the finish line and tomorrow", clearTime),
        ("A meeting explains an absence only when the two mostly overlap", meetingDuringAbsence),
        ("Breaks and Pomodoro rounds fit before a meeting to the minute", fitting),
    ]

    private static var calendar: Calendar { Calendar.current }
    /// Ten in the morning on an ordinary day, away from any clock change.
    private static var ten: Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 10)) ?? SelfTest.base
    }

    private static func event(_ title: String, _ from: Double, _ to: Double, calendar: String = "work",
                              free: Bool = false) -> CalendarEvent {
        CalendarEvent(title: title, start: ten.addingTimeInterval(from * 60), end: ten.addingTimeInterval(to * 60),
                      calendarID: calendar, isFree: free)
    }

    private static func clearTime() -> [String] {
        var problems: [String] = []
        let tomorrow = 24.0 * 60
        let events = [
            event("Overlap", 90, 150), event("Review", 60, 120), event("Shift", -60, 420),
            event("Free", 200, 230, free: true), event("Off", 200, 230, calendar: "off"),
            event("  ", tomorrow - 90, tomorrow - 60), event("Planning", tomorrow + 120, tomorrow + 180),
        ]
        let glance = CalendarPlan.glance(events: events, excludedCalendarIDs: ["off"],
                                         now: ten.addingTimeInterval(20), finishLine: ten.addingTimeInterval(7 * 3_600),
                                         tomorrowFinishLine: nil, calendar: calendar)
        expect(glance.meetings.map(\.title) == ["Review", "Overlap", "Meeting", "Planning"],
               "sorted, without the shift, the free or the turned-off one, got \(glance.meetings.map(\.title))", &problems)
        expect(glance.underWay == nil && glance.next?.title == "Review", "a shift is not a meeting under way", &problems)
        expect(glance.untilFinish?.busy.count == 1 && glance.untilFinish?.clearSeconds == 5.5 * 3_600,
               "seven hours less the joined 90 minutes, got \(String(describing: glance.untilFinish?.clearSeconds))", &problems)
        // Tomorrow: 8:30 to 5, with 8:30-9 and 12-1 taken.
        let day = glance.tomorrow
        expect(day?.range == DateInterval(start: ten.addingTimeInterval((tomorrow - 90) * 60),
                                          end: ten.addingTimeInterval((tomorrow + 420) * 60)),
               "tomorrow reaches back to its first meeting, got \(String(describing: day?.range))", &problems)
        expect(day?.longestClear?.duration == 4 * 3_600, "the longest clear time is the afternoon", &problems)

        let block = CalendarPlan.glance(events: [event("On Call", 20, 260), event("Review", 60, 120)],
                                        excludedCalendarIDs: [], now: ten, finishLine: nil,
                                        tomorrowFinishLine: nil, calendar: calendar)
        expect(block.next?.title == "Review",
               "a four-hour block must not shorten breaks and rounds, got \(String(describing: block.next?.title))", &problems)

        let during = CalendarPlan.glance(events: events, excludedCalendarIDs: [], now: ten.addingTimeInterval(95 * 60),
                                         finishLine: nil, tomorrowFinishLine: nil, calendar: calendar)
        expect(during.underWay?.title == "Overlap" && during.untilFinish == nil,
               "the meeting just joined is the one under way", &problems)
        let empty = CalendarPlan.glance(events: [], excludedCalendarIDs: [], now: ten, finishLine: ten,
                                        tomorrowFinishLine: nil, calendar: calendar)
        expect(empty == CalendarGlance(), "no meetings and a crossed finish line say nothing", &problems)
        expect(CalendarAccess.fetchEnd(from: ten) == calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: ten)),
               "the fetch reaches the end of tomorrow", &problems)
        return problems
    }

    private static func meetingDuringAbsence() -> [String] {
        var problems: [String] = []
        let meetings = CalendarPlan.meetings(from: [event("Standup", 0, 15), event("Review", 20, 65)])
        func held(_ from: Double, _ to: Double) -> UpcomingMeeting? {
            CalendarPlan.meeting(during: DateInterval(start: ten.addingTimeInterval(from * 60),
                                                      end: ten.addingTimeInterval(to * 60)),
                                 in: meetings, minimum: 300)
        }
        let whole = held(-5, 70)
        expect(whole?.title == "Review" && whole?.start == meetings[1].start && whole?.end == meetings[1].end,
               "the longer of two, at its own times, got \(String(describing: whole))", &problems)
        let partly = held(30, 120)
        expect(partly?.title == "Review" && partly?.start == ten.addingTimeInterval(30 * 60),
               "cut to the absence, got \(String(describing: partly))", &problems)
        expect(held(55, 200) == nil, "ten minutes of a 45-minute meeting is not the meeting", &problems)
        expect(held(40, 50)?.title == "Review", "an absence wholly inside a meeting is the meeting", &problems)
        expect(held(21, 24) == nil, "too short to save", &problems)
        expect(held(70, 200) == nil, "no meeting, nothing offered", &problems)
        return problems
    }

    private static func fitting() -> [String] {
        var problems: [String] = []
        let next = UpcomingMeeting(title: "Review", start: ten.addingTimeInterval(55 * 60), end: ten.addingTimeInterval(90 * 60))
        expect(CalendarPlan.fits(55 * 60, before: next, from: ten) && !CalendarPlan.fits(56 * 60, before: next, from: ten)
               && CalendarPlan.fits(9_999, before: nil, from: ten), "a break may end as the meeting starts", &problems)
        func rounds(_ work: Double, _ rest: Double) -> Int? {
            CalendarPlan.roundsThatFit(before: next, from: ten, work: work * 60, rest: rest * 60)
        }
        expect(rounds(25, 5) == 2, "25, 5, 25 ends on time, got \(String(describing: rounds(25, 5)))", &problems)
        expect(rounds(25, 6) == 1 && rounds(60, 5) == 0, "a minute over does not fit", &problems)
        let afternoon = UpcomingMeeting(title: "Review", start: ten.addingTimeInterval(150 * 60),
                                        end: ten.addingTimeInterval(180 * 60))
        expect(CalendarPlan.roundsThatFit(before: afternoon, from: ten, work: 1_500, rest: 300,
                                          longRest: 900, every: 4) == 4,
               "the long break after the fourth round leaves no time for a fifth", &problems)
        expect(CalendarPlan.roundsThatFit(before: nil, from: ten, work: 1_500, rest: 300) == nil,
               "no meeting, nothing to say", &problems)
        return problems
    }
}
