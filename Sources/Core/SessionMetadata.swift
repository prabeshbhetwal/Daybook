import Foundation

enum PowerSourceKind: String, Codable, Equatable {
    case battery
    case external
    case ups
    case unknown
}

enum PowerChargingState: String, Codable, Equatable {
    case charging
    case notCharging
    case unknown
}

enum PowerCoverageBoundary: String, Codable, Equatable {
    case stretchStarted
    case sourceChanged
    case coverageResumed
    case stretchEnded
}

struct PowerObservation: Codable, Equatable, Identifiable {
    let id: UUID
    let timestamp: Date
    let source: PowerSourceKind
    let percentage: Double?
    let charging: PowerChargingState
    let boundary: PowerCoverageBoundary?
    /// The attached adapter's rating, as macOS reports it — 96 for a 96 W
    /// charger. Present only on external power; a sidecar written before this
    /// field existed decodes it as nil.
    let adapterWatts: Int?

    init(id: UUID = UUID(), timestamp: Date, source: PowerSourceKind,
         percentage: Double?, charging: PowerChargingState,
         boundary: PowerCoverageBoundary? = nil, adapterWatts: Int? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.percentage = percentage
        self.charging = charging
        self.boundary = boundary
        self.adapterWatts = adapterWatts
    }

    func sameReading(as other: PowerObservation) -> Bool {
        timestamp == other.timestamp && source == other.source && percentage == other.percentage
            && charging == other.charging && boundary == other.boundary && adapterWatts == other.adapterWatts
    }

    private static func boundaryOrder(_ boundary: PowerCoverageBoundary?) -> Int {
        switch boundary {
        case .stretchStarted: return 0
        case .sourceChanged, nil: return 1
        case .coverageResumed: return 2
        case .stretchEnded: return 3
        }
    }

    static func earlier(_ left: PowerObservation, _ right: PowerObservation) -> Bool {
        if left.timestamp != right.timestamp { return left.timestamp < right.timestamp }
        let leftBoundary = boundaryOrder(left.boundary), rightBoundary = boundaryOrder(right.boundary)
        return leftBoundary == rightBoundary
            ? left.id.uuidString < right.id.uuidString : leftBoundary < rightBoundary
    }

    /// Includes a boundary sample taken immediately after a durable commit
    /// without changing that sample's factual timestamp.
    private static let boundaryTolerance: TimeInterval = 2

    func falls(in interval: DateInterval) -> Bool {
        if timestamp >= interval.start && timestamp <= interval.end { return true }
        switch boundary {
        case .stretchStarted: return abs(timestamp.timeIntervalSince(interval.start)) <= Self.boundaryTolerance
        case .stretchEnded: return abs(timestamp.timeIntervalSince(interval.end)) <= Self.boundaryTolerance
        case .sourceChanged, .coverageResumed, nil: return false
        }
    }

    static func normalised(timestamp: Date, source: PowerSourceKind,
                           currentCapacity: Double?, maximumCapacity: Double?,
                           charging: PowerChargingState,
                           boundary: PowerCoverageBoundary? = nil,
                           adapterWatts: Int? = nil) -> PowerObservation {
        let percentage: Double?
        if let currentCapacity, let maximumCapacity,
           currentCapacity.isFinite, maximumCapacity.isFinite,
           currentCapacity >= 0, maximumCapacity > 0 {
            percentage = min(100, max(0, currentCapacity / maximumCapacity * 100))
        } else {
            percentage = nil
        }
        return PowerObservation(timestamp: timestamp, source: source, percentage: percentage,
                                charging: charging, boundary: boundary, adapterWatts: adapterWatts)
    }
}

/// A private reminder for one ended stretch. Dismissing it in Focus keeps
/// the text on the session. Clearing it removes this field altogether.
/// `parkedAt` marks a session parked when interrupted; text is optional then
/// so wordless parked work remains resumable without a second store.
struct SessionNextStep: Codable, Equatable {
    let text: String
    let savedAt: Date
    var dismissed = false
    var completedAt: Date? = nil
    var parkedAt: Date? = nil

    var isParked: Bool { parkedAt != nil }
    var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

extension SessionNextStep {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let text = try container.decode(String.self, forKey: .text)
        let parkedAt = try container.decodeIfPresent(Date.self, forKey: .parkedAt)
        guard parkedAt != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .text, in: container,
                                                   debugDescription: "Empty next step")
        }
        self.init(text: text, savedAt: try container.decode(Date.self, forKey: .savedAt),
                  dismissed: try container.decodeIfPresent(Bool.self, forKey: .dismissed) ?? false,
                  completedAt: try container.decodeIfPresent(Date.self, forKey: .completedAt),
                  parkedAt: parkedAt)
    }
}

struct SessionMetadata: Codable, Equatable, Identifiable {
    private enum CodingKeys: String, CodingKey {
        case recordID, note, power, activityShape, splitFrom, declinedSplits, headSummary, earlierCompletedSteps
        case storedNextStep = "nextStep"
    }

