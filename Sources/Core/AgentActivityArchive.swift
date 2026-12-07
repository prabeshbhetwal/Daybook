import Foundation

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

    init(directory: URL = SessionArchive.defaultDirectory.appendingPathComponent(AgentActivityArchive.folderName),
         calendar: Calendar = .current) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        self.directory = directory
        self.calendar = gregorian
    }

    /// Appends one sanitized interval to its local-day JSONL file (`0700` dir, `0600` file).
    func append(_ interval: AgentActivityInterval) throws {
        try ensurePrivateDirectory()
        let name = dayName(for: interval.start)
        let url = fileURL(name)
        var day = loadDay(name) ?? []
        if day.contains(where: { $0.id == interval.id }) { return }

        let encoded = try JSONEncoder().encode(interval)
        try JournalFile(url: url).append(encoded)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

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

    /// Removes day files older than `days` days before `now`.
    @discardableResult
    func prune(olderThan days: Int = ActivityConstants.defaultBeatRetentionDays, now: Date) -> Int {
        let keepFrom = dayName(for: shifted(now, byDays: -max(1, days)))
        var removed = 0
        for name in dayNames() where name < keepFrom {
            if (try? FileManager.default.removeItem(at: fileURL(name))) != nil {
                cache[name] = nil
                removed += 1
            }
        }
        if removed > 0 {
            cachedDayNames?.removeAll { $0 < keepFrom }
            revision += 1
        }
        return removed
    }

    /// Deletes all recorded agent activity files immediately (honouring user reset/clear).
    @discardableResult
    func clearAll() -> Int {
        var removed = 0
        for name in dayNames() {
            if (try? FileManager.default.removeItem(at: fileURL(name))) != nil {
                removed += 1
            }
        }
        cache.removeAll()
        cachedDayNames = []
        revision += 1
        return removed
    }

    // MARK: - Helpers

    private func ensurePrivateDirectory() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory,
                                   withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
    }

    private func fileURL(_ name: String) -> URL {
        directory.appendingPathComponent("\(name).jsonl")
    }

    private func dayNames() -> [String] {
        if let cachedDayNames { return cachedDayNames }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let names = files.compactMap { file -> String? in
            guard file.hasSuffix(".jsonl") else { return nil }
            let name = String(file.dropLast(".jsonl".count))
            let parts = name.split(separator: "-", omittingEmptySubsequences: false)
            guard name.count == 10, parts.count == 3, parts.allSatisfy({ Int($0) != nil }) else { return nil }
            return name
        }.sorted()
        cachedDayNames = names
        return names
    }

    private func dayName(for date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func shifted(_ date: Date, byDays days: Int) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    private func loadDay(_ name: String) -> [AgentActivityInterval]? {
        if let cached = cache[name] { return cached }
        let url = fileURL(name)
        let journal = JournalFile(url: url)
        var items: [AgentActivityInterval] = []
        if let contents = journal.read() {
            let replay = journal.replay(AgentActivityInterval.self, from: contents)
            items = replay.changes
            if contents.lastWriteCut {
                _ = replay.skippedTornLine
                    ? journal.dropTornLine(from: contents.data)
                    : journal.endLastLine()
            }
        } else if FileManager.default.fileExists(atPath: url.path) {
            return nil
        }
        cache[name] = items
        return items
    }
}
