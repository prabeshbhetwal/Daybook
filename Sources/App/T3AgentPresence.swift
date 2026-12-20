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

    static func read(in directory: URL) -> Reading {
        let runtimeURL = directory.appendingPathComponent("server-runtime.json")
        guard let file = try? FileHandle(forReadingFrom: runtimeURL) else { return .idle }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 16_384),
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
    static func readTurn(in database: URL, serverStartedAt: Date) -> Reading {
        var connection: OpaquePointer?
        let opened = sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(connection) }
        guard opened == SQLITE_OK else { return .unavailable }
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
#endif