    /// A note edit or journal compaction rewrites the whole entry. Carry an
    /// unrecognised reminder through those saves under its original JSON key
    /// without presenting it as a usable step or an empty slot.
    private enum StoredNextStep: Encodable, Equatable {
        case readable(SessionNextStep)
        case unreadable(JSONValue)

        func encode(to encoder: Encoder) throws {
            switch self {
            case .readable(let step): try step.encode(to: encoder)
            case .unreadable(let raw): try raw.encode(to: encoder)
            }
        }
    }

    let recordID: UUID
    var note: String?
    private var storedNextStep: StoredNextStep?
    var hasStoredNextStep: Bool { storedNextStep != nil }
    var hasUnreadableNextStep: Bool {
        if case .unreadable? = storedNextStep { return true }
        return false
    }
    var nextStep: SessionNextStep? {
        get {
            guard case .readable(let step)? = storedNextStep else { return nil }
            return step
        }
        set {
            guard !hasUnreadableNextStep else { return }
            if let old = nextStep, old.completedAt != nil, old != newValue {
                earlierCompletedSteps = (earlierCompletedSteps ?? []) + [old]
            }
            storedNextStep = newValue.map(StoredNextStep.readable)
        }
    }
    private var earlierCompletedSteps: [SessionNextStep]?
    var completedSteps: [SessionNextStep] {
        var steps = earlierCompletedSteps ?? []
        if let step = nextStep, step.completedAt != nil { steps.append(step) }
        return steps
    }
    var hasCompletedSteps: Bool { nextStep?.completedAt != nil || earlierCompletedSteps?.isEmpty == false }
    var hasParkedStep: Bool {
        nextStep?.isParked == true || earlierCompletedSteps?.contains(where: \.isParked) == true
    }
    var hasNextStepWriting: Bool { hasStoredNextStep || hasCompletedSteps }
    var power: [PowerObservation]
    /// What the session's phases were, kept after the beats they came from expire. A sidecar
    /// written before this existed decodes it as nil, and an older build ignores the key.
    var activityShape: SessionActivityShape?
    /// Set on the tail of a split: what it was cut from, so Merge Back is offered only while the pair is as it was.
    var splitFrom: SplitLink?
    /// Moments inside this record the person answered "Keep Together" to, so the offer does not come back.
    var declinedSplits: [Date]?
    /// Set on the tail of a split while its head stands joined to it: the head's own summary as it was before
    /// the join replaced it with the one of both halves, so Undo of the join gives it back.
    var headSummary: SessionActivityShape?
    var id: UUID { recordID }
    /// Nothing left to keep: the archive drops an entry like this.
    var isEmpty: Bool {
        note == nil && !hasNextStepWriting && power.isEmpty && activityShape == nil && splitFrom == nil && (declinedSplits ?? []).isEmpty
            && headSummary == nil
    }

    init(recordID: UUID, note: String? = nil, power: [PowerObservation] = []) {
        self.recordID = recordID
        self.note = note
        self.power = power
    }

    /// A summary this build cannot read (a case a newer build wrote) is lost alone: the note and the
    /// power readings beside it, and every other entry, still load, and the sidecar stays writable.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        recordID = try container.decode(UUID.self, forKey: .recordID)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        if let step = try? container.decodeIfPresent(SessionNextStep.self, forKey: .storedNextStep) {
            storedNextStep = .readable(step)
        } else if let raw = try container.decodeIfPresent(JSONValue.self, forKey: .storedNextStep) {
            storedNextStep = .unreadable(raw)
        }
        earlierCompletedSteps = try container.decodeIfPresent([SessionNextStep].self, forKey: .earlierCompletedSteps)
        power = try container.decode([PowerObservation].self, forKey: .power)
        // A summary no run could have written is lost the same way: the readers of a stored one trust it.
        activityShape = (try? container.decodeIfPresent(SessionActivityShape.self, forKey: .activityShape))
            .flatMap { $0.isPlausible ? $0 : nil }
        // Lost alone if unreadable, like the summary: a link or a decline is never worth a whole sidecar.
        splitFrom = try? container.decodeIfPresent(SplitLink.self, forKey: .splitFrom)
        declinedSplits = try? container.decodeIfPresent([Date].self, forKey: .declinedSplits)
        headSummary = (try? container.decodeIfPresent(SessionActivityShape.self, forKey: .headSummary))
            .flatMap { $0.isPlausible ? $0 : nil }
    }
}

/// Durable ownership transfer after an Away answer. Persistence makes a failed
/// sidecar write replayable even if the process exits before the next refresh.
struct PendingPowerTransfer: Codable, Equatable {
    let sourceID: UUID
    let destinationID: UUID
    let factualBoundary: Date
}

/// One exact sidecar append retained outside that sidecar until its observation
/// UUID is durably present. Queue order prevents a later sample from hiding or
/// overtaking an earlier failed write.
struct PendingPowerObservation: Codable, Equatable {
    let recordID: UUID
    let observation: PowerObservation
    let lastError: String?
}

enum SessionMetadataWriteResult: Equatable {
    case saved
    case failed(String)
}

