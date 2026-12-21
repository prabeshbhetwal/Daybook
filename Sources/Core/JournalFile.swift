import Darwin
import Foundation

/// An append-only file of JSON lines kept beside a snapshot, one change per
/// line, until a fresh snapshot absorbs it and it is removed.
///
/// An archive whose changes are small next to its history uses one, so a
/// change costs a line rather than a rewrite of everything. Each archive
/// decides what a line holds and what an unreadable one means; this type owns
/// only the file: appending, reading back, and repairing the end that a
/// cut-short write left.
struct JournalFile {
    let url: URL

    enum POSIXFileError: Error {
        case invalidDirectory(String)
        case invalidFile(String)
        case systemError(operation: String, path: String, code: Int32)
    }

    struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    struct DirectoryIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    /// The journal as the last write left it.
    struct Contents {
        let data: Data
        /// Every non-empty line, including a last one a cut-short write tore.
        let lines: [Data]
        /// Every append ends its line, so a journal that does not end in a
        /// newline was cut short by its last write.
        let lastWriteCut: Bool
        /// Device and inode of the verified regular-file descriptor that
        /// produced `data`.
        let fileIdentity: FileIdentity

        init(data: Data, lines: [Data], lastWriteCut: Bool, fileIdentity: FileIdentity) {
            self.data = data
            self.lines = lines
            self.lastWriteCut = lastWriteCut
            self.fileIdentity = fileIdentity
        }
    }

    /// The lines of a journal, decoded in order.
    struct Replay<Change> {
        var changes: [Change] = []
        /// The last line did not read and the last write was cut short, so it
        /// alone may be torn. It is left out.
        var skippedTornLine = false
        /// The first complete line that did not read, counted from 1.
        var unreadableLine: Int?
    }

    // MARK: - Safe POSIX Helpers

    /// Walks from `/` component by component using `openat(..., O_NOFOLLOW | O_DIRECTORY)`
    /// so no ancestor or leaf symlink can redirect directory access. Only macOS's
    /// exact trusted top-level root symlinks (`/var`, `/tmp`, `/etc`) are rewritten
    /// to `/private/...` before walking.
    ///
    /// Returns an `O_RDONLY | O_DIRECTORY | O_CLOEXEC` file descriptor for the
    /// verified final directory owned by the current user along with its
    /// `(st_dev, st_ino)` identity from `fstat`. Caller must `close(fd)`.
    static func openVerifiedDirectoryWithIdentity(at url: URL,
                                                  createIfMissing: Bool = false,
                                                  createMode: mode_t = 0o700)
        throws -> (fd: Int32, identity: DirectoryIdentity) {
        let rawPath = cleanPath(for: url)
        guard rawPath.hasPrefix("/"), !rawPath.contains("\u{0}") else {
            throw POSIXFileError.invalidDirectory(rawPath)
        }

        let walkPath = canonicalizedSystemRootPath(rawPath)
        let components: [String]
        if walkPath == "/" {
            components = []
        } else {
            let parts = walkPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                throw POSIXFileError.invalidDirectory(rawPath)
            }
            components = parts
        }

