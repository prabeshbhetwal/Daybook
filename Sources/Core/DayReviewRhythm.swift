import Foundation

struct DayReviewRhythm: Equatable {
    struct Sample: Equatable {
        var byCategory: [WorkType: TimeInterval] = [:]
        var longest: TimeInterval = 0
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
            case start = "Start"
            case finish = "Finish"

            var tolerance: Double {
                switch self {
                case .focus, .longest: return 60
                case .switches: return 0.5
                case .start, .finish: return 15 * 60
                }
            }
        }

        enum Change: String, Equatable { case better = "Better", same = "Same", different = "Different" }

        let measure: Measure
        let actual: Double
        let usual: Double
        var id: Measure { measure }
        var change: Change {
            guard abs(actual - usual) >= measure.tolerance else { return .same }
            switch measure {
            case .focus, .longest: return actual > usual ? .better : .different
            case .switches: return actual < usual ? .better : .different
            case .start, .finish: return .different
            }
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
        var result = [
            Pair(measure: .focus, actual: actual.focused, usual: earlier.map(\.focused).median),
            Pair(measure: .longest, actual: actual.longest, usual: earlier.map(\.longest).median)
        ]
        let fields: [(Pair.Measure, KeyPath<Sample, TimeInterval?>)] = [
            (.switches, \.switches), (.start, \.start), (.finish, \.finish)
        ]
        for (measure, key) in fields {
            if let observed = actual[keyPath: key], let baseline = usual(key) {
                result.append(Pair(measure: measure, actual: observed, usual: baseline))
            }
        }
        return result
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

    func headline(accomplishment: String?, firstGoalThisWeek: Bool, isCurrent: Bool) -> String {
        if let accomplishment { return "You recorded an accomplishment: \(accomplishment)." }
        if firstGoalThisWeek { return "You reached a focus goal for the first time this week." }
        if hasHistory, actual.longest >= (earlier.map(\.longest).max() ?? 0) + 60 {
            return "You made your longest unbroken focus stretch in the past fortnight."
        }
        if let start = actual.start, let usualStart = usual(\.start), start <= usualStart - 45 * 60 {
            return "You started focusing earlier than usual."
        }
        if let category = movedCategories.first {
            return "You spent \(category.delta > 0 ? "more" : "less") time on \(category.type.displayName) than usual."
        }
        if actual.focused > 0 {
            if let start = actual.start, let finish = actual.finish, finish > start,
               actual.focused >= (finish - start) * 0.8, actual.focused >= 30 * 60 {
                return "Most of the time between your first and last focus was spent in focus."
            }
            return "You recorded focus without a clear standout in the day."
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
