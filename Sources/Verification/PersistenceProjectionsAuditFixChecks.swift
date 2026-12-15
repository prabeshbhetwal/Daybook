import Foundation

/// Regression checks for the 16 confirmed Persistence, Projections, Chronology,
/// Goals, Awards, History & Insights audit fixes (C3, H10–H13, H18–H19,
/// M9–M15, M21b, L4).
enum PersistenceProjectionsAuditFixChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        [
            ("Deleting a custom App Category preserves stored activityShape and headSummary on reload",
             deletedCustomAppPurposePreservesActivityShapeAndHeadSummary),
            ("Multi-year insightRangeFacts scans only goal categories without thrashing activity cache",
             insightRangeFactsScalesWithoutThrashingActivityCache),
            ("SessionChronologyTree chapters preserve chronological bounds and order on interleaved clusters",
             chronologyChaptersKeepOrderedBoundsOnInterleavedClusters),
            ("BeatArchive covers(from:) succeeds after westward timezone travel while rejecting uncovered past days",
             beatArchiveCoversAfterWestwardTimezoneTravel),
            ("Mixed phases preserve ActivityRule category-goal credit without double-counting ambiguous browsers",
             mixedPhasePreservesActivityRuleCategoryGoalCredit),
            ("App-limit and activity Awards resolve app names before History opens and refresh on renames",
             appLimitAwardsResolveAppNamesBeforeHistoryAndRefreshOnRename),
            ("Paused past category goals and activity targets stay hidden after unpausing today",
             pausedPastGoalsStayHiddenAfterUnpausingToday),
            ("AppUsageArchive replayJournal clamps Day-1 accurateFrom even on a corrupt journal line",
             corruptUsageJournalPreservesDay1AccurateFrom),
            ("PomodoroLog failed save leaves in-memory entries and revision unchanged",
             pomodoroLogFailedSaveDoesNotMutateInMemoryState),
            ("Taxonomy edits and partial current week/month queries invalidate Insight and Story caches cleanly",
             taxonomyAndInsightCachesInvalidateCleanly),
            ("Undo of a live-session correction reverts the record after stretch detach and stop",
             undoLiveCorrectionAfterDetachAndStopRevertsRecord),
            ("HistoryRecord.patched rescans byDate when today drops below the previous record day",
             historyRecordPatchedRescansWhenTodayRecordDrops),
            ("History searchApps clips cross-midnight sessions to each matched day",
             historySearchAppsClipsCrossMidnightSessionsToMatchedDay),
            ("History App Lens cache invalidates when live session workType changes within the same minute",
             historyAppLensInvalidatesOnSameMinuteLiveWorkTypeChange),
            ("browserBeatClassification caches across renders and invalidates on new beats or overrides",
             browserBeatClassificationCachesAcrossRendersAndInvalidates),
            ("StoryQuietRun.span computes exact bounds for both newest-first and oldest-first moments",
             storyQuietRunSpanHandlesNewestFirstAndOldestFirst),
        ]
    }

    // MARK: - 1. C3: Deleted custom AppPurpose preserves stored activityShape & headSummary

    private static func deletedCustomAppPurposePreservesActivityShapeAndHeadSummary() -> [String] {
        var problems: [String] = []
        defer { AppPurposeCatalog.shared.apply(customisations: []) }

        let customID = AppPurposeCatalog.newCustomID()
        let customDef = AppPurposeDefinition(id: customID, name: "3D Modeling",
                                             symbolName: "cube.fill", hue: .teal,
                                             isFocused: true, canBeWatched: false)
        AppPurposeCatalog.shared.apply(customisations: [customDef])
        guard let customPurpose = AppPurpose(rawValue: customID) else {
            return ["custom AppPurpose did not resolve while active"]
        }

        let t0 = SelfTest.base
        let bounds = DateInterval(start: t0, duration: 600)
        let phase = SessionPhase(start: bounds.start, end: bounds.end,
                                 activity: .purpose(customPurpose),
                                 counted: true,
                                 credited: [customID: 600])
        let shape = SessionActivityShape(
            algorithmVersion: ActivityConstants.algorithmVersion,
            fidelity: .beats,
            bounds: bounds,
            countedSeconds: 600,
            signals: [],
            phases: [phase],
            depth: .deep,
            label: .activity(customPurpose),
            credited: [customID: 600],
            fingerprint: nil,
            splitCandidates: [])

        let dir = SelfTest.scratchDirectory()
        let recordID = UUID()
        let archive = SessionMetadataArchive(directory: dir)
        expect(archive.saveNote("Keep me", for: recordID) == .saved, "note saved", &problems)
        expect(archive.saveActivityShape(shape, for: recordID) == .saved, "activityShape saved", &problems)
        expect(archive.setAsideHeadSummary(shape, on: recordID) == .saved, "headSummary saved", &problems)

        // Delete the custom App Category and reload from disk.
        AppPurposeCatalog.shared.apply(customisations: [])
        expect(AppPurpose(rawValue: customID) == nil,
               "deleted custom AppPurpose stays absent from live catalogue", &problems)
        expect((try? JSONDecoder().decode(AppPurpose.self, from: Data("\"\"".utf8))) == nil,
               "empty AppPurpose raw string still fails decoding", &problems)

        let reloaded = SessionMetadataArchive(directory: dir)
        let entry = reloaded.metadata(for: recordID)
        expect(entry?.note == "Keep me", "note survived reload", &problems)
        expect(entry?.activityShape == shape,
               "activityShape survived deleting custom AppPurpose", &problems)
        expect(entry?.headSummary == shape,
               "headSummary survived deleting custom AppPurpose", &problems)
        if case .activity(let decodedPurpose) = entry?.activityShape?.label {
            expect(decodedPurpose.displayName == "Everything else",
                   "deleted custom AppPurpose falls back safely on display, got \(decodedPurpose.displayName)",
                   &problems)
        } else {
            problems.append("decoded activityShape lost its label")
        }

        // Subsequent save/reload must keep both shapes on disk.
        expect(reloaded.saveNote("Still here", for: recordID) == .saved, "post-reload save succeeded", &problems)
        let afterSave = SessionMetadataArchive(directory: dir).metadata(for: recordID)
        expect(afterSave?.activityShape == shape && afterSave?.headSummary == shape,
               "activityShape and headSummary survived subsequent compaction", &problems)
        return problems
    }

    // MARK: - 2. H10: Multi-year insightRangeFacts avoids O(D*C*S*R) scans & cache thrash

    private static func insightRangeFactsScalesWithoutThrashingActivityCache() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h10-insight-scale-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer {
                WorkTypeCatalog.shared.apply(customisations: [])
                AppPurposeCatalog.shared.apply(customisations: [])
                MemoryDefaults.remove(named: suite)
            }

            let calendar = Calendar.current
            let now = SelfTest.anchoredNow()
            let clock = TestClock(now)
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let codingDef = WorkTypeDefinition(id: "custom.coding", name: "Coding",
                                               symbolName: "chevron.left.forwardslash.chevron.right", hue: .blue)
            let designDef = WorkTypeDefinition(id: "custom.design", name: "Design",
                                               symbolName: "paintbrush.pointed.fill", hue: .pink)
            persistence.workTypeDefinitions = [codingDef, designDef]
            persistence.dailyGoalItems = [
                DailyGoalItem(target: .category("custom.coding"), kind: .target, seconds: 1_800),
            ]
            persistence.activityRules = [
                ActivityRule(name: "Tooling", workType: WorkType(rawValue: "custom.coding"),
                             bundleIDs: ["com.company.tool"], isEnabled: true),
            ]
            WorkTypeCatalog.shared.apply(customisations: [codingDef, designDef],
                                         goals: DailyGoalList.categorySeconds(persistence.dailyGoalItems))

            let dir = SelfTest.scratchDirectory()
            let sessionArchive = SessionArchive(directory: dir, now: { clock.value })
            let usageArchive = AppUsageArchive(directory: dir, now: { clock.value })

            // Build 260 days (2 sessions/day = 520 records) — above the 200-entry stamped cache limit.
            let todayStart = calendar.startOfDay(for: now)
            var records: [SessionRecord] = []
            var usages: [AppUsageSession] = []
            for offset in 1...260 {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
                let s1Start = day.addingTimeInterval(9 * 3_600)
                let s1End = s1Start.addingTimeInterval(1_800)
                let s2Start = day.addingTimeInterval(14 * 3_600)
                let s2End = s2Start.addingTimeInterval(1_200)
                records.append(SessionRecord(name: "Build", workType: .deepWork,
                                             start: s1Start, end: s1End, workSeconds: 1_800))
                records.append(SessionRecord(name: "Polish", workType: .deepWork,
                                             start: s2Start, end: s2End, workSeconds: 1_200))
                usages.append(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                              start: s1Start, end: s1End, endReason: .appSwitch))
                usages.append(AppUsageSession(bundleID: "com.company.tool", appName: "Tool",
                                              start: s2Start, end: s2End, endReason: .appSwitch))
            }
            for rec in records { sessionArchive.append(rec) }
            for seg in usages { usageArchive.record(seg) }

            let evidence = ActivityEvidence(archive: BeatArchive(directory: dir.appendingPathComponent("beats")))
            let engine = SessionEngine(store: persistence, archive: sessionArchive,
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let tracker = AppUsageTracker(archive: usageArchive, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     activityEvidence: evidence, now: { clock.value })
            store.attach(tracker: tracker, usage: usageArchive)

            // Warm stamped cache on yesterday's session before scanning multi-month insights.
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: todayStart),
               case .session(let sample)? = SessionDigest.entries(records: sessionArchive.records,
                                                                  running: nil, now: now,
                                                                  day: yesterday, calendar: calendar).first {
                _ = store.sessionActivity(for: sample)
                let warmKey = SessionActivityMemoKey(sample)
                expect(evidence.stamped[warmKey] != nil, "warmed stamped cache entry exists", &problems)

                let facts = store.insightRangeFacts(scope: .month, anchoredAt: now, limit: 10, calendar: calendar)
                expect(evidence.stamped[warmKey] != nil,
                       "multi-month insightRangeFacts must not thrash/evict existing stamped cache entries", &problems)
                let codingRate = facts.goalRates.first { $0.workType.rawValue == "custom.coding" }
                expect(codingRate != nil && codingRate!.metDays == codingRate!.focusedDays && codingRate!.focusedDays >= 200,
                       "insightRangeFacts goal rate should meet every focused day, got \(String(describing: codingRate))",
                       &problems)
            } else {
                problems.append("could not find sample session on yesterday")
            }
            return problems
        }
    }

    // MARK: - 3. H11: SessionChronologyTree chapters never invert bounds or split out of order

    private static func chronologyChaptersKeepOrderedBoundsOnInterleavedClusters() -> [String] {
        var problems: [String] = []
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let purpose: (String) -> AppPurpose = { bundle in
            switch bundle {
            case "com.apple.Notes": return .writingAI
            case "com.figma.Desktop": return .design
            case "com.apple.dt.Xcode": return .coding
            case "com.tinyspeck.slackmacgap": return .communication
            default: return .utility
            }
        }

        // Case A: 3-run burst where the longest peer starts last (Write 110s, Design 130s, Code 180s),
        // followed by enough afternoon blocks after a 40m gap so `usesChapters` activates.
        let baseMorning = utc.date(from: DateComponents(year: 2026, month: 10, day: 12, hour: 9, minute: 0))!
        var segsA: [TimelineSegment] = [
            TimelineSegment(id: UUID(), bundleID: "com.apple.Notes", appName: "Notes",
                            start: baseMorning, end: baseMorning.addingTimeInterval(110)),
            TimelineSegment(id: UUID(), bundleID: "com.figma.Desktop", appName: "Figma",
                            start: baseMorning.addingTimeInterval(110), end: baseMorning.addingTimeInterval(240)),
            TimelineSegment(id: UUID(), bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                            start: baseMorning.addingTimeInterval(240), end: baseMorning.addingTimeInterval(420)),
        ]
        // Add afternoon blocks after a 45m gap so there are >6 nodes and >1 chapter.
        var cursor = baseMorning.addingTimeInterval(420 + 45 * 60)
        for i in 0..<5 {
            let bundle = i.isMultiple(of: 2) ? "com.apple.dt.Xcode" : "com.figma.Desktop"
            let name = i.isMultiple(of: 2) ? "Xcode" : "Figma"
            let next = cursor.addingTimeInterval(300)
            segsA.append(TimelineSegment(id: UUID(), bundleID: bundle, appName: name, start: cursor, end: next))
            cursor = next
        }
        let actA = RecordedActivity(segments: segsA, spans: [DateInterval(start: baseMorning, end: cursor)])
        let treeA = SessionChronologyTree.build(activity: actA, purpose: purpose, calendar: utc)
        expect(treeA.usesChapters, "Case A should activate chapters", &problems)
        if let firstChapter = treeA.chapters.first {
            expect(firstChapter.start <= firstChapter.end,
                   "first chapter bounds inverted: \(firstChapter.start) > \(firstChapter.end)", &problems)
            expect(firstChapter.start == baseMorning
                   && firstChapter.end == baseMorning.addingTimeInterval(420),
                   "burst chapter should span 09:00–09:07, got \(firstChapter.start)–\(firstChapter.end)", &problems)
            SelfTest.expectClose(firstChapter.activeSeconds, 420, "burst chapter active seconds", &problems)
        } else {
            problems.append("Case A produced no chapters")
        }

        // Case B: Noon-crossing continuous stretch (>6 non-gap nodes) with an interleaved cluster
        // across 11:57–12:03:30 where the longest peer (Code) starts at 12:00.
        let noonBase = utc.date(from: DateComponents(year: 2026, month: 10, day: 12, hour: 11, minute: 0))!
        var segsB: [TimelineSegment] = []
        var c = noonBase
        func addB(_ bundle: String, _ name: String, _ secs: TimeInterval) {
            let next = c.addingTimeInterval(secs)
            segsB.append(TimelineSegment(id: UUID(), bundleID: bundle, appName: name, start: c, end: next))
            c = next
        }
        // Sustained morning phases up to 11:57 (4 blocks)
        addB("com.apple.dt.Xcode", "Xcode", 15 * 60)       // 11:00–11:15
        addB("com.figma.Desktop", "Figma", 15 * 60)        // 11:15–11:30
        addB("com.apple.Notes", "Notes", 15 * 60)          // 11:30–11:45
        addB("com.tinyspeck.slackmacgap", "Slack", 12 * 60) // 11:45–11:57
        // Interleaved 3-short-run burst across noon: Write 11:57–11:58:50, Design 11:58:50–12:00, Code 12:00–12:03:30
        addB("com.apple.Notes", "Notes", 110)
        addB("com.figma.Desktop", "Figma", 70)
        addB("com.apple.dt.Xcode", "Xcode", 210)
        // Sustained afternoon phases after 12:03:30
        addB("com.figma.Desktop", "Figma", 10 * 60)
        addB("com.apple.dt.Xcode", "Xcode", 10 * 60)

        let actB = RecordedActivity(segments: segsB, spans: [DateInterval(start: noonBase, end: c)])
        let treeB = SessionChronologyTree.build(activity: actB, purpose: purpose, calendar: utc)
        let chaptersB = treeB.chapters
        expect(chaptersB.map(\.title) == ["Morning", "Afternoon"],
               "noon-crossing stretch should yield [Morning, Afternoon] in order, got \(chaptersB.map(\.title))",
               &problems)
        for ch in chaptersB {
            expect(ch.start <= ch.end, "chapter \(ch.title) inverted: \(ch.start) > \(ch.end)", &problems)
        }
        for pair in zip(chaptersB, chaptersB.dropFirst()) {
            expect(pair.0.start < pair.1.start,
                   "chapters out of chronological order: \(pair.0.title)(\(pair.0.start)) before \(pair.1.title)(\(pair.1.start))",
                   &problems)
        }
        return problems
    }

    // MARK: - 4. H12: BeatArchive.covers(from:) after westward timezone travel

    private static func beatArchiveCoversAfterWestwardTimezoneTravel() -> [String] {
        var problems: [String] = []
        let dir = SelfTest.scratchDirectory()

        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        var la = Calendar(identifier: .gregorian)
        la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!

        // 2026-10-01 00:30 JST = 2026-09-30 15:30 UTC = 2026-09-30 08:30 PDT
        let instant = tokyo.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 0, minute: 30))!
        let beat = Beat(start: Beat.gridStart(for: instant),
                        slices: [BeatSlice(app: "com.apple.dt.Xcode", seconds: 30, keys: 10, clicks: 0, scrolls: 0)],
                        presence: .input)
        let writer = BeatArchive(directory: dir, calendar: tokyo)
        try? writer.append(beat)

        let readerLA = BeatArchive(directory: dir, calendar: la)
        let readerUTC = BeatArchive(directory: dir, calendar: utc)
        let interval = DateInterval(start: instant, duration: 30)
        expect(readerLA.beats(in: interval).count == 1, "LA reader finds Tokyo beat", &problems)
        expect(readerLA.covers(from: instant),
               "BeatArchive.covers(from:) must return true in LA for beat filed on next local day in Tokyo", &problems)
        expect(readerUTC.covers(from: instant),
               "BeatArchive.covers(from:) must return true in UTC for beat filed on next local day in Tokyo", &problems)

        // Uncovered earlier day (24h earlier, no beats) must still return false.
        let earlier = instant.addingTimeInterval(-24 * 3_600)
        expect(!readerLA.covers(from: earlier),
               "BeatArchive.covers(from:) must stay false for an uncovered earlier day", &problems)

        // Extreme +14 to -12 (2-day calendar shift across Date Line).
        let idlDir = SelfTest.scratchDirectory()
        var kiritimati = Calendar(identifier: .gregorian)
        kiritimati.timeZone = TimeZone(secondsFromGMT: 14 * 3_600)!
        var farWest = Calendar(identifier: .gregorian)
        farWest.timeZone = TimeZone(secondsFromGMT: -12 * 3_600)!
        let idlInstant = kiritimati.date(from: DateComponents(year: 2026, month: 10, day: 2, hour: 0, minute: 30))!
        let idlBeat = Beat(start: Beat.gridStart(for: idlInstant),
                           slices: [BeatSlice(app: "com.apple.dt.Xcode", seconds: 30, keys: 8, clicks: 0, scrolls: 0)],
                           presence: .input)
        try? BeatArchive(directory: idlDir, calendar: kiritimati).append(idlBeat)
        expect(BeatArchive(directory: idlDir, calendar: farWest).covers(from: idlInstant),
               "BeatArchive.covers(from:) must handle 2-day IDL shift", &problems)
        return problems
    }

    // MARK: - 5. H13: Mixed phase preserves ActivityRule category-goal credit

    private static func mixedPhasePreservesActivityRuleCategoryGoalCredit() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h13-mixed-phase-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer {
                WorkTypeCatalog.shared.apply(customisations: [])
                MemoryDefaults.remove(named: suite)
            }

            let start = Beat.gridStart(for: SelfTest.anchoredNow())
            let clock = TestClock(start)
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let codingDef = WorkTypeDefinition(id: "custom.coding", name: "Coding",
                                               symbolName: "chevron.left.forwardslash.chevron.right", hue: .blue)
            let writingDef = WorkTypeDefinition(id: "custom.writing", name: "Writing & AI",
                                                symbolName: "sparkles", hue: .purple)
            persistence.workTypeDefinitions = [codingDef, writingDef]
            persistence.dailyGoalItems = [
                DailyGoalItem(target: .category("custom.coding"), kind: .target, seconds: 3_600),
                DailyGoalItem(target: .category("custom.writing"), kind: .target, seconds: 3_600),
            ]
            let internalTool = "com.company.internaltool"
            let dia = "company.thebrowser.dia"
            persistence.activityRules = [
                ActivityRule(name: "Internal Coding Tool", workType: WorkType(rawValue: "custom.coding"),
                             bundleIDs: [internalTool], isEnabled: true),
                ActivityRule(name: "Writing Browser + Tool", workType: WorkType(rawValue: "custom.writing"),
                             bundleIDs: [dia, internalTool], isEnabled: true),
            ]
            WorkTypeCatalog.shared.apply(customisations: [codingDef, writingDef],
                                         goals: DailyGoalList.categorySeconds(persistence.dailyGoalItems))

            let dir = SelfTest.scratchDirectory()
            let beatArchive = BeatArchive(directory: dir.appendingPathComponent("beats"))
            let evidence = ActivityEvidence(archive: beatArchive)
            let sessionArchive = SessionArchive(directory: dir, now: { clock.value })
            let usageArchive = AppUsageArchive(directory: dir, now: { clock.value })

            // 10m Deep work session: 25% Xcode (150s) + 75% internalTool (450s) interleaved into 1 mixed phase.
            // Every 2m: 30s Xcode + 90s internalTool (5 cycles = 600s).
            let s1Start = start
            for cycle in 0..<5 {
                let cStart = s1Start.addingTimeInterval(TimeInterval(cycle * 120))
                try? beatArchive.append(Beat(start: cStart,
                                             slices: [BeatSlice(app: "com.apple.dt.Xcode", seconds: 30, keys: 10, clicks: 0, scrolls: 0)],
                                             presence: .input))
                usageArchive.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                                    start: cStart, end: cStart.addingTimeInterval(30), endReason: .appSwitch))
                for step in 1...3 {
                    let bStart = cStart.addingTimeInterval(TimeInterval(step * 30))
                    try? beatArchive.append(Beat(start: bStart,
                                                 slices: [BeatSlice(app: internalTool, seconds: 30, keys: 10, clicks: 0, scrolls: 0)],
                                                 presence: .input))
                }
                usageArchive.record(AppUsageSession(bundleID: internalTool, appName: "InternalTool",
                                                    start: cStart.addingTimeInterval(30),
                                                    end: cStart.addingTimeInterval(120), endReason: .appSwitch))
            }
            let s1End = s1Start.addingTimeInterval(600)
            sessionArchive.append(SessionRecord(name: "Mixed build", workType: .deepWork,
                                                start: s1Start, end: s1End, workSeconds: 600))

            // Second 10m Deep work session: 3m active Dia (180s -> bridged .writingAI) + 7m internalTool (420s).
            let s2Start = s1End.addingTimeInterval(600)
            for step in 0..<6 {
                let bStart = s2Start.addingTimeInterval(TimeInterval(step * 30))
                try? beatArchive.append(Beat(start: bStart,
                                             slices: [BeatSlice(app: dia, seconds: 30, keys: 12, clicks: 0, scrolls: 0)],
                                             presence: .input))
            }
            usageArchive.record(AppUsageSession(bundleID: dia, appName: "Dia",
                                                start: s2Start, end: s2Start.addingTimeInterval(180), endReason: .appSwitch))
            for step in 6..<20 {
                let bStart = s2Start.addingTimeInterval(TimeInterval(step * 30))
                try? beatArchive.append(Beat(start: bStart,
                                             slices: [BeatSlice(app: internalTool, seconds: 30, keys: 10, clicks: 0, scrolls: 0)],
                                             presence: .input))
            }
            usageArchive.record(AppUsageSession(bundleID: internalTool, appName: "InternalTool",
                                                start: s2Start.addingTimeInterval(180),
                                                end: s2Start.addingTimeInterval(600), endReason: .appSwitch))
            let s2End = s2Start.addingTimeInterval(600)
            sessionArchive.append(SessionRecord(name: "Docs & tool", workType: .deepWork,
                                                start: s2Start, end: s2End, workSeconds: 600))
            clock.advance(2_400)

            let engine = SessionEngine(store: persistence, archive: sessionArchive,
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let tracker = AppUsageTracker(archive: usageArchive, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     activityEvidence: evidence, now: { clock.value })
            store.attach(tracker: tracker, usage: usageArchive)

            let credit = store.storyRailDay(on: start).creditByCategory
            // Coding gets: 150s Xcode (s1) + 450s internalTool (s1) + 420s internalTool (s2) = 1020s
            let codingCredit = credit["custom.coding"] ?? 0
            expect(abs(codingCredit - 1_020) <= 30,
                   "Coding credit should include both Xcode (150s) and mixed-phase rule app (870s) = 1020s, got \(codingCredit)s",
                   &problems)
            // Writing & AI gets: 180s active Dia (bridged, NOT double-counted!) + 450s internalTool (s1) + 420s internalTool (s2) = 1050s
            let writingCredit = credit["custom.writing"] ?? 0
            expect(abs(writingCredit - 1_050) <= 30,
                   "Writing & AI credit should be 180s Dia (once) + 870s rule app = 1050s, got \(writingCredit)s",
                   &problems)
            return problems
        }
    }

    // MARK: - 6. H18: App-limit Awards resolve names before History opens & refresh on renames

    private static func appLimitAwardsResolveAppNamesBeforeHistoryAndRefreshOnRename() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h18-awards-names-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer {
                AppPurposeCatalog.shared.apply(customisations: [])
                MemoryDefaults.remove(named: suite)
            }

            let calendar = Calendar.current
            let now = SelfTest.anchoredNow()
            let clock = TestClock(now)
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()

            let customPurposeID = AppPurposeCatalog.newCustomID()
            let initialPurpose = AppPurposeDefinition(id: customPurposeID, name: "Video Craft",
                                                      symbolName: "film.fill", hue: .teal,
                                                      isFocused: true, canBeWatched: false)
            persistence.appPurposeDefinitions = [initialPurpose]
            AppPurposeCatalog.shared.apply(customisations: [initialPurpose])

            let appGoal = DailyGoalItem(target: .app("net.whatsapp.WhatsApp"), kind: .limit, seconds: 1_800)
            let actGoal = DailyGoalItem(target: .activity(customPurposeID), kind: .target, seconds: 1_800)
            persistence.dailyGoalItems = [appGoal, actGoal]

            var results: [String: [DailyGoalResult]] = [:]
            let todayStart = calendar.startOfDay(for: now)
            for offset in 1...5 {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
                let key = DailyGoalList.dayKey(day, calendar: calendar)
                results[key] = [
                    DailyGoalResult(goalID: appGoal.id, target: appGoal.target, kind: .limit,
                                    amount: 1_800, counted: 600, met: true),
                    DailyGoalResult(goalID: actGoal.id, target: actGoal.target, kind: .target,
                                    amount: 1_800, counted: 2_000, met: true),
                ]
            }
            persistence.goalResultsByDay = results

            let dir = SelfTest.scratchDirectory()
            let usageArchive = AppUsageArchive(directory: dir, now: { clock.value })
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: dir, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let tracker = AppUsageTracker(archive: usageArchive, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usageArchive)

            // Before History opens (historyAppNames is empty), Awards must NOT show raw bundle ID.
            expect(store.historyAppNames.isEmpty, "historyAppNames starts empty before History opens", &problems)
            let beforeAwards = store.awards
            let beforeAppAward = beforeAwards.first { $0.id == "goal-\(appGoal.id.uuidString)" }
            expect(beforeAppAward?.title == "Kept to WhatsApp limit, 5 days",
                   "before History opens, app-limit award should use fallback name, got \(String(describing: beforeAppAward?.title))",
                   &problems)
            let beforeActAward = beforeAwards.first { $0.id == "goal-\(actGoal.id.uuidString)" }
            expect(beforeActAward?.title == "Video Craft goal, 5 days",
                   "initial custom AppPurpose award title mismatch: \(String(describing: beforeActAward?.title))",
                   &problems)

            // Once History populates a fuller display name in historyAppNames, awardsCache must invalidate.
            store.historyAppNames = ["net.whatsapp.WhatsApp": "WhatsApp Messenger"]
            let afterHistoryAppAward = store.awards.first { $0.id == "goal-\(appGoal.id.uuidString)" }
            expect(afterHistoryAppAward?.title == "Kept to WhatsApp Messenger limit, 5 days",
                   "awardsCache stayed stale after historyAppNames populated: \(String(describing: afterHistoryAppAward?.title))",
                   &problems)

            // Renaming the custom AppPurpose must invalidate awardsCache immediately.
            let renamedPurpose = AppPurposeDefinition(id: customPurposeID, name: "Film Editing",
                                                      symbolName: "film.fill", hue: .teal,
                                                      isFocused: true, canBeWatched: false)
            persistence.appPurposeDefinitions = [renamedPurpose]
            AppPurposeCatalog.shared.apply(customisations: [renamedPurpose])
            let afterRenameActAward = store.awards.first { $0.id == "goal-\(actGoal.id.uuidString)" }
            expect(afterRenameActAward?.title == "Film Editing goal, 5 days",
                   "awardsCache ignored custom AppPurpose rename: \(String(describing: afterRenameActAward?.title))",
                   &problems)
            return problems
        }
    }

    // MARK: - 7. H19: Paused past goals stay hidden after unpausing today

    private static func pausedPastGoalsStayHiddenAfterUnpausingToday() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-h19-paused-past-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer {
                WorkTypeCatalog.shared.apply(customisations: [])
                MemoryDefaults.remove(named: suite)
            }

            let calendar = Calendar.current
            let now = SelfTest.anchoredNow()
            let clock = TestClock(now)
            let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))!
            let yesterdayKey = DailyGoalList.dayKey(yesterday, calendar: calendar)

            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            // Both goals are active (unpaused) TODAY.
            let catGoal = DailyGoalItem(target: .category(WorkType.deepWork.rawValue), kind: .target,
                                        seconds: 7_200, isPaused: false)
            let actGoal = DailyGoalItem(target: .activity(AppPurpose.coding.rawValue), kind: .target,
                                        seconds: 3_600, isPaused: false)
            persistence.dailyGoalItems = [catGoal, actGoal]
            WorkTypeCatalog.shared.apply(customisations: [],
                                         goals: DailyGoalList.categorySeconds(persistence.dailyGoalItems))
            // Yesterday closed with BOTH paused.
            persistence.goalResultsByDay = [
                yesterdayKey: [
                    DailyGoalResult(goalID: catGoal.id, target: catGoal.target, kind: .target,
                                    amount: 7_200, counted: 0, met: false, paused: true),
                    DailyGoalResult(goalID: actGoal.id, target: actGoal.target, kind: .target,
                                    amount: 3_600, counted: 0, met: false, paused: true),
                ],
            ]

            let dir = SelfTest.scratchDirectory()
            let usageArchive = AppUsageArchive(directory: dir, now: { clock.value })
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: dir, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let tracker = AppUsageTracker(archive: usageArchive, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usageArchive)

            expect(store.categoryGoals(on: yesterday).isEmpty,
                   "paused past category goal resurrected on yesterday: \(store.categoryGoals(on: yesterday))", &problems)
            expect(store.activityTargets(on: yesterday).isEmpty,
                   "paused past activity target resurrected on yesterday: \(store.activityTargets(on: yesterday))", &problems)
            expect(store.unifiedGoalRows(on: yesterday).isEmpty,
                   "unifiedGoalRows resurrected paused past goals: \(store.unifiedGoalRows(on: yesterday))", &problems)

            // Today (unpaused) still shows both active goals.
            expect(store.categoryGoals(on: now).contains { $0.type == .deepWork },
                   "unpaused category goal should still appear today", &problems)
            expect(store.activityTargets(on: now).contains { $0.purpose == .coding },
                   "unpaused activity target should still appear today", &problems)
            return problems
        }
    }

    // MARK: - 8. M9: Corrupt usage journal clamps Day-1 accurateFrom

    private static func corruptUsageJournalPreservesDay1AccurateFrom() -> [String] {
        var problems: [String] = []
        let dir = SelfTest.scratchDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let day10 = SelfTest.base
        let day1Start = day10.addingTimeInterval(-10 * 86_400)
        let day1Session = AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                          start: day1Start, end: day1Start.addingTimeInterval(1_800),
                                          endReason: .appSwitch)

        // Write a journal with one valid Day-1 upsert followed by a corrupt line, and NO app-usage.json snapshot.
        let writer = AppUsageArchive(directory: dir, now: { day1Start })
        writer.record(day1Session)
        let journalURL = dir.appendingPathComponent("app-usage-journal.jsonl")
        let snapshotURL = dir.appendingPathComponent("app-usage.json")
        try? FileManager.default.removeItem(at: snapshotURL)
        if var existing = try? Data(contentsOf: journalURL) {
            existing.append(Data("{not valid json\n".utf8))
            try? existing.write(to: journalURL)
        } else {
            return ["could not locate app-usage-journal.jsonl"]
        }

        let recovered = AppUsageArchive(directory: dir, now: { day10 })
        expect(recovered.sessions.count == 1,
               "valid Day-1 session should be recovered, got \(recovered.sessions.count)", &problems)
        expect(recovered.metadata.accurateFrom <= day1Start,
               "accurateFrom should clamp to Day-1 start (\(day1Start)), got \(recovered.metadata.accurateFrom)", &problems)

        // Reloading the saved snapshot must preserve the clamped accurateFrom.
        let reopened = AppUsageArchive(directory: dir, now: { day10.addingTimeInterval(3_600) })
        expect(reopened.metadata.accurateFrom <= day1Start,
               "saved snapshot kept inflated accurateFrom: \(reopened.metadata.accurateFrom)", &problems)
        return problems
    }

    // MARK: - 9. M10: PomodoroLog failed save never mutates entries or revision

    private static func pomodoroLogFailedSaveDoesNotMutateInMemoryState() -> [String] {
        var problems: [String] = []
        let t0 = SelfTest.base
        let entry = PomodoroRoundEntry(
            id: UUID(), start: t0, end: t0.addingTimeInterval(1_500),
            plannedDuration: 1_500, actualWorkSeconds: 1_500, outcome: .completed,
            roundInCycle: 1, cycleMode: .repeating, preset: .classic,
            threadID: nil, isStandalone: true)

        // 1) Failing save on record() must leave entries empty and revision 0.
        let failingLog = PomodoroLog(directory: SelfTest.scratchDirectory(), writeOverride: { _ in "disk full" })
        expect(!failingLog.record(entry), "record should return false when save fails", &problems)
        expect(failingLog.entries.isEmpty && failingLog.revision == 0,
               "failed record mutated state: count=\(failingLog.entries.count) rev=\(failingLog.revision)", &problems)

        // 2) Succeeding record followed by failing update() must keep original entry and revision.
        var failWrites = false
        let toggleLog = PomodoroLog(directory: SelfTest.scratchDirectory(),
                                    writeOverride: { _ in failWrites ? "read-only" : nil })
        expect(toggleLog.record(entry), "initial record should succeed", &problems)
        let revBefore = toggleLog.revision
        failWrites = true
        expect(!toggleLog.update(id: entry.id, end: t0.addingTimeInterval(1_800),
                                 actualWorkSeconds: 1_800, outcome: .completed),
               "update should return false when save fails", &problems)
        expect(toggleLog.revision == revBefore,
               "failed update bumped revision from \(revBefore) to \(toggleLog.revision)", &problems)
        expect(toggleLog.entry(id: entry.id)?.actualWorkSeconds == 1_500,
               "failed update mutated actualWorkSeconds to \(String(describing: toggleLog.entry(id: entry.id)?.actualWorkSeconds))",
               &problems)
        return problems
    }

    // MARK: - 10. M11: Partial current week/month insightCacheKey & taxonomy cache invalidation

    private static func taxonomyAndInsightCachesInvalidateCleanly() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-m11-taxonomy-caches-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer {
                WorkTypeCatalog.shared.apply(customisations: [])
                AppPurposeCatalog.shared.apply(customisations: [])
                MemoryDefaults.remove(named: suite)
            }

            // Pick a Wednesday so Monday of the same week is strictly before today.
            let calendar = SessionStore.historyCalendar
            let wednesday = calendar.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 10, minute: 0))!
            let monday = calendar.date(byAdding: .day, value: -2, to: calendar.startOfDay(for: wednesday))!
            let clock = TestClock(wednesday)

            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let customPurposeID = AppPurposeCatalog.newCustomID()
            let customApp = "com.example.custommaker"
            let initialDef = AppPurposeDefinition(id: customPurposeID, name: "Maker",
                                                  symbolName: "hammer.fill", hue: .teal,
                                                  isFocused: false, canBeWatched: false)
            persistence.appPurposeDefinitions = [initialDef]
            persistence.purposeOverrides = [customApp: customPurposeID]
            AppPurposeCatalog.shared.apply(customisations: [initialDef])

            let dir = SelfTest.scratchDirectory()
            let sessionArchive = SessionArchive(directory: dir, now: { clock.value })
            let usageArchive = AppUsageArchive(directory: dir, now: { clock.value })
            let evidence = ActivityEvidence(archive: BeatArchive(directory: dir.appendingPathComponent("beats")))

            // Record an ended session on Monday using customApp.
            let monStart = monday.addingTimeInterval(9 * 3_600)
            let monEnd = monStart.addingTimeInterval(1_800)
            sessionArchive.append(SessionRecord(name: "Mon Maker", workType: .deepWork,
                                                start: monStart, end: monEnd, workSeconds: 1_800))
            usageArchive.record(AppUsageSession(bundleID: customApp, appName: "MakerApp",
                                                start: monStart, end: monEnd, endReason: .appSwitch))

            let engine = SessionEngine(store: persistence, archive: sessionArchive,
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let tracker = AppUsageTracker(archive: usageArchive, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     activityEvidence: evidence, now: { clock.value })
            store.attach(tracker: tracker, usage: usageArchive)

            // Part A: Partial current week anchored on Monday while today is Wednesday.
            let beforeFacts = store.insightRangeFacts(scope: .week, anchoredAt: monday, limit: 1, calendar: calendar)
            let beforeTotal = beforeFacts.hourTotals.reduce(0, +)
            engine.start(workType: .deepWork, intent: "Wed live")
            clock.advance(600)
            let afterFacts = store.insightRangeFacts(scope: .week, anchoredAt: monday, limit: 1, calendar: calendar)
            let afterTotal = afterFacts.hourTotals.reduce(0, +)
            expect(afterTotal >= beforeTotal + 540,
                   "week insightRangeFacts anchored on Monday missed Wednesday's live focus: before=\(beforeTotal) after=\(afterTotal)",
                   &problems)
            _ = engine.stop()

            // Part B: Warm insightFactsCache + insightReadingCache + activityEvidence.stamped + storyProjectionCache,
            // then toggle custom AppPurposeDefinition.isFocused and trigger notifyIfTaxonomyChanged().
            let monDay = calendar.startOfDay(for: monday)
            let codingDef = WorkTypeDefinition(id: "custom.maker", name: "Maker",
                                               symbolName: "hammer.fill", hue: .teal)
            persistence.workTypeDefinitions = [codingDef]
            persistence.dailyGoalItems = [DailyGoalItem(target: .category("custom.maker"), kind: .target, seconds: 1_200)]
            WorkTypeCatalog.shared.apply(customisations: [codingDef],
                                         goals: DailyGoalList.categorySeconds(persistence.dailyGoalItems))
            store.notifyIfTaxonomyChanged()

            let factsBeforeFocus = store.insightRangeFacts(scope: .week, anchoredAt: monday, limit: 1, calendar: calendar)
            let metBefore = factsBeforeFocus.goalRates.first { $0.workType.rawValue == "custom.maker" }?.metDays ?? -1
            expect(metBefore == 0,
                   "unfocused custom AppPurpose should not bridge to Maker goal yet, got met=\(metBefore)", &problems)

            // Flip isFocused -> true on the custom AppPurposeDefinition.
            let focusedDef = AppPurposeDefinition(id: customPurposeID, name: "Maker",
                                                  symbolName: "hammer.fill", hue: .teal,
                                                  isFocused: true, canBeWatched: false)
            persistence.appPurposeDefinitions = [focusedDef]
            AppPurposeCatalog.shared.apply(customisations: [focusedDef])
            store.notifyIfTaxonomyChanged()

            let factsAfterFocus = store.insightRangeFacts(scope: .week, anchoredAt: monday, limit: 1, calendar: calendar)
            let metAfter = factsAfterFocus.goalRates.first { $0.workType.rawValue == "custom.maker" }?.metDays ?? 0
            expect(metAfter >= 1,
                   "insightFactsCache stayed stale after custom AppPurpose isFocused toggled: met=\(metAfter)", &problems)

            // Repeated cache rebuilds across taxonomy edits must not self-evict on the same key.
            let readsBefore = store.insightReadingComputeCount
            _ = store.insightReading(scope: .day, anchoredAt: monDay, limit: 1, calendar: calendar)
            let readsAfterFirst = store.insightReadingComputeCount
            _ = store.insightReading(scope: .day, anchoredAt: monDay, limit: 1, calendar: calendar)
            expect(store.insightReadingComputeCount == readsAfterFirst && readsAfterFirst == readsBefore + 1,
                   "insightReading cache self-evicted after taxonomy clear", &problems)

            // Part C: setAppPurpose invalidates insightFactsCache directly.
            store.setAppPurpose(.utility, for: customApp)
            let factsAfterOverride = store.insightRangeFacts(scope: .week, anchoredAt: monday, limit: 1, calendar: calendar)
            let metAfterOverride = factsAfterOverride.goalRates.first { $0.workType.rawValue == "custom.maker" }?.metDays ?? -1
            expect(metAfterOverride == 0,
                   "setAppPurpose left insightFactsCache stale: met=\(metAfterOverride)", &problems)
            return problems
        }
    }

    // MARK: - 11. M12: Undo of live-session correction after stretch detach + stop

    private static func undoLiveCorrectionAfterDetachAndStopRevertsRecord() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-m12-undo-detach-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(SelfTest.anchoredNow())
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let dir = SelfTest.scratchDirectory()
            let archive = SessionArchive(directory: dir, now: { clock.value })
            let engine = SessionEngine(store: persistence, archive: archive,
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })

            // Start live stretch R2 on thread T.
            engine.start(workType: .deepWork, intent: "Original")
            let r2ID = engine.activeRecordID
            let threadT = engine.activeThreadID
            clock.advance(600)

            // C1: scoped rename while R2 is live (originals is empty, targetRecordIDs == {r2ID}).
            expect(store.applyCorrection(threadID: threadT, targetRecordIDs: [r2ID],
                                         correction: .rename("LiveEdited"), claims: true),
                   "C1 live rename should succeed", &problems)
            guard let c1ID = store.corrections.last?.id else { return ["C1 receipt missing"] }

            // Stop R2 so it lands in archive on thread T.
            clock.advance(60)
            _ = engine.stop()
            expect(archive.records.first(where: { $0.id == r2ID })?.name == "LiveEdited",
                   "R2 archived with LiveEdited name", &problems)

            // Continue thread T (creating R3 on T), then detach R2 onto T2 via category edit C2.
            clock.advance(120)
            engine.start(workType: .deepWork, intent: "LiveEdited", threadID: threadT)
            clock.advance(300)
            expect(store.applyCorrection(threadID: threadT, targetRecordIDs: [r2ID],
                                         correction: .workType(.learning), claims: true),
                   "C2 category edit detaching R2 should succeed", &problems)
            guard let detachedR2 = archive.records.first(where: { $0.id == r2ID }) else {
                return ["R2 missing after detach"]
            }
            expect(detachedR2.threadID != threadT, "R2 should have detached onto a new thread", &problems)
            let detachedThread = detachedR2.threadID

            // Undo C1 before C2: must revert R2's name to "Original" while preserving C2's .learning & detachedThread!
            expect(store.undoCorrection(expectedID: c1ID),
                   "undoing C1 after detach + stop should succeed", &problems)
            if let afterUndo = archive.records.first(where: { $0.id == r2ID }) {
                expect(afterUndo.name == "Original",
                       "R2 name was not reverted by Undo of C1, got '\(afterUndo.name)'", &problems)
                expect(afterUndo.workType == .learning,
                       "Undo of C1 clobbered C2's workType: \(afterUndo.workType)", &problems)
                expect(afterUndo.threadID == detachedThread,
                       "Undo of C1 clobbered detached threadID", &problems)
            } else {
                problems.append("R2 missing after undo")
            }

            // Conflict guard: if a live rename's target was later renamed again after detach, Undo must report conflict.
            _ = engine.stop()
            clock.advance(120)
            engine.start(workType: .deepWork, intent: "BeforeConflict")
            let r4ID = engine.activeRecordID
            let t4 = engine.activeThreadID
            clock.advance(300)
            expect(store.applyCorrection(threadID: t4, targetRecordIDs: [r4ID],
                                         correction: .rename("Step1"), claims: true),
                   "Step1 live rename succeeded", &problems)
            guard let step1ID = store.corrections.last?.id else { return ["Step1 receipt missing"] }
            clock.advance(60)
            _ = engine.stop()
            clock.advance(60)
            engine.start(workType: .deepWork, intent: "Step1", threadID: t4)
            clock.advance(60)
            expect(store.applyCorrection(threadID: t4, targetRecordIDs: [r4ID],
                                         correction: .rename("Step2"), claims: true),
                   "Step2 detaching rename succeeded", &problems)
            expect(!store.undoCorrection(expectedID: step1ID),
                   "undoing overwritten detached live rename must report conflict, not silently no-op", &problems)
            expect(store.corrections.contains { $0.id == step1ID },
                   "conflicted Step1 receipt must be preserved", &problems)
            return problems
        }
    }

    // MARK: - 12. M13: HistoryRecord.patched rescans when today drops below previous peak

    private static func historyRecordPatchedRescansWhenTodayRecordDrops() -> [String] {
        var problems: [String] = []
        let calendar = SessionStore.historyCalendar
        let today = calendar.startOfDay(for: SelfTest.base)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!

        func makeDay(_ date: Date, focused: TimeInterval, tracked: TimeInterval = 20_000) -> HistoryDay {
            HistoryDay(date: date, tracked: tracked, focused: focused, sessions: focused > 0 ? 1 : 0,
                       appBundleIDs: ["com.apple.dt.Xcode"],
                       workTypes: focused > 0 ? [.deepWork] : [],
                       focusByWorkType: focused > 0 ? [.deepWork: focused] : [:],
                       threadIDs: focused > 0 ? [UUID()] : [])
        }

        var byDate: [Date: HistoryDay] = [:]
        for offset in 2...13 {
            let day = calendar.date(byAdding: .day, value: -offset, to: today)!
            byDate[day] = makeDay(day, focused: 7_200)
        }
        byDate[yesterday] = makeDay(yesterday, focused: 14_400) // 4h
        let cachedToday = makeDay(today, focused: 18_000)       // 5h
        byDate[today] = cachedToday

        let base = HistoryRecord.of(byDate: byDate)
        expect(base.longestDay == today && base.longestFocus == 18_000 && base.focusedDays == 14,
               "initial record should name today at 5h, got \(base)", &problems)

        // Today drops to 3h -> yesterday (4h) must reclaim longestDay.
        let dropped3h = makeDay(today, focused: 10_800)
        let patched3h = base.patched(live: dropped3h, cachedToday: cachedToday, byDate: byDate, calendar: calendar)
        expect(patched3h.longestDay == yesterday && patched3h.longestFocus == 14_400 && patched3h.focusedDays == 14,
               "after dropping to 3h, record should revert to yesterday (4h), got \(patched3h)", &problems)

        // Today drops to 0s -> yesterday (4h) must be longestDay and focusedDays drops to 13.
        let dropped0 = makeDay(today, focused: 0)
        let patched0 = base.patched(live: dropped0, cachedToday: cachedToday, byDate: byDate, calendar: calendar)
        expect(patched0.longestDay == yesterday && patched0.longestFocus == 14_400 && patched0.focusedDays == 13,
               "after dropping to 0s, record should revert to yesterday (4h, 13 days), got \(patched0)", &problems)
        return problems
    }

    // MARK: - 13. M14: History searchApps clips cross-midnight sessions to matched day

    private static func historySearchAppsClipsCrossMidnightSessionsToMatchedDay() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-m14-search-apps-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let calendar = SessionStore.historyCalendar
            let tuesdayStart = calendar.date(from: DateComponents(year: 2026, month: 10, day: 13, hour: 0, minute: 0))!
            let tuesdayNoon = tuesdayStart.addingTimeInterval(12 * 3_600)
            let clock = TestClock(tuesdayNoon)
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()

            let dir = SelfTest.scratchDirectory()
            let archive = SessionArchive(directory: dir, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, now: { clock.value })

            // Cross-midnight session Mon 23:00 – Tue 00:30: 1h Xcode on Mon, 30m Notes on Tue.
            let mon23 = tuesdayStart.addingTimeInterval(-3_600)
            let tue0030 = tuesdayStart.addingTimeInterval(1_800)
            archive.append(SessionRecord(name: "Late sprint", workType: .deepWork,
                                         start: mon23, end: tue0030, workSeconds: 5_400))
            usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                         start: mon23, end: tuesdayStart, endReason: .appSwitch))
            usage.record(AppUsageSession(bundleID: "com.apple.Notes", appName: "Notes",
                                         start: tuesdayStart, end: tue0030, endReason: .appSwitch))

            let engine = SessionEngine(store: persistence, archive: archive,
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)
            store.refreshReview()

            store.setHistoryQuery("today")
            let apps = store.historySearchApps()
            expect(apps.count == 1 && apps.first?.bundleID == "com.apple.Notes"
                   && abs((apps.first?.total ?? 0) - 1_800) < 1,
                   "searchApps for 'today' must clip to Tuesday (Notes 1800s only), got \(apps)", &problems)
            return problems
        }
    }

    // MARK: - 14. M15: History App Lens invalidates on live workType change within same minute

    private static func historyAppLensInvalidatesOnSameMinuteLiveWorkTypeChange() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-m15-lens-worktype-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let start = SelfTest.anchoredNow()
            let clock = TestClock(start)
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let dir = SelfTest.scratchDirectory()
            let archive = SessionArchive(directory: dir, now: { clock.value })
            let usage = AppUsageArchive(directory: dir, now: { clock.value })
            let xcode = "com.apple.dt.Xcode"

            let engine = SessionEngine(store: persistence, archive: archive,
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            engine.start(workType: .deepWork, intent: "Refactor")
            usage.record(AppUsageSession(bundleID: xcode, appName: "Xcode",
                                         start: start, end: start.addingTimeInterval(300), endReason: .appSwitch))
            clock.advance(300)
            store.refreshReview()

            store.historyFilter = HistoryFilter(appBundleID: xcode)
            let before = store.historyAppLens()
            expect(before?.sessions.first?.workType == .deepWork
                   && (before?.inSessionByType[.deepWork] ?? 0) >= 299,
                   "initial App Lens category should be Deep work, got \(String(describing: before?.inSessionByType))",
                   &problems)

            // Change live workType within the exact same second/minute (no clock advance, no archive write).
            expect(store.setWorkType(.learning, threadID: engine.activeThreadID),
                   "changing live workType to Learning should succeed", &problems)
            let after = store.historyAppLens()
            expect(after?.sessions.first?.workType == .learning
                   && (after?.inSessionByType[.learning] ?? 0) >= 299
                   && (after?.inSessionByType[.deepWork] ?? 0) == 0,
                   "App Lens cache stayed stuck on old workType within same minute: \(String(describing: after?.inSessionByType))",
                   &problems)
            return problems
        }
    }

    // MARK: - 15. M21b: browserBeatClassification caches across renders and invalidates cleanly

    private static func browserBeatClassificationCachesAcrossRendersAndInvalidates() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-m21b-browser-beats-cache-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let start = Beat.gridStart(for: SelfTest.anchoredNow())
            let clock = TestClock(start.addingTimeInterval(600))
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let dir = SelfTest.scratchDirectory()
            let beatArchive = BeatArchive(directory: dir.appendingPathComponent("beats"))
            let dia = "company.thebrowser.dia"
            for step in 0..<10 {
                try? beatArchive.append(Beat(start: start.addingTimeInterval(TimeInterval(step * 30)),
                                             slices: [BeatSlice(app: dia, seconds: 30, keys: 10, clicks: 1, scrolls: 0)],
                                             presence: .input))
            }
            let evidence = ActivityEvidence(archive: beatArchive)
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: dir, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                                     activityEvidence: evidence, now: { clock.value })

            let first = store.browserBeatClassification(on: start)
            expect(first.byAppAndPurpose[dia]?[AppPurpose.writingAI.rawValue] == 300,
                   "initial browserBeatClassification expected 300s writingAI, got \(first.byAppAndPurpose)", &problems)
            let lookupsAfterFirst = beatArchive.directoryLookups

            for _ in 0..<20 {
                let cached = store.browserBeatClassification(on: start)
                if cached != first { problems.append("cached browserBeatClassification changed unexpectedly"); break }
            }
            expect(beatArchive.directoryLookups == lookupsAfterFirst,
                   "repeated browserBeatClassification calls should hit cache with 0 extra BeatArchive lookups, got +\(beatArchive.directoryLookups - lookupsAfterFirst)",
                   &problems)

            // Appending a new beat invalidates cache via BeatArchive.revision.
            try? beatArchive.append(Beat(start: start.addingTimeInterval(300),
                                         slices: [BeatSlice(app: dia, seconds: 30, keys: 10, clicks: 0, scrolls: 0)],
                                         presence: .input))
            let afterAppend = store.browserBeatClassification(on: start)
            expect(afterAppend.byAppAndPurpose[dia]?[AppPurpose.writingAI.rawValue] == 330,
                   "new beat should invalidate browserBeatClassification cache (expected 330s), got \(afterAppend.byAppAndPurpose)",
                   &problems)

            // Setting a purpose override for Dia makes it non-ambiguous -> invalidates cache immediately.
            store.setAppPurpose(.coding, for: dia)
            let afterOverride = store.browserBeatClassification(on: start)
            expect(afterOverride.isEmpty,
                   "purpose override should invalidate browserBeatClassification cache, got \(afterOverride.byAppAndPurpose)",
                   &problems)
            return problems
        }
    }

    // MARK: - 16. L4: StoryQuietRun.span works for newest-first and oldest-first moments

    private static func storyQuietRunSpanHandlesNewestFirstAndOldestFirst() -> [String] {
        var problems: [String] = []
        let t0 = SelfTest.base
        let m1 = StoryMoment.unrecorded(DateInterval(start: t0.addingTimeInterval(3_600),
                                                     end: t0.addingTimeInterval(5_400)), reason: .unknown)
        let m2 = StoryMoment.appUse(DateInterval(start: t0.addingTimeInterval(5_400),
                                                 end: t0.addingTimeInterval(9_000)), seconds: 3_600)
        let m3 = StoryMoment.unrecorded(DateInterval(start: t0.addingTimeInterval(9_000),
                                                     end: t0.addingTimeInterval(12_600)), reason: .idle)

        let newestFirst = StoryQuietGrouping.run(from: [m3, m2, m1])
        expect(newestFirst.span == DateInterval(start: t0.addingTimeInterval(3_600),
                                                end: t0.addingTimeInterval(12_600)),
               "newest-first StoryQuietRun.span collapsed/wrong: \(String(describing: newestFirst.span))", &problems)

        let oldestFirst = StoryQuietGrouping.run(from: [m1, m2, m3])
        expect(oldestFirst.span == newestFirst.span,
               "oldest-first and newest-first StoryQuietRun.span should match", &problems)
        return problems
    }
}
