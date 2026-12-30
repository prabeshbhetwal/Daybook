import CryptoKit
import Foundation

/// Local-only session history. A plain Codable JSON file in Application Support —
/// `UserDefaults` is a preferences store and its old 50-record ring held about a
/// week, far too little for streaks. Nothing here is ever transmitted.
final class SessionArchive {

    private enum WriteResult {
        case success
        case failure(String)
    }

    private let directory: URL
    private let fileURL: URL
    /// Independent of the history itself. A new installation has neither file.
    static let savedHistoryMarker = ".sessions-saved"
    private var savedHistoryURL: URL { directory.appendingPathComponent(Self.savedHistoryMarker) }
    private var needsOwnerCheck = false
    private let now: () -> Date
    /// Nil follows `Calendar.current` dynamically so a live time zone change
    /// invalidates day caches instead of holding the launch zone; tests pass a
    /// fixed calendar explicitly.
    private let fixedCalendar: Calendar?
    private var lastTimeZoneIdentifier = TimeZone.current.identifier
    private var calendar: Calendar { fixedCalendar ?? .current }
    /// Nil keeps every record, which is what the app does. A number retires
    /// the oldest beyond it through the correction journal; checks use small
    /// ones to exercise that path.
    private let capacity: Int?
    /// Testable write boundary. Normal production instances leave this nil and
    /// use Foundation's atomic file replacement below.
    private let writeOverride: (([SessionRecord]) -> String?)?
    private var cache: [SessionRecord] {
        didSet {
            revision &+= 1
            cachedDayRecords.removeAll(keepingCapacity: true)
            derived.clear()
        }
    }
    private(set) var revision = 0
    /// True when an unreadable archive could not be set aside, or when the
    /// records that still read could not be written back over it. Its bytes
    /// are still in `sessions.json` and may be the only copy, so nothing is written.
    private(set) var isReadOnly = false
    /// True for the rest of this launch when `sessions.json` held records that
    /// could not be read, in part or in whole. `records` is then only what
    /// survived, so the absence of a record proves nothing: recovery that
    /// infers an outcome from a missing record (sidecar retention, sync and
    /// correction receipts, closing past goal days) waits for a launch whose
    /// history read whole.
    private(set) var hadUnreadableRecords = false
    /// Whether `records` may be missing records this launch could not read.
    /// Anything that would delete or conclude from an absent record checks it.
    var isDegraded: Bool { isReadOnly || hadUnreadableRecords }
    /// True when an unresolved set-aside copy (`sessions-unreadable-*.json` or
    /// `sessions-corrupt-*.json`) is present in the data folder, or when the
    /// folder could not be inspected. A relaunch after corruption reads the
    /// replacement `sessions.json` cleanly (`isDegraded == false`), so launch
    /// recovery checks this too until the set-aside copy is resolved.
    private(set) var hasSetAsideCopies = false
    /// Whether `records` may be incomplete either from this launch's load or
    /// from unresolved set-aside history left by an earlier launch.
    var isHistoryIncomplete: Bool { isDegraded || hasSetAsideCopies }

    /// Fail-closed outcome of scanning set-aside session history copies for
    /// record identities that sidecar metadata retention must preserve.
    enum SetAsideScanResult: Equatable {
        case ids(Set<UUID>)
        case holdAll
    }

    /// Record identities named in intact set-aside copies of damaged history,
    /// or `.holdAll` whenever any set-aside copy or the directory itself
    /// cannot be safely read and validated as a JSON array of objects carrying
    /// valid UUID `id` strings. Read once, on first use.
    private(set) lazy var setAsideRecordIDs: SetAsideScanResult = Self.scanSetAsideRecordIDs(in: directory)
    /// `sessions.json` is a link to somewhere that is not there now, such as a disk that is not connected.
    /// Nothing is written until it is back: a save would put a new file in place of the link.
    private(set) var isLinkBroken = false
    private var cachedDayRecords: [Date: [SessionRecord]] = [:]
    /// The totals and streaks, emptied by a record change and by a catalogue change (`dailyTotals` checks it).
    private var derived = ArchiveTotalsCache()

