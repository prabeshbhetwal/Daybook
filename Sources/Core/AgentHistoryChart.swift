import Foundation

/// The same recorded intervals at two scales. Only confirmed work and waits
/// with an observed end contribute to the figures.
struct AgentHistoryChart: Equatable {
    struct Block: Equatable, Identifiable {
        enum Kind: Equatable { case work, wait, unknown, waitingNow }
        let id: String
        let bounds: DateInterval
        let title: String
        let kind: Kind
        var isPoint: Bool { kind == .unknown || kind == .waitingNow }
    }

    struct Lane: Equatable, Identifiable {
        let id: String
        let title: String
        let tracks: [[Block]]

        init(id: String, title: String, blocks: [Block]) {
            self.id = id
            self.title = title
            var packed: [[Block]] = []
            for block in blocks.sorted(by: { ($0.bounds.start, $0.id) < ($1.bounds.start, $1.id) }) {
                if let free = packed.firstIndex(where: {
                    guard let last = $0.last else { return true }
                    return last.bounds.end <= block.bounds.start && last.bounds.start != block.bounds.start
                }) {
                    packed[free].append(block)
                } else {
                    packed.append([block])
                }
            }
            tracks = packed
        }
    }

    struct Day: Equatable, Identifiable {
        let start: Date
        let you: TimeInterval
        let both: TimeInterval
        let agent: TimeInterval
        var isFuture = false

        var id: Date { start }
        var total: TimeInterval { you + both + agent }
    }

    struct Tool: Equatable, Identifiable {
        let id: String
        let title: String
        let work: TimeInterval
        let wait: TimeInterval
        var total: TimeInterval { work + wait }
    }

    let tools: [Tool]
    let lanes: [Lane]
    let days: [Day]
    let axis: DateInterval?
    let agent: TimeInterval
    let both: TimeInterval?
    let waited: TimeInterval?
    let hasAgentEvidence: Bool

