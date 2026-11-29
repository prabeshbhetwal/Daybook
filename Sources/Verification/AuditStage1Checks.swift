import Foundation

/// Regression checks for Stage 1 high-severity fixes: archive/stop accounting,
/// automatic session ownership & switch cleanup, correction retention, thread
/// break separation, weekend search on Sunday-first calendars, and main-thread
/// catalog observation snapshotting.
enum AuditStage1Checks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Stopping a running session at an earlier moment never writes more work than its span",
         backdatedStopClampsWork),
        ("Stopping while an away question is open excludes any second absence from work",
         stopWhileAwaitingExcludesShadowAway),
        ("Starting an automatic session keeps automatic ownership immediately",
         autoStartPreservesActiveIsAuto),
        ("Retiring old records keeps split and merge restructure lists on surviving corrections",
         correctionRetentionPreservesRestructure),
        ("A resumed thread's apps do not include apps used during the break between stretches",
         threadAppsSkipBreakBetweenStretches),
        ("Last weekend means Saturday and Sunday even in a Sunday-first calendar",
         weekendSearchInSundayFirstCalendar),
        ("InstalledAppCatalog snapshots observed apps on the caller thread before hopping off main",
         catalogSnapshotsObservedOnCallerThread),
    ]

    private static func backdatedStopClampsWork() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        engine.start(workType: .deepWork, intent: "Work")
        clock.advance(1_800)
        let backdated = SelfTest.base.addingTimeInterval(600)
        expect(engine.stop(endingAt: backdated), "backdated stop should succeed", &problems)
        guard let record = engine.archive.records.last else {
            return problems + ["no record was archived"]
        }
        SelfTest.expectClose(record.span, 600, "archived span should be 10m, got \(record.span)", &problems)
        SelfTest.expectClose(record.workSeconds, 600,
                             "archived work should be 10m (not 30m), got \(record.workSeconds)", &problems)
        expect(record.workSeconds <= record.span + 0.01,
               "workSeconds (\(record.workSeconds)) must not exceed span (\(record.span))", &problems)
        return problems
    }

    private static func stopWhileAwaitingExcludesShadowAway() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        engine.store.breakThreshold = 600
        engine.store.longAwayCap = 14_400
        engine.start(workType: .deepWork, intent: "Work")
        clock.advance(600)
        engine.transition(on: .awayBegan(trigger: .screenLock))
        clock.advance(1_200)
        engine.transition(on: .awayEnded)
        engine.transition(on: .awayBegan(trigger: .screenLock))
        clock.advance(1_800)
        engine.transition(on: .awayEnded)
        expect(engine.stop(), "stop while awaiting should succeed", &problems)
        guard let record = engine.archive.records.last else {
            return problems + ["no record was archived"]
        }
        SelfTest.expectClose(record.workSeconds, 600,
                             "second absence must stay excluded from recorded work, got \(record.workSeconds)",
                             &problems)
        return problems
    }

    private static func autoStartPreservesActiveIsAuto() -> [String] {
        var problems: [String] = []
        let clock = TestClock(SelfTest.base)
        let engine = SelfTest.makeEngine(clock)
        expect(engine.start(workType: .deepWork, intent: "Coding", isAuto: true),
               "automatic start should succeed", &problems)
        expect(engine.activeIsAuto, "activeIsAuto must remain true after launch", &problems)
        expect(engine.activeProvenance.origin == .automatic,
               "origin should be automatic, got \(engine.activeProvenance.origin)", &problems)
        return problems
    }

    private static func correctionRetentionPreservesRestructure() -> [String] {
        var problems: [String] = []
        let t0 = SelfTest.base
        let retired = SessionRecord(name: "Old", workType: .deepWork, start: t0,
                                    end: t0.addingTimeInterval(600), workSeconds: 600)
        let orig = SessionRecord(name: "Orig", workType: .deepWork, start: t0.addingTimeInterval(1_000),
                                 end: t0.addingTimeInterval(2_200), workSeconds: 1_200)
        let partA = SessionRecord(name: "Part A", workType: .deepWork, start: t0.addingTimeInterval(1_000),
                                  end: t0.addingTimeInterval(1_600), workSeconds: 600, threadID: orig.threadID)
        let partB = SessionRecord(name: "Part B", workType: .deepWork, start: t0.addingTimeInterval(1_600),
                                  end: t0.addingTimeInterval(2_200), workSeconds: 600)
        let split = SessionStoreCorrectionState(
            id: UUID(), sequence: 1, threadID: orig.threadID, correction: .removed,
            archiveSnapshot: nil,
            originalFields: SessionStoreCorrectionState.ActiveFields(name: "Orig", workType: .deepWork),
            archiveRecordIDs: [orig.id],
            removedRecords: [orig], addedRecords: [partA, partB], madeAt: t0.addingTimeInterval(2_300)
        )
        let engine = SelfTest.makeEngine(TestClock(t0))
        let out = CorrectionRetention.applying([retired], to: engine.snapshot(),
                                               fields: [split], surviving: [partA, partB])
        guard let kept = out.fields.first else {
            return ["surviving split correction was dropped"]
        }
        expect(kept.removedRecords == [orig], "removedRecords should be preserved", &problems)
        expect(kept.addedRecords == [partA, partB], "addedRecords should be preserved", &problems)
        expect(kept.restructure == .split, "restructure kind should remain .split, got \(String(describing: kept.restructure))", &problems)
        return problems
    }

    private static func threadAppsSkipBreakBetweenStretches() -> [String] {
        var problems: [String] = []
        let dir = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let t0 = SelfTest.base
        let threadID = UUID()
        let first = SessionRecord(name: "Deep work", workType: .deepWork,
                                  start: t0, end: t0.addingTimeInterval(3_600),
                                  workSeconds: 3_600, threadID: threadID)
        let resumedAt = t0.addingTimeInterval(3 * 3_600)
        let now = t0.addingTimeInterval(3.5 * 3_600)
        let archive = SessionArchive(directory: dir, now: { now })
        if let err = archive.append(first) { return ["append failed: \(err)"] }
        let usage = AppUsageArchive(directory: dir, now: { now })
        usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                     start: t0, end: t0.addingTimeInterval(3_600)))
        usage.record(AppUsageSession(bundleID: "com.apple.Safari", appName: "Safari",
                                     start: t0.addingTimeInterval(3_600), end: resumedAt))
        usage.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                     start: resumedAt, end: now))
        let running = RunningThread(threadID: threadID, name: "Deep work", workType: .deepWork,
                                    start: resumedAt, worked: 1_800)
        let stats = ThreadStats(sessions: archive, usage: usage, now: { now })
        guard let summary = stats.threads(on: t0, running: running).first else {
            return ["thread summary missing"]
        }
        let apps = stats.apps(for: summary, on: t0)
        expect(apps.primary?.appName == "Xcode", "primary should be Xcode, got \(apps.primary?.appName ?? "nil")", &problems)
        expect(!apps.side.contains { $0.appName == "Safari" },
               "break-time Safari must not leak into thread apps, got \(apps.side.map(\.appName))", &problems)
        return problems
    }

    private static func weekendSearchInSundayFirstCalendar() -> [String] {
        var problems: [String] = []
        var usCal = Calendar(identifier: .gregorian)
        usCal.locale = Locale(identifier: "en_US")
        usCal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        usCal.firstWeekday = 1
        guard let wed = usCal.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 12)) else {
            return ["could not build Wednesday anchor"]
        }
        let parsed = SearchQuery.parse("last weekend", now: wed, calendar: usCal, apps: [:], categories: [])
        guard let span = parsed.span,
              let endDay = usCal.date(byAdding: .second, value: -1, to: span.end) else {
            return ["last weekend did not parse to a span"]
        }
        let startWD = usCal.component(.weekday, from: span.start)
        let endWD = usCal.component(.weekday, from: endDay)
        expect(startWD == 7 && endWD == 1,
               "last weekend should span Saturday (7) to Sunday (1), got \(startWD) to \(endWD)", &problems)
        return problems
    }

    private static func catalogSnapshotsObservedOnCallerThread() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            var observedOnMain = false
            let catalog = InstalledAppCatalog(
                discoverStandard: { [] },
                discoverSpotlight: { [] },
                observed: {
                    observedOnMain = Thread.isMainThread
                    return [InstalledApplication(bundleID: "com.test.app", name: "TestApp", url: nil)]
                }
            )
            catalog.refresh()
            expect(observedOnMain, "observed() must be snapshotted on the main thread before async work", &problems)
            return problems
        }
    }
}
