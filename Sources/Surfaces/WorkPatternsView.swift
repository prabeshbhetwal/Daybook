import SwiftUI

/// Standalone scroll view of local work patterns. The coordinator places it
/// in the workspace sheet. Figures come from `SessionStore.workPatternsSnapshot`;
/// lengths change only when the person adopts a suggestion.
struct WorkPatternsView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var settings: SettingsModel

    var body: some View {
        let snapshot = store.workPatternsSnapshot()
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.l) {
                header
                coverageSection(snapshot)
                windowsSection(snapshot)
                interruptionsSection(snapshot)
                suggestionsSection(snapshot)
                experimentSection(snapshot)
                if let note = snapshot.sidecarNote {
                    Text(note)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = snapshot.mutationError {
                    Text(error)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Tokens.Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(StoryStyle.canvas)
        .zoomRoot()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Work patterns")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text("Work patterns")
                .font(Tokens.Typography.title)
                .accessibilityAddTraits(.isHeader)
            Text("Recorded focus windows, pause rates and optional length suggestions. Daybook calculates these on your Mac. Backups include saved experiments.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func coverageSection(_ snapshot: WorkPatterns.Snapshot) -> some View {
        section(title: "Coverage") {
            Text(snapshot.coverage.spanNote)
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(DurationText.spoken(in: snapshot.coverage.spanNote))
            Text(snapshot.coverage.pauseCoverageNote)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            if snapshot.coverage.liveFocusContributed {
                Text("The running session is included in focus totals. Its pauses join the rates after the session is saved.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func windowsSection(_ snapshot: WorkPatterns.Snapshot) -> some View {
        section(title: "Strongest focus windows") {
            Self.hourBars(snapshot.windows.hourFocusSeconds)
            if let window = snapshot.windows.strongest {
                Text(window.sentence)
                    .font(Tokens.Typography.heading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(DurationText.spoken(in: window.sentence))
            } else if let reason = snapshot.windows.withheldReason {
                Text(reason)
                    .font(Tokens.Typography.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(DurationText.spoken(in: reason))
            }
            Text("The window is the two neighbouring clock hours with the most recorded focus in the last \(WorkPatterns.lookbackWorkingDays) working days.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func interruptionsSection(_ snapshot: WorkPatterns.Snapshot) -> some View {
        let reading = snapshot.interruptions
        return section(title: "Interruption patterns") {
            labelledRate("Last \(WorkPatterns.comparisonWorkingDays) working days", reading.recentWorkingDays)
            labelledRate("Previous \(WorkPatterns.comparisonWorkingDays) working days", reading.previousWorkingDays)
            if snapshot.windows.strongest != nil {
                labelledRate("Inside the strongest window", reading.inStrongestWindow)
                labelledRate("Outside the strongest window", reading.outsideStrongestWindow)
            }
            Text("Recorded breaks: \(reading.recordedBreaksRecent) in the last \(WorkPatterns.comparisonWorkingDays) working days, \(reading.recordedBreaksPrevious) in the previous \(WorkPatterns.comparisonWorkingDays).")
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
            Text(reading.coverageNote)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            Text(reading.comparisonNote)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func suggestionsSection(_ snapshot: WorkPatterns.Snapshot) -> some View {
        section(title: "Focus and break lengths") {
            Text(snapshot.currentRhythmNote)
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
            Text(snapshot.suggestions.sentence)
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(DurationText.spoken(in: snapshot.suggestions.sentence))
            if snapshot.keptFixedDurations {
                Text("You chose to keep the current lengths.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            HStack(spacing: Tokens.Space.s) {
                Button("Adopt suggested lengths") {
                    store.adoptWorkPatternsSuggestions(settings: settings)
                }
                .disabled(snapshot.suggestions.focusMinutes == nil || snapshot.suggestions.breakMinutes == nil)
                .accessibilityHint("Writes the suggested focus and break lengths into the default Custom rhythm. Pomodoro lengths stay as they are.")
                Button("Keep current lengths") {
                    store.keepWorkPatternsDurations()
                }
                .accessibilityHint("Leaves focus and break lengths unchanged.")
            }
        }
    }

    private func experimentSection(_ snapshot: WorkPatterns.Snapshot) -> some View {
        let experiment = snapshot.experiment
        return section(title: "Five-working-day experiment") {
            Text(experiment.statusSentence)
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
            if let baseline = experiment.baselineSettings {
                Text(baselineLine(baseline))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if experiment.phase == .running || experiment.phase == .readyToReview {
                Text("\(experiment.workingDaysElapsed) of \(experiment.workingDaysRequired) working days.")
                    .font(Tokens.Typography.body)
            }
            if let review = experiment.review, experiment.phase == .readyToReview || experiment.phase == .reviewed {
                Text(review.sentence)
                    .font(Tokens.Typography.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(DurationText.spoken(in: review.sentence))
            }
            HStack(spacing: Tokens.Space.s) {
                if experiment.phase == .idle || experiment.phase == .cancelled || experiment.phase == .reviewed {
                    Button("Start experiment") {
                        store.startWorkPatternsExperiment()
                    }
                    .accessibilityHint("Stores a baseline from the previous five working days. Lengths stay unchanged.")
                }
                if experiment.phase == .readyToReview {
                    Button("Review baseline") {
                        store.markWorkPatternsExperimentReviewed()
                    }
                    .accessibilityHint("Shows the stored baseline beside the experiment span. Lengths stay unchanged.")
                }
                if experiment.phase == .running || experiment.phase == .readyToReview {
                    Button("Cancel experiment") {
                        store.cancelWorkPatternsExperiment()
                    }
                    .accessibilityHint("Stops the experiment and leaves lengths unchanged.")
                }
            }
        }
    }

    private func baselineLine(_ baseline: WorkPatterns.SettingsBaseline) -> String {
        let focus = baseline.focusMinutes.map { "\($0) min focus" } ?? "no fixed focus length"
        let brk = baseline.breakMinutes.map { "\($0) min break" } ?? "no fixed break length"
        return "Stored baseline lengths: \(baseline.breakPreset), \(focus), \(brk). Pomodoro \(baseline.pomodoroPreset) \(baseline.pomodoroFocusMinutes)/\(baseline.pomodoroBreakMinutes)."
    }

    private func labelledRate(_ title: String, _ rate: WorkPatterns.Rate) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(title)
                .font(Tokens.Typography.label)
            Text(rate.sentence)
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DurationText.spoken(in: "\(title). \(rate.sentence)"))
    }

    static func hourBars(_ hours: [TimeInterval]) -> some View {
        let peak = max(hours.max() ?? 0, 1)
        return VStack(spacing: Tokens.Space.xs) {
            HStack(alignment: .bottom, spacing: Tokens.Space.xs) {
                ForEach(0..<24, id: \.self) { hour in
                    let seconds = hours.indices.contains(hour) ? hours[hour] : 0
                    RoundedRectangle(cornerRadius: Tokens.Radius.well)
                        .fill(StoryStyle.focus.opacity(seconds > 0 ? 1 : 0.18))
                        .frame(height: max(2.zoomed, 48.zoomed * CGFloat(seconds / peak)))
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(WorkPatterns.clockHourLabel(hour)), \(DurationText.spoken(in: Tokens.duration(seconds))) focus")
                }
            }
            .frame(height: 48.zoomed, alignment: .bottom)
            HStack(spacing: Tokens.Space.xs) {
                ForEach(0..<4, id: \.self) { quarter in
                    Text(WorkPatterns.clockHourLabel(quarter * 6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Focus by clock hour")
    }

    private func section<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text(title)
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.card)
        .clipShape(RoundedRectangle(cornerRadius: StoryStyle.entryRadius))
    }
}
