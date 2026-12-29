import Foundation

/// One pending human handoff request inside an agent session.
/// Tracked independently by `requestID` so parallel prompts never clear each other.
struct PendingAgentWait: Codable, Equatable, Hashable, Identifiable {
    let requestID: String
    let kind: AgentWaitKind
    let openedAt: Date
    let turnID: String?

    var id: String { requestID }
}

/// Live state of one tracked agent session.
enum AgentSessionState: Codable, Equatable {
    case working(since: Date)
    case waiting(since: Date, pending: [PendingAgentWait])
    case idle(since: Date)
    case ended(at: Date, reason: AgentEndReason)
    case unknown(since: Date, reason: AgentUnknownReason)

    var isWaiting: Bool {
        if case .waiting(_, let pending) = self { return !pending.isEmpty }
        return false
    }

    var isWorking: Bool {
        if case .working = self { return true }
        return false
    }

    var isEnded: Bool {
        if case .ended = self { return true }
        return false
    }

    var pendingWaits: [PendingAgentWait] {
        if case .waiting(_, let pending) = self { return pending }
        return []
    }
}

/// Whether a recorded interval's end time was directly observed or truncated by
/// disconnect, staleness, sleep/wake, restart or clock discontinuity.
enum AgentIntervalCertainty: String, Codable, Equatable, Hashable {
    case confirmed
    case uncertainEnded = "uncertain_ended"
}

/// What kind of recorded activity interval this represents.
/// Kept strictly separate from Daybook's human coding intervals.
enum AgentActivityIntervalKind: Codable, Equatable, Hashable {
    case working
    case waiting(AgentWaitKind)

    var isWait: Bool {
        if case .waiting = self { return true }
        return false
    }

    var waitKind: AgentWaitKind? {
        if case .waiting(let kind) = self { return kind }
        return nil
    }
}

/// One discrete recorded agent work or wait interval.
struct AgentActivityInterval: Codable, Equatable, Identifiable {
    let id: UUID
    let sessionKey: AgentSessionKey
    let providerDisplayName: String
    let adapterID: String
    let kind: AgentActivityIntervalKind
    let certainty: AgentIntervalCertainty
    var start: Date
    var end: Date
    let workspace: AgentWorkspace?

    init(id: UUID = UUID(),
         sessionKey: AgentSessionKey,
         providerDisplayName: String,
         adapterID: String,
         kind: AgentActivityIntervalKind,
         certainty: AgentIntervalCertainty,
         start: Date,
         end: Date,
         workspace: AgentWorkspace?) {
        self.id = id
        self.sessionKey = sessionKey
        self.providerDisplayName = providerDisplayName
        self.adapterID = adapterID
        self.kind = kind
        self.certainty = certainty
        self.start = start
        self.end = max(start, end)
        self.workspace = workspace
    }

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    func clipped(to bounds: DateInterval) -> AgentActivityInterval? {
        let low = max(start, bounds.start)
        let high = min(end, bounds.end)
        guard high > low else { return nil }
        var copy = self
        copy.start = low
        copy.end = high
        return copy
    }
}

/// Read-only snapshot of one tracked agent session for status surfaces and tests.
struct AgentSessionSnapshot: Codable, Equatable, Identifiable {
    let key: AgentSessionKey
    let adapterID: String
    var providerDisplayName: String
    var state: AgentSessionState
    var workspace: AgentWorkspace?
    var sessionLink: AgentSessionLink?
    var capabilities: AgentCapabilities
    var lastEventAt: Date
    var lastObservedAt: Date
    var host: AgentHostEvidence? = nil

    var id: String { key.storageKey }
}

/// Compact read model for Daybook's "Needs your attention" surface.
struct AgentAttentionItem: Equatable, Identifiable {
    let id: String
    let sessionKey: AgentSessionKey
    let adapterID: String
    let providerDisplayName: String
    let mode: AgentMode
    let workspaceName: String?
    let workspacePath: String?
    let primaryWaitKind: AgentWaitKind
    let pendingCount: Int
    let waitingSince: Date
    let sessionLink: AgentSessionLink?
    let host: AgentHostEvidence?

    init(id: String,
         sessionKey: AgentSessionKey,
         adapterID: String,
         providerDisplayName: String,
         mode: AgentMode,
         workspaceName: String?,
         workspacePath: String?,
         primaryWaitKind: AgentWaitKind,
         pendingCount: Int,
         waitingSince: Date,
         sessionLink: AgentSessionLink?,
         host: AgentHostEvidence? = nil) {
        self.id = id
        self.sessionKey = sessionKey
        self.adapterID = adapterID
        self.providerDisplayName = providerDisplayName
        self.mode = mode
        self.workspaceName = workspaceName
        self.workspacePath = workspacePath
        self.primaryWaitKind = primaryWaitKind
        self.pendingCount = pendingCount
        self.waitingSince = waitingSince
        self.sessionLink = sessionLink
        self.host = host
    }
}

