import SwiftUI

/// Presentation rules keeping the before-meeting suggestion from duplicating
/// an existing Next step, parked or Continue row on screen. When the suggested work
/// matches a visible row below, the meeting card keeps its free-time bar and
/// shaded fit span while omitting the duplicate row, and the existing row
/// carries the "Usually N min" note.
enum BeforeMeetingPresentation {
    static func matchesNextStep(_ suggestion: BeforeMeetingSuggestion,
                                featured: FocusNextStep) -> Bool {
        if case .nextStep(let recordID, _) = suggestion.candidate.action,
           recordID == featured.source.id {
            return true
        }
        if case .continueThread(let threadID) = suggestion.candidate.action,
           threadID == featured.source.threadID {
            return true
        }
        return suggestion.candidate.activityKey
            == ContinuationPolicy.activityKey(name: featured.source.name,
                                              workType: featured.source.workType)
    }

    static func matchesThread(_ suggestion: BeforeMeetingSuggestion,
                              thread: ThreadSummary) -> Bool {
        if case .continueThread(let threadID) = suggestion.candidate.action,
           threadID == thread.threadID {
            return true
        }
        return suggestion.candidate.activityKey
            == ContinuationPolicy.activityKey(name: thread.name,
                                              workType: thread.workType)
    }

    static func matchesParked(_ suggestion: BeforeMeetingSuggestion,
                              item: ParkedWorkItem) -> Bool {
        if case .nextStep(let recordID, _) = suggestion.candidate.action, recordID == item.recordID {
            return true
        }
        return suggestion.candidate.activityKey == item.activityKey
    }

    static func parkedFitReason(card: BeforeMeetingCard?, item: ParkedWorkItem) -> String? {
        guard let suggestion = card?.suggestion, matchesParked(suggestion, item: item) else { return nil }
        return suggestion.reason
    }

    static func nextStepFitReason(card: BeforeMeetingCard?,
                                  featured: FocusNextStep?) -> String? {
        guard let suggestion = card?.suggestion, let featured,
              matchesNextStep(suggestion, featured: featured) else {
            return nil
        }
        return suggestion.reason
    }

    static func threadFitReason(card: BeforeMeetingCard?,
                                thread: ThreadSummary) -> String? {
        guard let suggestion = card?.suggestion,
              matchesThread(suggestion, thread: thread) else {
            return nil
        }
        return suggestion.reason
    }

    static func showsSuggestionRow(card: BeforeMeetingCard,
                                   featured: FocusNextStep?,
                                   parked: [ParkedWorkItem] = [],
                                   visibleRows: [FocusContinuationRow] = []) -> Bool {
        guard let suggestion = card.suggestion else { return false }
        if let featured, matchesNextStep(suggestion, featured: featured) {
            return false
        }
        if parked.contains(where: { matchesParked(suggestion, item: $0) }) { return false }
        for row in visibleRows {
            if case .thread(let thread) = row, matchesThread(suggestion, thread: thread) {
                return false
            }
        }
        return true
    }
}

/// One small idle card shown when a qualifying meeting starts within 3 hours:
/// a visual bar of the free time, the countdown headline and, when the gap is
/// at least 10 minutes and existing work fits from past history (and is not
/// already shown directly below), one suggestion with Start.
struct BeforeMeetingCardView: View {
    @ObservedObject var store: SessionStore
    let card: BeforeMeetingCard
    var compact = false
    var dense = false
    var showsSuggestionRow = true

