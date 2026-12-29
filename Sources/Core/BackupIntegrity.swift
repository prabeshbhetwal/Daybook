import CryptoKit
import Foundation

/// Integrity of a Daybook backup folder: a hashed manifest written with every
/// new snapshot, a read-only inspection of a chosen folder, recovery into a
/// new empty destination, and a portable copy. Nothing here writes the live
/// data folder or applies preferences.
enum BackupIntegrity {
    static let manifestFile = "backup-manifest.json"
    static let formatName = "daybook-backup-manifest"
    static let formatVersion = 1
    /// Finder metadata ignored in manifests, inspection and copies.
    static let ignoredMetadataNames: Set<String> = [".DS_Store"]
    static let recoveryStagePrefix = ".daybook-recover-"

    /// Caps that keep a hostile or damaged folder from exhausting memory or
    /// walking the rest of the disk.
    enum Limits {
        static let maxManifestBytes = 1_048_576
        static let maxFiles = 8_192
        static let maxEntries = 16_384
        static let maxRelativePathLength = 512
        static let maxPathComponents = 32
        static let maxFileBytes = 512 * 1_024 * 1_024
        static let maxAggregateBytes = 1_024 * 1_024 * 1_024
        static let maxWalkDepth = 32
        static let hashChunkBytes = 64 * 1_024
        static let maxJSONLLines = 200_000
        static let maxJSONLLineBytes = 1_048_576
        static let maxHealthFileBytes = 64 * 1_024 * 1_024
        static let maxHealthDirectoryEntries = 4_096
    }

    /// How a chosen backup folder reads.
    enum Status: String, Equatable {
        /// Manifest present and every listed file matches its hash.
        case intact
        /// Made before manifests existed, and holds recognizable Daybook files.
        case legacy
        /// A listed file's bytes no longer match, or the folder holds files the manifest does not.
        case tampered
        /// A listed file is missing, or a copy never finished.
        case partial
        /// The folder is not a readable Daybook backup, or the manifest cannot be parsed.
        case corrupt
        /// A readable folder that is not a Daybook backup.
        case unrecognized
        /// A Daybook manifest this version does not read.
        case unsupported
        /// A symlink, a path that leaves the folder, or another unsafe entry.
        case unsafe
        /// The folder is gone or cannot be read.
        case unreadable
    }

    struct FileRecord: Codable, Equatable {
        var path: String
        var sha256: String
        var bytes: Int
    }

    struct Manifest: Codable, Equatable {
        var format: String
        var version: Int
        var createdAt: Date
        var files: [FileRecord]
        /// Which Mac made it (`MachineIdentity.backupID`) and how many sessions it holds, for clean-up.
        /// Missing in backups made before 1.18, which ignore both.
        var machineID: String? = nil
        var sessionCount: Int? = nil
    }

    /// Read-only preview of a backup. Built without writing the folder or
    /// applying any of its preferences.
    struct Preview: Equatable {
        var folderName: String
        var status: Status
        var fileCount: Int
        var byteCount: Int
        var hasPreferences: Bool
        var hasSessions: Bool
        var createdAt: Date?
        var issues: [String]
        var files: [FileRecord]
        /// SHA-256 of the manifest bytes at inspection, when a manifest was read.
        var manifestDigest: String?

        var canRecover: Bool { status == .intact }
        var canExport: Bool { status == .intact || status == .legacy }

        var summary: String {
            switch status {
            case .intact:
                return "This backup matches its recorded hashes."
            case .legacy:
                return "This backup was made before hashes were recorded. It can be previewed and exported, and it is not recovered."
            case .tampered:
                return "This backup does not match its recorded hashes."
            case .partial:
                return "This backup is incomplete."
            case .corrupt:
                return "This backup cannot be read as a Daybook backup."
            case .unrecognized:
                return "This folder is not a Daybook backup."
            case .unsupported:
                return "This backup was written by a newer Daybook and cannot be recovered here."
            case .unsafe:
                return "This backup contains a link or a path that leaves the folder."
            case .unreadable:
                return "This backup folder cannot be read."
            }
        }
    }

    enum Failure: LocalizedError, Equatable {
        case notADirectory
        case destinationNotEmpty
        case destinationUnsafe
        case destinationIsLiveData
        case destinationChanged
        case recoveryRefused(Status)
        case exportRefused(Status)
        case copyFailed(String)
        case boundsExceeded(String)
        case manifestChanged

