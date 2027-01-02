import Foundation

/// Reads Agent history from the lane, connected-tool archive and machine
/// events already on this Mac. Does not change session accounting.
extension SessionStore {
    /// One period of agent evidence, plus the return summary since the
    /// last known away or lock. Return totals use their own window, so they do
    /// not change when the selected period changes.
    func agentHistory(scope: AgentHistoryScope) -> AgentHistorySnapshot? {
        let moment = now()
        let calendar = periodCalendar
        guard let periodBounds = AgentHistory.bounds(scope: scope, now: moment, calendar: calendar) else {
            return nil
        }
        let lookback = machineEventLookback(endingAt: moment, calendar: calendar)
        let events = machineEvents(in: lookback)
        var pending = engine.pendingAwayRange
        func consider(_ range: DateInterval) {
            guard range.start >= lookback.start, range.end <= moment, range.duration > 0,
                  range.start > (pending?.start ?? .distantPast) else { return }
            pending = (range.start, range.end)
        }
        for receipt in engine.awayDecisions where receipt.isResolved && receipt.creditedSeconds == 0
            && (receipt.insertedRecord?.countsAsFocus != true || receipt.filedMeeting != nil) {
            consider(receipt.range)
        }
        var lanes: [(start: Date, end: Date, spans: [AgentSpan]?)] = []
        let earliest = min(lookback.start, periodBounds.start)
        for record in engine.archive.records where record.end > earliest && record.start < moment {
            if record.breakOrigin == .away, record.end >= record.start {
                consider(DateInterval(start: record.start, end: record.end))
            }
            if !record.workType.isBreak { lanes.append((record.start, record.end, record.agentLane)) }
        }
        func laneRecords(in bounds: DateInterval) -> [[AgentSpan]?] {
            lanes.filter { $0.end > bounds.start && $0.start < bounds.end }.map(\.spans)
        }
        let anchor = AgentHistory.lastAway(events: events,
                                           pendingAwayStart: pending?.start,
                                           pendingAwayEnd: pending?.end,
                                           now: moment)
        let returnBounds = anchor.map { DateInterval(start: $0.at, end: max($0.at, moment)) }
        let evidenceBounds = union(periodBounds, returnBounds ?? periodBounds)
        return AgentHistory.snapshot(
            scope: scope,
            now: moment,
            calendar: calendar,
            laneRecords: laneRecords(in: periodBounds),
            returnLaneRecords: laneRecords(in: returnBounds ?? periodBounds),
            runningLane: engine.runningAgentSpans,
            intervals: agentHistoryIntervals(in: evidenceBounds, at: moment),
            outstanding: agentAttentionItems,
            appUse: effectiveUsageSnapshot?.sessions.filter {
                $0.end > periodBounds.start && $0.start < periodBounds.end
            }.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) },
            events: events,
            pendingAwayStart: pending?.start,
            pendingAwayEnd: pending?.end,
            adaptersEnabled: agentActivity?.enabledAdapterIDs.isEmpty == false)
    }

    /// Open requests already have stable identity in the attention list.
    /// Their projected end time is not a completed wait.
    private func agentHistoryIntervals(in bounds: DateInterval, at moment: Date) -> [AgentActivityInterval] {
        guard let model = agentActivity else { return [] }
        let archived = model.archive.intervals(in: bounds)
        let live = model.liveIntervals(at: moment).filter { $0.start < bounds.end && $0.end > bounds.start }
        var byID: [UUID: AgentActivityInterval] = [:]
        for item in archived { byID[item.id] = item }
        for item in live where !item.kind.isWait { byID[item.id] = item }
        return byID.values.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    private func machineEvents(in bounds: DateInterval) -> [MachineEvent] {
        machineEventLog?.events(in: bounds) ?? []
    }

    /// Enough history to find the last lock or sleep without scanning years.
    private func machineEventLookback(endingAt moment: Date, calendar: Calendar) -> DateInterval {
        let start = calendar.date(byAdding: .day, value: -14, to: calendar.startOfDay(for: moment))
            ?? calendar.startOfDay(for: moment)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: moment)) ?? moment
        return DateInterval(start: start, end: end)
    }

    private func union(_ first: DateInterval, _ second: DateInterval) -> DateInterval {
        DateInterval(start: min(first.start, second.start), end: max(first.end, second.end))
    }
}
