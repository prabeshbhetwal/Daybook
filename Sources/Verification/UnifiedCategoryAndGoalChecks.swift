import Combine
import Foundation

/// End-to-end verification of Daybook's unified category taxonomy, goal credit,
/// browser-beat limit accounting, auto-session category alignment, privacy-safe
/// co-usage learning, and AI trigger relaxation.
enum UnifiedCategoryAndGoalChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Coding apps inside Deep work credit a Coding category goal, deduplicate explicit sessions, and never exceed the ring",
         codingAppsInsideDeepWorkCreditCodingCategoryGoal),
        ("Enabled activity rules credit their custom category goal inside Deep work without double counting",
         enabledActivityRuleAppsCreditCategoryGoal),
        ("DailyGoalsPanel deduplicates overlapping Coding category and activity target choices",
         dailyGoalsPanelDeduplicatesCoding),
        ("Unified goal rows match StoryRail figures and deduplicate overlapping targets for PopoverGoalsCard",
         unifiedGoalRowsMatchAndDeduplicate),
        ("Beats-classified active Dia time keeps Entertainment limits judged while passive Dia time counts as media",
         beatsClassifiedBrowserPreventsFalseEntertainmentUnjudged),
        ("WhatsApp desktop bundle identifiers map to Chat & email",
         whatsAppMapsToCommunication),
        ("Editing purpose overrides in Settings notifies SessionStore and invalidates goal caches immediately",
         settingsPurposeOverrideRedrawsStore),
        ("AutoSessionDetector starts under a matching user category when present and falls back under built-ins",
         autoSessionDetectorUsesMatchingStartableCategory),
        ("AppCategoryLearner learns co-usage patterns, honors confirmed corrections, and preserves strict precedence",
         appCategoryLearnerPrecedenceAndSuggestions),
        ("AITrigger asks about clear Deep work sessions when custom focus categories exist, not under default built-ins",
         aiTriggerAsksForClearDeepWorkWhenCustomFocusCategoriesExist),
    ]

    private static func codingAppsInsideDeepWorkCreditCodingCategoryGoal() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let start = SelfTest.anchoredNow()
            let clock = TestClock(start)
            let suite = "fc-selftest-unified-coding-goal-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
            defer {
                WorkTypeCatalog.shared.apply(customisations: [])
                MemoryDefaults.remove(named: suite)
            }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let codingDef = WorkTypeDefinition(id: "custom.coding", name: "Coding",
                                               symbolName: "chevron.left.forwardslash.chevron.right", hue: .blue)
            persistence.workTypeDefinitions = [codingDef]
            let codingGoal = DailyGoalItem(target: .category("custom.coding"), kind: .target, seconds: 2 * 3_600)
            persistence.dailyGoalItems = [codingGoal]
            persistence.savePurposeOverrides(["com.openai.chat": "coding"], at: start)
            WorkTypeCatalog.shared.apply(customisations: [codingDef],
                                         goals: DailyGoalList.categorySeconds(persistence.dailyGoalItems))

            let directory = SelfTest.scratchDirectory()
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: directory, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let usage = AppUsageArchive(directory: directory, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            // 60m Deep work session: 30m Antigravity + 30m overridden ChatGPT.
            engine.start(workType: .deepWork, intent: "Build unified goals")
            usage.record(AppUsageSession(bundleID: "com.google.antigravity", appName: "Antigravity",
                                         start: start, end: start.addingTimeInterval(30 * 60), endReason: .appSwitch))
            usage.record(AppUsageSession(bundleID: "com.openai.chat", appName: "ChatGPT",
                                         start: start.addingTimeInterval(30 * 60),
                                         end: start.addingTimeInterval(60 * 60), endReason: .appSwitch))
            clock.advance(60 * 60)
            _ = engine.stop()
            clock.advance(60)

            let afterDeepWork = store.categoryGoals(on: start).first { $0.type.rawValue == "custom.coding" }
            expect(afterDeepWork != nil, "Coding category goal row missing", &problems)
            if let row = afterDeepWork {
                expect(abs(row.achieved - 3_600) <= 60,
                       "Coding apps inside Deep work credited \(row.achieved)s, expected ~3600s", &problems)
            }

            // Add a separate 20m explicit Coding session using Notes (a Writing & AI app):
            // union must add the 20m explicit session without double counting the first hour.
            let secondStart = clock.value
            engine.start(workType: WorkType(rawValue: "custom.coding"), intent: "Design notes")
            usage.record(AppUsageSession(bundleID: "com.apple.Notes", appName: "Notes",
                                         start: secondStart, end: secondStart.addingTimeInterval(20 * 60),
                                         endReason: .appSwitch))
            clock.advance(20 * 60)
            _ = engine.stop()
            clock.advance(60)

            let ring = store.focusedActiveSeconds(on: start)
            let unified = store.storyRailDay(on: start).creditByCategory["custom.coding"] ?? 0
            expect(abs(unified - 4_800) <= 60,
                   "unified Coding credit was \(unified)s, expected ~4800s (60m Deep work Coding apps + 20m Coding session)",
                   &problems)
            expect(unified <= ring + 0.01,
                   "unified Coding credit \(unified)s exceeded the daily focus ring \(ring)s", &problems)

            // Merged thread starting as Deep work with a later Coding stretch carrying an Agent lane:
            // excluding custom.coding must exclude that stretch's agent lane instead of double counting it.
            persistence.agentQuietPolicy = .countAsWork
            let mergedThreadID = UUID()
            let t0 = clock.value
            let deepStretch = SessionRecord(id: UUID(), name: "Mixed thread", workType: .deepWork,
                                            start: t0, end: t0.addingTimeInterval(10 * 60),
                                            workSeconds: 10 * 60, detectedApp: "com.apple.Notes",
                                            threadID: mergedThreadID, isAuto: false, pausedSpans: [])
            let codingStretch = SessionRecord(id: UUID(), name: "Mixed thread",
                                              workType: WorkType(rawValue: "custom.coding"),
                                              start: t0.addingTimeInterval(15 * 60),
                                              end: t0.addingTimeInterval(25 * 60),
                                              workSeconds: 10 * 60, detectedApp: "com.apple.dt.Xcode",
                                              threadID: mergedThreadID, isAuto: false, pausedSpans: [],
                                              agentSpans: [AgentSpan(start: t0.addingTimeInterval(15 * 60),
                                                                     end: t0.addingTimeInterval(25 * 60),
                                                                     since: t0.addingTimeInterval(15 * 60),
                                                                     app: "com.apple.dt.Xcode")])
            engine.archive.append(deepStretch)
            engine.archive.append(codingStretch)
            clock.advance(26 * 60)
            store.refresh()

            let excluded = store.focusByPurpose(on: start,
                                                excludingWorkType: WorkType(rawValue: "custom.coding"),
                                                excludingSpans: [],
                                                ringOverride: nil)["coding"] ?? 0
            expect(abs(excluded - 3_600) <= 60,
                   "excluding custom.coding must exclude merged-thread Coding stretch agent lane, got \(excluded)s",
                   &problems)
            return problems
        }
    }

    private static func enabledActivityRuleAppsCreditCategoryGoal() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let start = SelfTest.anchoredNow()
            let clock = TestClock(start)
            let suite = "fc-selftest-unified-rule-goal-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
            defer {
                WorkTypeCatalog.shared.apply(customisations: [])
                MemoryDefaults.remove(named: suite)
            }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let docsDef = WorkTypeDefinition(id: "custom.docs", name: "Specs",
                                             symbolName: "doc.text.fill", hue: .teal)
            persistence.workTypeDefinitions = [docsDef]
            persistence.dailyGoalItems = [DailyGoalItem(target: .category("custom.docs"), kind: .target, seconds: 3_600)]
            let enabledRule = ActivityRule(name: "Specs", workType: WorkType(rawValue: "custom.docs"),
                                           bundleIDs: ["com.example.speceditor"], isEnabled: true)
            let disabledRule = ActivityRule(name: "Ignored", workType: WorkType(rawValue: "custom.docs"),
                                            bundleIDs: ["com.example.ignored"], isEnabled: false)
            persistence.activityRules = [enabledRule, disabledRule]
            WorkTypeCatalog.shared.apply(customisations: [docsDef],
                                         goals: DailyGoalList.categorySeconds(persistence.dailyGoalItems))

            let directory = SelfTest.scratchDirectory()
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: directory, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let usage = AppUsageArchive(directory: directory, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            engine.start(workType: .deepWork, intent: "Architecture write-up")
            usage.record(AppUsageSession(bundleID: "com.example.speceditor", appName: "SpecEditor",
                                         start: start, end: start.addingTimeInterval(20 * 60), endReason: .appSwitch))
            usage.record(AppUsageSession(bundleID: "com.example.ignored", appName: "IgnoredApp",
                                         start: start.addingTimeInterval(20 * 60),
                                         end: start.addingTimeInterval(35 * 60), endReason: .appSwitch))
            clock.advance(35 * 60)
            _ = engine.stop()
            clock.advance(60)

            let credited = store.storyRailDay(on: start).creditByCategory["custom.docs"] ?? 0
            expect(abs(credited - 1_200) <= 60,
                   "enabled ActivityRule credited \(credited)s, expected ~1200s (excluding disabled rule)", &problems)
            return problems
        }
    }

    private static func dailyGoalsPanelDeduplicatesCoding() -> [String] {
        var problems: [String] = []
        defer { WorkTypeCatalog.shared.apply(customisations: []) }

        // Under built-ins only, all three focused activity targets are offered.
        WorkTypeCatalog.shared.apply(customisations: [])
        expect(DailyGoalList.availableTargetPurposes(for: []) == [.coding, .writingAI, .design],
               "built-in catalog did not offer all three target purposes", &problems)

        // When a user has a startable "Coding" category, "Coding" is offered only once
        // (as the category goal, not again as an activity target).
        let codingDef = WorkTypeDefinition(id: "custom.coding", name: "Coding",
                                           symbolName: "chevron.left.forwardslash.chevron.right", hue: .blue)
        WorkTypeCatalog.shared.apply(customisations: [codingDef])
        let codingType = WorkType(rawValue: "custom.coding")
        let cats = DailyGoalList.availableGoalCategories(for: [])
        let purposes = DailyGoalList.availableTargetPurposes(for: [])
        expect(cats.contains(codingType), "Coding category was not offered in availableGoalCategories", &problems)
        expect(!purposes.contains(.coding), "Coding was still offered as a second activity target", &problems)
        expect(purposes == [.writingAI, .design], "remaining target purposes were \(purposes)", &problems)

        // Existing legacy `.activity("coding")` goal also blocks offering the overlapping category goal.
        let legacyActivity = DailyGoalItem(target: .activity("coding"), kind: .target, seconds: 2 * 3_600)
        expect(DailyGoalList.targetsOverlap(.category("custom.coding"), .activity("coding")),
               "custom Coding category and coding activity target did not overlap", &problems)
        expect(!DailyGoalList.availableGoalCategories(for: [legacyActivity]).contains(codingType),
               "Coding category was still offered beside an existing Coding activity target", &problems)
        return problems
    }

    private static func unifiedGoalRowsMatchAndDeduplicate() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let start = SelfTest.anchoredNow()
            let clock = TestClock(start)
            let suite = "fc-selftest-unified-rows-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
            defer {
                WorkTypeCatalog.shared.apply(customisations: [])
                MemoryDefaults.remove(named: suite)
            }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let codingDef = WorkTypeDefinition(id: "custom.coding", name: "Coding",
                                               symbolName: "chevron.left.forwardslash.chevron.right", hue: .blue)
            persistence.workTypeDefinitions = [codingDef]
            persistence.dailyGoalItems = [
                DailyGoalItem(target: .category("custom.coding"), kind: .target, seconds: 2 * 3_600),
                DailyGoalItem(target: .activity("coding"), kind: .target, seconds: 2 * 3_600),
                DailyGoalItem(target: .activity("design"), kind: .target, seconds: 3_600),
                DailyGoalItem(target: .app("com.example.video"), kind: .limit, seconds: 3_600),
                DailyGoalItem(target: .activity("media"), kind: .limit, seconds: 3_600),
            ]
            WorkTypeCatalog.shared.apply(customisations: [codingDef],
                                         goals: DailyGoalList.categorySeconds(persistence.dailyGoalItems))

            let directory = SelfTest.scratchDirectory()
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: directory, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let usage = AppUsageArchive(directory: directory, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)

            engine.start(workType: .deepWork, intent: "Build & design")
            usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                         start: start, end: start.addingTimeInterval(30 * 60), endReason: .appSwitch))
            usage.record(AppUsageSession(bundleID: "com.figma.Desktop", appName: "Figma",
                                         start: start.addingTimeInterval(30 * 60),
                                         end: start.addingTimeInterval(45 * 60), endReason: .appSwitch))
            clock.advance(45 * 60)
            _ = engine.stop()
            usage.record(AppUsageSession(bundleID: "com.example.video", appName: "VideoApp",
                                         start: clock.value, end: clock.value.addingTimeInterval(15 * 60),
                                         endReason: .appSwitch))
            usage.record(AppUsageSession(bundleID: "com.apple.Music", appName: "Music",
                                         start: clock.value.addingTimeInterval(15 * 60),
                                         end: clock.value.addingTimeInterval(25 * 60), endReason: .appSwitch))
            clock.advance(25 * 60)

            let rows = store.unifiedGoalRows(on: start)
            let codingRows = rows.filter { $0.name == "Coding" }
            expect(codingRows.count == 1,
                   "expected exactly one deduplicated Coding row, got \(codingRows.count)", &problems)
            if let codingRow = codingRows.first {
                expect(abs(codingRow.achieved - 1_800) <= 60,
                       "unified Coding row showed \(codingRow.achieved)s, expected ~1800s", &problems)
            }
            let designRow = rows.first { $0.kind == .activityTarget(.design) }
            expect(designRow != nil && abs((designRow?.achieved ?? 0) - 900) <= 60,
                   "Design activity target row was \(String(describing: designRow))", &problems)
            let appRow = rows.first { $0.kind == .appLimit(bundleID: "com.example.video") }
            expect(appRow != nil && abs((appRow?.achieved ?? 0) - 900) <= 60,
                   "VideoApp limit row was \(String(describing: appRow))", &problems)
            let mediaRow = rows.first {
                if case .activityLimit(purpose: .media, unjudged: false) = $0.kind { return true }
                return false
            }
            expect(mediaRow != nil && abs((mediaRow?.achieved ?? 0) - 600) <= 60,
                   "Entertainment limit row was \(String(describing: mediaRow))", &problems)
            return problems
        }
    }

    private static func beatsClassifiedBrowserPreventsFalseEntertainmentUnjudged() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let start = Beat.gridStart(for: SelfTest.anchoredNow())
            let dia = "company.thebrowser.dia"
            let mediaLimit = DailyGoalItem(target: .activity("media"), kind: .limit, seconds: 3_600)

            // 1) Pure model check: 2 hours of active Dia beats (typing) + 10m Apple Music.
            let activeBeats = (0..<240).map { step in
                Beat(start: start.addingTimeInterval(TimeInterval(step * 30)),
                     slices: [BeatSlice(app: dia, seconds: 30, keys: 12, clicks: 2, scrolls: 1)],
                     presence: .input)
            }
            let activeClass = BrowserBeatClassification.from(beats: activeBeats, overrides: [:])
            let apps: [(bundleID: String, total: TimeInterval)] = [(dia, 7_200), ("com.apple.Music", 600)]
            let unreadActive = DailyGoalList.unreadUse(apps: apps, overrides: [:], browserBeats: activeClass)
            let activeStatus = DailyGoalList.activityLimitStatus([mediaLimit], apps: apps, overrides: [:],
                                                                 browserBeats: activeClass)
            expect(unreadActive == 0, "active Dia beats still left \(unreadActive)s unread", &problems)
            expect(activeStatus.first?.unjudged == false && activeStatus.first?.used == 600,
                   "Entertainment limit with active Dia read \(activeStatus), expected 600s and judged", &problems)

            // 2) Passive/watched Dia beats (40 minutes watched) count toward Entertainment limit.
            let watchedBeats = (0..<80).map { step in
                Beat(start: start.addingTimeInterval(TimeInterval(step * 30)),
                     slices: [BeatSlice(app: dia, seconds: 30, keys: 0, clicks: 0, scrolls: 0)],
                     presence: .watched, watchedApps: [dia])
            }
            let watchedClass = BrowserBeatClassification.from(beats: watchedBeats, overrides: [:])
            let watchedApps: [(bundleID: String, total: TimeInterval)] = [(dia, 2_400), ("com.apple.Music", 600)]
            let watchedStatus = DailyGoalList.activityLimitStatus([mediaLimit], apps: watchedApps, overrides: [:],
                                                                  browserBeats: watchedClass)
            expect(watchedStatus.first?.unjudged == false
                   && abs((watchedStatus.first?.used ?? 0) - 3_000) <= 60,
                   "watched Dia + Music read \(watchedStatus), expected ~3000s and judged", &problems)

            // 3) Unmeasured browser time (3h total, only 1h in beats) stays honestly unjudged.
            let partialBeats = Array(activeBeats.prefix(120))
            let partialClass = BrowserBeatClassification.from(beats: partialBeats, overrides: [:])
            let partialApps: [(bundleID: String, total: TimeInterval)] = [(dia, 3 * 3_600), ("com.apple.Music", 600)]
            let partialStatus = DailyGoalList.activityLimitStatus([mediaLimit], apps: partialApps, overrides: [:],
                                                                  browserBeats: partialClass)
            expect(partialStatus.first?.unjudged == true,
                   "unmeasured Dia browser time outside beats was not marked unjudged: \(partialStatus)", &problems)

            // 4) End-to-end SessionStore wiring reads BeatArchive for activityLimits.
            let clock = TestClock(start)
            let suite = "fc-selftest-dia-beats-store-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            persistence.dailyGoalItems = [mediaLimit]
            let directory = SelfTest.scratchDirectory()
            let beatArchive = BeatArchive(directory: directory.appendingPathComponent(BeatArchive.folderName))
            for beat in activeBeats { try? beatArchive.append(beat) }
            let evidence = ActivityEvidence(archive: beatArchive)
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: directory, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, activityEvidence: evidence,
                                     now: { clock.value })
            let ranked = [
                AppRank(bundleID: dia, appName: "Dia", total: 7_200, share: 0.92, longest: 7_200),
                AppRank(bundleID: "com.apple.Music", appName: "Music", total: 600, share: 0.08, longest: 600),
            ]
            let storeLimits = store.activityLimits(ranked: ranked, on: start)
            expect(storeLimits.first?.unjudged == false && storeLimits.first?.used == 600,
                   "SessionStore.activityLimits read \(storeLimits), expected judged 600s", &problems)
            return problems
        }
    }

    private static func whatsAppMapsToCommunication() -> [String] {
        var problems: [String] = []
        for id in ["net.whatsapp.WhatsApp", "desktop.WhatsApp", "NET.WHATSAPP.WHATSAPP"] {
            expect(PurposeMap.purpose(for: id, activity: .active) == .communication,
                   "\(id) mapped to \(PurposeMap.purpose(for: id, activity: .active)), expected .communication", &problems)
            expect(PurposeMap.source(for: id, overrides: [:]) == .builtIn,
                   "\(id) source was \(PurposeMap.source(for: id, overrides: [:])), expected .builtIn", &problems)
        }
        return problems
    }

    private static func settingsPurposeOverrideRedrawsStore() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let start = SelfTest.anchoredNow()
            let clock = TestClock(start)
            let suite = "fc-selftest-settings-override-redraw-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
            defer {
                WorkTypeCatalog.shared.apply(customisations: [])
                MemoryDefaults.remove(named: suite)
            }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let codingDef = WorkTypeDefinition(id: "custom.coding", name: "Coding",
                                               symbolName: "chevron.left.forwardslash.chevron.right", hue: .blue)
            persistence.workTypeDefinitions = [codingDef]
            persistence.dailyGoalItems = [DailyGoalItem(target: .category("custom.coding"), kind: .target, seconds: 3_600)]
            WorkTypeCatalog.shared.apply(customisations: [codingDef],
                                         goals: DailyGoalList.categorySeconds(persistence.dailyGoalItems))

            let directory = SelfTest.scratchDirectory()
            let engine = SessionEngine(store: persistence,
                                       archive: SessionArchive(directory: directory, now: { clock.value }),
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { clock.value })
            let usage = AppUsageArchive(directory: directory, now: { clock.value })
            let tracker = AppUsageTracker(archive: usage, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { clock.value })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { clock.value })
            store.attach(tracker: tracker, usage: usage)
            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: { store.refresh() }, onTrackingChanged: { _ in })

            engine.start(workType: .deepWork, intent: "Pair with ChatGPT")
            usage.record(AppUsageSession(bundleID: "com.openai.chat", appName: "ChatGPT",
                                         start: start, end: start.addingTimeInterval(30 * 60), endReason: .appSwitch))
            clock.advance(30 * 60)
            _ = engine.stop()
            clock.advance(60)

            // Warm both caches while ChatGPT is still built-in Writing & AI.
            let beforeCredit = store.storyRailDay(on: start).creditByCategory["custom.coding"] ?? 0
            let beforePurpose = store.focusByPurpose(on: start)["coding"] ?? 0
            expect(beforeCredit == 0 && beforePurpose == 0,
                   "expected 0 Coding credit before override, got credit=\(beforeCredit) purpose=\(beforePurpose)",
                   &problems)

            var redraws = 0
            let token = store.objectWillChange.sink { redraws += 1 }
            defer { token.cancel() }

            settings.purposeOverrides = PurposeMap.settingOverride(.coding, for: "com.openai.chat",
                                                                   in: settings.purposeOverrides)

            let afterCredit = store.storyRailDay(on: start).creditByCategory["custom.coding"] ?? 0
            let afterPurpose = store.focusByPurpose(on: start)["coding"] ?? 0
            expect(redraws > 0, "editing SettingsModel.purposeOverrides did not trigger SessionStore.objectWillChange",
                   &problems)
            expect(abs(afterCredit - 1_800) <= 60,
                   "storyRailDay cache stayed stale after Settings override: got \(afterCredit)s", &problems)
            expect(abs(afterPurpose - 1_800) <= 60,
                   "focusByPurpose cache stayed stale after Settings override: got \(afterPurpose)s", &problems)
            return problems
        }
    }

    private static func autoSessionDetectorUsesMatchingStartableCategory() -> [String] {
        var problems: [String] = []
        defer { WorkTypeCatalog.shared.apply(customisations: []) }

        WorkTypeCatalog.shared.apply(customisations: [])
        expect(AutoSessionDetector.workType(for: .coding) == .deepWork,
               "built-in catalog should fall back to .deepWork for .coding", &problems)
        expect(AutoSessionDetector.workType(for: .communication) == .unsorted,
               "built-in catalog should fall back to .unsorted for .communication", &problems)

        let codingDef = WorkTypeDefinition(id: "custom.coding", name: "Coding",
                                           symbolName: "chevron.left.forwardslash.chevron.right", hue: .blue)
        let chatDef = WorkTypeDefinition(id: "custom.chat", name: "Chat & email",
                                         symbolName: "bubble.left.and.bubble.right.fill", hue: .green,
                                         countsTowardFocus: false)
        WorkTypeCatalog.shared.apply(customisations: [codingDef, chatDef])
        expect(AutoSessionDetector.workType(for: .coding) == WorkType(rawValue: "custom.coding"),
               "AutoSessionDetector did not start under the user's Coding category", &problems)
        expect(AutoSessionDetector.workType(for: .design) == .deepWork,
               "unmatched focused purpose did not fall back to .deepWork", &problems)
        expect(AutoSessionDetector.workType(for: .communication) == WorkType(rawValue: "custom.chat"),
               "AutoSessionDetector did not start under the user's unfocused Chat & email category", &problems)
        return problems
    }

    private static func appCategoryLearnerPrecedenceAndSuggestions() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let now = SelfTest.anchoredNow()
            let t0 = now.addingTimeInterval(-4 * 86_400)
            var sessions: [SessionRecord] = []
            var usage: [AppUsageSession] = []

            // 4 sessions where un-overridden ChatGPT is interleaved alongside Antigravity and Terminal.
            for index in 0..<4 {
                let sStart = t0.addingTimeInterval(TimeInterval(index * 86_400))
                let sEnd = sStart.addingTimeInterval(20 * 60)
                sessions.append(SessionRecord(name: "Session \(index)", workType: .deepWork,
                                              start: sStart, end: sEnd, workSeconds: 20 * 60))
                usage.append(AppUsageSession(bundleID: "com.google.antigravity", appName: "Antigravity",
                                             start: sStart, end: sStart.addingTimeInterval(8 * 60),
                                             endReason: .appSwitch))
                usage.append(AppUsageSession(bundleID: "com.openai.chat", appName: "ChatGPT",
                                             start: sStart.addingTimeInterval(8 * 60),
                                             end: sStart.addingTimeInterval(13 * 60), endReason: .appSwitch))
                usage.append(AppUsageSession(bundleID: "com.apple.Terminal", appName: "Terminal",
                                             start: sStart.addingTimeInterval(13 * 60),
                                             end: sEnd, endReason: .appSwitch))
            }

            let learned = AppCategoryLearner.suggestions(sessions: sessions, usage: usage, overrides: [:], now: now)
            let chatSuggestion = learned.first { $0.id == "com.openai.chat" }
            expect(chatSuggestion != nil, "learner did not suggest a category for co-used ChatGPT", &problems)
            if let item = chatSuggestion {
                expect(item.suggestedPurpose == .coding && item.currentPurpose == .writingAI,
                       "unexpected ChatGPT suggestion: \(item)", &problems)
                expect(item.source == .coUsagePattern && item.sessionCount == 4 && item.confidence == 1.0,
                       "unexpected ChatGPT suggestion metrics: \(item)", &problems)
                expect(item.reason.contains("Antigravity"),
                       "suggestion reason did not cite anchor app: \(item.reason)", &problems)
            }

            // Precedence 3 (learned) beats built-in default in resolve(...)
            let resolvedLearned = AppCategoryLearner.resolve(for: "com.openai.chat", activity: .active,
                                                             overrides: [:], suggestions: learned)
            expect(resolvedLearned.purpose == .coding && resolvedLearned.source == .coUsagePattern,
                   "resolve did not use learned suggestion: \(resolvedLearned)", &problems)

            // Precedence 2 (confirmed correction) beats co-usage pattern.
            defer { WorkTypeCatalog.shared.apply(customisations: []) }
            let designDef = WorkTypeDefinition(id: "custom.design", name: "Design",
                                               symbolName: "paintbrush.fill", hue: .pink)
            WorkTypeCatalog.shared.apply(customisations: [designDef])
            var corrections = CategoryCorrections()
            let fp = ActivityFingerprint(shares: [0, 5, 0, 0, 0, 0, 0],
                                         topApps: ["com.openai.chat", ""], siteKind: "none")
            corrections.record(fingerprint: fp, chosen: "custom.design", vetoed: "deepWork", at: now)
            corrections.record(fingerprint: fp, chosen: "custom.design", vetoed: "deepWork", at: now)
            let withCorrection = AppCategoryLearner.suggestions(sessions: sessions, usage: usage, overrides: [:],
                                                                corrections: corrections, now: now)
            let correctedChat = withCorrection.first { $0.id == "com.openai.chat" }
            expect(correctedChat?.suggestedPurpose == .design && correctedChat?.source == .confirmedCorrection,
                   "confirmed correction did not beat co-usage pattern: \(String(describing: correctedChat))", &problems)
            let resolvedCorrected = AppCategoryLearner.resolve(for: "com.openai.chat", activity: .active,
                                                               overrides: [:], suggestions: withCorrection)
            expect(resolvedCorrected.purpose == .design && resolvedCorrected.source == .confirmedCorrection,
                   "resolve did not rank confirmed correction above co-usage: \(resolvedCorrected)", &problems)

            // Precedence 1 (explicit Settings override) suppresses suggestions and always wins resolve(...).
            let pinnedOverrides = ["com.openai.chat": "research"]
            let afterOverride = AppCategoryLearner.suggestions(sessions: sessions, usage: usage,
                                                               overrides: pinnedOverrides,
                                                               corrections: corrections, now: now)
            expect(!afterOverride.contains { $0.id == "com.openai.chat" },
                   "an explicitly overridden app still produced a suggestion", &problems)
            let resolvedPinned = AppCategoryLearner.resolve(for: "com.openai.chat", activity: .active,
                                                            overrides: pinnedOverrides, suggestions: withCorrection)
            expect(resolvedPinned.purpose == .research && resolvedPinned.source == .userOverride,
                   "explicit Settings override did not beat all other signals: \(resolvedPinned)", &problems)

            // End-to-end SessionStore.appCategorySuggestions() surfaces co-usage suggestions.
            let suite = "fc-selftest-learner-store-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not create isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let directory = SelfTest.scratchDirectory()
            let archive = SessionArchive(directory: directory, now: { now })
            for record in sessions { archive.append(record) }
            let usageArchive = AppUsageArchive(directory: directory, now: { now })
            for seg in usage { usageArchive.record(seg) }
            let engine = SessionEngine(store: persistence, archive: archive,
                                       ownBundleID: "com.example.self", schedulesDwell: false, now: { now })
            let tracker = AppUsageTracker(archive: usageArchive, ownBundleID: "com.example.self",
                                          idle: .disabled, now: { now })
            let store = SessionStore(engine: engine, schedulesTicker: false, now: { now })
            store.attach(tracker: tracker, usage: usageArchive)
            let storeSuggestions = store.appCategorySuggestions()
            expect(storeSuggestions.contains { $0.id == "com.openai.chat" && $0.suggestedPurpose == .coding },
                   "SessionStore.appCategorySuggestions() missed ChatGPT -> coding: \(storeSuggestions)", &problems)
            expect(store.appCategorySuggestions() == storeSuggestions,
                   "cached SessionStore.appCategorySuggestions() differed on repeated call", &problems)
            var limit = DailyGoalItem(target: .app("com.openai.chat"), kind: .limit, seconds: 600)
            persistence.dailyGoalItems = [limit]
            store.recordGoalResultsIfNewDay()
            let stamp = store.taxonomyChangeStamp
            let reading = store.storyRailDay(on: now)
            limit.seconds = 1_200
            persistence.dailyGoalItems = [limit]
            store.recordGoalResultsIfNewDay()
            expect(store.taxonomyChangeStamp == stamp && store.storyRailDayCache?.reading == reading,
                   "A goal edit discarded the app classification and daily credit caches", &problems)
            expect(store.appLimits(ranked: reading.apps).first?.limit == 1_200
                   && store.goalSnapshotToday?.items == [limit],
                   "An edited goal did not reach both the live limit and today's snapshot", &problems)
            store.setAppPurpose(.coding, for: "com.openai.chat")
            expect(!store.appCategorySuggestions().contains { $0.id == "com.openai.chat" },
                   "cached SessionStore.appCategorySuggestions() did not invalidate after setting override", &problems)
            return problems
        }
    }

    private static func aiTriggerAsksForClearDeepWorkWhenCustomFocusCategoriesExist() -> [String] {
        var problems: [String] = []
        let clearCoding = AIFixture.shape([.coding: 1_800], counted: 1_800)
        let deepWorkRecord = AIFixture.record(origin: .automatic, source: .builtIn, isAuto: true)
        expect(!AITrigger.shouldAsk(record: deepWorkRecord, shape: clearCoding, hasCorrection: false,
                                    hasCustomFocusCategories: false),
               "clear Deep work session should not ask when no custom focus categories exist", &problems)
        expect(AITrigger.shouldAsk(record: deepWorkRecord, shape: clearCoding, hasCorrection: false,
                                   hasCustomFocusCategories: true),
               "clear Deep work session should ask when custom focus categories exist", &problems)
        let alreadyCustom = SessionRecord(name: "Coding", workType: WorkType(rawValue: "custom.coding"),
                                          start: AIFixture.base, end: AIFixture.base.addingTimeInterval(1_800),
                                          workSeconds: 1_800, isAuto: true, origin: .automatic,
                                          categorySource: .builtIn)
        expect(!AITrigger.shouldAsk(record: alreadyCustom, shape: clearCoding, hasCorrection: false,
                                    hasCustomFocusCategories: true),
               "session already filed under a custom category should not trigger redundant AI classification", &problems)
        return problems
    }
}
