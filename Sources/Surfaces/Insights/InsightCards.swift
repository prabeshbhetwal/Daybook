import SwiftUI

// The pictures on the Insights page. Plain figures in: nothing here reads the
// store or works out a total, so the page and its checks can draw each alone.

/// One reading and its picture. What the reading covers and how it was worked
/// out wait behind the circled "i".
struct InsightCard<Content: View>: View {
    let title: String
    var help: [HelpEntry] = []
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(spacing: Tokens.Space.s) {
                Text(title)
                    .font(Tokens.Typography.heading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if !help.isEmpty { InfoMark(title: title, entries: help).heldInTitleLine() }
            }
            content
        }
        .padding(Tokens.Space.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StoryStyle.card, in: shape)
        .overlay(shape.strokeBorder(StoryStyle.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// Cards side by side at one height where both keep a readable width, and one
/// above the other where they would not.
struct InsightRow<Content: View>: View {
    /// The narrowest a card may be before the row stacks.
    var cardWidth: CGFloat = 340.zoomed
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Tokens.Space.m) {
                Group { content }
                    .frame(minWidth: cardWidth, idealWidth: cardWidth, maxWidth: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: Tokens.Space.m) { content }
        }
    }
}

/// A headline figure: its name, the figure, and one line that gives it scale.
struct InsightFigure: View {
    /// The one sign for a figure the record cannot give yet.
    static let notYet = "Not yet"

    let symbol: String
    let title: String
    let value: String
    let note: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.xs) {
                Image(systemName: symbol)
                    .foregroundStyle(StoryStyle.focus)
                    .accessibilityHidden(true)
                Text(title).lineLimit(1)
            }
            .font(Tokens.Typography.label)
            Text(value)
                .font(Tokens.Typography.figure)
                .foregroundStyle(value == Self.notYet ? AnyShapeStyle(StoryStyle.supportingInk)
                                                      : AnyShapeStyle(.primary))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(note)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Tokens.Space.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StoryStyle.card, in: shape)
        .overlay(shape.strokeBorder(StoryStyle.line, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(DurationText.spoken(in: "\(value). \(note)"))
    }
}

/// A column that stands on the baseline: rounded at the end that carries the
/// value, square at the foot.
private struct ChartColumn: View {
    let fill: Color
    let height: CGFloat

    var body: some View {
        UnevenRoundedRectangle(topLeadingRadius: Tokens.Radius.bar,
                               topTrailingRadius: Tokens.Radius.bar, style: .continuous)
            .fill(fill)
            .frame(height: height)
            .frame(maxWidth: .infinity)
    }
}

/// Focus on each working day, with the average drawn across.
struct DayFocusBars: View {
    let days: [WorkPatterns.Charts.Day]
    let average: TimeInterval?
    var height: CGFloat = 132.zoomed

    var body: some View {
        let peak = max(days.map(\.seconds).max() ?? 0, 1)
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(alignment: .bottom, spacing: 3.zoomed) {
                ForEach(days) { day in
                    ChartColumn(fill: day.seconds > 0 ? StoryStyle.focus.opacity(day.isToday ? 0.45 : 1)
                                                      : StoryStyle.emptyMark,
                                height: max(2.zoomed, height * CGFloat(day.seconds / peak)))
                        .frame(height: height, alignment: .bottom)
                        .contentShape(Rectangle())
                        .timingTip(DateFormats.shortDay(day.date), Self.reading(day))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(DateFormats.longDate(day.date))
                        .accessibilityValue(DurationText.spoken(in: Self.reading(day)))
                }
            }
            .overlay(alignment: .bottom) {
                if let average {
                    // An edge of the card's own colour above and below: on a
                    // tall bar the line alone was under 2:1 in dark mode.
                    Rectangle()
                        .fill(StoryStyle.supportingInk)
                        .frame(height: 1)
                        .padding(.vertical, 1)
                        .background(StoryStyle.card)
                        .offset(y: 1 - height * CGFloat(min(1, average / peak)))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(StoryStyle.line).frame(height: 1).allowsHitTesting(false)
            }
            HStack(spacing: 3.zoomed) {
                ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                    // A date under each week's first day: twenty of them would not fit.
                    let nearEnd = index > days.count - 3
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: Tokens.Space.l)
                        .overlay(alignment: nearEnd ? .topTrailing : .topLeading) {
                            if Self.startsWeek(day, after: index > 0 ? days[index - 1] : nil, in: days) {
                                Text(DateFormats.dayMonth(day.date))
                                    .fixedSize()
                            } else if index == 0, Self.datesFirstDay(days) {
                                Text(DateFormats.dayMonth(day.date))
                                    .fixedSize()
                            }
                        }
                }
            }
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Focus by working day")
    }

    /// Whether the first bar has room for its date: none of the next two may
    /// start a week and carry one of its own.
    static func datesFirstDay(_ days: [WorkPatterns.Charts.Day], calendar: Calendar = .current) -> Bool {
        !days.isEmpty && !(1..<max(1, min(3, days.count))).contains {
            startsWeek(days[$0], after: days[$0 - 1], in: days, calendar: calendar)
        }
    }

    private static func reading(_ day: WorkPatterns.Charts.Day) -> String {
        guard day.seconds > 0 else { return day.isToday ? "No focus yet" : "No focus recorded" }
        return DurationText.compact(day.seconds) + (day.isToday ? " so far" : "")
    }

    /// The days are the weekdays the person works, so a week starts where they
    /// come round again.
    static func startsWeek(_ day: WorkPatterns.Charts.Day, after previous: WorkPatterns.Charts.Day?,
                           in days: [WorkPatterns.Charts.Day], calendar: Calendar = .current) -> Bool {
        guard let previous else { return false }
        func weekday(_ day: WorkPatterns.Charts.Day) -> Int { calendar.component(.weekday, from: day.date) }
        let order = WorkPatterns.weekOrder(Set(days.map(weekday)))
        guard let here = order.firstIndex(of: weekday(day)),
              let before = order.firstIndex(of: weekday(previous)) else { return false }
        return here <= before
    }
}

