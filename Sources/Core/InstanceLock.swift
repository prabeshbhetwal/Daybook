import Foundation

/// One Daybook at a time: two copies would write the same history and
/// preferences. The running app holds an exclusive lock on a file in its data
/// folder for as long as it runs, whichever folder its bundle is in. The
/// kernel releases it when the process ends, a crash included, so a stale
/// lock never keeps the app from starting.
///
/// A second lock, in Application Support itself, is taken before launch
/// moves or picks a data folder (`launchFileName`), so two copies starting at
/// once never move a folder the other is about to use. The two files have
/// different names and live in different folders, so a process never waits
/// on a lock it holds itself.
enum InstanceLock {
    static let fileName = ".daybook.lock"
    /// Held from before the data folder is chosen for the life of the process.
    static let launchFileName = ".daybook-launch.lock"
    /// Posted by a second copy before it quits; the running one brings its
    /// window forward.
    static let reopenNotification = Notification.Name("com.prabesh.daybook.reopen")

    enum Outcome: Equatable {
        /// Keep the descriptor open for the life of the process.
        case acquired(Int32)
        case heldElsewhere
        /// Hostile or unexpected filesystem state (a symlink, non-directory
        /// parent, non-regular lock file such as a directory/FIFO/socket,
        /// foreign owner, or hardlink). The caller must fail closed.
        case unsafe
        /// Benign I/O failure preventing lock creation/opening (e.g. EACCES,
        /// EROFS, ENOSPC, EMFILE). The caller falls back to live-process
        /// checks with deterministic lowest-PID tie-breaking.
        case unavailable
    }

    /// Startup action chosen for a lock acquisition outcome.
    enum LaunchDecision: Equatable {
        /// Exclusive lock descriptor acquired; keep it open for process life.
        case proceedWithLock(Int32)
        /// Benign lock unavailability with no legacy copy running and this
        /// process holding the lowest live PID among copies of this bundle.
        case proceedWithoutLock
        /// Another copy holds the lock or wins the lowest-PID tie-break.
        /// `targetPID` is set when tie-breaking picked a specific live peer.
        case handOff(targetPID: pid_t?)
        /// The legacy app is still running while the lock is unavailable;
        /// inform the user and exit instead of starting a second writer.
        case deferToLegacyApp
        /// Hostile lock state detected; fail closed and exit cleanly.
        case refuseUnsafe
    }

    /// Resolves a lock acquisition outcome into a deterministic startup action.
    /// Pure so `.unsafe`, `.unavailable` lowest-PID tie-breaking, and
    /// legacy-running deferral can be verified without spawning processes.
    static func decideLaunch(
        outcome: Outcome,
        ownPID: pid_t,
        liveBundlePIDs: [pid_t],
        legacyAppIsRunning: Bool = false
    ) -> LaunchDecision {
        switch outcome {
        case .acquired(let descriptor):
            return .proceedWithLock(descriptor)
        case .heldElsewhere:
            return .handOff(targetPID: nil)
        case .unsafe:
            return .refuseUnsafe
        case .unavailable:
            if legacyAppIsRunning {
                return .deferToLegacyApp
            }
            let peerPIDs = liveBundlePIDs.filter { $0 > 0 && $0 != ownPID }
            if let lowestPeer = peerPIDs.min(), lowestPeer < ownPID {
                return .handOff(targetPID: lowestPeer)
            }
            return .proceedWithoutLock
        }
    }

