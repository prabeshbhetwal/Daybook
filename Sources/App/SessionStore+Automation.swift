import SwiftUI
import AppKit
import Combine

extension SessionStore {
    /// Explain current settings only. An earlier stretch may have been
    /// recorded under a different configuration.
    func ruleCoverageNotice(for day: StoryDayProjection) -> String? {
        let prefs = engine.store
        guard day.isCurrentDay, prefs.activityRuleAutomationEnabled else { return nil }
        let spans = day.chronology.compactMap { item -> DateInterval? in
            guard case .moment(.appUse(let span, _)) = item else { return nil }
            return span
        }
        guard !spans.isEmpty else { return nil }
        let rules = prefs.activityRules
        let startable = Set(WorkType.startable)
        let overrides = prefs.purposeOverrides
        let wait = prefs.autoStartDwell
        for app in appRanks(within: spans) where app.total >= wait {
            guard PurposeMap.shownPurpose(for: app.bundleID, overrides: overrides).isFocused,
                  let id = ActivityRule.normalisedBundleID(app.bundleID) else { continue }
            let matches = rules.filter { $0.bundleIDs.contains(id) }
            guard !matches.contains(where: { $0.canStart(in: startable) }) else { continue }
            let reason: String
            if matches.contains(where: { $0.isEnabled && !startable.contains($0.workType) }) {
                reason = "Its rule uses a category that’s no longer available."
            } else if matches.contains(where: { $0.isEnabled }) {
                reason = "Its rule needs editing before it can start a session."
            } else if !matches.isEmpty {
                reason = "Its rules are disabled."
            } else if !prefs.guessUnassignedApps {
                reason = "Only apps in rules can start sessions, and this app has no rule."
            } else { continue }
            let base = "\(app.appName) has \(DurationText.precise(app.total)) outside sessions today. \(reason)"
            return isAfterFinishLine ? base : "\(base) Open a stretch below to log it."
        }
        return nil
    }

    /// True while the running session was started by the detector rather than
    /// by hand — the popover labels it, and only these may be undone.
    var isAutoSession: Bool { state != .idle && engine.activeIsAuto }

    var activityOwnership: ActivityOwnership {
        guard engine.state != .idle else { return .none }
        if engine.activeIsAuto,
           let automaticActivityRecord,
           automaticActivityRecord.resultingRecordID == engine.activeRecordID {
            return .automatic(ruleID: automaticActivityRecord.action.ruleID,
                              recordID: engine.activeRecordID)
        }
        return .manual(activityName: engine.sessionName, workType: engine.activeWorkType)
    }

    var hasPendingManualActivityState: Bool {
        hasUnresolvedAwayDecision || engine.state.isPaused
    }

    func presentActivityChoice(_ choice: ActivityQuietChoice?) {
        pendingActivityChoice = choice
    }

    func dismissPendingActivityChoice() {
        pendingActivityChoice = nil
    }

    func dismissActivityAutomationError() {
        activityAutomationError = nil
    }

    func chooseActivity(ruleID: UUID) { onActivityChoiceSelected?(ruleID) }

    @discardableResult
    func applyAutomaticActivity(_ action: ActivityAutomaticAction) -> AutomaticActivityRecord? {
        guard !automationWaits,
              engine.store.automationMode == .activityRules,
              engine.store.activityRuleVersion == action.ruleVersion,
              engine.store.automaticStartsHeldSince == nil,
              WorkType.startable.contains(action.workType),
              engine.store.activityRules.contains(where: {
                $0.id == action.ruleID && $0.isEnabled && $0.name == action.ruleName
                    && $0.workType == action.workType
              }) else {
            if pendingActivityChoice != nil { pendingActivityChoice = nil }
            return nil
        }

        let applied: Bool
        if let expected = action.expectedRecordID {
            applied = engine.switchAutomatically(action: action, expectedRecordID: expected)
        } else {
            applied = engine.startAutomatically(action: action)
        }
        guard applied else {
            activityAutomationError = engine.awayDecisionError
                ?? "The automatic activity could not be saved. Current work was kept. Try again."
            if pendingActivityChoice != nil { pendingActivityChoice = nil }
            refresh()
            return nil
        }
        let record = AutomaticActivityRecord(action: action,
                                             resultingRecordID: engine.activeRecordID)
        automaticActivityRecord = record
        activityAutomationError = engine.awayDecisionError
        pendingActivityChoice = nil
        refresh()
        return record
    }

    @discardableResult
    func undoAutomaticActivity(expectedRecordID: UUID) -> Bool {
        guard let record = automaticActivityRecord,
              record.acceptsUndo(for: expectedRecordID),
              engine.activeRecordID == expectedRecordID,
              engine.activeIsAuto, !hasUnresolvedAwayDecision else { return false }
        // A break the session is paused for is recorded by the discard, which
        // leaves the invented stretch out of history.
        guard engine.discard() else {
            activityAutomationError = engine.awayDecisionError
                ?? "The automatic activity could not be undone. Current work was kept. Try again."
            refresh()
            return false
        }
        holdAutomaticStarts()
        automaticActivityRecord = nil
        activityAutomationError = nil
        refresh()
        return true
    }

