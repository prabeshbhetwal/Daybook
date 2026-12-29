import SwiftUI

private struct ParkedWorkInitiallyExpandedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var parkedWorkInitiallyExpanded: Bool {
        get { self[ParkedWorkInitiallyExpandedKey.self] }
        set { self[ParkedWorkInitiallyExpandedKey.self] = newValue }
    }
}

/// One small field for a session that was just parked. Typing is optional:
/// Return saves the words onto the parked step; Escape closes the field and
/// leaves the session parked without words.
struct ParkWorkField: View {
    @ObservedObject var store: SessionStore
    var compact = false

    var body: some View {
        if let draft = store.parkDraft {
            ParkWorkFieldBody(store: store, draft: draft, compact: compact)
                .id(draft.recordID)
        }
    }
}

private struct ParkWorkFieldBody: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var draft: ParkWorkDraft
    let compact: Bool
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.s) {
                Text(verbatim: draft.markerSaved
                     ? "Parked · \(draft.title)"
                     : "Couldn't mark as parked · \(draft.title)")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                if !draft.markerSaved {
                    Text("Session ended at \(Tokens.timeOfDayOnly(draft.parkedAt))")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                }
            }
            let layout = compact
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Tokens.Space.xs))
                : AnyLayout(HStackLayout(spacing: Tokens.Space.s))
            layout {
                TextField("Where were you?", text: $draft.text)
                    .textFieldStyle(.roundedBorder)
                    .font(Tokens.Typography.body)
                    .privacySensitive()
                    .focused($fieldFocused)
                    .frame(maxWidth: compact ? .infinity : 360.zoomed)
                    .accessibilityLabel("Where were you?")
                    .accessibilityHint("Optional. Return saves these words. Escape closes and keeps the work parked.")
                    .onSubmit { _ = store.saveParkNote() }
                    .submitScope()
                    .onAppear {
                        DispatchQueue.main.async {
                            if store.isParkFieldOpen && !store.hasUnresolvedAwayDecision {
                                fieldFocused = true
                            }
                        }
                    }
                HStack(spacing: Tokens.Space.s) {
                    Button(!draft.markerSaved ? "Try Again" : "Save") {
                        _ = store.saveParkNote()
                    }
                    .buttonStyle(StoryActionStyle(tint: StoryStyle.ink(.blue)))
                    .accessibilityLabel(!draft.markerSaved
                        ? "Try saving parked work again"
                        : "Save where you left off for \(draft.title)")
                    Button(draft.markerSaved && !draft.hasUnsavedWords ? "Skip" : "Close") {
                        store.closeParkField()
                    }
                    .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                    .accessibilityLabel(draft.markerSaved
                        ? "Close field and keep \(draft.title) parked"
                        : "Close without saving parked marker")
                }
                .fixedSize()
            }
            if let error = draft.error {
                Text(error)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(compact ? Tokens.Space.s : Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.well,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
            .strokeBorder(StoryStyle.line, lineWidth: 1))
        .onExitCommand { store.closeParkField() }
        .preference(key: OpenInlineFormKey.self,
                    value: OpenInlineForm(name: "Park work", cancel: { store.closeParkField() }))
        .announcesChanges(to: draft.error)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Park work")
    }
}

/// Idle card showing the newest parked work — name, optional words, how long
/// ago, and Resume — plus a small count that opens the rest when several are
/// parked. Replaces the ordinary next-step row for parked sessions so nothing
/// shows twice.
struct ParkedWorkCard: View {
    @ObservedObject var store: SessionStore
    let surface: ParkCaptureSurface
    let compact: Bool
    @State private var showingMore = false
    @State private var actionError: String?
    @Environment(\.parkedWorkInitiallyExpanded) private var initiallyExpanded

