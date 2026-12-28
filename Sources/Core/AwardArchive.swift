import Foundation
import Darwin

/// A small local record of first earn dates. The second copy preserves awards
/// whose original evidence is no longer reproducible after a goal change.
final class AwardArchive {
    static let fileName = "earned-awards.json"
    static let recoveryName = "earned-awards-recovery.json"
    static let corruptPrefix = "earned-awards-corrupt-"

    struct Entry: Codable, Equatable {
        var award: Award
        var celebrationSettled: Bool
    }

    struct Document: Codable, Equatable {
        var version = 1
        var entries: [String: Entry] = [:]
    }

    private let directory: URL
    private let files: [URL]
    private var blocked: Set<URL> = []
    private var copies: [URL: Document] = [:]
    /// If both copies refused a new entry, the next pass can still announce a
    /// medal this process actually saw earned at closure.
    private var unsavedClosedEarnings: [String: Date] = [:]
    private(set) var entries: [String: Entry] = [:]
    private(set) var hasBaseline = false

    init(directory: URL, now: Date) {
        self.directory = directory
        files = [Self.fileName, Self.recoveryName].map { directory.appendingPathComponent($0) }
        var needsMigration = false
        for file in files {
            let data: Data
            do {
                data = try Data(contentsOf: file)
            } catch let error as NSError {
                if error.domain != NSCocoaErrorDomain
                    || ![NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) {
                    blocked.insert(file)
                }
                continue
            }
            if let version = Self.version(of: data), version != 1 {
                blocked.insert(file)
                continue
            }
            guard var document = Self.decode(data) else {
                if UnreadableFile.setAside(file, prefix: Self.corruptPrefix, pathExtension: "json", at: now) == nil {
                    blocked.insert(file)
                }
                continue
            }
            if Self.scrubStories(in: data, erasing: [])?.changed == true {
                needsMigration = true
                for id in document.entries.keys where document.entries[id]?.award.earning?.session?.recordID == nil {
                    document.entries[id]?.award.earning?.session = nil
                }
            } else {
                copies[file] = document
            }
            hasBaseline = true
            for (id, entry) in document.entries {
                if var existing = entries[id] {
                    existing.celebrationSettled = existing.celebrationSettled || entry.celebrationSettled
                    entries[id] = existing
                } else {
                    entries[id] = entry
                }
            }
        }
        if needsMigration { _ = save(entries) }
    }

    static func version(of data: Data) -> Int? {
        struct Header: Decodable { let version: Int }
        return (try? JSONDecoder().decode(Header.self, from: data))?.version
    }

    static func decode(_ data: Data) -> Document? {
        guard let document = try? JSONDecoder().decode(Document.self, from: data), document.version == 1,
              document.entries.allSatisfy({ key, entry in
                  key == entry.award.id && entry.award.isEarned && entry.award.earning != nil
              }) else { return nil }
        return document
    }

    func record(_ awards: [Award], eligibleSince: Date, celebrationsEnabled: Bool, backfill: Bool = false,
                newlyClosedGoalDay: Date? = nil) {
        if !celebrationsEnabled || backfill { unsavedClosedEarnings.removeAll() }
        var updated = entries
        for award in awards where updated[award.id] == nil {
            guard award.isEarned, let earning = award.earning else { continue }
            if hasBaseline, celebrationsEnabled, !backfill,
               Awards.usesClosedGoalResults(award.id), earning.day == newlyClosedGoalDay {
                unsavedClosedEarnings[award.id] = earning.day
            }
            let isRecent = Awards.usesClosedGoalResults(award.id)
                ? earning.day == unsavedClosedEarnings[award.id] : earning.day >= eligibleSince
            var saved = award
            saved.earning?.session?.name = nil
            updated[award.id] = Entry(award: saved, celebrationSettled:
                !hasBaseline || backfill || !celebrationsEnabled || !isRecent)
        }
        if !celebrationsEnabled || backfill {
            for id in updated.keys where !celebrationsEnabled || Awards.usesClosedGoalResults(id) {
                updated[id]?.celebrationSettled = true
            }
        }
        if save(updated) { unsavedClosedEarnings.removeAll() }
    }

    var pending: [Award] {
        entries.values.filter { !$0.celebrationSettled }.map(\.award)
            .sorted { ($0.earning?.day ?? .distantPast, $0.id) < ($1.earning?.day ?? .distantPast, $1.id) }
    }

