import Darwin
import Foundation

/// Wave A5 backup safety: a saved bookmark that no longer resolves fails
/// closed instead of falling back to the stored path, every destination is
/// revalidated before a backup, prune or export (no links, no Trash, no
/// overlap with the live data folder), and cleanup only ever removes
/// folders Daybook itself named.
enum WaveA5BackupSafetyChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A bookmark that no longer resolves fails closed, never to the stored path",
         unresolvableBookmarkFailsClosed),
        ("Backup, prune and export refuse a link, the Trash and the live data folder",
         destinationsAreRevalidated),
        ("A nested Daybook Backups folder is never backed up into itself",
         nestedBackupsAreExcluded),
        ("Staging cleanup removes only Daybook's own abandoned stages",
         stagingCleanupIsExact),
        ("Pruning takes only Daybook's own expired automatic backups",
         pruningIsExact),
        ("Back Up Now with automatic backups off never prunes them",
         manualBackupDoesNotPrune),
        ("Folder selection, export and recovery reject unsafe path components", unsafePaths),
        ("Backup and prune refuse links before migrating or listing folders", unsafeBackupParents),
        ("Pruning inspects only the keeper and expired backups, ordering collisions numerically", pruneInspections),
        ("Backup stamps stay Gregorian across calendars and skipped local hours", gregorianStamps),
        ("A replaced backup parent cannot redirect pruning or stage cleanup", replacedParent),
        ("Pruning respects skipped clock hours and manifest times across zones", chronologicalKeeper),
        ("Publication without exclusive rename refuses occupied names and dangling links", publishFallback),
        ("Upload state stays under the selected root and unsafe moves cannot replace a bookmark", resolvedRoots),
    ]

    /// A scratch folder that exists: a backup refuses a destination that does not.
    private static func folder() -> URL {
        let directory = SelfTest.scratchDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func day(_ offset: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: offset, to: SelfTest.base)!
    }

    /// An unresolvable saved bookmark must fail closed: the backup is
    /// refused with an error that asks for the folder to be chosen again,
    /// and nothing is written to the plain path still stored beside it.
    private static func unresolvableBookmarkFailsClosed() -> [String] {
        var problems: [String] = []
        let data = folder(), bookmarked = folder(), stored = folder()
        try? Data("[]".utf8).write(to: data.appendingPathComponent("sessions.json"))
        let suite = "fc-selftest-wave-a5-bookmark-\(UUID().uuidString)"
        defer { MemoryDefaults.remove(named: suite) }
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not open \(suite)"] }
        let store = PersistenceStore(defaults: defaults)
        let settings = SettingsModel(store: store, isTrackingEnabled: false, onChange: {},
                                     onTrackingChanged: { _ in }, dataDirectory: data, backupRoot: folder(),
                                     backupWork: { $0() })
        settings.chooseBackupFolder(bookmarked)
        expect(store.backupFolderBookmark != nil && store.backupDestination == .folder(bookmarked),
               "choosing a folder saves its bookmark and destination", &problems)
        let original = store.backupFolderBookmark
        settings.chooseBackupFolder(stored, createBookmark: { _ in throw CocoaError(.fileWriteNoPermission) })
        expect(store.backupDestination == .folder(bookmarked) && store.backupFolderBookmark == original
               && settings.backupStatus?.contains("save access") == true,
               "failed bookmark creation changed the existing choice or gave no remedy", &problems)
        let link = bookmarked.appendingPathComponent(DataBackup.folderName)
        do {
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: stored)
            settings.revealBackups { _ in problems.append("Finder was sent to a linked backup folder"); return true }
            expect(settings.backupStatus?.contains("symbolic link") == true,
                   "reveal did not report the backup folder link", &problems)
        } catch { problems.append("could not create the reveal fixture") }
        // The bookmark goes stale beyond recovery, while the stored plain
        // path still names a perfectly usable folder: the fallback that must
        // not be taken.
        store.backupFolderBookmark = Data("not a bookmark".utf8)
        settings.backupDestination = .folder(stored)
        settings.backUp(at: SelfTest.base)
        expect(store.backupLog.lastSuccess == nil,
               "a backup with an unresolvable bookmark made nothing", &problems)
        expect(store.backupLog.failure?.contains("choose the folder again") == true,
               "the failure asks for the folder to be chosen again, got \(store.backupLog.failure ?? "nothing")",
               &problems)
        expect(!FileManager.default.fileExists(atPath: stored.appendingPathComponent(DataBackup.folderName).path),
               "nothing was written to the stored plain path", &problems)
        expect(DataBackup.resolveBookmark(Data("not a bookmark".utf8)) == nil,
               "unparseable bookmark data does not resolve", &problems)
        store.backupLog = BackupLog(lastSuccess: SelfTest.base, folderPath: stored.path)
        settings.refreshBackupState()
        expect(settings.backupUploadState == .missing,
               "a failed bookmark must not report the existing stored path as local", &problems)
        settings.revealBackups { _ in problems.append("Finder opened an unresolvable path"); return true }
        expect(settings.backupStatus?.contains("choose the folder again") == true,
               "revealing with an unresolvable bookmark explains it instead of opening the stored path, "
               + "got \(settings.backupStatus ?? "nothing")", &problems)
        return problems
    }

    private static func unsafePaths() -> [String] {
        var problems: [String] = []
        let manager = FileManager.default
        let suite = "fc-selftest-wave-a5-paths-\(UUID().uuidString)"
        defer { MemoryDefaults.remove(named: suite) }
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
        let store = PersistenceStore(defaults: defaults)
        let outer = folder(), root = folder(), target = folder()
        let live = outer.appendingPathComponent("live", isDirectory: true)
        let child = target.appendingPathComponent("child", isDirectory: true)
        let link = root.appendingPathComponent("link")
        let dangling = root.appendingPathComponent("dangling")
        let file = root.appendingPathComponent("file")
        let trash = root.appendingPathComponent(".trash/empty", isDirectory: true)
        let volumeTrash = root.appendingPathComponent(".TRASHES/501", isDirectory: true)
        do {
            for dir in [live, child, trash, volumeTrash] {
                try manager.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try Data("[]".utf8).write(to: live.appendingPathComponent("sessions.json"))
            try Data().write(to: file)
            try manager.createSymbolicLink(at: link, withDestinationURL: target)
            try manager.createSymbolicLink(at: dangling, withDestinationURL: target.appendingPathComponent("missing"))
            let settings = SettingsModel(store: store, isTrackingEnabled: false, onChange: {},
                                         onTrackingChanged: { _ in }, dataDirectory: live, backupRoot: folder(),
                                         backupWork: { $0() })
            let backup = try DataBackup.make(from: live, preferences: nil, into: folder(), at: SelfTest.base)
            let indirect = link.appendingPathComponent("child", isDirectory: true)
            let dot = URL(fileURLWithPath: link.path + "/.", isDirectory: true)
            let up = URL(fileURLWithPath: child.path + "/..", isDirectory: true)
            for path in [indirect, dot, up, dangling] {
                do {
                    try DataBackup.validateDestination(path, liveDataDirectory: live)
                    problems.append("accepted an indirect path \(path.lastPathComponent)")
                } catch DataBackup.Failure.folderIsLink {}
            }
            let remote = URL(string: "https://example.invalid")!.appendingPathComponent(target.path)
            expect((try? DataBackup.validateDestination(remote, liveDataDirectory: live)) == nil,
                   "a non-file URL must not become a local path", &problems)
            var components = URLComponents()
            components.scheme = "file"
            components.host = "backup.example.invalid"
            components.path = target.path
            guard let hosted = components.url else { return ["could not construct hosted file URL"] }
            expect((try? DataBackup.validateDestination(hosted, liveDataDirectory: live)) == nil,
                   "a remote file URL was treated as a local path", &problems)
            components.host = "LOCALHOST"
            components.path = "/" + target.path + "///"
            guard let local = components.url else { return ["could not construct local file URL"] }
            try DataBackup.validateDestination(local, liveDataDirectory: live).verify()
            do {
                try DataBackup.validateDestination(file, liveDataDirectory: live)
                problems.append("accepted a regular file")
            } catch DataBackup.Failure.notAFolder {}
            do {
                _ = try DataBackup.make(from: live, preferences: nil, into: dangling, at: SelfTest.base)
                problems.append("accepted a dangling link")
            } catch DataBackup.Failure.folderIsLink {} catch { problems.append("dangling link reported as \(error)") }
            settings.exportBackup(from: backup, into: dangling)
            expect(settings.backupIntegrityStatus?.contains("symbolic link") == true,
                   "a dangling export link is diagnosed as a link", &problems)
            for path in [outer, indirect, link, trash, volumeTrash, file] {
                settings.chooseBackupFolder(path)
                expect(store.backupDestination == .iCloudDrive && store.backupFolderBookmark == nil
                       && settings.backupStatus != nil, "selection accepted \(path.lastPathComponent)", &problems)
            }
            settings.exportCurrentData(into: outer)
            expect(settings.backupIntegrityStatus?.contains("data folder") == true
                   && !manager.fileExists(atPath: outer.appendingPathComponent(DataBackup.folderName).path),
                   "export wrote into the parent of live data", &problems)
            for path in [indirect, trash, volumeTrash] {
                settings.recoverBackup(from: backup, to: path)
                let contents = try manager.contentsOfDirectory(atPath: path.path)
                expect(contents.isEmpty,
                       "recovery wrote through a link or into the Trash", &problems)
            }
        } catch { problems.append("path safety fixture or refusal failed: \(error)") }
        return problems
    }

    private static func unsafeBackupParents() -> [String] {
        var problems: [String] = []
        let manager = FileManager.default
        let root = folder(), other = folder(), data = folder()
        let parent = root.appendingPathComponent(DataBackup.folderName)
        let real = other.appendingPathComponent(DataBackup.folderName)
        do {
            for offset in [-40, -30] {
                _ = try DataBackup.make(from: data, preferences: nil, into: other, at: day(offset), automatic: true)
            }
            try manager.createSymbolicLink(at: parent, withDestinationURL: real)
            let pruned = DataBackup.pruneAutomatic(in: root, before: SelfTest.base, trash: { _ in })
            expect(pruned.isEmpty, "pruning followed the backup parent link", &problems)
            try manager.removeItem(at: parent)
            #if !MAS_BUILD
            let legacy = root.appendingPathComponent(NameMigration.legacyBackupFolderName)
            try manager.createDirectory(at: legacy, withIntermediateDirectories: false)
            try manager.createSymbolicLink(at: parent, withDestinationURL: folder())
            expect((try? DataBackup.make(from: data, preferences: nil, into: root, at: SelfTest.base)) == nil
                   && BackupIntegrity.isSymbolicLink(parent, fileManager: manager)
                   && manager.fileExists(atPath: legacy.path), "migration replaced a linked parent", &problems)
            try manager.removeItem(at: parent)
            try manager.removeItem(at: legacy)
            try manager.createSymbolicLink(at: legacy, withDestinationURL: real)
            expect((try? DataBackup.make(from: data, preferences: nil, into: root, at: SelfTest.base)) == nil
                   && BackupIntegrity.isSymbolicLink(legacy, fileManager: manager)
                   && !manager.fileExists(atPath: parent.path), "migration moved a linked legacy folder", &problems)
            #endif
        } catch { problems.append("backup parent fixture failed: \(error)") }
        return problems
    }

    /// Every destination is revalidated at use: a symlink (as the root or
    /// reached through one), the Trash, and any overlap with the live data
    /// folder are refused for backups, prunes and exports alike.
    private static func destinationsAreRevalidated() -> [String] {
        var problems: [String] = []
        let data = folder(), root = folder(), outside = folder()
        try? Data("[]".utf8).write(to: data.appendingPathComponent("sessions.json"))

        func refusal(into destination: URL, live: URL?) -> String? {
            do {
                _ = try DataBackup.make(from: data, preferences: nil, into: destination, at: SelfTest.base,
                                        isICloudDrive: false, liveDataDirectory: live)
                return nil
            } catch {
                return error.localizedDescription
            }
        }

        // A symlink as the destination root.
        let link = outside.appendingPathComponent("link-to-backups-\(UUID().uuidString)")
        if (try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)) != nil {
            defer { try? FileManager.default.removeItem(at: link) }
            expect(refusal(into: link, live: data)?.contains("symbolic link") == true,
                   "a symlink destination is refused for backups, got \(refusal(into: link, live: data) ?? "nothing")",
                   &problems)
            // Pruning through the link would reach the real backups; it is refused too.
            _ = try? DataBackup.make(from: data, preferences: nil, into: root, at: day(-30), automatic: true)
            _ = try? DataBackup.make(from: data, preferences: nil, into: root, at: day(-20), automatic: true)
            let bin = folder()
            let pruned = DataBackup.pruneAutomatic(in: link, before: day(-1), liveDataDirectory: data,
                                                   trash: { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) })
            let remaining = ((try? FileManager.default.contentsOfDirectory(
                atPath: root.appendingPathComponent(DataBackup.folderName).path)) ?? [])
                .filter { $0.contains(DataBackup.automaticMark) }
            expect(pruned.isEmpty && remaining.count == 2,
                   "pruning through a symlink destination refuses and touches nothing, "
                   + "pruned \(pruned), left \(remaining)", &problems)
        } else {
            problems.append("could not create the symlink destination fixture")
        }

        // The Trash: the reader's own, and a volume's.
        let trashed = outside.appendingPathComponent(".Trashes/501/Backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: trashed, withIntermediateDirectories: true)
        expect(refusal(into: trashed, live: nil)?.contains("Trash") == true,
               "a destination in a volume's .Trashes is refused, got \(refusal(into: trashed, live: nil) ?? "nothing")",
               &problems)
        expect(DataBackup.isTrashLocation(URL(fileURLWithPath: "/Users/reader/.Trash", isDirectory: true)),
               "the reader's own Trash is recognized", &problems)
        expect(DataBackup.isTrashLocation(URL(fileURLWithPath: "/Volumes/Archive/.Trashes/501", isDirectory: true)),
               "a volume's .Trashes is recognized", &problems)
        expect(!DataBackup.isTrashLocation(root), "an ordinary folder is not the Trash", &problems)

        // Overlap with the live data folder, in every direction.
        let inside = data.appendingPathComponent("nested-destination", isDirectory: true)
        try? FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        expect(refusal(into: inside, live: data)?.contains("data folder") == true,
               "a destination inside the data folder is refused, got \(refusal(into: inside, live: data) ?? "nothing")",
               &problems)
        expect(refusal(into: data, live: data)?.contains("data folder") == true,
               "the data folder itself is refused, got \(refusal(into: data, live: data) ?? "nothing")", &problems)
        let big = folder()
        let liveInBig = big.appendingPathComponent("Daybook data", isDirectory: true)
        try? FileManager.default.createDirectory(at: liveInBig, withIntermediateDirectories: true)
        expect(refusal(into: big, live: liveInBig)?.contains("data folder") == true,
               "a destination containing the data folder is refused, got \(refusal(into: big, live: liveInBig) ?? "nothing")",
               &problems)

        // Exports revalidate the same way.
        let suite = "fc-selftest-wave-a5-export-\(UUID().uuidString)"
        defer { MemoryDefaults.remove(named: suite) }
        guard let defaults = MemoryDefaults.suite(named: suite) else { return problems + ["could not open \(suite)"] }
        let settings = SettingsModel(store: PersistenceStore(defaults: defaults), isTrackingEnabled: false,
                                     onChange: {}, onTrackingChanged: { _ in }, dataDirectory: data,
                                     backupRoot: outside, backupWork: { $0() })
        guard let backup = try? DataBackup.make(from: data, preferences: nil, into: outside,
                                                at: SelfTest.base, isICloudDrive: false) else {
            return problems + ["no backup to export was made"]
        }
        let target = folder()
        let exportLink = outside.appendingPathComponent("export-link-\(UUID().uuidString)")
        if (try? FileManager.default.createSymbolicLink(at: exportLink, withDestinationURL: target)) != nil {
            defer { try? FileManager.default.removeItem(at: exportLink) }
            settings.exportBackup(from: backup, into: exportLink)
            expect(settings.backupIntegrityStatus?.contains("symbolic link") == true,
                   "exporting through a symlink is refused, got \(settings.backupIntegrityStatus ?? "nothing")",
                   &problems)
            expect(((try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []).isEmpty,
                   "the refused export wrote nothing through the link", &problems)
        } else {
            problems.append("could not create the export symlink fixture")
        }
        settings.exportBackup(from: backup, into: trashed)
        expect(settings.backupIntegrityStatus?.contains("Trash") == true,
               "exporting into the Trash is refused, got \(settings.backupIntegrityStatus ?? "nothing")", &problems)
        return problems
    }

    /// A "Daybook Backups" folder nested inside the data folder by mistake is
    /// left out of clones and backups, so a backup can never grow by copying
    /// earlier backups of itself.
    private static func nestedBackupsAreExcluded() -> [String] {
        var problems: [String] = []
        let data = folder(), root = folder()
        try? Data("[]".utf8).write(to: data.appendingPathComponent("sessions.json"))
        let nested = data.appendingPathComponent(DataBackup.folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try? Data("an older backup".utf8).write(to: nested.appendingPathComponent("2023-01-01 0900"))
        let paths = ["subDir/Daybook Backups", "subDir/another/DAYBOOK BACKUPS",
                     "subDir/" + DataBackup.legacyFolderName.lowercased()]
        for path in paths {
            do {
                try FileManager.default.createDirectory(at: data.appendingPathComponent(path),
                                                        withIntermediateDirectories: true)
            } catch { return ["could not create nested backup fixture: \(error)"] }
        }
        guard let clone = try? DataBackup.clone(of: data) else { return ["the clone was not made"] }
        expect(!FileManager.default.fileExists(atPath: clone.appendingPathComponent(DataBackup.folderName).path),
               "a nested Daybook Backups folder is left out of the clone", &problems)
        defer { try? FileManager.default.removeItem(at: clone) }
        guard let made = try? DataBackup.make(from: data, preferences: nil, into: root, at: SelfTest.base,
                                              isICloudDrive: false, liveDataDirectory: data) else {
            return problems + ["the backup was not made"]
        }
        expect(FileManager.default.fileExists(atPath: made.appendingPathComponent("sessions.json").path),
               "the backup keeps the data folder's files", &problems)
        expect(!FileManager.default.fileExists(atPath: made.appendingPathComponent(DataBackup.folderName).path),
               "a nested Daybook Backups folder is never backed up into itself", &problems)
        for copy in [clone, made] {
            for path in paths {
                expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent(path).path),
                       "copied nested backup at \(path)", &problems)
            }
        }
        return problems
    }

    /// Staging cleanup takes only a folder named exactly as Daybook names its
    /// stages, and only a real directory: an unrelated dotfile ending in
    /// `.partial` and a symlink wearing a stage's name are never touched.
    private static func stagingCleanupIsExact() -> [String] {
        var problems: [String] = []
        let data = folder(), root = folder()
        try? Data("[]".utf8).write(to: data.appendingPathComponent("sessions.json"))
        let backups = root.appendingPathComponent(DataBackup.folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let now = Int(Date().timeIntervalSince1970)
        // An unrelated hidden file that ends in .partial: not ours, never removed.
        let unrelated = backups.appendingPathComponent(".foo.12345.partial")
        try? Data("someone else's".utf8).write(to: unrelated)
        // A stale stage of ours: the exact name, begun long ago.
        let stale = backups.appendingPathComponent(
            ".2023-11-01 0900 (automatic).\(now - 90_000)-AAAA1111.partial", isDirectory: true)
        try? FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        // A symlink wearing a stale stage's exact name: never followed, never removed.
        let linked = backups.appendingPathComponent(
            ".2023-11-01 0901 (automatic).\(now - 90_000)-BBBB2222.partial")
        if (try? FileManager.default.createSymbolicLink(at: linked, withDestinationURL: data)) == nil {
            problems.append("could not create the staging symlink fixture")
        }
        // A stage still being written, perhaps by another Mac sharing the folder.
        let writing = backups.appendingPathComponent(
            ".2023-11-01 0902 (automatic).\(now - 60)-CCCC3333.partial", isDirectory: true)
        try? FileManager.default.createDirectory(at: writing, withIntermediateDirectories: true)
        let manual = backups.appendingPathComponent(".2023-11-01 0903.1699999999-ABCD0123.partial")
        let collision = backups.appendingPathComponent(".2023-11-01 0904 (automatic) 10.1699999999-ABCD0123.partial")
        let regular = backups.appendingPathComponent(".2023-11-01 0905.1699999999-ABCD0123.partial")
        let padded = backups.appendingPathComponent(".2023-11-01 0906 02.1699999999-ABCD0123.partial")
        do {
            for dir in [manual, collision, padded] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            }
            try Data().write(to: regular)
            _ = try DataBackup.make(from: data, preferences: nil, into: root, at: SelfTest.base, portable: true)
            for item in [manual, collision, stale, regular, padded] {
                expect(FileManager.default.fileExists(atPath: item.path),
                       "a portable export cleaned \(item.lastPathComponent)", &problems)
            }
        } catch { return problems + ["stage fixture failed: \(error)"] }

        guard (try? DataBackup.make(from: data, preferences: nil, into: root, at: SelfTest.base)) != nil else {
            return problems + ["the backup was not made"]
        }
        expect(FileManager.default.fileExists(atPath: unrelated.path),
               "an unrelated .partial dotfile is left alone", &problems)
        expect(FileManager.default.fileExists(atPath: linked.path),
               "a symlink with a stage's name is left alone", &problems)
        expect(!FileManager.default.fileExists(atPath: stale.path),
               "a stale Daybook staging folder is cleared by the next backup", &problems)
        expect(FileManager.default.fileExists(atPath: writing.path),
               "a stage still being written is left alone", &problems)
        for item in [regular, padded] {
            expect(FileManager.default.fileExists(atPath: item.path),
                   "cleanup removed \(item.lastPathComponent)", &problems)
        }
        for item in [manual, collision] {
            expect(!FileManager.default.fileExists(atPath: item.path),
                   "cleanup kept an abandoned stage \(item.lastPathComponent)", &problems)
        }

        // The staging grammar itself: only the exact shape Daybook writes.
        expect(DataBackup.stageStart(".foo.12345.partial", otherwise: -1) == -1,
               "an unrelated dotfile is not read as a stage", &problems)
        expect(DataBackup.stageStart(".2023-11-01 0900 (automatic).1699999999-AAAA1111.partial", otherwise: -1)
               == 1_699_999_999, "a stage's start is read from its name", &problems)
        expect(DataBackup.stageStart(".2023-11-01 0900 (automatic).1699999999-aaaa1111.partial", otherwise: -1) == -1,
               "a lowercase id is not one of Daybook's stages", &problems)
        expect(DataBackup.stageStart(".2023-11-01 0900 (automatic).1699999999-AAAA1111.partial.bak", otherwise: -1) == -1,
               "an extra suffix is not one of Daybook's stages", &problems)
        expect(DataBackup.stageStart(".2023-13-01 0900 (automatic).1699999999-AAAA1111.partial", otherwise: -1) == -1,
               "a stamp naming no real date is not one of Daybook's stages", &problems)
        return problems
    }

    /// Pruning takes only a folder named exactly as Daybook names an
    /// automatic backup, that is a real directory and still reads as a
    /// Daybook backup: a reader's annotation, a file or a link wearing the
    /// name, and another app's folder are never touched.
    private static func pruningIsExact() -> [String] {
        var problems: [String] = []
        let data = folder(), root = folder(), bin = folder()
        try? Data("[]".utf8).write(to: data.appendingPathComponent("sessions.json"))
        let trash: (URL) throws -> Void = {
            try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent))
        }
        // Real Daybook automatic backups.
        let older = try? DataBackup.make(from: data, preferences: nil, into: root, at: day(-20), automatic: true)
        let newer = try? DataBackup.make(from: data, preferences: nil, into: root, at: day(-10), automatic: true)
        let backups = root.appendingPathComponent(DataBackup.folderName, isDirectory: true)
        func makeFolder(_ name: String) {
            try? FileManager.default.createDirectory(at: backups.appendingPathComponent(name),
                                                      withIntermediateDirectories: true)
        }
        // A folder the reader annotated to keep.
        makeFolder("2023-10-01 0900 (automatic) - KEEP")
        do {
            try Data("[]".utf8).write(to: backups.appendingPathComponent("2023-10-01 0900 (automatic) - KEEP/sessions.json"))
        } catch { return ["could not seed the annotated backup: \(error)"] }
        // A folder whose stamp is not Daybook's grammar.
        makeFolder("2026-01-01_100000 (automatic)")
        do {
            try Data("[]".utf8).write(to: backups.appendingPathComponent("2026-01-01_100000 (automatic)/sessions.json"))
        } catch { return ["could not seed the underscored backup: \(error)"] }
        // A regular file wearing an automatic backup's exact name.
        try? Data("a file".utf8).write(to: backups.appendingPathComponent("2023-10-02 0900 (automatic)"))
        // A symlink wearing one.
        try? FileManager.default.createSymbolicLink(
            at: backups.appendingPathComponent("2023-10-03 0900 (automatic)"), withDestinationURL: data)
        // A folder that is not a Daybook backup.
        makeFolder("2023-10-04 0900 (automatic)")
        try? Data("not daybook".utf8).write(to: backups.appendingPathComponent("2023-10-04 0900 (automatic)/notes.txt"))
        // An older Daybook backup from before manifests: still recognized, and kept only for its period.
        makeFolder("2023-10-05 0900 (automatic)")
        try? Data("[]".utf8).write(to: backups.appendingPathComponent("2023-10-05 0900 (automatic)/sessions.json"))

        let moved = DataBackup.pruneAutomatic(in: root, before: day(-7), liveDataDirectory: data, trash: trash)
        let expected = ["2023-10-05 0900 (automatic)", older?.lastPathComponent ?? "none"].sorted()
        expect(moved.map(\.lastPathComponent).sorted() == expected,
               "only the expired Daybook automatic backups went to the Trash, moved \(moved.map(\.lastPathComponent))",
               &problems)
        let untouched = ["2023-10-01 0900 (automatic) - KEEP", "2026-01-01_100000 (automatic)",
                         "2023-10-02 0900 (automatic)", "2023-10-03 0900 (automatic)",
                         "2023-10-04 0900 (automatic)"]
        for name in untouched {
            expect(FileManager.default.fileExists(atPath: backups.appendingPathComponent(name).path),
                   "\(name) is never pruned", &problems)
        }
        expect(FileManager.default.fileExists(atPath: newer?.path ?? ""),
               "the newest automatic backup stays", &problems)
        expect(DataBackup.backupFolderName("2026-01-01_100000 (automatic)") == nil,
               "an underscored stamp is not Daybook's grammar", &problems)
        expect(DataBackup.backupFolderName("2023-11-01 0900 (automatic) - KEEP") == nil,
               "an annotated folder is not Daybook's grammar", &problems)
        expect(DataBackup.backupFolderName("2023-11-01 0900 (automatic) 2") != nil,
               "a collision copy is Daybook's grammar", &problems)
        expect(DataBackup.backupFolderName("2023-11-01 0900 (automatic) 02") == nil,
               "a padded copy number is not Daybook's grammar", &problems)
        return problems
    }

    /// Inspection starts with this existence check, before walking or hashing files.
    private final class PruneManager: FileManager {
        var inspected: [String] = []
        var trashed: [URL] = []
        override func trashItem(at url: URL, resultingItemURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws {
            trashed.append(url)
        }
        var onInspect: ((String) -> Void)?
        var afterListing: (() throws -> Void)?
        override func contentsOfDirectory(atPath path: String) throws -> [String] {
            let names = try super.contentsOfDirectory(atPath: path)
            try afterListing?()
            return names
        }
        override func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
            if path.contains(DataBackup.automaticMark) {
                inspected.append((path as NSString).lastPathComponent)
                onInspect?(path)
            }
            return super.fileExists(atPath: path, isDirectory: isDirectory)
        }
    }

    private static func pruneInspections() -> [String] {
        var problems: [String] = []
        let root = folder(), data = folder(), manager = PruneManager()
        do {
            let first = try DataBackup.make(from: data, preferences: nil, into: root, at: day(-10), automatic: true)
            let second = try DataBackup.make(from: data, preferences: nil, into: root, at: day(-10), automatic: true)
            let tenth = first.deletingLastPathComponent().appendingPathComponent(first.lastPathComponent + " 10")
            try manager.copyItem(at: second, to: tenth)
            let none = DataBackup.pruneAutomatic(in: root, before: day(-11), fileManager: manager, trash: { _ in })
            expect(none.isEmpty && manager.inspected.isEmpty,
                   "inspected unexpired backups \(manager.inspected)", &problems)
            let moved = DataBackup.pruneAutomatic(in: root, before: SelfTest.base, fileManager: manager, trash: { _ in })
            expect(Set(moved.map(\.lastPathComponent)) == [first.lastPathComponent, second.lastPathComponent]
                   && manager.inspected.contains(tenth.lastPathComponent),
                   "copy 10 should survive copies 1 and 2, got \(moved.map(\.lastPathComponent))", &problems)
            let recent = try DataBackup.make(from: data, preferences: nil, into: root, at: day(-2), automatic: true)
            let latest = try DataBackup.make(from: data, preferences: nil, into: root, at: day(-1), automatic: true)
            manager.inspected = []
            _ = DataBackup.pruneAutomatic(in: root, before: day(-5), fileManager: manager, trash: { _ in })
            expect(manager.inspected.contains(latest.lastPathComponent) && !manager.inspected.contains(recent.lastPathComponent),
                   "expected only the newest keeper and expired copies, got \(manager.inspected)", &problems)
            // A broken newest backup must not displace the last usable one.
            try Data("changed".utf8).write(to: latest.appendingPathComponent("sessions.json"))
            manager.inspected = []
            let afterDamage = DataBackup.pruneAutomatic(in: root, before: day(1), fileManager: manager, trash: { _ in })
            expect(manager.inspected.contains(recent.lastPathComponent)
                   && !afterDamage.contains(recent) && !afterDamage.contains(latest) && afterDamage.count == 3,
                   "a damaged backup displaced the last usable keeper", &problems)

            let sameMinute = folder()
            let later = try DataBackup.make(from: data, preferences: nil, into: sameMinute,
                                            at: day(-4).addingTimeInterval(10), automatic: true)
            let earlier = try DataBackup.make(from: data, preferences: nil, into: sameMinute,
                                              at: day(-4), automatic: true)
            let tied = DataBackup.pruneAutomatic(in: sameMinute, before: day(1), trash: { _ in })
            expect(tied == [earlier] && !tied.contains(later),
                   "the later manifest time lost a minute tie", &problems)
        } catch { problems.append("prune fixtures failed: \(error)") }
        return problems
    }

    private static func chronologicalKeeper() -> [String] {
        var problems: [String] = []
        let manager = PruneManager()
        func seed(_ root: URL, _ stamp: String, createdAt: Date? = nil) throws -> URL {
            let url = root.appendingPathComponent(DataBackup.folderName, isDirectory: true)
                .appendingPathComponent(stamp + " (automatic)", isDirectory: true)
            try manager.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("[]".utf8).write(to: url.appendingPathComponent("sessions.json"))
            if let createdAt { try BackupIntegrity.writeManifest(in: url, createdAt: createdAt, fileManager: manager) }
            return url
        }
        do {
            // No manifests here. The skipped local minute must not jump
            // ahead of a later wall time on the same day.
            for (day, time) in [("2024-10-06", "0900"), ("2024-03-31", "0400")] {
                let root = folder()
                let gap = try seed(root, day + " 0230")
                let later = try seed(root, day + " " + time)
                manager.trashed = []
                let removed = DataBackup.pruneAutomatic(in: root, before: .distantFuture,
                                                         fileManager: manager, trash: nil)
                expect(removed == [gap] && manager.trashed == [gap] && !removed.contains(later),
                       "a skipped hour displaced the later backup on \(day), moved \(removed)", &problems)

                let aroundGap = folder()
                let beforeGap = try seed(aroundGap, day + " 0145")
                let earlierGap = try seed(aroundGap, day + " 0210")
                let laterGap = try seed(aroundGap, day + " 0255")
                manager.trashed = []
                let gapPruned = DataBackup.pruneAutomatic(in: aroundGap, before: .distantFuture,
                                                            fileManager: manager, trash: nil)
                expect(gapPruned == [earlierGap, beforeGap] && !gapPruned.contains(laterGap),
                       "backups sorted out of wall-time order across the gap on \(day)", &problems)
            }
            // Two Macs named folders in different zones. The earlier
            // local stamp is the later instant recorded in the manifests.
            let root = folder()
            let older = try seed(root, "2024-10-06 0900", createdAt: SelfTest.base)
            let newer = try seed(root, "2024-10-06 0230", createdAt: SelfTest.base.addingTimeInterval(3600))
            manager.trashed = []
            let removed = DataBackup.pruneAutomatic(in: root, before: .distantFuture, fileManager: manager, trash: nil)
            expect(removed == [older] && manager.trashed == [older] && !removed.contains(newer),
                   "the folder name overruled a newer manifest, moved \(removed)", &problems)
        } catch { problems.append("chronological keeper fixture failed: \(error)") }
        return problems
    }

    private static func publishFallback() -> [String] {
        var problems: [String] = []
        let manager = FileManager.default
        let source = folder(), target = folder()
        let staged = source.appendingPathComponent("stage")
        let payload = Data("snapshot".utf8)
        let other = Data("preserve".utf8)
        let unsupported: (Int32, String, Int32, String) -> Int32 = { _, _, _, _ in
            errno = ENOTSUP
            return -1
        }
        do {
            let from = try DataBackup.validateDestination(source, liveDataDirectory: nil)
            let to = try DataBackup.validateDestination(target, liveDataDirectory: nil)
            defer { withExtendedLifetime(from) {} }
            try payload.write(to: staged)
            let existing = target.appendingPathComponent("existing")
            try other.write(to: existing)
            let link = target.appendingPathComponent("link")
            try manager.createSymbolicLink(at: link, withDestinationURL: target.appendingPathComponent("absent"))
            for name in ["existing", "link"] {
                do {
                    try to.publish("stage", from: from.fd, as: name, exclusiveRename: unsupported)
                    problems.append("fallback replaced \(name)")
                } catch let failure as POSIXError where failure.code == .EEXIST {}
            }
            expect((try? Data(contentsOf: existing)) == other && BackupIntegrity.isSymbolicLink(link, fileManager: manager),
                   "fallback changed the file or dangling link", &problems)
            do {
                try to.publish("stage", from: from.fd, as: "denied") { _, _, _, _ in
                    errno = EACCES
                    return -1
                }
                problems.append("a permission error incorrectly allowed ordinary rename")
            } catch let failure as POSIXError where failure.code == .EACCES {}
            do {
                try to.publish("stage", from: from.fd, as: String(repeating: "a", count: 1_024),
                               exclusiveRename: unsupported)
                problems.append("fallback published after a destination lookup failed")
            } catch let failure as POSIXError where failure.code == .ENAMETOOLONG {}
            try to.publish("stage", from: from.fd, as: "published", exclusiveRename: unsupported)
            expect(!manager.fileExists(atPath: staged.path)
                   && (try? Data(contentsOf: target.appendingPathComponent("published"))) == payload,
                   "fallback did not publish to an unused name", &problems)

            let parent = try to.create(DataBackup.folderName)
            let stamp = DataBackup.makeStampFormatter().string(from: SelfTest.base)
            let occupied = parent.url.appendingPathComponent(stamp)
            try manager.createSymbolicLink(at: occupied, withDestinationURL: target.appendingPathComponent("missing"))
            let made = try DataBackup.make(from: nil, preferences: nil, into: target, at: SelfTest.base)
            expect(made.lastPathComponent == stamp + " 2" && BackupIntegrity.isSymbolicLink(occupied, fileManager: manager),
                   "a dangling backup link did not reserve the first name", &problems)
        } catch { problems.append("publish fallback fixture failed: \(error)") }
        return problems
    }

    private static func resolvedRoots() -> [String] {
        var problems: [String] = []
        let manager = FileManager.default
        let suite = "fc-selftest-wave-a5-roots-\(UUID().uuidString)"
        defer { MemoryDefaults.remove(named: suite) }
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
        let store = PersistenceStore(defaults: defaults)
        let live = folder(), cloud = folder(), other = folder()
        let settings = SettingsModel(store: store, isTrackingEnabled: false, onChange: {},
                                     onTrackingChanged: { _ in }, dataDirectory: live, backupRoot: cloud,
                                     backupWork: { $0() })
        do {
            let name = "2024-03-31 0900"
            let elsewhere = other.appendingPathComponent(name)
            try manager.createDirectory(at: elsewhere, withIntermediateDirectories: false)
            store.backupLog = BackupLog(lastSuccess: SelfTest.base, folderPath: elsewhere.path)
            settings.refreshBackupState()
            expect(settings.backupUploadState == .missing, "cloud state probed the unrelated logged path", &problems)
            let expected = cloud.appendingPathComponent(DataBackup.folderName).appendingPathComponent(name)
            try manager.createDirectory(at: expected, withIntermediateDirectories: true)
            try manager.removeItem(at: elsewhere)
            settings.refreshBackupState()
            expect(settings.backupUploadState == .notInICloud, "the selected cloud root was ignored", &problems)
            try manager.moveItem(at: expected, to: elsewhere)
            try manager.createSymbolicLink(at: expected, withDestinationURL: elsewhere)
            settings.refreshBackupState()
            expect(settings.backupUploadState == .missing, "a linked cloud backup was probed", &problems)

            let trash = other.appendingPathComponent(".Trash", isDirectory: true)
            try manager.createDirectory(at: trash, withIntermediateDirectories: false)
            for unsafe in [trash, live] {
                let chosen = other.appendingPathComponent("chosen", isDirectory: true)
                try manager.createDirectory(at: chosen, withIntermediateDirectories: false)
                settings.chooseBackupFolder(chosen)
                let original = store.backupFolderBookmark
                try manager.moveItem(at: chosen, to: unsafe.appendingPathComponent("moved"))
                settings.revealBackups { _ in problems.append("an unsafe moved folder opened"); return true }
                expect(original != nil && store.backupFolderBookmark == original && store.backupDestination == .folder(chosen),
                       "an unsafe moved bookmark replaced the stored choice", &problems)
            }
        } catch { problems.append("resolved root fixture failed: \(error)") }
        return problems
    }

    private static func gregorianStamps() -> [String] {
        var problems: [String] = []
        for calendar in ["buddhist", "japanese", "islamic"] {
            let locale = Locale(identifier: "en_US@calendar=" + calendar)
            let formatter = DataBackup.makeStampFormatter(locale: locale)
            expect(locale.calendar.identifier != .gregorian && formatter.calendar.identifier == .gregorian
                   && formatter.string(from: SelfTest.base) == "2023-11-15 0913",
                   "backup stamp followed the \(calendar) calendar", &problems)
        }
        for gap in ["2024-03-31 0230", "2024-10-06 0230", "2024-03-10 0230"] {
            expect(DataBackup.backupFolderName(gap)?.copy == 1, "local DST erased \(gap)", &problems)
        }
        expect(DataBackup.backupFolderName("2024-02-29 2359 (automatic) 10")?.copy == 10
               && DataBackup.backupFolderName("2023-02-29 2359") == nil
               && DataBackup.backupFolderName("2024-03-31 2460") == nil,
               "invalid Gregorian stamp or collision copy parsing", &problems)
        return problems
    }

    private static func replacedParent() -> [String] {
        var problems: [String] = []
        let root = folder(), data = folder(), manager = PruneManager()
        defer {
            manager.onInspect = nil
            manager.afterListing = nil
        }
        let parent = root.appendingPathComponent(DataBackup.folderName)
        let moved = root.appendingPathComponent("moved")
        do {
            let older = try DataBackup.make(from: data, preferences: nil, into: root, at: day(-5), automatic: true)
            _ = try DataBackup.make(from: data, preferences: nil, into: root, at: day(-3), automatic: true)
            // Even when the link reaches the original candidate inode,
            // the chain from the chosen root has changed.
            var swapped = false
            manager.onInspect = { path in
                guard !swapped, path == older.path else { return }
                manager.onInspect = nil
                do {
                    try manager.moveItem(at: parent, to: moved)
                    try manager.createSymbolicLink(at: parent, withDestinationURL: moved)
                    swapped = true
                } catch { problems.append("could not replace the parent during inspection: \(error)") }
            }
            let pruned = DataBackup.pruneAutomatic(in: root, before: SelfTest.base, fileManager: manager, trash: { _ in })
            expect(swapped && pruned.isEmpty, "pruning accepted a replaced parent", &problems)
            guard swapped else { return problems }
            try manager.removeItem(at: parent)
            try manager.moveItem(at: moved, to: parent)
            let stale = parent.appendingPathComponent(".2023-11-01 0910.1699999999-ABCD0123.partial")
            try manager.createDirectory(at: stale, withIntermediateDirectories: false)
            manager.afterListing = {
                manager.afterListing = nil
                try manager.moveItem(at: parent, to: moved)
                try manager.createDirectory(at: stale, withIntermediateDirectories: true)
            }
            let backup = try? DataBackup.make(from: data, preferences: nil, into: root, at: SelfTest.base, fileManager: manager)
            expect(backup == nil && manager.fileExists(atPath: moved.path) && manager.fileExists(atPath: stale.path),
                   "stage cleanup followed a real replacement folder", &problems)
        } catch { problems.append("could not test parent replacement: \(error)") }
        return problems
    }

    /// A manual Back Up Now while automatic backups are turned off makes a
    /// backup and prunes nothing; with them back on, the next backup applies
    /// the keeping period again.
    private static func manualBackupDoesNotPrune() -> [String] {
        var problems: [String] = []
        let data = folder(), cloud = folder(), bin = folder()
        try? Data("[]".utf8).write(to: data.appendingPathComponent("sessions.json"))
        let suite = "fc-selftest-wave-a5-manual-\(UUID().uuidString)"
        defer { MemoryDefaults.remove(named: suite) }
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["could not open \(suite)"] }
        let store = PersistenceStore(defaults: defaults)
        let settings = SettingsModel(store: store, isTrackingEnabled: false, onChange: {},
                                     onTrackingChanged: { _ in }, dataDirectory: data, backupRoot: cloud,
                                     trashBackup: { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) },
                                     backupWork: { $0() })
        settings.backupRetention = .oneWeek
        // Automatic backups from before the schedule was turned off.
        let expired = try? DataBackup.make(from: data, preferences: nil, into: cloud, at: day(-20), automatic: true)
        _ = try? DataBackup.make(from: data, preferences: nil, into: cloud, at: day(-10), automatic: true)
        func automatics() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(
                atPath: cloud.appendingPathComponent(DataBackup.folderName).path)) ?? [])
                .filter { $0.contains(DataBackup.automaticMark) }.sorted()
        }
        func binned() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: bin.path)) ?? []).sorted()
        }
        expect(automatics().count == 2, "two automatic backups are there to prune, got \(automatics())", &problems)

        // Automatic backups are off (the default): Back Up Now must not prune them.
        settings.backUp(at: SelfTest.base)
        expect(store.backupLog.lastSuccess == SelfTest.base,
               "the manual backup was made, got \(store.backupLog)", &problems)
        expect(automatics().count == 2 && binned().isEmpty,
               "Back Up Now with automatic backups off pruned nothing, binned \(binned())", &problems)

        // With automatic backups on again, the next backup applies the keeping period.
        settings.backupSchedule = .daily
        settings.backUp(at: SelfTest.base.addingTimeInterval(3_600))
        expect(binned() == [expired?.lastPathComponent ?? "none"],
               "the expired automatic backup went to the Trash once automatic backups are on, binned \(binned())",
               &problems)
        expect(automatics().count == 1, "the newest automatic backup stays, got \(automatics())", &problems)
        return problems
    }
}
