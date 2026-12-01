import Foundation

/// Regression checks for the Hybrid nested timeline tree:
/// 1. Hop coalescing merges rapid <4m detours into quickHops without losing seconds or crossing breaks/gaps.
/// 2. Declutter rules: <15m gaps stay silent without inflating worked time, isolated <2m touches mark as
///    brief checks, 5m app-window bridging eliminates log-spam windows, and long days group into chapters.
/// 3. Mid-session breaks nest strictly inside their enclosing session row without absorbing outer breaks.
enum SessionChronologyTreeChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("SessionChronologyTree coalesces short hops while preserving breaks, gaps, and exact totals",
         coalescesHopsAndPreservesBarriers),
        ("SessionChronologyTree declutters short gaps, brief checks, app spans, and long-day chapters",
         decluttersLongDayIntoChapters),
        ("Brief switches group by app without raw switch logs and past-day goals rail drops Today wording",
         groupedBriefSwitchesAndDailyGoalsTitle),
        ("DayStory nests contained mid-session breaks and keeps outer breaks on the main spine",
         midSessionBreakNesting),
    ]

    private static func purpose(for bundleID: String) -> AppPurpose {
        switch bundleID {
        case "com.google.antigravity", "com.openai.chat": return .coding
        case "company.thebrowser.dia", "com.museapp.muse", "com.anthropic.claudefordesktop": return .writingAI
        case "net.whatsapp.WhatsApp": return .communication
        default: return .utility
        }
    }

    private static func coalescesHopsAndPreservesBarriers() -> [String] {
        var problems: [String] = []
        let t0 = SelfTest.base
        let t1 = t0.addingTimeInterval(25 * 60)       // Antigravity 25m
        let t2 = t1.addingTimeInterval(2 * 60)        // WhatsApp 2m (quick hop!)
        let t3 = t2.addingTimeInterval(20 * 60)       // ChatGPT 20m (same Coding -> sandwich merge!)
        let t4 = t3.addingTimeInterval(30 * 60)       // Muse 30m (Writing & AI)
        let breakEnd = t4.addingTimeInterval(15 * 60) // Watching break 15m (hard barrier!)
        let t5 = breakEnd.addingTimeInterval(20 * 60) // Antigravity 20m after break

        let segments = [
            TimelineSegment(id: UUID(), bundleID: "com.google.antigravity", appName: "Antigravity", start: t0, end: t1),
            TimelineSegment(id: UUID(), bundleID: "net.whatsapp.WhatsApp", appName: "WhatsApp", start: t1, end: t2),
            TimelineSegment(id: UUID(), bundleID: "com.openai.chat", appName: "ChatGPT", start: t2, end: t3),
            TimelineSegment(id: UUID(), bundleID: "com.museapp.muse", appName: "Muse", start: t3, end: t4),
            TimelineSegment(id: UUID(), bundleID: "company.thebrowser.dia", appName: "Dia", start: t4, end: breakEnd),
            TimelineSegment(id: UUID(), bundleID: "com.google.antigravity", appName: "Antigravity", start: breakEnd, end: t5),
        ]
        let activity = RecordedActivity(segments: segments, spans: [DateInterval(start: t0, end: t5)])
        let watchBreak = SessionChronologyTree.BreakNode(
            rest: RestEntry(id: UUID(), name: "Watching", start: t4, end: breakEnd),
            receipt: nil)

        let tree = SessionChronologyTree.build(activity: activity,
                                               nestedBreaks: [watchBreak],
                                               purpose: purpose(for:))
        expect(tree.rawBlockCount == 5, "expected 5 raw blocks before coalescing, got \(tree.rawBlockCount)", &problems)
        expect(tree.nodes.count == 4,
               "expected 4 chronological nodes (Coding, Writing & AI, Break, Coding), got \(tree.nodes.count)",
               &problems)
        expect(!tree.usesChapters, "short 4-node session should render flat without chapters", &problems)
        if case .block(let first)? = tree.nodes.first {
            expect(first.purpose == .coding && first.start == t0 && first.end == t3,
                   "first Coding block should span across the coalesced 2m hop", &problems)
            expect(!first.isBriefCheck, "substantial 47m block must not be marked brief check", &problems)
            expect(first.quickHops.count == 1 && first.quickHops[0].bundleID == "net.whatsapp.WhatsApp",
                   "2m WhatsApp detour should be preserved in quickHops", &problems)
            expect(first.apps.map(\.bundleID) == ["com.google.antigravity", "com.openai.chat"],
                   "Coding block should list both primary apps sorted by duration", &problems)
            SelfTest.expectClose(first.activeSeconds, 47 * 60,
                                 "first Coding block should preserve all 47m active seconds", &problems)
        } else {
            problems.append("first node should be a Coding category block")
        }
        if tree.nodes.count == 4 {
            if case .block(let writing) = tree.nodes[1] {
                expect(writing.purpose == .writingAI, "second node should be Writing & AI", &problems)
            } else { problems.append("second node should be Writing & AI block") }
            if case .breakNode(let brk) = tree.nodes[2] {
                expect(brk.rest.id == watchBreak.rest.id, "third node should be the Watching break", &problems)
            } else { problems.append("third node should be the break node") }
            if case .block(let after) = tree.nodes[3] {
                expect(after.purpose == .coding && after.start == breakEnd && after.end == t5,
                       "Coding block after break must not merge across the break barrier", &problems)
            } else { problems.append("fourth node should be Coding after break") }
        }

        // Category totals never lose hop seconds, and exclude time covered by the Watching break.
        let totalFromCategories = tree.totalActiveSeconds
        SelfTest.expectClose(totalFromCategories, (25 + 2 + 20 + 30 + 20) * 60,
                             "category totals should equal all non-break foreground seconds", &problems)
        expect(tree.filteredNodes(by: .purpose(.coding)).count == 2,
               "Coding filter should match both chronological Coding blocks", &problems)
        expect(tree.filteredNodes(by: .breaks).count == 1,
               "Breaks filter should match the nested break", &problems)

        // Short live session where all runs are < hopThreshold must NOT collapse to empty or brief check.
        let shortEnd = t0.addingTimeInterval(120)
        let shortAct = RecordedActivity(
            segments: [
                TimelineSegment(id: UUID(), bundleID: "com.google.antigravity", appName: "Antigravity",
                                start: t0, end: t0.addingTimeInterval(70)),
                TimelineSegment(id: UUID(), bundleID: "com.museapp.muse", appName: "Muse",
                                start: t0.addingTimeInterval(70), end: shortEnd),
            ],
            spans: [DateInterval(start: t0, end: shortEnd)])
        let shortTree = SessionChronologyTree.build(activity: shortAct, purpose: purpose(for:))
        expect(shortTree.nodes.count == 2,
               "short session under hopThreshold should keep its blocks unmerged, got \(shortTree.nodes.count)",
               &problems)
        if case .block(let b)? = shortTree.nodes.first {
            expect(!b.isBriefCheck, "tiny live session should not demote its only blocks to brief checks", &problems)
        }

        // Human-readable span & window formatting.
        let sameMin = SessionSpineTreeView.formatSpan(t0, t0.addingTimeInterval(25))
        expect(!sameMin.contains("–"), "same-minute touch should collapse instead of repeating time, got \(sameMin)", &problems)
        let w1 = DateInterval(start: t0, end: t0.addingTimeInterval(600))
        let w2 = DateInterval(start: t0.addingTimeInterval(1_200), end: t0.addingTimeInterval(1_800))
        let w3 = DateInterval(start: t0.addingTimeInterval(2_400), end: t0.addingTimeInterval(3_000))
        let twoLabel = SessionSpineTreeView.formatWindows([w1, w2])
        expect(twoLabel.contains(", "), "2 windows should join cleanly with a comma, got \(twoLabel)", &problems)
        let threeLabel = SessionSpineTreeView.formatWindows([w1, w2, w3])
        expect(threeLabel.contains("3 stretches"),
               "3+ windows should summarize span with stretch count instead of log spam, got \(threeLabel)", &problems)
        return problems
    }

    private static func decluttersLongDayIntoChapters() -> [String] {
        var problems: [String] = []
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dayStart = utc.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 0, minute: 0))!
        func at(_ hour: Int, _ minute: Int, second: Int = 0) -> Date {
            dayStart.addingTimeInterval(TimeInterval(hour * 3_600 + minute * 60 + second))
        }

        // Reproduces Fri 27 Nov clutter patterns:
        // - Late night Coding interrupted by 5m & 10m pauses + a 7s blip (must merge into 1 clean block!)
        // - 4h 10m away gap (chapter boundary!)
        // - Morning alternating Writing & Coding
        // - 3h 42m away gap (chapter boundary!)
        // - Afternoon Writing with 4m/5m pauses + isolated 1m brief check between 20m & 18m gaps
        // - Evening rapid back-and-forth Dia <-> Claude every 90s (must merge to 1 window per app!)
        var segs: [TimelineSegment] = [
            // Late night: 04:14–04:15 (1m), 5m gap, 04:20–04:27 (7m), 10m gap, 04:37–04:37:07 (7s)
            TimelineSegment(id: UUID(), bundleID: "com.google.antigravity", appName: "Antigravity", start: at(4, 14), end: at(4, 15)),
            TimelineSegment(id: UUID(), bundleID: "com.google.antigravity", appName: "Antigravity", start: at(4, 20), end: at(4, 27)),
            TimelineSegment(id: UUID(), bundleID: "com.google.antigravity", appName: "Antigravity", start: at(4, 37), end: at(4, 37, second: 7)),
            // 4h 10m gap -> Morning: 08:48–08:56 Writing, 08:56–09:06 Coding, 09:06–09:15 Writing
            TimelineSegment(id: UUID(), bundleID: "company.thebrowser.dia", appName: "Dia", start: at(8, 48), end: at(8, 56)),
            TimelineSegment(id: UUID(), bundleID: "com.google.antigravity", appName: "Antigravity", start: at(8, 56), end: at(9, 6)),
            TimelineSegment(id: UUID(), bundleID: "company.thebrowser.dia", appName: "Dia", start: at(9, 6), end: at(9, 15)),
            // 3h 42m gap -> Afternoon: 12:57–13:25 Writing, 5m gap, 13:30–14:10 Writing, 20m gap,
            // 14:30–14:31 (1m isolated brief check!), 18m gap, 14:49–15:25 Writing, 15:25–15:40 Chat
            TimelineSegment(id: UUID(), bundleID: "company.thebrowser.dia", appName: "Dia", start: at(12, 57), end: at(13, 25)),
            TimelineSegment(id: UUID(), bundleID: "company.thebrowser.dia", appName: "Dia", start: at(13, 30), end: at(14, 10)),
            TimelineSegment(id: UUID(), bundleID: "company.thebrowser.dia", appName: "Dia", start: at(14, 30), end: at(14, 31)),
            TimelineSegment(id: UUID(), bundleID: "company.thebrowser.dia", appName: "Dia", start: at(14, 49), end: at(15, 25)),
            TimelineSegment(id: UUID(), bundleID: "net.whatsapp.WhatsApp", appName: "WhatsApp", start: at(15, 25), end: at(15, 40)),
            // 45m gap -> Evening: 16:25? Make it 18:00–18:30 rapid back-and-forth Dia <-> Claude every 90s
        ]
        var cursor = at(18, 0)
        for step in 0..<16 {
            let next = cursor.addingTimeInterval(90)
            let isDia = step % 2 == 0
            segs.append(TimelineSegment(id: UUID(),
                                        bundleID: isDia ? "company.thebrowser.dia" : "com.anthropic.claudefordesktop",
                                        appName: isDia ? "Dia" : "Claude",
                                        start: cursor, end: next))
            cursor = next
        }
        segs.append(TimelineSegment(id: UUID(), bundleID: "com.google.antigravity", appName: "Antigravity",
                                    start: cursor, end: cursor.addingTimeInterval(20 * 60)))

        let activity = RecordedActivity(segments: segs, spans: [DateInterval(start: at(4, 14), end: at(19, 0))])
        let tree = SessionChronologyTree.build(activity: activity, purpose: purpose(for:), calendar: utc)

        // 1. Short <15m pauses bridged without inflating active seconds.
        let lateNightActive: TimeInterval = 487
        let morningActive: TimeInterval = 27 * 60
        let afternoonActive: TimeInterval = 120 * 60
        let eveningActive: TimeInterval = 1_440 + 1_200
        let expectedActive: TimeInterval = lateNightActive + morningActive + afternoonActive + eveningActive
        SelfTest.expectClose(tree.totalActiveSeconds, expectedActive,
                             "bridging <15m gaps must never count gap time as active seconds", &problems)

        // 2. Late night 1m + (5m gap) + 7m + (10m gap) + 7s collapsed into ONE single Coding block.
        expect(tree.usesChapters, "dense multi-part day should activate collapsible chapters", &problems)
        let chapters = tree.chapters
        expect(chapters.map(\.title) == ["Late night", "Morning", "Afternoon", "Evening"],
               "expected 4 natural chapters, got \(chapters.map(\.title))", &problems)
        if let lateNight = chapters.first {
            expect(lateNight.blockCount == 1,
                   "Late night 1m + 7m + 7s across 5m/10m gaps should coalesce into 1 block, got \(lateNight.blockCount)",
                   &problems)
            SelfTest.expectClose(lateNight.activeSeconds, 487,
                                 "Late night active time should stay exactly 487s (gaps excluded)", &problems)
        }

        // 3. Isolated 1m touch between 20m and 18m gaps is flagged as a quiet brief check.
        let briefChecks = tree.nodes.compactMap { node -> SessionChronologyTree.CategoryBlock? in
            if case .block(let b) = node, b.isBriefCheck { return b }
            return nil
        }
        expect(briefChecks.count == 1 && briefChecks[0].activeSeconds == 60,
               "expected 1 isolated 1m brief check, got \(briefChecks.count)", &problems)

        // 4. Evening rapid Dia <-> Claude switches merge into 1 clean window per app (5m bridge).
        if let evening = chapters.last,
           case .block(let writing)? = evening.nodes.first {
            expect(writing.apps.count == 2, "Evening Writing block should list Dia and Claude", &problems)
            for app in writing.apps {
                expect(app.windows.count == 1 && app.visitCount == 8,
                       "\(app.appName) should merge 8 back-and-forth touches into 1 clean window, got \(app.windows.count) windows / \(app.visitCount) visits",
                       &problems)
            }
        } else {
            problems.append("Evening chapter should start with the Writing & AI block")
        }

        // 5. History keeps chapters collapsed by default; Today opens the latest chapter.
        let historyState = SessionTreeState()
        historyState.seedIfNeeded(tree: tree, isHistory: true)
        expect(historyState.expandedChapterIDs.isEmpty,
               "History should start long-day chapters collapsed", &problems)

        let todayState = SessionTreeState()
        todayState.seedIfNeeded(tree: tree, isHistory: false)
        expect(todayState.expandedChapterIDs == Set([chapters.last?.id ?? ""]),
               "Today should auto-open only the latest chapter", &problems)

        return problems
    }

    private static func groupedBriefSwitchesAndDailyGoalsTitle() -> [String] {
        var problems: [String] = []
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = utc.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 0, minute: 51))!

        // Reproduces Writing & AI (Dia) with 7 short Coding switches (T3 Code) plus
        // two utility glances (RestInPID 13s, Vorssaint 6s): must collapse into 3
        // grouped briefSwitchApps instead of 9 raw rows.
        var segs: [TimelineSegment] = []
        var cursor = start
        func add(_ bundle: String, _ name: String, _ seconds: TimeInterval) {
            let next = cursor.addingTimeInterval(seconds)
            segs.append(TimelineSegment(id: UUID(), bundleID: bundle, appName: name, start: cursor, end: next))
            cursor = next
        }
        add("company.thebrowser.dia", "Dia", 420)
        add("com.google.antigravity", "T3 Code (Nightly)", 8)
        add("company.thebrowser.dia", "Dia", 50)
        add("com.google.antigravity", "T3 Code (Nightly)", 11)
        add("com.example.vorssaint", "Vorssaint", 6)
        add("com.example.restinpid", "RestInPID", 13)
        add("company.thebrowser.dia", "Dia", 500)
        add("com.google.antigravity", "T3 Code (Nightly)", 75)
        add("company.thebrowser.dia", "Dia", 600)
        add("com.google.antigravity", "T3 Code (Nightly)", 17)
        add("company.thebrowser.dia", "Dia", 30)
        add("com.google.antigravity", "T3 Code (Nightly)", 120)
        add("company.thebrowser.dia", "Dia", 180)
        add("com.google.antigravity", "T3 Code (Nightly)", 60)
        add("company.thebrowser.dia", "Dia", 90)
        add("com.google.antigravity", "T3 Code (Nightly)", 39)
        add("company.thebrowser.dia", "Dia", 300)

        let activity = RecordedActivity(segments: segs, spans: [DateInterval(start: start, end: cursor)])
        let tree = SessionChronologyTree.build(activity: activity, purpose: purpose(for:), calendar: utc)
        expect(tree.nodes.count == 1, "block with brief switches should stay 1 Writing & AI node, got \(tree.nodes.count)", &problems)
        if case .block(let block)? = tree.nodes.first {
            expect(block.leadAppSummary == "Dia", "collapsed block should surface primary app Dia, got \(block.leadAppSummary)", &problems)
            expect(block.briefSwitchApps.count == 3,
                   "9 raw brief switches across 3 apps should group to 3 rows, got \(block.briefSwitchApps.count)", &problems)
            if let t3 = block.briefSwitchApps.first {
                expect(t3.appName == "T3 Code (Nightly)" && t3.visitCount == 7,
                       "T3 Code should group 7 switches into 1 row, got \(t3.appName) (\(t3.visitCount))", &problems)
                let expectedT3: TimeInterval = 330
                SelfTest.expectClose(t3.seconds, expectedT3, "grouped T3 Code seconds should stay exact", &problems)
                let timing = SessionSpineTreeView.formatBriefSwitchTiming(t3)
                expect(timing.hasPrefix("7 switches · "), "multi-switch app should show switch count, got \(timing)", &problems)
            }
            let preview = SessionSpineTreeView.formatBriefSwitchPreview(block.briefSwitchApps)
            expect(preview.contains("T3 Code (Nightly)") && preview.contains("RestInPID") && preview.contains("Vorssaint"),
                   "brief-switch preview should name all 3 apps, got \(preview)", &problems)
            expect(!preview.lowercased().contains("hop"), "UI copy must not use unexplained 'hop' jargon", &problems)
        } else {
            problems.append("expected a single Writing & AI category block")
        }

        // Partition folds trailing <30s glances only when >5 other apps were touched.
        let manyApps: [SessionChronologyTree.AppSummary] = [
            .init(bundleID: "a", appName: "A", purpose: .coding, seconds: 120, windows: [], visitCount: 2, firstStart: start),
            .init(bundleID: "b", appName: "B", purpose: .coding, seconds: 90, windows: [], visitCount: 1, firstStart: start),
            .init(bundleID: "c", appName: "C", purpose: .utility, seconds: 60, windows: [], visitCount: 1, firstStart: start),
            .init(bundleID: "d", appName: "D", purpose: .utility, seconds: 45, windows: [], visitCount: 1, firstStart: start),
            .init(bundleID: "e", appName: "E", purpose: .utility, seconds: 15, windows: [], visitCount: 1, firstStart: start),
            .init(bundleID: "f", appName: "F", purpose: .utility, seconds: 8, windows: [], visitCount: 1, firstStart: start),
        ]
        let part = SessionSpineTreeView.partitionBriefSwitches(manyApps)
        expect(part.primary.count == 4 && part.foldedGlances.count == 2,
               "expected 4 substantial + 2 folded <30s glances, got \(part.primary.count) / \(part.foldedGlances.count)", &problems)

        // Sidebar goals heading: "Today's goals" only for today, "Daily goals" for past dates.
        expect(StoryRail.goalsTileTitle(isToday: true) == "Today's goals",
               "today should keep 'Today's goals' heading", &problems)
        expect(StoryRail.goalsTileTitle(isToday: false) == "Daily goals",
               "past days in History should show 'Daily goals', not 'Today's goals'", &problems)
        let pastDay = utc.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 12, minute: 0))!
        let pastHeading = StoryRail.goalsEquationHeading(for: pastDay, isToday: false,
                                                         calendar: utc, locale: Locale(identifier: "en_GB"))
        expect(pastHeading != "Today" && pastHeading.contains("27"),
               "past-day goals help heading should name the date instead of 'Today', got \(pastHeading)", &problems)
        expect(StoryRail.goalsEquationHeading(for: pastDay, isToday: true, calendar: utc) == "Today",
               "today's goals help heading should say 'Today'", &problems)
        return problems
    }

    private static func midSessionBreakNesting() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-tree-nest-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["defaults setup failed"] }
            let directory = SelfTest.scratchDirectory()
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer {
                MemoryDefaults.remove(named: suite)
                try? FileManager.default.removeItem(at: directory)
            }
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                       archive: SessionArchive(directory: directory),
                                       now: { clock.value })
            let store = SessionStore(engine: engine, now: { clock.value })

            let start = SelfTest.base
            let end = start.addingTimeInterval(4 * 3_600)
            let session = DaySession(id: UUID(), threadID: UUID(), name: "Working on Daybook",
                                     workType: .deepWork, start: start, end: end, worked: 3 * 3_600,
                                     stretches: 1, spans: [DateInterval(start: start, end: end)],
                                     recordIDs: [UUID()], isRunning: false)
            let insideBreak = RestEntry(id: UUID(), name: "Watching",
                                        start: start.addingTimeInterval(2 * 3_600),
                                        end: start.addingTimeInterval(2 * 3_600 + 1_200))
            let outsideBreak = RestEntry(id: UUID(), name: "Lunch",
                                         start: end,
                                         end: end.addingTimeInterval(3_600))
            let rows: [StoryTimelineRow] = [
                .item(.moment(.entry(.rest(outsideBreak)))),
                .item(.moment(.entry(.rest(insideBreak)))),
                .item(.moment(.entry(.session(session)))),
            ]
            let result = DayStory.nestingMidSessionBreaks(rows, store: store)
            let sessionKey = StoryMoment.entry(.session(session)).id
            expect(result.rows.count == 2,
                   "contained break should fold into parent session while outside break remains on spine",
                   &problems)
            expect(result.breaksBySessionKey[sessionKey]?.map(\.rest.id) == [insideBreak.id],
                   "only the strictly contained Watching break should nest under the session", &problems)
            return problems
        }
    }
}
