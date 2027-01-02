import Foundation

/// The state machine and all time arithmetic. Owns `CategoryManager` and
/// `PersistenceStore`. Never calls `Date()` directly — everything goes through
/// the injected `now` closure so the logic is testable headlessly (§7).
final class SessionEngine {

    // MARK: - Outputs

    /// Emitted exactly once per real transition (and on session identity changes
    /// such as reset/rename), never on no-ops.
    var onStateChanged: ((SessionState) -> Void)?
    /// Raised when an extended break needs a user decision (D10/D11).
    var onNeedsDecision: ((TimeInterval, String) -> Void)?
    /// Raised when an already-pending away question needs attention again —
    /// returning from a second extended absence.
    var onAwayQuestionNeedsAttention: (() -> Void)?
    /// The person is back from an absence that ended their session. The
    /// question about it is on its day; this puts it in front of them.
    var onClosedAbsenceEnded: ((AwayDecisionReceipt) -> Void)?
    /// "Is this app part of the running work?" — supplied by the store, which
    /// knows the thread's apps from the usage archive; the engine knows only
    /// the app in front. Consulted when the user comes back from an absence in
    /// a different app than they left in. Nil keeps the thread, which is what
    /// every caller without usage data should get.
    var threadContextMatcher: ((String?) -> Bool)?
    /// When the trip to another app under way at a moment began, once it is
    /// too long to belong to a session the app started. Supplied by whoever
    /// runs the detector, whose rule it is; nil counts everything.
    var tripUnderWay: ((Date) -> Date?)?

    // MARK: - Collaborators

    let store: PersistenceStore
    let categories: CategoryManager
    let archive: SessionArchive

    // MARK: - State

    var state: SessionState = .idle {
        didSet {
            if state != .paused(reason: .manual) { automaticPauseDeadline = nil }
        }
    }
    var sessionStartDate: Date
    var totalPausedDuration: TimeInterval = 0
    var pausedSpans: [DateInterval] = []
    /// The Agent lane so far (`SessionEngine+AgentLane`). Nil for a session
    /// restored from before the lane existed.
    var agentSpans: [AgentSpan]? = [] {
        // A fresh or restored lane starts with no hand-off of its own.
        didSet { if agentSpans?.isEmpty ?? true { handOffSince = nil; handOffClosedAt = nil; handOffScreenLocked = false } }
    }
    /// Where the last hand-off closed. An idle pause is never back-dated across
    /// it: that would take the declared Agent time out with the pause.
    var handOffClosedAt: Date?
    /// When the person handed the session to their agent (Labs); nil when
    /// they have not. Only `SessionEngine+HandOff` sets it.
    var handOffSince: Date?
    /// The surviving hand-off is currently behind a screen lock. Lock-screen
    /// input is not a return; a relaunch never carries this on.
    var handOffScreenLocked = false
    /// HID samples immediately after unlock may still describe input on the lock screen.
    var handOffUnlockedAt: Date?
    /// When the person was last seen working directly in each agent's own app, so an
    /// `alongside` span for an agent never stretches across time spent in its app.
    var agentAppsSeenAt: [String: Date] = [:]
    /// Earliest instant an idle pause or long-away cut may back-date to without
    /// erasing banked pauses or declared hand-off work.
    var pauseFloor: Date {
        max(sessionStartDate,
            pausedSpans.map(\.end).max() ?? sessionStartDate,
            handOffClosedAt ?? sessionStartDate,
            agentSpans?.filter(\.isDeclared).map(\.end).max() ?? sessionStartDate)
    }
    var currentAppName: String = "—"
    var currentAppBundleID: String?

