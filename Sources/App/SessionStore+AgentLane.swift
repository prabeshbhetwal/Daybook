import Foundation

/// Feeds the engine's Agent lane from the presence sampler, and reads it back
/// for the menu panel and History.
extension SessionStore {
    /// Keeps the first agent signal of the quiet stretch since `lastInput`:
    /// a span opens there, not where a minute of quiet first let it be seen.
    func noteAgentSignal(_ signal: Date?, lastInput: Date) {
        guard let signal, signal > lastInput else { return }
        let follows = latestAgentSignal.map {
            $0 > lastInput && signal.timeIntervalSince($0) <= AgentPresence.window
        } ?? false
        if !follows || firstAgentSignal.map({ $0 <= lastInput }) ?? true { firstAgentSignal = signal }
        latestAgentSignal = signal
    }

    /// The agent held the session at `signal`: the lane runs to it.
    func noteAgentAtWork(signal: Date, lastInput: Date, liveSince: Date?, app: String?, exact: Bool = false) {
        let first = firstAgentSignal.flatMap { $0 > lastInput ? $0 : nil } ?? signal
        engine.noteAgentAtWork(first: first, signal: signal, lastInput: lastInput,
                               app: app ?? agentApp(), liveSince: liveSince, exact: exact)
    }

    /// An agent works while the person works in another app: the lanes
    /// overlap, the agent in its app's category and the person in the one in
    /// front. An agent whose own app is in front is the person's work, and hides
    /// no other. A simple ping, a connected tool and T3 Code all count the same.
    func noteAgentAlongside(now: Date, lastInput: Date) {
        noteInsideAgentApp(at: now)
        let front = engine.currentAppBundleID, overrides = engine.store.purposeOverrides
        var sources = connectedAgents(at: now)
        if let ping = lastAlongsidePing, isRecent(ping, at: now) { sources.append((ping, agentPingHost)) }
        let beside = sources.compactMap { source -> (signal: Date, app: String)? in
            guard let app = source.app ?? engine.activeDetectedApp,
                  AgentPresence.worksAlongside(front: front, agentApp: app, overrides: overrides),
                  engine.agentAppsSeenAt[app].map({ source.signal > $0 }) ?? true else { return nil }
            return (source.signal, app)
        }
        guard let latest = beside.max(by: { $0.signal < $1.signal }) else { return }
        // Agents that take turns share one run, under the app it began in while
        // that agent still works, or each turn would cut the lane.
        let running = engine.runningAgentSpans?.last.flatMap { $0.isAlongside ? $0.app : nil }
        let app = beside.first { $0.app == running }?.app ?? latest.app
        engine.noteAgentAlongside(signal: latest.signal, lastInput: lastInput, app: app)
    }

    /// Marks that the person is in the app an agent is working in, if they are.
    func noteInsideAgentApp(at now: Date) {
        guard let front = engine.currentAppBundleID else { return }
        var agents = connectedAgents(at: now)
        if let ping = lastAgentPing, isRecent(ping, at: now) { agents.append((ping, agentPingHost)) }
        // An agent whose app isn't known is taken to work in the session's own.
        let inside = agents.isEmpty ? front == engine.activeDetectedApp
            : agents.contains { ($0.app ?? engine.activeDetectedApp) == front }
        if inside { engine.noteInAgentApp(front, at: now) }
    }

    /// Connected agents at work now, with the app each runs in when known.
    private func connectedAgents(at now: Date) -> [(signal: Date, app: String?)] {
        guard let model = agentActivity else { return [] }
        var agents: [(signal: Date, app: String?)] = []
        if model.hasFreshT3Work(at: now) { agents.append((now, AgentPresence.t3CodeBundleID)) }
        for session in model.engine.workingSessions where isRecent(session.lastObservedAt, at: now) {
            agents.append((session.lastObservedAt, agentHosts[session.key]))
        }
        return agents
    }

    private func isRecent(_ signal: Date, at now: Date) -> Bool {
        (0...AgentPresence.window).contains(now.timeIntervalSince(signal))
    }

    /// Simple pings don't say which app they come from. One that breaks a long
    /// silence usually follows a prompt, so an agent app then in front is it.
    /// Pings arriving while idle, locked, or with a dark display still record
    /// into Agent History immediately so a stopped ticker never drops them.
    func noteAgentPing(_ ping: Date, after earlier: Date?) {
        let front = engine.currentAppBundleID
        if earlier.map({ !isRecent($0, at: ping) }) ?? true {
            agentPingHost = front.flatMap { AgentPresence.appBundleIDs.contains($0) ? $0 : nil }
        }
        if AgentPresence.worksAlongside(front: front, agentApp: agentPingHost ?? engine.activeDetectedApp,
                                        overrides: engine.store.purposeOverrides) {
            lastAlongsidePing = ping
        }
        if !machineSleeping, !engine.isHandedOff,
           engine.state != .running || screenLocked || !readDisplayAwake(),
           let model = agentActivity {
            model.noteWorkOutsideSession(ping: ping, t3Working: model.hasFreshT3Work(at: ping),
                                         recording: true, at: ping)
            updateTicker()
        }
    }

