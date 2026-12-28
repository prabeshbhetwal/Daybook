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
                Text(durations: facts.joined(separator: "  ·  "))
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
    var nameSuggester: NameSuggester? = nil
    var settings: SettingsModel? = nil
    /// Opens the review of the displayed day.
    var onReview: ((Date) -> Void)? = nil
    var scrollToEntry: ((String) -> Void)? = nil

    var body: some View {
        ProjectedDayStoryColumn(store: store,
                                projection: store.storyDayProjection(on: store.selectedDay),
                                context: .main, nameSuggester: nameSuggester, settings: settings,
                                onReview: onReview, scrollToEntry: scrollToEntry)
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
    /// History reads the day: no Start again, Pause or Stop.
    var isHistory = false
    var nameSuggester: NameSuggester? = nil
    var settings: SettingsModel? = nil
    /// Offered beside the date: under the timeline it moved further away with
    /// every session.
    var onReview: ((Date) -> Void)? = nil
    var scrollToEntry: ((String) -> Void)? = nil
    @StateObject private var disclosure = StoryDisclosureState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettingsSection) private var openSettingsSection
    /// The measurement disclosure's key in the day's shared open set.
    static let summaryKey = "summary"

    static func measurementTitle(isToday: Bool) -> String {
        isToday ? "How Daybook measures today" : "How this day was measured"
    }

    private var offersNameSuggestions: Bool {
        projection.isCurrentDay && !isHistory && nameSuggester != nil
    }

    var body: some View {
        // Expand All opens the day's own cards. How it was measured is help
        // text, and opens only from its own button.
        let expandable = DayStory.expandableIDs(in: projection.chronology, fold: store.engine.store.quietFold,
                                                hasMacAccount: store.macAccount(on: projection.date) != nil,
                                                isExplained: { store.gapAnatomy(of: $0).isExplained })
        VStack(alignment: .leading, spacing: Tokens.Space.xl) {
            if let note = projection.integrityNote { IntegrityNotice(note, isInformation: true) }
            if !store.isTrackingEnabled, Calendar.current.isDateInToday(projection.date) {
                // Sessions are still logged, but nothing says which apps they
                // were in. Said here, once, rather than left to be inferred
                // from every card reading "no app recording".
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    IntegrityNotice("Record app use is off, so today's sessions have no app use. "
                                    + "Turn it on in Settings › Privacy & Data.")
                    Button("Open Settings") {
                        if let openSettingsSection { openSettingsSection(.tracking) }
                        else { SettingsWindow.open(openWindow) }
                    }
                        .buttonStyle(StoryLinkStyle())
                        .help("Open Settings › Privacy & Data to turn on Record app use")
                }
            }
            if context == .main {
                dayMasthead(expandable: expandable)
            } else if !facts.isEmpty {
                Text(durations: facts.joined(separator: "  ·  "))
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
                        Button("Review Automation") { openSettingsSection(.activities) }
                            .buttonStyle(StoryLinkStyle())
                    }
                }
            }
            StoryCorrectionNotice(store: store)
            if context == .underRow, !expandable.isEmpty || !projection.summaryFacts.isEmpty {
                HStack {
                    if !projection.summaryFacts.isEmpty { measurementControl(showsTitle: true) }
                    Spacer(minLength: 0)
                    if !expandable.isEmpty { expandAll(expandable) }
                }
                .coachAnchor(.measured)
            }
            if disclosure.ids.contains(Self.summaryKey) {
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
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
            DayStory(store: store, projection: projection, isHistory: isHistory, opened: disclosure)
                .coachAnchor(.storyColumn)
            if projection.isCurrentDay, !isHistory, let settings {
                NameCategoryNotice(store: store, settings: settings)
            }
            if offersNameSuggestions, let nameSuggester {
                NameSuggestionNotice(suggester: nameSuggester, store: store, chronology: projection.chronology)
            }
        }
        // The column is mounted before the first offer, when the notice has no content.
        .task(id: offersNameSuggestions ? store.nameSuggestionKey : nil) {
            if offersNameSuggestions { nameSuggester?.refresh() }
        }
        .onChange(of: store.appleIntelligenceEnabled) { _, enabled in
            if !enabled { nameSuggester?.cancelAll() }
            else if offersNameSuggestions { nameSuggester?.refresh() }
        }
        // Said from the column, which is always there: the notice itself
        // exists only while it has something to say.
        .announcesChanges(to: StoryCorrectionNotice.visibleError(in: store))
        .accessibilityIdentifier("story-day-content-\(projection.id)")
        .storyRenderEvidence(.dayStory)
    }

    private func dayMasthead(expandable: [String]) -> some View {
        ViewThatFits(in: .horizontal) {
            if let ribbon = store.dayRibbon(for: projection) {
                HStack(spacing: Tokens.Space.m) {
                    dateHeading.fixedSize()
                    DayRibbonView(ribbon: ribbon, open: scrollToEntry == nil ? nil : revealEntry)
                        .frame(minWidth: 96.zoomed, maxWidth: .infinity)
                    mastheadActions(expandable)
                }
            }
            HStack(spacing: Tokens.Space.s) {
                dateHeading.fixedSize()
                Spacer(minLength: Tokens.Space.s)
                mastheadActions(expandable)
            }
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                dateHeading
                mastheadActions(expandable)
            }
        }
        .coachAnchor(.measured)
    }

    private func revealEntry(_ id: String) {
        let fold = store.engine.store.quietFold
        let rows = projection.chronology.groupingQuietRuns(minimumRun: fold == 0 ? Int.max : max(2, fold))
        let nested = DayStory.nestingMidSessionBreaks(rows, store: store)
        if let owner = nested.breaksBySessionKey.first(where: { _, breaks in
            breaks.contains { node in
                StoryMoment.entry(.rest(node.rest)).id == id
                    || node.receipt.map { "decision-\($0.id.uuidString)" } == id
            }
        })?.key {
            disclosure.ids.insert(owner)
            scrollToEntry?(owner)
            return
        }
        if let group = rows.first(where: { row in
            if case .quiet(let run) = row { return run.moments.contains { $0.id == id } }
            return false
        }) {
            disclosure.ids.insert(group.id)
            disclosure.ids.insert(id)
            scrollToEntry?(group.id)
            // The original row gets its scroll target once the group lays out.
            DispatchQueue.main.async { scrollToEntry?(id) }
        } else {
            disclosure.ids.insert(id)
            scrollToEntry?(id)
        }
    }

    private var dateHeading: some View {
        Text(Tokens.longDate(projection.date))
            .font(Tokens.Typography.heading)
            .accessibilityAddTraits(.isHeader)
    }

    /// The one action has the button; the method is a mark with its question
    /// in the tooltip, not a sentence beside the date.
    private func mastheadActions(_ expandable: [String]) -> some View {
        HStack(spacing: Tokens.Space.s) {
            if !projection.summaryFacts.isEmpty { measurementControl(showsTitle: false) }
            if !expandable.isEmpty { expandAll(expandable) }
            if let onReview {
                Button("Review Day") { onReview(projection.date) }
                    .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                    .help("See what stood out and what is still open")
                    .padding(.leading, Tokens.Space.xs)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func expandAll(_ expandable: [String]) -> some View {
        StoryExpandAllControl(disclosure: disclosure, ids: expandable)
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
    }

    private func measurementControl(showsTitle: Bool) -> some View {
        let isOpen = disclosure.ids.contains(Self.summaryKey)
        let title = Self.measurementTitle(isToday: projection.isCurrentDay)
        return Button {
            withAnimation(Tokens.Motion.animation(isOpen ? Tokens.Motion.dismiss : Tokens.Motion.reveal,
                                                  reduceMotion: reduceMotion)) {
                if isOpen { disclosure.ids.remove(Self.summaryKey) }
                else { disclosure.ids.insert(Self.summaryKey) }
            }
        } label: {
            HStack(spacing: Tokens.Space.xs) {
                Image(systemName: isOpen ? "info.circle.fill" : "info.circle")
                    .font(Tokens.Typography.control)
                if showsTitle { Text(title).font(Tokens.Typography.label) }
            }
            .padding(.horizontal, Tokens.Space.xs)
            .frame(minWidth: AccessibilityMetrics.minimumTargetSize,
                   minHeight: AccessibilityMetrics.minimumTargetSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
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