        var errorDescription: String? {
            switch self {
            case .notADirectory:
                return "Choose a backup folder."
            case .destinationNotEmpty:
                return "Choose an empty folder. Recovery never replaces files that are already there."
            case .destinationUnsafe:
                return "That folder cannot be used as a recovery destination."
            case .destinationIsLiveData:
                return "Choose a folder outside Daybook's own data folder."
            case .destinationChanged:
                return "The destination folder changed during the copy, so nothing was recovered."
            case .recoveryRefused(let status):
                return "This backup cannot be recovered (\(status.rawValue)). Preview it, then choose an intact backup."
            case .exportRefused(let status):
                return "This backup cannot be exported (\(status.rawValue))."
            case .copyFailed(let reason):
                return "The copy did not finish: \(reason)"
            case .boundsExceeded(let reason):
                return reason
            case .manifestChanged:
                return "The backup manifest changed after it was previewed, so nothing was recovered."
            }
        }
    }

    #if DAYBOOK_VERIFICATION
    /// Checks use these to interrupt a copy without racing another process.
    static var testingFailCopyAfter: Int?
    static var testingDuringCopy: ((URL) -> Void)?
    #endif

    static let daybookFileNames: Set<String> = [
        "sessions.json", "app-usage.json", "app-usage-journal.jsonl",
        "session-metadata.json", "session-metadata-journal.jsonl",
        "break-log.json", "pomodoro-log.json", "machine-events.jsonl",
        "ambient-power.json", "correction-history.json", "leisure.json",
        "corrections.json", "ai-labels.json", DataBackup.preferencesFile,
        ProjectHistoryArchive.fileName, WorkPatterns.sidecarFileName,
        AwardArchive.fileName, AwardArchive.recoveryName
    ]

    static func isIgnoredMetadata(_ name: String) -> Bool {
        ignoredMetadataNames.contains(name)
    }

    /// Writes `backup-manifest.json` for every regular file already in
    /// `folder`, hashing each one. The reserved root manifest is never listed.
    static func writeManifest(in folder: URL, createdAt: Date, machineID: String? = nil,
                              fileManager: FileManager = .default) throws {
        let files = try listRegularFiles(in: folder, fileManager: fileManager, hashing: true)
            .filter { $0.path != manifestFile && !isIgnoredMetadata(($0.path as NSString).lastPathComponent) }
        let manifest = Manifest(format: formatName, version: formatVersion,
                                createdAt: createdAt, files: files,
                                machineID: machineID, sessionCount: sessionCount(in: folder))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        guard data.count <= Limits.maxManifestBytes else {
            throw Failure.boundsExceeded("The backup lists too many files to record hashes.")
        }
        try data.write(to: folder.appendingPathComponent(manifestFile), options: .atomic)
    }

    /// How many sessions the backup in `folder` holds, counted without reading any of them; nil when its
    /// sessions file is missing, a link, or not a list.
    static func sessionCount(in folder: URL) -> Int? {
        let file = folder.appendingPathComponent("sessions.json")
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let data = try? Data(contentsOf: file, options: [.mappedIfSafe]) else { return nil }
        return JSONArrayScan(data)?.elements.count
    }

    /// The count the manifest gives, or the sessions file's own when the manifest gives none or one that file
    /// is too small to hold: a manifest's hashes do not cover the count.
    static func sessionCount(in folder: URL, claimed: Int?) -> Int {
        // No session is written in fewer bytes than this: its identifiers alone take 72.
        let smallestSession = 100
        let file = folder.appendingPathComponent("sessions.json")
        if let claimed, let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           claimed >= 0, claimed <= size / smallestSession { return claimed }
        return sessionCount(in: folder) ?? 0
    }

    /// Inspects `folder` without writing it. Safe to call off the main thread.
    static func inspect(_ folder: URL, fileManager: FileManager = .default) -> Preview {
        let name = folder.lastPathComponent
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory) else {
            return emptyPreview(name, .unreadable, "The folder is missing.")
        }
        guard isDirectory.boolValue else {
            return emptyPreview(name, .corrupt, "That path is not a folder.")
        }
        if isSymbolicLink(folder, fileManager: fileManager) {
            return emptyPreview(name, .unsafe, "The backup folder is a symbolic link.")
        }

        let walked: [FileRecord]
        do {
            walked = try listRegularFiles(in: folder, fileManager: fileManager, hashing: true)
        } catch let failure as Failure {
            let status: Status = {
                if case .boundsExceeded = failure { return .corrupt }
                return .unsafe
            }()
            return emptyPreview(name, status, failure.localizedDescription)
        } catch {
            return emptyPreview(name, .unreadable, error.localizedDescription)
        }

