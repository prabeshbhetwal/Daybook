import SwiftUI
import Combine

/// Decides how the away question is put — quick from the menu bar or full on a
/// blurred screen — and keeps both in step with the one pending question the
/// store publishes. Answering anywhere resolves everywhere; dismissing leaves
/// the popover card standing.
@MainActor
final class AwayPrompter {
    private let store: SessionStore
    private let fullPromptAfter: () -> TimeInterval?
    private let playHaptic: (HapticMoment) -> Void
    private lazy var quick = AwayQuickPanel(onAnswer: { [weak self] in self?.answer($0) ?? false },
                                            onReason: { [weak self] in self?.answer(.tookBreak, label: $0) ?? false },
                                            onMeeting: { [weak self] in self?.answer(.continueSession, meeting: $0) ?? false },
                                            onRetry: { [weak self] in self?.retry() })
    private lazy var full = AwayFullPrompt(onAnswer: { [weak self] in self?.answer($0) ?? false },
                                           onReason: { [weak self] in self?.answer(.tookBreak, label: $0) ?? false },
                                           onMeeting: { [weak self] in self?.answer(.continueSession, meeting: $0) ?? false },
                                           onRetry: { [weak self] in self?.retry() },
                                           onLater: { [weak self] in self?.putOff() })
    private var subscription: AnyCancellable?
    private var liveUpdateSubscription: AnyCancellable?
    private var memory = AwayPromptMemory()
    private var presentedID: UUID? { memory.presentedID }
    private var presentedTier: AwayPromptTier?
    private var isPreview = false
    /// The question on screen is about an absence that ended its session. It
    /// waits on its day, so the store publishes nothing pending for it.
    private var filedID: UUID?

    init(store: SessionStore, fullPromptAfter: @escaping () -> TimeInterval?,
         playHaptic: @escaping (HapticMoment) -> Void = { _ in }) {
        self.store = store
        self.fullPromptAfter = fullPromptAfter
        self.playHaptic = playHaptic
    }

