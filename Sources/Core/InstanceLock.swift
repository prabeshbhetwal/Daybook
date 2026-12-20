import CryptoKit
import Darwin
import Foundation

/// Trusted-anchor POSIX directory walker shared by `InstanceLock` and
/// `NameMigration`. Walks every path component starting from `/` using
/// `openat(..., O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)` so an intermediate
/// symlink at any depth is rejected rather than silently traversed.
enum TrustedDirectoryWalk {
    struct FileIdentity: Equatable {
        let dev: dev_t
        let ino: ino_t
    }

    enum OpenResult {
        case opened(Int32)
        case missing
        case unsafe
        case unavailable(Int32)
    }

    private enum StepResult {
        case opened(Int32, stat)
        case failed(Int32)
    }

    /// Parses a file URL into validated path components relative to `/`.
    /// Rejects non-file URLs, non-absolute paths, NUL bytes, and any `..`
    /// segment (which could hide or cross a symlink before verification).
    static func validatedComponents(for url: URL) -> [String]? {
        guard url.isFileURL else { return nil }
        let rawPath = url.path
        guard rawPath.hasPrefix("/") else { return nil }
        guard !rawPath.utf8.contains(0) else { return nil }
        var components: [String] = []
        for slice in rawPath.split(separator: "/", omittingEmptySubsequences: true) {
            let component = String(slice)
            if component == "." { continue }
            if component == ".." { return nil }
            components.append(component)
        }
        return components
    }

    /// Canonical key string for hashing a target directory path, normalizing
    /// macOS's three depth-1 system compatibility symlinks (`/var`, `/tmp`,
    /// `/etc`) to `/private/<name>` so both spellings produce the same key.
    static func canonicalKeyPath(for url: URL) -> String? {
        guard var components = validatedComponents(for: url) else { return nil }
        if let first = components.first, systemCompatibilityTarget(for: first) != nil {
            components.insert("private", at: 0)
        }
        return "/" + components.joined(separator: "/")
    }

    static func retryOnInterrupt(_ body: () -> Int32) -> Int32 {
        while true {
            let result = body()
            if result >= 0 || errno != EINTR {
                return result
            }
        }
    }

    static func openDirectory(
        at url: URL,
        createMissing: Bool,
        createMode: mode_t = 0o755,
        requireOwnerOnFinal: Bool = false,
        requirePrivateModeOnFinal: Bool = false
    ) -> OpenResult {
        guard let components = validatedComponents(for: url) else { return .unsafe }
        return openDirectory(
            components: components,
            createMissing: createMissing,
            createMode: createMode,
            requireOwnerOnFinal: requireOwnerOnFinal,
            requirePrivateModeOnFinal: requirePrivateModeOnFinal
        )
    }