        let payload = walked.filter {
            $0.path != manifestFile && !isIgnoredMetadata(($0.path as NSString).lastPathComponent)
        }
        let bytes = payload.reduce(0) { $0 + $1.bytes }
        let hasPreferences = payload.contains { $0.path == DataBackup.preferencesFile }
        let hasSessions = payload.contains { $0.path == "sessions.json" }
        let looksLikeDaybook = payload.contains { daybookFileNames.contains($0.path) }
            && !walked.contains { $0.path.hasSuffix("/" + manifestFile) }
        let manifestURL = folder.appendingPathComponent(manifestFile)

        guard fileManager.fileExists(atPath: manifestURL.path) else {
            if looksLikeDaybook {
                return Preview(folderName: name, status: .legacy, fileCount: payload.count, byteCount: bytes,
                               hasPreferences: hasPreferences, hasSessions: hasSessions, createdAt: nil,
                               issues: ["Hashes were not recorded for this backup."], files: payload,
                               manifestDigest: nil)
            }
            return Preview(folderName: name, status: .unrecognized, fileCount: payload.count, byteCount: bytes,
                           hasPreferences: hasPreferences, hasSessions: hasSessions, createdAt: nil,
                           issues: ["This folder does not hold Daybook backup files."], files: payload,
                           manifestDigest: nil)
        }
        if isSymbolicLink(manifestURL, fileManager: fileManager) {
            return Preview(folderName: name, status: .unsafe, fileCount: payload.count, byteCount: bytes,
                           hasPreferences: hasPreferences, hasSessions: hasSessions, createdAt: nil,
                           issues: ["The manifest is a symbolic link."], files: payload, manifestDigest: nil)
        }

        let manifest: Manifest
        let digest: String
        do {
            let read = try readManifestData(at: manifestURL, fileManager: fileManager)
            manifest = read.manifest
            digest = read.digest
        } catch Failure.recoveryRefused(.unsupported) {
            return emptyPreview(name, .unsupported, "This version of Daybook cannot read the backup format.")
        } catch {
            return Preview(folderName: name, status: .corrupt, fileCount: payload.count, byteCount: bytes,
                           hasPreferences: hasPreferences, hasSessions: hasSessions, createdAt: nil,
                           issues: ["The manifest cannot be read."], files: payload, manifestDigest: nil)
        }

        var issues: [String] = []
        if manifest.format != formatName {
            issues.append("The manifest format is not one this version of Daybook reads.")
            return Preview(folderName: name, status: .corrupt, fileCount: payload.count, byteCount: bytes,
                           hasPreferences: hasPreferences, hasSessions: hasSessions,
                           createdAt: manifest.createdAt, issues: issues, files: payload, manifestDigest: digest)
        }
        if manifest.version != formatVersion {
            issues.append("This backup uses manifest version \(manifest.version).")
            return Preview(folderName: name, status: .unsupported, fileCount: payload.count, byteCount: bytes,
                           hasPreferences: hasPreferences, hasSessions: hasSessions,
                           createdAt: manifest.createdAt, issues: issues, files: payload, manifestDigest: digest)
        }
        if manifest.files.count > Limits.maxFiles {
            issues.append("The manifest lists too many files.")
            return Preview(folderName: name, status: .corrupt, fileCount: payload.count, byteCount: bytes,
                           hasPreferences: hasPreferences, hasSessions: hasSessions,
                           createdAt: manifest.createdAt, issues: issues, files: payload, manifestDigest: digest)
        }

        var listed: [String: FileRecord] = [:]
        for record in manifest.files {
            guard isSafeRelativePath(record.path) else {
                issues.append("The manifest names a path that leaves the backup folder.")
                return Preview(folderName: name, status: .unsafe, fileCount: payload.count, byteCount: bytes,
                               hasPreferences: hasPreferences, hasSessions: hasSessions,
                               createdAt: manifest.createdAt, issues: issues, files: payload, manifestDigest: digest)
            }
            if record.path == manifestFile || isIgnoredMetadata((record.path as NSString).lastPathComponent) {
                issues.append("The manifest lists a reserved name.")
                return Preview(folderName: name, status: .corrupt, fileCount: payload.count, byteCount: bytes,
                               hasPreferences: hasPreferences, hasSessions: hasSessions,
                               createdAt: manifest.createdAt, issues: issues, files: payload, manifestDigest: digest)
            }
            if listed[record.path] != nil {
                issues.append("The manifest lists the same file twice.")
                return Preview(folderName: name, status: .corrupt, fileCount: payload.count, byteCount: bytes,
                               hasPreferences: hasPreferences, hasSessions: hasSessions,
                               createdAt: manifest.createdAt, issues: issues, files: payload, manifestDigest: digest)
            }
            listed[record.path] = record
        }

