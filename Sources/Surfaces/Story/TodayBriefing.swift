import SwiftUI

/// A factual briefing is available with or without a language model.
/// Only the person opening this disclosure requests the history lookup.
struct TodayBriefing: View {
    @ObservedObject var store: SessionStore
    let open: (StorySheetKind) -> Void
    @State private var expanded = false

    var body: some View {
        StoryDisclosure(title: "Today’s briefing", isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: Tokens.Space.m) {
                    if store.goal.goal > 0 {
                        Text(durations: "Focus goal · \(Tokens.preciseDuration(store.goal.goal))")
                            .font(Tokens.Typography.label)
                    } else {
                        Text("No focus goal set for today.")
                    }
                    if let offer = store.focusNextStep {
                        PreviousWork(store: store, offer: offer).id(offer.source.id)
                    }
                    let waiting = store.agentAttentionItems.count
                    if waiting > 0 {
                        Button(waiting == 1 ? "Review one agent request" : "Review \(waiting) agent requests") {
                            open(.agents)
                        }
                        .buttonStyle(StoryLinkStyle())
                    }
                    if let window = store.workPatternsSnapshot().windows.strongest {
                        Text(durations: window.sentence)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("See evidence and try a focus window") { open(.patterns) }
                            .buttonStyle(StoryLinkStyle())
                            .foregroundStyle(StoryStyle.action)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("A focus window will appear when there’s enough recorded history to compare.")
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(Tokens.Typography.body)
            }
        }
        .onChange(of: store.isToday) { expanded = false }
    }
}

private struct PreviousWork: View {
    @ObservedObject var store: SessionStore
    let offer: FocusNextStep
    @Environment(\.openSessionReport) private var openReport
    @State private var previous: DaySession?
    @State private var apps: [String] = []

    var body: some View {
        let record = offer.source
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(verbatim: record.workType.sessionTitle(named: record.name))
                .font(Tokens.Typography.label)
            Text(verbatim: offer.step.text).privacySensitive()
            if !apps.isEmpty {
                Text(verbatim: apps.joined(separator: " · "))
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            if let note = store.sessionMetadata(for: record.id)?.note {
                Text(verbatim: note).lineLimit(3).privacySensitive()
            }
            if let previous, let openReport {
                Button("View previous session") {
                    if let session = store.liveReportSession(matching: previous),
                       session.recordIDs.contains(record.id) {
                        openReport(session)
                    }
                }
                .buttonStyle(StoryLinkStyle())
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: store.evidenceRevision) {
            let day = store.storyDayProjection(on: max(record.start, record.end.addingTimeInterval(-0.001)))
            let found = day.sessions.compactMap { item -> DaySession? in
                guard case .session(let session) = item,
                      session.recordIDs.contains(record.id) else { return nil }
                return session
            }.first
            previous = found
            apps = found.flatMap { day.detail(for: $0) }?.apps.prefix(3).map(\.appName) ?? []
        }
    }
}
