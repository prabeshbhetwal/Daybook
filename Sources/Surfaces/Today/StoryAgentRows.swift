import SwiftUI

extension AgentTimeline.Run {
    var storyStatus: String? {
        if let wait = kind.waitKind { return wait.displayName }
        if ongoing { return "Working" }
        return nil
    }

    var storyTime: String {
        if duration != nil {
            let range = Tokens.timeRange(start, end)
            return ongoing ? "Recorded \(range) so far" : range
        }
        let since = Tokens.timeOfDayOnly(start)
        return ongoing ? "Since \(since)" : "Started \(since) · End unknown"
    }

    var storySpoken: String {
        [tool.name, storyStatus, storyTime, duration.map(Tokens.spent)].compactMap { $0 }.joined(separator: ", ")
    }
}

struct StoryAgentRunCard: View {
    let run: AgentTimeline.Run
    let isOpen: Bool
    let onToggle: () -> Void
    @Environment(\.focusInterfaceDensity) private var density
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.focusShowsTimelineLabels) private var showsTimes

    var body: some View {
        let insets = StoryStyle.entryInsets(for: density)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                    Image(systemName: run.tool.symbol)
                        .font(Tokens.Typography.label)
                        .foregroundStyle(StoryStyle.supportingInk)
                    VStack(alignment: .leading, spacing: 2.zoomed) {
                        Text(run.tool.name).font(Tokens.Typography.rowTitle)
                        if let caption {
                            Text(caption).font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                        }
                    }
                    Spacer(minLength: Tokens.Space.s)
                    StoryRowDuration(text: run.duration.map { Tokens.preciseDuration($0) }, isOpen: isOpen)
                }
                .padding(insets)
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(run.storySpoken)
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: StoryStyle.entryRadius))
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .accessibilityHint(isOpen ? "Fold these times" : "Show when this happened")
            .help(run.storySpoken)

            if isOpen {
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    Divider()
                    if run.ranges.isEmpty {
                        Text(run.storyTime)
                    } else {
                        ForEach(run.ranges, id: \.start) { range in
                            Text(Tokens.timeRange(range.start, range.end))
                        }
                    }
                }
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .padding(.horizontal, insets.leading)
                .padding(.bottom, insets.bottom)
                .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
            }
        }
        .background(StoryStyle.quietCard,
                    in: RoundedRectangle(cornerRadius: StoryStyle.entryRadius, style: .continuous))
        .contextMenu { Button(isOpen ? "Close" : "Open", action: onToggle) }
    }

    private var caption: String? {
        if !showsTimes { return run.storyStatus.map { "\($0) · \(run.storyTime)" } ?? run.storyTime }
        if run.duration == nil, !run.ongoing {
            return run.storyStatus.map { "\($0) · End unknown" } ?? "End unknown"
        }
        return run.storyStatus
    }
}

/// A shared clock for the two lanes. Ranges keep their actual positions
/// across gaps, and a wait or a missing end has a shape of its own.
struct StoryAgentStrip: View {
    let detail: AgentTimeline.Participation

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: Tokens.Space.s, verticalSpacing: 2.zoomed) {
            GridRow {
                Text("You")
                lane(detail.you, tint: StoryStyle.supportingInk, label: "You", markers: [])
            }
            GridRow {
                Text("Agent")
                lane(detail.agent, tint: StoryStyle.focus, label: "Agent", markers: markers)
            }
        }
        .font(Tokens.Typography.caption)
        .foregroundStyle(StoryStyle.supportingInk)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private func lane(_ ranges: [DateInterval], tint: Color, label: String,
                      markers: [AgentTimeline.Run]) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let markerSize = 12.zoomed
            ZStack(alignment: .leading) {
                Capsule().fill(StoryStyle.emptyMark).frame(height: 3.zoomed)
                ForEach(ranges, id: \.start) { range in
                    let start = x(range.start, width: width)
                    let length = max(1.zoomed, x(range.end, width: width) - start)
                    let name = label == "Agent" ? agentLabel(for: range) : label
                    let time = Tokens.timeRange(range.start, range.end)
                    Capsule()
                        .fill(tint)
                        .frame(width: min(width, length), height: 4.zoomed)
                        .frame(height: 15.zoomed)
                        .contentShape(Rectangle())
                        .timingTip(name, time)
                        .offset(x: min(start, max(0, width - length)))
                }
                ForEach(markers) { run in
                    Image(systemName: run.kind.isWait ? "pause.circle.fill"
                          : run.ongoing ? "circle.dotted" : "diamond")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(width: markerSize, height: 15.zoomed)
                        .background(StoryStyle.card)
                        .contentShape(Rectangle())
                        .timingTip(run.tool.name, [run.storyStatus, run.storyTime].compactMap { $0 }.joined(separator: " · "))
                        .offset(x: max(0, min(width - markerSize, x(run.start, width: width) - markerSize / 2)))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 15.zoomed)
    }

    private func x(_ date: Date, width: CGFloat) -> CGFloat {
        guard detail.bounds.duration > 0 else { return 0 }
        let share = date.timeIntervalSince(detail.bounds.start) / detail.bounds.duration
        return width * CGFloat(min(1, max(0, share)))
    }

    private var markers: [AgentTimeline.Run] {
        detail.tools.filter { $0.kind.isWait || $0.duration == nil || $0.ongoing }
    }

    private func agentLabel(for range: DateInterval) -> String {
        let names = detail.tools.filter { tool in
            !tool.kind.isWait && tool.ranges.contains { $0.start <= range.start && range.end <= $0.end }
        }.map(\.tool.name)
        return names.isEmpty ? "Agent" : Set(names).sorted().joined(separator: ", ")
    }

    private var spoken: String {
        let human = detail.you.map { Tokens.timeRange($0.start, $0.end) }
        var parts: [String] = []
        if !human.isEmpty { parts.append("You, " + human.joined(separator: ", ")) }
        parts += detail.agent.map { agentLabel(for: $0) + ", " + Tokens.timeRange($0.start, $0.end) }
        if detail.hasDeclaredWork { parts.append("Includes time you handed off") }
        parts += markers.map(\.storySpoken)
        return parts.joined(separator: ". ")
    }
}