/// Compact read model for working agents (shown separately from human coding).
struct AgentWorkingItem: Equatable, Identifiable {
    let id: String
    let sessionKey: AgentSessionKey
    let adapterID: String
    let providerDisplayName: String
    let mode: AgentMode
    let workspaceName: String?
    let workingSince: Date
    let sessionLink: AgentSessionLink?
}

/// Deterministic, provider-agnostic state machine and interval ledger for AI
/// coding agent activity and human handoffs.
///
/// Design guarantees:
/// - Provider-agnostic: no hard-coded provider names or terminal assumptions.
/// - Scoped identities: `(provider, mode, sourceInstance, sessionID)` prevent
///   cross-provider collisions.
/// - Independent pending waits: parallel prompts in one session track separate
///   request IDs; resolving one never clears another.
/// - Idempotent & out-of-order safe: duplicate deliveries add zero time; late
///   events never resurrect ended sessions; resolution arriving before open is
///   tombstoned so a late open never sticks.
/// - Honest staleness/loss: source disappearance, timeout, sleep/wake, clock
///   jump and app restart expire live status to `.unknown` (never `.resolved`)
///   with `.uncertainEnded` intervals so estimated durations are never shown as
///   exact.
final class AgentActivityEngine {

    struct Policy: Equatable {
        /// Max silence for a working session with no heartbeat/event before
        /// live status expires to `.unknown`.
        var workingStaleTimeout: TimeInterval = 15 * 60
        /// Max silence for an unconfirmed-connection waiting session before
        /// live status expires to `.unknown` so alerts never stick permanently.
        var waitingStaleTimeout: TimeInterval = 30 * 60
        /// Maximum deduplication fingerprints retained per session.
        var maxDedupeEntries: Int = 512
        /// Maximum out-of-order resolution tombstones retained per session.
        var maxTombstonesPerSession: Int = 128

        static let `default` = Policy()
    }

    enum IngestOutcome: Equatable {
        case applied
        case duplicateIgnored
        case endedSessionIgnored
        case staleOutOfOrderIgnored
        case unsupportedWaitIgnored
        case adapterDisabledIgnored
    }

    private struct TrackedSession {
        var snapshot: AgentSessionSnapshot
        /// Open interval currently accruing (working or waiting), if any.
        var openInterval: OpenInterval?
        /// Last monotonic event timestamp applied to this session.
        var lastEventTimestamp: Date
        /// Pending waits indexed by requestID.
        var pendingByID: [String: PendingAgentWait]
        /// Request IDs already resolved (prevents late/reordered waitOpened from sticking).
        var resolvedTombstones: [String: Date]
        /// Tool calls that began and have not been seen to finish. Kept across
        /// a silence, so the finish can prove the work never stopped.
        var openSteps = 0
        /// Peer-proven host observed across the live session (conflicted if two
        /// distinct proven hosts claim the same live session).
        var sessionHost: AgentHostBinding? = nil
        /// Host bound to the currently open wait; a later connection with a
        /// different proven host marks this `.conflicted` so no app button shows.
        var waitHost: AgentHostBinding? = nil
    }

    private struct OpenInterval {
        var kind: AgentActivityIntervalKind
        var start: Date
    }

    private let now: () -> Date
    var policy: Policy
    /// Optional opt-in filter: when non-nil, only events whose `effectiveAdapterID`
    /// is in this set are ingested. Nil accepts all adapters (useful for Core tests).
    var enabledAdapterIDs: Set<String>?
    /// Optional sink notified whenever a closed interval is finalized.
    var onIntervalRecorded: ((AgentActivityInterval) -> Void)?

    private var sessions: [AgentSessionKey: TrackedSession] = [:]
    private var recordedIntervals: [AgentActivityInterval] = []
    private var seenFingerprints: Set<String> = []
    private var fingerprintOrder: [String] = []
    private var lastWallClock: Date?
    /// Monotonic lower bound set by `clearRecordedIntervals(at:)`. No interval
    /// or waiting start may accrue or be emitted before this timestamp.
    private(set) var historyClearedAt: Date?

    private static let defaultUnkeyedWaitID = "__default__"

    init(now: @escaping () -> Date = Date.init,
         policy: Policy = .default,
         enabledAdapterIDs: Set<String>? = nil) {
        self.now = now
        self.policy = policy
        self.enabledAdapterIDs = enabledAdapterIDs
        self.lastWallClock = now()
    }

    // MARK: - Queries

    var allSessions: [AgentSessionSnapshot] {
        sessions.values.map(\.snapshot).sorted { $0.lastEventAt > $1.lastEventAt }
    }

    func session(for key: AgentSessionKey) -> AgentSessionSnapshot? {
        sessions[key]?.snapshot
    }

    /// Closed intervals recorded so far.
    var closedIntervals: [AgentActivityInterval] { recordedIntervals }

