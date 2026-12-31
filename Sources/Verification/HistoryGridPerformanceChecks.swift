import AppKit
import SwiftUI

enum HistoryGridPerformanceChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Moving between History grid days redraws only the outlines and readout", withinMonth),
        ("Crossing History grid months redraws only the months whose shading changes", betweenMonths),
        ("Opening a History month draws the overview grid at most once", openingMonth),
    ]

    static let interactionTests: [(String, () -> [String])] = [
        ("The first live grid update reuses unchanged ink and spotlight", firstLiveUpdate),
        ("History month input covers half gaps and skips blank corners", HistoryGridViewChecks.monthInputGeometry),
        ("History day controls preserve dates, labels, hover, click and keyboard activation", dayControls)
    ]

    private static func dayControls() -> [String] {
        MainActor.assumeIsolated {
            let calendar = HistoryTreeChecks.calendar
            let today = HistoryTreeChecks.date(11, 15)
            let rows = [HistoryTreeChecks.row(10, 30, focused: 600, sessions: 1)]
            let top = HistoryTreeBuilder.top(days: rows, today: today, calendar: calendar)
            let index = HistoryTreeBuilder.index(rows, calendar: calendar)
            guard let block = HistoryDayGridBuilder.grid(top: top, byDate: index, calendar: calendar)?.blocks.last,
                  let cell = block.cells.first(where: \.isToday) else { return ["Missing month fixture"] }
            let link = HistoryGridLink()
            let days = HistoryGridDays(leadingBlanks: block.leadingBlanks, hitSize: 15)
            var picks: [Date] = []
            let input = HistoryGridMonthInput(block: block, days: days, cellSize: 12, calendar: calendar,
                                              link: link, onPickDay: { picks.append($0) }, month: HistoryGridLink.Month())
            return hosted(input, size: days.size(count: block.cells.count)) { host in
                func month(in view: NSView) -> HistoryGridMonthInput.MonthView? {
                    if let found = view as? HistoryGridMonthInput.MonthView { return found }
                    return view.subviews.compactMap(month).first
                }
                guard let view = month(in: host), let window = view.window else { return ["Missing day controls"] }
                let buttons = view.subviews.compactMap { $0 as? NSButton }
                let label = HistoryGridWords.spokenDay(cell, calendar: calendar)
                let expected = HistoryDayGridView.recordedCells(block).map { HistoryGridWords.spokenDay($0, calendar: calendar) }
                let children = (view.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityProtocol }
                guard buttons.compactMap({ $0.accessibilityLabel() }) == expected,
                      children.compactMap({ $0.accessibilityLabel() }) == expected,
                      let day = children.first(where: { $0.accessibilityLabel() == label }),
                      let button = buttons.first(where: { $0.accessibilityLabel() == label }),
                      day.accessibilityRole() == .button, day.accessibilityPerformPress() == true else {
                    return ["Day controls lost their dates, order, spoken labels or VoiceOver press action"]
                }
                let point = NSPoint(x: button.frame.midX, y: button.frame.midY)
                guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2,
                                                 windowNumber: window.windowNumber, context: nil, characters: " ",
                                                 charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)
                else { return ["Could not construct keyboard event"] }
                view.updatePointer(at: point)
                guard link.day == today, link.span == block.month,
                      view.view(view, stringForToolTip: 0, point: point, userData: nil)
                        == HistoryGridWords.readout(cell, calendar: calendar) else {
                    return ["Hover and tooltip did not reach today's button"]
                }
                view.updatePointer(at: CGPoint(x: -1, y: point.y))
                guard link.day == nil, link.span == nil else { return ["Hover persisted outside the month"] }
                if button.canBecomeKeyView, !window.makeFirstResponder(button) || window.firstResponder !== button {
                    return ["Day control could not take keyboard focus"]
                }
                button.performClick(nil)
                button.keyDown(with: key)
                return picks == [today, today, today] ? [] : ["Day activation picked \(picks)"]
            }
        }
    }

    static let layoutTests: [(String, () -> [String])] = [
        ("History reuses month measurements while wrapping and placing the grid", reusesMeasurements),
        ("Opening a year of History draws only today's outline", openingYear),
    ]

    private static func reusesMeasurements() -> [String] {
        var problems: [String] = []
        var cache = HistoryGridFlowCache()
        var measurements = 0
        func measure() -> [CGSize] {
            measurements += 1
            return [CGSize(width: 70, height: 90), CGSize(width: 80, height: 100), CGSize(width: 60, height: 90)]
        }
        let wide = cache.plan(fitting: nil, spacing: 10, mostPerRow: 6, measure: measure)
        let narrow = cache.plan(fitting: 160, spacing: 10, mostPerRow: 6, measure: measure)
        let placed = cache.plan(fitting: narrow.size.width, spacing: 10, mostPerRow: 6, measure: measure)
        expect(measurements == 1, "three layout requests measured the children \(measurements) times", &problems)
        expect(wide.size == CGSize(width: 230, height: 100) && narrow.size == CGSize(width: 160, height: 200)
               && narrow.frames == placed.frames && placed.frames.last?.origin == CGPoint(x: 0, y: 110),
               "unexpected wraps \(wide.frames) and \(placed.frames)", &problems)
        let zoomed = cache.plan(fitting: 160, spacing: 14, mostPerRow: 6) {
            measurements += 1
            return [CGSize(width: 100, height: 120), CGSize(width: 112, height: 140)]
        }
        expect(measurements == 2 && zoomed.size == CGSize(width: 112, height: 274),
               "zoom reused stale measurements: \(measurements) passes, frames \(zoomed.frames)", &problems)

        let days = HistoryGridDays(leadingBlanks: 6, hitSize: 22.5)
        expect(days.origin(at: 0) == CGPoint(x: 0, y: 135) && days.origin(at: 1) == CGPoint(x: 22.5, y: 0)
               && days.size(count: 31) == CGSize(width: 135, height: 157.5),
               "a six-column month misplaced its first week at \(days.origin(at: 0)), \(days.origin(at: 1))", &problems)
        return problems
    }

    private static func openingYear() -> [String] {
        MainActor.assumeIsolated {
            let calendar = HistoryTreeChecks.calendar
            let today = HistoryTreeChecks.date(11, 15)
            let days = [HistoryTreeChecks.row(12, 1, year: 2025, focused: 600, sessions: 1),
                        HistoryTreeChecks.row(11, 15, focused: 1_200, sessions: 1)]
            let top = HistoryTreeBuilder.top(days: days, today: today, calendar: calendar)
            let index = HistoryTreeBuilder.index(days, calendar: calendar)
            guard let grid = HistoryDayGridBuilder.grid(top: top, byDate: index, calendar: calendar),
                  grid.blocks.count == 12 else { return ["the fixture did not cover twelve months"] }
            let link = HistoryGridLink()
            let view = HistoryDayGridView(grid: grid, link: link, navigation: MainWindowModel(),
                                          rootLevel: top.rootLevel, calendar: calendar)
            link.outlinedDays = []
            return hosted(view, size: CGSize(width: 900, height: 600)) { _ in
                var problems: [String] = []
                let work = HistoryPerformance.counts
                expect(work["grid.month.body", default: 0] >= grid.blocks.count
                       && work["grid.measure", default: 0] > 0, "the months never laid out: \(work)", &problems)
                expect(link.outlinedDays == [today],
                       "opening the grid drew outlines for \(String(describing: link.outlinedDays))", &problems)
                return problems
            }
        }
    }

    private final class LiveGrid: ObservableObject {
        @Published var grid: HistoryDayGrid
        @Published var showing = true
        init(_ grid: HistoryDayGrid) { self.grid = grid }
    }

    private struct LiveGridHost: View {
        @ObservedObject var data: LiveGrid
        let link: HistoryGridLink
        let calendar: Calendar
        let navigation = MainWindowModel()

        var body: some View {
            if data.showing {
                HistoryDayGridView(grid: data.grid, link: link, navigation: navigation,
                                   rootLevel: .week, calendar: calendar)
            }
        }
    }

    private static func firstLiveUpdate() -> [String] {
        MainActor.assumeIsolated {
            let calendar = HistoryTreeChecks.calendar
            let today = HistoryTreeChecks.date(11, 15)
            let days = [HistoryTreeChecks.row(12, 1, year: 2025, focused: 600, sessions: 1),
                        HistoryTreeChecks.row(11, 15, focused: 1_200, sessions: 1)]
            let top = HistoryTreeBuilder.top(days: days, today: today, calendar: calendar)
            let index = HistoryTreeBuilder.index(days, calendar: calendar)
            guard let grid = HistoryDayGridBuilder.grid(top: top, byDate: index, calendar: calendar),
                  grid.blocks.count == 12 else { return ["the fixture did not cover twelve months"] }
            let data = LiveGrid(grid)
            let view = LiveGridHost(data: data, link: HistoryGridLink(), calendar: calendar)
            return hosted(view, size: CGSize(width: 900, height: 600)) { host in
                guard settledOverview(host) else { return ["the first grid layout did not settle"] }
                var problems: [String] = []
                let live = HistoryTreeChecks.row(11, 15, focused: 1_201, sessions: 1)
                // AppKit may relayout a window while another host starts. Track real month updates on this grid.
                view.link.changedMonths = []
                HistoryPerformance.counts.removeAll()
                data.grid = HistoryDayGridBuilder.patching(grid, live: live, today: today, calendar: calendar)
                HistoryPerformance.settle(host)
                let work = HistoryPerformance.counts
                expect(work["grid.body", default: 0] > 0 && work["grid.month.body", default: 0] <= grid.blocks.count
                       && view.link.changedMonths == [grid.blocks.last!.id],
                       "the first live update should change only the current month: \(work)", &problems)
                expect(work["grid.spotlight.write", default: 0] == 0 && work["grid.ink.raster", default: 0] == 0
                       && work["grid.button.new", default: 0] == 0,
                       "the update did work despite unchanged spotlight and shades: \(work)", &problems)

                let changedShade = HistoryTreeChecks.row(11, 15, focused: 7_200, sessions: 1)
                view.link.changedMonths = []
                HistoryPerformance.counts.removeAll()
                data.grid = HistoryDayGridBuilder.patching(grid, live: changedShade, today: today, calendar: calendar)
                HistoryPerformance.settle(host)
                let shadeWork = HistoryPerformance.counts
                expect(shadeWork["grid.ink.raster", default: 0] == 1 && shadeWork["grid.button.new", default: 0] == 0
                       && view.link.changedMonths == [grid.blocks.last!.id],
                       "only the month with the new shade should rebuild its ink: \(shadeWork)", &problems)
                guard let block = data.grid.blocks.last, let cell = block.cells.first(where: \.isToday) else {
                    return problems + ["the live day disappeared"]
                }
                let month = view.link.month(block.id, in: data.grid)
                let label = HistoryGridWords.spokenDay(cell, calendar: calendar)
                guard let initial = month.active, let button = initial.subviews.compactMap({ $0 as? NSButton })
                    .first(where: { $0.accessibilityLabel() == label }) else {
                    return problems + ["the reused button did not speak the new duration"]
                }
                button.highlight(true)
                data.showing = false
                HistoryPerformance.settle(host)
                expect(month.active == nil && month.detached === initial && initial.window == nil,
                       "opening a day left the grid controls active", &problems)
                HistoryPerformance.counts.removeAll()
                data.showing = true
                HistoryPerformance.settle(host)
                let reuse = HistoryPerformance.counts
                expect(month.active === initial && month.detached == nil && button.window === host.window
                       && button.cell?.isHighlighted == false && reuse["grid.button.new", default: 0] == 0
                       && reuse["grid.ink.raster", default: 0] == 0,
                       "the grid lost its controls or kept an old press on return: \(reuse)", &problems)
                let point = CGPoint(x: button.frame.midX, y: button.frame.midY)
                initial.updatePointer(at: point)
                expect(view.link.day == today && initial.view(initial, stringForToolTip: 0, point: point, userData: nil)
                       == HistoryGridWords.readout(cell, calendar: calendar),
                       "the returned month did not restore the day's hover text", &problems)
                initial.updatePointer(at: CGPoint(x: -1, y: point.y))
                return problems
            }
        }
    }

    private static func withinMonth() -> [String] {
        MainActor.assumeIsolated {
            check(crossesMonth: false)
        }
    }

    private static func betweenMonths() -> [String] {
        MainActor.assumeIsolated {
            check(crossesMonth: true)
        }
    }

    private static func openingMonth() -> [String] {
        AskLookupChecks.withFixture(extraThesisDays: 90) { fixture, problems in
            MainActor.assumeIsolated {
                let store = fixture.store
                let navigation = MainWindowModel(store: store)
                navigation.open(tab: .review)
                let settings = SettingsModel(store: fixture.engine.store, isTrackingEnabled: true, onChange: {},
                                             onTrackingChanged: { _ in }, dataDirectory: fixture.directories[0],
                                             backupRoot: fixture.directories[0])
                guard let month = store.historyRows(under: nil).last, month.place.level == .month else {
                    problems.append("the fixture has no month to open")
                    return
                }
                let view = HistoryWorkspace(store: store, navigation: navigation, settings: settings)
                problems += hosted(view, size: CGSize(width: 1_200, height: 800)) { host in
                    var failures: [String] = []
                    // The initial window can still be publishing its first
                    // layout when the offscreen host finishes its first flush.
                    // Measure selection between two settled layouts.
                    guard settledOverview(host) else { return ["the initial overview did not settle"] }
                    guard let initial = store.historyOverview() else { return ["no overview to measure"] }
                    HistoryPerformance.counts.removeAll()
                    navigation.openHistory(place: month.place)
                    guard settledOverview(host, afterSelection: true) else {
                        return ["month selection did not settle: \(HistoryPerformance.counts)"]
                    }
                    expect(navigation.historyOpen.last == month.place, "the selected month did not open", &failures)
                    expect(store.historyOverview() === initial, "opening the month replaced the unchanged overview", &failures)
                    let draws = HistoryPerformance.counts["grid.body", default: 0]
                    expect(draws <= 1, "opening a month drew the overview grid \(draws) times: \(HistoryPerformance.counts)", &failures)
                    return failures
                }
            }
        }
    }

    @MainActor
    static func settledOverview(_ host: NSView, afterSelection: Bool = false) -> Bool {
        let keys = ["workspace.body", "tree.body", "overview.body", "grid.body", "scroll.request", "row.body"]
        var previous: [Int] = []
        var quietSince = ProcessInfo.processInfo.systemUptime
        return InstalledAppCatalog.turnRunLoop(until: {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let counts = HistoryPerformance.counts
            let work = keys.map { counts[$0, default: 0] }
            let now = ProcessInfo.processInfo.systemUptime
            if work != previous {
                quietSince = now
                previous = work
            }
            let signal = afterSelection ? "scroll.request" : "grid.body"
            return counts[signal, default: 0] > 0 && now - quietSince >= 2.0 / 60
        }, timeout: 5)
    }

    @MainActor
    private static func check(crossesMonth: Bool) -> [String] {
        let calendar = HistoryTreeChecks.calendar
        let today = HistoryTreeChecks.date(11, 15)
        let days = [HistoryTreeChecks.row(8, 1, focused: 3_600, sessions: 1),
                    HistoryTreeChecks.row(11, 15, focused: 3_600, sessions: 1)]
        let top = HistoryTreeBuilder.top(days: days, today: today, calendar: calendar)
        guard let grid = HistoryDayGridBuilder.grid(top: top, byDate: HistoryTreeBuilder.index(days, calendar: calendar),
                                                   calendar: calendar),
              grid.blocks.count >= 3, grid.blocks[0].cells.count >= 2 else {
            return ["the fixture did not build enough grid cells"]
        }
        let link = HistoryGridLink()
        link.span = grid.blocks[0].month
        link.day = grid.blocks[0].cells[0].day
        let view = HistoryDayGridView(grid: grid, link: link, navigation: MainWindowModel(),
                                      rootLevel: .week, calendar: calendar)
        return hosted(view, size: CGSize(width: 800, height: 400)) { host in
            var problems: [String] = []
            expect(HistoryPerformance.counts["grid.body", default: 0] > 0, "the grid never drew", &problems)
            HistoryPerformance.counts.removeAll()
            link.outlinedDays = []
            if crossesMonth {
                link.span = grid.blocks[1].month
                link.day = grid.blocks[1].cells[0].day
            } else {
                link.day = grid.blocks[0].cells[1].day
            }
            HistoryPerformance.settle(host)
            let work = HistoryPerformance.counts
            expect(work["grid.body", default: 0] == 0, "the whole grid redrew on hover: \(work)", &problems)
            expect(work["grid.ink.raster", default: 0] == 0, "hover rebuilt the month ink: \(work)", &problems)
            let months = work["grid.month.body", default: 0]
            if crossesMonth {
                expect(months == 2, "a cross-month move should redraw two shaded blocks: \(work)", &problems)
            } else {
                expect(months == 0, "a move inside a month redrew its cells: \(work)", &problems)
                // The overlay moves its single stroke, with no transparent
                // stroke drawn to clear the previously pointed day.
                expect(link.outlinedDays == [grid.blocks[0].cells[1].day],
                       "only the destination should draw an outline: \(String(describing: link.outlinedDays))",
                       &problems)
            }
            expect(work["grid.readout.body", default: 0] == 1, "the readout should draw once: \(work)", &problems)
            return problems
        }
    }

    @MainActor
    private static func hosted<V: View>(_ view: V, size: CGSize, check: (NSView) -> [String]) -> [String] {
        HistoryPerformance.enabled = true
        HistoryPerformance.counts.removeAll()
        let host = NSHostingView(rootView: view.transaction {
            $0.disablesAnimations = true
            $0.animation = nil
        })
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -10_000, y: -10_000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.close()
            HistoryPerformance.enabled = false
            HistoryPerformance.counts.removeAll()
        }
        window.contentView = host
        window.orderFront(nil)
        HistoryPerformance.settle(host)
        return check(host)
    }
}
