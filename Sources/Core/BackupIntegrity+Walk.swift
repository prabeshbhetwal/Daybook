import CryptoKit
import Darwin
import Foundation

extension BackupIntegrity {
    /// Relative POSIX paths only: no empty, `.` or `..` components, no
    /// absolute prefix, no backslash, bounded length and depth.
    static func isSafeRelativePath(_ path: String) -> Bool {
        if path.isEmpty || path.count > Limits.maxRelativePathLength { return false }
        if path.hasPrefix("/") || path.hasPrefix("~") { return false }
        if path.contains("\\") || path.contains("\0") { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.isEmpty || parts.count > Limits.maxPathComponents { return false }
        for part in parts {
            if part.isEmpty || part == "." || part == ".." { return false }
        }
        return true
    }

    static func isSymbolicLink(_ url: URL, fileManager: FileManager) -> Bool {
        if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return true
        }
        if let type = try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType,
           type == .typeSymbolicLink {
            return true
        }
        return false
    }

    struct FolderIdentity: Equatable {
        var resolvedPath: String
        var resourceID: Data?
    }

    static func identity(of url: URL) -> FolderIdentity {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        let values = try? resolved.resourceValues(forKeys: [.fileResourceIdentifierKey])
        let resource = (values?.fileResourceIdentifier as? NSData).map { Data(referencing: $0) }
        return FolderIdentity(resolvedPath: resolved.path, resourceID: resource)
    }

    static func sameFolder(_ lhs: URL, _ rhs: URL) -> Bool {
        let left = identity(of: lhs)
        let right = identity(of: rhs)
        if let a = left.resourceID, let b = right.resourceID { return a == b }
        return left.resolvedPath.compare(right.resolvedPath, options: [.caseInsensitive]) == .orderedSame
    }