    init(scope: AgentHistoryScope, bounds: DateInterval, calendar: Calendar,
         appUse: [DateInterval]?, laneSpans: [AgentSpan], intervals: [AgentActivityInterval],
         outstanding: [AgentAttentionItem], adaptersEnabled: Bool) {
        let people = AgentLane.merged((appUse ?? []).compactMap { Self.clip($0, to: bounds) })
        let connected = intervals.compactMap { $0.clipped(to: bounds) }
        let session = AgentLane.merged(laneSpans.compactMap {
            $0.clipped(from: bounds.start, to: bounds.end)
        }.map { DateInterval(start: $0.start, end: $0.end) })
        let confirmed = AgentLane.merged(connected.filter { $0.kind == .working && $0.certainty == .confirmed }
            .map { DateInterval(start: $0.start, end: $0.end) })
        let agents = AgentLane.merged(session + confirmed)
        let waiting = connected.filter { $0.kind.isWait && $0.certainty == .confirmed }
            .map { DateInterval(start: $0.start, end: $0.end) }
        let byTool = Dictionary(grouping: connected, by: \.adapterID)
        tools = byTool.compactMap { id, events in
            let spans = events.filter { $0.certainty == .confirmed }
            let work = Self.seconds(AgentLane.merged(spans.filter { !$0.kind.isWait }
                .map { DateInterval(start: $0.start, end: $0.end) }))
            let wait = Self.seconds(AgentLane.merged(spans.filter { $0.kind.isWait }
                .map { DateInterval(start: $0.start, end: $0.end) }))
            guard work > 0 || wait > 0 else { return nil }
            return Tool(id: id, title: Self.toolTitle(id), work: work, wait: wait)
        }
        .sorted { $0.total == $1.total ? $0.id < $1.id : $0.total > $1.total }
        let live = outstanding.filter { $0.waitingSince < bounds.end && bounds.end >= $0.waitingSince }
        hasAgentEvidence = !agents.isEmpty || !connected.isEmpty || (!live.isEmpty && scope != .lastWeek)
        agent = Self.seconds(agents)
        both = appUse == nil ? nil : Self.overlap(people, agents)
        waited = adaptersEnabled || !waiting.isEmpty ? Self.seconds(AgentLane.merged(waiting)) : nil

        var lanes: [Lane] = []
        var days: [Day] = []
        var axis: DateInterval?
        if scope == .today {
            let humanBlocks = people.enumerated().map {
                Block(id: "you-\($0.offset)", bounds: $0.element, title: "Your recorded app use", kind: .work)
            }
            lanes = [Lane(id: "you", title: "You", blocks: humanBlocks)]
            let liveByTool = Dictionary(grouping: live, by: \.adapterID)
            let tools = Set(byTool.keys).union(liveByTool.keys)
            for tool in tools.sorted() {
                let events = byTool[tool] ?? []
                let requests = liveByTool[tool] ?? []
                let title = Self.toolTitle(tool)
                let blocks = events.map { event in
                    let kind: Block.Kind = event.certainty == .uncertainEnded ? .unknown
                        : (event.kind.isWait ? .wait : .work)
                    let activity = event.kind.waitKind?.displayName ?? "Working"
                    let end = kind == .unknown ? event.start : event.end
                    return Block(id: event.id.uuidString, bounds: DateInterval(start: event.start, end: end),
                                 title: "\(title) · \(activity)", kind: kind)
                }
                let open = requests.enumerated().map { index, request in
                    let start = max(request.waitingSince, bounds.start)
                    return Block(id: "\(tool)-waiting-\(index)", bounds: DateInterval(start: start, end: start),
                                 title: "\(title) · \(request.primaryWaitKind.displayName)", kind: .waitingNow)
                }
                lanes.append(Lane(id: tool, title: title, blocks: blocks + open))
            }
            let other = AgentLane.subtracting(confirmed, from: session)
            if !other.isEmpty {
                let blocks = other.enumerated().map {
                    Block(id: "session-\($0.offset)", bounds: $0.element,
                          title: "Agent work during a session", kind: .work)
                }
                lanes.append(Lane(id: "session", title: "Session agents", blocks: blocks))
            }
            let spans = lanes.flatMap(\.tracks).flatMap { $0 }.map(\.bounds)
            if let first = spans.map(\.start).min(), let last = spans.map(\.end).max(),
               let hourStart = calendar.dateInterval(of: .hour, for: first)?.start,
               let hourEnd = calendar.dateInterval(of: .hour, for: last)?.end {
                axis = DateInterval(start: hourStart, end: hourEnd)
            }
        } else {
            let slotsEnd = scope == .week
                ? calendar.date(byAdding: .day, value: 7, to: bounds.start) ?? bounds.end
                : bounds.end
            let today = calendar.startOfDay(for: bounds.end)
            var start = bounds.start
            while let next = calendar.date(byAdding: .day, value: 1, to: start), next > start {
                let day = DateInterval(start: start, end: max(start, min(next, bounds.end)))
                let human = people.compactMap { Self.clip($0, to: day) }
                let worked = agents.compactMap { Self.clip($0, to: day) }
                let together = Self.overlap(human, worked)
                days.append(Day(start: start, you: max(0, Self.seconds(human) - together), both: together,
                                agent: max(0, Self.seconds(worked) - together),
                                isFuture: scope == .week && start > today))
                if next >= slotsEnd { break }
                start = next
            }
        }
        self.lanes = lanes
        self.days = days
        self.axis = axis
    }

    static func toolTitle(_ adapterID: String) -> String {
        if adapterID == "agent-ping" { return "Agent" }
        return AgentAdapterRegistry.descriptor(for: adapterID)?.plainTitle ?? "Coding tool"
    }

    private static func seconds(_ spans: [DateInterval]) -> TimeInterval {
        spans.reduce(0) { $0 + $1.duration }
    }

    private static func overlap(_ you: [DateInterval], _ agents: [DateInterval]) -> TimeInterval {
        max(0, seconds(you) + seconds(agents) - seconds(AgentLane.merged(you + agents)))
    }

    private static func clip(_ interval: DateInterval, to bounds: DateInterval) -> DateInterval? {
        let start = max(interval.start, bounds.start)
        let end = min(interval.end, bounds.end)
        return end > start ? DateInterval(start: start, end: end) : nil
    }
}