    var pauseStartDate: Date?
    var automaticPauseDeadline: Date?
    /// A user can pause a session the app started. Its origin alone never
    /// authorises the detector to resume it or end it.
    var automaticPause: AutomaticPause? {
        guard state == .paused(reason: .manual), activeIsAuto, activeProvenance.origin != .rule,
              let cutoff = pauseStartDate, let deadline = automaticPauseDeadline else { return nil }
        return AutomaticPause(cutoff: cutoff, deadline: deadline)
    }
    /// The timed break the person started and has not ended, whether it
    /// paused a session (`.paused(.onBreak)`) or began with none running
    /// (`.idle`). Only `SessionEngine+Break` sets it.
    var activeBreak: ActiveBreak?
    /// Identity of an `activeBreak` restored while `archive.isHistoryIncomplete`,
    /// so automatic cap-expiry and input-driven completion wait until history
    /// is whole or the person explicitly acts on the break.
    var deferredRestoredBreakID: UUID?
    /// True while the current `activeBreak` was restored under an incomplete
    /// archive history (`archive.isHistoryIncomplete`).
    var isActiveBreakProtectedByIncompleteHistory: Bool {
        guard let id = activeBreak?.id, let deferredID = deferredRestoredBreakID else { return false }
        return id == deferredID && archive.isHistoryIncomplete
    }
    /// The break that ended last, from this launch. Set wherever a break ends,
    /// so the store can tell each end from the others by its id.
    var lastEndedBreak: EndedBreak?
    var awayInterval: (start: Date, trigger: AwayTrigger)?
    /// Absence that ended while the away card was up. D10 records but never
    /// resolves an away interval during a decision, and `apply` used to drop it
    /// — so a second lock while the card sat unanswered dissolved into the
    /// successor session as work. Banked here and handed to whichever session
    /// survives the decision (with exact spans preserved in `shadowAwaySpans`).
    var shadowAway: TimeInterval = 0
    var shadowAwaySpans: [DateInterval] = []
    /// Read-only helper for beat recording: true while a waiting question's
    /// clock is stopped, by a second absence or by a break app in front.
    var isAwaitingUnattended: Bool {
        if case .awaitingUserDecision = state { return awayInterval != nil || pauseStartDate != nil }
        return false
    }
    var pendingDwell: DispatchWorkItem?
    /// When the extended-break alert was raised. Time spent deciding is never work.
    var decisionStartDate: Date?
    /// The app in front when the pending absence was noticed — before the user
    /// did anything on return. Same app on return, or one of the work's apps,
    /// means the same piece of work; a different one means new work, and the
    /// old thread is kept for Continue rather than stretched over it.
    var departureApp: String?
    /// A name for the break about to be recorded — "Dinner" — given with the
    /// answer. Consumed by the next `.tookBreak` and cleared with every
    /// decision, so a label never outlives the question it answered.
    var pendingAwayLabel: String?
    /// The meeting the absence about to be answered was. Consumed the same way,
    /// by `.continueSession`.
    var pendingAwayMeeting: AwayMeeting?
    var awayDecisions: [AwayDecisionReceipt] = []
    /// Compatibility selection; changing selection never discards older rows.
    var lastAwayDecision: AwayDecisionReceipt? {
        get { awayDecisions.last }
        set {
            guard var receipt = newValue else { return }
            receipt.sequence = correctionGeneration + 1
            awayDecisions.removeAll { $0.id == receipt.id || ($0.range == receipt.range
                && $0.threadID == receipt.threadID && $0.sessionStart == receipt.sessionStart) }
            awayDecisions.append(receipt)
        }
    }
    /// The newest still-resolved away decision (by sequence), unaffected by
    /// unresolved receipts appended when an earlier answer is undone.
    var lastResolvedAwayDecision: AwayDecisionReceipt? {
        awayDecisions.filter(\.isResolved).max { ($0.sequence ?? 0) < ($1.sequence ?? 0) }
    }
    let decisionHistory: DecisionHistory
    /// When erasing removed sessions was last refused (`SessionEngine+Erase`).
    var lastEraseFailure: Date?
    var correctionGeneration = 0
    var liveCorrectionGeneration = 0
    var transitionRevision: UInt64 = 0
    var lastLongAwayTransition: LongAwayTransitionResult?
    /// The absence that ended the last session, while it goes on.
    var closedAbsence: ClosedAbsence?
    /// The same while the archive refuses to save that session's end.
    var refusedAbsence: ClosedAbsence?
    var decisionHistoryRevision: Int { correctionGeneration }
    var fieldCorrections: [SessionStoreCorrectionState] {
        if decisionHistory.pendingAfterIsCommitted(in: archive), let pending = decisionHistory.document.pending {
            return pending.fieldsAfter
        }
        return decisionHistory.document.fields
    }
    var retainedCorrectionRecordIDs: Set<UUID> {
        var ids = Set(awayDecisions.flatMap { receipt in
            [receipt.insertedRecord?.id, receipt.expectedCreditRecord?.id, receipt.legacyOriginalRecord?.id].compactMap { $0 }
        })
        for field in fieldCorrections { ids.formUnion(field.archiveRecordIDs) }
        if let pending = decisionHistory.document.pending {
            let pendingIDs = Set((pending.removed + pending.added).map(\.id))
            ids.formUnion(decisionHistory.pendingAfterIsCommitted(in: archive)
                ? pendingIDs.subtracting(pending.retiredRecordIDs ?? []) : pendingIDs)
        }
        return ids
    }
    func awayDecision(id: UUID) -> AwayDecisionReceipt? { awayDecisions.first { $0.id == id } }
    var awayDecisionError: String?
    var pendingDecisionID: UUID?
    var workBeforePendingAway: TimeInterval?
    /// When the user actually came back from the pending absence — what the
    /// card's range ends at. Usually the same instant as `decisionStartDate`,
    /// but a restore re-stamps that one to keep the arithmetic honest, and the
    /// absence did not move just because the app relaunched.
    var awayReturnedAt: Date?
    /// "Away" and "Watching" rests the archive refused, each with the id it
    /// will be saved under. Retried whenever a stretch is archived or another
    /// rest is saved, and kept in the live snapshot, so a refused write delays
    /// a rest instead of losing it.
    var pendingRests: [SessionRecord] = []