    /// The authoritative action boundary for every ordinary session mutation.
    /// Views hide controls while an Away question is pending, but global
    /// shortcuts and future non-visual callers must be rejected here as well.
    /// Read the engine first because its callback publishes `state` on an async
    /// main-queue hop; `pendingAway` additionally covers the side-effect-free
    /// preview route used by the visual harness.
    var hasUnresolvedAwayDecision: Bool {
        if case .awaitingUserDecision = engine.state { return true }
        return pendingAway != nil
    }

    /// Whether the detector and the activity rules may start or switch
    /// anything: not while an away question waits for the person, and not
    /// while they are on a break. `hasUnresolvedAwayDecision` stays what it
    /// was, because the manual actions and the surfaces read it too.
    var automationWaits: Bool { hasUnresolvedAwayDecision || isOnBreak }

    // MARK: - After Stop and Undo

    /// Stop and Undo are both a no to focus right now. What justified the
    /// session is still in front of the person a second later, so without
    /// this the app would start another one straight away.
    func holdAutomaticStarts() { engine.store.automaticStartsHeldSince = now() }

    /// Whether that hold still stands. It ends for good the first time the
    /// person is found to have moved on.
    func automaticStartsHeld(at moment: Date, usage: AppUsageSnapshot) -> Bool {
        guard let since = engine.store.automaticStartsHeldSince else { return false }
        guard since <= moment else {
            // The clock was moved back: hold from now, not from the future.
            engine.store.automaticStartsHeldSince = moment
            return true
        }
        guard AutomaticStartHold.isOver(since: since, at: moment, usage: usage.sessions,
                                        endOrdered: usage.isEndOrdered, isWork: canStartSessions()) else { return true }
        engine.store.automaticStartsHeldSince = nil
        return false
    }

    /// Whether an app could start a session, by guess or by rule.
    private func canStartSessions() -> (String) -> Bool {
        let overrides = engine.store.purposeOverrides
        let inRules = engine.store.activityRuleAutomationEnabled
            ? Set(engine.store.activityRules.filter(\.isEnabled).flatMap(\.bundleIDs)) : []
        return { app in
            PurposeMap.purpose(for: app, activity: .active, overrides: overrides).isFocused
                || ActivityRule.normalisedBundleID(app).map(inRules.contains) == true
        }
    }

    /// A work app left in front is not time away from it, whether or not
    /// anyone types: recorded app use ends at the last input, so by that alone
    /// ten minutes of reading passed for ten minutes elsewhere. While the
    /// screen is in use the hold counts from the last moment one was in front.
    func keepHoldForWorkAppInFront() {
        guard engine.store.automaticStartsHeldSince != nil,
              !screenLocked, readDisplayAwake(), !presenceGate.isAwaitingConfirmation,
              !isOnBreak, !isAway, engine.state != .paused(reason: .idle),
              let app = engine.currentAppBundleID, canStartSessions()(app),
              let usage = effectiveUsageSnapshot else { return }
        let moment = now()
        // Asked first: whoever is only now back at that app has been away.
        guard automaticStartsHeld(at: moment, usage: usage) else { return }
        engine.store.automaticStartsHeldSince = moment
    }

    /// Where the records that began before `moment` end: evidence before it
    /// already belongs to a session or a break.
    func recordedUntil(_ moment: Date) -> Date? {
        engine.archive.records.lazy.filter { $0.start < moment }.map(\.end).max()
    }

    /// A pending guess can only fill an empty interval. Check at the point of
    /// application in case work was started or logged during the wait.
    func canApplyGuess(from start: Date) -> Bool {
        let moment = now()
        return engine.state == .idle && start <= moment
            && !engine.archive.records.contains { $0.end > start && $0.start < moment }
    }

    /// Starts a session on the detector's behalf, backdated to when the
    /// qualifying stretch actually began. False when nothing started: a
    /// break or the away question waits, or the save was refused.
    @discardableResult
    func startAutomatically(workType: WorkType, name: String, backdatedTo: Date,
                            because: String) -> Bool {
        guard !automationWaits, engine.store.automaticStartsHeldSince == nil else { return false }
        // The detector's name is the app's, unless it had none to give.
        guard replaceSession(workType: workType, intent: name, isAuto: true,
                             nameByApp: !name.isEmpty) else { return false }
        engine.backdate(to: backdatedTo)
        refresh()
        return true
    }

    /// Pauses the detector's session from when its work stopped, and says so:
    /// no card is shown, and VoiceOver would otherwise hear nothing.
    func pauseAutomatically(_ pause: AutomaticPause) {
        guard engine.state == .running else { return }
        engine.pauseAutomatically(pause)
        guard engine.automaticPause != nil else { return }
        onAnnounce?("Session paused. You left your work apps.")
    }

    /// Resumes a session the detector paused, from when work began again.
    func resumeAutomatically(from moment: Date? = nil) {
        guard engine.automaticPause != nil else { return }
        engine.resumeAutomatically(from: moment ?? now())
        if engine.state == .running { onAnnounce?("Session resumed.") }
    }

