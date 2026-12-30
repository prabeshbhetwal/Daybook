import Darwin
import Foundation

/// A copy of everything Daybook keeps: the data folder, plus the preferences
/// that live outside it (categories, activity rules, saved activities). Made
/// on request or on the reader's schedule. Each backup is a new dated folder,
/// and none is ever overwritten; only automatic ones past their keeping
/// period are moved to the Trash.
enum DataBackup {
    /// The iCloud container identifier used by Mac App Store builds.
    static let iCloudContainerIdentifier = "iCloud.com.prabesh.daybook"

    /// iCloud Drive's folder on this Mac. In Direct Download builds anything
    /// written here syncs to the user's iCloud like any other document without
    /// requiring an iCloud entitlement. In Mac App Store builds use
    /// `resolveICloudDriveRoot(fileManager:)` off the main thread instead.
    static var iCloudDriveRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    /// Resolves the iCloud Drive backup root. In Mac App Store builds this uses
    /// Apple's sandboxed Ubiquity container (`Documents/`) and must be called
    /// off the main thread so CloudDocs initialisation never stalls the UI.
    static func resolveICloudDriveRoot(fileManager: FileManager = .default) -> URL? {
        #if MAS_BUILD
        guard fileManager.ubiquityIdentityToken != nil,
              let container = fileManager.url(forUbiquityContainerIdentifier: nil) else {
            return nil
        }
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        if !fileManager.fileExists(atPath: documents.path) {
            try? fileManager.createDirectory(at: documents, withIntermediateDirectories: true)
        }
        return documents
        #else
        return iCloudDriveRoot
        #endif
    }

    /// Result of resolving a persisted security-scoped backup folder bookmark.
    struct ResolvedBookmark: Equatable {
        let url: URL
        /// Non-nil when macOS reported the bookmark stale and regeneration succeeded.
        let refreshedData: Data?
    }

    /// Creates an app-scoped security-scoped bookmark for a user-selected backup folder.
    static func createBookmark(for url: URL) throws -> Data {
        do {
            return try url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            #if MAS_BUILD
            throw error
            #else
            return try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            #endif
        }
    }

    /// Resolves a persisted backup folder bookmark, regenerating fresh bookmark
    /// data whenever macOS reports `isStale`. Resolution never mounts an
    /// offline volume and never shows blocking UI: this runs on background
    /// jobs and on the main thread, and a disk that is not connected is the
    /// caller's problem to report, not macOS's to wait on.
    static func resolveBookmark(_ data: Data) -> ResolvedBookmark? {
        var isStale = false
        let resolved: URL?
        if let scoped = try? URL(resolvingBookmarkData: data,
                                 options: [.withSecurityScope, .withoutMounting, .withoutUI],
                                 relativeTo: nil,
                                 bookmarkDataIsStale: &isStale) {
            resolved = scoped
        } else {
            #if MAS_BUILD
            resolved = nil
            #else
            isStale = false
            resolved = try? URL(resolvingBookmarkData: data,
                                options: [.withoutMounting, .withoutUI],
                                relativeTo: nil,
                                bookmarkDataIsStale: &isStale)
            #endif
        }
        guard let url = resolved else { return nil }
        var refreshed: Data?
        if isStale {
            do {
                refreshed = try withScopedAccess(to: url) { try createBookmark(for: $0) }
            } catch {
                Diagnostics.log("could not refresh a stale backup folder bookmark: \(error)")
            }
        }
        return ResolvedBookmark(url: url, refreshedData: refreshed)
    }

    /// Runs `body` while holding security-scoped access to `url` when needed,
    /// always balancing `startAccessingSecurityScopedResource()` with
    /// `stopAccessingSecurityScopedResource()`.
    static func withScopedAccess<T>(to url: URL, _ body: (URL) throws -> T) rethrows -> T {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return try body(url)
    }

    static let folderName = "Daybook Backups"
    #if MAS_BUILD
    // The store build can export data copied from an older installation,
    // but the migration code itself is excluded from that build.
    static let legacyFolderName = "FocusContinuity Backups"
    #else
    static let legacyFolderName = NameMigration.legacyBackupFolderName
    #endif
    static let preferencesFile = "preferences.plist"
    /// Marks a backup the schedule made, the only kind ever pruned.
    static let automaticMark = "(automatic)"

    enum Failure: LocalizedError {
        case noDestination
        case folderMissing(String)
        /// A saved bookmark that no longer resolves. The stored plain path is
        /// never used in its place: the folder at that path may not be the
        /// one that was chosen, so the reader picks the folder again.
        case folderUnreachable
        case folderIsLink
        case folderInTrash
        case folderOverlapsData
        case notAFolder

