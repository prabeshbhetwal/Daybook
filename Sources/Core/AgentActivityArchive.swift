import CryptoKit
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
/// transcripts, screenshots or credentials. A project's folder and a tool's own
/// session IDs are kept only as markers: keyed hashes that tell one project or
/// session from another and nothing else.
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

    private static let clearBoundaryFileName = ".clear-boundary.json"
    private static let maxClearBoundaryBytes = 4_096

    private struct ClearBoundaryDocument: Codable {
        let clearedAt: Double
    }

    private static let markersFileName = ".markers.json"
    private static let markerPrefix = "anon-"

    private struct MarkersDocument: Codable {
        /// Random per archive, so a marker means nothing without this file.
        let salt: Data
        /// Every day up to this one already holds markers only.
        var tidiedThrough: String?
    }

    private let directory: URL
    private let calendar: Calendar
    private var markers = MarkersDocument(
        salt: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }, tidiedThrough: nil)
    private var knownMarkers: [String: String] = [:]
    /// The directory `markers` was read from or saved in; nil until then.
    private var markersHome: JournalFile.DirectoryIdentity?
    private var cache: [String: [AgentActivityInterval]] = [:]
    private var cachedDayNames: [String]?
    private var cachedDirectoryIdentity: JournalFile.DirectoryIdentity?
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
    var hasStoredDays: Bool {
        guard let opened = try? JournalFile.openVerifiedDirectoryWithIdentity(
            at: directory,
            createIfMissing: false) else {
            invalidateCache()
            return false
        }
        defer { close(opened.fd) }
        syncDirectoryIdentity(opened.identity)
        return !dayNames(inDirFD: opened.fd).isEmpty
    }

    /// Reads the durable monotonic clear boundary (`.clear-boundary.json`) using
    /// an ancestor-verified directory descriptor, returning `nil` if absent or invalid.
    func readClearedAt() -> Date? {
        guard let opened = try? JournalFile.openVerifiedDirectoryWithIdentity(
            at: directory,
            createIfMissing: false) else {
            invalidateCache()
            return nil
        }
        defer { close(opened.fd) }
        syncDirectoryIdentity(opened.identity)
        return readClearedAt(inDirFD: opened.fd)
    }

    /// Durably persists a monotonic clear boundary to `.clear-boundary.json` inside
    /// the verified private archive directory using descriptor-relative atomic write
    /// (`openat(O_CREAT|O_EXCL)` + `fsync` + `renameat`).
    private func persistClearedAt(_ date: Date, inDirFD dirFD: Int32) throws {
        let existing = readClearedAt(inDirFD: dirFD)
        let effective = max(existing ?? .distantPast, date)
        let payload = try JSONEncoder().encode(ClearBoundaryDocument(clearedAt: effective.timeIntervalSince1970))
        try replaceFile(named: Self.clearBoundaryFileName, with: payload, inDirFD: dirFD)
    }

    /// Replaces one private file in the verified directory: temporary file,
    /// `fsync`, then `renameat`, so a crash leaves the old file or the new one.
    private func replaceFile(named fileName: String, with payload: Data, inDirFD dirFD: Int32) throws {
        var dirSt = stat()
        guard fstat(dirFD, &dirSt) == 0 else {
            throw JournalFile.POSIXFileError.systemError(operation: "fstat", path: Self.folderName, code: errno)
        }
        // Never add owner permissions when the directory was made read-only.
        if (dirSt.st_mode & 0o077) != 0,
           Self.retryOnEINTR({ fchmod(dirFD, dirSt.st_mode & 0o700) }) != 0 {
            throw JournalFile.POSIXFileError.systemError(operation: "fchmod", path: Self.folderName, code: errno)
        }

        var existingSt = stat()
        if fstatat(dirFD, fileName, &existingSt, AT_SYMLINK_NOFOLLOW) == 0 {
            guard (existingSt.st_mode & S_IFMT) == S_IFREG,
                  existingSt.st_nlink == 1,
                  existingSt.st_uid == geteuid() else {
                throw AgentActivityArchiveError.unexpectedEntry(fileName)
            }
        } else if errno != ENOENT {
            throw JournalFile.POSIXFileError.systemError(
                operation: "fstatat",
                path: fileName,
                code: errno)
        }

        let tmpName = ".\(UUID().uuidString).tmp"
        let tmpFD = Self.retryOnEINTR {
            openat(dirFD, tmpName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard tmpFD >= 0 else {
            throw JournalFile.POSIXFileError.systemError(operation: "openat", path: tmpName, code: errno)
        }

        var tmpOpen = true
        var tmpUnrenamed = true
        defer {
            if tmpOpen { close(tmpFD) }
            if tmpUnrenamed {
                _ = unlinkat(dirFD, tmpName, 0)
            }
        }

        var tmpSt = stat()
        guard fstat(tmpFD, &tmpSt) == 0 else {
            throw JournalFile.POSIXFileError.systemError(operation: "fstat", path: tmpName, code: errno)
        }
        guard (tmpSt.st_mode & S_IFMT) == S_IFREG, tmpSt.st_nlink == 1, tmpSt.st_uid == geteuid() else {
            throw AgentActivityArchiveError.unexpectedEntry(tmpName)
        }
        if (tmpSt.st_mode & 0o777) != 0o600 {
            guard Self.retryOnEINTR({ fchmod(tmpFD, 0o600) }) == 0 else {
                throw JournalFile.POSIXFileError.systemError(operation: "fchmod", path: tmpName, code: errno)
            }
        }

        try Self.writeAll(payload, to: tmpFD, path: tmpName)
        guard Self.retryOnEINTR({ fsync(tmpFD) }) == 0 else {
            throw JournalFile.POSIXFileError.systemError(operation: "fsync", path: tmpName, code: errno)
        }
        tmpOpen = false
        if close(tmpFD) != 0 {
            throw JournalFile.POSIXFileError.systemError(operation: "close", path: tmpName, code: errno)
        }

        guard Self.retryOnEINTR({ renameat(dirFD, tmpName, dirFD, fileName) }) == 0 else {
            throw JournalFile.POSIXFileError.systemError(
                operation: "renameat",
                path: fileName,
                code: errno)
        }
        tmpUnrenamed = false
        guard Self.retryOnEINTR({ fsync(dirFD) }) == 0 else {
            throw JournalFile.POSIXFileError.systemError(operation: "fsync", path: Self.folderName, code: errno)
        }
    }

    /// Appends one sanitized interval to its local-day JSONL file (`0700` dir, `0600` file).
    func append(_ interval: AgentActivityInterval) throws {
        let opened: (fd: Int32, identity: JournalFile.DirectoryIdentity)
        do {
            opened = try JournalFile.ensurePrivateDirectoryWithIdentity(at: directory, mode: 0o700)
        } catch JournalFile.POSIXFileError.invalidDirectory(let path) {
            invalidateCache()
            throw AgentActivityArchiveError.invalidDirectory(path)
        } catch {
            invalidateCache()
            throw error
        }
        defer { close(opened.fd) }
        syncDirectoryIdentity(opened.identity)
        syncMarkers(opened, create: true)
        let interval = marked(interval)

        let name = dayName(for: interval.start)
        let fileName = "\(name).jsonl"
        guard let loaded = loadDay(name, inDirFD: opened.fd, requireCleanTail: true) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var day = loaded
        if day.contains(where: { $0.id == interval.id }) { return }

        let encoded = try JSONEncoder().encode(interval)
        try JournalFile.append(encoded, inDirFD: opened.fd, fileName: fileName, enforceMode: 0o600)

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
        guard let opened = try? JournalFile.openVerifiedDirectoryWithIdentity(
            at: directory,
            createIfMissing: false) else {
            invalidateCache()
            return []
        }
        defer { close(opened.fd) }
        syncDirectoryIdentity(opened.identity)
        syncMarkers(opened, create: false)

        let first = dayName(for: shifted(bounds.start, byDays: -2))
        let last = dayName(for: shifted(bounds.end, byDays: 2))
        var byID: [UUID: AgentActivityInterval] = [:]
        for name in dayNames(inDirFD: opened.fd) where name >= first && name <= last {
            let day = loadDay(name, inDirFD: opened.fd, requireCleanTail: false) ?? []
            for item in day where item.start < bounds.end && item.end > bounds.start {
                byID[item.id] = item
            }
        }
        return byID.values.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// Removes day files older than `days` days before `now`, reporting any
    /// directory validation, unexpected-entry, or unlink failure while preserving
    /// undeleted day entries in the cache so state honestly reflects disk.
    func prune(olderThan days: Int = ActivityConstants.defaultBeatRetentionDays, now: Date) -> PruneOutcome {
        let opened: (fd: Int32, identity: JournalFile.DirectoryIdentity)
        do {
            opened = try JournalFile.openVerifiedDirectoryWithIdentity(at: directory, createIfMissing: false)
        } catch JournalFile.POSIXFileError.systemError(_, _, let code) where code == ENOENT {
            invalidateCache()
            lastPruneError = nil
            return PruneOutcome(removed: 0, failedDays: [], error: nil)
        } catch JournalFile.POSIXFileError.invalidDirectory(let path) {
            invalidateCache()
            let wrapped = AgentActivityArchiveError.invalidDirectory(path)
            lastPruneError = wrapped
            return PruneOutcome(removed: 0, failedDays: [], error: wrapped)
        } catch {
            invalidateCache()
            lastPruneError = error
            return PruneOutcome(removed: 0, failedDays: [], error: error)
        }
        defer { close(opened.fd) }
        syncDirectoryIdentity(opened.identity)

        let allNames: [String]
        do {
            allNames = try readDayNames(fromDirFD: opened.fd)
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
            switch unlinkVerifiedDayFile(named: "\(name).jsonl", inDirFD: opened.fd) {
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

        // Failed names remain retryable, but the entry may have been replaced.
        let reusableDays = Set(remainingNames).subtracting(failedDays)
        let beforeFilterCount = cache.count
        cache = cache.filter { reusableDays.contains($0.key) }
        cachedDayNames = remainingNames.sorted()
        if removed > 0 || cache.count != beforeFilterCount {
            revision += 1
        }
        if let firstError {
            let wrapped = AgentActivityArchiveError.deletionFailed(failedDays: failedDays, underlying: firstError)
            lastPruneError = wrapped
            return PruneOutcome(removed: removed, failedDays: failedDays, error: wrapped)
        }
        lastPruneError = nil
        tidyDays(remainingNames, now: now, opened)
        return PruneOutcome(removed: removed, failedDays: [], error: nil)
    }

    // MARK: - Markers

    /// The same intervals as the archive would keep them, so live work and
    /// stored work in one project group together.
    func anonymized(_ intervals: [AgentActivityInterval]) -> [AgentActivityInterval] {
        guard !intervals.isEmpty else { return [] }
        if markersHome == nil,
           let opened = try? JournalFile.openVerifiedDirectoryWithIdentity(at: directory, createIfMissing: false) {
            defer { close(opened.fd) }
            syncMarkers(opened, create: false)
        }
        return intervals.map(marked)
    }

    private func marked(_ interval: AgentActivityInterval) -> AgentActivityInterval {
        let key = interval.sessionKey
        var workspace = interval.workspace
        if let project = interval.workspace {
            workspace?.path = marker(project.path)
            workspace?.worktreeID = project.worktreeID.map(marker)
            workspace?.displayName = project.displayName.split(separator: "/").last.map(String.init) ?? "Project"
        }
        return AgentActivityInterval(
            id: interval.id,
            sessionKey: AgentSessionKey(
                adapterID: key.adapterID, provider: key.provider, mode: key.mode,
                sourceInstance: marker(key.sourceInstance), sessionID: marker(key.sessionID)),
            providerDisplayName: interval.providerDisplayName, adapterID: interval.adapterID,
            kind: interval.kind, certainty: interval.certainty,
            start: interval.start, end: interval.end, workspace: workspace)
    }

    private func marker(_ value: String) -> String {
        let digits = value.dropFirst(Self.markerPrefix.count)
        if value.hasPrefix(Self.markerPrefix), digits.count == 32, digits.allSatisfy(\.isHexDigit) { return value }
        if let known = knownMarkers[value] { return known }
        let code = HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: markers.salt))
        let result = Self.markerPrefix + code.prefix(16).map { String(format: "%02x", $0) }.joined()
        if knownMarkers.count >= 4_096 { knownMarkers.removeAll() }
        knownMarkers[value] = result
        return result
    }

    /// Takes the archive's own salt, or saves this one when it has none. An
    /// unreadable file is left alone: markers then last until Daybook quits.
    private func syncMarkers(_ opened: (fd: Int32, identity: JournalFile.DirectoryIdentity), create: Bool) {
        guard markersHome != opened.identity else { return }
        var entry = stat()
        if fstatat(opened.fd, Self.markersFileName, &entry, AT_SYMLINK_NOFOLLOW) == 0 {
            if let data = JournalFile.read(inDirFD: opened.fd, fileName: Self.markersFileName)?.data,
               let saved = try? JSONDecoder().decode(MarkersDocument.self, from: data), saved.salt.count >= 16 {
                markers = saved
                knownMarkers.removeAll()
                markersHome = opened.identity
                cache.removeAll()
            }
        } else if errno == ENOENT, create {
            markers.tidiedThrough = nil
            if saveMarkers(inDirFD: opened.fd) { markersHome = opened.identity }
        }
    }

    private func saveMarkers(inDirFD dirFD: Int32) -> Bool {
        do {
            try replaceFile(named: Self.markersFileName, with: JSONEncoder().encode(markers), inDirFD: dirFD)
            return true
        } catch {
            return false
        }
    }

    /// Earlier versions stored folders and session IDs as they were. Rewrites
    /// those days once, a whole file at a time, and keeps every line it can't read.
    private func tidyDays(_ names: [String], now: Date,
                          _ opened: (fd: Int32, identity: JournalFile.DirectoryIdentity)) {
        let pending = names.filter { $0 > markers.tidiedThrough ?? "" }
        guard !pending.isEmpty else { return }
        syncMarkers(opened, create: true)
        guard markersHome == opened.identity else { return }
        var finished = true
        for name in pending where name > markers.tidiedThrough ?? "" {
            if !tidyDay("\(name).jsonl", inDirFD: opened.fd) { finished = false }
        }
        // Work still running can be filed a day or two back, so those stay open.
        let through = dayName(for: shifted(now, byDays: -2))
        guard finished, through > markers.tidiedThrough ?? "" else { return }
        markers.tidiedThrough = through
        _ = saveMarkers(inDirFD: opened.fd)
    }

    /// False when the day could not be checked or rewritten; it is tried again.
    private func tidyDay(_ fileName: String, inDirFD dirFD: Int32) -> Bool {
        guard let before = JournalFile.read(inDirFD: dirFD, fileName: fileName),
              !before.lastWriteCut else { return false }
        var changed = false, complete = true
        var after = Data()
        for line in before.lines {
            var kept = line
            if let item = try? JSONDecoder().decode(AgentActivityInterval.self, from: line), marked(item) != item {
                if let rewritten = Self.rewriting(line, as: marked(item)) {
                    kept = rewritten
                    changed = true
                } else {
                    complete = false
                }
            }
            after.append(kept)
            after.append(0x0A)
        }
        guard changed else { return complete }
        guard JournalFile.read(inDirFD: dirFD, fileName: fileName)?.data == before.data,
              (try? replaceFile(named: fileName, with: after, inDirFD: dirFD)) != nil else { return false }
        cache[String(fileName.dropLast(".jsonl".count))] = nil
        return complete
    }

    /// Changes only the marked fields, so anything a later version added stays.
    private static func rewriting(_ line: Data, as item: AgentActivityInterval) -> Data? {
        guard var root = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              var key = root["sessionKey"] as? [String: Any] else { return nil }
        key["sourceInstance"] = item.sessionKey.sourceInstance
        key["sessionID"] = item.sessionKey.sessionID
        root["sessionKey"] = key
        if let project = item.workspace, var workspace = root["workspace"] as? [String: Any] {
            workspace["path"] = project.path
            workspace["displayName"] = project.displayName
            if let worktree = project.worktreeID { workspace["worktreeID"] = worktree }
            root["workspace"] = workspace
        }
        guard let bytes = try? JSONSerialization.data(withJSONObject: root),
              let read = try? JSONDecoder().decode(AgentActivityInterval.self, from: bytes),
              read.id == item.id, read.sessionKey == item.sessionKey, read.workspace == item.workspace,
              read.kind == item.kind, read.certainty == item.certainty,
              abs(read.start.timeIntervalSince(item.start)) < 0.001,
              abs(read.end.timeIntervalSince(item.end)) < 0.001 else { return nil }
        return bytes
    }

    #if DAYBOOK_VERIFICATION
    var afterDayDeletionForTesting: (() throws -> Void)?
    #endif

    /// Delete and publish the optional clear boundary through one directory handle.
    /// Even a partial deletion fences delayed events, but still reports failed days.
    @discardableResult
    func clearAll(clearedAt: Date? = nil) throws -> Int {
        // A filename alone cannot prove the cached contents survived a clear.
        // Reload surviving intervals through JournalFile on the next query.
        invalidateCache()
        revision += 1
        let opened: (fd: Int32, identity: JournalFile.DirectoryIdentity)
        do {
            opened = try JournalFile.openVerifiedDirectoryWithIdentity(
                at: directory, createIfMissing: clearedAt != nil)
        } catch JournalFile.POSIXFileError.systemError(_, _, let code) where code == ENOENT && clearedAt == nil {
            return 0
        } catch JournalFile.POSIXFileError.invalidDirectory(let path) {
            throw AgentActivityArchiveError.invalidDirectory(path)
        }
        defer { close(opened.fd) }
        syncDirectoryIdentity(opened.identity)

        var removed = 0
        var failedDays: [String] = []
        var firstError: Error?
        for name in try readDayNames(fromDirFD: opened.fd) {
            switch unlinkVerifiedDayFile(named: "\(name).jsonl", inDirFD: opened.fd) {
            case .removed:
                removed += 1
            case .alreadyMissing:
                continue
            case .failed(let error):
                failedDays.append(name)
                if firstError == nil { firstError = error }
            }
        }
        cachedDayNames = failedDays
        #if DAYBOOK_VERIFICATION
        try afterDayDeletionForTesting?()
        #endif
        if let clearedAt {
            do {
                try persistClearedAt(clearedAt, inDirFD: opened.fd)
            } catch {
                // Preserve the more specific deletion failure if both operations failed.
                if firstError == nil { throw error }
            }
        }

        // Re-walk the path only to verify the result, never to perform a write.
        guard let current = try? JournalFile.openVerifiedDirectoryWithIdentity(at: directory) else {
            invalidateCache()
            throw AgentActivityArchiveError.invalidDirectory(JournalFile.cleanPath(for: directory))
        }
        defer { close(current.fd) }
        guard current.identity == opened.identity else {
            invalidateCache()
            throw AgentActivityArchiveError.invalidDirectory(JournalFile.cleanPath(for: directory))
        }
        if let firstError {
            throw AgentActivityArchiveError.deletionFailed(failedDays: failedDays, underlying: firstError)
        }
        // The verification descriptor has a fresh enumeration offset. Catch
        // days created during the clear before claiming the archive is empty.
        let survivors = try readDayNames(fromDirFD: current.fd)
        cachedDayNames = survivors
        if let first = survivors.first {
            throw AgentActivityArchiveError.deletionFailed(
                failedDays: survivors, underlying: AgentActivityArchiveError.unexpectedEntry("\(first).jsonl"))
        }
        return removed
    }

    // MARK: - Helpers

    private func syncDirectoryIdentity(_ identity: JournalFile.DirectoryIdentity) {
        if cachedDirectoryIdentity != identity {
            cache.removeAll()
            cachedDayNames = nil
            cachedDirectoryIdentity = identity
        }
    }

    private func invalidateCache() {
        cache.removeAll()
        cachedDayNames = nil
        cachedDirectoryIdentity = nil
    }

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

    private func readClearedAt(inDirFD dirFD: Int32) -> Date? {
        let fd = Self.retryOnEINTR {
            openat(dirFD, Self.clearBoundaryFileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_nlink == 1,
              st.st_uid == geteuid(),
              st.st_size >= 0,
              st.st_size <= off_t(Self.maxClearBoundaryBytes) else {
            return nil
        }

        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) >= 0 else {
            return nil
        }

        let limit = Self.maxClearBoundaryBytes + 1
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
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
        guard data.count <= Self.maxClearBoundaryBytes,
              let doc = try? JSONDecoder().decode(ClearBoundaryDocument.self, from: data),
              doc.clearedAt.isFinite else {
            return nil
        }
        return Date(timeIntervalSince1970: doc.clearedAt)
    }

    private func dayNames(inDirFD dirFD: Int32) -> [String] {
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

    private func loadDay(_ name: String, inDirFD dirFD: Int32, requireCleanTail: Bool) -> [AgentActivityInterval]? {
        if let cached = cache[name] { return cached }

        let fileName = "\(name).jsonl"
        let items: [AgentActivityInterval]
        if let outcome = JournalFile.readAndReplayRepairing(
            AgentActivityInterval.self,
            inDirFD: dirFD,
            fileName: fileName) {
            if outcome.contents.lastWriteCut && !outcome.repaired {
                // Readable records still count, but retry repair before any write.
                return requireCleanTail ? nil : outcome.replay.changes.map(marked)
            }
            items = outcome.replay.changes.map(marked)
        } else {
            var st = stat()
            if fstatat(dirFD, fileName, &st, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT {
                return nil
            }
            items = []
        }
        cache[name] = items
        return items
    }

    private static func retryOnEINTR(_ body: () -> Int32) -> Int32 {
        while true {
            let result = body()
            if result == -1 && errno == EINTR { continue }
            return result
        }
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
                    throw JournalFile.POSIXFileError.systemError(operation: "write", path: path, code: EIO)
                } else {
                    if errno == EINTR { continue }
                    throw JournalFile.POSIXFileError.systemError(operation: "write", path: path, code: errno)
                }
            }
        }
    }
}
