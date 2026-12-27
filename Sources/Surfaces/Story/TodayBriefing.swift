import SwiftUI

/// What today opens with, in one card above the day's figures: how yesterday
/// went until it is dismissed, and the hours focus usually lands in.
///
/// Only what the page does not already say. The next step and waiting agents
/// have their own rows under the toolbar and the goal has its own card; the
/// briefing used to repeat all three behind a disclosure below every card.
/// Nothing here needs a language model, and with nothing to say it takes no
/// space.
struct TodayBriefing: View {
    @ObservedObject var store: SessionStore
    let writer: NoteWriter?
    /// Read once by the rail when it builds this view; see `PeriodNote.usable`.
    let usable: Bool
    @Binding var offers: TodayNoteOffers
    /// The strongest focus window, held by the rail like `offers`.
    let window: WorkPatterns.FocusWindow?
    let openDay: (Date) -> Void
    let openInsights: () -> Void

    var body: some View {
        if offers.yesterday != nil || window != nil {
            VStack(alignment: .leading, spacing: Tokens.Space.m) {
                Text("Today’s briefing")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityAddTraits(.isHeader)
                yesterday
                if let window { bestHours(window) }
            }
            .railCard()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Today’s briefing")
        }
    }

    @ViewBuilder private var yesterday: some View {
        if let place = offers.yesterday, let evidence = offers.yesterdayEvidence {
            YesterdayNotice(writer: writer, place: place, figures: offers.yesterdayFigures,
                            recap: offers.yesterdayRecap, facts: offers.yesterdayFacts,
                            perfectDay: offers.yesterdayPerfect, evidence: evidence, usable: usable,
                            onViewYesterday: { openDay(place.start) }) {
                store.dismissYesterdayNote(place)
                offers.yesterday = nil
            }
            .id(place.id)
        }
    }

    private func bestHours(_ window: WorkPatterns.FocusWindow) -> some View {
        HStack(alignment: .center, spacing: Tokens.Space.s) {
            Image(systemName: "clock")
                .font(Tokens.Typography.control)
                .foregroundStyle(StoryStyle.action)
                .frame(width: 20.zoomed)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2.zoomed) {
                Text("Your best focus hours")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                Text(window.title)
                    .font(Tokens.Typography.rowTitle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Tokens.Space.xs)
            Button("Insights", action: openInsights)
                .buttonStyle(StoryLinkStyle())
                .help(window.sentence)
                .accessibilityHint("Shows the evidence behind these hours")
        }
    }
}
