import Foundation

/// Normalised EventKit calendar authorization state, kept UI- and EventKit-free
/// in Core so rules and checks stay pure.
enum CalendarAuthorizationStatus: String, Equatable {
    case notDetermined
    case fullAccess
    case writeOnly
    case denied
    case restricted

    var canReadEvents: Bool { self == .fullAccess }
}

/// Memory-only metadata for a calendar the user can leave on or turn off.
/// Intentionally not Codable: calendar titles never touch disk or backups.
struct CalendarInfo: Identifiable, Equatable {
    let id: String
    let title: String
    /// The account the calendar belongs to, such as iCloud or a mail address.
    var account = ""

    /// The account, when another calendar in the list has the same name and
    /// the two could not be told apart without it.
    func accountNote(in calendars: [CalendarInfo]) -> String? {
        guard !account.isEmpty, calendars.contains(where: {
            $0.id != id && $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame
        }) else { return nil }
        return account
    }
}

/// Keeps a calendar turned off when macOS gives it a new identifier, which a
/// full sync can do. Only identifiers are saved, so the names it compares are
/// the ones read since Daybook opened, in memory.
struct CalendarExclusionMemory {
    private var seen: [String: CalendarInfo] = [:]

    /// The calendars never seen before that stand in for a turned-off one
    /// which has gone: same name, same account. When more arrive than were
    /// turned off, which one it was cannot be told, so none is hidden.
    mutating func replacements(in calendars: [CalendarInfo], excluded: Set<String>) -> Set<String> {
        let gone = excluded.subtracting(calendars.map(\.id)).compactMap { seen[$0] }
        let new = calendars.filter { seen[$0.id] == nil }
        var found: Set<String> = []
        for calendar in new {
            func isNamesake(_ other: CalendarInfo) -> Bool {
                other.title == calendar.title && other.account == calendar.account
            }
            let replaced = gone.filter(isNamesake)
            guard !replaced.isEmpty, new.filter(isNamesake).count <= replaced.count else { continue }
            found.insert(calendar.id)
            // One for one: a namesake still missing waits for a later sync,
            // and once all are back another of that name is a new calendar.
            if let old = replaced.first(where: { seen[$0.id] != nil }) { seen[old.id] = nil }
        }
        for calendar in calendars { seen[calendar.id] = calendar }
        return found
    }

    mutating func forget() { seen = [:] }
}

/// Memory-only projection of one calendar event. Only title, start, end,
/// calendar identifier, status, availability and current-user declined state
/// are read. Intentionally not Codable: calendar content never touches disk,
/// logs, backups, Ask Daybook or AI prompts.
struct CalendarEvent: Equatable {
    let title: String
    let start: Date
    let end: Date
    let calendarID: String
    let isAllDay: Bool
    let isCancelled: Bool
    let isDeclined: Bool
    let isFree: Bool

    init(title: String,
         start: Date,
         end: Date,
         calendarID: String = "",
         isAllDay: Bool = false,
         isCancelled: Bool = false,
         isDeclined: Bool = false,
         isFree: Bool = false) {
        self.title = title
        self.start = start
        self.end = end
        self.calendarID = calendarID
        self.isAllDay = isAllDay
        self.isCancelled = isCancelled
        self.isDeclined = isDeclined
        self.isFree = isFree
    }

    /// Timed, not all-day, not cancelled, not declined and not marked free.
    var countsAsMeeting: Bool {
        end > start && !isAllDay && !isCancelled && !isDeclined && !isFree
    }
}

/// The next qualifying meeting within the lookahead window.
struct UpcomingMeeting: Equatable {
    let title: String
    let start: Date
    let end: Date
}

/// One piece of existing open work that could be started before the next meeting.
/// Callers supply candidates in priority order through a single gather function
/// so additional sources (such as parked work) plug in cleanly.
struct BeforeMeetingCandidate: Equatable {
    enum Action: Equatable {
        case nextStep(recordID: UUID, continuesThread: Bool)
        case continueThread(UUID)
    }

    let name: String
    let workType: WorkType
    let note: String?
    let action: Action

    init(name: String, workType: WorkType, note: String? = nil, action: Action) {
        self.name = name
        self.workType = workType
        self.note = note
        self.action = action
    }

    var activityKey: String {
        ContinuationPolicy.activityKey(name: name, workType: workType)
    }

    var displayTitle: String {
        workType.sessionTitle(named: name)
    }
}

/// A candidate that fits the gap before the next meeting based on the user's
/// own past session history for that work.
struct BeforeMeetingSuggestion: Equatable {
    let candidate: BeforeMeetingCandidate
    let typicalDuration: TimeInterval
    let pastSessionCount: Int
    let reason: String

