import SwiftUI

/// Settings → Privacy & Data → Backups: schedule, destination, hashes,
/// read-only preview, recovery into an empty folder, and portable export.
extension SettingsGroups {
    /// The schedule, where backups go, how long automatic ones stay, what
    /// the last one did, local file health, and a read-only preview.
    var backups: some View {
        SurfacePanel(title: "Backups", layout: layout) {
            preferenceRow("Back up automatically", detail: "Data and preferences, to a dated folder.") {
                RowMenu("Back up automatically", selection: $model.backupSchedule,
                        options: BackupSchedule.allCases) { $0.title }
            }
            rowDivider
            preferenceRow("Back up to", detail: backupDestinationDetail) {
                HStack(spacing: Tokens.Space.s) {
                    if model.backupDestination != .iCloudDrive {
                        Button("Use iCloud Drive") { model.backupDestination = .iCloudDrive }
                            .buttonStyle(.zoomedBordered)
                    }
                    Button("Choose Folder…") { model.chooseBackupFolder() }
                        .buttonStyle(.zoomedBordered)
                        .accessibilityHint("Picks another disk or folder for backups")
                }
            }
            if model.backupSchedule != .off {
                rowDivider
                preferenceRow("Keep automatic backups", detail: "Back Up Now copies are always kept.") {
                    RowMenu("Keep automatic backups", selection: $model.backupRetention,
                            options: BackupRetention.allCases) { $0.title }
                }
            }
            rowDivider
            readOnlyRow("Last backup", value: lastBackupValue, detail: lastBackupDetail)
            if model.backupSchedule != .off {
                rowDivider
                readOnlyRow("Next backup", value: nextBackupValue)
            }
            backupActionRow
            if let status = model.backupStatus {
                explanation(status)
            }
            rowDivider
            localHealthSection
            rowDivider
            previewSection
        }
        .announcesChanges(to: model.backupStatus)
        .announcesChanges(to: model.backupIntegrityStatus)
        .onAppear { model.refreshLocalDataHealth() }
        .announcesChanges(to: model.localDataHealth?.summary)
    }

