import Combine
import Foundation

/// Which surface opened the inline "Where were you?" capture field, so two
/// open windows never mount competing fields or fight over keyboard focus.
enum ParkCaptureSurface: Equatable {
    case focus
    case popover
    case panel
}

/// Ephemeral capture state while the user types where they left off, or retries
/// saving the note if metadata storage refused the write after the session ended.
final class ParkWorkDraft: ObservableObject, FormDraft {
    let recordID: UUID
    let threadID: UUID
    let sessionStart: Date
    let title: String
    var parkedAt: Date
    @Published var surface: ParkCaptureSurface
    @Published var text: String = ""
    @Published var error: String?
    /// True once `engine.stop(endingAt: parkedAt)` durably ended the session
    /// and only the metadata save failed. Retrying saves metadata alone without
    /// touching any newer session.
    @Published var sessionEnded: Bool = false

    var isOpen: Bool { true }

    init(recordID: UUID, threadID: UUID, sessionStart: Date, title: String,
         parkedAt: Date, surface: ParkCaptureSurface) {
        self.recordID = recordID
        self.threadID = threadID
        self.sessionStart = sessionStart
        self.title = title
        self.parkedAt = parkedAt
        self.surface = surface
    }
}

enum ParkConfirmResult: Equatable {
    case parked(UUID)
    case failed(String)
}

extension SessionStore {
    /// Active parked work, newest first. Read-only list shared by Focus,
    /// the menu-bar popover, and downstream suggestions.
    var parkedWork: [ParkedWorkItem] {
        let index = currentContinuationIndex
        let moment = now()
        let active = runningThread()
        let archiveRev = engine.archive.revision
        let metadataRev = metadataArchive.revision
        let candidateIDs: [UUID]
        if let cached = parkedWorkCache, cached.archive == archiveRev, cached.metadata == metadataRev {
            candidateIDs = cached.ids
        } else {
            let items = ParkedWork.items(
                records: engine.archive.records,
                index: index,
                active: nil,
                now: moment,
                metadata: { self.sessionMetadata(for: $0) }
            )
            candidateIDs = items.map(\.recordID)
            parkedWorkCache = (archiveRev, metadataRev, candidateIDs)
        }
        guard !candidateIDs.isEmpty else { return [] }
        let candidates = candidateIDs.compactMap { index.latestWork($0, now: moment) }
        return ParkedWork.items(
            records: candidates,
            index: index,
            active: active,
            now: moment,
            metadata: { self.sessionMetadata(for: $0) }
        )
    }

    /// True while a focus session is actively running and can be parked.
    var canPark: Bool {
        engine.state == .running
            && !hasUnresolvedAwayDecision
            && !isOnBreak
            && engine.currentNonCountingStart == nil
            && !engine.activeWorkType.isBreak
    }

    var isParking: Bool { parkDraft != nil }

    func isParking(on surface: ParkCaptureSurface) -> Bool {
        parkDraft?.surface == surface
    }

    func showsParkCapture(on surface: ParkCaptureSurface) -> Bool {
        guard let draft = parkDraft, draft.surface == surface else { return false }
        return !hasUnresolvedAwayDecision
    }

    /// Builds a deadline-checked `FocusNextStep` offer for a parked record so
    /// Resume goes through `startFromNextStep` and existing continuation rules.
    func parkedWorkOffer(for id: UUID) -> FocusNextStep? {
        guard engine.state == .idle, !automationWaits,
              let step = sessionMetadata(for: id)?.nextStep,
              step.isParked, !step.dismissed, step.completedAt == nil else {
            return nil
        }
        let moment = now()
        guard let record = currentContinuationIndex.latestWork(id, now: moment) else { return nil }
        let expired = ContinuationPolicy.hasExpired(end: record.end, now: moment)
        return FocusNextStep(source: record, step: step, action: expired ? .startAgain : .continueThread)
    }

    /// Opens the "Where were you?" field and captures the exact moment Park
    /// was pressed without ending the session yet. Cancelling leaves the
    /// session running untouched.
    @discardableResult
    func beginParking(on surface: ParkCaptureSurface) -> Bool {
        if let existing = parkDraft {
            if !existing.sessionEnded && engine.state == .running && engine.activeRecordID == existing.recordID {
                if existing.surface != surface {
                    existing.surface = surface
                    objectWillChange.send()
                }
                return true
            }
            if existing.sessionEnded {
                if existing.surface != surface {
                    existing.surface = surface
                    objectWillChange.send()
                }
                return true
            }
            cancelParking()
        }
        guard canPark else { return false }
        let draft = ParkWorkDraft(
            recordID: engine.activeRecordID,
            threadID: engine.activeThreadID,
            sessionStart: engine.sessionStartDate,
            title: activeIntent,
            parkedAt: now(),
            surface: surface
        )
        openForms.track(draft)
        parkDraft = draft
        return true
    }