    var displayTitle: String { candidate.displayTitle }
    var workType: WorkType { candidate.workType }
    var note: String? { candidate.note }
}

/// What Focus shows while idle before a meeting in the next 3 hours.
struct BeforeMeetingCard: Equatable {
    let meeting: UpcomingMeeting
    let gap: TimeInterval
    /// Share of the 3-hour lookahead occupied by the free time (`0...1`).
    let gapShare: Double
    let headline: String
    let suggestion: BeforeMeetingSuggestion?
    /// Share of the 3-hour lookahead occupied by the suggested work's typical
    /// duration (`0...gapShare`), or nil when no suggestion is shown.
    let suggestionShare: Double?
}

/// Pure rules for choosing the next meeting, measuring the free-time gap and
/// picking one existing piece of work that fits from the user's own history.
enum BeforeMeeting {
    /// Only look up to 3 hours ahead.
    static let lookahead: TimeInterval = 3 * 3_600
    /// Under 10 minutes, show the free time alone without suggesting work.
    static let minimumGapForSuggestion: TimeInterval = 10 * 60
    /// During a session, one quiet line says how long is left from 30 minutes before.
    static let sessionLineLead: TimeInterval = 30 * 60
    /// For the last 5 minutes the menu bar counts down, whatever else is going on.
    static let menuBarLead: TimeInterval = 5 * 60
    /// Minimum completed past focus sessions of an activity before claiming it fits.
    static let minimumPastSessions = 3
    /// Only focus sessions from the last 60 days inform typical session length.
    static let historyWindowDays = 60
    /// Focus sessions shorter than 5 minutes are ignored when computing typical length.
    static let minimumSessionLength: TimeInterval = 5 * 60

    /// One-sentence explanation shown when turning on "Use my calendar".
    static let consentExplanation =
        "Daybook reads only calendar and account names, event titles, start and end times, status and availability in memory, "
        + "and saves locally only which calendars you turned off, by identifier, and the name and time of a meeting you choose for a session, "
        + "never anything else."

    /// Pre-grouped focus session lengths from the recent history window so
    /// minute ticks look up typical durations in O(1) without rescanning the archive.
    struct TypicalHistory: Equatable {
        struct Entry: Equatable {
            let end: Date
            let duration: TimeInterval
        }

        private let entriesByActivity: [String: [Entry]]

        init(records: [SessionRecord],
             referenceDay: Date,
             calendar: Calendar = .current) {
            // Keep one extra day of slack before `referenceDay - 60d` so any
            // time-of-day cutoff during `referenceDay` sees every qualifying session.
            let floor = calendar.date(byAdding: .day, value: -(historyWindowDays + 1), to: referenceDay)
                ?? referenceDay.addingTimeInterval(-TimeInterval(historyWindowDays + 1) * 86_400)
            var byActivityAndThread: [String: [UUID: (end: Date, duration: TimeInterval)]] = [:]
            for record in records {
                guard record.countsAsFocus,
                      record.workSeconds > 0,
                      record.start <= record.end,
                      record.end >= floor else { continue }
                let key = ContinuationPolicy.activityKey(name: record.name, workType: record.workType)
                var threads = byActivityAndThread[key] ?? [:]
                if let existing = threads[record.threadID] {
                    threads[record.threadID] = (
                        end: max(existing.end, record.end),
                        duration: existing.duration + record.workSeconds
                    )
                } else {
                    threads[record.threadID] = (end: record.end, duration: record.workSeconds)
                }
                byActivityAndThread[key] = threads
            }
            var grouped: [String: [Entry]] = [:]
            grouped.reserveCapacity(byActivityAndThread.count)
            for (key, threads) in byActivityAndThread {
                let qualifying = threads.values.compactMap { thread -> Entry? in
                    guard thread.duration >= minimumSessionLength else { return nil }
                    return Entry(end: thread.end, duration: thread.duration)
                }
                if !qualifying.isEmpty {
                    grouped[key] = qualifying
                }
            }
            self.entriesByActivity = grouped
        }

        func typical(forActivityKey key: String,
                     now: Date,
                     calendar: Calendar = .current) -> (duration: TimeInterval, count: Int)? {
            guard let entries = entriesByActivity[key], entries.count >= minimumPastSessions else {
                return nil
            }
            let cutoff = calendar.date(byAdding: .day, value: -historyWindowDays, to: now)
                ?? now.addingTimeInterval(-TimeInterval(historyWindowDays) * 86_400)
            let lengths = entries.compactMap { entry -> TimeInterval? in
                guard entry.end <= now, entry.end >= cutoff else { return nil }
                return entry.duration
            }
            guard lengths.count >= minimumPastSessions else { return nil }
            return (duration: lengths.median, count: lengths.count)
        }
    }

