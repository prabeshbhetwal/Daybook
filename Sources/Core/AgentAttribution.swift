import Foundation

/// One independently observed human coding stretch with an optional reliably
/// mapped workspace (never guessed from an unrelated window or background agent).
struct HumanCodingSpan: Equatable {
    var start: Date
    var end: Date
    var workspace: AgentWorkspace?

    var interval: DateInterval { DateInterval(start: start, end: max(start, end)) }
}

/// Workspace-scoped accounting separating human coding time from agent work
/// and human handoff waits.
struct WorkspaceAgentAccounting: Equatable {
    /// Nil key represents events whose workspace could not be reliably resolved.
    let workspaceKey: String?
    let workspaceName: String?
    let humanCodingSeconds: TimeInterval
    let agentWorkingSeconds: TimeInterval
    let confirmedWaitSeconds: TimeInterval
    let uncertainWaitSeconds: TimeInterval
}

/// Day- or range-scoped summary separating human coding from AI agent work and waits.
///
/// Accounting invariants:
/// 1. Agent work and agent waits NEVER add to `humanCodingSeconds`.
/// 2. Agent waits NEVER subtract from `humanCodingSeconds`.
/// 3. Human coding in workspace B during workspace A's wait credits B 100%,
///    credits A 0%, and leaves A's confirmed wait unchanged.
/// 4. Human coding in workspace A during workspace A's wait counts each human
///    second once (unioned) and leaves A's confirmed wait separate and unchanged.
/// 5. Intervals whose end was uncertain (disconnect, stale timeout, restart)
///    are reported separately in `uncertainWaitSeconds` / `uncertainWorkSeconds`
///    rather than presented as exact confirmed durations.
struct AgentDayAccounting: Equatable {
    let humanCodingSeconds: TimeInterval
    let agentWorkingSeconds: TimeInterval
    let uncertainWorkingSeconds: TimeInterval
    let confirmedWaitSeconds: TimeInterval
    let uncertainWaitSeconds: TimeInterval
    let byWorkspace: [WorkspaceAgentAccounting]

    func workspace(_ workspace: AgentWorkspace?) -> WorkspaceAgentAccounting {
        let key = workspace?.canonicalKey
        return byWorkspace.first(where: { $0.workspaceKey == key })
            ?? WorkspaceAgentAccounting(
                workspaceKey: key,
                workspaceName: workspace?.displayName,
                humanCodingSeconds: 0,
                agentWorkingSeconds: 0,
                confirmedWaitSeconds: 0,
                uncertainWaitSeconds: 0)
    }

    static let empty = AgentDayAccounting(
        humanCodingSeconds: 0,
        agentWorkingSeconds: 0,
        uncertainWorkingSeconds: 0,
        confirmedWaitSeconds: 0,
        uncertainWaitSeconds: 0,
        byWorkspace: [])
}

/// Pure calculations pairing independently observed human coding evidence with
/// recorded AI agent activity and handoff wait intervals.
enum AgentAttribution {

