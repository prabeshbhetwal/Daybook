import Foundation

struct DayReviewRhythm: Equatable {
    struct Sample: Equatable {
        var byCategory: [WorkType: TimeInterval] = [:]
        var longest: TimeInterval?
        var switches: Double?
        var start: TimeInterval?
        var finish: TimeInterval?

        var focused: TimeInterval { byCategory.values.reduce(0, +) }
    }

    struct Pair: Identifiable, Equatable {
        enum Measure: String, Equatable, CaseIterable {
            case focus = "Focus"
            case longest = "Unbroken stretch"
            case switches = "App switches per hour"

            var tolerance: Double {
                switch self {
                case .focus, .longest: return 60
                case .switches: return 0.5
                }
            }
        }

        enum Change: String, Equatable { case better = "Better", same = "Same", different = "Different" }

        let measure: Measure
        let actual: Double
        let usual: Double
        var id: Measure { measure }
        var scale: Double { max(actual, usual) }
        var barValues: (actual: Double, usual: Double) {
            change == .same ? (scale, scale) : (actual, usual)
        }
        var change: Change {
            let delta = abs(actual - usual)
            guard delta > 0, delta >= measure.tolerance || delta >= scale * 0.06 else { return .same }
            switch measure {
            case .focus, .longest: return actual > usual ? .better : .different
            case .switches: return actual < usual ? .better : .different
            }
        }
    }

    struct ClockComparison: Equatable {
        let actual: ClosedRange<TimeInterval>
        let usual: ClosedRange<TimeInterval>

        var scale: ClosedRange<TimeInterval> {
            min(actual.lowerBound, usual.lowerBound)...max(actual.upperBound, usual.upperBound)
        }
    }

    struct Category: Identifiable, Equatable {
        let type: WorkType
        let delta: TimeInterval
        var id: WorkType { type }
    }

    let actual: Sample
    let earlier: [Sample]

    var hasHistory: Bool { earlier.count >= FocusConstants.goalMedianMinimumDays }

    var usualFinish: TimeInterval? { usual(\.finish) }

    func usual(_ value: KeyPath<Sample, TimeInterval?>) -> TimeInterval? {
        let samples = earlier.compactMap { $0[keyPath: value] }
        return samples.count >= FocusConstants.goalMedianMinimumDays ? samples.median : nil
    }

    var pairs: [Pair] {
        guard hasHistory, actual.focused > 0 else { return [] }
        var result = [Pair(measure: .focus, actual: actual.focused, usual: earlier.map(\.focused).median)]
        let fields: [(Pair.Measure, KeyPath<Sample, TimeInterval?>)] = [
            (.longest, \.longest), (.switches, \.switches)
        ]
        for (measure, key) in fields {
            if let observed = actual[keyPath: key], let baseline = usual(key) {
                result.append(Pair(measure: measure, actual: observed, usual: baseline))
            }
        }
        return result
    }

    var clockComparison: ClockComparison? {
        guard let start = actual.start, let finish = actual.finish, start < finish,
              let usualStart = usual(\.start), let usualFinish, usualStart < usualFinish else { return nil }
        return ClockComparison(actual: start...finish, usual: usualStart...usualFinish)
    }

    var movedCategories: [Category] {
        guard hasHistory, actual.focused > 0 else { return [] }
        let types = Set(actual.byCategory.keys).union(earlier.flatMap { $0.byCategory.keys })
        return types.compactMap { type in
            let delta = (actual.byCategory[type] ?? 0) - earlier.map { $0.byCategory[type] ?? 0 }.median
            return abs(delta) >= 15 * 60 ? Category(type: type, delta: delta) : nil
        }
        .sorted {
            abs($0.delta) == abs($1.delta) ? $0.type.rawValue < $1.type.rawValue : abs($0.delta) > abs($1.delta)
        }
    }

    func headline(firstGoalThisWeek: Bool, isCurrent: Bool) -> String {
        if firstGoalThisWeek { return "You reached a focus goal for the first time this week." }
        if let longest = actual.longest, usual(\.longest) != nil,
           longest >= (earlier.compactMap(\.longest).max() ?? 0) + 60 {
            return "Your longest unbroken stretch in a fortnight lasted \(DurationText.compact(longest))."
        }
        if let start = actual.start, let usualStart = usual(\.start), start <= usualStart - 45 * 60 {
            return "You started \(DurationText.compact(usualStart - start)) earlier than usual."
        }
        if let category = movedCategories.first {
            return "You spent \(DurationText.compact(abs(category.delta))) \(category.delta > 0 ? "more" : "less") "
                + "on \(category.type.displayName) than usual."
        }
        if actual.focused > 0 {
            if let longest = actual.longest {
                return "Your longest unbroken stretch lasted \(DurationText.precise(longest))."
            }
            return "Some focus was recorded without exact pause times."
        }
        return isCurrent ? "There's no focus recorded yet today." : "There was no focus recorded on this day."
    }
}

enum TodayCardPhase: Equatable {
    case yesterday, evening, none

    init(focus: TimeInterval, clockTime: TimeInterval, usualFinish: TimeInterval?, showsYesterday: Bool) {
        if focus > 0, clockTime >= (usualFinish ?? 17 * 3_600) { self = .evening }
        else if showsYesterday, focus < 2 * 3_600 { self = .yesterday }
        else { self = .none }
    }
}