    var body: some View {
        let content = VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(spacing: Tokens.Space.xs) {
                Image(systemName: "calendar")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(card.gap < BeforeMeeting.minimumGapForSuggestion
                                     ? StoryStyle.attentionInk
                                     : StoryStyle.supportingInk)
                    .accessibilityHidden(true)
                Text(card.headline)
                    .font(Tokens.Typography.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .help(card.headline)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(DurationText.spoken(in: card.headline))

            BeforeMeetingBar(
                gapShare: card.gapShare,
                suggestionShare: card.suggestionShare,
                isTight: card.gap < BeforeMeeting.minimumGapForSuggestion
            )

            if showsSuggestionRow, let suggestion = card.suggestion {
                suggestionRow(suggestion)
            }
        }
        .frame(maxWidth: compact ? .infinity : 620.zoomed, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Before next meeting")

        if compact {
            content
                .card(padding: dense ? Tokens.Space.m : Tokens.Space.l,
                      radius: Tokens.Radius.popoverCard)
        } else {
            content
                .padding(Tokens.Space.m)
                .background(StoryStyle.card,
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
                        .strokeBorder(StoryStyle.line, lineWidth: 1)
                )
        }
    }

    @ViewBuilder
    private func suggestionRow(_ suggestion: BeforeMeetingSuggestion) -> some View {
        let detail = suggestionDetail(suggestion)
        HStack(spacing: Tokens.Space.s) {
            WorkTypeMark(workType: suggestion.workType)
            VStack(alignment: .leading, spacing: 2.zoomed) {
                Text(suggestion.displayTitle)
                    .font(Tokens.Typography.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .help(suggestion.displayTitle)
                Text(detail)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                    .help(detail)
            }
            .layoutPriority(1)
            Spacer(minLength: Tokens.Space.s)
            Button("Start") {
                store.startBeforeMeetingSuggestion(suggestion)
            }
            .buttonStyle(StoryActionStyle(tint: StoryStyle.ink(.blue)))
            .disabled(store.hasUnresolvedAwayDecision)
            .accessibilityLabel("Start \(suggestion.displayTitle)")
            .accessibilityHint(suggestionAccessibilityHint(suggestion))
        }
        .padding(.top, 2.zoomed)
    }

    private func suggestionDetail(_ suggestion: BeforeMeetingSuggestion) -> String {
        if let note = suggestion.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            return "\(suggestion.reason) · \(note)"
        }
        return suggestion.reason
    }

    private func suggestionAccessibilityHint(_ suggestion: BeforeMeetingSuggestion) -> String {
        let base: String
        switch suggestion.candidate.action {
        case .nextStep(_, continuesThread: true), .continueThread:
            base = "Continues this session from now"
        case .nextStep(_, continuesThread: false):
            base = "Starts a new session from now"
        }
        return DurationText.spoken(in: "\(suggestion.reason). \(base)")
    }
}

/// Visual bar of free time on the 3-hour lookahead scale. When a suggestion fits,
/// its typical length fills inside the free-time span so the fit reads at a glance.
private struct BeforeMeetingBar: View {
    let gapShare: Double
    let suggestionShare: Double?
    let isTight: Bool

    var body: some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width)
            let clampedGap = min(1, max(0.03, gapShare))
            let gapWidth = max(6.zoomed, width * clampedGap)
            let workWidth: CGFloat? = suggestionShare.map { share in
                let raw = width * min(clampedGap, max(0, share))
                return min(gapWidth, max(4.zoomed, raw))
            }
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous)
                    .fill(StoryStyle.well)
                    .frame(height: 6.zoomed)

                RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous)
                    .fill(isTight
                          ? StoryStyle.attentionInk
                          : (workWidth != nil ? StoryStyle.focus.opacity(0.24) : StoryStyle.focus.opacity(0.55)))
                    .frame(width: gapWidth, height: 6.zoomed)

                if let workWidth {
                    RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous)
                        .fill(StoryStyle.focus)
                        .frame(width: workWidth, height: 6.zoomed)
                }

                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(StoryStyle.supportingInk)
                    .frame(width: 2.zoomed, height: 10.zoomed)
                    .offset(x: max(0, min(width - 2.zoomed, gapWidth - 1)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: 10.zoomed)
        .accessibilityHidden(true)
    }
}

/// One quiet passive line in the existing session area from 30 minutes before a
/// meeting while a session is running or paused.
struct BeforeMeetingSessionLine: View {
    let line: String

    var body: some View {
        Label(line, systemImage: "calendar")
            .font(Tokens.Typography.body)
            .foregroundStyle(StoryStyle.supportingInk)
            .lineLimit(1)
            .help(line)
            .accessibilityLabel(DurationText.spoken(in: line))
    }
}
