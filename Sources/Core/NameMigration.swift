#if !MAS_BUILD
import Foundation

/// The app was called FocusContinuity until October 2026. Its first launch
/// under the new name carries the history folder and the preferences across
/// to the new names before anything opens them; the iCloud Drive backups
/// folder follows on the next backup, when the app is in iCloud Drive anyway.
/// Nothing is deleted: the old preferences stay where they were, and a folder
/// that cannot be moved is used where it is.
///
/// This file keeps the old name on purpose; it is the only place that may.
enum NameMigration {
    static let legacyFolderName = "FocusContinuity"
    static let legacyBackupFolderName = "FocusContinuity Backups"
    static let legacyDomain = "com.prabesh.focuscontinuity"
    /// Written to the new preferences once the old ones have been carried;
    /// after that the old domain is not read again. No `fc.` prefix, so it
    /// stays out of backups.
    static let carriedKey = "NameMigration.carriedLegacyPreferences"
    /// The files that make a folder a history folder.
    static let historyFiles = ["sessions.json", "app-usage.json"]

    /// Set at launch only when the old history folder had to stay where it
    /// was; `SessionArchive.defaultDirectory` then keeps using it.
    private(set) static var keptLegacyDirectory: URL?

    /// Result of running migration against explicit directories and defaults.
    struct MigrationResult: Equatable {
        /// False only when the app under the old name is still running and
        /// startup must abort rather than open a second writer.
        let canLaunch: Bool
        /// Non-nil when the old folder must stay in use instead of `named`.
        let keptLegacyDirectory: URL?
        /// True when folder migration completed (or was unnecessary) and
        /// preferences were carried; false when migration was refused/aborted.
        let preferencesCarried: Bool
    }

    /// Runs once, at launch, before the app's stores exist, and while this
    /// process holds the launch lock (`InstanceLock.launchFileName`). False,
    /// with nothing moved or carried, when the app under the old name is still
    /// running: it writes the same history, so moving its folder from under it
    /// would leave two writers on two copies. The caller does not start then.
    ///
    /// Preferences are only carried when folder migration completes cleanly;
    /// any refusal/abort (symlink, unexpected entry, parent verification
    /// failure, live lock, or failed rename) leaves preferences untouched.
    @discardableResult
    static func run(defaults: UserDefaults = .standard,
                    domain: String = FocusConstants.bundleIdentifier,
                    legacyAppIsRunning: () -> Bool = { false }) -> Bool {
        let result = migrate(defaults: defaults,
                             domain: domain,
                             support: SessionArchive.supportDirectory,
                             named: SessionArchive.namedDirectory,
                             legacyAppIsRunning: legacyAppIsRunning)
        guard result.canLaunch else { return false }
        keptLegacyDirectory = result.keptLegacyDirectory
        return true
    }

    /// Testable entry point for the full launch migration pipeline without
    /// mutating `keptLegacyDirectory` or touching live Application Support.
    @discardableResult
    static func migrate(defaults: UserDefaults,
                        domain: String,
                        support: URL,
                        named: URL,
                        legacyDomain: String = NameMigration.legacyDomain,
                        fileManager: FileManager = .default,
                        legacyAppIsRunning: () -> Bool = { false },
                        log: (String) -> Void = { Diagnostics.log($0) }) -> MigrationResult {
        guard !legacyAppIsRunning() else {
            log("\(legacyFolderName) is still running, so its history was not moved")
            return MigrationResult(canLaunch: false, keptLegacyDirectory: nil, preferencesCarried: false)
        }
        let legacy = support.appendingPathComponent(legacyFolderName, isDirectory: true)
        let folderOutcome = carryFolderOutcome(from: legacy, to: named, fileManager: fileManager, log: log)
        let kept = folderOutcome.directory.standardizedFileURL == named.standardizedFileURL
            ? nil
            : folderOutcome.directory
        guard folderOutcome.completed else {
            return MigrationResult(canLaunch: true, keptLegacyDirectory: kept, preferencesCarried: false)
        }
        carryPreferences(from: legacyDomain, to: domain, in: defaults)
        return MigrationResult(canLaunch: true, keptLegacyDirectory: kept, preferencesCarried: true)
    }

    /// What launch says when the app under the old name would not quit.
    static let legacyStillRunningTitle = "Quit \(legacyFolderName) to open Daybook"
    static let legacyStillRunningDetail = "\(legacyFolderName) is still running and didn't quit when asked. "
        + "It records into the same history, so Daybook didn't start and nothing was moved. "
        + "Quit \(legacyFolderName), then open Daybook again."