    /// Follows the store from now on. A question already pending — including
    /// one restored at launch or a queued follow-up absence promoted after the
    /// first question is answered — is presented by the same rule.
    func start() {
        subscription = store.$pendingAway
            .receive(on: DispatchQueue.main)
            .sink { [weak self] pending in
                guard let self else { return }
                if let away = pending {
                    if self.memory.published(self.store.engine.pendingDecisionID) {
                        self.present(away: away)
                        self.playHaptic(.awayQuestion)
                    } else {
                        self.refreshVisiblePrompt()
                    }
                } else if !self.holdsFiledQuestion {
                    self.memory.cleared()
                    self.dismiss()
                }
            }
        // Keep open quick/full prompts in sync when app switches flip
        // `returnKeepsThread` or live elapsed/error state changes.
        liveUpdateSubscription = store.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshVisiblePrompt()
            }
    }

    /// Re-surfaces the pending away prompt when attention is needed again —
    /// e.g. returning from a second extended absence or unlocking while a
    /// question is still unanswered.
    func reopenIfPending() {
        guard let away = store.pendingAway else { return }
        present(away: away, takesFocus: false)
        playHaptic(.awayQuestion)
    }

    /// Asks about an absence that had already ended its session. Later, or
    /// no answer, leaves it in the day's story and its review.
    func presentFiled(_ receipt: AwayDecisionReceipt) {
        guard store.pendingAway == nil,
              store.engine.awayDecision(id: receipt.id)?.isResolved == false else { return }
        show(receipt.id, away: receipt.range.duration, range: (receipt.range.start, receipt.range.end),
             context: store.answerContext(for: receipt), error: nil, takesFocus: false)
        filedID = receipt.id
        playHaptic(.awayQuestion)
    }

    /// Whether the card still has something to do for its filed question. An
    /// answer can be in the history with its journal still to finish, and its
    /// Retry is on this card.
    private var holdsFiledQuestion: Bool {
        guard let filedID else { return false }
        return store.engine.awayDecision(id: filedID)?.isResolved == false || ownsRetry(filedID)
    }

    /// Another change can have failed since, and its retry is not this answer.
    private func ownsRetry(_ id: UUID) -> Bool {
        guard store.correctionError != nil,
              case .awayDecision(_, _, _, let owner, _)? = store.correctionRetry else { return false }
        return owner == id
    }

    private func refreshVisiblePrompt() {
        // Answered from the story while the card was up.
        if filedID != nil, !holdsFiledQuestion { return dismiss() }
        guard !isPreview, presentedTier != nil, store.pendingAway != nil else { return }
        let context = store.awayAnswerContext
        let error = store.pendingAwaySaveError
        switch presentedTier {
        case .quick: quick.update(context: context, error: error)
        case .full: full.update(context: context, error: error)
        case nil: break
        }
    }

    /// `takesFocus` when the person asked for the question; the full prompt
    /// always takes the keyboard, the quick one only then.
    private func present(away: TimeInterval, takesFocus: Bool = false) {
        show(store.engine.pendingDecisionID, away: away, range: store.pendingAwayRange,
             context: store.awayAnswerContext, error: store.pendingAwaySaveError, takesFocus: takesFocus)
    }

    private func show(_ id: UUID?, away: TimeInterval, range: (start: Date, end: Date)?,
                      context: AwayAnswerContext, error: String?, takesFocus: Bool) {
        filedID = nil
        let tier = memory.tier(for: id, away: away, fullPromptAfter: fullPromptAfter(), asked: takesFocus)
        isPreview = false
        memory.presented(id)
        presentedTier = tier
        switch tier {
        case .quick:
            full.dismiss()
            quick.show(away: away, range: range, context: context, takesFocus: takesFocus)
        case .full:
            quick.dismiss()
            full.show(away: away, range: range, context: context)
        }
        if let error {
            switch tier {
            case .quick: quick.showError(error)
            case .full: full.showError(error)
            }
        }
    }

    /// Re-opens the already-published question using its ordinary quick/full
    /// policy. The global hotkey calls this after the shared action boundary
    /// returns `.showAwayDecision`; it never manufactures or resolves evidence.
    /// The quick card takes the keyboard here: a keyboard user who pressed the
    /// hotkey had no other way to reach it.
    @discardableResult
    func presentPendingDecision() -> Bool {
        guard let away = store.pendingAway else { return false }
        present(away: away, takesFocus: true)
        return true
    }

    private func answer(_ decision: UserDecision, label: String? = nil, meeting: AwayMeeting? = nil) -> Bool {
        if isPreview { dismiss(); return true }
        guard let presentedID else { return false }
        return finish(store.resolve(decision, label: label, meeting: meeting, expectedID: presentedID))
    }

    private func retry() {
        if let filedID {
            guard ownsRetry(filedID) else {
                showError("Choose an answer again. The previous retry no longer belongs to this question.")
                return
            }
            _ = finish(store.retryLastCorrection())
            return
        }
        guard let presentedID, presentedID == store.engine.pendingDecisionID else { return }
        guard store.pendingAwaySaveError != nil else {
            showError("Choose an answer again. The previous retry no longer belongs to this question.")
            return
        }
        _ = finish(store.retryPendingAwayDecision(expectedID: presentedID))
    }

    /// Failure is not dismissal. Keep the user's answer surface and reason
    /// draft visible, and stop the quick prompt's automatic fade while retrying.
    private func finish(_ saved: Bool) -> Bool {
        if saved {
            if let nextAway = store.pendingAway,
               let nextID = store.engine.pendingDecisionID,
               nextID != presentedID {
                present(away: nextAway)
                playHaptic(.awayQuestion)
            } else {
                dismiss()
            }
            return true
        }
        let error = store.correctionError ?? "This stretch changed. Reopen its question from session controls."
        showError(error)
        return false
    }

    private func showError(_ error: String) {
        switch presentedTier {
        case .quick: quick.showError(error)
        case .full: full.showError(error)
        case nil: break
        }
    }

    /// Later, Escape or a click beside the full prompt.
    private func putOff() {
        memory.putOff()
        dismiss()
    }

    func dismiss() {
        quick.dismiss()
        full.dismiss()
        memory.dismissed()
        presentedTier = nil
        isPreview = false
        filedID = nil
    }

    /// `--preview-away quick|full`: shows the prompt with sample figures so its
    /// layout can be checked on a real screen without staging an absence.
    /// Answers resolve nothing — there is no pending question — and only
    /// dismiss.
    func preview(_ tier: AwayPromptTier) {
        let now = Date()
        let range = (start: now.addingTimeInterval(-6 * 60), end: now)
        let context = AwayAnswerContext(note: "Not counted. Focus session continues, 5h 59m so far.")
        isPreview = true
        memory.dismissed()
        presentedTier = tier
        switch tier {
        case .quick: quick.show(away: 6 * 60, range: range, context: context)
        case .full: full.show(away: 72 * 60, range: range, context: context)
        }
    }
}
