import SwiftUI

struct AgentHistoryDayColumns: View {
    let days: [AgentHistoryChart.Day]
    let scope: AgentHistoryScope
    let calendar: Calendar
    let hasAppUse: Bool
    @State private var selectedDay: Date?
    @Environment(\.colorSchemeContrast) private var contrast

    private var chartHeight: CGFloat { 134.zoomed }

    var body: some View {
        let peak = max(1, days.map(\.total).max() ?? 0)
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .bottom, spacing: scope == .quarter ? 2.zoomed : Tokens.Space.s) {
                ForEach(days) { day in
                    if day.isFuture {
                        Color.clear.frame(maxWidth: .infinity).frame(height: chartHeight + Tokens.Space.l)
                            .accessibilityHidden(true)
                    } else {
                        column(day, peak: peak)
                    }
                }
            }
            .overlay(alignment: .bottom) { Divider().allowsHitTesting(false) }
            dayAxis
            HStack(spacing: Tokens.Space.l) {
                if hasAppUse {
                    key("You", symbol: "square.fill", ink: StoryStyle.supportingInk)
                    key("Both", symbol: "square.split.2x1", ink: StoryStyle.action)
                }
                key("Agent", symbol: "square.fill", ink: StoryStyle.action)
            }
            if let day = days.first(where: { $0.start == selectedDay }) {
                Text(durations: detail(day)).font(Tokens.Typography.body)
            }
        }
    }

    private func column(_ day: AgentHistoryChart.Day, peak: TimeInterval) -> some View {
        let active = selectedDay == day.start
        return Button { selectedDay = day.start } label: {
            VStack(spacing: 0) {
                if day.total == 0 {
                    Capsule().fill(StoryStyle.line).frame(height: 2.zoomed)
                }
                segment(day.agent, peak: peak, ink: StoryStyle.action)
                if day.both > 0 {
                    segment(day.both, peak: peak, ink: StoryStyle.action.opacity(contrast == .increased ? 0.65 : 0.36))
                }
                segment(day.you, peak: peak, ink: StoryStyle.supportingInk)
            }
            .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.bar))
            .frame(maxWidth: scope == .quarter ? .infinity : 76.zoomed)
            .frame(maxWidth: .infinity)
            .frame(height: chartHeight, alignment: .bottom)
            .overlay(alignment: .bottom) {
                if scope != .quarter, day.total > 0 {
                    Text(durations: AgentHistory.durationPhrase(day.total))
                        .font(Tokens.Typography.caption)
                        .offset(y: -chartHeight * day.total / peak - 5.zoomed)
                }
            }
            .padding(.top, scope == .quarter ? 0 : Tokens.Space.l)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: Tokens.Radius.bar)
                        .fill(StoryStyle.action.opacity(0.14))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(detail(day))
        .accessibilityLabel(DurationText.spoken(in: detail(day)))
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    @ViewBuilder private func segment(_ seconds: TimeInterval, peak: TimeInterval, ink: Color) -> some View {
        if seconds > 0 { Rectangle().fill(ink).frame(height: chartHeight * seconds / peak) }
    }

    @ViewBuilder private var dayAxis: some View {
        if scope == .quarter {
            GeometryReader { geometry in
                ForEach(Array(days.enumerated().filter {
                    let index = $0.offset
                    return index == 0 || (index >= 4 && index < days.count - 4
                        && calendar.component(.day, from: $0.element.start) == 1)
                }), id: \.offset) { index, day in
                    let text = day.start.formatted(
                        Date.FormatStyle(timeZone: calendar.timeZone).month(.abbreviated))
                    let x = geometry.size.width * CGFloat(index) / CGFloat(max(1, days.count))
                    Text(text)
                        .fixedSize()
                        .position(x: x + 16.zoomed, y: 8.zoomed)
                }
            }
            .frame(height: 16.zoomed)
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            .accessibilityHidden(true)
        } else {
            HStack(spacing: Tokens.Space.s) {
                ForEach(days) { day in
                    Text(Tokens.dayLabel(day.start))
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func key(_ title: String, symbol: String, ink: Color) -> some View {
        Label {
            Text(title).foregroundStyle(StoryStyle.supportingInk)
        } icon: {
            Image(systemName: symbol).foregroundStyle(ink)
        }
        .font(Tokens.Typography.caption)
    }

    private func detail(_ day: AgentHistoryChart.Day) -> String {
        let date = Tokens.dayLabel(day.start)
        let agent = "Agent \(AgentHistory.durationPhrase(day.agent))"
        guard hasAppUse else { return "\(date) · \(agent)" }
        return "\(date) · You \(AgentHistory.durationPhrase(day.you)) · Both \(AgentHistory.durationPhrase(day.both))"
            + " · \(agent)"
    }
}
