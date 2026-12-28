import SwiftUI

private struct WorkPatternsScrollAnchorKey: EnvironmentKey {
    static let defaultValue: UnitPoint? = nil
}

extension EnvironmentValues {
    var workPatternsScrollAnchor: UnitPoint? {
        get { self[WorkPatternsScrollAnchorKey.self] }
        set { self[WorkPatternsScrollAnchorKey.self] = newValue }
    }
}

/// The Insights page: four headline figures, then a card for each question the
/// record can answer. A card shows its picture and one short line; what the
/// figures cover and how they are worked out wait behind its circled "i".
/// Figures come from `SessionStore.workPatternsSnapshot`; focus and break
/// lengths change only when the person takes a suggestion.
struct WorkPatternsView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var settings: SettingsModel
    @StateObject private var tips = TipCenter()
    @Environment(\.workPatternsScrollAnchor) private var initialScrollAnchor

    private static let span = WorkPatterns.lookbackWorkingDays
    private static let compared = WorkPatterns.comparisonWorkingDays

    var body: some View {
        let snapshot = store.workPatternsSnapshot()
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.m) {
                if snapshot.coverage.focusSeconds > 0 {
                    spanLine(snapshot)
                    figures(snapshot)
                    InsightRow {
                        dayCard(snapshot)
                        categoryCard(snapshot)
                    }
                    InsightRow {
                        hourCard(snapshot)
                        weekCard(snapshot)
                    }
                    InsightRow {
                        stretchCard(snapshot)
                        pauseCard(snapshot)
                    }
                } else {
                    EmptyState("Your patterns appear here",
                               detail: "Finish a focus session on a working day and its charts start to fill in.",
                               icon: "chart.bar.xaxis")
                }
                experimentCard(snapshot)
                ForEach([snapshot.sidecarNote, snapshot.mutationError].compactMap { $0 }, id: \.self) { note in
                    Label(note, systemImage: "exclamationmark.triangle")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.attentionInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, Tokens.Space.xl)
            .padding(.vertical, Tokens.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(initialScrollAnchor)
        .tipLayer(tips)
        .background(StoryStyle.canvas)
        .zoomRoot()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Insights")
    }

    // MARK: - What the page covers

    private func spanLine(_ snapshot: WorkPatterns.Snapshot) -> some View {
        let coverage = snapshot.coverage
        let weekdays = WorkPatterns.weekOrder(snapshot.workingWeekdays)
            .map { WeekFocusMap.weekday($0, short: true) }.joined(separator: ", ")
        var help = [
            HelpEntry("Days", coverage.spanNote + " Working days are the ones you usually focus on: "
                      + "\(weekdays). Focus on other days is left out."),
            HelpEntry("Pauses", coverage.pauseCoverageNote)
        ]
        if coverage.liveFocusContributed {
            help.append(HelpEntry("Running session",
                                  "Its focus is counted now. Its pauses join once the session is saved."))
        }
        help.append(HelpEntry("Privacy", "Daybook works these out on your Mac. Backups include saved experiments."))
        return HStack(spacing: Tokens.Space.xs) {
            Text("Last \(Self.span) working days")
                .font(Tokens.Typography.rowTitle)
            Text("· focus on \(coverage.workingDaysWithFocus) of them")
                .font(Tokens.Typography.control)
                .foregroundStyle(StoryStyle.supportingInk)
            InfoMark(title: "These Figures", entries: help)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Headline figures

    private struct Figure: Identifiable {
        var symbol: String
        var title: String
        var value: String
        var note: String
        var id: String { title }
    }

    private func figures(_ snapshot: WorkPatterns.Snapshot) -> some View {
        let figures = Self.figures(snapshot)
        let width = 176.zoomed
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Tokens.Space.m) {
                ForEach(figures) { figure in
                    tile(figure).frame(minWidth: width, idealWidth: width, maxWidth: .infinity)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: Tokens.Space.m) {
                ForEach([0, 2], id: \.self) { start in
                    HStack(spacing: Tokens.Space.m) {
                        ForEach(figures[start..<(start + 2)]) { tile($0) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func tile(_ figure: Figure) -> some View {
        InsightFigure(symbol: figure.symbol, title: figure.title, value: figure.value, note: figure.note)
    }

    private static func figures(_ snapshot: WorkPatterns.Snapshot) -> [Figure] {
        let charts = snapshot.charts
        let recent = snapshot.interruptions.recentWorkingDays.perFocusHour
        let previous = snapshot.interruptions.previousWorkingDays.perFocusHour
        let stretches = snapshot.suggestions.stretchCount
        return [
            Figure(symbol: "target", title: "Focus per day",
                   value: charts.focusPerDay.map(DurationText.compact) ?? InsightFigure.notYet,
                   note: charts.focusPerDay == nil ? "Needs one full day with focus"
                       : charts.focusPerDayCompared.map(changeNote) ?? "average of days with focus"),
            Figure(symbol: "sun.max", title: "Best hours",
                   value: snapshot.windows.strongest?.title ?? InsightFigure.notYet,
                   note: snapshot.windows.strongest.map {
                       "\(DurationText.percent($0.focusSeconds / max(1, $0.spanFocusSeconds))) of your focus"
                   } ?? bestHoursWait(snapshot.coverage)),
            Figure(symbol: "arrow.left.and.right", title: "Typical stretch",
                   value: snapshot.suggestions.medianStretchSeconds.map(DurationText.compact) ?? InsightFigure.notYet,
                   note: stretches == 0 ? "Needs exact pause times"
                       : "without a pause, from \(stretches) \(stretches == 1 ? "stretch" : "stretches")"),
            Figure(symbol: "pause.circle", title: "Pauses per hour",
                   value: recent.map { DurationText.oneDecimal($0) } ?? InsightFigure.notYet,
                   note: recent == nil ? "Needs \(WorkPatterns.minimumTrustedSessionsForRate) sessions in \(compared) days"
                       : previous.map { "was \(DurationText.oneDecimal($0)) the \(compared) days before" }
                           ?? "in the last \(compared) working days")
        ]
    }

    /// Both averages behind the comparison: the figure above it covers all the
    /// days, so a difference alone could not be checked against it.
    private static func changeNote(_ compared: (recent: TimeInterval, before: TimeInterval)) -> String {
        // A few minutes either way is not a change worth reading.
        guard abs(compared.recent - compared.before) >= 5 * 60 else { return "steady over the last \(Self.compared * 2) days" }
        return "\(DurationText.compact(compared.recent)) in the last \(Self.compared) days, "
            + "\(DurationText.compact(compared.before)) in the \(Self.compared) before"
    }

    /// Why there are no best hours yet, in one line.
    private static func bestHoursWait(_ coverage: WorkPatterns.Coverage) -> String {
        let needed = WorkPatterns.minimumWorkingDaysWithFocus
        if coverage.workingDaysWithFocus < needed {
            return "Needs focus on \(needed) working days, \(coverage.workingDaysWithFocus) so far"
        }
        return coverage.focusSeconds < WorkPatterns.minimumFocusSeconds
            ? "Needs \(DurationText.compact(WorkPatterns.minimumFocusSeconds)) of focus"
            : "Needs \(needed) days at the same hours"
    }

    // MARK: - Where the focus went

    private func dayCard(_ snapshot: WorkPatterns.Snapshot) -> some View {
        InsightCard(title: "Focus by day", help: [
            HelpEntry("Bars", "Each working day’s recorded focus. Today is paler because it isn’t over."),
            HelpEntry("Line", "Your average on days that have focus, leaving today out.")
        ]) {
            DayFocusBars(days: snapshot.charts.days, average: snapshot.charts.averageLine)
            if let average = snapshot.charts.averageLine {
                keyLine("Average \(DurationText.compact(average))") {
                    Rectangle().fill(StoryStyle.supportingInk).frame(width: 14.zoomed, height: 1)
                }
            }
        }
    }

    private func categoryCard(_ snapshot: WorkPatterns.Snapshot) -> some View {
        InsightCard(title: "Focus by category") {
            FocusShareRing(shares: snapshot.charts.categories, total: snapshot.coverage.focusSeconds)
                .frame(maxHeight: .infinity)
        }
    }

    // MARK: - When it happens

    private func hourCard(_ snapshot: WorkPatterns.Snapshot) -> some View {
        let window = snapshot.windows.strongest
        return InsightCard(title: "Time of day", help: [
            HelpEntry("Bars", "All the focus recorded in each clock hour over these \(Self.span) working days."),
            HelpEntry("Best hours", "The two hours in a row that hold the most focus on a typical day, among those with at least "
                      + "15 minutes on \(WorkPatterns.minimumWorkingDaysWithFocus) or more working days. "
                      + (window?.sentence ?? snapshot.windows.withheldReason ?? ""))
        ]) {
            Self.hourBars(snapshot.windows.hourFocusSeconds,
                          highlight: window.map { $0.startHour..<$0.endHour }, height: 112.zoomed)
            if let window {
                keyLine("Best hours, \(window.title)") { swatch(StoryStyle.focus) }
            }
        }
    }

    private func weekCard(_ snapshot: WorkPatterns.Snapshot) -> some View {
        InsightCard(title: "Your week", help: [
            HelpEntry("Squares", "Each square is one hour of one weekday. The stronger its colour, the more focus it held across these \(Self.span) working days.")
        ]) {
            WeekFocusMap(weekdayHours: snapshot.charts.weekdayHours, weekdays: snapshot.charts.weekdays)
        }
    }

    // MARK: - How it runs

    private func stretchCard(_ snapshot: WorkPatterns.Snapshot) -> some View {
        let suggestions = snapshot.suggestions
        return InsightCard(title: "Focus stretches", help: [
            HelpEntry("Bars", "How many times you focused for that long before a pause. The strongest bar holds your typical stretch. Stretches under 5 minutes are left out."),
            HelpEntry("Suggested lengths", suggestions.sentence),
            HelpEntry("Your lengths", snapshot.currentRhythmNote)
        ]) {
            if suggestions.stretchCount > 0 {
                StretchBars(bins: snapshot.charts.stretches, median: suggestions.medianStretchSeconds)
            } else {
                Text("No stretch has exact pause times yet.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            lengths(snapshot)
        }
    }

    /// The lengths in force beside the ones the record suggests. The choice is
    /// offered only while the two differ.
    @ViewBuilder
    private func lengths(_ snapshot: WorkPatterns.Snapshot) -> some View {
        if let focus = snapshot.suggestions.focusMinutes, let rest = snapshot.suggestions.breakMinutes {
            let differs = focus != snapshot.currentFocusMinutes || rest != snapshot.currentBreakMinutes
            Divider()
            let now = lengthPair("Now", focus: snapshot.currentFocusMinutes, rest: snapshot.currentBreakMinutes)
            let suggested = lengthPair("Suggested", focus: focus, rest: rest)
            let matches = Label("Matches how you work", systemImage: "checkmark")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.successInk)
            // One above the other where the card is too narrow for both.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Tokens.Space.l) {
                    now
                    if differs {
                        Image(systemName: "arrow.right")
                            .foregroundStyle(StoryStyle.supportingInk)
                            .accessibilityHidden(true)
                        suggested
                    }
                    Spacer(minLength: 0)
                    if !differs { matches }
                }
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    now
                    if differs { suggested } else { matches }
                }
            }
            if differs {
                HStack(spacing: Tokens.Space.m) {
                    Button("Use Suggested") { store.adoptWorkPatternsSuggestions(settings: settings) }
                        .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                        .help("Set your Custom rhythm to \(focus) minutes of focus and \(rest) minutes of break")
                        .accessibilityHint("Writes the suggested focus and break lengths into the default Custom rhythm. Pomodoro lengths stay as they are.")
                    if snapshot.keptFixedDurations {
                        Text("Keeping yours for now")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                    } else {
                        Button("Keep Mine") { store.keepWorkPatternsDurations() }
                            .buttonStyle(StoryLinkStyle())
                            .accessibilityHint("Leaves focus and break lengths unchanged.")
                    }
                }
            }
        }
    }

    /// `50m focus · 5m break`.
    static func lengthText(focus: Int?, rest: Int?) -> String {
        focus.map { "\($0)m focus · \(rest ?? 0)m break" } ?? "Not fixed"
    }

    private func lengthPair(_ title: String, focus: Int?, rest: Int?) -> some View {
        VStack(alignment: .leading, spacing: 3.zoomed) {
            Text(title)
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
            Text(Self.lengthText(focus: focus, rest: rest))
                .font(Tokens.Typography.heading)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(focus.map { "\($0) minutes of focus, \(rest ?? 0) minutes of break" } ?? "No fixed length")
    }

    private func pauseCard(_ snapshot: WorkPatterns.Snapshot) -> some View {
        let reading = snapshot.interruptions
        let time = [("Last \(Self.compared) days", reading.recentWorkingDays, true),
                    ("\(Self.compared) days before", reading.previousWorkingDays, false)]
        let place = snapshot.windows.strongest == nil ? [] :
            [("In best hours", reading.inStrongestWindow, true),
             ("Other hours", reading.outsideStrongestWindow, false)]
        let peak = (time + place).compactMap { $0.1.perFocusHour }.max() ?? 1
        func rows(_ rates: [(String, WorkPatterns.Rate, Bool)]) -> [ComparisonBars.Row] {
            rates.map { ComparisonBars.Row(name: $0.0, value: $0.1.perFocusHour, isMain: $0.2, detail: $0.1.sentence) }
        }
        return InsightCard(title: "Pauses per focus hour", help: [
            HelpEntry("Bars", "How often focus stopped for a pause, for each hour of focus. Shorter means fewer stops."),
            HelpEntry("What counts", reading.coverageNote),
            HelpEntry("Reading it", reading.comparisonNote)
        ]) {
            ComparisonBars(rows: rows(time), peak: peak)
            if !place.isEmpty {
                Divider()
                ComparisonBars(rows: rows(place), peak: peak)
            }
            Divider()
            HStack(spacing: Tokens.Space.s) {
                Image(systemName: "cup.and.saucer")
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
                Text("Breaks: \(reading.recordedBreaksRecent) in the last \(Self.compared) days so far, \(reading.recordedBreaksPrevious) in the \(Self.compared) days before")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(Tokens.Typography.body)
        }
    }

    // MARK: - Trying a change

    private func experimentCard(_ snapshot: WorkPatterns.Snapshot) -> some View {
        let experiment = snapshot.experiment
        var help = [HelpEntry("How it works", experiment.statusSentence)]
        if let baseline = experiment.baselineSettings {
            help.append(HelpEntry("Lengths at the start", Self.lengthsAtStart(baseline)))
        }
        if experiment.review != nil {
            help.append(HelpEntry("Reading it", "The two spans sit side by side. They don’t show that the change caused a difference."))
        }
        return InsightCard(title: "Five-day experiment", help: help) {
            switch experiment.phase {
            case .idle, .cancelled, .reviewed:
                if experiment.phase == .reviewed, let review = experiment.review {
                    comparison(review)
                }
                HStack(spacing: Tokens.Space.l) {
                    Text(experiment.phase == .reviewed
                         ? "Try something else for another \(WorkPatterns.experimentWorkingDays) working days."
                         : "Change one habit for \(WorkPatterns.experimentWorkingDays) working days, then see the before and after side by side.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(experiment.phase == .reviewed ? "Start Another" : "Start") {
                        store.startWorkPatternsExperiment()
                    }
                    .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                    .accessibilityLabel("Start experiment")
                    .accessibilityHint("Stores a baseline from the previous five working days. Lengths stay unchanged.")
                }
            case .running:
                HStack(spacing: Tokens.Space.l) {
                    DayProgressMarks(done: experiment.workingDaysElapsed, total: experiment.workingDaysRequired)
                    Text(experiment.startNote
                         ?? "Day \(experiment.workingDaysElapsed) of \(experiment.workingDaysRequired)")
                        .font(Tokens.Typography.rowTitle)
                        .accessibilityHidden(experiment.startNote == nil)
                    Spacer(minLength: 0)
                    cancelExperiment("Cancel")
                }
            case .readyToReview:
                if let review = experiment.review { comparison(review) }
                HStack(spacing: Tokens.Space.l) {
                    Button("Keep Comparison") { store.markWorkPatternsExperimentReviewed() }
                        .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                        .accessibilityHint("Saves the stored baseline beside the experiment span. Lengths stay unchanged.")
                    cancelExperiment("Discard")
                }
            }
        }
    }

    private func cancelExperiment(_ title: String) -> some View {
        Button(title) { store.cancelWorkPatternsExperiment() }
            .buttonStyle(StoryLinkStyle())
            .accessibilityLabel("\(title) experiment")
            .accessibilityHint("Stops the experiment and leaves lengths unchanged.")
    }

    private func comparison(_ review: WorkPatterns.ExperimentReview) -> some View {
        let before = review.baseline, during = review.current
        func rate(_ metrics: WorkPatterns.MetricsBaseline) -> String {
            metrics.pausesPerFocusHour.map { DurationText.oneDecimal($0) } ?? "–"
        }
        func stretch(_ metrics: WorkPatterns.MetricsBaseline) -> String {
            metrics.medianStretchSeconds.map(DurationText.compact) ?? "–"
        }
        let figures = [
            ("Focus", DurationText.compact(before.focusSeconds), DurationText.compact(during.focusSeconds)),
            ("Days with focus", "\(before.workingDaysWithFocus)", "\(during.workingDaysWithFocus)"),
            ("Typical stretch", stretch(before), stretch(during)),
            ("Pauses per hour", rate(before), rate(during)),
            ("Breaks", "\(before.recordedBreakCount)", "\(during.recordedBreakCount)")
        ]
        return HStack(alignment: .top, spacing: Tokens.Space.m) {
            ForEach(figures, id: \.0) { name, was, now in
                VStack(alignment: .leading, spacing: 3.zoomed) {
                    Text(name)
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                    Text(now)
                        .font(Tokens.Typography.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text("was \(was)")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DurationText.spoken(
            in: "Typical stretch \(stretch(before)) before, \(stretch(during)) during. \(review.sentence)"))
    }

    private static func lengthsAtStart(_ baseline: WorkPatterns.SettingsBaseline) -> String {
        let focus = baseline.focusMinutes.map { "\($0) minutes of focus" } ?? "no fixed focus length"
        let rest = baseline.breakMinutes.map { "\($0) minutes of break" } ?? "no fixed break length"
        return "\(focus), \(rest). Pomodoro \(baseline.pomodoroFocusMinutes) and \(baseline.pomodoroBreakMinutes)."
    }

    // MARK: - Pieces

    /// One line under a chart that names a mark in it.
    private func keyLine<Mark: View>(_ text: String, @ViewBuilder mark: () -> Mark) -> some View {
        HStack(spacing: Tokens.Space.s) {
            mark().accessibilityHidden(true)
            Text(text)
        }
        .font(Tokens.Typography.body)
        .foregroundStyle(StoryStyle.supportingInk)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DurationText.spoken(in: text))
    }

    private func swatch(_ colour: Color) -> some View {
        RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous)
            .fill(colour)
            .frame(width: 10.zoomed, height: 10.zoomed)
    }

    /// Focus in each clock hour on one baseline. `highlight` draws those hours
    /// at full strength and the rest paler.
    static func hourBars(_ hours: [TimeInterval], highlight: Range<Int>? = nil,
                         height: CGFloat = 48.zoomed) -> some View {
        let peak = max(hours.max() ?? 0, 1)
        return VStack(spacing: Tokens.Space.xs) {
            HStack(alignment: .bottom, spacing: Tokens.Space.xs) {
                ForEach(0..<24, id: \.self) { hour in
                    let seconds = hours.indices.contains(hour) ? hours[hour] : 0
                    let strength = highlight?.contains(hour) ?? true ? 1 : 0.45
                    UnevenRoundedRectangle(topLeadingRadius: Tokens.Radius.bar,
                                           topTrailingRadius: Tokens.Radius.bar, style: .continuous)
                        .fill(seconds > 0 ? StoryStyle.focus.opacity(strength) : StoryStyle.emptyMark)
                        .frame(height: max(2.zoomed, height * CGFloat(seconds / peak)))
                        .frame(maxWidth: .infinity)
                        .frame(height: height, alignment: .bottom)
                        .contentShape(Rectangle())
                        .timingTip(DateFormats.wholeHourRange(hour, hour + 1),
                                   seconds > 0 ? "\(DurationText.compact(seconds)) focus" : "No focus recorded")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(WorkPatterns.clockHourLabel(hour)), \(DurationText.spoken(in: Tokens.duration(seconds))) focus")
                }
            }
            .frame(height: height, alignment: .bottom)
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
}
