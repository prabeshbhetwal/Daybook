import Darwin
import Foundation

/// Folder transport for personal sync and team summaries. Every path stays
/// inside the folder the person chose, and a symlink is never followed out.
enum SharingWorkspaceFiles {
    static func personalRoot(in chosen: URL) -> URL {
        chosen.appendingPathComponent(SharingWorkspace.personalFolderName, isDirectory: true)
    }

    static func teamRoot(in chosen: URL) -> URL {
        chosen.appendingPathComponent(SharingWorkspace.teamFolderName, isDirectory: true)
    }

    static func sidecarURL(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(SharingWorkspace.sidecarFileName)
    }

    static func undoURL(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(SharingWorkspace.undoFileName)
    }

    static func pendingURL(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(SharingWorkspace.pendingFileName)
    }

    static func loadSettings(from dataDirectory: URL) -> SharingWorkspace.SettingsLoad {
        let url = sidecarURL(in: dataDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        do {
            let data = try readLocal(url, limit: SharingWorkspace.maxSettingsBytes)
            let settings = try SharingWorkspace.decoder().decode(SharingWorkspace.Settings.self, from: data)
            return .loaded(settings)
        } catch {
            return .failed("Sharing settings could not be read. The existing file was kept. \(error.localizedDescription)")
        }
    }

    static func saveSettings(_ settings: SharingWorkspace.Settings, to dataDirectory: URL) throws {
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let data = try SharingWorkspace.encoder().encode(settings)
        if data.count > SharingWorkspace.maxSettingsBytes {
            throw SharingWorkspaceError.settingsUnreadable("Sharing settings are too large to save.")
        }
        try writeAtomically(data, to: sidecarURL(in: dataDirectory), inside: dataDirectory, chosenFolder: dataDirectory)
    }

    static func loadUndo(from dataDirectory: URL) throws -> SharingWorkspace.UndoReceipt? {
        let url = undoURL(in: dataDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try readLocal(url, limit: SharingWorkspace.maxUndoBytes)
        return try JSONDecoder().decode(SharingWorkspace.UndoReceipt.self, from: data)
    }

    static func saveUndo(_ receipt: SharingWorkspace.UndoReceipt?, to dataDirectory: URL) throws {
        let url = undoURL(in: dataDirectory)
        if let receipt {
            let data = try JSONEncoder().encode(receipt)
            if data.count > SharingWorkspace.maxUndoBytes {
                throw SharingWorkspaceError.tooLarge
            }
            try writeAtomically(data, to: url, inside: dataDirectory, chosenFolder: dataDirectory)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try refuseLinkedComponents(from: dataDirectory, to: url)
            try refuseSymlink(url)
            try FileManager.default.removeItem(at: url)
        }
    }

    static func loadPending(from dataDirectory: URL) throws -> SharingWorkspace.PendingImport? {
        let url = pendingURL(in: dataDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try readLocal(url, limit: SharingWorkspace.maxUndoBytes)
        return try JSONDecoder().decode(SharingWorkspace.PendingImport.self, from: data)
    }

    static func savePending(_ pending: SharingWorkspace.PendingImport?, to dataDirectory: URL) throws {
        let url = pendingURL(in: dataDirectory)
        if let pending {
            let data = try JSONEncoder().encode(pending)
            guard data.count <= SharingWorkspace.maxUndoBytes else { throw SharingWorkspaceError.tooLarge }
            try writeAtomically(data, to: url, inside: dataDirectory, chosenFolder: dataDirectory)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try refuseLinkedComponents(from: dataDirectory, to: url)
            try FileManager.default.removeItem(at: url)
        }
    }

    static func resolvedFolder(bookmark: Data?, path: String?) -> URL? {
        if let bookmark {
            return DataBackup.resolveBookmark(bookmark)?.url
        }
        if let path, !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return nil
    }

    static func folderIdentity(_ url: URL) -> String? {
        withAccess(to: url) { folder in
            let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            return folderIdentity(fd)
        }
    }

    private static func folderIdentity(_ fd: Int32) -> String? {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return "\(info.st_dev)|\(info.st_ino)"
    }

    static func setAsideRecovery(in directory: URL) throws {
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard parent >= 0 else { throw SharingWorkspaceError.folderMissing }
        defer { close(parent) }
        let suffix = UUID().uuidString
        // Preserve both receipts. The prior undo must not apply to unknown state.
        for name in [SharingWorkspace.undoFileName, SharingWorkspace.pendingFileName] {
            var info = stat()
            if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                if errno == ENOENT && name == SharingWorkspace.undoFileName { continue }
                throw SharingWorkspaceError.io("The recovery receipt could not be inspected.")
            }
            let saved = ".daybook-recovery-\(suffix)-\(name)"
            guard (info.st_mode & S_IFMT) == S_IFREG,
                  renameatx_np(parent, name, parent, saved, UInt32(RENAME_EXCL)) == 0 else {
                throw SharingWorkspaceError.io("The receipt could not be set aside. Your history was preserved.")
            }
        }
        _ = fsync(parent)
    }

    static func foldersOverlap(_ left: URL, _ right: URL) -> Bool {
        let a = left.resolvingSymlinksInPath().standardizedFileURL
        let b = right.resolvingSymlinksInPath().standardizedFileURL
        if a.path == b.path { return true }
        if a.path.hasPrefix(b.path + "/") || b.path.hasPrefix(a.path + "/") { return true }
        return BackupIntegrity.isInsideOrSame(a, as: b) || BackupIntegrity.isInsideOrSame(b, as: a)
    }

    static func validateChosenFolder(_ url: URL, dataDirectory: URL, otherFolder: URL?) -> SharingWorkspaceError? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            try refuseSymlink(url)
        } catch {
            return .symlink
        }
        let chosen = url.resolvingSymlinksInPath().standardizedFileURL
        let data = dataDirectory.resolvingSymlinksInPath().standardizedFileURL
        if foldersOverlap(chosen, data) || chosen.path == data.path || chosen.path.hasPrefix(data.path + "/") {
            return .insideDataFolder
        }
        if let otherFolder, foldersOverlap(chosen, otherFolder) {
            return chosen.resolvingSymlinksInPath().standardizedFileURL.path
                == otherFolder.resolvingSymlinksInPath().standardizedFileURL.path
                ? .sameFolder : .overlappingFolders
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: chosen.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .folderMissing
        }
        return nil
    }

