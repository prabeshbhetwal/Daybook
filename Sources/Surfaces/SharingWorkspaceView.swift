import AppKit
import SwiftUI

/// Settings controls for opt-in personal sync and team summaries. Transfers
/// require a preview and explicit confirmation.
struct SharingWorkspaceView: View {
    @ObservedObject var store: SessionStore
    @StateObject private var model: SharingWorkspaceModel
    @State private var confirmDisconnect = false
    @State private var confirmSetAside = false
    @Environment(\.scrollSettingsToID) private var scrollToSetting

    private enum Feedback: Hashable {
        case status, recovery
    }

    init(store: SessionStore) {
        self.store = store
        _model = StateObject(wrappedValue: SharingWorkspaceModel(store: store))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.l) {
            if let status = model.status, status != model.recoveryIssue {
                Text(status)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(model.statusIsError ? Tokens.Colour.danger : StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(Feedback.status)
            }
            personalSection
            Divider()
            teamSection
        }
        .buttonStyle(.zoomedBordered)
        .padding(.top, Tokens.Space.m)
        .onAppear { model.reloadSettings() }
        .onChange(of: model.feedbackRevision) {
            guard let status = model.status,
                  model.statusIsError || model.activeConfirmation == nil else { return }
            scrollToSetting?(status == model.recoveryIssue ? Feedback.recovery : Feedback.status)
        }
        .announcesChanges(to: model.status ?? model.recoveryIssue)
        .accessibilityElement(children: .contain)
    }

    private var personalSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            Text("Copy Between Macs")
                .font(Tokens.Typography.settingsHeading)
                .accessibilityAddTraits(.isHeader)
            Text("Copies completed sessions between your own Macs through iCloud Drive or another folder you pick. Notes stay off unless you include them. App use stays on this Mac.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)

            if let problem = model.recoveryIssue {
                Text(problem).foregroundStyle(Tokens.Colour.danger).id(Feedback.recovery)
                Button("Set Aside Interrupted Import…") { confirmSetAside = true }
                    .disabled(model.isBusy)
                    .confirmationDialog("Set aside this import and its undo receipt?", isPresented: $confirmSetAside) {
                        Button("Set Aside Receipts", role: .destructive) { model.setAsideImport() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Your current sessions and notes stay in place. Daybook keeps the receipts separately and stops retrying. Review your history before importing again. You will lose Undo for this import.")
                    }
            }
            folderRow(title: "Personal folder",
                      path: model.personalFolderPath,
                      choose: model.choosePersonalFolder,
                      iCloud: model.useICloudDriveForPersonal)

            Toggle("Include notes in personal sync", isOn: $model.includeNotes)
                .toggleStyle(.checkbox)
                .onChange(of: model.includeNotes) { _, _ in model.invalidatePersonalPreviews() }
                .accessibilityHint("Notes are left out unless this is ticked")

            HStack(spacing: Tokens.Space.s) {
                Button("Preview Export", action: model.previewPersonalExport)
                    .disabled(model.personalFolderPath == nil || model.isBusy)
                    .help(model.personalFolderPath == nil ? "Choose a folder first." : "")
                    .accessibilityHint("Shows what would be written. Nothing is sent yet")
                Button("Look for Updates", action: model.lookForPersonalUpdates)
                    .disabled(model.personalFolderPath == nil || model.isBusy)
                    .help(model.personalFolderPath == nil ? "Choose a folder first." : "")
                    .accessibilityHint("Reads other Macs’ files and shows a preview. Nothing is imported yet")
            }

            if let preview = model.exportPreview {
                exportPreview(preview)
            }
            if let preview = model.importPreview {
                personalPreview(preview)
            }

            if model.canUndo {
                Button("Undo Last Import", action: model.undoImport)
                    .disabled(model.isBusy)
                    .accessibilityHint("Restores sessions and notes only if nothing later would be lost")
            }
        }
    }