    /// Carries `<support>/FocusContinuity` to `named`. Returns the old folder
    /// when it has to stay in use, nil when `named` is the one to use.
    static func carryFolders(support: URL, named: URL,
                             fileManager: FileManager = .default,
                             log: (String) -> Void = { Diagnostics.log($0) }) -> URL? {
        let legacy = support.appendingPathComponent(legacyFolderName, isDirectory: true)
        let used = carryFolder(from: legacy, to: named, fileManager: fileManager, log: log)
        return used.standardizedFileURL == named.standardizedFileURL ? nil : used
    }

    /// Moves the folder `legacy` to `current` and returns the folder to use.
    /// A new folder with nothing in it (Open data folder creates one) gives
    /// way to the old. When the new folder already holds history, it is used
    /// and the old one is left as it is; when it holds anything else, the old
    /// one stays in use, so history is never hidden behind a stray file.
    ///
    /// Links are never followed or replaced: an old folder that is a link is
    /// not moved or used, and a new folder that is a link is never inspected
    /// or removed to make way. Parent directories are verified as real
    /// directories via `lstat`, and an empty `current` folder is cleared via
    /// `open(..., O_DIRECTORY | O_NOFOLLOW)`, `unlinkat`, and non-recursive
    /// `rmdir`. An old folder whose instance lock a running copy holds stays
    /// where it is, so a live folder is never moved from under its writer.
    @discardableResult
    static func carryFolder(from legacy: URL, to current: URL,
                            fileManager: FileManager = .default,
                            log: (String) -> Void = { Diagnostics.log($0) }) -> URL {
        carryFolderOutcome(from: legacy, to: current, fileManager: fileManager, log: log).directory
    }

    /// Copies the old preferences under the new domain, once. Keys the new
    /// domain already has are kept; the old domain is left untouched.
    static func carryPreferences(from legacyDomain: String, to domain: String, in defaults: UserDefaults) {
        guard legacyDomain != domain else { return }
        var current = defaults.persistentDomain(forName: domain) ?? [:]
        guard current[carriedKey] == nil else { return }
        let legacy = defaults.persistentDomain(forName: legacyDomain) ?? [:]
        current.merge(legacy) { kept, _ in kept }
        current[carriedKey] = true
        defaults.setPersistentDomain(current, forName: domain)
    }

    // MARK: - Verified POSIX Folder Migration

    private enum EntryState: Equatable {
        case missing
        case present(mode_t)
        case unreadable(Int32)
    }

    private enum CurrentFolderDisposition {
        case holdsHistory
        case clearedForRemoval
        case keepLegacy(String)
    }

