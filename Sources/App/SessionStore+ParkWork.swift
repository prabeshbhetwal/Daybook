import Combine
import Foundation

/// Which surface owns the single "Where were you?" field, so two windows
/// never show competing fields and moving away dismisses the floating panel.
enum ParkCaptureSurface: Equatable {
    case focus
    case popover
    case panel
}

/// Ordered parked-work candidates cached per `(archiveRevision, metadataRevision)`.
struct ParkedWorkCache {
    let archiveRevision: Int
    let metadataRevision: Int
    let ordered: [ParkedWorkItem]
}

/// Pure edit state for the "Where were you?" field of a session that has
/// already ended. Never ends, backdates or gates any running session, break,
/// Pomodoro round or automatic start.
final class ParkWorkDraft: ObservableObject, FormDraft {
    let recordID: UUID
    let title: String
    let parkedAt: Date
    /// The step value this field opened on, for optimistic concurrency.
    var original: SessionNextStep?
    @Published var surface: ParkCaptureSurface
    @Published var text: String = ""
    @Published var error: String?
    /// True once the initial wordless parked marker was saved; false only when
    /// metadata storage refused the marker after the session already saved.
    @Published var markerSaved: Bool

    var hasUnsavedWords: Bool { !ParkedWork.normalizedText(text).isEmpty }
    var needsSave: Bool { !markerSaved || hasUnsavedWords }
    var isOpen: Bool { needsSave }

    init(recordID: UUID, title: String, parkedAt: Date, surface: ParkCaptureSurface,
         markerSaved: Bool, original: SessionNextStep?, error: String? = nil) {
        self.recordID = recordID
        self.title = title
        self.parkedAt = parkedAt
        self.surface = surface
        self.markerSaved = markerSaved
        self.original = original
        self.error = error
    }
}

enum ParkActionResult: Equatable {
    case parked(UUID)
    case markerSaveFailed(UUID, String)
    case tooShort(String)
    case failed(String)
}

private extension SessionMetadataWriteResult {
    var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

extension SessionStore {
    /// Active parked work, newest first. Read-only list shared by Focus,
    /// the menu-bar popover, and downstream suggestions. Rebuilt only when the
    /// session archive or metadata archive revision changes.
    var parkedWork: [ParkedWorkItem] {
        let index = currentContinuationIndex
        let moment = now()
        let active = runningThread()
        let archiveRev = engine.archive.revision
        let metadataRev = metadataArchive.revision
        let ordered: [ParkedWorkItem]
        if let cached = parkedWorkCache,
           cached.archiveRevision == archiveRev,
           cached.metadataRevision == metadataRev {
            ordered = cached.ordered
        } else {
            ordered = ParkedWork.candidates(
                records: engine.archive.records,
                index: index,
                metadata: { self.sessionMetadata(for: $0) }
            )
            parkedWorkCache = ParkedWorkCache(
                archiveRevision: archiveRev,
                metadataRevision: metadataRev,
                ordered: ordered
            )
            parkedWorkCacheBuildCount += 1
        }
        guard !ordered.isEmpty else { return [] }
        return ordered.filter { item in
            guard let record = index.latestWork(item.recordID, now: moment) else { return false }
            return !ContinuationPolicy.isActive(record, active: active)
        }
    }

    /// Parked work shown in the idle card on `surface`, leaving out the record
    /// whose "Where were you?" field is open there, so it never shows twice. A
    /// field open somewhere else hides nothing here: that surface may be closed.
    func visibleParkedWork(on surface: ParkCaptureSurface) -> [ParkedWorkItem] {
        guard showsParkCapture(on: surface), let editingID = parkDraft?.recordID else { return parkedWork }
        return parkedWork.filter { $0.recordID != editingID }
    }

    /// Parked work a person can already see on `surface`: the one the card leads
    /// with, and the one whose "Where were you?" field is open. The rest wait
    /// behind the card's count, so another card may still suggest them.
    func parkedWorkInView(on surface: ParkCaptureSurface) -> [ParkedWorkItem] {
        guard engine.state == .idle, !automationWaits else { return [] }
        let editingID = showsParkCapture(on: surface) ? parkDraft?.recordID : nil
        let leadID = visibleParkedWork(on: surface).first?.recordID
        return parkedWork.filter { $0.recordID == leadID || $0.recordID == editingID }
    }

    /// True while a focus session is actively running and can be parked.
    var canPark: Bool {
        engine.state == .running
            && !hasUnresolvedAwayDecision
            && !isOnBreak
            && engine.currentNonCountingStart == nil
            && !engine.activeWorkType.isBreak
    }

    var isParkFieldOpen: Bool { parkDraft != nil }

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

