#if !MAS_BUILD
import Darwin
import Foundation
import SQLite3

/// Reads whether any turn in T3 Code's local run projection is working.
enum T3AgentPresenceReader {
    enum Reading: Equatable {
        case working, idle, unavailable
    }

    private struct Runtime: Decodable {
        let pid: Int32
        let startedAt: String
    }

    private static let maxRuntimeFileBytes = 16_384

    static func read(in directory: URL) -> Reading {
        guard JournalFile.isOwnedDirectory(at: directory) else { return .idle }
        let runtimeURL = directory.appendingPathComponent("server-runtime.json")
        guard let data = readBoundedRegularFile(at: runtimeURL, maxBytes: maxRuntimeFileBytes),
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

        return readTurn(in: directory.appendingPathComponent("statev2.sqlite"), serverStartedAt: started)
    }

    /// A current provider turn proves work. A queued run, an unresolved human
    /// request, a completed or superseded attempt, and a stale turn do not.
    static func readTurn(in database: URL,
                         serverStartedAt: Date,
                         deadlineNanoseconds: UInt64 = 500_000_000) -> Reading {
        let fileName = database.lastPathComponent
        guard !fileName.isEmpty, fileName != ".", fileName != "..", fileName != "/" else {
            return .unavailable
        }

        let parentPath = JournalFile.cleanPath(for: database.deletingLastPathComponent())
        var parentStat = stat()
        guard lstat(parentPath, &parentStat) == 0,
              (parentStat.st_mode & S_IFMT) == S_IFDIR,
              parentStat.st_uid == getuid() else {
            return .unavailable
        }

        var dirFD: Int32 = -1
        while true {
            dirFD = open(parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if dirFD < 0 && errno == EINTR { continue }
            break
        }
        guard dirFD >= 0 else { return .unavailable }
        defer { close(dirFD) }

        var fdStat = stat()
        guard fstat(dirFD, &fdStat) == 0,
              (fdStat.st_mode & S_IFMT) == S_IFDIR,
              fdStat.st_uid == getuid() else {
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
        var st = stat()
        guard lstat(dbPath, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == getuid() else {
            return .unavailable
        }

        var connection: OpaquePointer?
        let opened = sqlite3_open_v2(dbPath, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil)
        defer { sqlite3_close(connection) }
        guard opened == SQLITE_OK, let connection else { return .unavailable }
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
        var deadline = overflow ? UInt64.max : sum
        return withUnsafeMutablePointer(to: &deadline) { deadlinePtr in
            sqlite3_progress_handler(connection, 1_000, { rawContext -> Int32 in
                guard let rawContext else { return 0 }
                let limit = rawContext.assumingMemoryBound(to: UInt64.self).pointee
                return DispatchTime.now().uptimeNanoseconds >= limit ? 1 : 0
            }, deadlinePtr)
            defer { sqlite3_progress_handler(connection, 0, nil, nil) }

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

    private static func readBoundedRegularFile(at url: URL, maxBytes: Int) -> Data? {
        let path = JournalFile.cleanPath(for: url)
        var fd: Int32 = -1
        while true {
            fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 && errno == EINTR { continue }
            break
        }
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == getuid(),
              st.st_size >= 0,
              st.st_size <= off_t(maxBytes) else {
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
