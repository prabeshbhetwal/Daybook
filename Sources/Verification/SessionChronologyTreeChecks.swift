import Foundation

/// Regression checks for the Hybrid nested timeline tree:
/// 1. Hop coalescing merges rapid <4m detours into quickHops without losing seconds or crossing breaks/gaps.
/// 2. Mid-session breaks nest strictly inside their enclosing session row without absorbing outer breaks.
/// 3. Category filtering and per-app window summarization stay exact across short and long sessions.
enum SessionChronologyTreeChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("SessionChronologyTree coalesces short hops while preserving breaks, gaps, and exact totals",
         coalescesHopsAndPreservesBarriers),
        ("DayStory nests contained mid-session breaks and keeps outer breaks on the main spine",
         midSessionBreakNesting),
    ]

    private static func purpose(for bundleID: String) -> AppPurpose {
        switch bundleID {
        case "com.google.antigravity", "com.openai.chat": return .coding
        case "company.thebrowser.dia", "com.museapp.muse": return .writingAI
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
        if case .block(let first)? = tree.nodes.first {
            expect(first.purpose == .coding && first.start == t0 && first.end == t3,
                   "first Coding block should span across the coalesced 2m hop", &problems)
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

        // Short live session where all runs are < hopThreshold must NOT collapse to empty.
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

        // Window formatting caps inline at 2 windows + "+N more".
        let w1 = DateInterval(start: t0, end: t0.addingTimeInterval(600))
        let w2 = DateInterval(start: t0.addingTimeInterval(1_200), end: t0.addingTimeInterval(1_800))
        let w3 = DateInterval(start: t0.addingTimeInterval(2_400), end: t0.addingTimeInterval(3_000))
        let label = SessionSpineTreeView.formatWindows([w1, w2, w3])
        expect(label.contains("+1 more"), "3 windows should summarize trailing windows with +1 more, got \(label)", &problems)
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