    /// Acquires a non-blocking exclusive lock (`LOCK_EX | LOCK_NB`) on a plain,
    /// single-link, owner-only file inside a verified non-symlink directory
    /// owned by the current effective user.
    ///
    /// Both the directory and lock file are opened with `O_NOFOLLOW | O_CLOEXEC`
    /// (and `O_NONBLOCK` on the lock file so a planted FIFO never blocks),
    /// retrying `EINTR`. Permissions are tightened via `fchmod` only after
    /// `flock` succeeds.
    static func acquire(in directory: URL, fileName: String = InstanceLock.fileName,
                        fileManager: FileManager = .default) -> Outcome {
        guard isValidLockFileName(fileName) else { return .unsafe }
        let dirResult = openVerifiedDirectoryForAcquire(directory, fileManager: fileManager)
        let dirFD: Int32
        switch dirResult {
        case .opened(let fd):
            dirFD = fd
        case .unsafe:
            return .unsafe
        case .unavailable:
            return .unavailable
        }
        defer { close(dirFD) }

        let descriptor = retryOnInterrupt {
            openat(dirFD, fileName, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, mode_t(0o600))
        }
        guard descriptor >= 0 else {
            return classifyLockOpenError(errno, dirFD: dirFD, fileName: fileName)
        }

        var info = stat()
        guard retryOnInterrupt({ fstat(descriptor, &info) }) == 0 else {
            close(descriptor)
            return .unavailable
        }
        guard (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(),
              info.st_nlink == 1 else {
            close(descriptor)
            return .unsafe
        }

        // Belt and braces: some file systems ignore O_CLOEXEC on openat.
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)

        guard retryOnInterrupt({ flock(descriptor, LOCK_EX | LOCK_NB) }) == 0 else {
            let err = errno
            close(descriptor)
            return err == EWOULDBLOCK ? .heldElsewhere : .unavailable
        }

        // A file an earlier build created readable by everyone is narrowed
        // only after exclusive ownership is established.
        if (info.st_mode & 0o077) != 0 {
            _ = retryOnInterrupt { fchmod(descriptor, 0o600) }
        }
        return .acquired(descriptor)
    }

