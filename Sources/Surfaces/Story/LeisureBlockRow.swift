import SwiftUI

/// Watching or listening outside a session, on the day's timeline (plan Phase B Task 7). A row of its own,
/// so it is never read as a session, a break or focus.
struct LeisureBlockRow: View {
    let block: LeisureBlock
    let appName: String?
    @Environment(\.focusInterfaceDensity) private var density
    @Environment(\.openAppCategories) private var openAppCategories

    private var length: TimeInterval { block.end.timeIntervalSince(block.start) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            VStack(alignment: .leading, spacing: 2.zoomed) {
                Text("Leisure outside a session").font(Tokens.Typography.label)
                Text([appName ?? block.activity.displayName, Tokens.timeRange(block.start, block.end)].joined(separator: ", "))
                    .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
            }
            Spacer(minLength: Tokens.Space.s)
            StoryRowDuration(text: Tokens.preciseDuration(length))
        }
        .padding(.vertical, StoryStyle.openRowPadding(for: density))
        // Its figure ends where the cards' do, though no card is drawn.
        .padding(.trailing, StoryStyle.entryInsets(for: density).trailing)
        .contentShape(Rectangle())
        .help("Never counted as focus or as a break")
        .contextMenu {
            if let appName, let openAppCategories {
                Button("Change Category in Settings…") {
                    openAppCategories(appName)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Never counted as focus or as a break")
        .accessibilityActions {
            if let appName, let openAppCategories {
                Button("Change Category in Settings…") {
                    openAppCategories(appName)
                }
            }
        }
    }
}
