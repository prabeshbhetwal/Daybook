import AppKit
import Foundation
import SwiftUI

/// Headless checks for Feature D (before-meeting free time and fitting work):
/// pure meeting selection, 60-day focus-session fit, 5-minute running line,
/// click-time rechecks, recording-off ticker lifecycle, zero-call off state,
/// async out-of-order fetch handling, no-duplicate presentation and privacy.
enum BeforeMeetingChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Meeting selection filters timed active events, picks earliest overlap and is never hidden by one under way",
         eventFilteringAndMeetingSelection),
        ("Work suggestions require 3+ focus sessions of 5+ min from the last 60 days, open work only, and skip archive work without a meeting",
         typicalSessionLengthAndFitRule),
        ("Running sessions show one quiet line from 30 minutes before a meeting and hide it during breaks or away",
         runningSessionQuietLineAndSuppression),
        ("Start rechecks at click time: rejects expired offers, running sessions, deleted work and no-longer-fitting gaps",
         startingSuggestionAndClickRechecks),
        ("Recording off keeps the existing ticker alive only while a meeting is near so Focus appears, counts down and clears on time",
         recordingOffTickerLifecycle),
        ("Off state makes zero EventKit calls; queued reads cancel on switch-off; async invalidation and out-of-order fetches keep newest",
         offStateAndAsyncCalendarAccess),
        ("No-duplicate rule hides the meeting card row and annotates Next step or Continue in both window and popover",
         noDuplicatePresentationInWindowAndPopover),
        ("Calendar setting, permissions list, Restore Defaults and excluded-identifier privacy guarantees hold",
         settingsPermissionsAndPrivacyInvariants),
        ("Before-meeting Focus and Settings surfaces lay out cleanly across states and time zones",
         surfacesLayoutAndTimeZoneSafety),
    ]

    // MARK: - Asynchronous fake EventKit reader

    /// Single test double supporting both immediate execution and held/reordered
    /// background work and main-thread deliveries, while counting every call.
    private final class AsyncFakeCalendarReader: CalendarEventReading {
        var status: CalendarAuthorizationStatus = .notDetermined
        var grantOnRequest = true
        var calendars: [CalendarInfo] = []
        var events: [CalendarEvent] = []
        var authorizationStatusCount = 0
        var requestCount = 0
        var fetchCount = 0
        var fetchedRanges: [(start: Date, end: Date)] = []
        var observerCount = 0
        /// Returns only events inside the range asked for, as EventKit does.
        var honoursRange = false
        private var handlers: [UUID: () -> Void] = [:]

        /// Optional hook returning a custom snapshot per fetch so async tests
        /// can verify which exact fetch result won after reordering.
        var onFetch: (() -> (calendars: [CalendarInfo], events: [CalendarEvent]))?

        func authorizationStatus() -> CalendarAuthorizationStatus {
            authorizationStatusCount += 1
            return status
        }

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
            if let onFetch { return onFetch() }
            return (calendars, honoursRange ? events.filter { $0.end > start && $0.start < end } : events)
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

        // A meeting under way never hides the next one.
        let ongoing = CalendarEvent(title: "Standup", start: now.addingTimeInterval(-900),
                                    end: now.addingTimeInterval(900), calendarID: "work")
        let during = BeforeMeeting.nextMeeting(from: [ongoing, realMeeting], now: now)
        expect(during?.title == "Design review",
               "the next meeting must show during another, got \(String(describing: during))", &problems)
        let rightAfterEnd = BeforeMeeting.nextMeeting(from: [ongoing, realMeeting], now: ongoing.end)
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

    // MARK: - 2. Typical length, 60-day focus filter, open-work-only & archive gating

    private static func typicalSessionLengthAndFitRule() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let now = SelfTest.anchoredNow()

            func makeSession(_ name: String, _ type: WorkType, minutes: Double,
                             daysAgo: Double = 0, hoursAgo: Double = 0,
                             threadID: UUID = UUID()) -> SessionRecord {
                let offset = (daysAgo * 86_400) + (hoursAgo * 3_600)
                let end = now.addingTimeInterval(-offset)
                let start = end.addingTimeInterval(-minutes * 60)
                return SessionRecord(name: name, workType: type, start: start, end: end,
                                     workSeconds: minutes * 60, threadID: threadID)
            }

            // Only 2 threads (even with 3 stretches) -> nil.
            let sharedThread = UUID()
            let sparseRecords = [
                makeSession("Sparse task", .deepWork, minutes: 10, hoursAgo: 10, threadID: sharedThread),
                makeSession("Sparse task", .deepWork, minutes: 10, hoursAgo: 9.5, threadID: sharedThread),
                makeSession("Sparse task", .deepWork, minutes: 20, hoursAgo: 5),
            ]
            expect(BeforeMeeting.typicalDuration(forName: "Sparse task", workType: .deepWork,
                                                 in: sparseRecords, now: now) == nil,
                   "2 threads (even with 3 stretches) must not count as 3 past sessions", &problems)

            // Sessions under 5 minutes (4m 59s) must be ignored.
            let shortRecords = [
                makeSession("Short check", .admin, minutes: 4.98, daysAgo: 3),
                makeSession("Short check", .admin, minutes: 4.5, daysAgo: 2),
                makeSession("Short check", .admin, minutes: 4.0, daysAgo: 1),
            ]
            expect(BeforeMeeting.typicalDuration(forName: "Short check", workType: .admin,
                                                 in: shortRecords, now: now) == nil,
                   "sessions under 5 minutes must be ignored", &problems)

            // Sessions older than 60 days must be ignored; 59 days ago counts.
            let agedRecords = [
                makeSession("Old routine", .deepWork, minutes: 20, daysAgo: 62),
                makeSession("Old routine", .deepWork, minutes: 20, daysAgo: 61),
                makeSession("Old routine", .deepWork, minutes: 20, daysAgo: 10),
                makeSession("Old routine", .deepWork, minutes: 20, daysAgo: 5),
            ]
            expect(BeforeMeeting.typicalDuration(forName: "Old routine", workType: .deepWork,
                                                 in: agedRecords, now: now) == nil,
                   "only 2 sessions within 60 days (plus 2 older than 60 days) must return nil", &problems)

            let within60Records = agedRecords + [
                makeSession("Old routine", .deepWork, minutes: 20, daysAgo: 59),
            ]
            expect(BeforeMeeting.typicalDuration(forName: "Old routine", workType: .deepWork,
                                                 in: within60Records, now: now)?.count == 3,
                   "3 sessions within the last 60 days should count", &problems)

            // Non-focus sessions (WorkType.unsorted has countsAsFocus == false, isBreak == false) must be ignored.
            let nonFocusRecords = [
                makeSession("Loose errand", .unsorted, minutes: 15, daysAgo: 3),
                makeSession("Loose errand", .unsorted, minutes: 15, daysAgo: 2),
                makeSession("Loose errand", .unsorted, minutes: 15, daysAgo: 1),
            ]
            expect(BeforeMeeting.typicalDuration(forName: "Loose errand", workType: .unsorted,
                                                 in: nonFocusRecords, now: now) == nil,
                   "non-focus sessions must not inform typical duration", &problems)

            // 3 focus sessions for API review (25m, 35m, 45m -> median 35m).
            // 3 focus sessions for Big refactor (50m, 60m, 70m -> median 60m).
            // 3 focus sessions for Inbox triage (15m, 20m, 25m -> median 20m).
            let records = sparseRecords + [
                makeSession("api review", .deepWork, minutes: 25, daysAgo: 2),
                makeSession("API  review", .deepWork, minutes: 35, daysAgo: 1),
                makeSession("API review", .deepWork, minutes: 45, hoursAgo: 3),
                makeSession("Big refactor", .deepWork, minutes: 50, daysAgo: 3),
                makeSession("Big refactor", .deepWork, minutes: 60, daysAgo: 2),
                makeSession("Big refactor", .deepWork, minutes: 70, daysAgo: 1),
                makeSession("Inbox triage", .admin, minutes: 15, daysAgo: 3),
                makeSession("Inbox triage", .admin, minutes: 20, daysAgo: 2),
                makeSession("Inbox triage", .admin, minutes: 25, daysAgo: 1),
            ]

            let typical = BeforeMeeting.typicalDuration(forName: "API review", workType: .deepWork,
                                                        in: records, now: now)
            expect(typical?.count == 3 && abs((typical?.duration ?? 0) - 35 * 60) < 1,
                   "expected 3 past sessions with 35m median, got \(String(describing: typical))", &problems)
            expect(BeforeMeeting.typicalDuration(forName: "API review", workType: .admin,
                                                 in: records, now: now) == nil,
                   "WorkType must remain part of activity identity", &problems)

            let candidates = [
                BeforeMeetingCandidate(name: "Sparse task", workType: .deepWork,
                                       action: .continueThread(UUID())),
                BeforeMeetingCandidate(name: "Big refactor", workType: .deepWork,
                                       action: .continueThread(UUID())),
                BeforeMeetingCandidate(name: "API review", workType: .deepWork, note: "Finish error cases",
                                       action: .nextStep(recordID: UUID(), continuesThread: true)),
                BeforeMeetingCandidate(name: "Inbox triage", workType: .admin,
                                       action: .continueThread(UUID())),
            ]

            let meeting42 = CalendarEvent(title: "Design review", start: now.addingTimeInterval(42 * 60),
                                          end: now.addingTimeInterval(102 * 60), calendarID: "work")
            let card42 = BeforeMeeting.card(events: [meeting42], candidates: candidates, records: records, now: now)
            expect(card42?.headline == "42 min until Design review",
                   "expected 42 min headline, got \(String(describing: card42?.headline))", &problems)
            expect(card42?.suggestion?.candidate.name == "API review"
                   && card42?.suggestion?.reason == "Usually 35 min",
                   "expected API review (Usually 35 min), got \(String(describing: card42?.suggestion))", &problems)

            // Under 10 minutes (9m 59s): never suggest even if a 5m task exists.
            let quickRecords = [
                makeSession("Quick check", .admin, minutes: 5, hoursAgo: 30),
                makeSession("Quick check", .admin, minutes: 5, hoursAgo: 20),
                makeSession("Quick check", .admin, minutes: 5, hoursAgo: 10),
            ]
            let quickCandidate = [BeforeMeetingCandidate(name: "Quick check", workType: .admin,
                                                         action: .continueThread(UUID()))]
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

            // Real SessionStore checks: finished work (quickStarts only, expired > 60m, no next step)
            // is NEVER offered, and archive history is NOT scanned when no qualifying meeting exists
            // or across repeated minute ticks.
            let suite = "fc-selftest-before-meeting-open-only-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return problems + ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(now)
            let persistence = PersistenceStore(defaults: defaults)
            persistence.useCalendar = true
            let finishedRecords = [
                makeSession("Finished project", .deepWork, minutes: 20, daysAgo: 3),
                makeSession("Finished project", .deepWork, minutes: 20, daysAgo: 2),
                makeSession("Finished project", .deepWork, minutes: 20, hoursAgo: 3),
            ]
            let openThread = UUID()
            let openRecords = [
                makeSession("Open work", .deepWork, minutes: 20, daysAgo: 3),
                makeSession("Open work", .deepWork, minutes: 20, daysAgo: 2),
                makeSession("Open work", .deepWork, minutes: 20, hoursAgo: 0.25, threadID: openThread),
            ]
            let archive = SelfTest.makeArchive(clock, records: finishedRecords)
            let engine = SessionEngine(store: persistence, archive: archive,
                                       ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            let reader = AsyncFakeCalendarReader()
            reader.status = .fullAccess
            reader.events = [] // No qualifying meeting yet!
            let access = CalendarAccess(reader: reader, isEnabled: { persistence.useCalendar },
                                        now: { clock.value }, workQueue: { $0() }, deliver: { $0() })
            store.attach(calendar: access)
            store.refresh()

            // No meeting -> archive history cache must never be built.
            expect(store.beforeMeetingHistoryBuildCount == 0,
                   "without a qualifying meeting, history must not be scanned, got builds=\(store.beforeMeetingHistoryBuildCount)",
                   &problems)

            // Add a qualifying meeting 40m away while only finished work exists -> quickStarts non-empty
            // yet beforeMeetingCandidates is empty and suggestion is nil (never offers finished work).
            reader.events = [
                CalendarEvent(title: "Design review",
                              start: clock.value.addingTimeInterval(40 * 60),
                              end: clock.value.addingTimeInterval(70 * 60), calendarID: "work")
            ]
            reader.postStoreChanged()
            store.refresh()
            expect(!store.quickStarts.isEmpty
                   && store.beforeMeetingCandidates(at: clock.value).isEmpty
                   && store.beforeMeetingCard?.suggestion == nil
                   && store.beforeMeetingHistoryBuildCount == 0,
                   "finished work must never be offered and empty candidates must skip history scan",
                   &problems)

            // Add open continuable work -> builds history ONCE and reuses cache across minute ticks.
            for record in openRecords { _ = archive.append(record) }
            store.refresh()
            expect(store.beforeMeetingCard?.suggestion?.candidate.name == "Open work"
                   && store.beforeMeetingHistoryBuildCount == 1,
                   "open work should suggest once and build history cache once, got builds=\(store.beforeMeetingHistoryBuildCount)",
                   &problems)

            clock.advance(60)
            store.updateTimeDrivenFigures()
            clock.advance(60)
            store.updateTimeDrivenFigures()
            expect(store.beforeMeetingHistoryBuildCount == 1,
                   "minute ticks must reuse cached typical history instead of rescanning archive, got builds=\(store.beforeMeetingHistoryBuildCount)",
                   &problems)

            return problems
        }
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

            let reader = AsyncFakeCalendarReader()
            reader.status = .fullAccess
            reader.calendars = [CalendarInfo(id: "work", title: "Work")]
            let meetingStart = clock.value.addingTimeInterval(35 * 60)
            reader.events = [
                CalendarEvent(title: "Design review", start: meetingStart,
                              end: meetingStart.addingTimeInterval(1_800), calendarID: "work")
            ]
            let access = CalendarAccess(reader: reader, isEnabled: { persistence.useCalendar },
                                        now: { clock.value }, workQueue: { $0() }, deliver: { $0() })
            access.onUpdated = { store.handleCalendarUpdate() }
            store.attach(calendar: access)
            store.refresh()

            expect(store.beforeMeetingCard?.headline == "35 min until Design review"
                   && store.beforeMeetingSessionLine == nil,
                   "idle store should show card and no session line", &problems)

            store.start(intent: "Coding", workType: .deepWork)
            expect(store.beforeMeetingCard == nil && store.beforeMeetingSessionLine == nil,
                   "during a session > 30 min before meeting, show nothing", &problems)

            clock.advance(4 * 60)
            store.updateTimeDrivenFigures()
            expect(store.beforeMeetingSessionLine == nil,
                   "at 31 min before meeting, running session must still show nothing", &problems)

            clock.advance(60)
            store.updateTimeDrivenFigures()
            expect(store.beforeMeetingSessionLine == "Design review in 30 min",
                   "at 30 min the quiet line must appear, got \(String(describing: store.beforeMeetingSessionLine))",
                   &problems)

            clock.advance(25 * 60)
            store.updateTimeDrivenFigures()
            expect(store.beforeMeetingCard == nil
                   && store.beforeMeetingSessionLine == "Design review in 5 min",
                   "at 5 min before meeting, show quiet line, got \(String(describing: store.beforeMeetingSessionLine))",
                   &problems)

            store.startBreak()
            expect(store.beforeMeetingCard == nil && store.beforeMeetingSessionLine == nil,
                   "on a break, before-meeting card and line must hide", &problems)
            store.endBreak()
            expect(store.beforeMeetingSessionLine == "Design review in 5 min",
                   "ending break restores the quiet line while session runs", &problems)

            store.markAway()
            expect(store.beforeMeetingCard == nil && store.beforeMeetingSessionLine == nil,
                   "during Step Away, show nothing", &problems)
            store.endAway()

            clock.advance(5 * 60)
            store.updateTimeDrivenFigures()
            expect(store.beforeMeetingCard == nil && store.beforeMeetingSessionLine == nil,
                   "once the meeting is under way, show nothing", &problems)

            return problems
        }
    }

    // MARK: - 4. Start click-time rechecks (expired, running session, deleted work)

    private static func startingSuggestionAndClickRechecks() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-before-meeting-start-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(SelfTest.anchoredNow())
            let persistence = PersistenceStore(defaults: defaults)
            persistence.useCalendar = true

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
            _ = store.changeNextStep(.save("Check changelog"), for: releaseLatest.id, expecting: nil)

            let reader = AsyncFakeCalendarReader()
            reader.status = .fullAccess
            let meetingStart = clock.value.addingTimeInterval(35 * 60)
            reader.events = [
                CalendarEvent(title: "Design review", start: meetingStart,
                              end: meetingStart.addingTimeInterval(30 * 60), calendarID: "work")
            ]
            let access = CalendarAccess(reader: reader, isEnabled: { persistence.useCalendar },
                                        now: { clock.value }, workQueue: { $0() }, deliver: { $0() })
            store.attach(calendar: access)
            store.refresh()

            let candidates = store.beforeMeetingCandidates(at: clock.value)
            expect(candidates.first?.name == "Release prep",
                   "open next step should lead beforeMeetingCandidates, got \(candidates.map(\.name))", &problems)
            guard let staleReleaseSuggestion = store.beforeMeetingCard?.suggestion else {
                return problems + ["expected Release prep suggestion"]
            }

            // (A) Session started elsewhere before the click -> MUST NEVER replace running session!
            store.start(intent: "Other active work", workType: .deepWork)
            let activeThreadBeforeClick = store.engine.activeThreadID
            store.startBeforeMeetingSuggestion(staleReleaseSuggestion)
            expect(store.engine.state.isRunning
                   && store.engine.sessionName == "Other active work"
                   && store.engine.activeThreadID == activeThreadBeforeClick,
                   "clicking a stale before-meeting suggestion must never replace a running session", &problems)
            store.stop()

            // (B) Offer expired (clock advances so 30m task no longer fits 25m gap) -> do nothing, refresh card!
            clock.advance(10 * 60) // now 25m until meeting; Release prep is 30m -> no longer fits!
            store.startBeforeMeetingSuggestion(staleReleaseSuggestion)
            expect(store.engine.state == .idle
                   && store.beforeMeetingCard?.suggestion?.candidate.name == "Inbox triage",
                   "clicking an offer that no longer fits must stay idle and refresh the card, got state=\(store.engine.state) suggestion=\(String(describing: store.beforeMeetingCard?.suggestion?.candidate.name))",
                   &problems)

            // (C) Deleted work before click -> remove Inbox triage's latest record, click stale Inbox suggestion
            // -> must NOT fall back to quick start, stays idle and refreshes card!
            guard let staleInboxSuggestion = store.beforeMeetingCard?.suggestion else {
                return problems + ["expected Inbox triage suggestion for 25m gap"]
            }
            _ = archive.edit(removing: [inboxLatest], adding: [])
            store.startBeforeMeetingSuggestion(staleInboxSuggestion)
            expect(store.engine.state == .idle
                   && store.beforeMeetingCard?.suggestion == nil,
                   "clicking deleted work must not fall back to quick start and must refresh card", &problems)

            // (D) Happy path still works when valid: restore gap to 40m and start open next step.
            reader.events = [
                CalendarEvent(title: "Design review",
                              start: clock.value.addingTimeInterval(40 * 60),
                              end: clock.value.addingTimeInterval(70 * 60), calendarID: "work")
            ]
            reader.postStoreChanged()
            store.refresh()
            guard let freshSuggestion = store.beforeMeetingCard?.suggestion else {
                return problems + ["expected fresh Release prep suggestion"]
            }
            store.startBeforeMeetingSuggestion(freshSuggestion)
            expect(store.engine.state.isRunning
                   && store.engine.sessionName == "Release prep"
                   && store.engine.activeThreadID == releaseThread,
                   "valid next-step click within 60m should continue its thread", &problems)

            return problems
        }
    }

    // MARK: - 5. Recording off with a meeting entering, counting down and leaving window

    private static func recordingOffTickerLifecycle() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-before-meeting-ticker-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(SelfTest.anchoredNow())
            let persistence = PersistenceStore(defaults: defaults)
            persistence.isUsageTrackingEnabled = false
            persistence.useCalendar = true
            let archive = SelfTest.makeArchive(clock)
            let engine = SessionEngine(store: persistence, archive: archive,
                                       ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            // Real ticker scheduling, app recording OFF (no tracker observing).
            let store = SessionStore(engine: engine, schedulesTicker: true, now: { clock.value })
            defer {
                persistence.useCalendar = false
                store.refresh()
            }

            let reader = AsyncFakeCalendarReader()
            reader.status = .fullAccess
            reader.honoursRange = true
            // Far meeting (8 hours away, outside Focus's horizon): ticker must stay OFF.
            reader.events = [
                CalendarEvent(title: "Late sync",
                              start: clock.value.addingTimeInterval(8 * 3_600),
                              end: clock.value.addingTimeInterval(9 * 3_600), calendarID: "work")
            ]
            var renewals: [(delay: TimeInterval, run: () -> Void)] = []
            let access = CalendarAccess(reader: reader, isEnabled: { persistence.useCalendar },
                                        now: { clock.value }, workQueue: { $0() }, deliver: { $0() },
                                        runLater: { delay, run in
                                            renewals = [(delay, run)]
                                            return { renewals = [] }
                                        })
            access.onUpdated = { store.handleCalendarUpdate() }
            store.attach(calendar: access)
            store.refresh()

            expect(access.events.count == 1, "the first read must reach through tomorrow, for Day Review", &problems)
            expect(!store.hasScheduledTicker && store.beforeMeetingCard == nil,
                   "with recording off and no nearby meeting, existing ticker must stay off", &problems)

            // Nothing changes in the calendar, yet the meeting must still be found
            // before it comes within three hours: one read is waiting to run.
            let lateSync = clock.value.addingTimeInterval(8 * 3_600)
            let started = clock.value
            while let renewal = renewals.first, !store.hasScheduledTicker,
                  clock.value.timeIntervalSince(started) < 8 * 3_600 {
                renewals = []
                clock.advance(renewal.delay)
                renewal.run()
            }
            expect(store.hasScheduledTicker && lateSync.timeIntervalSince(clock.value) > BeforeMeeting.lookahead,
                   "a distant meeting must be found before it enters the window with recording off", &problems)
            clock.value = started
            reader.events = []
            reader.postStoreChanged()
            persistence.useCalendar = false
            access.setEnabled(false)
            expect(renewals.isEmpty, "turning the calendar off must cancel the waiting read", &problems)
            persistence.useCalendar = true
            access.setEnabled(true)

            // Meeting 3h 2m away (within nearby horizon, just outside 3h window): ticker turns ON.
            let meetingStart = clock.value.addingTimeInterval(3 * 3_600 + 2 * 60)
            let meetingEnd = meetingStart.addingTimeInterval(30 * 60)
            reader.events = [
                CalendarEvent(title: "Design review", start: meetingStart, end: meetingEnd, calendarID: "work")
            ]
            reader.postStoreChanged()
            expect(store.hasScheduledTicker && store.beforeMeetingCard == nil,
                   "with recording off and a meeting about to enter the window, ticker must stay alive", &problems)

            // Advance 2m so the meeting enters the 3-hour window, run a tick -> card appears!
            clock.advance(2 * 60)
            store.runTick()
            expect(store.beforeMeetingCard?.headline == "3 hr until Design review",
                   "card must appear when meeting enters 3h window with recording off, got \(String(describing: store.beforeMeetingCard?.headline))",
                   &problems)

            // Advance 2h 30m -> card counts down!
            clock.advance(150 * 60)
            store.runTick()
            expect(store.beforeMeetingCard?.headline == "30 min until Design review",
                   "card must count down with recording off, got \(String(describing: store.beforeMeetingCard?.headline))",
                   &problems)

            // Advance 30m -> meeting starts -> card disappears on time, and the
            // one-tap start takes its place for as long as the meeting lasts.
            clock.advance(30 * 60)
            store.runTick()
            expect(store.beforeMeetingCard == nil && store.startableMeeting != nil && store.hasScheduledTicker,
                   "card must disappear as the meeting starts, and the meeting be startable while it lasts", &problems)
            clock.advance(30 * 60)
            store.runTick()
            expect(store.startableMeeting == nil && !store.hasScheduledTicker,
                   "the ticker must stop as the meeting ends, with nothing else near", &problems)

            return problems
        }
    }

    // MARK: - 6. Off-state zero EventKit calls & async invalidation / out-of-order fetches

    private static func offStateAndAsyncCalendarAccess() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-before-meeting-async-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(SelfTest.anchoredNow())
            let persistence = PersistenceStore(defaults: defaults)
            // Off by default.
            let archive = SelfTest.makeArchive(clock)
            let engine = SessionEngine(store: persistence, archive: archive,
                                       ownBundleID: FocusConstants.bundleIdentifier,
                                       schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            let center = NotificationCenter()

            let reader = AsyncFakeCalendarReader()
            reader.status = .fullAccess
            reader.calendars = [CalendarInfo(id: "work", title: "Work")]
            reader.events = [
                CalendarEvent(title: "Initial", start: clock.value.addingTimeInterval(30 * 60),
                              end: clock.value.addingTimeInterval(60 * 60), calendarID: "work")
            ]

            var pendingWork: [() -> Void] = []
            var pendingDeliver: [() -> Void] = []
            let access = CalendarAccess(
                reader: reader,
                isEnabled: { persistence.useCalendar },
                now: { clock.value },
                workQueue: { pendingWork.append($0) },
                deliver: { pendingDeliver.append($0) },
                notificationCenter: center
            )
            access.onUpdated = { store.handleCalendarUpdate() }
            store.attach(calendar: access)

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
                openURL: { _ in },
                openLoginItemsPane: {}
            )

            // Exercise launch, store refresh, Permissions, Settings appear and app activation while OFF.
            store.refresh()
            access.refreshAuthorization()
            access.refreshIfNeeded(force: true)
            access.invalidateAndRefreshIfEnabled()
            permissions.refresh()

            let settingsModel = SettingsModel(store: persistence, isTrackingEnabled: true,
                                              onChange: {}, onTrackingChanged: { _ in })
            let focusHost = NSHostingView(rootView: SettingsGroups(model: settingsModel, section: .focus)
                .environment(\.calendarAccess, access)
                .environment(\.permissions, permissions)
                .frame(width: SettingsLayout.detailMeasure))
            focusHost.frame = NSRect(x: 0, y: 0, width: SettingsLayout.detailMeasure, height: 800)
            focusHost.layoutSubtreeIfNeeded()

            let permHost = NSHostingView(rootView: PermissionsChecklistView(permissions: permissions)
                .environment(\.calendarAccess, access)
                .frame(width: SettingsLayout.detailMeasure))
            permHost.frame = NSRect(x: 0, y: 0, width: SettingsLayout.detailMeasure, height: 600)
            permHost.layoutSubtreeIfNeeded()

            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))

            expect(reader.authorizationStatusCount == 0
                   && reader.requestCount == 0
                   && reader.fetchCount == 0
                   && reader.observerCount == 0
                   && pendingWork.isEmpty
                   && permissions.status(for: .calendar) == .notEnabled
                   && permissions.status(for: .calendar).label == "Off",
                   "while off, zero EventKit calls (including authorizationStatus) may occur and Permissions must show Off; got auth=\(reader.authorizationStatusCount) req=\(reader.requestCount) fetch=\(reader.fetchCount)",
                   &problems)

            // Queued read cancelled before switching off must neither start nor publish.
            persistence.useCalendar = true
            access.setEnabled(true)
            expect(pendingWork.count == 1 && reader.fetchCount == 0,
                   "turning on should queue one background fetch", &problems)
            persistence.useCalendar = false
            access.setEnabled(false)
            let cancelledWork = pendingWork.removeFirst()
            cancelledWork()
            while !pendingDeliver.isEmpty { pendingDeliver.removeFirst()() }
            expect(reader.fetchCount == 0 && access.events.isEmpty && reader.observerCount == 0,
                   "a read queued before switching off must neither call fetchSnapshot nor publish, got fetchCount=\(reader.fetchCount)",
                   &problems)

            // Enable and complete Fetch 1 ("Meeting 1").
            let m1 = [CalendarEvent(title: "Meeting 1", start: clock.value.addingTimeInterval(30 * 60),
                                    end: clock.value.addingTimeInterval(60 * 60), calendarID: "work")]
            let m2 = [CalendarEvent(title: "Stale 2", start: clock.value.addingTimeInterval(25 * 60),
                                    end: clock.value.addingTimeInterval(55 * 60), calendarID: "work")]
            let m3 = [CalendarEvent(title: "Newest 3", start: clock.value.addingTimeInterval(20 * 60),
                                    end: clock.value.addingTimeInterval(50 * 60), calendarID: "work")]
            let m4 = [CalendarEvent(title: "After toggle 4", start: clock.value.addingTimeInterval(15 * 60),
                                    end: clock.value.addingTimeInterval(45 * 60), calendarID: "work")]

            reader.events = m1
            persistence.useCalendar = true
            access.setEnabled(true)
            pendingWork.removeFirst()()
            pendingDeliver.removeFirst()()
            expect(access.events.first?.title == "Meeting 1",
                   "initial fetch should publish Meeting 1", &problems)

            // EKEventStoreChanged starts Fetch 2 and keeps what was read until it lands.
            reader.events = m2
            reader.postStoreChanged()
            expect(access.events.first?.title == "Meeting 1" && store.beforeMeetingCard != nil
                   && pendingWork.count == 1,
                   "a calendar change must queue a read without blanking the card", &problems)

            // Run Fetch 2 on background queue (holds delivery in pendingDeliver[0]).
            pendingWork.removeFirst()()
            expect(pendingDeliver.count == 1, "Fetch 2 delivery should be held", &problems)

            // Day change invalidates and queues Fetch 3 ("Newest 3"); complete Fetch 3 BEFORE Fetch 2 delivers!
            reader.events = m3
            center.post(name: .NSCalendarDayChanged, object: nil)
            expect(pendingWork.count == 1, "day change must queue a fresh fetch without dropping it", &problems)
            pendingWork.removeFirst()()
            let deliverFetch2 = pendingDeliver.removeFirst()
            let deliverFetch3 = pendingDeliver.removeFirst()
            deliverFetch3()
            expect(access.events.first?.title == "Newest 3",
                   "newer Fetch 3 should publish Newest 3", &problems)
            // Now deliver older Fetch 2 out of order -> must NOT overwrite Newest 3!
            deliverFetch2()
            expect(access.events.first?.title == "Newest 3",
                   "out-of-order older fetch must never overwrite newer result, got \(String(describing: access.events.first?.title))",
                   &problems)

            // So does a time-zone change.
            center.post(name: .NSSystemTimeZoneDidChange, object: nil)
            expect(!access.events.isEmpty && pendingWork.count == 1,
                   "time-zone change must queue a read and keep the old one until then", &problems)

            // Off then on during an in-flight fetch: newest fetch is NEVER dropped and wins!
            // Run the TZ-triggered fetch (captures m3, delivery held), then toggle off -> on -> Fetch 4.
            pendingWork.removeFirst()()
            let deliverBeforeToggle = pendingDeliver.removeFirst()
            persistence.useCalendar = false
            access.setEnabled(false)
            reader.events = m4
            persistence.useCalendar = true
            access.setEnabled(true)
            expect(pendingWork.count == 1,
                   "off then on during an in-flight fetch must start a new fetch, never drop it", &problems)
            pendingWork.removeFirst()()
            let deliverAfterToggle = pendingDeliver.removeFirst()
            deliverAfterToggle()
            deliverBeforeToggle()
            expect(access.events.first?.title == "After toggle 4",
                   "after off-then-on mid-fetch, newest fetch must win, got \(String(describing: access.events.first?.title))",
                   &problems)

            // And a wake.
            access.invalidateAndRefreshIfEnabled()
            expect(!access.events.isEmpty && pendingWork.count == 1,
                   "a wake must queue a read and keep the old one until then", &problems)

            // Access revocation drops cache and stops observing.
            reader.status = .denied
            access.refreshAuthorization()
            while !pendingWork.isEmpty { pendingWork.removeFirst()() }
            while !pendingDeliver.isEmpty { pendingDeliver.removeFirst()() }
            expect(access.authorization == .denied && access.events.isEmpty && reader.observerCount == 0,
                   "revocation must clear cache and remove observers", &problems)

            return problems
        }
    }

    // MARK: - 7. No-duplicate presentation in both Window and Popover

    private static func noDuplicatePresentationInWindowAndPopover() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-before-meeting-dedup-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(SelfTest.anchoredNow())
            let persistence = PersistenceStore(defaults: defaults)
            persistence.useCalendar = true

            // Case A: Suggestion matches the featured Next step ("API review").
            let apiThread = UUID()
            let apiLatest = SessionRecord(
                name: "API review", workType: .deepWork,
                start: clock.value.addingTimeInterval(-50 * 60),
                end: clock.value.addingTimeInterval(-15 * 60),
                workSeconds: 35 * 60, threadID: apiThread)
            let inboxThread = UUID()
            let inboxLatest = SessionRecord(
                name: "Inbox triage", workType: .admin,
                start: clock.value.addingTimeInterval(-40 * 60),
                end: clock.value.addingTimeInterval(-20 * 60),
                workSeconds: 20 * 60, threadID: inboxThread)
            let records: [SessionRecord] = [
                SessionRecord(name: "API review", workType: .deepWork,
                              start: clock.value.addingTimeInterval(-72 * 3_600),
                              end: clock.value.addingTimeInterval(-72 * 3_600 + 35 * 60),
                              workSeconds: 35 * 60),
                SessionRecord(name: "API review", workType: .deepWork,
                              start: clock.value.addingTimeInterval(-24 * 3_600),
                              end: clock.value.addingTimeInterval(-24 * 3_600 + 35 * 60),
                              workSeconds: 35 * 60),
                apiLatest,
                SessionRecord(name: "Inbox triage", workType: .admin,
                              start: clock.value.addingTimeInterval(-72 * 3_600),
                              end: clock.value.addingTimeInterval(-72 * 3_600 + 20 * 60),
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
            _ = store.changeNextStep(.save("Finish error cases"), for: apiLatest.id, expecting: nil)

            let reader = AsyncFakeCalendarReader()
            reader.status = .fullAccess
            reader.events = [
                CalendarEvent(title: "Design review",
                              start: clock.value.addingTimeInterval(42 * 60),
                              end: clock.value.addingTimeInterval(102 * 60), calendarID: "work")
            ]
            let access = CalendarAccess(reader: reader, isEnabled: { persistence.useCalendar },
                                        now: { clock.value }, workQueue: { $0() }, deliver: { $0() })
            store.attach(calendar: access)
            store.refresh()

            guard let cardA = store.beforeMeetingCard, let featuredA = store.focusNextStep else {
                return problems + ["expected card and featured next step for Case A"]
            }
            let popoverRowsA = FocusContinuationSource.rows(
                threads: store.continuableThreads, quickStarts: store.quickStarts, limit: 3, featured: featuredA
            )
            expect(!BeforeMeetingPresentation.showsSuggestionRow(card: cardA, featured: featuredA),
                   "window must omit duplicate suggestion row when it matches Next step", &problems)
            expect(!BeforeMeetingPresentation.showsSuggestionRow(card: cardA, featured: featuredA, visibleRows: popoverRowsA),
                   "popover must omit duplicate suggestion row when it matches Next step", &problems)
            expect(BeforeMeetingPresentation.nextStepFitReason(card: cardA, featured: featuredA) == "Usually 35 min",
                   "Next step line must receive Usually 35 min", &problems)
            expect(cardA.suggestionShare != nil,
                   "free-time bar must retain its shaded suggestion portion even when row is deduplicated", &problems)

            // Case B: Dismiss Next step so suggestion is Inbox triage (a Continue thread row).
            // In Popover (Continue list visible): meeting card omits duplicate row, Continue row gets "Usually 20 min".
            // In Window (no Continue list under bar): meeting card keeps its suggestion row so Start appears once.
            if let existing = store.sessionMetadata(for: apiLatest.id)?.nextStep {
                _ = store.changeNextStep(.dismiss, for: apiLatest.id, expecting: existing)
            }
            reader.events = [
                CalendarEvent(title: "Design review",
                              start: clock.value.addingTimeInterval(25 * 60),
                              end: clock.value.addingTimeInterval(55 * 60), calendarID: "work")
            ]
            reader.postStoreChanged()
            store.refresh()

            guard let cardB = store.beforeMeetingCard else {
                return problems + ["expected card for Case B"]
            }
            let popoverRowsB = FocusContinuationSource.rows(
                threads: store.continuableThreads, quickStarts: store.quickStarts, limit: 3, featured: store.focusNextStep
            )
            expect(cardB.suggestion?.candidate.name == "Inbox triage",
                   "expected Inbox triage suggestion for 25m gap, got \(String(describing: cardB.suggestion?.candidate.name))",
                   &problems)
            expect(!BeforeMeetingPresentation.showsSuggestionRow(card: cardB, featured: store.focusNextStep, visibleRows: popoverRowsB),
                   "popover must omit duplicate suggestion row when it matches a visible Continue row", &problems)
            expect(BeforeMeetingPresentation.showsSuggestionRow(card: cardB, featured: store.focusNextStep),
                   "window has no Continue list under the bar, so it must show the suggestion row once", &problems)
            if case .thread(let matchedThread)? = popoverRowsB.first(where: {
                if case .thread(let t) = $0 { return t.threadID == inboxThread }
                return false
            }) {
                let reason = BeforeMeetingPresentation.threadFitReason(card: cardB, thread: matchedThread)
                expect(reason == "Usually 20 min",
                       "matching Continue row must receive Usually 20 min, got \(String(describing: reason))", &problems)
                let detail = FocusContinuationDetail.full(
                    category: matchedThread.workType.displayName, app: nil,
                    stretches: matchedThread.segments, note: reason
                )
                expect(detail.contains("Usually 20 min"),
                       "Continue row detail must display Usually 20 min, got \(detail)", &problems)
            } else {
                problems.append("expected Inbox triage in visible Continue rows")
            }

            // Case C: the same work parked. The parked card already offers it, so
            // the meeting card leaves its row out and the parked row says it fits.
            reader.events = [
                CalendarEvent(title: "Design review",
                              start: clock.value.addingTimeInterval(42 * 60),
                              end: clock.value.addingTimeInterval(102 * 60), calendarID: "work")
            ]
            reader.postStoreChanged()
            let parkedResult = store.changeNextStep(
                .park("", at: apiLatest.end), for: apiLatest.id,
                expecting: store.sessionMetadata(for: apiLatest.id)?.nextStep)
            store.refresh()
            guard parkedResult == .saved, let cardC = store.beforeMeetingCard,
                  let parkedItem = store.parkedWork.first else {
                return problems + ["expected a card and parked work for Case C, got \(parkedResult)"]
            }
            expect(cardC.suggestion?.candidate.name == "API review" && parkedItem.recordID == apiLatest.id,
                   "parked work that fits must be suggested, got \(String(describing: cardC.suggestion?.candidate.name))",
                   &problems)
            for surface in [ParkCaptureSurface.focus, .popover] {
                expect(!BeforeMeetingPresentation.showsSuggestionRow(
                    card: cardC, featured: store.focusNextStep, parked: store.parkedWorkInView(on: surface)),
                       "\(surface) must not offer parked work twice", &problems)
            }
            expect(BeforeMeetingPresentation.parkedFitReason(card: cardC, item: parkedItem) == "Usually 35 min",
                   "the parked row must say the work fits", &problems)
            expect(BeforeMeetingPresentation.showsSuggestionRow(card: cardC, featured: nil, parked: []),
                   "parked work out of view may still be suggested", &problems)

            // While its "Where were you?" field is open it cannot be resumed, so
            // the card suggests other work, and returns to it when the field closes.
            store.parkDraft = ParkWorkDraft(recordID: apiLatest.id, title: apiLatest.name, parkedAt: apiLatest.end,
                                            surface: .focus, markerSaved: true,
                                            original: store.sessionMetadata(for: apiLatest.id)?.nextStep)
            store.refreshBeforeMeeting()
            if let cardWhileParking = store.beforeMeetingCard, let other = cardWhileParking.suggestion {
                expect(other.candidate.name != "API review"
                       && BeforeMeetingPresentation.showsSuggestionRow(
                        card: cardWhileParking, featured: store.focusNextStep,
                        parked: store.parkedWorkInView(on: .focus)),
                       "an open Park field must leave other fitting work to start, got \(other.candidate.name)", &problems)
            } else {
                problems.append("an open Park field hid every suggestion")
            }
            store.closeParkField()
            expect(store.beforeMeetingCard?.suggestion?.candidate.name == "API review",
                   "closing the Park field must bring the parked suggestion back", &problems)

            // Dismissing it moves the suggestion on at once, not a minute later.
            _ = store.dismissParkedWork(parkedItem)
            expect(store.beforeMeetingCard != nil
                   && store.beforeMeetingCard?.suggestion?.candidate.name != "API review",
                   "a dismissed parked step must leave the meeting card at once", &problems)

            // Past the finish line the card keeps the time and stops offering work.
            persistence.finishLineMinute = 23 * 60 + 59
            store.finishDayEarly()
            expect(store.beforeMeetingCard != nil && store.beforeMeetingCard?.suggestion == nil,
                   "after the day is finished the meeting card must not suggest work", &problems)

            return problems
        }
    }

    // MARK: - 8. Settings, Permissions & firm privacy guarantees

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

            expect(!persistence.useCalendar && persistence.excludedCalendarIDs.isEmpty,
                   "calendar setting must be off by default", &problems)

            let reader = AsyncFakeCalendarReader()
            reader.status = .fullAccess
            let secretTitle = "Quarterly Board Secret XYZ"
            let secretCalName = "Board Calendar Secret"
            let secretAccount = "Secret Account Name"
            reader.calendars = [
                CalendarInfo(id: "cal-secret-1", title: secretCalName, account: secretAccount),
                CalendarInfo(id: "cal-off-id", title: "Personal Secret Calendar"),
            ]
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

            expect(permissions.status(for: .calendar) == .notEnabled && !permissions.calendarNeedsAttention,
                   "calendar permission should be .notEnabled while setting is off", &problems)
            permissions.request(.calendar)
            expect(reader.requestCount == 0 && openedURLs.isEmpty,
                   "PermissionsModel.request(.calendar) must never prompt macOS", &problems)

            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: { store.refresh() }, onTrackingChanged: { _ in })
            settings.onCalendarChanged = { enabled in
                access.setEnabled(enabled)
                store.handleCalendarUpdate()
                permissions.refresh()
            }
            store.attach(calendar: access)
            settings.useCalendar = true
            settings.setCalendarIncluded(false, id: "cal-off-id")
            expect(permissions.status(for: .calendar) == .granted
                   && store.beforeMeetingCard?.headline == "30 min until \(secretTitle)",
                   "enabled granted calendar should show upcoming meeting in memory", &problems)

            // Excluded calendars save ONLY the opaque identifier, never calendar names or events.
            expect(defaults.stringArray(forKey: "fc.excludedCalendarIDs") == ["cal-off-id"],
                   "excluded calendar preference must store only the identifier", &problems)
            let defaultsBlob = String(describing: defaults.dictionaryRepresentation())
            let backupBlob = String(describing: persistence.backupSnapshot)
            let askPrivacy = AskDaybookGuide.lookup(topic: "privacy", store: store).text
            let diagReport = SettingsDiagnostics.unavailable.copyReport(dataFolderName: "Daybook")
            for (name, text) in [("defaults", defaultsBlob), ("backupSnapshot", backupBlob),
                                 ("Ask", askPrivacy), ("diagnostics", diagReport)] {
                expect(!text.contains(secretTitle)
                       && !text.contains(secretCalName)
                       && !text.contains(secretAccount)
                       && !text.contains("Personal Secret Calendar"),
                       "calendar names and events must never appear in \(name)", &problems)
            }
            expect(persistence.backupSnapshot["fc.useCalendar"] == nil
                   && persistence.backupSnapshot["fc.excludedCalendarIDs"] == nil,
                   "calendar preference keys must stay excluded from backupSnapshot", &problems)

            // Every user-facing privacy sentence accurately states that only turned-off calendar
            // identifiers are saved, and a meeting's name only by choice.
            let calendarSection = SettingsPrivacyDisclosure.current.sections.first { $0.id == "calendar" }
            let disclosureText = calendarSection?.items.map(\.text).joined(separator: " ") ?? ""
            let helpText = SettingsHelpText.calendar.map(\.text).joined(separator: " ")
            for (label, copy) in [
                ("consentExplanation", BeforeMeeting.consentExplanation),
                ("permission.purpose", DaybookPermission.calendar.purpose),
                ("privacyDisclosure", disclosureText),
                ("settingsHelp", helpText),
            ] {
                expect(copy.localizedCaseInsensitiveContains("identifier")
                       && copy.localizedCaseInsensitiveContains("never")
                       && copy.localizedCaseInsensitiveContains("choose")
                       && !copy.localizedCaseInsensitiveContains("never saves calendar details"),
                       "\(label) must accurately describe saved excluded calendar identifiers, got: \(copy)",
                       &problems)
            }
            expect(disclosureText.contains("backups") && disclosureText.contains("Ask Daybook"),
                   "privacy disclosure must mention backups and Ask Daybook", &problems)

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

            // Settings search & Restore Defaults clears both useCalendar and excludedCalendarIDs.
            for query in ["calendar", "meetings", "free time", "before meeting"] {
                let hits = SettingsSearchEngine.search(query)
                expect(hits.contains { $0.entry.section == .focus && $0.entry.panelTitle == "Calendar" },
                       "Settings search for \"\(query)\" must surface Calendar under Sessions & Goals", &problems)
            }
            settings.restoreDefaults(for: .focus)
            expect(!settings.useCalendar
                   && settings.excludedCalendarIDs.isEmpty
                   && defaults.stringArray(forKey: "fc.excludedCalendarIDs") == nil,
                   "Restore Defaults on Sessions & Goals must reset Use my calendar and clear excluded calendar identifiers",
                   &problems)

            return problems
        }
    }

    // MARK: - 9. Surface layouts & time-zone independence

    private static func surfacesLayoutAndTimeZoneSafety() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for zoneID in ["UTC", "Australia/Sydney", "America/Los_Angeles"] {
                guard let tz = TimeZone(identifier: zoneID) else { continue }
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = tz
                let anchor = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 10, minute: 0))!
                let event = CalendarEvent(title: "Design review",
                                          start: anchor.addingTimeInterval(42 * 60),
                                          end: anchor.addingTimeInterval(102 * 60), calendarID: "work")
                let card = BeforeMeeting.card(events: [event], candidates: [], records: [],
                                              now: anchor, calendar: cal)
                expect(card?.headline == "42 min until Design review",
                       "headline must hold in \(zoneID), got \(String(describing: card?.headline))", &problems)
            }

            let suggestionStore = Snapshotter.beforeMeetingStore(for: .beforeMeetingSuggestion)
            let freeOnlyStore = Snapshotter.beforeMeetingStore(for: .beforeMeetingFreeTimeOnly)
            let runningStore = Snapshotter.beforeMeetingStore(for: .beforeMeetingRunningSoon)
            defer { FixtureFactory.cleanUp() }

            if let card = suggestionStore.beforeMeetingCard {
                for compact in [true, false] {
                    let host = NSHostingView(rootView: BeforeMeetingCardView(
                        store: suggestionStore, card: card, compact: compact,
                        showsSuggestionRow: BeforeMeetingPresentation.showsSuggestionRow(
                            card: card, featured: suggestionStore.focusNextStep
                        )
                    ).frame(width: compact ? 320 : 620))
                    host.frame = NSRect(x: 0, y: 0, width: compact ? 320 : 620, height: 180)
                    host.layoutSubtreeIfNeeded()
                    expect(host.fittingSize.height > 0,
                           "BeforeMeetingCardView(compact=\(compact)) failed layout", &problems)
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
