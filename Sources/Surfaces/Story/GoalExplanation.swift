import SwiftUI

struct GoalExplanation: View {
    @ObservedObject var store: SessionStore
    let day: Date
    var overview: StoryDayProjection? = nil
    var facts: [String] = []
    @Environment(\.openSessionReport) private var openReport
    @State private var expanded = false
    @StateObject private var cache = ReadingCache()

    private struct Key: Equatable {
        let revision: SessionStore.EvidenceRevision
        let minute: Int
        let live: SessionStore.LiveSessionKey
        let name: String
        let policy: AgentGoalRule
        let zone: TimeZone
    }

    /// The parent identifies each disclosure by local day. Reading this
    /// cache has no published side effects during SwiftUI layout.
    @MainActor private final class ReadingCache: ObservableObject {
        private var key: Key?
        private var last: GoalReading?

        func reading(store: SessionStore, day: Date) -> GoalReading? {
            let next = Key(revision: store.evidenceRevision, minute: store.liveMinuteTick,
                           live: store.liveSessionKey, name: store.engine.sessionName,
                           policy: store.engine.store.agentGoalRule, zone: .current)
            if key != next {
                last = store.goalReading(on: day)
                key = next
            }
            return last
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            if let overview {
                Button {
                    expanded.toggle()
                } label: {
                    FocusDayHeader(day: overview, facts: facts, expanded: expanded)
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: StoryStyle.tileRadius))
                .help("Show or hide the focus calculation and individual sessions")
                .accessibilityHint("Show or hide the calculation and individual sessions")
            } else {
                Button { expanded.toggle() } label: {
                    Label("What counted?", systemImage: expanded ? "chevron.down" : "chevron.right")
                        .font(Tokens.Typography.label)
                        .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTargetSize, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            }
            if expanded, let reading = cache.reading(store: store, day: day) {
                let totals = reading.totals
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    amount("In focus sessions", totals.logged)
                    amount("Your active time", totals.personal)
                    if totals.additionalAgent > 0 { amount("Additional agent credit", totals.additionalAgent) }
                    amount("Counted towards goal", totals.personal + totals.additionalAgent)
                    if totals.excluded > 0 { amount("Outside the goal", totals.excluded) }
                    Text(reading.hasUsageArchive
                         ? "Shared minutes count once. Missing app activity and agent time outside your chosen rule can reduce credit."
                         : "App records are unavailable. Daybook cannot verify goal credit.")
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(StoryStyle.supportingInk)
                    if reading.hasOverlap {
                        Text("Sessions overlap. The goal counts each moment once.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(reading.sources) { source in sourceButton(source) }
                }
            }
        }
        .font(Tokens.Typography.body)
    }

    private func sourceButton(_ source: GoalSource) -> some View {
        let session = source.session
        let title = session.workType.sessionTitle(named: session.name)
        let range = session.isRunning ? "\(Tokens.timeOfDay(session.start)) · In progress"
                                     : Tokens.timeRange(session.start, session.end)
        let value = GoalAttribution.duration(source.credited)
        return Button {
            if let current = store.liveReportSession(matching: session), current.id == session.id {
                openReport?(current)
            }
        } label: {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text(title).font(Tokens.Typography.label)
                Text(durations: "\(range) · \(GoalAttribution.duration(session.worked)) logged · \(value) credited")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                if session.agent > 0 {
                    Text(durations: agentDetail(session))
                        .foregroundStyle(StoryStyle.supportingInk)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTargetSize, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
        .disabled(openReport == nil)
        .accessibilityLabel(DurationText.spoken(in: "\(title), \(range), \(GoalAttribution.duration(session.worked)) logged, \(value) credited. " + agentDetail(session)))
        .accessibilityHint("Open the session report")
        .help("Open the session report for \(title)")
    }

    private func agentDetail(_ session: DaySession) -> String {
        guard session.agent > 0 else { return "" }
        let together = min(session.agent, session.together)
        return "\(GoalAttribution.duration(together)) together · \(GoalAttribution.duration(session.agent - together)) agent only"
    }

    private func amount(_ label: String, _ seconds: TimeInterval) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Tokens.Space.xs)
            Text(durations: GoalAttribution.duration(seconds)).monospacedDigit().fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}
