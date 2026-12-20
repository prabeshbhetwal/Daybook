#if !MAS_BUILD
import Darwin
import Foundation
import SQLite3

/// Reads a single bit from T3 Code's local run projection. No messages,
/// workspace names, credentials, or individual run IDs leave the query.
enum T3AgentPresenceReader {
    private struct Runtime: Decodable {
        let pid: Int32
        let startedAt: String
    }

    static func isWorking(in directory: URL) -> Bool {
        let runtimeURL = directory.appendingPathComponent("server-runtime.json")
        guard let file = try? FileHandle(forReadingFrom: runtimeURL) else { return false }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 16_384),
              let runtime = try? JSONDecoder().decode(Runtime.self, from: data), runtime.pid > 1,
              let started = AgentTimestampParser.parse(runtime.startedAt) else { return false }

        // A crash can leave both the runtime file and a "running" row behind.
        // Match the process birth time as well as its PID to reject reused PIDs.
        var process = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(runtime.pid, PROC_PIDTBSDINFO, 0, &process, size) == size,
              process.pbi_uid == getuid() else { return false }
        let born = Date(timeIntervalSince1970: Double(process.pbi_start_tvsec))
        guard (0..<60).contains(started.timeIntervalSince(born)) else { return false }

        return hasRunningTurn(in: directory.appendingPathComponent("statev2.sqlite"),
                              serverStartedAt: runtime.startedAt)
    }

    /// A current provider turn proves work. A queued run, an unresolved human
    /// request, a completed or superseded attempt, and a stale turn do not.
    static func hasRunningTurn(in database: URL, serverStartedAt: String) -> Bool {
        var connection: OpaquePointer?
        let opened = sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(connection) }
        guard opened == SQLITE_OK else { return false }

        let sql = """
            SELECT 1
            FROM orchestration_v2_projection_runs AS run
            JOIN orchestration_v2_projection_run_attempts AS attempt USING (run_id)
            JOIN orchestration_v2_projection_provider_turns AS turn
                ON turn.run_attempt_id = attempt.attempt_id
            WHERE run.status IN ('queued', 'preparing', 'starting', 'running', 'waiting')
                AND run.status IN ('running', 'waiting')
                AND run.completed_at IS NULL
                AND attempt.status IN ('running', 'waiting')
                AND turn.status = 'running'
                AND turn.completed_at IS NULL
                AND turn.started_at >= ?
                AND NOT EXISTS (
                    SELECT 1 FROM orchestration_v2_projection_runtime_requests AS request
                    WHERE request.provider_turn_id = turn.provider_turn_id
                        AND request.status = 'pending' AND request.resolved_at IS NULL
                )
            LIMIT 1
            """
        return serverStartedAt.withCString { threshold in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(statement) }
            return sqlite3_bind_text(statement, 1, threshold, -1, nil) == SQLITE_OK
                && sqlite3_step(statement) == SQLITE_ROW
        }
    }
}
#endif