    private func exportPreview(_ preview: SharingWorkspace.PersonalExportPreview) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Export preview")
                .font(Tokens.Typography.rowTitle)
                .accessibilityAddTraits(.isHeader)
            Text("Destination: \(preview.destinationPath)")
                .font(Tokens.Typography.body)
            Text("\(preview.payload.sessions.count) completed session\(preview.payload.sessions.count == 1 ? "" : "s"). Notes included: \(preview.includeNotes ? "yes, \(preview.noteCount)" : "no").")
                .font(Tokens.Typography.body)
            LazyVStack(alignment: .leading, spacing: Tokens.Space.xs) {
                ForEach(Array(preview.sessionLines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(Tokens.Typography.body).privacySensitive()
                }
            }
            if let removed = preview.payload.removed?.count {
                Text("Also sends which \(removed == 1 ? "session" : "\(removed) sessions") you removed, so your other Macs can remove \(removed == 1 ? "it" : "them") too. No names or notes.")
                    .font(Tokens.Typography.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(preview.excluded, id: \.self) { line in
                Text(line).font(Tokens.Typography.body).foregroundStyle(Tokens.Colour.danger)
            }
            ForEach(preview.warnings, id: \.self) { line in
                Text(line).font(Tokens.Typography.body).foregroundStyle(Tokens.Colour.danger)
            }
            HStack(spacing: Tokens.Space.s) {
                Button("Confirm Send", action: model.confirmExport)
                    .disabled(!preview.canSend)
                    .accessibilityHint("Writes the previewed sessions to the personal folder")
                Button("Cancel Preview", action: model.cancelExport)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Tokens.Space.m)
        .background(Tokens.Colour.surface)
        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
    }

    private func personalPreview(_ preview: SharingWorkspace.ImportPreview) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Import preview")
                .font(Tokens.Typography.rowTitle)
                .accessibilityAddTraits(.isHeader)
            Text("Nothing is written until you confirm. Duplicates are skipped. Conflicts keep this Mac’s session unless you choose otherwise.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(preview.problems, id: \.self) { problem in
                Text(problem)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
            }

            ForEach(preview.notices, id: \.self) { notice in
                Text(notice)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }

            LazyVStack(alignment: .leading, spacing: Tokens.Space.s) {
                ForEach(preview.items) { item in
                    personalItem(item, in: preview)
                }
            }

            ForEach(preview.newCategories, id: \.id) { category in
                Text("New category: \(category.name). \(category.countsTowardFocus ? "Counts as focus" : "Does not count as focus"), as on your other Mac.")
                    .font(Tokens.Typography.body)
            }

            ForEach(preview.focusRules) { offer in
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text(SharingWorkspaceModel.focusRuleLine(offer))
                        .font(Tokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle("Use that rule on this Mac too", isOn: model.focusRuleBinding(for: offer.id))
                        .toggleStyle(.checkbox)
                        .accessibilityLabel("Use that rule on this Mac too, \(offer.name)")
                }
            }

            if preview.includeNotes {
                Text("Selected notes to import: \(preview.selectedNotes().count). Existing local notes are kept.")
                    .font(Tokens.Typography.body)
            } else {
                Text("Notes are not included in this import.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            ForEach(preview.rejectedNotes, id: \.self) { note in
                Text(note)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }

            HStack(spacing: Tokens.Space.s) {
                Button("Confirm Import", action: model.confirmImport)
                    .disabled(!preview.canApply && !preview.settlesConflict)
                    .accessibilityHint(preview.canApply ? "Applies the previewed changes"
                        : preview.settlesConflict ? "Keeps this Mac’s versions and stops asking about them"
                        : "Select at least one change first")
                Button("Cancel Preview", action: model.cancelPreview)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Tokens.Space.m)
        .background(Tokens.Colour.surface)
        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
    }

    private func personalItem(_ item: SharingWorkspace.ImportItem, in preview: SharingWorkspace.ImportPreview) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(itemTitle(item))
                .font(Tokens.Typography.rowTitle)
            Text(item.reason)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
            if let session = item.incoming ?? item.local {
                Text("\(Tokens.dayLabel(session.start)) · \(Tokens.timeRange(session.start, session.end))")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            if item.kind == .conflict, let local = item.local, let incoming = item.incoming {
                Text(durations: "This Mac · \(local.name) · \(Tokens.dayLabel(local.start)) · \(Tokens.timeRange(local.start, local.end)) · \(Tokens.preciseDuration(local.workSeconds)) · \(preview.categoryName(local.workType))\(edited(local))")
                Text(durations: "Folder · \(incoming.name) · \(Tokens.preciseDuration(incoming.workSeconds)) · \(preview.categoryName(incoming.workType))\(edited(incoming))")
            }
            if item.kind == .conflict {
                Picker("Conflict", selection: model.choiceBinding(for: item.sessionID)) {
                    Text("Keep this Mac").tag(SharingWorkspace.ConflictChoice.keepLocal)
                    Text("Take the folder copy").tag(SharingWorkspace.ConflictChoice.takeIncoming)
                    Text("Keep both").tag(SharingWorkspace.ConflictChoice.keepBoth)
                }
                .pickerStyle(.radioGroup)
                .accessibilityLabel("How to resolve the conflict for \(item.incoming?.name ?? "this session")")
            } else if let action = itemAction(item) {
                Toggle(action,
                       isOn: model.includeBinding(for: item.sessionID))
                    .toggleStyle(.checkbox)
                    .accessibilityLabel([action, (item.incoming ?? item.local)?.name, (item.incoming ?? item.local).map {
                        Tokens.dayLabel($0.start) + " " + Tokens.timeRange($0.start, $0.end)
                    }].compactMap { $0 }.joined(separator: ", "))
            }
        }
        .padding(.vertical, Tokens.Space.xs)
        .accessibilityElement(children: .contain)
    }

    private func itemAction(_ item: SharingWorkspace.ImportItem) -> String? {
        switch item.kind {
        case .add: return "Import this session"
        case .addNote: return "Add this note"
        case .overlap: return "Keep both sessions"
        case .removeLocal: return item.alsoRemoves.map { "Remove it and \($0) here too" } ?? "Remove it here too"
        case .conflict, .duplicate, .incomingDisagreement, .rejected: return nil
        }
    }

    private func edited(_ session: SharingWorkspace.PersonalSession) -> String {
        session.editedAt.map { " · changed \(Tokens.dayLabel($0)), \(Tokens.timeOfDayOnly($0))" } ?? ""
    }

    private var teamSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            Text("Team sharing")
                .font(Tokens.Typography.settingsHeading)
                .accessibilityAddTraits(.isHeader)
            Text("Shares daily totals only. Notes, app use, session names and identifiers stay off the team file. Category names stay off unless you include them.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)

            folderRow(title: "Team folder",
                      path: model.teamFolderPath,
                      choose: model.chooseTeamFolder,
                      iCloud: model.useICloudDriveForTeam)

            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text("Name teammates see")
                    .font(Tokens.Typography.label)
                TextField("Display name", text: $model.teamDisplayName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.saveDisplayName() }
                    .onChange(of: model.teamDisplayName) { _, _ in model.invalidateTeamPreview() }
                    .accessibilityLabel("Name teammates see")
            }

            Toggle("Include category names", isOn: $model.includeCategories)
                .toggleStyle(.checkbox)
                .onChange(of: model.includeCategories) { _, _ in model.invalidateTeamPreview() }
                .accessibilityHint("Category names can identify clients or projects. They stay off unless you tick this")

            HStack(spacing: Tokens.Space.s) {
                Button("Preview Summary", action: model.previewTeam)
                    .disabled(model.teamFolderPath == nil || model.isBusy)
                    .help(model.teamFolderPath == nil ? "Choose a folder first." : "")
                    .accessibilityHint("Shows the complete summary that would be shared. Nothing is written yet")
                Button("Refresh Contributions", action: model.refreshTeam)
                    .disabled(model.teamFolderPath == nil || model.isBusy)
                    .help(model.teamFolderPath == nil ? "Choose a folder first." : "")
            }

            if let preview = model.teamPreview {
                teamPreview(preview)
            }

            if !model.contributions.isEmpty {
                Text("Contributions")
                    .font(Tokens.Typography.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                ForEach(model.contributions, id: \.file) { item in
                    contributionRow(item.payload)
                }
            }

            Button("Withdraw My Shares", action: model.withdrawShares)
                .disabled(model.teamFolderPath == nil || model.isBusy)
                .help(model.teamFolderPath == nil ? "Choose a folder first." : "")
                .accessibilityHint("Removes the summary files this Mac wrote")

            if model.teamFolderPath != nil {
                Button("Disconnect Team Folder…") { confirmDisconnect = true }
                    .disabled(model.isBusy)
                    .confirmationDialog("Disconnect without withdrawing your summary?", isPresented: $confirmDisconnect) {
                        Button("Disconnect Folder", role: .destructive) { model.disconnectTeam() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Use this when the folder is unavailable. Your old file may still be readable there. Daybook will forget this destination and will no longer be able to withdraw the old file.")
                    }
            }
            Text(SharingWorkspace.revocationLimits)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(SharingWorkspace.revocationLimits)
        }
    }

    private func teamPreview(_ preview: SharingWorkspace.TeamSharePreview) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Summary preview")
                .font(Tokens.Typography.rowTitle)
                .accessibilityAddTraits(.isHeader)
            Text("Destination: \(preview.destinationPath)")
                .font(Tokens.Typography.body)
            Text(SharingWorkspaceModel.whoCanRead(preview.destinationPath))
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
            Text("Shown as \(preview.displayName). \(preview.payload.days.count) day\(preview.payload.days.count == 1 ? "" : "s"). Category names: \(preview.includeCategories ? "included" : "left out").")
                .font(Tokens.Typography.body)
            ForEach(preview.payload.days, id: \.day) { day in
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text(durations: "\(day.day): \(Tokens.duration(day.focusedSeconds)) focus, \(Tokens.duration(day.restSeconds)) rest, \(Tokens.duration(day.otherSeconds)) other work, \(day.sessionCount) session\(day.sessionCount == 1 ? "" : "s")")
                        .font(Tokens.Typography.body)
                    if preview.includeCategories {
                        ForEach(day.categories, id: \.name) { category in
                            Text(durations: "\(category.name): \(Tokens.duration(category.seconds))")
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.supportingInk)
                        }
                    }
                }
            }
            HStack(spacing: Tokens.Space.s) {
                Button("Share This Summary", action: model.confirmTeamShare)
                    .accessibilityHint("Writes the previewed daily totals into the team folder")
                Button("Cancel Preview", action: model.cancelTeamPreview)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Tokens.Space.m)
        .background(Tokens.Colour.surface)
        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
    }

    private func contributionRow(_ payload: SharingWorkspace.TeamPayload) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(payload.displayName)
                .font(Tokens.Typography.rowTitle)
            Text(SharingWorkspaceModel.contributionDetail(payload))
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
            Text("Sent: \(Tokens.dayLabel(payload.exportedAt)), \(Tokens.timeOfDayOnly(payload.exportedAt))")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
        }
        .accessibilityElement(children: .combine)
    }

    private func folderRow(title: String, path: String?, choose: @escaping () -> Void, iCloud: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(title)
                .font(Tokens.Typography.label)
            Text(path ?? "No folder chosen")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .textSelection(.enabled)
            HStack(spacing: Tokens.Space.s) {
                Button("Choose Folder…", action: choose)
                    .disabled(model.isBusy)
                    .accessibilityHint("Opens a folder picker. macOS asks for access to the folder you choose")
                Button("Use iCloud Drive", action: iCloud)
                    .disabled(model.isBusy)
                    .accessibilityHint("Uses this Mac’s iCloud Drive folder if iCloud Drive is on")
            }
        }
    }

    private func itemTitle(_ item: SharingWorkspace.ImportItem) -> String {
        let name = item.incoming?.name ?? item.local?.name ?? "Session"
        switch item.kind {
        case .add: return "Add \(name)"
        case .addNote: return "Add a note to \(name)"
        case .duplicate: return "Skip \(name)"
        case .conflict: return "Conflict: \(name)"
        case .overlap: return "Overlap: \(name)"
        case .incomingDisagreement: return "Folder copies disagree: \(name)"
        case .rejected: return "Cannot import \(name)"
        case .removeLocal: return "Removed on another Mac: \(name)"
        }
    }
}

