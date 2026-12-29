import Foundation

struct ProjectHistoryCard: Equatable {
    struct Week: Equatable, Identifiable {
        let start: Date
        var focus: TimeInterval = 0
        var id: Date { start }
    }

    var weeks: [Week]
    var lastWorked: Date?
    var agent: TimeInterval

    static func weekStart(at date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    init(records: [SessionRecord], now: Date, calendar: Calendar) {
        let currentWeek = Self.weekStart(at: now, calendar: calendar)
        weeks = (-7...0).compactMap { offset in
            guard let start = calendar.date(byAdding: .weekOfYear, value: offset, to: currentWeek),
                  let end = calendar.date(byAdding: .weekOfYear, value: 1, to: start) else { return nil }
            let bounds = DateInterval(start: start, end: end)
            let focus = records.reduce(0.0) { total, record in
                guard record.countsAsFocus, record.end > start, record.start < end else { return total }
                let worked = record.workSeconds(in: (start, end))
                let agent = record.agentSeconds(in: bounds)
                let shared = record.agentLane.map { AgentLane.together($0, in: bounds) } ?? 0
                return total + max(0, worked - agent + min(agent, shared))
            }
            return Week(start: start, focus: focus)
        }
        lastWorked = records.map(\.end).max()
        agent = records.reduce(0) { $0 + $1.agentSeconds() }
    }
}

struct ProjectHistoryOffer: Equatable, Identifiable {
    let name: String
    let sessionCount: Int
    let connectedTool: Bool

    var id: String { ProjectHistoryText.folded(name) }

    static func suggestions(sessions: [ProjectHistorySessionFact], toolNames: [String],
                            projects: [ProjectHistoryProject]) -> [Self] {
        let groups = Dictionary(grouping: sessions.filter { !$0.missing }) {
            ProjectHistoryText.folded($0.name)
        }
        let existing = Set(projects.map { ProjectHistoryText.folded($0.name) })
        let tools = Dictionary(toolNames.map { (ProjectHistoryText.folded($0), $0) },
                               uniquingKeysWith: { first, _ in first })
        return Set(groups.keys).union(tools.keys).subtracting(existing).compactMap { key -> Self? in
            let matches = groups[key] ?? []
            guard matches.count >= 2 || tools[key] != nil,
                  let source = tools[key] ?? matches.first?.name,
                  let name = ProjectHistoryText.cleaned(source, limit: ProjectHistoryLimits.name) else { return nil }
            return Self(name: name, sessionCount: matches.count, connectedTool: tools[key] != nil)
        }
        .sorted {
            if $0.sessionCount != $1.sessionCount { return $0.sessionCount > $1.sessionCount }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Connected tools supply an untrusted label. Only a display name enters
    /// the project read model, and only an accepted name enters a project.
    static func toolNames(in intervals: [AgentActivityInterval]) -> [String] {
        intervals.filter { $0.kind == .working }.compactMap(safeToolName(for:))
    }

    static func safeToolName(for interval: AgentActivityInterval) -> String? {
        guard let workspace = interval.workspace,
              let name = ProjectHistoryText.cleaned(workspace.displayName, limit: ProjectHistoryLimits.name),
              !name.contains(where: { "/\\:\n\r".contains($0) }),
              name != ".", name != "..", !name.hasPrefix("~"),
              UUID(uuidString: name) == nil else { return nil }
        let identifiers = [interval.sessionKey.sessionID, interval.sessionKey.sourceInstance, workspace.worktreeID ?? ""]
        guard !identifiers.contains(where: { name == $0 || ($0.count >= 8 && name.contains($0)) })
        else { return nil }
        return name
    }
}
