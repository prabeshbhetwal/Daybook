import SwiftUI

/// What the pointer has picked out, shared by the grid and the rows.
final class HistoryGridLink {
    #if DAYBOOK_VERIFICATION
    /// Geometry observations belong to one host. Other windows may flush
    /// their final layout while this grid is handling an event.
    var outlinedDays: Set<Date>?
    var initialFocus: DateInterval?
    var recordFocus: ((HistoryPlace, Bool) -> Void)?
    var changedMonths: [Date]?
    #endif
    @Published var span: DateInterval?   // cells inside stay at full strength
    @Published var day: Date?            // the cell the readout describes
    @Published var focusedSpan: DateInterval? // the row the keyboard is on

    /// Only detached controls and their artwork survive a trip into a day.
    @MainActor final class Month {
        let ink = HistoryGridMonthInk.RasterMemo()
        weak var active: HistoryGridMonthInput.MonthView?
        var detached: HistoryGridMonthInput.MonthView?
    }

    @MainActor private var months: [Date: Month] = [:]

    @MainActor func month(_ start: Date, in grid: HistoryDayGrid) -> Month {
        if let month = months[start] { return month }
        if months.count >= HistoryDayGridBuilder.maximumMonths {
            months = months.filter { date, _ in grid.blocks.contains { $0.id == date } }
        }
        let month = Month()
        months[start] = month
        return month
    }

    /// Nothing pointed at, for when the grid or the tree leaves under the pointer.
    func clear() {
        span = nil
        day = nil
    }
}
