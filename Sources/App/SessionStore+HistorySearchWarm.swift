import Foundation

/// Reads the record for search while History is open and nobody is typing yet,
/// a few sessions at a time, so the first letter finds it read. A search
/// typed sooner reads whatever is left itself.
extension SessionStore {
    /// Sessions read in one go.
    static let historySearchWarmSlice = 25
    /// Sessions looked at in one go, read already or not.
    static let historySearchWarmReach = 250
    /// Between slices, so clicks and typing come first.
    private static let historySearchWarmPause: TimeInterval = 0.02

    /// Starts again from the newest session; those already read cost nothing.
    func warmHistorySearch() {
        historySearchWarmPass &+= 1
        warmHistorySearchSoon(from: 0, pass: historySearchWarmPass)
    }

    private func warmHistorySearchSoon(from index: Int, pass: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.historySearchWarmPause) { [weak self] in
            guard let self, self.reviewVisible, self.historySearchWarmPass == pass,
                  let next = self.warmHistorySearchSlice(from: index) else { return }
            self.warmHistorySearchSoon(from: next, pass: pass)
        }
    }

    /// Reads the next few sessions and says where to go on from, nil at the end.
    /// Gathering the sessions is a slice of its own.
    func warmHistorySearchSlice(from index: Int) -> Int? {
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("search.warm")
        defer { HistoryPerformance.end("search.warm", measurement) }
        #endif
        let builds = historySearchIndexBuildCount
        let entries = historySearchEntries(HistorySearchIndex.Shape(workType: nil, everyStretch: false))
        guard historySearchIndexBuildCount == builds else { return 0 }
        let calendar = periodCalendar
        var usage = historySearchUsage()
        var dates: (day: Date, text: String)?
        var next = index
        var read = 0
        while next < entries.count, next - index < Self.historySearchWarmReach, read < Self.historySearchWarmSlice {
            let entry = entries[next]
            let before = historySearchTextBuildCount &+ historySearchAppReadCount
            _ = searchWords(of: entry, calendar: calendar, dates: &dates)
            _ = searchExtras(of: entry)
            if !entry.isBreak { _ = searchApps(of: entry, from: &usage) }
            if historySearchTextBuildCount &+ historySearchAppReadCount != before { read += 1 }
            next += 1
        }
        return next < entries.count ? next : nil
    }
}
