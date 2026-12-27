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
    /// then, so subsequent passive-cap and long-away-cap timers measure from
    /// `filmEndedAt` rather than being permanently disabled after a short clip.
    private var filmSeen = false
    private var filmEndedAt: Date?

    /// Idle in this quiet stretch counts from an agent's last step after any
    /// film ended: what the long-away cap may move back to the last input (or
    /// `filmEndedAt` when a film came first).
    var idleAnchoredToAgent: Bool {
        guard let seen = lastAgentSeen else { return false }
        if !filmSeen { return true }
        guard let filmEnd = filmEndedAt else { return false }
        return seen > filmEnd
    }
    /// Idle counts only from passive network/CPU traffic (no active film, no
    /// explicit agent hook): backdated once `AgentPresence.passiveCap` passes
    /// with no human input (or since `filmEndedAt` when a film came earlier).
    var idleAnchoredToPassiveTraffic: Bool {
        guard lastAgentSeen != nil, !explicitAgentSeen else { return false }
        if !filmSeen { return true }
        guard let filmEnd = filmEndedAt, let seen = lastAgentSeen else { return false }
        return seen > filmEnd
    }

    /// Earliest instant an agent-anchored idle pause may backdate to without
    /// erasing a film that genuinely played earlier in this quiet stretch.
    func backdateFloor(lastInput: Date) -> Date {
        if let filmEnd = filmEndedAt { return max(lastInput, filmEnd) }
        return lastInput
    }

    /// Where an automatic sleep/lock's absence should start when quiet preceded
    /// it. Respects an active film or explicit hooked agent (returning nil so
    /// away begins at the lock/sleep), and backdates pure idle or passive-only
    /// traffic to the user's real last input (or `filmEndedAt` after a film).
    func effectiveQuietStart(rawQuiet: TimeInterval, at now: Date) -> Date? {
        if lastSampleWatching, lastSampleFilm || explicitAgentSeen { return nil }
        let inputStart = now.addingTimeInterval(-rawQuiet)
        if explicitAgentSeen, let anchor = watchingEndedAt ?? lastAgentSeen {
            return min(max(anchor, inputStart), now)
        }
        if let filmEnd = filmEndedAt {
            return min(max(filmEnd, inputStart), now)
        }
        return inputStart
    }

    /// The Mac's clock was changed. The quiet so far keeps its length.
    mutating func clockMoved(by delta: TimeInterval) {
        watchingEndedAt?.addTimeInterval(delta)
        lastAgentSeen?.addTimeInterval(delta)
        filmEndedAt?.addTimeInterval(delta)
    }

    /// Recent input: nothing to tell apart, and any watching is over.
    mutating func noteInput() { self = QuietSampler() }

    mutating func read(now: Date, quiet: TimeInterval, film: Bool, agentSeen: Date?,
                       agentIsExplicit: Bool = true,
                       idlePaused: Bool, pastCap: Bool = false,
                       pastPassiveCap: Bool = false,
                       cap: TimeInterval? = nil,
                       passiveLimit: TimeInterval? = nil) -> (event: SessionEvent, trackerSeconds: TimeInterval) {
        // A clock stepped back leaves these in the future. They prove nothing,
        // then or once the clock catches up: kept, one came due half an hour
        // later as "the watching just ended" and asked about an absence with
        // nobody back. A negative idle would have read the same way.
        if let end = watchingEndedAt, end > now { watchingEndedAt = nil }
        if let seen = lastAgentSeen, seen > now { lastAgentSeen = nil }
        if let filmEnd = filmEndedAt, filmEnd > now { filmEndedAt = nil }
        let film = film && !idlePaused
        // Only a film taken as presence spares the stretch: one that starts
        // during an idle pause is nobody's, and must not keep the cap away.
        if film {
            filmSeen = true
            filmEndedAt = nil
        } else if (lastSampleFilm || filmSeen), filmEndedAt == nil {
            filmEndedAt = now
        }
        if !film, pastCap {
            if !filmSeen {
                self = QuietSampler()
                return (.idleObserved(seconds: quiet), quiet)
            } else if let filmEnd = filmEndedAt {
                let postFilm = max(0, now.timeIntervalSince(filmEnd))
                let threshold = cap ?? FocusConstants.defaultLongAwayCap
                if postFilm >= threshold {
                    self = QuietSampler()
                    return (.idleObserved(seconds: postFilm), postFilm)
                }
            }
        }
        let agentSeen = idlePaused ? nil : agentSeen
        if agentSeen != nil, agentIsExplicit { explicitAgentSeen = true }
        if !film, pastPassiveCap, !explicitAgentSeen {
            if !filmSeen {
                self = QuietSampler()
                return (.idleObserved(seconds: quiet), quiet)
            } else if let filmEnd = filmEndedAt {
                let postFilm = max(0, now.timeIntervalSince(filmEnd))
                let threshold = passiveLimit ?? AgentPresence.passiveCap
                if postFilm >= threshold {
                    self = QuietSampler()
                    return (.idleObserved(seconds: postFilm), postFilm)
                }
            }
        }
        // Passive background CPU/network traffic never turns a film into
        // credited AI agent work; only an explicit agent hook ping does.
        let activeAgent = agentSeen != nil && (!film || agentIsExplicit)
        if activeAgent, let agentSeen { lastAgentSeen = agentSeen }
        if film || activeAgent {
            lastSampleWatching = true
            lastSampleFilm = film
            watchingEndedAt = nil
            let seconds = !activeAgent ? since(lastAgentSeen, quiet: quiet, now: now) : quiet
            return (.watchingObserved(seconds: seconds, byAgent: activeAgent), quiet)
        }
        if lastSampleWatching {
            watchingEndedAt = lastSampleFilm ? (filmEndedAt ?? now) : (lastAgentSeen ?? now)
        }
        lastSampleWatching = false
        lastSampleFilm = false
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