    static func revalidateDestinations(personal: URL?, team: URL?, dataDirectory: URL) throws {
        if let personal, let problem = validateChosenFolder(personal, dataDirectory: dataDirectory, otherFolder: team) {
            throw problem
        }
        if let team, let problem = validateChosenFolder(team, dataDirectory: dataDirectory, otherFolder: personal) {
            throw problem
        }
    }

    static func withAccess<T>(to folder: URL, _ body: (URL) throws -> T) rethrows -> T {
        try DataBackup.withScopedAccess(to: folder, body)
    }

    static func writePersonal(_ payload: SharingWorkspace.PersonalPayload, chosenFolder: URL, expectedIdentity: String? = nil) throws {
        if let problem = SharingWorkspace.validatePersonal(payload) {
            throw SharingWorkspaceError.invalid(problem)
        }
        try withAccess(to: chosenFolder) { folder in
            try refuseSymlink(folder)
            let root = personalRoot(in: folder)
            let file = root.appendingPathComponent(SharingWorkspace.personalFileName(writerID: payload.writerID))
            let data = try SharingWorkspace.encoder().encode(payload)
            if data.count > SharingWorkspace.maxFileBytes { throw SharingWorkspaceError.tooLarge }
            try writeAtomically(data, to: file, inside: root, chosenFolder: folder, expectedIdentity: expectedIdentity)
        }
    }

    static func writeTeam(_ payload: SharingWorkspace.TeamPayload, shareKey: UUID, chosenFolder: URL, expectedIdentity: String? = nil) throws {
        if let problem = SharingWorkspace.validateTeam(payload) {
            throw SharingWorkspaceError.invalid(problem)
        }
        if SharingWorkspace.teamPayloadContainsPrivateFields(payload) {
            throw SharingWorkspaceError.invalid("Team summaries cannot include personal fields.")
        }
        try withAccess(to: chosenFolder) { folder in
            try refuseSymlink(folder)
            let root = teamRoot(in: folder)
            let file = root.appendingPathComponent(SharingWorkspace.teamFileName(shareKey: shareKey))
            let data = try SharingWorkspace.encoder().encode(payload)
            if data.count > SharingWorkspace.maxFileBytes { throw SharingWorkspaceError.tooLarge }
            try writeAtomically(data, to: file, inside: root, chosenFolder: folder, expectedIdentity: expectedIdentity)
        }
    }

    static func readPersonalFiles(chosenFolder: URL, excludingWriter writerID: UUID?) throws -> [(file: String, payload: SharingWorkspace.PersonalPayload)] {
        try withAccess(to: chosenFolder) { folder in
            try refuseSymlink(folder)
            let root = personalRoot(in: folder)
            guard FileManager.default.fileExists(atPath: root.path) else { return [] }
            try refuseLinkedComponents(from: folder, to: root)
            try refuseSymlink(root)
            try assertInside(root, root: folder)
            let names = try listedNames(in: root)
            var results: [(String, SharingWorkspace.PersonalPayload)] = []
            var aggregate = 0
            for name in names where SharingWorkspace.isPersonalFileName(name) {
                if let writerID, name == SharingWorkspace.personalFileName(writerID: writerID) { continue }
                let file = root.appendingPathComponent(name)
                let data = try readBounded(file, inside: root, chosenFolder: folder)
                aggregate += data.count
                if aggregate > SharingWorkspace.maxAggregateReadBytes {
                    throw SharingWorkspaceError.invalid("Those personal sync files are too large to read together.")
                }
                switch SharingWorkspace.decodePersonal(data) {
                case .success(let payload):
                    results.append((name, payload))
                case .failure(let error):
                    throw error
                }
            }
            return results
        }
    }

