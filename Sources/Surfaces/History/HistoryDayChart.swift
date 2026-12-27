import SwiftUI

/// One bar per day from the first day on record to the last day searched,
/// today when the search names no period. The highest bar's figure stands over
/// the chart, so a height can be read as a time. A day with a
/// figure can be clicked: a search brings it into view below, the overview
/// opens it. Every bar is one ink.
struct HistoryResultChart: View {
    struct Value: Equatable {
        let primary: TimeInterval
        let secondary: TimeInterval
        var total: TimeInterval { primary + secondary }
    }

    let firstDay: Date
    let today: Date
    let values: [Date: Value]
    /// An app's use: in-session and outside parts, in the app-use colour.
    let isLens: Bool
    /// The picked app, so its bars wear its colour.
    var appBundleID: String?
    var calendar: Calendar = .current
    /// The period the search named. Bars ran on to today past its end, and
    /// read as days without work.
    var searchedSpan: DateInterval?
    let onPick: (Date) -> Void

    @State private var hoveredDay: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var height: CGFloat { 64.zoomed }

    static let maximumDays = 1_000

    // ponytail: one bar per day; past a year of record the bars thin to a
    // point, and weeks would read better.
    /// The newest `maximumDays` days, oldest first. Each step is the day's
    /// real end: where a clock skips midnight, start of day plus one day
    /// lands past the next day's start, and its bar would find no figure.
    private var days: [Date] {
        let end = calendar.startOfDay(for: lastDay)
        let earliest = calendar.date(byAdding: .day, value: -(Self.maximumDays - 1), to: end) ?? end
        var cursor = calendar.startOfDay(for: max(firstDay, earliest))
        var result: [Date] = []
        while cursor <= end, result.count < Self.maximumDays {
            result.append(cursor)
            guard let next = calendar.dateInterval(of: .day, for: cursor)?.end else { break }
            cursor = calendar.startOfDay(for: next)
        }
        return result
    }

    /// The bars and their scale, both from the days drawn: a search can reach
    /// back past the first bar.
    struct Drawing {
        let days: [Date]
        let values: [Date: Value]
        let peak: TimeInterval
        let scale: String?
    }

    var drawing: Drawing {
        let days = self.days
        var drawn: [Date: Value] = [:]
        for day in days { drawn[day] = values[day] }
        return Drawing(days: days, values: drawn, peak: max(drawn.values.map(\.total).max() ?? 0, 1),
                       scale: Self.scaleLabel(drawn))
    }

    private var lastDay: Date { Self.lastDay(firstDay: firstDay, today: today, searched: searchedSpan) }

    /// A period's end is the start of the day after it.
    static func lastDay(firstDay: Date, today: Date, searched: DateInterval?) -> Date {
        guard let searched else { return today }
        return min(today, max(firstDay, searched.end.addingTimeInterval(-1)))
    }

    /// `Most 1h 35m`, or nothing over an empty chart.
    static func scaleLabel(_ values: [Date: Value]) -> String? {
        guard let most = values.values.map(\.total).max(), most > 0 else { return nil }
        return "Most \(HistorySessionRow.figure(most))"
    }

    private func axisLabel(_ day: Date) -> String {
        calendar.isDate(day, inSameDayAs: today) ? "Today" : DateFormats.dayMonth(day, in: calendar.timeZone)
    }

    private var primaryColour: Color { Tokens.Palette.appUse }

