import Foundation
import AppKit
import SwiftUI

/// Breaks and Pomodoro plan honestly around meetings: offered lengths past the
/// next meeting stay disabled with a quiet reason, one-click Take a Break fits
/// without rewriting the rhythm's suggestion, break reminders wait during a
/// meeting while a running break still ends on time, and Pomodoro counts whole
/// rounds that fit without naming any meeting.
enum CalendarBreakPomodoroChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Break options disable lengths past the next meeting and explain why", breakOptionsDisableLengthsPastMeeting),
        ("One-click Take a Break fits before a meeting while leaving the rhythm's suggestion and explicit lengths alone",
         takeBreakFitsWithoutChangingSuggestion),
        ("Break reminders wait during a meeting and appear once it ends, while a running break still ends on time",
         breakRemindersWaitDuringMeetingNotBreakOver),
        ("Pomodoro counts how many full rounds fit before the next meeting using the chosen lengths, without naming it",
         pomodoroRoundsBeforeMeeting),
    ]

    private final class Box<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    @MainActor private struct Fixture {
        let anchor: Date
        let clock: TestClock
        let suite = "fc-selftest-calendar-break-pomo-\(UUID().uuidString)"
        let persistence: PersistenceStore
        let store: SessionStore
        let usage: AppUsageArchive
        let idle = Box<TimeInterval>(0)
        let reader = SnapshotCalendarReader(status: .fullAccess)

        init?() {
            guard let defaults = MemoryDefaults.suite(named: suite) else { return nil }
            let start = SelfTest.anchoredNow()
            let clock = TestClock(start)
            self.anchor = start
            self.clock = clock
            persistence = PersistenceStore(defaults: defaults)
            persistence.useCalendar = true
            let engine = SessionEngine(store: persistence, archive: SelfTest.makeArchive(clock),
                                       ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let idle = self.idle
            store = SessionStore(engine: engine, schedulesTicker: false,
                                 now: { clock.value },
                                 idle: IdleMonitor(idleSeconds: { idle.value }),
                                 readDisplayAwake: { true })
            usage = AppUsageArchive(directory: SelfTest.scratchDirectory(), now: { clock.value })
            store.usage = usage
        }

        @discardableResult
        func attach() -> CalendarAccess {
            let clock = self.clock, persistence = self.persistence, store = self.store
            let access = CalendarAccess(reader: reader, isEnabled: { persistence.useCalendar },
                                        now: { clock.value }, workQueue: { $0() }, deliver: { $0() })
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

        func work(_ fromMinutes: Double, _ toMinutes: Double) {
            usage.record(AppUsageSession(bundleID: "com.example.editor", appName: "Editor",
                                         start: anchor.addingTimeInterval(fromMinutes * 60),
                                         end: anchor.addingTimeInterval(toMinutes * 60)))
        }

        func close() { MemoryDefaults.remove(named: suite) }
    }

    private static func breakOptionsDisableLengthsPastMeeting() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = Fixture() else { return ["no isolated defaults"] }
            defer { f.close() }
            let access = f.attach()
            f.store.refresh()

            expect(BreakChoice.options.allSatisfy { f.store.breakLengthFits($0.length) },
                   "with no meeting every break length fits", &problems)
            expect(f.store.breakMeetingNote == nil,
                   "with no meeting no disabled note appears, got \(String(describing: f.store.breakMeetingNote))", &problems)

            f.reader.events = [f.event("Design review", in: 12)]
            access.invalidateAndRefreshIfEnabled()
            expect(f.store.breakLengthFits(300) && f.store.breakLengthFits(600)
                   && !f.store.breakLengthFits(900) && !f.store.breakLengthFits(1_800),
                   "12 minutes before a meeting fits 5m and 10m but not 15m or 30m", &problems)
            expect(f.store.breakMeetingNote == "Meeting in 12 min",
                   "disabled note must say Meeting in 12 min without the title, got \(String(describing: f.store.breakMeetingNote))",
                   &problems)

            // 14m 30s before a meeting: 15m is disabled, so the note must not round up to 15 min.
            f.reader.events = [f.event("Design review", in: 14.5)]
            access.invalidateAndRefreshIfEnabled()
            expect(!f.store.breakLengthFits(900) && f.store.breakMeetingNote == "Meeting in 14 min",
                   "14m 30s disables 15m and reports 14 min, got \(String(describing: f.store.breakMeetingNote))", &problems)

            // Exactly 30 minutes before a meeting: every offered length fits, so the note clears.
            f.reader.events = [f.event("Design review", in: 30)]
            access.invalidateAndRefreshIfEnabled()
            expect(BreakChoice.options.allSatisfy { f.store.breakLengthFits($0.length) }
                   && f.store.breakMeetingNote == nil,
                   "30 minutes fits every offered length and clears the note", &problems)

            // Under 5 minutes: all offered lengths are disabled and the note still explains why.
            f.reader.events = [f.event("Design review", in: 3)]
            access.invalidateAndRefreshIfEnabled()
            expect(BreakChoice.options.allSatisfy { !f.store.breakLengthFits($0.length) }
                   && f.store.breakMeetingNote == "Meeting in 3 min",
                   "3 minutes disables every length and explains why, got \(String(describing: f.store.breakMeetingNote))",
                   &problems)

            // Turning the calendar off restores all lengths and clears the note.
            f.persistence.useCalendar = false
            f.store.handleCalendarUpdate()
            expect(BreakChoice.options.allSatisfy { f.store.breakLengthFits($0.length) }
                   && f.store.breakMeetingNote == nil,
                   "turning the calendar off lifts break restrictions", &problems)
            return problems
        }
    }

    private static func takeBreakFitsWithoutChangingSuggestion() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = Fixture() else { return ["no isolated defaults"] }
            defer { f.close() }
            var schedule = f.persistence.breakSchedule
            schedule.rhythm = .custom
            schedule.custom.breakMinutes = 15
            f.persistence.breakSchedule = schedule
            let access = f.attach()
            f.store.refresh()
            expect(f.store.suggestedBreakLength == 900,
                   "custom 15-minute rhythm publishes 900s, got \(f.store.suggestedBreakLength)", &problems)

            // Meeting in 12 minutes: one-click Take a Break starts 10m while suggestedBreakLength stays 15m.
            f.reader.events = [f.event("Design review", in: 12)]
            access.invalidateAndRefreshIfEnabled()
            f.store.refresh()
            expect(f.store.suggestedBreakLength == 900,
                   "suggestedBreakLength stays 15m before a 12m meeting, got \(f.store.suggestedBreakLength)", &problems)
            expect(f.store.takeBreakLength == 600,
                   "one-click Take a Break steps down to 10m, got \(f.store.takeBreakLength)", &problems)
            let fittedDescription = FocusTakeBreakMenu.takeBreakDescription(length: f.store.takeBreakLength)
            expect(fittedDescription == "Starts a 10-minute break",
                   "tooltip and VoiceOver hint must name 10m, got \(fittedDescription)", &problems)
            f.store.startBreak()
            expect(f.store.activeBreak?.plannedLength == 600,
                   "one-click Take a Break must start a 10m break, got \(String(describing: f.store.activeBreak?.plannedLength))",
                   &problems)
            f.store.endBreak()

            // An explicitly chosen length is never changed.
            f.store.startBreak(length: 900)
            expect(f.store.activeBreak?.plannedLength == 900,
                   "an explicitly chosen 15m break must stay 15m, got \(String(describing: f.store.activeBreak?.plannedLength))",
                   &problems)
            f.store.endBreak()

            // Meeting in 3 minutes: no offered length fits, so one-click behaves as today (15m).
            f.reader.events = [f.event("Design review", in: 3)]
            access.invalidateAndRefreshIfEnabled()
            f.store.refresh()
            expect(f.store.takeBreakLength == 900,
                   "when no offered length fits, Take a Break keeps 15m, got \(f.store.takeBreakLength)", &problems)
            let fallbackDescription = FocusTakeBreakMenu.takeBreakDescription(length: f.store.takeBreakLength)
            expect(fallbackDescription == "Starts a 15-minute break",
                   "tooltip and hint match the fallback length, got \(fallbackDescription)", &problems)
            f.store.startBreak()
            expect(f.store.activeBreak?.plannedLength == 900,
                   "when no offered length fits, startBreak starts 15m, got \(String(describing: f.store.activeBreak?.plannedLength))",
                   &problems)
            f.store.endBreak()

            // Meeting in 20 minutes: suggested 15m fits as-is.
            f.reader.events = [f.event("Design review", in: 20)]
            access.invalidateAndRefreshIfEnabled()
            f.store.refresh()
            expect(f.store.takeBreakLength == 900,
                   "when 15m fits before a 20m meeting, Take a Break keeps 15m, got \(f.store.takeBreakLength)", &problems)

            let host = NSHostingView(rootView: FocusTakeBreakMenu(store: f.store))
            host.frame = NSRect(x: 0, y: 0, width: 220, height: 48)
            host.layoutSubtreeIfNeeded()
            expect(host.fittingSize.height > 0, "FocusTakeBreakMenu failed layout", &problems)
            return problems
        }
    }

    private static func breakRemindersWaitDuringMeetingNotBreakOver() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = Fixture() else { return ["no isolated defaults"] }
            defer { f.close() }

            // Continuous work makes a break reminder due while a 30-minute meeting is under way.
            f.work(-55, 0)
            f.reader.events = [f.event("Standup", in: -5, lasting: 30)]
            f.attach()

            let hud = RewardHUD()
            var shown: [BreakPrompt] = []
            f.store.onBreakDue = { prompt in
                let reaches = AppCoordinator.breakReminderReachesScreen(
                    store: f.store, screenLocked: false, displayAsleep: false, machineSleeping: false)
                return AppCoordinator.deliverBreakReminder(prompt, reachesScreen: reaches, hud: hud) {
                    shown.append(prompt)
                }
            }

            expect(f.store.calendarGlance?.underWay?.title == "Standup",
                   "calendarGlance must report the meeting under way", &problems)
            expect(!AppCoordinator.breakReminderReachesScreen(
                store: f.store, screenLocked: false, displayAsleep: false, machineSleeping: false),
                   "break reminders must wait during a calendar meeting", &problems)
            expect(AppCoordinator.breakOverReachesScreen(
                store: f.store, screenLocked: false, displayAsleep: false, machineSleeping: false),
                   "break-over must still reach the screen during a calendar meeting", &problems)

            f.store.refresh()
            expect(shown.isEmpty && f.store.breakLog.prompts.isEmpty,
                   "reminder due during a meeting must wait unseen, got \(shown.count)", &problems)

            // Once the meeting ends, the held reminder appears.
            f.clock.advance(26 * 60)
            f.work(0, 26)
            f.store.refresh()
            expect(f.store.calendarGlance?.underWay == nil,
                   "after the meeting ends, calendarGlance.underWay must clear", &problems)
            expect(AppCoordinator.breakReminderReachesScreen(
                store: f.store, screenLocked: false, displayAsleep: false, machineSleeping: false),
                   "after the meeting ends, reminders can reach the screen again", &problems)
            expect(shown.count == 1 && f.store.breakLog.prompts.count == 1,
                   "held reminder must appear once the meeting ends, got \(shown.count)", &problems)

            // A break already running during a meeting still delivers its break-over prompt on time.
            guard let breakFixture = Fixture() else { return problems + ["no isolated defaults for break-over"] }
            defer { breakFixture.close() }
            breakFixture.reader.events = [breakFixture.event("Planning", in: -5, lasting: 30)]
            breakFixture.attach()
            var breakOverShown = false
            breakFixture.store.onBreakOver = { _ in
                guard AppCoordinator.breakOverReachesPerson(
                    reachesScreen: AppCoordinator.breakOverReachesScreen(
                        store: breakFixture.store, screenLocked: false,
                        displayAsleep: false, machineSleeping: false),
                    idleSeconds: breakFixture.idle.value) else { return false }
                breakOverShown = true
                return true
            }
            breakFixture.store.startBreak(length: 300)
            breakFixture.clock.advance(300)
            breakFixture.store.runTick()
            expect(breakFixture.store.calendarGlance?.underWay?.title == "Planning",
                   "the meeting is still under way when the break ends", &problems)
            expect(breakOverShown && breakFixture.store.activeBreak?.overNoticed == true,
                   "a running break must still fire its break-over prompt during a meeting", &problems)
            return problems
        }
    }

    private static func pomodoroRoundsBeforeMeeting() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let f = Fixture() else { return ["no isolated defaults"] }
            defer { f.close() }
            let access = f.attach()
            f.store.refresh()

            expect(f.store.pomodoroRoundsBeforeNextMeeting == nil && f.store.pomodoroBeforeMeetingLine == nil,
                   "without a meeting, Pomodoro shows no meeting line", &problems)

            // 55 minutes with Classic 25/5 fits 2 full rounds (25 + 5 + 25 = 55).
            f.reader.events = [f.event("Quarterly review", in: 55)]
            access.invalidateAndRefreshIfEnabled()
            f.store.refresh()
            expect(f.store.pomodoroRoundsBeforeNextMeeting == 2
                   && f.store.pomodoroBeforeMeetingLine == "2 rounds fit before your next meeting",
                   "Classic 25/5 in 55m must fit 2 rounds, got \(String(describing: f.store.pomodoroBeforeMeetingLine))",
                   &problems)
            expect(f.store.pomodoroBeforeMeetingLine?.contains("Quarterly") != true,
                   "the Pomodoro line must never name the meeting", &problems)

            // Extended 50/10 fits 1 full round in 55 minutes.
            f.persistence.pomodoroPreset = .extended
            f.store.refresh()
            expect(f.store.pomodoroRoundsBeforeNextMeeting == 1
                   && f.store.pomodoroBeforeMeetingLine == "1 round fits before your next meeting",
                   "Extended 50/10 in 55m must fit 1 round, got \(String(describing: f.store.pomodoroBeforeMeetingLine))",
                   &problems)

            // Custom 60/5 fits 0 full rounds in 55 minutes.
            f.persistence.pomodoroPreset = .custom
            f.persistence.pomodoroCustom = PomodoroCustomConfig(
                workMinutes: 60, shortBreakMinutes: 5, longBreakEvery: 4, longBreakMinutes: 15)
            f.store.refresh()
            expect(f.store.pomodoroRoundsBeforeNextMeeting == 0
                   && f.store.pomodoroBeforeMeetingLine == "No full round fits before your next meeting",
                   "Custom 60/5 in 55m must fit 0 rounds, got \(String(describing: f.store.pomodoroBeforeMeetingLine))",
                   &problems)

            // Short sprint 15/3 fits 3 full rounds in 55 minutes (15 + 3 + 15 + 3 + 15 = 51).
            f.persistence.pomodoroPreset = .sprint
            f.store.refresh()
            expect(f.store.pomodoroRoundsBeforeNextMeeting == 3
                   && f.store.pomodoroBeforeMeetingLine == "3 rounds fit before your next meeting",
                   "Sprint 15/3 in 55m must fit 3 rounds, got \(String(describing: f.store.pomodoroBeforeMeetingLine))",
                   &problems)

            // Snapshot fixture produces the inactive Pomodoro line and lays out cleanly.
            let snapStore = Snapshotter.beforeMeetingStore(for: .beforeMeetingPomodoro)
            defer { FixtureFactory.cleanUp() }
            expect(snapStore.activePomodoro == nil
                   && snapStore.pomodoroBeforeMeetingLine == "2 rounds fit before your next meeting",
                   "beforeMeetingPomodoro snapshot must show 2 rounds before running, got \(String(describing: snapStore.pomodoroBeforeMeetingLine))",
                   &problems)
            let host = NSHostingView(rootView: PopoverPomodoroSection(store: snapStore, dense: true)
                .frame(width: 310))
            host.frame = NSRect(x: 0, y: 0, width: 310, height: 140)
            host.layoutSubtreeIfNeeded()
            expect(host.fittingSize.height > 0, "PopoverPomodoroSection failed layout", &problems)
            return problems
        }
    }
}
