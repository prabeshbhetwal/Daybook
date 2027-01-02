import SwiftUI

/// One resumable action. Keeping the source identity explicit lets both Focus
/// surfaces render the same bounded order while choosing their own density.
enum FocusContinuationRow: Equatable, Identifiable {
    case thread(ThreadSummary)
    case quickStart(QuickStart)

    var id: String {
        switch self {
        case .thread(let thread): return "thread-\(thread.id.uuidString)"
        case .quickStart(let quick): return "quick-\(quick.id)"
        }
    }
}

/// Continuation selection is a presentation rule, not session accounting.
/// Recent threads are more faithful continuations than history-derived quick
/// starts, and the Focus surfaces are deliberately capped at three actions.
enum FocusContinuationSource {
    static func rows(threads: [ThreadSummary],
                     quickStarts: [QuickStart],
                     limit: Int,
                     featured: FocusNextStep? = nil,
                     parked: [ParkedWorkItem] = [],
                     excluding current: (name: String, workType: WorkType)? = nil) -> [FocusContinuationRow] {
        let count = min(3, max(0, limit)) - (featured == nil ? 0 : 1) - (parked.isEmpty ? 0 : 1)
        guard count > 0 else { return [] }
        // The saved reminder and parked work card already offer their own
        // actions. Never repeat the same thread or offer a conflicting quick
        // start beside them.
        let featuredKey = featured.map { ContinuationPolicy.activityKey(name: $0.source.name, workType: $0.source.workType) }
        let parkedThreads = Set(parked.map(\.threadID))
        let parkedKeys = Set(parked.map(\.activityKey))
        let currentKey = current.map { ContinuationPolicy.activityKey(name: $0.name, workType: $0.workType) }
        let otherThreads = threads.filter { thread in
            if parkedThreads.contains(thread.threadID) { return false }
            let key = ContinuationPolicy.activityKey(name: thread.name, workType: thread.workType)
            if parkedKeys.contains(key) { return false }
            guard let featuredKey else { return true }
            return thread.threadID != featured?.source.threadID && key != featuredKey
        }
        if !otherThreads.isEmpty {
            return otherThreads.prefix(count).map(FocusContinuationRow.thread)
        }
        // While a session runs, the row for that same activity is the one
        // thing the list must not offer: "switch to what you are doing" is
        // not an action.
        let offered = quickStarts.filter { quick in
            let key = ContinuationPolicy.activityKey(name: quick.name, workType: quick.workType)
            return key != featuredKey && !parkedKeys.contains(key) && key != currentKey
        }
        return offered.prefix(count).map(FocusContinuationRow.quickStart)
    }
}

/// Up to three next actions below the hero. It intentionally chooses one
/// source: current-day threads when any exist, otherwise history-derived quick
/// starts. Mixing the two makes a continuation look equivalent to a guess.
///
/// Idle, a row starts work. Running, the same tap ends the current stretch
/// and begins the named one — so the section says "Switch to", the rows say
/// "Switch", and the activity already running is not among them. The panel
/// used to keep "Quick start · Start · Start · Start" under a live timer, an
/// idle panel wearing a clock.
struct FocusContinuations: View {
    @ObservedObject var store: SessionStore
    /// A renamed or re-iconed category redraws these rows on its own.
    @ObservedObject private var catalog = WorkTypeCatalog.shared
    var limit = 3
    var compact = false
    /// The menu-bar panel adds a plus to the header while a session runs. Idle,
    /// the hero above already is the new-session form.
    var offersNewSession = false

    private var isSwitching: Bool { !store.isIdle }

