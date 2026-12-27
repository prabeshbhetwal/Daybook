import Foundation

/// One lookup the model can make. `provenance` is what the sheet shows under
/// the answer, so the reader can see which facts it rested on.
enum AskRequest: Equatable, Sendable {
    case focusTotals(AskRange, words: String?)
    case bestHours(AskRange)
    /// Empty words list every session in the range.
    case findSessions(words: String, AskRange)
    case appTime(AskRange, app: String?)
    case compare(AskRange, with: AskRange, words: String?)
    case dayEvents(AskRange)
    case sessionDetail(AskRange, words: String?)
    /// No range gives the goal, today's progress, the streak and the awards only.
    case goals(AskRange?)
    /// How Daybook works, counting rules, or current values of Daybook settings.
    case guide(topic: String)
    /// Proposes a confirmed one-click setting change (read-only until user clicks Apply).
    case proposeSetting(setting: String, value: String)

    /// Periods by their titles, so a named month reads `August 2026`, not `2026-08`.
    var provenance: String {
        switch self {
        case let .focusTotals(range, words):
            return "focus totals" + Self.matching(words) + " (\(range.title))"
        case let .bestHours(range): return "best hours (\(range.title))"
        case let .findSessions(words, range):
            return "sessions" + Self.matching(words.isEmpty ? nil : words) + " (\(range.title))"
        case let .appTime(range, app): return "app time" + (app.map { " for \($0)" } ?? "") + " (\(range.title))"
        case let .compare(first, second, words):
            return "comparison" + Self.matching(words) + " (\(first.title) with \(second.title))"
        case let .dayEvents(range): return "what happened (\(range.title))"
        case let .sessionDetail(range, words): return "session detail" + Self.matching(words) + " (\(range.title))"
        case let .goals(range): return range.map { "goals (\($0.title))" } ?? "goals"
        case let .guide(topic): return "Daybook guide (\(topic))"
        case let .proposeSetting(setting, _): return "setting “\(setting)”"
        }
    }

    /// Whether a lookup of this provenance read what was recorded, and not the guide or a setting.
    static func readsRecord(_ provenance: String) -> Bool {
        !provenance.hasPrefix("Daybook guide (") && !provenance.hasPrefix("setting “")
    }

    private static func matching(_ words: String?) -> String { words.map { " matching “\($0)”" } ?? "" }
}

/// A range's most focused day, week or month. `isCurrent` when it holds
/// today: it may yet be beaten, so it is said to be the best so far.
struct AskBest {
    let unit: String
    let label: String
    let focused: TimeInterval
    var isCurrent = false
}

/// One side of a comparison: its range, its focus, whether it holds today,
/// and the dates a relative range covers.
struct AskSide {
    let range: AskRange
    var focused: TimeInterval
    var isCurrent = false
    var dates: String?
}

/// A period still going beside the same stretch of an earlier one, so three
/// days of a week are not weighed against seven.
struct AskPace {
    /// `this week`.
    let currentTitle: String
    /// `last week`, `in October 2023`.
    let earlierPhrase: String
    /// Where the earlier period is read to: `Wed 8 Nov, 9:13am`.
    let moment: String
    let current: TimeInterval
    let earlier: TimeInterval
}

/// A named part of a range's focus: a work type and its time.
struct AskShare: Equatable {
    let name: String
    let seconds: TimeInterval
}

/// One range's figures, gathered by the store for `AskFacts.focusTotals`.
struct AskTotals {
    /// The dates a relative range covers, as `September 2026`: see `AskFacts.placed`.
    var dates: String?
    var focused: TimeInterval = 0
    var sessions = 0
    var focusedDays = 0
    /// The most focused day, week and month inside the range, smallest first.
    var best: [AskBest] = []
    /// When the first session of a one-day range began, as `9:10am`.
    var firstStart: String?
    /// The longest session that has ended, with the day it is listed under.
    var longest: (name: String, day: String, worked: TimeInterval)?
    /// The app the words name and its own time in front, which is not the
    /// time of the sessions it was used in.
    var app: (name: String, total: TimeInterval)?
    var parts: (name: String, items: [(label: String, focused: TimeInterval)])?
    /// The range's focus by session name, most first; none for a search.
    var top: [AskShare] = []
    /// The project the words name, whose assigned sessions the figures then
    /// are, and the focus its name finds in sessions not assigned to it.
    var project: String?
    var besideProject: (focused: TimeInterval, sessions: Int)?
    /// The range's focus by work type, as History's cards split it, largest first.
    var workTypes: [AskShare] = []
    /// The current streak, in days, and the day it began, as `Fri 10 Nov`; all time only.
    var streak: (days: Int, since: String)?
    /// When the app the words name was in front: an `AskFacts.hoursPhrase`.
    var appHours: String?
    /// The first note line that holds a word of the search.
    var noteLine: String?
    /// Factual Pomodoro totals for the range, nil when none were recorded.
    var pomodoro: PomodoroStats? = nil

    /// The text names the longest session only when there is more than one to choose from.
    var namesLongest: Bool { sessions > 1 }
}

/// One session in a list: the day and clock span in the range, its name,
/// the work inside the range and the note line that matched.
struct AskSessionLine {
    let day: String
    let time: String
    var endTime: String = ""
    let name: String
    let worked: TimeInterval
    var note: String?
}
