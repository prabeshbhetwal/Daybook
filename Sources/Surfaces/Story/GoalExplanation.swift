import SwiftUI

/// A single calculation, opened from the goal card.
struct GoalExplanation: View {
    @ObservedObject var store: SessionStore
    let reading: GoalReading
    let onSelectSession: () -> Void
    @Environment(\.openSessionReport) private var openReport

    var body: some View {
        let totals = reading.totals
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Text("What counted?")
                    .font(Tokens.Typography.heading)
                    .accessibilityAddTraits(.isHeader)
                amount("In focus sessions", totals.logged)
                if reading.hasUsageArchive {
                    if totals.logged > 0 {
                        TimingBar(segments: [
                            .init("Your active time", totals.personal, StoryStyle.focus),
                            .init("Additional agent credit", totals.additionalAgent, StoryStyle.action),
                            .init("Outside the goal", totals.excluded, StoryStyle.line)
                        ], height: 6.zoomed)
                        .accessibilityHidden(true)
                    }
                    amount("Your active time", totals.personal)
                    if totals.additionalAgent > 0 { amount("Additional agent credit", totals.additionalAgent) }
                    if totals.excluded > 0 { amount("Outside the goal", totals.excluded) }
                    Divider()
                    amount("Counted towards goal", totals.personal + totals.additionalAgent)
                    Text("Shared minutes count once. Credit depends on recorded app use and your agent time rule.")
                        .foregroundStyle(StoryStyle.supportingInk)
                    if reading.hasOverlap {
                        Text("Sessions overlap. The goal counts each moment once.")
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                } else {
                    Text("App records are unavailable. Daybook cannot verify goal credit.")
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                ForEach(reading.sources) { source in sourceButton(source) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(Tokens.Space.l)
        }
        .font(Tokens.Typography.body)
        .frame(width: 340.zoomed, height: 330.zoomed)
    }

    private func sourceButton(_ source: GoalSource) -> some View {
        let session = source.session
        let title = session.workType.sessionTitle(named: session.name)
        let range = session.isRunning ? "\(Tokens.timeOfDay(session.start)) · In progress"
                                     : Tokens.timeRange(session.start, session.end)
        let credit = reading.hasUsageArchive
            ? "\(GoalAttribution.duration(source.credited)) credited" : "Credit unavailable"
        return Button {
            if let current = store.liveReportSession(matching: session), current.id == session.id {
                onSelectSession()
                openReport?(current)
            }
        } label: {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text(title).font(Tokens.Typography.label)
                Text(durations: "\(range) · \(GoalAttribution.duration(session.worked)) logged · \(credit)")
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
        .accessibilityLabel(DurationText.spoken(in: "\(title), \(range), \(GoalAttribution.duration(session.worked)) logged, \(credit). " + agentDetail(session)))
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