    var body: some View {
        let featured = store.focusNextStep
        let parked = store.isIdle && !store.automationWaits ? store.parkedWork : []
        let visibleParked = store.isIdle && !store.automationWaits ? store.visibleParkedWork(on: .popover) : []
        let rows = FocusContinuationSource.rows(
            threads: store.continuableThreads, quickStarts: store.quickStarts,
            limit: limit - (store.startableMeeting == nil ? 0 : 1),
            featured: featured, parked: parked,
            excluding: isSwitching ? (store.activeIntent, store.activeWorkType) : nil)
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            // Idle, the meeting leads the panel; running, it leads "Switch to".
            if !isSwitching { MeetingUnderWayRow(store: store, compact: compact) }
            FocusNextSteps(store: store, surface: .popover, compact: compact)
            if !rows.isEmpty || (featured == nil && visibleParked.isEmpty && (isSwitching || store.startableMeeting == nil)) {
                if featured != nil || !visibleParked.isEmpty || store.nextStepPrompt != nil {
                    Divider().padding(.vertical, Tokens.Space.xs)
                }
                HStack(spacing: Tokens.Space.xs) {
                    SectionHeader(title: rowsTitle(rows), compact: compact)
                    if offersNewSession && isSwitching {
                        PopoverNewSessionButton(store: store).sittingOnTrailingEdge()
                    }
                }
                .padding(.bottom, offersNewSession && isSwitching ? 0 : Tokens.Space.xs)
                if isSwitching { MeetingUnderWayRow(store: store, compact: compact) }
                if rows.isEmpty {
                    if store.startableMeeting == nil {
                        Text(isSwitching
                             ? "Names you start will be here to switch to next time."
                             : "Sessions you start appear here.")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    ForEach(rows) { row in continuation(row) }
                }
            }
        }
    }

    private func rowsTitle(_ rows: [FocusContinuationRow]) -> String {
        if isSwitching { return "Switch to" }
        if case .thread? = rows.first { return "Continue" }
        if !store.quickStarts.isEmpty { return "Quick start" }
        return "Your next focus"
    }

    @ViewBuilder private func continuation(_ row: FocusContinuationRow) -> some View {
        switch row {
        case .thread(let thread):
            let apps = store.threadApps(thread)
            let fitReason = isSwitching
                ? nil
                : BeforeMeetingPresentation.threadFitReason(card: store.beforeMeetingCard, thread: thread)
            continuationButton(enabled: !thread.isRunning,
                               action: { store.continueThread(thread) }) {
                FocusContinuationLabel(
                    title: thread.workType.sessionTitle(named: thread.name),
                    detail: threadDetail(thread, apps: apps, fitReason: fitReason),
                    shorterDetails: FocusContinuationDetail.shorter(
                        category: thread.workType.displayName, app: apps.primary?.appName, note: fitReason),
                    action: thread.isRunning ? .current
                        : isSwitching ? .switchTo : .duration(thread.totalWorked),
                    workType: thread.workType, compact: compact)
            }
            // Idle, the row's trailing edge is a duration, so nothing spoken
            // said what pressing it does.
            .accessibilityHint(thread.isRunning ? ""
                               : isSwitching ? "Switches to this activity"
                               : "Continues this activity")
        case .quickStart(let quick):
            let key = ContinuationPolicy.activityKey(name: quick.name, workType: quick.workType)
            let hasHistory = store.currentContinuationIndex.latestByActivity[key] != nil
            continuationButton(enabled: true, action: { store.startQuick(quick) }) {
                FocusContinuationLabel(title: quick.name,
                                       detail: quick.workType.displayName,
                                       action: isSwitching ? .switchTo : hasHistory ? .startAgain : .start,
                                       workType: quick.workType, compact: compact)
            }
            .accessibilityHint(isSwitching
                               ? "Ends the current session and switches to this activity"
                               : hasHistory ? "Starts a new session from now" : "Starts this activity")
        }
    }

    @ViewBuilder private func continuationButton<Label: View>(
        enabled: Bool,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        if enabled {
            Button(action: action, label: label)
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
        } else {
            label()
        }
    }

    private func threadDetail(_ thread: ThreadSummary, apps: ThreadApps, fitReason: String?) -> String {
        FocusContinuationDetail.full(category: thread.workType.displayName,
                                     app: apps.primary?.appName, stretches: thread.segments, note: fitReason)
    }
}

/// The meeting under way, ready to start in one tap, already named.
struct MeetingUnderWayRow: View {
    @ObservedObject var store: SessionStore
    var compact = false

    var body: some View {
        if let meeting = store.startableMeeting {
            let switches = !store.isIdle
            Button { store.startMeeting(meeting) } label: {
                FocusContinuationLabel(title: meeting.title, detail: detail, shorterDetails: [shortDetail],
                                       action: switches ? .switchTo : .start,
                                       workType: store.meetingWorkType, compact: compact)
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
            .accessibilityHint(switches ? "Ends the current session and switches to this meeting"
                                        : "Starts a session for this meeting")
        }
    }

    private var shortDetail: String {
        let minutes = store.calendarGlance?.underWayMinutes ?? 0
        return minutes > 0 ? "Started \(Tokens.duration(TimeInterval(minutes * 60))) ago" : "Starting now"
    }

    private var detail: String { "In your calendar · \(shortDetail)" }
}

/// A row's second line, whole and then in the order it gives things up where it
/// does not fit: the count of stretches first, then the app. A name cut to
/// "Chrome ·…" says less than no name.
enum FocusContinuationDetail {
    static func full(category: String, app: String?, stretches: Int, note: String? = nil) -> String {
        var parts = [category]
        if let app { parts.append(app) }
        if stretches > 1 { parts.append("\(stretches) stretches") }
        if let note { parts.append(note) }
        return parts.joined(separator: " · ")
    }

