import Darwin
import Foundation

enum AgentActivityArchiveError: Error {
    case invalidDirectory(String)
    case unexpectedEntry(String)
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

    struct PruneOutcome: CustomStringConvertible {
        let removed: Int
        let failedDays: [String]
        let error: Error?

        var succeeded: Bool { error == nil }
        var description: String { "\(removed)" }

        static func == (lhs: PruneOutcome, rhs: Int) -> Bool {
            lhs.removed == rhs && lhs.error == nil
        }

        static func == (lhs: Int, rhs: PruneOutcome) -> Bool {
            rhs == lhs
        }
    }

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
    /// directory validation, unexpected-entry, or unlink failure while preserving
    /// undeleted day entries in the cache so state honestly reflects disk.
    func prune(olderThan days: Int = ActivityConstants.defaultBeatRetentionDays, now: Date) -> PruneOutcome {
        let dirFD: Int32
        do {
            dirFD = try JournalFile.openVerifiedDirectory(at: directory, createIfMissing: false)
        } catch JournalFile.POSIXFileError.systemError(_, _, let code) where code == ENOENT {
            lastPruneError = nil
            return PruneOutcome(removed: 0, failedDays: [], error: nil)
        } catch JournalFile.POSIXFileError.invalidDirectory(let path) {
            let wrapped = AgentActivityArchiveError.invalidDirectory(path)
            lastPruneError = wrapped
            return PruneOutcome(removed: 0, failedDays: [], error: wrapped)
        } catch {
            lastPruneError = error
            return PruneOutcome(removed: 0, failedDays: [], error: error)
        }
        defer { close(dirFD) }

        let allNames: [String]
        do {
            allNames = try readDayNames(fromDirFD: dirFD)
        } catch {
            lastPruneError = error
            return PruneOutcome(removed: 0, failedDays: [], error: error)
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
            switch unlinkVerifiedDayFile(named: "\(name).jsonl", inDirFD: dirFD) {
            case .removed:
                cache[name] = nil
                removed += 1
            case .alreadyMissing:
                cache[name] = nil
            case .failed(let error):
                remainingNames.append(name)
                failedDays.append(name)
                if firstError == nil { firstError = error }
            }
        }

        cachedDayNames = remainingNames.sorted()
        if removed > 0 {
            revision += 1
        }
        if let firstError {
            let wrapped = AgentActivityArchiveError.deletionFailed(failedDays: failedDays, underlying: firstError)
            lastPruneError = wrapped
            return PruneOutcome(removed: removed, failedDays: failedDays, error: wrapped)
        }
        lastPruneError = nil
        return PruneOutcome(removed: removed, failedDays: [], error: nil)
    }

