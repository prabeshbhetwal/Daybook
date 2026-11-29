import Foundation

/// Regression checks for Stage 2 performance & scaling improvements:
/// `AppUsageSnapshot.replaceOverlay` bumps its revision for downstream caches,
/// and indexed journal replay preserves upsert/remove semantics exactly.
enum AuditStage2Checks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Patching an app usage snapshot in place advances its revision",
         replaceOverlayAdvancesRevision),
        ("Indexed app-usage journal replay preserves upsert, update, and removal order",
         indexedJournalReplayMatchesSemantics),
    ]

    private static func replaceOverlayAdvancesRevision() -> [String] {
        var problems: [String] = []
        let dir = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = TestClock(SelfTest.base)
        let usage = AppUsageArchive(directory: dir, now: { clock.value })
        let tracker = AppUsageTracker(archive: usage, ownBundleID: "fc.selftest.stage2",
                                      idle: .disabled, now: { clock.value })
        tracker.appActivated(bundleID: "com.apple.dt.Xcode", name: "Xcode")
        clock.advance(15)
        var snapshot = AppUsageSnapshot(archive: usage, tracker: tracker)
        let before = snapshot.revision
        clock.advance(15)
        let replaced = snapshot.replaceOverlay(with: tracker.usageOverlaySessions())
        expect(replaced, "replaceOverlay should succeed when the live record only extended", &problems)
        expect(snapshot.revision != before,
               "replaceOverlay must advance revision so caches invalidate, stayed \(before)", &problems)
        return problems
    }

    private static func indexedJournalReplayMatchesSemantics() -> [String] {
        var problems: [String] = []
        let dir = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let t0 = SelfTest.base
        let clock = TestClock(t0)
        let usage = AppUsageArchive(directory: dir, now: { clock.value })
        let a = AppUsageSession(bundleID: "com.test.a", appName: "A",
                                start: t0, end: t0.addingTimeInterval(60))
        let b = AppUsageSession(bundleID: "com.test.b", appName: "B",
                                start: t0.addingTimeInterval(60), end: t0.addingTimeInterval(120))
        expect(usage.checkpoint(a), "checkpoint a should succeed", &problems)
        expect(usage.checkpoint(b), "checkpoint b should succeed", &problems)
        var updatedA = a
        updatedA.end = t0.addingTimeInterval(90)
        expect(usage.checkpoint(updatedA), "updating a should succeed", &problems)
        var trimmedB = b
        trimmedB.end = b.start.addingTimeInterval(1) // below minimumSegment -> removes b
        expect(usage.checkpoint(trimmedB), "trimming b below minimum should remove it", &problems)

        let reloaded = AppUsageArchive(directory: dir, now: { clock.value })
        expect(reloaded.sessions.count == 1,
               "reloaded archive should contain only updated a, got \(reloaded.sessions.count)", &problems)
        expect(reloaded.sessions.first?.id == a.id && reloaded.sessions.first?.end == updatedA.end,
               "reloaded session a should carry the updated end timestamp", &problems)
        return problems
    }
}