    /// Closed intervals plus live in-flight working/waiting intervals evaluated at `moment`.
    /// Note: live in-flight intervals are projected at `moment` without mutating state.
    func intervals(at moment: Date? = nil) -> [AgentActivityInterval] {
        let at = moment ?? now()
        var all = recordedIntervals
        for tracked in sessions.values {
            guard let open = tracked.openInterval else { continue }
            let start = clampedToClearFloor(open.start)
            guard at > start else { continue }
            all.append(AgentActivityInterval(
                sessionKey: tracked.snapshot.key,
                providerDisplayName: tracked.snapshot.providerDisplayName,
                adapterID: tracked.snapshot.adapterID,
                kind: open.kind,
                certainty: .confirmed,
                start: start,
                end: at,
                workspace: tracked.snapshot.workspace))
        }
        return all
    }

    /// Waiting sessions ordered oldest-wait-first for Daybook's "Needs your attention" surface.
    var attentionItems: [AgentAttentionItem] {
        sessions.values.compactMap { tracked -> AgentAttentionItem? in
            guard case .waiting(let since, let pending) = tracked.snapshot.state,
                  let oldest = pending.min(by: { $0.openedAt < $1.openedAt }) else { return nil }
            let clampedSince = clampedToClearFloor(since)
            let clampedOldest = clampedToClearFloor(oldest.openedAt)
            return AgentAttentionItem(
                id: tracked.snapshot.id,
                sessionKey: tracked.snapshot.key,
                adapterID: tracked.snapshot.adapterID,
                providerDisplayName: tracked.snapshot.providerDisplayName,
                mode: tracked.snapshot.key.mode,
                workspaceName: tracked.snapshot.workspace?.displayName,
                workspacePath: tracked.snapshot.workspace?.path,
                primaryWaitKind: oldest.kind,
                pendingCount: pending.count,
                waitingSince: min(clampedSince, clampedOldest),
                sessionLink: tracked.snapshot.sessionLink,
                host: tracked.waitHost?.provenHost)
        }
        .sorted { lhs, rhs in
            if lhs.waitingSince != rhs.waitingSince { return lhs.waitingSince < rhs.waitingSince }
            return lhs.id < rhs.id
        }
    }

    /// Working sessions ordered newest-first.
    var workingItems: [AgentWorkingItem] {
        sessions.values.compactMap { tracked -> AgentWorkingItem? in
            guard case .working(let since) = tracked.snapshot.state else { return nil }
            return AgentWorkingItem(
                id: tracked.snapshot.id,
                sessionKey: tracked.snapshot.key,
                adapterID: tracked.snapshot.adapterID,
                providerDisplayName: tracked.snapshot.providerDisplayName,
                mode: tracked.snapshot.key.mode,
                workspaceName: tracked.snapshot.workspace?.displayName,
                workingSince: clampedToClearFloor(since),
                sessionLink: tracked.snapshot.sessionLink)
        }
        .sorted { lhs, rhs in
            if lhs.workingSince != rhs.workingSince { return lhs.workingSince > rhs.workingSince }
            return lhs.id < rhs.id
        }
    }

    /// Most recent event received from a session that is still working.
    var latestWorkingObservation: Date? { latestWorkingSession?.lastObservedAt }

    /// The session still working whose event arrived last.
    var latestWorkingSession: AgentSessionSnapshot? {
        workingSessions.max { $0.lastObservedAt < $1.lastObservedAt }
    }

    /// Every session still working, in no order.
    var workingSessions: [AgentSessionSnapshot] {
        sessions.values.map(\.snapshot).filter { $0.state.isWorking }
    }

    /// Last event timestamp observed for a given adapter ID (for Settings status).
    func lastEventDate(forAdapterID adapterID: String) -> Date? {
        sessions.values
            .filter { $0.snapshot.adapterID == adapterID }
            .map(\.snapshot.lastObservedAt)
            .max()
    }

    func activeSessionCount(forAdapterID adapterID: String) -> Int {
        sessions.values.filter {
            $0.snapshot.adapterID == adapterID && ($0.snapshot.state.isWorking || $0.snapshot.state.isWaiting)
        }.count
    }

    func waitingSessionCount(forAdapterID adapterID: String) -> Int {
        sessions.values.filter {
            $0.snapshot.adapterID == adapterID && $0.snapshot.state.isWaiting
        }.count
    }

    // MARK: - Ingestion

