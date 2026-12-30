import SwiftUI

/// What the pointer has picked out, shared by the grid and the rows.
final class HistoryGridLink {
    #if DAYBOOK_VERIFICATION
    /// Geometry observations belong to one host. Other windows may flush
    /// their final layout while this grid is handling an event.
    var outlinedDays: Set<Date>?
    #endif
    @Published var span: DateInterval?   // cells inside stay at full strength
    @Published var day: Date?            // the cell the readout describes
    @Published var focusedSpan: DateInterval? // the row the keyboard is on

    /// Nothing pointed at, for when the grid or the tree leaves under the pointer.
    func clear() {
        span = nil
        day = nil
    }
}