    func silencePending() {
        unsavedClosedEarnings.removeAll()
        guard !pending.isEmpty else { return }
        _ = save(entries.mapValues { Entry(award: $0.award, celebrationSettled: true) })
    }

    /// Commit before showing the HUD so a relaunch cannot play it twice.
    func settleCelebration(for award: Award) -> Bool {
        guard entries[award.id]?.celebrationSettled == false else { return false }
        var updated = entries
        updated[award.id]?.celebrationSettled = true
        return save(updated)
    }

    /// A removal retains its medal and first date. Both sides of the archive
    /// and set-aside files must confirm the erasure before the journal clears.
    func eraseStories(of ids: Set<UUID>) -> Bool {
        guard !ids.isEmpty else { return true }
        for id in entries.keys {
            if let session = entries[id]?.award.earning?.session,
               session.recordID.map(ids.contains) ?? true {
                entries[id]?.award.earning?.session = nil
            }
        }
        var cleared = true
        for folder in [directory, SettledCopies.folder(in: directory)] {
            let fd: Int32
            switch SafeSetAsideScanner.openDirectory(at: folder) {
            case .opened(let opened): fd = opened
            case .missing: continue
            case .failed: cleared = false; continue
            }
            defer { close(fd) }
            guard case .entries(let names) = SafeSetAsideScanner.listEntryNames(inDirectoryFD: fd, matching: { name in
                name.starts(with: Self.corruptPrefix.utf8)
                    || (folder == self.directory && self.files.contains { $0.lastPathComponent.utf8.elementsEqual(name) })
            }) else { cleared = false; continue }
            for nameBytes in names {
                guard let name = String(bytes: nameBytes, encoding: .utf8),
                      case .data(let data) = SafeSetAsideScanner.readSafeRegularFile(
                        inDirectoryFD: fd, nameBytes: nameBytes, maxBytes: SafeSetAsideScanner.maxDedupSingleFileBytes)
                else { cleared = false; continue }
                let file = folder.appendingPathComponent(name)
                guard let scrubbed = Self.scrubStories(in: data, erasing: ids) else {
                    // An opaque recovery copy could still contain the name.
                    // It cannot be redacted without guessing at its fields.
                    if name.hasPrefix(Self.corruptPrefix), name.withCString({ unlinkat(fd, $0, 0) }) == 0 { continue }
                    cleared = false
                    continue
                }
                guard scrubbed.changed else { continue }
                do {
                    let clean = try JSONSerialization.data(withJSONObject: scrubbed.object, options: [.sortedKeys])
                    try clean.write(to: file, options: .atomic)
                    if files.contains(file), let document = Self.decode(clean) { copies[file] = document }
                } catch {
                    cleared = false
                    Diagnostics.log("An award's session story could not be erased from \(name): \(error)")
                }
            }
        }
        return cleared
    }

    /// Edits raw JSON to keep other medals and any fields written by a newer
    /// build. Older copies with no record identifier cannot prove the name.
    private static func scrubStories(in data: Data, erasing ids: Set<UUID>) -> (object: [String: Any], changed: Bool)? {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var entries = object["entries"] as? [String: [String: Any]] else { return nil }
        var changed = false
        for key in entries.keys {
            guard var entry = entries[key], var award = entry["award"] as? [String: Any] else { return nil }
            guard var earning = award["earning"] as? [String: Any],
                  var session = earning["session"] as? [String: Any] else { continue }
            if (session["recordID"] as? String).flatMap(UUID.init(uuidString:)).map(ids.contains) ?? true {
                earning.removeValue(forKey: "session")
            } else if session.removeValue(forKey: "name") != nil {
                earning["session"] = session
            } else {
                continue
            }
            changed = true
            award["earning"] = earning
            entry["award"] = award
            entries[key] = entry
        }
        object["entries"] = entries
        return (object, changed)
    }

    @discardableResult
    private func save(_ updated: [String: Entry]) -> Bool {
        let document = Document(entries: updated)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var saved = false
        for file in files where !blocked.contains(file) {
            if copies[file] == document {
                saved = true
                continue
            }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try encoder.encode(document).write(to: file, options: .atomic)
                copies[file] = document
                saved = true
            } catch {
                // Keep the readable copy and retry on the next update.
                continue
            }
        }
        if saved {
            entries = updated
            hasBaseline = true
        }
        return saved
    }
}
