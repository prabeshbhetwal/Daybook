import Foundation

/// Why a stretch stopped. Grouping needs this to tell a quick detour from a real
/// break, and it costs a few bytes on a record we already write.
enum UsageEndReason: String, Codable {
    case appSwitch, idle, systemLock, stillOpen
}

/// One continuous stretch of an app being frontmost. Produced by
/// `AppUsageTracker`, never by the user. Recording keeps full fidelity: stretches
/// are never merged at write time, because grouping needs the gaps.
struct AppUsageSession: Codable, Equatable, Identifiable {
    let id: UUID
    var bundleID: String
    var appName: String
    var start: Date
    var end: Date
    var endReason: UsageEndReason

    var seconds: TimeInterval { max(0, end.timeIntervalSince(start)) }

    init(id: UUID = UUID(),
         bundleID: String,
         appName: String,
         start: Date,
         end: Date,
         endReason: UsageEndReason = .appSwitch) {
        self.id = id
        self.bundleID = bundleID
        self.appName = appName
        self.start = start
        self.end = end
        self.endReason = endReason
    }

    /// Records written before `endReason` existed must still load.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        bundleID = Self.shared(try container.decode(String.self, forKey: .bundleID))
        appName = Self.shared(try container.decode(String.self, forKey: .appName))
        start = try container.decode(Date.self, forKey: .start)
        end = try container.decode(Date.self, forKey: .end)
        endReason = try container.decodeIfPresent(UsageEndReason.self, forKey: .endReason)
            ?? .appSwitch
    }

    /// Tens of thousands of records name a few hundred apps, and decoding gave
    /// every record its own copy of both strings: about 5 MB at 80,000 records
    /// of uncapped history. Equal strings now share one.
    private static var names: Set<String> = []
    private static let namesLock = NSLock()

    private static func shared(_ name: String) -> String {
        namesLock.lock()
        defer { namesLock.unlock() }
        return names.insert(name).memberAfterInsert
    }
}

/// Identifies the app-usage file format and when corrected usage recording
/// became authoritative. Earlier records remain visible as history, but are not
/// silently represented as having the later recording guarantees.
struct AppUsageMetadata: Codable, Equatable {
    let schemaVersion: Int
    let accurateFrom: Date

    init(schemaVersion: Int = 2, accurateFrom: Date) {
        self.schemaVersion = schemaVersion
        self.accurateFrom = accurateFrom
    }
}

/// A per-app rollup for the menu bar.
struct AppUsageSummary: Identifiable, Equatable {
    let bundleID: String
    let appName: String
    let totalSeconds: TimeInterval
    let longestSeconds: TimeInterval
    let recent: [AppUsageSession]      // newest first

    var id: String { bundleID }
}

enum AppUsageConstants {
    /// Segments shorter than this are Cmd-Tab noise, not usage.
    static let minimumSegment: TimeInterval = 5
    /// Consecutive stretches of one app closer together than this are one
    /// session — a quick detour, not a context switch.
    static let sessionGap: TimeInterval = 300
    /// Stepping away and returning to the same app inside this window is still
    /// one session, provided nothing else was used meanwhile.
    static let awayBridge: TimeInterval = 900
    /// Journal lines kept before the snapshot is rewritten. A minute's
    /// checkpoint is one line, so this bounds the journal to hours of changes
    /// while a full rewrite happens a few times a day instead of every minute.
    static let journalCompactionThreshold = 500
}

/// One authoritative in-memory view of app usage. Durable records remain
/// untouched until persistence succeeds; an overlay with the same stable UUID
/// replaces that record for every reader, while new pending UUIDs append in
/// observation order. A correction below the archive noise floor removes its
/// durable record from the view, matching what a successful checkpoint writes.
struct AppUsageSnapshot {
    private(set) var sessions: [AppUsageSession]
    let accurateFrom: Date
    private(set) var revision: Int
    private(set) var isEndOrdered: Bool
    /// The overlay this view was built from: each pending record's id, whether
    /// it stands in for a durable record, and the slot it landed in (nil when
    /// the view leaves it out). A later reading of the same shape — only the
    /// live record's end has moved — patches those slots instead of copying
    /// and re-hashing every durable record. Nil when ids repeat on either
    /// side, which only a full rebuild resolves exactly.
    private var overlayShape: [OverlaySlot]?

    private struct OverlaySlot {
        let id: UUID
        let replacesDurable: Bool
        let slot: Int?
    }

    /// Where the stored records that can touch a span begin and end, so any
    /// day is found by bisection instead of a scan of an uncapped history.
    /// Built on the first question and shared by copies of one build; a patch
    /// changes only the live slots, which are read fresh on every call.
    private let spanIndex = SpanIndex()

    private final class SpanIndex {
        /// `latestEnds[i]` is the latest end up to record i and
        /// `earliestStarts[i]` the earliest start from it on. Both only rise,
        /// whatever order the records are stored in.
        var edges: (latestEnds: [Date], earliestStarts: [Date])?
        var builds = 0
    }

    /// How many times the span index was built. Verification reads it to prove
    /// that asking about a month of days walks the history once. Out of line,
    /// like `spanEdges`: in an optimised Swift 6.4 build a caller that made the
    /// view itself read 0 here after asking about 110 days.
    @inline(never) var spanIndexBuildCount: Int { spanIndex.builds }

    init(archive: AppUsageArchive, tracker: AppUsageTracker? = nil) {
        let overlay = tracker?.usageOverlaySessions() ?? []
        let built = Self.overlay(durable: archive.sessions, with: overlay)
        self.sessions = built.sessions
        self.overlayShape = built.shape
        self.isEndOrdered = built.endOrdered
        self.accurateFrom = archive.metadata.accurateFrom
        self.revision = archive.revision &* 1_000_003 &+ (tracker?.overlayRevision ?? 0)
    }

