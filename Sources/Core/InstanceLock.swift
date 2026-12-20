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
        /// The file could not be opened, or is not a plain file (a link, a
        /// folder, a pipe). The caller checks for another running copy some
        /// other way before it starts.
        case unavailable
    }

    /// The lock file is opened without following a link, so a link planted at
    /// its name can neither be locked in its place nor be created through, and
    /// closed on exec, so a helper the app runs (`nettop`, `ps`) never inherits
    /// the lock and holds it past the app's own exit. Only its owner may read or
    /// write it.
    static func acquire(in directory: URL, fileName: String = InstanceLock.fileName,
                        fileManager: FileManager = .default) -> Outcome {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent(fileName).path
        let descriptor = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return .unavailable }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(descriptor)
            return .unavailable
        }
        // Belt and braces: some file systems ignore O_CLOEXEC on open.
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        // A file an earlier build created readable by everyone is narrowed.
        if info.st_uid == getuid(), info.st_mode & 0o077 != 0 { _ = fchmod(descriptor, 0o600) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let held = errno == EWOULDBLOCK
            close(descriptor)
            return held ? .heldElsewhere : .unavailable
        }
        return .acquired(descriptor)
    }

    /// Whether a running copy holds the lock in `directory`, without creating
    /// the file or keeping it. A folder with no lock file is free. A file that
    /// cannot be checked (a link, unreadable) counts as held, so launch leaves
    /// that folder where it is. Never call it on a lock this process holds:
    /// a second open of the same file is refused like another process's.
    static func isHeld(in directory: URL, fileName: String = InstanceLock.fileName) -> Bool {
        let path = directory.appendingPathComponent(fileName).path
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return errno != ENOENT }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return true }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return true }
        _ = flock(descriptor, LOCK_UN)
        return false
    }
}