    /// Deletes all recorded agent activity files immediately (honouring user reset/clear).
    /// Retains any files whose deletion failed in `cachedDayNames` and `cache`
    /// and throws `AgentActivityArchiveError.deletionFailed`.
    @discardableResult
    func clearAll() throws -> Int {
        let dirFD: Int32
        do {
            dirFD = try JournalFile.openVerifiedDirectory(at: directory, createIfMissing: false)
        } catch JournalFile.POSIXFileError.systemError(_, _, let code) where code == ENOENT {
            cache.removeAll()
            cachedDayNames = nil
            return 0
        } catch JournalFile.POSIXFileError.invalidDirectory(let path) {
            throw AgentActivityArchiveError.invalidDirectory(path)
        }
        defer { close(dirFD) }

        let allNames = try readDayNames(fromDirFD: dirFD)
        var removed = 0
        var remainingNames: [String] = []
        var failedDays: [String] = []
        var firstError: Error?

        for name in allNames {
            switch unlinkVerifiedDayFile(named: "\(name).jsonl", inDirFD: dirFD) {
            case .removed:
                cache[name] = nil
                removed += 1
            case .alreadyMissing:
                cache[name] = nil
            case .failed(let error):
                remainingNames.append(name)
                failedDays.append(name)
                if firstError == nil { firstError = error }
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

    private enum UnlinkResult {
        case removed
        case alreadyMissing
        case failed(Error)
    }

    private func unlinkVerifiedDayFile(named entryName: String, inDirFD dirFD: Int32) -> UnlinkResult {
        var st = stat()
        if fstatat(dirFD, entryName, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            let err = errno
            if err == ENOENT { return .alreadyMissing }
            return .failed(JournalFile.POSIXFileError.systemError(operation: "fstatat", path: entryName, code: err))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG, st.st_nlink == 1, st.st_uid == geteuid() else {
            return .failed(AgentActivityArchiveError.unexpectedEntry(entryName))
        }
        if unlinkat(dirFD, entryName, 0) == 0 {
            return .removed
        }
        let err = errno
        if err == ENOENT { return .alreadyMissing }
        return .failed(JournalFile.POSIXFileError.systemError(operation: "unlinkat", path: entryName, code: err))
    }

    private func ensurePrivateDirectory() throws {
        try JournalFile.ensurePrivateDirectory(at: directory, mode: 0o700)
    }

    private func fileURL(_ name: String) -> URL {
        directory.appendingPathComponent("\(name).jsonl")
    }

    private func dayNames() -> [String] {
        guard let dirFD = try? JournalFile.openVerifiedDirectory(at: directory, createIfMissing: false) else {
            return []
        }
        defer { close(dirFD) }
        if let cachedDayNames { return cachedDayNames }
        guard let names = try? readDayNames(fromDirFD: dirFD) else {
            return []
        }
        cachedDayNames = names
        return names
    }

    private func readDayNames(fromDirFD dirFD: Int32) throws -> [String] {
        let dirPath = JournalFile.cleanPath(for: directory)
        let dupFD = dup(dirFD)
        guard dupFD >= 0 else {
            throw JournalFile.POSIXFileError.systemError(operation: "dup", path: dirPath, code: errno)
        }
        guard let dir = fdopendir(dupFD) else {
            let err = errno
            close(dupFD)
            throw JournalFile.POSIXFileError.systemError(operation: "fdopendir", path: dirPath, code: err)
        }
        defer { closedir(dir) }

        let nameOffset = MemoryLayout<dirent>.offset(of: \dirent.d_name)!
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                let err = errno
                if err != 0 {
                    throw JournalFile.POSIXFileError.systemError(operation: "readdir", path: dirPath, code: err)
                }
                break
            }
            let namePtr = UnsafeRawPointer(entry).advanced(by: nameOffset).assumingMemoryBound(to: CChar.self)
            let file = String(cString: namePtr)
            guard let day = Self.parseDayName(fromFileName: file) else { continue }
            names.append(day)
        }
        return names.sorted()
    }

    private static func parseDayName(fromFileName file: String) -> String? {
        guard file.hasSuffix(".jsonl") else { return nil }
        let name = String(file.dropLast(".jsonl".count))
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard name.count == 10,
              parts.count == 3,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else {
            return nil
        }
        return name
    }

    private func dayName(for date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func shifted(_ date: Date, byDays days: Int) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    private func loadDay(_ name: String) -> [AgentActivityInterval]? {
        guard let dirFD = try? JournalFile.openVerifiedDirectory(at: directory, createIfMissing: false) else {
            return nil
        }
        defer { close(dirFD) }
        if let cached = cache[name] { return cached }

        let journal = JournalFile(url: fileURL(name))
        let items: [AgentActivityInterval]
        if let outcome = journal.readAndReplayRepairing(AgentActivityInterval.self) {
            if outcome.contents.lastWriteCut && !outcome.repaired {
                return nil
            }
            items = outcome.replay.changes
        } else {
            var st = stat()
            if fstatat(dirFD, "\(name).jsonl", &st, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT {
                return nil
            }
            items = []
        }
        cache[name] = items
        return items
    }
}
