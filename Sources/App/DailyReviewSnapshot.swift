import Foundation

/// One unanswered item the day's review can point at. The review never
/// answers it: each item names the existing surface that already does.
enum DailyReviewUnansweredKind: String, Equatable {
    /// The away question is waiting. Focus and Story already ask it.
    case pendingAway
    /// A saved away stretch still has no answer.
    case unansweredAway
    /// An ended session has no name. The session report already edits it.
    case unnamedSession
    /// Daybook filed the session itself and has a category to offer.
    case correctionOffer
}

/// Where a review row sends the reader. The sheet that hosts the review
/// follows these; the review itself does not invent a second editor.
enum DailyReviewLink: Equatable {
    /// Today's story, where the away card and its answers already live.
    case story
    /// Session controls, for starting or stopping work.
    case sessionControls
    /// The session's own report, which already holds category and notes.
    case session(DaySession)
    /// The Story inline name editor, scoped to these record IDs.
    case rename(DaySession)
}

struct DailyReviewUnanswered: Identifiable, Equatable {
    let id: String
    let kind: DailyReviewUnansweredKind
    let title: String
    let detail: String
    let link: DailyReviewLink
    var receipt: AwayDecisionReceipt? = nil
    var visibleRange: DateInterval? = nil
}

struct DailyReviewCorrection: Identifiable, Equatable {
    let id: UUID
    let title: String
    let detail: String
    let session: DaySession?
    /// True when Edit > Undo would reverse this same field correction.
    let canUndo: Bool
    /// What Undo would change beyond this row, including other days.
    let scopeNote: String?
}

/// The store's current correction failure, shown on its own so Retry stays
/// bound to the operation that failed.
struct DailyReviewRecovery: Equatable {
    let revision: UInt64
    let message: String
    let retryLabel: String
    let canRetry: Bool
    let canDismiss: Bool
}

struct DailyReviewNote: Identifiable, Equatable {
    let id: UUID
    let sessionTitle: String
    let text: String
    let session: DaySession
}

/// Everything the end-of-day review draws, read from figures the rest of
/// the app already computes. Nothing here is stored.
struct DailyReviewSnapshot: Equatable {
    let day: Date
    let dayIsCurrent: Bool
    let unanswered: [DailyReviewUnanswered]
    let corrections: [DailyReviewCorrection]
    let recovery: DailyReviewRecovery?
    let notes: [DailyReviewNote]
    let sessions: [DaySession]
    let ribbon: DayRibbon?
    let rhythm: DayReviewRhythm
    let headline: String
    let accomplishments: [DayReviewAccomplishment]
    let projectAccomplishments: [ProjectHistoryAccomplishment]
    let openSteps: [DailyReviewStep]
    let completedSteps: [DailyReviewStep]
    let agents: DailyReviewAgents
    var showsTomorrowIntention: Bool = false
    var tomorrowIntention: String? = nil
}

struct DailyReviewStep: Identifiable, Equatable {
    struct ID: Hashable {
        let recordID: UUID
        let completion: Int?
    }

    let recordID: UUID
    let sessionTitle: String
    let value: SessionNextStep
    var completion: Int? = nil
    var id: ID { ID(recordID: recordID, completion: completion) }
}

struct DailyReviewAgents: Equatable {
    let yours: TimeInterval
    let agents: TimeInterval
    let together: TimeInterval
}
