import Foundation

/// Deterministic, EventKit-free calendar reader for snapshot scenes.
final class SnapshotCalendarReader: CalendarEventReading {
    var status: CalendarAuthorizationStatus
    var calendars: [CalendarInfo]
    var events: [CalendarEvent]

    init(status: CalendarAuthorizationStatus,
         calendars: [CalendarInfo] = [],
         events: [CalendarEvent] = []) {
        self.status = status
        self.calendars = calendars
        self.events = events
    }

    func authorizationStatus() -> CalendarAuthorizationStatus { status }
    func requestFullAccess(completion: @escaping (Bool) -> Void) { completion(status.canReadEvents) }
    func fetchSnapshot(from start: Date, to end: Date) -> (calendars: [CalendarInfo], events: [CalendarEvent]) {
        (calendars, events)
    }
    func observeChanges(_ handler: @escaping () -> Void) -> () -> Void { {} }
}

extension Snapshotter {
    static func beforeMeetingStore(for scenario: SnapshotScenario) -> SessionStore {
        let base = FixtureFactory.store(for: scenario == .beforeMeetingRunningSoon ? .running : .idleWithHistory)
        let now = base.now()
        let workCalendar = CalendarInfo(id: "cal-work", title: "Work")

        switch scenario {
        case .beforeMeetingSuggestion:
            // Seed 4 past sessions of "API review" with median 35 min and an open next step.
            let lengths: [TimeInterval] = [30 * 60, 35 * 60, 35 * 60, 40 * 60]
            var latestID: UUID?
            for (index, length) in lengths.enumerated() {
                let end = now.addingTimeInterval(-TimeInterval((lengths.count - index) * 7_200))
                let start = end.addingTimeInterval(-length)
                let record = SessionRecord(name: "API review", workType: .deepWork,
                                           start: start, end: end, workSeconds: length)
                base.engine.archive.append(record)
                latestID = record.id
            }
            if let latestID {
                _ = base.metadataArchive.update(latestID) {
                    $0.nextStep = SessionNextStep(text: "Finish error cases", savedAt: now.addingTimeInterval(-600))
                }
            }
            let meetingStart = now.addingTimeInterval(42 * 60)
            let reader = SnapshotCalendarReader(
                status: .fullAccess,
                calendars: [workCalendar],
                events: [CalendarEvent(title: "Design review", start: meetingStart,
                                       end: meetingStart.addingTimeInterval(3_600), calendarID: workCalendar.id)]
            )
            base.engine.store.useCalendar = true
            let access = CalendarAccess(reader: reader, isEnabled: { true }, now: { now },
                                        workQueue: { $0() }, deliver: { $0() })
            base.attach(calendar: access)
            base.refresh()
            return base

        case .beforeMeetingFreeTimeOnly:
            let meetingStart = now.addingTimeInterval(8 * 60)
            let reader = SnapshotCalendarReader(
                status: .fullAccess,
                calendars: [workCalendar],
                events: [CalendarEvent(title: "Design review", start: meetingStart,
                                       end: meetingStart.addingTimeInterval(1_800), calendarID: workCalendar.id)]
            )
            base.engine.store.useCalendar = true
            let access = CalendarAccess(reader: reader, isEnabled: { true }, now: { now },
                                        workQueue: { $0() }, deliver: { $0() })
            base.attach(calendar: access)
            base.refresh()
            return base

        case .beforeMeetingRunningSoon:
            let meetingStart = now.addingTimeInterval(4 * 60)
            let reader = SnapshotCalendarReader(
                status: .fullAccess,
                calendars: [workCalendar],
                events: [CalendarEvent(title: "Design review", start: meetingStart,
                                       end: meetingStart.addingTimeInterval(1_800), calendarID: workCalendar.id)]
            )
            base.engine.store.useCalendar = true
            let access = CalendarAccess(reader: reader, isEnabled: { true }, now: { now },
                                        workQueue: { $0() }, deliver: { $0() })
            base.attach(calendar: access)
            base.refresh()
            return base

        case .meetingUnderWay:
            attach([CalendarEvent(title: "Design review", start: now.addingTimeInterval(-4 * 60),
                                  end: now.addingTimeInterval(26 * 60), calendarID: workCalendar.id)], to: base)
            return base

        case .beforeMeetingPomodoro:
            base.engine.store.pomodoroPreset = .classic
            attach([CalendarEvent(title: "Design review", start: now.addingTimeInterval(60 * 60),
                                  end: now.addingTimeInterval(90 * 60), calendarID: workCalendar.id)], to: base)
            return base

        default:
            return base
        }
    }

