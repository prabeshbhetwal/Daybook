import Foundation

/// A bounded history of which dates each archive change can affect.
struct ArchiveChangeReach {
    private var changeReach: [(start: Date, revision: Int)] = []

    /// The newest change that could have altered anything before `end`: a
    /// day's reading holds while this stays the same, however much newer evidence
    /// arrives after it.
    func revision(reaching end: Date) -> Int {
        var low = 0
        var high = changeReach.count
        while low < high {
            let middle = (low + high) / 2
            if changeReach[middle].start < end { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? 0 : changeReach[low - 1].revision
    }

    /// Keeps only changes no later one reaches further back than, so starts
    /// and revisions both rise. Past the bound the two oldest become one that
    /// reaches as far back as either and is as new as both: a day may then be
    /// read again without need, never left stale.
    mutating func record(from start: Date, revision: Int) {
        while let last = changeReach.last, last.start >= start { changeReach.removeLast() }
        changeReach.append((start, revision))
        if changeReach.count > Self.limit {
            changeReach[1].start = changeReach[0].start
            changeReach.removeFirst()
        }
    }
    private static let limit = 512
}
