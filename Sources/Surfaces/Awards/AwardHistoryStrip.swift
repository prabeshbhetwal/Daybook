import SwiftUI

/// Fixed-width calendar sample. Empty days stay visible but distinct from
/// recorded days with zero credit. No full-history scan during a redraw.
struct AwardHistoryStrip: View {
    let credit: [Date: TimeInterval]
    let today: Date

    private struct Day: Identifiable {
        let id: Date
        let credit: TimeInterval?

        var description: String {
            let amount = credit.map(Tokens.preciseDuration) ?? "No record"
            return "\(DateFormats.shortDay(id)) · \(amount)"
        }
    }

    /// `7 of 14 days recorded · best day 1h 20m`.
    static func summary(recorded: Int, peak: TimeInterval) -> String {
        "\(recorded) of 14 days recorded · best day \(HistorySessionRow.figure(peak))"
    }

    var body: some View {
        let calendar = Calendar.current
        let end = calendar.startOfDay(for: today)
        let days = (-13...0).compactMap { offset -> Day? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: end) else { return nil }
            return Day(id: date, credit: credit[date])
        }
        let recorded = days.compactMap(\.credit)
        if let peak = recorded.max(), peak > 0, let start = days.first {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        headline(recorded)
                        Spacer()
                        period(start.id, end)
                    }
                    VStack(alignment: .leading) {
                        headline(recorded)
                        period(start.id, end)
                    }
                }
                HStack(alignment: .bottom, spacing: Tokens.Space.xs) {
                    ForEach(days) { day in
                        let height = CGFloat((day.credit ?? 0) / peak) * 48.zoomed
                        RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous)
                            .fill((day.credit ?? 0) > 0 ? Tokens.Colour.focus : StoryStyle.emptyMark)
                            .frame(height: max(2.zoomed, height))
                            .frame(maxWidth: .infinity, minHeight: 48.zoomed, alignment: .bottom)
                            .contentShape(Rectangle())
                            .help(day.description)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(DurationText.spoken(in: day.description))
                    }
                }
                Text(durations: Self.summary(recorded: recorded.count, peak: peak))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Tokens.Space.l)
            .background(Tokens.Colour.elevated, in: RoundedRectangle(cornerRadius: Tokens.Radius.well))
            .accessibilityElement(children: .contain)
        }
    }

    private func headline(_ values: [TimeInterval]) -> some View {
        Text(durations: "\(Tokens.preciseDuration(values.reduce(0, +))) credited")
            .font(Tokens.Typography.figure.monospacedDigit())
            .fixedSize(horizontal: false, vertical: true)
    }

    private func period(_ start: Date, _ end: Date) -> some View {
        Text(DateFormats.dateRange(start, end, now: today))
            .font(Tokens.Typography.label)
            .foregroundStyle(StoryStyle.supportingInk)
    }
}
