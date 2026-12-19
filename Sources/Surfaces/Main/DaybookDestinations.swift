import SwiftUI

/// The actions stay in the same order in the reading column and Navigate menu.
/// At larger type sizes overflow actions move into the labelled menu.
extension StorySheetKind {
    static let destinations: [Self] = [.dailyReview, .projects, .patterns, .agents, .sharing]

    var destinationSymbol: String {
        switch self {
        case .dailyReview: return "checklist"
        case .projects: return "folder"
        case .patterns: return "chart.bar"
        case .agents: return "point.3.connected.trianglepath.dotted"
        case .sharing: return "person.2"
        case .awards: return "rosette"
        case .ask: return "sparkles"
        case .settings: return "gearshape"
        }
    }
}

struct DaybookDestinations: View {
    let open: (StorySheetKind) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            actions(visible: 3)
            actions(visible: 2)
            actions(visible: 1)
            actions(visible: 0)
        }
        .font(Tokens.Typography.label)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Daybook actions")
    }

    private func actions(visible: Int) -> some View {
        let choices = StorySheetKind.destinations + [.awards]
        return HStack(spacing: Tokens.Space.s) {
            ForEach(Array(choices.prefix(visible))) { destination in
                Button {
                    open(destination)
                } label: {
                    Label(destination.title, systemImage: destination.destinationSymbol)
                        .padding(.horizontal, Tokens.Space.s)
                        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
                .foregroundStyle(destination == .dailyReview ? StoryStyle.action : StoryStyle.supportingInk)
                .background(Tokens.Colour.elevated, in: RoundedRectangle(cornerRadius: Tokens.Radius.well))
                .help("Open \(destination.title)")
            }
            Menu {
                ForEach(Array(choices.dropFirst(visible))) { destination in
                    Button {
                        open(destination)
                    } label: {
                        Label(destination.title, systemImage: destination.destinationSymbol)
                    }
                }
            } label: {
                Label(visible == 0 ? "Daybook actions" : "More", systemImage: "ellipsis.circle")
                    .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            }
            .menuStyle(.borderlessButton)
            .controlSize(.large)
            .fixedSize()
            .padding(.horizontal, Tokens.Space.s)
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .background(Tokens.Colour.elevated, in: RoundedRectangle(cornerRadius: Tokens.Radius.well))
            .help("Show more Daybook actions")
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}