    private static func carryFolderOutcome(
        from legacy: URL,
        to current: URL,
        fileManager: FileManager,
        log: (String) -> Void
    ) -> (directory: URL, completed: Bool) {
        let legacyStd = legacy.standardizedFileURL
        let currentStd = current.standardizedFileURL
        guard legacyStd != currentStd else { return (current, true) }

        let legacyParent = legacyStd.deletingLastPathComponent()
        let currentParent = currentStd.deletingLastPathComponent()
        let legacyParentState = entryState(legacyParent)
        let currentParentState = legacyParent == currentParent
            ? legacyParentState
            : entryState(currentParent)

        switch legacyParentState {
        case .missing:
            return validateWhenLegacyMissing(current: current,
                                             currentParent: currentParent,
                                             currentParentState: currentParentState,
                                             log: log)
        case .present(let mode) where mode == S_IFDIR:
            break
        case .present(let mode) where mode == S_IFLNK:
            log("\(legacyParent.lastPathComponent) is a link, so \(legacy.lastPathComponent) was not moved")
            return (current, false)
        case .present:
            log("\(legacyParent.lastPathComponent) is not a folder, so \(legacy.lastPathComponent) was not moved")
            return (current, false)
        case .unreadable(let err):
            log("\(legacyParent.lastPathComponent) could not be checked (errno \(err)), "
                + "so \(legacy.lastPathComponent) was not moved")
            return (current, false)
        }

        switch entryState(legacy) {
        case .missing:
            return validateWhenLegacyMissing(current: current,
                                             currentParent: currentParent,
                                             currentParentState: currentParentState,
                                             log: log)
        case .present(let mode) where mode == S_IFLNK:
            log("\(legacy.lastPathComponent) is a link, so it was not followed or moved")
            return (current, false)
        case .present(let mode) where mode == S_IFDIR:
            break
        case .present:
            log("\(legacy.lastPathComponent) is not a folder, so it was not moved")
            return (current, false)
        case .unreadable(let err):
            log("\(legacy.lastPathComponent) could not be checked (errno \(err)), so it was not moved")
            return (current, false)
        }

        switch currentParentState {
        case .present(let mode) where mode == S_IFDIR:
            break
        case .present(let mode) where mode == S_IFLNK:
            log("\(currentParent.lastPathComponent) is a link, so \(legacy.lastPathComponent) stays in use")
            return (legacy, false)
        case .present:
            log("\(currentParent.lastPathComponent) is not a folder, so \(legacy.lastPathComponent) stays in use")
            return (legacy, false)
        case .missing:
            log("\(currentParent.lastPathComponent) is missing, so \(legacy.lastPathComponent) stays in use")
            return (legacy, false)
        case .unreadable(let err):
            log("\(currentParent.lastPathComponent) could not be checked (errno \(err)), "
                + "so \(legacy.lastPathComponent) stays in use")
            return (legacy, false)
        }

        if InstanceLock.isHeld(in: legacy) {
            log("\(legacy.lastPathComponent) is in use by a running copy, so it stays where it is")
            return (legacy, false)
        }

        switch entryState(current) {
        case .missing:
            break
        case .present(let mode) where mode == S_IFLNK:
            // Never inspect or follow a link at `current`.
            log("\(current.lastPathComponent) is a link, so it is not replaced and "
                + "\(legacy.lastPathComponent) stays in use")
            return (legacy, false)
        case .present(let mode) where mode == S_IFDIR:
            switch inspectAndClearCurrentDirectory(at: current, legacyName: legacy.lastPathComponent) {
            case .holdsHistory:
                log("both \(legacy.lastPathComponent) and \(current.lastPathComponent) hold history; "
                    + "using \(current.lastPathComponent) and leaving the other as it is")
                return (current, true)
            case .keepLegacy(let message):
                log(message)
                return (legacy, false)
            case .clearedForRemoval:
                // Both dirStream and dirFD are closed before non-recursive rmdir,
                // so any concurrent file creation safely fails with ENOTEMPTY.
                if retryOnInterrupt({ rmdir(normalizedPath(current)) }) != 0 {
                    let err = errno
                    log("could not clear the empty \(current.lastPathComponent) folder, so "
                        + "\(legacy.lastPathComponent) stays in use: errno \(err)")
                    return (legacy, false)
                }
            }
        case .present:
            log("\(current.lastPathComponent) is not a folder, so \(legacy.lastPathComponent) stays in use")
            return (legacy, false)
        case .unreadable(let err):
            log("\(current.lastPathComponent) could not be checked (errno \(err)), "
                + "so \(legacy.lastPathComponent) stays in use")
            return (legacy, false)
        }

        do {
            try fileManager.moveItem(at: legacy, to: current)
            return (current, true)
        } catch {
            log("could not rename \(legacy.lastPathComponent) to \(current.lastPathComponent), "
                + "so it stays in use where it is: \(error)")
            return (legacy, false)
        }
    }

    private static func validateWhenLegacyMissing(
        current: URL,
        currentParent: URL,
        currentParentState: EntryState,
        log: (String) -> Void
    ) -> (directory: URL, completed: Bool) {
        switch currentParentState {
        case .missing:
            return (current, true)
        case .present(let mode) where mode == S_IFDIR:
            break
        case .present(let mode) where mode == S_IFLNK:
            log("\(currentParent.lastPathComponent) is a link, so migration did not complete")
            return (current, false)
        case .present:
            log("\(currentParent.lastPathComponent) is not a folder, so migration did not complete")
            return (current, false)
        case .unreadable(let err):
            log("\(currentParent.lastPathComponent) could not be checked (errno \(err)), "
                + "so migration did not complete")
            return (current, false)
        }

        switch entryState(current) {
        case .missing:
            return (current, true)
        case .present(let mode) where mode == S_IFDIR:
            return (current, true)
        case .present(let mode) where mode == S_IFLNK:
            log("\(current.lastPathComponent) is a link, so migration did not complete")
            return (current, false)
        case .present:
            log("\(current.lastPathComponent) is not a folder, so migration did not complete")
            return (current, false)
        case .unreadable(let err):
            log("\(current.lastPathComponent) could not be checked (errno \(err)), "
                + "so migration did not complete")
            return (current, false)
        }
    }

