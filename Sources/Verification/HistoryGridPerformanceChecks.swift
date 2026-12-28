import AppKit
import SwiftUI

enum HistoryGridPerformanceChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Moving between History grid days redraws only the outlines and readout", withinMonth),
        ("Crossing History grid months redraws only the months whose shading changes", betweenMonths),
    ]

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
        let host = NSHostingView(rootView: HistoryDayGridView(grid: grid, link: link, focusedSpan: nil,
                                                             onPickDay: { _ in }, onPickMonth: nil, calendar: calendar)
            .transaction { $0.disablesAnimations = true })
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        HistoryPerformance.enabled = true
        HistoryPerformance.counts.removeAll()
        defer {
            window.orderOut(nil)
            window.close()
            HistoryPerformance.outlinedDays = nil
            HistoryPerformance.enabled = false
            HistoryPerformance.counts.removeAll()
        }
        window.contentView = host
        window.orderFront(nil)
        HistoryPerformance.settle(host)
        var problems: [String] = []
        expect(HistoryPerformance.counts["grid.body", default: 0] > 0, "the grid never drew", &problems)
        HistoryPerformance.counts.removeAll()
        HistoryPerformance.outlinedDays = []
        if crossesMonth {
            link.span = grid.blocks[1].month
            link.day = grid.blocks[1].cells[0].day
        } else {
            link.day = grid.blocks[0].cells[1].day
        }
        HistoryPerformance.settle(host)
        let work = HistoryPerformance.counts
        expect(work["grid.body", default: 0] == 0, "the whole grid redrew on hover: \(work)", &problems)
        let months = work["grid.month.body", default: 0]
        if crossesMonth {
            expect(months == 2, "a cross-month move should redraw two shaded blocks: \(work)", &problems)
        } else {
            expect(months == 0, "a move inside a month redrew its cells: \(work)", &problems)
            let affected = Set(grid.blocks[0].cells.prefix(2).map(\.day))
            expect(HistoryPerformance.outlinedDays == affected,
                   "only the two affected days should draw outlines: \(String(describing: HistoryPerformance.outlinedDays))",
                   &problems)
        }
        expect(work["grid.readout.body", default: 0] == 1, "the readout should draw once: \(work)", &problems)
        return problems
    }
}