@MainActor
final class SharingWorkspaceModel: ObservableObject {
    enum Confirmation { case export, importPreview, team }

    let store: SessionStore
    @Published var personalFolderPath: String?
    @Published var teamFolderPath: String?
    @Published var teamDisplayName = ""
    @Published var includeNotes = false
    @Published var includeCategories = false
    @Published var exportPreview: SharingWorkspace.PersonalExportPreview?
    @Published var importPreview: SharingWorkspace.ImportPreview? {
        didSet { if importPreview == nil { importSources = nil } }
    }
    /// What the import preview was made from, to make it again when history changes under it.
    private var importSources: SharingWorkspaceFiles.Found<SharingWorkspace.PersonalPayload>?
    /// The sends already shown, while the folder holds more than one look takes.
    private var seenSends: Set<String> = []
    @Published var teamPreview: SharingWorkspace.TeamSharePreview?
    @Published var contributions: [(file: String, payload: SharingWorkspace.TeamPayload)] = []
    @Published var status: String? {
        didSet { feedbackRevision &+= 1 }
    }
    @Published private(set) var feedbackRevision = 0
    @Published var statusIsError = false
    @Published var isBusy = false
    @Published private var importState: SessionStore.PersonalImportState = .idle
    var canUndo: Bool { importState == .undoAvailable }
    var recoveryIssue: String? {
        guard case .interrupted(let message) = importState else { return nil }
        return message
    }
    private var teamReadGeneration = UUID()
    // AppKit animations can occupy the global worker pool while the display sleeps.
    private let readQueue = DispatchQueue(label: "com.prabesh.daybook.sharing", qos: .userInitiated)