/// A ring of shares with its legend beside it. Every slice is named and given
/// its percentage there, so nothing rests on telling two colours apart.
struct FocusShareRing: View {
    let shares: [WorkTypeShare]
    let total: TimeInterval
    var diameter: CGFloat = 132.zoomed

    struct Slice: Identifiable, Equatable {
        var id: String
        var name: String
        var hue: WorkTypeHue
        var seconds: TimeInterval
        var share: Double
        var from: Double
        var to: Double { from + share }
    }

    /// The largest categories on their own and the rest as one, so the ring
    /// never becomes a fringe of slivers.
    static func slices(_ shares: [WorkTypeShare], limit: Int = 5) -> [Slice] {
        let named = shares.count > limit + 1 ? Array(shares.prefix(limit)) : shares
        let rest = shares.dropFirst(named.count)
        var from = 0.0
        var slices = named.map { share -> Slice in
            defer { from += share.share }
            return Slice(id: share.id, name: share.workType.displayName, hue: share.workType.hue,
                         seconds: share.seconds, share: share.share, from: from)
        }
        if !rest.isEmpty {
            slices.append(Slice(id: "others", name: "\(rest.count) others", hue: .grey,
                                seconds: rest.reduce(0) { $0 + $1.seconds },
                                share: rest.reduce(0) { $0 + $1.share }, from: from))
        }
        return slices
    }

