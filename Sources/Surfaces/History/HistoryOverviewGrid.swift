import SwiftUI

/// History's day grid where the column draws it, linked to the tree's rows: a
/// day or a month's name clicked opens in the tree below. A first week has none.
struct HistoryOverviewGrid: View, Equatable {
    let data: HistoryGridSnapshot
    let navigation: MainWindowModel
    let link: HistoryGridLink

    /// Months are rows, or lie under year rows, only when the top is the whole
    /// record or a year; under a month or a week the name has no row to open.
    static func reachesMonths(_ rootLevel: HistoryLevel) -> Bool { rootLevel == .year || rootLevel == .month }

    /// A month's name clicked: its row, which History clips to the record.
    static func openMonth(_ month: DateInterval, in navigation: MainWindowModel, rootLevel: HistoryLevel) {
        guard reachesMonths(rootLevel) else { return }
        navigation.openHistory(place: HistoryPlace(level: .month, span: month))
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.data === rhs.data && lhs.navigation === rhs.navigation && lhs.link === rhs.link
    }

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("overview.body")
        #endif
        HistoryDayGridView(grid: data.grid, link: link, focusedSpan: nil,
                           onPickDay: { navigation.openHistory(day: $0) },
                           onPickMonth: HistoryOverviewGrid.reachesMonths(data.rootLevel)
                               ? { HistoryOverviewGrid.openMonth($0, in: navigation, rootLevel: data.rootLevel) } : nil,
                           calendar: data.calendar)
            .padding(.horizontal, HistoryRowLayout.inset)
            .onDisappear(perform: link.clear)
    }
}
