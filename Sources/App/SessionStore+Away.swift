import SwiftUI
import AppKit
import Combine

/// The same outcome for the floating prompts, menu bar, Story and Day Review.
/// A different app can change what Break and Away resume while the card is open.
struct AwayAnswerContext: Equatable {
    var note: String?
    var keepsTask = true
    var endsSession = false
    /// The session had already ended, so no answer carries it on or ends it.
    var sessionEnded = false
    var minimumBreak: TimeInterval = 0
    var retainedReason: String?
    /// The meeting in the calendar that the absence most likely was.
    var meeting: AwayMeeting?

    static func duration(_ away: TimeInterval) -> String {
        let length = DurationText.precise(away)
        guard let seconds = DurationText.wholeSeconds(away), seconds >= 60, seconds % 60 > 0 else { return length }
        return "\(length) \(seconds % 60)s"
    }

    func caption(for answer: UserDecision, away: TimeInterval) -> String {
        let length = Self.duration(away)
        let next = sessionEnded ? "" : endsSession ? " Session ends." : keepsTask ? " Same task." : " New task."
        switch answer {
        case .tookBreak:
            let effect = away >= minimumBreak ? "Logs a \(length) break." : "\(length) too short to log."
            return effect + next
        case .mergeTime:
            return endsSession ? "\(length) of work. Session ends." : "Adds \(length) of work to this task."
        case .continueSession:
            return "\(length) uncounted." + next
        case .resetTimer:
            return "\(length) uncounted. Starts a new task."
        }
    }
}

extension SessionStore {
    /// "I am stepping away." The one thing the app never has to guess at, and
    /// the answer to the question it would otherwise ask on your return.
    /// Unlike Pause this also stops background recording — a paused session
    /// still leaves you sitting at the Mac, being away does not.
    func markAway() {
        // The engine ignores it on a break, and the tracker would be suspended
        // for nothing: it carries on through a break.
        guard !isOnBreak else { return }
        engine.transition(on: .markedAway)
        endBeatRecording(at: now())
        onAwayBegan?()
        refresh()
    }

    /// Ends a declared away. Any real activity ends it too, through the ordinary
    /// app-activation path; this is the explicit version for coming back to a
    /// Mac that was left on a session that has no work app to return to.
    func endAway() {
        // On a break this would end it by the engine's back door and resume a
        // tracker that was never suspended.
        guard !isOnBreak else { return endBreak() }
        engine.transition(on: .manualResume)
        if applyLongAwayResult(resumeTracking: true) != false { onAwayEnded?() }
        refresh()
    }

    @discardableResult
    func applyLongAwayResult(resumeTracking: Bool = false) -> Bool? {
        guard let result = engine.lastLongAwayTransition else { return nil }
        let shouldResumeTracking: Bool
        if case .longAway(let current, let retained)? = correctionRetry, current == result.request {
            shouldResumeTracking = resumeTracking || retained
        } else {
            shouldResumeTracking = resumeTracking
        }
        switch result.outcome {
        case .completed:
            if case .longAway(let current, _)? = correctionRetry, current == result.request {
                publishCorrectionError(nil)
                correctionRetry = nil
            }
        case .pendingFinalisation(let error), .refused(let error):
            publishCorrectionError(error)
            correctionRetry = .longAway(result.request, resumeTracking: shouldResumeTracking)
        }
        return result.outcome.applied
    }

    /// True while the user has declared themselves away, as opposed to having
    /// paused a session they are still sitting in front of.
    ///
    /// Read from the engine, not the published `state`: that copy arrives on
    /// an async main-queue hop, and a discard made inside the hop decided
    /// "not away" and never resumed tracking.
    var isAway: Bool {
        if case .paused(.away) = engine.state { return true }
        return false
    }

    /// `label` names a break in the user's words ("dinner"); it is ignored for
    /// any other answer.
    @discardableResult
    func resolve(_ decision: UserDecision, label: String? = nil, meeting: AwayMeeting? = nil,
                 expectedID: UUID? = nil) -> Bool {
        let saved = applyAwayDecision(decision, label: label, meeting: meeting, reviewing: false,
                                      expectedID: expectedID)
        // Several copies of a question can be visible. Speak at the action
        // boundary so one attempt gets one result, even on a repeated failure.
        if saved { onAnnounce?("Answer saved.") }
        else if let error = pendingAwaySaveError { onAnnounce?("Answer not saved. \(error)") }
        return saved
    }

    /// The absence was this meeting: it is saved as its own session, and the
    /// time around it stays uncounted. The one point at which a meeting's name
    /// is kept, because the person chose it.
    @discardableResult
    func resolveAway(as meeting: AwayMeeting, expectedID: UUID? = nil) -> Bool {
        resolve(.continueSession, meeting: meeting, expectedID: expectedID)
    }

    /// The meeting an absence most likely was, from the calendars left on.
    func calendarMeeting(during absence: DateInterval) -> AwayMeeting? {
        guard let glance = calendarGlance,
              let meeting = CalendarPlan.meeting(during: absence, in: glance.meetings,
                                                 minimum: engine.store.minimumRecordedSession) else { return nil }
        return AwayMeeting(name: meeting.title, workType: meetingWorkType, start: meeting.start, end: meeting.end)
    }

    /// Meetings, unless the person has retired that category.
    var meetingWorkType: WorkType {
        WorkType.startable.contains(.meetings) ? .meetings : engine.store.defaultWorkType
    }