    /// Midday, two meetings between now and a 5:30 pm finish line.
    static func meetingGoalPlanStore() -> SessionStore {
        let store = dayReadingStore(for: .storyDayMidday)
        store.engine.store.finishLineMinute = 17 * 60 + 30
        store.engine.store.dailyGoal = 5 * 3_600
        let now = store.now()
        attach([CalendarEvent(title: "Design review", start: now.addingTimeInterval(60 * 60),
                              end: now.addingTimeInterval(105 * 60), calendarID: "work"),
                CalendarEvent(title: "Planning", start: now.addingTimeInterval(210 * 60),
                              end: now.addingTimeInterval(270 * 60), calendarID: "work")], to: store)
        return store
    }

    private static func attach(_ events: [CalendarEvent], to store: SessionStore) {
        let now = store.now()
        store.engine.store.useCalendar = true
        store.attach(calendar: CalendarAccess(
            reader: SnapshotCalendarReader(status: .fullAccess, calendars: [CalendarInfo(id: "work", title: "Work")],
                                           events: events),
            isEnabled: { true }, now: { now }, workQueue: { $0() }, deliver: { $0() }))
        store.refresh()
    }

    static func reviewRhythmCalendarStore(for scenario: SnapshotScenario) -> SessionStore {
        let isReview = scenario == .reviewTomorrowCalendar
        let store = isReview ? finishLineStore(for: .finishLineReview) : dayReadingStore(for: .storyDayMidday)
        let now = store.now()
        let calendar = store.periodCalendar
        let day = isReview ? (calendar.date(byAdding: .day, value: 1, to: now) ?? now) : now
        let work = CalendarInfo(id: "cal-work", title: "Work")
        func at(_ hour: Int, _ minute: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        }
        let events: [CalendarEvent]
        if isReview {
            events = [
                CalendarEvent(title: "Trail briefing", start: at(9, 0), end: at(9, 45), calendarID: work.id),
                CalendarEvent(title: "Map review", start: at(12, 30), end: at(14, 0), calendarID: work.id),
                CalendarEvent(title: "Survey handoff", start: at(16, 0), end: at(16, 30), calendarID: work.id),
            ]
        } else {
            events = [
                CalendarEvent(title: "Route planning", start: at(12, 30), end: at(13, 15), calendarID: work.id),
                CalendarEvent(title: "Field notes", start: at(14, 45), end: at(16, 0), calendarID: work.id),
            ]
        }
        attach(events, to: store)
        return store
    }

    static func beforeMeetingCalendarAccess(for scenario: SnapshotScenario) -> CalendarAccess {
        let reader: SnapshotCalendarReader
        switch scenario {
        case .beforeMeetingSettingsDenied:
            reader = SnapshotCalendarReader(status: .denied)
        case .beforeMeetingSettingsCalendars:
            reader = SnapshotCalendarReader(status: .fullAccess, calendars: [
                CalendarInfo(id: "family-icloud", title: "Family", account: "iCloud"),
                CalendarInfo(id: "family-google", title: "Family", account: "Google"),
                CalendarInfo(id: "work", title: "Work", account: "Google"),
            ])
        default:
            return .inert
        }
        return CalendarAccess(reader: reader, isEnabled: { true }, workQueue: { $0() }, deliver: { $0() })
    }
}