    var activeConfirmation: Confirmation? {
        if exportPreview != nil { return .export }
        if importPreview != nil { return .importPreview }
        if teamPreview != nil { return .team }
        return nil
    }

    init(store: SessionStore) {
        self.store = store
    }

    func reloadSettings() {
        teamReadGeneration = UUID()
        let loaded = store.sharingSettings()
        if let settings = loaded.0 {
            personalFolderPath = settings.personalFolderPath
            teamFolderPath = settings.teamFolderPath
            teamDisplayName = settings.teamDisplayName
        } else if let error = loaded.1 {
            report(error, success: "")
        }
        refreshImportState(after: store.recoverSharingIfNeeded())
        contributions = []
    }

    /// Recovery belongs to the action. Updating controls must never retry a
    /// failed write, or leave a confirmation for a partially applied change.
    private func refreshImportState(after failure: String?) {
        let previousIssue = recoveryIssue
        importState = store.personalImportState(after: failure)
        if recoveryIssue != nil { invalidatePersonalPreviews() }
        if let previousIssue, status == previousIssue, previousIssue != recoveryIssue {
            status = recoveryIssue
            statusIsError = recoveryIssue != nil
        }
    }

    func setAsideImport() {
        let failure = store.setAsideInterruptedImport()
        invalidatePersonalPreviews()
        refreshImportState(after: failure)
        report(failure, success: "Recovery receipts set aside. Review your history before importing again.")
    }

