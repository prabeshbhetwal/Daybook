import AppKit
import SwiftUI

struct AgentHistoryView: View {
    @ObservedObject var store: SessionStore
    @Binding var scope: AgentHistoryScope
    let openSettings: () -> Void
    @State var historyOpen = false
    @State var pendingLink: WaitingAgentTarget.VerifiedCustomLink?

    var body: some View {
        let _ = store.liveMinuteTick
        let snapshot = store.agentHistory(scope: scope)
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.l) {
                header
                if let snapshot, let chart = snapshot.chart, chart.hasAgentEvidence {
                    AgentHistoryPicture(chart: chart, scope: scope, calendar: store.periodCalendar)
                        .id(scope)
                    AgentHistoryBreakdowns(chart: chart, projects: snapshot.projects, waits: snapshot.waitsByTool,
                                           returning: snapshot.returning, now: store.now(),
                                           calendar: store.periodCalendar)
                    if !store.agentAttentionItems.isEmpty, scope != .lastWeek { attentionSection }
                    if snapshot.rowCount > 0 { activityList(snapshot) }
                } else {
                    emptyState(tracking: snapshot?.adaptersEnabled == true)
                }
            }
            .padding(Tokens.Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog(
            "Open \(pendingLink?.destination ?? "link")?",
            isPresented: Binding(
                get: { pendingLink != nil },
                set: { if !$0 { pendingLink = nil } }
            ), titleVisibility: .visible
        ) {
            if let pending = pendingLink {
                Button("Open \(pending.destination)") {
                    pendingLink = nil
                    _ = store.confirmOpenWaitingAgentLink(pending)
                }
            }
            Button("Cancel", role: .cancel) { pendingLink = nil }
        } message: {
            if let pending = pendingLink {
                Text("This custom adapter link opens \(pending.destination).\n\(pending.url.absoluteString)")
            }
        }
    }

    private var header: some View {
        HStack(spacing: Tokens.Space.m) {
            Text("Agents")
                .font(Tokens.Typography.title)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Tokens.Space.s)
            HistorySegmentedPicker(label: "Agent history period", options: AgentHistoryScope.allCases,
                                   selection: $scope, title: { $0.title })
        }
    }

    private func emptyState(tracking: Bool) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Label("No agent activity recorded in this period", systemImage: "point.3.connected.trianglepath.dotted")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            if !tracking {
                Text("Connect a coding tool to see when agents work alongside you and when they wait for you.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                #if !MAS_BUILD
                Button("Connect Coding Tools…", action: openSettings)
                    .buttonStyle(StoryLinkStyle())
                #endif
            }
        }
        .railCard()
    }
}
