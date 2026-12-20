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

    /// The journal as the last write left it.
    struct Contents {
        let data: Data
        /// Every non-empty line, including a last one a cut-short write tore.
        let lines: [Data]
        /// Every append ends its line, so a journal that does not end in a
        /// newline was cut short by its last write.
        let lastWriteCut: Bool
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

    /// Returns true iff `url` resolves (without following a final symlink) to a
    /// real directory owned by the current user.
    static func isOwnedDirectory(at url: URL) -> Bool {
        let path = cleanPath(for: url)
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR && st.st_uid == getuid()
    }

    /// Validates that `url` is a real directory owned by the current user
    /// without following a final symlink.
    static func validateOwnedDirectory(at url: URL) throws {
        let path = cleanPath(for: url)
        var st = stat()
        guard lstat(path, &st) == 0 else {
            throw POSIXFileError.systemError(operation: "lstat", path: path, code: errno)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else {
            throw POSIXFileError.invalidDirectory(path)
        }
    }

    /// Ensures `url` exists as a private directory owned by the current user,
    /// enforcing `mode` via `fchmod` on a verified `O_NOFOLLOW` descriptor so
    /// symlinks, non-directories, and foreign-owned paths are rejected cleanly.
    static func ensurePrivateDirectory(at url: URL, mode: mode_t = 0o700) throws {
        let path = cleanPath(for: url)
        var st = stat()
        if lstat(path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else {
                throw POSIXFileError.invalidDirectory(path)
            }
        } else {
            let err = errno
            guard err == ENOENT else {
                throw POSIXFileError.systemError(operation: "lstat", path: path, code: err)
            }
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: Int(mode)])
        }

        let dirFD = retryOnEINTR {
            open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard dirFD >= 0 else {
            throw POSIXFileError.systemError(operation: "open", path: path, code: errno)
        }
        defer { close(dirFD) }

        var fdStat = stat()
        guard fstat(dirFD, &fdStat) == 0 else {
            throw POSIXFileError.systemError(operation: "fstat", path: path, code: errno)
        }
        guard (fdStat.st_mode & S_IFMT) == S_IFDIR, fdStat.st_uid == getuid() else {
            throw POSIXFileError.invalidDirectory(path)
        }
        guard retryOnEINTR({ fchmod(dirFD, mode) }) == 0 else {
            throw POSIXFileError.systemError(operation: "fchmod", path: path, code: errno)
        }
    }

    /// Opens (and optionally creates atomically with `createMode`) a single-link
    /// regular file owned by the current user inside a validated owned directory.
    /// Rejects symlinks, FIFOs, hardlinks, devices, sockets, and foreign files
    /// without blocking.
    static func openRegularFile(at url: URL, flags: Int32, createMode: mode_t = 0o600) throws -> Int32 {
        let parent = url.deletingLastPathComponent()
        try validateOwnedDirectory(at: parent)

        let path = cleanPath(for: url)
        let openFlags = flags | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let fd: Int32
        if (flags & O_CREAT) != 0 {
            fd = retryOnEINTR { open(path, openFlags, createMode) }
        } else {
            fd = retryOnEINTR { open(path, openFlags) }
        }
        guard fd >= 0 else {
            throw POSIXFileError.systemError(operation: "open", path: path, code: errno)
        }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            let err = errno
            close(fd)
            throw POSIXFileError.systemError(operation: "fstat", path: path, code: err)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG, st.st_nlink == 1, st.st_uid == getuid() else {
            close(fd)
            throw POSIXFileError.invalidFile(path)
        }

        let currentFlags = fcntl(fd, F_GETFL)
        if currentFlags < 0 || fcntl(fd, F_SETFL, currentFlags & ~O_NONBLOCK) < 0 {
            let err = errno
            close(fd)
            throw POSIXFileError.systemError(operation: "fcntl", path: path, code: err)
        }
        return fd
    }

    // MARK: - Journal Operations

    /// Nil when there is no journal, or it cannot be read safely as a regular file.
    func read() -> Contents? {
        guard let fd = try? Self.openRegularFile(at: url, flags: O_RDONLY) else { return nil }
        defer { close(fd) }
        guard let data = try? Self.readAll(from: fd, path: Self.cleanPath(for: url)) else { return nil }
        return Contents(data: data,
                        lines: data.split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) },
                        lastWriteCut: data.last.map { $0 != 0x0A } ?? false)
    }

    /// Only the last line can be torn, and only when the last write was cut
    /// short. Any other line that does not read, such as one a newer build
    /// wrote, is noted and passed over, so the lines that do read still apply.
    func replay<Change: Decodable>(_ type: Change.Type, from contents: Contents) -> Replay<Change> {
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

    /// Appends one line and ends it, so the next append starts a line of its own.
    ///
    /// A write that fails part-way, on a full disk say, leaves nothing behind:
    /// its change is reported as not saved, and the next line would otherwise
    /// join the torn bytes and be unreadable too.
    func append(_ line: Data, enforceMode: mode_t? = nil) throws {
        let parent = url.deletingLastPathComponent()
        let parentPath = Self.cleanPath(for: parent)
        var parentStat = stat()
        if lstat(parentPath, &parentStat) == 0 {
            guard (parentStat.st_mode & S_IFMT) == S_IFDIR, parentStat.st_uid == getuid() else {
                throw POSIXFileError.invalidDirectory(parentPath)
            }
        } else {
            let err = errno
            guard err == ENOENT else {
                throw POSIXFileError.systemError(operation: "lstat", path: parentPath, code: err)
            }
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }

        let path = Self.cleanPath(for: url)
        let fd = try Self.openRegularFile(at: url, flags: O_RDWR | O_CREAT, createMode: 0o600)
        defer { close(fd) }

        if let mode = enforceMode {
            var st = stat()
            guard fstat(fd, &st) == 0 else {
                throw POSIXFileError.systemError(operation: "fstat", path: path, code: errno)
            }
            if (st.st_mode & 0o777) != mode {
                guard Self.retryOnEINTR({ fchmod(fd, mode) }) == 0 else {
                    throw POSIXFileError.systemError(operation: "fchmod", path: path, code: errno)
                }
            }
        }

        try dropTailOfFailedWrite(fd: fd, path: path)

        var ended = line
        ended.append(0x0A)
        let endOffset = lseek(fd, 0, SEEK_END)
        guard endOffset >= 0 else {
            throw POSIXFileError.systemError(operation: "lseek", path: path, code: errno)
        }
        do {
            try Self.writeAll(ended, to: fd, path: path)
        } catch {
            _ = Self.retryOnEINTR { ftruncate(fd, endOffset) }
            throw error
        }
    }

    /// Cuts a line left by a failed write whose truncation also failed. In a
    /// running process an unended last line can only be that: a launch has
    /// already ended or cut the one it found.
    private func dropTailOfFailedWrite(fd: Int32, path: String) throws {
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
        let data = try Self.readAll(from: fd, path: path)
        let keepLength = Self.offsetBeforeLastLine(in: data)
        guard Self.retryOnEINTR({ ftruncate(fd, off_t(keepLength)) }) == 0 else {
            throw POSIXFileError.systemError(operation: "ftruncate", path: path, code: errno)
        }
    }

    /// Writes the newline a cut-short write left off a line that reads.
    func endLastLine() -> Bool {
        let path = Self.cleanPath(for: url)
        guard let fd = try? Self.openRegularFile(at: url, flags: O_RDWR) else { return false }
        defer { close(fd) }
        guard lseek(fd, 0, SEEK_END) >= 0 else { return false }
        return (try? Self.writeAll(Data([0x0A]), to: fd, path: path)) != nil
    }

    /// Truncates the journal to just before its last line.
    func dropTornLine(from data: Data) -> Bool {
        let keepLength = Self.offsetBeforeLastLine(in: data)
        guard let fd = try? Self.openRegularFile(at: url, flags: O_RDWR) else { return false }
        defer { close(fd) }
        return Self.retryOnEINTR { ftruncate(fd, off_t(keepLength)) } == 0
    }

    /// Removes the journal once a snapshot holds it. True when none is left.
    func remove() -> Bool {
        let parent = url.deletingLastPathComponent()
        let parentPath = Self.cleanPath(for: parent)
        var parentStat = stat()
        if lstat(parentPath, &parentStat) != 0 {
            return errno == ENOENT
        }
        guard (parentStat.st_mode & S_IFMT) == S_IFDIR, parentStat.st_uid == getuid() else {
            return false
        }
        let path = Self.cleanPath(for: url)
        return unlink(path) == 0 || errno == ENOENT
    }

    // MARK: - Low-level POSIX I/O

    static func cleanPath(for url: URL) -> String {
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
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