    init(directory: URL = SessionArchive.defaultDirectory,
         calendar: Calendar? = nil,
         now: @escaping () -> Date = Date.init,
         capacity: Int? = nil,
         writeOverride: (([SessionRecord]) -> String?)? = nil) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent("sessions.json")
        self.now = now
        self.fixedCalendar = calendar
        self.capacity = capacity
        self.writeOverride = writeOverride
        self.cache = []
        self.cache = load()
        self.hasSetAsideCopies = Self.hasSetAsideCopies(in: directory)
    }

    private func invalidateIfTimeZoneChanged() {
        guard fixedCalendar == nil else { return }
        let current = TimeZone.current.identifier
        guard current != lastTimeZoneIdentifier else { return }
        lastTimeZoneIdentifier = current
        cachedDayRecords.removeAll(keepingCapacity: true)
        derived.clear()
    }

    /// The live history folder: the app's own, unless launch found the folder
    /// from before the rename could not be moved (see `NameMigration`).
    static var defaultDirectory: URL {
        #if MAS_BUILD
        return namedDirectory
        #else
        return NameMigration.keptLegacyDirectory ?? namedDirectory
        #endif
    }

    static var namedDirectory: URL {
        supportDirectory.appendingPathComponent("Daybook", isDirectory: true)
    }

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    // MARK: - Storage

    var records: [SessionRecord] { cache }
    /// The actual archive location, also used by isolated native fixtures when
    /// presenting their Privacy settings. It never assumes the live data path.
    var dataDirectoryURL: URL { directory }

    /// Production capacity writes belong to SessionEngine, which can journal
    /// their metadata alongside the exact retired records. A source-only
    /// standalone archive may still retain independently when no metadata exists.
    var capacityRetirementHandler: ((SessionRecord) -> String?)?

    @discardableResult
    func append(_ record: SessionRecord) -> String? {
        if !capacityRetirements(adding: [record]).isEmpty {
            if let handler = capacityRetirementHandler { return handler(record) }
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent("correction-history.json").path) {
                return "History retirement requires its correction journal owner. No records were removed."
            }
        }
        // Publish only a durable candidate, including on ordinary append.
        return edit(adding: [record], allowsEviction: true)
    }

    /// The exact records the existing capacity rule would drop. This is not
    /// inferred from missing records, so reversible removal is never retirement.
    func capacityRetirements(removing expected: [SessionRecord] = [], adding additions: [SessionRecord]) -> [SessionRecord] {
        let expectedIDs = Set(expected.map(\.id))
        let replacements = Dictionary(uniqueKeysWithValues: additions.map { ($0.id, $0) })
        var candidate = cache.compactMap { record in
            expectedIDs.contains(record.id) ? replacements[record.id] : record
        }
        candidate += additions.filter { !expectedIDs.contains($0.id) }
        guard let capacity, candidate.count > capacity, candidate.count > cache.count else { return [] }
        return Array(candidate.prefix(candidate.count - capacity))
    }

    /// Saves a scoped edit as one candidate. Expected records act as a
    /// compare-and-swap guard, so an old Undo cannot overwrite a later edit.
    /// Replacements retain their array position; unrelated records never move.
    func edit(removing expected: [SessionRecord] = [], adding additions: [SessionRecord] = [],
              allowsEviction: Bool = false) -> String? {
        if let failure = validateEdit(removing: expected, adding: additions, allowsEviction: allowsEviction) {
            return failure
        }
        if allowsEviction, !capacityRetirements(removing: expected, adding: additions).isEmpty,
           FileManager.default.fileExists(atPath: directory.appendingPathComponent("correction-history.json").path) {
            return "Capacity edits must use the correction journal. No history was retired."
        }
        let expectedIDs = Set(expected.map(\.id))
        let replacements = Dictionary(uniqueKeysWithValues: additions.map { ($0.id, $0) })
        var candidate = cache.compactMap { record in
            expectedIDs.contains(record.id) ? replacements[record.id] : record
        }
        candidate += additions.filter { !expectedIDs.contains($0.id) }
        guard candidate != cache else { return nil }
        if let capacity, candidate.count > capacity, candidate.count > cache.count {
            candidate.removeFirst(candidate.count - capacity)
        }
        switch write(candidate) {
        case .success: cache = candidate; return nil
        case .failure(let detail): return detail
        }
    }

    func validateEdit(removing expected: [SessionRecord] = [], adding additions: [SessionRecord] = [],
                      allowsEviction: Bool = false) -> String? {
        if isReadOnly {
            return "Session history is read-only right now. Nothing was changed. Reopen Daybook to try again."
        }
        let expectedIDs = Set(expected.map(\.id))
        guard expectedIDs.count == expected.count,
              Set(additions.map(\.id)).count == additions.count else {
            return "The requested edit contains duplicate records."
        }
        for record in expected {
            guard cache.filter({ $0.id == record.id }).count == 1, cache.contains(record) else {
                return "This record changed since the action. Its newer changes were kept. Review the day, then try again."
            }
        }
        let retainedIDs = Set(cache.map(\.id)).subtracting(expectedIDs)
        guard !additions.contains(where: { retainedIDs.contains($0.id) }) else {
            return "The requested record already exists."
        }
        let replacements = Dictionary(uniqueKeysWithValues: additions.map { ($0.id, $0) })
        var candidate = cache.compactMap { record in
            expectedIDs.contains(record.id) ? replacements[record.id] : record
        }
        candidate += additions.filter { !expectedIDs.contains($0.id) }
        guard candidate != cache else { return nil }
        if let capacity, candidate.count > capacity, candidate.count > cache.count {
            guard allowsEviction else {
                return "History is full. This correction was not saved because it would remove other records. Remove a session you no longer need, then try again."
            }
            candidate.removeFirst(candidate.count - capacity)
        }
        return nil
    }

    /// Renames every record in a thread. Segments of one piece of work share a
    /// thread and a name, so renaming a stretch renames the work rather than
    /// splitting it into two differently-named halves. Returns whether anything
    /// changed, so a caller can skip a refresh it does not need.
    @discardableResult
    func rename(thread: UUID, to name: String) -> Bool {
        if case .applied = apply(.rename(name), toThread: thread) { return true }
        return false
    }

    /// Reclassifies every record in a thread. This is a correction to the
    /// record, so it moves the thread's time between the day's totals exactly
    /// as if it had been logged that way — including out of focus entirely when
    /// the correction is that it was rest.
    @discardableResult
    func setWorkType(_ workType: WorkType, forThread thread: UUID) -> Bool {
        if case .applied = apply(.workType(workType), toThread: thread) { return true }
        return false
    }

    /// Saves a complete candidate before exposing it through `records`. A
    /// correction therefore cannot claim success, change cache, or trigger a
    /// derived refresh when the durable write was refused.
    func apply(_ correction: SessionCorrection,
               toThread thread: UUID) -> SessionArchiveCorrectionResult {
        var candidate = cache
        var fields: [SessionArchiveCorrectionSnapshot.Fields] = []
        var changed = false

        for index in candidate.indices where candidate[index].threadID == thread {
            let record = candidate[index]
            switch correction {
            case .rename(let proposed):
                let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return .unchanged }
                guard record.name != trimmed else { continue }
                fields.append(.init(record: record))
                candidate[index].rename(to: trimmed)
                changed = true
            case .workType(let proposed):
                guard record.workType != proposed else { continue }
                fields.append(.init(record: record))
                candidate[index].recategorise(to: proposed)
                changed = true
            case .removed:
                // Removal, split and merge are journal transactions over whole
                // records, never a field edit; nothing to apply here.
                return .unchanged
            }
        }

        guard changed else { return .unchanged }
        switch write(candidate) {
        case .success:
            cache = candidate
            return .applied(.init(threadID: thread, correction: correction, fields: fields))
        case .failure(let error):
            return .failed(error)
        }
    }

    private func load() -> [SessionRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: fileURL.path)) != nil {
                isLinkBroken = true
                isReadOnly = true
                Diagnostics.log("archive is a link to a file that is not there; kept read-only")
            } else if FileManager.default.fileExists(atPath: savedHistoryURL.path) {
                noteMissingFile()
            } else {
                needsOwnerCheck = true
            }
            return []
        }
        var data: Data?
        do {
            data = try Data(contentsOf: fileURL)
            let records = try JSONDecoder().decode([SessionRecord].self, from: data ?? Data())
            rememberSavedHistory(records)
            return records
        } catch {
            // The file could not even be read (an I/O error, not bad JSON):
            // nothing is known about its records, so it is left as it is.
            guard data != nil else {
                isReadOnly = true
                Diagnostics.log("archive could not be read; kept read-only: \(error)")
                return []
            }
            // Whatever happens below, this launch sees only part of the
            // history at most, so nothing may be concluded from a gap in it.
            hadUnreadableRecords = true
            // Never wedge launch and never silently destroy history: move the bad
            // file aside so it can be inspected, and keep every record that
            // still reads. A file that is not a list of records at all (garbage,
            // or a newer format) keeps none. If it cannot be copied aside,
            // nothing is written over it: read-only.
            //
            // Order matters for a crash: a copy is set aside first and only then
            // is sessions.json replaced, atomically, by the records that read.
            // Whenever it stops, sessions.json holds either the original or the
            // recovered list, never nothing; an interrupted run is redone on the
            // next launch.
            let readable = data.flatMap(Self.readableRecords)?.compactMap(\.record) ?? []
            let manager = FileManager.default
            // A run that stopped after setting its copy aside, or whose write
            // keeps failing, already left this copy; one per launch would pile up.
            var aside = data.flatMap { Self.existingSetAsideCopy(in: directory, matching: $0) }
            let staging = directory.appendingPathComponent(".sessions-unreadable.partial")
            try? manager.removeItem(at: staging)
            // The bytes, not the file: a copy of a link would point at the file about to be written over.
            if aside == nil, let data, (try? data.write(to: staging)) != nil {
                aside = UnreadableFile.setAside(staging, prefix: Self.setAsidePrefix,
                                                pathExtension: "json", at: now())
            }
            guard let aside else {
                try? manager.removeItem(at: staging)
                isReadOnly = true
                Diagnostics.log("archive unreadable and could not be set aside; kept read-only: \(error)")
                return readable
            }
            Diagnostics.log("archive unreadable, copied to \(aside.lastPathComponent), "
                            + "\(readable.count) records still read: \(error)")
            // Written now, so a relaunch before the next save still shows them.
            // A refusal leaves the original in place, and nothing is written
            // over it this launch: a later save of the cache would replace the
            // original with a list it was never checked against. The next
            // launch reads the original again and retries.
            if case .failure(let detail) = write(readable) {
                isReadOnly = true
                Diagnostics.log("readable records not written back; kept read-only: \(detail)")
            }
            return readable
        }
    }

    /// Backfill older archives on a successful read. An intentionally emptied
    /// history no longer needs a marker. Never claim a failed first write saved anything.
    private func rememberSavedHistory(_ records: [SessionRecord]) {
        let marker = savedHistoryURL
        let marked = FileManager.default.fileExists(atPath: marker.path)
        if records.isEmpty {
            // Never recursively remove a directory occupying the marker's name.
            if marked && unlink(marker.path) != 0 { Diagnostics.log("could not clear the saved history marker") }
            return
        }
        guard !marked else { return }
        do {
            try Data().write(to: marker, options: .withoutOverwriting)
        } catch {
            Diagnostics.log("could not mark saved history: \(error)")
        }
    }

    /// Before markers existed the only evidence may be a single note or next
    /// step. Check the replayed sidecar once, after the live session and Undo
    /// owners are known, before retention can discard any of their writing.
    func checkMissingHistory(using metadata: SessionMetadataArchive, retaining owners: Set<UUID>) {
        guard needsOwnerCheck else { return }
        needsOwnerCheck = false
        guard metadata.hasUnmatchedHistory(outside: owners) else { return }
        noteMissingFile()
        hasSetAsideCopies = Self.hasSetAsideCopies(in: directory)
        setAsideRecordIDs = .holdAll
    }

    /// Leaves an empty set-aside file for a history that is not there, so this
    /// launch and later ones know there is a gap: the notes of the missing
    /// sessions are held, and Settings says so until the person settles it.
    private func noteMissingFile() {
        hadUnreadableRecords = true
        Diagnostics.log("archive is missing although sessions were kept before")
        guard Self.existingSetAsideCopy(in: directory, matching: Data()) == nil else { return }
        let staging = directory.appendingPathComponent(".sessions-unreadable.partial")
        try? FileManager.default.removeItem(at: staging)
        if (try? Data().write(to: staging)) == nil
            || UnreadableFile.setAside(staging, prefix: Self.setAsidePrefix, pathExtension: "json", at: now()) == nil {
            try? FileManager.default.removeItem(at: staging)
            // A new save could otherwise hide the gap from the next launch.
            isReadOnly = true
        }
    }

    /// One element of the archive, nil when that record alone cannot be read.
    private struct LenientRecord: Decodable {
        let record: SessionRecord?
        init(record: SessionRecord?) { self.record = record }
        init(from decoder: Decoder) throws { record = try? SessionRecord(from: decoder) }
    }

    /// Every element of a list of records, readable or not; nil when the data
    /// is not a list at all. A list cut short gives every whole element before
    /// the cut, and one unreadable element for whatever came after.
    private static func readableRecords(_ data: Data) -> [LenientRecord]? {
        let decoder = JSONDecoder()
        if let all = try? decoder.decode([LenientRecord].self, from: data) { return all }
        guard let scan = JSONArrayScan(data), !scan.elements.isEmpty else { return nil }
        let start = data.startIndex
        let whole = scan.elements.map { range in
            (try? decoder.decode(LenientRecord.self, from: data.subdata(in: (start + range.lowerBound)..<(start + range.upperBound))))
                ?? LenientRecord(record: nil)
        }
        return scan.isWhole ? whole : whole + [LenientRecord(record: nil)]
    }

    // MARK: - Settling set-aside copies

    /// What `settleSetAsideCopies` did.
    struct Settlement: Equatable {
        var broughtBack = 0
        /// Whole sessions left in the copies because they overlap work saved since.
        var overlapping = 0
    }

    /// Brings back every session the set-aside copies still hold whole, then moves the copies to
    /// `SettledCopies`, so what waited for a complete history goes on without the rest. `leaving` names the
    /// sessions the person removed or changed since, which must not return. `keepingNotes` is given every
    /// session there is once this is done, to keep what is held for the others before nothing holds it.
    func settleSetAsideCopies(leaving: Set<UUID>,
                              keepingNotes: (Set<UUID>) -> String? = { _ in nil }) -> (Settlement, error: String?) {
        var done = Settlement()
        guard !isReadOnly else {
            return (done, "Session history is read-only right now, so nothing was changed. Reopen Daybook to try again.")
        }
        guard case .opened(let dirFD) = SafeSetAsideScanner.openDirectory(at: directory) else {
            return (done, "The data folder couldn't be opened. Nothing was changed.")
        }
        defer { close(dirFD) }
        guard case .entries(let found) = SafeSetAsideScanner.listEntryNames(
            inDirectoryFD: dirFD, matching: Self.isSetAsideCopyName(_:)) else {
            return (done, "The data folder couldn't be read. Nothing was changed.")
        }
        var known = Set(cache.map(\.id)).union(leaving)
        var returning: [SessionRecord] = []
        // The newest copy of a session wins. If any copy cannot be inspected,
        // wait before accepting an older version or releasing absent owners' notes.
        let copies = SafeSetAsideScanner.inspectCopies(found, inDirectoryFD: dirFD, kind: "session history") { _, data in
            // A missing-history marker has no bytes. A damaged list contributes
            // just the records that still decode. Both originals are preserved.
            guard !data.isEmpty, let elements = Self.readableRecords(data) else { return }
            let records = elements.compactMap(\.record)
            let inCopy = Set(records.map(\.id))
            let since = cache.filter { !inCopy.contains($0.id) }
            for record in records where known.insert(record.id).inserted {
                if since.contains(where: { $0.start < record.end && record.start < $0.end }) {
                    done.overlapping += 1
                } else {
                    returning.append(record)
                }
            }
        }
        if let error = copies.error { return (Settlement(), error) }
        let candidate = returning.isEmpty ? cache : (cache + returning).sorted { $0.start < $1.start }
        if let failure = keepingNotes(Set(candidate.map(\.id))) { return (done, failure) }
        // Written even when nothing came back: a missing file must not read as missing again.
        if case .failure(let detail) = write(candidate) { return (done, detail) }
        if !returning.isEmpty { cache = candidate }
        done.broughtBack = returning.count
        let failure = SettledCopies.move(copies.names, from: directory)
        hasSetAsideCopies = Self.hasSetAsideCopies(in: directory)
        setAsideRecordIDs = Self.scanSetAsideRecordIDs(in: directory)
        if !hasSetAsideCopies { hadUnreadableRecords = false }
        return (done, failure)
    }

    /// Erases sessions from every copy of damaged history this app set aside, settled ones included. Every
    /// other byte stays as it was, and a copy that is not a list, or cannot be safely read, is left alone:
    /// nothing in it can be told apart. Returns whether every copy is clear of them, false too when a folder or
    /// a copy could not be opened just now.
    func eraseFromSetAsideCopies(_ ids: Set<UUID>) -> Bool {
        guard !ids.isEmpty else { return true }
        var cleared = true, changed = false
        for folder in [directory, SettledCopies.folder(in: directory)] {
            let dirFD: Int32
            switch SafeSetAsideScanner.openDirectory(at: folder) {
            case .opened(let opened): dirFD = opened
            case .missing: continue
            case .failed: cleared = false; continue
            }
            defer { close(dirFD) }
            guard case .entries(let names) = SafeSetAsideScanner.listEntryNames(
                inDirectoryFD: dirFD, matching: { name in
                    Self.isSetAsideCopyName(name)
                        || SessionMetadataArchive.setAsidePrefixes.contains { name.starts(with: $0.utf8) }
                }) else { cleared = false; continue }
            for nameBytes in names {
                let read = SafeSetAsideScanner.readSafeRegularFile(
                    inDirectoryFD: dirFD, nameBytes: nameBytes,
                    maxBytes: SafeSetAsideScanner.maxDedupSingleFileBytes)
                if case .unreadable = read { cleared = false }
                guard case .data(let data) = read, let name = String(bytes: nameBytes, encoding: .utf8),
                    let kept = name.hasSuffix(".jsonl") ? Self.erasingLines(ids, from: data)
                        : Self.erasing(ids, from: data) else { continue }
                do {
                    try kept.write(to: folder.appendingPathComponent(name), options: .atomic)
                    changed = true
                } catch {
                    cleared = false
                    Diagnostics.log("a removed session could not be erased from \(name): \(error)")
                }
            }
        }
        if changed { setAsideRecordIDs = Self.scanSetAsideRecordIDs(in: directory) }
        return cleared
    }

    /// A journal without what its lines say about any of `ids`; nil when they say nothing. One line can hold
    /// changes to several sessions, and the others keep theirs. A damaged line that names one goes whole:
    /// nothing in it can be told apart.
    private static func erasingLines(_ ids: Set<UUID>, from data: Data) -> Data? {
        var changed = false
        var kept: [Data] = []
        for slice in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            let line = Data(slice)
            let text = String(decoding: line, as: UTF8.self).uppercased()
            guard ids.contains(where: { text.contains($0.uuidString) }) else {
                kept.append(line)
                continue
            }
            let rest = SessionMetadataArchive.journalLine(line, without: ids)
            if rest != line { changed = true }
            if let rest { kept.append(rest) }
        }
        return changed ? Data(kept.joined(separator: [UInt8(ascii: "\n")])) : nil
    }

    /// Nil when nothing in `data` names any of `ids`, or when it is not a list.
    private static func erasing(_ ids: Set<UUID>, from data: Data) -> Data? {
        struct Identity: Decodable {
            let id: UUID?
            let recordID: UUID?
        }
        guard let scan = JSONArrayScan(data) else { return nil }
        let start = data.startIndex, decoder = JSONDecoder()
        var dropped = Set<Int>()
        for (index, range) in scan.elements.enumerated() {
            let element = data.subdata(in: (start + range.lowerBound)..<(start + range.upperBound))
            if let identity = try? decoder.decode(Identity.self, from: element),
               let id = identity.id ?? identity.recordID, ids.contains(id) {
                dropped.insert(index)
            }
        }
        guard !scan.isWhole else { return dropped.isEmpty ? nil : scan.removing(dropped, from: data) }
        // The session the cut fell in may be one of them, in part.
        let end = scan.elements.last?.upperBound ?? 0
        let tail = String(decoding: data[(start + end)...], as: UTF8.self).uppercased()
        let tailNamesOne = ids.contains { tail.contains($0.uuidString) }
        guard !dropped.isEmpty || tailNamesOne else { return nil }
        guard tailNamesOne else { return scan.removing(dropped, from: data) }
        let whole = data.subdata(in: start..<(start + end))
        return JSONArrayScan(whole)?.removing(dropped, from: whole)
    }

    /// Names the copy of an unreadable archive this build sets aside after
    /// keeping its readable records. Earlier builds used `sessions-corrupt-`
    /// and kept none, so the Recovery note can tell the two apart.
    static let setAsidePrefix = "sessions-unreadable-"

    /// Copies an earlier build set aside, keeping none of their records.
    static let legacySetAsidePrefix = "sessions-corrupt-"

    private static let setAsidePrefixBytes = Array(setAsidePrefix.utf8)
    private static let legacySetAsidePrefixBytes = Array(legacySetAsidePrefix.utf8)
    private static let jsonSuffixBytes = Array(".json".utf8)

    private static func isSetAsideCopyName(_ name: [UInt8]) -> Bool {
        SafeSetAsideScanner.matches(name, prefix: setAsidePrefixBytes, suffix: jsonSuffixBytes)
            || SafeSetAsideScanner.matches(name, prefix: legacySetAsidePrefixBytes, suffix: jsonSuffixBytes)
    }

    /// True when any unresolved `sessions-unreadable-*.json` or
    /// `sessions-corrupt-*.json` file exists in `directory`, or when the
    /// directory cannot be safely opened and read (failing closed on any error
    /// other than `ENOENT`).
    static func hasSetAsideCopies(in directory: URL) -> Bool {
        SafeSetAsideScanner.hasMatchingEntry(in: directory, matching: isSetAsideCopyName(_:))
    }

    /// Fails closed (`.holdAll`) whenever the directory cannot be safely
    /// inspected (other than `ENOENT`), any matching set-aside copy fails
    /// regular-file/ownership/hardlink/size/count checks or cannot be read, or
    /// any matching copy is not an intact JSON array whose every element is a
    /// JSON object carrying a valid UUID `"id"` string.
    static func scanSetAsideRecordIDs(in directory: URL) -> SetAsideScanResult {
        switch SafeSetAsideScanner.openDirectory(at: directory) {
        case .missing:
            return .ids([])
        case .failed:
            return .holdAll
        case .opened(let dirFD):
            defer { close(dirFD) }
            guard case .entries(let matchingNames) = SafeSetAsideScanner.listEntryNames(
                inDirectoryFD: dirFD,
                maxMatches: SafeSetAsideScanner.maxCandidateFiles + 1,
                matching: isSetAsideCopyName(_:)
            ) else {
                return .holdAll
            }
            guard !matchingNames.isEmpty else { return .ids([]) }
            guard matchingNames.count <= SafeSetAsideScanner.maxCandidateFiles else { return .holdAll }
            var ids = Set<UUID>()
            var remainingBudget = SafeSetAsideScanner.maxTotalBytes
            for nameBytes in matchingNames {
                let limit = min(SafeSetAsideScanner.maxSingleFileBytes, remainingBudget)
                guard case .data(let data) = SafeSetAsideScanner.readSafeRegularFile(
                    inDirectoryFD: dirFD,
                    nameBytes: nameBytes,
                    maxBytes: limit
                ) else {
                    return .holdAll
                }
                remainingBudget -= data.count
                guard let fileIDs = validatedRecordIDs(in: data) else {
                    return .holdAll
                }
                ids.formUnion(fileIDs)
            }
            return .ids(ids)
        }
    }

    private static func validatedRecordIDs(in data: Data) -> Set<UUID>? {
        guard let json = try? JSONSerialization.jsonObject(with: data, options: []),
              let array = json as? [Any] else {
            return nil
        }
        var ids = Set<UUID>()
        ids.reserveCapacity(array.count)
        for element in array {
            guard let object = element as? [String: Any],
                  let idString = object["id"] as? String,
                  let id = UUID(uuidString: idString) else {
                return nil
            }
            ids.insert(id)
        }
        return ids
    }

    static func existingSetAsideCopy(
        in directory: URL,
        matching original: Data,
        dedupSingleFileLimit: Int = SafeSetAsideScanner.maxDedupSingleFileBytes,
        dedupTotalLimit: Int = SafeSetAsideScanner.maxDedupTotalBytes
    ) -> URL? {
        guard original.count <= dedupSingleFileLimit else { return nil }
        guard case .opened(let dirFD) = SafeSetAsideScanner.openDirectory(at: directory) else { return nil }
        defer { close(dirFD) }
        guard case .entries(let matchingNames) = SafeSetAsideScanner.listEntryNames(
            inDirectoryFD: dirFD,
            maxMatches: SafeSetAsideScanner.maxCandidateFiles,
            matching: { SafeSetAsideScanner.matches($0, prefix: setAsidePrefixBytes, suffix: jsonSuffixBytes) }
        ) else {
            return nil
        }
        guard !matchingNames.isEmpty else { return nil }
        let originalDigest = SHA256.hash(data: original)
        var remainingBudget = dedupTotalLimit
        for nameBytes in matchingNames {
            guard remainingBudget >= original.count else { break }
            guard case .digest(let candidateDigest) = SafeSetAsideScanner.sha256SafeRegularFile(
                inDirectoryFD: dirFD,
                nameBytes: nameBytes,
                expectedSize: original.count,
                remainingBudget: &remainingBudget
            ) else {
                continue
            }
            if candidateDigest == originalDigest, let name = String(bytes: nameBytes, encoding: .utf8) {
                return directory.appendingPathComponent(name)
            }
        }
        return nil
    }

    /// How many of a set-aside archive's records could not be read, so the
    /// Recovery note can say so; nil when it was not a list of records at all. A
    /// list cut short counts one more for whatever the cut took.
    static func unreadableRecords(inSetAside url: URL) -> (unreadable: Int, total: Int)? {
        let parent = url.deletingLastPathComponent()
        let nameBytes = Array(url.lastPathComponent.utf8)
        guard case .opened(let dirFD) = SafeSetAsideScanner.openDirectory(at: parent) else { return nil }
        defer { close(dirFD) }
        guard case .data(let data) = SafeSetAsideScanner.readSafeRegularFile(
            inDirectoryFD: dirFD,
            nameBytes: nameBytes,
            maxBytes: SafeSetAsideScanner.maxSingleFileBytes
        ), let elements = readableRecords(data) else { return nil }
        return (elements.filter { $0.record == nil }.count, elements.count)
    }

    private func write(_ candidate: [SessionRecord]) -> WriteResult {
        guard !isLinkBroken else {
            return .failure("The sessions file is on a disk that isn't connected, so nothing is being saved to it. "
                            + "Connect the disk, then reopen Daybook.")
        }
        guard !isReadOnly else {
            return .failure("Session history couldn't be read or set aside, so it isn't being changed. "
                            + "Reveal Data Folder in Settings › Privacy & Data shows where it is.")
        }
        if let detail = writeOverride?(candidate) { return .failure(detail) }
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(candidate)
            // An atomic write replaces a link with a file; the file it points at is the one to replace.
            let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: fileURL.path)) != nil
            try data.write(to: isLink ? fileURL.resolvingSymlinksInPath() : fileURL, options: .atomic)
            rememberSavedHistory(candidate)
            return .success
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - Queries

    /// Every record with work on this day, not merely those that ended on it.
    /// A session that ran through midnight belongs to both days it touched.
    func records(on date: Date) -> [SessionRecord] {
        invalidateIfTimeZoneChanged()
        let day = calendar.startOfDay(for: date)
        if let records = cachedDayRecords[day] { return records }
        let records = cache.filter { $0.workSeconds(on: day, calendar: calendar) > 0 }
        // Bound queries from arbitrarily wide History navigation. The archive
        // itself remains authoritative and unchanged by this derived cache.
        if cachedDayRecords.count >= 128 { cachedDayRecords.removeAll(keepingCapacity: true) }
        cachedDayRecords[day] = records
        return records
    }

    /// Focused seconds attributable to a day, with cross-midnight sessions split
    /// between the days they cover rather than heaped on the later one. Breaks
    /// are excluded: they are recorded so a gap can be explained, not so it can
    /// be counted.
    func workSeconds(on date: Date) -> TimeInterval {
        records(on: date).reduce(0) { total, record in
            guard record.countsAsFocus else { return total }
            return total + record.workSeconds(on: date, calendar: calendar)
        }
    }

    func todayTotal() -> TimeInterval {
        workSeconds(on: now())
    }

    func sessionsToday() -> Int { threadCount(on: now()) }

    func longestToday() -> TimeInterval { longestThread(on: now())?.seconds ?? 0 }

    /// Sessions with work on a day, a session being a thread: work that was
    /// resumed after breaks counts once, however many stretches it took. The
    /// KPI, the hero, the calendar and the Sessions card all count this way,
    /// so "7 sessions" and "1 session · 7 stretches" can no longer share a
    /// screen.
    func threadCount(on date: Date) -> Int {
        Set(records(on: date).filter { $0.countsAsFocus }.map(\.threadID)).count
    }

    /// The thread that contributed most work to a day, with the day's seconds
    /// and the intent its last stretch carried. A thread split by midnight is
    /// judged on its share of this day.
    func longestThread(on date: Date)
        -> (threadID: UUID, name: String, workType: WorkType, seconds: TimeInterval)? {
        var totals: [UUID: (name: String, workType: WorkType, seconds: TimeInterval, first: Date)] = [:]
        for record in records(on: date) where record.countsAsFocus {
            let name = record.name.allSatisfy(\.isWhitespace) ? "" : record.name
            var entry = totals[record.threadID] ?? (name, record.workType, 0, record.start)
            entry.seconds += record.workSeconds(on: date, calendar: calendar)
            if !name.isEmpty, record.start >= entry.first { entry.name = name }
            entry.first = min(entry.first, record.start)
            totals[record.threadID] = entry
        }
        // Ties go to the earlier thread, so the answer cannot change between
        // two refreshes of the same day.
        guard let best = totals.max(by: {
            ($0.value.seconds, $1.value.first) < ($1.value.seconds, $0.value.first)
        }), best.value.seconds > 0 else { return nil }
        return (best.key, best.value.name, best.value.workType, best.value.seconds)
    }

    /// One thread's archived work on a day — what its running stretch adds to.
    func threadWork(_ threadID: UUID, on date: Date) -> TimeInterval {
        records(on: date).reduce(0) { total, record in
            guard record.threadID == threadID, record.countsAsFocus else { return total }
            return total + record.workSeconds(on: date, calendar: calendar)
        }
    }

    /// Focused seconds per day across the whole archive, cross-midnight work
    /// split. Built in one pass because the streak walks need every day at once.
    private func dailyTotals() -> [Date: TimeInterval] {
        invalidateIfTimeZoneChanged()
        derived.dropIfCatalogueChanged()
        if let cached = derived.dailyTotals { return cached }
        var totals: [Date: TimeInterval] = [:]
        for record in cache where record.countsAsFocus {
            var cursor = calendar.startOfDay(for: record.start)
            let last = calendar.startOfDay(for: record.end)
            // Bounded so a single corrupt record with a wild end date cannot
            // spin here. Legacy data predates the span cap and can be long, but
            // nothing legitimate covers a year.
            var guardRail = 0
            while cursor <= last, guardRail < 400 {
                guardRail += 1
                let share = record.workSeconds(on: cursor, calendar: calendar)
                if share > 0 { totals[cursor, default: 0] += share }
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = calendar.startOfDay(for: next)
            }
        }
        derived.dailyTotals = totals
        return totals
    }

    /// Seven bars ending today, oldest first.
    func weekBars() -> [DayBar] {
        let today = calendar.startOfDay(for: now())
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.dateFormat = "EEEEE"          // single-letter weekday

        let totals = dailyTotals()
        return (0..<7).reversed().compactMap { offset in
            guard let candidate = calendar.date(byAdding: .day, value: -offset, to: today) else {
                return nil
            }
            let day = calendar.startOfDay(for: candidate)
            // A stored length no session can have (a corrupted file can hold
            // 1e300) draws no bar instead of trapping on every refresh.
            let seconds = DurationText.wholeSeconds(totals[day] ?? 0) ?? 0
            return DayBar(id: day,
                          label: formatter.string(from: day),
                          minutes: seconds / 60,
                          isToday: offset == 0)
        }
    }

    /// What a day must reach to join the streak. Set from the preference;
    /// the shipped default until then. Both streak caches were counted under
    /// the old minimum, so a change drops them.
    var streakMinimum: TimeInterval = FocusConstants.streakMinimum {
        didSet {
            guard streakMinimum != oldValue else { return }
            derived.bestStreak = nil
            derived.currentStreak = nil
        }
    }
    /// How far back activity suggestions look, in days. A preference.
    var quickStartWindowDays: Int = FocusConstants.quickStartWindowDays

    /// Consecutive days meeting `streakMinimum`. A streak ending yesterday still
    /// counts today, so today's zero does not erase it before the first session —
    /// which is exactly when the number needs to be motivating.
    /// - Parameter inFlight: seconds banked by a session that is still running.
    ///   Counted toward today, so the streak does not read 0 while you are working —
    ///   which is demoralising at exactly the moment the number exists to motivate.
    func currentStreak(includingToday inFlight: TimeInterval = 0,
                       liveByDay: [Date: TimeInterval] = [:]) -> Int {
        let totals = dailyTotals()
        let today = calendar.startOfDay(for: now())
        let qualifies = (totals[today] ?? 0) + max(0, inFlight) >= streakMinimum
        if liveByDay.isEmpty,
           let cached = derived.currentStreak, cached.day == today, cached.qualifiesToday == qualifies {
            return cached.count
        }
        var cursor = today
        if !qualifies {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor) else {
                return 0
            }
            cursor = calendar.startOfDay(for: yesterday)
        }

        var streak = 0
        while cursor == today ? qualifies : ((totals[cursor] ?? 0) + max(0, liveByDay[cursor] ?? 0)) >= streakMinimum {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = calendar.startOfDay(for: previous)
        }
        if liveByDay.isEmpty {
            derived.currentStreak = (today, qualifies, streak)
        }
        return streak
    }

    /// The longest run of qualifying days ever recorded. A streak cannot be
    /// called a record without knowing what the record was.
    /// - Parameter inFlight: seconds banked by a session that is still running,
    ///   counted toward today as `currentStreak(includingToday:)` counts them.
    ///   The run through today is the only one they can lengthen, and that run
    ///   is the current streak, so the record is never shorter than the streak
    ///   beside it: the session that set a record read "13 days, best 12".
    ///   At 0 it is the record finished sessions hold, the one to beat.
    func bestStreak(includingToday inFlight: TimeInterval = 0,
                    liveByDay: [Date: TimeInterval] = [:]) -> Int {
        max(finishedBestStreak(), currentStreak(includingToday: inFlight, liveByDay: liveByDay))
    }

    private func finishedBestStreak() -> Int {
        // The injected calendar, not `Calendar.current`: an archive built for a
        // test in another time zone was silently bucketing by the host's days.
        let totals = dailyTotals()   // first, so a catalogue change has emptied the cache before it is read
        if let cached = derived.bestStreak { return cached }
        let qualifying = totals
            .filter { $0.value >= streakMinimum }
            .keys
            .sorted()
        var best = 0
        var run = 0
        var previous: Date?
        for day in qualifying {
            if let previous,
               let next = calendar.date(byAdding: .day, value: 1, to: previous),
               calendar.isDate(next, inSameDayAs: day) {
                run += 1
            } else {
                run = 1
            }
            best = max(best, run)
            previous = day
        }
        derived.bestStreak = best
        return best
    }

    /// Focused seconds by the same local time a week ago. A record later that
    /// day cannot supply a comparison for the part of the day that's elapsed.
    func focusedSameWeekdayLastWeek() -> TimeInterval? {
        guard let then = calendar.date(byAdding: .day, value: -7, to: now()) else { return nil }
        let start = calendar.startOfDay(for: then)
        let comparable = records(on: then).filter { $0.start < then && $0.end > start }
        guard !comparable.isEmpty else { return nil }
        return comparable.filter(\.countsAsFocus).reduce(0) { total, record in
            total + record.workSeconds(in: (start: start, end: then))
        }
    }

    /// Most-used (work type, intent) pairs from the recent window, most frequent
    /// first, ties broken by recency. Computed, never configured.
    func quickStarts(limit: Int) -> [QuickStart] {
        let cutoff = now().addingTimeInterval(-Double(quickStartWindowDays) * 86_400)
        var tally: [String: (item: QuickStart, count: Int, last: Date)] = [:]

        // Only names a person gave. An automatic session carries its rule's
        // name, usually a category's, which the category picker already offers.
        for record in cache where record.end >= cutoff && !record.isAuto && !record.name.allSatisfy(\.isWhitespace) {
            let key = "\(record.workType.rawValue)|\(record.name)"
            let existing = tally[key]
            tally[key] = (item: QuickStart(id: key, name: record.name, workType: record.workType),
                          count: (existing?.count ?? 0) + 1,
                          last: max(existing?.last ?? .distantPast, record.end))
        }

        return tally.values
            .sorted { $0.count == $1.count ? $0.last > $1.last : $0.count > $1.count }
            .prefix(limit)
            .map(\.item)
    }
}