    /// Swaps a newer reading of the same pending records into place, giving
    /// exactly what a rebuild over the same durable records would. False, with
    /// nothing changed, when the shape differs: another id, or a record that
    /// crossed the length that decides whether it is shown.
    mutating func replaceOverlay(with pending: [AppUsageSession]) -> Bool {
        guard let shape = overlayShape, pending.count == shape.count else { return false }
        for (session, entry) in zip(pending, shape) {
            guard session.id == entry.id,
                  Self.isShown(session, replacesDurable: entry.replacesDurable)
                    == (entry.slot != nil) else { return false }
        }
        for (session, entry) in zip(pending, shape) {
            if let slot = entry.slot {
                sessions[slot] = session
                if isEndOrdered {
                    if slot > 0 && sessions[slot - 1].end > session.end { isEndOrdered = false }
                    if slot + 1 < sessions.count && session.end > sessions[slot + 1].end { isEndOrdered = false }
                }
            }
        }
        revision &+= 1
        return true
    }

    /// A replacement must clear the archive's noise floor to stay; a record
    /// the archive has never held only needs some length.
    private static func isShown(_ session: AppUsageSession, replacesDurable: Bool) -> Bool {
        replacesDurable
            ? session.seconds >= AppUsageConstants.minimumSegment
            : session.seconds > 0
    }

    private static func overlay(durable: [AppUsageSession],
                                with pending: [AppUsageSession])
        -> (sessions: [AppUsageSession], shape: [OverlaySlot]?, endOrdered: Bool) {
        if pending.isEmpty {
            var ordered = true
            var previousEnd = Date.distantPast
            for session in durable {
                if session.end < previousEnd { ordered = false; break }
                previousEnd = session.end
            }
            return (durable, [], ordered)
        }
        var latest: [UUID: AppUsageSession] = [:]
        latest.reserveCapacity(pending.count)
        for session in pending { latest[session.id] = session }

        var matchedDurableIDs: Set<UUID> = []
        matchedDurableIDs.reserveCapacity(latest.count)
        var duplicatePendingMatch = false
        var result: [AppUsageSession] = []
        var slots: [UUID: Int] = [:]
        result.reserveCapacity(durable.count + pending.count)
        var ordered = true
        var previousEnd = Date.distantPast
        for session in durable {
            guard let replacement = latest[session.id] else {
                if ordered && session.end < previousEnd { ordered = false }
                previousEnd = session.end
                result.append(session)
                continue
            }
            if !matchedDurableIDs.insert(session.id).inserted {
                duplicatePendingMatch = true
            }
            if isShown(replacement, replacesDurable: true) {
                slots[replacement.id] = result.count
                if ordered && replacement.end < previousEnd { ordered = false }
                previousEnd = replacement.end
                result.append(replacement)
            }
        }

        var appended: Set<UUID> = []
        for session in pending
        where !matchedDurableIDs.contains(session.id) && !appended.contains(session.id) {
            appended.insert(session.id)
            if isShown(session, replacesDurable: false) {
                slots[session.id] = result.count
                if ordered && session.end < previousEnd { ordered = false }
                previousEnd = session.end
                result.append(session)
            }
        }
        guard latest.count == pending.count, !duplicatePendingMatch else {
            return (result, nil, ordered)
        }
        let shape = pending.map {
            OverlaySlot(id: $0.id, replacesDurable: matchedDurableIDs.contains($0.id), slot: slots[$0.id])
        }
        return (result, shape, ordered)
    }

    func total(on day: Date, calendar: Calendar = .current) -> TimeInterval {
        guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { return 0 }
        return indices(touching: bounds).reduce(0) { total, index in
            let session = sessions[index]
            let start = max(session.start, bounds.start)
            let end = min(session.end, bounds.end)
            return end > start ? total + end.timeIntervalSince(start) : total
        }
    }

    /// The same view holding only the records that touch a local day, for
    /// readers that clip to that day anyway: a day's story, its apps and its
    /// sessions each built their reading from every record ever kept.
    func restricted(to day: Date, calendar: Calendar = .current) -> AppUsageSnapshot {
        AppUsageSnapshot(sessions: sessions(touching: day, calendar: calendar),
                         accurateFrom: accurateFrom, revision: revision)
    }

    /// The same, for any span of whole days: a reader clipping to days inside
    /// it sees exactly what it would have seen in the whole history.
    func restricted(to interval: DateInterval) -> AppUsageSnapshot {
        AppUsageSnapshot(sessions: indices(touching: (interval.start, interval.end)).map { sessions[$0] },
                         accurateFrom: accurateFrom, revision: revision)
    }

    init(sessions: [AppUsageSession], accurateFrom: Date, revision: Int) {
        self.sessions = sessions
        self.accurateFrom = accurateFrom
        self.revision = revision
        self.isEndOrdered = false
        self.overlayShape = nil
    }

    /// The records that touch a local day, in stored order: everything a
    /// reading clipped to that day can see, and nothing it would discard.
    func sessions(touching day: Date, calendar: Calendar = .current) -> [AppUsageSession] {
        guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { return [] }
        return indices(touching: bounds).map { sessions[$0] }
    }

