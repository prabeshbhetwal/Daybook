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

        case .beforeMeetingPomodoro:
            let meetingStart = now.addingTimeInterval(60 * 60)
            let reader = SnapshotCalendarReader(
                status: .fullAccess,
                calendars: [workCalendar],
                events: [CalendarEvent(title: "Design review", start: meetingStart,
                                       end: meetingStart.addingTimeInterval(1_800), calendarID: workCalendar.id)]
            )
            base.engine.store.useCalendar = true
            base.engine.store.pomodoroPreset = .classic
            let access = CalendarAccess(reader: reader, isEnabled: { true }, now: { now },
                                        workQueue: { $0() }, deliver: { $0() })
            base.attach(calendar: access)
            base.refresh()
            return base

        default:
            return base
        }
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