    @discardableResult
    func ingest(_ event: AgentActivityEvent) -> IngestOutcome {
        let adapterID = event.effectiveAdapterID
        if let enabled = enabledAdapterIDs, !enabled.contains(adapterID) {
            return .adapterDisabledIgnored
        }

        let key = event.sessionKey
        if let existing = sessions[key], existing.snapshot.adapterID != adapterID {
            return .adapterDisabledIgnored
        }

        let fp = event.deduplicationFingerprint
        if seenFingerprints.contains(fp) {
            return .duplicateIgnored
        }
        rememberFingerprint(fp)

        let observedNow = now()
        lastWallClock = observedNow
        let isCustomAdapter = AgentAdapterRegistry.isCustomAdapterID(adapterID)
        let authoritativeCaps = AgentAdapterRegistry.authoritativeCapabilities(
            forAdapterID: adapterID,
            mode: event.mode)

        if var existing = sessions[key] {
            // Late events never resurrect an ended session. Only a session start
            // newer than its end reopens it: the person resumed it.
            if case .ended(let endedAt, _) = existing.snapshot.state {
                guard event.eventType == .sessionStarted, event.timestamp > endedAt else {
                    return .endedSessionIgnored
                }
                existing.snapshot.state = .idle(since: event.timestamp)
                existing.sessionHost = nil
                existing.waitHost = nil
                existing.snapshot.host = nil
            }

            // Update non-sensitive metadata when reliably provided.
            if let ws = event.workspace { existing.snapshot.workspace = ws }
            if isCustomAdapter {
                if let link = event.sessionLink { existing.snapshot.sessionLink = link }
            } else {
                existing.snapshot.sessionLink = nil
            }
            if let authoritativeCaps {
                existing.snapshot.capabilities = authoritativeCaps
            } else if let cap = event.capabilities {
                existing.snapshot.capabilities = AgentCapabilities(
                    provenWaitKinds: existing.snapshot.capabilities.provenWaitKinds.union(cap.provenWaitKinds),
                    supportsParallelRequests: existing.snapshot.capabilities.supportsParallelRequests || cap.supportsParallelRequests)
            }
            if let name = event.providerDisplayName, !name.isEmpty {
                existing.snapshot.providerDisplayName = name
            }
            recordIncomingHost(event.host, eventType: event.eventType, on: &existing)
            existing.snapshot.lastObservedAt = observedNow

            let outcome = apply(event, to: &existing)
            sessions[key] = existing
            return outcome
        }

        // First event seen for this session.
        let capabilities = authoritativeCaps ?? (event.capabilities ?? .lifecycleOnly)
        if event.eventType == .waitOpened {
            guard let kind = event.waitKind, capabilities.provenWaitKinds.contains(kind) else {
                return .unsupportedWaitIgnored
            }
        }

        let initialSessionHost: AgentHostBinding? = event.host.map { .proven($0) }
        var created = TrackedSession(
            snapshot: AgentSessionSnapshot(
                key: key,
                adapterID: adapterID,
                providerDisplayName: event.effectiveProviderName,
                state: .idle(since: event.timestamp),
                workspace: event.workspace,
                sessionLink: isCustomAdapter ? event.sessionLink : nil,
                capabilities: capabilities,
                lastEventAt: event.timestamp,
                lastObservedAt: observedNow,
                host: event.host),
            openInterval: nil,
            lastEventTimestamp: event.timestamp,
            pendingByID: [:],
            resolvedTombstones: [:],
            sessionHost: initialSessionHost,
            waitHost: nil)

        let outcome = apply(event, to: &created)
        sessions[key] = created
        return outcome
    }

    // MARK: - Staleness, Disconnect, Restart & Clock Changes

    /// Expires stale working/waiting sessions whose source stopped reporting.
    /// Live status moves to `.unknown` (never `.resolved`), and open intervals
    /// close at `lastEventAt` with `.uncertainEnded` certainty so Daybook never
    /// invents an exact wait duration.
    @discardableResult
    func expireStale(at moment: Date? = nil) -> Int {
        let current = moment ?? now()
        if let prev = lastWallClock, current.timeIntervalSince(prev) < -60 {
            handleClockDiscontinuity(to: current)
            return 0
        }
        lastWallClock = current

        var expired = 0
        for key in Array(sessions.keys) {
            guard var tracked = sessions[key] else { continue }
            let elapsedSinceEvent = current.timeIntervalSince(tracked.snapshot.lastObservedAt)
            switch tracked.snapshot.state {
            case .working:
                if elapsedSinceEvent >= policy.workingStaleTimeout {
                    markUnknown(&tracked, at: tracked.snapshot.lastEventAt, reason: .staleTimeout)
                    sessions[key] = tracked
                    expired += 1
                }
            case .waiting:
                if elapsedSinceEvent >= policy.waitingStaleTimeout {
                    markUnknown(&tracked, at: tracked.snapshot.lastEventAt, reason: .staleTimeout)
                    sessions[key] = tracked
                    expired += 1
                }
            case .idle, .ended, .unknown:
                break
            }
        }
        return expired
    }

    /// Marks all sessions belonging to a lost source instance as `.unknown`
    /// (not `.resolved`) with `.uncertainEnded` intervals.
    func handleSourceDisconnected(provider: String,
                                  mode: AgentMode? = nil,
                                  sourceInstance: String,
                                  adapterID: String? = nil,
                                  at moment: Date? = nil) {
        let at = moment ?? now()
        for key in Array(sessions.keys) {
            guard key.provider == provider,
                  key.sourceInstance == sourceInstance,
                  mode == nil || key.mode == mode,
                  var tracked = sessions[key],
                  !tracked.snapshot.state.isEnded else { continue }
            if let adapterID {
                guard tracked.snapshot.adapterID == adapterID else { continue }
            } else if AgentAdapterRegistry.isCustomAdapterID(tracked.snapshot.adapterID),
                      AgentAdapterRegistry.reservedBuiltInAdapterIDs.contains(provider) {
                continue
            }
            markUnknown(&tracked, at: max(tracked.snapshot.lastEventAt, at), reason: .sourceDisconnected)
            sessions[key] = tracked
        }
    }