    /// Cancels parking without touching a running session.
    func cancelParking() {
        guard let draft = parkDraft else { return }
        openForms.untrack(draft)
        parkDraft = nil
    }

    /// Ends the running session at the moment Park was pressed and saves the
    /// optional words as that session's parked next step. Never loses the
    /// session or typed words if saving fails.
    @discardableResult
    func confirmParking() -> ParkConfirmResult {
        guard let draft = parkDraft else { return .failed("Nothing is being parked.") }
        guard !hasUnresolvedAwayDecision else {
            let message = "Answer the away question first."
            draft.error = message
            return .failed(message)
        }
        if !draft.sessionEnded {
            guard !isOnBreak else {
                let message = "End the current break before parking this session."
                draft.error = message
                return .failed(message)
            }
            guard engine.state == .running,
                  engine.activeRecordID == draft.recordID,
                  engine.activeThreadID == draft.threadID,
                  engine.sessionStartDate == draft.sessionStart else {
                let message = "This session has already changed or ended."
                draft.error = message
                return .failed(message)
            }
            let moment = now()
            let parkedAt = ParkedWork.clampedParkTime(draft.parkedAt, sessionStart: draft.sessionStart, now: moment)
            guard engine.parkStopWouldRecord(endingAt: parkedAt) else {
                let minimum = Tokens.spent(engine.store.minimumRecordedSession)
                let message = "Sessions shorter than \(minimum) aren't saved, so this can't be parked yet."
                draft.error = message
                return .failed(message)
            }
            isNamingAutomaticSession = false
            let wasAway = isAway
            let origin = (engine.activeThreadID, engine.sessionStartDate)
            let stopped = engine.stop(endingAt: parkedAt)
            if !stopped {
                let message = engine.awayDecisionError ?? "This session couldn't be saved. Try again."
                publishCorrectionError(message)
                correctionRetry = .ending(threadID: origin.0, sessionStart: origin.1)
                draft.error = message
                refresh()
                return .failed(message)
            }
            holdAutomaticStarts()
            if let error = engine.awayDecisionError {
                publishCorrectionError(error)
                correctionRetry = .ending(threadID: origin.0, sessionStart: origin.1)
            } else {
                publishCorrectionError(nil)
                correctionRetry = nil
            }
            if wasAway && !isAway { onAwayEnded?() }
            draft.parkedAt = parkedAt
            draft.sessionEnded = true
            refresh()
            guard engine.archive.records.contains(where: { $0.id == draft.recordID }) else {
                let message = "This session was too short to save, so it couldn't be parked."
                draft.error = message
                return .failed(message)
            }
        }

        let original = sessionMetadata(for: draft.recordID)?.nextStep
        switch changeNextStep(.park(draft.text, at: draft.parkedAt), for: draft.recordID, expecting: original) {
        case .saved:
            cancelParking()
            parkedWorkCache = nil
            refreshNextSteps()
            objectWillChange.send()
            return .parked(draft.recordID)
        case .failed(let message):
            draft.error = message
            return .failed(message)
        }
    }

    func resumeParkedWork(_ item: ParkedWorkItem) {
        guard let offer = parkedWorkOffer(for: item.recordID) else { return }
        startFromNextStep(offer)
    }

    @discardableResult
    func dismissParkedWork(_ item: ParkedWorkItem) -> SessionMetadataWriteResult {
        let current = sessionMetadata(for: item.recordID)?.nextStep
        let result = changeNextStep(.dismiss, for: item.recordID, expecting: current)
        if result == .saved { parkedWorkCache = nil }
        return result
    }

    /// Drops an empty, unsubmitted park draft if the session was ended or
    /// changed elsewhere (e.g. from another window). Keeps typed words intact.
    func reconcileParkDraftAfterRefresh() {
        guard let draft = parkDraft, !draft.sessionEnded else { return }
        let stillSameRunning = engine.state == .running
            && engine.activeRecordID == draft.recordID
            && engine.activeThreadID == draft.threadID
            && !isOnBreak
            && !hasUnresolvedAwayDecision
        if !stillSameRunning && ParkedWork.normalizedText(draft.text).isEmpty {
            cancelParking()
        }
    }
}
