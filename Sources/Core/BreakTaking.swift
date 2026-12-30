import Foundation

/// Where a rest on record came from. Breaks the person started are told apart
/// from rests the app wrote down about an absence, so a later view can say
/// which was a decision and which was an observation.
enum BreakOrigin: String, Codable, Equatable {
    /// A break begun with Start break or Take a break, including pressing
    /// Start on a break prompt.
    case started
    /// A rest taken by leaving after a break prompt, without pressing Start.
    case prompted
    /// An absence the person answered "It was a break".
    case answered
    /// A declared away that lasted past the break threshold.
    case away
    /// A stretch behind a film or video.
    case watching
}

/// A break the person started and has not yet ended. Held by the engine and
/// saved with its snapshot, so a relaunch finds the same break with the same
/// start and planned end.
struct ActiveBreak: Codable, Equatable {
    /// Also the id of the record the break becomes, so a break that is written
    /// down twice (a relaunch between the write and the save of the state)
    /// is still one record.
    let id: UUID
    let start: Date
    var plannedEnd: Date
    var label: String?
    /// The session thread this break paused. Nil when no session was running.
    let threadID: UUID?
    /// The break-over prompt has been shown, so it is not shown again until
    /// the break is extended.
    var overNoticed: Bool

    init(id: UUID = UUID(), start: Date, plannedEnd: Date, label: String? = nil,
         threadID: UUID?, overNoticed: Bool = false) {
        self.id = id
        self.start = start
        self.plannedEnd = plannedEnd
        self.label = label
        self.threadID = threadID
        self.overNoticed = overNoticed
    }

    var plannedLength: TimeInterval { plannedEnd.timeIntervalSince(start) }

    /// Time left; negative once the planned time is up.
    func remaining(at moment: Date) -> TimeInterval { plannedEnd.timeIntervalSince(moment) }

    /// The latest a break with nobody back is recorded to: the planned end
    /// plus the same cap that ends a session nobody returns to.
    func capEnd(longAwayCap: TimeInterval) -> Date { plannedEnd.addingTimeInterval(longAwayCap) }

    /// Whether a saved break describes one that could have been taken: both
    /// dates real, the plan no shorter than nothing and no longer than a break
    /// can be planned for. A snapshot that says otherwise is damaged, and a
    /// break built from it would never end on its own and would trap the
    /// countdown on every launch.
    var isCredible: Bool {
        guard start.timeIntervalSinceReferenceDate.isFinite,
              plannedEnd.timeIntervalSinceReferenceDate.isFinite else { return false }
        // A second of slack: a plan of exactly a day, written as two dates, can
        // come back a rounding error over.
        return (0...BreakLength.maximum + 1).contains(plannedLength)
    }
}

/// The break that ended last, however it ended: by the person, by input after
/// its planned end, by its cap, or by the session it paused being discarded.
/// The engine ends breaks in several places and the store hears of each from
/// this, so a rest is credited once per break and never missed.
struct EndedBreak: Equatable {
    let id: UUID
    let start: Date
    let end: Date
    /// False for a break that ran out its cap, or was found past it at launch:
    /// nobody pressed anything, so it shows no one is at the Mac.
    var byPerson = true
}

enum BreakLength {
    static let standard: TimeInterval = 300
    static let choices: [TimeInterval] = [300, 600, 900, 1_800]
    /// What "+5 min" adds.
    static let extra: TimeInterval = 300
    /// The longest a break can be planned for, however it was asked for or
    /// extended. A day is longer than any break; an unbounded length reaches
    /// infinity, which no snapshot can store.
    static let maximum: TimeInterval = 86_400
}

/// Tells work that resumed after a break from a glance at the screen. Fed one
/// call per second that had input, once the planned end has passed.
struct SustainedActivity: Equatable {
    static let window: TimeInterval = 90
    static let required = 60
    /// Reading and slow work never fill that window. Input that keeps coming,
    /// with no pause longer than the window, says the same after this long.
    static let steady: TimeInterval = 300

    /// First input in each active second, oldest first. Only the counting
    /// window uses whole seconds. The break ends at the precise input time.
    private var marks: [Date] = []
    /// Where the present run of light input began, and its latest second.
    private var lightSince: Date?
    private var lightUntil: Date?
    /// Keep the same end through a refused save, even if the window moves on.
    private var confirmedStart: Date?

    /// Returns the first active second of a window holding `required` active
    /// seconds, or of a run of lighter input that has lasted `steady`: where a
    /// break's end is backdated to. Repeat calls within the same whole second
    /// count once.
    mutating func record(activeAt moment: Date) -> Date? {
        if let confirmedStart { return confirmedStart }
        let second = Date(timeIntervalSinceReferenceDate: moment.timeIntervalSinceReferenceDate.rounded(.down))
        let nextSecond = second.addingTimeInterval(1)
        if !marks.contains(where: { $0 >= second && $0 < nextSecond }) {
            marks.append(moment)
        }
        let cutoff = second.addingTimeInterval(-Self.window)
        marks.removeAll { $0 < cutoff }
        if marks.count >= Self.required {
            confirmedStart = marks.first
            return confirmedStart
        }
        // A pause, or a clock moved back, begins the run again.
        if let until = lightUntil, !(0...Self.window).contains(second.timeIntervalSince(until)) {
            lightSince = nil
        }
        lightUntil = second
        let since = lightSince ?? moment
        lightSince = since
        if moment.timeIntervalSince(since) >= Self.steady { confirmedStart = since }
        return confirmedStart
    }

    mutating func reset() {
        self = SustainedActivity()
    }
}
