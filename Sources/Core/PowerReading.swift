import Foundation

/// Recorded power for a day or an overnight interval, independent of session
/// boundaries. The same evidence supplies pins and quiet cards.
struct StoryPowerTrace {
    struct Change: Identifiable, Equatable {
        let id: UUID
        let at: Date
        let pluggedIn: Bool
        let afterSleep: Bool
        let reading: PowerReading

        var title: String {
            (pluggedIn ? "Plugged in" : "On battery") + (afterSleep ? " · observed after sleep" : "")
        }
    }

    let interval: DateInterval
    private let samples: [PowerObservation]
    private let interruptions: [MachineEvent]
    let changes: [Change]

    init(interval: DateInterval, observations: [PowerObservation], events: [MachineEvent]) {
        self.interval = interval
        // Launch and wake are logged *after* the store samples its baseline.
        // Only the start of a lapse breaks the evidence that preceded it.
        let interruptions = events.filter {
            $0.kind == .systemSleep || $0.kind == .macStarted || MachineEvent.Kind.runEndings.contains($0.kind)
        }
        self.interruptions = interruptions
        var seen = Set<UUID>()
        samples = observations.filter { seen.insert($0.id).inserted }.sorted(by: PowerObservation.earlier)
        var changes: [Change] = []
        for (before, sample) in zip(samples, samples.dropFirst()) where interval.holds(sample.timestamp) {
            // A notification is also posted for a level tick or charging
            // change. Older logs even labelled those ticks as source changes.
            guard (before.source == .battery && sample.source == .external)
                    || (before.source == .external && sample.source == .battery) else { continue }
            let between = interruptions.filter { $0.at > before.timestamp && $0.at <= sample.timestamp }
            guard between.allSatisfy({ $0.kind == .systemSleep }) else { continue }
            // A wake sample precedes the wake log entry. Sleep, if recorded,
            // tells us only when observation stopped, never when the plug moved.
            let afterSleep = !between.isEmpty
            guard sample.boundary == .sourceChanged || afterSleep else { continue }
            changes.append(Change(id: sample.id, at: sample.timestamp, pluggedIn: sample.source == .external,
                                  afterSleep: afterSleep, reading: PowerReading(sample)))
        }
        self.changes = changes
    }

    func summary(within span: DateInterval) -> PowerContextSummary? {
        let inside = samples.filter { $0.falls(in: span) }
        if !inside.isEmpty {
            return PowerContextSummary.make(observations: inside, interval: span, outsideSession: true)
        }
        // Mains can stay steady for hours. Identify the earlier reading as
        // such, and never carry it through sleep, a quit or a reboot.
        guard let prior = samples.last(where: { $0.timestamp < span.start }), prior.source != .unknown,
              !interruptions.contains(where: { $0.at > prior.timestamp && $0.at <= span.end }),
              let summary = PowerContextSummary.make(observations: [prior],
                  interval: DateInterval(start: prior.timestamp, duration: 0), outsideSession: true)
        else { return nil }
        return PowerContextSummary(headline: "Last reading · " + summary.headline, detail: nil,
                                   symbolName: summary.symbolName, lastReading: summary.lastReading)
    }
}

/// The power state in effect for one stretch of time, as one small mark: a
/// symbol and a level. Read from the latest recorded observation at or before
/// the end of that time, so a change part-way through shows its outcome.
///
/// Takes no `Design` dependency: it hands back a symbol name and text.
struct PowerReading: Equatable {
    let symbolName: String
    /// "84%", or empty when macOS gave no level.
    let level: String
    /// Said in place of the symbol, which VoiceOver cannot read.
    let spoken: String

    /// Nil when nothing was recorded by `date`: a reading from after the
    /// moment would claim a state nobody saw then.
    static func at(_ date: Date, in observations: [PowerObservation]) -> PowerReading? {
        guard let observation = observations
            .filter({ $0.timestamp <= date })
            .max(by: PowerObservation.earlier) else { return nil }
        return PowerReading(observation)
    }

    /// The reading each visit ended on, kept only where it differs from the
    /// visit before it in time: a run of visits at 91% says 91% once. Gaps
    /// neither show a reading nor break the run.
    static func changes(across intervals: [RecordedActivity.Interval],
                        in observations: [PowerObservation]) -> [String: PowerReading] {
        var marks: [String: PowerReading] = [:]
        var last: PowerReading?
        for interval in intervals.sorted(by: { $0.start < $1.start }) where !interval.isGap {
            guard let reading = at(interval.end, in: observations), reading != last else { continue }
            marks[interval.id] = reading
            last = reading
        }
        return marks
    }

    /// A grouped session can have an unobserved gap between two stretches.
    /// Each visit needs evidence from its own stretch, including the first
    /// visit after the gap. An earlier stretch is never a fallback.
    static func changes(across visits: [RecordedActivity.Interval], groups: [[PowerObservation]],
                        spans: [DateInterval]) -> [String: PowerReading] {
        guard groups.count > 1 else { return changes(across: visits, in: groups.first ?? []) }
        guard spans.count == groups.count else { return [:] }
        var marks: [String: PowerReading] = [:]
        for (span, readings) in zip(spans, groups) where !readings.isEmpty {
            let inside = visits.filter { $0.end > span.start && $0.end <= span.end }
            marks.merge(changes(across: inside, in: readings)) { _, latest in latest }
        }
        return marks
    }

    init(_ observation: PowerObservation) {
        // A stored level is decoded verbatim; one past `Int` reads as unknown.
        let percent = observation.percentage.flatMap { DurationText.wholeSeconds($0.rounded()) }
        level = percent.map { "\($0)%" } ?? ""
        let state: String
        switch (observation.source, observation.charging) {
        case (_, .charging):
            symbolName = "bolt.fill"
            state = "Charging"
        case (.external, _):
            symbolName = "powerplug"
            state = "Plugged in"
        case (.battery, _):
            symbolName = Self.batterySymbol(percent)
            state = "On battery"
        case (.ups, _):
            symbolName = "bolt.horizontal.circle"
            state = "On UPS"
        case (.unknown, _):
            symbolName = "questionmark.circle"
            state = "Power unknown"
        }
        spoken = level.isEmpty ? state : "\(state), \(level)"
    }

    /// The battery glyph nearest the level, so the picture agrees with the number.
    private static func batterySymbol(_ percent: Int?) -> String {
        guard let percent else { return "battery.50percent" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}
