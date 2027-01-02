import Foundation

/// What a meeting in the calendar can be turned into: an away answer, a
/// session started in one tap, and a plan for the rest of the goal. Nothing
/// of it is kept until the person chooses it.
enum CalendarActionChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A meeting held while away is offered, and saved only when chosen, with the rest uncounted", awayMeeting),
        ("A meeting saved for an absence undoes, answers again and can be removed like any session", awayMeetingUndo),
        ("A meeting answer that cannot be saved changes nothing and keeps its Retry", awayMeetingRefused),
        ("A meeting answer interrupted by a quit is finished once at the next launch", awayMeetingReplay),
        ("A meeting under way starts in one tap under its name, and is not offered twice", startsMeeting),
        ("The goal says what is left and what the meetings leave free", goalPlan),
    ]

    @MainActor private final class Rig {
        let clock = TestClock(SelfTest.anchoredNow())
        let reader = SnapshotCalendarReader(status: .fullAccess, calendars: [CalendarInfo(id: "work", title: "Work")])
        let suite = "fc-selftest-calendar-action-\(UUID().uuidString)"
        let directory = SelfTest.scratchDirectory()
        let defaults: UserDefaults
        var refusesWrites = false
        private(set) var engine: SessionEngine!
        private(set) var store: SessionStore!

        init?() {
            guard let defaults = MemoryDefaults.suite(named: suite) else { return nil }
            self.defaults = defaults
            open()
        }

        /// The app as a launch finds it, on the same folder and preferences.
        func open() {
            let clock = self.clock
            let persistence = PersistenceStore(defaults: defaults)
            persistence.useCalendar = true
            let archive = SessionArchive(directory: directory, now: { clock.value },
                                         writeOverride: { [weak self] _ in
                                             self?.refusesWrites == true ? "The disk is full." : nil
                                         })
            engine = SessionEngine(store: persistence, archive: archive, ownBundleID: FocusConstants.bundleIdentifier,
                                   schedulesDwell: false, now: { clock.value })
            store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
        }

        func attach() {
            let clock = self.clock, store = self.store
            let access = CalendarAccess(reader: reader, isEnabled: { true }, now: { clock.value },
                                        workQueue: { $0() }, deliver: { $0() })
            access.onUpdated = { [weak store] in store?.handleCalendarUpdate() }
            self.store.attach(calendar: access)
            self.store.handleCalendarUpdate()
        }

        /// A meeting from `from` to `to` minutes after now.
        func meet(_ title: String, _ from: Double, _ to: Double) {
            reader.events = [CalendarEvent(title: title, start: clock.value.addingTimeInterval(from * 60),
                                           end: clock.value.addingTimeInterval(to * 60), calendarID: "work")]
        }

        /// Ten minutes of work, then fifty away with a meeting in the middle
        /// forty: the question is up.
        func askedAfterMeeting() {
            meet("Design review", 15, 55)
            engine.start(workType: .deepWork, intent: "Parser")
            clock.advance(600)
            engine.transition(on: .awayBegan(trigger: .screenLock))
            clock.advance(3_000)
            engine.transition(on: .awayEnded)
            store.catchUpWithEngine()
            attach()
        }

        var saved: [SessionRecord] { engine.archive.records.filter { $0.name == "Design review" } }
        func close() { MemoryDefaults.remove(named: suite) }
    }

    private static func awayMeeting() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let rig = Rig() else { return ["no isolated defaults"] }
            defer { rig.close() }
            let began = rig.clock.value
            rig.askedAfterMeeting()
            guard let meeting = rig.store.awayAnswerContext.meeting else {
                return ["the meeting was not offered, glance \(String(describing: rig.store.calendarGlance?.meetings))"]
            }
            expect(meeting.name == "Design review" && meeting.end.timeIntervalSince(meeting.start) == 2_400,
                   "offered whole, got \(meeting)", &problems)
            expect(rig.saved.isEmpty, "a meeting was saved before it was chosen", &problems)

            expect(rig.store.resolveAway(as: meeting, expectedID: rig.engine.pendingDecisionID), "the answer was refused", &problems)
            rig.store.catchUpWithEngine()
            let record = rig.saved.first
            expect(rig.saved.count == 1 && record?.workType == .meetings && record?.workSeconds == 2_400
                   && record?.start == began.addingTimeInterval(900),
                   "one Meetings session of 40 minutes, got \(String(describing: record))", &problems)
            expect(record.map { $0.threadID == $0.id } == true, "the meeting joined the work it interrupted", &problems)
            expect(rig.engine.state == .running && rig.engine.elapsed < 1, "work goes on afresh, got \(rig.engine.state) \(rig.engine.elapsed)", &problems)
            let total = rig.engine.archive.records.reduce(0) { $0 + $1.workSeconds }
            expect(total == 3_000, "10 minutes of work and the meeting, the rest uncounted, got \(total)", &problems)

            rig.store.usage = SelfTest.makeUsageArchive(rig.clock, sessions: [])
            rig.store.setDashboardVisible(true)
            rig.store.refresh()
            let rows = rig.store.storyTimelineItems(on: rig.clock.value)
            let notices = rows.filter { if case .decision = $0 { return true } else { return false } }
            expect(notices.isEmpty, "the day shows an answer row beside the meeting's own session", &problems)
            let listed = rows.filter {
                if case .moment(.entry(.session(let session))) = $0 { return session.name == "Design review" }
                return false
            }
            expect(listed.count == 1, "the day lists the meeting once, got \(listed.count) of \(rows.map(\.id))", &problems)
            return problems
        }
    }

    private static func awayMeetingUndo() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let rig = Rig() else { return ["no isolated defaults"] }
            defer { rig.close() }
            rig.askedAfterMeeting()
            guard let meeting = rig.store.awayAnswerContext.meeting else { return ["the meeting was not offered"] }
            rig.store.resolveAway(as: meeting)
            rig.clock.advance(300)
            rig.store.catchUpWithEngine()
            expect(rig.store.editUndoKind == .awayMeeting("Design review"),
                   "Undo names the meeting, got \(String(describing: rig.store.editUndoKind))", &problems)
            expect(rig.store.undoLastCorrection() && rig.saved.isEmpty, "Undo takes the meeting back", &problems)
            guard let receipt = rig.engine.awayDecisions.first(where: { !$0.isResolved }) else {
                return problems + ["the question did not come back"]
            }
            expect(rig.store.calendarMeeting(during: receipt.range) == meeting, "and is offered again", &problems)
            expect(rig.store.applyAwayDecision(.continueSession, meeting: meeting, reviewing: true, expectedID: receipt.id)
                   && rig.saved.count == 1 && rig.saved.first?.workSeconds == 2_400,
                   "answering on the day saves it once, got \(rig.saved.count)", &problems)
            expect(rig.engine.awayDecision(id: receipt.id)?.title == "Recorded as a meeting",
                   "the answer says what it did", &problems)
            return problems
        }
    }

    private static func awayMeetingRefused() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let rig = Rig() else { return ["no isolated defaults"] }
            defer { rig.close() }
            rig.askedAfterMeeting()
            guard let meeting = rig.store.awayAnswerContext.meeting, let id = rig.engine.pendingDecisionID else {
                return ["the meeting was not offered"]
            }
            let before = rig.engine.archive.records
            rig.refusesWrites = true
            expect(!rig.store.resolveAway(as: meeting, expectedID: id), "a refused write was reported as saved", &problems)
            expect(rig.engine.archive.records == before && rig.engine.pendingDecisionID == id,
                   "a refused answer left something behind", &problems)
            expect(rig.store.pendingAwaySaveError != nil, "no Retry was offered", &problems)
            rig.refusesWrites = false
            expect(rig.store.retryPendingAwayDecision(expectedID: id) && rig.saved.count == 1
                   && rig.saved.first?.workSeconds == 2_400,
                   "Retry saves the same meeting once, got \(rig.saved.count)", &problems)
            return problems
        }
    }

    private static func awayMeetingReplay() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let rig = Rig() else { return ["no isolated defaults"] }
            defer { rig.close() }
            rig.askedAfterMeeting()
            guard let meeting = rig.store.awayAnswerContext.meeting else { return ["the meeting was not offered"] }
            // The launch reads the state from before the answer, beside the saved record.
            let stale = rig.engine.snapshot()
            rig.store.resolveAway(as: meeting)
            let records = rig.engine.archive.records
            rig.clock.advance(60)
            rig.open()
            rig.engine.restore(from: stale)
            rig.store.refresh()
            expect(rig.saved.count == 1 && Set(rig.engine.archive.records.map(\.id)) == Set(records.map(\.id)),
                   "the replay kept \(rig.engine.archive.records.map(\.name)), expected \(records.map(\.name))", &problems)
            expect(rig.engine.pendingDecisionID == nil, "the answered question was asked again", &problems)
            return problems
        }
    }

    private static func startsMeeting() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let rig = Rig() else { return ["no isolated defaults"] }
            defer { rig.close() }
            rig.meet("Design review", -4, 26)
            rig.attach()
            guard let meeting = rig.store.startableMeeting else { return ["a meeting under way was not offered"] }
            expect(rig.store.calendarGlance?.underWayMinutes == 4, "it began 4 minutes ago", &problems)
            rig.store.startMeeting(meeting)
            expect(rig.store.activeIntent == "Design review" && rig.store.activeWorkType == .meetings && rig.engine.state == .running,
                   "started as \(rig.store.activeIntent), \(rig.store.activeWorkType)", &problems)
            expect(rig.engine.elapsed < 1, "a start never counts time before the tap", &problems)
            expect(rig.store.startableMeeting == nil, "the running meeting is offered again", &problems)

            rig.clock.advance(300)
            rig.engine.stop()
            rig.store.startQuick(QuickStart(id: "other", name: "Parser", workType: .deepWork))
            expect(rig.store.startableMeeting == meeting, "from other work the meeting is one tap away", &problems)
            rig.clock.advance(30 * 60)
            rig.store.updateTimeDrivenFigures()
            expect(rig.store.startableMeeting == nil, "a finished meeting is still offered", &problems)
            rig.store.startMeeting(meeting)
            expect(rig.store.activeIntent == "Parser", "a late tap on a finished meeting switched work", &problems)

            // A title that is only a category adds nothing to a named session in it.
            rig.engine.stop()
            rig.store.startQuick(QuickStart(id: "standup", name: "Standup", workType: .meetings))
            rig.meet("Meetings", -1, 20)
            rig.attach()
            expect(rig.store.startableMeeting == nil && rig.store.activeIntent == "Standup",
                   "a tap that could do nothing was offered", &problems)
            return problems
        }
    }

    private static func goalPlan() -> [String] {
        var problems: [String] = []
        let start = SelfTest.base
        func plan(_ meetings: [(Double, Double)], hours: Double = 4) -> CalendarStretch {
            CalendarStretch(range: DateInterval(start: start, duration: hours * 3_600),
                            meetings: meetings.map {
                                UpcomingMeeting(title: "M", start: start.addingTimeInterval($0.0 * 60),
                                                end: start.addingTimeInterval($0.1 * 60))
                            })
        }
        let words = GoalPlanText(toGo: 94 * 60, plan: plan([(60, 160)]))
        expect(words?.line == "1h 34m to go · 2h 20m free", "got \(words?.line ?? "nil")", &problems)
        expect(GoalPlanText(toGo: 94 * 60, plan: plan([])) == nil, "no meetings, nothing to plan round", &problems)
        expect(GoalPlanText(toGo: 0, plan: plan([(60, 160)])) == nil, "a met goal has nothing to go", &problems)
        expect(GoalPlanText(toGo: 3_600, plan: plan([(0, 60)], hours: 1))?.line == "1h to go · No free time",
               "a full afternoon says so, got \(GoalPlanText(toGo: 3_600, plan: plan([(0, 60)], hours: 1))?.line ?? "nil")", &problems)
        return problems
    }
}
