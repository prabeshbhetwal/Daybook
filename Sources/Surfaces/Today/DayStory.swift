import SwiftUI

private struct StoryEntryInitiallyOpenKey: EnvironmentKey {
    static let defaultValue = false
}

private struct StoryAgentGroupsInitiallyOpenKey: EnvironmentKey {
    static let defaultValue = false
}

private struct FocusExpandsEntryDetailsKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PickedSessionThreadKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

/// Which story rows are open. Owned by the column so the header's Expand all
/// and the rows' own chevrons move the same set.
final class StoryDisclosureState: ObservableObject {
    @Published var ids: Set<String> = []
    private var pendingRibbonScroll: (id: String, scroll: (String) -> Void)?

    func revealRibbonEntry(_ id: String, rows: [StoryTimelineRow], nestedOwner: String?,
                           scroll: @escaping (String) -> Void) {
        pendingRibbonScroll = nil
        if let nestedOwner {
            ids.insert(nestedOwner)
            scroll(nestedOwner)
            return
        }
        if let group = rows.first(where: { row in
            if case .quiet(let run) = row { return run.moments.contains { $0.id == id } }
            return false
        }), !ids.contains(group.id) {
            pendingRibbonScroll = (id, scroll)
            ids.formUnion([group.id, id])
            scroll(group.id)
        } else {
            ids.insert(id)
            scroll(id)
        }
    }

    func ribbonEntryMounted(_ id: String) {
        guard let pending = pendingRibbonScroll, pending.id == id else { return }
        pendingRibbonScroll = nil
        pending.scroll(id)
    }
}

/// One link that opens or closes every session and folded quiet run in the
/// day. It reads "Collapse All" whenever any of them is open, and "Expand All"
/// only when none is.
struct StoryExpandAllControl: View {
    @ObservedObject var disclosure: StoryDisclosureState
    let ids: [String]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Whether the link would close rows: any of its rows is open.
    static func closes(_ ids: [String], open: Set<String>) -> Bool {
        ids.contains(where: open.contains)
    }

    private var allOpen: Bool { Self.closes(ids, open: disclosure.ids) }

    var body: some View {
        Button(allOpen ? "Collapse All" : "Expand All") {
            let opening = !allOpen
            withAnimation(Tokens.Motion.animation(opening ? Tokens.Motion.reveal : Tokens.Motion.dismiss,
                                                  reduceMotion: reduceMotion)) {
                if opening { disclosure.ids.formUnion(ids) } else { disclosure.ids.subtract(ids) }
            }
        }
        .buttonStyle(StoryLinkStyle())
        .disabled(ids.isEmpty)
        .help(allOpen ? "Close every session in the day" : "Open every session in the day")
        .accessibilityLabel(allOpen ? "Collapse all sessions" : "Expand all sessions")
    }
}

/// The live fields supplied to one session card. Kept as a value so the
/// explicit projected date and the visible controls cannot drift apart.
struct DayStorySessionPresentation: Equatable {
    let liveStatus: String?
    /// The day's total for the running activity across its stretches. Here
    /// rather than in the one-line toolbar, where a narrow window cut it off.
    let threadSummary: String?
    let pauseTitle: String
    let canControl: Bool
    /// The clock is running: the halo around the session's dot says so.
    let clockRuns: Bool

    static func make(session: DaySession,
                     isCurrentStoryDay: Bool,
                     store: SessionStore) -> DayStorySessionPresentation {
        let showsLiveState = session.isRunning && isCurrentStoryDay
        let isActiveThread = session.threadID == store.engine.activeThreadID
        let canControl = session.isRunning && isCurrentStoryDay
            && store.engine.state != .idle
            && isActiveThread
            && !store.hasUnresolvedAwayDecision
        let status = store.sessionStatus
        return DayStorySessionPresentation(
            liveStatus: showsLiveState ? status.words : nil,
            threadSummary: showsLiveState && isActiveThread ? store.threadSummaryLine : nil,
            pauseTitle: store.isAway ? "I'm Back" : store.isPaused ? "Resume" : "Pause",
            canControl: canControl,
            clockRuns: showsLiveState && status == .running)
    }
}

extension EnvironmentValues {
    var storyAgentGroupsInitiallyOpen: Bool {
        get { self[StoryAgentGroupsInitiallyOpenKey.self] }
        set { self[StoryAgentGroupsInitiallyOpenKey.self] = newValue }
    }
    /// The session the sidebar describes, so the day can mark its cards.
    var pickedSessionThread: UUID? {
        get { self[PickedSessionThreadKey.self] }
        set { self[PickedSessionThreadKey.self] = newValue }
    }

    /// Opens session entries on appearance. Carries the reader's preference,
    /// and the snapshot harness sets it to show an opened entry.
    var storyEntryInitiallyOpen: Bool {
        get { self[StoryEntryInitiallyOpenKey.self] }
        set { self[StoryEntryInitiallyOpenKey.self] = newValue }
    }

    /// The reader's preference for whether entries open with their detail
    /// already showing.
    var focusExpandsEntryDetails: Bool {
        get { self[FocusExpandsEntryDetailsKey.self] }
        set { self[FocusExpandsEntryDetailsKey.self] = newValue }
    }
}

/// The day told top to bottom: every session, rest and unresolved gap as one
/// entry on a single rule. A gap is an entry too, so unrecorded time is part of
/// the day rather than a hole in it. Each entry opens in place — nothing here
/// navigates away.
struct DayStory: View {
    @ObservedObject var store: SessionStore
    var projection: StoryDayProjection? = nil
    /// History reads a day. Its cards keep the corrections a record carries
    /// — name, category, note, the full report — and drop what starts,
    /// controls or removes a session; that is the dashboard's.
    var isHistory = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Entries the reader has opened. A reading aid, not state the product
    /// remembers; the column owns it so its header can open them all.
    @ObservedObject var opened: StoryDisclosureState
    /// Optional deep-link into Settings › App categories for a given app name.
    var onManageAppCategory: ((String) -> Void)? = nil
    @Environment(\.openAppCategories) private var openAppCategories
    @Environment(\.storyEntryInitiallyOpen) private var entryInitiallyOpen
    @Environment(\.storyAgentGroupsInitiallyOpen) private var agentGroupsInitiallyOpen
    @Environment(\.focusExpandsEntryDetails) private var expandsDetails
    @Environment(\.focusShowsTimelineLabels) private var showsTimes
    @Environment(\.focusInterfaceDensity) private var density
    @Environment(\.pickedSessionThread) private var pickedThread

    /// The gutter that carries the clock times, and the rule beside it.
    private var timeColumn: CGFloat { 62.zoomed }
    private var railColumn: CGFloat { 22.zoomed }

    private var moments: [StoryMoment] {
        (projection?.chronology ?? store.storyTimelineItems).compactMap { item in
            if case .moment(let moment) = item { return moment }
            return nil
        }
    }

    /// The "What the Mac did" card's key in the day's shared open set.
    static let macAccountKey = "mac-account"

