import Foundation

/// A user-written accomplishment scoped to a local calendar day.
struct DayReviewAccomplishment: Codable, Equatable, Identifiable {
    let id: UUID
    let day: String
    let title: String
}

/// The figures on the Yesterday card, worked out in code from the same input
/// the day's note facts use, so what the card shows and what the model is told
/// can never disagree. Rows are sorted by time spent, longest first.
struct DayRecap: Equatable {
    struct Row: Equatable {
        let name: String
        let worked: TimeInterval
    }
    /// How the day compares with the person's typical day.
    struct Delta: Equatable {
        let isAbove: Bool
        let isPartialDay: Bool
        /// "53m above your typical 9h 26m logged": the pace beside it is goal
        /// credit, so the kind of focus is named.
        let text: String
        /// "The median of 13 days with focus in your last 14."
        let detail: String
    }
    struct Peak: Equatable {
        /// "Afternoon, noon – 5 pm".
        let label: String
        let focused: TimeInterval
    }
    static let rowLimit = 3

    let delta: Delta?
    let sessions: [Row]
    let moreSessions: Int
    let apps: [Row]
    let moreApps: Int
    let peak: Peak?

    /// Both totals are logged focus over the same part of the local day.
    struct Comparison {
        let focused: TimeInterval
        let typical: TimeInterval
        let days: Int

        func delta(byNow: Bool) -> Delta? {
            let difference = focused - typical
            guard typical > 0, abs(difference) >= 60 else { return nil }
            let compact = DurationText.compact
            let detail = byNow
                ? "Median logged focus by this time across \(days) days with focus in your last \(NoteBaseline.days)."
                : "The median of \(days) days with focus in your last \(NoteBaseline.days)."
            return Delta(isAbove: difference > 0, isPartialDay: byNow,
                         text: "\(compact(abs(difference))) \(difference > 0 ? "above" : "below") your typical "
                             + compact(typical) + " logged" + (byNow ? " by now" : ""),
                         detail: detail)
        }
    }

    init(_ input: NoteDayInput, byNow: Comparison? = nil) {
        // Never fall back to a full-day note baseline for a partial day.
        let comparison = input.isCurrent ? byNow : Comparison(focused: input.focused,
                                                               typical: input.typicalFocused, days: input.typicalDays)
        delta = comparison?.delta(byNow: input.isCurrent)
        var worked: [String: TimeInterval] = [:]
        for session in input.sessions where session.worked > 0 { worked[session.workType.sessionTitle(named: session.name), default: 0] += session.worked }
        let named = worked.map { Row(name: $0.key, worked: $0.value) }.sorted(by: Self.longestFirst)
        sessions = Array(named.prefix(Self.rowLimit))
        moreSessions = max(0, named.count - Self.rowLimit)
        let used = input.apps.filter { $0.total > 0 }.map { Row(name: $0.appName, worked: $0.total) }
            .sorted(by: Self.longestFirst)
        apps = Array(used.prefix(Self.rowLimit))
        moreApps = max(0, used.count - Self.rowLimit)
        peak = NoteDayPart.peak(of: input.focusByPart).map { Peak(label: $0.part.label(), focused: $0.focused) }
    }

    private static func longestFirst(_ a: Row, _ b: Row) -> Bool {
        a.worked != b.worked ? a.worked > b.worked : a.name < b.name
    }
}

extension NoteDayPart {
    /// The part that held the most focus, once it holds a fair share of it.
    /// The share is of the parts' own sum: on a day with no midnight the
    /// day's total runs an hour long.
    static func peak(of byPart: [NoteDayPart: TimeInterval]) -> (part: NoteDayPart, focused: TimeInterval)? {
        let total = byPart.values.reduce(0, +)
        guard let best = allCases.map({ (part: $0, focused: byPart[$0] ?? 0) }).max(by: { $0.focused < $1.focused }),
              best.focused >= 60, best.focused >= total * 0.4 else { return nil }
        return best
    }

    /// "Afternoon, noon – 5 pm", on the reader's own clock.
    func label(locale: Locale = .current) -> String {
        func hours(_ start: Int, _ end: Int) -> String { DateFormats.wholeHourRange(start, end, locale: locale) }
        switch self {
        case .morning: return "Morning, \(hours(5, 12))"
        case .afternoon: return "Afternoon, \(hours(12, 17))"
        case .evening: return "Evening, \(hours(17, 22))"
        case .night: return "Night, \(hours(22, 5))"
        }
    }
}
