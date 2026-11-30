import SwiftUI

/// The open card's evidence: what the session's time was spent on, phase by phase, above the
/// recorded app use, and the depth word beside the duration.
extension SessionEntryCard {
    /// Maximum chronological phase rows shown inline inside an open card before
    /// deferring the rest to the full report.
    static let maxInlinePhases = 5

    /// True while a live unnamed session is still gathering enough evidence
    /// to identify its dominant activity.
    static func isAnalysing(session: DaySession,
                            isRunningLive: Bool,
                            phases: SessionActivityShape?,
                            isPaused: Bool,
                            hasPendingAway: Bool) -> Bool {
        guard isRunningLive, !isPaused, !hasPendingAway, session.name.isEmpty else { return false }
        if let phases { return phases.label == .unsorted }
        return session.worked < ActivityConstants.minPhase
    }

    var activityDetail: some View {
        let hasNestedTree = chronologyTree.map { !$0.isEmpty } ?? false
        return VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if let activity, let phases, SessionPhaseStrip.shows(phases, lasted: activity.elapsed) {
                sectionLabel("Phases")
                SessionPhaseStrip(shape: phases, tint: Tokens.Palette.workType(session.workType))
                if !hasNestedTree, phases.phases.count > 1 {
                    phaseBreakdown(phases)
                }
            }
            HStack(spacing: Tokens.Space.xs) {
                sectionLabel("Apps used")
                InfoMark(title: "Apps used", entries: StoryShapeChart.help(shape: shape, gap: gapNote))
                Spacer(minLength: 0)
            }
            if let activity {
                StoryShapeChart(activity: activity)
            }
            if let shapeCaption {
                Text(shapeCaption)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func phaseBreakdown(_ shape: SessionActivityShape) -> some View {
        let shown = Array(shape.phases.prefix(Self.maxInlinePhases))
        let hidden = max(0, shape.phases.count - shown.count)
        VStack(alignment: .leading, spacing: 3.zoomed) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, phase in
                let length = max(0, phase.end.timeIntervalSince(phase.start))
                HStack(spacing: Tokens.Space.xs) {
                    Image(systemName: Self.phaseSymbol(phase.activity))
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(Self.phaseInk(phase))
                        .frame(width: 14.zoomed)
                        .accessibilityHidden(true)
                    Text(SessionPhaseText.activityName(phase.activity))
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(phase.counted ? AnyShapeStyle(.primary)
                                                       : AnyShapeStyle(StoryStyle.supportingInk))
                        .lineLimit(1)
                    Text(Tokens.timeRange(phase.start, phase.end))
                        .font(Tokens.Typography.caption.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                    Spacer(minLength: Tokens.Space.xs)
                    Text(durations: Tokens.preciseDuration(length))
                        .font(Tokens.Typography.caption.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(SessionPhaseText.phaseLine(phase)), \(Tokens.timeRange(phase.start, phase.end))")
            }
            if hidden > 0 {
                Text("+\(hidden) more phase\(hidden == 1 ? "" : "s") in Full Report")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
    }

    static func phaseSymbol(_ activity: PhaseActivity) -> String {
        switch activity {
        case .purpose(let purpose): return purpose.symbolName
        case .browsing: return "globe"
        case .away: return "pause.circle"
        }
    }

    private static func phaseInk(_ phase: SessionPhase) -> Color {
        guard phase.counted else { return StoryStyle.supportingInk }
        switch phase.activity {
        case .purpose(let purpose): return Tokens.Palette.purpose(purpose)
        case .browsing: return Tokens.Palette.purpose(.research)
        case .away: return StoryStyle.supportingInk
        }
    }

    @ViewBuilder var factualCaption: some View {
        if let shape {
            Text(shape)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let shapeCaption {
            Text(shapeCaption)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The row's second line after the times: how many stretches the session ran as.
    @ViewBuilder var stretchesCaption: some View {
        if session.stretches > 1 {
            Text("· \(session.stretches) stretches")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .help("This session ran as \(session.stretches) separate stretches; "
                      + "the gaps between them are not counted.")
        }
    }

    /// The duration on the title line, with the depth word after it once the phases are read. VoiceOver
    /// hears the depth with the phases (`SessionPhaseText.summary`): this line is hidden from it.
    func withDepth(_ duration: some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
            duration
            if let word = SessionPhaseText.depthWord(phases?.depth) {
                Text(word)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
    }

    /// The category beside the times, and the AI mark after it when Apple Intelligence set it (C17). An unnamed
    /// session is titled by its category already, so only the mark shows.
    @ViewBuilder var categoryChip: some View {
        if !session.name.isEmpty {
            Text(session.workType.displayName)
                .font(Tokens.Typography.caption)
                .padding(.horizontal, 7.zoomed)
                .padding(.vertical, 2.zoomed)
                .background(Tokens.Palette.workType(session.workType).opacity(0.14), in: RoundedRectangle(cornerRadius: 5.zoomed))
                .foregroundStyle(StoryStyle.workTypeInk(session.workType))
        }
        if aiMark { AIMark() }
    }

    /// The category as the row's VoiceOver sentence says it, with the mark's words when it shows.
    static func spokenCategory(_ type: WorkType, aiMark: Bool) -> String {
        aiMark ? "\(type.displayName), \(AIMark.spoken)" : type.displayName
    }
}
