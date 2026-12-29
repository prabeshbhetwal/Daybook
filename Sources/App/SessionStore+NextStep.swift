import Foundation

/// A button describes a specific ended stretch and a specific action. A click
/// that crosses the deadline must not silently switch to a different action.
struct FocusNextStep: Equatable {
    enum Action: String {
        case continueThread = "Continue"
        case startAgain = "Start Again"
    }

    let source: SessionRecord
    let step: SessionNextStep
    let action: Action
}

enum NextStepChange {
    case save(String)
    case park(String, at: Date)
    case dismiss
    case complete
    case clear
}

extension SessionStore {
    /// One small reminder in Focus. Other steps remain on their own stretches.
    /// Only IDs still in the archive participate, even when Undo retains the
    /// metadata of a removed session.
    func refreshNextSteps() {
        let index = currentContinuationIndex
        let moment = now()
        if let id = nextStepPromptID,
           engine.state != .idle || index.latestWork(id, now: moment) == nil
            || sessionMetadata(for: id)?.hasStoredNextStep == true {
            nextStepPromptID = nil
        }
        var newest: (id: UUID, date: Date)?
        for record in engine.archive.records {
            guard let step = sessionMetadata(for: record.id)?.nextStep, !step.dismissed,
                  !step.isParked,
                  index.latestWork(record.id, now: moment) != nil else { continue }
            if let newest, newest.date > step.savedAt { continue }
            newest = (record.id, step.savedAt)
        }
        featuredStepID = newest?.id
    }

    var nextStepPrompt: SessionRecord? {
        guard engine.state == .idle, !automationWaits, !isAfterFinishLine,
              let id = nextStepPromptID else { return nil }
        return currentContinuationIndex.latestWork(id, now: now())
    }

    var focusNextStep: FocusNextStep? {
        guard engine.state == .idle, !automationWaits, let id = featuredStepID,
              let step = sessionMetadata(for: id)?.nextStep, !step.dismissed, !step.isParked else { return nil }
        let index = currentContinuationIndex
        let moment = now()
        guard let record = index.latestWork(id, now: moment) else { return nil }
        let expired = ContinuationPolicy.hasExpired(end: record.end, now: moment)
        return FocusNextStep(source: record, step: step, action: expired ? .startAgain : .continueThread)
    }

    /// Neither editing nor accepting a reminder launches or activates an app.
    /// Only this explicit button starts a timer, at the current instant.
    func startFromNextStep(_ offer: FocusNextStep) {
        guard focusNextStep == offer || parkedWorkOffer(for: offer.source.id) == offer else {
            // The offer went stale on screen. Redraw it, so the next click works.
            objectWillChange.send()
            return
        }
        let record = offer.source
        let threadID = offer.action == .continueThread ? record.threadID : UUID()
        guard replaceSession(workType: record.workType, intent: record.name, threadID: threadID) else { return }
        refresh()
    }

    func dismissNextStepPrompt(for id: UUID) {
        if nextStepPrompt?.id == id { nextStepPromptID = nil }
    }

    /// Save against the value the editor opened on. A second window cannot
    /// overwrite a newer edit or recreate metadata after removal. The metadata
    /// journal commits the single field alongside any notes, power and splits.
    func changeNextStep(_ change: NextStepChange, for id: UUID,
                        expecting original: SessionNextStep?) -> SessionMetadataWriteResult {
        guard !hasUnresolvedAwayDecision else { return .failed("Answer the away question first.") }
        let moment = now()
        guard currentContinuationIndex.completedWork(id, now: moment) != nil else {
            return .failed("This session is no longer available.")
        }
        let metadata = sessionMetadata(for: id)
        guard metadata?.hasUnreadableNextStep != true else {
            return .failed("Daybook couldn't read this next step. The original data was kept.")
        }
        guard metadata?.nextStep == original else {
            return .failed("This next step changed. Reopen the editor to see the latest version.")
        }
        let value: SessionNextStep?
        switch change {
        case .save(let draft):
            let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .failed("Enter a next step or choose Cancel.") }
            value = SessionNextStep(text: text, savedAt: moment, parkedAt: original?.parkedAt)
        case .park(let draft, let parkedAt):
            let text = ParkedWork.normalizedText(draft)
            value = SessionNextStep(text: text, savedAt: parkedAt, parkedAt: parkedAt)
        case .dismiss:
            guard var step = original else { return .failed("No next step to dismiss.") }
            step.dismissed = true
            value = step
        case .complete:
            guard var step = original, step.completedAt == nil else { return .failed("This next step is already complete.") }
            step.completedAt = moment
            step.dismissed = true
            value = step
        case .clear:
            value = nil
        }
        let result = metadataArchive.update(id) { $0.nextStep = value }
        if result == .saved {
            refreshNextSteps()
            // The meeting card may suggest this very step.
            refreshBeforeMeeting()
            objectWillChange.send()
        }
        return result
    }
}
