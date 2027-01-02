import Foundation

/// "How long have I got?" holds up through a calendar sync, a long block of
/// the day and a break, and the calendars you turned off stay off.
enum CalendarPurposeChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A calendar sync never blanks the meeting card or the calendar list", syncKeepsWhatWasRead),
        ("Calendars with the same name say which account they are from", sameNamedCalendars),
        ("A calendar turned off stays off when a sync gives it a new identifier", turnedOffStaysOff),
        ("A long block of the day leaves its meetings and suggestions, and a meeting holds only suggestions",
         eventsUnderWay),
        ("The menu bar counts down the last 5 minutes before a meeting, on a break too, without its name",
         menuBarCountdown),
    ]

    @MainActor private struct Fixture {
        let clock = TestClock(SelfTest.anchoredNow())
        let suite = "fc-selftest-calendar-purpose-\(UUID().uuidString)"
        let persistence: PersistenceStore
        let store: SessionStore
        let reader = SnapshotCalendarReader(status: .fullAccess)

        init?() {
            guard let defaults = MemoryDefaults.suite(named: suite) else { return nil }
            let clock = self.clock
            persistence = PersistenceStore(defaults: defaults)
            persistence.useCalendar = true
            let engine = SessionEngine(store: persistence, archive: SelfTest.makeArchive(clock),
                                       ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
        }

        func attach(workQueue: @escaping (@escaping () -> Void) -> Void = { $0() }) -> CalendarAccess {
            let clock = self.clock, persistence = self.persistence, store = self.store
            let access = CalendarAccess(reader: reader, isEnabled: { persistence.useCalendar },
                                        now: { clock.value }, workQueue: workQueue, deliver: { $0() })
            access.onUpdated = { [weak store] in store?.handleCalendarUpdate() }
            store.attach(calendar: access)
            store.handleCalendarUpdate()
            return access
        }

        func event(_ title: String, in minutes: Double, lasting length: Double = 30,
                   calendar: String = "work") -> CalendarEvent {
            let start = clock.value.addingTimeInterval(minutes * 60)
            return CalendarEvent(title: title, start: start, end: start.addingTimeInterval(length * 60),
                                 calendarID: calendar)
        }

        func close() { MemoryDefaults.remove(named: suite) }
    }

    private static func syncKeepsWhatWasRead() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = Fixture() else { return ["no isolated defaults"] }
            defer { f.close() }
            f.reader.calendars = [CalendarInfo(id: "work", title: "Work")]
            f.reader.events = [f.event("Design review", in: 40)]
            var pending: [() -> Void] = []
            let access = f.attach(workQueue: { pending.append($0) })
            while !pending.isEmpty { pending.removeFirst()() }
            expect(f.store.beforeMeetingCard?.meeting.title == "Design review", "the first read shows its meeting", &problems)

            f.reader.events = [f.event("Moved review", in: 50)]
            for _ in 0..<3 { access.invalidateAndRefreshIfEnabled() }
            expect(f.store.beforeMeetingCard?.meeting.title == "Design review" && access.calendars.count == 1,
                   "a burst of changes must leave the card and list up, got \(String(describing: f.store.beforeMeetingCard?.headline)) and \(access.calendars.count) calendars",
                   &problems)
            while !pending.isEmpty { pending.removeFirst()() }
            expect(f.store.beforeMeetingCard?.meeting.title == "Moved review",
                   "the new read replaces the old one, got \(String(describing: f.store.beforeMeetingCard?.headline))", &problems)

            f.reader.status = .denied
            access.invalidateAndRefreshIfEnabled()
            expect(f.store.beforeMeetingCard == nil && access.events.isEmpty && access.calendars.isEmpty,
                   "losing access still clears everything at once", &problems)
            return problems
        }
    }

    private static func sameNamedCalendars() -> [String] {
        var problems: [String] = []
        let calendars = [
            CalendarInfo(id: "1", title: "Family", account: "iCloud"),
            CalendarInfo(id: "2", title: "family", account: "Google"),
            CalendarInfo(id: "3", title: "Work", account: "Google"),
        ]
        let notes = calendars.map { $0.accountNote(in: calendars) }
        expect(notes == ["iCloud", "Google", nil], "only same-named calendars name their account, got \(notes)", &problems)
        return problems
    }

    private static func turnedOffStaysOff() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = Fixture() else { return ["no isolated defaults"] }
            defer { f.close() }
            let other = CalendarInfo(id: "other", title: "Family", account: "Google")
            f.reader.calendars = [CalendarInfo(id: "old", title: "Family", account: "iCloud"), other]
            let access = f.attach()
            f.persistence.excludedCalendarIDs = ["old"]

            // The sync takes the calendar away first, and brings it back under a new identifier.
            f.reader.calendars = [other]
            access.invalidateAndRefreshIfEnabled()
            f.reader.calendars = [CalendarInfo(id: "new", title: "Family", account: "iCloud"), other]
            f.reader.events = [f.event("Swimming", in: 20, calendar: "new")]
            access.invalidateAndRefreshIfEnabled()
            let excluded = f.persistence.excludedCalendarIDs
            expect(excluded.contains("new") && !excluded.contains("other"),
                   "the same calendar stays off and its namesake stays on, got \(excluded.sorted())", &problems)
            expect(f.store.beforeMeetingCard == nil, "its events stay out of Focus", &problems)

            // Turned back on by hand, it stays on.
            f.persistence.excludedCalendarIDs.remove("new")
            access.invalidateAndRefreshIfEnabled()
            expect(!f.persistence.excludedCalendarIDs.contains("new"), "turning it on again must hold", &problems)

            // Two that look the same, one of them off: neither is hidden by guesswork.
            var memory = CalendarExclusionMemory()
            func twins(_ first: String, _ second: String) -> [CalendarInfo] {
                [first, second].map { CalendarInfo(id: $0, title: "Family", account: "iCloud") }
            }
            _ = memory.replacements(in: twins("a", "b"), excluded: ["a"])
            let guessed = memory.replacements(in: twins("c", "d"), excluded: ["a"])
            expect(guessed.isEmpty, "a calendar left on must not be turned off, got \(guessed.sorted())", &problems)

            // Two off that look the same, back one sync apart: both stay off, and a third is new.
            var apart = CalendarExclusionMemory()
            var off: Set<String> = ["a", "b"]
            _ = apart.replacements(in: twins("a", "b"), excluded: off)
            off.formUnion(apart.replacements(in: [twins("c", "d")[0]], excluded: off))
            off.formUnion(apart.replacements(in: twins("c", "d"), excluded: off))
            expect(off.isSuperset(of: ["c", "d"]), "both namesakes stay off across two syncs, got \(off.sorted())", &problems)
            expect(apart.replacements(in: twins("c", "d") + [twins("e", "f")[0]], excluded: off).isEmpty,
                   "a third of that name is a new calendar", &problems)
            return problems
        }
    }

    private static func eventsUnderWay() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = Fixture() else { return ["no isolated defaults"] }
            defer { f.close() }
            let now = f.clock.value
            for daysAgo in [3.0, 2.0, 0.02] {
                let end = now.addingTimeInterval(-daysAgo * 86_400)
                f.store.engine.archive.append(SessionRecord(
                    name: "API review", workType: .deepWork, start: end.addingTimeInterval(-1_200), end: end,
                    workSeconds: 1_200))
            }
            let shift = f.event("Work", in: -60, lasting: 480)
            let next = f.event("Design review", in: 42)
            f.reader.events = [shift, next]
            let access = f.attach()
            f.store.refresh()
            expect(f.store.beforeMeetingCard?.meeting.title == "Design review",
                   "a work block must not hide the meeting inside it", &problems)
            expect(f.store.beforeMeetingCard?.suggestion?.candidate.name == "API review",
                   "a work block must leave the suggestion, got \(String(describing: f.store.beforeMeetingCard?.suggestion))",
                   &problems)

            f.reader.events = [f.event("Standup", in: -10), next]
            access.invalidateAndRefreshIfEnabled()
            expect(f.store.beforeMeetingCard?.meeting.title == "Design review"
                   && f.store.beforeMeetingCard?.suggestion == nil,
                   "during a meeting the next one shows with no work to start", &problems)
            return problems
        }
    }

    private static func menuBarCountdown() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = Fixture() else { return ["no isolated defaults"] }
            defer { f.close() }
            f.reader.events = [f.event("Quarterly secret", in: 6)]
            let access = f.attach()
            f.store.refresh()
            expect(MenuBarDisplay(f.store).meetingText == nil, "nothing in the menu bar at 6 minutes", &problems)

            f.clock.advance(60)
            f.store.updateTimeDrivenFigures()
            var display = MenuBarDisplay(f.store)
            expect(display.meetingText == "Meeting 5m", "idle at 5 minutes, got \(display.meetingText ?? "nil")", &problems)
            expect(display.accessibilityLabel.contains("Next meeting in 5 minutes")
                   && !display.accessibilityLabel.contains("secret"),
                   "spoken without the name, got \(display.accessibilityLabel)", &problems)

            f.store.startBreak()
            f.clock.advance(60)
            f.store.updateTimeDrivenFigures()
            display = MenuBarDisplay(f.store)
            expect(display.isOnBreak && display.meetingText == "Meeting 4m",
                   "on a break at 4 minutes, got \(display.meetingText ?? "nil")", &problems)

            f.clock.advance(3 * 60)
            f.store.updateTimeDrivenFigures()
            expect(MenuBarDisplay(f.store).accessibilityLabel.contains("Next meeting in 1 minute."),
                   "one minute, got \(MenuBarDisplay(f.store).accessibilityLabel)", &problems)
            f.clock.advance(60)
            expect(f.store.needsBeforeMeetingTicker, "the clock must run until the countdown has cleared", &problems)
            f.store.updateTimeDrivenFigures()
            expect(MenuBarDisplay(f.store).meetingText == nil, "gone when the meeting starts", &problems)
            expect(f.store.calendarGlance?.underWay != nil && f.store.needsBeforeMeetingTicker,
                   "the clock runs through the meeting, so its end shows", &problems)
            f.clock.advance(30 * 60)
            f.store.updateTimeDrivenFigures()
            expect(f.store.calendarGlance?.underWay == nil && !f.store.needsBeforeMeetingTicker,
                   "and rests once it is over", &problems)
            _ = access
            return problems
        }
    }
}
