import SwiftUI

struct AgentHistoryPicture: View {
    let chart: AgentHistoryChart
    let scope: AgentHistoryScope
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.l) {
            HStack(alignment: .top, spacing: Tokens.Space.l) {
                figure("Agent time", chart.agent)
                figure("At once with you", chart.both)
                figure("Waiting for you", chart.waited)
                InfoMark(title: "Agent time", entries: [
                    HelpEntry("Agent time", "Includes recorded session agent time and work confirmed by connected tools. Overlapping tools count once."),
                    HelpEntry("At once with you", "The intersection with recorded app use. The You lane shows recorded app use."),
                    HelpEntry("Waiting for you", "Only waits with a confirmed end contribute to the total. A diamond marks a wait still open or an activity whose end is unknown."),
                    HelpEntry("Breakdowns", "Each tool or project counts overlapping intervals within its own bar once. Different tools or projects can overlap, so adding the bars can exceed the headline. Unnamed session work and work without a project label can also make the breakdown smaller."),
                    HelpEntry("Evidence", "Connected tools and Daybook report activity separately. A session can also include time you handed off to an agent. Coverage depends on what each tool reports.")
                ])
            }
            Divider()
            if let axis = chart.axis, scope == .today {
                AgentHistoryClock(lanes: chart.lanes, axis: axis, calendar: calendar)
            } else if !chart.days.isEmpty {
                AgentHistoryDayColumns(days: chart.days, scope: scope, calendar: calendar,
                                       hasAppUse: chart.both != nil)
            }
        }
        .railCard()
    }

    private func figure(_ title: String, _ value: TimeInterval?) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(durations: value.map(AgentHistory.durationPhrase) ?? "Unavailable")
                .font(Tokens.Typography.figure)
            Text(title)
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.supportingInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct AgentHistoryClock: View {
    let lanes: [AgentHistoryChart.Lane]
    let axis: DateInterval
    let calendar: Calendar
    @State private var selectedBlockID: AgentHistoryChart.Block.ID?
    @Environment(\.colorSchemeContrast) private var contrast

    private var labelWidth: CGFloat { 122.zoomed }
    private var height: CGFloat { AccessibilityMetrics.minimumTargetSize }
    private var ticks: [Date] {
        let hours = max(1, Int(axis.duration / 3_600))
        let stride = max(1, Int(ceil(Double(hours) / 6)))
        var result: [Date] = [axis.start]
        while let last = result.last, let date = calendar.date(byAdding: .hour, value: stride, to: last),
              date < axis.end, date > last {
            result.append(date)
        }
        if let last = result.last, axis.end.timeIntervalSince(last) < 3_600, result.count > 1 {
            result.removeLast()
        }
        result.append(axis.end)
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(spacing: Tokens.Space.m) {
                Color.clear.frame(width: labelWidth)
                GeometryReader { geometry in
                    let width = geometry.size.width
                    ForEach(ticks, id: \.self) { tick in
                        let centre = x(tick, width: width)
                        let inset = min(22.zoomed, width / 2)
                        Text(DateFormats.hourLabel(tick, in: calendar.timeZone))
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize()
                            .position(x: min(max(centre, inset), width - inset), y: 8.zoomed)
                    }
                }
                .frame(height: 16.zoomed)
                .accessibilityHidden(true)
            }
            ForEach(lanes) { lane in
                HStack(alignment: .top, spacing: Tokens.Space.m) {
                    Text(lane.title)
                        .font(Tokens.Typography.label)
                        .frame(width: labelWidth, alignment: .leading)
                        .frame(minHeight: height)
                    VStack(spacing: Tokens.Space.xs) {
                        if lane.tracks.isEmpty {
                            track([], isHuman: lane.id == "you")
                        } else {
                            ForEach(Array(lane.tracks.enumerated()), id: \.offset) { _, blocks in
                                track(blocks, isHuman: lane.id == "you")
                            }
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(lane.title)
            }
            HStack(spacing: Tokens.Space.l) {
                Label("Work", systemImage: "rectangle.fill")
                if lanes.contains(where: { $0.tracks.joined().contains { $0.kind == .wait } }) {
                    Label("Wait", systemImage: "rectangle.dashed")
                }
                if lanes.contains(where: { $0.tracks.joined().contains(where: \.isPoint) }) {
                    Label("Open or unknown", systemImage: "diamond")
                }
            }
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            if let selectedBlockID,
               let selection = lanes.lazy.flatMap(\.tracks).flatMap({ $0 }).first(where: { $0.id == selectedBlockID }) {
                Text(durations: detail(selection))
                    .font(Tokens.Typography.body)
            }
        }
    }

    private func x(_ date: Date, width: CGFloat) -> CGFloat {
        width * date.timeIntervalSince(axis.start) / axis.duration
    }

    private func track(_ blocks: [AgentHistoryChart.Block], isHuman: Bool) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: Tokens.Radius.bar)
                    .fill(StoryStyle.line.opacity(contrast == .increased ? 0.8 : 0.45))
                    .accessibilityHidden(true)
                ForEach(ticks, id: \.self) { tick in
                    Rectangle().fill(StoryStyle.line)
                        .frame(width: 1.zoomed, height: height)
                        .offset(x: min(x(tick, width: width), max(0, width - 1.zoomed)))
                        .accessibilityHidden(true)
                }
                ForEach(blocks) { block in
                    let start = x(block.bounds.start, width: width)
                    let end = x(block.bounds.end, width: width)
                    let drawn = block.isPoint ? 12.zoomed : max(3.zoomed, end - start)
                    let leading = block.isPoint ? start - drawn / 2 : start
                    mark(block, width: drawn, isHuman: isHuman)
                        .offset(x: max(0, min(leading, width - drawn)))
                }
            }
        }
        .frame(height: height)
    }

    private func mark(_ block: AgentHistoryChart.Block, width: CGFloat, isHuman: Bool) -> some View {
        let picked = selectedBlockID == block.id
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.bar)
        return Button { selectedBlockID = block.id } label: {
            Group {
                switch block.kind {
                case .work:
                    shape.fill(isHuman ? StoryStyle.supportingInk : StoryStyle.action)
                case .wait:
                    shape.strokeBorder(StoryStyle.attentionInk,
                                       style: StrokeStyle(lineWidth: 1.5.zoomed, dash: [3.zoomed, 2.zoomed]))
                case .unknown, .waitingNow:
                    Image(systemName: picked ? "diamond.fill" : "diamond")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.attentionInk)
                }
            }
            .frame(width: width, height: 13.zoomed)
            .frame(height: height)
            .overlay {
                if picked { shape.strokeBorder(StoryStyle.supportingInk, lineWidth: 1.zoomed) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(detail(block))
        .accessibilityLabel(DurationText.spoken(in: detail(block)))
        .accessibilityAddTraits(picked ? [.isSelected] : [])
    }

    private func detail(_ block: AgentHistoryChart.Block) -> String {
        let zone = calendar.timeZone
        if block.isPoint {
            let time = DateFormats.clockTime(block.bounds.start, in: zone)
            let ending = block.kind == .waitingNow ? "Still waiting" : "End unknown"
            return "\(block.title) · \(time) · \(ending)"
        }
        let time = DateFormats.clockRange(block.bounds.start, block.bounds.end, in: zone)
        return "\(block.title) · \(time) · \(AgentHistory.durationPhrase(block.bounds.duration))"
    }
}
