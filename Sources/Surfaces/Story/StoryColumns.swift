import SwiftUI

enum StoryRenderEvidence: String, Hashable {
    case dayStory
    case dayStartFocus
    case historyJournal
    case historyTree
    case historyGrid
    case storyChromeControls
    case askButton
    case askButtonWithWord
    case askButtonActive
    case askPanel
    case askNewChat
    case askTranscript
    case askSources
    case historyEmpty
    case historyIntegrityNotice
    case historyPeriodRail
    case historyDayRail
    case historySessionRail
    case historySearchRail
    case historySoFar
    case activityQuietChoice
    case firstRunWelcome
    case firstRunFirstSession
    case firstRunMacSaw
    case firstRunReadingDay
    case firstRunLookingBack
    case firstRunMenuBar
    case firstRunFinish
}

extension StoryRenderEvidence {
    /// One case per welcome chapter, so a render proof can say which chapter
    /// drew rather than only that something did. An in-process accessibility
    /// walk cannot see SwiftUI, so this is the seam the checks use.
    static func firstRun(_ chapter: FirstRunChapter) -> StoryRenderEvidence {
        switch chapter {
        case .welcome: return .firstRunWelcome
        case .firstSession: return .firstRunFirstSession
        case .macSaw: return .firstRunMacSaw
        case .readingDay: return .firstRunReadingDay
        case .lookingBack: return .firstRunLookingBack
        case .menuBar: return .firstRunMenuBar
        case .finish: return .firstRunFinish
        }
    }
}

struct StoryRenderEvidenceKey: PreferenceKey {
    static let defaultValue: Set<StoryRenderEvidence> = []
    static func reduce(value: inout Set<StoryRenderEvidence>,
                       nextValue: () -> Set<StoryRenderEvidence>) {
        value.formUnion(nextValue())
    }
}

extension View {
    /// Deterministic offscreen evidence attached to the actual conditional
    /// content branch. Production ignores the preference; verification can
    /// prove the branch rendered without relying on permanent chrome.
    func storyRenderEvidence(_ evidence: StoryRenderEvidence) -> some View {
        transformPreference(StoryRenderEvidenceKey.self) { value in
            value.insert(evidence)
        }
    }
}

/// A period's opening sentence, composed from figures the store already holds.
/// Every clause is gated on its own evidence, so an empty period says it is
/// empty rather than reading as a failure.
enum StoryNarrative {
    static func day(focused: TimeInterval, tracked: TimeInterval, sessions: Int,
                    rest: TimeInterval, isToday: Bool) -> String {
        if focused > 0 {
            let count = sessions == 1 ? "one focus session" : "\(sessions) focus sessions"
            return "\(isToday ? "You've logged" : "You logged") "
                + "\(Tokens.preciseDuration(focused)) across \(count)."
        }
        if tracked > 0 {
            return "You recorded \(Tokens.preciseDuration(tracked)) of app use, with no focus session."
        }
        if rest > 0 {
            return "You recorded \(Tokens.preciseDuration(rest)) as a break, with no focus session."
        }
        return isToday ? "Nothing recorded yet today." : "No activity was recorded on this day."
    }
}

/// The sentence a story opens with, and the plain figures under it. The
/// headline is the day's own summary, never a generated claim.
struct StoryHeadline: View {
    let eyebrow: String
    let sentence: String
    let facts: [String]
    /// The one figure the sentence is about, coloured where it appears.
    var highlight: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            // The date as written, not spaced-out capitals over the headline.
            if !eyebrow.isEmpty {
                Text(eyebrow)
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            emphasised
                .font(Tokens.Typography.headline)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: StoryStyle.headlineMeasure, alignment: .leading)
            if !facts.isEmpty {
                Text(facts.joined(separator: "  ·  "))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DurationText.spoken(in: (eyebrow.isEmpty ? "" : eyebrow + ". ")
            + "\(sentence) \(facts.joined(separator: ", "))"))
        .accessibilityAddTraits(.isHeader)
    }

    /// The sentence with its key figure in the accent colour. `highlight` is
    /// matched literally inside the sentence, so a figure the sentence does not
    /// contain simply leaves the line unstyled rather than altering the words.
    private var emphasised: Text {
        guard let highlight, !highlight.isEmpty,
              let range = sentence.range(of: highlight) else { return Text(sentence) }
        return Text(String(sentence[sentence.startIndex..<range.lowerBound]))
            + Text(highlight).foregroundColor(StoryStyle.focus)
            + Text(String(sentence[range.upperBound...]))
    }
}

