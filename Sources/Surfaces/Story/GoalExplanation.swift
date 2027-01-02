import SwiftUI

/// Observes the live clock locally so goal completion can update during the
/// minute without asking the rest of the rail to redraw on its behalf.
struct FocusGoalControl: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var clock: SessionClockModel
    @StateObject private var snapshot = DailyProgressSnapshot()
    @State private var goalDetailsOpen = false
    @Environment(\.railEditingCards) private var editingCards
    let day: Date
    let target: TimeInterval
    let dayLabel: String
    /// From now to the finish line, when the calendar can be read.
    let plan: CalendarStretch?

    init(store: SessionStore, day: Date, target: TimeInterval, dayLabel: String, plan: CalendarStretch? = nil) {
        self.store = store
        self.clock = store.clock
        self.day = day
        self.target = target
        self.dayLabel = dayLabel
        self.plan = plan
    }

    var body: some View {
        if let progress = snapshot.reading(store: store, day: day, target: target,
                                           includeSources: goalDetailsOpen) {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                goalProgressButton(progress)
                    .onChange(of: Calendar.current.startOfDay(for: day)) { goalDetailsOpen = false }
                    .onChange(of: editingCards) { if editingCards { goalDetailsOpen = false } }
                if let plan, let words = GoalPlanText(progress: progress, plan: plan) {
                    GoalPlanRow(plan: plan, words: words)
                }
            }
        }
    }

    private func goalProgressButton(_ progress: DailyProgressSnapshot.Reading) -> some View {
        let hasEvidence = progress.detail.hasUsageArchive
        let counted = GoalAttribution.panelDuration(progress.counted)
        let visibleAmount = hasEvidence ? counted : "Progress unavailable"
        let target = "counted towards \(Tokens.duration(progress.target)) goal"
        let spokenCounted = GoalAttribution.spokenPanelDuration(counted)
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

/// "1h 34m to go · 2h 20m free": whether the rest of the goal fits round the
/// day's meetings. Nil once the goal is met, and when no meeting is left
/// before the finish line, since then there is nothing to plan round.
struct GoalPlanText: Equatable {
    let line: String
    let help: String

    init?(toGo: TimeInterval, plan: CalendarStretch) {
        guard toGo >= 60, !plan.busy.isEmpty else { return nil }
        let free = plan.clearSeconds >= 60 ? "\(Tokens.duration(plan.clearSeconds)) free" : "No free time"
        line = "\(Tokens.duration(toGo)) to go · \(free)"
        help = "Free time is what your meetings leave before your finish line at \(DateFormats.clockTime(plan.range.end))."
    }

    init?(progress: DailyProgressSnapshot.Reading, plan: CalendarStretch) {
        guard progress.detail.hasUsageArchive, !progress.isMet else { return nil }
        // Whole minutes, so this and the amount counted above it add up to the goal.
        let counted = TimeInterval((DurationText.wholeSeconds(progress.counted) ?? 0) / 60 * 60)
        self.init(toGo: progress.target - counted, plan: plan)
    }
}

private struct GoalPlanRow: View {
    let plan: CalendarStretch
    let words: GoalPlanText

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            MeetingBar(stretch: plan)
            Text(durations: words.line)
                .font(Tokens.Typography.body.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Tokens.Space.xs)
        .help(words.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DurationText.spoken(in: words.line))
        .accessibilityHint(words.help)
    }
}

/// A single calculation, opened from the goal card.
struct GoalExplanation: View {
    @ObservedObject var store: SessionStore
    let reading: GoalReading
    let onSelectSession: () -> Void
    @Environment(\.openSessionReport) private var openReport
    @Environment(\.colorSchemeContrast) private var contrast

    private struct Part: Identifiable {
        let name: String
        let seconds: TimeInterval
        let amount: String
        let colour: Color
        let symbol: String
        var id: String { name }
    }

    private var parts: [Part] {
        let totals = reading.totals
        let credits = totals.panelCredits
        return [
            Part(name: "Your active time", seconds: totals.personal, amount: credits.personal,
                 colour: StoryStyle.focus, symbol: "person.fill"),
            Part(name: "Additional agent credit", seconds: totals.additionalAgent, amount: credits.agent,
                 colour: StoryStyle.action.opacity(contrast == .increased ? 0.75 : 0.55),
                 symbol: "sparkles"),
            Part(name: "Didn’t count", seconds: totals.excluded,
                 amount: GoalAttribution.panelDuration(totals.excluded),
                 colour: StoryStyle.emptyMark, symbol: "minus")
        ].filter { $0.seconds > 0 }
    }