    /// Every row that can be opened: each session, and each folded run of
    /// quiet rows. The same keys the rows themselves toggle.
    /// Everything on the day that opens: session cards, loose app use, the
    /// folded quiet runs, and the app use inside those runs, so Expand all
    /// leaves nothing closed.
    static func expandableIDs(in entries: [StoryTimelineItem], fold: Int = FocusConstants.defaultQuietFold,
                              hasMacAccount: Bool = false,
                              isExplained: (DateInterval) -> Bool = { _ in false }) -> [String] {
        // "What the Mac did" sits under the story and opens with it.
        var ids: [String] = hasMacAccount ? [macAccountKey] : []
        for row in entries.groupingQuietRuns(minimumRun: fold == 0 ? Int.max : max(2, fold)) {
            switch row {
            case .item(let item):
                if case .moment(.entry(.session)) = item { ids.append(item.id) }
                if case .moment(.appUse) = item { ids.append(item.id) }
                if case .moment(.agent) = item { ids.append(item.id) }
                if case .moment(.unrecorded(let span, let reason)) = item,
                   StoryGapCard.unfolds(reason, isExplained: isExplained(span)) {
                    ids.append(item.id)
                }
            case .machineRun(let run):
                ids.append(run.id)
            case .quiet(let run):
                ids.append("quiet-" + run.id)
                for moment in run.moments {
                    if case .appUse = moment { ids.append(StoryTimelineItem.moment(moment).id) }
                    if case .unrecorded(let span, let reason) = moment,
                       StoryGapCard.unfolds(reason, isExplained: isExplained(span)) {
                        ids.append(StoryTimelineItem.moment(moment).id)
                    }
                }
            }
        }
        return ids
    }

    /// Pure presentation pass: moves any recorded break strictly contained
    /// inside a session's spans into that session's chronological tree so
    /// mid-session breaks sit right where they happened instead of floating
    /// separately above the session card. Leaves `StoryChronology` and
    /// `storyTimelineItems` untouched.
    static func nestingMidSessionBreaks(_ rows: [StoryTimelineRow], store: SessionStore)
        -> (rows: [StoryTimelineRow], breaksBySessionKey: [String: [SessionChronologyTree.BreakNode]]) {
        let sessions: [(key: String, spans: [DateInterval])] = rows.compactMap { row in
            guard case .item(.moment(.entry(.session(let session)))) = row else { return nil }
            let key = StoryMoment.entry(.session(session)).id
            let spans = session.spans.isEmpty
                ? [DateInterval(start: session.start, end: max(session.start, session.end))]
                : session.spans
            return (key, spans)
        }
        guard !sessions.isEmpty else { return (rows, [:]) }

        var kept: [StoryTimelineRow] = []
        var nested: [String: [SessionChronologyTree.BreakNode]] = [:]
        kept.reserveCapacity(rows.count)

        for row in rows {
            let candidate: SessionChronologyTree.BreakNode?
            switch row {
            case .item(.moment(.entry(.rest(let rest)))):
                candidate = SessionChronologyTree.BreakNode(rest: rest, receipt: nil)
            case .item(.decision(let receipt, let range)) where receipt.decision == .tookBreak:
                if let insertedID = receipt.insertedRecord?.id,
                   let current = store.legacyBreakRecord(id: insertedID) {
                    let rest = RestEntry(id: current.id, name: current.name,
                                         start: range.start, end: range.end)
                    candidate = SessionChronologyTree.BreakNode(rest: rest, receipt: receipt)
                } else {
                    candidate = nil
                }
            default:
                candidate = nil
            }
            if let brk = candidate,
               let owner = sessions.first(where: { session in
                   session.spans.contains { span in
                       brk.rest.start >= span.start && brk.rest.end <= span.end
                           && (brk.rest.start > span.start || brk.rest.end < span.end)
                   }
               }) {
                nested[owner.key, default: []].append(brk)
            } else {
                kept.append(row)
            }
        }
        return (kept, nested)
    }

    /// Interleave pins only after folding and nesting. A plug change can't
    /// split a quiet run, displace the live session or add time to the day.
    enum Line: Identifiable {
        case row(StoryTimelineRow)
        case power(StoryPowerTrace.Change)

        var id: String {
            switch self {
            case .row(let row): return row.id
            case .power(let change): return "power-" + change.id.uuidString
            }
        }

        var order: Date {
            switch self {
            case .row(.item(let item)): return item.isLive ? .distantFuture : item.start
            case .row(.quiet(let run)): return run.moments.first?.start ?? .distantPast
            case .row(.machineRun(let run)): return run.pins.first?.event.at ?? .distantPast
            case .power(let change): return change.at
            }
        }

        static func merging(_ rows: [StoryTimelineRow], changes: [StoryPowerTrace.Change]) -> [Line] {
            let lines = rows.map(Line.row)
            guard !changes.isEmpty else { return lines }
            return (lines + changes.map(Line.power)).sorted { $0.order > $1.order }
        }
    }

    var body: some View {
        // Lazy: a long day builds the rows in view, not every row at once.
        // The stack is inside the column's ScrollView, so nothing pins.
        LazyVStack(alignment: .leading, spacing: 0) {
            let entries = projection?.chronology ?? store.storyTimelineItems
            let fold = store.engine.store.quietFold
            let rawRows = entries.groupingQuietRuns(minimumRun: fold == 0 ? Int.max : max(2, fold))
            let nested = Self.nestingMidSessionBreaks(rawRows, store: store)
            let trace = store.storyPower(on: projection?.date ?? store.selectedDay)
            let rows = Line.merging(nested.rows, changes: trace.changes)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                let isFirst = index == 0
                let isLast = index == rows.count - 1
                switch row {
                case .power(let change):
                    let pin = StoryPin(symbol: change.reading.symbolName, tint: StoryStyle.supportingInk)
                    let time = Tokens.timeOfDayOnly(change.at)
                    storyRow(time: change.at, tint: pin.tint, dotSize: 5.zoomed, pin: pin,
                             isFirst: isFirst, isLast: isLast, bottomPadding: Tokens.Space.xs) {
                        Text(showsTimes ? change.title : time + " · " + change.title)
                            .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                            .padding(.vertical, StoryStyle.openRowPadding(for: density))
                            .timingTip(time + " · " + change.title, change.reading.spoken)
                            .accessibilityLabel(time + ", " + change.title + ", " + change.reading.spoken)
                    }
                case .row(.item(let item)):
                    timelineRow(item, trace: trace, nestedBreaks: nested.breaksBySessionKey,
                                isFirst: isFirst, isLast: isLast)
                case .row(.quiet(let run)):
                    quietRow(run, trace: trace, isFirst: isFirst, isLast: isLast)
                case .row(.machineRun(let run)):
                    storyRow(time: run.pins.first?.event.at ?? store.selectedDay, tint: .secondary, // ink: quiet, a dot on the story's rule
                             dotSize: 5.zoomed, pin: run.ruleKind?.pin, isFirst: isFirst, isLast: isLast) {
                        StoryMachineRunCard(run: run, isOpen: opened.ids.contains(run.id),
                                            onToggle: { toggle(run.id) })
                    }
                }
            }
            if entries.isEmpty { empty }
            if let account = store.macAccount(on: projection?.date ?? store.selectedDay) {
                DayMachineEvents(account: account, isOpen: opened.ids.contains(Self.macAccountKey),
                                 onToggle: { toggle(Self.macAccountKey) })
                    .padding(.leading, (showsTimes ? timeColumn : 0) + railColumn)
                    .padding(.top, Tokens.Space.s)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: openInitialEntries)
        .onChange(of: store.dayOffset) {
            opened.ids.removeAll()
            openInitialEntries()
        }
        .onChange(of: projection?.id) {
            opened.ids.removeAll()
            openInitialEntries()
        }
        .onChange(of: expandsDetails) {
            opened.ids.removeAll()
            openInitialEntries()
        }
        .onChange(of: store.engine.activeThreadID) { openRunningEntry() }
    }