    /// A connected session's first turn follows a prompt typed in its own app.
    func noteAgentHosts(_ model: AgentActivityModel) {
        let live = Set(model.engine.allSessions.filter { !$0.state.isEnded }.map(\.key))
        agentHosts = agentHosts.filter { live.contains($0.key) }
        guard let front = engine.currentAppBundleID,
              AgentPresence.isWorkApp(front, overrides: engine.store.purposeOverrides) else { return }
        for item in model.workingItems where item.sessionKey.adapterID != AgentAdapterRegistry.t3CodeID
            && agentHosts[item.sessionKey] == nil {
            agentHosts[item.sessionKey] = front
        }
    }

    /// Hands the running session to the agent (Labs): the Agent lane carries
    /// it, declared, until input or the unattended limit.
    func handOffToAgent() {
        guard !screenLocked else { return }
        engine.handOff(app: agentApp())
        refresh()
    }

    /// The person takes the session back from the agent.
    func takeBackFromAgent() {
        engine.takeBackFromAgent()
        refresh()
    }

    /// The app the agent works in, whose category its lane takes: the one its
    /// run began in when known, else the one in front if it is a work app,
    /// else the session's own app if that is one.
    private func agentApp() -> String? {
        let moment = now()
        var agents = connectedAgents(at: moment)
        if let ping = lastAgentPing, isRecent(ping, at: moment) { agents.append((ping, agentPingHost)) }
        if let app = agents.max(by: { $0.signal < $1.signal })?.app { return app }
        let overrides = engine.store.purposeOverrides
        return [engine.currentAppBundleID, engine.activeDetectedApp]
            .compactMap { $0 }
            .first { AgentPresence.isWorkApp($0, overrides: overrides) }
    }

    /// The lane across a History row's records, cut to `bounds`; nil when none of them has one.
    func agentLane(of session: DaySession, in bounds: DateInterval, at moment: Date,
                   recordsByID: [UUID: SessionRecord]? = nil) -> [AgentSpan]? {
        let lanes = session.recordIDs.map { id -> [AgentSpan]? in
            if engine.state != .idle, id == engine.activeRecordID { return engine.agentSpansSoFar(until: moment) }
            return (recordsByID?[id] ?? engine.archive.records.first(where: { $0.id == id }))?.agentLane
        }
        guard lanes.contains(where: { $0 != nil }) else { return nil }
        return lanes.flatMap { $0 ?? [] }.compactMap { $0.clipped(from: bounds.start, to: bounds.end) }
    }

    /// The Agent lane's share of the day's activity goals, by purpose raw value: under Count
    /// with my time, the part inside the unattended limit and inside focus stretches, in the
    /// agent app's own category. Empty under every other choice.
    func agentFocusByPurpose(_ sessions: [DaySession],
                             on day: Date,
                             rule: AgentGoalRule,
                             excludingWorkType: WorkType? = nil,
                             excludingSpans: [DateInterval] = [],
                             recordsByID: [UUID: SessionRecord]? = nil,
                             dayUsage: [AppUsageSession]? = nil,
                             cacheActivity: Bool = true) -> [String: TimeInterval] {
        guard rule.policy == .countAsWork,
              let bounds = Calendar.current.dateInterval(of: .day, for: day) else { return [:] }
        let overrides = engine.store.purposeOverrides
        var spans: [AppPurpose: [AgentSpan]] = [:]
        var together: [AppPurpose: TimeInterval] = [:]
        for session in sessions {
            let focus = focusIntervals(of: session,
                                       excludingWorkType: excludingWorkType,
                                       excludingSpans: excludingSpans,
                                       recordsByID: recordsByID)
            guard !focus.isEmpty else { continue }
            let phases = sessionActivity(for: session, recordsByID: recordsByID,
                                         dayUsage: dayUsage, cacheResult: cacheActivity)?.phases ?? []
            for span in rule.goalSpans(agentLane(of: session, in: bounds, at: now(), recordsByID: recordsByID) ?? []) {
                let purpose = PurposeMap.purpose(for: span.app, activity: .active, overrides: overrides)
                let pieces = focus.compactMap { span.clipped(from: $0.start, to: $0.end) }
                guard span.isAlongside else { spans[purpose, default: []] += pieces; continue }
                // The union within a category: what the person's own time already credits to this
                // activity is not counted again, at the share each phase credited it.
                let yours = phases.map { (span: DateInterval(start: $0.start, end: max($0.start, $0.end)),
                                          credit: $0.credited[purpose.rawValue] ?? 0) }
                for piece in pieces {
                    together[purpose, default: 0] += AgentLane.unclaimed(DateInterval(start: piece.start, end: piece.end),
                                                                         by: yours)
                }
            }
        }
        var result = Dictionary(uniqueKeysWithValues: spans.map { ($0.key.rawValue, AgentLane.seconds($0.value)) })
        for (purpose, seconds) in together { result[purpose.rawValue, default: 0] += seconds }
        return result
    }
}
