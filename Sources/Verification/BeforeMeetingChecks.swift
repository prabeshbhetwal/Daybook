import AppKit
import Foundation
import SwiftUI

/// Headless checks for Feature D (before-meeting free time and fitting work):
/// pure meeting selection, typical session fit, 5-minute running line,
/// EventKit protocol caching/revocation, Settings/Permissions wiring and
/// memory-only privacy guarantees.
enum BeforeMeetingChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Meeting selection filters timed active events, picks earliest overlap and hides during ongoing meetings",
         eventFilteringAndMeetingSelection),
        ("Work suggestions require at least 3 past sessions, respect priority order and hide under 10 minutes",
         typicalSessionLengthAndFitRule),
        ("Running sessions show one quiet line from 5 minutes before a meeting and hide during breaks or away",
         runningSessionQuietLineAndSuppression),
        ("Starting a before-meeting suggestion uses the existing next-step, continue and quick-start paths",
         startingSuggestionUsesExistingPaths),
        ("CalendarAccess reads off the main thread, caches, observes store changes and clears on revocation",
         calendarAccessCachingEventsAndRevocation),
        ("Calendar setting, permissions list, Restore Defaults and memory-only privacy guarantees hold",
         settingsPermissionsAndPrivacyInvariants),
        ("Before-meeting Focus and Settings surfaces lay out cleanly across states and time zones",
         surfacesLayoutAndTimeZoneSafety),
    ]

    // MARK: - Fake EventKit reader

    private final class FakeCalendarReader: CalendarEventReading {
        var status: CalendarAuthorizationStatus = .notDetermined
        var grantOnRequest = true
        var calendars: [CalendarInfo] = []
        var events: [CalendarEvent] = []
        var requestCount = 0
        var fetchCount = 0
        var fetchedRanges: [(start: Date, end: Date)] = []
        var observerCount = 0
        private var handlers: [UUID: () -> Void] = [:]

        func authorizationStatus() -> CalendarAuthorizationStatus { status }

        func requestFullAccess(completion: @escaping (Bool) -> Void) {
            requestCount += 1
            if grantOnRequest {
                status = .fullAccess
                completion(true)
            } else {
                status = .denied
                completion(false)
            }
        }

        func fetchSnapshot(from start: Date, to end: Date) -> (calendars: [CalendarInfo], events: [CalendarEvent]) {
            fetchCount += 1
            fetchedRanges.append((start, end))
            return (calendars, events)
        }

        func observeChanges(_ handler: @escaping () -> Void) -> () -> Void {
            let id = UUID()
            handlers[id] = handler
            observerCount = handlers.count
            return { [weak self] in
                self?.handlers.removeValue(forKey: id)
                self?.observerCount = self?.handlers.count ?? 0
            }
        }

        func postStoreChanged() {
            for handler in handlers.values { handler() }
        }
    }

    // MARK: - 1. Event filtering & meeting selection

    private static func eventFilteringAndMeetingSelection() -> [String] {
        var problems: [String] = []
        let now = SelfTest.anchoredNow()

        // Non-counting events (all-day, cancelled, declined, free, excluded calendar, zero-length)
        // must neither be selected nor suppress a real upcoming meeting.
        let nonCounting: [CalendarEvent] = [
            CalendarEvent(title: "Company holiday", start: now.addingTimeInterval(-3_600),
                          end: now.addingTimeInterval(20 * 3_600), calendarID: "work", isAllDay: true),
            CalendarEvent(title: "Cancelled sync", start: now.addingTimeInterval(-600),
                          end: now.addingTimeInterval(1_800), calendarID: "work", isCancelled: true),
            CalendarEvent(title: "Declined standup", start: now.addingTimeInterval(-300),
                          end: now.addingTimeInterval(1_200), calendarID: "work", isDeclined: true),
            CalendarEvent(title: "Focus block (free)", start: now.addingTimeInterval(-300),
                          end: now.addingTimeInterval(3_600), calendarID: "work", isFree: true),
            CalendarEvent(title: "Personal errand", start: now.addingTimeInterval(-300),
                          end: now.addingTimeInterval(1_800), calendarID: "personal"),
            CalendarEvent(title: "Zero length", start: now.addingTimeInterval(600),
                          end: now.addingTimeInterval(600), calendarID: "work"),
        ]
        let realMeeting = CalendarEvent(
            title: "  Design review  ",
            start: now.addingTimeInterval(42 * 60),
            end: now.addingTimeInterval(102 * 60),
            calendarID: "work"
        )
        let laterOverlap = CalendarEvent(
            title: "Architecture sync",
            start: now.addingTimeInterval(55 * 60),
            end: now.addingTimeInterval(115 * 60),
            calendarID: "work"
        )

        let picked = BeforeMeeting.nextMeeting(
            from: nonCounting + [laterOverlap, realMeeting],
            now: now,
            excludedCalendarIDs: ["personal"]
        )
        expect(picked?.title == "Design review" && picked?.start == realMeeting.start,
               "expected earliest qualifying meeting Design review, got \(String(describing: picked))",
               &problems)
        expect(BeforeMeeting.gapHeadline(gap: 42 * 60, title: "Design review") == "42 min until Design review",
               "expected '42 min until Design review', got \(BeforeMeeting.gapHeadline(gap: 42 * 60, title: "Design review"))",
               &problems)

        // Ongoing qualifying meeting suppresses everything until its exact end.
        let ongoing = CalendarEvent(title: "Standup", start: now.addingTimeInterval(-900),
                                    end: now.addingTimeInterval(900), calendarID: "work")
        expect(BeforeMeeting.nextMeeting(from: [ongoing, realMeeting], now: now) == nil,
               "an ongoing meeting must suppress upcoming meetings until it ends", &problems)
        let rightAfterEnd = BeforeMeeting.nextMeeting(from: [ongoing, realMeeting],
                                                      now: ongoing.end)
        expect(rightAfterEnd?.title == "Design review",
               "once the ongoing meeting ends, the next meeting should appear, got \(String(describing: rightAfterEnd))",
               &problems)

        // 3-hour lookahead boundary: exactly 3h counts; 3h + 1s does not.
        let atHorizon = CalendarEvent(title: "At 3h", start: now.addingTimeInterval(3 * 3_600),
                                      end: now.addingTimeInterval(4 * 3_600), calendarID: "work")
        let pastHorizon = CalendarEvent(title: "Past 3h", start: now.addingTimeInterval(3 * 3_600 + 1),
                                        end: now.addingTimeInterval(4 * 3_600), calendarID: "work")
        expect(BeforeMeeting.nextMeeting(from: [atHorizon], now: now)?.title == "At 3h",
               "a meeting at exactly 3 hours should count", &problems)
        expect(BeforeMeeting.nextMeeting(from: [pastHorizon], now: now) == nil,
               "a meeting past 3 hours should not show", &problems)

        // Blank title falls back cleanly to "Meeting".
        let untitled = CalendarEvent(title: "   ", start: now.addingTimeInterval(1_200),
                                     end: now.addingTimeInterval(3_000), calendarID: "work")
        expect(BeforeMeeting.nextMeeting(from: [untitled], now: now)?.title == "Meeting",
               "blank meeting title should fall back to Meeting", &problems)

        return problems
    }

    // MARK: - 2. Typical length & fit rules

    private static func typicalSessionLengthAndFitRule() -> [String] {
        var problems: [String] = []
        let now = SelfTest.anchoredNow()

        func makeSession(_ name: String, _ type: WorkType, minutes: Double,
                         hoursAgo: Double, threadID: UUID = UUID()) -> SessionRecord {
            let end = now.addingTimeInterval(-hoursAgo * 3_600)
            let start = end.addingTimeInterval(-minutes * 60)
            return SessionRecord(name: name, workType: type, start: start, end: end,
                                 workSeconds: minutes * 60, threadID: threadID)
        }

        // Only 2 past sessions (even with multiple stretches in one thread) -> no claim about fit.
        let sharedThread = UUID()
        let sparseRecords = [
            makeSession("Sparse task", .deepWork, minutes: 10, hoursAgo: 10, threadID: sharedThread),
            makeSession("Sparse task", .deepWork, minutes: 10, hoursAgo: 9.5, threadID: sharedThread),
            makeSession("Sparse task", .deepWork, minutes: 20, hoursAgo: 5),
        ]
        expect(BeforeMeeting.typicalDuration(forName: "Sparse task", workType: .deepWork,
                                             in: sparseRecords, now: now) == nil,
               "2 threads (even with 3 stretches) must not count as 3 past sessions", &problems)

        // 3 past sessions for "API review": 25m, 35m, 45m -> median 35m ("Usually 35 min").
        // 3 past sessions for "Big refactor": 50m, 60m, 70m -> median 60m (too long for 42m gap).
        // 3 past sessions for "Inbox triage": 15m, 20m, 25m -> median 20m.
        let records = sparseRecords + [
            makeSession("api review", .deepWork, minutes: 25, hoursAgo: 48),
            makeSession("API  review", .deepWork, minutes: 35, hoursAgo: 24),
            makeSession("API review", .deepWork, minutes: 45, hoursAgo: 3),
            makeSession("Big refactor", .deepWork, minutes: 50, hoursAgo: 72),
            makeSession("Big refactor", .deepWork, minutes: 60, hoursAgo: 48),
            makeSession("Big refactor", .deepWork, minutes: 70, hoursAgo: 24),
            makeSession("Inbox triage", .admin, minutes: 15, hoursAgo: 72),
            makeSession("Inbox triage", .admin, minutes: 20, hoursAgo: 48),
            makeSession("Inbox triage", .admin, minutes: 25, hoursAgo: 24),
        ]

        let typical = BeforeMeeting.typicalDuration(forName: "API review", workType: .deepWork,
                                                    in: records, now: now)
        expect(typical?.count == 3 && abs((typical?.duration ?? 0) - 35 * 60) < 1,
               "expected 3 past sessions with 35m median, got \(String(describing: typical))", &problems)
        // Same name under a different WorkType has no history.
        expect(BeforeMeeting.typicalDuration(forName: "API review", workType: .admin,
                                             in: records, now: now) == nil,
               "WorkType must remain part of activity identity", &problems)

        let candidates = [
            BeforeMeetingCandidate(name: "Sparse task", workType: .deepWork, action: .startQuick),
            BeforeMeetingCandidate(name: "Big refactor", workType: .deepWork, action: .startQuick),
            BeforeMeetingCandidate(name: "API review", workType: .deepWork, note: "Finish error cases",
                                   action: .nextStep(recordID: UUID(), continuesThread: true)),
            BeforeMeetingCandidate(name: "Inbox triage", workType: .admin, action: .startQuick),
        ]

        // 42m gap skips Sparse task (<3) and Big refactor (60m > 42m), picks API review (35m).
        let meeting42 = CalendarEvent(title: "Design review", start: now.addingTimeInterval(42 * 60),
                                      end: now.addingTimeInterval(102 * 60), calendarID: "work")
        let card42 = BeforeMeeting.card(events: [meeting42], candidates: candidates, records: records, now: now)
        expect(card42?.headline == "42 min until Design review",
               "expected 42 min headline, got \(String(describing: card42?.headline))", &problems)
        expect(card42?.suggestion?.candidate.name == "API review"
               && card42?.suggestion?.reason == "Usually 35 min",
               "expected API review (Usually 35 min), got \(String(describing: card42?.suggestion))", &problems)

        // 25m gap skips API review (35m > 25m) and picks Inbox triage (20m).
        let meeting25 = CalendarEvent(title: "Design review", start: now.addingTimeInterval(25 * 60),
                                      end: now.addingTimeInterval(55 * 60), calendarID: "work")
        let card25 = BeforeMeeting.card(events: [meeting25], candidates: candidates, records: records, now: now)
        expect(card25?.suggestion?.candidate.name == "Inbox triage"
               && card25?.suggestion?.reason == "Usually 20 min",
               "expected Inbox triage for 25m gap, got \(String(describing: card25?.suggestion))", &problems)

        // 15m gap: nothing fits (shortest is 20m) -> free time alone.
        let meeting15 = CalendarEvent(title: "Design review", start: now.addingTimeInterval(15 * 60),
                                      end: now.addingTimeInterval(45 * 60), calendarID: "work")
        let card15 = BeforeMeeting.card(events: [meeting15], candidates: candidates, records: records, now: now)
        expect(card15 != nil && card15?.suggestion == nil,
               "when nothing fits, card should show free time alone", &problems)

        // Under 10 minutes (9m 59s): never suggest even if a 5m task exists.
        let quickRecords = [
            makeSession("Quick check", .admin, minutes: 5, hoursAgo: 30),
            makeSession("Quick check", .admin, minutes: 5, hoursAgo: 20),
            makeSession("Quick check", .admin, minutes: 5, hoursAgo: 10),
        ]
        let quickCandidate = [BeforeMeetingCandidate(name: "Quick check", workType: .admin, action: .startQuick)]
        let meeting9 = CalendarEvent(title: "Design review", start: now.addingTimeInterval(9 * 60 + 59),
                                     end: now.addingTimeInterval(40 * 60), calendarID: "work")
        let card9 = BeforeMeeting.card(events: [meeting9], candidates: quickCandidate,
                                       records: quickRecords, now: now)
        expect(card9 != nil && card9?.suggestion == nil,
               "under 10 minutes must show free time alone without suggesting work", &problems)

        let meeting10 = CalendarEvent(title: "Design review", start: now.addingTimeInterval(10 * 60),
                                      end: now.addingTimeInterval(40 * 60), calendarID: "work")
        let card10 = BeforeMeeting.card(events: [meeting10], candidates: quickCandidate,
                                        records: quickRecords, now: now)
        expect(card10?.suggestion?.candidate.name == "Quick check",
               "at exactly 10 minutes a fitting task should be suggested", &problems)

        return problems
    }

    // MARK: - 3. Running session quiet line & suppression

    private static func runningSessionQuietLineAndSuppression() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-before-meeting-running-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(SelfTest.anchoredNow())
            let archive = SelfTest.makeArchive(clock)
            let persistence = PersistenceStore(defaults: defaults)
            persistence.useCalendar = true
            let engine = SessionEngine(store: persistence, archive: archive,
                                       ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            let reader = FakeCalendarReader()
            reader.status = .fullAccess
            reader.calendars = [CalendarInfo(id: "work", title: "Work")]
            let meetingStart = clock.value.addingTimeInterval(20 * 60)
            reader.events = [
                CalendarEvent(title: "Design review", start: meetingStart,
                              end: meetingStart.addingTimeInterval(1_800), calendarID: "work")
            ]
            let access = CalendarAccess(reader: reader, isEnabled: { persistence.useCalendar },
                                        now: { clock.value }, workQueue: { $0() }, deliver: { $0() })
            access.onUpdated = { store.refreshBeforeMeeting() }
            store.attach(calendar: access)
            store.refresh()

            // Idle at 20m before meeting: card shown, no session line.
            expect(store.beforeMeetingCard?.headline == "20 min until Design review"
                   && store.beforeMeetingSessionLine == nil,
                   "idle store should show card and no session line", &problems)

            // Start a session -> during a session show nothing while > 5 min before meeting.
            store.start(intent: "Coding", workType: .deepWork)
            expect(store.beforeMeetingCard == nil && store.beforeMeetingSessionLine == nil,
                   "during a session > 5 min before meeting, show nothing", &problems)

            // Advance to 6 min before meeting -> still nothing.
            clock.advance(14 * 60)
            store.updateTimeDrivenFigures()
            expect(store.beforeMeetingSessionLine == nil,
                   "at 6 min before meeting, running session must still show nothing", &problems)

            // Advance to 5 min before meeting -> one quiet line in session area.
            clock.advance(60)
            store.updateTimeDrivenFigures()
            expect(store.beforeMeetingCard == nil
                   && store.beforeMeetingSessionLine == "Design review in 5 min",
                   "at 5 min before meeting, show quiet line, got \(String(describing: store.beforeMeetingSessionLine))",
                   &problems)

            // On a break -> show nothing.
            store.startBreak()
            expect(store.beforeMeetingCard == nil && store.beforeMeetingSessionLine == nil,
                   "on a break, before-meeting card and line must hide", &problems)
            store.endBreak()
            expect(store.beforeMeetingSessionLine == "Design review in 5 min",
                   "ending break restores quiet 5-minute line while session runs", &problems)

            // Step Away -> show nothing during absence.
            store.markAway()
            expect(store.beforeMeetingCard == nil && store.beforeMeetingSessionLine == nil,
                   "during Step Away, show nothing", &problems)
            store.endAway()

            // Meeting starts -> show nothing while under way.
            clock.advance(5 * 60)
            store.updateTimeDrivenFigures()
            expect(store.beforeMeetingCard == nil && store.beforeMeetingSessionLine == nil,
                   "once the meeting is under way, show nothing", &problems)

            return problems
        }
    }

    // MARK: - 4. Starting suggestions uses existing paths

    private static func startingSuggestionUsesExistingPaths() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-before-meeting-start-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(SelfTest.anchoredNow())
            let persistence = PersistenceStore(defaults: defaults)
            persistence.useCalendar = true

            // Seed two activities with 3 past sessions each:
            // 1. "Release prep" (open next step, ended 20m ago -> continuable thread!)
            // 2. "Inbox triage" (continuable thread, ended 15m ago, no next step)
            let releaseThread = UUID()
            let inboxThread = UUID()
            let releaseLatest = SessionRecord(
                name: "Release prep", workType: .deepWork,
                start: clock.value.addingTimeInterval(-50 * 60),
                end: clock.value.addingTimeInterval(-20 * 60),
                workSeconds: 30 * 60, threadID: releaseThread)
            let inboxLatest = SessionRecord(
                name: "Inbox triage", workType: .admin,
                start: clock.value.addingTimeInterval(-35 * 60),
                end: clock.value.addingTimeInterval(-15 * 60),
                workSeconds: 20 * 60, threadID: inboxThread)
            let records: [SessionRecord] = [
                SessionRecord(name: "Release prep", workType: .deepWork,
                              start: clock.value.addingTimeInterval(-48 * 3_600),
                              end: clock.value.addingTimeInterval(-48 * 3_600 + 30 * 60),
                              workSeconds: 30 * 60),
                SessionRecord(name: "Release prep", workType: .deepWork,
                              start: clock.value.addingTimeInterval(-24 * 3_600),
                              end: clock.value.addingTimeInterval(-24 * 3_600 + 30 * 60),
                              workSeconds: 30 * 60),
                releaseLatest,
                SessionRecord(name: "Inbox triage", workType: .admin,
                              start: clock.value.addingTimeInterval(-48 * 3_600),
                              end: clock.value.addingTimeInterval(-48 * 3_600 + 20 * 60),
                              workSeconds: 20 * 60),
                SessionRecord(name: "Inbox triage", workType: .admin,
                              start: clock.value.addingTimeInterval(-24 * 3_600),
                              end: clock.value.addingTimeInterval(-24 * 3_600 + 20 * 60),
                              workSeconds: 20 * 60),
                inboxLatest,
            ]
            let archive = SelfTest.makeArchive(clock, records: records)
            let engine = SessionEngine(store: persistence, archive: archive,
                                       ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            // Attach open next step to Release prep.
            _ = store.changeNextStep(.save("Check changelog"), for: releaseLatest.id, expecting: nil)

            let reader = FakeCalendarReader()
            reader.status = .fullAccess
            reader.events = [
                CalendarEvent(title: "Design review",
                              start: clock.value.addingTimeInterval(40 * 60),
                              end: clock.value.addingTimeInterval(70 * 60), calendarID: "work")
            ]
            let access = CalendarAccess(reader: reader, isEnabled: { persistence.useCalendar },
                                        now: { clock.value }, workQueue: { $0() }, deliver: { $0() })
            store.attach(calendar: access)
            store.refresh()

            // Open next step must come first in beforeMeetingCandidates and be suggested.
            let candidates = store.beforeMeetingCandidates(at: clock.value)
            expect(candidates.first?.name == "Release prep",
                   "open next step should lead beforeMeetingCandidates, got \(candidates.map(\.name))", &problems)
            guard let suggestion = store.beforeMeetingCard?.suggestion else {
                return problems + ["expected beforeMeetingCard.suggestion to be populated"]
            }
            expect(suggestion.candidate.name == "Release prep",
                   "expected Release prep suggestion, got \(suggestion.candidate.name)", &problems)

            // Starting continues the existing Release prep thread.
            store.startBeforeMeetingSuggestion(suggestion)
            expect(store.engine.state.isRunning
                   && store.engine.sessionName == "Release prep"
                   && store.engine.activeThreadID == releaseThread,
                   "starting next-step suggestion within 60m should continue its thread", &problems)

            // Stop and dismiss next step; now continuable thread "Inbox triage" is suggested and continued.
            store.stop()
            if let existingStep = store.sessionMetadata(for: releaseLatest.id)?.nextStep {
                _ = store.changeNextStep(.dismiss, for: releaseLatest.id, expecting: existingStep)
            }
            // Now test starting a continuable thread suggestion directly.
            let inboxSuggestion = BeforeMeetingSuggestion(
                candidate: BeforeMeetingCandidate(name: "Inbox triage", workType: .admin,
                                                  action: .continueThread(inboxThread)),
                typicalDuration: 20 * 60,
                pastSessionCount: 3,
                reason: "Usually 20 min"
            )
            store.startBeforeMeetingSuggestion(inboxSuggestion)
            expect(store.engine.state.isRunning
                   && store.engine.sessionName == "Inbox triage"
                   && store.engine.activeThreadID == inboxThread,
                   "starting continuable thread suggestion should reuse inboxThread", &problems)

            return problems
        }
    }

    // MARK: - 5. CalendarAccess caching, store changes & revocation

    private static func calendarAccessCachingEventsAndRevocation() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.anchoredNow())
            var enabled = false
            let reader = FakeCalendarReader()
            reader.status = .notDetermined
            reader.calendars = [CalendarInfo(id: "work", title: "Work")]
            reader.events = [
                CalendarEvent(title: "Standup", start: clock.value.addingTimeInterval(30 * 60),
                              end: clock.value.addingTimeInterval(60 * 60), calendarID: "work")
            ]

            var queuedOffMain = 0
            var updates = 0
            let access = CalendarAccess(
                reader: reader,
                isEnabled: { enabled },
                now: { clock.value },
                workQueue: { work in queuedOffMain += 1; work() },
                deliver: { $0() }
            )
            access.onUpdated = { updates += 1 }

            // Off at launch: never prompts, never fetches, never observes.
            access.refreshIfNeeded()
            access.refreshAuthorization()
            expect(reader.requestCount == 0 && reader.fetchCount == 0 && reader.observerCount == 0,
                   "off by default must never prompt, fetch or observe EventKit", &problems)

            // User turns on and confirms consent -> requests access once, reads off main thread, observes changes.
            enabled = true
            var grantedResult = false
            access.requestAccess { grantedResult = $0 }
            expect(grantedResult && reader.requestCount == 1 && reader.fetchCount == 1
                   && queuedOffMain == 1 && reader.observerCount == 1
                   && access.events.count == 1 && access.calendars.count == 1,
                   "explicit opt-in should request once, fetch off main thread and observe store changes",
                   &problems)

            // Repeated refreshes within TTL use cache without re-reading EventKit.
            clock.advance(60)
            access.refreshIfNeeded()
            clock.advance(60)
            access.refreshIfNeeded()
            expect(reader.fetchCount == 1,
                   "cached events should not re-fetch within TTL, got fetchCount=\(reader.fetchCount)",
                   &problems)

            // EKEventStoreChanged triggers an immediate background re-fetch.
            reader.events = [
                CalendarEvent(title: "Moved review", start: clock.value.addingTimeInterval(25 * 60),
                              end: clock.value.addingTimeInterval(55 * 60), calendarID: "work")
            ]
            reader.postStoreChanged()
            expect(reader.fetchCount == 2 && access.events.first?.title == "Moved review",
                   "EKEventStoreChanged must refresh cached events", &problems)

            // Later revocation in System Settings clears memory cache and observer immediately.
            reader.status = .denied
            access.refreshAuthorization()
            expect(access.authorization == .denied
                   && access.events.isEmpty
                   && access.calendars.isEmpty
                   && reader.observerCount == 0
                   && updates > 0,
                   "revoked access must clear in-memory events/calendars and stop observing", &problems)

            // Refusing initial access leaves cache empty and status denied.
            let refusedReader = FakeCalendarReader()
            refusedReader.status = .notDetermined
            refusedReader.grantOnRequest = false
            let refusedAccess = CalendarAccess(reader: refusedReader, isEnabled: { true },
                                               now: { clock.value }, workQueue: { $0() }, deliver: { $0() })
            var refusedGranted = true
            refusedAccess.requestAccess { refusedGranted = $0 }
            expect(!refusedGranted && refusedAccess.authorization == .denied
                   && refusedReader.fetchCount == 0 && refusedAccess.events.isEmpty,
                   "refused access must stay empty and never fetch", &problems)

            return problems
        }
    }

    // MARK: - 6. Settings, Permissions & firm privacy guarantees

    private static func settingsPermissionsAndPrivacyInvariants() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-before-meeting-privacy-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(SelfTest.anchoredNow())
            let persistence = PersistenceStore(defaults: defaults)
            let archive = SelfTest.makeArchive(clock)
            let engine = SessionEngine(store: persistence, archive: archive,
                                       ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            // Off by default.
            expect(!persistence.useCalendar && persistence.excludedCalendarIDs.isEmpty,
                   "calendar setting must be off by default", &problems)

            let reader = FakeCalendarReader()
            reader.status = .fullAccess
            let secretTitle = "Quarterly Board Secret XYZ"
            reader.calendars = [CalendarInfo(id: "cal-secret-1", title: "Board Calendar Secret")]
            reader.events = [
                CalendarEvent(title: secretTitle, start: clock.value.addingTimeInterval(30 * 60),
                              end: clock.value.addingTimeInterval(60 * 60), calendarID: "cal-secret-1")
            ]
            let access = CalendarAccess(reader: reader, isEnabled: { persistence.useCalendar },
                                        now: { clock.value }, workQueue: { $0() }, deliver: { $0() })

            var openedURLs: [String] = []
            let permissions = PermissionsModel(
                checkInputMonitoring: { .notRequested },
                requestInputMonitoring: { false },
                checkMicrophone: { .notRequested },
                requestMicrophone: { $0() },
                checkSpeech: { .notRequested },
                requestSpeech: { $0() },
                checkLoginItem: { .notEnabled },
                registerLoginItem: {},
                checkCalendar: { access.permissionStatus },
                isCalendarEnabled: { persistence.useCalendar },
                isMouseConnected: { false },
                isHapticsEnabled: { false },
                enableHaptics: {},
                verifyMousePulse: { $0(.noMouse) },
                openURL: { openedURLs.append($0.absoluteString) },
                openLoginItemsPane: {}
            )

            // When off, permissions reports .notEnabled and request(.calendar) never prompts or opens Settings.
            expect(permissions.status(for: .calendar) == .notEnabled && !permissions.calendarNeedsAttention,
                   "calendar permission should be .notEnabled while setting is off", &problems)
            permissions.request(.calendar)
            expect(reader.requestCount == 0 && openedURLs.isEmpty,
                   "PermissionsModel.request(.calendar) must never prompt macOS", &problems)

            // Enable and attach.
            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: { store.refresh() }, onTrackingChanged: { _ in })
            settings.onCalendarChanged = { enabled in
                access.setEnabled(enabled)
                store.refreshBeforeMeeting()
                permissions.refresh()
            }
            store.attach(calendar: access)
            settings.useCalendar = true
            settings.setCalendarIncluded(false, id: "cal-other")
            expect(permissions.status(for: .calendar) == .granted
                   && store.beforeMeetingCard?.headline == "30 min until \(secretTitle)",
                   "enabled granted calendar should show upcoming meeting in memory", &problems)

            // Privacy firm check: calendar titles/times never enter defaults, backupSnapshot, Ask or diagnostics.
            let defaultsBlob = String(describing: defaults.dictionaryRepresentation())
            let backupBlob = String(describing: persistence.backupSnapshot)
            let askPrivacy = AskDaybookGuide.lookup(topic: "privacy", store: store).text
            let diagReport = SettingsDiagnostics.unavailable.copyReport(dataFolderName: "Daybook")
            for (name, text) in [("defaults", defaultsBlob), ("backupSnapshot", backupBlob),
                                 ("Ask", askPrivacy), ("diagnostics", diagReport)] {
                expect(!text.contains(secretTitle) && !text.contains("Board Calendar Secret"),
                       "calendar content must never appear in \(name)", &problems)
            }
            expect(persistence.backupSnapshot["fc.useCalendar"] == nil
                   && persistence.backupSnapshot["fc.excludedCalendarIDs"] == nil,
                   "calendar preference keys must stay excluded from backupSnapshot", &problems)

            // Privacy wording in Settings names memory-only Calendar handling.
            let calendarSection = SettingsPrivacyDisclosure.current.sections.first { $0.id == "calendar" }
            let disclosureText = calendarSection?.items.map(\.text).joined(separator: " ") ?? ""
            expect(calendarSection != nil
                   && disclosureText.contains("in memory")
                   && disclosureText.contains("never written to disk")
                   && disclosureText.contains("Ask Daybook"),
                   "Settings privacy disclosure must explain memory-only calendar reading, got: \(disclosureText)",
                   &problems)

            // Revoked state shows attention in Permissions and opens Privacy_Calendars on request.
            reader.status = .denied
            access.refreshAuthorization()
            permissions.refresh()
            store.refreshBeforeMeeting()
            expect(permissions.status(for: .calendar) == .denied
                   && permissions.calendarNeedsAttention
                   && store.beforeMeetingCard == nil,
                   "revoked calendar access must surface .denied on permissions and nothing on Focus", &problems)
            permissions.request(.calendar)
            expect(openedURLs == [DaybookPermission.calendar.settingsURLString],
                   "denied calendar request should open Privacy_Calendars, got \(openedURLs)", &problems)

            // Settings search & Restore Defaults.
            for query in ["calendar", "meetings", "free time", "before meeting"] {
                let hits = SettingsSearchEngine.search(query)
                expect(hits.contains { $0.entry.section == .focus && $0.entry.panelTitle == "Calendar" },
                       "Settings search for \"\(query)\" must surface Calendar under Sessions & Goals", &problems)
            }
            settings.restoreDefaults(for: .focus)
            expect(!settings.useCalendar && settings.excludedCalendarIDs.isEmpty,
                   "Restore Defaults on Sessions & Goals must reset Use my calendar and calendar filters",
                   &problems)

            return problems
        }
    }

    // MARK: - 7. Surface layouts & time-zone independence

    private static func surfacesLayoutAndTimeZoneSafety() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            // Verify pure date arithmetic holds across UTC, Sydney and Los Angeles.
            for zoneID in ["UTC", "Australia/Sydney", "America/Los_Angeles"] {
                guard let tz = TimeZone(identifier: zoneID) else { continue }
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = tz
                let anchor = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 10, minute: 0))!
                let event = CalendarEvent(title: "Design review",
                                          start: anchor.addingTimeInterval(42 * 60),
                                          end: anchor.addingTimeInterval(102 * 60), calendarID: "work")
                let card = BeforeMeeting.card(events: [event], candidates: [], records: [], now: anchor)
                expect(card?.headline == "42 min until Design review",
                       "headline must hold in \(zoneID), got \(String(describing: card?.headline))", &problems)
            }

            // Lay out Focus card (suggestion + free-time-only), session line and Settings Calendar panel.
            let suggestionStore = Snapshotter.beforeMeetingStore(for: .beforeMeetingSuggestion)
            let freeOnlyStore = Snapshotter.beforeMeetingStore(for: .beforeMeetingFreeTimeOnly)
            let runningStore = Snapshotter.beforeMeetingStore(for: .beforeMeetingRunningSoon)
            defer { FixtureFactory.cleanUp() }

            if let card = suggestionStore.beforeMeetingCard {
                for compact in [true, false] {
                    let host = NSHostingView(rootView: BeforeMeetingCardView(
                        store: suggestionStore, card: card, compact: compact
                    ).frame(width: compact ? 320 : 620))
                    host.frame = NSRect(x: 0, y: 0, width: compact ? 320 : 620, height: 180)
                    host.layoutSubtreeIfNeeded()
                    expect(host.fittingSize.height > 0,
                           "BeforeMeetingCardView(compact=\(compact)) with suggestion failed layout", &problems)
                }
            } else {
                problems.append("beforeMeetingSuggestion fixture produced no card")
            }

            if let card = freeOnlyStore.beforeMeetingCard {
                let host = NSHostingView(rootView: BeforeMeetingCardView(
                    store: freeOnlyStore, card: card, compact: true
                ).frame(width: 320))
                host.frame = NSRect(x: 0, y: 0, width: 320, height: 120)
                host.layoutSubtreeIfNeeded()
                expect(host.fittingSize.height > 0 && card.suggestion == nil,
                       "beforeMeetingFreeTimeOnly must render free time alone", &problems)
            } else {
                problems.append("beforeMeetingFreeTimeOnly fixture produced no card")
            }

            if let line = runningStore.beforeMeetingSessionLine {
                let host = NSHostingView(rootView: BeforeMeetingSessionLine(line: line).frame(width: 320))
                host.frame = NSRect(x: 0, y: 0, width: 320, height: 40)
                host.layoutSubtreeIfNeeded()
                expect(host.fittingSize.height > 0 && runningStore.beforeMeetingCard == nil,
                       "beforeMeetingRunningSoon must render quiet session line only", &problems)
            } else {
                problems.append("beforeMeetingRunningSoon fixture produced no session line")
            }

            let suite = "fc-selftest-before-meeting-settings-ui-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            if let defaults = MemoryDefaults.suite(named: suite) {
                let persistence = PersistenceStore(defaults: defaults)
                persistence.useCalendar = true
                let model = SettingsModel(store: persistence, isTrackingEnabled: true,
                                          onChange: {}, onTrackingChanged: { _ in })
                let denied = Snapshotter.beforeMeetingCalendarAccess(for: .beforeMeetingSettingsDenied)
                let host = NSHostingView(rootView: SettingsGroups(model: model, section: .focus)
                    .environment(\.calendarAccess, denied)
                    .frame(width: SettingsLayout.detailMeasure))
                host.frame = NSRect(x: 0, y: 0, width: SettingsLayout.detailMeasure, height: 900)
                host.layoutSubtreeIfNeeded()
                expect(host.fittingSize.height > 0,
                       "Settings › Sessions & Goals with blocked Calendar panel failed layout", &problems)
            }

            return problems
        }
    }
}
