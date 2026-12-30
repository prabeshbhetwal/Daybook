import Foundation

/// A run of consecutive moments that record no deliberate work: unrecorded
/// intervals and app use outside any session.
///
/// A day with light focus but continuous app use produces far more of these
/// than sessions — the demo day was eleven quiet rows around two sessions —
/// which buries the work the story is about. Grouping them keeps every minute
/// available without letting it outnumber the day's actual content.
struct StoryQuietRun: Equatable {
    let moments: [StoryMoment]
    /// App use outside a session, in seconds.
    let recordedSeconds: TimeInterval
    /// Time the recording ended for want of input, in seconds.
    let idleSeconds: TimeInterval
    /// Time with no recorded Mac activity, in seconds.
    let unrecordedSeconds: TimeInterval
    let appUseCount: Int
    let gapCount: Int

    init(moments: [StoryMoment], recordedSeconds: TimeInterval, idleSeconds: TimeInterval = 0,
         unrecordedSeconds: TimeInterval, appUseCount: Int, gapCount: Int) {
        self.moments = moments
        self.recordedSeconds = recordedSeconds
        self.idleSeconds = idleSeconds
        self.unrecordedSeconds = unrecordedSeconds
        self.appUseCount = appUseCount
        self.gapCount = gapCount
    }

    var span: DateInterval? {
        guard let earliest = moments.map(\.start).min(),
              let latest = moments.map(\.end).max() else { return nil }
        return DateInterval(start: earliest, end: max(earliest, latest))
    }

    /// The oldest stretch names the run. The newest changes as today's run
    /// grows, and an opened run folded itself shut each time it did.
    var id: String { moments.min { $0.start < $1.start }?.id ?? "quiet" }

    /// What the collapsed row says. States each part only when it happened, so
    /// a run of pure gaps never claims app use and vice versa.
    var summary: String {
        var parts: [String] = []
        if recordedSeconds > 0 {
            parts.append("\(DurationText.compact(recordedSeconds)) outside sessions")
        }
        if idleSeconds > 0 {
            parts.append("\(DurationText.compact(idleSeconds)) no input")
        }
        if unrecordedSeconds > 0 {
            parts.append("\(DurationText.compact(unrecordedSeconds)) not recorded on this Mac")
        }
        if parts.isEmpty { parts.append("No Mac activity recorded") }
        let intervals = appUseCount + gapCount
        parts.append(intervals == 1 ? "1 stretch" : "\(intervals) stretches")
        return parts.joined(separator: " · ")
    }
}

enum StoryQuietGrouping {
    /// Sessions and rests are the day's content; a rest was named by the user
    /// and is not noise.
    static func isQuiet(_ moment: StoryMoment) -> Bool {
        switch moment {
        // A restart or crash is part of the day's account, not filler.
        case .entry, .machine, .leisure, .agent: return false
        case .appUse, .unrecorded: return true
        }
    }

    static func run(from moments: [StoryMoment]) -> StoryQuietRun {
        var recorded: TimeInterval = 0
        var idle: TimeInterval = 0
        var unrecorded: TimeInterval = 0
        var appUses = 0
        var gaps = 0
        for moment in moments {
            switch moment {
            case .appUse(_, let seconds):
                recorded += max(0, seconds)
                appUses += 1
            case .unrecorded(let span, let reason):
                if reason == .idle { idle += span.duration } else { unrecorded += span.duration }
                gaps += 1
            case .entry, .machine, .leisure, .agent:
                continue
            }
        }
        return StoryQuietRun(moments: moments, recordedSeconds: recorded, idleSeconds: idle,
                             unrecordedSeconds: unrecorded,
                             appUseCount: appUses, gapCount: gaps)
    }
}