    static func readTeamFiles(chosenFolder: URL) throws -> [(file: String, payload: SharingWorkspace.TeamPayload)] {
        try withAccess(to: chosenFolder) { folder in
            try refuseSymlink(folder)
            let root = teamRoot(in: folder)
            guard FileManager.default.fileExists(atPath: root.path) else { return [] }
            try refuseLinkedComponents(from: folder, to: root)
            try refuseSymlink(root)
            try assertInside(root, root: folder)
            let names = try listedNames(in: root)
            var results: [(String, SharingWorkspace.TeamPayload)] = []
            var aggregate = 0
            for name in names where SharingWorkspace.isTeamFileName(name) {
                let file = root.appendingPathComponent(name)
                let data = try readBounded(file, inside: root, chosenFolder: folder)
                aggregate += data.count
                if aggregate > SharingWorkspace.maxAggregateReadBytes {
                    throw SharingWorkspaceError.invalid("Those team summaries are too large to read together.")
                }
                switch SharingWorkspace.decodeTeam(data) {
                case .success(let payload):
                    results.append((name, payload))
                case .failure(let error):
                    throw error
                }
            }
            return results
        }
    }

    static func withdrawTeamShare(shareKey: UUID, chosenFolder: URL) throws {
        try withAccess(to: chosenFolder) { folder in
            try refuseSymlink(folder)
            let name = SharingWorkspace.teamFileName(shareKey: shareKey)
            try removeOrdinaryFile(named: name, directoryName: SharingWorkspace.teamFolderName, chosenFolder: folder)
        }
    }

    static func listedNames(in directory: URL) throws -> [String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { !($0.hasPrefix(".") && $0.hasSuffix(".partial")) }
        if names.count > SharingWorkspace.maxFilesInFolder {
            throw SharingWorkspaceError.invalid("That folder has too many files for Daybook to read.")
        }
        return names.sorted()
    }

    /// Pin the selected folder, then traverse at most one Daybook-owned
    /// child. Operations remain relative to that descriptor through rename.
    private static func withRoot<T>(_ root: URL, chosenFolder: URL, file: URL,
                                    expectedIdentity: String? = nil, createChild: Bool = false,
                                    _ body: (Int32, String) throws -> T) throws -> T {
        let name = file.lastPathComponent
        guard SharingWorkspace.isSafeFileName(name),
              file.deletingLastPathComponent().pathComponents == root.pathComponents else {
            throw SharingWorkspaceError.unsafePath("Unexpected file name.")
        }
        try refuseLinkedComponents(from: chosenFolder, to: root)
        let chosenFD = open(chosenFolder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard chosenFD >= 0 else { throw SharingWorkspaceError.folderMissing }
        defer { close(chosenFD) }
        if let expectedIdentity, folderIdentity(chosenFD) != expectedIdentity {
            throw SharingWorkspaceError.unsafePath("The destination changed. Preview the file again.")
        }
        if root.pathComponents == chosenFolder.pathComponents {
            return try body(chosenFD, name)
        }
        let child = root.lastPathComponent
        guard root.deletingLastPathComponent().pathComponents == chosenFolder.pathComponents,
              child == SharingWorkspace.teamFolderName || child == SharingWorkspace.personalFolderName else {
            throw SharingWorkspaceError.unsafePath("Unexpected sharing directory.")
        }
        // Directory creation is a write. Use the same descriptor whose
        // identity was verified above and never create anything on a read.
        if createChild, mkdirat(chosenFD, child, mode_t(0o700)) != 0, errno != EEXIST {
            throw SharingWorkspaceError.io("Could not create the sharing directory.")
        }
        let fd = openat(chosenFD, child, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SharingWorkspaceError.symlink }
        defer { close(fd) }
        return try body(fd, name)
    }

    static func readBounded(_ url: URL, inside root: URL, chosenFolder: URL) throws -> Data {
        try withRoot(root, chosenFolder: chosenFolder, file: url) { parent, name in
            let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw SharingWorkspaceError.io("The selected file cannot be opened.") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
                throw SharingWorkspaceError.invalid("Choose a regular file without links.")
            }
            guard info.st_size <= SharingWorkspace.maxFileBytes else { throw SharingWorkspaceError.tooLarge }
            let data = try handle.read(upToCount: SharingWorkspace.maxFileBytes + 1) ?? Data()
            guard data.count <= SharingWorkspace.maxFileBytes, data.count == info.st_size else {
                throw SharingWorkspaceError.invalid("The file changed while it was being read.")
            }
            return data
        }
    }