    /// After system sleep/wake, active alerts cannot be assumed still live unless
    /// a trustworthy source re-emits them; expire open states to `.unknown`.
    func handleSleepWake(at moment: Date? = nil) {
        let at = moment ?? now()
        lastWallClock = at
        forgetOpenSteps()
        for key in Array(sessions.keys) {
            guard var tracked = sessions[key],
                  tracked.snapshot.state.isWorking || tracked.snapshot.state.isWaiting else { continue }
            markUnknown(&tracked, at: tracked.snapshot.lastEventAt, reason: .sleepWake)
            sessions[key] = tracked
        }
    }

    /// After Daybook restarts, previously persisted live sessions recover as
    /// `.unknown` rather than permanent alerts unless a live source re-asserts them.
    func restoreSnapshotsAfterRestart(_ saved: [AgentSessionSnapshot], at moment: Date? = nil) {
        let at = moment ?? now()
        lastWallClock = at
        for snap in saved {
            let canonicalKey = AgentSessionKey(
                adapterID: snap.adapterID,
                provider: snap.key.provider,
                mode: snap.key.mode,
                sourceInstance: snap.key.sourceInstance,
                sessionID: snap.key.sessionID)
            let sanitizedLink = AgentAdapterRegistry.isCustomAdapterID(snap.adapterID) ? snap.sessionLink : nil
            let resolvedCapabilities = AgentAdapterRegistry.authoritativeCapabilities(
                forAdapterID: snap.adapterID,
                mode: canonicalKey.mode) ?? snap.capabilities
            let restoredState: AgentSessionState
            if snap.state.isWorking || snap.state.isWaiting {
                restoredState = .unknown(since: snap.lastEventAt, reason: .appRestarted)
            } else {
                restoredState = snap.state
            }
            let normalized = AgentSessionSnapshot(
                key: canonicalKey,
                adapterID: snap.adapterID,
                providerDisplayName: snap.providerDisplayName,
                state: restoredState,
                workspace: snap.workspace,
                sessionLink: sanitizedLink,
                capabilities: resolvedCapabilities,
                lastEventAt: snap.lastEventAt,
                lastObservedAt: snap.lastObservedAt)
            sessions[canonicalKey] = TrackedSession(
                snapshot: normalized,
                openInterval: nil,
                lastEventTimestamp: normalized.lastEventAt,
                pendingByID: [:],
                resolvedTombstones: [:])
        }
    }

    /// Backwards wall-clock jump: clamp live open intervals safely and expire to
    /// `.unknown` so no negative or fabricated durations can be emitted.
    func handleClockDiscontinuity(to newNow: Date) {
        lastWallClock = newNow
        forgetOpenSteps()
        for key in Array(sessions.keys) {
            guard var tracked = sessions[key],
                  tracked.snapshot.state.isWorking || tracked.snapshot.state.isWaiting else { continue }
            markUnknown(&tracked, at: tracked.snapshot.lastEventAt, reason: .clockDiscontinuity)
            sessions[key] = tracked
        }
    }

    /// Removes all live state for a disabled adapter without altering historical
    /// human tracking.
    func clearLiveState(forAdapterID adapterID: String) {
        for key in Array(sessions.keys) {
            if sessions[key]?.snapshot.adapterID == adapterID {
                sessions.removeValue(forKey: key)
            }
        }
    }

    /// Clears recorded intervals (e.g. when user clears agent activity data)
    /// and re-anchors live open intervals and pending waits at `anchor` so
    /// pre-clear time is discarded immediately and cannot be resurrected when
    /// delayed events arrive or sessions later close.
    func clearRecordedIntervals(at moment: Date? = nil) {
        let anchor = moment ?? now()
        let floor = max(historyClearedAt ?? .distantPast, anchor)
        historyClearedAt = floor
        recordedIntervals.removeAll()
        for key in Array(sessions.keys) {
            guard var tracked = sessions[key] else { continue }
            var modified = false
            if var open = tracked.openInterval, open.start < floor {
                open.start = floor
                tracked.openInterval = open
                modified = true
            }
            if !tracked.pendingByID.isEmpty {
                var updatedPending: [String: PendingAgentWait] = [:]
                for (reqID, wait) in tracked.pendingByID {
                    if wait.openedAt < floor {
                        updatedPending[reqID] = PendingAgentWait(
                            requestID: wait.requestID,
                            kind: wait.kind,
                            openedAt: floor,
                            turnID: wait.turnID)
                        modified = true
                    } else {
                        updatedPending[reqID] = wait
                    }
                }
                tracked.pendingByID = updatedPending
            }
            switch tracked.snapshot.state {
            case .working(let since) where since < floor:
                tracked.snapshot.state = .working(since: floor)
                modified = true
            case .waiting(let since, let existingPending):
                let clampedPending = sortedPending(tracked.pendingByID)
                let clampedSince = max(since, floor)
                if clampedSince != since || clampedPending != existingPending {
                    tracked.snapshot.state = .waiting(since: clampedSince, pending: clampedPending)
                    modified = true
                }
            default:
                break
            }
            if modified {
                sessions[key] = tracked
            }
        }
    }