        let present = Dictionary(payload.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        guard present.count == payload.count else {
            return emptyPreview(name, .unsafe, "The backup contains ambiguous file names.")
        }
        var missing = false
        var mismatched = false
        for (path, record) in listed {
            guard let found = present[path] else {
                issues.append("\(path) is listed and missing.")
                missing = true
                continue
            }
            if found.sha256 != record.sha256.lowercased() || found.bytes != record.bytes {
                issues.append("\(path) does not match its recorded hash.")
                mismatched = true
            }
        }
        for path in present.keys where listed[path] == nil {
            issues.append("\(path) is in the folder and not in the manifest.")
            mismatched = true
        }

        let status: Status
        if missing { status = .partial }
        else if mismatched { status = .tampered }
        else { status = .intact }

        return Preview(folderName: name, status: status, fileCount: payload.count, byteCount: bytes,
                       hasPreferences: hasPreferences, hasSessions: hasSessions,
                       createdAt: manifest.createdAt, issues: issues, files: payload, manifestDigest: digest)
    }

    /// Copies an intact backup into `destination`. `destination` must already
    /// exist, be empty, and sit outside `liveDataDirectory`. Preferences in
    /// the backup are copied as a file; they are never applied.
    @discardableResult
    static func recover(from backup: URL, to destination: URL, liveDataDirectory: URL,
                        expected: Preview? = nil, fileManager: FileManager = .default) throws -> Preview {
        let preview = inspect(backup, fileManager: fileManager)
        if let expected, preview != expected { throw Failure.manifestChanged }
        guard preview.canRecover else { throw Failure.recoveryRefused(preview.status) }
        try copyBackup(preview: preview, from: backup, to: destination,
                       liveDataDirectory: liveDataDirectory, requireManifest: true,
                       fileManager: fileManager)
        let verified = inspect(destination, fileManager: fileManager)
        guard verified.status == .intact else {
            throw Failure.copyFailed("The recovered folder did not match the backup manifest.")
        }
        return verified
    }

    /// Copies an intact or legacy backup into a new empty folder. Does not
    /// apply preferences.
    @discardableResult
    static func export(from backup: URL, to destination: URL, liveDataDirectory: URL,
                       expected: Preview? = nil, fileManager: FileManager = .default) throws -> Preview {
        let preview = inspect(backup, fileManager: fileManager)
        if let expected, preview != expected { throw Failure.manifestChanged }
        guard preview.canExport else { throw Failure.exportRefused(preview.status) }
        try copyBackup(preview: preview, from: backup, to: destination,
                       liveDataDirectory: liveDataDirectory, requireManifest: preview.status == .intact,
                       fileManager: fileManager)
        let result = inspect(destination, fileManager: fileManager)
        guard result.files == preview.files, result.status == preview.status,
              result.manifestDigest == preview.manifestDigest else { throw Failure.manifestChanged }
        return result
    }

    static func readManifest(at url: URL, fileManager: FileManager = .default) throws -> Manifest {
        try readManifestData(at: url, fileManager: fileManager).manifest
    }

    static func readManifestData(at url: URL, fileManager: FileManager) throws -> (manifest: Manifest, digest: String) {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        if values.isSymbolicLink == true { throw Failure.destinationUnsafe }
        guard values.isRegularFile == true else { throw Failure.notADirectory }
        let size = values.fileSize ?? 0
        guard size > 0, size <= Limits.maxManifestBytes else {
            throw Failure.boundsExceeded("The manifest is empty or larger than Daybook will read.")
        }
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard data.count <= Limits.maxManifestBytes else {
            throw Failure.boundsExceeded("The manifest is larger than Daybook will read.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        struct Version: Decodable { let format: String; let version: Int }
        let version = try decoder.decode(Version.self, from: data)
        if version.format == formatName && version.version != formatVersion {
            throw Failure.recoveryRefused(.unsupported)
        }
        let manifest = try decoder.decode(Manifest.self, from: data)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return (manifest, digest)
    }

    private static func emptyPreview(_ name: String, _ status: Status, _ issue: String) -> Preview {
        Preview(folderName: name, status: status, fileCount: 0, byteCount: 0,
                hasPreferences: false, hasSessions: false, createdAt: nil,
                issues: [issue], files: [], manifestDigest: nil)
    }
}
