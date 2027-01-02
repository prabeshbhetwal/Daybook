import SwiftUI

struct StoryAgentToolIcon: View {
    enum Source: Equatable {
        case app(String)
        case symbol(String)
    }

    let tool: AgentTimeline.Tool
    var size: CGFloat = 15.zoomed

    nonisolated static func source(for tool: AgentTimeline.Tool, available: (String) -> Bool) -> Source {
        if let bundleID = tool.bundleID, available(bundleID) { return .app(bundleID) }
        return .symbol(tool.symbol)
    }

    var body: some View {
        switch Self.source(for: tool, available: { AppIconProvider.shared.icon(for: $0, size: size) != nil }) {
        case .app(let id):
            AppIcon(bundleID: id, size: size, appName: tool.name)
        case .symbol(let name):
            Image(systemName: name)
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.focus)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

struct StoryAgentIcons: View {
    let tools: [AgentTimeline.Tool]
    var showsPerson = false

    var body: some View {
        HStack(spacing: Tokens.Space.xs) {
            if showsPerson {
                Image(systemName: "person.fill")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            ForEach(Array(tools.prefix(3)), id: \.self) { tool in
                StoryAgentToolIcon(tool: tool)
            }
            if tools.count > 3 {
                Text("+\(tools.count - 3)")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

extension AgentTimeline.Participation {
    var storyParticipants: String {
        let start: String
        switch participant {
        case .both where participants.count > 1: start = "You and agents worked"
        case .agent where participants.count > 1: start = "Agents worked"
        default: start = participant.title
        }
        let names = participants.map(\.name).joined(separator: ", ")
        let waiting = AgentTimeline.orderedTools(tools.filter { $0.kind.isWait }.map(\.tool))
            .map(\.name).joined(separator: ", ")
        let people = names.isEmpty ? start : "\(start). Tools were \(names)"
        return waiting.isEmpty ? people : "\(people). Agents waiting were \(waiting)"
    }
}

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
        return ongoing ? "Since \(since)" : "Started \(since)"
    }

    var storySpoken: String {
        let limit = ranges.isEmpty && !ongoing ? "Daybook did not observe the end" : nil
        return [tool.name, storyStatus, storyTime, duration.map(Tokens.spent), limit]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

struct StoryAgentGroupCard: View {
    let group: AgentTimeline.Group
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
                    StoryAgentIcons(tools: group.tools)
                    VStack(alignment: .leading, spacing: 2.zoomed) {
                        Text(title).font(Tokens.Typography.rowTitle).lineLimit(1)
                        if group.storyPurpose != nil || caption != nil {
                            HStack(spacing: Tokens.Space.s) {
                                if let purpose = group.storyPurpose {
                                    AppPurposeLabel(purpose: purpose)
                                        .font(Tokens.Typography.caption)
                                        .padding(.horizontal, 7.zoomed)
                                        .padding(.vertical, 2.zoomed)
                                        .background(Tokens.Palette.purpose(purpose).opacity(0.14),
                                                    in: RoundedRectangle(cornerRadius: 5.zoomed))
                                }
                                if let caption {
                                    Text(caption).font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                                }
                            }
                        }
                    }
                    Spacer(minLength: Tokens.Space.s)
                    StoryRowDuration(text: group.duration.map { Tokens.preciseDuration($0) }, isOpen: isOpen)
                }
                .padding(insets)
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: StoryStyle.entryRadius))
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .accessibilityHint(isOpen ? "Fold these times" : "Show when this happened")
            .help(spoken)

            if isOpen {
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    Divider()
                    let bounds = DateInterval(start: group.start, end: group.end)
                    Grid(alignment: .leading, horizontalSpacing: Tokens.Space.s, verticalSpacing: Tokens.Space.xs) {
                        if bounds.duration > 0 {
                            GridRow {
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                                HStack {
                                    Text(Tokens.timeOfDayOnly(bounds.start))
                                    Spacer()
                                    Text(Tokens.timeOfDayOnly(bounds.end))
                                }
                                .font(Tokens.Typography.caption)
                            }
                            .accessibilityHidden(true)
                        }
                        ForEach(group.lanes) { lane in
                            GridRow {
                                HStack(spacing: Tokens.Space.xs) {
                                    StoryAgentToolIcon(tool: lane.tool)
                                    Text(lane.tool.name).lineLimit(1).help(lane.tool.name)
                                }
                                .frame(maxWidth: 120.zoomed, alignment: .leading)
                                StoryAgentTrack(bounds: bounds, ranges: lane.work, tint: StoryStyle.focus,
                                                label: { _ in lane.tool.name }, markers: lane.marks,
                                                showsWaitRanges: true)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(group.runs.filter { $0.tool == lane.tool }
                                .map(\.storySpoken).joined(separator: ". "))
                        }
                    }
                    if listsRuns {
                        ForEach(group.ranges.reversed(), id: \.start) { range in
                            HStack {
                                Text(Tokens.timeRange(range.start, range.end))
                                Spacer()
                                Text(durations: Tokens.preciseDuration(range.duration)).monospacedDigit()
                            }
                            .accessibilityElement(children: .combine)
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

    private var listsRuns: Bool { group.isCompletedCoding && group.ranges.count > 1 }

    private var caption: String? {
        guard group.whileAway else { return detail }
        return [names, detail].compactMap { $0 }.joined(separator: " · ")
    }

    private var detail: String? {
        if group.duration == nil { return "Started \(Tokens.timeOfDayOnly(group.start))" }
        if group.runs.allSatisfy({ $0.kind.isWait }) { return "Waiting for you" }
        if listsRuns { return "\(group.ranges.count) runs outside a session" }
        if group.isCompletedCoding && showsTimes { return "Outside a session" }
        return showsTimes ? nil : Tokens.timeRange(group.start, group.end)
    }

    private var title: String { group.whileAway ? "Agent session" : names }

    private var names: String {
        group.tools.count > 3 ? "\(group.tools.count) agents" : group.tools.map(\.name).joined(separator: ", ")
    }

    private var spoken: String {
        let length = group.duration.map(Tokens.spent)
        // Part of it can be from before the person left, or after they were back.
        let away = group.awayWork.reduce(0) { $0 + $1.duration }
        let isAllAway = (group.duration ?? 0) - away < 60
        let session = isAllAway ? "Agent session while you were away"
            : "Agent session, \(Tokens.spent(away)) of it while you were away"
        let summary = [group.whileAway ? session : nil,
                       group.tools.map(\.name).joined(separator: ", "), group.storyPurpose?.displayName, length, detail]
            .compactMap { $0 }.joined(separator: ", ")
        let marks = group.runs.filter { $0.kind.isWait || $0.ranges.isEmpty || $0.ongoing }.map(\.storySpoken)
        return ([summary] + marks).joined(separator: ". ")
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
                StoryAgentTrack(bounds: detail.bounds, ranges: detail.you, tint: StoryStyle.supportingInk,
                                label: { _ in "You" }, markers: [])
            }
            GridRow {
                Text("Agent")
                StoryAgentTrack(bounds: detail.bounds, ranges: detail.agent, tint: StoryStyle.focus,
                                label: agentLabel(for:), markers: markers)
            }
        }
        .font(Tokens.Typography.caption)
        .foregroundStyle(StoryStyle.supportingInk)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var markers: [AgentTimeline.Run] {
        detail.tools.filter { $0.kind.isWait || $0.duration == nil || $0.ongoing }
    }

    func agentLabel(for range: DateInterval) -> String {
        let tools = AgentTimeline.orderedTools(detail.tools.filter { tool in
            !tool.kind.isWait && tool.ranges.contains { $0.start < range.end && range.start < $0.end }
        }.map(\.tool))
        guard !tools.isEmpty else { return "Agent" }
        return tools.map { tool in
            guard range.start <= detail.bounds.start, let since = detail.startedBefore[tool],
                  detail.tools.contains(where: { $0.tool == tool && $0.start <= range.start }) else { return tool.name }
            return "\(tool.name), at work since \(Tokens.timeOfDayOnly(since))"
        }.joined(separator: tools.count > 1 && !detail.startedBefore.isEmpty ? "; " : ", ")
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

private struct StoryAgentTrack: View {
    let bounds: DateInterval
    let ranges: [DateInterval]
    let tint: Color
    let label: (DateInterval) -> String
    let markers: [AgentTimeline.Run]
    var showsWaitRanges = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let markerSize = 12.zoomed
            ZStack(alignment: .leading) {
                Capsule().fill(StoryStyle.emptyMark).frame(height: 3.zoomed)
                ForEach(ranges, id: \.start) { range in
                    let start = x(range.start, width: width)
                    let length = max(1.zoomed, x(range.end, width: width) - start)
                    let name = label(range)
                    let time = Tokens.timeRange(range.start, range.end)
                    Capsule()
                        .fill(tint)
                        .frame(width: min(width, length), height: 4.zoomed)
                        .frame(height: 15.zoomed)
                        .contentShape(Rectangle())
                        .timingTip(name, time)
                        .offset(x: min(start, max(0, width - length)))
                }
                if showsWaitRanges {
                    ForEach(markers.filter { $0.kind.isWait }) { wait in
                        ForEach(wait.ranges, id: \.start) { range in
                            let start = x(range.start, width: width)
                            let length = x(range.end, width: width) - start
                            Capsule()
                                .strokeBorder(StoryStyle.supportingInk,
                                              style: StrokeStyle(lineWidth: 1, dash: [2.zoomed, 2.zoomed]))
                                .frame(width: length, height: 6.zoomed)
                                .frame(height: 15.zoomed)
                                .contentShape(Rectangle())
                                .timingTip(wait.tool.name, wait.storySpoken)
                                .offset(x: start)
                        }
                    }
                }
                ForEach(markers) { run in
                    Image(systemName: run.kind.isWait ? "pause.circle.fill"
                          : run.ongoing ? "circle.dotted" : "diamond")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(width: markerSize, height: 15.zoomed)
                        .background(StoryStyle.card)
                        .contentShape(Rectangle())
                        .timingTip(run.tool.name, run.storySpoken)
                        .offset(x: max(0, min(width - markerSize, x(run.start, width: width) - markerSize / 2)))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 15.zoomed)
    }

    private func x(_ date: Date, width: CGFloat) -> CGFloat {
        guard bounds.duration > 0 else { return 0 }
        let share = date.timeIntervalSince(bounds.start) / bounds.duration
        return width * CGFloat(min(1, max(0, share)))
    }

}
