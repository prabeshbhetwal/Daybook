import Foundation

/// How a Pomodoro work block ended.
enum PomodoroRoundOutcome: String, Codable, Equatable {
    case completed
    case stoppedEarly
    case skipped
}

/// One factual Pomodoro work round persisted in `pomodoro-log.json`.
struct PomodoroRoundEntry: Codable, Equatable, Identifiable {
    let id: UUID
    let start: Date
    var end: Date
    let plannedDuration: TimeInterval
    var actualWorkSeconds: TimeInterval
    var outcome: PomodoroRoundOutcome
    let roundInCycle: Int
    let cycleMode: PomodoroCycleMode
    let preset: PomodoroPreset
    /// Provenance thread at completion; session cards join by stretch time
    /// overlap so renames and splits never orphan badges.
    let threadID: UUID?
    let isStandalone: Bool
}

/// Factual Pomodoro totals for a day or date range.
struct PomodoroStats: Equatable {
    let completedCount: Int
    let stoppedEarlyCount: Int
    let skippedCount: Int
    let totalWorkSeconds: TimeInterval
    let daysWithPomodoro: Int

    static let empty = PomodoroStats(completedCount: 0, stoppedEarlyCount: 0,
                                     skippedCount: 0, totalWorkSeconds: 0,
                                     daysWithPomodoro: 0)

    var totalEntries: Int { completedCount + stoppedEarlyCount + skippedCount }
    var isEmpty: Bool { totalEntries == 0 }

    /// Calm, factual single-line count for Story cards & reports (e.g. "3 Pomodoro rounds").
    static func roundsPhrase(_ count: Int) -> String {
        count == 1 ? "1 Pomodoro round" : "\(count) Pomodoro rounds"
    }

    /// Factual summary sentence shared by Ask Daybook totals and guide replies,
    /// handling early-stopped-only days cleanly without saying "0 completed".
    var askSummarySentence: String? {
        guard !isEmpty else { return nil }
        let dur = totalWorkSeconds > 0 ? " (\(DurationText.compact(totalWorkSeconds)))" : ""
        if completedCount > 0 {
            var line = "\(Self.roundsPhrase(completedCount)) completed\(dur)"
            if stoppedEarlyCount > 0 {
                line += ", \(stoppedEarlyCount) ended early"
            }
            return line
        }
        if stoppedEarlyCount > 0 {
            let rounds = Self.roundsPhrase(stoppedEarlyCount)
            return "\(rounds) ended early\(dur)"
        }
        return "\(Self.roundsPhrase(skippedCount)) skipped\(dur)"
    }
}

/// Persistent append-only archive of Pomodoro work rounds (`pomodoro-log.json`).
///
/// Retains entries indefinitely like `SessionArchive` so multi-year History
/// summaries never drop older rounds, with a day-bucketed cache invalidated on
/// mutation or timezone change and read-only corruption protection so an
/// unreadable file is never overwritten. `Core` only.
final class PomodoroLog {
    private struct Document: Codable {
        let version: Int
        var entries: [PomodoroRoundEntry]
    }

    static let fileName = "pomodoro-log.json"
    static let setAsidePrefix = "pomodoro-log-unreadable-"
    /// Minimum active work before an early stop or skip is worth logging.
    static let minimumEarlyLogSeconds: TimeInterval = 60

    private let directory: URL
    private let fileURL: URL
    private let writeOverride: ((Data) -> String?)?
    private(set) var entries: [PomodoroRoundEntry] = []
    private(set) var revision: Int = 0
    /// Non-nil when the file on disk could not be read or decoded; refuses
    /// subsequent writes so the original bytes are never overwritten.
    private(set) var loadFailure: String?
    /// Why the last save was refused; nil once one goes through.
    private(set) var lastError: String?
    /// Why rounds are not being kept right now, for Settings.
    var trouble: String? { loadFailure ?? lastError }
    private var dayBucketCache: (revision: Int, calendarID: String, timeZoneID: String,
                                 byDay: [Date: [PomodoroRoundEntry]])?

