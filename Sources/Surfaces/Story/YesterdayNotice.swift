import SwiftUI

struct YesterdayNotice: View {
    let ribbon: DayRibbon?
    let goal: GoalProgress?
    let headline: String
    let onReview: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(spacing: Tokens.Space.s) {
                Text("Yesterday")
                    .font(Tokens.Typography.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                IconButton(systemImage: "xmark", help: "Dismiss yesterday’s recap", action: onDismiss)
                    .heldInTitleLine()
            }
            if ribbon != nil || goal != nil {
                HStack(spacing: Tokens.Space.m) {
                    if let ribbon { DayRibbonView(ribbon: ribbon, showsPace: false) }
                    if let goal, goal.goal > 0 {
                        GoalRing(progress: goal.share, diameter: 29.zoomed, lineWidth: 3.zoomed,
                                 isMet: goal.isMet)
                            .help("Daily goal: \(Tokens.duration(goal.achieved)) of \(Tokens.duration(goal.goal))")
                    }
                }
            }
            Text(headline)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Day Review", action: onReview)
                .buttonStyle(StoryLinkStyle())
                .accessibilityHint("Opens the review for yesterday")
        }
        .railCard()
        .accessibilityElement(children: .contain)
    }
}