        var errorDescription: String? {
            switch self {
            case .noDestination: return "iCloud Drive is not turned on for this Mac, so nothing was backed up. Turn it on in System Settings, or choose a folder."
            case .folderMissing(let name):
                return "The backup folder “\(name)” is not available, so nothing was backed up. "
                    + "If it is on another disk, connect it."
            case .folderUnreachable:
                return "The backup folder could not be opened, so nothing was backed up. "
                    + "If it is on a disk that is not connected, connect it, or choose the folder again in Settings."
            case .folderIsLink:
                return "The backup folder is a symbolic link, so nothing was backed up. "
                    + "Choose the folder itself, not a link to it."
            case .folderInTrash:
                return "The backup folder is in the Trash, so nothing was backed up. Choose a folder outside the Trash."
            case .folderOverlapsData:
                return "The backup folder overlaps Daybook's own data folder, so nothing was backed up. "
                    + "Choose a folder outside it."
            case .notAFolder:
                return "The backup destination is not a folder, so nothing was backed up. Choose a folder."
            }
        }
    }

    /// Revalidated before every backup, prune and export: the folder itself,
    /// reached without a symbolic link, outside the Trash and clear of the
    /// live data folder. Choosing a folder refuses such a destination when
    /// it is picked; this catches one that changed since, or a bookmark
    /// that resolves somewhere new, before anything is written or removed.
    @discardableResult
    static func validateDestination(_ root: URL, liveDataDirectory: URL?,
                                    fileManager: FileManager = .default) throws -> PinnedDirectory {
        let checked = try checkedDirectory(root)
        guard let resolved = realPath(of: root) else { throw Failure.folderIsLink }
        if isTrashLocation(resolved) { throw Failure.folderInTrash }
        if let liveDataDirectory {
            let live = realPath(of: liveDataDirectory)
                ?? liveDataDirectory.resolvingSymlinksInPath().standardizedFileURL
            if BackupIntegrity.isInsideOrSame(resolved, as: live)
                || BackupIntegrity.isInsideOrSame(live, as: resolved) {
                throw Failure.folderOverlapsData
            }
        }
        let pin = try PinnedDirectory(root, path: checked.path, expected: checked.info)
        try pin.verify()
        return pin
    }