    /// Selects the next qualifying meeting within `lookahead` after `now`.
    /// An event already under way never hides the next one: a long block such as
    /// "Work 9 to 5" holds meetings, and back-to-back meetings need the warning most.
    /// Returns nil when none starts within `lookahead`. Overlapping upcoming
    /// events use the earliest start.
    static func nextMeeting(from events: [CalendarEvent],
                            now: Date,
                            excludedCalendarIDs: Set<String> = [],
                            lookahead: TimeInterval = lookahead) -> UpcomingMeeting? {
        let qualifying = events.filter {
            $0.countsAsMeeting && !excludedCalendarIDs.contains($0.calendarID)
        }
        let upcoming = qualifying
            .filter {
                let delta = $0.start.timeIntervalSince(now)
                return delta > 0 && delta <= lookahead
            }
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                if lhs.end != rhs.end { return lhs.end < rhs.end }
                if lhs.title != rhs.title { return lhs.title < rhs.title }
                return lhs.calendarID < rhs.calendarID
            }
        guard let next = upcoming.first else { return nil }
        let trimmed = next.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return UpcomingMeeting(title: trimmed.isEmpty ? "Meeting" : trimmed,
                               start: next.start,
                               end: next.end)
    }

    /// True during a meeting, when the time until the next one is not free and no
    /// work is suggested. An event longer than `lookahead` is a block of the day
    /// that holds other work, such as a shift, so it does not count.
    static func isInMeeting(_ events: [CalendarEvent],
                            now: Date,
                            excludedCalendarIDs: Set<String> = []) -> Bool {
        events.contains {
            $0.countsAsMeeting && !excludedCalendarIDs.contains($0.calendarID)
                && $0.start <= now && now < $0.end
                && $0.end.timeIntervalSince($0.start) <= lookahead
        }
    }

    /// True when a qualifying meeting starts within `horizon`.
    /// Used by the existing ticker keep-alive so Focus updates on time even
    /// when app recording is off, without ticking when no event is near.
    static func hasNearbyEvent(in events: [CalendarEvent],
                               now: Date,
                               excludedCalendarIDs: Set<String> = [],
                               horizon: TimeInterval) -> Bool {
        events.contains { event in
            guard event.countsAsMeeting, !excludedCalendarIDs.contains(event.calendarID) else {
                return false
            }
            let delta = event.start.timeIntervalSince(now)
            return delta > 0 && delta <= horizon
        }
    }

    /// The user's typical (median) completed focus session length for one activity
    /// from the last 60 days, ignoring sessions under 5 minutes. Returns nil with
    /// fewer than 3 qualifying past sessions.
    static func typicalDuration(forName name: String,
                                workType: WorkType,
                                in records: [SessionRecord],
                                now: Date,
                                calendar: Calendar = .current) -> (duration: TimeInterval, count: Int)? {
        let history = TypicalHistory(records: records,
                                     referenceDay: calendar.startOfDay(for: now),
                                     calendar: calendar)
        let key = ContinuationPolicy.activityKey(name: name, workType: workType)
        return history.typical(forActivityKey: key, now: now, calendar: calendar)
    }

    /// Picks the first candidate (in caller-supplied priority order) whose
    /// typical focus session length from at least 3 qualifying past sessions is
    /// no longer than `gap`.
    static func chooseSuggestion(gap: TimeInterval,
                                 candidates: [BeforeMeetingCandidate],
                                 history: TypicalHistory,
                                 now: Date,
                                 calendar: Calendar = .current) -> BeforeMeetingSuggestion? {
        guard gap >= minimumGapForSuggestion, !candidates.isEmpty else { return nil }
        var seenKeys = Set<String>()
        for candidate in candidates {
            let key = candidate.activityKey
            guard seenKeys.insert(key).inserted else { continue }
            guard let typical = history.typical(forActivityKey: key, now: now, calendar: calendar) else {
                continue
            }
            guard typical.duration > 0, typical.duration <= gap else { continue }
            return BeforeMeetingSuggestion(
                candidate: candidate,
                typicalDuration: typical.duration,
                pastSessionCount: typical.count,
                reason: typicalReason(duration: typical.duration)
            )
        }
        return nil
    }

    /// Convenience overload for pure tests that pass records directly.
    static func chooseSuggestion(gap: TimeInterval,
                                 candidates: [BeforeMeetingCandidate],
                                 records: [SessionRecord],
                                 now: Date,
                                 calendar: Calendar = .current) -> BeforeMeetingSuggestion? {
        guard gap >= minimumGapForSuggestion, !candidates.isEmpty else { return nil }
        let history = TypicalHistory(records: records,
                                     referenceDay: calendar.startOfDay(for: now),
                                     calendar: calendar)
        return chooseSuggestion(gap: gap, candidates: candidates, history: history, now: now, calendar: calendar)
    }

    /// Builds a card for a meeting that has already been selected.
    static func card(meeting: UpcomingMeeting,
                     gap: TimeInterval,
                     suggestion: BeforeMeetingSuggestion?) -> BeforeMeetingCard? {
        guard gap > 0 else { return nil }
        let gapShare = min(1, max(0, gap / lookahead))
        let suggestionShare = suggestion.map { min(gapShare, max(0, $0.typicalDuration / lookahead)) }
        return BeforeMeetingCard(
            meeting: meeting,
            gap: gap,
            gapShare: gapShare,
            headline: gapHeadline(gap: gap, title: meeting.title),
            suggestion: suggestion,
            suggestionShare: suggestionShare
        )
    }

    /// Builds the idle Focus card, or nil when no meeting is within 3 hours.
    static func card(events: [CalendarEvent],
                     candidates: [BeforeMeetingCandidate],
                     records: [SessionRecord],
                     now: Date,
                     excludedCalendarIDs: Set<String> = [],
                     calendar: Calendar = .current) -> BeforeMeetingCard? {
        guard let meeting = nextMeeting(from: events,
                                        now: now,
                                        excludedCalendarIDs: excludedCalendarIDs,
                                        lookahead: lookahead) else {
            return nil
        }
        let gap = meeting.start.timeIntervalSince(now)
        guard gap > 0 else { return nil }
        let open = isInMeeting(events, now: now, excludedCalendarIDs: excludedCalendarIDs) ? [] : candidates
        let suggestion = chooseSuggestion(gap: gap, candidates: open, records: records,
                                          now: now, calendar: calendar)
        return card(meeting: meeting, gap: gap, suggestion: suggestion)
    }

    /// Quiet line for the existing session area during a session, shown only
    /// from 30 minutes before the next qualifying meeting.
    static func sessionWarningLine(events: [CalendarEvent],
                                   now: Date,
                                   excludedCalendarIDs: Set<String> = []) -> String? {
        guard let meeting = nextMeeting(from: events,
                                        now: now,
                                        excludedCalendarIDs: excludedCalendarIDs,
                                        lookahead: sessionLineLead) else {
            return nil
        }
        return sessionWarningText(gap: meeting.start.timeIntervalSince(now), title: meeting.title)
    }

    /// Whole minutes left for the menu bar, or nil outside the last 5 minutes.
    static func menuBarMinutes(events: [CalendarEvent],
                               now: Date,
                               excludedCalendarIDs: Set<String> = []) -> Int? {
        nextMeeting(from: events, now: now, excludedCalendarIDs: excludedCalendarIDs, lookahead: menuBarLead)
            .map { max(1, Int(ceil($0.start.timeIntervalSince(now) / 60))) }
    }

    /// Maps the user's opt-in setting and macOS EventKit authorization to the
    /// shared `PermissionStatus` shown on the permissions checklist.
    static func permissionStatus(enabled: Bool,
                                 authorization: CalendarAuthorizationStatus) -> PermissionStatus {
        guard enabled else { return .notEnabled }
        switch authorization {
        case .fullAccess: return .granted
        case .notDetermined: return .notRequested
        case .denied, .writeOnly: return .denied
        case .restricted: return .restricted
        }
    }

    // MARK: - Plain wording

    /// e.g. "42 min until Design review", "1 hr 15 min until Design review".
    static func gapHeadline(gap: TimeInterval, title: String) -> String {
        "\(minutesText(gap, roundUp: true)) until \(title)"
    }

    /// e.g. "Usually 35 min", "Usually 1 hr 10 min".
    static func typicalReason(duration: TimeInterval) -> String {
        "Usually \(minutesText(duration, roundUp: false))"
    }

    /// e.g. "Design review in 5 min".
    static func sessionWarningText(gap: TimeInterval, title: String) -> String {
        "\(title) in \(minutesText(gap, roundUp: true))"
    }

    static func minutesText(_ seconds: TimeInterval, roundUp: Bool) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0 min" }
        let minutes = roundUp
            ? max(1, Int(ceil(seconds / 60)))
            : max(1, Int((seconds / 60).rounded()))
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let remainder = minutes % 60
        if remainder == 0 { return "\(hours) hr" }
        return "\(hours) hr \(remainder) min"
    }
}
