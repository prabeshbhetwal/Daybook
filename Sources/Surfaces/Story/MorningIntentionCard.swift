import SwiftUI

/// Shown once at the start of the next morning when the user left a
/// "First thing tomorrow" reminder in Day Review after the finish line.
struct MorningIntentionCard: View {
    @ObservedObject var store: SessionStore
    var compact = false

    var body: some View {
        if let intention = store.morningIntention {
            content(intention)
        }
    }

    @ViewBuilder private func content(_ intention: TomorrowIntention) -> some View {
        let card = VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("First thing today")
                .font(Tokens.Typography.rowTitle)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: intention.text)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
                .privacySensitive()
            HStack(spacing: Tokens.Space.s) {
                Button("Start") { _ = store.startMorningIntention() }
                    .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                    .accessibilityLabel("Start \(intention.text)")
                Button("Dismiss") { store.dismissMorningIntention() }
                    .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                    .padding(.leading, Tokens.Space.xs)
                    .accessibilityLabel("Dismiss morning reminder")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)

        if compact {
            card.card(padding: Tokens.Space.m, radius: Tokens.Radius.popoverCard)
        } else {
            card.railCard()
        }
    }
}