    /// Check the spelling the caller supplied. Resolving or standardizing
    /// first would hide a linked ancestor or a trailing "/.".
    private static func checkedDirectory(_ url: URL) throws -> (path: String, info: stat) {
        let host = url.host ?? ""
        guard url.isFileURL, host.isEmpty || host.caseInsensitiveCompare("localhost") == .orderedSame,
              url.path.hasPrefix("/"), !url.path.contains("\0") else {
            throw Failure.notAFolder
        }
        let parts = url.path.split(separator: "/")
        guard !parts.contains("."), !parts.contains(".."),
              !url.relativePath.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw Failure.folderIsLink
        }
        var info = stat()
        var prefix = ""
        if parts.isEmpty && lstat("/", &info) != 0 { throw Failure.folderUnreachable }
        for (index, part) in parts.enumerated() {
            prefix += "/" + part
            guard lstat(prefix, &info) == 0 else {
                if errno == ENOENT { throw Failure.folderMissing(url.lastPathComponent) }
                throw Failure.folderUnreachable
            }
            if info.st_mode & S_IFMT == S_IFLNK {
                guard index == 0, ["/tmp", "/var", "/etc"].contains(prefix) else { throw Failure.folderIsLink }
                let expected = ("private" + prefix).utf8CString.dropLast()
                var bytes = [CChar](repeating: 0, count: expected.count + 1)
                guard readlink(prefix, &bytes, expected.count + 1) == expected.count,
                      bytes.dropLast().elementsEqual(expected),
                      lstat("/private" + prefix, &info) == 0 else { throw Failure.folderIsLink }
                prefix = "/private" + prefix
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw Failure.notAFolder }
        }
        // Open the checked spelling without repeated or trailing slashes.
        return (prefix.isEmpty ? "/" : prefix, info)
    }

    /// Hold the opened directory across a mutation. Descriptor-relative
    /// creates and renames cannot be redirected by replacing its pathname.
    /// For Foundation operations that require a URL, check the entire chain
    /// still names those same directories immediately before use.
    final class PinnedDirectory {
        let url: URL
        let fd: Int32
        private let parent: PinnedDirectory?
        fileprivate struct Identity: Equatable {
            let device: dev_t
            let inode: ino_t
        }
        fileprivate let identity: Identity

        fileprivate init(_ url: URL, path: String, expected: stat, parent: PinnedDirectory? = nil) throws {
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            let descriptor = openat(parent?.fd ?? AT_FDCWD, path, flags)
            guard descriptor >= 0 else { throw Failure.folderUnreachable }
            var opened = stat()
            guard fstat(descriptor, &opened) == 0, opened.st_dev == expected.st_dev,
                  opened.st_ino == expected.st_ino else {
                close(descriptor)
                throw BackupIntegrity.Failure.destinationChanged
            }
            self.url = url
            self.parent = parent
            self.fd = descriptor
            self.identity = Identity(device: opened.st_dev, inode: opened.st_ino)
        }

        deinit { close(fd) }

        func verify() throws {
            var current = stat()
            if let parent {
                try parent.verify()
                guard lstat(url.path, &current) == 0 else { throw BackupIntegrity.Failure.destinationChanged }
            } else {
                current = try checkedDirectory(url).info
            }
            guard current.st_mode & S_IFMT == S_IFDIR,
                  current.st_dev == identity.device, current.st_ino == identity.inode else {
                throw BackupIntegrity.Failure.destinationChanged
            }
        }

        private func verifyChildName(_ name: String) throws {
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
                throw BackupIntegrity.Failure.destinationUnsafe
            }
            try verify()
        }

        /// Only absence permits a fallback to the parent or a new directory.
        func child(_ name: String) throws -> PinnedDirectory? {
            try verifyChildName(name)
            let child = url.appendingPathComponent(name, isDirectory: true)
            var info = stat()
            guard lstat(child.path, &info) == 0 else {
                if errno == ENOENT { return nil }
                throw Failure.folderUnreachable
            }
            if info.st_mode & S_IFMT == S_IFLNK { throw Failure.folderIsLink }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw Failure.notAFolder }
            return try PinnedDirectory(child, path: name, expected: info, parent: self)
        }

        /// A dangling link occupies its name just as a file or folder does.
        func availableName(_ base: String) throws -> String {
            try verifyChildName(base)
            var info = stat()
            var name = base
            var copy = 1
            while fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                copy += 1
                name = "\(base) \(copy)"
            }
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return name
        }

        /// Publish a single entry relative to the two opened directories.
        /// Some volumes lack exclusive rename. Only then check the name
        /// immediately before renameat. That fallback cannot atomically
        /// exclude a competing creator between the two calls.
        func publish(_ source: String, from sourceFD: Int32, as destination: String,
                     exclusiveRename: (Int32, String, Int32, String) -> Int32 = {
                         renameatx_np($0, $1, $2, $3, UInt32(RENAME_EXCL))
                     }) throws {
            try verifyChildName(source)
            if source != destination { try verifyChildName(destination) }
            if exclusiveRename(sourceFD, source, fd, destination) == 0 { return }
            let failure = errno
            guard failure == ENOTSUP else { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
            var info = stat()
            if fstatat(fd, destination, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                throw POSIXError(.EEXIST)
            }
            let lookupFailure = errno
            guard lookupFailure == ENOENT else {
                throw POSIXError(POSIXErrorCode(rawValue: lookupFailure) ?? .EIO)
            }
            guard renameat(sourceFD, source, fd, destination) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        func create(_ name: String) throws -> PinnedDirectory {
            try verifyChildName(name)
            guard mkdirat(fd, name, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard let directory = try child(name) else { throw BackupIntegrity.Failure.destinationChanged }
            return directory
        }
    }

    /// The folder's real path, every link resolved, or nil when it cannot
    /// be resolved (it is missing, or a link in it points nowhere).
    private static func realPath(of url: URL) -> URL? {
        guard let real = url.path.withCString({ realpath($0, nil) }) else { return nil }
        defer { free(real) }
        guard let path = String(cString: real, encoding: .utf8) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Whether `url` is the Trash or inside it: the reader's own `~/.Trash`,
    /// or a volume's `.Trashes`, where macOS puts what it trashes from that
    /// disk. Judged on the resolved path, so a link into the Trash counts.
    static func isTrashLocation(_ url: URL) -> Bool {
        let resolved = (realPath(of: url) ?? url.resolvingSymlinksInPath()).standardizedFileURL
        return resolved.pathComponents.contains { [".trash", ".trashes"].contains($0.lowercased()) }
    }

    /// Whether iCloud Drive is on for this Mac: signed in to iCloud with
    /// iCloud Drive turned on, and its folder present.
    static func iCloudDriveIsOn(fileManager: FileManager = .default, root: URL = iCloudDriveRoot) -> Bool {
        fileManager.ubiquityIdentityToken != nil && fileManager.fileExists(atPath: root.path)
    }

    /// Copies `dataDirectory` and `preferences` into
    /// `<root>/Daybook Backups/<yyyy-MM-dd HHmm>` and returns that
    /// folder. A folder already taken gets " 2", " 3" and so on. An automatic
    /// backup's name ends in "(automatic)". `liveDataDirectory` is the real
    /// data folder (the copy is a clone of it); the destination is refused if
    /// it overlaps it.
    static func make(from dataDirectory: URL?, preferences: [String: Any]?,
                     into root: URL, at date: Date, automatic: Bool = false,
                     isICloudDrive: Bool = true, portable: Bool = false,
                     liveDataDirectory: URL? = nil, machineID: String? = MachineIdentity.backupID,
                     fileManager: FileManager = .default) throws -> URL {
        // When the root is iCloud Drive itself and it is missing, iCloud Drive
        // is off, and creating it would make an ordinary folder that never
        // syncs. A chosen folder that is missing is a disk not connected.
        let rootPin: PinnedDirectory
        do {
            rootPin = try validateDestination(root, liveDataDirectory: liveDataDirectory, fileManager: fileManager)
        } catch Failure.folderMissing where isICloudDrive {
            throw Failure.noDestination
        }
        let current = try rootPin.child(folderName)
        let parentPin: PinnedDirectory?
        #if MAS_BUILD
        parentPin = current
        #else
        // Migration may remove an empty current folder and rename the old
        // one. Check both before allowing either mutation, then pin the result.
        if !portable, let legacy = try rootPin.child(legacyFolderName) {
            try current?.verify()
            try legacy.verify()
            NameMigration.carryFolder(from: legacy.url, to: root.appendingPathComponent(folderName, isDirectory: true),
                                      fileManager: fileManager)
            parentPin = try rootPin.child(folderName)
        } else {
            parentPin = current
        }
        #endif
        let directory = try parentPin ?? rootPin.create(folderName)
        let parent = directory.url
        try directory.verify()
        // A stage left by a copy that did not live to finish (a quit, a
        // crash, a shutdown). The folder may be shared with another Mac, in
        // iCloud Drive or on a network disk, whose copy is still being
        // written, so only a stage begun over a day ago counts as abandoned.
        // It is a part copy, not a backup. Only a folder named exactly as
        // this app names its stages, and a real directory rather than a
        // link, is ours to remove; anything else in the folder is not.
        let now = Int(Date().timeIntervalSince1970)
        if !portable {
            for name in (try? fileManager.contentsOfDirectory(atPath: parent.path)) ?? [] {
                guard name.hasPrefix("."), let start = stagingStart(name),
                      start < now - 86_400 else { continue }
                var stage = try? directory.child(name)
                removeStage(&stage, in: directory, fileManager: fileManager)
            }
        }

        try directory.verify()
        let stamp = stampFormatter.string(from: date) + (automatic ? " " + automaticMark : "")
        let name = try directory.availableName(stamp)
        let destination = parent.appendingPathComponent(name, isDirectory: true)

        // Copied under a hidden name and renamed once whole, so a copy that
        // fails part-way never stands as a backup or counts as the newest
        // when old ones are pruned. The part is this copy's own, not the
        // reader's data, so it is removed.
        let stageName = ".\(destination.lastPathComponent).\(now)-\(UUID().uuidString.prefix(8))\(stageSuffix)"
        let stage = parent.appendingPathComponent(stageName, isDirectory: true)
        var stagePin: PinnedDirectory? = try directory.create(stageName)
        let stageIdentity = stagePin?.identity
        do {
            if let dataDirectory {
                guard fileManager.fileExists(atPath: dataDirectory.path),
                      !BackupIntegrity.isSymbolicLink(dataDirectory, fileManager: fileManager) else {
                    throw BackupIntegrity.Failure.destinationUnsafe
                }
                try copyDirectoryContents(from: dataDirectory, to: stage,
                                          excluding: excludedEntries.union([BackupIntegrity.manifestFile]),
                                          pin: stagePin, fileManager: fileManager)
            }
            if let preferences {
                let data = try PropertyListSerialization.data(fromPropertyList: preferences,
                                                              format: .xml, options: 0)
                try stagePin?.verify()
                try data.write(to: stage.appendingPathComponent(preferencesFile), options: .atomic)
            }
            try stagePin?.verify()
            try BackupIntegrity.writeManifest(in: stage, createdAt: date, machineID: machineID,
                                              fileManager: fileManager)
            let preview = BackupIntegrity.inspect(stage, fileManager: fileManager)
            guard preview.status == .intact else {
                throw BackupIntegrity.Failure.copyFailed("The backup did not match its hashes.")
            }
            try stagePin?.verify()
            // Some shares prohibit renaming an open directory. Keep its
            // parent pinned, and retain the stage identity for cleanup.
            stagePin = nil
            try directory.publish(stageName, from: directory.fd, as: name)
        } catch {
            if stagePin == nil { stagePin = try? directory.child(stageName) }
            if stagePin?.identity == stageIdentity {
                removeStage(&stagePin, in: directory, fileManager: fileManager)
            }
            throw error
        }
        try directory.verify()
        return destination
    }

    private static func removeStage(_ stage: inout PinnedDirectory?, in parent: PinnedDirectory,
                                    fileManager: FileManager) {
        guard let url = stage?.url else { return }
        do {
            try stage?.verify()
            stage = nil
            try parent.verify()
            try fileManager.removeItem(at: url)
        } catch {
            Diagnostics.log("could not safely remove a backup stage: \(error)")
        }
    }

    /// A copy of the data folder in the temporary folder, taken where the
    /// app writes it so no file is caught mid-write. On APFS the copy is a
    /// clone: near-instant, and no extra space until the original changes.
    /// Nil when there is no data folder yet. Ephemeral runtime entries (lock
    /// file, run marker, live UNIX socket) and expirable/recreatable folders
    /// (`beats`, `agent-activity`, `adapters`) are skipped before copying so
    /// non-copyable entries such as `agent-events.sock` never abort a backup.
    static func clone(of dataDirectory: URL, fileManager: FileManager = .default) throws -> URL? {
        guard fileManager.fileExists(atPath: dataDirectory.path) else { return nil }
        // Clones a quit or crash left before the copy finished. The temporary
        // folder is shared with self-test runs, so only one over an hour old
        // is taken as abandoned: a copy takes seconds.
        // A copy keeps its source's dates, so the time a clone was made is
        // in its name.
        let temporary = fileManager.temporaryDirectory
        let now = Int(Date().timeIntervalSince1970)
        for name in (try? fileManager.contentsOfDirectory(atPath: temporary.path)) ?? []
        where name.hasPrefix(clonePrefix) {
            let made = Int(name.dropFirst(clonePrefix.count).prefix { $0 != "-" }) ?? now
            if now - made > 3_600 {
                try? fileManager.removeItem(at: temporary.appendingPathComponent(name, isDirectory: true))
            }
        }
        let clone = temporary.appendingPathComponent("\(clonePrefix)\(now)-\(UUID().uuidString)", isDirectory: true)
        do {
            try copyDirectoryContents(from: dataDirectory, to: clone,
                                      excluding: excludedEntries,
                                      fileManager: fileManager)
            return clone
        } catch {
            try? fileManager.removeItem(at: clone)
            throw error
        }
    }

    /// Top-level data-folder entries omitted from backups:
    /// - `InstanceLock.fileName` and `RunMarker.fileName` describe this running
    ///   process, not history (a restored run marker would read as a crash).
    /// - `BeatArchive.folderName` and `AgentActivityArchive.folderName` expire
    ///   after retention; keeping them in iCloud Drive would keep them forever.
    /// - `AgentAdapterContract.socketFileName` is a live UNIX domain socket that
    ///   `FileManager.copyItem` cannot copy.
    /// - `"adapters"` holds installed adapter scripts, not user history.
    private static let excludedEntries: Set<String> = [
        SharingWorkspace.sidecarFileName,
        SharingWorkspace.pendingFileName,
        SharingWorkspace.undoFileName,
        SharingMemory.fileName,
        InstanceLock.fileName,
        RunMarker.fileName,
        BeatArchive.folderName,
        AgentActivityArchive.folderName,
        AgentAdapterRegistry.socketFileName,
        "adapters"
    ]

    /// Copies every regular file and subdirectory from `source` into a newly
    /// created `destination`, skipping top-level `excluding` names, symbolic
    /// links (never followed) and any special file (UNIX domain socket, FIFO,
    /// device node) at any depth.
    private static func copyDirectoryContents(from source: URL, to destination: URL,
                                              excluding: Set<String>, pin: PinnedDirectory? = nil,
                                              fileManager: FileManager) throws {
        if pin == nil { try fileManager.createDirectory(at: destination, withIntermediateDirectories: false) }
        let entries = try fileManager.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: [.fileResourceTypeKey, .isSymbolicLinkKey],
            options: []
        )
        for item in entries {
            let name = item.lastPathComponent
            // Neither current nor legacy backups belong in another backup,
            // including copies nested several folders below the data root.
            if name.caseInsensitiveCompare(folderName) == .orderedSame
                || name.caseInsensitiveCompare(legacyFolderName) == .orderedSame
                || excluding.contains(name) || name.hasPrefix(".daybook-recovery-")
                || (name.hasPrefix(".") && name.hasSuffix(".partial")) { continue }
            if BackupIntegrity.isIgnoredMetadata(name) { continue }
            if BackupIntegrity.isSymbolicLink(item, fileManager: fileManager) {
                if name == "sessions.json" { throw BackupIntegrity.Failure.destinationUnsafe }
                continue
            }
            if isNonCopyableSpecialFile(item, fileManager: fileManager) { continue }
            let target = destination.appendingPathComponent(name)
            let itemType = (try? fileManager.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType)
            if itemType == .typeDirectory {
                try copyDirectoryContents(from: item, to: target, excluding: [],
                                          pin: pin?.create(name), fileManager: fileManager)
            } else {
                try pin?.verify()
                try fileManager.copyItem(at: item, to: target)
            }
        }
    }

    private static func isNonCopyableSpecialFile(_ url: URL, fileManager: FileManager) -> Bool {
        if let attrs = try? fileManager.attributesOfItem(atPath: url.path),
           let type = attrs[.type] as? FileAttributeType {
            if type == .typeSocket || type == .typeCharacterSpecial || type == .typeBlockSpecial {
                return true
            }
        }
        if let values = try? url.resourceValues(forKeys: [.fileResourceTypeKey]),
           let resourceType = values.fileResourceType {
            switch resourceType {
            case .socket, .namedPipe, .characterSpecial, .blockSpecial:
                return true
            default:
                break
            }
        }
        return false
    }

    private static let clonePrefix = "daybook-backup-"
    private static let stageSuffix = ".partial"

    /// When a stage named `.<backup>.<seconds>-<id>.partial` was begun, or
    /// `otherwise` for a name Daybook would never write.
    static func stageStart(_ name: String, otherwise: Int) -> Int {
        stagingStart(name) ?? otherwise
    }

    /// The unix time a staging folder of ours was named with, or nil for a
    /// name Daybook would never write. A stage is named
    /// `.<backup name>.<seconds>-<id>.partial`: the backup name is one
    /// `make` would create, the seconds say when the copy began, and the id
    /// is the first eight hex digits of a UUID. Nothing else — an unrelated
    /// dotfile that happens to end in `.partial`, a stage name with an
    /// extra part — is ever treated as one of ours.
    static func stagingStart(_ name: String) -> Int? {
        guard name.hasPrefix("."), name.hasSuffix(stageSuffix),
              name.count > 1 + stageSuffix.count else { return nil }
        let stem = name.dropFirst().dropLast(stageSuffix.count)
        let parts = stem.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, backupFolderName(String(parts[0])) != nil else { return nil }
        let tag = parts[1]
        guard let dash = tag.firstIndex(of: "-"), dash != tag.startIndex else { return nil }
        let seconds = tag[..<dash]
        let id = tag[tag.index(after: dash)...]
        guard !seconds.isEmpty, seconds.allSatisfy({ $0.isASCII && $0.isNumber }),
              let start = Int(seconds) else { return nil }
        let hexDigits = Set("0123456789ABCDEF")
        guard id.count == 8, id.allSatisfy({ hexDigits.contains($0) }) else { return nil }
        return start
    }

    /// A folder name `make` writes — `<stamp>`, optionally ` (automatic)`,
    /// then only when the name was already taken ` 2`, ` 3` and so on — with
    /// the time it names. Anything else (a reader's annotation such as
    /// `... (automatic) - KEEP`, another app's folder, a name with the wrong
    /// stamp) is not one of ours.
    static func backupFolderName(_ name: String) -> (made: Date?, automatic: Bool, copy: Int)? {
        guard name.count >= 15 else { return nil }
        let stamp = String(name.prefix(15))
        // Another Mac can write a minute skipped by our own DST change.
        // Validate in UTC, retaining local wall time for ordinary cutoffs.
        guard let valid = validStamp(stamp) else { return nil }
        let made = localBackupTime(stamp, utcWallTime: valid)
        var rest = name.dropFirst(15)
        var automatic = false
        let marked = " " + automaticMark
        if rest.hasPrefix(marked) {
            automatic = true
            rest = rest.dropFirst(marked.count)
        }
        if !rest.isEmpty {
            // A copy number from a name collision: " 2", " 3", …
            let copy = rest.dropFirst()
            guard rest.hasPrefix(" "), !copy.isEmpty, copy.first != "0",
                  copy.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Int(copy), number > 1 else { return nil }
            return (made, automatic, number)
        }
        return (made, automatic, 1)
    }

    /// `yyyy-MM-dd HHmm` in western digits, naming a real date: the exact
    /// shape `stampFormatter` writes, whatever the reader's locale.
    private static func validStamp(_ text: String) -> Date? {
        guard text.count == 15 else { return nil }
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            switch index {
            case 4, 7:
                guard character == "-" else { return nil }
            case 10:
                guard character == " " else { return nil }
            default:
                guard character.isASCII, character.isNumber else { return nil }
            }
        }
        guard let date = utcStampFormatter.date(from: text),
              utcStampFormatter.string(from: date) == text else { return nil }
        return date
    }

    private static func localBackupTime(_ stamp: String, utcWallTime: Date) -> Date? {
        if let local = stampFormatter.date(from: stamp), stampFormatter.string(from: local) == stamp {
            return local
        }
        guard let zone = stampFormatter.timeZone else { return nil }
        let searchStart = utcWallTime.addingTimeInterval(-48 * 3_600)
        if let transition = zone.nextDaylightSavingTimeTransition(after: searchStart) {
            let before = zone.secondsFromGMT(for: transition.addingTimeInterval(-1))
            let after = zone.secondsFromGMT(for: transition)
            let gapStart = transition.addingTimeInterval(TimeInterval(before))
            let gapEnd = transition.addingTimeInterval(TimeInterval(after))
            // A skipped wall minute sorts between the real times on either side of the gap.
            if utcWallTime >= gapStart, utcWallTime < gapEnd { return transition }
        }
        // Keep a recognized backup when its local time cannot be determined safely.
        return nil
    }

    /// Moves automatic backups in `<root>/Daybook Backups` made before
    /// `cutoff` to the Trash, and returns them. Only a folder named exactly
    /// as Daybook names an automatic backup, that is a real directory (not a
    /// link, not a file wearing the name) and still reads as a Daybook
    /// backup — its manifest matches, or it is an older one that holds
    /// recognizable Daybook files — is ever taken; a reader's annotation, a
    /// file or a link with a similar name is never touched. The newest
    /// automatic backup always stays, and a backup made on request is never
    /// touched. Neither is one another Mac made, nor one that says nothing
    /// about who made it while another Mac uses the folder. When the newest
    /// holds far fewer sessions than an expired one, history has been lost
    /// and the fullest expired one stays too. One the Trash will not take (a network share has none) is
    /// left where it is: a backup is never deleted outright.
    @discardableResult
    static func pruneAutomatic(in root: URL, before cutoff: Date,
                               liveDataDirectory: URL? = nil,
                               machineID: String? = MachineIdentity.backupID,
                               fileManager: FileManager = .default,
                               trash: ((URL) throws -> Void)? = nil) -> [URL] {
        let parent: PinnedDirectory
        let names: [String]
        do {
            let pin = try validateDestination(root, liveDataDirectory: liveDataDirectory, fileManager: fileManager)
            guard let folder = try pin.child(folderName) else { return [] }
            parent = folder
            try parent.verify()
            names = try fileManager.contentsOfDirectory(atPath: parent.url.path)
        } catch {
            Diagnostics.log("automatic backups were left alone: \(error)")
            return []
        }

        // Names and directory identities are cheap. Do not open or hash the
        // contents of even one backup unless something has expired.
        struct Candidate {
            let url: URL
            let made: Date
            let stamp: String
            let copy: Int
            let info: stat
        }
        let everyMac = names.compactMap { name -> Candidate? in
            guard let parsed = backupFolderName(name), parsed.automatic, let made = parsed.made else { return nil }
            let url = parent.url.appendingPathComponent(name, isDirectory: true)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            return Candidate(url: url, made: made, stamp: String(name.prefix(15)),
                             copy: parsed.copy, info: info)
        }.sorted {
            ($0.made, $0.stamp, $0.copy) > ($1.made, $1.stamp, $1.copy)
        }
        guard let oldest = everyMac.last, oldest.made < cutoff else { return [] }

        // Only now read the small manifests, for which Mac made each. One
        // with no name on it is taken as this Mac's own from before backups
        // were named, unless another Mac shows itself: by its name, or by an
        // unnamed backup made after this Mac began naming its own.
        var manifests: [URL: BackupIntegrity.Manifest] = [:]
        for candidate in everyMac {
            manifests[candidate.url] = try? BackupIntegrity.readManifest(
                at: candidate.url.appendingPathComponent(BackupIntegrity.manifestFile), fileManager: fileManager)
        }
        func maker(_ candidate: Candidate) -> String? { manifests[candidate.url]?.machineID }
        let firstNamed = everyMac.last { maker($0) != nil && maker($0) == machineID }
        let isShared = everyMac.contains { candidate in
            if let name = maker(candidate) { return name != machineID }
            return firstNamed.map { candidate.made > $0.made } ?? false
        }
        let candidates = everyMac.filter { candidate in
            maker(candidate).map { $0 == machineID } ?? !isShared
        }

        func pin(_ candidate: Candidate) throws -> PinnedDirectory {
            try parent.verify()
            let pin = try PinnedDirectory(candidate.url, path: candidate.url.lastPathComponent,
                                          expected: candidate.info, parent: parent)
            try pin.verify()
            return pin
        }

        // Walk newest first. Once an intact or legacy keeper is pinned,
        // skip the other unexpired folders. Macs in different time zones
        // can name folders out of order, so prefer actual manifest times
        // whenever both inspected backups have them.
        struct Verified {
            let candidate: Candidate
            let createdAt: Date?
            let sessions: Int
        }
        var keeper: Verified?
        var expired: [Verified] = []
        // Finish verification before moving even the first folder. A list
        // we cannot count could belong to the only full generation.
        for candidate in candidates {
            if keeper != nil && candidate.made >= cutoff { continue }
            do {
                let folder = try pin(candidate)
                let preview = BackupIntegrity.inspect(candidate.url, fileManager: fileManager)
                guard preview.status == .intact || preview.status == .legacy else {
                    if preview.status == .unreadable || preview.status == .partial
                        || manifests[candidate.url]?.files.contains(where: { $0.path == "sessions.json" }) == true {
                        return []
                    }
                    continue
                }
                let count: Int
                if let file = preview.files.first(where: { $0.path == "sessions.json" }) {
                    guard let actual = BackupIntegrity.sessionCount(in: candidate.url, matching: file) else { return [] }
                    count = actual
                } else {
                    // A backup made before the first session legitimately has no list.
                    guard !preview.files.contains(where: { $0.path == SessionArchive.savedHistoryMarker }) else { return [] }
                    count = 0
                }
                try folder.verify()
                var older = Verified(candidate: candidate, createdAt: preview.createdAt, sessions: count)
                guard let newest = keeper else {
                    keeper = older
                    continue
                }
                if let last = newest.createdAt, let current = older.createdAt, current > last {
                    keeper = older
                    older = newest
                }
                if older.candidate.made < cutoff, (older.createdAt ?? older.candidate.made) < cutoff {
                    expired.append(older)
                }
            } catch {
                Diagnostics.log("automatic backups were left alone: \(error)")
                return []
            }
        }
        guard let keeper, let fullest = expired.max(by: { $0.sessions < $1.sessions }) else { return [] }
        // A few fewer is a person tidying up; a fifth fewer is not.
        let keepFullest = keeper.sessions * 5 < fullest.sessions * 4
        var moved: [URL] = []
        for item in expired {
            if keepFullest && item.candidate.url == fullest.candidate.url { continue }
            do {
                let folder = try pin(item.candidate)
                try pin(keeper.candidate).verify()
                if keepFullest { try pin(fullest.candidate).verify() }
                try folder.verify()
                if let trash {
                    try trash(folder.url)
                } else {
                    try fileManager.trashItem(at: folder.url, resultingItemURL: nil)
                }
                moved.append(folder.url)
            } catch {
                Diagnostics.log("old automatic backup left in place: \(error)")
            }
        }
        return moved
    }

    /// Whether a backup in iCloud Drive has reached iCloud yet.
    enum UploadState: Equatable {
        case uploaded
        case uploading
        case waiting
        case failed(String)
        /// Not in iCloud Drive, so there is nothing to upload.
        case notInICloud
        case missing
    }

    /// The upload state of every file in `folder`, taken together: the
    /// folder is uploaded only once all of them are.
    static func uploadState(of folder: URL, fileManager: FileManager = .default) -> UploadState {
        guard fileManager.fileExists(atPath: folder.path) else { return .missing }
        guard fileManager.isUbiquitousItem(at: folder) else { return .notInICloud }
        let keys: [URLResourceKey] = [.isRegularFileKey, .ubiquitousItemIsUploadedKey,
                                      .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey]
        var state = UploadState.uploaded
        let files = fileManager.enumerator(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        while let file = files?.nextObject() as? URL {
            guard let values = try? file.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            if let error = values.ubiquitousItemUploadingError { return .failed(error.localizedDescription) }
            if values.ubiquitousItemIsUploaded == true { continue }
            state = values.ubiquitousItemIsUploading == true ? .uploading : (state == .uploading ? .uploading : .waiting)
        }
        return state
    }

    /// Western digits whatever the user's locale, so folder names sort by date.
    private static let stampFormatter = makeStampFormatter()
    private static let utcStampFormatter: DateFormatter = {
        let formatter = makeStampFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    static func makeStampFormatter(locale: Locale = Locale(identifier: "en_US_POSIX")) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return formatter
    }
}