    /// A session a rule started belongs to that rule. With the rule deleted
    /// nothing would end it, so it ends when the rule goes. A disabled rule
    /// still exists, and leaves its session alone. Returns the name of the
    /// session it ended.
    func endSessionOfDeletedRule() -> String? {
        guard !automationWaits, engine.state != .idle, engine.activeIsAuto,
              engine.activeProvenance.origin == .rule, let rule = engine.activeProvenance.ruleID,
              !engine.store.activityRules.contains(where: { $0.id == rule }) else { return nil }
        let name = engine.sessionName
        return stopAutomatically(endingAt: engine.currentNonCountingStart ?? now(), announced: false) ? name : nil
    }

    /// Ends the detector's session where its work stopped. False when the
    /// record could not be saved: the session runs on and the error shows.
    /// The engine's own state change refreshes the surfaces. `announced`: no
    /// card says it, so the announcement does.
    @discardableResult
    func stopAutomatically(endingAt moment: Date, announced: Bool = true) -> Bool {
        let stopped = engine.stop(endingAt: moment)
        // As an ordinary Stop does: a save that worked clears an earlier
        // failure and its retry, so the notice does not outlive the problem.
        if let error = engine.awayDecisionError {
            publishCorrectionError(error)
        } else if stopped {
            publishCorrectionError(nil)
            correctionRetry = nil
        }
        if stopped, announced { onAnnounce?("Session ended.") }
        return stopped
    }

    @discardableResult
    func undoAutoSession(resumeTracking: Bool = false) -> Bool {
        guard isAutoSession, !hasUnresolvedAwayDecision else { return false }
        let origin = (engine.activeThreadID, engine.sessionStartDate)
        let discarded = engine.discard()
        if let error = engine.awayDecisionError {
            publishCorrectionError(error)
            correctionRetry = .discarding(threadID: origin.0, sessionStart: origin.1, resumeTracking: resumeTracking)
        } else {
            publishCorrectionError(nil)
            correctionRetry = nil
        }
        guard discarded else { refresh(); return false }
        holdAutomaticStarts()
        onAutoSessionUndone?()
        if resumeTracking { onAwayEnded?() }
        refresh()
        return true
    }

    /// Whether the automatic row's button keeps this session, renamed in
    /// place, rather than starting a new one: decided exactly as
    /// `applyAutomaticSessionCorrection` decides it. The label used to ask
    /// whether the typed name matched, so a new name read "Start new" over
    /// a button that only renamed.
    var automaticCorrectionAdopts: Bool {
        automaticCorrectionAdopts(intent: intent, workType: workType)
    }

    func automaticCorrectionAdopts(intent draftIntent: String, workType draftWorkType: WorkType) -> Bool {
        engine.wouldAdopt(workType: SessionNaming.resolve(name: draftIntent, workType: draftWorkType).workType)
    }

    /// False when nothing was saved. The Start field and its category are put
    /// back, so a refused name does not turn up there later.
    @discardableResult
    func applyAutomaticSessionCorrection(intent draftIntent: String, workType draftWorkType: WorkType) -> Bool {
        let before = (intent, workType)
        intent = draftIntent
        workType = draftWorkType
        let saved = applyAutomaticSessionCorrection()
        if !saved { (intent, workType) = before }
        return saved
    }

    /// The Focus correction controls sit at the App boundary because declared
    /// Away owns a coordinator side effect as well as an engine transition.
    /// Resume tracking first, exactly as `I'm back` does, then preserve the
    /// existing adopt/reclassify semantics of `start()`.
    /// The naming row closes only once the change is made.
    @discardableResult
    func applyAutomaticSessionCorrection() -> Bool {
        guard isAutoSession, !hasUnresolvedAwayDecision else { return false }
        // A name spelled like a category is that category (see SessionNaming).
        (intent, workType) = SessionNaming.resolve(name: intent, workType: workType)
        if isAway {
            // `endAway()` refreshes `workType` from the still-active session.
            // Preserve the user's pending correction across that required
            // tracking-resume path before asking `start()` to apply it.
            let requestedIntent = intent
            let requestedWorkType = workType
            endAway()
            intent = requestedIntent
            workType = requestedWorkType
        }
        // This is a correction of the detector-owned current stretch, not the
        // ordinary Start action. It deliberately claims a same-type automatic
        // stretch even when the person supplies its first real name.
        if engine.wouldAdopt(workType: workType) {
            engine.adopt(intent: intent)
        } else {
            guard replaceSession(workType: workType, intent: intent) else { return false }
        }
        isNamingAutomaticSession = false
        engine.store.rememberActivity(name: intent, workType: workType)
        intent = ""
        refresh()
        return true
    }

    /// Undo rejects the app's detected session wholesale. Applying
    /// `endAway()` first would legitimately archive long work/Away stretches
    /// and clear automatic ownership before discard can act. Remember only
    /// whether tracking was suspended, discard while ownership is intact, then
    /// resume the App-level tracker exactly once.
    func undoAutomaticSessionCorrection() {
        guard isAutoSession, !hasUnresolvedAwayDecision else { return }
        isNamingAutomaticSession = false
        _ = undoAutoSession(resumeTracking: isAway)
    }
}