    /// Inspects `current` via an `O_DIRECTORY | O_NOFOLLOW` descriptor and, if
    /// it holds only `.`, `..`, and optionally a regular `.DS_Store`, unlinks
    /// `.DS_Store` via `unlinkat` so the caller can remove `current` with
    /// non-recursive `rmdir`.
    private static func inspectAndClearCurrentDirectory(
        at current: URL,
        legacyName: String
    ) -> CurrentFolderDisposition {
        let currentPath = normalizedPath(current)
        let dirFD = retryOnInterrupt {
            open(currentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard dirFD >= 0 else {
            let err = errno
            return .keepLegacy("could not inspect \(current.lastPathComponent) (errno \(err)), "
                + "so \(legacyName) stays in use")
        }
        defer { close(dirFD) }

        var dirInfo = stat()
        guard retryOnInterrupt({ fstat(dirFD, &dirInfo) }) == 0,
              (dirInfo.st_mode & S_IFMT) == S_IFDIR else {
            return .keepLegacy("\(current.lastPathComponent) is not a folder, so \(legacyName) stays in use")
        }

        let dupFD = retryOnInterrupt { fcntl(dirFD, F_DUPFD_CLOEXEC, 0) }
        guard dupFD >= 0 else {
            let err = errno
            return .keepLegacy("could not inspect \(current.lastPathComponent) (errno \(err)), "
                + "so \(legacyName) stays in use")
        }
        guard let dirStream = fdopendir(dupFD) else {
            let err = errno
            close(dupFD)
            return .keepLegacy("could not list \(current.lastPathComponent) (errno \(err)), "
                + "so \(legacyName) stays in use")
        }
        defer { closedir(dirStream) }

        var hasHistory = false
        var hasDSStore = false
        var hasOtherEntry = false

        while true {
            errno = 0
            guard let entry = readdir(dirStream) else {
                let readErr = errno
                if readErr != 0 {
                    return .keepLegacy("could not list \(current.lastPathComponent) (errno \(readErr)), "
                        + "so \(legacyName) stays in use")
                }
                break
            }
            let name = entryName(entry)
            if name == "." || name == ".." { continue }

            var entryInfo = stat()
            let statOK = retryOnInterrupt {
                fstatat(dirFD, name, &entryInfo, AT_SYMLINK_NOFOLLOW)
            } == 0
            let isRegularFile = statOK && (entryInfo.st_mode & S_IFMT) == S_IFREG

            if historyFiles.contains(name) && isRegularFile {
                hasHistory = true
            } else if name == ".DS_Store" && isRegularFile {
                hasDSStore = true
            } else {
                hasOtherEntry = true
            }
        }

        if hasHistory {
            return .holdsHistory
        }
        if hasOtherEntry {
            return .keepLegacy("\(current.lastPathComponent) holds other files, so \(legacyName) stays in use")
        }
        if hasDSStore {
            if retryOnInterrupt({ unlinkat(dirFD, ".DS_Store", 0) }) != 0 {
                let err = errno
                if err != ENOENT {
                    return .keepLegacy("could not clear the empty \(current.lastPathComponent) folder, so "
                        + "\(legacyName) stays in use: errno \(err)")
                }
            }
        }
        return .clearedForRemoval
    }

    private static func normalizedPath(_ url: URL) -> String {
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private static func retryOnInterrupt(_ body: () -> Int32) -> Int32 {
        while true {
            let result = body()
            if result >= 0 || errno != EINTR {
                return result
            }
        }
    }

    /// Distinguishes genuinely missing (`ENOENT`) from links, folders, other
    /// file types, and `lstat` errors (`EACCES`, `ELOOP`, `ENOTDIR`, etc.).
    private static func entryState(_ url: URL) -> EntryState {
        let path = normalizedPath(url)
        var info = stat()
        if retryOnInterrupt({ lstat(path, &info) }) == 0 {
            return .present(info.st_mode & S_IFMT)
        }
        let err = errno
        return err == ENOENT ? .missing : .unreadable(err)
    }

    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        withUnsafePointer(to: &entry.pointee.d_name) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                String(cString: $0)
            }
        }
    }
}
#endif
