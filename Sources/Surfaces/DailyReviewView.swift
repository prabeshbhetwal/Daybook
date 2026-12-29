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
    @FocusState private var editAccomplishmentFocused: Bool
    @FocusState private var tomorrowFocused: Bool
    @State private var renaming: DaySession?
    @State private var renameDraft = ""
    @State private var renameError = ""
    @State private var accomplishment = ""
    @State private var accomplishmentID = UUID()
    @State private var accomplishmentError = ""
    @State private var editingAccomplishment: DayReviewAccomplishment?
    @State private var editedTitle = ""
    @State private var tomorrowDraft = ""
    @State private var tomorrowLoaded = false
    @State private var tomorrowError = ""
    @State private var tomorrowSavedNotice = false
    @State private var stepError = ""

    var body: some View {
        let review = store.dailyReviewSnapshot(on: date)
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.m) {
                header(review)
                if let recovery = review.recovery { recoveryNotice(recovery) }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Tokens.Space.xl) {
                        rhythmColumn(review).frame(minWidth: 290.zoomed, maxWidth: .infinity, alignment: .topLeading)
                        rightColumn(review).frame(minWidth: 290.zoomed, maxWidth: .infinity, alignment: .topLeading)
                    }
                    VStack(alignment: .leading, spacing: Tokens.Space.xl) {
                        rhythmColumn(review)
                        if review.showsTomorrowIntention { tomorrowCard(review) }
                        if review.agents.agents > 0 { agentCard(review.agents) }
                        workCard(review)
                        stillOpen(review)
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
            Button("Finish") {
                if review.showsTomorrowIntention, tomorrowLoaded,
                   tomorrowDraft.trimmingCharacters(in: .whitespacesAndNewlines) != (review.tomorrowIntention ?? ""),
                   !FinishLine.intentionExceedsLimit(tomorrowDraft) {
                    _ = store.saveTomorrowIntention(tomorrowDraft, from: review.day)
                }
                onFinish()
            }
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
            } else if editingAccomplishment != nil && form == nil {
                form = OpenInlineForm(name: "Edit accomplishment", cancel: cancelAccomplishmentEdit)
            } else if accomplishmentFocused && !accomplishment.isEmpty && form == nil {
                form = OpenInlineForm(name: "Accomplishment") {
                    accomplishment = ""
                    accomplishmentError = ""
                }
            } else if tomorrowFocused && tomorrowLoaded && tomorrowDraft != (review.tomorrowIntention ?? "") && form == nil {
                form = OpenInlineForm(name: "First thing tomorrow") {
                    tomorrowDraft = review.tomorrowIntention ?? ""
                    tomorrowError = ""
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
        DayRecapView(rhythm: review.rhythm, isCurrent: review.dayIsCurrent)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rightColumn(_ review: DailyReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            if review.showsTomorrowIntention { tomorrowCard(review) }
            workCard(review)
            if review.agents.agents > 0 { agentCard(review.agents) }
            stillOpen(review)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tomorrowCard(_ review: DailyReviewSnapshot) -> some View {
        let saved = review.tomorrowIntention ?? ""
        let current = tomorrowLoaded ? tomorrowDraft : saved
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        let textBinding = Binding<String>(
            get: { tomorrowLoaded ? tomorrowDraft : saved },
            set: {
                tomorrowLoaded = true
                tomorrowDraft = $0
                tomorrowSavedNotice = false
            }
        )
        return StoryTile(title: "First thing tomorrow", trailing: nil) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                TextField("First thing tomorrow", text: textBinding)
                    .textFieldStyle(.roundedBorder)
                    .font(Tokens.Typography.control)
                    .focused($tomorrowFocused)
                    .onSubmit { saveTomorrow(current, on: review.day) }
                    .submitScope()
                    .privacySensitive()
                    .accessibilityLabel("First thing tomorrow")
                Button("Save") { saveTomorrow(current, on: review.day) }
                    .buttonStyle(StoryLinkStyle())
                    .accessibilityLabel("Save first thing tomorrow")
                    .disabled(trimmed == saved)
            }
            if !tomorrowError.isEmpty {
                failure(tomorrowError)
            } else if tomorrowSavedNotice {
                Text(trimmed.isEmpty ? "Cleared." : "Saved for tomorrow morning.")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
    }

    private func saveTomorrow(_ value: String, on day: Date) {
        switch store.saveTomorrowIntention(value, from: day) {
        case .saved:
            tomorrowLoaded = true
            tomorrowDraft = value.trimmingCharacters(in: .whitespacesAndNewlines)
            tomorrowError = ""
            tomorrowSavedNotice = true
            Announcement.post(tomorrowDraft.isEmpty ? "Cleared first thing tomorrow" : "Saved for tomorrow morning")
        case .failed(let error):
            tomorrowError = error
            tomorrowSavedNotice = false
        }
    }

    private func workCard(_ review: DailyReviewSnapshot) -> some View {
        StoryTile(title: "What got done", trailing: nil) {
            ForEach(review.projectAccomplishments) { item in accomplishmentRow(item.title) }
            ForEach(review.accomplishments) { item in editableAccomplishmentRow(item) }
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
            if let undo = store.dayReviewAccomplishmentUndo(on: review.day) {
                Button("Undo") {
                    saveAccomplishmentChange(store.undoDayReviewAccomplishment(undo))
                }
                .buttonStyle(StoryLinkStyle())
                .help(undo.title)
                .accessibilityLabel(undo.title)
            }
            if !accomplishmentError.isEmpty { failure(accomplishmentError) }
        }
    }

    private func accomplishmentRow(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle")
            .font(Tokens.Typography.body)
            .fixedSize(horizontal: false, vertical: true)
            .privacySensitive()
    }

    @ViewBuilder private func editableAccomplishmentRow(_ item: DayReviewAccomplishment) -> some View {
        if editingAccomplishment == item {
            HStack(spacing: Tokens.Space.s) {
                TextField("Edit accomplishment", text: $editedTitle)
                    .textFieldStyle(.roundedBorder)
                    .font(Tokens.Typography.control)
                    .focused($editAccomplishmentFocused)
                    .onAppear { editAccomplishmentFocused = true }
                    .onSubmit { commitAccomplishmentEdit(item) }
                    .submitScope()
                    .privacySensitive()
                Button("Save") { commitAccomplishmentEdit(item) }
                    .buttonStyle(StoryLinkStyle())
                    .disabled(editedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", action: cancelAccomplishmentEdit)
                    .buttonStyle(StoryLinkStyle())
            }
        } else {
            accomplishmentRow(item.title)
                .contextMenu {
                    Button("Edit Accomplishment") { beginAccomplishmentEdit(item) }
                    .disabled(editingAccomplishment != nil)
                    Button("Remove Accomplishment", role: .destructive) {
                        saveAccomplishmentChange(store.changeDayReviewAccomplishment(item, title: nil))
                    }
                }
                .accessibilityAction(named: Text("Edit accomplishment")) {
                    beginAccomplishmentEdit(item)
                }
                .accessibilityAction(named: Text("Remove accomplishment")) {
                    saveAccomplishmentChange(store.changeDayReviewAccomplishment(item, title: nil))
                }
        }
    }

    private func beginAccomplishmentEdit(_ item: DayReviewAccomplishment) {
        guard editingAccomplishment == nil else { return }
        editingAccomplishment = item
        editedTitle = item.title
        accomplishmentError = ""
    }

    private func cancelAccomplishmentEdit() {
        editingAccomplishment = nil
        editedTitle = ""
        accomplishmentError = ""
    }

    private func commitAccomplishmentEdit(_ item: DayReviewAccomplishment) {
        let result = store.changeDayReviewAccomplishment(item, title: editedTitle)
        if result == .saved { cancelAccomplishmentEdit() }
        saveAccomplishmentChange(result)
    }

    private func saveAccomplishmentChange(_ result: SessionMetadataWriteResult) {
        switch result {
        case .saved: accomplishmentError = ""
        case .failed(let error): accomplishmentError = error
        }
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
        let yours = max(0, agents.yours - agents.together)
        let theirs = max(0, agents.agents - agents.together)
        let total = yours + agents.together + theirs
        return StoryTile(title: "You and your agents", trailing: nil) {
            GeometryReader { geometry in
                let scale = geometry.size.width / max(1, total)
                VStack(alignment: .leading, spacing: 3.zoomed) {
                    Capsule().fill(StoryStyle.supportingInk)
                        .frame(width: (yours + agents.together) * scale, height: 4.zoomed)
                    Capsule().fill(StoryStyle.action)
                        .frame(width: (agents.together + theirs) * scale, height: 4.zoomed)
                        .offset(x: yours * scale)
                }
            }
            .frame(height: 11.zoomed)
            .accessibilityHidden(true)
            .help("Grey shows your work. Blue shows your agents' work. The aligned sections show time at once.")
            HStack(alignment: .top, spacing: Tokens.Space.m) {
                agentFigure("You alone", yours)
                agentFigure("Both at once", agents.together)
                agentFigure("Agents alone", theirs)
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

    @ViewBuilder private func stillOpen(_ review: DailyReviewSnapshot) -> some View {
        let questions = review.unanswered.filter { $0.kind != .correctionOffer }
        if questions.isEmpty && review.openSteps.isEmpty {
            Text("Nothing waiting for an answer.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
        } else {
            StoryTile(title: "Still open", trailing: nil) {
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
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                                nextStepHeading(step)
                            }
                            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                                nextStepHeading(step)
                            }
                        }
                        Text(step.value.text).font(Tokens.Typography.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .privacySensitive()
                    }
                }
                if !stepError.isEmpty { failure(stepError) }
            }
        }
    }

    @ViewBuilder private func nextStepHeading(_ step: DailyReviewStep) -> some View {
        Text("Next step · \(step.sessionTitle)").font(Tokens.Typography.label)
        Button("Mark Complete") {
            switch store.changeNextStep(.complete, for: step.recordID, expecting: step.value) {
            case .saved:
                stepError = ""
                Announcement.post("Next step completed")
            case .failed(let error): stepError = error
            }
        }
        .buttonStyle(StoryLinkStyle())
        .accessibilityLabel("Mark next step complete for \(step.sessionTitle)")
    }

    private func failure(_ message: String) -> some View {
        Text(message).font(Tokens.Typography.body)
            .foregroundStyle(Tokens.Colour.danger)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The same name field Story's inline editor uses, scoped to this row's
    /// record IDs through `renameSession`.
    private func unnamedEditor(_ item: DailyReviewUnanswered, session: DaySession) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                    renameTitle(item.title, session: session)
                }
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    renameTitle(item.title, session: session)
                }
            }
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
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func renameTitle(_ title: String, session: DaySession) -> some View {
        Text(title).font(Tokens.Typography.rowTitle)
        if renaming?.id != session.id {
            Button("Name This Session") { beginRename(session) }
                .buttonStyle(StoryLinkStyle())
                .help("Name this session")
                .accessibilityLabel("Name session from \(Tokens.timeRange(session.start, session.end))")
                .accessibilityHint("Opens the name field for this session's stretches")
        }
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
