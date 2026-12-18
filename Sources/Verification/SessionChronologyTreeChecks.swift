import Foundation

/// Regression checks for the Hybrid nested timeline tree:
/// 1. Trivial glance folding (<60s total AND <=2 visits, <=25% non-primary cap) preserves breaks, gaps, and exact totals.
/// 2. Declutter rules: <15m gaps stay silent without inflating worked time, isolated <2m touches mark as
///    brief checks, 5m app-window bridging eliminates log-spam windows, and long days group into chapters.
/// 3. Interleaved multi-app work (e.g. WhatsApp 6m + ChatGPT 11x 3m + Dia 3x 2m + Antigravity 3x 42s + Finder 6s)
///    produces peer category blocks instead of hiding active work under brief switches, folding only stray glances.
/// 4. Mid-session breaks nest strictly inside their enclosing session row without absorbing outer breaks.
enum SessionChronologyTreeChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Timeline timing follows the pointer immediately, independently of delayed explanations", timingTips),
        ("SessionChronologyTree folds trivial glances while preserving breaks, gaps, and exact totals",
         coalescesHopsAndPreservesBarriers),
        ("SessionChronologyTree declutters short gaps, brief checks, app spans, and long-day chapters",
         decluttersLongDayIntoChapters),
        ("Interleaved work stays peer categories, trivial glances fold, and past-day goals rail drops Today wording",
         groupedBriefSwitchesAndDailyGoalsTitle),
        ("DayStory nests contained mid-session breaks and keeps outer breaks on the main spine",
         midSessionBreakNesting),
    ]

    private static func timingTips() -> [String] {
        var problems: [String] = []
        let sizes = MainActor.assumeIsolated { TimingBar.widths([900, 1, 1], space: 100, minimum: 2) }
        expect(abs(sizes.reduce(0, +) - 100) < 0.001 && sizes.allSatisfy { $0 > 0 },
               "Tiny categories pushed a pointer target out of bounds", &problems)
        let tips = TipCenter()
        tips.enter("explanation")
        tips.enter("coding", immediately: true)
        expect(tips.active == "coding", "A category waited for a help delay", &problems)
        tips.enter("app", immediately: true)
        tips.leave("coding")
        expect(tips.active == "app", "Leaving the last segment hid the new timing", &problems)
        tips.leave("app")
        expect(tips.active == nil, "A timing stayed visible after exit", &problems)
        tips.active = "about:Goals"
        tips.enter("coding", immediately: true)
        expect(tips.active == "about:Goals", "Hovering closed an info panel", &problems)
        expect(ProjectedDayStoryColumn.measurementTitle(isToday: true) == "How Daybook measures today"
               && ProjectedDayStoryColumn.measurementTitle(isToday: false) == "How this day was measured",
               "The measurement disclosure used the wrong tense", &problems)
        return problems
    }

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
        let t2 = t1.addingTimeInterval(40)            // WhatsApp 40s (1 visit < 60s -> trivial glance!)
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
                   "first Coding block should span across the folded 40s glance", &problems)
            expect(!first.isBriefCheck && !first.isPeerBlock,
                   "substantial 45m sequential block must not be marked brief check or peer", &problems)
            expect(first.quickHops.count == 1 && first.quickHops[0].bundleID == "net.whatsapp.WhatsApp",
                   "40s WhatsApp glance should be preserved in quickHops", &problems)
            expect(first.apps.map(\.bundleID) == ["com.google.antigravity", "com.openai.chat"],
                   "Coding block should list both primary apps sorted by duration", &problems)
            SelfTest.expectClose(first.activeSeconds, 45 * 60 + 40,
                                 "first Coding block should preserve all 45m 40s active seconds", &problems)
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

        // Category totals never lose glance seconds, and exclude time covered by the Watching break.
        let totalFromCategories = tree.totalActiveSeconds
        SelfTest.expectClose(totalFromCategories, (25 + 20 + 30 + 20) * 60 + 40,
                             "category totals should equal all non-break foreground seconds", &problems)
        expect(tree.filteredNodes(by: .purpose(.coding)).count == 2,
               "Coding filter should match both chronological Coding blocks", &problems)
        expect(tree.filteredNodes(by: .purpose(.communication)).count == 1,
               "Communication filter should also match the block carrying the folded WhatsApp glance", &problems)
        expect(tree.filteredNodes(by: .breaks).count == 1,
               "Breaks filter should match the nested break", &problems)

        // Short live session where non-primary would exceed the 25% cap must keep both blocks separate.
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
               "short session exceeding 25% non-primary share should keep both blocks unmerged, got \(shortTree.nodes.count)",
               &problems)
        if case .block(let b)? = shortTree.nodes.first {
            expect(!b.isBriefCheck, "tiny live session should not demote its only blocks to brief checks", &problems)
        }

        let later = shortEnd.addingTimeInterval(9)
        let growing = RecordedActivity(segments: [
            TimelineSegment(id: UUID(), bundleID: "com.google.antigravity", appName: "Antigravity",
                            start: t0, end: t0.addingTimeInterval(70)),
            TimelineSegment(id: UUID(), bundleID: "com.museapp.muse", appName: "Muse",
                            start: t0.addingTimeInterval(70), end: later)
        ], spans: [DateInterval(start: t0, end: later)])
        let updated = SessionChronologyTree.build(activity: growing, purpose: purpose(for:))
        expect(updated.nodes.last?.id == shortTree.nodes.last?.id && updated.totalActiveSeconds == 129,
               "A live duration update replaced the hovered app branch", &problems)
        let recategorised = SessionChronologyTree.build(activity: growing, purpose: { _ in .coding })
        expect(recategorised.categories.count == 1 && recategorised.categories.first?.seconds == 129,
               "Reassigning an app left time in the original segment", &problems)

        let state = SessionTreeState()
        state.seedIfNeeded(tree: shortTree, isHistory: false)
        state.reconcile(shortTree, choices: [:])
        state.expandedBlockIDs = []
        state.reconcile(updated, choices: ["other.app": "coding"])
        expect(state.expandedBlockIDs.isEmpty, "An unrelated assignment reopened a collapsed branch", &problems)
        state.filter = .purpose(.coding)
        let reassigned = SessionChronologyTree.build(activity: growing, purpose: {
            $0 == "com.museapp.muse" ? .design : .coding
        })
        state.reconcile(reassigned, choices: ["com.museapp.muse": "design"])
        expect(state.filter == .purpose(.coding),
               "Moving Muse between other categories cleared the Coding filter", &problems)
        state.filter = .purpose(.design)
        state.expandedBlockIDs = ["obsolete"]
        state.expandedSwitchBlockIDs = ["obsolete"]
        let moved = ["com.museapp.muse": "coding"]
        state.reconcile(recategorised, choices: moved)
        expect(state.filter == .all && state.expandedBlockIDs == Set(recategorised.nodes.map(\.id))
               && state.expandedSwitchBlockIDs.isEmpty,
               "Reassigning Muse hid its destination or kept stale disclosures", &problems)
        state.expandedBlockIDs = []
        state.reconcile(recategorised, choices: moved)
        expect(state.expandedBlockIDs.isEmpty, "A redraw overrode a manual collapse", &problems)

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
        let start = utc.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 20, minute: 12))!

        // 1. Reproduces the 8:12 pm regression: WhatsApp (6m) interleaved with
        //    ChatGPT (11 switches, 3m), Dia (3 switches, 2m), Antigravity (3 switches, 42s),
        //    and a single 6s Finder glance. Active coding & AI apps must render as peer
        //    CategoryBlocks rather than hiding under Chat & email -> Brief switches.
        var eveningSegs: [TimelineSegment] = []
        var cursor = start
        func addEvening(_ bundle: String, _ name: String, _ seconds: TimeInterval) {
            let next = cursor.addingTimeInterval(seconds)
            eveningSegs.append(TimelineSegment(id: UUID(), bundleID: bundle, appName: name, start: cursor, end: next))
            cursor = next
        }
        addEvening("com.apple.finder", "Finder", 6)                     // 1 visit, 6s -> trivial glance
        addEvening("net.whatsapp.WhatsApp", "WhatsApp", 54)
        addEvening("com.openai.chat", "ChatGPT", 15)                    // 1
        addEvening("company.thebrowser.dia", "Dia", 40)                 // 1
        addEvening("com.openai.chat", "ChatGPT", 15)                    // 2
        addEvening("net.whatsapp.WhatsApp", "WhatsApp", 75)
        addEvening("com.openai.chat", "ChatGPT", 20)                    // 3
        addEvening("com.google.antigravity", "Antigravity", 14)         // 1
        addEvening("net.whatsapp.WhatsApp", "WhatsApp", 50)
        addEvening("com.openai.chat", "ChatGPT", 15)                    // 4
        addEvening("company.thebrowser.dia", "Dia", 40)                 // 2
        addEvening("com.openai.chat", "ChatGPT", 15)                    // 5
        addEvening("net.whatsapp.WhatsApp", "WhatsApp", 60)
        addEvening("com.openai.chat", "ChatGPT", 20)                    // 6
        addEvening("com.google.antigravity", "Antigravity", 14)         // 2
        addEvening("net.whatsapp.WhatsApp", "WhatsApp", 45)
        addEvening("com.openai.chat", "ChatGPT", 15)                    // 7
        addEvening("company.thebrowser.dia", "Dia", 40)                 // 3
        addEvening("com.openai.chat", "ChatGPT", 15)                    // 8
        addEvening("net.whatsapp.WhatsApp", "WhatsApp", 40)
        addEvening("com.openai.chat", "ChatGPT", 15)                    // 9
        addEvening("com.google.antigravity", "Antigravity", 14)         // 3
        addEvening("net.whatsapp.WhatsApp", "WhatsApp", 20)
        addEvening("com.openai.chat", "ChatGPT", 15)                    // 10
        addEvening("net.whatsapp.WhatsApp", "WhatsApp", 16)
        addEvening("com.openai.chat", "ChatGPT", 20)                    // 11 (total 180s)

        let eveningActivity = RecordedActivity(segments: eveningSegs, spans: [DateInterval(start: start, end: cursor)])
        let eveningTree = SessionChronologyTree.build(activity: eveningActivity, purpose: purpose(for:), calendar: utc)
        let eveningBlocks = eveningTree.nodes.compactMap { node -> SessionChronologyTree.CategoryBlock? in
            if case .block(let block) = node { return block }
            return nil
        }
        expect(eveningBlocks.count == 3,
               "8:12 pm interleaved work should yield 3 peer category blocks (Chat & email, Coding, Writing & AI), got \(eveningBlocks.count)",
               &problems)
        expect(eveningBlocks.map(\.purpose) == [.communication, .coding, .writingAI],
               "peer blocks should sort largest first, got \(eveningBlocks.map(\.purpose))", &problems)
        expect(eveningBlocks.allSatisfy { $0.isPeerBlock && !$0.isBriefCheck },
               "peer blocks must be marked isPeerBlock and never demoted to brief check", &problems)
        if eveningBlocks.count == 3 {
            let chat = eveningBlocks[0]
            let coding = eveningBlocks[1]
            let writing = eveningBlocks[2]
            expect(chat.apps.map(\.appName) == ["WhatsApp"],
                   "Chat & email peer should list WhatsApp, got \(chat.apps.map(\.appName))", &problems)
            expect(chat.briefSwitchApps.map(\.appName) == ["Finder"],
                   "only the 6s Finder stray glance should fold under briefSwitchApps, got \(chat.briefSwitchApps.map(\.appName))",
                   &problems)
            expect(coding.apps.map(\.appName) == ["ChatGPT", "Antigravity"],
                   "Coding peer should list ChatGPT and Antigravity, got \(coding.apps.map(\.appName))", &problems)
            if let chatGPT = coding.apps.first {
                expect(chatGPT.visitCount == 11,
                       "ChatGPT should retain all 11 switches, got \(chatGPT.visitCount)", &problems)
                SelfTest.expectClose(chatGPT.seconds, 180, "ChatGPT seconds should remain 180s", &problems)
            }
            if coding.apps.count > 1 {
                expect(coding.apps[1].visitCount == 3,
                       "Antigravity should retain all 3 switches, got \(coding.apps[1].visitCount)", &problems)
                SelfTest.expectClose(coding.apps[1].seconds, 42, "Antigravity seconds should remain 42s", &problems)
            }
            expect(writing.apps.map(\.appName) == ["Dia"] && writing.apps.first?.visitCount == 3,
                   "Writing & AI peer should list Dia (3 visits), got \(writing.apps.map(\.appName))", &problems)
        }
        SelfTest.expectClose(eveningTree.totalActiveSeconds, 360 + 180 + 120 + 42 + 6,
                             "8:12 pm total active seconds must remain exact (708s)", &problems)
        expect(eveningTree.filteredNodes(by: .purpose(.utility)).count == 1,
               "Utility filter should find the peer block holding the folded Finder glance", &problems)

        let peerState = SessionTreeState()
        peerState.seedIfNeeded(tree: eveningTree, isHistory: false)
        expect(peerState.expandedBlockIDs == Set(eveningBlocks.map(\.id)),
               "flat interleaved session should open all 3 peer blocks by default", &problems)

        // 2. Interleaved Dia (36m) + T3 Code (7 switches, 5m 30s) + two utility glances (13s, 6s):
        //    T3 Code stays a peer Coding block, while ONLY RestInPID & Vorssaint fold as glances.
        let lateStart = utc.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 0, minute: 51))!
        var segs: [TimelineSegment] = []
        cursor = lateStart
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

        let activity = RecordedActivity(segments: segs, spans: [DateInterval(start: lateStart, end: cursor)])
        let tree = SessionChronologyTree.build(activity: activity, purpose: purpose(for:), calendar: utc)
        let peerBlocks = tree.nodes.compactMap { node -> SessionChronologyTree.CategoryBlock? in
            if case .block(let block) = node { return block }
            return nil
        }
        expect(peerBlocks.count == 2,
               "interleaved Dia + 7-switch T3 Code should stay 2 peer category blocks, got \(peerBlocks.count)",
               &problems)
        if peerBlocks.count == 2 {
            let writing = peerBlocks[0]
            let coding = peerBlocks[1]
            expect(writing.purpose == .writingAI && writing.leadAppSummary == "Dia",
                   "first peer block should be Writing & AI (Dia), got \(writing.purpose) / \(writing.leadAppSummary)",
                   &problems)
            expect(writing.briefSwitchApps.map(\.appName) == ["RestInPID", "Vorssaint"],
                   "only trivial utility glances should fold under Writing & AI, got \(writing.briefSwitchApps.map(\.appName))",
                   &problems)
            expect(coding.purpose == .coding && coding.apps.first?.appName == "T3 Code (Nightly)",
                   "7-switch T3 Code (5m 30s) must be promoted to a peer Coding block", &problems)
            if let t3 = coding.apps.first {
                expect(t3.visitCount == 7,
                       "T3 Code should group 7 switches into 1 row, got \(t3.appName) (\(t3.visitCount))", &problems)
                SelfTest.expectClose(t3.seconds, 330, "grouped T3 Code seconds should stay exact", &problems)
                let timing = SessionSpineTreeView.formatAppTiming(t3)
                expect(timing.hasPrefix("7 switches · "), "multi-switch app should show switch count, got \(timing)", &problems)
            }
            for glance in writing.briefSwitchApps {
                let timing = SessionSpineTreeView.formatAppTiming(glance)
                let end = glance.firstStart.addingTimeInterval(glance.seconds)
                expect(timing == SessionSpineTreeView.formatSpan(glance.firstStart, end),
                       "a quick glance lost its recorded visit times", &problems)
            }
            let preview = SessionSpineTreeView.formatBriefSwitchPreview(writing.briefSwitchApps)
            expect(preview.contains("RestInPID") && preview.contains("Vorssaint"),
                   "quick-glance preview should name both utility glances, got \(preview)", &problems)
            expect(!preview.lowercased().contains("hop"), "UI copy must not use unexplained 'hop' jargon", &problems)
        }

        // 3. 25% non-primary cap guard: ChatGPT 2m + WhatsApp 51s + Muse 10s folds only Muse 10s
        //    and keeps WhatsApp 51s (> 25% of 120s) visible as its own peer block.
        let capStart = start.addingTimeInterval(3_600)
        let capAct = RecordedActivity(
            segments: [
                TimelineSegment(id: UUID(), bundleID: "com.openai.chat", appName: "ChatGPT",
                                start: capStart, end: capStart.addingTimeInterval(120)),
                TimelineSegment(id: UUID(), bundleID: "net.whatsapp.WhatsApp", appName: "WhatsApp",
                                start: capStart.addingTimeInterval(120), end: capStart.addingTimeInterval(171)),
                TimelineSegment(id: UUID(), bundleID: "com.museapp.muse", appName: "Muse",
                                start: capStart.addingTimeInterval(171), end: capStart.addingTimeInterval(181)),
            ],
            spans: [DateInterval(start: capStart, end: capStart.addingTimeInterval(181))])
        let capTree = SessionChronologyTree.build(activity: capAct, purpose: purpose(for:), calendar: utc)
        let capBlocks = capTree.nodes.compactMap { node -> SessionChronologyTree.CategoryBlock? in
            if case .block(let block) = node { return block }
            return nil
        }
        expect(capBlocks.map(\.purpose) == [.coding, .communication],
               "WhatsApp 51s (>25% of 120s) must stay visible while Muse 10s folds, got \(capBlocks.map(\.purpose))",
               &problems)
        expect(capBlocks.first?.briefSwitchApps.map(\.appName) == ["Muse"],
               "Muse 10s should fold cleanly into Coding's quick glance", &problems)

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

        // The core supplies apps by descending duration. Every app must
        // remain reachable, including ties and a single overflow item.
        for seconds in [[50, 45, 40, 35, 30], [50, 45, 40, 35, 30, 30],
                        [50, 45, 40, 35, 30, 30, 24, 6], [20, 19, 18, 17, 16, 15]] {
            let apps = seconds.enumerated().map { index, duration in
                SessionChronologyTree.AppSummary(bundleID: "test.\(index)", appName: "App \(index)",
                    purpose: .utility, seconds: Double(duration), windows: [], visitCount: 1, firstStart: start)
            }
            let split = SessionSpineTreeView.partitionBriefSwitches(apps)
            expect(split.primary.count == 5 && split.primary + split.foldedGlances == apps,
                   "Quick glances changed the order, lost an app or exceeded five rows for \(seconds)", &problems)
        }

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
