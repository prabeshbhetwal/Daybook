import Foundation

/// Tells a quiet stretch apart, one sample at a time, into idle and watched —
/// a film, a call, an AI agent at work — and says where idle counts from once
/// the watching ends. Pure, so each sample's reading can be checked with an
/// injected clock; the store feeds it once a second.
struct QuietSampler {
    private var lastSampleWatching = false
    private var lastSampleFilm = false
    /// Where idle counts from once watching ends: a film ends when it is no
    /// longer seen, an agent's run at its last step.
    private var watchingEndedAt: Date?
    /// The agent's last step in this quiet stretch. A film still on after the
    /// agent stops is watched from here, not from the keypress before the agent,
    /// or the film's pause would take the agent's counted work back.
    private var lastAgentSeen: Date?
    /// True when an explicit agent hook (`notifyutil`) confirmed activity in
    /// this quiet stretch, as opposed to passive network/CPU heuristics alone.
    private var explicitAgentSeen = false
    /// A film was seen in this quiet stretch. Its end counts as presence
    /// then, so the cap runs from there, not from the last input before it.
    private var filmSeen = false

    /// Idle in this quiet stretch counts from an agent's last step, with no
    /// film since: what the long-away cap may move back to the last input.
    var idleAnchoredToAgent: Bool { lastAgentSeen != nil && !filmSeen }
    /// Idle counts only from passive network/CPU traffic (no film, no explicit
    /// agent hook): backdated to the last input once `AgentPresence.passiveCap`
    /// passes with no human input.
    var idleAnchoredToPassiveTraffic: Bool { lastAgentSeen != nil && !explicitAgentSeen && !filmSeen }

    /// Where an automatic sleep/lock's absence should start when quiet preceded
    /// it. Respects an active film or explicit hooked agent (returning nil so
    /// away begins at the lock/sleep), and backdates pure idle or passive-only
    /// traffic to the user's real last input.
    func effectiveQuietStart(rawQuiet: TimeInterval, at now: Date) -> Date? {
        if lastSampleWatching, lastSampleFilm || explicitAgentSeen { return nil }
        let inputStart = now.addingTimeInterval(-rawQuiet)
        if filmSeen || explicitAgentSeen, let anchor = watchingEndedAt ?? lastAgentSeen {
            return min(max(anchor, inputStart), now)
        }
        return inputStart
    }

    /// Recent input: nothing to tell apart, and any watching is over.
    mutating func noteInput() { self = QuietSampler() }

    /// - Parameters:
    ///   - quiet: seconds since the last key or click.
    ///   - film: something on screen holds the display awake (`WatchDetector`).
    ///   - agentSeen: `AgentPresence.lastSeen`; nil when no agent counts now.
    ///   - agentIsExplicit: true when `agentSeen` came from an explicit hook ping
    ///     rather than passive `WorkTraffic`/`WorkLoad` heuristics alone.
    ///   - idlePaused: the session already paused as idle. Watching that starts
    ///     then is nobody's — autoplay, an agent left running — and its end
    ///     read as someone back: a fifteen-minute command between an agent's
    ///     pings ended an idle pause with the user still out, and asked about
    ///     25 minutes of an 80-minute absence.
    ///   - pastCap: quiet has reached the long-away cap. Nobody is here,
    ///     whatever an agent did meanwhile, so the absence runs from the last
    ///     input: measured from an agent's last step just before the cap, it
    ///     kept close to an hour away as work and asked about the rest.
    ///   - pastPassiveCap: quiet has reached `AgentPresence.passiveCap` with no
    ///     human input. Passive network/CPU traffic alone (without hooks or a
    ///     film) stops holding the session open and falls back to the last input.
    /// - Returns: the engine's event, and the quiet seconds for the usage tracker.
    mutating func read(now: Date, quiet: TimeInterval, film: Bool, agentSeen: Date?,
                       agentIsExplicit: Bool = true,
                       idlePaused: Bool, pastCap: Bool = false,
                       pastPassiveCap: Bool = false) -> (event: SessionEvent, trackerSeconds: TimeInterval) {
        // A clock stepped back leaves these in the future. They prove nothing,
        // then or once the clock catches up: kept, one came due half an hour
        // later as "the watching just ended" and asked about an absence with
        // nobody back. A negative idle would have read the same way.
        if let end = watchingEndedAt, end > now { watchingEndedAt = nil }
        if let seen = lastAgentSeen, seen > now { lastAgentSeen = nil }
        let film = film && !idlePaused
        // Only a film taken as presence spares the stretch: one that starts
        // during an idle pause is nobody's, and must not keep the cap away.
        if film { filmSeen = true }
        if pastCap, !filmSeen {
            self = QuietSampler()
            return (.idleObserved(seconds: quiet), quiet)
        }
        let agentSeen = idlePaused ? nil : agentSeen
        if agentSeen != nil, agentIsExplicit { explicitAgentSeen = true }
        if pastPassiveCap, !filmSeen, !explicitAgentSeen {
            self = QuietSampler()
            return (.idleObserved(seconds: quiet), quiet)
        }
        if let agentSeen { lastAgentSeen = agentSeen }
        if film || agentSeen != nil {
            lastSampleWatching = true
            lastSampleFilm = film
            watchingEndedAt = nil
            let seconds = agentSeen == nil ? since(lastAgentSeen, quiet: quiet, now: now) : quiet
            return (.watchingObserved(seconds: seconds, byAgent: agentSeen != nil), quiet)
        }
        if lastSampleWatching { watchingEndedAt = lastSampleFilm ? now : lastAgentSeen ?? now }
        lastSampleWatching = false
        // Once the watching stops, idle counts from then — not from the last
        // keypress before the film, which would put the film into the absence.
        let effective = since(watchingEndedAt, quiet: quiet, now: now)
        // Read only after a minute of quiet, so a few seconds since the
        // watching ended is not input: the engine takes under five as a return.
        return (.idleObserved(seconds: max(effective, FocusConstants.awayDebounce)), effective)
    }

    /// Quiet measured from `anchor` when that is later than the last input.
    private func since(_ anchor: Date?, quiet: TimeInterval, now: Date) -> TimeInterval {
        anchor.map { min(quiet, now.timeIntervalSince($0)) } ?? quiet
    }
}