    func disconnectTeam() {
        let failure = store.disconnectTeamFolder()
        invalidateTeamPreview()
        reloadSettings()
        report(failure, success: "Team folder disconnected. Previously shared files may remain available.")
    }

    func choosePersonalFolder() {
        pickFolder(prompt: "Use for Personal Sync") { url in
            report(store.chooseSharingFolder(url, personal: true), success: "Personal folder chosen. Nothing has been sent yet.")
            invalidatePersonalPreviews()
            reloadSettings()
        }
    }

    func chooseTeamFolder() {
        pickFolder(prompt: "Use for Team Sharing") { url in
            report(store.chooseSharingFolder(url, personal: false), success: "Team folder chosen. Nothing has been shared yet.")
            invalidateTeamPreview()
            reloadSettings()
        }
    }

    func useICloudDriveForPersonal() { useICloudDrive(personal: true) }
    func useICloudDriveForTeam() { useICloudDrive(personal: false) }

    func previewPersonalExport() {
        invalidateImportAndTeam()
        let result = store.previewPersonalExport(includeNotes: includeNotes)
        exportPreview = result.0
        refreshImportState(after: result.1)
        report(result.1, success: "Export preview ready. Nothing has been sent.")
    }

    func confirmExport() {
        guard let preview = exportPreview else { return }
        var left: [String] = []
        let error = store.sendPersonalSync(preview, leaving: &left)
        if error == nil { exportPreview = nil }
        refreshImportState(after: error)
        report(error ?? Self.leftBehind(left), success: "Completed sessions were written to the personal folder.")
    }