    var body: some View {
        let slices = Self.slices(shares)
        HStack(alignment: .center, spacing: Tokens.Space.l) {
            ring(slices)
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                    HStack(spacing: Tokens.Space.s) {
                        RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous)
                            .fill(Self.fill(slice, at: index))
                            .frame(width: 10.zoomed, height: 10.zoomed)
                            .accessibilityHidden(true)
                        Text(slice.name)
                            .lineLimit(1)
                        Spacer(minLength: Tokens.Space.s)
                        Text(DurationText.percent(slice.share))
                            .monospacedDigit()
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                    .font(Tokens.Typography.body)
                    .contentShape(Rectangle())
                    .timingTip(slice.name, DurationText.compact(slice.seconds))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(slice.name)
                    .accessibilityValue(DurationText.spoken(in: DurationText.compact(slice.seconds)) + ", "
                                        + DurationText.percent(slice.share, spoken: true))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Focus by category")
    }

    private func ring(_ slices: [Slice]) -> some View {
        let line = 20.zoomed
        // Half the space between two slices, as a share of the ring.
        let gap = slices.count > 1 ? Double(1.zoomed / (.pi * (diameter - line))) : 0
        return ZStack {
            ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                Circle()
                    .inset(by: line / 2)
                    .trim(from: min(slice.from + gap, slice.to), to: max(slice.from, slice.to - gap))
                    .stroke(Self.fill(slice, at: index), lineWidth: line)
                    .contentShape(Circle()
                        .inset(by: line / 2)
                        .trim(from: slice.from, to: slice.to)
                        .stroke(lineWidth: line))
                    .timingTip(slice.name, "\(DurationText.compact(slice.seconds)) · \(DurationText.percent(slice.share))")
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 0) {
                Text(DurationText.compact(total))
                    .font(Tokens.Typography.heading)
                Text("focus")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }

    /// OLED draws every category in one white, so there the slices step down
    /// in strength instead.
    private static func fill(_ slice: Slice, at index: Int) -> Color {
        let colour = Tokens.Palette.hue(slice.hue)
        guard OLEDAppearanceModel.shared.isOLED else { return colour }
        return colour.opacity(max(0.25, 1 - Double(index) * 0.17))
    }
}

/// The working weekdays against the clock: the darker the square, the more focus
/// that hour of that weekday held.
struct WeekFocusMap: View {
    /// Each working weekday with 24 clock hours, and the weekdays they are.
    let weekdayHours: [[TimeInterval]]
    var weekdays: [Int] = [2, 3, 4, 5, 6]
    private static var nameWidth: CGFloat { 30.zoomed }

    /// The hours worth drawing, in whole three-hour groups so each hour label
    /// sits over the first of its three columns. Never fewer than nine hours.
    static func hours(_ weekdayHours: [[TimeInterval]]) -> Range<Int> {
        let used = (0..<24).filter { hour in
            weekdayHours.contains { $0.indices.contains(hour) && $0[hour] > 0 }
        }
        guard let first = used.first, let last = used.last else { return 9..<18 }
        var lower = first / 3 * 3
        var upper = min(24, (last / 3 + 1) * 3)
        while upper - lower < 9 {
            if upper < 24 { upper += 3 } else { lower -= 3 }
        }
        return lower..<upper
    }

    static func step(_ seconds: TimeInterval, peak: TimeInterval) -> HistoryFocusStep {
        guard seconds > 0, peak > 0 else { return .none }
        switch seconds / peak {
        case ..<0.25: return .under2h
        case ..<0.5: return .under5h
        case ..<0.75: return .under8h
        default: return .over8h
        }
    }

    var body: some View {
        let hours = Self.hours(weekdayHours)
        let peak = weekdayHours.flatMap { $0 }.max() ?? 0
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            VStack(alignment: .leading, spacing: 3.zoomed) {
                ForEach(Array(weekdayHours.enumerated()), id: \.offset) { index, seconds in
                    let name = self.name(index, short: true)
                    HStack(spacing: Tokens.Space.s) {
                        Text(name)
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize()
                            .frame(width: Self.nameWidth, alignment: .leading)
                        HStack(spacing: 3.zoomed) {
                            ForEach(hours, id: \.self) { hour in
                                RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous)
                                    .fill(FocusRamp.fill(Self.step(seconds[hour], peak: peak)))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 20.zoomed)
                                    .contentShape(Rectangle())
                                    .timingTip("\(name), \(WorkPatterns.clockHourLabel(hour))",
                                               seconds[hour] > 0 ? "\(DurationText.compact(seconds[hour])) focus"
                                                                 : "No focus recorded")
                            }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(self.name(index, short: false))
                    .accessibilityValue(DurationText.spoken(in: Self.reading(seconds)))
                    // The hours are on hover for a pointer; VoiceOver reads
                    // them from More Content.
                    .accessibilityCustomContent("By hour", DurationText.spoken(in: Self.hourReading(seconds)))
                }
                HStack(spacing: Tokens.Space.s) {
                    Color.clear.frame(width: Self.nameWidth, height: 1)
                    HStack(spacing: 3.zoomed) {
                        ForEach(Array(stride(from: hours.lowerBound, to: hours.upperBound, by: 3)), id: \.self) { hour in
                            Text(WorkPatterns.clockHourLabel(hour))
                                .lineLimit(1)
                                .fixedSize()
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
                }
            }
            HStack(spacing: Tokens.Space.xs) {
                Text("Less")
                ForEach(HistoryFocusStep.allCases, id: \.self) { step in
                    RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous)
                        .fill(FocusRamp.fill(step))
                        .frame(width: 12.zoomed, height: 12.zoomed)
                }
                Text("More")
            }
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Focus by weekday and hour")
    }

    private static func reading(_ seconds: [TimeInterval]) -> String {
        guard let most = seconds.max(), most > 0, let hour = seconds.firstIndex(of: most) else {
            return "No focus recorded"
        }
        return "\(DurationText.compact(seconds.reduce(0, +))) focus, most at \(WorkPatterns.clockHourLabel(hour))"
    }

    private static func hourReading(_ seconds: [TimeInterval]) -> String {
        let hours = seconds.indices.filter { seconds[$0] > 0 }
        guard !hours.isEmpty else { return "No focus recorded" }
        return hours.map { "\(WorkPatterns.clockHourLabel($0)) \(DurationText.compact(seconds[$0]))" }
            .joined(separator: ", ")
    }

    private func name(_ index: Int, short: Bool) -> String {
        weekdays.indices.contains(index) ? Self.weekday(weekdays[index], short: short) : ""
    }

    /// The name of a weekday as `Calendar` numbers it, Sunday being 1.
    /// 1 January 2001 was a Monday.
    static func weekday(_ number: Int, short: Bool) -> String {
        DateFormats.localized(short ? "EEE" : "EEEE", in: .gmt)
            .string(from: Date(timeIntervalSinceReferenceDate: TimeInterval((number + 5) % 7) * 86_400))
    }
}

/// How long focus runs before a pause: a count for each range of minutes.
struct StretchBars: View {
    let bins: [WorkPatterns.Charts.StretchBin]
    /// The typical stretch; its column is drawn at full strength.
    let median: TimeInterval?
    var height: CGFloat = 96.zoomed

    var body: some View {
        let peak = max(bins.map(\.count).max() ?? 0, 1)
        VStack(spacing: Tokens.Space.xs) {
            HStack(alignment: .bottom, spacing: Tokens.Space.s) {
                ForEach(bins) { bin in
                    VStack(spacing: Tokens.Space.xs) {
                        Text("\(bin.count)")
                            .font(Tokens.Typography.label.monospacedDigit())
                        ChartColumn(fill: bin.count == 0 ? StoryStyle.emptyMark
                                        : StoryStyle.focus.opacity(median.map(bin.contains) ?? true ? 1 : 0.45),
                                    height: max(2.zoomed, height * CGFloat(bin.count) / CGFloat(peak)))
                    }
                    .contentShape(Rectangle())
                    .timingTip(Self.range(bin), Self.count(bin))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Self.range(bin))
                    .accessibilityValue(Self.count(bin))
                }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(StoryStyle.line).frame(height: 1) }
            HStack(spacing: Tokens.Space.s) {
                ForEach(bins) { bin in
                    Text(bin.label).frame(maxWidth: .infinity)
                }
            }
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            .accessibilityHidden(true)
            Text("minutes without a pause")
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Length of focus stretches")
    }

    private static func range(_ bin: WorkPatterns.Charts.StretchBin) -> String {
        bin.upperMinutes.map { "\(bin.lowerMinutes) to \($0) minutes" } ?? "Over \(bin.lowerMinutes) minutes"
    }

    private static func count(_ bin: WorkPatterns.Charts.StretchBin) -> String {
        bin.count == 1 ? "1 stretch" : "\(bin.count) stretches"
    }
}

/// Two or more like figures as bars on one scale.
struct ComparisonBars: View {
    struct Row: Identifiable {
        var name: String
        /// nil: too little evidence for a figure.
        var value: Double?
        /// The one the others are read against.
        var isMain = false
        /// Said by VoiceOver, and shown on hover.
        var detail: String
        var id: String { name }
    }

    let rows: [Row]
    /// The top of the scale, shared by every group on the card.
    let peak: Double

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            ForEach(rows) { row in
                HStack(spacing: Tokens.Space.m) {
                    Text(row.name)
                        .foregroundStyle(row.isMain ? AnyShapeStyle(.primary) : AnyShapeStyle(StoryStyle.supportingInk))
                        .lineLimit(1)
                        .frame(width: 128.zoomed, alignment: .leading)
                    if let value = row.value {
                        GeometryReader { proxy in
                            UnevenRoundedRectangle(bottomTrailingRadius: Tokens.Radius.bar,
                                                   topTrailingRadius: Tokens.Radius.bar, style: .continuous)
                                .fill(StoryStyle.focus.opacity(row.isMain ? 1 : 0.45))
                                .frame(width: max(2.zoomed, proxy.size.width * CGFloat(min(1, value / max(peak, 0.01)))))
                        }
                        .frame(height: 14.zoomed)
                        Text(DurationText.oneDecimal(value))
                            .font(Tokens.Typography.label.monospacedDigit())
                            .frame(minWidth: 28.zoomed, alignment: .trailing)
                    } else {
                        Text("Not enough recorded yet")
                            .foregroundStyle(StoryStyle.supportingInk)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
                .contentShape(Rectangle())
                .timingTip(row.name, row.detail)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.name)
                .accessibilityValue(DurationText.spoken(in: row.detail))
            }
        }
        .font(Tokens.Typography.body)
    }
}

/// How far a run of days has got: one mark for each.
struct DayProgressMarks: View {
    let done: Int
    let total: Int

    var body: some View {
        HStack(spacing: Tokens.Space.xs) {
            ForEach(0..<total, id: \.self) { index in
                Capsule()
                    .fill(index < done ? StoryStyle.focus : StoryStyle.well)
                    .frame(height: 8.zoomed)
                    .frame(maxWidth: 64.zoomed)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Day \(done) of \(total)")
    }
}
