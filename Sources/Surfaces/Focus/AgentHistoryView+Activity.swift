import SwiftUI

extension AgentHistoryView {
    private struct ActivityDay: Identifiable {
        let date: Date
        let rows: [AgentHistoryRow]
        var id: Date { date }
    }

    func activityList(_ snapshot: AgentHistorySnapshot) -> some View {
        DisclosureGroup(isExpanded: $historyOpen) {
            if historyOpen {
                let rows = snapshot.rows + snapshot.olderRows
                let calendar = store.periodCalendar
                let groups = Dictionary(grouping: rows) { calendar.startOfDay(for: $0.start) }
                let days = groups.map { ActivityDay(date: $0.key, rows: $0.value) }
                    .sorted { $0.date > $1.date }
                LazyVStack(alignment: .leading, spacing: Tokens.Space.m) {
                    ForEach(days) { day in
                        VStack(alignment: .leading, spacing: Tokens.Space.s) {
                            Text(Tokens.dayLabel(day.date))
                                .font(Tokens.Typography.heading)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(day.rows) { row in
                                activityRow(row, calendar: calendar)
                            }
                        }
                    }
                }
                .padding(.top, Tokens.Space.m)
            }
        } label: {
            Text("Recorded activity")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
        }
        .railCard()
    }

    private func activityRow(_ row: AgentHistoryRow, calendar: Calendar) -> some View {
        let start = DateFormats.clockTime(row.start, in: calendar.timeZone)
        let when = row.evidence == .unknown ? start
            : DateFormats.clockRange(row.start, row.end, in: calendar.timeZone)
        return HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
            Text(when)
                .font(Tokens.Typography.body.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
            Text(row.title).font(Tokens.Typography.rowTitle)
            Spacer(minLength: 0)
            Text(durations: row.detail)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
        }
        .accessibilityElement(children: .combine)
    }

    var attentionSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Needs your attention")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            ForEach(store.agentAttentionItems) { item in
                HStack(spacing: Tokens.Space.s) {
                    Image(systemName: "pause.circle").foregroundStyle(StoryStyle.attentionInk)
                        .accessibilityHidden(true)
                    Text("\(AgentHistoryChart.toolTitle(item.adapterID)) · \(item.primaryWaitKind.displayName)")
                        .font(Tokens.Typography.rowTitle)
                    Spacer(minLength: 0)
                    if let link = AgentAttentionPresentation.verifiedSessionLink(for: item) {
                        Button("Open Session…") { pendingLink = link }
                            .buttonStyle(StoryLinkStyle())
                            .accessibilityHint("Asks before opening \(link.destination)")
                    }
                }
            }
        }
        .railCard()
    }
}
