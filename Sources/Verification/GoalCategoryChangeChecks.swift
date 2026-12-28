import Foundation

/// A session filed under another category after its day has closed: the day's focus goals follow it, through
/// every way of filing one, and back again on Undo.
enum GoalCategoryChangeChecks: CheckSuite {
    private typealias Goals = Pro147GoalsChecks
    private typealias Rig = CategoryAssistantRig

    static let tests: [(String, () -> [String])] = [
        ("Sessions filed under a goal's category the evening after meet that day's goal, and Undo takes it back",
         filingLaterMeetsTheGoal),
        ("A goal recorded short counts what its day holds now, and one whose evidence has gone loses nothing",
         recordedFigureDisagrees),
        ("Work filed across midnight and over two days moves each closed day's goal, and not today's",
         everyClosedDayMoves),
        ("A session longer than a fortnight moves the goal of every closed day it is on", longSessionReachesEveryDay),
        ("Splitting a closed day's session, joining it and undoing either moves its goal", splitMovesTheGoal),
        ("Removing or renaming a closed day's session leaves its goals as they were", otherChangesLeaveTheDay),
        ("A goal for a category retired since keeps what other sessions gave it when one is filed elsewhere",
         retiredCategoryKeepsItsCredit),
        ("A closed day's activity goal follows a split by its kept summary, saved or still owed",
         splitReadsItsSummary),
        ("A goal moves only by the session filed while a damaged copy of app use is unresolved", damagedUseMovesTheDifference),
        ("Filing a running session's thread that could not be saved leaves a closed day's goal as it was",
         refusedLiveFilingLeavesTheDay),
        ("A category on-device AI files, its label merged, and a change saved late each move a closed day's goal", aiFilingMovesTheGoal),
    ]

    private static let code = "com.microsoft.VSCode"
    private static let deepWork = DailyGoalTarget.category(WorkType.deepWork.rawValue)

    /// A store with a two-hour Deep work goal and a video limit, and each session of `sessions` recorded with its
    /// app use, once `lastDay` has closed.
    @MainActor private static func closed(_ sessions: [SessionRecord], lastDay: Int = 0,
                                          _ problems: inout [String]) -> Goals.Harness? {
        guard let harness = Goals.makeHarness() else { problems.append("could not create isolated defaults"); return nil }
        harness.persistence.dailyGoalItems = [
            DailyGoalItem(target: deepWork, kind: .target, seconds: 7_200),
            DailyGoalItem(target: .app("com.example.video"), kind: .limit, seconds: 600)]
        harness.store.recordGoalResultsIfNewDay()
        for offset in 0 ... lastDay {
            // The day is over before its sessions are written: neither archive is given time that has not come.
            harness.clock.value = Goals.day(offset + 1).addingTimeInterval(3_600)
            let ended = sessions.filter { $0.start >= Goals.day(offset) && $0.start < Goals.day(offset + 1) }
            if let refused = harness.archive.edit(adding: ended) {
                problems.append("the fixture was refused: \(refused)"); harness.cleanUp(); return nil
            }
            for session in ended {
                harness.usage.record(AppUsageSession(bundleID: code, appName: "Code", start: session.start,
                                                     end: session.end, endReason: .appSwitch))
            }
            harness.store.recordGoalResultsIfNewDay()
        }
        harness.clock.value = Goals.day(lastDay + 1).addingTimeInterval(21 * 3_600)
        return harness
    }

    private static func at(_ hour: Double, day: Int = 0) -> Date { Goals.day(day).addingTimeInterval(hour * 3_600) }

    /// The goal for `target` on the day `offset` days on, as minutes and whether it was met.
    private static func goal(_ persistence: PersistenceStore, _ target: DailyGoalTarget = deepWork, day offset: Int = 0) -> String {
        guard let result = persistence.goalResultsByDay[Goals.key(offset)]?.first(where: { $0.target == target })
        else { return "none" }
        return "\(Int((result.counted / 60).rounded()))m \(result.met ? "met" : "missed")"
    }

