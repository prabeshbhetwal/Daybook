import Foundation

/// Display evidence shared by day timelines and agent summaries. Time is
/// partitioned by session before it is grouped, and all lengths are unions
/// of confirmed ranges. A run with no known end contributes a start mark.
enum AgentTimeline {
    struct Activity: Equatable {
        let tool: Tool
        let kind: AgentActivityIntervalKind
        let start: Date
        let end: Date?
        var ongoing = false

        var range: DateInterval? {
            guard let end, end > start else { return nil }
            return DateInterval(start: start, end: end)
        }

        static func recorded(_ interval: AgentActivityInterval) -> Self {
            Self(tool: Tool(adapterID: interval.adapterID), kind: interval.kind,
                 start: interval.start, end: interval.certainty == .confirmed ? interval.end : nil)
        }
    }

    /// Use the installed catalogue for display. Adapter-supplied labels can
    /// contain arbitrary text, including the very workspace we must hide.
    struct Tool: Equatable, Hashable {
        let adapterID: String

        init(adapterID: String) {
            self.adapterID = AgentAdapterRegistry.descriptor(for: adapterID)?.id
                ?? (AgentAdapterRegistry.isCustomAdapterID(adapterID) ? "custom" : "")
        }

        var name: String {
            if adapterID == "custom" { return "Custom agent" }
            return AgentAdapterRegistry.descriptor(for: adapterID)?.plainTitle ?? "Agent"
        }

        var symbol: String {
            switch adapterID {
            case "t3-code": return "square.stack.3d.up"
            case "claude-code": return "sun.max"
            case "codex-cli", "codex-app-server": return "terminal"
            case "gemini-cli", "antigravity": return "sparkles"
            case "cursor": return "cursorarrow.rays"
            case "opencode": return "chevron.left.forwardslash.chevron.right"
            case "copilot": return "person.crop.rectangle"
            default: return "cpu"
            }
        }
    }

    enum Participant: Equatable {
        case you, both, agent

        var title: String {
            switch self {
            case .you: return "You worked"
            case .both: return "You and an agent worked"
            case .agent: return "Agent worked"
            }
        }

        var symbol: String {
            switch self {
            case .you: return "person"
            case .both: return "person.badge.plus"
            case .agent: return "cpu"
            }
        }
    }

    struct Participation: Equatable {
        let bounds: DateInterval
        let you: [DateInterval]
        let agent: [DateInterval]
        let tools: [Run]
        let hasDeclaredWork: Bool
        let hasYou: Bool

        var participant: Participant {
            let worked = !agent.isEmpty || tools.contains { !$0.kind.isWait }
            return worked ? (hasYou ? .both : .agent) : .you
        }
    }

    struct Run: Identifiable, Equatable {
        let tool: Tool
        let kind: AgentActivityIntervalKind
        let start: Date
        var ranges: [DateInterval]
        var ongoing = false

        var end: Date { ranges.last?.end ?? start }
        var duration: TimeInterval? { ranges.isEmpty ? nil : ranges.reduce(0) { $0 + $1.duration } }
        var id: String {
            let certainty = ranges.isEmpty && !ongoing ? "-unknown" : ""
            return "agent-\(tool.adapterID)-\(kind.waitKind?.rawValue ?? "work")-\(start.timeIntervalSince1970)\(certainty)"
        }
    }

    struct Session {
        let id: UUID
        let bounds: DateInterval
        let humanRanges: [DateInterval]
        let worked: TimeInterval
        let lane: [AgentSpan]
    }

    struct Day: Equatable {
        var sessions: [UUID: Participation] = [:]
        var outside: [Run] = []
    }

    static func day(in bounds: DateInterval, sessions: [Session], activity: [Activity]) -> Day {
        let visible = activity.compactMap { item -> Activity? in
            if item.ongoing, item.start < bounds.start {
                return Activity(tool: item.tool, kind: item.kind, start: bounds.start, end: nil, ongoing: true)
            }
            return clipped(item, to: bounds)
        }
        var remaining = visible
        var result = Day()
        // If old records overlap, assign connected-tool evidence to the
        // first stretch that displays it, so no row repeats another's time.
        for session in sessions.sorted(by: {
            ($0.bounds.start, $0.bounds.end, $0.id.uuidString) < ($1.bounds.start, $1.bounds.end, $1.id.uuidString)
        }) {
            let inside = remaining.compactMap { clipped($0, to: session.bounds) }
            remaining = remaining.flatMap { outside($0, of: session.bounds) }
            if let detail = participation(in: session, activity: inside) {
                result.sessions[session.id] = detail
            }
        }
        result.outside = runs(remaining, bridge: AgentPresence.window, avoiding: sessions.map(\.bounds))
        return result
    }