// MARK: - Day

struct DayStoryColumn: View {
    @ObservedObject var store: SessionStore
    var openDestination: ((StorySheetKind) -> Void)? = nil

    var body: some View {
        ProjectedDayStoryColumn(store: store,
                                projection: store.storyDayProjection(on: store.selectedDay),
                                context: .main, openDestination: openDestination)
    }
}

/// What already stands beside a day's story, so its opening does not say it
/// again. The Day view's rail shows the day's recorded app use; History's
/// picked-period card shows the date, focus, sessions and app use; a History
/// row shows the date, focus and sessions.
enum DayStoryContext {
    case main, underRow
}

struct ProjectedDayStoryColumn: View {
    @ObservedObject var store: SessionStore
    let projection: StoryDayProjection
    let context: DayStoryContext
    /// History reads the day: no Start again, Remove, Pause or Stop.
    var isHistory = false
    var openDestination: ((StorySheetKind) -> Void)? = nil
    @StateObject private var disclosure = StoryDisclosureState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettingsSection) private var openSettingsSection
    /// The measurement disclosure's key in the day's shared open set.
    static let summaryKey = "summary"

    static func measurementTitle(isToday: Bool) -> String {
        isToday ? "How Daybook measures today" : "How this day was measured"
    }

    var body: some View {
        // Expand all includes the measurement disclosure.
        let expandable = (projection.summaryFacts.isEmpty ? [] : [Self.summaryKey])
            + DayStory.expandableIDs(in: projection.chronology, fold: store.engine.store.quietFold,
                                     hasMacAccount: store.macAccount(on: projection.date) != nil)
        VStack(alignment: .leading, spacing: Tokens.Space.xl) {
            if let note = projection.integrityNote { IntegrityNotice(note) }
            if !store.isTrackingEnabled, Calendar.current.isDateInToday(projection.date) {
                // Sessions are still logged, but nothing says which apps they
                // were in. Said here, once, rather than left to be inferred
                // from every card reading "no app recording".
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    IntegrityNotice("Record app use is off, so today's sessions have no app use. "
                                    + "Turn it on in Settings › Privacy & Data.")
                    Button("Open Settings") { SettingsWindow.open(openWindow) }
                        .buttonStyle(StoryLinkStyle())
                        .help("Open Settings › Privacy & Data to turn on Record app use")
                }
            }
            if context == .main {
                VStack(alignment: .leading, spacing: Tokens.Space.m) {
                    if projection.focused > 0 {
                        GoalExplanation(store: store, day: projection.date, overview: projection, facts: facts)
                            .id(projection.id)
                    } else {
                        StoryHeadline(eyebrow: isHistory ? "" : Tokens.longDate(projection.date),
                                      sentence: sentence, facts: facts)
                    }
                    if !isHistory, projection.isCurrentDay, let openDestination {
                        DaybookDestinations(open: openDestination)
                    }
                }
            } else if !facts.isEmpty {
                Text(facts.joined(separator: "  ·  "))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if context == .main, projection.isCurrentDay, !isHistory, store.isTrackingEnabled,
               let notice = store.ruleCoverageNotice(for: projection) {
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text(notice)
                        .font(Tokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                    if let openSettingsSection {
                        Button("Review automation") { openSettingsSection(.activities) }
                            .buttonStyle(StoryLinkStyle())
                    }
                }
            }
            StoryCorrectionNotice(store: store)
            if !projection.summaryFacts.isEmpty {
                let summaryOpen = disclosure.ids.contains(Self.summaryKey)
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    HStack(alignment: .center, spacing: Tokens.Space.s) {
                        Button {
                            withAnimation(Tokens.Motion.animation(
                                summaryOpen ? Tokens.Motion.dismiss : Tokens.Motion.reveal,
                                reduceMotion: reduceMotion)) {
                                if summaryOpen { disclosure.ids.remove(Self.summaryKey) }
                                else { disclosure.ids.insert(Self.summaryKey) }
                            }
                        } label: {
                            HStack(spacing: 6.zoomed) {
                                Image(systemName: "chevron.right")
                                    .font(Tokens.Typography.caption)
                                    .rotationEffect(.degrees(summaryOpen ? 90 : 0))
                                Text(Self.measurementTitle(isToday: projection.isCurrentDay))
                                Spacer(minLength: 0)
                            }
                            .font(Tokens.Typography.label)
                            .padding(.horizontal, Tokens.Space.s)
                            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                        .padding(.horizontal, -Tokens.Space.s)
                        .accessibilityValue(summaryOpen ? "Expanded" : "Collapsed")
                        if !expandable.isEmpty {
                            StoryExpandAllControl(disclosure: disclosure, ids: expandable)
                                .frame(height: AccessibilityMetrics.minimumTargetSize)
                        }
                    }
                    if summaryOpen {
                        VStack(alignment: .leading, spacing: 6.zoomed) {
                            ForEach(Array(projection.summaryFacts.enumerated()), id: \.offset) { _, fact in
                                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                                    Text("•").accessibilityHidden(true)
                                    Text(fact)
                                        .font(Tokens.Typography.body)
                                        .foregroundStyle(StoryStyle.supportingInk)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
                    }
                }
                .coachAnchor(.measured)
            } else if !expandable.isEmpty {
                HStack {
                    Spacer(minLength: 0)
                    StoryExpandAllControl(disclosure: disclosure, ids: expandable)
                }
            }
            DayStory(store: store, projection: projection, isHistory: isHistory, opened: disclosure)
                .coachAnchor(.storyColumn)
        }
        // Said from the column, which is always there: the notice itself
        // exists only while it has something to say.
        .announcesChanges(to: StoryCorrectionNotice.visibleError(in: store))
        .accessibilityIdentifier("story-day-content-\(projection.id)")
        .storyRenderEvidence(.dayStory)
    }

    /// A focus-led sentence; the longer evidence narrative remains available
    /// below the chronology rather than overwhelming the headline.
    private var sentence: String {
        StoryNarrative.day(focused: projection.focused,
                           tracked: projection.tracked,
                           sessions: projection.focusSessionCount,
                           rest: projection.recordedBreakSeconds,
                           isToday: projection.isCurrentDay)
    }

    private var facts: [String] {
        var parts: [String] = []
        if projection.focused > 0, projection.tracked > 0 {
            parts += StoryRailFigures.appUseFacts(store.storyUsageBreakdown(on: projection.date),
                                                  handsOn: store.storyHandsOnFocusSeconds(on: projection.date))
        } else if context == .underRow, projection.tracked > 0 {
            parts.append("\(Tokens.duration(projection.tracked)) recorded app use")
        }
        if projection.recordedBreakSeconds > 0 {
            parts.append("\(Tokens.duration(projection.recordedBreakSeconds)) recorded break")
        }
        let longest = projection.longestFocusStretch
        if longest > 0 { parts.append("Longest stretch \(Tokens.preciseDuration(longest))") }
        return parts
    }
}

/// Feedback remains outside the corrected row, so converting it to rest cannot
/// remove the recovery action along with its former focus controls.
struct StoryCorrectionNotice: View {
    @ObservedObject var store: SessionStore

    /// The failure the notice shows, when it shows one. Today's away prompt
    /// carries its own save error, and the line under the chrome shows any
    /// other, so the notice stays out of their way: one failure, one place.
    static func visibleError(in store: SessionStore) -> String? {
        guard store.focusOperationFailure == nil,
              let error = store.correctionError,
              !store.isToday || store.pendingAwaySaveError == nil else { return nil }
        return error
    }

    var body: some View {
        if let error = Self.visibleError(in: store) {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Text(error).fixedSize(horizontal: false, vertical: true)
                // Retry only while one can land; Dismiss stays reachable either way.
                HStack(spacing: Tokens.Space.m) {
                    if store.canRetryCorrection {
                        Button("Retry Saving") { store.retryLastCorrection() }
                            .buttonStyle(StoryLinkStyle())
                    }
                    Button("Dismiss") { store.dismissCorrectionError() }
                        .buttonStyle(StoryLinkStyle(tint: store.canRetryCorrection
                                                    ? StoryStyle.supportingInk : StoryStyle.action))
                }
            }
            .font(Tokens.Typography.body)
            .padding(Tokens.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tokens.Colour.attention.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.well))
        }
    }
}
