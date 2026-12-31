import AppKit
import Combine
import Darwin
import SwiftUI

/// Offscreen timings and work counts. This file and the call sites are compiled
/// only for verification. Never opens the normal app or a user's archive.
enum HistoryPerformance {
    static var enabled = false
    static var counts: [String: Int] = [:]
    static var times: [String: UInt64] = [:]
    static weak var hoverLink: HistoryGridLink?
    // Other offscreen windows may finish a layout during a hosted check.
    static weak var measuredStore: SessionStore?
    static var openDayEntries: [DayEntry]?
    private static var readyPeriod: InsightReadingKey?

    static func periodRendered(_ key: InsightReadingKey?) {
        if enabled { readyPeriod = key }
    }
    enum Omission: String { case none, grid, rows }
    static var omission = Omission.none
    private static var monthTrace: [String]?
    private static let traceEvents: Set<String> = ["nav.publish", "store.publish", "scroll.request",
                                          "tree.body", "grid.body", "overview.body", "rail.body",
                                          "flush.layout", "flush.display", "flush.events",
                                          "scope.insights"]

    @MainActor static func capture(_ link: HistoryGridLink, navigation: MainWindowModel) {
        guard enabled else { return }
        if let measuredStore, navigation.store !== measuredStore { return }
        if hoverLink !== link { link.initialFocus = link.focusedSpan }
        hoverLink = link
    }

    static func captureOpenDay(_ entries: [DayEntry], store: SessionStore) {
        guard enabled, measuredStore === store else { return }
        openDayEntries = entries
    }

    static func count(_ name: String, store: SessionStore? = nil) {
        guard enabled else { return }
        if let store, let measuredStore, measuredStore !== store { return }
        counts[name, default: 0] += 1
        if let entries = monthTrace?.count, entries < 120, traceEvents.contains(name) { monthTrace?.append(name) }
    }