    static func participation(in session: Session, activity: [Activity]) -> Participation? {
        let activities = activity.compactMap { clipped($0, to: session.bounds) }
        let lane = session.lane.compactMap { $0.clipped(from: session.bounds.start, to: session.bounds.end) }
        guard !lane.isEmpty || !activities.isEmpty else { return nil }
        let unattended = lane.filter { !$0.isAlongside }.map { DateInterval(start: $0.start, end: $0.end) }
        let you = AgentLane.subtracting(unattended, from: AgentLane.merged(session.humanRanges.compactMap {
            $0.intersection(with: session.bounds).flatMap { $0.duration > 0 ? $0 : nil }
        }))
        let agent = confirmedWork(lane: lane, activity: activities, in: session.bounds)
        let unattendedSeconds = AgentLane.merged(unattended).reduce(0) { $0 + $1.duration }
        let hasYou = !you.isEmpty || session.worked > unattendedSeconds || lane.contains(where: \.isAlongside)
        return Participation(bounds: session.bounds, you: you, agent: agent,
                             tools: runs(activities), hasDeclaredWork: lane.contains(where: \.isDeclared),
                             hasYou: hasYou)
    }

    static func confirmedWork(lane: [AgentSpan], activity: [Activity], in bounds: DateInterval) -> [DateInterval] {
        let sessionRanges = lane.compactMap { $0.clipped(from: bounds.start, to: bounds.end) }
            .map { DateInterval(start: $0.start, end: $0.end) }
        let connected = activity.filter { !$0.kind.isWait }.compactMap { clipped($0, to: bounds)?.range }
        return AgentLane.merged(sessionRanges + connected)
    }

    static func runs(_ activity: [Activity], bridge: TimeInterval = 0,
                     avoiding occupied: [DateInterval] = []) -> [Run] {
        var result: [Run] = []
        for (tool, entries) in Dictionary(grouping: activity, by: \.tool) {
            for (kind, pieces) in Dictionary(grouping: entries, by: \.kind) {
                let otherKinds = entries.filter { $0.kind != kind }
                var grouped: [Run] = []
                for range in AgentLane.merged(pieces.compactMap(\.range)) {
                    if let last = grouped.last, range.start.timeIntervalSince(last.end) <= bridge,
                       !occupied.contains(where: { $0.end > last.end && $0.start < range.start }),
                       !otherKinds.contains(where: {
                           ($0.end ?? $0.start) >= last.end && $0.start < range.start
                       }) {
                        grouped[grouped.count - 1].ranges.append(range)
                    } else {
                        grouped.append(Run(tool: tool, kind: kind, start: range.start, ranges: [range]))
                    }
                }
                // Parallel runs can share a tool and start, but one confirmed
                // end cannot establish another run's unobserved end.
                for (start, marks) in Dictionary(grouping: pieces.filter { $0.end == nil }, by: \.start) {
                    if marks.contains(where: \.ongoing) {
                        grouped.append(Run(tool: tool, kind: kind, start: start, ranges: [], ongoing: true))
                    }
                    if marks.contains(where: { !$0.ongoing }) {
                        result.append(Run(tool: tool, kind: kind, start: start, ranges: []))
                    }
                }
                // A live mark and a confirmed run can start at the same time.
                // Keep one row, with the measured portion and the live state.
                for (_, matches) in Dictionary(grouping: grouped, by: \.start) {
                    guard var row = matches.first else { continue }
                    row.ongoing = matches.contains(where: \.ongoing)
                    result.append(row)
                }
            }
        }
        return result.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    private static func clipped(_ activity: Activity, to bounds: DateInterval) -> Activity? {
        guard let range = activity.range else {
            if activity.end == nil, bounds.holds(activity.start) { return activity }
            return nil
        }
        guard let clipped = range.intersection(with: bounds), clipped.duration > 0 else { return nil }
        return Activity(tool: activity.tool, kind: activity.kind, start: clipped.start, end: clipped.end)
    }

    private static func outside(_ activity: Activity, of bounds: DateInterval) -> [Activity] {
        guard let range = activity.range else { return bounds.holds(activity.start) ? [] : [activity] }
        return AgentLane.subtracting([bounds], from: [range]).map {
            Activity(tool: activity.tool, kind: activity.kind, start: $0.start, end: $0.end)
        }
    }
}
