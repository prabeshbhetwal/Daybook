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
        settings.revealBackups()
        expect(settings.backupStatus?.contains("choose the folder again") == true,
               "revealing with an unresolvable bookmark explains it instead of opening the stored path, "
               + "got \(settings.backupStatus ?? "nothing")", &problems)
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
        guard let clone = try? DataBackup.clone(of: data) else { return ["the clone was not made"] }
        expect(!FileManager.default.fileExists(atPath: clone.appendingPathComponent(DataBackup.folderName).path),
               "a nested Daybook Backups folder is left out of the clone", &problems)
        try? FileManager.default.removeItem(at: clone)
        guard let made = try? DataBackup.make(from: data, preferences: nil, into: root, at: SelfTest.base,
                                              isICloudDrive: false, liveDataDirectory: data) else {
            return problems + ["the backup was not made"]
        }
        expect(FileManager.default.fileExists(atPath: made.appendingPathComponent("sessions.json").path),
               "the backup keeps the data folder's files", &problems)
        expect(!FileManager.default.fileExists(atPath: made.appendingPathComponent(DataBackup.folderName).path),
               "a nested Daybook Backups folder is never backed up into itself", &problems)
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
        // A folder whose stamp is not Daybook's grammar.
        makeFolder("2026-01-01_100000 (automatic)")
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
