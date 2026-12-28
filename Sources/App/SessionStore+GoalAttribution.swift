import Foundation

struct GoalSource: Identifiable {
    let session: DaySession
    let credited: TimeInterval
    var id: UUID { session.id }
}

struct GoalReading {
    let totals: GoalAttribution
    let sources: [GoalSource]
    let hasOverlap: Bool
    let hasUsageArchive: Bool

    var sourcesByCredit: [GoalSource] {
        sources.sorted { left, right in
            if hasUsageArchive, left.credited != right.credited { return left.credited > right.credited }
            if left.session.start != right.session.start { return left.session.start > right.session.start }
            return left.id.uuidString < right.id.uuidString
        }
    }
}

extension SessionStore {
    /// Day totals and optional source links share the same
    /// local-day bounds, usage overlay, live session and policy.
    func goalReading(on day: Date, includeSources: Bool) -> GoalReading? {
        guard let bounds = SessionRecord.dayBounds(day, calendar: .current) else { return nil }
        let moment = now()
        let range = DateInterval(start: bounds.start, end: bounds.end)
        let allRecords = engine.archive.records(on: day)
        let records = allRecords.filter { $0.countsAsFocus }
        let snapshot = effectiveUsageSnapshot?.restricted(to: day)
        let current = runningThread()
        let live = storyRunningSpan == nil ? nil : current
        let rule = engine.store.agentGoalRule
        func credit(_ members: [SessionRecord], _ usage: [AppUsageSession],
                    _ includeLive: Bool, _ policy: AgentGoalRule) -> TimeInterval {
            guard snapshot != nil else { return 0 }
            let running = includeLive ? live : nil
            return FocusedActiveTime.seconds(
                in: range, records: members, usage: usage,
                running: running.map { (start: $0.start, end: moment) },
                runningWork: running?.workSeconds(in: bounds, now: moment),
                runningPaused: running?.pausedSpans, runningAgent: running?.agentSpans,
                agent: policy)
        }
        let sources: [GoalSource]
        if includeSources {
            let byID = Dictionary(grouping: records, by: \.id)
            let entries = SessionDigest.entries(records: allRecords, running: current,
                                                now: moment, day: day)
            sources = entries.compactMap { entry in
                guard case .session(let session) = entry, session.worked > 0 else { return nil }
                let members = session.recordIDs.flatMap { byID[$0] ?? [] }
                let running = session.isRunning && live != nil
                guard !members.isEmpty || running else { return nil }
                let span = DateInterval(start: session.start, end: max(session.start, session.end))
                let seconds = credit(members, snapshot?.restricted(to: span).sessions ?? [], running, rule)
                return GoalSource(session: session, credited: seconds)
            }
        } else {
            sources = []
        }
        let logged = records.reduce(0) { $0 + $1.workSeconds(in: bounds) }
            + (live?.workSeconds(in: bounds, now: moment) ?? 0)
        let dayUsage = snapshot?.sessions ?? []
        let hasUsageArchive = usage.map { archive in
            guard !archive.hadUnreadableRecords, !archive.hasSetAsideCopies,
                  archive.recoveryFailure == nil else { return false }
            return !archive.isReadOnly || archive.sessions.contains {
                $0.start < range.end && $0.end > range.start
            }
        } ?? false
        let counted = credit(records, dayUsage, true, rule)
        let handsOn = rule.policy == .countAsWork ? credit(records, dayUsage, true, .youOnly) : counted
        return GoalReading(totals: GoalAttribution(logged: logged, credited: counted, handsOn: handsOn),
                           sources: sources,
                           hasOverlap: sources.count > 1 && sources.reduce(0, { $0 + $1.credited }) > counted + 1,
                           hasUsageArchive: hasUsageArchive)
    }
}
