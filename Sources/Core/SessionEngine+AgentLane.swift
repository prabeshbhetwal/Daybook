import Foundation

/// The Agent lane: when an agent held the session with nobody at the keyboard.
/// Recorded as spans, never a total, so every cut that slices a record's
/// pauses slices these the same way.
extension SessionEngine {
    /// An agent was seen working at `signal`, the latest signal of a quiet
    /// stretch whose first signal was `first`, after the last input at
    /// `lastInput`. Only while the session runs on the agent's account.
    ///
    /// Short quiet is still the person's (reading, thinking), so the lane
    /// starts after it: `AgentPresence.shortQuiet` when the signal is `exact`
    /// (a hook or T3 Code), the idle threshold when Daybook only infers it.
    /// Under Count with my time the lane reaches back over that quiet, because
    /// app use drops it and it would otherwise count for nobody. A run already in
    /// the lane grows to the new signal; one silent longer than the presence
    /// window (a relaunch, a pause) starts a new span at this signal rather
    /// than bridge the gap.
    func noteAgentAtWork(first: Date, signal: Date, lastInput: Date, app: String?, liveSince: Date? = nil,
                         exact: Bool = false) {
        guard state == .running, handOffSince == nil, store.agentQuietPolicy.keepsSessionRunning,
              var spans = agentSpans, signal <= now() else { return }
        let threshold = store.idlePauseThreshold
        let youUntil = lastInput.addingTimeInterval(exact ? min(AgentPresence.shortQuiet, threshold) : threshold)
        guard signal > youUntil else { return }
        let earliest = store.agentQuietPolicy == .countAsWork ? lastInput : youUntil
        // A run alongside you ended with your last input; what follows is the agent's alone
        // and starts a span of its own rather than stretch the shared one.
        let sameQuiet = spans.last.map { !$0.isAlongside && abs($0.since.timeIntervalSince(lastInput)) < 1 } ?? false
        let knownStart = liveSince.map { max($0, earliest) }
        if let last = spans.last, sameQuiet,
           (knownStart.map { $0 <= last.end } ?? false) || signal.timeIntervalSince(last.end) <= AgentPresence.window {
            spans[spans.count - 1].end = max(last.end, signal)
        } else {
            let opening = knownStart ?? (sameQuiet ? signal : max(first, earliest))
            let start = min(max(opening, sessionStartDate), signal)
            spans.append(AgentSpan(start: start, end: signal, since: lastInput,
                                   app: store.isUsageTrackingEnabled ? app : nil))
        }
        agentSpans = spans
    }

    /// The running record's lane up to `end`: cut to the session and clear of
    /// its pauses, the open one included. Nil for a session begun before the
    /// lane existed, which shows no split.
    func agentSpansSoFar(until end: Date) -> [AgentSpan]? {
        guard var spans = agentSpans else { return nil }
        if isHandedOff, let since = handOffSince, let last = spans.indices.last, spans[last].isDeclared {
            let limit = store.agentUnattendedLimit
            let cappedEnd = FocusConstants.isNever(limit) ? end : min(end, since.addingTimeInterval(limit))
            spans[last].end = max(spans[last].end, max(spans[last].start, cappedEnd))
        }
        let paused = allNonCountingSpans(until: end)
        return AgentLane.counted(spans, in: DateInterval(start: sessionStartDate, end: max(sessionStartDate, end)),
                                 paused: paused)
    }

    /// A relaunch keeps the lane up to the checkpoint and no further: an
    /// agent on a Mac that went down was not seen working after it.
    func restoreAgentSpans(_ saved: [AgentSpan]?, savedAt: Date) {
        let keepsApps = store.isUsageTrackingEnabled
        agentSpans = saved.map { spans in
            spans.compactMap { span in
                var clipped = span.clipped(from: span.start, to: savedAt)
                if !keepsApps { clipped?.app = nil }
                return clipped
            }
        }
    }

    /// The running session's lane so far; nil when idle or begun before the lane.
    var runningAgentSpans: [AgentSpan]? {
        state == .idle ? nil : agentSpansSoFar(until: now())
    }
}

extension SessionEngine {
    /// The agent in `app` was at work at `signal` while the person was at the
    /// Mac in another app: both lanes hold this time. A run seen within the
    /// presence window grows; a longer silence starts a new span. `since`
    /// follows the person's input, so time spent together never meets the
    /// unattended limit.
    func noteAgentAlongside(signal: Date, lastInput: Date, app: String) {
        guard state == .running, handOffSince == nil, store.agentQuietPolicy.keepsSessionRunning,
              var spans = agentSpans, signal <= now(), signal >= sessionStartDate else { return }
        // Refuse to bridge across time the person spent directly inside the agent's own app.
        let blocked = agentAppsSeenAt[app]
        let kept = store.isUsageTrackingEnabled ? app : nil
        if let blocked, signal < blocked { return }
        if let last = spans.last, last.isAlongside, last.app == kept,
           signal.timeIntervalSince(last.end) <= AgentPresence.window,
           blocked.map({ $0 <= last.end }) ?? true {
            spans[spans.count - 1].end = max(last.end, signal)
            spans[spans.count - 1].since = max(last.since, lastInput)
        } else if spans.last.map({ signal > $0.end }) ?? true {
            spans.append(AgentSpan(start: signal, end: signal, since: lastInput, app: kept, alongside: true))
        }
        agentSpans = spans
    }

    /// Marks that the person is currently working directly inside `app`, an agent's own.
    func noteInAgentApp(_ app: String, at moment: Date) {
        agentAppsSeenAt[app] = max(agentAppsSeenAt[app] ?? moment, moment)
    }
}
