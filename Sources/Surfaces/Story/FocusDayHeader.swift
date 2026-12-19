import SwiftUI

/// The main number and the breakdown use the same local day. The narrow
/// layout stacks the two figures, including when text zoom is increased.
struct FocusDayHeader: View {
    let day: StoryDayProjection
    let facts: [String]
    let expanded: Bool

    private var count: String {
        day.focusSessionCount == 1 ? "1 focus session" : "\(day.focusSessionCount) focus sessions"
    }

    private var logged: String { GoalAttribution.duration(day.focused) }
    private var credit: String { GoalAttribution.duration(day.goalCredit) }

    private var countedShare: Double {
        guard day.focused > 0 else { return 0 }
        return min(1, max(0, day.goalCredit / day.focused))
    }

    private var shareLabel: String {
        let percent = countedShare.formatted(.percent.precision(.fractionLength(0...1)))
        return "\(percent) of logged focus counted towards your goal"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                Text(Tokens.longDate(day.date))
                    .font(Tokens.Typography.label)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .lastTextBaseline, spacing: Tokens.Space.xl) {
                    figures
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    figures
                }
            }
            if day.focused > 0 {
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text(shareLabel)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(StoryStyle.line)
                            Capsule().fill(StoryStyle.focus)
                                .frame(width: proxy.size.width * countedShare)
                        }
                    }
                    .frame(height: 6.zoomed)
                    .accessibilityHidden(true)
                }
            }
            if !facts.isEmpty {
                Text(durations: facts.joined(separator: "  ·  "))
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Label(expanded ? "Hide calculation" : "How this was counted", systemImage: "list.bullet")
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.action)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Tokens.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.card, in: RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
            .strokeBorder(StoryStyle.line, lineWidth: 1))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DurationText.spoken(in: [Tokens.longDate(day.date),
            "\(logged) across \(count)", "\(credit) counted towards your goal"].joined(separator: ". ")
            + (day.focused > 0 ? ". " + shareLabel : "")
            + ". " + facts.joined(separator: ". ")))
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }

    @ViewBuilder private var figures: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(durations: logged).font(Tokens.Typography.display)
            Text(count).foregroundStyle(StoryStyle.supportingInk)
        }
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(durations: credit)
                .font(Tokens.Typography.headline.monospacedDigit())
                .foregroundStyle(StoryStyle.focus)
            Text("Towards your goal").foregroundStyle(StoryStyle.supportingInk)
        }
    }
}
