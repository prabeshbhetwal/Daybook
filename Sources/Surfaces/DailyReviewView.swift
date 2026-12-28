import SwiftUI

/// Optional end-of-day review. A standalone scroll view for the workspace
/// sheet the window will attach. Every answer, correction and note stays
/// on the surface that already owns it; Finish never waits on a form.
///
/// Continuation work that lives elsewhere takes `onContinue`. When that
/// callback is set, picking a next action reports it and starts nothing
/// here. When it is nil, Continue uses `SessionStore.continueThread` and
/// the existing start path, then focuses session controls.
struct DailyReviewView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var navigation: MainWindowModel
    /// Closes the sheet. Always available.
    var onFinish: () -> Void = {}
    /// Separate continuation work. Nil keeps the existing Focus start path.
    var onContinue: ((DailyReviewNextAction) -> Void)? = nil
    /// Dismisses the sheet before a link opens Story, a report or controls.
    var onLeave: (() -> Void)? = nil

    @FocusState private var finishFocused: Bool
    @FocusState private var renameFocused: Bool
    @State private var renaming: DaySession?
    @State private var renameDraft = ""
    @State private var renameError = ""

    private var snapshot: DailyReviewSnapshot { store.dailyReviewSnapshot() }

    var body: some View {
        let review = snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.xl) {
                header(review)
                if !review.unanswered.isEmpty { unanswered(review) }
                accomplishment(review)
                summary(review)
                if !review.corrections.isEmpty { corrections(review) }
                if let recovery = review.recovery { recoveryNotice(recovery) }
                ReviewWrapUp(store: store, sessions: review.sessions)
                if !review.notes.isEmpty { notes(review) }
                nextAction(review)
                finishBar
            }
            .padding(Tokens.Space.xl)
            .frame(maxWidth: 640.zoomed, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(StoryStyle.canvas)
        .zoomRoot()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Review Today")
        .onAppear { finishFocused = true }
        .transformPreference(OpenInlineFormKey.self) { form in
            if renaming != nil && form == nil {
                form = OpenInlineForm(name: "Rename session") {
                    renaming = nil
                    renameError = ""
                }
            }
        }
    }

    // MARK: - Header

    private func header(_ review: DailyReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            // The sheet's own bar names the review.
            Text(Tokens.longDate(review.day))
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            if review.pendingAway {
                Text("An away question is waiting. Answer it on Today before changing the session.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if review.sessionRunning {
                Text("A session is still running. You can finish this review and come back.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if review.isEmptyDay {
                Text("Nothing is waiting. Finish whenever you like.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Unanswered

    private func unanswered(_ review: DailyReviewSnapshot) -> some View {
        section("Still open") {
            ForEach(review.unanswered) { item in
                if item.kind == .unnamedSession, case .rename(let session) = item.link {
                    unnamedEditor(item, session: session)
                } else {
                    reviewRow(title: item.title, detail: item.detail, action: actionTitle(item.link)) {
                        follow(item.link)
                    }
                }
            }
        }
    }

    /// The same name field Story's inline editor uses, scoped to this row's
    /// record IDs through `renameSession`.
    private func unnamedEditor(_ item: DailyReviewUnanswered, session: DaySession) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text(item.title)
                .font(Tokens.Typography.rowTitle)
            Text(durations: "\(Tokens.timeRange(session.start, session.end)) · \(item.detail)")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
            if renaming?.id == session.id {
                HStack(spacing: Tokens.Space.s) {
                    TextField("Name this session", text: $renameDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(Tokens.Typography.body)
                        .onSubmit { commitRename(session) }
                        .submitScope()
                        .focused($renameFocused)
                        .onAppear {
                            DispatchQueue.main.async { renameFocused = true }
                        }
                        .accessibilityLabel("Name this session")
                    Button("Save") { commitRename(session) }
                        .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                    Button("Cancel") { renaming = nil; renameError = "" }
                        .buttonStyle(StoryLinkStyle())
                }
                if !renameError.isEmpty {
                    Text(renameError)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(Tokens.Colour.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(session.recordIDs.count > 1
                     ? "Name changes apply to the \(session.recordIDs.count) stretches in this row."
                     : "Changes apply to this stretch only.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button("Name This Session") {
                    beginRename(session)
                }
                .buttonStyle(StoryLinkStyle())
                .help("Name this session")
                .accessibilityLabel("Name session from \(Tokens.timeRange(session.start, session.end))")
                .accessibilityHint("Opens the name field for this session's stretches")
            }
        }
        .padding(Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        .overlay(cardEdge)
        .accessibilityElement(children: .contain)
    }

    private func commitRename(_ session: DaySession) {
        guard let original = renaming, original.threadID == session.threadID,
              original.recordIDs == session.recordIDs,
              store.dailyReviewSnapshot().unanswered.contains(where: { $0.link == .rename(original) }) else {
            renameError = "The session changed while you were editing. Check its stretches before renaming it."
            return
        }
        let name = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            renameError = "Enter a name for the session."
            return
        }
        if store.renameSession(original, to: name) {
            renaming = nil
            renameError = ""
        } else {
            renameError = store.correctionError ?? "Could not save that name."
        }
    }

    // MARK: - Accomplishment

    private func accomplishment(_ review: DailyReviewSnapshot) -> some View {
        // The date above already names the day; the figures lead the page.
        // VoiceOver still hears whose they are.
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if review.figuresLine.isEmpty {
                Text("No focus session is recorded for this day.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(durations: review.figuresLine)
                    .font(Tokens.Typography.rowTitle.monospacedDigit())
                    .fixedSize(horizontal: false, vertical: true)
                if let recap = review.recap {
                    DayRecapView(recap: recap)
                        .padding(.top, Tokens.Space.s)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Today")
    }

    // MARK: - Summary

    /// The day in a few written sentences, only when asked for and only while
    /// on-device AI can write. It was a second end-of-day prompt in the rail.
    @ViewBuilder private func summary(_ review: DailyReviewSnapshot) -> some View {
        if review.dayIsCurrent, store.wrapUpOffered, let writer = navigation.notes, writer.isUsable {
            PeriodNote(writer: writer, place: store.notePlace(forDayContaining: review.day),
                       evidence: store.noteEvidence, trigger: .onRequest(label: "Summarise Today"),
                       insets: EdgeInsets(top: Tokens.Space.m, leading: Tokens.Space.m,
                                          bottom: Tokens.Space.m, trailing: Tokens.Space.m),
                       onCard: true)
        }
    }

    // MARK: - Corrections

    private func corrections(_ review: DailyReviewSnapshot) -> some View {
        section("Corrections") {
            ForEach(review.corrections) { correction in
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text(correction.title)
                        .font(Tokens.Typography.rowTitle)
                    Text(correction.detail)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                    if let scope = correction.scopeNote {
                        Text(scope)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: Tokens.Space.m) {
                        if let session = correction.session {
                            Button("Open Session") { follow(.session(session)) }
                                .buttonStyle(StoryLinkStyle())
                                .help("Open this session's report")
                                .accessibilityHint("Opens the session report, where corrections already live")
                        }
                        if correction.canUndo {
                            Button("Undo") { store.undoCorrection(expectedID: correction.id) }
                                .buttonStyle(StoryLinkStyle())
                                .help("Undo this correction")
                                .accessibilityLabel("Undo \(correction.title)")
                                .accessibilityHint("Reverses this correction")
                        }
                    }
                }
                .padding(Tokens.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(StoryStyle.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
                .overlay(cardEdge)
                .accessibilityElement(children: .contain)
            }
        }
    }

    /// Recovery sits apart from any one correction, so Retry names the
    /// operation that failed even when that row is gone.
    private func recoveryNotice(_ recovery: DailyReviewRecovery) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text(recovery.message)
                .font(Tokens.Typography.body)
                .foregroundStyle(Tokens.Colour.danger)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Tokens.Space.m) {
                if recovery.canRetry {
                    Button(recovery.retryLabel) {
                        guard store.correctionRetryRevision == recovery.revision,
                              store.correctionError == recovery.message, store.canRetryCorrection else { return }
                        store.retryLastCorrection()
                    }
                        .buttonStyle(StoryLinkStyle())
                        .accessibilityLabel(recovery.retryLabel)
                }
                if recovery.canDismiss {
                    Button("Dismiss") { store.dismissCorrectionError() }
                        .buttonStyle(StoryLinkStyle())
                }
            }
        }
        .padding(Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colour.attention.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.well))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(recovery.message)
    }

    // MARK: - Notes

    private func notes(_ review: DailyReviewSnapshot) -> some View {
        section("Session notes") {
            ForEach(review.notes) { note in
                reviewRow(title: note.sessionTitle, detail: note.text, action: "Open Session") {
                    follow(.session(note.session))
                }
            }
        }
    }

    // MARK: - Next action

    private func nextAction(_ review: DailyReviewSnapshot) -> some View {
        section("Next") {
            if review.pendingAway {
                Text("Answer the away question before starting something else.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Answer on Today") { follow(.story) }
                    .buttonStyle(StoryActionStyle(tint: StoryStyle.focus))
            } else if review.sessionRunning {
                Text("The running session is the current work. Session controls can pause or stop it.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Session Controls") { follow(.sessionControls) }
                    .buttonStyle(StoryActionStyle())
                    .help("Show session controls")
            } else if review.nextActions.isEmpty {
                Text("Nothing is waiting to continue.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            } else {
                ForEach(review.nextActions) { action in
                    Button(action.buttonTitle) { take(action) }
                        .buttonStyle(StoryActionStyle(tint: StoryStyle.focus))
                        .help(action.accessibilityTitle)
                        .accessibilityLabel(action.accessibilityTitle)
                        .accessibilityHint(help(for: action))
                        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                }
            }
        }
    }

    private var finishBar: some View {
        HStack {
            Spacer(minLength: 0)
            Button("Finish", action: onFinish)
                .buttonStyle(StoryActionStyle(tint: StoryStyle.focus))
                .focused($finishFocused)
                .help("Close the review")
                .accessibilityHint("Closes the daily review. Nothing here is required.")
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
        }
        .padding(.top, Tokens.Space.s)
    }

    // MARK: - Pieces

    private var cardEdge: some View {
        RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
            .strokeBorder(StoryStyle.line, lineWidth: 1)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text(title)
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func reviewRow(title: String, detail: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text(title)
                    .font(Tokens.Typography.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Tokens.Space.s)
            Button(action, action: perform)
                .buttonStyle(StoryLinkStyle())
                .help(action)
        }
        .padding(Tokens.Space.m)
        .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTargetSize, alignment: .leading)
        .background(StoryStyle.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        .overlay(cardEdge)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title). \(detail)")
    }

    private func actionTitle(_ link: DailyReviewLink) -> String {
        switch link {
        case .story: return "Open Today"
        case .sessionControls: return "Session Controls"
        case .session: return "Open Session"
        case .rename: return "Name This Session"
        }
    }

    private func help(for action: DailyReviewNextAction) -> String {
        switch action {
        case .continueThread: return "Continue this work"
        case .quickStart: return "Start this activity"
        case .startSession: return "Open session controls to start"
        }
    }

    /// Leaves the sheet, then opens the surface that already owns the answer.
    private func follow(_ link: DailyReviewLink) {
        onLeave?()
        switch link {
        case .story:
            navigation.openToday(date: store.now())
        case .sessionControls:
            navigation.focusSessionControls()
        case .session(let session):
            navigation.openToday(date: session.start)
            navigation.openReport(for: session)
        case .rename(let session):
            beginRename(session)
        }
    }

    private func beginRename(_ session: DaySession) {
        renaming = session
        renameDraft = session.name
        renameError = ""
        DispatchQueue.main.async { renameFocused = true }
    }

    /// Revalidates idle state, a waiting away question and the action itself
    /// immediately before dispatch, including the callback path.
    private func take(_ action: DailyReviewNextAction) {
        guard store.dailyReviewAllows(action) else { return }
        if let onContinue {
            onLeave?()
            onContinue(action)
            return
        }
        if case .startSession = action {
            onLeave?()
            navigation.focusSessionControls()
            return
        }
        guard store.takeDailyReviewNextAction(action) else { return }
        onLeave?()
        navigation.focusSessionControls()
    }
}