/// Hardened POSIX directory enumeration and bounded regular-file reading for
/// set-aside recovery files (`SessionArchive` and `AppUsageArchive`).
/// Never follows symlinks, never blocks on FIFOs/devices, enforces owner-only
/// single-link regular files, and bounds file count and byte budgets.
enum SafeSetAsideScanner {
    static let maxCandidateFiles = 32
    static let maxSingleFileBytes = 64 * 1024 * 1024
    static let maxTotalBytes = 128 * 1024 * 1024
    static let maxDedupSingleFileBytes = 256 * 1024 * 1024
    static let maxDedupTotalBytes = 512 * 1024 * 1024
    static let streamChunkBytes = 64 * 1024

    enum DirectoryOpenResult {
        case opened(Int32)
        case missing
        case failed
    }

    enum EntriesResult {
        case entries([[UInt8]])
        case failed
    }

    enum FileReadResult {
        case data(Data)
        case rejected
        case tooLarge
        case unreadable
    }

    enum FileHashResult: Equatable {
        case digest(SHA256Digest)
        case rejected
        case tooLarge
        case unreadable
    }

    static func retryEINTR<T: SignedInteger>(_ call: () -> T) -> T {
        while true {
            let result = call()
            if result >= 0 || errno != EINTR { return result }
        }
    }