    /// Whether a running copy holds the lock in `directory`, without creating
    /// the file or keeping it. A missing directory or missing lock file is
    /// free; any symlink, non-regular file, foreign owner, hardlink, or
    /// unexpected I/O error fails closed (`true`).
    ///
    /// Uses `LOCK_SH | LOCK_NB` so concurrent probes do not contend with one
    /// another while still detecting any active `LOCK_EX` holder (including
    /// another open file description in this process).
    static func isHeld(in directory: URL, fileName: String = InstanceLock.fileName) -> Bool {
        guard isValidLockFileName(fileName) else { return true }
        let parentCheck = checkParentDirectory(of: directory)
        switch parentCheck {
        case .valid, .missing:
            break
        case .unsafe, .unavailable:
            return true
        }

        let dirPath = normalizedPath(directory)
        let dirFD = retryOnInterrupt {
            open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard dirFD >= 0 else {
            return errno != ENOENT
        }
        defer { close(dirFD) }

        var dirInfo = stat()
        guard retryOnInterrupt({ fstat(dirFD, &dirInfo) }) == 0,
              (dirInfo.st_mode & S_IFMT) == S_IFDIR,
              dirInfo.st_uid == geteuid() else {
            return true
        }

        let descriptor = retryOnInterrupt {
            openat(dirFD, fileName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard descriptor >= 0 else {
            return errno != ENOENT
        }
        defer { close(descriptor) }

        var info = stat()
        guard retryOnInterrupt({ fstat(descriptor, &info) }) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(),
              info.st_nlink == 1 else {
            return true
        }

        guard retryOnInterrupt({ flock(descriptor, LOCK_SH | LOCK_NB) }) == 0 else {
            return true
        }
        _ = retryOnInterrupt { flock(descriptor, LOCK_UN) }
        return false
    }

    // MARK: - POSIX Helpers

    private enum ParentCheck {
        case valid
        case missing
        case unsafe
        case unavailable
    }

    private enum DirectoryOpenResult {
        case opened(Int32)
        case unsafe
        case unavailable
    }

    private static func isValidLockFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
    }

    /// Strips trailing slashes (preserving `"/"`) so `lstat` and
    /// `open(..., O_NOFOLLOW)` always inspect the final component itself
    /// rather than following a trailing-slash symlink.
    private static func normalizedPath(_ url: URL) -> String {
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private static func retryOnInterrupt(_ body: () -> Int32) -> Int32 {
        while true {
            let result = body()
            if result >= 0 || errno != EINTR {
                return result
            }
        }
    }

    private static func checkParentDirectory(of directory: URL) -> ParentCheck {
        let dirPath = normalizedPath(directory)
        guard dirPath != "/" else { return .valid }
        let parentPath = normalizedPath(directory.standardizedFileURL.deletingLastPathComponent())
        var info = stat()
        if retryOnInterrupt({ lstat(parentPath, &info) }) == 0 {
            return (info.st_mode & S_IFMT) == S_IFDIR ? .valid : .unsafe
        }
        let err = errno
        if err == ENOENT { return .missing }
        if err == ELOOP || err == ENOTDIR { return .unsafe }
        return .unavailable
    }

    private static func openVerifiedDirectoryForAcquire(_ directory: URL,
                                                        fileManager: FileManager) -> DirectoryOpenResult {
        switch checkParentDirectory(of: directory) {
        case .valid, .missing:
            break
        case .unsafe:
            return .unsafe
        case .unavailable:
            return .unavailable
        }

        let dirPath = normalizedPath(directory)
        var dirFD = retryOnInterrupt {
            open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        if dirFD < 0 {
            let openErr = errno
            if openErr == ELOOP || openErr == ENOTDIR {
                return .unsafe
            }
            guard openErr == ENOENT else {
                return .unavailable
            }
            // Confirm nothing (such as a dangling symlink) exists at `dirPath`
            // before asking FileManager to create the directory.
            var probe = stat()
            if retryOnInterrupt({ lstat(dirPath, &probe) }) == 0 {
                return .unsafe
            }
            let statErr = errno
            if statErr == ELOOP || statErr == ENOTDIR {
                return .unsafe
            }
            guard statErr == ENOENT else {
                return .unavailable
            }

            var createError: Error?
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                createError = error
            }

            dirFD = retryOnInterrupt {
                open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            if dirFD < 0 {
                let reopenErr = errno
                if reopenErr == ELOOP || reopenErr == ENOTDIR {
                    return .unsafe
                }
                if reopenErr == ENOENT, let createError,
                   let code = posixErrorCode(from: createError),
                   code == ELOOP || code == ENOTDIR {
                    return .unsafe
                }
                return .unavailable
            }
        }

        var dirInfo = stat()
        guard retryOnInterrupt({ fstat(dirFD, &dirInfo) }) == 0 else {
            close(dirFD)
            return .unavailable
        }
        guard (dirInfo.st_mode & S_IFMT) == S_IFDIR,
              dirInfo.st_uid == geteuid() else {
            close(dirFD)
            return .unsafe
        }
        return .opened(dirFD)
    }

    private static func classifyLockOpenError(_ err: Int32, dirFD: Int32, fileName: String) -> Outcome {
        switch err {
        case ELOOP, EISDIR, ENOTDIR, ENXIO, EOPNOTSUPP, ENODEV, EFTYPE:
            return .unsafe
        case EACCES, EPERM:
            var existing = stat()
            if retryOnInterrupt({ fstatat(dirFD, fileName, &existing, AT_SYMLINK_NOFOLLOW) }) == 0 {
                if (existing.st_mode & S_IFMT) != S_IFREG
                    || existing.st_uid != geteuid()
                    || existing.st_nlink != 1 {
                    return .unsafe
                }
            }
            return .unavailable
        default:
            return .unavailable
        }
    }

    private static func posixErrorCode(from error: Error) -> Int32? {
        var current: NSError? = error as NSError
        while let nsError = current {
            if nsError.domain == NSPOSIXErrorDomain {
                return Int32(nsError.code)
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }
}
