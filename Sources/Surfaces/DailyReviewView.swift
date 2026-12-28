import SwiftUI

struct DailyReviewView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var navigation: MainWindowModel
    var date: Date? = nil
    var onFinish: () -> Void = {}
    var onLeave: (() -> Void)? = nil

    @FocusState private var finishFocused: Bool
    @FocusState private var renameFocused: Bool
    @FocusState private var accomplishmentFocused: Bool
    @State private var renaming: DaySession?
    @State private var renameDraft = ""
    @State private var renameError = ""
    @State private var accomplishment = ""
    @State private var accomplishmentID = UUID()
    @State private var accomplishmentError = ""
    @State private var stepError = ""

    var body: some View {
        let review = store.dailyReviewSnapshot(on: date)
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.xl) {
                header(review)
                if let recovery = review.recovery { recoveryNotice(recovery) }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Tokens.Space.xl) {
                        rhythmColumn(review).frame(minWidth: 290.zoomed, maxWidth: .infinity, alignment: .topLeading)
                        writingColumn(review).frame(minWidth: 290.zoomed, maxWidth: .infinity, alignment: .topLeading)
                    }
                    VStack(alignment: .leading, spacing: Tokens.Space.xl) {
                        rhythmColumn(review)
                        writingColumn(review)
                    }
                }
            }
            .padding(Tokens.Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(StoryStyle.canvas)
        .zoomRoot()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Day Review")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button("Finish", action: onFinish)
                .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                .focused($finishFocused)
                .help("Close Day Review")
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, Tokens.Space.xl)
                .padding(.vertical, Tokens.Space.s)
                .background(StoryStyle.canvas)
        }
        .onAppear { finishFocused = true }
        .transformPreference(OpenInlineFormKey.self) { form in
            if renaming != nil && form == nil {
                form = OpenInlineForm(name: "Rename session") {
                    renaming = nil
                    renameError = ""
                }
            } else if accomplishmentFocused && !accomplishment.isEmpty && form == nil {
                form = OpenInlineForm(name: "Accomplishment") {
                    accomplishment = ""
                    accomplishmentError = ""
                }
            }
        }
    }

    private func header(_ review: DailyReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(Tokens.longDate(review.day))
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.supportingInk)
            if let ribbon = review.ribbon {
                DayRibbonView(ribbon: ribbon, showsPace: false)
            }
            Text(review.headline)
                .font(Tokens.Typography.headline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func rhythmColumn(_ review: DailyReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            DayRecapView(rhythm: review.rhythm, isCurrent: review.dayIsCurrent)
            if review.agents.agents > 0 { agentCard(review.agents) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func writingColumn(_ review: DailyReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            StoryTile(title: "What got done", trailing: nil) {
                ForEach(review.projectAccomplishments) { item in accomplishmentRow(item.title) }
                ForEach(review.accomplishments) { item in accomplishmentRow(item.title) }
                ForEach(review.completedSteps) { step in
                    accomplishmentRow(step.value.text)
                }
                ForEach(review.notes) { note in
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Button(note.sessionTitle) { openNote(note) }
                            .buttonStyle(StoryLinkStyle())
                            .help("Open the session for this note")
                        Text(note.text).font(Tokens.Typography.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .privacySensitive()
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                    TextField("Add an accomplishment", text: $accomplishment)
                        .textFieldStyle(.roundedBorder)
                        .font(Tokens.Typography.control)
                        .focused($accomplishmentFocused)
                        .onSubmit { saveAccomplishment(on: review.day) }
                        .submitScope()
                        .privacySensitive()
                    Button("Add") { saveAccomplishment(on: review.day) }
                        .buttonStyle(StoryLinkStyle())
                        .accessibilityLabel("Add accomplishment")
                        .disabled(accomplishment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !accomplishmentError.isEmpty { failure(accomplishmentError) }
            }
            stillOpen(review)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func accomplishmentRow(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle")
            .font(Tokens.Typography.body)
            .fixedSize(horizontal: false, vertical: true)
            .privacySensitive()
    }

    private func saveAccomplishment(on day: Date) {
        guard !accomplishment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch store.saveDayReviewAccomplishment(accomplishment, on: day, id: accomplishmentID) {
        case .saved:
            accomplishment = ""
            accomplishmentID = UUID()
            accomplishmentError = ""
            Announcement.post("Accomplishment saved")
        case .failed(let error): accomplishmentError = error
        }
    }

    private func openNote(_ note: DailyReviewNote) {
        onLeave?()
        navigation.openReport(for: note.session)
    }

    private func agentCard(_ agents: DailyReviewAgents) -> some View {
        StoryTile(title: "You and your agents", trailing: nil) {
            TimingBar(segments: [
                .init("You on your own", max(0, agents.yours - agents.together), StoryStyle.focus),
                .init("At the same time", agents.together, StoryStyle.successInk),
                .init("Agents on their own", max(0, agents.agents - agents.together), StoryStyle.supportingInk)
            ], height: 7.zoomed)
            HStack(alignment: .top, spacing: Tokens.Space.m) {
                agentFigure("You", agents.yours)
                agentFigure("At once", agents.together)
                agentFigure("Agents", agents.agents)
            }
        }
    }

    private func agentFigure(_ title: String, _ value: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(title).font(Tokens.Typography.caption).foregroundStyle(StoryStyle.supportingInk)
            Text(durations: Tokens.duration(value)).font(Tokens.Typography.rowTitle.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func stillOpen(_ review: DailyReviewSnapshot) -> some View {
        let questions = review.unanswered.filter { $0.kind != .correctionOffer }
        return StoryTile(title: "Still open", trailing: nil) {
            if questions.isEmpty && review.openSteps.isEmpty {
                Text("Nothing waiting for an answer.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            ForEach(questions) { item in
                switch item.kind {
                case .unnamedSession:
                    if case .rename(let session) = item.link { unnamedEditor(item, session: session) }
                case .pendingAway:
                    if let away = store.pendingAway, let id = store.dailyReviewPendingID() {
                        AwayEntryCard(away: away, range: store.pendingAwayRange, note: nil,
                                      error: store.pendingAwaySaveError,
                                      onRetry: { store.retryPendingAwayDecision(expectedID: id) },
                                      onAnswer: { store.resolve($0, expectedID: id) },
                                      onReason: { store.resolve(.tookBreak, label: $0, expectedID: id) })
                    }
                case .unansweredAway:
                    if let receipt = item.receipt, let range = item.visibleRange {
                        StoryDecisionRow(store: store, receipt: receipt, range: range)
                    }
                case .correctionOffer: EmptyView()
                }
            }
            ForEach(review.openSteps) { step in
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text("Next step · \(step.sessionTitle)").font(Tokens.Typography.label)
                    Text(step.value.text).font(Tokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .privacySensitive()
                    Button("Mark Complete") {
                        switch store.changeNextStep(.complete, for: step.id, expecting: step.value) {
                        case .saved:
                            stepError = ""
                            Announcement.post("Next step completed")
                        case .failed(let error): stepError = error
                        }
                    }
                    .buttonStyle(StoryLinkStyle())
                    .accessibilityLabel("Mark next step complete for \(step.sessionTitle)")
                }
            }
            if !stepError.isEmpty { failure(stepError) }
        }
    }

    private func failure(_ message: String) -> some View {
        Text(message).font(Tokens.Typography.body)
            .foregroundStyle(Tokens.Colour.danger)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var cardEdge: some View {
        RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
            .strokeBorder(StoryStyle.line, lineWidth: 1) // zoom: fixed, hairline border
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
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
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
                    HStack(spacing: Tokens.Space.m) {
                        Button("Save") { commitRename(session) }
                            .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                        Button("Cancel") { renaming = nil; renameError = "" }
                            .buttonStyle(StoryLinkStyle())
                    }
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
              store.dailyReviewSnapshot(on: date).unanswered.contains(where: { $0.link == .rename(original) }) else {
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

    private func beginRename(_ session: DaySession) {
        renaming = session
        renameDraft = session.name
        renameError = ""
        DispatchQueue.main.async { renameFocused = true }
    }

}
