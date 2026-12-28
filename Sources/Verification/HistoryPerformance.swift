import AppKit
import Darwin
import SwiftUI

/// Offscreen timings and work counts. This file and the call sites are compiled
/// only for verification. Never opens the normal app or a user's archive.
enum HistoryPerformance {
    static var enabled = false
    static var counts: [String: Int] = [:]
    static var times: [String: UInt64] = [:]
    static weak var hoverLink: HistoryGridLink?

    static func capture(_ link: HistoryGridLink) {
        if enabled { hoverLink = link }
    }

    static func count(_ name: String) {
        if enabled { counts[name, default: 0] += 1 }
    }

    static func begin(_ name: String) -> UInt64? {
        guard enabled else { return nil }
        count(name)
        return DispatchTime.now().uptimeNanoseconds
    }

    static func end(_ name: String, _ start: UInt64?) {
        guard let start else { return }
        times[name, default: 0] += DispatchTime.now().uptimeNanoseconds - start
    }

    private struct Sample {
        let wall: Double
        let cpu: Double
        let work: [String: Int]
        let elapsed: [String: UInt64]
    }

    @MainActor
    static func run() -> Bool {
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                             reason: "Daybook History measurement")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        setvbuf(stdout, nil, _IOLBF, 0)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        enabled = true
        defer { enabled = false }
        do {
            try profile(months: 5, visitsPerDay: 140)
            try profile(months: 36, visitsPerDay: 60)
            return true
        } catch {
            print("History measurement failed: \(error)")
            return false
        }
    }

    @MainActor
    private static func profile(months: Int, visitsPerDay: Int) throws {
        let directory = SelfTest.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let calendar = Calendar.current.forPeriods
        let now = calendar.date(from: DateComponents(year: 2026, month: 6, day: 24, hour: 14, second: 55))!
        let today = calendar.startOfDay(for: now)
        let first = calendar.date(byAdding: .month, value: -months, to: today)!
        let days = calendar.dateComponents([.day], from: first, to: today).day! + 1
        let visits = (0..<days).flatMap { index -> [AppUsageSession] in
            let day = calendar.date(byAdding: .day, value: index, to: first)!
            let apps = [("com.apple.Safari", "Safari"), ("com.apple.TextEdit", "TextEdit"),
                        ("com.apple.Terminal", "Terminal"), ("com.apple.dt.Xcode", "Xcode")]
            let interval = 12 * 3600 / visitsPerDay
            return (0..<visitsPerDay).compactMap { visit in
                let start = day.addingTimeInterval(Double(7 * 3600 + visit * interval))
                guard start < now else { return nil }
                let app = apps[visit % apps.count]
                return AppUsageSession(bundleID: app.0, appName: app.1, start: start,
                                       end: min(now, start.addingTimeInterval(Double(interval))))
            }
        }
        let records = (0..<700).map { index -> SessionRecord in
            let day = calendar.date(byAdding: .day, value: index * (days - 1) / 699, to: first)!
            let start = day.addingTimeInterval(Double((8 + index % 5) * 3600))
            let duration = Double(1_200 + (index % 7) * 120)
            let types: [WorkType] = [.deepWork, .admin, .learning, .meetings]
            return SessionRecord(name: "Sample work \(index % 19)", workType: types[index % types.count],
                                 start: start, end: start.addingTimeInterval(duration), workSeconds: duration)
        }
        let envelope = FixtureFactory.UsageFixtureEnvelope(metadata: AppUsageMetadata(accurateFrom: first),
                                                           sessions: visits)
        try JSONEncoder().encode(envelope).write(to: directory.appendingPathComponent("app-usage.json"))
        let seed = SessionArchive(directory: directory, calendar: calendar, now: { now })
        try require(seed.edit(adding: records) == nil, "could not seed sessions")
        print("HISTORY fixture months=\(months) sessions=\(records.count) visits=\(visits.count)")
        var samples: [String: [Sample]] = [:]
        defer { report(samples, months: months) }
        var store: SessionStore!
        var settings: SettingsModel!
        var clock: TestClock!
        func take(_ name: String, layout: NSView? = nil, _ action: () -> Void) {
            counts.removeAll(keepingCapacity: true)
            times.removeAll(keepingCapacity: true)
            let builds = store.map { ($0.historyTreeComputeCount, $0.historySearchIndexBuildCount) }
            let start = DispatchTime.now().uptimeNanoseconds
            let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            action()
            if let layout { settle(layout) }
            let elapsedCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu
            let elapsedWall = DispatchTime.now().uptimeNanoseconds - start
            if let builds, let store {
                counts["tree.build"] = store.historyTreeComputeCount - builds.0
                counts["search.build"] = store.historySearchIndexBuildCount - builds.1
            }
            samples[name, default: []].append(Sample(wall: Double(elapsedWall) / 1e6,
                                                       cpu: Double(elapsedCPU) / 1e6, work: counts, elapsed: times))
        }
        for trial in 0..<3 {
            let suite = "fc-selftest-history-performance-\(trial)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                throw Failure(message: "could not create isolated preferences")
            }
            let preferences = PersistenceStore(defaults: defaults)
            clock = TestClock(now.addingTimeInterval(-900))
            let trialClock = clock!
            store = nil
            var archive: SessionArchive!
            var usage: AppUsageArchive!
            take("archive-load") {
                archive = SessionArchive(directory: directory, calendar: calendar, now: { trialClock.value })
                usage = AppUsageArchive(directory: directory, calendar: calendar, now: { trialClock.value })
            }
            try require(archive.records.count == records.count, "session archive did not load the fixture")
            try require(usage.sessions.count == visits.count, "app usage archive did not load the fixture")
            take("store-setup") {
                let engine = SessionEngine(store: preferences, archive: archive,
                                           ownBundleID: FocusConstants.bundleIdentifier, schedulesDwell: false,
                                           now: { trialClock.value })
                _ = engine.start(workType: .deepWork, intent: "Live sample")
                trialClock.value = now
                store = SessionStore(engine: engine, schedulesTicker: false, now: { trialClock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                              idle: .disabled, now: { trialClock.value })
                tracker.appActivated(bundleID: "com.apple.TextEdit", name: "TextEdit")
                store.attach(tracker: tracker, usage: usage)
                settings = SettingsModel(store: preferences, isTrackingEnabled: true, onChange: {},
                                         onTrackingChanged: { _ in }, dataDirectory: directory, backupRoot: directory)
            }
            let navigation = MainWindowModel(store: store)
            let window = NSWindow(contentRect: NSRect(x: -4_000, y: -4_000, width: 1200, height: 800),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            hoverLink = nil
            take("open") {
                let opening = begin("open.navigation")
                navigation.open(tab: .review)
                end("open.navigation", opening)
                window.contentView = NSHostingView(
                    rootView: HistoryWorkspace(store: store, navigation: navigation, settings: settings)
                        .transaction { transaction in
                            transaction.disablesAnimations = true
                            transaction.animation = nil
                        })
                window.orderFront(nil)
                if let content = window.contentView { settle(content) }
            }
            try require((samples["open"]?.last?.work["tree.body", default: 0] ?? 0) > 0, "History did not render")
            let host = window.contentView!
            let target = calendar.date(byAdding: .day, value: -40 - trial, to: today)!
            let path = HistoryTreeBuilder.path(to: target, top: store.historyTop(), calendar: calendar)
            for level in [HistoryLevel.month, .week, .day] {
                guard let place = path.first(where: { $0.level == level }) else {
                    throw Failure(message: "missing \(level) in fixture path")
                }
                take("open-\(level)", layout: host) { navigation.openHistory(place: place) }
                try require(navigation.historyOpen.last == place, "\(level) did not open")
            }
            if trial == 0 {
                guard let scroll = scrollViews(in: host).max(by: { $0.frame.width < $1.frame.width }),
                      let document = scroll.documentView else { throw Failure(message: "missing History scroll view") }
                let clip = scroll.contentView
                var moved = 0
                for _ in 0..<8 {
                    let y = clip.bounds.origin.y
                    let bottom = max(0, document.frame.height - clip.bounds.height)
                    let next = y + 110 <= bottom ? y + 110 : max(0, y - 180)
                    take("scroll", layout: host) {
                        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: next))
                        scroll.reflectScrolledClipView(clip)
                    }
                    if clip.bounds.origin.y != y { moved += 1 }
                }
                try require(moved > 0, "History scroll view did not move")
                navigation.navigateHistory(to: nil)
                settle(host)
                guard let link = hoverLink, let grid = store.historyDayGrid(), let block = grid.blocks.first else {
                    throw Failure(message: "History grid did not render")
                }
                link.span = block.month
                settle(host)
                for cell in block.cells.prefix(12) {
                    take("hover", layout: host) { link.day = cell.day }
                }
                for block in grid.blocks.dropFirst() {
                    take("hover-month", layout: host) {
                        link.span = block.month
                        link.day = block.cells.first?.day
                    }
                }
                link.clear()
                settle(host)
                if let week = HistoryTreeBuilder.pathToToday(top: store.historyTop(), calendar: calendar).last {
                    navigation.openHistory(place: week)
                    settle(host)
                }
                let tickStart = Date()
                for second in 1...10 {
                    RunLoop.main.run(until: tickStart.addingTimeInterval(Double(second)))
                    trialClock.advance(1)
                    take("live", layout: host) { store.runTick() }
                }
            }
            store.setReviewVisible(false)
            window.orderOut(nil)
            window.contentView = nil
        }
    }

    private static func report(_ samples: [String: [Sample]], months: Int) {
        for name in samples.keys.sorted() {
            guard let readings = samples[name] else { continue }
            let work = Set(readings.flatMap { $0.work.keys }).sorted().map { key in
                let values = readings.map { $0.work[key, default: 0] }.sorted()
                return "\(key)=\(values[values.count / 2])/\(values.last!)"
            }.joined(separator: " ")
            let timed = Set(readings.flatMap { $0.elapsed.keys }).sorted().map { key in
                "\(key).ms=\(pair(readings.map { Double($0.elapsed[key, default: 0]) / 1e6 }))"
            }.joined(separator: " ")
            print("HISTORY \(months)m \(name) n=\(readings.count) wall=\(pair(readings.map(\.wall))) cpu=\(pair(readings.map(\.cpu))) \(work) \(timed)")
        }
    }

    @MainActor
    static func settle(_ host: NSView) {
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
    }

    private static func pair(_ samples: [Double]) -> String {
        let sorted = samples.sorted()
        let middle = sorted.count / 2
        let median = (sorted[(sorted.count - 1) / 2] + sorted[middle]) / 2
        return String(format: "%.2f/%.2f", median, sorted.last!)
    }

    @MainActor
    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews(in:))
    }

    private struct Failure: Error { let message: String }

    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(message: message) }
    }
}