    var body: some View {
        let totals = reading.totals
        let maximum = reading.sources.map(\.session.worked).max() ?? 0
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.m) {
                HStack {
                    Text("What counted?")
                        .font(Tokens.Typography.heading)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: Tokens.Space.s)
                    InfoMark(title: "Goal credit", entries: help).heldInTitleLine()
                }
                HStack(spacing: Tokens.Space.m) {
                    ring(parts, totals: totals)
                    if reading.hasUsageArchive, totals.logged > 0 {
                        VStack(alignment: .leading, spacing: Tokens.Space.s) {
                            ForEach(parts) { part in legend(part) }
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Text(reading.hasUsageArchive ? "No focus sessions logged" : "Goal credit unavailable")
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                }
                if !reading.sources.isEmpty {
                    Divider()
                    Text("Focus sessions")
                        .font(Tokens.Typography.label)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(reading.sourcesByCredit) { source in
                        sourceRow(source, maximum: maximum)
                    }
                }
            }
            .padding(Tokens.Space.l)
        }
        .font(Tokens.Typography.body)
        .frame(width: 380.zoomed, height: 360.zoomed)
    }

    private var help: [HelpEntry] {
        let logged = "\(GoalAttribution.panelDuration(reading.totals.logged)) in focus sessions."
        let rounding = reading.hasUsageArchive ? " The counted parts share the whole minutes shown in the centre." : ""
        var entries = [
            HelpEntry("What counts", "Credit depends on recorded app use and your agent time rule. Time you and an agent work together counts once."),
            HelpEntry("Logged focus", logged + rounding),
            HelpEntry("Session bars", "Bar length shows logged focus. The solid part counts towards the goal and the striped part didn’t count.")
        ]
        if reading.hasOverlap {
            entries.append(HelpEntry("Overlapping sessions", "Session bars can show the same minutes. The ring counts each moment once."))
        }
        if !reading.hasUsageArchive {
            entries.append(HelpEntry("Recording unavailable", "The app records needed to verify goal credit are unavailable. The session bars show only logged focus."))
        }
        return entries
    }

    private func ring(_ parts: [Part], totals: GoalAttribution) -> some View {
        let line = 11.zoomed
        let amount = GoalAttribution.panelDuration(totals.counted)
        let arcs = parts.indices.map { index in
            let from = parts.prefix(index).reduce(0) { $0 + $1.seconds } / totals.logged
            return (from: from, to: min(1, from + parts[index].seconds / totals.logged))
        }
        return ZStack {
            Circle().inset(by: line / 2).stroke(Tokens.Colour.elevated, lineWidth: line)
            if reading.hasUsageArchive {
                ForEach(parts.indices, id: \.self) { index in
                    let part = parts[index]
                    let arc = Circle().inset(by: line / 2)
                        .trim(from: arcs[index].from, to: arcs[index].to)
                    arc.stroke(part.colour, lineWidth: line)
                        .contentShape(arc.stroke(lineWidth: line))
                        .rotationEffect(.degrees(-90))
                        .help("\(part.name) · \(GoalAttribution.duration(part.seconds))")
                        .accessibilityHidden(true)
                }
            }
            VStack(spacing: 0) {
                Text(durations: reading.hasUsageArchive ? amount : "—")
                    .font(Tokens.Typography.heading.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text("Counted")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            .padding(line + Tokens.Space.xs)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(reading.hasUsageArchive
                                ? "Counted: \(GoalAttribution.spokenPanelDuration(amount))"
                                : "Goal credit unavailable")
        }
        .frame(width: 104.zoomed, height: 104.zoomed)
    }

    private func legend(_ part: Part) -> some View {
        HStack(spacing: Tokens.Space.s) {
            Image(systemName: part.symbol)
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
                .frame(width: 12.zoomed)
            RoundedRectangle(cornerRadius: Tokens.Radius.bar)
                .fill(part.colour)
                .frame(width: 8.zoomed, height: 8.zoomed)
            Text(part.name).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Tokens.Space.xs)
            Text(durations: part.amount)
                .monospacedDigit()
                .fixedSize()
        }
        .help("\(part.name) · \(GoalAttribution.duration(part.seconds))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(part.name): \(GoalAttribution.spokenPanelDuration(part.amount))")
    }

    private func sourceRow(_ source: GoalSource, maximum: TimeInterval) -> some View {
        let session = source.session
        let title = session.workType.sessionTitle(named: session.name)
        let range = session.isRunning ? "\(Tokens.timeOfDay(session.start)) · In progress"
                                     : Tokens.timeRange(session.start, session.end)
        let logged = GoalAttribution.panelDuration(session.worked)
        let credited = GoalAttribution.panelDuration(source.credited)
        let detail = "\(session.workType.displayName) · \(range) · \(logged) logged"
            + (reading.hasUsageArchive ? " · \(credited) counted" : "")
        return Button {
            if let current = store.liveReportSession(matching: session), current.id == session.id {
                onSelectSession()
                openReport?(current)
            }
        } label: {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                    Text(title).font(Tokens.Typography.label)
                    Spacer(minLength: Tokens.Space.xs)
                    Text(durations: reading.hasUsageArchive ? credited : logged)
                        .font(Tokens.Typography.body.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize()
                }
                sessionBar(source, maximum: maximum)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTargetSize, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
        .disabled(openReport == nil)
        .accessibilityLabel(DurationText.spoken(in: "\(title), \(detail)"))
        .accessibilityHint(openReport == nil ? "" : "Open the session report")
        .help(detail)
    }

    private func sessionBar(_ source: GoalSource, maximum: TimeInterval) -> some View {
        let logged = source.session.worked
        let solid = reading.hasUsageArchive ? min(logged, max(0, source.credited)) : 0
        let tint = Tokens.Palette.workType(source.session.workType)
        return GeometryReader { proxy in
            let unit = proxy.size.width / max(1, maximum)
            HStack(spacing: 0) {
                if solid > 0 { tint.frame(width: unit * solid) }
                if solid < logged {
                    if reading.hasUsageArchive {
                        HatchFill(ink: tint.opacity(contrast == .increased ? 1 : 0.72))
                            .frame(width: unit * (logged - solid))
                    } else {
                        StoryStyle.emptyMark.frame(width: unit * logged)
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 7.zoomed)
    }
}