    /// The send went out, and something of an earlier one is still there to be read; nil when nothing is.
    static func leftBehind(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let one = names.count == 1
        return "Completed sessions were sent, but \(one ? "an older file" : "\(names.count) older files") could not be removed and may still hold sessions or notes you have since changed or removed: \(names.joined(separator: ", ")). Unlock and delete \(one ? "it" : "them") in Finder, in “\(SharingWorkspace.personalFolderName)”, or send again to retry."
    }

    func cancelExport() {
        exportPreview = nil
        report(nil, success: "Preview cancelled. Nothing was sent.")
    }

    func lookForPersonalUpdates() {
        guard !isBusy else { return }
        invalidateExportAndTeam()
        invalidatePersonalPreviews()
        refreshImportState(after: store.recoverSharingIfNeeded())
        if let recoveryIssue {
            report(recoveryIssue, success: "")
            return
        }
        let request = importGeneration
        isBusy = true
        let includeNotes = self.includeNotes
        let loaded = store.sharingSettings()
        guard let settings = loaded.0,
              let folder = SharingWorkspaceFiles.resolvedFolder(bookmark: settings.personalFolderBookmark,
                                                                path: settings.personalFolderPath) else {
            isBusy = false
            report(loaded.1 ?? "Choose a personal sync folder first.", success: "")
            return
        }
        if let failure = store.revalidateSharingFolders(settings) {
            isBusy = false
            report(failure, success: "")
            return
        }
        let writerID = settings.personalWriterID, seenSends = self.seenSends
        readQueue.async {
            let result: (SharingWorkspaceFiles.Found<SharingWorkspace.PersonalPayload>?, String?)
            do {
                let files = try SharingWorkspaceFiles.readPersonalFiles(chosenFolder: folder, excludingWriter: writerID, skipping: seenSends)
                result = files.files.isEmpty
                    ? (nil, "No other Mac’s personal sync file is in that folder yet.")
                    : (files, nil)
            } catch {
                result = (nil, error.localizedDescription)
            }
            DispatchQueue.main.async {
                self.isBusy = false
                guard self.importGeneration == request, self.includeNotes == includeNotes else { return }
                self.seenSends = result.0?.next ?? []
                if let found = result.0 {
                    self.importSources = found
                    self.importPreview = self.store.previewPersonalImport(payloads: found.files, includeNotes: includeNotes,
                                                                          skippedFiles: found.skipped)
                    self.report(nil, success: "Preview ready. Nothing has been imported.")
                } else {
                    self.importPreview = nil
                    self.report(result.1, success: "")
                }
            }
        }
    }

    func confirmImport() {
        guard let preview = importPreview else { return }
        if let found = importSources, store.whyStale(preview) != nil {
            let fresh = store.previewPersonalImport(payloads: found.files, includeNotes: preview.includeNotes,
                                                    skippedFiles: found.skipped)
            importPreview = SharingWorkspace.carryingChoices(from: preview, to: fresh)
            report(nil, success: "Something here changed while this preview was open, so it was made again. Your choices are kept, except about what changed. Check it, then confirm.")
            return
        }
        if !preview.canApply, preview.settlesConflict {
            let saved = store.settleConflicts(in: preview)
            if saved { importPreview = nil }
            report(saved ? nil : "Your choice could not be saved. Nothing was changed.",
                   success: "This Mac’s versions are kept. You are asked again only if one of them changes.")
            return
        }
        let error = store.applyPersonalImport(preview)
        if error == nil { importPreview = nil }
        refreshImportState(after: error)
        report(error, success: canUndo ? "Import applied. Undo Last Import is available under Copy Between Macs." : "Import applied.")
    }

    func cancelPreview() {
        importPreview = nil
        report(nil, success: "Preview cancelled. Nothing was imported.")
    }