    /// Restores a previously persisted clear boundary monotonically so delayed
    /// pre-clear events arriving after a relaunch cannot resurrect cleared time.
    func restoreClearBoundary(_ date: Date?) {
        guard let date else { return }
        historyClearedAt = max(historyClearedAt ?? .distantPast, date)
    }

    /// Removes closed intervals that ended at or before `cutoff` from in-memory
    /// retention so long-running processes do not retain expired history.
    @discardableResult
    func pruneRecordedIntervals(olderThan cutoff: Date) -> Int {
        let before = recordedIntervals.count
        recordedIntervals.removeAll { $0.end <= cutoff }
        return before - recordedIntervals.count
    }

    /// Seeds previously persisted closed intervals on launch (from `AgentActivityArchive`).
    func loadRecordedIntervals(_ intervals: [AgentActivityInterval]) {
        recordedIntervals = intervals
    }

    // MARK: - State Transition Core

    private func apply(_ event: AgentActivityEvent, to tracked: inout TrackedSession) -> IngestOutcome {
        let ts = event.timestamp
        let isOutOfOrder = ts < tracked.lastEventTimestamp

        switch event.eventType {
        case .sessionStarted:
            if isOutOfOrder { return .staleOutOfOrderIgnored }
            tracked.lastEventTimestamp = ts
            tracked.snapshot.lastEventAt = ts
            if !tracked.snapshot.state.isWaiting && !tracked.snapshot.state.isWorking {
                tracked.snapshot.state = .idle(since: ts)
            }
            return .applied

        case .heartbeat:
            if ts >= tracked.snapshot.lastEventAt {
                tracked.snapshot.lastEventAt = ts
            }
            return .applied

        case .working:
            if isOutOfOrder { return .staleOutOfOrderIgnored }
            tracked.lastEventTimestamp = ts
            tracked.snapshot.lastEventAt = ts
            // The end of a tool call that outlasted the silence limit proves the
            // agent worked through the silence, so the work resumes from there.
            var workingStart = clampedToClearFloor(ts)
            if event.step == .finished, tracked.openSteps > 0,
               case .unknown(let since, .staleTimeout) = tracked.snapshot.state {
                workingStart = min(workingStart, clampedToClearFloor(since))
            }
            switch event.step {
            case .began: tracked.openSteps += 1
            case .finished: tracked.openSteps = max(0, tracked.openSteps - 1)
            case nil: tracked.openSteps = 0
            }

            // If a provider without correlated request IDs (only the synthetic default wait)
            // signals active tool execution/progress, that proves the unkeyed prompt closed.
            // Correlated parallel requests (explicit requestIDs) MUST stay open until explicitly resolved!
            if !tracked.pendingByID.isEmpty {
                if tracked.pendingByID.count == 1,
                   let only = tracked.pendingByID[Self.defaultUnkeyedWaitID],
                   !tracked.snapshot.capabilities.supportsParallelRequests {
                    tracked.pendingByID.removeValue(forKey: only.requestID)
                    tracked.waitHost = nil
                    closeOpenInterval(&tracked, at: ts, certainty: .confirmed)
                    openInterval(&tracked, kind: .working, at: workingStart)
                    tracked.snapshot.state = .working(since: workingStart)
                    return .applied
                }
                // Parallel correlated waits remain blocked until resolved by ID.
                return .applied
            }

            if case .working = tracked.snapshot.state {
                // Already working; keep original working start.
                return .applied
            }
            closeOpenInterval(&tracked, at: ts, certainty: .confirmed)
            openInterval(&tracked, kind: .working, at: workingStart)
            tracked.snapshot.state = .working(since: workingStart)
            return .applied

        case .waitOpened:
            guard let kind = event.waitKind,
                  tracked.snapshot.capabilities.provenWaitKinds.contains(kind) else {
                return .unsupportedWaitIgnored
            }
            let reqID = event.requestID ?? Self.defaultUnkeyedWaitID
            // Out-of-order protection: if a resolution for this exact requestID
            // already arrived, do not open a ghost wait.
            if let resolvedAt = tracked.resolvedTombstones[reqID], resolvedAt >= ts {
                return .staleOutOfOrderIgnored
            }
            // If this requestID is already pending, keep its original openedAt (idempotent).
            if tracked.pendingByID[reqID] != nil {
                return .duplicateIgnored
            }
            if ts >= tracked.lastEventTimestamp {
                tracked.lastEventTimestamp = ts
                tracked.snapshot.lastEventAt = ts
            }

            let wasWaiting = !tracked.pendingByID.isEmpty
            let clampedOpenedAt = clampedToClearFloor(ts)
            let pending = PendingAgentWait(
                requestID: reqID,
                kind: kind,
                openedAt: clampedOpenedAt,
                turnID: event.turnID)
            tracked.pendingByID[reqID] = pending

            if !wasWaiting {
                // Transition from working/idle/unknown into confirmed waiting:
                // bind the wait's host to the peer-proven host (or conflicted if hosts disagreed).
                bindWaitHost(incoming: event.host, on: &tracked)
                closeOpenInterval(&tracked, at: ts, certainty: .confirmed)
                openInterval(&tracked, kind: .waiting(kind), at: clampedOpenedAt)
            }
            let sorted = sortedPending(tracked.pendingByID)
            let waitStart = clampedToClearFloor(sorted.first?.openedAt ?? clampedOpenedAt)
            tracked.snapshot.state = .waiting(since: waitStart, pending: sorted)
            return .applied

        case .waitResolved:
            let reqID = event.requestID ?? Self.defaultUnkeyedWaitID
            rememberTombstone(reqID: reqID, at: ts, in: &tracked)

            let removed: PendingAgentWait?
            if let exact = tracked.pendingByID.removeValue(forKey: reqID) {
                removed = exact
            } else if event.requestID == nil, tracked.pendingByID.count == 1,
                      let onlyKey = tracked.pendingByID.keys.first,
                      !tracked.snapshot.capabilities.supportsParallelRequests {
                removed = tracked.pendingByID.removeValue(forKey: onlyKey)
            } else {
                removed = nil
            }

            guard let resolvedWait = removed else {
                // Resolution arrived before open (tombstoned above) or for an unknown ID.
                return isOutOfOrder ? .staleOutOfOrderIgnored : .applied
            }

            let effectiveEnd = max(resolvedWait.openedAt, clampedToClearFloor(ts))
            if ts >= tracked.lastEventTimestamp {
                tracked.lastEventTimestamp = ts
                tracked.snapshot.lastEventAt = ts
            }

            if tracked.pendingByID.isEmpty {
                tracked.waitHost = nil
                closeOpenInterval(&tracked, at: effectiveEnd, certainty: .confirmed)
                // After resolution: approved resumes working; rejected/cancelled/unknown
                // transitions to working or idle depending on next signal — we enter
                // `.working` only when approved, and `.idle` on explicit cancel/reject
                // until the agent emits its next working turn event.
                switch event.resolution ?? .unknown {
                case .approved, .superseded, .unknown:
                    openInterval(&tracked, kind: .working, at: effectiveEnd)
                    tracked.snapshot.state = .working(since: effectiveEnd)
                case .rejected, .cancelled:
                    tracked.snapshot.state = .idle(since: effectiveEnd)
                }
            } else {
                // Other pending requests are STILL blocked: session remains waiting!
                let remaining = sortedPending(tracked.pendingByID)
                let oldestStart = clampedToClearFloor(remaining.first?.openedAt ?? effectiveEnd)
                tracked.snapshot.state = .waiting(since: oldestStart, pending: remaining)
            }
            return .applied

        case .turnIdle:
            if isOutOfOrder { return .staleOutOfOrderIgnored }
            tracked.lastEventTimestamp = ts
            tracked.snapshot.lastEventAt = ts
            // Turn completion clears any remaining waits on that turn (e.g. when a user
            // denied/cancelled a prompt in a hook-only adapter that lacks an explicit
            // permission-denied closure hook and instead ends the turn via Stop/AfterAgent).
            if !tracked.pendingByID.isEmpty {
                for id in tracked.pendingByID.keys {
                    rememberTombstone(reqID: id, at: ts, in: &tracked)
                }
                tracked.pendingByID.removeAll()
            }
            closeOpenInterval(&tracked, at: ts, certainty: .confirmed)
            tracked.waitHost = nil
            tracked.openSteps = 0
            tracked.snapshot.state = .idle(since: ts)
            return .applied

        case .sessionEnded:
            let endAt = max(tracked.lastEventTimestamp, ts)
            tracked.lastEventTimestamp = endAt
            tracked.snapshot.lastEventAt = endAt
            let reason = event.endReason ?? .unknown
            let certainty: AgentIntervalCertainty = (reason == .abrupt) ? .uncertainEnded : .confirmed
            if !tracked.pendingByID.isEmpty {
                for id in tracked.pendingByID.keys {
                    rememberTombstone(reqID: id, at: endAt, in: &tracked)
                }
                tracked.pendingByID.removeAll()
            }
            closeOpenInterval(&tracked, at: endAt, certainty: certainty)
            tracked.waitHost = nil
            tracked.sessionHost = nil
            tracked.snapshot.host = nil
            tracked.openSteps = 0
            tracked.snapshot.state = .ended(at: endAt, reason: reason)
            return .applied

        case .sourceDisconnected:
            let at = max(tracked.lastEventTimestamp, ts)
            markUnknown(&tracked, at: at, reason: .sourceDisconnected)
            return .applied
        }
    }

