import Foundation

/// A time strip with a separate lane for agent work. A target belongs to the
/// surface that supplied the segment, such as a row on the day's timeline.
struct DayRibbon: Equatable {
    struct Segment: Equatable {
        enum Kind: Equatable {
            case focus(WorkType), quiet, gap, agent
        }

        let span: DateInterval
        let kind: Kind
        let title: String
        var target: String? = nil
    }

    struct Pace: Equatable {
        enum Direction: Equatable { case ahead, level, behind }

        let actual: TimeInterval
        let typical: TimeInterval
        let byNow: Bool

        var direction: Direction {
            let delta = actual - typical
            if abs(delta) < 60 { return .level }
            return delta > 0 ? .ahead : .behind
        }
    }

    let span: DateInterval
    let segments: [Segment]
    let pace: Pace?
    var finishLine: Date? = nil

    /// The full span drawn by the strip: extends to cover today's finish flag
    /// without altering the recorded `span` or introducing future gaps.
    var displaySpan: DateInterval {
        guard let finishLine else { return span }
        return DateInterval(start: min(span.start, finishLine), end: max(span.end, finishLine))
    }
}
