import Foundation

enum AwardEarningChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("The first qualifying days earn all six focus tiers and fill the right part of the path", tierDates),
        ("Historical awards backfill silently with a dated session and survive a raised goal", historyBackfill),
        ("A damaged awards file is set aside and the other copy keeps its earnings and celebration state", recoverAwards),
        ("Backups and portable data exports contain the earned awards", backupAndExport),
        ("An earning waits for a quiet HUD and a session-free, call-free pause", quietCelebrations),
        ("An hour milestone compares focus by the same local time last week", compareByTime),
        ("An opened medal and its celebration tell the same evidence-led story", earningLines),
        ("Only focus added this week brightens the latest part of the tier path", weekContribution),
        ("The collection starts with the newest medals and ranks unfinished medals by progress", collectionOrder),
    ]

    private static func tierDates() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let first = calendar.startOfDay(for: SelfTest.base)
        let days = (0..<100).compactMap { offset -> HistoryDay? in
            calendar.date(byAdding: .day, value: offset, to: first).map {
                HistoryDay(date: $0, tracked: 10 * 3_600, focused: 10 * 3_600, sessions: 1,
                           appBundleIDs: [], workTypes: [.deepWork])
            }
        }
        let facts = AwardFacts(activeDays: days.count, totalFocused: 1_000 * 3_600, days: days)
        let medals = Awards.all(from: facts, calendar: calendar)
        for hours in [10, 50, 100, 250, 500, 1_000] {
            let medal = medals.first { $0.id == Awards.tierID(hours) }
            let expected = calendar.date(byAdding: .day, value: hours / 10 - 1, to: first)
            expect(medal?.isEarned == true && medal?.earning?.day == expected,
                   "\(hours)h should be earned on \(String(describing: expected)), got \(String(describing: medal?.earning))", &problems)
        }
        let partial = Awards.all(from: AwardFacts(totalFocused: 82 * 3_600))
        expect(Awards.nearest(in: partial)?.id == Awards.tierID(100),
               "82h should lead with the 100h medal, got \(String(describing: Awards.nearest(in: partial)?.id))", &problems)
        let filled = Awards.tierProgress(total: 82 * 3_600, tier: 100, previous: 50)
        SelfTest.expectClose(filled, 0.64, "82h has built 64% of the 50h to 100h step", &problems)
        return problems
    }

    private static func historyBackfill() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let name = "fc-selftest-awards-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: name) else { return ["missing isolated preferences"] }
            defer { MemoryDefaults.remove(named: name) }
            let calendar = Calendar.current
            let clock = TestClock(SelfTest.base)
            let prefs = PersistenceStore(defaults: defaults)
            prefs.dailyGoal = 3_600
            let records = (1...9).reversed().compactMap { offset -> SessionRecord? in
                guard let date = calendar.date(byAdding: .day, value: -offset, to: clock.value) else { return nil }
                return SessionRecord(name: "Edit chapter \(offset)", workType: .deepWork,
                                     start: date, end: date.addingTimeInterval(2 * 3_600), workSeconds: 2 * 3_600)
            }
            let archive = SelfTest.makeArchive(clock, records: records)
            let usage = AppUsageArchive(directory: archive.dataDirectoryURL, now: { clock.value })
            for record in records {
                usage.record(AppUsageSession(bundleID: "com.example.editor", appName: "Editor",
                                             start: record.start, end: record.end))
            }
            func attached() -> SessionStore {
                let engine = SessionEngine(store: prefs, archive: archive, schedulesDwell: false, now: { clock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                              idle: .disabled, now: { clock.value })
                let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
                store.attach(tracker: tracker, usage: usage)
                store.observeEarnedAwards(force: true)
                return store
            }
            let store = attached()
            let firstRun = store.awards.first { $0.id == "goal-run" }
            let firstTier = store.awards.first { $0.id == Awards.tierID(10) }
            let seventh = calendar.date(byAdding: .day, value: -3, to: clock.value).map { calendar.startOfDay(for: $0) }
            let fifth = calendar.date(byAdding: .day, value: -5, to: clock.value).map { calendar.startOfDay(for: $0) }
            expect(firstRun?.earning?.day == seventh, "date should be the seventh qualifying day, got \(String(describing: firstRun))", &problems)
            expect(firstTier?.earning?.day == fifth && firstTier?.earning?.session?.name == "Edit chapter 5",
                   "10h should come from the fifth saved session, got \(String(describing: firstTier?.earning))", &problems)
            expect(store.nextAwardCelebration() == nil, "migration has no pending celebration", &problems)
            prefs.dailyGoal = 3 * 3_600
            let reopened = attached()
            expect(reopened.awards.first { $0.id == "goal-run" } == firstRun && firstRun?.isEarned == true,
                   "raising the goal should keep the original dated medal", &problems)
            return problems
        }
    }

    private static func recoverAwards() -> [String] {
        var problems: [String] = []
        let now = SelfTest.base
        let directory = SelfTest.scratchDirectory()
        let archive = AwardArchive(directory: directory, now: now)
        let day = Calendar.current.startOfDay(for: now)
        archive.record([], eligibleSince: day, celebrationsEnabled: true)
        let award = fixtureAward(day: day)
        archive.record([award], eligibleSince: day, celebrationsEnabled: true)
        expect(archive.pending == [award], "new earnings should wait in the archive, got \(archive.pending)", &problems)
        expect(archive.settleCelebration(for: award), "the announcement must settle before showing", &problems)
        let primary = directory.appendingPathComponent(AwardArchive.fileName)
        do {
            try Data("{ damaged".utf8).write(to: primary, options: .atomic)
        } catch { return ["could not damage the isolated fixture: \(error)"] }
        let repaired = AwardArchive(directory: directory, now: now)
        expect(repaired.entries[award.id]?.award == award && repaired.pending.isEmpty,
               "the recovery copy should keep the earned medal and settlement, got \(repaired.entries)", &problems)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        expect(files.contains { $0.hasPrefix(AwardArchive.corruptPrefix) } && !files.contains(AwardArchive.fileName),
               "the corrupt primary should be preserved beside the recovery copy, got \(files)", &problems)
        repaired.record([], eligibleSince: day, celebrationsEnabled: true)
        let unknownVersion = Data("{\"version\":99}".utf8)
        do { try unknownVersion.write(to: primary, options: .atomic) }
        catch { return problems + ["could not write a version fixture: \(error)"] }
        let newer = AwardArchive(directory: directory, now: now)
        newer.record([], eligibleSince: day, celebrationsEnabled: true)
        expect((try? Data(contentsOf: primary)) == unknownVersion && newer.entries[award.id]?.award == award,
               "a newer primary stays untouched while the recovery copy keeps the medal", &problems)
        return problems
    }

    private static func backupAndExport() -> [String] {
        var problems: [String] = []
        let now = SelfTest.base
        let live = SelfTest.scratchDirectory()
        let root = SelfTest.scratchDirectory()
        let archive = AwardArchive(directory: live, now: now)
        let day = Calendar.current.startOfDay(for: now)
        let award = fixtureAward(day: day)
        archive.record([award], eligibleSince: day, celebrationsEnabled: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try JSONEncoder().encode([SessionRecord]()).write(to: live.appendingPathComponent("sessions.json"))
            for portable in [false, true] {
                let backup = try DataBackup.make(from: live, preferences: nil, into: root, at: now,
                                                 isICloudDrive: false, portable: portable, machineID: nil)
                let restored = AwardArchive(directory: backup, now: now)
                expect(restored.entries[award.id]?.award == award && restored.pending.isEmpty,
                       "portable=\(portable) should copy the original award without replay, got \(restored.entries)", &problems)
            }
        } catch { problems.append("isolated backup or export failed: \(error)") }
        return problems
    }

    private static func quietCelebrations() -> [String] {
        var problems: [String] = []
        expect(RewardEngine.permitsCelebration(isSessionActive: false, isInCall: false, hasHUD: false, isPresent: true),
               "a quiet, present pause should let the celebration through", &problems)
        for blocked in 0..<4 {
            expect(!RewardEngine.permitsCelebration(isSessionActive: blocked == 0, isInCall: blocked == 1,
                                                    hasHUD: blocked == 2, isPresent: blocked != 3),
                   "quiet gate \(blocked) must defer the celebration", &problems)
        }
        let now = SelfTest.base
        let day = Calendar.current.startOfDay(for: now)
        if let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: day) {
            let rewards = RewardEngine(log: [:], now: { now })
            expect(rewards.goalMoment(on: yesterday, goal: 3_600, credit: 3_599) == nil,
                   "a stopped session must still prove the earlier goal", &problems)
            expect(rewards.goalMoment(on: day, goal: 0, credit: 0) == nil,
                   "an unset goal must not celebrate", &problems)
            if let earlier = rewards.goalMoment(on: yesterday, goal: 3_600, credit: 3_600) {
                let settled = RewardEngine(log: rewards.recording(earlier, earnedOn: yesterday), now: { now })
                expect(settled.goalMoment(on: yesterday, goal: 3_600, credit: 3_600) == nil
                       && settled.goalMoment(on: day, goal: 3_600, credit: 3_600) != nil,
                       "last day's announcement should leave today's goal eligible", &problems)
            } else {
                problems.append("a proved goal should still qualify after midnight")
            }
        }
        let archive = AwardArchive(directory: SelfTest.scratchDirectory(), now: now)
        archive.record([], eligibleSince: day, celebrationsEnabled: true)
        archive.record([fixtureAward(day: day)], eligibleSince: day, celebrationsEnabled: false)
        archive.record([fixtureAward(day: day)], eligibleSince: day, celebrationsEnabled: true)
        expect(archive.entries.count == 1 && archive.pending.isEmpty,
               "turning celebrations back on should keep the award without a delayed announcement", &problems)
        return problems
    }

    private static func compareByTime() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let clock = TestClock(SelfTest.base)
        guard let then = calendar.date(byAdding: .day, value: -7, to: clock.value) else { return ["missing prior weekday"] }
        let later = then.addingTimeInterval(600)
        let crossing = SessionRecord(name: "Early focus", workType: .deepWork,
                                     start: then.addingTimeInterval(-900), end: later, workSeconds: 1_500)
        let afterwards = SessionRecord(name: "Later focus", workType: .deepWork,
                                       start: later, end: later.addingTimeInterval(3_600), workSeconds: 3_600)
        let archive = SelfTest.makeArchive(clock, records: [crossing, afterwards], calendar: calendar)
        SelfTest.expectClose(archive.focusedSameWeekdayLastWeek() ?? -1, 900,
                             "the comparison excludes focus after the cutoff", &problems)
        let lateOnly = SelfTest.makeArchive(clock, records: [afterwards], calendar: calendar)
        expect(lateOnly.focusedSameWeekdayLastWeek() == nil, "a later record supplies no earlier comparison", &problems)
        return problems
    }

    private static func fixtureAward(day: Date) -> Award {
        Award(id: Awards.tierID(10), title: "10 hours focused", detail: "10h recorded",
              method: "Recorded focus", symbolName: "hourglass", paletteRank: 3, isEarned: true,
              progress: 1, target: "10h of logged focus", earning: AwardEarning(day: day))
    }

    private static func earningLines() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let now = SelfTest.base
        let today = calendar.startOfDay(for: now)
        let session = AwardEarning.Session(name: "Assemble the field notes", seconds: 3 * 3_600)
        let cases = [
            (Awards.tierID(100), "hourglass", "Your 100th hour came during Assemble the field notes."),
            (Awards.tierID(1_000), "hourglass", "Your 1,000th hour came during Assemble the field notes."),
            ("goal-run", "target", "7 days in a row at your goal."),
            ("active-days", "calendar", "You recorded time at your Mac on 30 different days."),
            ("steady-focus", "calendar.badge.clock", "You earned at least 30 minutes of goal credit on 10 different days."),
            ("credited-day", "sun.max", "You built up 24 hours of goal credit across your recorded days."),
            ("perfect-week", "checkmark.seal", "You met or kept every goal on 7 qualifying days."),
            ("goal-limit-test", "hourglass", "5 days in a row within this limit."),
            ("goal-target-test", "target", "5 days in a row at this goal."),
            ("longest-stretch", "flame", "3h of logged focus in one session."),
        ]
        for (id, symbol, expected) in cases {
            let award = Award(id: id, title: "Award", detail: "", method: "", symbolName: symbol, paletteRank: 0,
                              isEarned: true, earning: AwardEarning(day: today, amount: session.seconds, session: session))
            let actual = award.earningLine(asOf: now, calendar: calendar)
            expect(actual == expected, "\(id) should read “\(expected)”, got “\(actual)”", &problems)
        }
        let dayBefore = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let todayLine = fixtureAward(day: today).earningLine(asOf: now, calendar: calendar)
        let earlierLine = fixtureAward(day: dayBefore).earningLine(asOf: now, calendar: calendar)
        expect(todayLine == "You earned this medal today.", "today’s fallback should omit a date, got \(todayLine)", &problems)
        expect(earlierLine == "You earned this medal on \(DateFormats.dayMonth(dayBefore)).",
               "only a dated earning can supply the earlier fallback, got \(earlierLine)", &problems)
        return problems
    }

    private static func weekContribution() -> [String] {
        var problems: [String] = []
        let zero = AwardFacts(totalFocused: 101 * 3_600)
        let recording = AwardFacts(totalFocused: 101 * 3_600, focusedThisWeek: 12 * 3_600)
        expect(zero.weekContributionLabel == nil && recording.weekContributionLabel == "+12h this week",
               "a zero week should be hidden and 12h labelled, got \(String(describing: zero.weekContributionLabel)) and \(String(describing: recording.weekContributionLabel))", &problems)
        SelfTest.expectClose(Awards.earlierTierProgress(facts: recording, tier: 100, previous: 50), 0.78,
                             "the first eleven hours of this week fill the end of the 100h step", &problems)
        SelfTest.expectClose(Awards.earlierTierProgress(facts: recording, tier: 250, previous: 100), 0,
                             "the 250h step was empty before this week", &problems)
        SelfTest.expectClose(Awards.tierProgress(total: recording.totalFocused, tier: 250, previous: 100), 1.0 / 150,
                             "one hour from this week starts the 250h step", &problems)
        return problems
    }

    private static func collectionOrder() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let newest = calendar.startOfDay(for: SelfTest.base)
        let earlier = calendar.date(byAdding: .day, value: -4, to: newest) ?? newest
        let awards = [
            Award(id: "later", title: "Later", detail: "", method: "", symbolName: "target", paletteRank: 0, isEarned: false, progress: 0.1),
            Award(id: "older", title: "Older", detail: "", method: "", symbolName: "target", paletteRank: 0, isEarned: true,
                  earning: AwardEarning(day: earlier)),
            Award(id: "close", title: "Close", detail: "", method: "", symbolName: "target", paletteRank: 0, isEarned: false, progress: 0.8),
            Award(id: "newest", title: "Newest", detail: "", method: "", symbolName: "target", paletteRank: 0, isEarned: true,
                  earning: AwardEarning(day: newest)),
        ]
        let ids = Awards.collectionOrder(awards).map(\.id)
        expect(ids == ["newest", "older", "close", "later"], "earned dates and progress should order the collection, got \(ids)", &problems)
        return problems
    }
}