    /// A run of quiet intervals as one row. Open, it shows every original row
    /// unchanged — the time is never hidden, only folded.
    @ViewBuilder private func quietRow(_ run: StoryQuietRun, trace: StoryPowerTrace,
                                       isFirst: Bool, isLast: Bool) -> some View {
        let key = "quiet-" + run.id
        let isOpen = opened.ids.contains(key)
        let power = run.span.flatMap { store.ambientPowerSummary(within: $0, trace: trace) }
        // The run's own start, as every other row shows: the newest stretch
        // comes first, and its start read hours too late.
        storyRow(time: run.span?.start ?? store.selectedDay,
                 tint: .secondary, dotSize: 5.zoomed, isFirst: isFirst, isLast: isLast) { // ink: quiet, a dot on the story's rule
            Button { toggle(key) } label: {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Text(run.summary)
                        if let power {
                            Label(power.headline, systemImage: power.symbolName)
                            if isOpen, let detail = power.detail { Text(detail) }
                        }
                    }
                    .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                    Spacer(minLength: Tokens.Space.xs)
                    StoryRowDuration(text: nil, isOpen: isOpen)
                }
                .padding(.vertical, StoryStyle.openRowPadding(for: density))
                .padding(.trailing, StoryStyle.entryInsets(for: density).trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true))
            .accessibilityLabel(DurationText.spoken(in: (run.span.map { "\(run.summary), \(Tokens.timeRange($0.start, $0.end))" }
                                ?? run.summary) + (power.map { ". Power, " + $0.spokenSummary } ?? "")))
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .accessibilityHint(isOpen ? "Fold these stretches" : "Show these stretches")
        }
        if isOpen {
            ForEach(Array(run.moments.enumerated()), id: \.element.id) { index, moment in
                timelineRow(.moment(moment), trace: trace, isFirst: false,
                            isLast: isLast && index == run.moments.count - 1)
                    .id(moment.id)
                    .onAppear {
                        // The row must be registered with ScrollViewReader before scrolling to it.
                        DispatchQueue.main.async { opened.ribbonEntryMounted(moment.id) }
                    }
                    .transition(Tokens.Motion.transition(Tokens.Motion.unfold,
                                                         reduceMotion: reduceMotion))
            }
        }
    }

    @ViewBuilder private func timelineRow(_ item: StoryTimelineItem, trace: StoryPowerTrace,
                                          nestedBreaks: [String: [SessionChronologyTree.BreakNode]] = [:],
                                          isFirst: Bool, isLast: Bool) -> some View {
        switch item {
        case .moment(let moment):
                switch moment {
                case .entry(let entry): row(entry, nestedBreaks: nestedBreaks, isFirst: isFirst, isLast: isLast)
                case .unrecorded(let span, let reason):
                    storyRow(time: span.start, tint: .secondary, dotSize: 5.zoomed, pin: reason.pin, // ink: quiet, a dot on the story's rule
                             isFirst: isFirst, isLast: isLast) {
                        StoryGapCard(span: span, reason: reason, anatomy: store.gapAnatomy(of: span),
                                     power: store.ambientPowerSummary(within: span, trace: trace),
                                     isOpen: opened.ids.contains(item.id),
                                     onToggle: { toggle(item.id) })
                    }
                case .machine(let event, let resumed):
                    storyRow(time: event.at, tint: .secondary, dotSize: 5.zoomed, pin: event.kind.pin, // ink: quiet, a dot on the story's rule
                             isFirst: isFirst, isLast: isLast) { StoryMachinePin(event: event, resumed: resumed) }
                case .leisure(let block):
                    storyRow(time: block.start, tint: Tokens.Palette.appUse, dotSize: 5.zoomed, isFirst: isFirst,
                             isLast: isLast) { LeisureBlockRow(block: block, appName: store.appName(of: block)) }
                case .agent(let run):
                    storyRow(time: run.start, tint: StoryStyle.supportingInk, dotSize: 5.zoomed,
                             isFirst: isFirst, isLast: isLast) {
                        StoryAgentGroupCard(group: run, isOpen: opened.ids.contains(item.id),
                                          onToggle: { toggle(item.id) })
                    }
                case .appUse(let span, let seconds):
                    storyRow(time: span.start, tint: Tokens.Palette.appUse, dotSize: 7.zoomed,
                             isFirst: isFirst, isLast: isLast) {
                        StoryLooseAppUse(store: store, span: span, seconds: seconds,
                                         power: store.ambientPowerSummary(within: span, trace: trace),
                                         isHistory: isHistory,
                                         isOpen: opened.ids.contains(item.id),
                                         onToggle: { toggle(item.id) })
                    }
                }
        case .pending(let range):
            if let away = store.pendingAway {
                let expectedID = store.engine.pendingDecisionID
                storyRow(time: range.start, tint: Tokens.Colour.attention, dotSize: 9.zoomed,
                         isFirst: isFirst, isLast: isLast) {
                    AwayEntryCard(away: away, range: store.pendingAwayRange, note: store.continuationNote,
                                  error: store.pendingAwaySaveError,
                                  onRetry: { store.retryPendingAwayDecision(expectedID: expectedID) },
                                  onAnswer: { store.resolve($0, expectedID: expectedID) },
                                  onReason: { store.resolve(.tookBreak, label: $0, expectedID: expectedID) },
                                  focusRequest: store.awayQuestionRevealRequest,
                                  takesFocus: { store.takeAwayQuestionFocus() })
                }
            }
        case .decision(let receipt, let range):
            // A break reads as a break whichever way it was recorded.
            let isBreak = receipt.decision == .tookBreak
            storyRow(time: range.start,
                     tint: isBreak ? Tokens.Palette.workType(.breakTime)
                         : receipt.isResolved ? StoryStyle.successInk : Tokens.Colour.attention,
                     dotSize: isBreak ? 7.zoomed : 8.zoomed, isFirst: isFirst, isLast: isLast) {
                StoryDecisionRow(store: store, receipt: receipt, range: range)
            }
        case .correction(let id, let title, let range):
            storyRow(time: range.start, tint: StoryStyle.successInk, dotSize: 8.zoomed,
                     isFirst: isFirst, isLast: isLast) {
                StorySavedActionRow(title: title, range: range,
                                    scopeNote: store.correctionScopeNote(expectedID: id)) {
                    store.undoCorrection(expectedID: id)
                }
            }
        }
    }

    /// Opens what the reader asked to see already open. Only on first
    /// appearance: an entry the reader then closes must stay closed.
    private func openInitialEntries() {
        guard opened.ids.isEmpty else { return }
        if agentGroupsInitiallyOpen {
            if let first = moments.first(where: { if case .agent = $0 { return true }; return false }) {
                opened.ids.insert(first.id)
            }
        }
        let sessions = moments.compactMap { moment -> DaySession? in
            if case .entry(.session(let session)) = moment { return session }
            return nil
        }
        // A card holding half-typed text opens itself, wherever it was left.
        defer {
            for session in sessions where store.inlineDrafts.isWriting(sessionID: session.id,
                                                                       recordIDs: session.recordIDs)
                || session.recordIDs.contains(where: store.expandedNoteEditorIDs.contains) {
                opened.ids.insert(StoryMoment.entry(.session(session)).id)
            }
        }
        if expandsDetails {
            opened.ids.formUnion(sessions.map { StoryMoment.entry(.session($0)).id })
        } else if entryInitiallyOpen, let first = sessions.first {
            opened.ids.insert(StoryMoment.entry(.session(first)).id)
        } else { openRunningEntry() }
    }

    private func openRunningEntry() {
        for moment in moments {
            if case .entry(.session(let session)) = moment, session.isRunning {
                opened.ids.insert(moment.id)
            }
        }
    }

    // MARK: - One entry

    @ViewBuilder private func row(_ entry: DayEntry,
                                  nestedBreaks: [String: [SessionChronologyTree.BreakNode]] = [:],
                                  isFirst: Bool, isLast: Bool) -> some View {
        switch entry {
        case .session(let session):
            let key = StoryMoment.entry(entry).id
            let isOpen = opened.ids.contains(key)
            let isCurrentStoryDay = projection?.isCurrentDay ?? store.isToday
            let live = DayStorySessionPresentation.make(
                session: session, isCurrentStoryDay: isCurrentStoryDay, store: store)
            let detail = isOpen ? store.openSessionDetail(session, in: projection) : nil
            let agent = projection == nil
                ? store.storyAgentParticipation(for: session, on: store.selectedDay)
                : projection?.agentSessions[session.id]
            let sessionBreaks = nestedBreaks[key] ?? []
            let overrides = store.purposeOverrides
            let chronologyTree = isOpen ? SessionChronologyTree.build(
                activity: detail?.activity,
                nestedBreaks: sessionBreaks,
                purpose: { PurposeMap.shownPurpose(for: $0, overrides: overrides) }) : nil
            let recordIDs = session.recordIDs.isEmpty ? [session.id] : session.recordIDs
            let sessionSpan = DateInterval(start: session.start, end: max(session.start, session.end))
            let power = store.powerSummary(for: recordIDs, interval: sessionSpan, spans: session.spans)
            let canRemove = store.canRemoveSession(session)
            let removeBlockReason = store.removalBlockReason(for: session)
            let noteFacts = SessionCardSignature.noteFacts(of: recordIDs, in: store)
            let canStartNew = store.canStartNewSession(session)
            let canContinueSession = store.canContinue(session)
            let (origin, aiMark) = store.rowMarks(for: session)
            let isPicked = session.threadID == pickedThread
            let isAnalysing = SessionEntryCard.isAnalysing(
                session: session, isRunningLive: live.liveStatus != nil, phases: detail?.phases,
                isPaused: store.isPaused, hasPendingAway: store.pendingAway != nil)
            let signature = SessionCardSignature(
                session: session, apps: detail?.apps ?? [], shape: detail?.text,
                shapeCaption: detail?.caption, activity: detail?.activity, phases: detail?.phases,
                pomodoroSummary: detail?.pomodoroSummary,
                canContinue: canContinueSession, canStartNewSession: canStartNew, isOpen: isOpen,
                liveStatus: live.liveStatus, isAnalysing: isAnalysing,
                threadSummary: live.threadSummary,
                power: power, recordIDs: recordIDs,
                notes: noteFacts.notes,
                nextSteps: isOpen ? recordIDs.map { store.sessionMetadata(for: $0)?.nextStep } : [],
                nextStepsBlocked: store.hasUnresolvedAwayDecision,
                editorsOpen: noteFacts.editorsOpen, metadataError: noteFacts.error,
                isHistory: isHistory, isPicked: isPicked,
                canRemove: canRemove, removeBlockReason: removeBlockReason,
                pauseTitle: live.pauseTitle, canControl: live.canControl,
                minimumRecorded: store.engine.store.minimumRecordedSession, origin: origin, aiMark: aiMark,
                purposeOverrides: overrides,
                catalogueGeneration: store.evidenceRevision.catalogue,
                appPurposeGeneration: AppPurposeCatalog.shared.generation,
                nestedBreaks: sessionBreaks, agentParticipation: agent)
            let manageAppCategory: ((String) -> Void)? = onManageAppCategory
                ?? openAppCategories.map { open in { open($0) } }
            SessionSpineContainer(tree: chronologyTree, store: store,
                                  timeColumn: timeColumn, railColumn: railColumn,
                                  showsTimes: showsTimes, isHistory: isHistory,
                                  isLastDayRow: isLast,
                                  sessionSpan: sessionSpan,
                                  onManageAppCategory: manageAppCategory) { treeState, hasBranches in
                storyRow(time: session.start,
                         tint: Tokens.Palette.workType(session.workType),
                         dotSize: live.clockRuns ? 13.zoomed : 11.zoomed,
                         halo: session.isRunning ? live.clockRuns : nil,
                         isFirst: isFirst, isLast: isLast,
                         bottomPadding: hasBranches ? 2.zoomed : Tokens.Space.m) {
                    // Only rebuild a card when its visible facts change.
                    StableSessionCard(signature: signature, card: {
                        SessionEntryCard(session: session,
                                         apps: detail?.apps ?? [],
                                         shape: detail?.text,
                                         shapeCaption: detail?.caption,
                                         gapNote: detail?.reportNote,
                                         activity: detail?.activity, phases: detail?.phases,
                                         pomodoroSummary: detail?.pomodoroSummary,
                                         canContinue: canContinueSession,
                                         // A stretch of the thread running now is neither continued
                                         // nor started again: it is already going.
                                         canStartNewSession: canStartNew,
                                         isOpen: isOpen,
                                         isPicked: isPicked,
                                         liveStatus: live.liveStatus,
                                         isAnalysing: isAnalysing,
                                         threadSummary: live.threadSummary,
                                         powerSummary: power,
                                         noteRecordIDs: recordIDs,
                                         metadataStore: store,
                                         onToggle: { toggle(key) },
                                         onRename: { store.renameSession(session, to: $0) },
                                         onWorkType: { store.setWorkType($0, for: session) },
                                         onContinue: isHistory ? nil : { store.continueSession(session) },
                                         onStartNewSession: isHistory ? nil : { store.startNewSession(from: session) },
                                         onRemove: canRemove ? { store.removeSession(session) } : nil,
                                         removeBlockReason: removeBlockReason,
                                         pauseTitle: live.pauseTitle,
                                         onPause: live.canControl && !isHistory ? {
                                             store.isAway ? store.endAway() : store.togglePause()
                                         } : nil,
                                         onEnd: live.canControl && !isHistory ? { store.stop() } : nil,
                                         minimumRecorded: store.engine.store.minimumRecordedSession, origin: origin, aiMark: aiMark,
                                         chronologyTree: chronologyTree,
                                         treeState: treeState,
                                         nestedBreaks: sessionBreaks,
                                         onManageAppCategory: manageAppCategory,
                                         agentParticipation: agent,
                                         rename: store.inlineDrafts.rename(session.id))
                    }).equatable()
                }
            }
        case .rest(let rest):
            storyRow(time: rest.start,
                     tint: Tokens.Palette.workType(.breakTime),
                     dotSize: 7.zoomed,
                     isFirst: isFirst, isLast: isLast) {
                StoryBreakRow(store: store, rest: rest).equatable()
            }
        }
    }

    private func storyRow<Content: View>(time: Date,
                                         tint: Color,
                                         dotSize: CGFloat,
                                         halo: Bool? = nil,
                                         pin: StoryPin? = nil,
                                         isFirst: Bool,
                                         isLast: Bool,
                                         bottomPadding: CGFloat? = nil,
                                         @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 0) {
            if showsTimes {
              // Centred on the same line as the dot, whatever the dot's size,
              // rather than pushed down by a fixed padding that only matched
              // the small ones.
              Text(Tokens.timeOfDayOnly(time))
                .font(Tokens.Typography.body.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
                .lineLimit(1)
                .fixedSize()
                .padding(.trailing, 6.zoomed)
                .frame(width: timeColumn, height: rowCentre * 2, alignment: .trailing)
                .accessibilityHidden(true)
            }
            rail(tint: tint, dotSize: dotSize, halo: halo, pin: pin, isFirst: isFirst, isLast: isLast)
                .frame(width: railColumn)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, bottomPadding ?? Tokens.Space.m)
        }
    }

    /// One continuous rule down the story, with this entry's dot on it. The
    /// first and last rows stop the rule at their own dot so the line has ends
    /// rather than running into the page.
    /// Where every dot's centre sits below the row's top, and the line the
    /// time label is centred on.
    private var rowCentre: CGFloat { StoryStyle.rowCentre(for: density) }

    /// `halo` is the ring around a session's dot while its clock runs: false
    /// once it stops, nil for a row that never has one.
    private func rail(tint: Color, dotSize: CGFloat, halo: Bool? = nil, pin: StoryPin? = nil,
                      isFirst: Bool, isLast: Bool) -> some View {
        GeometryReader { geometry in
            let dotCentre = rowCentre
            ZStack(alignment: .top) {
                Rectangle()
                    .fill(Tokens.Colour.line)
                    .frame(width: 2.zoomed)
                    .padding(.top, isFirst ? dotCentre : 0)
                    .padding(.bottom, isLast ? max(0, geometry.size.height - dotCentre) : 0)
                if let pin {
                    // A machine event wears its glyph on the rule in place of
                    // a dot, ringed so it reads as a mark, not a session.
                    Image(systemName: pin.symbol)
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(pin.tint)
                        .frame(width: 17.zoomed, height: 17.zoomed)
                        .background(Circle().fill(StoryStyle.canvas))
                        .overlay(Circle().strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1)) // ink: quiet, a drawn mark
                        .offset(y: dotCentre - 17.zoomed / 2)
                } else {
                    Circle()
                        .fill(tint)
                        .frame(width: dotSize, height: dotSize)
                        .background(Circle().fill(StoryStyle.canvas)
                            .frame(width: dotSize + 6.zoomed, height: dotSize + 6.zoomed))
                        .background {
                            if let halo {
                                Circle().fill(tint.opacity(0.16))
                                    .frame(width: dotSize + 12.zoomed, height: dotSize + 12.zoomed)
                                    .opacity(halo ? 1 : 0)
                            }
                        }
                        .offset(y: dotCentre - dotSize / 2)
                        .animation(Tokens.Motion.animation(Tokens.Motion.swap, reduceMotion: reduceMotion),
                                   value: halo)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityHidden(true)
    }

    /// Only today has something to suggest. A past day's headline already says
    /// nothing was recorded, and with recording off the banner above says so.
    @ViewBuilder private var empty: some View {
        if !isHistory && (projection?.isCurrentDay ?? store.isToday) {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Text(store.isTrackingEnabled
                     ? "Your day will appear here as you work. App use is recorded with or without a session."
                     : "No sessions yet today.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                if store.state == .idle, !store.hasUnresolvedAwayDecision {
                    Button("Start Focus") { store.start() }
                        .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                        .help("Start a focus session")
                        .storyRenderEvidence(.dayStartFocus)
                }
            }
            .padding(.vertical, Tokens.Space.m)
        }
    }

    private func toggle(_ id: String) {
        let opening = !opened.ids.contains(id)
        withAnimation(Tokens.Motion.animation(opening ? Tokens.Motion.reveal : Tokens.Motion.dismiss,
                                              reduceMotion: reduceMotion)) {
            if opening { opened.ids.insert(id) } else { opened.ids.remove(id) }
        }
    }
}

