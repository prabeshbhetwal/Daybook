import Foundation

enum AwardPrivacyAndClosureChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Award stories follow a rename and only name a record that still has its original span", sessionEdits),
        ("An award keeps its date while removal erases its session from every copy after a relaunch", eraseAfterRelaunch),
        ("Only a day observed open and then closed can bring a goal medal celebration", closingDay),
        ("An earned medal keeps the story of its session across time zones", timeZoneChange),
    ]

    private static func sessionEdits() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let fixture = Fixture()
            defer { fixture.close() }
            let record = fixture.addLongSession()
            let store = fixture.store()
            store.observeEarnedAwards(force: true, backfill: true)
            func story() -> AwardEarning.Session? { tier(store)?.earning?.session }
            expect(story()?.recordID == record.id && story()?.name == record.name,
                   "the medal should reference and display the original record, got \(String(describing: story()))", &problems)
            let row = ActivitySnapshotChecks.daySession([record])
            expect(store.renameSession(row, to: "Revised chapter") && story()?.name == "Revised chapter",
                   "a rename should use the latest name, got \(String(describing: story()?.name))", &problems)
            for url in fixture.awardFiles {
                let disk = fixture.text(at: url)
                expect(disk.contains(record.id.uuidString) && !disk.contains(record.name) && !disk.contains("Revised chapter"),
                       "\(url.lastPathComponent) should only contain the reference", &problems)
            }
            expect(store.undoLastCorrection() && story()?.name == record.name,
                   "undoing a rename should restore the original label", &problems)
            expect(store.removeSession(row) && story() == nil && tier(store)?.isEarned == true,
                   "a removal with Undo still available should hide the story and retain the medal", &problems)
            expect(store.undoLastCorrection() && story()?.recordID == record.id,
                   "undoing a removal should restore the story", &problems)

            let cut = record.start.addingTimeInterval(4 * 3_600)
            let tail = SplitTail(name: record.name, workType: record.workType, source: .correction, nameByApp: false)
            let tailID = UUID()
            expect(store.splitSession(recordID: record.id, at: cut, tail: tail, tailID: tailID) && story() == nil,
                   "a shortened head should not stand in for the original session", &problems)
            expect(store.mergeBack(tailID: tailID) && story()?.recordID == record.id,
                   "joining the original span should restore its story", &problems)
            expect(store.undoLastCorrection() && story() == nil,
                   "undoing the join should hide the original story again", &problems)
            expect(store.undoLastCorrection() && story()?.recordID == record.id,
                   "undoing the split should restore the story", &problems)

            let tailFixture = Fixture()
            defer { tailFixture.close() }
            let whole = tailFixture.addLongSession()
            let splitStore = tailFixture.store()
            let earningTail = UUID()
            expect(splitStore.splitSession(recordID: whole.id, at: whole.start.addingTimeInterval(4 * 3_600),
                                           tail: tail, tailID: earningTail), "could not split the tail fixture", &problems)
            splitStore.observeEarnedAwards(force: true, backfill: true)
            expect(tier(splitStore)?.earning?.session?.recordID == earningTail,
                   "the later half should supply the 10th hour", &problems)
            expect(splitStore.mergeBack(tailID: earningTail) && tier(splitStore)?.earning?.session == nil,
                   "a tail that was joined away should lose its visible story", &problems)
            expect(splitStore.undoLastCorrection() && tier(splitStore)?.earning?.session?.recordID == earningTail,
                   "undoing the join should restore the exact tail's story", &problems)
            return problems
        }
    }

    private static func timeZoneChange() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let fixture = Fixture()
            defer { fixture.close() }
            var viewingCalendar = Calendar(identifier: .gregorian)
            viewingCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
            var earningCalendar = viewingCalendar
            earningCalendar.timeZone = TimeZone(secondsFromGMT: 11 * 3_600)!
            let today = viewingCalendar.startOfDay(for: fixture.clock.value)
            guard let yesterday = viewingCalendar.date(byAdding: .day, value: -1, to: today),
                  let start = viewingCalendar.date(byAdding: .hour, value: 3, to: yesterday) else {
                return ["could not set up the overseas session"]
            }
            let record = SessionRecord(name: "Overseas chapter", workType: .deepWork, start: start,
                                       end: start.addingTimeInterval(11 * 3_600), workSeconds: 11 * 3_600)
            let archive = fixture.archive(calendar: viewingCalendar)
            archive.append(record)
            let earning = AwardEarning(day: earningCalendar.startOfDay(for: start),
                session: .init(recordID: record.id, start: start, end: record.end, seconds: 10 * 3_600),
                timeZoneID: earningCalendar.timeZone.identifier)
            let award = Award(id: Awards.tierID(10), title: "10 hours", detail: "", method: "", symbolName: "",
                              paletteRank: 0, isEarned: true, earning: earning)
            let resolved = fixture.store(calendar: viewingCalendar).resolveAwardStory(award).earning
            expect(archive.records(on: earning.day).isEmpty,
                   "the earned day should be outside the session's day in the viewing zone", &problems)
            expect(resolved?.day == earning.day && resolved?.session?.name == record.name,
                   "the original day and name should survive the change of zone, got \(String(describing: resolved))", &problems)
            return problems
        }
    }

    private static func eraseAfterRelaunch() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let fixture = Fixture()
            defer { fixture.close() }
            let record = fixture.addLongSession()
            let store = fixture.store()
            store.observeEarnedAwards(force: true, backfill: true)
            let earned = tier(store)?.earning?.day
            let settled = SettledCopies.folder(in: fixture.directory)
            let inspectable = settled.appendingPathComponent("earned-awards-corrupt-readable.json")
            let opaque = fixture.directory.appendingPathComponent("earned-awards-corrupt-opaque.json")
            do {
                try FileManager.default.createDirectory(at: settled, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: fixture.awardFiles[0], to: inspectable)
                try Data("truncated: \(record.name)".utf8).write(to: opaque)
                try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: settled.path)
            } catch { return ["could not prepare the isolated copies: \(error)"] }
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: settled.path) }
            guard store.removeSession(ActivitySnapshotChecks.daySession([record])) else { return ["could not remove the fixture session"] }
            fixture.clock.advance(SessionStoreCorrectionState.removalUndoPeriod + 1)
            store.refresh()
            expect(store.engine.decisionHistory.document.erasing == [record.id],
                   "a refused award write should keep the erasure journal", &problems)
            expect(fixture.text(at: inspectable).contains(record.id.uuidString), "the read-only copy should still owe a write", &problems)
            expect(!FileManager.default.fileExists(atPath: opaque.path), "an opaque copy cannot retain the removed name", &problems)
            for file in fixture.awardFiles {
                expect(!fixture.text(at: file).contains(record.id.uuidString), "\(file.lastPathComponent) should already be clear", &problems)
            }
            let reopened = fixture.store()
            expect(reopened.engine.decisionHistory.document.erasing == [record.id],
                   "the award erasure should survive relaunch", &problems)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: settled.path)
            fixture.clock.advance(3_601)
            reopened.refresh()
            expect(reopened.engine.decisionHistory.document.erasing == nil
                   && !fixture.text(at: inspectable).contains(record.id.uuidString),
                   "the last file should clear before the journal lets go", &problems)
            expect(earned != nil && tier(reopened)?.earning?.day == earned && tier(reopened)?.earning?.session == nil,
                   "the medal should retain its date and drop the story", &problems)
            return problems
        }
    }

    private static func closingDay() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for mode in ["live", "long sleep", "relaunch", "rewrite"] {
                let fixture = Fixture()
                defer { fixture.close() }
                let calendar = Calendar.current
                let today = calendar.startOfDay(for: fixture.clock.value)
                let anchor = fixture.clock.value
                let first = DailyGoalItem(target: .app("test.example.one"), kind: .limit, seconds: 3_600)
                let second = DailyGoalItem(target: .app("test.example.two"), kind: .limit, seconds: 3_600)
                fixture.preferences.dailyGoal = 600
                fixture.preferences.dailyGoalItems = [first, second]
                fixture.preferences.goalResultsBeforeCorrection = [:]
                var closed: [String: [DailyGoalResult]] = [:]
                let archive = fixture.archive()
                let usage = AppUsageArchive(directory: fixture.directory, now: { fixture.clock.value })
                for offset in (0...6).reversed() {
                    guard let start = calendar.date(byAdding: .day, value: -offset, to: anchor) else { continue }
                    let end = start.addingTimeInterval(1_800)
                    archive.append(SessionRecord(name: "Chapter", workType: .deepWork, start: start, end: end, workSeconds: 1_800))
                    usage.record(AppUsageSession(bundleID: "test.example.one", appName: "Editor", start: start, end: end))
                    if offset > 0 {
                        closed[DailyGoalList.dayKey(start, calendar: calendar)] = (offset > 4 ? [first] : [first, second]).map(met)
                    }
                }
                fixture.preferences.goalResultsByDay = closed
                let running = fixture.store(usage: usage)
                running.observeEarnedAwards(force: true, backfill: true)
                if mode == "rewrite" {
                    // A verdict arrived through a rewrite of stored history,
                    // outside the recorder's close of a day it observed open.
                    let key = DailyGoalList.dayKey(today, calendar: calendar)
                    fixture.preferences.goalResultsByDay[key] = [met(first), met(second)]
                }
                let daysAway = mode == "long sleep" ? 3 : 1
                guard let next = calendar.date(byAdding: .day, value: daysAway, to: today) else { return ["missing next day"] }
                fixture.clock.value = next.addingTimeInterval(600)
                let current = mode == "relaunch" ? fixture.store(usage: usage) : running
                current.recordGoalResultsIfNewDay()
                if mode == "relaunch" { current.observeEarnedAwards(force: true, backfill: true) }
                else { current.observeEarnedAwards(force: true) }

                let wanted: Set<String> = ["goal-\(second.id.uuidString)", "perfect-week"]
                let earned = Set(current.awards.filter { $0.isEarned && $0.earning?.day == today }.map(\.id))
                expect(wanted.isSubset(of: earned), "\(mode) should have earned both dated goal medals, got \(earned)", &problems)
                var announced: Set<String> = []
                while let pending = current.nextAwardCelebration(), current.settleAwardCelebration(pending) {
                    announced.insert(pending.id)
                }
                expect(announced == (mode == "live" || mode == "long sleep" ? wanted : []),
                       "\(mode) offered \(announced) for celebration", &problems)
            }
            return problems
        }
    }

    private static func met(_ goal: DailyGoalItem) -> DailyGoalResult {
        DailyGoalResult(goalID: goal.id, target: goal.target, kind: goal.kind, amount: goal.seconds, counted: 1_800, met: true)
    }

    private static func tier(_ source: SessionStore) -> Award? {
        source.awards.first { $0.id == Awards.tierID(10) }
    }

    private final class Fixture {
        let clock = TestClock(SelfTest.base)
        let directory = SelfTest.scratchDirectory()
        private let suite = "fc-selftest-award-privacy-\(UUID().uuidString)"
        lazy var preferences: PersistenceStore = {
            guard let defaults = MemoryDefaults.suite(named: suite) else { preconditionFailure("Isolated defaults unavailable") }
            return PersistenceStore(defaults: defaults)
        }()

        var awardFiles: [URL] {
            [AwardArchive.fileName, AwardArchive.recoveryName].map { directory.appendingPathComponent($0) }
        }

        func archive(calendar: Calendar? = nil) -> SessionArchive {
            SessionArchive(directory: directory, calendar: calendar, now: { self.clock.value })
        }

        func addLongSession() -> SessionRecord {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: clock.value)
            let day = calendar.date(byAdding: .day, value: -1, to: today) ?? today
            let start = day.addingTimeInterval(7 * 3_600)
            let record = SessionRecord(name: "Private chapter", workType: .deepWork, start: start,
                                       end: start.addingTimeInterval(11 * 3_600), workSeconds: 11 * 3_600)
            archive().append(record)
            return record
        }

        func store(usage: AppUsageArchive? = nil, calendar: Calendar? = nil) -> SessionStore {
            let engine = SessionEngine(store: preferences, archive: archive(calendar: calendar),
                                       schedulesDwell: false, now: { self.clock.value })
            let result = SessionStore(engine: engine, schedulesTicker: false, now: { self.clock.value })
            if let usage {
                let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                              idle: .disabled, now: { self.clock.value })
                result.attach(tracker: tracker, usage: usage)
            }
            return result
        }

        func text(at url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

        func close() { MemoryDefaults.remove(named: suite) }
    }
}
