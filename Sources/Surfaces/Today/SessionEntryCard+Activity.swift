import SwiftUI

/// Session card presentation helpers: live analysing indicator, stretch count,
/// category badge, and phase symbol mapping.
extension SessionEntryCard {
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

    static func phaseSymbol(_ activity: PhaseActivity) -> String {
        switch activity {
        case .purpose(let purpose): return purpose.symbolName
        case .browsing: return "globe"
        case .away: return "pause.circle"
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

    /// The category beside the times, and the AI mark after it when on-device AI set it (C17).
    /// An unnamed session is titled by its category already, so only the mark shows.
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
