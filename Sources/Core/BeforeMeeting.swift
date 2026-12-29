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

/// One piece of existing work that could be started before the next meeting.
/// Callers supply candidates in priority order through a single gather function
/// so additional sources (such as parked work) plug in cleanly.
struct BeforeMeetingCandidate: Equatable {
    enum Action: Equatable {
        case nextStep(recordID: UUID, continuesThread: Bool)
        case continueThread(UUID)
        case startQuick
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
    /// During a running session, show one quiet line from 5 minutes before.
    static let sessionWarningLead: TimeInterval = 5 * 60
    /// Minimum completed past sessions of an activity before claiming it fits.
    static let minimumPastSessions = 3

    /// One-sentence explanation shown when turning on "Use my calendar".
    static let consentExplanation =
        "Daybook reads only event titles, start and end times, status and availability in memory, "
        + "and never saves calendar details to disk."

    /// Selects the next qualifying meeting within `lookahead` after `now`.
    /// Returns nil when a qualifying meeting is already under way, or when none
    /// starts within `lookahead`. Overlapping upcoming events use the earliest start.
    static func nextMeeting(from events: [CalendarEvent],
                            now: Date,
                            excludedCalendarIDs: Set<String> = [],
                            lookahead: TimeInterval = lookahead) -> UpcomingMeeting? {
        let qualifying = events.filter {
            $0.countsAsMeeting && !excludedCalendarIDs.contains($0.calendarID)
        }
        // If any qualifying meeting is currently under way, show nothing until it ends.
        if qualifying.contains(where: { $0.start <= now && now < $0.end }) {
            return nil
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

    /// The user's typical (median) completed session length for one activity,
    /// grouped by session thread. Returns nil with fewer than 3 past sessions.
    static func typicalDuration(forName name: String,
                                workType: WorkType,
                                in records: [SessionRecord],
                                now: Date) -> (duration: TimeInterval, count: Int)? {
        let key = ContinuationPolicy.activityKey(name: name, workType: workType)
        let byKey = pastSessionLengthsByActivity(in: records, now: now)
        guard let lengths = byKey[key], lengths.count >= minimumPastSessions else { return nil }
        return (duration: lengths.median, count: lengths.count)
    }

    /// Picks the first candidate (in caller-supplied priority order) whose
    /// typical session length from at least 3 past sessions is no longer than `gap`.
    static func chooseSuggestion(gap: TimeInterval,
                                 candidates: [BeforeMeetingCandidate],
                                 records: [SessionRecord],
                                 now: Date) -> BeforeMeetingSuggestion? {
        guard gap >= minimumGapForSuggestion, !candidates.isEmpty else { return nil }
        let byKey = pastSessionLengthsByActivity(in: records, now: now)
        var seenKeys = Set<String>()
        for candidate in candidates {
            let key = candidate.activityKey
            guard seenKeys.insert(key).inserted else { continue }
            guard let lengths = byKey[key], lengths.count >= minimumPastSessions else { continue }
            let typical = lengths.median
            guard typical > 0, typical <= gap else { continue }
            return BeforeMeetingSuggestion(
                candidate: candidate,
                typicalDuration: typical,
                pastSessionCount: lengths.count,
                reason: typicalReason(duration: typical)
            )
        }
        return nil
    }

    /// Builds the idle Focus card, or nil when no meeting is within 3 hours or
    /// one is currently under way.
    static func card(events: [CalendarEvent],
                     candidates: [BeforeMeetingCandidate],
                     records: [SessionRecord],
                     now: Date,
                     excludedCalendarIDs: Set<String> = []) -> BeforeMeetingCard? {
        guard let meeting = nextMeeting(from: events,
                                        now: now,
                                        excludedCalendarIDs: excludedCalendarIDs,
                                        lookahead: lookahead) else {
            return nil
        }
        let gap = meeting.start.timeIntervalSince(now)
        guard gap > 0 else { return nil }
        let suggestion = chooseSuggestion(gap: gap, candidates: candidates, records: records, now: now)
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

    /// Quiet one-line warning for the existing session area during a session,
    /// shown only from 5 minutes before the next qualifying meeting.
    static func sessionWarningLine(events: [CalendarEvent],
                                   now: Date,
                                   excludedCalendarIDs: Set<String> = []) -> String? {
        guard let meeting = nextMeeting(from: events,
                                        now: now,
                                        excludedCalendarIDs: excludedCalendarIDs,
                                        lookahead: sessionWarningLead) else {
            return nil
        }
        let gap = meeting.start.timeIntervalSince(now)
        guard gap > 0, gap <= sessionWarningLead else { return nil }
        return sessionWarningText(gap: gap, title: meeting.title)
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

    // MARK: - Past session grouping

    private static func pastSessionLengthsByActivity(in records: [SessionRecord],
                                                     now: Date) -> [String: [TimeInterval]] {
        var totalsByActivityAndThread: [String: [UUID: TimeInterval]] = [:]
        for record in records {
            guard !record.workType.isBreak,
                  record.workSeconds > 0,
                  record.start <= record.end,
                  record.end <= now else { continue }
            let key = ContinuationPolicy.activityKey(name: record.name, workType: record.workType)
            totalsByActivityAndThread[key, default: [:]][record.threadID, default: 0] += record.workSeconds
        }
        return totalsByActivityAndThread.mapValues { Array($0.values) }
    }
}
