import AppKit
import Foundation

extension SettingsModel {
    func beginBackupIntegrityOperation() {
        backupIntegrityOperations += 1
        backupIntegrityBusy = true
    }

    func endBackupIntegrityOperation() {
        backupIntegrityOperations = max(0, backupIntegrityOperations - 1)
        backupIntegrityBusy = backupIntegrityOperations > 0
    }

    /// Reads the data folder without writing it or touching preferences.
    func refreshLocalDataHealth(announce: Bool = false) {
        let directory = dataDirectoryURL
        beginBackupIntegrityOperation()
        backupWork { [weak self] in
            let health = BackupIntegrity.health(of: directory)
            let publish: () -> Void = {
                guard let self else { return }
                self.localDataHealth = health
                if announce {
                    self.backupIntegrityStatus = health.summary
                }
                self.endBackupIntegrityOperation()
            }
            if Thread.isMainThread { publish() } else { DispatchQueue.main.async(execute: publish) }
        }
    }

    /// Asks for a backup folder and previews it. Cancel keeps the last preview.
    func chooseBackupToPreview() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Preview"
        panel.message = "Daybook reads this backup and does not apply it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        previewBackup(at: url)
    }

    /// Inspects `url` off the main thread. Does not write the backup, the
    /// live data folder, or preferences.
    func previewBackup(at url: URL) {
        beginBackupIntegrityOperation()
        backupIntegrityStatus = "Reading the backup…"
        let folder = url
        backupWork { [weak self] in
            let accessed = folder.startAccessingSecurityScopedResource()
            defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
            let preview = BackupIntegrity.inspect(folder)
            let publish: () -> Void = {
                guard let self else { return }
                self.previewedBackupFolder = folder
                self.backupPreview = preview
                self.backupIntegrityStatus = preview.summary
                self.endBackupIntegrityOperation()
            }
            if Thread.isMainThread { publish() } else { DispatchQueue.main.async(execute: publish) }
        }
    }

    /// Asks for an empty folder and recovers the previewed backup into it.
    func chooseRecoveryDestination() {
        guard backupPreview?.canRecover == true else {
            backupIntegrityStatus = "Preview an intact backup before recovering it."
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Recover Here"
        panel.message = "Choose an empty folder. Daybook copies the backup there and does not replace your current data."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        recoverPreviewedBackup(to: url)
    }

    /// Recovers the last preview into `destination` when that folder is empty
    /// and outside the live data folder. Preferences stay a file.
    func recoverPreviewedBackup(to destination: URL) {
        guard let preview = backupPreview, preview.canRecover else {
            backupIntegrityStatus = "Preview an intact backup before recovering it."
            return
        }
        guard let source = previewedBackupFolder else {
            backupIntegrityStatus = "Preview a backup before recovering it."
            return
        }
        recoverBackup(from: source, to: destination, expected: preview)
    }

    func recoverBackup(from backup: URL, to destination: URL, expected: BackupIntegrity.Preview? = nil) {
        let live = dataDirectoryURL
        beginBackupIntegrityOperation()
        backupIntegrityStatus = "Recovering into the empty folder…"
        backupWork { [weak self] in
            let accessedBackup = backup.startAccessingSecurityScopedResource()
            let accessedDest = destination.startAccessingSecurityScopedResource()
            defer {
                if accessedBackup { backup.stopAccessingSecurityScopedResource() }
                if accessedDest { destination.stopAccessingSecurityScopedResource() }
            }
            let result: Result<BackupIntegrity.Preview, Error> = Result {
                try BackupIntegrity.recover(from: backup, to: destination, liveDataDirectory: live, expected: expected)
            }
            let publish: () -> Void = {
                guard let self else { return }
                switch result {
                case .success:
                    self.backupIntegrityStatus = "Recovered into \(destination.lastPathComponent). Your current Daybook data was left as it is."
                case .failure(let error):
                    self.backupIntegrityStatus = error.localizedDescription
                }
                self.endBackupIntegrityOperation()
            }
            if Thread.isMainThread { publish() } else { DispatchQueue.main.async(execute: publish) }
        }
    }

    /// Asks for a folder and writes a portable copy of the previewed backup.
    func chooseExportDestination() {
        guard backupPreview?.canExport == true else {
            backupIntegrityStatus = "Preview a backup that can be copied before exporting it."
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export Here"
        panel.message = "Daybook writes a new folder with a copy of this backup. Nothing is uploaded."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportPreviewedBackup(into: url)
    }

    func exportPreviewedBackup(into parent: URL) {
        guard let source = previewedBackupFolder else {
            backupIntegrityStatus = "Preview a backup before exporting it."
            return
        }
        guard let preview = backupPreview, preview.canExport else { return }
        exportBackup(from: source, into: parent, expected: preview)
    }

    /// Creates a new dated folder inside `parent` and copies the backup there.
    func exportBackup(from backup: URL, into parent: URL, expected: BackupIntegrity.Preview? = nil) {
        let live = dataDirectoryURL
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        beginBackupIntegrityOperation()
        backupIntegrityStatus = "Exporting a portable copy…"
        backupWork { [weak self] in
            let accessedBackup = backup.startAccessingSecurityScopedResource()
            let accessedParent = parent.startAccessingSecurityScopedResource()
            defer {
                if accessedBackup { backup.stopAccessingSecurityScopedResource() }
                if accessedParent { parent.stopAccessingSecurityScopedResource() }
            }
            let result: Result<URL, Error> = Result {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else {
                    throw BackupIntegrity.Failure.notADirectory
                }
                // The same revalidation every backup and prune runs: no
                // link, no Trash, no overlap with the live data folder.
                try DataBackup.validateDestination(parent, liveDataDirectory: live)
                if BackupIntegrity.isInsideOrSame(parent, as: backup) || BackupIntegrity.isSymbolicLink(parent, fileManager: .default) {
                    throw BackupIntegrity.Failure.destinationUnsafe
                }
                if BackupIntegrity.isInsideOrSame(parent, as: live) {
                    throw BackupIntegrity.Failure.destinationIsLiveData
                }
                var destination = parent.appendingPathComponent("Daybook Export \(stamp)", isDirectory: true)
                var copy = 1
                while FileManager.default.fileExists(atPath: destination.path) {
                    copy += 1
                    destination = parent.appendingPathComponent("Daybook Export \(stamp) \(copy)", isDirectory: true)
                }
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
                try BackupIntegrity.export(from: backup, to: destination, liveDataDirectory: live, expected: expected)
                return destination
            }
            let publish: () -> Void = {
                guard let self else { return }
                switch result {
                case .success(let folder):
                    self.backupIntegrityStatus = "Exported to \(folder.lastPathComponent). Nothing was uploaded."
                case .failure(let error):
                    self.backupIntegrityStatus = error.localizedDescription
                }
                self.endBackupIntegrityOperation()
            }
            if Thread.isMainThread { publish() } else { DispatchQueue.main.async(execute: publish) }
        }
    }

    /// Portable export of the current data folder: a new backup snapshot with
    /// hashes, written into `parent`. Does not change live files.
    func exportCurrentData(into parent: URL, at date: Date = Date()) {
        let live = dataDirectoryURL
        let preferences = store.backupSnapshot
        beginBackupIntegrityOperation()
        backupIntegrityStatus = "Exporting current data…"
        let source: URL?
        do {
            source = try DataBackup.clone(of: live)
        } catch {
            endBackupIntegrityOperation()
            backupIntegrityStatus = error.localizedDescription
            return
        }
        backupWork { [weak self] in
            let accessed = parent.startAccessingSecurityScopedResource()
            defer { if accessed { parent.stopAccessingSecurityScopedResource() } }
            let result: Result<URL, Error> = Result {
                if BackupIntegrity.isInsideOrSame(parent, as: live) {
                    throw BackupIntegrity.Failure.destinationIsLiveData
                }
                let output = parent.appendingPathComponent(DataBackup.folderName, isDirectory: true)
                guard !BackupIntegrity.isInsideOrSame(output, as: live),
                      !BackupIntegrity.isSymbolicLink(output, fileManager: .default) else {
                    throw BackupIntegrity.Failure.destinationUnsafe
                }
                return try DataBackup.make(from: source, preferences: preferences, into: parent, at: date,
                                           isICloudDrive: false, portable: true)
            }
            if let source { try? FileManager.default.removeItem(at: source) }
            let publish: () -> Void = {
                guard let self else { return }
                switch result {
                case .success(let folder):
                    self.backupIntegrityStatus = "Exported current data to \(DataBackup.folderName) › \(folder.lastPathComponent)."
                case .failure(let error):
                    self.backupIntegrityStatus = error.localizedDescription
                }
                self.endBackupIntegrityOperation()
            }
            if Thread.isMainThread { publish() } else { DispatchQueue.main.async(execute: publish) }
        }
    }

    func chooseCurrentDataExportDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export Here"
        panel.message = "Daybook writes a dated backup folder here. Nothing is uploaded."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if BackupIntegrity.isInsideOrSame(url, as: dataDirectoryURL) {
            backupIntegrityStatus = "Choose a folder outside Daybook's own data folder."
            return
        }
        exportCurrentData(into: url)
    }
}