    /// Opens the directory named by `components` by walking from `/` one
    /// component at a time. At depth 1 ONLY, macOS's standard system
    /// compatibility symlinks (`/var` -> `private/var`, `/tmp` -> `private/tmp`,
    /// `/etc` -> `private/etc`) are allowed only after verifying `fstatat`
    /// (`S_IFLNK`, root-owned) and `readlinkat` exact target match, then
    /// stepping cleanly into `private` -> `<name>` with `O_NOFOLLOW`.
    static func openDirectory(
        components: [String],
        createMissing: Bool,
        createMode: mode_t = 0o755,
        requireOwnerOnFinal: Bool = false,
        requirePrivateModeOnFinal: Bool = false
    ) -> OpenResult {
        var curFD: Int32
        var curInfo = stat()
        switch openRoot() {
        case .opened(let fd, let info):
            curFD = fd
            curInfo = info
        case .failed(let err):
            return .unavailable(err)
        }

        if components.isEmpty {
            if !validateFinalDirectory(curInfo,
                                       requireOwner: requireOwnerOnFinal,
                                       requirePrivateMode: requirePrivateModeOnFinal) {
                close(curFD)
                return .unsafe
            }
            return .opened(curFD)
        }

        for index in components.indices {
            let component = components[index]
            let isFinal = (index == components.count - 1)
            let allowSearchFallback = !isFinal

            switch openDirectoryStep(from: curFD, name: component, allowSearchFallback: allowSearchFallback) {
            case .opened(let nextFD, let nextInfo):
                close(curFD)
                curFD = nextFD
                curInfo = nextInfo

            case .failed(let err):
                // Depth-1 macOS compatibility symlinks (/var, /tmp, /etc).
                if index == 0,
                   (err == ELOOP || err == ENOTDIR),
                   let expectedTarget = systemCompatibilityTarget(for: component) {
                    switch stepThroughSystemCompatibilitySymlink(
                        rootFD: curFD,
                        name: component,
                        expectedTarget: expectedTarget,
                        allowSearchFallbackOnTarget: allowSearchFallback
                    ) {
                    case .opened(let targetFD, let targetInfo):
                        close(curFD)
                        curFD = targetFD
                        curInfo = targetInfo
                        continue
                    case .unsafe:
                        close(curFD)
                        return .unsafe
                    case .unavailable(let stepErr):
                        close(curFD)
                        return .unavailable(stepErr)
                    }
                }

                if err == ELOOP || err == ENOTDIR || err == EISDIR || err == EFTYPE {
                    close(curFD)
                    return .unsafe
                }

                if err == ENOENT {
                    guard createMissing else {
                        close(curFD)
                        return .missing
                    }
                    // Verify nothing (such as a symlink or non-directory) exists
                    // at this component before creating a directory.
                    var probe = stat()
                    if retryOnInterrupt({ fstatat(curFD, component, &probe, AT_SYMLINK_NOFOLLOW) }) == 0 {
                        close(curFD)
                        return .unsafe
                    }
                    let probeErr = errno
                    if probeErr == ELOOP || probeErr == ENOTDIR {
                        close(curFD)
                        return .unsafe
                    }
                    guard probeErr == ENOENT else {
                        close(curFD)
                        return .unavailable(probeErr)
                    }

                    if retryOnInterrupt({ mkdirat(curFD, component, createMode) }) != 0 {
                        let mkdirErr = errno
                        if mkdirErr == ELOOP || mkdirErr == ENOTDIR {
                            close(curFD)
                            return .unsafe
                        }
                        if mkdirErr != EEXIST {
                            close(curFD)
                            return .unavailable(mkdirErr)
                        }
                    }

                    switch openDirectoryStep(from: curFD, name: component, allowSearchFallback: allowSearchFallback) {
                    case .opened(let createdFD, let createdInfo):
                        close(curFD)
                        curFD = createdFD
                        curInfo = createdInfo
                    case .failed(let reopenErr):
                        close(curFD)
                        if reopenErr == ELOOP || reopenErr == ENOTDIR || reopenErr == EISDIR || reopenErr == EFTYPE {
                            return .unsafe
                        }
                        return .unavailable(reopenErr)
                    }
                    continue
                }

                // On EACCES/EPERM or other errors, still distinguish a hostile
                // non-directory entry (such as a 0o000 file or symlink).
                if err == EACCES || err == EPERM {
                    var existing = stat()
                    if retryOnInterrupt({ fstatat(curFD, component, &existing, AT_SYMLINK_NOFOLLOW) }) == 0,
                       (existing.st_mode & S_IFMT) != S_IFDIR {
                        close(curFD)
                        return .unsafe
                    }
                }
                close(curFD)
                return .unavailable(err)
            }
        }

        if !validateFinalDirectory(curInfo,
                                   requireOwner: requireOwnerOnFinal,
                                   requirePrivateMode: requirePrivateModeOnFinal) {
            close(curFD)
            return .unsafe
        }
        return .opened(curFD)
    }

    // MARK: - Private Walk Primitives

    private enum CompatStepResult {
        case opened(Int32, stat)
        case unsafe
        case unavailable(Int32)
    }

    private static func systemCompatibilityTarget(for component: String) -> String? {
        switch component {
        case "var": return "private/var"
        case "tmp": return "private/tmp"
        case "etc": return "private/etc"
        default: return nil
        }
    }