    static func matches(_ name: [UInt8], prefix: [UInt8], suffix: [UInt8]) -> Bool {
        guard name.count >= prefix.count + suffix.count else { return false }
        return name.starts(with: prefix) && name.suffix(suffix.count).elementsEqual(suffix)
    }

    private static func normalizedDirectoryPath(_ url: URL) -> String {
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    static func openDirectory(at directory: URL) -> DirectoryOpenResult {
        let path = normalizedDirectoryPath(directory)
        let fd = retryEINTR { open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else {
            return errno == ENOENT ? .missing : .failed
        }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            close(fd)
            return .failed
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return .opened(fd)
    }

    static func hasMatchingEntry(in directory: URL, matching predicate: ([UInt8]) -> Bool) -> Bool {
        switch openDirectory(at: directory) {
        case .missing:
            return false
        case .failed:
            return true
        case .opened(let dirFD):
            defer { close(dirFD) }
            let dupFD = retryEINTR { fcntl(dirFD, F_DUPFD_CLOEXEC, 0) }
            guard dupFD >= 0 else { return true }
            guard let stream = fdopendir(dupFD) else {
                close(dupFD)
                return true
            }
            defer { closedir(stream) }
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno == 0 { return false }
                    if errno == EINTR { continue }
                    return true
                }
                let raw = entryNameBytes(entry.pointee)
                if raw == [0x2E] || raw == [0x2E, 0x2E] { continue }
                if predicate(raw) { return true }
            }
        }
    }

