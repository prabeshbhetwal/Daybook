import SwiftUI

/// Observes the live clock locally so goal completion can update during the
/// minute without asking the rest of the rail to redraw on its behalf.
struct FocusGoalControl: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var clock: SessionClockModel
    @StateObject private var snapshot = DailyProgressSnapshot()
    @State private var goalDetailsOpen = false
    let day: Date
    let target: TimeInterval
    let dayLabel: String

    init(store: SessionStore, day: Date, target: TimeInterval, dayLabel: String) {
        self.store = store
        self.clock = store.clock
        self.day = day
        self.target = target
        self.dayLabel = dayLabel
    }

    var body: some View {
        if let progress = snapshot.reading(store: store, day: day, target: target,
                                           includeSources: goalDetailsOpen) {
            goalProgressButton(progress)
                .onChange(of: Calendar.current.startOfDay(for: day)) { goalDetailsOpen = false }
        }
    }

    private func goalProgressButton(_ progress: DailyProgressSnapshot.Reading) -> some View {
        let hasEvidence = progress.detail.hasUsageArchive
        let counted = progress.counted > 0 && progress.counted < 60
            ? "<1m" : Tokens.duration(progress.counted)
        let visibleAmount = hasEvidence ? counted : "Progress unavailable"
        let target = "counted towards \(Tokens.duration(progress.target)) goal"
        let spokenCounted = progress.counted > 0 && progress.counted < 60
            ? "Less than one minute" : Tokens.spent(progress.counted)
        return Button { goalDetailsOpen.toggle() } label: {
            HStack(spacing: Tokens.Space.m) {
                if hasEvidence {
                    GoalRing(progress: progress.share, diameter: 54.zoomed,
                             lineWidth: 5.zoomed, isMet: progress.isMet)
                        .accessibilityHidden(true)
                } else {
                    Circle()
                        .strokeBorder(StoryStyle.line,
                                      style: StrokeStyle(lineWidth: 3.zoomed, dash: [4.zoomed, 4.zoomed]))
                        .frame(width: 54.zoomed, height: 54.zoomed)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text(visibleAmount)
                        .font(hasEvidence ? Tokens.Typography.figure : Tokens.Typography.label)
                        .monospacedDigit()
                    Text(durations: progress.isMet ? target + " · met" : target)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "info.circle")
                    .font(Tokens.Typography.control)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            .padding(Tokens.Space.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
        // The mark ends where the figures below it do; the tint reaches past.
        .padding(.trailing, -Tokens.Space.xs)
        .help("See what counted towards your goal")
        .accessibilityLabel("Focus goal")
        .accessibilityValue(hasEvidence
            ? spokenCounted + " of " + Tokens.spent(progress.target) + (progress.isMet ? ", goal met" : "")
            : "Progress unavailable, goal " + Tokens.spent(progress.target))
        .accessibilityHint("Open the calculation and individual sessions")
        .popover(isPresented: $goalDetailsOpen, arrowEdge: .leading) {
            GoalExplanation(store: store, reading: progress.detail) { goalDetailsOpen = false }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Focus calculation · " + dayLabel)
        }
    }
}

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