    private var backupActionRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Tokens.Space.s) { backupActionButtons }
            VStack(alignment: .leading, spacing: Tokens.Space.s) { backupActionButtons }
        }
    }

    @ViewBuilder private var backupActionButtons: some View {
        Button("Back Up Now") { model.backUp() }
            .buttonStyle(.zoomedBordered)
            .accessibilityHint("Copies your Daybook data and preferences to \(model.backupDestination.name)")
        Button("Show Backups") { model.revealBackups() }
            .buttonStyle(.zoomedBordered)
            .accessibilityHint("Opens the backups folder in Finder")
        Button("Export Current Data…") { model.chooseCurrentDataExportDestination() }
            .buttonStyle(.zoomedBordered)
            .disabled(model.backupIntegrityBusy)
            .accessibilityHint("Writes a portable copy of current data to a folder you choose. Nothing is uploaded.")
    }

    private var localHealthSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            readOnlyRow("Local data health",
                        value: model.localDataHealth?.summary ?? "Not checked yet",
                        detail: localHealthDetail,
                        valueLayout: .statusBlock)
            if let health = model.localDataHealth {
                ForEach(health.files.filter(\.present), id: \.name) { file in
                    readOnlyRow(file.name, value: file.detail)
                }
                if !health.setAside.isEmpty {
                    explanation("Set aside earlier: \(health.setAside.joined(separator: ", ")).")
                }
                if !health.migrationCopies.isEmpty {
                    explanation("Older app-use copies kept from a format update: \(health.migrationCopies.joined(separator: ", ")).")
                }
            }
            Button("Check Local Data") { model.refreshLocalDataHealth(announce: true) }
                .buttonStyle(.zoomedBordered)
                .disabled(model.backupIntegrityBusy)
                .accessibilityHint("Reads the local data folder without changing it")
        }
    }

    private var localHealthDetail: String? {
        guard let health = model.localDataHealth else {
            return "Reads files on this Mac only. Nothing is uploaded."
        }
        if health.issues.isEmpty { return "Reads files on this Mac only. Nothing is uploaded." }
        return health.issues.joined(separator: " ")
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            readOnlyRow("Backup preview",
                        value: previewValue,
                        detail: previewDetail,
                        valueLayout: .statusBlock)
            if let preview = model.backupPreview {
                readOnlyRow("Files", value: "\(preview.fileCount)")
                readOnlyRow("Preferences in backup", value: preview.hasPreferences ? "Present as a file" : "None")
                if !preview.issues.isEmpty {
                    explanation(preview.issues.joined(separator: " "))
                }
            }
            previewActionRow
            if let status = model.backupIntegrityStatus {
                explanation(status)
            }
            explanation("Preview reads the chosen folder. Recovery copies an intact backup into an empty folder you pick, and leaves current Daybook data and preferences as they are.")
        }
    }

    private var previewActionRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Tokens.Space.s) { previewActionButtons }
            VStack(alignment: .leading, spacing: Tokens.Space.s) { previewActionButtons }
        }
    }

    @ViewBuilder private var previewActionButtons: some View {
        Button("Preview Backup…") { model.chooseBackupToPreview() }
            .buttonStyle(.zoomedBordered)
            .disabled(model.backupIntegrityBusy)
            .accessibilityHint("Reads a backup folder and shows whether its hashes match. Does not apply it.")
        Button("Recover to Empty Folder…") { model.chooseRecoveryDestination() }
            .buttonStyle(.zoomedBordered)
            .disabled(model.backupIntegrityBusy || model.backupPreview?.canRecover != true)
            .accessibilityHint("Copies an intact backup into an empty folder. Current data is not replaced.")
        Button("Export Backup…") { model.chooseExportDestination() }
            .buttonStyle(.zoomedBordered)
            .disabled(model.backupIntegrityBusy || model.backupPreview?.canExport != true)
            .accessibilityHint("Writes a portable copy of the previewed backup. Nothing is uploaded.")
    }

    private var previewValue: String {
        guard let preview = model.backupPreview else { return "None chosen" }
        switch preview.status {
        case .intact: return "Hashes match"
        case .legacy: return "Made before hashes"
        case .tampered: return "Does not match hashes"
        case .partial: return "Incomplete"
        case .corrupt: return "Unreadable backup"
        case .unrecognized: return "Not a Daybook backup"
        case .unsupported: return "Newer backup format"
        case .unsafe: return "Unsafe contents"
        case .unreadable: return "Folder unreadable"
        }
    }

    private var previewDetail: String? {
        model.backupPreview?.summary
    }

    private var backupDestinationDetail: String {
        switch model.backupDestination {
        case .iCloudDrive:
            return model.iCloudDriveIsOn
                ? "iCloud Drive › \(DataBackup.folderName)"
                : "iCloud Drive is off on this Mac, so nothing is backed up. Turn it on or choose a folder."
        case .folder(let url):
            return "\(url.lastPathComponent) › \(DataBackup.folderName)"
        }
    }

    private var lastBackupValue: String {
        model.backupLog.lastSuccess?.formatted(date: .abbreviated, time: .shortened) ?? "None yet"
    }

    private var lastBackupDetail: String? {
        let log = model.backupLog
        var parts: [String] = []
        switch model.backupUploadState {
        case .uploaded?: parts.append("Uploaded to iCloud.")
        case .uploading?: parts.append("Uploading to iCloud.")
        case .waiting?: parts.append("Waiting to upload to iCloud.")
        case .failed(let reason)?: parts.append("Not uploaded to iCloud: \(reason)")
        case .missing?: parts.append("That backup is no longer where it was made. Back Up Now makes a new one.")
        case .notInICloud?, nil: break
        }
        if let failure = log.failure, let failedAt = log.failedAt, failedAt > (log.lastSuccess ?? .distantPast) {
            parts.append("The latest attempt, \(failedAt.formatted(date: .omitted, time: .shortened)), failed: \(failure) Check the backup folder, then choose Back Up Now.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var nextBackupValue: String {
        switch model.nextBackup() {
        case .off: return "Off"
        case .due: return "Within half an hour"
        case .at(let next): return next.formatted(date: .abbreviated, time: .shortened)
        }
    }
}