    static func listEntryNames(inDirectoryFD dirFD: Int32,
                               maxMatches: Int? = nil,
                               matching predicate: ([UInt8]) -> Bool) -> EntriesResult {
        let dupFD = retryEINTR { fcntl(dirFD, F_DUPFD_CLOEXEC, 0) }
        guard dupFD >= 0 else { return .failed }
        guard let stream = fdopendir(dupFD) else {
            close(dupFD)
            return .failed
        }
        defer { closedir(stream) }
        var names: [[UInt8]] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno == 0 { return .entries(names) }
                if errno == EINTR { continue }
                return .failed
            }
            let raw = entryNameBytes(entry.pointee)
            if raw == [0x2E] || raw == [0x2E, 0x2E] { continue }
            guard predicate(raw) else { continue }
            names.append(raw)
            if let maxMatches, names.count >= maxMatches {
                return .entries(names)
            }
        }
    }

    /// Inspect the bytes before letting a manual recovery move any names.
    /// An unsafe, oversized or inaccessible source is still outstanding, even
    /// when the enclosing directory allows renaming it.
    static func inspectCopies(_ found: [[UInt8]], inDirectoryFD dirFD: Int32, kind: String,
                              inspect: (String, Data) -> Void) -> (names: [String], error: String?) {
        var names: [String] = []
        for bytes in found.sorted(by: { $1.lexicographicallyPrecedes($0) }) {
            guard let name = String(bytes: bytes, encoding: .utf8),
                  case .data(let data) = readSafeRegularFile(inDirectoryFD: dirFD, nameBytes: bytes,
                                                             maxBytes: maxDedupSingleFileBytes) else { continue }
            inspect(name, data)
            names.append(name)
        }
        let skipped = found.count - names.count
        guard skipped > 0 else { return (names, nil) }
        let what = skipped == 1 ? "copy" : "copies"
        return ([], "\(skipped) \(kind) \(what) couldn't be read. The originals are still in place. Check file access and try again.")
    }

    static func readSafeRegularFile(inDirectoryFD dirFD: Int32,
                                    nameBytes: [UInt8],
                                    maxBytes: Int,
                                    expectedSize: Int? = nil) -> FileReadResult {
        guard maxBytes >= 0, !nameBytes.isEmpty, !nameBytes.contains(0) else { return .rejected }
        var cName = nameBytes.map { CChar(bitPattern: $0) }
        cName.append(0)
        let fd = cName.withUnsafeBufferPointer { buf -> Int32 in
            guard let base = buf.baseAddress else { return -1 }
            return retryEINTR { openat(dirFD, base, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK) }
        }
        guard fd >= 0 else {
            return errno == ELOOP ? .rejected : .unreadable
        }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var info = stat()
        guard fstat(fd, &info) == 0 else { return .unreadable }
        guard (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(),
              info.st_nlink == 1 else {
            return .rejected
        }
        guard info.st_size >= 0 else { return .unreadable }
        let fileSize = UInt64(info.st_size)
        if fileSize > UInt64(maxBytes) { return .tooLarge }
        if let expectedSize, fileSize != UInt64(expectedSize) { return .rejected }

        let readCap = maxBytes + 1
        var collected = Data()
        collected.reserveCapacity(min(Int(fileSize), maxBytes))
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let remaining = readCap - collected.count
            guard remaining > 0 else { return .tooLarge }
            let request = min(chunk.count, remaining)
            let count: Int = chunk.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return -1 }
                return retryEINTR { read(fd, base, request) }
            }
            if count > 0 {
                collected.append(contentsOf: chunk[..<count])
                if collected.count > maxBytes { return .tooLarge }
            } else if count == 0 {
                if let expectedSize, collected.count != expectedSize { return .rejected }
                return .data(collected)
            } else {
                return .unreadable
            }
        }
    }

    static func sha256SafeRegularFile(inDirectoryFD dirFD: Int32,
                                      nameBytes: [UInt8],
                                      expectedSize: Int,
                                      remainingBudget: inout Int,
                                      readChunk: (Int32, UnsafeMutableRawPointer, Int) -> Int = read) -> FileHashResult {
        guard expectedSize >= 0, !nameBytes.isEmpty, !nameBytes.contains(0) else { return .rejected }
        guard expectedSize <= remainingBudget else { return .tooLarge }
        var cName = nameBytes.map { CChar(bitPattern: $0) }
        cName.append(0)
        let fd = cName.withUnsafeBufferPointer { buf -> Int32 in
            guard let base = buf.baseAddress else { return -1 }
            return retryEINTR { openat(dirFD, base, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK) }
        }
        guard fd >= 0 else {
            return errno == ELOOP ? .rejected : .unreadable
        }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var info = stat()
        guard fstat(fd, &info) == 0 else { return .unreadable }
        guard (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(),
              info.st_nlink == 1 else {
            return .rejected
        }
        guard info.st_size == expectedSize else { return .rejected }

        var hasher = SHA256()
        var totalRead = 0
        var chunk = [UInt8](repeating: 0, count: streamChunkBytes)
        while totalRead < expectedSize {
            let request = min(chunk.count, expectedSize - totalRead)
            let count: Int = chunk.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return -1 }
                return retryEINTR { readChunk(fd, base, request) }
            }
            guard count > 0 else { return count == 0 ? .rejected : .unreadable }
            // Charge each read immediately, even if the next one fails.
            remainingBudget -= count
            totalRead += count
            chunk.withUnsafeBytes { rawBuf in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: rawBuf.baseAddress, count: count))
            }
        }
        // Catch growth without an extra byte beyond the aggregate budget.
        guard retryEINTR({ fstat(fd, &info) }) == 0 else { return .unreadable }
        guard info.st_size == expectedSize, info.st_nlink == 1, info.st_uid == geteuid() else { return .rejected }
        return .digest(hasher.finalize())
    }

    private static func entryNameBytes(_ entry: dirent) -> [UInt8] {
        var copy = entry
        let maxLen = MemoryLayout.size(ofValue: copy.d_name)
        let len = min(Int(copy.d_namlen), maxLen)
        return withUnsafePointer(to: &copy.d_name) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: maxLen) { buf in
                let slice = UnsafeBufferPointer(start: buf, count: len)
                if let nul = slice.firstIndex(of: 0) {
                    return Array(slice[..<nul])
                }
                return Array(slice)
            }
        }
    }
}