struct PowerContextSummary: Equatable {
    let headline: String
    let detail: String?
    let symbolName: String
    /// The last sample can still show battery or mains when the summary spans a change.
    let lastReading: PowerReading?

    var spokenSummary: String {
        guard let detail else { return headline }
        let latest = lastReading.map { ", Last reading, " + $0.spoken } ?? ""
        return headline + ", " + detail + latest
    }

    static func make(observations: [PowerObservation], interval: DateInterval,
                     outsideSession: Bool = false) -> PowerContextSummary? {
        let evidence = observations.filter { $0.falls(in: interval) }.sorted(by: PowerObservation.earlier)
        guard let last = evidence.last else { return nil }

        let sources = Set(evidence.map(\.source))
        let chargingChanged = Set(evidence.map(\.charging)).subtracting([.unknown]).count > 1
        let headline: String
        if sources.count > 1 || chargingChanged {
            headline = "Power changed"
        } else {
            var label: String
            switch evidence[0].source {
            case .battery: label = "Using battery"
            case .external:
                label = last.charging == .charging ? "Plugged in, charging" : "Plugged in"
                // The charger in use, if macOS named one. The latest reading
                // is the one plugged in now; a change is qualified below.
                if let watts = evidence.compactMap(\.adapterWatts).last {
                    label += " · \(watts) W"
                }
            case .ups: label = "UPS"
            case .unknown: label = "Power recorded"
            }
            let percentages = evidence.compactMap(\.percentage)
            if let first = percentages.first, let last = percentages.last,
               percentages.count > 1 {
                headline = "\(label) · \(formatted(first)) → \(formatted(last))"
            } else if let percentage = percentages.first {
                headline = "\(label) · \(formatted(percentage))"
            } else {
                headline = label
            }
        }

        let lines = qualifications(evidence, sources: sources, chargingChanged: chargingChanged,
                                   context: outsideSession ? "stretch" : "session")
        let detail = lines.isEmpty ? nil : lines.joined(separator: " ")
        let symbolName: String
        if sources.count > 1 { symbolName = "arrow.triangle.2.circlepath" }
        else {
            switch evidence[0].source {
            case .battery: symbolName = "battery.75percent"
            case .external: symbolName = "powerplug"
            case .ups: symbolName = "bolt.horizontal.circle"
            case .unknown: symbolName = "questionmark.circle"
            }
        }
        let hasReading = last.source != .unknown || last.percentage != nil || last.charging == .charging
        return PowerContextSummary(headline: headline, detail: detail, symbolName: symbolName,
                                   lastReading: hasReading ? PowerReading(last) : nil)
    }

    private static func formatted(_ percentage: Double) -> String {
        DurationText.wholeSeconds(percentage.rounded()).map { "\($0)%" } ?? "—"
    }

    /// What the headline cannot say on its own: why it reads "Power changed".
    ///
    /// This was one line per observation, which is not a summary — it is the
    /// sampler's log. macOS posts its power notification on every level tick,
    /// roughly once a minute, and each one was tagged `.sourceChanged`, so an
    /// hour on battery rendered as forty-odd rows reading "Battery · 100% ·
    /// source changed" when the source had not changed once.
    ///
    /// Sampling gaps are not qualified here. The headline is first and last
    /// level within the interval and claims nothing about continuity, and the
    /// first attempt at a gap sentence was false in its first real case: a
    /// stretch begun after an Away answer is tagged "coverage resumed" at 0m.
    private static func qualifications(_ evidence: [PowerObservation],
                                       sources: Set<PowerSourceKind>,
                                       chargingChanged: Bool, context: String) -> [String] {
        var lines: [String] = []
        if sources.count > 1 {
            var ordered: [PowerSourceKind] = []
            for observation in evidence where !ordered.contains(observation.source) {
                ordered.append(observation.source)
            }
            lines.append("Power source changed during this \(context): "
                         + ordered.map(name).joined(separator: ", ") + ".")
        }
        if sources.count == 1, chargingChanged {
            lines.append("Charging started or stopped during this \(context).")
        }
        var chargers: [Int] = []
        for watts in evidence.compactMap(\.adapterWatts) where chargers.last != watts {
            chargers.append(watts)
        }
        if chargers.count > 1 {
            lines.append("Charger changed during this \(context): "
                         + chargers.map { "\($0) W" }.joined(separator: ", then ") + ".")
        } else if let watts = chargers.first, sources.count > 1 || chargingChanged {
            // Charging can pause on mains. Only a different recorded source
            // establishes that the charger was used for part of the interval.
            if sources.contains(.battery) || sources.contains(.ups) {
                lines.append("Plugged into a \(watts) W charger for part of this \(context).")
            } else {
                lines.append("The recorded charger rating was \(watts) W.")
            }
        }
        return lines
    }

    private static func name(_ source: PowerSourceKind) -> String {
        switch source {
        case .battery: return "battery"
        case .external: return "mains power"
        case .ups: return "UPS"
        case .unknown: return "an unrecorded source"
        }
    }
}