    var body: some View {
        let drawing = self.drawing
        let days = drawing.days
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .firstTextBaseline) {
                Text("Each day")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.supportingInk)
                Spacer(minLength: Tokens.Space.s)
                if let scale = drawing.scale {
                    Text(durations: scale)
                        .font(Tokens.Typography.body.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                }
            }
            HStack(alignment: .bottom, spacing: days.count > 240 ? 0 : days.count > 120 ? 1 : 2.zoomed) { // zoom: fixed
                ForEach(days, id: \.self) { day in bar(day, peak: drawing.peak) }
            }
            .frame(height: Self.height, alignment: .bottom)
            HStack {
                if days.count <= 1 {
                    Spacer(minLength: 0)
                    Text(axisLabel(days.first ?? lastDay))
                    Spacer(minLength: 0)
                } else {
                    Text(DateFormats.dayMonth(days.first ?? firstDay, in: calendar.timeZone))
                    Spacer(minLength: Tokens.Space.s)
                    Text(axisLabel(days.last ?? lastDay))
                }
            }
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            if isLens {
                HStack(spacing: Tokens.Space.m) {
                    swatch("In a session") { primaryColour }
                    swatch("Outside sessions") { outsideFill(primaryColour) }
                }
            }
        }
        .padding(StoryStyle.tileInsets)
        .background(StoryStyle.card, in: RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
            .strokeBorder(Tokens.Colour.line, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Each day")
        .accessibilityValue(DurationText.spoken(in: spokenSummary(drawing.values)))
        // The bars are tap-only, so each day with a figure is also a button
        // of its own under the summary, reachable without a pointer.
        .accessibilityChildren {
            ForEach(days.filter { (values[$0]?.total ?? 0) > 0 }, id: \.self) { day in
                Button(DurationText.spoken(in: "\(DateFormats.longDate(day)), "
                                           + Tokens.duration(values[day]?.total ?? 0))) { onPick(day) }
            }
        }
    }

    @ViewBuilder private func bar(_ day: Date, peak: TimeInterval) -> some View {
        if let value = values[day], value.total > 0 {
            let height = max(4.zoomed, Self.height * value.total / peak)
            let colour = primaryColour
            let hovered = hoveredDay == day
            Button { onPick(day) } label: {
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 2.zoomed, style: .continuous)
                        .fill(hovered ? Tokens.Colour.hover : Color.clear)
                    VStack(spacing: 0) {
                        outsideFill(colour)
                            .frame(height: height * value.secondary / value.total)
                        Rectangle().fill(colour)
                            .frame(height: height * value.primary / value.total)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 2.zoomed, style: .continuous))
                    .brightness(hovered ? 0.06 : 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: false, cornerRadius: 2.zoomed))
            .onHover { inside in
                if inside {
                    hoveredDay = day
                } else if hoveredDay == day {
                    hoveredDay = nil
                }
            }
            .animation(Tokens.Motion.animation(Tokens.Motion.hover, reduceMotion: reduceMotion), value: hovered)
            .help(barHelp(day, value: value))
        } else {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(StoryStyle.line)
                .frame(maxWidth: .infinity)
                .frame(height: 2.zoomed)
        }
    }

    private func barHelp(_ day: Date, value: Value) -> String {
        let dayLabel = DateFormats.shortDay(day, in: calendar.timeZone)
        let total = Tokens.preciseDuration(value.total)
        guard isLens else { return "\(dayLabel) · \(total) · click to jump to day" }
        let breakdown: String
        if value.primary > 0 && value.secondary > 0 {
            breakdown = " (\(Tokens.preciseDuration(value.primary)) in session, \(Tokens.preciseDuration(value.secondary)) outside)"
        } else if value.primary > 0 {
            breakdown = " (in session)"
        } else {
            breakdown = " (outside sessions)"
        }
        return "\(dayLabel) · \(total)\(breakdown) · click to jump to day"
    }

    /// Time outside a session: the app-use ink at 42% over the stripes the day
    /// uses for time no event explains, so it is not told apart by tint alone.
    private func outsideFill(_ colour: Color) -> some View {
        ZStack {
            HatchFill()
            colour.opacity(0.42)
        }
    }

    private func swatch<Fill: View>(_ label: String, @ViewBuilder fill: () -> Fill) -> some View {
        HStack(spacing: Tokens.Space.xs) {
            fill()
                .frame(width: 9.zoomed, height: 9.zoomed)
                .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous))
            Text(label).font(Tokens.Typography.caption).foregroundStyle(StoryStyle.supportingInk)
        }
    }

    private func spokenSummary(_ values: [Date: Value]) -> String {
        let used = values.filter { $0.value.total > 0 }
        guard let best = used.max(by: { $0.value.total < $1.value.total }) else { return "nothing recorded" }
        let count = used.count == 1 ? "1 day" : "\(used.count) days"
        return "\(count), the most on \(DateFormats.longDate(best.key)), " + Tokens.duration(best.value.total)
    }
}