    let now: () -> Date
    let ownBundleID: String?
    /// Checks can capture the same cancellable item the main queue would run.
    let schedulesDwell: ((TimeInterval, DispatchWorkItem) -> Void)?

    /// The intent typed for the running session. May be empty — an empty intent
    /// never blocks a start.
    var sessionName: String {
        get { store.sessionName }
        set {
            store.sessionName = newValue
            persist()
            onStateChanged?(state)
        }
    }

    /// What kind of work the running session is.
    var activeWorkType: WorkType = .deepWork
    /// Frontmost bundle id captured when the session started, informational only.
    /// Nil while "Record app use" is off: a session then saves no app.
    var activeDetectedApp: String?
    /// The app in front, as far as a session may save it.
    var recordableApp: String? { store.isUsageTrackingEnabled ? currentAppBundleID : nil }

    /// "Record app use" was turned off: the running session drops the apps it
    /// had noted, so neither its record nor the saved state names one.
    func forgetApps() {
        activeDetectedApp = nil
        departureApp = nil
        agentAppsSeenAt = [:]
        agentSpans = agentSpans?.map { span in
            var span = span
            span.app = nil
            return span
        }
        persist()
    }
    /// The thread the running session belongs to. A fresh session gets a fresh
    /// thread; continuing adopts an existing one.
    var activeThreadID = UUID()
    /// The identity under which this exact stretch will be archived.
    var activeRecordID = UUID()
    /// Whether the running session was started by the detector rather than the
    /// user. Only the app's own guesses may be undone automatically.
    var activeIsAuto = false
    var activeAutomaticAction: ActivityAutomaticAction?
    /// How the running stretch began and who chose its category and name;
    /// stamped onto every record the stretch writes.
    var activeProvenance = SessionProvenance.manual

    var breakThreshold: TimeInterval {
        get { store.breakThreshold }
        set {
            store.breakThreshold = newValue
            persist()
            onStateChanged?(state)
        }
    }

    init(store: PersistenceStore = PersistenceStore(),
         archive: SessionArchive? = nil,
         ownBundleID: String? = Bundle.main.bundleIdentifier,
         schedulesDwell: Bool = true,
         enqueueDwell: @escaping (TimeInterval, DispatchWorkItem) -> Void = { delay, item in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
         },
         correctionWriteOverride: (() -> String?)? = nil,
         now: @escaping () -> Date = Date.init) {
        self.store = store
        self.archive = archive ?? SessionArchive(now: now)
        self.decisionHistory = DecisionHistory(directory: self.archive.dataDirectoryURL,
                                              writeOverride: correctionWriteOverride, now: now())
        self.categories = CategoryManager(store: store)
        self.ownBundleID = ownBundleID
        self.schedulesDwell = schedulesDwell ? enqueueDwell : nil
        self.now = now
        self.sessionStartDate = now()
        self.archive.capacityRetirementHandler = { [weak self] record in
            guard let self else { return "Corrections can't be saved right now. No history was changed. Reopen Daybook and try again." }
            let before = self.snapshot()
            // Away and Watching also append here. Only correction metadata
            // changes; this handler must not end or replay the current stretch.
            return self.commitCorrection(before: before, adding: [record], allowsEviction: true, operation: .metadataOnly)
                ? nil : self.awayDecisionError
        }
    }

    deinit {
        pendingDwell?.cancel()
    }

    /// Starts one rule-owned thread from exact foreground evidence. A quiet
    /// choice may be answered after Daybook itself came forward; that
    /// control interval is represented as excluded pause time rather than
    /// silently credited.
    /// True while the running automatic session is a continuation of an
    /// earlier automatic stretch of the same rule, rather than a new thread.
    /// Transient: the notice that announces the session reads it, nothing
    /// persists it.
    var activeThreadWasContinued = false
}