    /// Stored order, so a sum over them adds in exactly the order a full scan
    /// would; records it skips are ones that scan adds nothing for.
    private func indices(touching bounds: (start: Date, end: Date)) -> [Int] {
        func touches(_ index: Int) -> Bool {
            sessions[index].end > bounds.start && sessions[index].start < bounds.end
        }
        guard let shape = overlayShape else { return sessions.indices.filter(touches) }
        let live = shape.compactMap(\.slot)
        let liveSlots = Set(live)
        let edges = spanEdges(leavingOut: liveSlots)
        let first = Self.firstIndex(in: edges.latestEnds) { $0 > bounds.start }
        let last = Self.firstIndex(in: edges.earliestStarts) { $0 >= bounds.end }
        let stored = first < last ? (first..<last).filter { !liveSlots.contains($0) && touches($0) } : []
        let touchingLive = live.filter(touches)
        return touchingLive.isEmpty ? stored : (stored + touchingLive).sorted()
    }

    @inline(never)
    private func spanEdges(leavingOut live: Set<Int>) -> (latestEnds: [Date], earliestStarts: [Date]) {
        if let edges = spanIndex.edges { return edges }
        var latestEnds: [Date] = []
        latestEnds.reserveCapacity(sessions.count)
        var latest = Date.distantPast
        for index in sessions.indices {
            if !live.contains(index) { latest = max(latest, sessions[index].end) }
            latestEnds.append(latest)
        }
        var earliestStarts = [Date](repeating: .distantFuture, count: sessions.count)
        var earliest = Date.distantFuture
        for index in sessions.indices.reversed() {
            if !live.contains(index) { earliest = min(earliest, sessions[index].start) }
            earliestStarts[index] = earliest
        }
        spanIndex.edges = (latestEnds, earliestStarts)
        spanIndex.builds += 1
        return (latestEnds, earliestStarts)
    }

