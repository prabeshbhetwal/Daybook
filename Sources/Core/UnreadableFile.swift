import Foundation

/// Moves history that cannot be read out of the way, under a name no earlier
/// set-aside file already holds. A nil result means the bytes are still where
/// they were: they may be the only copy of that history, so the caller must stop
/// writing rather than start a fresh file over them.
enum UnreadableFile {
    static func setAside(_ url: URL, prefix: String, pathExtension: String, at date: Date) -> URL? {
        let directory = url.deletingLastPathComponent()
        let stamp = Int(date.timeIntervalSince1970)
        // ponytail: 100 same-second collisions is not a real history; past that
        // the caller goes read-only, which loses nothing.
        for attempt in 1...100 {
            let suffix = attempt == 1 ? "" : "-\(attempt)"
            let aside = directory.appendingPathComponent("\(prefix)\(stamp)\(suffix).\(pathExtension)")
            guard !FileManager.default.fileExists(atPath: aside.path) else { continue }
            do {
                try FileManager.default.moveItem(at: url, to: aside)
                return aside
            } catch {
                return nil
            }
        }
        return nil
    }

    /// Keeps a damaged file whole under another name, then has `replace` write
    /// what could be read in its place. Nil once both are done. The copy comes
    /// first, so stopping anywhere loses nothing; when either step fails the
    /// file is as it was, and the next launch tries again.
    static func recover(_ url: URL, prefix: String, at date: Date, replace: () -> String?) -> String? {
        let manager = FileManager.default
        let staging = url.deletingLastPathComponent().appendingPathComponent(".\(prefix)copy.partial")
        try? manager.removeItem(at: staging)
        do {
            try manager.copyItem(at: url, to: staging)
        } catch {
            return error.localizedDescription
        }
        guard let aside = setAside(staging, prefix: prefix, pathExtension: url.pathExtension, at: date) else {
            try? manager.removeItem(at: staging)
            return "It could not be copied."
        }
        if let failure = replace() {
            // This copy only; the file itself still holds everything.
            try? manager.removeItem(at: aside)
            return failure
        }
        Diagnostics.log("\(url.lastPathComponent) was damaged; kept as \(aside.lastPathComponent)")
        return nil
    }
}

/// Where set-aside copies go once the person has settled them: a folder beside
/// the history, which nothing scans at launch, so what was waiting for them
/// goes on. The copies themselves are kept, whole.
enum SettledCopies {
    static let folderName = "Set-aside copies"

    static func folder(in directory: URL) -> URL {
        directory.appendingPathComponent(folderName, isDirectory: true)
    }

    /// Moves `names` out of `directory`. The reason when any of them could not
    /// be moved; those that did stay moved, and trying again takes the rest.
    static func move(_ names: [String], from directory: URL) -> String? {
        guard !names.isEmpty else { return nil }
        let manager = FileManager.default
        let folder = Self.folder(in: directory)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in names {
                try manager.moveItem(at: directory.appendingPathComponent(name), to: free(name, in: folder))
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Writes one more file there, under `name` or the next free form of it.
    static func write(_ data: Data, named name: String, in directory: URL) -> String? {
        let folder = Self.folder(in: directory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: free(name, in: folder), options: .atomic)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func free(_ name: String, in folder: URL) -> URL {
        let base = folder.appendingPathComponent(name)
        // Any item counts, a link to nothing included.
        func taken(_ url: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil }
        guard taken(base) else { return base }
        // The start and the end stay, which say what the file is.
        let stem = base.deletingPathExtension().lastPathComponent
        return folder.appendingPathComponent("\(stem)-\(UUID().uuidString).\(base.pathExtension)")
    }
}