        let rootFlags: Int32 = components.isEmpty
            ? (O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            : (O_SEARCH | O_CLOEXEC)
        var curFD = retryOnEINTR { open("/", rootFlags) }
        guard curFD >= 0 else {
            throw POSIXFileError.systemError(operation: "open", path: "/", code: errno)
        }

        for (index, component) in components.enumerated() {
            let isLast = (index == components.count - 1)
            let stepFlags: Int32 = (isLast ? (O_RDONLY | O_DIRECTORY) : O_SEARCH) | O_NOFOLLOW | O_CLOEXEC
            var nextFD = retryOnEINTR { openat(curFD, component, stepFlags) }
            if nextFD < 0 {
                let err = errno
                if err == ENOENT, createIfMissing {
                    let mkRes = retryOnEINTR { mkdirat(curFD, component, createMode) }
                    if mkRes != 0 && errno != EEXIST {
                        let mkErr = errno
                        close(curFD)
                        throw POSIXFileError.systemError(operation: "mkdirat", path: rawPath, code: mkErr)
                    }
                    nextFD = retryOnEINTR { openat(curFD, component, stepFlags) }
                    if nextFD < 0 {
                        let retryErr = errno
                        close(curFD)
                        if retryErr == ELOOP || retryErr == ENOTDIR {
                            throw POSIXFileError.invalidDirectory(rawPath)
                        }
                        throw POSIXFileError.systemError(operation: "openat", path: rawPath, code: retryErr)
                    }
                } else {
                    close(curFD)
                    if err == ELOOP || err == ENOTDIR {
                        throw POSIXFileError.invalidDirectory(rawPath)
                    }
                    throw POSIXFileError.systemError(operation: "openat", path: rawPath, code: err)
                }
            }
            close(curFD)
            curFD = nextFD
        }

        var st = stat()
        guard fstat(curFD, &st) == 0 else {
            let err = errno
            close(curFD)
            throw POSIXFileError.systemError(operation: "fstat", path: rawPath, code: err)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == geteuid() else {
            close(curFD)
            throw POSIXFileError.invalidDirectory(rawPath)
        }
        return (fd: curFD, identity: DirectoryIdentity(device: st.st_dev, inode: st.st_ino))
    }

    /// Returns an `O_RDONLY | O_DIRECTORY | O_CLOEXEC` file descriptor for the
    /// verified final directory owned by the current user. Caller must `close`.
    static func openVerifiedDirectory(at url: URL,
                                      createIfMissing: Bool = false,
                                      createMode: mode_t = 0o700) throws -> Int32 {
        try openVerifiedDirectoryWithIdentity(
            at: url,
            createIfMissing: createIfMissing,
            createMode: createMode).fd
    }

    /// Returns true iff `url` resolves with zero symlink ancestors to a real
    /// directory owned by the current user.
    static func isOwnedDirectory(at url: URL) -> Bool {
        guard let dirFD = try? openVerifiedDirectory(at: url, createIfMissing: false) else {
            return false
        }
        close(dirFD)
        return true
    }

    /// Validates that `url` is a real directory owned by the current user with
    /// no symlink ancestors.
    static func validateOwnedDirectory(at url: URL) throws {
        let dirFD = try openVerifiedDirectory(at: url, createIfMissing: false)
        close(dirFD)
    }

    /// Ensures `url` exists as a private directory owned by the current user,
    /// enforcing `mode` via `fchmod` on the verified ancestor-walked descriptor,
    /// and returns that open descriptor along with its verified identity.
    static func ensurePrivateDirectoryWithIdentity(at url: URL, mode: mode_t = 0o700)
        throws -> (fd: Int32, identity: DirectoryIdentity) {
        let path = cleanPath(for: url)
        let opened = try openVerifiedDirectoryWithIdentity(at: url, createIfMissing: true, createMode: mode)
        guard retryOnEINTR({ fchmod(opened.fd, mode) }) == 0 else {
            let err = errno
            close(opened.fd)
            throw POSIXFileError.systemError(operation: "fchmod", path: path, code: err)
        }
        return opened
    }

    /// Ensures `url` exists as a private directory owned by the current user,
    /// enforcing `mode` via `fchmod` on the verified ancestor-walked descriptor.
    static func ensurePrivateDirectory(at url: URL, mode: mode_t = 0o700) throws {
        let opened = try ensurePrivateDirectoryWithIdentity(at: url, mode: mode)
        close(opened.fd)
    }

    /// Opens (and optionally creates atomically with `createMode`) a single-link
    /// regular file owned by the current user relative to a verified directory
    /// descriptor `dirFD`. Rejects symlinks, FIFOs, hardlinks, devices, sockets,
    /// and foreign files without blocking.
    static func openRegularFile(inDirFD dirFD: Int32,
                                fileName: String,
                                flags: Int32,
                                createMode: mode_t = 0o600) throws -> (fd: Int32, stat: stat) {
        guard isValidLeafName(fileName) else {
            throw POSIXFileError.invalidFile(fileName)
        }
        let openFlags = flags | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let fd: Int32
        if (flags & O_CREAT) != 0 {
            fd = retryOnEINTR { openat(dirFD, fileName, openFlags, createMode) }
        } else {
            fd = retryOnEINTR { openat(dirFD, fileName, openFlags) }
        }
        guard fd >= 0 else {
            throw POSIXFileError.systemError(operation: "openat", path: fileName, code: errno)
        }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            let err = errno
            close(fd)
            throw POSIXFileError.systemError(operation: "fstat", path: fileName, code: err)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG, st.st_nlink == 1, st.st_uid == geteuid() else {
            close(fd)
            throw POSIXFileError.invalidFile(fileName)
        }

        let currentFlags = fcntl(fd, F_GETFL)
        if currentFlags < 0 || fcntl(fd, F_SETFL, currentFlags & ~O_NONBLOCK) < 0 {
            let err = errno
            close(fd)
            throw POSIXFileError.systemError(operation: "fcntl", path: fileName, code: err)
        }
        return (fd, st)
    }

    /// Opens (and optionally creates atomically with `createMode`) a single-link
    /// regular file owned by the current user inside an ancestor-verified owned
    /// directory.
    static func openRegularFile(at url: URL, flags: Int32, createMode: mode_t = 0o600) throws -> Int32 {
        let parent = url.deletingLastPathComponent()
        let fileName = url.lastPathComponent
        let dirFD = try openVerifiedDirectory(at: parent, createIfMissing: false)
        defer { close(dirFD) }
        return try openRegularFile(inDirFD: dirFD, fileName: fileName, flags: flags, createMode: createMode).fd
    }

    // MARK: - Descriptor-Relative Journal Operations

    /// Nil when there is no journal, or it cannot be read safely as a regular file
    /// relative to the verified directory descriptor `dirFD`.
    static func read(inDirFD dirFD: Int32, fileName: String) -> Contents? {
        guard let opened = try? openRegularFile(inDirFD: dirFD, fileName: fileName, flags: O_RDONLY) else {
            return nil
        }
        defer { close(opened.fd) }
        guard let data = try? readAll(from: opened.fd, path: fileName) else {
            return nil
        }
        return makeContents(data: data, stat: opened.stat)
    }

    /// Single-descriptor read, replay, and tail repair relative to a pre-verified
    /// directory descriptor `dirFD`. Opens the journal once (`O_RDWR`, falling back
    /// to `O_RDONLY` on read-only files), reads and replays from that descriptor,
    /// and repairs any cut-short tail directly on the same descriptor without
    /// reopening by pathname.
    static func readAndReplayRepairing<Change: Decodable>(_ type: Change.Type,
                                                          inDirFD dirFD: Int32,
                                                          fileName: String)
        -> (contents: Contents, replay: Replay<Change>, repaired: Bool)? {
        let opened: (fd: Int32, stat: stat)
        let writable: Bool
        do {
            opened = try openRegularFile(inDirFD: dirFD, fileName: fileName, flags: O_RDWR)
            writable = true
        } catch POSIXFileError.systemError(_, _, let code) where code == EACCES || code == EROFS || code == EPERM {
            guard let readOnly = try? openRegularFile(inDirFD: dirFD, fileName: fileName, flags: O_RDONLY) else {
                return nil
            }
            opened = readOnly
            writable = false
        } catch {
            return nil
        }
        defer { close(opened.fd) }

        guard let data = try? readAll(from: opened.fd, path: fileName) else {
            return nil
        }
        let contents = makeContents(data: data, stat: opened.stat)
        let replayed = replay(type, from: contents)

        var repaired = false
        if contents.lastWriteCut {
            if writable {
                if replayed.skippedTornLine {
                    let keepLength = offsetBeforeLastLine(in: data)
                    repaired = retryOnEINTR { ftruncate(opened.fd, off_t(keepLength)) } == 0
                } else if lseek(opened.fd, 0, SEEK_END) >= 0 {
                    repaired = (try? writeAll(Data([0x0A]), to: opened.fd, path: fileName)) != nil
                }
            }
        }
        return (contents: contents, replay: replayed, repaired: repaired)
    }

    /// Only the last line can be torn, and only when the last write was cut
    /// short. Any other line that does not read, such as one a newer build
    /// wrote, is noted and passed over, so the lines that do read still apply.
    static func replay<Change: Decodable>(_ type: Change.Type, from contents: Contents) -> Replay<Change> {
        var result = Replay<Change>()
        for (offset, line) in contents.lines.enumerated() {
            guard let change = try? JSONDecoder().decode(Change.self, from: line) else {
                if offset == contents.lines.count - 1, contents.lastWriteCut {
                    result.skippedTornLine = true
                    break
                }
                result.unreadableLine = result.unreadableLine ?? offset + 1
                continue
            }
            result.changes.append(change)
        }
        return result
    }

    /// Appends one line and ends it relative to the pre-verified `dirFD`, so the
    /// next append starts a line of its own.
    static func append(_ line: Data, inDirFD dirFD: Int32, fileName: String, enforceMode: mode_t? = nil) throws {
        let opened = try openRegularFile(
            inDirFD: dirFD,
            fileName: fileName,
            flags: O_RDWR | O_CREAT,
            createMode: 0o600)
        defer { close(opened.fd) }

        if let mode = enforceMode, (opened.stat.st_mode & 0o777) != mode {
            guard retryOnEINTR({ fchmod(opened.fd, mode) }) == 0 else {
                throw POSIXFileError.systemError(operation: "fchmod", path: fileName, code: errno)
            }
        }

        try dropTailOfFailedWrite(fd: opened.fd, path: fileName)

        var ended = line
        ended.append(0x0A)
        let endOffset = lseek(opened.fd, 0, SEEK_END)
        guard endOffset >= 0 else {
            throw POSIXFileError.systemError(operation: "lseek", path: fileName, code: errno)
        }
        do {
            try writeAll(ended, to: opened.fd, path: fileName)
        } catch {
            _ = retryOnEINTR { ftruncate(opened.fd, endOffset) }
            throw error
        }
    }

    /// Truncates the journal to just before its last line on the pre-verified `dirFD`,
    /// enforcing BOTH file identity `(st_dev, st_ino)` and exact byte match with `contents`
    /// on the opened descriptor before mutating.
    static func dropTornLine(from contents: Contents, inDirFD dirFD: Int32, fileName: String) -> Bool {
        guard let opened = try? openRegularFile(inDirFD: dirFD, fileName: fileName, flags: O_RDWR) else {
            return false
        }
        defer { close(opened.fd) }

        let actual = FileIdentity(device: opened.stat.st_dev, inode: opened.stat.st_ino)
        guard actual == contents.fileIdentity else { return false }
        guard let currentData = try? readAll(from: opened.fd, path: fileName),
              currentData == contents.data else {
            return false
        }
        let keepLength = offsetBeforeLastLine(in: contents.data)
        return retryOnEINTR { ftruncate(opened.fd, off_t(keepLength)) } == 0
    }

    /// Writes the newline a cut-short write left off a readable last line on the
    /// pre-verified `dirFD`, enforcing BOTH file identity `(st_dev, st_ino)` and
    /// exact byte match with `contents` on the opened descriptor before mutating.
    static func endLastLine(matching contents: Contents, inDirFD dirFD: Int32, fileName: String) -> Bool {
        guard let opened = try? openRegularFile(inDirFD: dirFD, fileName: fileName, flags: O_RDWR) else {
            return false
        }
        defer { close(opened.fd) }

        let actual = FileIdentity(device: opened.stat.st_dev, inode: opened.stat.st_ino)
        guard actual == contents.fileIdentity else { return false }
        guard let currentData = try? readAll(from: opened.fd, path: fileName),
              currentData == contents.data else {
            return false
        }
        guard !currentData.isEmpty, currentData.last != 0x0A else {
            return false
        }
        guard lseek(opened.fd, 0, SEEK_END) >= 0 else { return false }
        return (try? writeAll(Data([0x0A]), to: opened.fd, path: fileName)) != nil
    }

    /// Removes the journal relative to the pre-verified `dirFD`. True when none is left.
    static func remove(inDirFD dirFD: Int32, fileName: String) -> Bool {
        guard isValidLeafName(fileName) else { return false }
        var st = stat()
        if fstatat(dirFD, fileName, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            return errno == ENOENT
        }
        guard (st.st_mode & S_IFMT) != S_IFDIR else { return false }
        return unlinkat(dirFD, fileName, 0) == 0 || errno == ENOENT
    }

    // MARK: - Journal Operations

    /// Nil when there is no journal, or it cannot be read safely as a regular file.
    func read() -> Contents? {
        let parent = url.deletingLastPathComponent()
        let fileName = url.lastPathComponent
        guard let dirFD = try? Self.openVerifiedDirectory(at: parent, createIfMissing: false) else {
            return nil
        }
        defer { close(dirFD) }
        return Self.read(inDirFD: dirFD, fileName: fileName)
    }

    /// Single-descriptor read, replay, and tail repair. Opens the journal once
    /// relative to an ancestor-verified directory FD (`O_RDWR`, falling back to
    /// `O_RDONLY` on read-only files), reads and replays from that descriptor,
    /// and repairs any cut-short tail directly on the same descriptor without
    /// reopening by pathname.
    func readAndReplayRepairing<Change: Decodable>(_ type: Change.Type)
        -> (contents: Contents, replay: Replay<Change>, repaired: Bool)? {
        let parent = url.deletingLastPathComponent()
        let fileName = url.lastPathComponent
        guard let dirFD = try? Self.openVerifiedDirectory(at: parent, createIfMissing: false) else {
            return nil
        }
        defer { close(dirFD) }
        return Self.readAndReplayRepairing(type, inDirFD: dirFD, fileName: fileName)
    }

    /// Only the last line can be torn, and only when the last write was cut
    /// short. Any other line that does not read, such as one a newer build
    /// wrote, is noted and passed over, so the lines that do read still apply.
    func replay<Change: Decodable>(_ type: Change.Type, from contents: Contents) -> Replay<Change> {
        Self.replay(type, from: contents)
    }

    /// Appends one line and ends it, so the next append starts a line of its own.
    ///
    /// A write that fails part-way, on a full disk say, leaves nothing behind:
    /// its change is reported as not saved, and the next line would otherwise
    /// join the torn bytes and be unreadable too.
    func append(_ line: Data, enforceMode: mode_t? = nil) throws {
        let parent = url.deletingLastPathComponent()
        let fileName = url.lastPathComponent
        let dirFD = try Self.openVerifiedDirectory(at: parent, createIfMissing: true)
        defer { close(dirFD) }
        try Self.append(line, inDirFD: dirFD, fileName: fileName, enforceMode: enforceMode)
    }

    /// Cuts a line left by a failed write whose truncation also failed. In a
    /// running process an unended last line can only be that: a launch has
    /// already ended or cut the one it found.
    private static func dropTailOfFailedWrite(fd: Int32, path: String) throws {
        let end = lseek(fd, 0, SEEK_END)
        guard end >= 0 else {
            throw POSIXFileError.systemError(operation: "lseek", path: path, code: errno)
        }
        guard end > 0 else { return }
        guard lseek(fd, end - 1, SEEK_SET) >= 0 else {
            throw POSIXFileError.systemError(operation: "lseek", path: path, code: errno)
        }
        var lastByte: UInt8 = 0
        while true {
            let n = Darwin.read(fd, &lastByte, 1)
            if n == 1 { break }
            if n < 0 && errno == EINTR { continue }
            throw POSIXFileError.systemError(operation: "read", path: path, code: n < 0 ? errno : EIO)
        }
        guard lastByte != 0x0A else { return }

        guard lseek(fd, 0, SEEK_SET) >= 0 else {
            throw POSIXFileError.systemError(operation: "lseek", path: path, code: errno)
        }
        let data = try readAll(from: fd, path: path)
        let keepLength = offsetBeforeLastLine(in: data)
        guard retryOnEINTR({ ftruncate(fd, off_t(keepLength)) }) == 0 else {
            throw POSIXFileError.systemError(operation: "ftruncate", path: path, code: errno)
        }
    }

    /// Writes the newline a cut-short write left off a line that reads, verifying
    /// both file identity and exact bytes from `contents` on the opened descriptor
    /// before mutating.
    func endLastLine(matching contents: Contents) -> Bool {
        let parent = url.deletingLastPathComponent()
        let fileName = url.lastPathComponent
        guard let dirFD = try? Self.openVerifiedDirectory(at: parent, createIfMissing: false) else {
            return false
        }
        defer { close(dirFD) }
        return Self.endLastLine(matching: contents, inDirFD: dirFD, fileName: fileName)
    }

    /// Truncates the journal to just before its last line, verifying both file
    /// identity and exact bytes from `contents` on the opened descriptor before
    /// mutating.
    func dropTornLine(from contents: Contents) -> Bool {
        let parent = url.deletingLastPathComponent()
        let fileName = url.lastPathComponent
        guard let dirFD = try? Self.openVerifiedDirectory(at: parent, createIfMissing: false) else {
            return false
        }
        defer { close(dirFD) }
        return Self.dropTornLine(from: contents, inDirFD: dirFD, fileName: fileName)
    }

    /// Removes the journal once a snapshot holds it. True when none is left.
    func remove() -> Bool {
        let parent = url.deletingLastPathComponent()
        let fileName = url.lastPathComponent
        guard Self.isValidLeafName(fileName) else { return false }

        let dirFD: Int32
        do {
            dirFD = try Self.openVerifiedDirectory(at: parent, createIfMissing: false)
        } catch POSIXFileError.systemError(_, _, let code) where code == ENOENT {
            return true
        } catch {
            return false
        }
        defer { close(dirFD) }
        return Self.remove(inDirFD: dirFD, fileName: fileName)
    }

    // MARK: - Low-level POSIX I/O

    static func cleanPath(for url: URL) -> String {
        var path = ""
        var previousWasSlash = false
        for ch in url.path {
            if ch == "/" {
                if !previousWasSlash {
                    path.append(ch)
                    previousWasSlash = true
                }
            } else {
                path.append(ch)
                previousWasSlash = false
            }
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private static func canonicalizedSystemRootPath(_ path: String) -> String {
        for prefix in ["/var", "/tmp", "/etc"] {
            if path == prefix || path.hasPrefix(prefix + "/") {
                return "/private" + path
            }
        }
        return path
    }

    private static func isValidLeafName(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.contains("/")
            && !name.contains("\u{0}")
    }

    private static func makeContents(data: Data, stat: stat) -> Contents {
        Contents(
            data: data,
            lines: data.split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) },
            lastWriteCut: data.last.map { $0 != 0x0A } ?? false,
            fileIdentity: FileIdentity(device: stat.st_dev, inode: stat.st_ino))
    }

    private static func offsetBeforeLastLine(in data: Data) -> Int {
        var end = data.endIndex
        while end > data.startIndex, data[end - 1] == 0x0A { end -= 1 }
        let keep = data[..<end].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
        return keep - data.startIndex
    }

    private static func retryOnEINTR(_ body: () -> Int32) -> Int32 {
        while true {
            let result = body()
            if result == -1 && errno == EINTR { continue }
            return result
        }
    }

    private static func readAll(from fd: Int32, path: String) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.read(fd, base, ptr.count)
            }
            if count > 0 {
                data.append(buffer, count: count)
            } else if count == 0 {
                break
            } else {
                if errno == EINTR { continue }
                throw POSIXFileError.systemError(operation: "read", path: path, code: errno)
            }
        }
        return data
    }

    private static func writeAll(_ data: Data, to fd: Int32, path: String) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written > 0 {
                    totalWritten += written
                } else if written == 0 {
                    throw POSIXFileError.systemError(operation: "write", path: path, code: EIO)
                } else {
                    if errno == EINTR { continue }
                    throw POSIXFileError.systemError(operation: "write", path: path, code: errno)
                }
            }
        }
    }
}