    /// Ends the running session immediately at now through the ordinary stop
    /// path, saves it as parked with no words before any refresh, and opens the
    /// "Where were you?" field for that ended session.
    ///
    /// If an earlier Park field still holds unsaved words or a failed marker,
    /// saves it first and refuses to park the new session if that save fails.
    @discardableResult
    func parkRunningWork(on surface: ParkCaptureSurface) -> ParkActionResult {
        if let existing = parkDraft {
            if existing.needsSave {
                switch saveParkNote() {
                case .parked:
                    break
                case .failed(let message), .tooShort(let message), .markerSaveFailed(_, let message):
                    moveParkField(to: surface)
                    return .failed(message)
                }
            } else if engine.state != .running {
                moveParkField(to: surface)
                return .parked(existing.recordID)
            } else {
                closeParkField()
            }
        }
        guard canPark else {
            return .failed("No focus session is running.")
        }
        let endingTitle = activeIntent
        let wasAway = isAway
        let origin = (engine.activeThreadID, engine.sessionStartDate)

        switch engine.stopForPark() {
        case .tooShort:
            let minimum = Tokens.spent(engine.store.minimumRecordedSession)
            let message = "Sessions shorter than \(minimum) aren't saved, so this can't be parked yet."
            publishCorrectionError(message)
            correctionRetry = nil
            return .tooShort(message)
        case .failed:
            let message = engine.awayDecisionError ?? "This session couldn't be saved. Try again."
            publishCorrectionError(message)
            correctionRetry = .parking(threadID: origin.0, sessionStart: origin.1, surface: surface)
            refresh()
            return .failed(message)
        case .recorded(let record):
            isNamingAutomaticSession = false
            holdAutomaticStarts()
            // Keep an explicitly parked record whole on the first refresh too.
            activityEvidence.splitSeen?.insert(record.id)
            if let error = engine.awayDecisionError {
                publishCorrectionError(error)
                correctionRetry = .ending(threadID: origin.0, sessionStart: origin.1)
            } else {
                publishCorrectionError(nil)
                correctionRetry = nil
            }
            if wasAway && !isAway { onAwayEnded?() }

            let originalBefore = sessionMetadata(for: record.id)?.nextStep
            let markerResult = changeNextStep(.park("", at: record.end),
                                              for: record.id,
                                              expecting: originalBefore)
            let savedStep = sessionMetadata(for: record.id)?.nextStep
            let draft = ParkWorkDraft(
                recordID: record.id,
                title: endingTitle,
                parkedAt: record.end,
                surface: surface,
                markerSaved: markerResult == .saved,
                original: markerResult == .saved ? savedStep : originalBefore,
                error: markerResult.failureMessage
            )
            openForms.track(draft)
            parkDraft = draft
            refresh()
            if let message = markerResult.failureMessage {
                return .markerSaveFailed(record.id, message)
            }
            return .parked(record.id)
        }
    }

    /// Saves the typed words (or retries a refused parked marker) on the
    /// already-ended session owned by `parkDraft`. Never touches any running
    /// session.
    @discardableResult
    func saveParkNote() -> ParkActionResult {
        guard let draft = parkDraft else { return .failed("Nothing is open to save.") }
        if draft.markerSaved && !draft.hasUnsavedWords {
            let id = draft.recordID
            closeParkField()
            return .parked(id)
        }
        switch changeNextStep(.park(draft.text, at: draft.parkedAt),
                              for: draft.recordID,
                              expecting: draft.original) {
        case .saved:
            let id = draft.recordID
            closeParkField()
            return .parked(id)
        case .failed(let message):
            draft.error = message
            return .failed(message)
        }
    }

    /// Closes the "Where were you?" field. Because the session was already
    /// parked when Park was pressed, Escape leaves it parked without words.
    func closeParkField() {
        guard let draft = parkDraft else { return }
        openForms.untrack(draft)
        parkDraft = nil
    }

    /// Moves the single open "Where were you?" field to another surface (for
    /// example from the floating shortcut panel into Focus).
    func moveParkField(to surface: ParkCaptureSurface) {
        guard let draft = parkDraft, draft.surface != surface else { return }
        draft.surface = surface
        objectWillChange.send()
    }

    func resumeParkedWork(_ item: ParkedWorkItem) {
        guard let offer = parkedWorkOffer(for: item.recordID) else { return }
        startFromNextStep(offer)
    }

    @discardableResult
    func dismissParkedWork(_ item: ParkedWorkItem) -> SessionMetadataWriteResult {
        let current = sessionMetadata(for: item.recordID)?.nextStep
        return changeNextStep(.dismiss, for: item.recordID, expecting: current)
    }

    /// When a new session starts while the field is already saved and blank,
    /// fold the empty field away. Unsaved words or a failed marker stay open
    /// for their own ended record until saved or closed.
    func closeEmptyParkFieldIfSessionStarted() {
        guard let draft = parkDraft, !draft.needsSave, engine.state != .idle else { return }
        closeParkField()
    }
}