    var pendingAwaySaveError: String? {
        guard case .awayDecision(_, _, let reviewing, let id, _)? = correctionRetry,
              !reviewing, engine.pendingDecisionID == id else { return nil }
        return correctionError
    }

    /// A second surface can open after the named answer failed elsewhere.
    var pendingAwayReason: String? {
        guard pendingAwaySaveError != nil, case .awayDecision(.tookBreak, let label, _, _, _)? = correctionRetry else {
            return nil
        }
        return label
    }

    @discardableResult
    func retryPendingAwayDecision(expectedID: UUID?) -> Bool {
        guard let expectedID, engine.pendingDecisionID == expectedID,
              case .awayDecision(let decision, let label, let reviewing, let id, let meeting)? = correctionRetry,
              !reviewing, id == expectedID else { return false }
        return resolve(decision, label: label, meeting: meeting, expectedID: expectedID)
    }

    @discardableResult
    func applyAwayDecision(_ decision: UserDecision, label: String? = nil, meeting: AwayMeeting? = nil,
                           reviewing: Bool,
                           expectedID: UUID? = nil) -> Bool {
        // The card was up as its session ended at a longer absence: the same
        // question now waits on its day, and the answer lands there.
        let reviewing = reviewing || (engine.pendingDecisionID == nil
            && expectedID.flatMap { engine.awayDecision(id: $0) }?.isResolved == false)
        let currentID = reviewing ? (expectedID.flatMap { engine.awayDecision(id: $0)?.id }
            ?? (expectedID == nil ? engine.lastAwayDecision?.id : nil)) : engine.pendingDecisionID
        guard let id = currentID, expectedID == nil || expectedID == id else {
            if reviewing || expectedID != nil {
                publishCorrectionError("That stretch changed. The current record was not changed. Reopen the day and try again.")
                correctionRetry = nil
            }
            return false
        }
        let pendingRange = !reviewing ? engine.pendingAwayRange.map {
            DateInterval(start: $0.start, end: max($0.start, $0.end))
        } : nil
        // A day never closes over the live question, only over one already filed on it.
        let saved = reviewing
            ? keepingClosedGoals(over: engine.awayDecision(id: id)?.range) {
                engine.reviseAwayDecision(decision, label: label, meeting: meeting, expectedID: id)
            }
            : engine.decide(decision, label: label, meeting: meeting)
        guard saved else {
            if let error = engine.awayDecisionError {
                publishCorrectionError(error)
                // Offered again only while it can still land: its interval
                // stands, or its answer waits in the journal to be finalised.
                // One that newer saved history replaced could only fail a Retry.
                let retry = SessionCorrectionRetry.awayDecision(decision, label: label,
                                                                reviewing: reviewing, expectedID: id,
                                                                meeting: meeting)
                let stands = reviewing ? engine.awayDecision(id: id) != nil : engine.pendingDecisionID == id
                correctionRetry = stands || engine.decisionHistory.document.pending.map(retry.matches) == true
                    ? retry : nil
            }
            return false
        }
        correctionRetry = nil
        publishCorrectionError(nil)
        publishCanUndoCorrection(engine.lastResolvedAwayDecision != nil)
        let pomodoroReachedZero = !reviewing
            ? notePomodoroAwayDecision(decision, decisionID: id, range: pendingRange)
            : false
        apply(engine.state)
        if pomodoroReachedZero && engine.state == .running {
            completePomodoroWorkReachedZeroIfNeeded()
        }
        return true
    }

    @discardableResult
    func undoAwayDecision(expectedID: UUID? = nil) -> Bool {
        guard let id = expectedID.flatMap({ engine.awayDecision(id: $0)?.id })
            ?? (expectedID == nil ? engine.lastResolvedAwayDecision?.id : nil) else {
            if expectedID != nil {
                publishCorrectionError("That Undo belongs to an earlier action. The current record was not changed. Use the Undo shown now.")
                correctionRetry = nil
            }
            return false
        }
        let undone = keepingClosedGoals(over: engine.awayDecision(id: id)?.range) {
            engine.undoAwayDecision(expectedID: id)
        }
        guard undone else {
            publishCorrectionError(engine.awayDecisionError ?? "Finish the current away decision before undoing an earlier one.")
            correctionRetry = .awayUndo(id)
            return false
        }
        rollbackPomodoroAwayDecision(id: id)
        correctionRetry = nil
        publishCorrectionError(nil)
        // An earlier field correction can still be undone: taking an away
        // answer back must not end the chain.
        publishCanUndoCorrection(!corrections.isEmpty || engine.canUndoAwayDecision)
        apply(engine.state)
        return true
    }

    /// Names the break a resolved away decision wrote, and republishes the day.
    @discardableResult
    func nameBreak(decisionID: UUID, titled name: String) -> Bool {
        guard engine.nameBreak(decisionID: decisionID, to: name) else {
            publishCorrectionError(engine.awayDecisionError ?? "Couldn't rename the break. Try again.")
            return false
        }
        publishCorrectionError(nil)
        apply(engine.state)
        return true
    }

    /// `--preview-away card` only: fakes a pending question so the popover and
    /// dashboard cards can be looked at without staging an absence. Touches
    /// nothing in the engine; answering resolves nothing and simply clears it.
    func previewPendingAway(_ away: TimeInterval) {
        pendingAwayRange = (start: Date().addingTimeInterval(-away), end: Date())
        pendingAway = away
    }
}
