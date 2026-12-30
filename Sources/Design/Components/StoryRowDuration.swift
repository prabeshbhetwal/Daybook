import SwiftUI

/// Keep power under the duration and disclosure, even when the title wraps.
/// A narrow card sheds text before it loses the power symbol.
struct StoryRowTrailing<Content: View>: View {
    let power: PowerContextSummary?
    var showsLastReading = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .trailing, spacing: Tokens.Space.xs) {
            content()
            if let power {
                let reading = power.lastReading
                let symbol = reading?.symbolName ?? power.symbolName
                ViewThatFits(in: .horizontal) {
                    if !showsLastReading || reading == nil {
                        Label(power.headline, systemImage: power.symbolName)
                    }
                    if let reading {
                        Label(reading.spoken, systemImage: symbol)
                        if !reading.level.isEmpty {
                            Label(reading.level, systemImage: symbol)
                        }
                    }
                    Image(systemName: symbol)
                }
                .lineLimit(1)
                .font(Tokens.Typography.caption.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
                .timingTip(reading.map { "Last reading · " + $0.spoken } ?? power.headline,
                           [power.headline, power.detail].compactMap { $0 }.joined(separator: ". "))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The end of every timeline row: how long it lasted, then the slot its chevron
/// stands in. One view, so the figures of a session, a gap, app use, leisure
/// and a break share one column down the day whether or not the row opens.
///
/// Place it in a stack aligned to `.firstTextBaseline`: the figure then sits on
/// the title's line. A session's time is the primary ink; time that is not
/// work is the supporting one.
struct StoryRowDuration: View {
    /// Nil for a row with no length of its own, such as a run of restarts.
    let text: String?
    var isSession = false
    /// Nil when the row does not open: the slot stays, empty.
    var isOpen: Bool?

    /// The chevron's slot, and the space before it.
    static var chevronSlot: CGFloat { 8.zoomed }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            if let text {
                Text(durations: text)
                    .contentTransition(.numericText())
                    .font(Tokens.Typography.body.monospacedDigit())
                    .foregroundStyle(isSession ? AnyShapeStyle(.primary) : AnyShapeStyle(StoryStyle.supportingInk))
                    .lineLimit(1)
                    .fixedSize()
            }
            Group {
                if let isOpen {
                    // One glyph turned: the two glyphs differ in width.
                    Image(systemName: "chevron.right")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .accessibilityHidden(true)
                } else {
                    Color.clear.frame(height: 1) // zoom: fixed
                }
            }
            .frame(width: Self.chevronSlot)
        }
    }
}