    private static func validateFinalDirectory(
        _ info: stat,
        requireOwner: Bool,
        requirePrivateMode: Bool
    ) -> Bool {
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return false }
        if requireOwner && info.st_uid != geteuid() { return false }
        if requirePrivateMode && (info.st_mode & 0o077) != 0 { return false }
        return true
    }

    private static func openRoot() -> StepResult {
        var fd = retryOnInterrupt { open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC) }
        if fd < 0 && (errno == EACCES || errno == EPERM) {
            fd = retryOnInterrupt { open("/", O_SEARCH | O_DIRECTORY | O_CLOEXEC) }
        }
        guard fd >= 0 else { return .failed(errno) }
        var info = stat()
        guard retryOnInterrupt({ fstat(fd, &info) }) == 0 else {
            let err = errno
            close(fd)
            return .failed(err)
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            close(fd)
            return .failed(ENOTDIR)
        }
        return .opened(fd, info)
    }

    private static func openDirectoryStep(
        from parentFD: Int32,
        name: String,
        allowSearchFallback: Bool
    ) -> StepResult {
        var fd = retryOnInterrupt {
            openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        if fd < 0 && allowSearchFallback && (errno == EACCES || errno == EPERM) {
            fd = retryOnInterrupt {
                openat(parentFD, name, O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
        }
        guard fd >= 0 else { return .failed(errno) }
        var info = stat()
        guard retryOnInterrupt({ fstat(fd, &info) }) == 0 else {
            let err = errno
            close(fd)
            return .failed(err)
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            close(fd)
            return .failed(ENOTDIR)
        }
        return .opened(fd, info)
    }

    private static func stepThroughSystemCompatibilitySymlink(
        rootFD: Int32,
        name: String,
        expectedTarget: String,
        allowSearchFallbackOnTarget: Bool
    ) -> CompatStepResult {
        var linkInfo = stat()
        guard retryOnInterrupt({ fstatat(rootFD, name, &linkInfo, AT_SYMLINK_NOFOLLOW) }) == 0 else {
            let err = errno
            return (err == ELOOP || err == ENOTDIR) ? .unsafe : .unavailable(err)
        }
        guard (linkInfo.st_mode & S_IFMT) == S_IFLNK, linkInfo.st_uid == 0 else {
            return .unsafe
        }

        // Fixed buffer larger than any valid target ("private/var" is 11 bytes);
        // strict length equality prevents truncation matching.
        var buffer = [CChar](repeating: 0, count: 64)
        let length = readlinkat(rootFD, name, &buffer, buffer.count)
        let expectedBytes = Array(expectedTarget.utf8)
        guard length == expectedBytes.count else {
            return length < 0 && errno != EINVAL && errno != ELOOP && errno != ENOTDIR
                ? .unavailable(errno)
                : .unsafe
        }
        for i in 0..<expectedBytes.count {
            if UInt8(bitPattern: buffer[i]) != expectedBytes[i] {
                return .unsafe
            }
        }

        let privateFD: Int32
        switch openDirectoryStep(from: rootFD, name: "private", allowSearchFallback: true) {
        case .opened(let fd, let privateInfo):
            guard (privateInfo.st_mode & S_IFMT) == S_IFDIR, privateInfo.st_uid == 0 else {
                close(fd)
                return .unsafe
            }
            privateFD = fd
        case .failed(let err):
            if err == ELOOP || err == ENOTDIR || err == EISDIR || err == EFTYPE {
                return .unsafe
            }
            return .unavailable(err)
        }
        defer { close(privateFD) }

        switch openDirectoryStep(from: privateFD, name: name, allowSearchFallback: allowSearchFallbackOnTarget) {
        case .opened(let targetFD, let targetInfo):
            guard (targetInfo.st_mode & S_IFMT) == S_IFDIR, targetInfo.st_uid == 0 else {
                close(targetFD)
                return .unsafe
            }
            return .opened(targetFD, targetInfo)
        case .failed(let err):
            if err == ELOOP || err == ENOTDIR || err == EISDIR || err == EFTYPE {
                return .unsafe
            }
            return .unavailable(err)
        }
    }
}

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
    /// Window (seconds) within which two copies are treated as simultaneous
    /// startup contenders rather than an established incumbent and a newcomer.
    static let defaultSimultaneousWindow: TimeInterval = 2.0

    /// Default parent root under which the user-private (`0o700`) fallback lock
    /// directory (`daybook-locks-<uid>`) is created when a primary lock path is
    /// benignly unavailable.
    static var defaultFallbackRoot: URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }

    /// Verified user-private (`0o700`) directory under `fallbackRoot` holding
    /// deterministic fallback lock files for the current effective user.
    static func fallbackLockDirectory(under fallbackRoot: URL = defaultFallbackRoot) -> URL {
        fallbackRoot.appendingPathComponent("daybook-locks-\(geteuid())", isDirectory: true)
    }

    /// Deterministic fallback lock filename keyed by SHA-256 of the normalized
    /// primary directory path and lock filename so two processes targeting the
    /// same primary lock collide on the exact same fallback lock file.
    static func fallbackFileName(forPrimaryDirectory directory: URL,
                                 fileName: String = InstanceLock.fileName) -> String? {
        guard isValidLockFileName(fileName),
              let canonicalPath = TrustedDirectoryWalk.canonicalKeyPath(for: directory) else {
            return nil
        }
        var payload = Data(canonicalPath.utf8)
        payload.append(0)
        payload.append(contentsOf: fileName.utf8)
        let digest = SHA256.hash(data: payload)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return ".daybook-fallback-\(hex).lock"
    }

    /// Live peer process sharing this bundle identifier, paired with its kernel
    /// start timestamp (seconds since 1970) or `nil` if unknown.
    struct LivePeer: Equatable {
        let pid: pid_t
        /// Process start timestamp (seconds since 1970); `nil` if unknown.
        let startTime: TimeInterval?
    }

    enum Outcome: Equatable {
        /// Exclusive lock acquired on the primary target; keep open for process life.
        case acquired(Int32)
        /// Exclusive lock acquired on the user-private fallback lock while the
        /// primary target was benignly unavailable; keep open for process life.
        case acquiredFallback(Int32)
        case heldElsewhere
        /// Hostile or unexpected filesystem state (a symlink anywhere along the
        /// path, non-directory parent, non-regular lock file such as a
        /// directory/FIFO/socket, foreign owner, hardlink, or non-private
        /// fallback lock directory). The caller must fail closed.
        case unsafe
        /// Benign I/O failure preventing lock creation/opening (e.g. EACCES,
        /// EROFS, ENOSPC, EMFILE).
        case unavailable

        var acquiredDescriptor: Int32? {
            switch self {
            case .acquired(let fd), .acquiredFallback(let fd):
                return fd
            case .heldElsewhere, .unsafe, .unavailable:
                return nil
            }
        }
    }

    /// Startup action chosen for a lock acquisition outcome.
    enum LaunchDecision: Equatable {
        /// Exclusive lock descriptor acquired (primary or fallback); keep open
        /// for the life of the process.
        case proceedWithLock(Int32)
        /// Another copy holds the lock, is an established incumbent, or wins
        /// the simultaneous startup tie-break. The caller must close any
        /// acquired descriptor before exiting.
        case handOff(targetPID: pid_t?)
        /// The legacy app is still running while the lock is unavailable;
        /// inform the user and exit instead of starting a second writer.
        case deferToLegacyApp
        /// Hostile lock state detected; fail closed and exit cleanly.
        case refuseUnsafe
        /// Neither primary nor fallback lock could be acquired; fail closed
        /// rather than starting an unguarded writer.
        case refuseUnavailable
    }

    /// Resolves a lock acquisition outcome into a deterministic startup action.
    ///
    /// Peers whose start time is unknown (`nil`), when `selfStartTime` is
    /// unknown (`nil`), or that started strictly earlier than
    /// `selfStartTime - simultaneousWindow` count as **established incumbents**.
    /// Remaining peers are **simultaneous startup contenders**.
    ///
    /// - On `.acquired(fd)`: an established incumbent forces `.handOff` (the
    ///   caller must close `fd`) so a recovered lock never admits a second
    ///   writer beside a running incumbent; simultaneous contenders do not
    ///   override a kernel-acquired primary exclusive lock.
    /// - On `.acquiredFallback(fd)`: both established incumbents and lower-PID
    ///   simultaneous contenders force `.handOff` (the caller must close `fd`).
    /// - On `.unavailable`: never allows unguarded startup; defers to a running
    ///   legacy app, hands off to an incumbent or lower-PID contender, or fails
    ///   closed with `.refuseUnavailable`.
    static func decideLaunch(
        outcome: Outcome,
        ownPID: pid_t,
        selfStartTime: TimeInterval?,
        livePeers: [LivePeer],
        simultaneousWindow: TimeInterval = defaultSimultaneousWindow,
        legacyAppIsRunning: Bool = false
    ) -> LaunchDecision {
        let validSelfStart = selfStartTime.flatMap { $0.isFinite ? $0 : nil }
        let window = simultaneousWindow.isFinite ? max(0, simultaneousWindow) : defaultSimultaneousWindow
        let peers = livePeers.filter { $0.pid > 0 && $0.pid != ownPID }

        var incumbents: [LivePeer] = []
        var simultaneous: [LivePeer] = []
        for peer in peers {
            let peerStart = peer.startTime.flatMap { $0.isFinite ? $0 : nil }
            if let peerStart, let selfStart = validSelfStart {
                if peerStart < selfStart - window {
                    incumbents.append(LivePeer(pid: peer.pid, startTime: peerStart))
                } else {
                    simultaneous.append(LivePeer(pid: peer.pid, startTime: peerStart))
                }
            } else {
                // Fail closed: unknown start time counts as an established incumbent.
                incumbents.append(LivePeer(pid: peer.pid, startTime: peerStart))
            }
        }

        let earliestIncumbent = incumbents.min { lhs, rhs in
            switch (lhs.startTime, rhs.startTime) {
            case let (a?, b?) where a != b:
                return a < b
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return lhs.pid < rhs.pid
            }
        }

        let lowerSimultaneousPeer = simultaneous
            .filter { $0.pid < ownPID }
            .min { $0.pid < $1.pid }

        switch outcome {
        case .acquired(let descriptor):
            if let incumbent = earliestIncumbent {
                return .handOff(targetPID: incumbent.pid)
            }
            return .proceedWithLock(descriptor)

        case .acquiredFallback(let descriptor):
            if let incumbent = earliestIncumbent {
                return .handOff(targetPID: incumbent.pid)
            }
            if let lowerContender = lowerSimultaneousPeer {
                return .handOff(targetPID: lowerContender.pid)
            }
            return .proceedWithLock(descriptor)

        case .heldElsewhere:
            return .handOff(targetPID: nil)

        case .unsafe:
            return .refuseUnsafe

        case .unavailable:
            if legacyAppIsRunning {
                return .deferToLegacyApp
            }
            if let incumbent = earliestIncumbent {
                return .handOff(targetPID: incumbent.pid)
            }
            if let lowerContender = lowerSimultaneousPeer {
                return .handOff(targetPID: lowerContender.pid)
            }
            return .refuseUnavailable
        }
    }

    /// Acquires a non-blocking exclusive lock (`LOCK_EX | LOCK_NB`) on a plain,
    /// single-link, owner-only file inside a verified directory walked from `/`
    /// with `O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC` and owned by the current
    /// effective user.
    ///
    /// Both the directory walk and lock file open avoid following symlinks
    /// (with `O_NONBLOCK` on the lock file so a planted FIFO never blocks),
    /// retrying `EINTR`. Missing directories are created descriptor-relative via
    /// `mkdirat`, and permissions are tightened via `fchmod` only after `flock`
    /// succeeds.
    static func acquire(in directory: URL, fileName: String = InstanceLock.fileName,
                        fileManager: FileManager = .default) -> Outcome {
        _ = fileManager
        return acquireInternal(
            in: directory,
            fileName: fileName,
            createMode: 0o755,
            requirePrivateModeOnFinal: false
        )
    }

    /// Acquires an authoritative kernel exclusive lock for `(primaryDirectory, fileName)`,
    /// falling back to a deterministic SHA-256-keyed lock inside a verified
    /// user-private (`0o700`) directory under `fallbackRoot` only when the
    /// primary target returns benign `.unavailable`.
    ///
    /// Enforces cross-lock coherence in both directions:
    /// - If primary acquisition succeeds while the matching fallback lock is
    ///   held (e.g. primary recovered after an earlier copy started on fallback),
    ///   closes the primary descriptor and returns `.heldElsewhere`.
    /// - If fallback acquisition succeeds while the primary lock is held (e.g.
    ///   primary became read-only after an earlier copy acquired it), closes
    ///   the fallback descriptor and returns `.heldElsewhere`.
    static func acquireAuthoritative(
        in primaryDirectory: URL,
        fileName: String = InstanceLock.fileName,
        fallbackRoot: URL = defaultFallbackRoot,
        fileManager: FileManager = .default
    ) -> Outcome {
        _ = fileManager
        guard let fallbackName = fallbackFileName(forPrimaryDirectory: primaryDirectory, fileName: fileName) else {
            return .unsafe
        }
        let fallbackDir = fallbackLockDirectory(under: fallbackRoot)

        let primaryOutcome = acquireInternal(
            in: primaryDirectory,
            fileName: fileName,
            createMode: 0o755,
            requirePrivateModeOnFinal: false
        )

        switch primaryOutcome {
        case .acquired(let primaryFD):
            switch probeLock(in: fallbackDir, fileName: fallbackName, requirePrivateModeOnFinal: true) {
            case .free:
                return .acquired(primaryFD)
            case .held:
                close(primaryFD)
                return .heldElsewhere
            case .unsafe:
                close(primaryFD)
                return .unsafe
            case .unavailable:
                close(primaryFD)
                return .unavailable
            }

        case .acquiredFallback(let fd):
            return .acquiredFallback(fd)

        case .heldElsewhere:
            return .heldElsewhere

        case .unsafe:
            return .unsafe

        case .unavailable:
            let fallbackOutcome = acquireInternal(
                in: fallbackDir,
                fileName: fallbackName,
                createMode: 0o700,
                requirePrivateModeOnFinal: true
            )
            switch fallbackOutcome {
            case .acquired(let fallbackFD), .acquiredFallback(let fallbackFD):
                switch probeLock(in: primaryDirectory, fileName: fileName, requirePrivateModeOnFinal: false) {
                case .free, .unavailable:
                    return .acquiredFallback(fallbackFD)
                case .held:
                    close(fallbackFD)
                    return .heldElsewhere
                case .unsafe:
                    close(fallbackFD)
                    return .unsafe
                }
            case .heldElsewhere:
                return .heldElsewhere
            case .unsafe:
                return .unsafe
            case .unavailable:
                return .unavailable
            }
        }
    }

    /// Whether a running copy holds the lock in `directory`, without creating
    /// the file or keeping it. A missing directory or missing lock file along a
    /// verified non-symlink path is free; any symlink anywhere along the path,
    /// non-regular file, foreign owner, hardlink, or unexpected I/O error fails
    /// closed (`true`).
    ///
    /// Uses `LOCK_SH | LOCK_NB` so concurrent probes do not contend with one
    /// another while still detecting any active `LOCK_EX` holder (including
    /// another open file description in this process).
    static func isHeld(in directory: URL, fileName: String = InstanceLock.fileName) -> Bool {
        probeLock(in: directory, fileName: fileName, requirePrivateModeOnFinal: false) != .free
    }

    /// Descriptor-relative lock probe anchored at an already-verified parent
    /// directory descriptor (`parentFD`), optionally confirming that the opened
    /// directory still matches `expectedIdentity`.
    static func isHeld(
        inParentFD parentFD: Int32,
        directoryName: String,
        expectedIdentity: TrustedDirectoryWalk.FileIdentity? = nil,
        fileName: String = InstanceLock.fileName
    ) -> Bool {
        guard isValidLockFileName(directoryName), isValidLockFileName(fileName) else { return true }
        let dirFD = TrustedDirectoryWalk.retryOnInterrupt {
            openat(parentFD, directoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard dirFD >= 0 else {
            return errno != ENOENT
        }
        defer { close(dirFD) }

        var dirInfo = stat()
        guard TrustedDirectoryWalk.retryOnInterrupt({ fstat(dirFD, &dirInfo) }) == 0,
              (dirInfo.st_mode & S_IFMT) == S_IFDIR,
              dirInfo.st_uid == geteuid() else {
            return true
        }
        if let expectedIdentity,
           (dirInfo.st_dev != expectedIdentity.dev || dirInfo.st_ino != expectedIdentity.ino) {
            return true
        }
        return probeLock(inDirectoryFD: dirFD, fileName: fileName) != .free
    }

    /// Whether the deterministic fallback lock for `(primaryDirectory, fileName)`
    /// is currently held (or unreadable/unsafe) under `fallbackRoot`.
    static func isFallbackHeld(
        for primaryDirectory: URL,
        fileName: String = InstanceLock.fileName,
        fallbackRoot: URL = defaultFallbackRoot
    ) -> Bool {
        guard let fallbackName = fallbackFileName(forPrimaryDirectory: primaryDirectory, fileName: fileName) else {
            return true
        }
        let fallbackDir = fallbackLockDirectory(under: fallbackRoot)
        return probeLock(in: fallbackDir, fileName: fallbackName, requirePrivateModeOnFinal: true) != .free
    }

    // MARK: - POSIX Helpers

    private enum LockProbeResult {
        case free
        case held
        case unsafe
        case unavailable
    }

    private static func isValidLockFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    private static func acquireInternal(
        in directory: URL,
        fileName: String,
        createMode: mode_t,
        requirePrivateModeOnFinal: Bool
    ) -> Outcome {
        guard isValidLockFileName(fileName) else { return .unsafe }
        let dirFD: Int32
        switch TrustedDirectoryWalk.openDirectory(
            at: directory,
            createMissing: true,
            createMode: createMode,
            requireOwnerOnFinal: true,
            requirePrivateModeOnFinal: requirePrivateModeOnFinal
        ) {
        case .opened(let fd):
            dirFD = fd
        case .missing:
            return .unavailable
        case .unsafe:
            return .unsafe
        case .unavailable:
            return .unavailable
        }
        defer { close(dirFD) }

        let descriptor = TrustedDirectoryWalk.retryOnInterrupt {
            openat(dirFD, fileName, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, mode_t(0o600))
        }
        guard descriptor >= 0 else {
            return classifyLockOpenError(errno, dirFD: dirFD, fileName: fileName)
        }

        var info = stat()
        guard TrustedDirectoryWalk.retryOnInterrupt({ fstat(descriptor, &info) }) == 0 else {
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

        guard TrustedDirectoryWalk.retryOnInterrupt({ flock(descriptor, LOCK_EX | LOCK_NB) }) == 0 else {
            let err = errno
            close(descriptor)
            return err == EWOULDBLOCK ? .heldElsewhere : .unavailable
        }

        // A file an earlier build created readable by everyone is narrowed
        // only after exclusive ownership is established.
        if (info.st_mode & 0o077) != 0 {
            _ = TrustedDirectoryWalk.retryOnInterrupt { fchmod(descriptor, 0o600) }
        }
        return .acquired(descriptor)
    }

    private static func probeLock(
        in directory: URL,
        fileName: String,
        requirePrivateModeOnFinal: Bool
    ) -> LockProbeResult {
        guard isValidLockFileName(fileName) else { return .unsafe }
        switch TrustedDirectoryWalk.openDirectory(
            at: directory,
            createMissing: false,
            requireOwnerOnFinal: true,
            requirePrivateModeOnFinal: requirePrivateModeOnFinal
        ) {
        case .missing:
            return .free
        case .unsafe:
            return .unsafe
        case .unavailable:
            return .unavailable
        case .opened(let dirFD):
            defer { close(dirFD) }
            return probeLock(inDirectoryFD: dirFD, fileName: fileName)
        }
    }

    private static func probeLock(inDirectoryFD dirFD: Int32, fileName: String) -> LockProbeResult {
        let descriptor = TrustedDirectoryWalk.retryOnInterrupt {
            openat(dirFD, fileName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard descriptor >= 0 else {
            let err = errno
            if err == ENOENT { return .free }
            switch classifyLockOpenError(err, dirFD: dirFD, fileName: fileName) {
            case .unsafe: return .unsafe
            default: return .unavailable
            }
        }
        defer { close(descriptor) }

        var info = stat()
        guard TrustedDirectoryWalk.retryOnInterrupt({ fstat(descriptor, &info) }) == 0 else {
            return .unavailable
        }
        guard (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(),
              info.st_nlink == 1 else {
            return .unsafe
        }

        guard TrustedDirectoryWalk.retryOnInterrupt({ flock(descriptor, LOCK_SH | LOCK_NB) }) == 0 else {
            return errno == EWOULDBLOCK ? .held : .unavailable
        }
        _ = TrustedDirectoryWalk.retryOnInterrupt { flock(descriptor, LOCK_UN) }
        return .free
    }

    private static func classifyLockOpenError(_ err: Int32, dirFD: Int32, fileName: String) -> Outcome {
        switch err {
        case ELOOP, EISDIR, ENOTDIR, ENXIO, EOPNOTSUPP, ENODEV, EFTYPE:
            return .unsafe
        case EACCES, EPERM:
            var existing = stat()
            if TrustedDirectoryWalk.retryOnInterrupt({ fstatat(dirFD, fileName, &existing, AT_SYMLINK_NOFOLLOW) }) == 0 {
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
}
