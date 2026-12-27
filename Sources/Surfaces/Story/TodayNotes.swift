import SwiftUI

/// What Today's briefing says about yesterday: its factual recap.
///
/// Working it out reads day projections, and the rail redraws every second
/// with the store, so the rail holds the answer in `@State` and builds it
/// again only when its `cause` changes. The recap is worked out whether or
/// not on-device AI is usable. One yesterday projection serves the figures,
/// the recap and the optional prose. Today's own summary is asked for in
/// Review Today.
struct TodayNoteOffers: Equatable {
    var yesterday: HistoryPlace?
    var yesterdayFigures = ""
    var yesterdayRecap: DayRecap?
    /// Facts for Yesterday's optional prose, built with the recap so the
    /// writer does not project the day again.
    var yesterdayFacts: NoteFacts?
    /// Evidence captured with those facts, so a later redraw cannot pair
    /// fresh evidence with a stale paragraph.
    var yesterdayEvidence: SessionStore.YesterdayNoteEvidence?
    /// Every goal met or kept yesterday.
    var yesterdayPerfect = false

    init() {}

    @MainActor init(store: SessionStore, usable: Bool) {
        if let offer = store.yesterdayOffer(includeFacts: usable) {
            yesterday = offer.place
            yesterdayFigures = offer.figures
            yesterdayRecap = offer.recap
            yesterdayFacts = offer.facts
            yesterdayEvidence = offer.evidence
            yesterdayPerfect = offer.perfect
        }
    }

    /// What can change an offer: the day turning over, a session starting,
    /// stopping or pausing (the state), a session added or removed (the
    /// count), the model becoming usable or not (the optional Yesterday
    /// prose), yesterday's own evidence (a correction, a
    /// new daily goal, the Agent at work rule, an overnight rename, or a
    /// usage write that can still change yesterday), and whether yesterday
    /// was a perfect day. The rail reads the model's availability once per
    /// redraw (about 215 µs of CPU) and passes it in; the evidence is a few
    /// counters.
    struct Cause: Equatable {
        let today: HistoryPlace
        let state: SessionState
        let sessions: Int
        let usable: Bool
        let evidence: SessionStore.NoteEvidence
        let yesterday: SessionStore.YesterdayNoteEvidence
        /// Yesterday's goal results are written minutes after midnight, so the notice's
        /// Perfect day mark is offered again when they land.
        let yesterdayPerfect: Bool
    }

    @MainActor static func cause(store: SessionStore, usable: Bool) -> Cause {
        Cause(today: store.notePlace(forDayContaining: store.now()), state: store.state,
              sessions: store.sessionsToday, usable: usable, evidence: store.noteEvidence,
              yesterday: store.yesterdayNoteEvidence,
              yesterdayPerfect: store.yesterdayWasPerfect)
    }
}
