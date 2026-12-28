import SwiftUI

/// What a card says, separated from how it looks. It wraps an `Insight` that
/// already exists and never manufactures a fact: a missing finding removes the
/// card rather than producing a zero-valued one.
struct InsightPresentation: Equatable {
    let title: String
    let headline: String
    let provenance: String

    var disclosureLabel: String { "How this is calculated" }

    init(title: String, insight: Insight) {
        self.title = title
        self.headline = insight.headline
        self.provenance = insight.detail
    }
}

/// One finding as a rail tile: the title the rail uses, a chart where the
/// finding has one, the sentence, and the method behind a disclosure. The
/// tile never owns a fallback value: only a present `Insight` reaches it.
struct InsightSection: View {
    let title: String
    let insight: Insight
    /// Hour bars, for Rhythm.
    var rhythm: [RhythmHour]? = nil
    /// Category shares, for Focus quality and By category.
    var shares: [WorkTypeShare]? = nil
    @StateObject private var expanded = BoolBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var presentation: InsightPresentation {
        InsightPresentation(title: title, insight: insight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .center, spacing: Tokens.Space.xs) {
                Text(presentation.title)
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Tokens.Space.xs)
                methodButton.heldInTitleLine()
            }
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                if let rhythm, rhythm.contains(where: { $0.seconds > 0 }) {
                    RhythmChart(hours: rhythm, height: 44.zoomed, compactLabels: true)
                }
                if let shares, !shares.isEmpty {
                    CategoryShareBar(shares: shares)
                }
                Text(presentation.headline)
                    .font(Tokens.Typography.heading)
                    .fixedSize(horizontal: false, vertical: true)
                if expanded.value {
                    Text(presentation.provenance)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
                }
            }
        }
        .railCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(presentation.title)
    }

    private var methodButton: some View {
        IconButton(systemImage: expanded.value ? "info.circle.fill" : "info.circle",
                   help: expanded.value ? "Hide how this is calculated" : presentation.disclosureLabel,
                   prominent: expanded.value,
                   label: expanded.value ? "Hide how \(presentation.title) is calculated"
                                         : "\(presentation.disclosureLabel): \(presentation.title)",
                   isOn: expanded.value) {
            withAnimation(Tokens.Motion.animation(
                expanded.value ? Tokens.Motion.dismiss : Tokens.Motion.reveal,
                reduceMotion: reduceMotion)) { expanded.value.toggle() }
        }
    }
}

/// One bar split by category, with the legend the week chart uses.
struct CategoryShareBar: View {
    let shares: [WorkTypeShare]

    /// A share's colour, in the bar and in its key: a neighbour of the same
    /// hue is drawn paler, or two orange categories read as one.
    static func ink(_ shares: [WorkTypeShare], at index: Int) -> Color {
        Tokens.Palette.workType(shares[index].workType)
            .opacity(HistorySplit.muted(shares.map(\.workType.hue))[index] ? StoryStyle.repeatedHue : 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            GeometryReader { geometry in
                // The gaps come out of the width first, or the bar overran
                // its card by one gap per category after the first.
                let gap = 2.zoomed
                let width = max(0, geometry.size.width - gap * CGFloat(max(0, shares.count - 1)))
                HStack(spacing: gap) {
                    ForEach(Array(shares.enumerated()), id: \.element.id) { index, share in
                        RoundedRectangle(cornerRadius: 2.zoomed, style: .continuous)
                            .fill(Self.ink(shares, at: index))
                            .partPattern(index)
                            .clipShape(RoundedRectangle(cornerRadius: 2.zoomed, style: .continuous))
                            .frame(width: max(2.zoomed, width * share.share))
                            .help("\(share.workType.displayName) · \(DurationText.percent(share.share))")
                    }
                }
            }
            .frame(height: 8.zoomed)
            .clipped()
            .accessibilityHidden(true)
            ChipFlow(spacing: Tokens.Space.m, lineSpacing: Tokens.Space.xs) {
                ForEach(Array(shares.enumerated()), id: \.element.id) { index, share in
                    HStack(spacing: Tokens.Space.xs) {
                        Circle().fill(Self.ink(shares, at: index))
                            .partPattern(index)
                            .clipShape(Circle())
                            .frame(width: 8.zoomed, height: 8.zoomed)
                        Text("\(share.workType.displayName) \(DurationText.percent(share.share))")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