    func undoImport() {
        let error = store.undoPersonalImport()
        if error == nil { invalidatePersonalPreviews() }
        refreshImportState(after: error)
        report(error, success: "The last import was undone.")
    }

    func saveDisplayName() {
        report(store.setTeamDisplayName(teamDisplayName), success: "Display name saved.")
        if let settings = store.sharingSettings().0 {
            teamDisplayName = settings.teamDisplayName
        }
        invalidateTeamPreview()
    }

    func previewTeam() {
        saveDisplayName()
        invalidateExportAndImport()
        let result = store.previewTeamShare(includeCategories: includeCategories)
        teamPreview = result.0
        if let error = result.1 {
            report(error, success: "")
        } else {
            report(nil, success: "Summary preview ready. Nothing has been shared.")
        }
    }

    func confirmTeamShare() {
        guard let preview = teamPreview else { return }
        let error = store.sendTeamShare(preview)
        if error == nil { teamPreview = nil }
        report(error, success: "Team summary saved. " + Self.whoCanRead(preview.destinationPath))
    }

    /// Saving a summary does not show it to anyone: the folder's own sharing does.
    static func whoCanRead(_ path: String) -> String {
        SharingWorkspaceFiles.isICloudDrive(URL(fileURLWithPath: path, isDirectory: true))
            ? "Anyone the “\(SharingWorkspace.teamFolderName)” folder in your iCloud Drive is already shared with can open it. To add a teammate, share that folder with them in Finder."
            : "Teammates can read it once they can open this folder."
    }

    /// `3 days, 5 – 9 Oct, 14h focus`: which days a teammate's summary is about, and what it adds up to.
    static func contributionDetail(_ payload: SharingWorkspace.TeamPayload, now: Date = Date(),
                                   calendar: Calendar = .current, locale: Locale = .current) -> String {
        let days = payload.days.map(\.day).sorted().compactMap { SharingWorkspace.day($0, calendar: calendar) }
        var parts = ["\(payload.days.count) day\(payload.days.count == 1 ? "" : "s")"]
        if let first = days.first, let last = days.last {
            parts.append(first == last ? DateFormats.fullDay(first, now: now, calendar: calendar, locale: locale)
                         : Tokens.dateRange(first, last, now: now, calendar: calendar, locale: locale))
        }
        parts.append("\(Tokens.duration(payload.days.reduce(0) { $0 + $1.focusedSeconds })) focus")
        return parts.joined(separator: ", ")
    }

    func cancelTeamPreview() {
        teamPreview = nil
        report(nil, success: "Preview cancelled. Nothing was shared.")
    }

    func refreshTeam() {
        guard !isBusy else { return }
        let generation = UUID()
        teamReadGeneration = generation
        guard teamFolderPath != nil else {
            contributions = []
            return
        }
        isBusy = true
        let loaded = store.sharingSettings()
        guard let settings = loaded.0,
              let folder = SharingWorkspaceFiles.resolvedFolder(bookmark: settings.teamFolderBookmark,
                                                                path: settings.teamFolderPath) else {
            isBusy = false
            contributions = []
            report(loaded.1 ?? "Choose a team folder first.", success: "")
            return
        }
        if let failure = store.revalidateSharingFolders(settings) {
            isBusy = false
            contributions = []
            report(failure, success: "")
            return
        }
        readQueue.async {
            let result: ([(file: String, payload: SharingWorkspace.TeamPayload)], String?)
            do {
                let found = try SharingWorkspaceFiles.readTeamFiles(chosenFolder: folder)
                result = (found.files, found.skipped.isEmpty ? nil : found.skipped.joined(separator: " "))
            } catch {
                result = ([], error.localizedDescription)
            }
            DispatchQueue.main.async {
                self.isBusy = false
                guard self.teamReadGeneration == generation else { return }
                self.contributions = result.0
                if let error = result.1 {
                    self.report(error, success: "")
                }
            }
        }
    }

    func withdrawShares() {
        let error = store.withdrawTeamShare()
        report(error, success: "This Mac’s team summary files were removed from the folder.")
        // Only this Mac's files went, so read the folder again: everyone
        // else's summaries are still there.
        if error == nil { refreshTeam() }
    }