    init(directory: URL = SessionArchive.defaultDirectory,
         writeOverride: ((Data) -> String?)? = nil) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent(Self.fileName)
        self.writeOverride = writeOverride
        load()
    }

    @discardableResult
    func record(_ entry: PomodoroRoundEntry) -> Bool {
        guard loadFailure == nil else { return false }
        let safePlanned = entry.plannedDuration.isFinite
            ? min(max(entry.plannedDuration, 1), BreakLength.maximum) : 1_500
        let safeWorked = entry.actualWorkSeconds.isFinite
            ? min(max(entry.actualWorkSeconds, 0), BreakLength.maximum) : 0
        let sanitized = PomodoroRoundEntry(
            id: entry.id,
            start: entry.start,
            end: max(entry.start, entry.end),
            plannedDuration: safePlanned,
            actualWorkSeconds: safeWorked,
            outcome: entry.outcome,
            roundInCycle: max(1, entry.roundInCycle),
            cycleMode: entry.cycleMode,
            preset: entry.preset,
            threadID: entry.threadID,
            isStandalone: entry.isStandalone
        )
        var candidate = entries
        if let index = candidate.firstIndex(where: { $0.id == sanitized.id }) {
            candidate[index] = sanitized
        } else {
            candidate.append(sanitized)
        }
        guard save(candidate) else { return false }
        entries = candidate
        revision &+= 1
        dayBucketCache = nil
        return true
    }

    @discardableResult
    func update(id: UUID, end: Date, actualWorkSeconds: TimeInterval,
                outcome: PomodoroRoundOutcome? = nil) -> Bool {
        guard loadFailure == nil,
              actualWorkSeconds.isFinite,
              let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        let bounded = min(max(actualWorkSeconds, 0), BreakLength.maximum)
        let nextOutcome = outcome ?? entries[index].outcome
        // Guard completed rounds against negative clock skew wiping recorded work.
        let finalWork = (entries[index].outcome == .completed && nextOutcome == .completed)
            ? max(entries[index].actualWorkSeconds, bounded)
            : bounded
        var candidate = entries
        candidate[index].end = max(candidate[index].end, max(candidate[index].start, end))
        candidate[index].actualWorkSeconds = finalWork
        candidate[index].outcome = nextOutcome
        guard save(candidate) else { return false }
        entries = candidate
        revision &+= 1
        dayBucketCache = nil
        return true
    }

    func entry(id: UUID) -> PomodoroRoundEntry? {
        entries.first { $0.id == id }
    }

    @discardableResult
    func remove(id: UUID) -> Bool {
        guard loadFailure == nil,
              let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        var candidate = entries
        candidate.remove(at: index)
        guard save(candidate) else { return false }
        entries = candidate
        revision &+= 1
        dayBucketCache = nil
        return true
    }

    /// Factual totals for the local calendar day containing `day`.
    func stats(on day: Date, calendar: Calendar = .current) -> PomodoroStats {
        let key = calendar.startOfDay(for: day)
        let matching = buckets(using: calendar)[key] ?? []
        return Self.summarise(matching, calendar: calendar)
    }

    /// Factual totals for every entry whose `start` falls inside `[start, end)`.
    func stats(in interval: DateInterval, calendar: Calendar = .current) -> PomodoroStats {
        guard interval.duration > 0, !entries.isEmpty else { return .empty }
        let byDay = buckets(using: calendar)
        let firstDay = calendar.startOfDay(for: interval.start)
        let lastDay = calendar.startOfDay(for: interval.end)
        var matching: [PomodoroRoundEntry] = []
        for (day, dayEntries) in byDay where day >= firstDay && day <= lastDay {
            for entry in dayEntries where entry.start >= interval.start && entry.start < interval.end {
                matching.append(entry)
            }
        }
        return Self.summarise(matching, calendar: calendar)
    }

    /// Entries whose `[start, end]` overlaps any interval in `intervals`.
    /// Used by Story session cards and Session Report so stretch renames
    /// (which detach `threadID`) and splits never orphan Pomodoro counts.
    func entries(overlapping intervals: [DateInterval],
                 nonStandaloneOnly: Bool = true,
                 completedOnly: Bool = true) -> [PomodoroRoundEntry] {
        guard !intervals.isEmpty, !entries.isEmpty else { return [] }
        return entries.filter { entry in
            if nonStandaloneOnly && entry.isStandalone { return false }
            if completedOnly && entry.outcome != .completed { return false }
            let entryEnd = max(entry.start, entry.end)
            return intervals.contains { span in
                entry.start < span.end && entryEnd > span.start
            }
        }
    }

    @discardableResult
    func clearAll() -> Bool {
        if let writeOverride {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? encoder.encode(Document(version: 1, entries: [])),
                  writeOverride(data) == nil else { return false }
        } else {
            do {
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    try FileManager.default.removeItem(at: fileURL)
                }
                // The damaged copies hold the same rounds.
                for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
                where name.hasPrefix(Self.setAsidePrefix) {
                    try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
                }
            } catch {
                Diagnostics.log("failed to remove \(Self.fileName): \(error)")
                return false
            }
        }
        entries = []
        loadFailure = nil
        lastError = nil
        revision &+= 1
        dayBucketCache = nil
        return true
    }

    // MARK: - Helpers

    private func buckets(using calendar: Calendar) -> [Date: [PomodoroRoundEntry]] {
        let calID = String(describing: calendar.identifier)
        let tzID = calendar.timeZone.identifier
        if let cached = dayBucketCache,
           cached.revision == revision,
           cached.calendarID == calID,
           cached.timeZoneID == tzID {
            return cached.byDay
        }
        var grouped: [Date: [PomodoroRoundEntry]] = [:]
        for entry in entries {
            let day = calendar.startOfDay(for: entry.start)
            grouped[day, default: []].append(entry)
        }
        dayBucketCache = (revision, calID, tzID, grouped)
        return grouped
    }

    private static func summarise(_ rows: [PomodoroRoundEntry], calendar: Calendar) -> PomodoroStats {
        guard !rows.isEmpty else { return .empty }
        var completed = 0
        var stoppedEarly = 0
        var skipped = 0
        var work: TimeInterval = 0
        var days: Set<Date> = []
        for row in rows {
            switch row.outcome {
            case .completed: completed += 1
            case .stoppedEarly: stoppedEarly += 1
            case .skipped: skipped += 1
            }
            if row.actualWorkSeconds.isFinite, row.actualWorkSeconds > 0 {
                work += row.actualWorkSeconds
            }
            days.insert(calendar.startOfDay(for: row.start))
        }
        return PomodoroStats(completedCount: completed,
                             stoppedEarlyCount: stoppedEarly,
                             skippedCount: skipped,
                             totalWorkSeconds: work,
                             daysWithPomodoro: days.count)
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            loadFailure = "Pomodoro rounds couldn't be read. The original file was kept. Reopen Daybook to try again."
            Diagnostics.log("could not read \(Self.fileName): \(error)")
            return
        }
        // A newer version may shape its rounds differently, so its number is read first.
        if let version = SavedVersion.read(in: data), version != 1 {
            loadFailure = "Pomodoro rounds were written by a newer version of Daybook and are read-only. Update Daybook to change them."
            Diagnostics.log("unsupported \(Self.fileName) version \(version)")
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func usable(_ entry: PomodoroRoundEntry) -> Bool {
            entry.start.timeIntervalSinceReferenceDate.isFinite
                && entry.end.timeIntervalSinceReferenceDate.isFinite
                && entry.plannedDuration.isFinite && (1...BreakLength.maximum + 1).contains(entry.plannedDuration)
                && entry.actualWorkSeconds.isFinite && (0...BreakLength.maximum + 1).contains(entry.actualWorkSeconds)
        }
        if let doc = try? decoder.decode(Document.self, from: data) {
            entries = doc.entries.filter(usable)
            return
        }
        // Damaged: keep it whole beside the log, and go on with every round that still reads.
        let readable = SalvagedList<PomodoroRoundEntry>("entries", in: data, decoder: decoder).records.filter(usable)
        entries = readable
        let failure = UnreadableFile.recover(fileURL, prefix: Self.setAsidePrefix, at: Date()) {
            save(readable) ? nil : "What could be read was not saved."
        }
        if let failure {
            loadFailure = "Pomodoro rounds are damaged and couldn't be repaired. \(failure.endingInFullStop) The original file was kept. Reopen Daybook to try again."
            Diagnostics.log(loadFailure!)
        }
    }

    private func save(_ candidate: [PomodoroRoundEntry]) -> Bool {
        guard loadFailure == nil else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(Document(version: 1, entries: candidate))
        } catch {
            Diagnostics.log("failed to encode \(Self.fileName): \(error)")
            return false
        }
        if let writeOverride {
            if let error = writeOverride(data) {
                Diagnostics.log("pomodoro log write refused: \(error)")
                lastError = error
                return false
            }
            lastError = nil
            return true
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            lastError = nil
            return true
        } catch {
            lastError = "Pomodoro rounds couldn't be saved. \(error.localizedDescription.endingInFullStop) Check free space and folder access, then try again."
            Diagnostics.log("failed to write \(Self.fileName): \(error)")
            return false
        }
    }
}
