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
            if data.count > SharingWorkspace.maxUndoBytes { throw SharingWorkspaceError.importTooLarge }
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
            guard data.count <= SharingWorkspace.maxUndoBytes else { throw SharingWorkspaceError.importTooLarge }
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

    static let setAsideReceiptPrefix = ".daybook-recovery-"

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
            let saved = "\(setAsideReceiptPrefix)\(suffix)-\(name)"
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

    /// Whether this is iCloud Drive itself, which cannot be shared with anyone: only a folder in it can.
    static func isICloudDrive(_ url: URL, root: URL = DataBackup.iCloudDriveRoot) -> Bool {
        #if MAS_BUILD
        let container = DataBackup.iCloudContainerIdentifier.replacingOccurrences(of: ".", with: "~")
        return url.lastPathComponent == "Documents" && url.deletingLastPathComponent().lastPathComponent == container
        #else
        return BackupIntegrity.sameFolder(url, root)
        #endif
    }

    /// Whether the team could reach what personal sync writes, or personal sync would hold the team's files.
    /// A team folder may be shared whole, except iCloud Drive, where the team only ever sees Daybook's own
    /// folder in it. Personal sync touches nothing but its own folder.
    private static func reach(_ personal: URL, _ team: URL, iCloudRoot: URL) -> Bool {
        let written = personalRoot(in: personal.resolvingSymlinksInPath().standardizedFileURL)
        let chosenTeam = team.resolvingSymlinksInPath().standardizedFileURL
        let shared = isICloudDrive(chosenTeam, root: iCloudRoot) ? teamRoot(in: chosenTeam) : chosenTeam
        return foldersOverlap(written, shared)
    }

    static func validateChosenFolder(_ url: URL, personal: Bool, dataDirectory: URL, otherFolder: URL?,
                                     iCloudRoot: URL = DataBackup.iCloudDriveRoot) -> SharingWorkspaceError? {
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
        if let otherFolder, reach(personal ? chosen : otherFolder, personal ? otherFolder : chosen, iCloudRoot: iCloudRoot) {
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
        if let personal, let problem = validateChosenFolder(personal, personal: true, dataDirectory: dataDirectory, otherFolder: team) {
            throw problem
        }
        if let team, let problem = validateChosenFolder(team, personal: false, dataDirectory: dataDirectory, otherFolder: personal) {
            throw problem
        }
    }

    static func withAccess<T>(to folder: URL, _ body: (URL) throws -> T) rethrows -> T {
        try DataBackup.withScopedAccess(to: folder, body)
    }

    /// Until the first file of this send is in place, the send before is still whole in the folder: a send that
    /// does not fit, or stops half way, leaves it as it was. `budget` is what another Mac reads at most.
    /// Returns the files of earlier sends that could not be removed; the next send tries them again.
    @discardableResult
    static func writePersonal(_ payload: SharingWorkspace.PersonalPayload, chosenFolder: URL, expectedIdentity: String? = nil,
                              budget: Int = SharingWorkspace.maxAggregateReadBytes) throws -> [String] {
        let files = try SharingWorkspace.files(for: payload)
        // A history in one file is still checked whole; each part of a longer one was checked as it was made.
        if files.count == 1, let problem = SharingWorkspace.validatePersonal(payload) {
            throw SharingWorkspaceError.invalid(problem)
        }
        guard files.reduce(0, { $0 + $1.data.count }) <= budget else {
            throw SharingWorkspace.tooMuchToRead(hasNotes: !payload.notes.isEmpty)
        }
        return try withAccess(to: chosenFolder) { folder in
            try refuseSymlink(folder)
            let root = personalRoot(in: folder)
            let present = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
                .filter { SharingWorkspace.isPersonalFileName($0) && SharingWorkspace.isPersonalFile($0, of: payload.writerID) }
            func write(_ file: (name: String, data: Data)) throws {
                try writeAtomically(file.data, to: root.appendingPathComponent(file.name), inside: root,
                                    chosenFolder: folder, expectedIdentity: expectedIdentity)
            }
            func remove(_ name: String) -> Bool {
                (try? removeOrdinaryFile(named: name, directoryName: SharingWorkspace.personalFolderName, chosenFolder: folder)) != nil
            }
            var written: [String] = []
            do {
                for file in files.dropFirst() {
                    try write(file)
                    written.append(file.name)
                }
                try write(files[0])
            } catch {
                for name in written { _ = remove(name) }
                throw error
            }
            // What earlier sends left. Daybook passes over one that stays, and anyone in the folder can open it.
            let kept = Set(files.map(\.name))
            return present.filter { !kept.contains($0) && !remove($0) }
        }
    }

    private static func fileSize(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Whether the file under `writerID`'s name was written by another Mac: one set up from a copy of this one,
    /// or that this one was set up from.
    static func belongsToAnotherMac(_ writerID: UUID, chosenFolder: URL) -> Bool {
        withAccess(to: chosenFolder) { folder in
            let root = personalRoot(in: folder)
            let file = root.appendingPathComponent(SharingWorkspace.personalFileName(writerID: writerID))
            guard let here = MachineIdentity.fingerprint(for: "daybook-sync"),
                  let data = try? readBounded(file, inside: root, chosenFolder: folder),
                  case .success(let payload) = SharingWorkspace.decodePersonal(data),
                  let machine = payload.machine else { return false }
            return machine != here
        }
    }

    /// The files that read, and what to say about each that did not. One bad file does not cost the others.
    struct Found<Payload> {
        var files: [(file: String, payload: Payload)] = []
        var skipped: [String] = []
        /// While the folder holds more than one reading takes: the first files of the sends seen so far, to pass
        /// over in the next reading. Empty once every send has been read.
        var next: Set<String> = []
    }

    /// `found`, or a refusal when nothing at all could be read.
    private static func usable<Payload>(_ found: Found<Payload>) throws -> Found<Payload> {
        if found.files.isEmpty, !found.skipped.isEmpty {
            throw SharingWorkspaceError.invalid(found.skipped.joined(separator: " "))
        }
        return found
    }

    /// Adds what `names` hold to `found`.
    private static func read<Payload>(_ names: [String], in root: URL, chosenFolder: URL, adding found: inout Found<Payload>,
                                      aggregate: inout Int,
                                      decode: (Data) -> Result<Payload, SharingWorkspaceError>) throws {
        guard names.count <= SharingWorkspace.maxFilesInFolder else {
            throw SharingWorkspaceError.invalid("That folder has too many files for Daybook to read.")
        }
        for name in names {
            do {
                let data = try readBounded(root.appendingPathComponent(name), inside: root, chosenFolder: chosenFolder)
                aggregate += data.count
                guard aggregate <= SharingWorkspace.maxAggregateReadBytes else {
                    found.skipped.append("Some files were left out, starting with \(name): together they are too large to read.")
                    break
                }
                found.files.append((name, try decode(data).get()))
            } catch {
                found.skipped.append("\(name) was left out. \(error.localizedDescription)")
            }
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

    /// Whole sends of other Macs, as many as fit in `budget` and always one. Macs that sent while apart can hold
    /// more than that between them: `next` then says what the following reading passes over, as `skipping`.
    static func readPersonalFiles(chosenFolder: URL, excludingWriter writerID: UUID?, skipping: Set<String> = [],
                                  budget: Int = SharingWorkspace.maxAggregateReadBytes) throws -> Found<SharingWorkspace.PersonalPayload> {
        let own = writerID.flatMap { belongsToAnotherMac($0, chosenFolder: chosenFolder) ? nil : $0 }
        return try withAccess(to: chosenFolder) { folder in
            try refuseSymlink(folder)
            let root = personalRoot(in: folder)
            guard FileManager.default.fileExists(atPath: root.path) else { return Found() }
            try refuseLinkedComponents(from: folder, to: root)
            try refuseSymlink(root)
            try assertInside(root, root: folder)
            let names = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted().filter { name in
                SharingWorkspace.isPersonalFileName(name)
                    && !(own.map { SharingWorkspace.isPersonalFile(name, of: $0) } ?? false)
            }
            let firsts = names.filter { $0.hasPrefix(SharingWorkspace.personalFilePrefix) }
            let extras = names.filter { !$0.hasPrefix(SharingWorkspace.personalFilePrefix) }
            guard firsts.count <= SharingWorkspace.maxFilesInFolder else {
                throw SharingWorkspaceError.invalid("That folder has too many files for Daybook to read.")
            }
            // Once every send has been seen, the next reading starts over.
            let passed: Set<String> = skipping.isSuperset(of: firsts) ? [] : skipping.intersection(firsts)
            var found = Found<SharingWorkspace.PersonalPayload>()
            var seen = passed
            var spent = 0
            for name in firsts where !passed.contains(name) {
                var send = Found<SharingWorkspace.PersonalPayload>()
                var size = 0
                try read([name], in: root, chosenFolder: folder, adding: &send, aggregate: &size,
                         decode: SharingWorkspace.decodePersonal)
                // The files this first one names. What another send left, or has written so far, counts for nothing.
                var parts: [String] = []
                if let head = send.files.first?.payload, let tag = head.send {
                    let prefix = SharingWorkspace.partPrefix(writerID: head.writerID, send: tag)
                    parts = extras.filter { $0.hasPrefix(prefix) }
                }
                let whole = parts.reduce(size) { $0 + fileSize(root.appendingPathComponent($1)) }
                if !found.files.isEmpty, spent + whole > budget { break }
                try read(parts, in: root, chosenFolder: folder, adding: &send, aggregate: &size,
                         decode: SharingWorkspace.decodePersonal)
                found.files += send.files
                found.skipped += send.skipped
                spent += size
                seen.insert(name)
            }
            let left = firsts.count - seen.count
            if left > 0 {
                found.next = seen
                found.skipped.append("This folder holds more than Daybook reads at once, so \(left == 1 ? "one Mac’s history isn’t" : "the history of \(left) Macs isn’t") listed yet. Once you are done with this preview, use Look for Updates again to see \(left == 1 ? "it" : "more").")
            }
            // Extra files whose first one is not here: a first send still on its way.
            let writers = firsts.map { first -> String in
                let writer = first.dropFirst(SharingWorkspace.personalFilePrefix.count).dropLast(SharingWorkspace.fileSuffix.count)
                return SharingWorkspace.extraFilePrefix + String(writer) + "-"
            }
            if extras.contains(where: { extra in !writers.contains(where: { extra.hasPrefix($0) }) }) {
                found.skipped.append(SharingWorkspace.stillArriving)
            }
            return try usable(found)
        }
    }

    static func readTeamFiles(chosenFolder: URL) throws -> Found<SharingWorkspace.TeamPayload> {
        try withAccess(to: chosenFolder) { folder in
            try refuseSymlink(folder)
            let root = teamRoot(in: folder)
            guard FileManager.default.fileExists(atPath: root.path) else { return Found() }
            try refuseLinkedComponents(from: folder, to: root)
            try refuseSymlink(root)
            try assertInside(root, root: folder)
            let names = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
                .filter(SharingWorkspace.isTeamFileName)
            var found = Found<SharingWorkspace.TeamPayload>()
            var aggregate = 0
            try read(names, in: root, chosenFolder: folder, adding: &found, aggregate: &aggregate,
                     decode: SharingWorkspace.decodeTeam)
            return try usable(found)
        }
    }

    static func withdrawTeamShare(shareKey: UUID, chosenFolder: URL) throws {
        try withAccess(to: chosenFolder) { folder in
            try refuseSymlink(folder)
            let name = SharingWorkspace.teamFileName(shareKey: shareKey)
            try removeOrdinaryFile(named: name, directoryName: SharingWorkspace.teamFolderName, chosenFolder: folder)
        }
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
        if createChild, child == SharingWorkspace.teamFolderName { openToTeam(fd, like: chosenFD) }
        return try body(fd, name)
    }

    /// Gives Daybook's team folder the access of the folder the person chose for the team, so teammates who can
    /// open that one can open this and add their own summary. Only a folder that is still closed to everyone
    /// else is changed, as it is when just made and as earlier versions left it.
    private static func openToTeam(_ folder: Int32, like chosen: Int32) {
        var mine = stat(), theirs = stat()
        guard fstat(folder, &mine) == 0, fstat(chosen, &theirs) == 0,
              mine.st_uid == geteuid(), mine.st_mode & 0o777 == 0o700 else { return }
        _ = fchmod(folder, (theirs.st_mode & 0o777) | 0o700)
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
            // Personal sync and Daybook's own files stay private; a team summary is for whoever the folder is for.
            var folder = stat()
            if root.lastPathComponent == SharingWorkspace.teamFolderName, fstat(parent, &folder) == 0 {
                _ = fchmod(fd, (folder.st_mode & 0o644) | 0o600)
            }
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