/// One focus session in the story. Closed it is a title, a type and a duration;
/// opened it shows the apps that made it up and what the app can say about its
/// shape. A running session carries its current status.
struct SessionEntryCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var unfold: AnyTransition {
        Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion)
    }

    let session: DaySession
    let apps: [AppRank]
    /// What the recording shows, when it shows anything.
    var shape: String?
    var shapeCaption: String?
    /// "Nothing was recorded for 5m.", for the strip's info.
    var gapNote: String?
    var activity: RecordedActivity?
    var phases: SessionActivityShape?
    var pomodoroSummary: String?
    var canContinue = false
    var canStartNewSession = false
    let isOpen: Bool
    /// The sidebar describes this session.
    var isPicked = false
    var liveStatus: String?
    var isAnalysing = false
    var threadSummary: String?
    var powerSummary: PowerContextSummary?
    var noteRecordIDs: [UUID] = []
    var metadataStore: SessionStore?
    let onToggle: () -> Void
    var onRename: ((String) -> Bool)?
    var onWorkType: ((WorkType) -> Bool)?
    var onContinue: (() -> Void)?
    var onStartNewSession: (() -> Void)?
    var onRemove: (() -> Void)?
    /// Set when Remove is shown but cannot act yet; the button says why.
    var removeBlockReason: String?
    var pauseTitle = "Pause"
    var onPause: (() -> Void)?
    var onEnd: (() -> Void)?
    /// The shortest stretch the archive keeps, for the Stop button's help.
    var minimumRecorded: TimeInterval = FocusConstants.minimumRecordedSession
    var origin: OriginText?
    /// Whether the AI mark shows beside the category (`SessionStore.rowMarks`).
    var aiMark = false
    /// Hybrid nested chronological tree shown directly below this card on the spine.
    var chronologyTree: SessionChronologyTree? = nil
    var treeState: SessionTreeState? = nil
    var nestedBreaks: [SessionChronologyTree.BreakNode] = []
    var onManageAppCategory: ((String) -> Void)? = nil
    var agentParticipation: AgentTimeline.Participation? = nil
    /// Renaming happens in the card, in place, rather than in a sheet. The
    /// store keeps the draft, so it outlives the card.
    @ObservedObject var rename = RenameDraft()
    @StateObject private var removalQuestion = TextBox()
    @StateObject private var confirmingRemoval = BoolBox()
    @StateObject private var dontAskRemoval = DontAskAgain(.removeSession)
    @Environment(\.confirmationPolicy) private var confirmations
    @StateObject private var titleWidth = WidthBox()
    @FocusState private var renameFocused: Bool
    @FocusState private var renameActionFocused: Bool
    @Environment(\.focusInterfaceDensity) private var density
    @Environment(\.openSessionReport) private var openSessionReport

    private var tint: Color { Tokens.Palette.workType(session.workType) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Text(session.workType.sessionTitle(named: session.name))
                            .font(Tokens.Typography.rowTitle)
                            .lineLimit(2)
                            .help(session.workType.sessionTitle(named: session.name))
                            // The pencil is placed by this width, so it sits
                            // at the end of the name and not after the wider
                            // category line beneath it.
                            .background(GeometryReader { proxy in
                                Color.clear.preference(key: TitleWidthKey.self, value: proxy.size.width)
                            })
                            // Room for the pencil beside a long name.
                            .padding(.trailing, isOpen && (onRename != nil || onWorkType != nil) ? 30.zoomed : 0)
                        HStack(spacing: Tokens.Space.s) {
                            categoryChip
                            Text(liveStatus ?? Tokens.timeRange(session.start, session.end))
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.supportingInk)
                            if isAnalysing {
                                LiveAnalysingMark(tint: tint)
                            }
                            stretchesCaption
                            if !isOpen, !nestedBreaks.isEmpty {
                                let breakTotal = nestedBreaks.reduce(0) { $0 + $1.rest.length }
                                Text(durations: "· \(nestedBreaks.count) break\(nestedBreaks.count == 1 ? "" : "s") (\(Tokens.preciseDuration(breakTotal)))")
                                    .font(Tokens.Typography.body)
                                    .foregroundStyle(StoryStyle.supportingInk)
                            }
                        }
                        if let threadSummary {
                            Text(threadSummary)
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.supportingInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: Tokens.Space.s)
                    VStack(alignment: .trailing, spacing: Tokens.Space.xs) {
                        // The toolbar owns the live clock: a live card keeps the slot alone.
                        if let agentParticipation {
                            HStack(spacing: Tokens.Space.xs) {
                                StoryAgentIcons(tools: agentParticipation.participants,
                                                showsPerson: agentParticipation.participant != .agent)
                                    .help(agentParticipation.storyParticipants)
                                rowDuration
                            }
                        } else {
                            rowDuration
                        }
                        if let powerSummary, let reading = powerSummary.lastReading {
                            ViewThatFits(in: .horizontal) {
                                Label(reading.spoken, systemImage: reading.symbolName)
                                if !reading.level.isEmpty { Label(reading.level, systemImage: reading.symbolName) }
                                Image(systemName: reading.symbolName)
                            }
                            .font(Tokens.Typography.caption.monospacedDigit())
                            .foregroundStyle(StoryStyle.supportingInk)
                            .timingTip("Last reading · " + reading.spoken,
                                       [powerSummary.headline, powerSummary.detail].compactMap { $0 }.joined(separator: ". "))
                        }
                    }
                    .accessibilityHidden(true)
                }
                .padding(StoryStyle.entryInsets(for: density))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: StoryStyle.entryRadius))
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .accessibilityHint(isOpen ? "Hide this session's detail" : "Show this session's detail")
            .onPreferenceChange(TitleWidthKey.self) { titleWidth.value = $0 }
            // The pencil sits by the name it edits: rename and category
            // in one place, rather than two buttons in the action row.
            .overlay(alignment: .topLeading) {
                if isOpen, onRename != nil || onWorkType != nil {
                    let insets = StoryStyle.entryInsets(for: density)
                    // Quiet: a small secondary glyph that only gains a
                    // disc under the pointer, so the name stays the
                    // loudest thing on its line.
                    Button {
                        if rename.isEditing { commitRename() } else { beginEditing() }
                    } label: {
                        Image(systemName: rename.isEditing ? "checkmark.circle.fill" : "pencil")
                            .font(Tokens.Typography.label)
                            .foregroundStyle(rename.isEditing ? AnyShapeStyle(StoryStyle.action)
                                                              : AnyShapeStyle(StoryStyle.supportingInk))
                            // A full-size target around the same glyph;
                            // the offset below takes back the extra 3pt
                            // so the glyph stays where it was.
                            .frame(width: AccessibilityMetrics.minimumTargetSize,
                                   height: AccessibilityMetrics.minimumTargetSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(StoryPressStyle(hovers: true,
                                                 cornerRadius: Tokens.Radius.capsule))
                    .offset(x: insets.leading + titleWidth.value + Tokens.Space.xs - 3.zoomed, y: insets.top - 4.zoomed)
                    .help(rename.isEditing ? "Save and finish editing" : "Rename or change the category")
                    .accessibilityLabel(rename.isEditing ? "Save and finish editing" : "Edit name and category")
                    .focused($renameActionFocused)
                }
            }

            if isOpen { detail.transition(unfold) }
        }
        .background(StoryStyle.card,
                    in: RoundedRectangle(cornerRadius: StoryStyle.entryRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: StoryStyle.entryRadius, style: .continuous)
            .strokeBorder(isPicked ? Tokens.Colour.focus.opacity(0.55)
                              : liveStatus != nil ? tint.opacity(0.30) : Tokens.Colour.line,
                          lineWidth: isPicked || liveStatus != nil ? 1.5.zoomed : 1))
        .overlay(alignment: .leading) {
            Capsule()
                .fill(tint)
                .frame(width: 3.zoomed)
                .padding(.vertical, StoryStyle.entryRadius)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .contextMenu {
            if agentParticipation != nil, !isOpen {
                Button("Show Agent Activity", action: onToggle)
            }
            RowContextMenu(items: menuItems, perform: perform)
        }
        // On the card, not the Remove button: the menu removes a closed card
        // too, and the button is not drawn until the card opens.
        .confirmationDialog("Remove this session?", isPresented: $confirmingRemoval.value) {
            Button("Remove Session", role: .destructive) {
                onRemove?()
                dontAskRemoval.confirm(confirmations)
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text(removalQuestion.text)
        }
        .dialogSuppressionToggle("Don't ask again",
                                 isSuppressed: dontAskRemoval.tick(confirmations))
    }

    // MARK: Right-click menu

    private var rowDuration: some View {
        StoryRowDuration(text: liveStatus == nil ? Tokens.preciseDuration(session.worked) : nil,
                         isSession: true, isOpen: isOpen)
    }

    private var menuItems: [SessionCardMenu.Item] {
        SessionCardMenu.items(for: SessionCardMenu.Facts(
            isRunning: session.isRunning,
            canRename: onRename != nil || onWorkType != nil,
            note: noteState,
            canContinue: onContinue != nil && canContinue,
            canStartAgain: onStartNewSession != nil && canStartNewSession,
            canSeeReport: openSessionReport != nil,
            canRemove: onRemove != nil))
    }

    /// Add note while the last stretch has none; Edit note once it has one
    /// and its editor is closed, as the buttons in the open card are drawn.
    private var noteState: SessionCardMenu.NoteState {
        guard let recordID = noteTargetID, let metadataStore else { return .unavailable }
        guard metadataStore.sessionMetadata(for: recordID)?.note != nil else { return .absent }
        return metadataStore.expandedNoteEditorIDs.contains(recordID) ? .unavailable : .present
    }

    /// Each entry does what the visible button does. The rename field and the
    /// note editor live in the open card, so a closed one is opened first.
    private func perform(_ item: SessionCardMenu.Item) {
        switch item {
        case .continueSession: onContinue?()
        case .startAgain: onStartNewSession?()
        case .rename:
            if !isOpen { onToggle() }
            beginEditing()
        case .addNote, .editNote:
            if let recordID = noteTargetID {
                if !isOpen { onToggle() }
                metadataStore?.beginNoteEditing(for: recordID)
            }
        case .seeFullReport: openSessionReport?(session)
        case .remove: requestRemoval()
        }
    }

    /// Remove, from the button or the menu: asks first unless told not to,
    /// and always asks when it would take time from another day too.
    private func requestRemoval() {
        let scope = metadataStore?.removalScope(for: session)
        if confirmations.asks(.removeSession) || scope?.reachesAnotherDay == true {
            removalQuestion.text = scope?.sentence(name: session.workType.sessionTitle(named: session.name))
                ?? "This session leaves the record. App use stays. You can undo this for 7 days."
            dontAskRemoval.reset()
            confirmingRemoval.value = true
        } else {
            onRemove?()
        }
    }

    /// Everything the closed card shows, in one sentence: the hidden duration
    /// button's figures are said here instead.
    private var accessibilityLabel: String {
        var parts = [session.workType.sessionTitle(named: session.name),
                     Self.spokenCategory(session.workType, aiMark: aiMark)]
        parts.append(session.isRunning
                     ? "\((liveStatus ?? SessionStatus.running.words).lowercased()), started \(Tokens.timeOfDayOnly(session.start))"
                     : Tokens.timeRange(session.start, session.end))
        if let threadSummary { parts.append(threadSummary) }
        if let agentParticipation {
            parts.append(agentParticipation.storyParticipants)
            if agentParticipation.tools.contains(where: { $0.kind.isWait }) { parts.append("Includes an agent wait") }
        }
        if liveStatus == nil { parts.append(Tokens.spent(session.worked)) }
        if session.stretches > 1 { parts.append("\(session.stretches) stretches") }
        if let pomodoroSummary { parts.append(pomodoroSummary) }
        if let powerSummary { parts.append(powerSummary.spokenSummary) }
        if let origin { parts.append(origin.sentence) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private var detail: some View {
        let insets = StoryStyle.entryInsets(for: density)
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if rename.isEditing, onRename != nil || onWorkType != nil {
                inlineEditor
            }
            Divider()
            if let agentParticipation { StoryAgentStrip(detail: agentParticipation) }
            if let origin, origin.lines.first?.kind == .rule {
                OriginMark(text: origin)
                if let tree = chronologyTree, tree.categories.count > 1 {
                    Text("The rule names the session. The categories below show the apps you used.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let tree = chronologyTree, !tree.isEmpty {
                if tree.categories.count > 1 {
                    SessionProportionBar(tree: tree)
                }
                cardFooter(reportPrefix: nil)
            } else if apps.isEmpty {
                // With detail loaded and nothing to add (recording off: the
                // day's banner says so), keep a quiet line on a fresh live card.
                if let message = shapeCaption ?? (liveStatus != nil && activity == nil
                                                  ? "Recording will appear here as the session continues." : nil) {
                    Text(message)
                        .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                cardFooter(reportPrefix: nil)
            } else {
                appsDetail.frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
                cardFooter(reportPrefix: hiddenAppCount > 0
                    ? "\(hiddenAppCount) more app\(hiddenAppCount == 1 ? "" : "s")" : nil)
            }
            if let pomodoroSummary {
                Label(pomodoroSummary, systemImage: "timer")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            metadataDetail
        }
        .padding(.horizontal, insets.leading)
        .padding(.bottom, insets.bottom)
    }

    /// The card's apps by category, when the store is there to name them.
    private var appGroups: [AppPurposeGroup]? {
        metadataStore.map { store in AppPurposeGroups.groups(apps, purpose: store.appPurpose) }
    }

    private var hiddenAppCount: Int {
        appGroups.map(StoryAppGroups.hiddenCount) ?? max(0, apps.count - 4)
    }

    private var appsDetail: some View {
        VStack(alignment: .leading, spacing: 6.zoomed) {
            if !apps.isEmpty {
                sectionLabel(liveStatus != nil ? "Apps so far" : "Apps in this stretch")
                if let appGroups, let metadataStore {
                    StoryAppGroups(groups: appGroups, store: metadataStore,
                                   onManageAppCategory: onManageAppCategory)
                } else {
                    ForEach(Array(apps.prefix(4).enumerated()), id: \.element.id) { _, app in
                        StoryAppRow(app: app)
                    }
                }
            }
        }
    }

    /// The single way into the full report, with the same words on every
    /// card: after "N more apps" where the list is cut short, on its own
    /// where nothing is, so the report is reachable from every kind of card,
    /// running included.
    @ViewBuilder private func reportLink(prefix: String? = nil, title: String = "See Full Report") -> some View {
        if let openSessionReport {
            HStack(spacing: Tokens.Space.xs) {
                if let prefix {
                    Text(prefix)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                    Text("·")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                Button(title) { openSessionReport(session) }
                    .buttonStyle(StoryLinkStyle())
                    .accessibilityLabel("See the full report for this session")
            }
        }
    }

    func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Typography.label)
            .foregroundStyle(StoryStyle.supportingInk)
            .accessibilityAddTraits(.isHeader)
    }

    /// Name and category editor opened by the pencil button (or Rename in the
    /// context menu). Placed directly beneath the session title header, above
    /// the divider and app breakdown, so editing stays next to the title.
    private var inlineEditor: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if onRename != nil { renameField }
            if let onWorkType { workTypeChoices(onWorkType) }
            if !rename.error.isEmpty {
                Text(rename.error)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(session.recordIDs.count > 1
                 ? "Name and category changes apply to the \(session.recordIDs.count) stretches in this row."
                 : "Changes apply to this stretch only.")
                .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, Tokens.Space.xs)
        .onExitCommand(perform: finishRenaming)
    }

    /// Calm, understated footer strip replacing heavy stacked action buttons:
    /// `See Full Report`, `Add Note` (when empty), `Continue` (when eligible),
    /// or `Start Again`, and a quiet `•••` menu for Rename,
    /// Edit Note, and Remove.
    @ViewBuilder private func cardFooter(reportPrefix: String?) -> some View {
        let canAddNote: Bool = {
            guard let recordID = noteTargetID, let metadataStore else { return false }
            return metadataStore.sessionMetadata(for: recordID)?.note == nil
                && !metadataStore.expandedNoteEditorIDs.contains(recordID)
        }()
        let showsContinue = onContinue != nil && canContinue
        if !rename.isEditing,
           openSessionReport != nil || canAddNote || showsContinue || !menuItems.isEmpty {
            HStack(spacing: Tokens.Space.m) {
                reportLink(prefix: reportPrefix)
                if canAddNote, let recordID = noteTargetID, let metadataStore {
                    Button("Add Note") {
                        metadataStore.beginNoteEditing(for: recordID)
                    }
                    .buttonStyle(StoryLinkStyle())
                }
                if showsContinue, let onContinue {
                    // It starts the clock, so it is a button among the links.
                    Button("Continue", action: onContinue)
                        .buttonStyle(StoryActionStyle())
                        .help(ContinuationPolicy.explanation)
                        .accessibilityHint("Adds a stretch to the same session from now")
                } else if canStartNewSession, let onStartNewSession {
                    Button("Start Again", action: onStartNewSession)
                        .buttonStyle(StoryActionStyle())
                        .help("Starts a new session from now. The gap is not counted.")
                        .accessibilityHint("Starts a new session from now")
                }
                Spacer(minLength: Tokens.Space.s)
                if !menuItems.isEmpty {
                    moreMenu
                }
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            RowContextMenu(items: menuItems, perform: perform)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(Tokens.Typography.control)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(StoryStyle.supportingInk)
                .frame(width: AccessibilityMetrics.minimumTargetSize,
                       height: AccessibilityMetrics.minimumTargetSize)
                .hoverHighlight(cornerRadius: Tokens.Radius.well)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More Actions")
        .accessibilityLabel("More actions for \(session.workType.sessionTitle(named: session.name))")
    }

    private func beginEditing() {
        renameActionFocused = false
        renameFocused = false
        metadataStore?.openForms.track(rename)
        rename.begin(with: session.name)
    }

    private var noteTargetID: UUID? { noteRecordIDs.last }

    private func stretchNoteHeading(at index: Int) -> String {
        if session.spans.indices.contains(index) {
            let span = session.spans[index]
            return "Stretch \(index + 1) · \(Tokens.timeRange(span.start, span.end))"
        }
        return "Stretch \(index + 1)"
    }

    @ViewBuilder private var metadataDetail: some View {
        if let metadataStore,
           let error = metadataStore.powerMetadataError(for: noteRecordIDs) {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(Tokens.Typography.body)
                .foregroundStyle(Tokens.Colour.danger)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Power readings error. \(error)")
        }
        if let metadataStore {
            ForEach(Array(noteRecordIDs.enumerated()), id: \.element) { index, recordID in
                if let note = metadataStore.sessionMetadata(for: recordID)?.note,
                   !metadataStore.expandedNoteEditorIDs.contains(recordID) {
                    VStack(alignment: .leading, spacing: 2.zoomed) {
                        if noteRecordIDs.count > 1 {
                            Text(stretchNoteHeading(at: index))
                                .font(Tokens.Typography.caption)
                                .foregroundStyle(StoryStyle.supportingInk)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                            Text(note)
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.supportingInk)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                            Spacer(minLength: Tokens.Space.xs)
                            Button("Edit") { metadataStore.beginNoteEditing(for: recordID) }
                                .buttonStyle(StoryLinkStyle())
                                .accessibilityLabel("Edit note for stretch \(index + 1)")
                        }
                    }
                }
                if metadataStore.sessionMetadata(for: recordID)?.hasStoredNextStep == true
                    || (!session.isRunning && recordID == noteTargetID) {
                    NextStepControl(store: metadataStore, recordID: recordID,
                                    title: noteRecordIDs.count > 1 ? stretchNoteHeading(at: index)
                                        : session.workType.sessionTitle(named: session.name))
                }
                if metadataStore.expandedNoteEditorIDs.contains(recordID) {
                    SessionNoteEditor(store: metadataStore, recordID: recordID)
                }
            }
        }
    }

    /// The kinds of work, offered in the card. Correcting a session to a break
    /// is offered too — the record should be able to say it was not work.
    private func workTypeChoices(_ pick: @escaping (WorkType) -> Bool) -> some View {
        ChipFlow(spacing: Tokens.Space.xs) {
            ForEach(WorkType.allCases) { type in
                SessionCategoryChip(type: type, isCurrent: type == session.workType) {
                    if pick(type) {
                        rename.error = ""
                        rename.appliedCategory = true
                    } else {
                        rename.error = metadataStore?.correctionError ?? "Could not change category."
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var renameField: some View {
        HStack(spacing: Tokens.Space.s) {
            TextField("Name this session", text: $rename.text)
                .textFieldStyle(.roundedBorder)
                .font(Tokens.Typography.body)
                .onSubmit(commitRename)
                .onChange(of: rename.text) { rename.error = "" }
                .focused($renameFocused)
                .onAppear {
                    // The field must be installed before requesting focus.
                    // An eager true value is lost when the Rename button leaves
                    // the key-view loop during this same update.
                    DispatchQueue.main.async {
                        if rename.isEditing { renameFocused = true }
                    }
                }
                .accessibilityLabel("Name this session")
            // Always usable: a category pick applies at once, so with the name
            // unchanged Save simply closes the editor.
            Button("Save", action: commitRename)
                .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                .help("Save changes (Return)")
            // A picked category is already saved, so nothing here can cancel it.
            Button(rename.appliedCategory ? "Close" : "Cancel", action: finishRenaming)
                .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                .help(rename.appliedCategory
                      ? "Drop the typed name (Esc). The category is already saved; Undo in the Edit menu takes it back."
                      : "Discard changes (Esc)")
        }
    }

    private func commitRename() {
        // An untouched field writes nothing, so it cannot undo a newer name.
        guard rename.text != rename.original,
              case .rename(let name) = RenameSaveAction.resolve(draft: rename.text, current: session.name) else {
            finishRenaming(); return
        }
        // A rejected name keeps the editor open so it can be corrected.
        if onRename?(name) == true {
            finishRenaming()
        } else {
            rename.error = metadataStore?.correctionError ?? "Could not save that name."
        }
    }

    private func finishRenaming() {
        renameFocused = false
        rename.close()
        DispatchQueue.main.async { renameActionFocused = true }
    }
}

/// One editable string. `@State` is unavailable on this toolchain, so even a
/// single draft needs an object behind it.
final class TextBox: ObservableObject {
    @Published var text = ""
}

/// A measured width, for placing one view at the end of another's text.
final class WidthBox: ObservableObject {
    @Published var value: CGFloat = 0
}

private struct TitleWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The unresolved gap, asked where it happened. The answers are the existing
/// canonical decisions; this is a placement, not a new verdict.
struct AwayEntryCard: View {
    let away: TimeInterval
    let range: (start: Date, end: Date)?
    let note: String?
    var error: String?
    var onRetry: (() -> Void)?
    let onAnswer: (UserDecision) -> Bool
    let onReason: (String) -> Bool
    var focusRequest = 0
    var takesFocus: (() -> Bool)? = nil

    var body: some View {
        AwayAnswerGrid(away: away, range: range, note: note, error: error, onRetry: onRetry,
                       onAnswer: onAnswer, onReason: onReason,
                       focusRequest: focusRequest, takesFocus: takesFocus)
            .questionCard()
    }
}

/// Calm breathing indicator shown on a brand-new unnamed running session while
/// Daybook gathers enough activity evidence to identify the stretch.
private struct LiveAnalysingMark: View {
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.rendersStill) private var rendersStill
    @StateObject private var pulsing = BoolBox()

    var body: some View {
        HStack(spacing: Tokens.Space.xs) {
            Circle()
                .fill(tint)
                .frame(width: 6.zoomed, height: 6.zoomed)
                .opacity(pulsing.value ? 0.35 : 1)
                .accessibilityHidden(true)
            Text("Analysing your session…")
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
        }
        .onAppear {
            guard !reduceMotion, !rendersStill else { return }
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                pulsing.value = true
            }
        }
        .accessibilityElement(children: .combine)
    }
}