    static func begin(_ name: String, store: SessionStore? = nil) -> UInt64? {
        guard enabled else { return nil }
        if let store, let measuredStore, measuredStore !== store { return nil }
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
        defer {
            enabled = false
            readyPeriod = nil
            omission = .none
            monthTrace = nil
        }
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
        func take(_ name: String, layout: NSView? = nil, _ action: () -> Void) {
            counts.removeAll(keepingCapacity: true)
            times.removeAll(keepingCapacity: true)
            readyPeriod = nil
            if name.hasPrefix("day-review-") { counts["correction.recordLookup"] = 0 }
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
        // The original three-trial profile and omissions remain comparable.
        // Explicit trials also exercise a return, live selection changes and search.
        let arguments = CommandLine.arguments
        let trialFlag = arguments.firstIndex(of: "--history-trials")
        var trials = 3
        if let trialFlag {
            guard let raw = arguments.dropFirst(trialFlag + 1).first, let count = Int(raw), count > 0 else {
                throw Failure(message: "--history-trials needs a positive count")
            }
            trials = count
        }
        var variants = Array(repeating: Omission.none, count: trials)
        if arguments.contains("--history-ablation") { variants += [.grid, .rows] }
        func runTrial(_ trial: Int, _ variant: Omission) throws {
            var settings: SettingsModel!
            var clock: TestClock!
            defer { store = nil }
            omission = variant
            let measureReview = variant == .none && arguments.contains("--history-day-review")
            let suffix = variant == .none ? "" : "-without-\(variant.rawValue)"
            let suite = "fc-selftest-history-performance-\(trial)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else {
                throw Failure(message: "could not create isolated preferences")
            }
            let preferences = PersistenceStore(defaults: defaults)
            clock = TestClock(now.addingTimeInterval(-900))
            let trialClock = clock!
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
                // Editing a fixture note must not change the next trial.
                let metadata = measureReview
                    ? SessionMetadataArchive(directory: directory.appendingPathComponent("review-\(trial)")) : nil
                store = SessionStore(engine: engine, schedulesTicker: false, metadataArchive: metadata,
                                     now: { trialClock.value })
                let tracker = AppUsageTracker(archive: usage, ownBundleID: FocusConstants.bundleIdentifier,
                                              idle: .disabled, now: { trialClock.value })
                tracker.appActivated(bundleID: "com.apple.TextEdit", name: "TextEdit")
                store.attach(tracker: tracker, usage: usage)
                settings = SettingsModel(store: preferences, isTrackingEnabled: true, onChange: {},
                                         onTrackingChanged: { _ in }, dataDirectory: directory, backupRoot: directory)
            }
            let navigation = MainWindowModel(store: store)
            let publications = [
                navigation.objectWillChange.sink { Self.count("nav.publish") },
                store.objectWillChange.sink { Self.count("store.publish") }
            ]
            defer { publications.forEach { $0.cancel() } }
            let window = NSWindow(contentRect: NSRect(x: -4_000, y: -4_000, width: 1200, height: 800),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            func openHistory() {
                hoverLink = nil
                let opening = begin("open.navigation")
                navigation.open(tab: .review)
                end("open.navigation", opening)
                let install = begin("open.host")
                window.contentView = NSHostingView(
                    rootView: HistoryWorkspace(store: store, navigation: navigation, settings: settings)
                        .transaction { transaction in
                            transaction.disablesAnimations = true
                            transaction.animation = nil
                        })
                window.orderFront(nil)
                end("open.host", install)
                if let content = window.contentView { settle(content) }
            }
            // Keep the first settled layout and the fully populated rail as separate timings.
            func checkPeriod(_ name: String) throws {
                guard let host = window.contentView, let initial = samples[name]?.last else {
                    throw Failure(message: "missing layout for \(name)")
                }
                let calendar = store.periodCalendar
                let read = HistoryPeriodRail.reading(for: navigation.historyOpen.last, top: store.historyTop(), calendar: calendar)
                let key = store.insightCacheKey(scope: read.scope, anchor: read.anchor, limit: read.limit, calendar: calendar)
                let start = DispatchTime.now().uptimeNanoseconds
                let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                while readyPeriod != key && DispatchTime.now().uptimeNanoseconds - start < 10_000_000_000 {
                    settle(host)
                }
                try require(readyPeriod == key, "\(name) left the period rail incomplete or stale")
                samples[name + "-ready", default: []].append(Sample(
                    wall: initial.wall + Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                    cpu: initial.cpu + Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6,
                    work: counts, elapsed: times))
            }
            take("open" + suffix, openHistory)
            try require((samples["open" + suffix]?.last?.work["tree.body", default: 0] ?? 0) > 0, "History did not render")
            if trialFlag != nil, variant == .none {
                try checkPeriod("open")
                let path = navigation.historyOpen
                let summary = store.historySummary()
                let grid = store.historyDayGrid()
                guard let selected = path.last else { throw Failure(message: "missing initial History selection") }
                navigation.revealHistory(target: selected.id, focus: .row(selected))
                settle(window.contentView!)
                window.orderOut(nil)
                window.contentView = nil
                navigation.open(tab: .story)
                store.setReviewVisible(false)
                take("reopen", openHistory)
                try checkPeriod("reopen")
                try require(counts["tree.body", default: 0] > 0 && navigation.historyOpen == path
                            && navigation.historyFocus == .row(selected) && store.historySummary() == summary
                            && store.historyDayGrid() == grid, "reopening changed the History path, focus or figures")
            }
            let host = window.contentView!
            let offset = trialFlag == nil ? trial : trial % 3
            let target = calendar.date(byAdding: .day, value: -40 - offset, to: today)!
            let path = HistoryTreeBuilder.path(to: target, top: store.historyTop(), calendar: calendar)
            for level in [HistoryLevel.month, .week, .day] {
                guard let place = path.first(where: { $0.level == level }) else {
                    throw Failure(message: "missing \(level) in fixture path")
                }
                if level == .month && trial == 0 { monthTrace = [] }
                take("open-\(level)" + suffix, layout: host) {
                    let opening = begin("period.navigation")
                    navigation.openHistory(place: place)
                    end("period.navigation", opening)
                }
                if let trace = monthTrace {
                    print("HISTORY \(months)m month trace \(trace.joined(separator: " > "))")
                    monthTrace = nil
                }
                try require(navigation.historyOpen.last == place, "\(level) did not open")
                if trialFlag != nil, variant == .none, level != .day { try checkPeriod("open-\(level)") }
            }
            func scroll(_ name: String) throws {
                guard let scroll = scrollViews(in: host).max(by: { $0.frame.width < $1.frame.width }),
                      let document = scroll.documentView else { throw Failure(message: "missing History scroll view") }
                let clip = scroll.contentView
                var moved = 0
                for _ in 0..<8 {
                    let y = clip.bounds.origin.y
                    let bottom = max(0, document.frame.height - clip.bounds.height)
                    let next = y < bottom ? min(bottom, y + 110) : max(0, y - 180)
                    take(name, layout: host) {
                        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: next))
                        scroll.reflectScrolledClipView(clip)
                    }
                    if clip.bounds.origin.y != y { moved += 1 }
                }
                try require(moved > 0, "History scroll view did not move")
            }
            if trial == 0 {
                try scroll("scroll")
                take("all-history", layout: host) { navigation.navigateHistory(to: nil) }
                if trialFlag != nil { try checkPeriod("all-history") }
                guard let link = hoverLink, let grid = store.historyDayGrid(), let block = grid.blocks.first else {
                    throw Failure(message: "History grid did not render")
                }
                take("hover-enter", layout: host) { link.span = block.month }
                for cell in block.cells.prefix(12) {
                    take("hover", layout: host) { link.day = cell.day }
                }
                for block in grid.blocks.dropFirst() {
                    take("hover-month", layout: host) {
                        link.span = block.month
                        link.day = block.cells.first?.day
                    }
                }
                take("hover-exit", layout: host) { link.clear() }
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
            if trialFlag != nil, variant == .none {
                if navigation.historyOpen.last?.level != .day {
                    navigation.openHistory(day: target)
                    settle(host)
                }
                take("leave-day", layout: host) { _ = navigation.foldDeepestHistory() }
                try checkPeriod("leave-day")
                try require(counts["grid.body", default: 0] > 0 && counts["grid.button.new", default: 0] == 0
                            && counts["grid.ink.raster", default: 0] == 0,
                            "returning from a day recreated its calendar controls or unchanged artwork")
                guard navigation.historyOpen.last?.level == .week,
                      let month = HistoryTreeBuilder.pathToToday(top: store.historyTop(), calendar: calendar)
                        .first(where: { $0.level == .month }) else {
                    throw Failure(message: "could not return to the overview")
                }
                take("current-month", layout: host) { navigation.openHistory(place: month) }
                try checkPeriod("current-month")
                guard let before = store.historyDayGrid() else { throw Failure(message: "missing live grid") }
                take("minute-month", layout: host) {
                    trialClock.advance(60)
                    store.runTick()
                }
                try require(navigation.historyOpen.last == month && store.historyDayGrid() != before,
                            "the running session did not update its selected month")
                try require(counts["grid.body", default: 0] > 0 && counts["grid.month.body"] == 1,
                            "a minute change should redraw only today's month")
                try checkPeriod("minute-month")
                if trial == 0 { try scroll("overview-scroll") }
                let selection = navigation.historyOpen
                take("first-letter", layout: host) { store.setHistoryQuery("s") }
                try require(store.historySearchMatches().count == records.count, "broad search lost sessions")
                take("second-letter", layout: host) { store.setHistoryQuery("sa") }
                try require(store.historySearchMatches().count == records.count && counts["search.build"] == 0,
                            "refining the search changed matching sessions or rebuilt the index")
                take("clear-search", layout: host) { store.clearHistoryFilters() }
                take("app-filter", layout: host) { store.setHistoryApp("com.apple.Safari") }
                try require(store.historyAppLens()?.usedByDay.count == days, "app filter lost usage days")
                take("clear-app", layout: host) { store.clearHistoryFilters() }
                try require(!store.historyFilter.isActive && navigation.historyOpen == selection,
                            "clearing filters lost the selected month")
            }
            store.setReviewVisible(false)
            window.orderOut(nil)
            window.contentView = nil
            if measureReview, let id = records.last?.id {
                try require(store.metadataArchive.saveNote("Sample note", for: id) == .saved,
                            "could not prepare a fixture note")
                try require(store.changeNextStep(.save("Check the sample"), for: id, expecting: nil) == .saved,
                            "could not save a fixture step")
                guard let step = store.sessionMetadata(for: id)?.nextStep else {
                    throw Failure(message: "fixture step did not load")
                }
                take("day-review-open") {
                    let review = NSHostingView(rootView: DailyReviewView(store: store, navigation: navigation, date: today))
                    window.contentView = review
                    window.makeKeyAndOrderFront(nil)
                    settle(review)
                }
                try require(counts["dailyReview.snapshot", default: 0] > 0, "Day Review did not render")
                let review = window.contentView!
                let fields = editableFields(in: review)
                let accomplishment = fields.first { $0.placeholderString == "Add an accomplishment" }
                    ?? (fields.count == 1 ? fields.first : nil)
                if let field = accomplishment, window.makeFirstResponder(field),
                   let editor = window.firstResponder as? NSTextView {
                    for letter in "Sample" {
                        take("day-review-type", layout: review) {
                            editor.insertText(String(letter), replacementRange: editor.selectedRange())
                        }
                    }
                    try require(editor.string == "Sample", "typing did not reach the accomplishment editor")
                } else {
                    print("HISTORY \(months)m day-review-type skipped: field editor unavailable")
                }
                store.beginNoteEditing(for: id)
                store.setNoteDraft("Revised sample note", for: id)
                settle(review)
                var saved = false
                take("day-review-note", layout: review) { saved = store.saveNote(for: id) }
                try require(saved, "could not save the fixture note")
                take("day-review-complete", layout: review) {
                    saved = store.changeNextStep(.complete, for: id, expecting: step) == .saved
                }
                try require(saved, "could not complete the fixture step")
                var full: DailyReviewSnapshot!
                take("day-review-full") { full = store.dailyReviewSnapshot(on: today) }
                try require(counts["correction.recordLookup", default: 0] > 0, "no stretches to check for offers")
                try require(full.notes.contains { $0.id == id && $0.text == "Revised sample note" }
                            && full.completedSteps.contains { $0.recordID == id }, "review edits were not reflected")
                take("day-review-visible") { _ = store.dailyReviewSnapshot(on: today, includingCorrectionOffers: false) }
                try require(counts["correction.recordLookup", default: 0] == 0, "review looked up hidden offers")
                window.orderOut(nil)
                window.contentView = nil
            }
        }
        // The command-line host has no application event loop to drain
        // AppKit's autoreleased views and temporary archive objects for us.
        // Release one trial before constructing the next pair of windows.
        for (trial, variant) in variants.enumerated() {
            try autoreleasepool { try runTrial(trial, variant) }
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
            if readings.count >= 20 {
                let rank = Int(ceil(Double(readings.count) * 0.95)) - 1
                let wall = readings.map(\.wall).sorted()[rank]
                let cpu = readings.map(\.cpu).sorted()[rank]
                print(String(format: "HISTORY \(months)m \(name) p95 wall=%.2f cpu=%.2f", wall, cpu))
            }
        }
    }

    @MainActor
    static func settle(_ host: NSView) {
        for _ in 0..<3 {
            flush(host)
            let events = begin("flush.events")
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            end("flush.events", events)
        }
        flush(host)
    }

    @MainActor
    private static func flush(_ host: NSView) {
        let layout = begin("flush.layout")
        host.layoutSubtreeIfNeeded()
        end("flush.layout", layout)
        let display = begin("flush.display")
        host.displayIfNeeded()
        end("flush.display", display)
    }

    private static func pair(_ samples: [Double]) -> String {
        let sorted = samples.sorted()
        let middle = sorted.count / 2
        let median = (sorted[(sorted.count - 1) / 2] + sorted[middle]) / 2
        return String(format: "%.2f/%.2f", median, sorted.last!)
    }

    @MainActor
    private static func editableFields(in view: NSView) -> [NSTextField] {
        if let field = view as? NSTextField, field.isEditable { return [field] }
        return view.subviews.flatMap(editableFields(in:))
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
