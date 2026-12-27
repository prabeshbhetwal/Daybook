import AppKit
import SwiftUI

/// Standalone scrollable Agent history sheet content. The coordinator wires
/// presentation; this view only reads `SessionStore`.
struct AgentHistoryView: View {
    @ObservedObject var store: SessionStore
    @State private var scope: AgentHistoryScope = .today
    @State private var pendingLinkConfirmation: AgentAttentionPresentation.VerifiedSessionLink?
    @FocusState private var scopeFocused: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettingsSection) private var openSettingsSection

    var body: some View {
        let _ = store.liveMinuteTick
        let snapshot = store.agentHistory(scope: scope)
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.l) {
                header
                attentionSection
                if let snapshot {
                    returnSection(snapshot.returning)
                    totalsSection(snapshot)
                    waitsSection(snapshot)
                    historySection(snapshot)
                    limitationsSection(snapshot.limitations)
                } else {
                    Text("Agent history is unavailable for this period.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
            }
            .padding(Tokens.Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(StoryStyle.canvas)
        .zoomRoot()
        .confirmationDialog(
            "Open \(pendingLinkConfirmation?.destination ?? "link")?",
            isPresented: Binding(
                get: { pendingLinkConfirmation != nil },
                set: { if !$0 { pendingLinkConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pending = pendingLinkConfirmation {
                Button("Open \(pending.destination)") {
                    pendingLinkConfirmation = nil
                    if let url = pending.confirmedURL(in: store.agentAttentionItems) {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingLinkConfirmation = nil
            }
        } message: {
            if let pending = pendingLinkConfirmation {
                Text("This custom adapter link opens \(pending.destination).\n\(pending.url.absoluteString)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent history")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            // The sheet's own bar says Agent History; a second title under it
            // was the same words twice.
            Picker("Period", selection: $scope) {
                ForEach(AgentHistoryScope.allCases, id: \.self) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .focused($scopeFocused)
            .accessibilityLabel("Agent history period")
            .accessibilityHint("Shows today, this week, last week or the last 90 days")
        }
    }

    /// Live attention without the menu-bar card's wait footnote, which prints
    /// exact lengths for uncertain ends and names every unknown end a disconnect.
    @ViewBuilder
    private var attentionSection: some View {
        if store.hasAgentActivitySurfaceContent {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                if !store.agentAttentionItems.isEmpty {
                    Text("Needs your attention")
                        .font(Tokens.Typography.heading)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(store.agentAttentionItems) { item in
                        attentionRow(item)
                    }
                }
                if let working = AgentAttentionPresentation.workingSummary(store.agentWorkingItems) {
                    Text(working)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Agents waiting or working")
        }
    }

    private func attentionRow(_ item: AgentAttentionItem) -> some View {
        let title = AgentAttentionPresentation.title(for: item)
        let detail = AgentAttentionPresentation.detail(for: item, now: store.now())
        let badge = AgentAttentionPresentation.adapterBadge(for: item)
        let verifiedLink = AgentAttentionPresentation.verifiedSessionLink(for: item)
        let spokenBadge = badge.map { ". \($0)" } ?? ""
        return HStack(alignment: .top, spacing: Tokens.Space.s) {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
                    Text(title)
                        .font(Tokens.Typography.rowTitle)
                        .lineLimit(2)
                    if let badge {
                        customAdapterBadge(badge)
                    }
                }
                Text(durations: detail)
                    .font(Tokens.Typography.body.monospacedDigit())
                    .foregroundStyle(StoryStyle.attentionInk)
                if item.pendingCount > 1 {
                    Text("\(item.pendingCount) waits in this session")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                if let verified = verifiedLink {
                    Text(verified.destination)
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(verified.url.absoluteString)
                }
            }
            Spacer(minLength: Tokens.Space.xs)
            if let verified = verifiedLink {
                Button(verified.label) {
                    pendingLinkConfirmation = verified
                }
                .buttonStyle(StoryLinkStyle())
                .help("Open \(verified.destination) (\(verified.url.absoluteString))")
                .accessibilityHint("Asks before opening \(verified.destination) for \(item.providerDisplayName)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DurationText.spoken(in: "\(title)\(spokenBadge). \(detail)"))
    }

    private func returnSection(_ summary: AgentHistoryReturnSummary) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text(AgentHistory.returnHeadline(summary))
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            if let anchor = summary.anchor {
                Text(returnDetail(anchor))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                laneFigures(summary.lane)
                adapterFigures(summary.adapter)
                if summary.outstandingWaitCount > 0 {
                    Text(outstandingPhrase(summary.outstandingWaitCount))
                        .font(Tokens.Typography.body)
                }
            }
            // With no departure recorded the notes say so, once.
            ForEach(summary.unknownNotes, id: \.self) { note in
                Text(note)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Tokens.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.well, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested))
        .accessibilityElement(children: .contain)
    }

    private func totalsSection(_ snapshot: AgentHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text(snapshot.scope.title)
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            splitLine(snapshot.split)
            laneFigures(snapshot.lane)
            adapterFigures(snapshot.adapter)
            projectFigures(snapshot.projects)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(snapshot.scope.title) agent totals")
    }

    /// The whole period, whether or not a session was running.
    @ViewBuilder
    private func splitLine(_ split: AgentHistorySplit?) -> some View {
        if let split, let line = Tokens.laneSplit(
            worked: split.youSeconds + split.agentSeconds - split.togetherSeconds,
            agent: split.agentSeconds, together: split.togetherSeconds) {
            Text(line)
                .font(Tokens.Typography.rowTitle.monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(DurationText.spoken(in: line))
            Text("Your time in apps beside agent time, with or without a session.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func projectFigures(_ projects: [AgentHistoryProject]) -> some View {
        if !projects.isEmpty {
            Text("Connected tools, by project")
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.supportingInk)
            ForEach(projects) { project in
                figureRow(project.name, project.seconds, evidence: nil)
            }
        }
    }

    @ViewBuilder
    private func laneFigures(_ lane: AgentHistoryLaneTotals) -> some View {
        if lane.recorded {
            // The names say how each was known; an evidence word said it twice.
            figureRow("Seen working", lane.observedSeconds, evidence: nil)
            figureRow("Handed off", lane.declaredSeconds, evidence: nil)
            figureRow("Agent time in sessions", lane.totalSeconds, evidence: nil)
            if lane.overlapSeconds > 0 {
                let overlap = AgentHistory.durationPhrase(lane.overlapSeconds)
                Text("At once with your work: \(overlap). Counted once.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(DurationText.spoken(in: "At once with your work: \(overlap). Counted once."))
            }
        } else {
            Text("No agent time was recorded in sessions for this period.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
        }
    }

    @ViewBuilder
    private func adapterFigures(_ adapter: AgentHistoryAdapterTotals) -> some View {
        if adapter.confirmedWorkingSeconds > 0 {
            figureRow("Connected tools working", adapter.confirmedWorkingSeconds, evidence: .observed)
        }
        if adapter.uncertainWorkingSeconds > 0 {
            unknownFigureRow("Connected tools working, end unknown")
        }
        if adapter.confirmedWaitSeconds > 0 {
            figureRow("Confirmed waits", adapter.confirmedWaitSeconds, evidence: .observed)
        }
        if adapter.uncertainWaitSeconds > 0 {
            unknownFigureRow("Waits with an unknown end")
        }
    }

    private func waitsSection(_ snapshot: AgentHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Waits")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            if snapshot.waitsByTool.isEmpty {
                Text(snapshot.adaptersEnabled
                     ? "No agent waited for you in this period."
                     : "Connect an AI coding tool to see when it works and when it waits for you.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                #if !MAS_BUILD
                if !snapshot.adaptersEnabled {
                    Button("Connect AI Coding Tools…") {
                        if let openSettingsSection { openSettingsSection(.aiAgents) }
                        else { SettingsWindow.open(openWindow) }
                    }
                    .buttonStyle(StoryLinkStyle())
                    .help("Open Settings › AI & Agents to connect a tool")
                }
                #endif
            } else {
                ForEach(snapshot.waitsByTool) { tool in
                    toolWaitRow(tool)
                }
                ForEach(snapshot.waits.filter(\.outstanding)) { wait in
                    outstandingWaitRow(wait)
                }
            }
        }
    }

    private func historySection(_ snapshot: AgentHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("History")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            if snapshot.rows.isEmpty {
                Text("Nothing recorded in this period.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            } else {
                ForEach(snapshot.rows) { row in
                    historyRow(row)
                }
                if snapshot.rowCount > snapshot.rows.count {
                    Text("Showing the latest \(snapshot.rows.count) of \(snapshot.rowCount).")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
            }
        }
    }

    private func limitationsSection(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(lines.joined(separator: " "))
    }

    private func figureRow(_ label: String, _ seconds: TimeInterval, evidence: AgentHistoryEvidence?) -> some View {
        let value = AgentHistory.durationPhrase(seconds)
        return HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            Text(label)
                .font(Tokens.Typography.rowTitle)
            Spacer(minLength: Tokens.Space.s)
            Text(value)
                .font(Tokens.Typography.rowTitle.monospacedDigit())
            if let evidence {
                Text(AgentHistory.evidenceLabel(evidence))
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(figureAccessibility(label, value, evidence))
    }

    private func unknownFigureRow(_ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            Text(label)
                .font(Tokens.Typography.rowTitle)
            Spacer(minLength: Tokens.Space.s)
            Text("Unknown")
                .font(Tokens.Typography.rowTitle)
            Text(AgentHistory.evidenceLabel(.unknown))
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), Unknown")
    }

    private func toolWaitRow(_ tool: AgentHistoryToolWaits) -> some View {
        let spokenBadge = tool.isCustomAdapter ? ". Custom tool" : ""
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
                Text(tool.toolName)
                    .font(Tokens.Typography.rowTitle)
                if tool.isCustomAdapter {
                    customAdapterBadge("Custom tool")
                }
            }
            Text(toolWaitDetail(tool))
                .font(Tokens.Typography.body.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DurationText.spoken(in: "\(tool.toolName)\(spokenBadge). \(toolWaitDetail(tool))"))
    }

    private func outstandingWaitRow(_ wait: AgentHistoryWaitRow) -> some View {
        let item = wait.attentionItem(in: store.agentAttentionItems)
        let verifiedLink = item.flatMap { AgentAttentionPresentation.verifiedSessionLink(for: $0) }
        let spokenBadge = wait.isCustomAdapter ? ". Custom tool" : ""
        return HStack(alignment: .top, spacing: Tokens.Space.s) {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
                    Text(waitTitle(wait))
                        .font(Tokens.Typography.rowTitle)
                        .lineLimit(2)
                    if wait.isCustomAdapter {
                        customAdapterBadge("Custom tool")
                    }
                }
                Text(durations: outstandingWaitDetail(wait))
                    .font(Tokens.Typography.body.monospacedDigit())
                    .foregroundStyle(StoryStyle.attentionInk)
                if let verified = verifiedLink {
                    Text(verified.destination)
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(verified.url.absoluteString)
                }
            }
            Spacer(minLength: Tokens.Space.xs)
            if let item, let verified = verifiedLink {
                Button(verified.label) {
                    pendingLinkConfirmation = verified
                }
                .buttonStyle(StoryLinkStyle())
                .help("Open \(verified.destination) (\(verified.url.absoluteString))")
                .accessibilityHint("Asks before opening \(verified.destination) for \(item.providerDisplayName)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DurationText.spoken(in: "\(waitTitle(wait))\(spokenBadge). \(outstandingWaitDetail(wait))"))
    }

    private func historyRow(_ row: AgentHistoryRow) -> some View {
        let when = AgentHistory.chronology(row, now: store.now(), calendar: store.periodCalendar)
        let spokenBadge = row.isCustomAdapter ? ". Custom tool" : ""
        return HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
                    Text(row.title)
                        .font(Tokens.Typography.rowTitle)
                    if row.isCustomAdapter {
                        customAdapterBadge("Custom tool")
                    }
                }
                Text(when)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                Text(row.detail)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            Spacer(minLength: Tokens.Space.s)
            Text(AgentHistory.evidenceLabel(row.evidence))
                .font(Tokens.Typography.caption)
                .foregroundStyle(row.evidence == .unknown ? StoryStyle.attentionInk : StoryStyle.supportingInk)
        }
        .padding(.vertical, Tokens.Space.xs)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DurationText.spoken(in: "\(row.title)\(spokenBadge). \(when). \(row.detail). \(AgentHistory.evidenceLabel(row.evidence))"))
    }

    private func customAdapterBadge(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Typography.pill)
            .foregroundStyle(StoryStyle.supportingInk)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Tokens.Space.xs)
            .padding(.vertical, 2.zoomed)
            .background(Tokens.Colour.elevated, in: Capsule())
            .overlay(Capsule().strokeBorder(StoryStyle.line))
            .accessibilityLabel("Source: \(text)")
    }

    private func returnDetail(_ anchor: AgentHistoryAwayAnchor) -> String {
        let now = store.now()
        let started = DateFormats.datedClockTime(anchor.at, now: now, calendar: store.periodCalendar)
        if let returned = anchor.returnedAt {
            return "\(AgentHistory.awayTitle(anchor.kind)) at \(started), back at \(DateFormats.datedClockTime(returned, now: now, calendar: store.periodCalendar))."
        }
        return "\(AgentHistory.awayTitle(anchor.kind)) at \(started)."
    }

    private func outstandingPhrase(_ count: Int) -> String {
        count == 1 ? "1 wait still needs you." : "\(count) waits still need you."
    }

    private func toolWaitDetail(_ tool: AgentHistoryToolWaits) -> String {
        var parts: [String] = []
        if tool.outstandingCount > 0 {
            parts.append(tool.outstandingCount == 1 ? "1 outstanding" : "\(tool.outstandingCount) outstanding")
        }
        if tool.confirmedSeconds > 0 {
            parts.append("confirmed \(AgentHistory.durationPhrase(tool.confirmedSeconds))")
        }
        if tool.uncertainSeconds > 0 {
            parts.append("end unknown")
        }
        return parts.joined(separator: " · ")
    }

    private func waitTitle(_ wait: AgentHistoryWaitRow) -> String {
        if let workspace = wait.workspaceName, !workspace.isEmpty {
            return "\(wait.toolName) · \(workspace)"
        }
        return wait.toolName
    }

    private func outstandingWaitDetail(_ wait: AgentHistoryWaitRow) -> String {
        var parts = [wait.kindLabel]
        if let elapsed = wait.durationSeconds, elapsed > 0 {
            parts.append(AgentHistory.durationPhrase(elapsed))
        } else {
            parts.append("just now")
        }
        if wait.pendingCount > 1 {
            parts.append("\(wait.pendingCount) pending")
        }
        return parts.joined(separator: " · ")
    }

    private func figureAccessibility(_ label: String, _ value: String, _ evidence: AgentHistoryEvidence?) -> String {
        let spoken = DurationText.spoken(in: value)
        if let evidence {
            return "\(label), \(spoken), \(AgentHistory.evidenceLabel(evidence))"
        }
        return "\(label), \(spoken)"
    }
}
