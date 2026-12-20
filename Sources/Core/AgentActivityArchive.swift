import Darwin
import Foundation

enum AgentActivityArchiveError: Error {
    case invalidDirectory(String)
    case deletionFailed(failedDays: [String], underlying: Error)
}

/// Persists sanitized `AgentActivityInterval` records to daily JSONL files under
/// `<dataDir>/agent-activity/YYYY-MM-DD.jsonl` and prunes them in line with
/// Daybook's evidence retention window (`ActivityConstants.defaultBeatRetentionDays`).
///
/// Excluded from `DataBackup.clone` alongside `beats/`: operational evidence
/// expires and stays strictly local on this Mac with per-user file permissions.
/// Never stores raw hook payloads, prompts, commands, tool inputs/outputs,
/// transcripts, screenshots or credentials.
final class AgentActivityArchive {
    static let folderName = "agent-activity"

    private let directory: URL
    private let calendar: Calendar
    private var cache: [String: [AgentActivityInterval]] = [:]
    private var cachedDayNames: [String]?
    private(set) var revision = 0
    private(set) var lastPruneError: Error?

    init(directory: URL = SessionArchive.defaultDirectory.appendingPathComponent(AgentActivityArchive.folderName),
         calendar: Calendar = .current) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        self.directory = directory
        self.calendar = gregorian
    }

    /// True when at least one valid daily archive file exists on disk.
    var hasStoredDays: Bool { !dayNames().isEmpty }

    /// Appends one sanitized interval to its local-day JSONL file (`0700` dir, `0600` file).
    func append(_ interval: AgentActivityInterval) throws {
        try ensurePrivateDirectory()
        let name = dayName(for: interval.start)
        let url = fileURL(name)
        var day = loadDay(name) ?? []
        if day.contains(where: { $0.id == interval.id }) { return }

        let encoded = try JSONEncoder().encode(interval)
        try JournalFile(url: url).append(encoded, enforceMode: 0o600)

        day.append(interval)
        cache[name] = day
        if var names = cachedDayNames, !names.contains(name) {
            names.append(name)
            names.sort()
            cachedDayNames = names
        }
        revision += 1
    }

    /// Reads all sanitized intervals overlapping `interval`, ordered by start.
    func intervals(in bounds: DateInterval) -> [AgentActivityInterval] {
        let first = dayName(for: shifted(bounds.start, byDays: -2))
        let last = dayName(for: shifted(bounds.end, byDays: 2))
        var byID: [UUID: AgentActivityInterval] = [:]
        for name in dayNames() where name >= first && name <= last {
            for item in loadDay(name) ?? [] where item.start < bounds.end && item.end > bounds.start {
                byID[item.id] = item
            }
        }
        return byID.values.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// Removes day files older than `days` days before `now`, reporting any
    /// directory validation or deletion failures while preserving undeleted
    /// day entries in the cache so state honestly reflects what stays on disk.
    @discardableResult
    func pruneReportingErrors(olderThan days: Int = ActivityConstants.defaultBeatRetentionDays, now: Date) throws -> Int {
        let result = performPrune(olderThan: days, now: now)
        if let error = result.error {
            throw error
        }
        return result.removed
    }

    /// Removes day files older than `days` days before `now`.
    /// Records any failure in `lastPruneError` and returns the exact count of
    /// files removed even on partial failure.
    @discardableResult
    func prune(olderThan days: Int = ActivityConstants.defaultBeatRetentionDays, now: Date) -> Int {
        performPrune(olderThan: days, now: now).removed
    }

    /// Deletes all recorded agent activity files immediately (honouring user reset/clear).
    /// Retains any files whose deletion failed in `cachedDayNames` and `cache`
    /// and throws `AgentActivityArchiveError.deletionFailed`.
    @discardableResult
    func clearAll() throws -> Int {
        let dirPath = JournalFile.cleanPath(for: directory)
        var st = stat()
        if lstat(dirPath, &st) != 0 {
            let err = errno
            if err == ENOENT {
                cache.removeAll()
                cachedDayNames = nil
                return 0
            }
            throw JournalFile.POSIXFileError.systemError(operation: "lstat", path: dirPath, code: err)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else {
            throw AgentActivityArchiveError.invalidDirectory(dirPath)
        }

        let allNames = try readDayNamesFromValidatedDirectory(atPath: dirPath)
        var removed = 0
        var remainingNames: [String] = []
        var failedDays: [String] = []
        var firstError: Error?

        for name in allNames {
            do {
                try FileManager.default.removeItem(at: fileURL(name))
                cache[name] = nil
                removed += 1
            } catch {
                if Self.isNotFoundError(error) {
                    cache[name] = nil
                } else {
                    remainingNames.append(name)
                    failedDays.append(name)
                    if firstError == nil { firstError = error }
                }
            }
        }

        cachedDayNames = remainingNames.sorted()
        if removed > 0 {
            revision += 1
        }
        if let firstError {
            throw AgentActivityArchiveError.deletionFailed(failedDays: failedDays, underlying: firstError)
        }
        return removed
    }

    // MARK: - Helpers

    private func performPrune(olderThan days: Int, now: Date) -> (removed: Int, error: Error?) {
        let dirPath = JournalFile.cleanPath(for: directory)
        var st = stat()
        if lstat(dirPath, &st) != 0 {
            let err = errno
            if err == ENOENT {
                lastPruneError = nil
                return (0, nil)
            }
            let wrapped = JournalFile.POSIXFileError.systemError(operation: "lstat", path: dirPath, code: err)
            lastPruneError = wrapped
            return (0, wrapped)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else {
            let wrapped = AgentActivityArchiveError.invalidDirectory(dirPath)
            lastPruneError = wrapped
            return (0, wrapped)
        }

        let allNames: [String]
        do {
            allNames = try readDayNamesFromValidatedDirectory(atPath: dirPath)
        } catch {
            lastPruneError = error
            return (0, error)
        }

        let keepFrom = dayName(for: shifted(now, byDays: -max(1, days)))
        var removed = 0
        var remainingNames: [String] = []
        var failedDays: [String] = []
        var firstError: Error?

        for name in allNames {
            guard name < keepFrom else {
                remainingNames.append(name)
                continue
            }
            do {
                try FileManager.default.removeItem(at: fileURL(name))
                cache[name] = nil
                removed += 1
            } catch {
                if Self.isNotFoundError(error) {
                    cache[name] = nil
                } else {
                    remainingNames.append(name)
                    failedDays.append(name)
                    if firstError == nil { firstError = error }
                }
            }
        }

        cachedDayNames = remainingNames.sorted()
        if removed > 0 {
            revision += 1
        }
        if let firstError {
            let wrapped = AgentActivityArchiveError.deletionFailed(failedDays: failedDays, underlying: firstError)
            lastPruneError = wrapped
            return (removed, wrapped)
        }
        lastPruneError = nil
        return (removed, nil)
    }

    private func ensurePrivateDirectory() throws {
        try JournalFile.ensurePrivateDirectory(at: directory, mode: 0o700)
    }

    private func fileURL(_ name: String) -> URL {
        directory.appendingPathComponent("\(name).jsonl")
    }

    private func dayNames() -> [String] {
        guard JournalFile.isOwnedDirectory(at: directory) else { return [] }
        if let cachedDayNames { return cachedDayNames }
        let dirPath = JournalFile.cleanPath(for: directory)
        guard let names = try? readDayNamesFromValidatedDirectory(atPath: dirPath) else {
            return []
        }
        cachedDayNames = names
        return names
    }

    private func readDayNamesFromValidatedDirectory(atPath dirPath: String) throws -> [String] {
        let files = try FileManager.default.contentsOfDirectory(atPath: dirPath)
        return files.compactMap { file -> String? in
            guard file.hasSuffix(".jsonl") else { return nil }
            let name = String(file.dropLast(".jsonl".count))
            let parts = name.split(separator: "-", omittingEmptySubsequences: false)
            guard name.count == 10, parts.count == 3, parts.allSatisfy({ Int($0) != nil }) else { return nil }
            return name
        }.sorted()
    }

    private func dayName(for date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func shifted(_ date: Date, byDays days: Int) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    private func loadDay(_ name: String) -> [AgentActivityInterval]? {
        guard JournalFile.isOwnedDirectory(at: directory) else { return nil }
        if let cached = cache[name] { return cached }
        let url = fileURL(name)
        let journal = JournalFile(url: url)
        var items: [AgentActivityInterval] = []
        if let contents = journal.read() {
            let replay = journal.replay(AgentActivityInterval.self, from: contents)
            items = replay.changes
            if contents.lastWriteCut {
                let repaired = replay.skippedTornLine
                    ? journal.dropTornLine(from: contents.data)
                    : journal.endLastLine()
                if !repaired {
                    return nil
                }
            }
        } else {
            var st = stat()
            if lstat(JournalFile.cleanPath(for: url), &st) == 0 || errno != ENOENT {
                return nil
            }
        }
        cache[name] = items
        return items
    }

    private static func isNotFoundError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileNoSuchFile.rawValue {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT) {
            return true
        }
        return false
    }
}