    /// True when `url` is `root` or sits inside it after resolving links,
    /// including case-insensitive aliases.
    static func isInsideOrSame(_ url: URL, as root: URL) -> Bool {
        if sameFolder(url, root) { return true }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        let rootResolved = root.resolvingSymlinksInPath().standardizedFileURL
        var current = resolved
        for _ in 0..<(Limits.maxWalkDepth + 2) {
            if sameFolder(current, rootResolved) { return true }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        let path = resolved.path
        let rootPath = rootResolved.path
        if path.compare(rootPath, options: [.caseInsensitive]) == .orderedSame { return true }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return path.lowercased().hasPrefix(prefix.lowercased())
    }

    /// Every regular file under `folder`, paths relative to it. Does not
    /// follow symbolic links. Streams the enumerator and stops at the caps.
    static func listRegularFiles(in folder: URL, fileManager: FileManager,
                                 hashing: Bool) throws -> [FileRecord] {
        var files: [FileRecord] = []
        var failure: Error?
        var entries = 0
        var aggregate = 0
        guard let enumerator = fileManager.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey],
            options: [],
            errorHandler: { _, error in failure = error; return false }
        ) else {
            throw Failure.destinationUnsafe
        }
        while let item = enumerator.nextObject() as? URL {
            entries += 1
            if entries > Limits.maxEntries {
                throw Failure.boundsExceeded("The backup holds too many entries.")
            }
            if isSymbolicLink(item, fileManager: fileManager) {
                enumerator.skipDescendants()
                throw Failure.destinationUnsafe
            }
            let relative = relativePath(of: item, inside: folder)
            guard isSafeRelativePath(relative) else { throw Failure.destinationUnsafe }
            let depth = relative.split(separator: "/").count
            if depth > Limits.maxWalkDepth {
                throw Failure.boundsExceeded("The backup folder is nested too deeply.")
            }
            let name = item.lastPathComponent
            if isIgnoredMetadata(name) {
                enumerator.skipDescendants()
                continue
            }
            let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true else { throw Failure.destinationUnsafe }
            if relative == manifestFile { continue }
            if files.count >= Limits.maxFiles {
                throw Failure.boundsExceeded("The backup holds too many files.")
            }
            if hashing {
                let hashed = try sha256Hex(of: item, fileManager: fileManager)
                aggregate += hashed.bytes
                if aggregate > Limits.maxAggregateBytes {
                    throw Failure.boundsExceeded("The backup is larger than Daybook will inspect.")
                }
                files.append(FileRecord(path: relative, sha256: hashed.hex, bytes: hashed.bytes))
            } else {
                let size = values.fileSize ?? 0
                aggregate += size
                if aggregate > Limits.maxAggregateBytes {
                    throw Failure.boundsExceeded("The backup is larger than Daybook will inspect.")
                }
                files.append(FileRecord(path: relative, sha256: "", bytes: size))
            }
        }
        if let failure { throw failure }
        files.sort { $0.path < $1.path }
        return files
    }

    static func sha256Hex(of url: URL, fileManager: FileManager = .default) throws -> (hex: String, bytes: Int) {
        if isSymbolicLink(url, fileManager: fileManager) {
            throw Failure.destinationUnsafe
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true else { throw Failure.destinationUnsafe }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total = 0
        while true {
            let chunk = try handle.read(upToCount: Limits.hashChunkBytes) ?? Data()
            if chunk.isEmpty { break }
            total += chunk.count
            if total > Limits.maxFileBytes {
                throw Failure.boundsExceeded("A file in the backup is larger than Daybook will hash.")
            }
            hasher.update(data: chunk)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (hex, total)
    }

    static func copyBackup(preview: Preview, from backup: URL, to destination: URL,
                           liveDataDirectory: URL, requireManifest: Bool,
                           fileManager: FileManager) throws {
        try assertEmptySafeDestination(destination, liveDataDirectory: liveDataDirectory,
                                       backup: backup, fileManager: fileManager)
        let destIdentity = identity(of: destination)
        if requireManifest {
            try bindManifest(preview: preview, backup: backup, fileManager: fileManager)
        }
        // Keep incomplete files outside the chosen folder, on the same
        // volume. Never clean up by following a path under that folder.
        let targetFD = open(destination.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard targetFD >= 0 else { throw Failure.destinationUnsafe }
        defer { close(targetFD) }
        var pinned = stat()
        guard fstat(targetFD, &pinned) == 0, identity(of: destination) == destIdentity else {
            throw Failure.destinationChanged
        }
        let stage = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: destination, create: true)
        defer { try? fileManager.removeItem(at: stage) }
        var copied = 0
        do {
            for record in preview.files {
                guard isSafeRelativePath(record.path) else { throw Failure.destinationUnsafe }
                if isIgnoredMetadata((record.path as NSString).lastPathComponent) { continue }
                let source = backup.appendingPathComponent(record.path)
                try assertContained(source, inside: backup, fileManager: fileManager)
                if isSymbolicLink(source, fileManager: fileManager) { throw Failure.destinationUnsafe }
                let target = stage.appendingPathComponent(record.path)
                try fileManager.createDirectory(at: target.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
                try fileManager.copyItem(at: source, to: target)
                if !record.sha256.isEmpty {
                    let hashed = try sha256Hex(of: target, fileManager: fileManager)
                    if hashed.hex != record.sha256.lowercased() || hashed.bytes != record.bytes {
                        throw Failure.copyFailed("\(record.path) changed while it was copied.")
                    }
                }
                copied += 1
                #if DAYBOOK_VERIFICATION
                testingDuringCopy?(destination)
                if let limit = testingFailCopyAfter, copied >= limit {
                    throw Failure.copyFailed("interrupted")
                }
                #endif
            }
            if requireManifest {
                try bindManifest(preview: preview, backup: backup, fileManager: fileManager)
                let manifestSource = backup.appendingPathComponent(manifestFile)
                let manifestTarget = stage.appendingPathComponent(manifestFile)
                try fileManager.copyItem(at: manifestSource, to: manifestTarget)
                let copiedManifest = try readManifestData(at: manifestTarget, fileManager: fileManager)
                if copiedManifest.digest != preview.manifestDigest {
                    throw Failure.manifestChanged
                }
            }
            guard identity(of: destination) == destIdentity else { throw Failure.destinationChanged }
            let staged = inspect(stage, fileManager: fileManager)
            guard staged.status == preview.status, staged.files == preview.files,
                  staged.manifestDigest == preview.manifestDigest else { throw Failure.manifestChanged }
            // Move only whole top-level entries. No writable path traverses a
            // destination subdirectory. A concurrent creator always wins, and
            // we never roll back by deleting files someone else may have edited.
            var current = stat()
            guard lstat(destination.path, &current) == 0,
                  pinned.st_dev == current.st_dev, pinned.st_ino == current.st_ino,
                  try !directoryHasEntries(destination, fileManager: fileManager) else {
                throw Failure.destinationChanged
            }
            let sourceFD = open(stage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard sourceFD >= 0 else { throw Failure.destinationChanged }
            defer { close(sourceFD) }
            let names = try fileManager.contentsOfDirectory(atPath: stage.path)
            let ordered = names.filter { $0 != manifestFile } + (requireManifest ? [manifestFile] : [])
            for name in ordered {
                guard renameatx_np(sourceFD, name, targetFD, name, UInt32(RENAME_EXCL)) == 0 else {
                    throw Failure.copyFailed("The destination changed. A partial copy may remain. Try a new empty folder.")
                }
            }
            guard identity(of: destination) == destIdentity else { throw Failure.destinationChanged }
        } catch {
            if let failure = error as? Failure { throw failure }
            throw Failure.copyFailed(error.localizedDescription)
        }
    }

    static func assertEmptySafeDestination(_ destination: URL, liveDataDirectory: URL,
                                           backup: URL, fileManager: FileManager) throws {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw Failure.notADirectory
        }
        if isSymbolicLink(destination, fileManager: fileManager) {
            throw Failure.destinationUnsafe
        }
        if isInsideOrSame(destination, as: liveDataDirectory) || isInsideOrSame(liveDataDirectory, as: destination) {
            throw Failure.destinationIsLiveData
        }
        if isInsideOrSame(destination, as: backup) {
            throw Failure.destinationUnsafe
        }
        if try directoryHasEntries(destination, fileManager: fileManager) {
            throw Failure.destinationNotEmpty
        }
    }

    /// Confirms `url` stays inside `root` by walking parents, without
    /// resolving symbolic links (those are refused separately).
    static func assertContained(_ url: URL, inside root: URL, fileManager: FileManager) throws {
        if isInsideOrSame(url, as: root) { return }
        let rootPath = root.standardizedFileURL.path
        var current = url.standardizedFileURL
        var hops = 0
        while hops < Limits.maxWalkDepth + 2 {
            if current.path == rootPath { return }
            if isSymbolicLink(current, fileManager: fileManager) {
                throw Failure.destinationUnsafe
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
            hops += 1
        }
        throw Failure.destinationUnsafe
    }

    static func bindManifest(preview: Preview, backup: URL, fileManager: FileManager) throws {
        let manifestURL = backup.appendingPathComponent(manifestFile)
        guard fileManager.fileExists(atPath: manifestURL.path) else { throw Failure.manifestChanged }
        if isSymbolicLink(manifestURL, fileManager: fileManager) { throw Failure.manifestChanged }
        let read = try readManifestData(at: manifestURL, fileManager: fileManager)
        guard let expected = preview.manifestDigest, read.digest == expected else {
            throw Failure.manifestChanged
        }
    }

    private static func directoryHasEntries(_ directory: URL, fileManager: FileManager) throws -> Bool {
        try !fileManager.contentsOfDirectory(atPath: directory.path).isEmpty
    }

    private static func relativePath(of item: URL, inside folder: URL) -> String {
        let root = folder.standardizedFileURL.path
        let path = item.standardizedFileURL.path
        if path.hasPrefix(root + "/") {
            return String(path.dropFirst(root.count + 1))
        }
        let resolvedRoot = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedItem = item.resolvingSymlinksInPath().standardizedFileURL.path
        if resolvedItem.hasPrefix(resolvedRoot + "/") {
            return String(resolvedItem.dropFirst(resolvedRoot.count + 1))
        }
        return item.lastPathComponent
    }
}
