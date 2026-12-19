import Foundation

/// Backup hashes, read-only preview, recovery into an empty folder, and
/// refusal of tampered, partial, traversing, linked and pre-manifest copies.
enum BackupIntegrityChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A new backup records hashes, and preview leaves the folder and preferences unchanged",
         newBackupHashesAndPreviewStayReadOnly),
        ("A tampered file, a missing file, a traversing path and a symlink each fail closed",
         tamperPartialTraversalAndSymlinkFailClosed),
        ("A backup made before hashes can be previewed and is not recovered",
         preManifestIsLegacyAndNotRecovered),
        ("Recovery writes only into a new empty folder and never applies preferences",
         recoveryNeedsEmptyFolderAndLeavesLiveData),
        ("Local data health reports unreadable JSON and leaves the files where they are",
         healthIsReadOnly),
        ("Recovery rollback keeps unrelated files, and ancestor links cannot reach live data",
         rollbackAndAncestorLinksStayIsolated),
        ("A recovered folder can be backed up again, and Finder metadata does not spoil hashes",
         recoveredFolderAndMetadataStayIntact),
        ("Unrecognized folders and future manifests stay nonrecoverable",
         unrecognizedAndFutureFormatsStayClosed),
        ("A missing data folder exports an empty snapshot, and overlapping health checks stay busy",
         absentSourceAndOverlappingHealthStaySafe),
    ]

    private static func folder() -> URL {
        let directory = SelfTest.scratchDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func resetHooks() {
        BackupIntegrity.testingFailCopyAfter = nil
        BackupIntegrity.testingDuringCopy = nil
    }

    private static func newBackupHashesAndPreviewStayReadOnly() -> [String] {
        var problems: [String] = []
        let data = folder(), root = folder()
        try? Data("[]".utf8).write(to: data.appendingPathComponent("sessions.json"))
        guard let backup = try? DataBackup.make(from: data, preferences: ["fc.dailyGoal": 3_600],
                                                into: root, at: SelfTest.base, isICloudDrive: false) else {
            return ["a backup with hashes was not made"]
        }
        let manifest = backup.appendingPathComponent(BackupIntegrity.manifestFile)
        expect(FileManager.default.fileExists(atPath: manifest.path),
               "the backup is missing \(BackupIntegrity.manifestFile)", &problems)
        let before = try? Data(contentsOf: backup.appendingPathComponent("sessions.json"))
        let preview = BackupIntegrity.inspect(backup)
        expect(preview.status == .intact, "a fresh backup should read intact, got \(preview.status)", &problems)
        expect(preview.hasSessions && preview.hasPreferences,
               "preview should see sessions and the preferences file", &problems)
        expect(preview.canRecover, "an intact backup can be recovered", &problems)
        let after = try? Data(contentsOf: backup.appendingPathComponent("sessions.json"))
        expect(before == after, "preview must not rewrite the backup", &problems)

        let suite = "fc-selftest-backup-preview-\(UUID().uuidString)"
        defer { MemoryDefaults.remove(named: suite) }
        guard let defaults = MemoryDefaults.suite(named: suite) else { return problems + ["no isolated preferences"] }
        let store = PersistenceStore(defaults: defaults)
        store.dailyGoal = 1_800
        let model = SettingsModel(store: store, isTrackingEnabled: false, onChange: {},
                                  onTrackingChanged: { _ in }, dataDirectory: data, backupRoot: root,
                                  backupWork: { $0() })
        model.previewBackup(at: backup)
        expect(model.backupPreview?.status == .intact,
               "Settings preview should report intact, got \(String(describing: model.backupPreview?.status))",
               &problems)
        expect(store.dailyGoal == 1_800, "preview must not apply backup preferences, goal is \(store.dailyGoal)",
               &problems)
        return problems
    }

    private static func tamperPartialTraversalAndSymlinkFailClosed() -> [String] {
        var problems: [String] = []
        let data = folder(), root = folder()
        try? Data("[]".utf8).write(to: data.appendingPathComponent("sessions.json"))
        guard let backup = try? DataBackup.make(from: data, preferences: nil, into: root,
                                                at: SelfTest.base, isICloudDrive: false) else {
            return ["a backup for tamper checks was not made"]
        }

        try? Data("[1]".utf8).write(to: backup.appendingPathComponent("sessions.json"))
        let tampered = BackupIntegrity.inspect(backup)
        expect(tampered.status == .tampered, "changed bytes should read tampered, got \(tampered.status)", &problems)
        expect(!tampered.canRecover, "a tampered backup must not be recoverable", &problems)

        try? Data("[]".utf8).write(to: backup.appendingPathComponent("sessions.json"))
        try? FileManager.default.removeItem(at: backup.appendingPathComponent("sessions.json"))
        let partial = BackupIntegrity.inspect(backup)
        expect(partial.status == .partial, "a missing listed file should read partial, got \(partial.status)",
               &problems)

        let traversal = folder()
        try? Data("[]".utf8).write(to: traversal.appendingPathComponent("sessions.json"))
        let evil = """
        {"format":"daybook-backup-manifest","version":1,"createdAt":"2026-12-20T00:00:00Z","files":[{"path":"../sessions.json","sha256":"00","bytes":2}]}
        """
        try? Data(evil.utf8).write(to: traversal.appendingPathComponent(BackupIntegrity.manifestFile))
        let traversed = BackupIntegrity.inspect(traversal)
        expect(traversed.status == .unsafe, "a manifest path that leaves the folder should read unsafe, got \(traversed.status)",
               &problems)

        let linked = folder()
        try? Data("[]".utf8).write(to: linked.appendingPathComponent("sessions.json"))
        let outside = folder().appendingPathComponent("outside.json")
        try? Data("secret".utf8).write(to: outside)
        let link = linked.appendingPathComponent("escape.json")
        if (try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)) != nil {
            let unsafe = BackupIntegrity.inspect(linked)
            expect(unsafe.status == .unsafe, "a symlink in the backup should read unsafe, got \(unsafe.status)",
                   &problems)
        }
        return problems
    }

    private static func preManifestIsLegacyAndNotRecovered() -> [String] {
        var problems: [String] = []
        let legacy = folder(), destination = folder()
        try? Data("[]".utf8).write(to: legacy.appendingPathComponent("sessions.json"))
        try? Data("prefs".utf8).write(to: legacy.appendingPathComponent(DataBackup.preferencesFile))
        let preview = BackupIntegrity.inspect(legacy)
        expect(preview.status == .legacy, "a folder without a manifest should read legacy, got \(preview.status)",
               &problems)
        expect(!preview.canRecover && preview.canExport,
               "legacy can be exported and is not recovered, recover=\(preview.canRecover) export=\(preview.canExport)",
               &problems)
        do {
            try BackupIntegrity.recover(from: legacy, to: destination, liveDataDirectory: folder())
            problems.append("recovering a pre-manifest backup claimed success")
        } catch {
            expect(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("sessions.json").path),
                   "a refused recovery must leave the empty folder empty", &problems)
        }
        return problems
    }

    private static func recoveryNeedsEmptyFolderAndLeavesLiveData() -> [String] {
        var problems: [String] = []
        let live = folder(), root = folder(), empty = folder(), occupied = folder()
        try? Data("[]".utf8).write(to: live.appendingPathComponent("sessions.json"))
        guard let backup = try? DataBackup.make(from: live, preferences: ["fc.dailyGoal": 9_000],
                                                into: root, at: SelfTest.base, isICloudDrive: false) else {
            return ["a backup for recovery was not made"]
        }
        try? Data("keep".utf8).write(to: occupied.appendingPathComponent("keep.txt"))

        do {
            try BackupIntegrity.recover(from: backup, to: occupied, liveDataDirectory: live)
            problems.append("recovery into a folder that already had files claimed success")
        } catch {
            expect((try? Data(contentsOf: occupied.appendingPathComponent("keep.txt"))) == Data("keep".utf8),
                   "a refused recovery must leave existing files", &problems)
        }

        let emptyLive = folder()
        do {
            try BackupIntegrity.recover(from: backup, to: emptyLive, liveDataDirectory: emptyLive)
            problems.append("recovery into an empty live data folder claimed success")
        } catch {
            expect(((try? FileManager.default.contentsOfDirectory(atPath: emptyLive.path)) ?? ["x"]).isEmpty,
                   "an empty live folder must stay empty", &problems)
        }

        do {
            try BackupIntegrity.recover(from: backup, to: live, liveDataDirectory: live)
            problems.append("recovery into the live data folder claimed success")
        } catch {
            expect((try? Data(contentsOf: live.appendingPathComponent("sessions.json"))) == Data("[]".utf8),
                   "live sessions.json must stay as it was", &problems)
        }

        let suite = "fc-selftest-backup-recover-\(UUID().uuidString)"
        defer { MemoryDefaults.remove(named: suite) }
        guard let defaults = MemoryDefaults.suite(named: suite) else { return problems + ["no isolated preferences"] }
        let store = PersistenceStore(defaults: defaults)
        store.dailyGoal = 1_200
        let model = SettingsModel(store: store, isTrackingEnabled: false, onChange: {},
                                  onTrackingChanged: { _ in }, dataDirectory: live, backupRoot: root,
                                  backupWork: { $0() })
        model.previewBackup(at: backup)
        model.recoverBackup(from: backup, to: empty)
        expect(store.dailyGoal == 1_200, "recovery must not apply the backup preference, goal is \(store.dailyGoal)",
               &problems)
        expect((try? Data(contentsOf: empty.appendingPathComponent("sessions.json"))) == Data("[]".utf8),
               "recovery should copy sessions.json into the empty folder", &problems)
        expect(FileManager.default.fileExists(atPath: empty.appendingPathComponent(DataBackup.preferencesFile).path),
               "preferences stay a file in the recovered folder", &problems)
        expect(FileManager.default.fileExists(atPath: empty.appendingPathComponent(BackupIntegrity.manifestFile).path),
               "the recovered folder keeps the manifest", &problems)

        let exported = folder()
        do {
            let preview = try BackupIntegrity.export(from: backup, to: exported, liveDataDirectory: live)
            expect(preview.status == .intact, "export should start from an intact backup, got \(preview.status)",
                   &problems)
            expect(FileManager.default.fileExists(atPath: exported.appendingPathComponent("sessions.json").path),
                   "export should copy sessions.json", &problems)
        } catch {
            problems.append("portable export failed: \(error.localizedDescription)")
        }
        return problems
    }

    private static func healthIsReadOnly() -> [String] {
        var problems: [String] = []
        let data = folder()
        try? Data("not-json".utf8).write(to: data.appendingPathComponent("sessions.json"))
        try? Data("{}".utf8).write(to: data.appendingPathComponent("app-usage.json"))
        try? Data("[]".utf8).write(to: data.appendingPathComponent("corrections.json"))
        let invalidDocuments = [
            "session-metadata-journal.jsonl", "app-usage-journal.jsonl", "machine-events.jsonl",
            WorkPatterns.sidecarFileName, ProjectHistoryArchive.fileName, SharingWorkspace.sidecarFileName
        ]
        for name in invalidDocuments {
            try? Data("{}\n".utf8).write(to: data.appendingPathComponent(name))
        }
        let before = try? Data(contentsOf: data.appendingPathComponent("sessions.json"))
        let health = BackupIntegrity.health(of: data)
        for name in invalidDocuments {
            expect(health.issues.contains(where: { $0.contains(name) }),
                   "a syntactically valid but unreadable \(name) should fail inspection", &problems)
        }
        expect(health.folderPresent, "health should see the scratch data folder", &problems)
        expect(health.issues.contains(where: { $0.contains("sessions.json") }),
               "corrupt sessions.json should be reported, got \(health.issues)", &problems)
        expect(health.issues.contains(where: { $0.contains("app-usage.json") }),
               "an object in app-usage.json should be reported, got \(health.issues)", &problems)
        expect((try? Data(contentsOf: data.appendingPathComponent("sessions.json"))) == before,
               "health must not rewrite or set aside the unreadable file", &problems)
        expect(FileManager.default.fileExists(atPath: data.appendingPathComponent("sessions.json").path),
               "the corrupt file stays in place", &problems)

        let shaped = folder()
        try? Data("{}".utf8).write(to: shaped.appendingPathComponent("sessions.json"))
        let objectHealth = BackupIntegrity.health(of: shaped)
        expect(objectHealth.issues.contains(where: { $0.contains("sessions.json") }),
               "sessions.json as {} is not a session list, got \(objectHealth.issues)", &problems)

        let migrated = folder()
        try? Data("[]".utf8).write(to: migrated.appendingPathComponent("sessions.json"))
        try? Data("[]".utf8).write(to: migrated.appendingPathComponent("app-usage-v1-backup-1.json"))
        let migrationHealth = BackupIntegrity.health(of: migrated)
        expect(migrationHealth.migrationCopies.contains("app-usage-v1-backup-1.json"),
               "a v1 migration copy should be named as such, got \(migrationHealth.migrationCopies)", &problems)
        expect(migrationHealth.setAside.isEmpty,
               "a migration copy is not a set-aside unreadable file, got \(migrationHealth.setAside)", &problems)

        let missing = BackupIntegrity.health(of: data.appendingPathComponent("no-such-folder"))
        expect(!missing.folderPresent, "a missing data folder is reported", &problems)
        return problems
    }

    private static func rollbackAndAncestorLinksStayIsolated() -> [String] {
        var problems: [String] = []
        defer { resetHooks() }
        let live = folder(), root = folder(), dest = folder()
        try? Data("[]".utf8).write(to: live.appendingPathComponent("sessions.json"))
        try? Data("[]".utf8).write(to: live.appendingPathComponent("app-usage.json"))
        guard let backup = try? DataBackup.make(from: live, preferences: nil, into: root,
                                                at: SelfTest.base, isICloudDrive: false) else {
            return ["a backup for rollback checks was not made"]
        }
        BackupIntegrity.testingDuringCopy = { destination in
            try? Data("keep".utf8).write(to: destination.appendingPathComponent("keep.txt"))
        }
        BackupIntegrity.testingFailCopyAfter = 1
        do {
            try BackupIntegrity.recover(from: backup, to: dest, liveDataDirectory: live)
            problems.append("an interrupted recovery claimed success")
        } catch {
            expect((try? Data(contentsOf: dest.appendingPathComponent("keep.txt"))) == Data("keep".utf8),
                   "rollback must leave an unrelated file, keep.txt missing", &problems)
        }
        resetHooks()

        let aliasParent = live.deletingLastPathComponent().appendingPathComponent("alias-\(UUID().uuidString)")
        if (try? FileManager.default.createSymbolicLink(at: aliasParent, withDestinationURL: live)) != nil {
            defer { try? FileManager.default.removeItem(at: aliasParent) }
            let nested = aliasParent.appendingPathComponent("inside-live", isDirectory: true)
            try? FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            do {
                try BackupIntegrity.recover(from: backup, to: nested, liveDataDirectory: live)
                problems.append("recovery through a symlink into live data claimed success")
            } catch {
                expect(FileManager.default.fileExists(atPath: live.appendingPathComponent("sessions.json").path),
                       "live sessions.json must stay after a refused ancestor-link recovery", &problems)
            }
        }
        return problems
    }

    private static func recoveredFolderAndMetadataStayIntact() -> [String] {
        var problems: [String] = []
        let live = folder(), root = folder(), recovered = folder(), again = folder()
        try? Data("[]".utf8).write(to: live.appendingPathComponent("sessions.json"))
        guard let backup = try? DataBackup.make(from: live, preferences: ["fc.dailyGoal": 3_600],
                                                into: root, at: SelfTest.base, isICloudDrive: false) else {
            return ["a backup for re-backup checks was not made"]
        }
        try? Data("finder".utf8).write(to: backup.appendingPathComponent(".DS_Store"))
        let withFinder = BackupIntegrity.inspect(backup)
        expect(withFinder.status == .intact, "Finder metadata must not spoil hashes, got \(withFinder.status)",
               &problems)
        do {
            try BackupIntegrity.recover(from: backup, to: recovered, liveDataDirectory: live)
        } catch {
            return ["recovery before re-backup failed: \(error.localizedDescription)"]
        }
        guard let second = try? DataBackup.make(from: recovered, preferences: nil, into: again,
                                                at: SelfTest.base, isICloudDrive: false) else {
            return ["backing up a recovered folder failed"]
        }
        let preview = BackupIntegrity.inspect(second)
        expect(preview.status == .intact, "a backup of a recovered folder should read intact, got \(preview.status)",
               &problems)
        if let manifest = try? BackupIntegrity.readManifest(at: second.appendingPathComponent(BackupIntegrity.manifestFile)) {
            expect(!manifest.files.contains(where: { $0.path == BackupIntegrity.manifestFile }),
                   "the new manifest must not list itself", &problems)
        } else {
            problems.append("the second backup has no readable manifest")
        }
        return problems
    }

    private static func unrecognizedAndFutureFormatsStayClosed() -> [String] {
        var problems: [String] = []
        let documents = folder()
        try? Data("notes".utf8).write(to: documents.appendingPathComponent("notes.txt"))
        let unrecognized = BackupIntegrity.inspect(documents)
        expect(unrecognized.status == .unrecognized,
               "an unrelated folder should read unrecognized, got \(unrecognized.status)", &problems)
        expect(!unrecognized.canExport && !unrecognized.canRecover,
               "an unrelated folder must not export or recover", &problems)

        let future = folder()
        try? Data("[]".utf8).write(to: future.appendingPathComponent("sessions.json"))
        let manifest = """
        {"format":"daybook-backup-manifest","version":2,"createdAt":"2026-12-20T00:00:00Z","files":[]}
        """
        try? Data(manifest.utf8).write(to: future.appendingPathComponent(BackupIntegrity.manifestFile))
        let unsupported = BackupIntegrity.inspect(future)
        expect(unsupported.status == .unsupported,
               "a future manifest should read unsupported, got \(unsupported.status)", &problems)
        expect(!unsupported.canRecover && !unsupported.canExport,
               "a future manifest must not recover or export", &problems)
        return problems
    }

    private static func absentSourceAndOverlappingHealthStaySafe() -> [String] {
        var problems: [String] = []
        // The absence is represented by nil, as it is on a new installation.
        let parent = folder()
        let decoy = parent.appendingPathComponent("no-data-yet", isDirectory: true)
        try? FileManager.default.createDirectory(at: decoy, withIntermediateDirectories: true)
        try? Data("secret".utf8).write(to: decoy.appendingPathComponent("secret.txt"))
        guard let exported = try? DataBackup.make(from: Optional<URL>.none, preferences: ["fc.dailyGoal": 1],
                                                  into: parent, at: SelfTest.base, isICloudDrive: false) else {
            return ["an empty-source export was not made"]
        }
        expect(!FileManager.default.fileExists(atPath: exported.appendingPathComponent("secret.txt").path),
               "an absent data folder must not copy a neighbour named no-data-yet", &problems)
        expect(BackupIntegrity.inspect(exported).status == .intact,
               "an empty-source backup should still hash, got \(BackupIntegrity.inspect(exported).status)",
               &problems)

        let data = folder(), root = folder(), dest = folder()
        try? Data("[]".utf8).write(to: data.appendingPathComponent("sessions.json"))
        guard let backup = try? DataBackup.make(from: data, preferences: nil, into: root,
                                                at: SelfTest.base, isICloudDrive: false) else {
            return problems + ["a backup for overlap checks was not made"]
        }
        let suite = "fc-selftest-backup-busy-\(UUID().uuidString)"
        defer { MemoryDefaults.remove(named: suite) }
        guard let defaults = MemoryDefaults.suite(named: suite) else { return problems + ["no isolated preferences"] }
        var held: [() -> Void] = []
        let model = SettingsModel(store: PersistenceStore(defaults: defaults), isTrackingEnabled: false,
                                  onChange: {}, onTrackingChanged: { _ in }, dataDirectory: data,
                                  backupRoot: root, backupWork: { held.append($0) })
        model.recoverBackup(from: backup, to: dest)
        model.refreshLocalDataHealth(announce: true)
        expect(held.count == 2, "recovery and health should both be queued, got \(held.count)", &problems)
        if held.count == 2 {
            held[1]()
            expect(model.backupIntegrityBusy, "health finishing must not clear busy while recovery is queued",
                   &problems)
            held[0]()
            expect(!model.backupIntegrityBusy, "busy should clear after both operations finish", &problems)
            expect(model.backupIntegrityStatus?.contains("Readable") == true
                   || model.localDataHealth != nil,
                   "a manual health check should publish a result", &problems)
        }
        return problems
    }
}
