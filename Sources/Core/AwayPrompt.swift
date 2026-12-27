import Foundation

/// How the away question is put to the user when they come back: lightly, from
/// the menu bar, or on a blurred screen. Pure so it can be tested without a
/// window.
enum AwayPromptTier: Equatable {
    case quick
    case full

    /// `fullPromptAfter == nil` means Never: every absence gets the quick
    /// prompt. The question is still asked — only the weight of the asking
    /// changes.
    static func tier(forAbsence away: TimeInterval,
                     fullPromptAfter: TimeInterval?) -> AwayPromptTier {
        guard let threshold = fullPromptAfter else { return .quick }
        return away >= threshold ? .full : .quick
    }
}

/// What the prompter remembers of the question it puts. The store publishes the
/// same question again on every app switch, so whether to put it is decided
/// here by its identity.
struct AwayPromptMemory: Equatable {
    private(set) var wasPending = false
    private(set) var presentedID: UUID?
    /// The question answered "Later" on the full prompt. It stays in the menu
    /// bar and on Today, and never takes the screen again by itself.
    private(set) var putOffID: UUID?

    /// The store has published the question `id`: whether to put it now.
    mutating func published(_ id: UUID?) -> Bool {
        defer { wasPending = true }
        if let id, id == putOffID { return false }
        return !wasPending || (id != nil && id != presentedID)
    }

    mutating func presented(_ id: UUID?) {
        presentedID = id
        wasPending = true
    }

    mutating func putOff() {
        putOffID = presentedID
        presentedID = nil
    }

    mutating func dismissed() { presentedID = nil }

    /// No question waits any more.
    mutating func cleared() {
        wasPending = false
        presentedID = nil
    }

    /// The weight to ask with. A question put off comes back only as the quick
    /// card, unless the person asked for it.
    func tier(for id: UUID?, away: TimeInterval, fullPromptAfter: TimeInterval?,
              asked: Bool) -> AwayPromptTier {
        if !asked, let id, id == putOffID { return .quick }
        return AwayPromptTier.tier(forAbsence: away, fullPromptAfter: fullPromptAfter)
    }
}

/// One showing of the full prompt, and whoever gets the keyboard back after it.
/// An answer closes it twice, once itself and once when the question clears,
/// and the second close must not forget who was in front.
struct AwayPromptShowing<App> {
    private var returnsTo: App?
    private var isClosing = false
    private(set) var generation = 0

    /// `front` is asked for only when the prompt was not already up: while it
    /// is, Daybook itself is in front.
    mutating func show(alreadyUp: Bool, front: () -> App?) {
        generation &+= 1
        isClosing = false
        if !alreadyUp { returnsTo = front() }
    }

    /// The generation this close belongs to, or nil when one is under way.
    mutating func close() -> Int? {
        guard !isClosing else { return nil }
        isClosing = true
        return generation
    }

    /// The close of `closing` has finished. False when the prompt was shown
    /// again meanwhile, which owns the window now.
    mutating func finishClosing(_ closing: Int, handBack: (App) -> Void) -> Bool {
        guard isClosing, closing == generation else { return false }
        isClosing = false
        if let app = returnsTo { handBack(app) }
        returnsTo = nil
        return true
    }
}

/// Keys on their way to whatever was in front must not answer a question
/// nobody has read.
enum AwayPromptKeys {
    static let settle: TimeInterval = 0.6

    /// Whether a key pressed at `pressed` belongs to the prompt shown at
    /// `shown`, both in seconds since the Mac started, as events count them.
    static func isMeant(pressed: TimeInterval, shown: TimeInterval) -> Bool {
        pressed - shown >= settle
    }
}