    private static func filingLaterMeetsTheGoal() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let first = Goals.focus(at(10), minutes: 100, type: .admin), second = Goals.focus(at(14), minutes: 60, type: .admin)
            guard let harness = closed([first, second], &problems) else { return problems }
            defer { harness.cleanUp() }
            let store = harness.store
            func reads(_ expected: String, _ when: String) {
                let now = goal(harness.persistence)
                expect(now == expected, "\(when) the goal reads \(now), not \(expected)", &problems)
            }
            reads("0m missed", "closed,")
            let limit = harness.persistence.goalResultsByDay[Goals.key(0)]?.last

            expect(store.setWorkType(.deepWork, threadID: first.threadID), "filing the first was refused", &problems)
            reads("100m missed", "with one filed")
            expect(store.setWorkType(.deepWork, threadID: second.threadID), "filing the second was refused", &problems)
            reads("160m met", "with both filed")
            let day = harness.persistence.goalResultsByDay[Goals.key(0)] ?? []
            expect(day.last == limit && GoalDayResults.isPerfect(day), "the limit changed, or the day is not perfect: \(day)", &problems)

            expect(store.undoLastCorrection(), "Undo was refused: \(store.correctionError ?? "no reason")", &problems)
            reads("100m missed", "after Undo")
            expect(store.setWorkType(.breakTime, threadID: first.threadID), "filing as a break was refused", &problems)
            reads("0m missed", "with the first a break")
            return problems
        }
    }

    /// Records the Deep work goal of the first day as `minutes`, whatever its sessions hold.
    private static func rewrite(_ persistence: PersistenceStore, day offset: Int = 0, minutes: Double) {
        var days = persistence.goalResultsByDay
        days[Goals.key(offset)] = days[Goals.key(offset)]?.map { result in
            guard result.target == deepWork else { return result }
            return DailyGoalResult(goalID: result.goalID, target: result.target, kind: result.kind,
                                   amount: result.amount, counted: minutes * 60, met: minutes >= 120)
        }
        persistence.goalResultsByDay = days
    }

    private static func recordedFigureDisagrees() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let filed = Goals.focus(at(10), minutes: 100), other = Goals.focus(at(14), minutes: 60, type: .admin)
            guard let harness = closed([filed, other], &problems) else { return problems }
            defer { harness.cleanUp() }
            // As an earlier version left a day whose first session was filed after it closed.
            rewrite(harness.persistence, minutes: 0)
            _ = harness.store.setWorkType(.deepWork, threadID: other.threadID)
            var now = goal(harness.persistence)
            expect(now == "160m met", "a goal recorded as 0m reads \(now) with 160m filed", &problems)
            _ = harness.store.undoLastCorrection()

            // Judged on 125 minutes, 25 of which the day no longer shows.
            rewrite(harness.persistence, minutes: 125)
            _ = harness.store.setWorkType(.deepWork, threadID: other.threadID)
            now = goal(harness.persistence)
            expect(now == "185m met", "an hour more on a 125m goal reads \(now)", &problems)
            _ = harness.store.undoLastCorrection()
            now = goal(harness.persistence)
            expect(now == "125m met", "after Undo a goal met at 125m reads \(now)", &problems)
            return problems
        }
    }

    private static func everyClosedDayMoves() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let thread = UUID()
            func part(_ start: Date, _ minutes: Double) -> SessionRecord {
                var record = Goals.focus(start, minutes: minutes, type: .admin)
                record.threadID = thread
                return record
            }
            // 90m on the first day; two hours from 23:00, an hour each side of midnight; 70m on the second.
            let midnight = Goals.day(1)
            guard let harness = closed([part(at(10), 90), part(midnight.addingTimeInterval(-3_600), 120), part(at(10, day: 1), 70)],
                                       lastDay: 1, &problems) else { return problems }
            defer { harness.cleanUp() }
            let before = [0, 1].map { goal(harness.persistence, day: $0) }
            expect(before == ["0m missed", "0m missed"], "the two days closed as \(before)", &problems)
            // The same work goes on today, whose goals are live, even with a result left there by a clock set back.
            let today = part(at(10, day: 2), 30)
            _ = harness.archive.edit(adding: [today])
            harness.usage.record(Goals.use(code, "Code", today.start, minutes: 30))
            let left = harness.persistence.goalResultsByDay[Goals.key(1)]
            harness.persistence.goalResultsByDay[Goals.key(2)] = left
            expect(harness.store.setWorkType(.deepWork, threadID: thread), "filing was refused", &problems)
            let after = [0, 1].map { goal(harness.persistence, day: $0) }
            expect(after == ["150m met", "130m met"], "filed, the two days read \(after)", &problems)
            expect(harness.persistence.goalResultsByDay[Goals.key(2)] == left, "today was judged", &problems)
            _ = harness.store.undoLastCorrection()
            let undone = [0, 1].map { goal(harness.persistence, day: $0) }
            expect(undone == before, "after Undo the two days read \(undone)", &problems)
            return problems
        }
    }

    private static func longSessionReachesEveryDay() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let harness = Goals.makeHarness(recordingSince: 20) else { return ["could not create isolated defaults"] }
            defer { harness.cleanUp() }
            // From noon seventeen days ago to noon yesterday, with app use on the last morning.
            let long = SessionRecord(name: "", workType: .admin, start: at(12, day: -17), end: at(12, day: -1),
                                     workSeconds: at(12, day: -1).timeIntervalSince(at(12, day: -17)), pausedSpans: [])
            if let refused = harness.archive.edit(adding: [long]) { return ["the fixture was refused: \(refused)"] }
            harness.usage.record(Goals.use(code, "Code", at(8, day: -1), minutes: 130))
            let missed = DailyGoalResult(goalID: UUID(), target: deepWork, kind: .target, amount: 7_200, counted: 0, met: false)
            harness.persistence.goalResultsByDay = Dictionary(uniqueKeysWithValues: (-17 ... -1).map { (Goals.key($0), [missed]) })
            expect(harness.store.setWorkType(.deepWork, threadID: long.threadID), "filing was refused", &problems)
            let last = goal(harness.persistence, day: -1)
            expect(last == "130m met", "the last of seventeen closed days reads \(last)", &problems)
            return problems
        }
    }

    private static func splitMovesTheGoal() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let whole = Goals.focus(at(10), minutes: 130)
            guard let harness = closed([whole], &problems) else { return problems }
            defer { harness.cleanUp() }
            let store = harness.store, tail = UUID()
            var read = [goal(harness.persistence)]
            expect(store.splitSession(recordID: whole.id, at: at(11),
                                      tail: SplitTail(name: "Mail", workType: .admin, source: .user, nameByApp: false), tailID: tail),
                   "the split was refused: \(store.correctionError ?? "no reason")", &problems)
            read.append(goal(harness.persistence))
            expect(store.mergeBack(tailID: tail), "the join was refused: \(store.correctionError ?? "no reason")", &problems)
            read.append(goal(harness.persistence))
            expect(store.undoLastCorrection(), "undoing the join was refused: \(store.correctionError ?? "no reason")", &problems)
            read.append(goal(harness.persistence))
            expect(store.undoLastCorrection(), "undoing the split was refused: \(store.correctionError ?? "no reason")", &problems)
            read.append(goal(harness.persistence))
            expect(read == ["130m met", "60m missed", "130m met", "60m missed", "130m met"],
                   "whole, split, joined, and each undone, the goal read \(read)", &problems)
            return problems
        }
    }

    /// Records one goal, for `target`, on the day `offset` days on.
    private static func record(_ target: DailyGoalTarget, minutes: Double, of amount: Double,
                               day offset: Int = 0, in persistence: PersistenceStore) {
        persistence.goalResultsByDay = [Goals.key(offset): [
            DailyGoalResult(goalID: UUID(), target: target, kind: .target, amount: amount * 60,
                            counted: minutes * 60, met: minutes >= amount)]]
    }

    private static func retiredCategoryKeepsItsCredit() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let coding = WorkType(rawValue: "cat-coding")
            // Two hours of VS Code in a Deep work session, and ten minutes filed under Coding itself.
            let small = Goals.focus(at(14), minutes: 10, type: coding)
            guard let harness = closed([Goals.focus(at(10), minutes: 120), small], &problems) else { return problems }
            defer { harness.cleanUp() }
            harness.settings.workTypeDefinitions = [
                WorkTypeDefinition(id: coding.rawValue, name: "Coding", symbolName: "curlybraces", hue: .green)]
            let target = DailyGoalTarget.category(coding.rawValue)
            record(target, minutes: 130, of: 100, in: harness.persistence)
            harness.settings.setCategoryRetired(id: coding.rawValue, true)
            expect(!WorkType.startable.contains(coding), "Coding was not retired", &problems)
            expect(harness.store.setWorkType(.breakTime, threadID: small.threadID), "filing was refused", &problems)
            let now = goal(harness.persistence, target)
            expect(now == "120m met", "with ten of its 130 minutes filed as a break the goal reads \(now)", &problems)

            // A Coding activity goal, met by the category alone: the app used was not a coding app.
            guard let other = Goals.makeHarness() else { return problems + ["could not create isolated defaults"] }
            defer { other.cleanUp() }
            other.settings.workTypeDefinitions = harness.settings.workTypeDefinitions
            let filed = Goals.focus(at(10), minutes: 60, type: coding)
            other.clock.value = Goals.day(1).addingTimeInterval(3_600)
            if let refusal = other.archive.edit(adding: [filed]) { return ["the fixture was refused: \(refusal)"] }
            other.usage.record(Goals.use("com.example.unknown", "Unknown", filed.start, minutes: 60))
            let activity = DailyGoalTarget.activity(AppPurpose.coding.rawValue)
            record(activity, minutes: 60, of: 50, in: other.persistence)
            expect(other.store.setWorkType(.admin, threadID: filed.threadID), "filing was refused", &problems)
            let left = goal(other.persistence, activity)
            expect(left == "0m missed", "with its only Coding session filed under Admin the activity reads \(left)", &problems)
            return problems
        }
    }

    private static func splitReadsItsSummary() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let target = DailyGoalTarget.activity(AppPurpose.writingAI.rawValue)
            // The part cut off counts toward the activity while it is focus, whatever it is filed as.
            for (type, saved) in [(WorkType.admin, "60m met"), (.unsorted, "30m missed")] {
                for (refused, setAside) in [(false, nil), (true, nil), (true, "sessions-corrupt-1788016625.json")] as [(Bool, String?)] {
                    let disk = Goals.Disk()
                    guard let harness = Goals.makeHarness(disk: disk, setAside: setAside) else { return ["could not create isolated defaults"] }
                    defer { harness.cleanUp() }
                    let store = harness.store, whole = Goals.focus(at(10), minutes: 120)
                    let what = "\(type.rawValue), \(refused ? "summary refused" : "summary saved")\(setAside == nil ? "" : ", history set aside"):"
                    expect(harness.archive.hasSetAsideCopies == (setAside != nil), "\(what) the set-aside copy was misread", &problems)
                    harness.clock.value = Goals.day(1).addingTimeInterval(3_600)
                    if let refusal = harness.archive.edit(adding: [whole]) { return ["the fixture was refused: \(refusal)"] }
                    // The app used says nothing of writing: only the summary kept when the beats expired does.
                    harness.usage.record(Goals.use("com.example.unknown", "Unknown", whole.start, minutes: 120))
                    store.refresh()
                    store.metadataArchive.saveActivityShape(
                        ActivitySnapshotChecks.shape(.activity(.writingAI), credited: [AppPurpose.writingAI.rawValue: 3_600],
                                                     over: DateInterval(start: whole.start, end: whole.end)), for: whole.id)
                    record(target, minutes: 60, of: 50, in: harness.persistence)

                    disk.refusesMetadata = refused
                    expect(store.splitSession(recordID: whole.id, at: at(11),
                                              tail: SplitTail(name: "Mail", workType: type, source: .user, nameByApp: false)),
                           "\(what) the split was refused: \(store.correctionError ?? "no reason")", &problems)
                    var now = goal(harness.persistence, target)
                    expect(now == saved, "\(what) after the split the goal reads \(now), not \(saved)", &problems)
                    disk.refusesMetadata = false
                    store.refresh()
                    now = goal(harness.persistence, target)
                    expect(now == saved, "\(what) once its summary is saved the goal reads \(now), not \(saved)", &problems)
                    // Undo waits for the owed summary, which waits for the history to read whole.
                    guard setAside == nil else { continue }
                    expect(store.undoLastCorrection(), "\(what) Undo was refused: \(store.correctionError ?? "no reason")", &problems)
                    now = goal(harness.persistence, target)
                    expect(now == "60m met", "\(what) after Undo the goal reads \(now)", &problems)
                }
            }
            return problems
        }
    }

    private static func damagedUseMovesTheDifference() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            guard let harness = Goals.makeHarness(setAside: "app-usage-corrupt-1788016625.json") else {
                return ["could not create isolated defaults"]
            }
            defer { harness.cleanUp() }
            expect(harness.usage.hasSetAsideCopies, "the damaged copy was not found", &problems)
            let filed = Goals.focus(at(10), minutes: 130), other = Goals.focus(at(14), minutes: 10, type: .admin)
            harness.clock.value = Goals.day(1).addingTimeInterval(3_600)
            if let refusal = harness.archive.edit(adding: [filed, other]) { return ["the fixture was refused: \(refusal)"] }
            for session in [filed, other] {
                harness.usage.record(Goals.use(code, "Code", session.start, minutes: session.workSeconds / 60))
            }
            // Judged on 90 minutes, before the rest was logged.
            record(deepWork, minutes: 90, of: 120, in: harness.persistence)
            expect(harness.store.setWorkType(.deepWork, threadID: other.threadID), "filing was refused", &problems)
            var now = goal(harness.persistence)
            expect(now == "100m missed", "ten minutes more on a 90m goal reads \(now)", &problems)

            // More is filed away than the goal ever counted: it stops at nothing, and Undo restores what it held.
            expect(harness.store.setWorkType(.admin, threadID: filed.threadID), "filing it away was refused", &problems)
            now = goal(harness.persistence)
            expect(now == "0m missed", "with 130 minutes filed away a 100m goal reads \(now)", &problems)
            expect(harness.store.undoLastCorrection(), "Undo was refused: \(harness.store.correctionError ?? "no reason")", &problems)
            now = goal(harness.persistence)
            expect(now == "100m missed", "after Undo a 100m goal reads \(now)", &problems)
            expect(harness.persistence.goalResultsByDay[Goals.key(0)]?.first?.owed == nil, "Undo left something owed", &problems)
            return problems
        }
    }

    private static func refusedLiveFilingLeavesTheDay() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let disk = Goals.Disk()
            guard let harness = Goals.makeHarness(disk: disk) else { return ["could not create isolated defaults"] }
            defer { harness.cleanUp() }
            let store = harness.store, thread = UUID()
            // Half an hour, then the same work again from ten, still running the next day. The day has a result
            // all the same, as a clock set back leaves one.
            harness.clock.value = at(10, day: 1)
            var earlier = Goals.focus(at(8, day: 1), minutes: 30)
            earlier.threadID = thread
            if let refusal = harness.archive.edit(adding: [earlier]) { return ["the fixture was refused: \(refusal)"] }
            harness.usage.record(Goals.use(code, "Code", at(8, day: 1), minutes: 30))
            expect(store.engine.start(workType: .deepWork, intent: "", threadID: thread), "the session did not start", &problems)
            harness.clock.value = at(1, day: 2)
            harness.usage.record(Goals.use(code, "Code", at(10, day: 1), minutes: 150))
            record(deepWork, minutes: 180, of: 120, day: 1, in: harness.persistence)

            disk.refusesSessions = true
            expect(!store.setWorkType(.admin, threadID: thread), "filing was not refused", &problems)
            var now = goal(harness.persistence, day: 1)
            expect(now == "180m met", "after a refused filing the goal reads \(now)", &problems)
            disk.refusesSessions = false
            expect(store.setWorkType(.admin, threadID: thread), "filing was refused: \(store.correctionError ?? "no reason")", &problems)
            now = goal(harness.persistence, day: 1)
            expect(now == "0m missed", "filed under Admin the goal reads \(now)", &problems)
            expect(store.undoLastCorrection(), "Undo was refused: \(store.correctionError ?? "no reason")", &problems)
            now = goal(harness.persistence, day: 1)
            expect(now == "180m met", "after Undo the goal reads \(now)", &problems)
            return problems
        }
    }

    private static func otherChangesLeaveTheDay() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let session = Goals.focus(at(10), minutes: 130)
            guard let harness = closed([session], &problems) else { return problems }
            defer { harness.cleanUp() }
            let before = harness.persistence.goalResultsByDay
            expect(harness.store.applyCorrection(threadID: session.threadID, correction: .rename("Report")),
                   "the rename was refused", &problems)
            expect(harness.persistence.goalResultsByDay == before, "a rename changed a closed day", &problems)
            expect(harness.store.retryRemoveThread(session.threadID) && harness.archive.records.isEmpty,
                   "the session was not removed", &problems)
            expect(harness.persistence.goalResultsByDay == before, "removing a session changed a closed day", &problems)
            expect(harness.store.undoLastCorrection(), "undoing the removal was refused", &problems)
            expect(harness.persistence.goalResultsByDay == before, "undoing a removal changed a closed day", &problems)
            return problems
        }
    }

    private static func aiFilingMovesTheGoal() -> [String] {
        let use = AppUsageSession(bundleID: code, appName: "Code", start: SelfTest.base,
                                  end: SelfTest.base.addingTimeInterval(1_800), endReason: .appSwitch)
        let journal = SplitRestructureChecks.Journal()
        return Rig.withRig(usage: [use], journal: { journal.save() },
                           reply: { _, _ in Rig.answer("new", "Films") }) { rig, problems in
            let store = rig.f.store, persistence = rig.f.persistence
            let key = DailyGoalList.dayKey(rig.record.start, calendar: Calendar.current)
            // The day as it closed: half an hour of Deep work against a goal of twenty minutes.
            persistence.goalResultsByDay = [key: [DailyGoalResult(goalID: UUID(), target: deepWork, kind: .target,
                                                                  amount: 1_200, counted: 1_800, met: true)]]
            func reads(_ counted: TimeInterval, _ met: Bool, _ when: String) {
                let result = persistence.goalResultsByDay[key]?.first
                expect(abs((result?.counted ?? -1) - counted) < 1 && result?.met == met,
                       "\(when) the goal reads \(String(describing: result))", &problems)
            }
            store.installCategoryAssistant(rig.assistant)
            rig.mode.assigns = true
            // The next day: a verdict is kept only for a day that is over.
            rig.f.clock.advance(86_400)
            rig.ask()
            guard let label = rig.assistant.labels.book.labels.first, rig.stored()?.workType.rawValue == label.id else {
                problems.append("AI filed nothing: \(String(describing: rig.stored()))"); return
            }
            reads(0, false, "filed by AI,")
            expect(store.mergeAILabel(label.id, into: .deepWork), "Merge Into was refused", &problems)
            reads(1_800, true, "merged into Deep work,")
            expect(store.undoLastCorrection(), "Undo was refused: \(store.correctionError ?? "no reason")", &problems)
            reads(0, false, "after Undo")

            // A change whose records land with only its journal save refused counts at once, and Retry adds nothing.
            journal.failSecondSave()
            _ = store.setWorkType(.deepWork, threadID: rig.record.threadID)
            expect(store.correctionRetry != nil, "the journal save was not refused", &problems)
            reads(1_800, true, "landed with its journal save refused,")
            expect(store.retryLastCorrection(), "Retry was refused: \(store.correctionError ?? "no reason")", &problems)
            reads(1_800, true, "after Retry")
        }
    }
}