    private func recordIncomingHost(_ incoming: AgentHostEvidence?,
                                    eventType: AgentEventType,
                                    on tracked: inout TrackedSession) {
        guard let incoming else { return }
        switch tracked.sessionHost {
        case nil:
            tracked.sessionHost = .proven(incoming)
            tracked.snapshot.host = incoming
        case .proven(let existing):
            if existing != incoming {
                tracked.sessionHost = .conflicted
                tracked.snapshot.host = nil
            }
        case .conflicted:
            tracked.snapshot.host = nil
        }

        // While a wait is open, a later connection claiming the same session with a
        // different proven host (or injecting one where the wait had none) conflicts
        // the open wait instead of silently replacing its host.
        if tracked.snapshot.state.isWaiting,
           eventType != .turnIdle,
           eventType != .sessionEnded,
           eventType != .sourceDisconnected {
            switch tracked.waitHost {
            case .proven(let bound) where bound == incoming:
                break
            case .proven, .conflicted, nil:
                tracked.waitHost = .conflicted
            }
        }
    }

    private func bindWaitHost(incoming: AgentHostEvidence?, on tracked: inout TrackedSession) {
        switch tracked.sessionHost {
        case .conflicted:
            tracked.waitHost = .conflicted
        case .proven(let prior):
            if let incoming, incoming != prior {
                tracked.sessionHost = .conflicted
                tracked.snapshot.host = nil
                tracked.waitHost = .conflicted
            } else {
                tracked.waitHost = .proven(prior)
            }
        case nil:
            if let incoming {
                tracked.sessionHost = .proven(incoming)
                tracked.snapshot.host = incoming
                tracked.waitHost = .proven(incoming)
            } else {
                tracked.waitHost = nil
            }
        }
    }

