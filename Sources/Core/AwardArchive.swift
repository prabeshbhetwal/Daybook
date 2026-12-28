import Foundation

/// A small local record of first earn dates. The second copy preserves awards
/// whose original evidence is no longer reproducible after a goal change.
final class AwardArchive {
    static let fileName = "earned-awards.json"
    static let recoveryName = "earned-awards-recovery.json"
    static let corruptPrefix = "earned-awards-corrupt-"

    struct Entry: Codable, Equatable {
        let award: Award
        var celebrationSettled: Bool
    }

    struct Document: Codable, Equatable {
        var version = 1
        var entries: [String: Entry] = [:]
    }

    private let files: [URL]
    private var blocked: Set<URL> = []
    private var copies: [URL: Document] = [:]
    private(set) var entries: [String: Entry] = [:]
    private(set) var hasBaseline = false

    init(directory: URL, now: Date) {
        files = [Self.fileName, Self.recoveryName].map { directory.appendingPathComponent($0) }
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
            guard let document = Self.decode(data) else {
                if UnreadableFile.setAside(file, prefix: Self.corruptPrefix, pathExtension: "json", at: now) == nil {
                    blocked.insert(file)
                }
                continue
            }
            copies[file] = document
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

    func record(_ awards: [Award], eligibleSince: Date, celebrationsEnabled: Bool, backfill: Bool = false) {
        var updated = entries
        for award in awards where updated[award.id] == nil {
            guard award.isEarned, let earning = award.earning else { continue }
            updated[award.id] = Entry(award: award, celebrationSettled:
                !hasBaseline || backfill || !celebrationsEnabled || earning.day < eligibleSince)
        }
        if !celebrationsEnabled {
            for id in updated.keys { updated[id]?.celebrationSettled = true }
        }
        _ = save(updated)
    }

    var pending: [Award] {
        entries.values.filter { !$0.celebrationSettled }.map(\.award)
            .sorted { ($0.earning?.day ?? .distantPast, $0.id) < ($1.earning?.day ?? .distantPast, $1.id) }
    }

    func silencePending() {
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
