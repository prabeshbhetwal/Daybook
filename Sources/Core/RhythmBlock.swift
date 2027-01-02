import Foundation

/// Three clock hours of a day: how much app use fell in them, how much of it
/// was during focus, and which app led. Eight of them answer "when did I
/// focus?" where 24 thin hourly bars said only "when was the Mac on?".
struct RhythmBlock: Identifiable, Equatable {
    let start: Date
    let end: Date
    /// All recorded app use in the block.
    let seconds: TimeInterval
    /// The part of `seconds` during focus, as the daily goal counts it.
    let focusSeconds: TimeInterval
    var topBundleID: String?
    var topAppName: String?
    /// The app used most during the block's focus, which need not be the top app.
    var focusAppName: String?
    /// Still to come: drawn as an outline, never as an empty block.
    let isAhead: Bool
    var id: Date { start }
    var otherSeconds: TimeInterval { max(0, seconds - focusSeconds) }
}

extension Rhythm {
    static func blockRanges(on day: Date, calendar: Calendar) -> [DateInterval] {
        let midnight = calendar.startOfDay(for: day)
        guard let nextMidnight = SessionRecord.dayBounds(day, calendar: calendar)?.end else { return [] }
        let starts = stride(from: 0, to: 24, by: 3).compactMap {
            calendar.date(bySettingHour: $0, minute: 0, second: 0, of: midnight)
        }
        return starts.enumerated().map { index, start in
            let end = index + 1 < starts.count ? starts[index + 1] : nextMidnight
            return DateInterval(start: start, end: end)
        }
    }

    /// Eight blocks from midnight, cut at clock hours 0, 3, 6 ... 21 so the
    /// labels stay true on a day whose clocks change. `focus` answers how
    /// much of an interval counted as focus; it is capped at the app use
    /// recorded there, which it can never exceed. `focusSpans` are the spans
    /// focus ran in, so the app named beside "Most focus" was used during it.
    static func blocks(segments: [TimelineSegment], day: Date, now: Date,
                       calendar: Calendar = .current,
                       focusSpans: [DateInterval] = [],
                       focus: (DateInterval) -> TimeInterval) -> [RhythmBlock] {
        blockRanges(on: day, calendar: calendar).map { range in
            let start = range.start, end = range.end
            var byApp: [String: TimeInterval] = [:]
            var focusByApp: [String: TimeInterval] = [:]
            var names: [String: String] = [:]
            var total: TimeInterval = 0
            for segment in segments {
                let overlap = min(segment.end, end).timeIntervalSince(max(segment.start, start))
                guard overlap > 0 else { continue }
                total += overlap
                byApp[segment.bundleID, default: 0] += overlap
                for span in focusSpans {
                    let inFocus = min(segment.end, end, span.end)
                        .timeIntervalSince(max(segment.start, start, span.start))
                    if inFocus > 0 { focusByApp[segment.bundleID, default: 0] += inFocus }
                }
                if names[segment.bundleID] == nil { names[segment.bundleID] = segment.appName }
            }
            let top = leader(byApp), focusTop = leader(focusByApp)
            let focused = total > 0 ? min(total, max(0, focus(range))) : 0
            return RhythmBlock(start: start, end: end, seconds: total, focusSeconds: focused,
                               topBundleID: top, topAppName: top.flatMap { names[$0] },
                               focusAppName: focusTop.flatMap { names[$0] },
                               isAhead: start >= now)
        }
    }

    private static func leader(_ byApp: [String: TimeInterval]) -> String? {
        byApp.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
    }

    /// The block to name in the headline: most focus, or, with none, most app
    /// use. Nil when nothing was recorded. Ties go to the earlier block.
    static func standout(_ blocks: [RhythmBlock]) -> (block: RhythmBlock, isFocus: Bool)? {
        if let best = blocks.filter({ $0.focusSeconds >= 60 }).max(by: { $0.focusSeconds < $1.focusSeconds }) {
            return (best, true)
        }
        guard let busiest = blocks.filter({ $0.seconds >= 60 }).max(by: { $0.seconds < $1.seconds }) else {
            return nil
        }
        return (busiest, false)
    }
}
