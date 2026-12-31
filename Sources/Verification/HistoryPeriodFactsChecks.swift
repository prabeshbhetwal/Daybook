import Foundation

/// Deferred History facts use the same accounting as the synchronous report.
enum HistoryPeriodFactsChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Deferred History facts agree with reports across a paused month boundary", reportParity),
        ("History period facts reject cancelled, edited, midnight and time zone requests", rejectsOldRequests),
        ("A silent beat update discards the obsolete attempt and allows a fresh reading", silentEvidenceReload),
        ("Live minutes update only History periods they reach", liveMinute),
        ("The current History month builds only its own Insights surface", monthOnly),
    ]

    private typealias Fixture = AskLookupChecks.Fixture
    @MainActor static var afterRecords: (@MainActor () -> Void)?

    private static func fixture(_ body: @MainActor (Fixture, inout [String]) -> Void) -> [String] {
        AskLookupChecks.withFixture { fixture, problems in
            MainActor.assumeIsolated { body(fixture, &problems) }
        }
    }

    @MainActor
    private static func load(_ key: InsightReadingKey, in store: SessionStore, cancel: Bool = false,
                             beforeFirstBatch: (@MainActor () -> Void)? = nil,
                             problems: inout [String]) -> InsightRangeFacts? {
        var done = false
        var result: InsightRangeFacts?
        let task = Task { @MainActor in
            if let beforeFirstBatch { DispatchQueue.main.async { beforeFirstBatch() } }
            result = await store.loadHistoryPeriodFacts(for: key)
            done = true
        }
        if cancel { task.cancel() }
        if !InstalledAppCatalog.turnRunLoop(until: { done }, timeout: 5) {
            task.cancel()
            problems.append("the History period task did not finish")
        }
        return result
    }

    private static func reportParity() -> [String] {
        fixture { f, problems in
            guard mainQueueReady(&problems) else { return }
            var report = Calendar(identifier: .gregorian)
            var local = report
            guard let newYork = TimeZone(identifier: "America/New_York"),
                  let jamaica = TimeZone(identifier: "America/Jamaica") else {
                problems.append("missing time zones for the short report day")
                return
            }
            report.timeZone = newYork
            local.timeZone = jamaica
            let shortDay = report.date(from: DateComponents(year: 2026, month: 3, day: 8))!
            let endOfReport = report.dateInterval(of: .day, for: shortDay)!.end
            expect(InsightReadingKey.evidenceEnd(endOfReport, calendar: report, local: local)
                   == endOfReport.addingTimeInterval(3_600), "goal evidence lost the final local hour", &problems)
            guard let usage = f.store.usage, let midnight = f.calendar.dateInterval(of: .month, for: f.clock.value)?.start
            else { problems.append("missing usage archive or month boundary"); return }
            let start = midnight.addingTimeInterval(-900)
            let end = midnight.addingTimeInterval(900)
            let pause = DateInterval(start: midnight.addingTimeInterval(-300), end: midnight.addingTimeInterval(300))
            f.engine.archive.append(SessionRecord(name: "Overnight", workType: .deepWork,
                                                  start: start, end: end, workSeconds: 1_200, pausedSpans: [pause]))
            usage.checkpoint(AppUsageSession(bundleID: "example.editor", appName: "Editor", start: start, end: end))
            WorkTypeCatalog.shared.apply(customisations: [], goals: [WorkType.deepWork.rawValue: 600])
            defer { WorkTypeCatalog.shared.apply(customisations: []) }

            let day = f.store.insightCacheKey(scope: .day, anchor: midnight, limit: 1, calendar: f.calendar)
            let month = f.store.insightCacheKey(scope: .month, anchor: f.clock.value, limit: 2, calendar: f.calendar)
            for key in [day, month] {
                expect(f.store.cachedHistoryPeriodFacts(for: key) == nil, "looking up the cold key built the report", &problems)
                let deferred = load(key, in: f.store, problems: &problems)
                let report = f.store.insightReading(scope: key.scope, anchoredAt: key.anchor, limit: key.limit,
                                                    calendar: key.calendar).facts
                expect(deferred == report && f.store.cachedHistoryPeriodFacts(for: key) == report,
                       "the deferred \(key.scope) facts disagreed with the synchronous report", &problems)
                let isDay = key.scope == .day
                let editor = deferred?.apps.first { $0.bundleID == "example.editor" }
                let hours = deferred?.hourTotals.reduce(0, +)
                expect(hours == (isDay ? 600 : 17_400) && editor?.total == (isDay ? 900 : 1_800)
                       && editor?.longest == 900 && editor?.appName == "Editor",
                       "\(key.scope) clipped the paused session or its usage incorrectly", &problems)
                if isDay {
                    expect(deferred?.goalRates.first?.metDays == 1 && deferred?.goalRates.first?.focusedDays == 1,
                           "the deferred day lost its credited goal", &problems)
                }
            }
        }
    }

    private static func rejectsOldRequests() -> [String] {
        fixture { f, problems in
            guard mainQueueReady(&problems) else { return }
            guard let first = f.engine.archive.records.first else { problems.append("no session to edit"); return }
            let store = f.store
            func key() -> InsightReadingKey {
                store.insightCacheKey(scope: .month, anchor: f.clock.value, limit: 2, calendar: store.periodCalendar)
            }
            let original = key()
            f.clock.advance(60)
            expect(key() == original, "an idle minute invalidated completed work", &problems)
            let cancelled = load(original, in: store, cancel: true, problems: &problems)
            expect(cancelled == nil && store.cachedHistoryPeriodFacts(for: original) == nil,
                   "a cancelled selection populated the cache", &problems)

            var edited = false
            afterRecords = {
                afterRecords = nil
                edited = store.setWorkType(.breakTime, threadID: first.threadID)
            }
            defer { afterRecords = nil }
            let superseded = load(original, in: store, problems: &problems)
            expect(edited && superseded == nil && store.cachedHistoryPeriodFacts(for: original) == nil,
                   "a load accepted evidence from before an edit", &problems)
            expect(!key().canDisplayWhileRefreshing(original), "the edit kept the previous reading eligible", &problems)
            let revised = load(key(), in: store, problems: &problems)
            expect(revised?.hourTotals.reduce(0, +) == 16_200 - first.workSeconds,
                   "the new reading did not reflect the edit", &problems)
            expect(store.undoLastCorrection(), "the edited session could not be restored", &problems)
            let restored = load(key(), in: store, problems: &problems)
            expect(restored?.hourTotals.reduce(0, +) == 16_200, "the new reading did not reflect Undo", &problems)

            let beforeMidnight = key()
            let pastMidnight = load(beforeMidnight, in: store, beforeFirstBatch: {
                f.clock.value = HistoryTreeBuilder.dayAfter(f.clock.value, calendar: store.periodCalendar)
            }, problems: &problems)
            expect(pastMidnight == nil && key() != beforeMidnight, "a reading survived midnight", &problems)

            let beforeZoneChange = key()
            let otherZone = load(beforeZoneChange, in: store, beforeFirstBatch: {
                var calendar = store.periodCalendar
                let offset = calendar.timeZone.secondsFromGMT(for: f.clock.value)
                calendar.timeZone = TimeZone(secondsFromGMT: offset == 0 ? 7_200 : 0)!
                store.periodCalendarBase = calendar
            }, problems: &problems)
            expect(otherZone == nil && key() != beforeZoneChange, "a reading survived a time zone change", &problems)
        }
    }

    private static func silentEvidenceReload() -> [String] {
        fixture { f, problems in
            let directory = SelfTest.scratchDirectory()
            let beats = BeatArchive(directory: directory, calendar: f.calendar)
            let store = SessionStore(engine: f.engine, schedulesTicker: false,
                                     activityEvidence: ActivityEvidence(archive: beats), now: { f.clock.value })
            WorkTypeCatalog.shared.apply(customisations: [], goals: [WorkType.deepWork.rawValue: 600])
            defer { WorkTypeCatalog.shared.apply(customisations: []) }
            func key() -> InsightReadingKey {
                store.insightCacheKey(scope: .month, anchor: f.clock.value, limit: 2, calendar: store.periodCalendar)
            }
            guard let previous = f.calendar.date(byAdding: .month, value: -1, to: f.clock.value) else {
                problems.append("no previous month")
                return
            }
            func previousKey() -> InsightReadingKey {
                store.insightCacheKey(scope: .month, anchor: previous, limit: 1, calendar: store.periodCalendar)
            }
            // Creating the second store and applying goals can enqueue observer work.
            guard mainQueueReady(&problems) else { return }
            let closed = previousKey()
            let original = key()
            var appended = false
            let obsolete = load(original, in: store, beforeFirstBatch: {
                let beat = Beat(start: f.clock.value.addingTimeInterval(-30), offset: 0,
                                slices: [BeatSlice(app: "example.editor", seconds: 30, keys: 1, clicks: 0, scrolls: 0)],
                                presence: .input)
                if (try? beats.append(beat)) != nil { appended = true }
            }, problems: &problems)
            let updated = key()
            expect(appended && obsolete == nil && !store.isCurrentHistoryPeriodKey(original),
                   "a silent evidence update published the obsolete report", &problems)
            expect(updated.canDisplayWhileRefreshing(original), "a beat removed the previous confirmed reading", &problems)
            let refreshed = load(updated, in: store, problems: &problems)
            expect(refreshed?.hourTotals.reduce(0, +) == 16_200, "the fresh revision did not build its reading", &problems)
            expect(previousKey() == closed, "today's beat invalidated a closed month", &problems)
            let past = Beat(start: previous, offset: 0,
                            slices: [BeatSlice(app: "example.editor", seconds: 30, keys: 1, clicks: 0, scrolls: 0)],
                            presence: .input)
            do { try beats.append(past) } catch { problems.append("could not append the backdated beat"); return }
            let revised = previousKey()
            expect(revised != closed, "backdated evidence did not invalidate the closed month", &problems)
            expect(beats.prune(olderThan: 1, now: f.clock.value) > 0 && previousKey() != revised,
                   "pruning did not invalidate past evidence", &problems)
        }
    }

    private static func liveMinute() -> [String] {
        fixture { f, problems in
            guard mainQueueReady(&problems) else { return }
            guard let usage = f.store.usage, let tracker = f.store.tracker,
                  let lastMonth = f.calendar.date(byAdding: .month, value: -1, to: f.clock.value)
            else { problems.append("missing app tracker or prior month"); return }
            func key(_ anchor: Date) -> InsightReadingKey {
                f.store.insightCacheKey(scope: .month, anchor: anchor, limit: 1, calendar: f.calendar)
            }
            WorkTypeCatalog.shared.apply(customisations: [], goals: [WorkType.learning.rawValue: 600])
            defer { WorkTypeCatalog.shared.apply(customisations: []) }
            let start = f.clock.value
            f.engine.start(workType: .learning, intent: "Live focus")
            f.clock.advance(600)
            usage.checkpoint(AppUsageSession(bundleID: "example.editor", appName: "Editor",
                                             start: start, end: f.clock.value))
            let old = key(lastMonth)
            let live = key(f.clock.value)
            let oldFacts = load(old, in: f.store, problems: &problems)
            let liveFacts = load(live, in: f.store, problems: &problems)
            f.clock.advance(60)
            usage.checkpoint(AppUsageSession(bundleID: "example.editor", appName: "Editor",
                                             start: start.addingTimeInterval(600), end: f.clock.value))
            let next = key(f.clock.value)
            let nextFacts = load(next, in: f.store, problems: &problems)
            expect(oldFacts != nil && key(lastMonth) == old && f.store.cachedHistoryPeriodFacts(for: old) == oldFacts,
                   "today's session invalidated last month's facts", &problems)
            expect(live != next && liveFacts?.hourTotals.reduce(0, +) == 9_600
                   && nextFacts?.hourTotals.reduce(0, +) == 9_660,
                   "the deferred range did not reflect the active session's new minute", &problems)
            expect(next.canDisplayWhileRefreshing(live), "the live minute and checkpoint hid confirmed facts", &problems)
            expect(nextFacts?.goalRates.first?.metDays == 1, "app use on the live-only day was lost", &problems)
            tracker.appActivated(bundleID: "example.editor", name: "Editor")
            f.clock.advance(20)
            tracker.appActivated(bundleID: "example.other", name: "Other")
            expect(key(lastMonth) == old && key(f.clock.value) != next,
                   "an app switch should change only the current month's reading", &problems)
            usage.checkpoint(AppUsageSession(bundleID: "example.editor", appName: "Editor",
                                             start: lastMonth, end: lastMonth.addingTimeInterval(100)))
            expect(!key(lastMonth).canDisplayWhileRefreshing(old), "a backdated usage edit kept old facts", &problems)
        }
    }

    private static func monthOnly() -> [String] {
        fixture { f, problems in
            let store = f.store
            let week = store.insightSurface(for: .week)
            let stamp = store.currentInsightMonthStamp
            let count = store.insightsComputeCount
            let firstClaim = UUID()
            let secondClaim = UUID()
            store.setHistoryMonthInsightsVisible(true, claim: firstClaim)
            expect(store.insightsComputeCount == count + 1 && store.historyMonthSurface(for: stamp) != nil,
                   "the History month did not receive its Insights", &problems)
            expect(store.insightSurface(for: .week) == week, "the month claim also changed the week", &problems)
            store.setHistoryMonthInsightsVisible(true, claim: secondClaim)
            store.setHistoryMonthInsightsVisible(false, claim: firstClaim)
            expect(store.insightsVisible, "leaving another rail released the active month claim", &problems)
            store.setInsightsVisible(true)
            expect(store.insightsComputeCount == count + 2 && store.insightSurface(for: .week) != week,
                   "an explicit full claim did not restore the week surface", &problems)
            store.setHistoryMonthInsightsVisible(false, claim: secondClaim)
            expect(store.insightsVisible, "closing the month released the full Insights claim", &problems)
            store.setInsightsVisible(false)
            f.clock.value = HistoryTreeBuilder.dayAfter(f.clock.value, calendar: store.periodCalendar)
            let tomorrow = store.currentInsightMonthStamp
            store.setInsightsVisible(true)
            expect(store.insightsComputeCount == count + 3 && store.historyMonthSurface(for: tomorrow) != nil,
                   "full Insights reopened with yesterday's results", &problems)
            store.setInsightsVisible(false)
            var changedCalendar = store.periodCalendar
            let offset = changedCalendar.timeZone.secondsFromGMT(for: f.clock.value)
            changedCalendar.timeZone = TimeZone(secondsFromGMT: offset == 0 ? 7_200 : 0)!
            store.periodCalendarBase = changedCalendar
            let reShow = store.currentInsightMonthStamp
            store.setHistoryMonthInsightsVisible(true, claim: firstClaim)
            expect(store.insightsComputeCount == count + 4 && store.historyMonthSurface(for: reShow) != nil
                   && store.historyMonthSurface(for: tomorrow) == nil,
                   "the month reopened with results from the previous time zone", &problems)
            let idleCount = store.insightsComputeCount
            f.clock.advance(60)
            store.runTick()
            expect(store.insightsComputeCount > idleCount, "visible pace froze during an idle minute", &problems)
            store.setHistoryMonthInsightsVisible(false, claim: firstClaim)
            let hiddenCount = store.insightsComputeCount
            f.clock.advance(180)
            store.setHistoryMonthInsightsVisible(true, claim: secondClaim)
            expect(store.insightsComputeCount == hiddenCount + 1 &&
                   store.historyMonthSurface(for: store.currentInsightMonthStamp) != nil,
                   "reopening after an idle interval reused an old pace", &problems)
            store.setHistoryMonthInsightsVisible(false, claim: secondClaim)
        }
    }
}
