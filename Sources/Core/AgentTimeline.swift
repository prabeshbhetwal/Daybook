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
            switch adapterID {
            case "codex-app-server": self.adapterID = "codex-cli"
            default: self.adapterID = AgentAdapterRegistry.descriptor(for: adapterID)?.id
                ?? (AgentAdapterRegistry.isCustomAdapterID(adapterID) ? "custom" : "")
            }
        }

        private init(knownID: String) {
            adapterID = knownID
        }

        static func observed(in bundleID: String?) -> Self? {
            switch bundleID {
            case "com.openai.codex": return Self(knownID: "codex-cli")
            case "com.anthropic.claudefordesktop": return Self(knownID: "claude-desktop")
            case "com.todesktop.230313mzl4w4u92": return Self(knownID: "cursor")
            case "com.google.antigravity": return Self(knownID: "antigravity")
            case AgentPresence.t3CodeBundleID: return Self(knownID: "t3-code")
            default: return nil
            }
        }

        var bundleID: String? {
            switch adapterID {
            case "codex-cli": return "com.openai.codex"
            case "claude-desktop": return "com.anthropic.claudefordesktop"
            case "cursor": return "com.todesktop.230313mzl4w4u92"
            case "antigravity": return "com.google.antigravity"
            case "t3-code": return AgentPresence.t3CodeBundleID
            default: return nil
            }
        }

        var name: String {
            if adapterID == "custom" { return "Custom agent" }
            if adapterID == "claude-desktop" { return "Claude" }
            return AgentAdapterRegistry.descriptor(for: adapterID)?.plainTitle ?? "Agent"
        }

        var symbol: String {
            switch adapterID {
            case "t3-code": return "square.stack.3d.up"
            case "claude-code", "claude-desktop": return "sun.max"
            case "codex-cli": return "terminal"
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

    }

    struct Participation: Equatable {
        let bounds: DateInterval
        let you: [DateInterval]
        let agent: [DateInterval]
        let tools: [Run]
        let participants: [Tool]
        let hasDeclaredWork: Bool
        let hasYou: Bool
        /// When each agent still at work as the session began had started, so
        /// its run is not read as one that began with the session.
        var startedBefore: [Tool: Date] = [:]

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

    struct Group: Identifiable, Equatable {
        struct Lane: Identifiable, Equatable {
            let tool: Tool
            let work: [DateInterval]
            let marks: [Run]
            var id: Tool { tool }
        }

        let start: Date
        let end: Date
        let lanes: [Lane]
        let runs: [Run]
        let ranges: [DateInterval]
        let duration: TimeInterval?
        /// The work of one absence, gathered (`gathering`).
        let whileAway: Bool
        /// The part of its work that fell in an absence. A run can begin
        /// before the person leaves, or go on after they are back.
        var awayWork: [DateInterval] = []

        init(runs: [Run], whileAway: Bool = false) {
            self.runs = runs
            self.whileAway = whileAway
            start = runs.map(\.start).min() ?? .distantPast
            end = runs.map(\.end).max() ?? start
            let working = runs.filter { !$0.kind.isWait }
            ranges = AgentLane.merged((working.isEmpty ? runs : working).flatMap(\.ranges))
            duration = ranges.isEmpty ? nil : ranges.reduce(0) { $0 + $1.duration }
            lanes = AgentTimeline.orderedTools(runs.map(\.tool)).map { tool in
                let evidence = runs.filter { $0.tool == tool }
                return Lane(tool: tool,
                            work: AgentLane.merged(evidence.filter { !$0.kind.isWait }.flatMap(\.ranges)),
                            marks: evidence.filter { $0.kind.isWait || $0.ranges.isEmpty })
            }
        }

        var id: String { "agent-group-\(start.timeIntervalSince1970)" }
        var tools: [Tool] { lanes.map(\.tool) }
    }

    static func orderedTools(_ tools: [Tool]) -> [Tool] {
        Set(tools).sorted { ($0.name, $0.adapterID) < ($1.name, $1.adapterID) }
    }

    struct Day: Equatable {
        var sessions: [UUID: Participation] = [:]
        var outside: [Group] = []
        /// The time away inside the sessions, cut out of them where it is long
        /// enough for a row of its own.
        var absences: [DateInterval] = []
    }

    /// `earlier`: work before the day, for a run that came in with it.
    /// `absences`: time away inside a session that went on after it. What
    /// agents did then is not the session's.
    static func day(in bounds: DateInterval, sessions: [Session], activity: [Activity],
                    earlier: [Activity] = [], absences: [DateInterval] = []) -> Day {
        let known = AgentLane.merged(absences)
        let absences = known.filter { $0.duration >= AgentPresence.window }
        func attended(_ session: Session) -> [DateInterval] {
            guard absences.contains(where: { $0.start < session.bounds.end && $0.end > session.bounds.start }) else {
                return [session.bounds]
            }
            return AgentLane.subtracting(absences, from: [session.bounds])
        }
        let visible = activity.compactMap { item -> Activity? in
            if item.ongoing, item.start < bounds.start {
                return Activity(tool: item.tool, kind: item.kind, start: bounds.start, end: nil, ongoing: true)
            }
            return clipped(item, to: bounds)
        }
        var remaining = visible
        var result = Day()
        result.absences = known
        // If old records overlap, assign connected-tool evidence to the
        // first stretch that displays it, so no row repeats another's time.
        for session in sessions.sorted(by: {
            ($0.bounds.start, $0.bounds.end, $0.id.uuidString) < ($1.bounds.start, $1.bounds.end, $1.id.uuidString)
        }) {
            let pieces = attended(session)
            let inside = pieces.flatMap { piece in remaining.compactMap { clipped($0, to: piece) } }
            for piece in pieces { remaining = remaining.flatMap { outside($0, of: piece) } }
            if var detail = participation(in: session, activity: inside) {
                detail.startedBefore = startsBefore(session.bounds.start, in: activity + earlier)
                result.sessions[session.id] = detail
            }
        }
        result.outside = groups(runs(remaining), avoiding: sessions.flatMap(attended))
        return result
    }

    /// When each tool already at work at `moment` had started. Pieces of one
    /// tool's run that touch are one run.
    private static func startsBefore(_ moment: Date, in activity: [Activity]) -> [Tool: Date] {
        Dictionary(grouping: activity.filter { !$0.kind.isWait }, by: \.tool).compactMapValues { work in
            AgentLane.merged(work.compactMap(\.range)).first {
                $0.start < moment && $0.end > moment && moment.timeIntervalSince($0.start) >= 60
            }?.start
        }
    }

    /// Puts all the work of one absence in one group, however many agents and
    /// pauses it had. Work that began before it, or went on after it, keeps its
    /// own row, unless it is too short for one. A short absence, such as the
    /// start of a night before midnight, makes no session but is still time away.
    static func gathering(_ groups: [Group], whileAway known: [DateInterval]) -> [Group] {
        guard !known.isEmpty else { return groups }
        let absences = known.filter { $0.duration >= AgentPresence.window }.sorted { $0.start < $1.start }
        var gathered: [Int: [Group]] = [:]
        var result: [Group] = []
        for group in groups {
            let span = DateInterval(start: group.start, end: max(group.start, group.end))
            guard span.duration > 0 else {
                if let home = absences.firstIndex(where: { $0.holds(span.start) }) {
                    gathered[home, default: []].append(group)
                } else { result.append(group) }
                continue
            }
            func touches(_ absence: DateInterval, _ piece: DateInterval) -> Bool {
                absence.start < piece.end && absence.end > piece.start
            }
            func long(_ pieces: [DateInterval]) -> [DateInterval] { pieces.filter { $0.duration >= AgentPresence.window } }
            var beside = long(AgentLane.subtracting(absences, from: [span]))
            var during = AgentLane.subtracting(beside, from: [span])
            if !beside.isEmpty {
                during = long(during)
                beside = AgentLane.subtracting(during, from: [span])
            }
            let away = absences.reduce(0) { $0 + ($1.intersection(with: span)?.duration ?? 0) }
            guard away > 0, !during.isEmpty, !beside.isEmpty || away * 2 >= span.duration else {
                result.append(group)
                continue
            }
            let pieces = (beside + during).sorted { $0.start < $1.start }
            for (index, piece) in pieces.enumerated() {
                let runs = group.runs.compactMap { part(of: $0, in: piece, isLast: index == pieces.count - 1) }
                guard !runs.isEmpty else { continue }
                if during.contains(piece), let home = absences.firstIndex(where: { touches($0, piece) }) {
                    gathered[home, default: []].append(Group(runs: runs))
                } else { result.append(Group(runs: runs)) }
            }
        }
        result += gathered.values.map { Group(runs: $0.flatMap(\.runs), whileAway: true) }
        return result.map { group in
            var group = group
            let work = AgentLane.merged(group.lanes.flatMap(\.work))
            group.awayWork = AgentLane.subtracting(AgentLane.subtracting(known, from: work), from: work)
            return group
        }.sorted { $0.start < $1.start }
    }

    /// What of `run` falls in one of the pieces its group is cut into.
    private static func part(of run: Run, in piece: DateInterval, isLast: Bool) -> Run? {
        func holds(_ moment: Date) -> Bool {
            moment >= piece.start && (moment < piece.end || isLast && moment == piece.end)
        }
        guard !run.ranges.isEmpty else { return holds(run.start) ? run : nil }
        let ranges = run.ranges.compactMap { $0.intersection(with: piece) }.filter { $0.duration > 0 }
        guard let first = ranges.first, let last = ranges.last else { return nil }
        return Run(tool: run.tool, kind: run.kind, start: first.start, ranges: ranges,
                   ongoing: run.ongoing && last.end == run.end)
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
        let workTools = activities.filter { !$0.kind.isWait }.map(\.tool)
        let connected = activities.filter { !$0.kind.isWait }.compactMap(\.range)
        let namedLane = lane.compactMap { span -> Tool? in
            let range = DateInterval(start: span.start, end: span.end)
            guard !AgentLane.subtracting(connected, from: [range]).isEmpty else { return nil }
            return Tool.observed(in: span.app)
        }
        let participants = orderedTools(workTools + namedLane)
        let unattendedSeconds = AgentLane.merged(unattended).reduce(0) { $0 + $1.duration }
        let hasYou = !you.isEmpty || session.worked > unattendedSeconds || lane.contains(where: \.isAlongside)
        return Participation(bounds: session.bounds, you: you, agent: agent,
                             tools: runs(activities),
                             participants: participants.isEmpty && !lane.isEmpty ? [Tool(adapterID: "")] : participants,
                             hasDeclaredWork: lane.contains(where: \.isDeclared),
                             hasYou: hasYou)
    }

    static func confirmedWork(lane: [AgentSpan], activity: [Activity], in bounds: DateInterval) -> [DateInterval] {
        let sessionRanges = lane.compactMap { $0.clipped(from: bounds.start, to: bounds.end) }
            .map { DateInterval(start: $0.start, end: $0.end) }
        let connected = activity.filter { !$0.kind.isWait }.compactMap { clipped($0, to: bounds)?.range }
        return AgentLane.merged(sessionRanges + connected)
    }

    static func groups(_ runs: [Run], bridge: TimeInterval = AgentPresence.window,
                       avoiding occupied: [DateInterval] = []) -> [Group] {
        func close(_ left: Date, _ right: Date) -> Bool {
            right.timeIntervalSince(left) <= bridge
                && !occupied.contains { $0.start < right && $0.end > left }
        }
        var confirmed: [[Run]] = []
        var ends: [Date] = []
        let ordered = runs.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        for run in ordered where !run.ranges.isEmpty {
            if let end = ends.last, run.start <= end || close(end, run.start) {
                let index = confirmed.count - 1
                confirmed[index].append(run)
                ends[index] = max(end, run.end)
            } else {
                confirmed.append([run])
                ends.append(run.end)
            }
        }
        // Points can join nearby measured work. They never extend its reach
        // for grouping another interval or contribute a duration.
        let starts = confirmed.compactMap { $0.first?.start }
        var points: [Group] = []
        for run in ordered where run.ranges.isEmpty {
            let nearest = starts.indices.filter {
                if run.start < starts[$0] { return close(run.start, starts[$0]) }
                if run.start > ends[$0] { return close(ends[$0], run.start) }
                return true
            }.min {
                func distance(_ index: Int) -> TimeInterval {
                    max(0, starts[index].timeIntervalSince(run.start), run.start.timeIntervalSince(ends[index]))
                }
                return distance($0) < distance($1)
            }
            if let nearest { confirmed[nearest].append(run) }
            else { points.append(Group(runs: [run])) }
        }
        // Separate unknown starts of several tools at the same instant
        // share a row, so every timeline identity is unique.
        let unplaced = Dictionary(grouping: points, by: \.start).values.map {
            Group(runs: $0.flatMap(\.runs).sorted { $0.id < $1.id })
        }
        return (confirmed.map { Group(runs: $0) } + unplaced).sorted { $0.start < $1.start }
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
                        if let index = grouped.firstIndex(where: { $0.ranges.contains { $0.holds(start) } }) {
                            // The live start already belongs to a row with
                            // sampled work, possibly alongside earlier runs.
                            grouped[index].ongoing = true
                        } else {
                            grouped.append(Run(tool: tool, kind: kind, start: start, ranges: [], ongoing: true))
                        }
                    }
                    if marks.contains(where: { !$0.ongoing }) {
                        result.append(Run(tool: tool, kind: kind, start: start, ranges: []))
                    }
                }
                result += grouped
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