    private var importGeneration: UInt64 = 0

    func invalidatePersonalPreviews() {
        importGeneration &+= 1
        exportPreview = nil
        importPreview = nil
    }

    func invalidateTeamPreview() {
        teamPreview = nil
    }

    func choiceBinding(for id: UUID) -> Binding<SharingWorkspace.ConflictChoice> {
        Binding(
            get: { self.importPreview?.items.first(where: { $0.sessionID == id })?.choice ?? .keepLocal },
            set: { choice in
                guard var preview = self.importPreview,
                      let index = preview.items.firstIndex(where: { $0.sessionID == id }) else { return }
                preview.items[index].choice = choice
                self.importPreview = preview
            }
        )
    }

    func includeBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: {
                guard let item = self.importPreview?.items.first(where: { $0.sessionID == id }) else { return false }
                return item.choice != .skip
            },
            set: { include in
                guard var preview = self.importPreview,
                      let index = preview.items.firstIndex(where: { $0.sessionID == id }) else { return }
                preview.items[index].choice = include ? .keepBoth : .skip
                self.importPreview = preview
            }
        )
    }

    func focusRuleBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { self.importPreview?.focusRules.first(where: { $0.id == id })?.isAccepted ?? false },
            set: { accepted in
                guard var preview = self.importPreview,
                      let index = preview.focusRules.firstIndex(where: { $0.id == id }) else { return }
                preview.focusRules[index].isAccepted = accepted
                self.importPreview = preview
            }
        )
    }

    /// How the other Mac counts a category, how this one does, and what taking its rule would change.
    static func focusRuleLine(_ offer: SharingWorkspace.FocusRuleOffer) -> String {
        let counts = offer.category.countsTowardFocus
        let other = counts ? "counts as focus" : "does not count as focus"
        let here = offer.here.counts == counts ? "This Mac agrees now, but not for every earlier day."
            : offer.here.counts ? "Here it counts." : "Here it does not."
        return "On your other Mac, \(offer.name) \(other)\(since(offer.category)). \(here) Using that rule here changes earlier days’ totals too, and Undo Last Import does not bring this Mac’s rule back."
    }

    private static func since(_ category: SharingWorkspace.PersonalCategory) -> String {
        category.focusRuleChanges?.last.map { " from \(DateFormats.shortDay($0.from))" } ?? ""
    }

    private func invalidateExportAndTeam() {
        exportPreview = nil
        teamPreview = nil
    }

    private func invalidateImportAndTeam() {
        importPreview = nil
        teamPreview = nil
    }

    private func invalidateExportAndImport() {
        exportPreview = nil
        importPreview = nil
    }

    private func useICloudDrive(personal: Bool) {
        guard !isBusy else { return }
        isBusy = true
        readQueue.async { [weak self] in
            let root = DataBackup.resolveICloudDriveRoot()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isBusy = false
                guard let root else {
                    self.report("iCloud Drive is unavailable. Choose a folder or turn on iCloud Drive.", success: "")
                    return
                }
                self.selectCloudFolder(root, personal: personal)
            }
        }
    }

    private func selectCloudFolder(_ root: URL, personal: Bool) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            report("iCloud Drive is not turned on for this Mac. Choose another folder, or turn iCloud Drive on in System Settings.", success: "")
            return
        }
        report(store.chooseSharingFolder(root, personal: personal),
               success: personal
                ? "Personal sync will use iCloud Drive. Nothing has been sent yet."
                : "Team sharing will use iCloud Drive. Nothing has been shared yet. Once you have sent a summary, share the “\(SharingWorkspace.teamFolderName)” folder with your teammates in Finder.")
        if personal { invalidatePersonalPreviews() } else { invalidateTeamPreview() }
        reloadSettings()
    }

    private func pickFolder(prompt: String, chosen: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = "Daybook reads and writes only inside the folder you choose."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        chosen(url)
    }

    private func report(_ error: String?, success: String) {
        if let error {
            status = error
            statusIsError = true
        } else if !success.isEmpty {
            status = success
            statusIsError = false
        }
    }
}
