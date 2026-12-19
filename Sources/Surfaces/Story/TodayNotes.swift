import SwiftUI

/// The notes Today's rail offers: Yesterday's factual recap, and today's
/// wrap-up.
///
/// Working out either reads day projections, and the rail redraws every
/// second with the store, so the rail holds the answer in `@State` and builds
/// it again only when its `cause` changes. Yesterday's recap is worked out
/// whether or not on-device AI is usable; Wrap up today is offered only while
/// the model can write. One yesterday projection serves the figures, the
/// recap and the optional prose.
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
    var wrapUp: HistoryPlace?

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
        if usable, store.wrapUpOffered { wrapUp = store.notePlace(forDayContaining: store.now()) }
    }

    /// What can change an offer: the day turning over, a session starting,
    /// stopping or pausing (the state), a session added or removed (the
    /// count), the model becoming usable or not (Wrap up today and the
    /// optional Yesterday prose), yesterday's own evidence (a correction, a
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

/// Places the offered notes at the top of the rail. Draws nothing, and takes
/// no space, when there is nothing to offer. Dismissing Yesterday's notice
/// clears it from the offers as well as recording the day, so it is not
/// offered again when the rail redraws or is shown again. The factual recap
/// is shown even when the writer is missing or unusable; Wrap up today and
/// Yesterday's optional prose still need a usable writer.
struct TodayNotes: View {
    let store: SessionStore
    let writer: NoteWriter?
    @Binding var offers: TodayNoteOffers
    /// Read once by the rail when it builds this view, and passed to the
    /// notes below; see `PeriodNote.usable`.
    private let usable: Bool
    /// Read when the rail builds this view; see `PeriodNote.evidence`.
    private let evidence: SessionStore.NoteEvidence

    init(store: SessionStore, writer: NoteWriter?, usable: Bool, offers: Binding<TodayNoteOffers>) {
        self.store = store
        self.writer = writer
        self.usable = usable
        _offers = offers
        evidence = store.noteEvidence
    }

    var body: some View {
        if let place = offers.yesterday, let yesterdayEvidence = offers.yesterdayEvidence {
            YesterdayNotice(writer: writer, place: place, figures: offers.yesterdayFigures, recap: offers.yesterdayRecap,
                              facts: offers.yesterdayFacts, perfectDay: offers.yesterdayPerfect,
                              evidence: yesterdayEvidence, usable: usable,
                              onViewYesterday: {
                                  let calendar = store.periodCalendar
                                  let today = calendar.startOfDay(for: store.now())
                                  let distance = calendar.dateComponents([.day], from: place.start, to: today).day
                                  if let distance, distance >= 0 { store.selectDay(offset: distance) }
                              }) {
                store.dismissYesterdayNote(place)
                offers.yesterday = nil
            }
            .id(place.id)
        }
        if usable, let writer, let place = offers.wrapUp {
            PeriodNote(writer: writer, place: place, evidence: evidence,
                       trigger: .onRequest(label: "Wrap Up Today"))
                .noteCard()
                .id(place.id)
        }
    }
}
