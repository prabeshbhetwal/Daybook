#if !MAS_BUILD
import Darwin
import Foundation
import SQLite3

/// Reads whether any turn in T3 Code's local run projection is working.
enum T3AgentPresenceReader {
    enum Reading: Equatable {
        case working, idle, unavailable
    }

    /// Thread-safe cancellation handle that interrupts any active SQLite read
    /// promptly via `sqlite3_interrupt` without racing against `sqlite3_close`.
    final class ActiveReadHandle {
        private let lock = NSLock()
        private var connection: OpaquePointer?
        private var cancelled = false

        init() {}

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            if let connection {
                sqlite3_interrupt(connection)
            }
            lock.unlock()
        }

        fileprivate func attach(_ connection: OpaquePointer) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            self.connection = connection
            return true
        }

        fileprivate func detach() {
            lock.lock()
            connection = nil
            lock.unlock()
        }
    }

    private struct Runtime: Decodable {
        let pid: Int32
        let startedAt: String
    }

    private struct ProgressContext {
        let deadline: UInt64
        let handle: Unmanaged<ActiveReadHandle>?
    }

    private static let maxRuntimeFileBytes = 16_384

    static func read(in directory: URL, handle: ActiveReadHandle? = nil) -> Reading {
        if handle?.isCancelled == true { return .unavailable }
        guard let dirFD = try? JournalFile.openVerifiedDirectory(at: directory, createIfMissing: false) else {
            return .idle
        }
        defer { close(dirFD) }

        if handle?.isCancelled == true { return .unavailable }
        guard let data = readBoundedRegularFile(inDirFD: dirFD, fileName: "server-runtime.json", maxBytes: maxRuntimeFileBytes),
              let runtime = try? JSONDecoder().decode(Runtime.self, from: data), runtime.pid > 1,
              let started = AgentTimestampParser.parse(runtime.startedAt) else { return .idle }

        // A crash can leave both the runtime file and a "running" row behind.
        // Match the process birth time as well as its PID to reject reused PIDs.
        var process = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(runtime.pid, PROC_PIDTBSDINFO, 0, &process, size) == size,
              process.pbi_uid == getuid(), process.pbi_status != SZOMB else { return .idle }
        let birth = Double(process.pbi_start_tvsec) + Double(process.pbi_start_tvusec) / 1_000_000
        let born = Date(timeIntervalSince1970: birth)
        guard (-5..<300).contains(started.timeIntervalSince(born)) else { return .idle }

        return readTurn(
            inDirFD: dirFD,
            fileName: "statev2.sqlite",
            serverStartedAt: started,
            deadlineNanoseconds: 500_000_000,
            handle: handle)
    }

    /// A current provider turn proves work. A queued run, an unresolved human
    /// request, a completed or superseded attempt, and a stale turn do not.
    static func readTurn(in database: URL,
                         serverStartedAt: Date,
                         deadlineNanoseconds: UInt64 = 500_000_000,
                         handle: ActiveReadHandle? = nil) -> Reading {
        if handle?.isCancelled == true { return .unavailable }
        let fileName = database.lastPathComponent
        guard isValidLeafName(fileName) else { return .unavailable }
        guard let dirFD = try? JournalFile.openVerifiedDirectory(
            at: database.deletingLastPathComponent(),
            createIfMissing: false) else {
            return .unavailable
        }
        defer { close(dirFD) }
        return readTurn(
            inDirFD: dirFD,
            fileName: fileName,
            serverStartedAt: serverStartedAt,
            deadlineNanoseconds: deadlineNanoseconds,
            handle: handle)
    }

    private static func readTurn(inDirFD dirFD: Int32,
                                 fileName: String,
                                 serverStartedAt: Date,
                                 deadlineNanoseconds: UInt64,
                                 handle: ActiveReadHandle?) -> Reading {
        if handle?.isCancelled == true { return .unavailable }
        guard isValidLeafName(fileName) else { return .unavailable }

        var preStat = stat()
        guard fstatat(dirFD, fileName, &preStat, AT_SYMLINK_NOFOLLOW) == 0,
              (preStat.st_mode & S_IFMT) == S_IFREG,
              preStat.st_nlink == 1,
              preStat.st_uid == getuid() else {
            return .unavailable
        }
        guard validateOptionalSidecars(inDirFD: dirFD, fileName: fileName) else {
            return .unavailable
        }

        // Resolve the kernel-canonical path of the verified owned directory so
        // macOS system symlinks like /var -> /private/var do not trigger
        // SQLITE_CANTOPEN_SYMLINK while SQLITE_OPEN_NOFOLLOW still guards the leaf.
        var canonicalParentBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(dirFD, F_GETPATH, &canonicalParentBuffer) == 0 else {
            return .unavailable
        }
        let canonicalParent = String(cString: canonicalParentBuffer)
        guard !canonicalParent.isEmpty else { return .unavailable }

        let dbPath = canonicalParent == "/" ? "/\(fileName)" : "\(canonicalParent)/\(fileName)"
        if handle?.isCancelled == true { return .unavailable }

        var connection: OpaquePointer?
        let opened = sqlite3_open_v2(dbPath, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil)
        defer {
            handle?.detach()
            sqlite3_close(connection)
        }
        guard opened == SQLITE_OK, let connection else { return .unavailable }
        if let handle, !handle.attach(connection) {
            return .unavailable
        }

        // Immediately verify the opened database matches the pre-validated single-link
        // regular file anchored in `dirFD` before preparing or stepping any SQL.
        guard let openedFilename = sqlite3_db_filename(connection, "main") else {
            return .unavailable
        }
        var openedStat = stat()
        var postStat = stat()
        guard lstat(openedFilename, &openedStat) == 0,
              fstatat(dirFD, fileName, &postStat, AT_SYMLINK_NOFOLLOW) == 0,
              openedStat.st_dev == preStat.st_dev,
              openedStat.st_ino == preStat.st_ino,
              postStat.st_dev == preStat.st_dev,
              postStat.st_ino == preStat.st_ino,
              (openedStat.st_mode & S_IFMT) == S_IFREG,
              openedStat.st_nlink == 1,
              openedStat.st_uid == getuid() else {
            return .unavailable
        }
        guard validateOptionalSidecars(inDirFD: dirFD, fileName: fileName) else {
            return .unavailable
        }

        sqlite3_busy_timeout(connection, 250)

        let sql = """
            SELECT 1
            FROM orchestration_v2_projection_runs AS run
            JOIN orchestration_v2_projection_run_attempts AS attempt USING (run_id)
            JOIN orchestration_v2_projection_provider_turns AS turn
                ON turn.run_attempt_id = attempt.attempt_id
            WHERE run.status IN ('running', 'waiting')
                AND run.completed_at IS NULL
                AND attempt.status IN ('running', 'waiting')
                AND turn.status = 'running'
                AND turn.completed_at IS NULL
                AND julianday(turn.started_at) >= julianday(?)
                AND NOT EXISTS (
                    SELECT 1 FROM orchestration_v2_projection_runtime_requests AS request
                    WHERE request.provider_turn_id = turn.provider_turn_id
                        AND request.status = 'pending' AND request.resolved_at IS NULL
                )
            LIMIT 1
            """

        let (sum, overflow) = DispatchTime.now().uptimeNanoseconds.addingReportingOverflow(deadlineNanoseconds)
        let deadline = overflow ? UInt64.max : sum
        return withExtendedLifetime(handle) {
            var progressContext = ProgressContext(
                deadline: deadline,
                handle: handle.map(Unmanaged.passUnretained))
            return withUnsafeMutablePointer(to: &progressContext) { contextPtr in
                sqlite3_progress_handler(connection, 1_000, { rawContext -> Int32 in
                    guard let rawContext else { return 0 }
                    let ctx = rawContext.assumingMemoryBound(to: ProgressContext.self).pointee
                    if DispatchTime.now().uptimeNanoseconds >= ctx.deadline { return 1 }
                    if ctx.handle?.takeUnretainedValue().isCancelled == true { return 1 }
                    return 0
                }, contextPtr)
                defer { sqlite3_progress_handler(connection, 0, nil, nil) }

                if handle?.isCancelled == true { return .unavailable }
                return AgentTimestampParser.format(serverStartedAt).withCString { threshold in
                    var statement: OpaquePointer?
                    guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return .unavailable }
                    defer { sqlite3_finalize(statement) }
                    guard sqlite3_bind_text(statement, 1, threshold, -1, nil) == SQLITE_OK else { return .unavailable }
                    switch sqlite3_step(statement) {
                    case SQLITE_ROW: return .working
                    case SQLITE_DONE: return .idle
                    default: return .unavailable
                    }
                }
            }
        }
    }

    private static func validateOptionalSidecars(inDirFD dirFD: Int32, fileName: String) -> Bool {
        for suffix in ["-wal", "-shm"] {
            let sidecar = fileName + suffix
            var sideStat = stat()
            if fstatat(dirFD, sidecar, &sideStat, AT_SYMLINK_NOFOLLOW) == 0 {
                guard (sideStat.st_mode & S_IFMT) == S_IFREG,
                      sideStat.st_nlink == 1,
                      sideStat.st_uid == getuid() else {
                    return false
                }
            } else if errno != ENOENT {
                return false
            }
        }
        return true
    }

    private static func isValidLeafName(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.contains("/")
            && !name.contains("\u{0}")
    }

    private static func readBoundedRegularFile(inDirFD dirFD: Int32, fileName: String, maxBytes: Int) -> Data? {
        guard isValidLeafName(fileName) else { return nil }
        var fd: Int32 = -1
        while true {
            fd = openat(dirFD, fileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 && errno == EINTR { continue }
            break
        }
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_nlink == 1,
              st.st_uid == getuid(),
              st.st_size >= 0,
              st.st_size <= off_t(maxBytes) else {
            return nil
        }

        let currentFlags = fcntl(fd, F_GETFL)
        if currentFlags < 0 || fcntl(fd, F_SETFL, currentFlags & ~O_NONBLOCK) < 0 {
            return nil
        }

        let limit = maxBytes + 1
        var data = Data()
        data.reserveCapacity(min(Int(st.st_size), maxBytes))
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while data.count < limit {
            let toRead = min(buffer.count, limit - data.count)
            let count = buffer.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if count > 0 {
                data.append(buffer, count: count)
            } else if count == 0 {
                break
            } else {
                if errno == EINTR { continue }
                return nil
            }
        }
        guard data.count <= maxBytes else { return nil }
        return data
    }
}
#endif