    var body: some View {
        let items = store.visibleParkedWork(on: surface)
        if let primary = items.first {
            let rest = Array(items.dropFirst())
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                parkedRow(primary, moreCount: rest.count)
                if showingMore && !rest.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: Tokens.Space.s) {
                        ForEach(rest) { item in
                            parkedRow(item, moreCount: 0)
                        }
                    }
                }
                if let actionError {
                    Text(actionError)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(Tokens.Colour.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(compact ? Tokens.Space.s : Tokens.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(StoryStyle.well,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
                .strokeBorder(StoryStyle.line, lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Parked work")
            .announcesChanges(to: actionError)
            .onAppear {
                if initiallyExpanded && !rest.isEmpty { showingMore = true }
            }
            .onChange(of: rest.isEmpty) { _, empty in
                if empty { showingMore = false }
            }
        }
    }

    @ViewBuilder
    private func parkedRow(_ item: ParkedWorkItem, moreCount: Int) -> some View {
        let offer = store.parkedWorkOffer(for: item.recordID)
        let layout = compact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Tokens.Space.xs))
            : AnyLayout(HStackLayout(alignment: .center, spacing: Tokens.Space.m))
        layout {
            HStack(alignment: .top, spacing: Tokens.Space.s) {
                WorkTypeMark(workType: item.workType)
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    ParkedRelativeTimeText(
                        parkedAt: item.parkedAt,
                        fitReason: BeforeMeetingPresentation.parkedFitReason(card: store.beforeMeetingCard, item: item),
                        clock: store.clock, now: store.now)
                    Text(verbatim: item.title)
                        .font(Tokens.Typography.rowTitle)
                        .lineLimit(1)
                    if let words = item.stepText {
                        Text(verbatim: words)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .privacySensitive()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: Tokens.Space.s) {
                if !compact && moreCount > 0 {
                    moreButton(count: moreCount)
                }
                Button("Resume") {
                    actionError = nil
                    // Works out the offer at the click: this one may have been
                    // drawn before the work passed its hour, and Resume suits both.
                    store.resumeParkedWork(item)
                }
                .buttonStyle(StoryActionStyle(tint: StoryStyle.ink(.blue)))
                .accessibilityLabel("Resume \(item.title)")
                .accessibilityHint(offer?.action == .continueThread
                    ? "Adds a stretch to the same session from now"
                    : "Starts a new session from now")
                .help(ContinuationPolicy.explanation)
                IconButton(systemImage: "xmark",
                           help: "Dismiss parked work",
                           label: "Dismiss parked work for \(item.title)") {
                    switch store.dismissParkedWork(item) {
                    case .saved: actionError = nil
                    case .failed(let message): actionError = message
                    }
                }
                if compact && moreCount > 0 {
                    Spacer(minLength: Tokens.Space.xs)
                    moreButton(count: moreCount)
                }
            }
            .frame(maxWidth: compact ? .infinity : nil, alignment: .leading)
            .fixedSize(horizontal: !compact, vertical: true)
        }
    }

    private func moreButton(count: Int) -> some View {
        Button {
            showingMore.toggle()
        } label: {
            HStack(spacing: 3.zoomed) {
                Text("+\(count) more")
                    .font(Tokens.Typography.caption)
                    .lineLimit(1)
                Image(systemName: showingMore ? "chevron.up" : "chevron.down")
                    .font(Tokens.Typography.caption)
            }
            .fixedSize()
            .foregroundStyle(StoryStyle.supportingInk)
            .padding(.horizontal, Tokens.Space.xs)
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
        .help(showingMore ? "Hide other parked work" : "Show \(count) more parked")
        .accessibilityLabel(showingMore ? "Hide \(count) more parked" : "Show \(count) more parked")
    }
}

/// Observes `SessionClockModel.storyMinute` so "how long ago" refreshes once a
/// minute from the store's single ticker without adding a view timer.
private struct ParkedRelativeTimeText: View {
    let parkedAt: Date
    /// How long this work usually takes, when it fits before the next meeting.
    let fitReason: String?
    @ObservedObject var clock: SessionClockModel
    let now: () -> Date

    var body: some View {
        let _ = clock.storyMinute
        let ago = Tokens.relative(parkedAt, from: now())
        Text(["Parked", ago, fitReason].compactMap { $0 }.joined(separator: " · "))
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            .lineLimit(1)
    }
}
