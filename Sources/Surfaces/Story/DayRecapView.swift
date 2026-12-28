import SwiftUI

struct DayRecapView: View {
    let rhythm: DayReviewRhythm
    let isCurrent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            StoryTile(title: "Against a usual day", trailing: nil, info: [
                HelpEntry("Usual day", "Median of the days with focus in the preceding fortnight."),
                HelpEntry("App switching", "Changes between recorded apps within a session, per hour of observed app use in focus. At least 15 minutes of coverage is needed.")
            ]) {
                if !rhythm.hasHistory {
                    supporting("A few more days with focus will make a comparison possible.")
                } else if rhythm.pairs.isEmpty {
                    supporting("This day has no recorded focus to compare.")
                } else {
                    HStack(spacing: Tokens.Space.m) {
                        key("This day", colour: StoryStyle.focus)
                        key("Usual", colour: StoryStyle.emptyMark)
                    }
                    ForEach(rhythm.pairs) { pair in comparison(pair) }
                    if let clocks = rhythm.clockComparison {
                        Divider()
                        Text(isCurrent ? "First to latest focus" : "First to last focus")
                            .font(Tokens.Typography.label)
                        clockLine(clocks.actual, scale: clocks.scale, title: "This day", colour: StoryStyle.focus)
                        clockLine(clocks.usual, scale: clocks.scale, title: "Usual", colour: StoryStyle.emptyMark)
                    }
                }
            }
            if !rhythm.movedCategories.isEmpty {
                StoryTile(title: "Where focus shifted", trailing: nil) {
                    ForEach(rhythm.movedCategories) { category in
                        HStack(spacing: Tokens.Space.s) {
                            Image(systemName: category.delta > 0 ? "plus.circle.fill" : "minus.circle")
                                .foregroundStyle(StoryStyle.ink(category.type.hue))
                                .accessibilityHidden(true)
                            Text(category.type.displayName).font(Tokens.Typography.body)
                            Spacer(minLength: Tokens.Space.s)
                            Text(durations: "\(category.delta > 0 ? "+" : "−")\(Tokens.duration(abs(category.delta)))")
                                .font(Tokens.Typography.label.monospacedDigit())
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(categoryLabel(category))
                        .help(categoryLabel(category))
                    }
                }
            }
        }
    }

    private func comparison(_ pair: DayReviewRhythm.Pair) -> some View {
        let title = pair.measure.rawValue
        let actual = formatted(pair.actual, measure: pair.measure)
        let label = "\(title). This day \(actual); "
            + "usual \(formatted(pair.usual, measure: pair.measure)). \(pair.change.rawValue)."
        let values = pair.barValues
        return HStack(spacing: Tokens.Space.s) {
            Text(title).font(Tokens.Typography.body)
                .frame(width: 106.zoomed, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3.zoomed) {
                bar(values.actual, scale: pair.scale, colour: StoryStyle.focus)
                bar(values.usual, scale: pair.scale, colour: StoryStyle.emptyMark)
            }
            Text(durations: actual)
                .font(Tokens.Typography.label.monospacedDigit())
                .fixedSize()
            Group {
                if pair.change == .same {
                    Image(systemName: "equal").foregroundStyle(StoryStyle.supportingInk)
                } else if pair.change == .better {
                    Image(systemName: pair.measure == .switches ? "arrow.down.right" : "arrow.up.right")
                        .foregroundStyle(StoryStyle.successInk)
                }
            }
            .font(Tokens.Typography.label)
            .frame(width: 14.zoomed)
        }
        .padding(.vertical, 3.zoomed)
        .help(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DurationText.spoken(in: label))
    }

    private func clockLine(_ hours: ClosedRange<TimeInterval>, scale: ClosedRange<TimeInterval>,
                           title: String, colour: Color) -> some View {
        let start = DateFormats.clockTime(Date(timeIntervalSince1970: hours.lowerBound), in: TimeZone(secondsFromGMT: 0))
        let end = DateFormats.clockTime(Date(timeIntervalSince1970: hours.upperBound), in: TimeZone(secondsFromGMT: 0))
        let label = "\(title), \(start) to \(end)"
        let duration = scale.upperBound - scale.lowerBound
        return HStack(spacing: Tokens.Space.s) {
            Text(start).frame(width: 60.zoomed, alignment: .trailing)
            GeometryReader { geometry in
                Capsule().fill(StoryStyle.emptyMark.opacity(0.3))
                    .overlay(alignment: .leading) {
                        Capsule().fill(colour)
                            .frame(width: geometry.size.width * (hours.upperBound - hours.lowerBound) / duration)
                            .offset(x: geometry.size.width * (hours.lowerBound - scale.lowerBound) / duration)
                    }
            }
            .frame(height: 4.zoomed)
            Text(end).frame(width: 60.zoomed, alignment: .leading)
        }
        .font(Tokens.Typography.body.monospacedDigit())
        .foregroundStyle(StoryStyle.supportingInk)
        .help(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private func bar(_ value: Double, scale: Double, colour: Color) -> some View {
        GeometryReader { geometry in
            Capsule()
                .fill(colour)
                .frame(width: scale > 0 ? geometry.size.width * (value / scale) : 0)
        }
        .frame(height: 4.zoomed)
    }

    private func key(_ title: String, colour: Color) -> some View {
        HStack(spacing: Tokens.Space.xs) {
            Capsule().fill(colour).frame(width: 14.zoomed, height: 4.zoomed)
            Text(title).font(Tokens.Typography.caption).foregroundStyle(StoryStyle.supportingInk)
        }
    }

    private func formatted(_ seconds: TimeInterval, measure: DayReviewRhythm.Pair.Measure) -> String {
        switch measure {
        case .focus, .longest: return Tokens.duration(seconds)
        case .switches: return seconds.formatted(.number.precision(.fractionLength(1)))
        }
    }

    private func categoryLabel(_ category: DayReviewRhythm.Category) -> String {
        "\(category.type.displayName), \(DurationText.spoken(in: Tokens.duration(abs(category.delta)))) "
            + (category.delta > 0 ? "more than usual" : "less than usual")
    }

    private func supporting(_ text: String) -> some View {
        Text(text).font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
            .fixedSize(horizontal: false, vertical: true)
    }
}
