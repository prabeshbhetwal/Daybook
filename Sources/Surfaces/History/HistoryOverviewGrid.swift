import SwiftUI

/// History's day grid where the column draws it, linked to the tree's rows: a
/// day or a month's name clicked opens in the tree below. A first week has none.
struct HistoryOverviewGrid: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var navigation: MainWindowModel
    let link: HistoryGridLink

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("overview.body")
        #endif
        if let grid = store.historyDayGrid() {
            HistoryOverviewContent(grid: grid, rootLevel: store.historyTop().rootLevel, calendar: store.periodCalendar,
                                   navigation: navigation, link: link)
                .equatable()
                .onChange(of: focusedSpan, initial: true) { _, span in link.focusedSpan = span }
        }
    }

    /// The row the keyboard is on, which the grid marks as it marks a pointed row.
    private var focusedSpan: DateInterval? {
        if case .row(let place) = navigation.historyFocus { return place.span }
        return nil
    }

    /// Months are rows, or lie under year rows, only when the top is the whole
    /// record or a year; under a month or a week the name has no row to open.
    static func reachesMonths(_ rootLevel: HistoryLevel) -> Bool { rootLevel == .year || rootLevel == .month }

    /// A month's name clicked: its row, which History clips to the record.
    static func openMonth(_ month: DateInterval, in navigation: MainWindowModel, rootLevel: HistoryLevel) {
        guard reachesMonths(rootLevel) else { return }
        navigation.openHistory(place: HistoryPlace(level: .month, span: month))
    }
}

/// Store and navigation publications can leave the grid's drawing unchanged.
private struct HistoryOverviewContent: View, Equatable {
    let grid: HistoryDayGrid
    let rootLevel: HistoryLevel
    let calendar: Calendar
    let navigation: MainWindowModel
    let link: HistoryGridLink

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.grid == rhs.grid && lhs.rootLevel == rhs.rootLevel && lhs.calendar == rhs.calendar
            && lhs.navigation === rhs.navigation && lhs.link === rhs.link
    }

    var body: some View {
        HistoryDayGridView(grid: grid, link: link, focusedSpan: nil,
                           onPickDay: { navigation.openHistory(day: $0) },
                           onPickMonth: HistoryOverviewGrid.reachesMonths(rootLevel)
                               ? { HistoryOverviewGrid.openMonth($0, in: navigation, rootLevel: rootLevel) } : nil,
                           calendar: calendar)
            .padding(.horizontal, HistoryRowLayout.inset)
            .onDisappear(perform: link.clear)
    }
}