    static func shorter(category: String, app: String?, note: String? = nil) -> [String] {
        var variants: [String] = []
        if let note {
            if let app { variants.append("\(category) · \(app) · \(note)") }
            variants.append("\(category) · \(note)")
            variants.append(note)
        }
        if let app { variants.append(category + " · " + app) }
        variants.append(category)
        return variants
    }
}

/// What the row's trailing edge says the tap will do.
enum FocusContinuationAction: Equatable {
    case start
    case startAgain
    case switchTo
    case duration(TimeInterval)
    case current
}

private struct FocusContinuationLabel: View {
    let title: String
    let detail: String
    var shorterDetails: [String] = []
    let action: FocusContinuationAction
    let workType: WorkType
    let compact: Bool

    var body: some View {
        HStack(spacing: Tokens.Space.m) {
            // The work type as a tinted mark, the way the story colours it.
            WorkTypeMark(workType: workType)
            VStack(alignment: .leading, spacing: 2.zoomed) {
                Text(title)
                    .font(compact ? Tokens.Typography.compactRowTitle : Tokens.Typography.rowTitle)
                    .lineLimit(1)
                ViewThatFits(in: .horizontal) {
                    ForEach(Array(([detail] + shorterDetails).enumerated()), id: \.offset) { _, words in
                        Text(words).fixedSize()
                    }
                    Text(shorterDetails.last ?? detail)
                }
                .font(compact ? Tokens.Typography.meta : Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .lineLimit(1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(detail)
            }
            .layoutPriority(1)
            Spacer(minLength: Tokens.Space.s)
            trailing.fixedSize()
        }
        .padding(.horizontal, Tokens.Space.s)
        .frame(minHeight: compact ? 40.zoomed : 46.zoomed)
        .contentShape(Rectangle())
        .help(rowHelp)
        .accessibilityElement(children: .combine)
    }

    private var rowHelp: String {
        switch action {
        case .startAgain: return "Start Again in a new session"
        case .start: return "Start \(title) · \(detail)"
        case .switchTo: return "Switch to \(title) · \(detail)"
        case .duration: return "Continue \(title) · \(detail)"
        case .current: return "\(title) · \(detail)"
        }
    }

    @ViewBuilder private var trailing: some View {
        switch action {
        case .start, .startAgain, .switchTo:
            // A verb in a quiet pill: the row is the button, this says what
            // pressing it does.
            // The blue ink made for text on the blue tint: the action blue
            // on its own tint was under 4.5:1 on some surfaces.
            Text(action == .startAgain ? "Start Again" : action == .start ? "Start" : "Switch")
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.ink(.blue))
                .padding(.horizontal, Tokens.Space.m)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .background(StoryStyle.focus.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        case .duration(let seconds):
            Text(durations: Tokens.preciseDuration(seconds))
                .font(Tokens.Typography.body.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
        case .current:
            Text("Current")
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.supportingInk)
        }
    }
}

/// A break reminder is supporting context, never a competing card. While a
/// break runs the hero is the break, and this line has nothing to add.
struct FocusBreakLine: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var clock: SessionClockModel

    init(store: SessionStore) {
        self.store = store
        self.clock = store.clock
    }

    var body: some View {
        let _ = clock.breakCountdown
        if !store.isOnBreak {
            // Short of room the eye goes and the number stays.
            ViewThatFits(in: .horizontal) {
                Label(store.breakLabel,
                      systemImage: store.isBreakDue ? "figure.walk" : "eye")
                    .fixedSize()
                Text(store.breakLabel)
            }
                .font(Tokens.Typography.body)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(store.isBreakDue
                                 ? AnyShapeStyle(StoryStyle.attentionInk)
                                 : AnyShapeStyle(StoryStyle.supportingInk))
                .lineLimit(1)
                .help(store.breakLabel)
                .accessibilityLabel(DurationText.spoken(in: "Break status: \(store.breakLabel)"))
        }
    }
}