    /// Computes non-overlapping totals inside `bounds`.
    /// Human coding comes solely from `humanSpans` (never from `agentIntervals`).
    static func summarize(in bounds: DateInterval,
                          humanSpans: [HumanCodingSpan],
                          agentIntervals: [AgentActivityInterval]) -> AgentDayAccounting {
        guard bounds.duration > 0 else { return .empty }

        let clippedHuman: [(workspace: AgentWorkspace?, interval: DateInterval)] = humanSpans.compactMap { span in
            let low = max(span.start, bounds.start)
            let high = min(span.end, bounds.end)
            guard high > low else { return nil }
            return (span.workspace, DateInterval(start: low, end: high))
        }

        let clippedAgent = agentIntervals.compactMap { $0.clipped(to: bounds) }

        let totalHuman = mergedSeconds(clippedHuman.map(\.interval))
        let totalWorkConfirmed = mergedSeconds(
            clippedAgent
                .filter { $0.kind == .working && $0.certainty == .confirmed }
                .map { DateInterval(start: $0.start, end: $0.end) })
        let totalWorkUncertain = mergedSeconds(
            clippedAgent
                .filter { $0.kind == .working && $0.certainty == .uncertainEnded }
                .map { DateInterval(start: $0.start, end: $0.end) })
        let totalWaitConfirmed = mergedSeconds(
            clippedAgent
                .filter { $0.kind.isWait && $0.certainty == .confirmed }
                .map { DateInterval(start: $0.start, end: $0.end) })
        let totalWaitUncertain = mergedSeconds(
            clippedAgent
                .filter { $0.kind.isWait && $0.certainty == .uncertainEnded }
                .map { DateInterval(start: $0.start, end: $0.end) })

        // Group independently by canonical workspace key (nil = unknown workspace).
        var allKeys: Set<String?> = []
        var namesByKey: [String?: String] = [:]
        var humanByKey: [String?: [DateInterval]] = [:]
        var workByKey: [String?: [DateInterval]] = [:]
        var confirmedWaitByKey: [String?: [DateInterval]] = [:]
        var uncertainWaitByKey: [String?: [DateInterval]] = [:]

        for item in clippedHuman {
            let key = item.workspace?.canonicalKey
            allKeys.insert(key)
            if let name = item.workspace?.displayName { namesByKey[key] = name }
            humanByKey[key, default: []].append(item.interval)
        }

        for item in clippedAgent {
            let key = item.workspace?.canonicalKey
            allKeys.insert(key)
            if let name = item.workspace?.displayName { namesByKey[key] = name }
            let span = DateInterval(start: item.start, end: item.end)
            switch (item.kind, item.certainty) {
            case (.working, _):
                workByKey[key, default: []].append(span)
            case (.waiting, .confirmed):
                confirmedWaitByKey[key, default: []].append(span)
            case (.waiting, .uncertainEnded):
                uncertainWaitByKey[key, default: []].append(span)
            }
        }

        let perWorkspace = allKeys.map { key in
            WorkspaceAgentAccounting(
                workspaceKey: key,
                workspaceName: namesByKey[key],
                humanCodingSeconds: mergedSeconds(humanByKey[key] ?? []),
                agentWorkingSeconds: mergedSeconds(workByKey[key] ?? []),
                confirmedWaitSeconds: mergedSeconds(confirmedWaitByKey[key] ?? []),
                uncertainWaitSeconds: mergedSeconds(uncertainWaitByKey[key] ?? []))
        }
        .sorted { lhs, rhs in
            switch (lhs.workspaceKey, rhs.workspaceKey) {
            case (let a?, let b?): return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return false
            }
        }

        return AgentDayAccounting(
            humanCodingSeconds: totalHuman,
            agentWorkingSeconds: totalWorkConfirmed,
            uncertainWorkingSeconds: totalWorkUncertain,
            confirmedWaitSeconds: totalWaitConfirmed,
            uncertainWaitSeconds: totalWaitUncertain,
            byWorkspace: perWorkspace)
    }

    /// Derives Daybook's authoritative hands-on coding intervals from recorded
    /// `AppUsageSession`s (using `PurposeMap` and the user's `purposeOverrides`),
    /// proving that background agent activity never injects human coding spans.
    static func humanCodingSpans(from usage: [AppUsageSession],
                                 purposeOverrides: [String: String] = [:]) -> [HumanCodingSpan] {
        usage.compactMap { session in
            guard session.seconds > 0,
                  PurposeMap.purpose(for: session.bundleID, activity: .active, overrides: purposeOverrides) == .coding
            else { return nil }
            return HumanCodingSpan(start: session.start, end: session.end, workspace: nil)
        }
    }

    private static func mergedSeconds(_ intervals: [DateInterval]) -> TimeInterval {
        AgentLane.merged(intervals).reduce(0) { $0 + $1.duration }
    }
}