    static func writeAtomically(_ data: Data, to url: URL, inside root: URL, chosenFolder: URL,
                                expectedIdentity: String? = nil) throws {
        try withRoot(root, chosenFolder: chosenFolder, file: url, expectedIdentity: expectedIdentity, createChild: true) { parent, name in
            var info = stat()
            if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
                    throw SharingWorkspaceError.symlink
                }
            } else if errno != ENOENT {
                throw SharingWorkspaceError.io("The destination could not be checked.")
            }
            let temporary = ".\(UUID().uuidString).partial"
            let fd = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
            guard fd >= 0 else { throw SharingWorkspaceError.io("Could not create the temporary file.") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var published = false
            defer {
                try? handle.close()
                if !published { _ = unlinkat(parent, temporary, 0) }
            }
            try handle.write(contentsOf: data)
            try handle.synchronize()
            var pending = stat()
            guard fstat(fd, &info) == 0,
                  fstatat(parent, temporary, &pending, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_ino == pending.st_ino, info.st_dev == pending.st_dev,
                  pending.st_nlink == 1, renameat(parent, temporary, parent, name) == 0 else {
                throw SharingWorkspaceError.io("The copy could not be published. Check the folder and try again.")
            }
            published = true
            _ = fsync(parent)
        }
    }

    static func removeOrdinaryFile(named fileName: String, directoryName: String, chosenFolder: URL) throws {
        guard SharingWorkspace.isSafeFileName(fileName) else {
            throw SharingWorkspaceError.unsafePath("That file name is not allowed.")
        }
        try refuseSymlink(chosenFolder)
        let folderFD = open(chosenFolder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard folderFD >= 0 else { throw SharingWorkspaceError.folderMissing }
        defer { close(folderFD) }

        let directoryFD = directoryName.withCString { openat(folderFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        if directoryFD < 0 {
            if errno == ENOENT { return }
            throw SharingWorkspaceError.symlink
        }
        defer { close(directoryFD) }

        var status = stat()
        let inspected = fileName.withCString { fstatat(directoryFD, $0, &status, AT_SYMLINK_NOFOLLOW) }
        if inspected != 0 {
            if errno == ENOENT { return }
            throw SharingWorkspaceError.io("The share file could not be inspected.")
        }
        let type = status.st_mode & S_IFMT
        if type == S_IFLNK { throw SharingWorkspaceError.symlink }
        if type == S_IFDIR {
            throw SharingWorkspaceError.invalid("Daybook will not remove a folder while withdrawing a share.")
        }
        guard type == S_IFREG else {
            throw SharingWorkspaceError.invalid("Daybook only removes an ordinary share file.")
        }
        let removed = fileName.withCString { unlinkat(directoryFD, $0, 0) }
        if removed != 0 {
            throw SharingWorkspaceError.io("The share file could not be removed.")
        }
    }

    // Standardizing a path can resolve /var differently for an existing
    // parent and a missing child. Check components before filesystem access.
    // openat and O_NOFOLLOW enforce the boundary when the file is used.
    static func assertInside(_ url: URL, root: URL) throws {
        let parts = url.pathComponents
        guard root.isFileURL, url.isFileURL, !root.pathComponents.isEmpty,
              !parts.contains(".."), !parts.contains("."), parts.starts(with: root.pathComponents) else {
            throw SharingWorkspaceError.unsafePath("That path leaves the chosen folder.")
        }
    }

    static func refuseSymlink(_ url: URL) throws {
        var status = stat()
        if lstat(url.path, &status) == 0, (status.st_mode & S_IFMT) == S_IFLNK {
            throw SharingWorkspaceError.symlink
        }
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        if values?.isSymbolicLink == true {
            throw SharingWorkspaceError.symlink
        }
    }

    static func refuseLinkedComponents(from root: URL, to target: URL) throws {
        try refuseSymlink(root)
        try assertInside(target, root: root)
        var current = root
        for part in target.pathComponents.dropFirst(root.pathComponents.count) {
            current.appendPathComponent(part)
            try refuseSymlink(current)
        }
    }

    private static func readLocal(_ url: URL, limit: Int) throws -> Data {
        try refuseSymlink(url)
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else {
            throw SharingWorkspaceError.settingsUnreadable("A sharing file is not an ordinary file.")
        }
        if (values.fileSize ?? 0) > limit { throw SharingWorkspaceError.tooLarge }
        let data = try Data(contentsOf: url)
        if data.count > limit { throw SharingWorkspaceError.tooLarge }
        return data
    }
}