    private func markUnknown(_ tracked: inout TrackedSession, at moment: Date, reason: AgentUnknownReason) {
        let clamped = max(tracked.snapshot.lastEventAt, moment)
        // Only silence during work leaves a tool call that may still be running.
        if !(reason == .staleTimeout && tracked.snapshot.state.isWorking) { tracked.openSteps = 0 }
        tracked.pendingByID.removeAll()
        tracked.waitHost = nil
        tracked.sessionHost = nil
        tracked.snapshot.host = nil
        closeOpenInterval(&tracked, at: clamped, certainty: .uncertainEnded)
        tracked.snapshot.state = .unknown(since: clamped, reason: reason)
        tracked.snapshot.lastEventAt = clamped
    }

    /// A Mac that slept, or a clock that moved, says nothing about whether a
    /// tool call kept running.
    private func forgetOpenSteps() {
        for key in Array(sessions.keys) { sessions[key]?.openSteps = 0 }
    }

    private func clampedToClearFloor(_ date: Date) -> Date {
        if let clearedAt = historyClearedAt {
            return max(date, clearedAt)
        }
        return date
    }

    private func openInterval(_ tracked: inout TrackedSession, kind: AgentActivityIntervalKind, at start: Date) {
        let clampedStart = clampedToClearFloor(start)
        tracked.openInterval = OpenInterval(kind: kind, start: clampedStart)
    }

    private func closeOpenInterval(_ tracked: inout TrackedSession, at end: Date, certainty: AgentIntervalCertainty) {
        guard let open = tracked.openInterval else { return }
        tracked.openInterval = nil
        if let clearedAt = historyClearedAt, end <= clearedAt {
            return
        }
        let effectiveStart = clampedToClearFloor(open.start)
        guard end > effectiveStart else { return }
        let interval = AgentActivityInterval(
            sessionKey: tracked.snapshot.key,
            providerDisplayName: tracked.snapshot.providerDisplayName,
            adapterID: tracked.snapshot.adapterID,
            kind: open.kind,
            certainty: certainty,
            start: effectiveStart,
            end: end,
            workspace: tracked.snapshot.workspace)
        recordedIntervals.append(interval)
        onIntervalRecorded?(interval)
    }

    /// Records finished work seen outside a tracked session, held to the same
    /// clear boundary as every other interval.
    func record(_ interval: AgentActivityInterval) {
        var kept = interval
        kept.start = clampedToClearFloor(interval.start)
        guard kept.end > kept.start else { return }
        recordedIntervals.append(kept)
        onIntervalRecorded?(kept)
    }

    private func sortedPending(_ map: [String: PendingAgentWait]) -> [PendingAgentWait] {
        map.values.sorted { lhs, rhs in
            if lhs.openedAt != rhs.openedAt { return lhs.openedAt < rhs.openedAt }
            return lhs.requestID < rhs.requestID
        }
    }

    private func rememberFingerprint(_ fp: String) {
        seenFingerprints.insert(fp)
        fingerprintOrder.append(fp)
        let cap = max(64, policy.maxDedupeEntries * max(1, sessions.count + 1))
        if fingerprintOrder.count > cap {
            let dropCount = fingerprintOrder.count - cap
            for old in fingerprintOrder.prefix(dropCount) {
                seenFingerprints.remove(old)
            }
            fingerprintOrder.removeFirst(dropCount)
        }
    }

    private func rememberTombstone(reqID: String, at date: Date, in tracked: inout TrackedSession) {
        tracked.resolvedTombstones[reqID] = max(tracked.resolvedTombstones[reqID] ?? .distantPast, date)
        if tracked.resolvedTombstones.count > policy.maxTombstonesPerSession,
           let oldest = tracked.resolvedTombstones.min(by: { $0.value < $1.value })?.key {
            tracked.resolvedTombstones.removeValue(forKey: oldest)
        }
    }
}
