import SwiftUI

struct AgentHistoryBreakdowns: View {
    let chart: AgentHistoryChart
    let projects: [AgentHistoryProject]
    let waits: [AgentHistoryToolWaits]
    let returning: AgentHistoryReturnSummary
    let now: Date
    let calendar: Calendar

    var body: some View {
        if !chart.tools.isEmpty || !projects.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Tokens.Space.m) {
                    if !chart.tools.isEmpty { tools.frame(minWidth: 270.zoomed) }
                    if !projects.isEmpty { projectBars.frame(minWidth: 270.zoomed) }
                }
                VStack(alignment: .leading, spacing: Tokens.Space.m) {
                    if !chart.tools.isEmpty { tools }
                    if !projects.isEmpty { projectBars }
                }
            }
        }
        if let anchor = returning.anchor, let returnedAt = anchor.returnedAt,
           returning.lane.totalSeconds > 0 || returning.adapter.confirmedWorkingSeconds > 0
            || returning.outstandingWaitCount > 0 {
            returnFacts(anchor, returnedAt: returnedAt)
        }
    }

    private var tools: some View {
        let peak = chart.tools.first?.total ?? 1
        return VStack(alignment: .leading, spacing: Tokens.Space.s) {
            heading("By tool")
            ForEach(chart.tools) { tool in
                bar(tool.title, total: tool.total, work: tool.work, peak: peak, detail: toolDetail(tool))
            }
            HStack(spacing: Tokens.Space.m) {
                Label("Work", systemImage: "rectangle.fill").foregroundStyle(StoryStyle.action)
                Label("Wait", systemImage: "rectangle.dashed").foregroundStyle(StoryStyle.attentionInk)
            }
            .font(Tokens.Typography.caption)
        }
        .railCard()
    }

    private func toolDetail(_ tool: AgentHistoryChart.Tool) -> String {
        var parts = [tool.title, "\(AgentHistory.durationPhrase(tool.work)) working",
                     "\(AgentHistory.durationPhrase(tool.wait)) confirmed waiting"]
        let toolWaits = waits.filter { $0.adapterID == tool.id }
        let open = toolWaits.reduce(0) { $0 + $1.outstandingCount }
        if open > 0 { parts.append("\(open) still waiting") }
        if toolWaits.contains(where: { $0.uncertainSeconds > 0 }) { parts.append("Some waits have an unknown end") }
        return parts.joined(separator: ", ")
    }

    private var projectBars: some View {
        let peak = projects.first?.seconds ?? 1
        return VStack(alignment: .leading, spacing: Tokens.Space.s) {
            heading("By project")
            ForEach(projects) { project in
                let detail = "\(project.name), \(AgentHistory.durationPhrase(project.seconds)) work"
                bar(project.name, total: project.seconds, work: project.seconds, peak: peak, detail: detail)
            }
        }
        .railCard()
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(Tokens.Typography.heading).accessibilityAddTraits(.isHeader)
    }

    private func bar(_ title: String, total: TimeInterval, work: TimeInterval, peak: TimeInterval,
                     detail: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.s) {
                Text(title).font(Tokens.Typography.label)
                Spacer(minLength: 0)
                Text(durations: AgentHistory.durationPhrase(total))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            GeometryReader { geometry in
                let unit = geometry.size.width / max(peak, 1)
                HStack(spacing: 0) {
                    if work > 0 {
                        RoundedRectangle(cornerRadius: Tokens.Radius.bar)
                            .fill(StoryStyle.action)
                            .frame(width: unit * work)
                    }
                    if total > work {
                        RoundedRectangle(cornerRadius: Tokens.Radius.bar)
                            .strokeBorder(StoryStyle.attentionInk,
                                style: StrokeStyle(lineWidth: 1.zoomed, dash: [3.zoomed, 2.zoomed]))
                            .frame(width: unit * (total - work))
                    }
                }
            }
            .frame(height: 8.zoomed)
        }
        .contentShape(Rectangle())
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DurationText.spoken(in: detail))
    }

    private func returnFacts(_ anchor: AgentHistoryAwayAnchor, returnedAt: Date) -> some View {
        let back = DateFormats.datedClockTime(returnedAt, now: now, calendar: calendar)
        return VStack(alignment: .leading, spacing: Tokens.Space.s) {
            heading("Since you stepped away")
            Text("Back \(back)")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .help(AgentHistory.awayTitle(anchor.kind))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Tokens.Space.l) { returnFigures }
                VStack(alignment: .leading, spacing: Tokens.Space.s) { returnFigures }
            }
            if !returning.unknownNotes.isEmpty {
                InfoMark(title: "Return summary", entries: returning.unknownNotes.map { HelpEntry("Coverage", $0) })
            }
        }
        .railCard()
    }

    @ViewBuilder private var returnFigures: some View {
        if returning.adapter.confirmedWorkingSeconds > 0 {
            Text(durations: "\(AgentHistory.durationPhrase(returning.adapter.confirmedWorkingSeconds)) connected-tool work")
                .font(Tokens.Typography.label)
        }
        if returning.lane.totalSeconds > 0 {
            Text(durations: "\(AgentHistory.durationPhrase(returning.lane.totalSeconds)) agent time in sessions")
                .font(Tokens.Typography.label)
        }
        if returning.outstandingWaitCount > 0 {
            Text("\(returning.outstandingWaitCount) still waiting").font(Tokens.Typography.label)
        }
    }
}