    /// The first index whose date passes `test`, which every later one passes too.
    private static func firstIndex(in dates: [Date], where test: (Date) -> Bool) -> Int {
        var low = 0
        var high = dates.count
        while low < high {
            let middle = (low + high) / 2
            if test(dates[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// Local-only per-app usage history: a Codable snapshot plus an append-only
/// journal of the changes since it was written. Corrupt files are moved aside
/// rather than lost, and brought back once a build can read them again.
///
/// Every checkpoint used to rewrite the whole history, so a minute's heartbeat
/// on the open stretch cost the full file, and the history had to be capped to
/// keep that affordable. A change is now one journal line; the snapshot is
/// rewritten only when the journal is long, and nothing is ever dropped.
final class AppUsageArchive {

    /// The on-disk v2 shape. Keeping this private lets the archive evolve its
    /// container without exposing a persistence detail to the rest of the app.
    private struct Envelope: Codable {
        let metadata: AppUsageMetadata
        let sessions: [AppUsageSession]
    }

    /// One change since the snapshot. Replaying is idempotent, so a crash
    /// between writing the snapshot and clearing the journal loses nothing.
    static func canDecodeJournalLine(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(JournalChange.self, from: data)) != nil
    }

    private enum JournalChange: Codable {
        case upsert(AppUsageSession)
        case remove(UUID)
    }

    private let directory: URL
    private let fileURL: URL
    private let journal: JournalFile
    private var journalEntries = 0
    private let now: () -> Date
    /// Nil follows `Calendar.current` dynamically so live time zone changes do
    /// not hold the launch zone; tests pass a fixed calendar explicitly.
    private let fixedCalendar: Calendar?
    private var calendar: Calendar { fixedCalendar ?? .current }
    private var cache: [AppUsageSession]

    private(set) var revision = 0
    /// The earliest start among records changed since a reader last took it.
    /// History keeps a figure per day; with this it repairs only the days a
    /// checkpoint touched instead of walking the whole uncapped archive.
    private(set) var pendingChangeStart: Date?
    private var changeReach: [(start: Date, revision: Int)] = []
    private(set) var metadata: AppUsageMetadata
    private(set) var legacyBackupURL: URL?
    /// Unsupported schema or failed evidence preservation makes the archive a
    /// display-only view for this process. Existing bytes are never downgraded
    /// or overwritten after either condition.
    private(set) var isReadOnly = false
    /// True for the rest of this launch when `app-usage.json` or
    /// `app-usage-journal.jsonl` held unreadable data that had to be set aside
    /// or left behind.
    private(set) var hadUnreadableRecords = false
    enum RecoveryFailure: Equatable {
        case compaction
        case rename
    }
    /// A failed save takes precedence over any earlier rename failure.
    private(set) var recoveryFailure: RecoveryFailure?
    /// Whether this launch may be missing app usage it could not read or
    /// finish recovering.
    var isDegraded: Bool { isReadOnly || hadUnreadableRecords || recoveryFailure != nil }
    /// True when an unresolved corrupt snapshot or journal copy remains in the
    /// data folder, or when the folder could not be safely inspected.
    private(set) var hasSetAsideCopies = false
    /// Whether app usage may be missing history from this launch or an earlier one.
    var isHistoryIncomplete: Bool { isDegraded || hasSetAsideCopies }

    static let corruptSnapshotPrefix = "app-usage-corrupt-"
    static let corruptJournalPrefix = "app-usage-journal-corrupt-"
    private static let schemaVersion = 2

    private static let corruptSnapshotPrefixBytes = Array(corruptSnapshotPrefix.utf8)
    private static let corruptJournalPrefixBytes = Array(corruptJournalPrefix.utf8)
    private static let jsonSuffixBytes = Array(".json".utf8)
    private static let jsonlSuffixBytes = Array(".jsonl".utf8)

    private static func isSetAsideCopyName(_ name: [UInt8]) -> Bool {
        SafeSetAsideScanner.matches(name, prefix: corruptSnapshotPrefixBytes, suffix: jsonSuffixBytes)
            || SafeSetAsideScanner.matches(name, prefix: corruptJournalPrefixBytes, suffix: jsonlSuffixBytes)
    }

    /// True when any unresolved `app-usage-corrupt-*.json` or
    /// `app-usage-journal-corrupt-*.jsonl` file exists in `directory`, or when
    /// the directory cannot be safely opened and read (failing closed on any
    /// error other than `ENOENT`).
    static func hasSetAsideCopies(in directory: URL) -> Bool {
        SafeSetAsideScanner.hasMatchingEntry(in: directory, matching: isSetAsideCopyName(_:))
    }

    /// Tracks whether `app-usage.json` exists on disk so fresh installs write
    /// their initial snapshot (preserving Day 1 `metadata.accurateFrom`) right
    /// away instead of waiting for 500 journal lines.
    private var hasSnapshotFile = false
    var onDidChange: (() -> Void)?

    init(directory: URL = SessionArchive.defaultDirectory,
         calendar: Calendar? = nil,
         now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent("app-usage.json")
        self.journal = JournalFile(url: directory.appendingPathComponent("app-usage-journal.jsonl"))
        self.now = now
        self.fixedCalendar = calendar
        self.cache = []
        self.metadata = AppUsageMetadata(accurateFrom: now())
        self.cache = load()
        if !isReadOnly {
            replayJournal()
        }
        if !isReadOnly {
            recoverSetAsideFiles()
        }
        self.hasSetAsideCopies = Self.hasSetAsideCopies(in: directory)
    }

    /// Processes that are the system talking to itself, never work the user
    /// did. `loginwindow` is the important one: it is frontmost for the whole
    /// time a screen is locked or asleep, so without this a night away reads as
    /// the day's busiest "app" — six hours at 80% of tracked time, measured.
    ///
    /// Idle trimming cannot catch it. Waking the Mac is itself input, so the
    /// idle timer has already reset by the time the stretch closes and only its
    /// tail is trimmed.
    static let systemProcesses: Set<String> = [
        "com.apple.loginwindow", "com.apple.ScreenSaver.Engine", "com.apple.screensaver", "com.apple.SecurityAgent",
        "com.apple.coreautha", "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.dock",
        "com.apple.Spotlight", "com.apple.WindowManager",
    ]

    /// Filtered on read rather than on write, so stretches already recorded
    /// stop distorting every total without rewriting the user's history file.
    var sessions: [AppUsageSession] {
        cache.filter { !AppUsageArchive.systemProcesses.contains($0.bundleID) }
    }

    /// Whether `sessions` would hold anything, without building the array: it
    /// stops at the first record that counts.
    var hasSessions: Bool {
        cache.contains { !AppUsageArchive.systemProcesses.contains($0.bundleID) }
    }

    /// The newest real name recorded for the app (not empty, not its bundle identifier), read from the end with no
    /// copy; nil for a system process, which `sessions` leaves out.
    func latestName(for bundleID: String) -> String? {
        Self.systemProcesses.contains(bundleID) ? nil
            : cache.last { $0.bundleID == bundleID && !$0.appName.isEmpty && $0.appName != bundleID }?.appName
    }

    /// Appends verbatim. Merging at write time destroyed the gap evidence that
    /// `AppSessionGrouper` needs, and made the threshold impossible to retune —
    /// grouping is now done non-destructively at display time instead.
    ///
    /// Returns whether the segment was kept. `AppUsageTracker.flush` needs to
    /// know: it used to advance the open segment's start unconditionally, so two
    /// flushes closer together than `minimumSegment` silently deleted the
    /// seconds between them.
    @discardableResult
    func record(_ session: AppUsageSession) -> Bool {
        guard !isReadOnly,
              session.seconds >= AppUsageConstants.minimumSegment else { return false }
        return persistMutation(.upsert(session)) { $0.append(session) }
    }

    /// Inserts a newly observed stretch or corrects the existing stretch with
    /// the same stable UUID. A late idle observation can therefore shorten (or
    /// remove) a previously saved checkpoint without leaving a duplicate tail.
    @discardableResult
    func checkpoint(_ session: AppUsageSession) -> Bool {
        guard !isReadOnly else { return false }
        if let index = cache.lastIndex(where: { $0.id == session.id }) {
            guard session.seconds >= AppUsageConstants.minimumSegment else {
                return persistMutation(.remove(session.id)) { $0.remove(at: index) }
            }
            guard cache[index] != session else { return true }
            return persistMutation(.upsert(session)) { $0[index] = session }
        }

        // There is nothing to persist or roll back for an unsaved stretch below
        // the noise floor; treating that as success lets the tracker complete an
        // explicit idle/suspend transition without inventing a file mutation.
        guard session.seconds >= AppUsageConstants.minimumSegment else { return true }
        return persistMutation(.upsert(session)) { $0.append(session) }
    }

    /// Records written before the clock was last changed, other than the ones that moved with it. Their times are
    /// the old clock's, so a later change must not take them for the running stretch's.
    private var settledBeforeClockChange: Set<UUID> = []

    /// The Mac's clock was changed by `delta` while the session over `stretch`, in the old clock's terms, was
    /// running. The session moves with the clock, and the app use inside it goes along: focus time is where the
    /// two meet, and left behind it would count for nothing. Nil when no session was running.
    func clockMoved(by delta: TimeInterval, during stretch: DateInterval?) {
        guard !isReadOnly else { return }
        var moved = Set<UUID>()
        var next: [AppUsageSession] = []
        next.reserveCapacity(cache.count + 1)
        var earliest: Date?
        for session in cache {
            guard let stretch, session.end > stretch.start, session.start < stretch.end,
                  !settledBeforeClockChange.contains(session.id) else {
                next.append(session)
                continue
            }
            // An app already open when the session began keeps its time before it.
            let began = max(session.start, stretch.start)
            let part = AppUsageSession(id: began > session.start ? UUID() : session.id,
                                       bundleID: session.bundleID, appName: session.appName,
                                       start: began.addingTimeInterval(delta), end: session.end.addingTimeInterval(delta),
                                       endReason: session.endReason)
            if part.id != session.id {
                var before = session
                before.end = began
                if before.seconds >= AppUsageConstants.minimumSegment { next.append(before) }
            }
            if part.seconds >= AppUsageConstants.minimumSegment { next.append(part) }
            moved.insert(part.id)
            earliest = min(earliest ?? session.start, min(session.start, part.start))
        }
        var saved = false
        if let earliest { saved = replaceAll(with: next, changedFrom: earliest) }
        settledBeforeClockChange = Set(cache.map(\.id))
        if saved {
            settledBeforeClockChange.subtract(moved)
            onDidChange?()
        }
    }

    /// Puts `sessions` in place of the whole history in one write, so a quit or a refused save leaves all of the
    /// change or none of it. The journal is folded in and cleared first: replayed over the new file, its older
    /// lines would undo part of the change. False, with nothing changed, when any step is refused.
    private func replaceAll(with sessions: [AppUsageSession], changedFrom start: Date) -> Bool {
        if journalEntries > 0 {
            guard compact(to: cache), journalEntries == 0 else { return false }
        }
        guard save(sessions: sessions) else { return false }
        cache = sessions
        revision += 1
        noteChange(from: start)
        return true
    }

    // MARK: - Queries

    /// Whether any ordinary app usage intersects `interval` before `cutoff`.
    /// `contains` stops at the first match and reads the backing cache directly,
    /// avoiding the full filtered-array allocation used by `sessions`.
    func containsUsage(in interval: DateInterval, before cutoff: Date) -> Bool {
        let upperBound = min(interval.end, cutoff)
        guard upperBound > interval.start else { return false }
        return cache.contains { session in
            !AppUsageArchive.systemProcesses.contains(session.bundleID)
                && session.end > interval.start
                && session.start < upperBound
        }
    }

    /// Reads `sessions`, not `cache`. This was the one query in the app that
    /// skipped the system-process filter, and it is the one behind the popover
    /// header: on a day with six hours of `loginwindow` the menu bar said
    /// "At the Mac 7h 47m" while the dashboard, which filters, said "1h 49m".
    ///
    /// Clipped to the day rather than filed under the segment's end, so a
    /// stretch running through midnight is split the way the dashboard already
    /// splits it instead of landing wholly on the later day.
    func totalToday() -> TimeInterval {
        guard let day = SessionRecord.dayBounds(now(), calendar: calendar) else { return 0 }
        return sessions.reduce(0) { total, session in
            let low = max(session.start, day.start)
            let high = min(session.end, day.end)
            return high > low ? total + high.timeIntervalSince(low) : total
        }
    }

    func sessions(for bundleID: String, limit: Int) -> [AppUsageSession] {
        cache.filter { $0.bundleID == bundleID }
            .sorted { $0.end > $1.end }
            .prefix(limit)
            .map { $0 }
    }

    // MARK: - Storage

    private func load() -> [AppUsageSession] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            // Transient file-read I/O error (not corrupt JSON): stay read-only
            // without moving an intact file aside.
            hadUnreadableRecords = true
            isReadOnly = true
            Diagnostics.log("app usage file could not be read; kept read-only: \(error)")
            return []
        }

        // Both attempts' errors are kept: the v1 fallback always fails on a v2
        // file with "expected an array", which hid why the envelope failed.
        let envelopeError: Error
        do {
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            metadata = envelope.metadata
            guard envelope.metadata.schemaVersion == Self.schemaVersion else {
                isReadOnly = true
                Diagnostics.log("app usage schema \(envelope.metadata.schemaVersion) is unsupported; opened read-only")
                return envelope.sessions
            }
            hasSnapshotFile = true
            return envelope.sessions
        } catch {
            envelopeError = error
        }

        let legacy: [AppUsageSession]
        do {
            legacy = try JSONDecoder().decode([AppUsageSession].self, from: data)
        } catch {
            return preserveCorruptFile(data, after: "as v2: \(envelopeError); as v1: \(error)")
        }

        let stamp = Int(now().timeIntervalSince1970)
        let backup = directory.appendingPathComponent("app-usage-v1-backup-\(stamp).json")
        do {
            try data.write(to: backup, options: .atomic)
            legacyBackupURL = backup
        } catch {
            isReadOnly = true
            Diagnostics.log("failed to preserve legacy app usage; source kept read-only: \(error)")
            return legacy
        }

        guard save(sessions: legacy) else {
            isReadOnly = true
            Diagnostics.log("failed to migrate app usage after backup; source kept read-only")
            return legacy
        }
        return legacy
    }

    /// What a file that does not read whole still holds: every record that reads by itself.
    private static func readableRecords(_ data: Data) -> [AppUsageSession] {
        JSONArrayScan.valueStart(of: "sessions", in: data) == nil
            ? SalvagedList<AppUsageSession>(list: data).records
            : SalvagedList<AppUsageSession>("sessions", in: data).records
    }

    private func preserveCorruptFile(_ data: Data, after decodeError: Any) -> [AppUsageSession] {
        hadUnreadableRecords = true
        let found = JSONArrayScan.value(of: "metadata", in: data)
            .flatMap { try? JSONDecoder().decode(AppUsageMetadata.self, from: $0) }
        let readable = Self.readableRecords(data)
        if let found, found.schemaVersion > Self.schemaVersion {
            metadata = found
            isReadOnly = true
            Diagnostics.log("app usage schema \(found.schemaVersion) is unsupported; opened read-only")
            return readable
        }
        // One damaged record costs that record alone: the file is kept whole
        // beside a fresh one that holds the rest.
        if !readable.isEmpty {
            if let found { metadata = found }
            let failure = UnreadableFile.recover(fileURL, prefix: Self.corruptSnapshotPrefix, at: now()) {
                save(sessions: readable) ? nil : "What could be read was not saved."
            }
            if let failure {
                isReadOnly = true
                Diagnostics.log("app usage damaged and not repaired; source kept read-only: \(failure)")
            }
            return readable
        }
        if let aside = UnreadableFile.setAside(fileURL, prefix: Self.corruptSnapshotPrefix,
                                               pathExtension: "json", at: now()) {
            Diagnostics.log("app usage unreadable, moved to \(aside.lastPathComponent): \(decodeError)")
        } else {
            isReadOnly = true
            Diagnostics.log("app usage unreadable and could not be preserved elsewhere; source kept read-only")
        }
        return []
    }

    @discardableResult
    private func save(sessions: [AppUsageSession]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            let envelope = Envelope(metadata: metadata, sessions: sessions)
            try JSONEncoder().encode(envelope).write(to: fileURL, options: .atomic)
            hasSnapshotFile = true
            return true
        } catch {
            Diagnostics.log("failed to write app usage: \(error)")
            return false
        }
    }

    /// Publishes a change only once it is durable: as one journal line, which
    /// needs nothing but the change, so the history is then changed in place;
    /// copying all of it first cost a full pass per checkpoint over history
    /// that is now uncapped. Once the journal is long, the whole history is
    /// also written as a fresh snapshot, which clears it. The line comes
    /// first even then: a journal that could not be cleared still ends on
    /// this change, and replaying it over the snapshot repeats the change
    /// instead of undoing it with the older lines before it.
    @discardableResult
    private func persistMutation(_ change: JournalChange,
                                 applying mutate: (inout [AppUsageSession]) -> Void) -> Bool {
        guard !isReadOnly else { return false }
        let touched: Date?
        switch change {
        case .upsert(let session):
            touched = min(session.start, cache.last { $0.id == session.id }?.start ?? session.start)
        case .remove(let id):
            touched = cache.last { $0.id == id }?.start
        }
        guard appendToJournal(change) else { return false }
        mutate(&cache)
        if !hasSnapshotFile {
            // Persist Day 1 metadata immediately without deleting the journal
            // so `accurateFrom` survives even if Day 1 never reaches compaction.
            _ = save(sessions: [])
        }
        if journalEntries >= AppUsageConstants.journalCompactionThreshold {
            _ = compact(to: cache)
        }
        revision += 1
        noteChange(from: touched)
        onDidChange?()
        return true
    }

    private func noteChange(from start: Date?) {
        noteReach(of: start ?? .distantPast)
        guard let start else { return }
        pendingChangeStart = min(pendingChangeStart ?? start, start)
    }

    /// The newest change that could have altered anything before `end`: a
    /// day's reading holds while this stays the same, however much newer app
    /// use arrives after it.
    func revision(reaching end: Date) -> Int {
        var low = 0
        var high = changeReach.count
        while low < high {
            let middle = (low + high) / 2
            if changeReach[middle].start < end { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? 0 : changeReach[low - 1].revision
    }

    /// Keeps only changes no later one reaches further back than, so starts
    /// and revisions both rise. Past the bound the two oldest become one that
    /// reaches as far back as either and is as new as both: a day may then be
    /// read again without need, never left stale.
    private func noteReach(of start: Date) {
        while let last = changeReach.last, last.start >= start { changeReach.removeLast() }
        changeReach.append((start, revision))
        if changeReach.count > Self.changeReachLimit {
            changeReach[1].start = changeReach[0].start
            changeReach.removeFirst()
        }
    }
    private static let changeReachLimit = 512

    /// The pending change window, cleared: the caller now covers it.
    func takePendingChangeStart() -> Date? {
        defer { pendingChangeStart = nil }
        return pendingChangeStart
    }

    private func appendToJournal(_ change: JournalChange) -> Bool {
        do {
            try journal.append(JSONEncoder().encode(change))
            journalEntries += 1
            return true
        } catch {
            Diagnostics.log("failed to append app usage: \(error)")
            return false
        }
    }

    /// Writes the whole history as the snapshot, then clears the journal it
    /// absorbed. If clearing fails, replaying those lines again is harmless.
    private func compact(to sessions: [AppUsageSession]) -> Bool {
        guard save(sessions: sessions) else { return false }
        if journal.remove() { journalEntries = 0 }
        return true
    }

    /// Applies the changes written since the snapshot.
    ///
    /// Every append ends its line, so a journal that does not end in a newline
    /// was cut short by its last write. That line alone may be torn: it is
    /// skipped and cut off, since the next append would otherwise join the
    /// torn bytes and be unreadable too. If it reads, only its newline is
    /// missing, and that is written. A complete line that does not read, such
    /// as one a newer build wrote, is kept: the lines that do read still apply,
    /// and once a snapshot holds them the journal is moved aside like any
    /// other unreadable history. Nothing reads a set-aside journal again, so
    /// it is never moved before that snapshot is written. If either step
    /// fails, the journal stays where the next launch replays it, and nothing
    /// more is written. So does a journal that is there but cannot be read:
    /// the next compaction would otherwise drop its lines with it.
    private func replayJournal() {
        guard let contents = journal.read() else {
            if FileManager.default.fileExists(atPath: journal.url.path) {
                hadUnreadableRecords = true
                isReadOnly = true
                Diagnostics.log("app usage journal exists but could not be read; kept in place read-only")
            }
            return
        }
        let replay = journal.replay(JournalChange.self, from: contents)
        var sessions: [AppUsageSession]
        if replay.changes.isEmpty {
            sessions = cache
        } else {
            var slots: [AppUsageSession?] = cache.map(Optional.some)
            var indexByID: [UUID: [Int]] = [:]
            indexByID.reserveCapacity(cache.count)
            for (i, item) in cache.enumerated() {
                indexByID[item.id, default: []].append(i)
            }
            for change in replay.changes {
                switch change {
                case .upsert(let session):
                    if let first = indexByID[session.id]?.first {
                        slots[first] = session
                    } else {
                        let idx = slots.count
                        slots.append(session)
                        indexByID[session.id] = [idx]
                    }
                case .remove(let id):
                    if let indices = indexByID.removeValue(forKey: id) {
                        for idx in indices { slots[idx] = nil }
                    }
                }
            }
            sessions = slots.compactMap { $0 }
        }
        let changed = sessions != cache
        cache = sessions
        journalEntries = contents.lines.count
        // If no snapshot file existed yet, preserve the earliest replayed start
        // as `accurateFrom` before any snapshot save (including early saves on
        // a corrupt journal line) so Day 1 usage is never downgraded to legacy.
        if !hasSnapshotFile, let earliest = sessions.map(\.start).min(), earliest < metadata.accurateFrom {
            metadata = AppUsageMetadata(schemaVersion: metadata.schemaVersion, accurateFrom: earliest)
        }
        if let unreadableLine = replay.unreadableLine {
            hadUnreadableRecords = true
            guard !changed || save(sessions: sessions),
                  let aside = UnreadableFile.setAside(journal.url, prefix: Self.corruptJournalPrefix,
                                                      pathExtension: "jsonl", at: now()) else {
                isReadOnly = true
                Diagnostics.log("app usage journal unreadable at line \(unreadableLine); kept in place read-only, since its readable lines could not be saved to a snapshot or it could not be set aside")
                return
            }
            journalEntries = 0
            Diagnostics.log("app usage journal unreadable at line \(unreadableLine); moved to \(aside.lastPathComponent)")
            return
        }
        // A short journal stays for the next launch: folding it in rewrites the
        // whole history, while its lines replay in milliseconds. One with no
        // snapshot beside it is folded in, so the first day is never only here.
        if !replay.changes.isEmpty,
           !hasSnapshotFile || journalEntries >= AppUsageConstants.journalCompactionThreshold {
            _ = compact(to: sessions)
        }
        // The next append must start on a line of its own. A journal that was
        // compacted away or moved aside needs nothing: the next append starts
        // a new one. If one left behind cannot be repaired, appending would
        // bury that record too.
        guard contents.lastWriteCut, FileManager.default.fileExists(atPath: journal.url.path) else { return }
        if replay.skippedTornLine {
            guard journal.dropTornLine(from: contents) else {
                isReadOnly = true
                Diagnostics.log("app usage journal ends in a torn line that could not be removed; kept read-only")
                return
            }
            Diagnostics.log("app usage journal ended in a torn line; cut it off", level: .info)
        } else if !journal.endLastLine(matching: contents) {
            isReadOnly = true
            Diagnostics.log("app usage journal's last line has no end and could not be given one; kept read-only")
        }
    }

    /// History set aside as unreadable is brought back once it reads again.
    ///
    /// This is how history went missing: a build that knew only the v1 format
    /// found a v2 file, could not read it and set it aside, and the newer build
    /// that came next started a fresh file beside it. Records are merged by id,
    /// so nothing is duplicated, and the file is renamed rather than deleted.
    /// The accuracy epoch is left alone: recovered records may predate it and
    /// are then shown as less certain, which is the honest reading.
    private func recoverSetAsideFiles() {
        guard case .opened(let dirFD) = SafeSetAsideScanner.openDirectory(at: directory) else { return }
        defer { close(dirFD) }
        guard case .entries(let rawNames) = SafeSetAsideScanner.listEntryNames(
            inDirectoryFD: dirFD,
            maxMatches: 256,
            matching: { SafeSetAsideScanner.matches($0, prefix: Self.corruptSnapshotPrefixBytes, suffix: Self.jsonSuffixBytes) }
        ) else {
            return
        }
        let sortedCandidates = rawNames
            .compactMap { bytes -> (name: String, bytes: [UInt8])? in
                guard let name = String(bytes: bytes, encoding: .utf8) else { return nil }
                return (name, bytes)
            }
            .sorted { $0.name < $1.name }
            .prefix(SafeSetAsideScanner.maxCandidateFiles)

        var remainingBudget = SafeSetAsideScanner.maxTotalBytes
        for candidate in sortedCandidates {
            guard remainingBudget > 0 else { break }
            let limit = min(SafeSetAsideScanner.maxSingleFileBytes, remainingBudget)
            guard case .data(let data) = SafeSetAsideScanner.readSafeRegularFile(
                inDirectoryFD: dirFD,
                nameBytes: candidate.bytes,
                maxBytes: limit
            ) else {
                Diagnostics.log("set-aside app usage \(candidate.name) was too large or not safe to read; left as it is")
                continue
            }
            remainingBudget -= data.count
            let recovered: [AppUsageSession]
            if let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
               envelope.metadata.schemaVersion == Self.schemaVersion {
                recovered = envelope.sessions
            } else if let legacy = try? JSONDecoder().decode([AppUsageSession].self, from: data) {
                recovered = legacy
            } else {
                continue
            }
            guard let returned = mergeMissing(recovered) else {
                recoveryFailure = .compaction
                Diagnostics.log("could not save recovered app usage records from \(candidate.name)")
                return
            }
            if returned > 0 {
                Diagnostics.log("recovered \(returned) app usage records from \(candidate.name)", level: .info)
            }
            let suffix = ".json"
            let withoutPrefix = candidate.name.dropFirst(Self.corruptSnapshotPrefix.count)
            let stem = withoutPrefix.hasSuffix(suffix)
                ? String(withoutPrefix.dropLast(suffix.count))
                : String(withoutPrefix)
            let renameResult = Self.renameRecoveredSetAsideFile(
                inDirectoryFD: dirFD,
                from: candidate.name,
                toStem: stem
            )
            if let error = renameResult.error {
                recoveryFailure = .rename
                Diagnostics.log(error)
            }
        }
    }

    /// Adds the records this history does not have, by id. How many there were, or nil when they could
    /// not be saved.
    private func mergeMissing(_ recovered: [AppUsageSession]) -> Int? {
        var known = Set(cache.map(\.id))
        let missing = recovered.filter { known.insert($0.id).inserted }
        guard !missing.isEmpty else { return 0 }
        let merged = (cache + missing).sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        guard compact(to: merged) else { return nil }
        cache = merged
        revision += 1
        noteChange(from: missing.map(\.start).min())
        return missing.count
    }

    /// Brings back every record the set-aside copies still hold whole, then moves the copies to
    /// `SettledCopies`, so what waited for a complete history goes on without the rest. The readable lines
    /// of a set-aside journal were applied before it was moved, so it holds nothing more.
    func settleSetAsideCopies() -> (broughtBack: Int, error: String?) {
        guard hasSetAsideCopies else { return (0, nil) }
        guard !isReadOnly else {
            return (0, "App use is read-only right now, so nothing was changed. Reopen Daybook to try again.")
        }
        guard case .opened(let dirFD) = SafeSetAsideScanner.openDirectory(at: directory) else {
            return (0, "The data folder couldn't be opened. Nothing was changed.")
        }
        defer { close(dirFD) }
        guard case .entries(let found) = SafeSetAsideScanner.listEntryNames(
            inDirectoryFD: dirFD, matching: Self.isSetAsideCopyName(_:)) else {
            return (0, "The data folder couldn't be read. Nothing was changed.")
        }
        var broughtBack = 0
        var settled: [String] = []
        for bytes in found {
            guard let name = String(bytes: bytes, encoding: .utf8) else { continue }
            if name.hasPrefix(Self.corruptSnapshotPrefix),
               case .data(let data) = SafeSetAsideScanner.readSafeRegularFile(
                   inDirectoryFD: dirFD, nameBytes: bytes, maxBytes: SafeSetAsideScanner.maxDedupSingleFileBytes) {
                guard let returned = mergeMissing(Self.readableRecords(data)) else {
                    return (broughtBack, "App use couldn't be saved. Check free space and folder access, then try again.")
                }
                broughtBack += returned
            }
            settled.append(name)
        }
        let failure = SettledCopies.move(settled, from: directory)
        hasSetAsideCopies = Self.hasSetAsideCopies(in: directory)
        if !hasSetAsideCopies {
            hadUnreadableRecords = false
            recoveryFailure = nil
        }
        if broughtBack > 0 { onDidChange?() }
        return (broughtBack, failure)
    }

    /// Renames a recovered `app-usage-corrupt-<stem>.json` file inside `dirFD`
    /// to a collision-free `app-usage-recovered-<stem>[-N].json` destination
    /// without overwriting an existing recovered copy. If the filesystem cannot
    /// guarantee exclusivity, leave the original in place for the next launch.
    static func renameRecoveredSetAsideFile(
        inDirectoryFD dirFD: Int32,
        from oldName: String,
        toStem stem: String,
        maxAttempts: Int = 100,
        renameExclusive: (Int32, UnsafePointer<CChar>, Int32, UnsafePointer<CChar>, UInt32) -> Int32 = renameatx_np
    ) -> (renamedTo: String?, error: String?) {
        let attempts = max(1, maxAttempts)
        enum StepOutcome {
            case succeeded
            case collision
            case failed(Int32)
        }
        for attempt in 1...attempts {
            let candidateName = attempt == 1
                ? "app-usage-recovered-\(stem).json"
                : "app-usage-recovered-\(stem)-\(attempt).json"
            let outcome: StepOutcome = oldName.withCString { oldCStr in
                candidateName.withCString { newCStr in
                    let rc = SafeSetAsideScanner.retryEINTR {
                        renameExclusive(dirFD, oldCStr, dirFD, newCStr, UInt32(RENAME_EXCL))
                    }
                    if rc == 0 { return .succeeded }
                    let err = errno
                    if err == EEXIST { return .collision }
                    return .failed(err)
                }
            }
            switch outcome {
            case .succeeded:
                return (candidateName, nil)
            case .collision:
                continue
            case .failed(let err):
                let reason = String(cString: strerror(err))
                return (nil, "could not rename recovered app usage file \(oldName) (errno \(err): \(reason))")
            }
        }
        return (nil, "could not rename recovered app usage file \(oldName): all \(attempts) recovered names already exist")
    }
}
