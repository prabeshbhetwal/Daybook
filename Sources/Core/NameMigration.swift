#if !MAS_BUILD
import Darwin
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
        /// False when a running copy or an unverified move prevents safe startup.
        let canLaunch: Bool
        /// Non-nil when the old folder must stay in use instead of `named`.
        let keptLegacyDirectory: URL?
        /// True when folder migration completed (or was unnecessary) and
        /// preferences were carried; false when migration was refused/aborted.
        let preferencesCarried: Bool
    }

    /// Runs once, at launch, before the app's stores exist, and while this
    /// process holds the launch lock (`InstanceLock.launchFileName`). A live
    /// writer or a folder that changed during the move can block launch.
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
                        renameExclusive: ExclusiveRename = renameatx_np,
                        log: (String) -> Void = { Diagnostics.log($0) }) -> MigrationResult {
        guard !legacyAppIsRunning() else {
            log("\(legacyFolderName) is still running, so its history was not moved")
            return MigrationResult(canLaunch: false, keptLegacyDirectory: nil, preferencesCarried: false)
        }
        let legacy = support.appendingPathComponent(legacyFolderName, isDirectory: true)
        guard let folderOutcome = carryFolderOutcome(from: legacy, to: named, fileManager: fileManager,
                                                     renameExclusive: renameExclusive, log: log) else {
            return MigrationResult(canLaunch: false, keptLegacyDirectory: nil, preferencesCarried: false)
        }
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
    /// Links are never followed or replaced at any ancestor or leaf: parent
    /// directories are opened via `TrustedDirectoryWalk` from `/` and kept
    /// open for the entire migration. Inspection, `.DS_Store` clearing, empty
    /// directory removal (`unlinkat(..., AT_REMOVEDIR)`), and the final move
    /// (`renameatx_np(..., RENAME_EXCL)`) are all descriptor-relative with
    /// `(st_dev, st_ino)` revalidation. An old folder whose instance lock a
    /// running copy holds stays where it is, so a live folder is never moved
    /// from under its writer.
    @discardableResult
    static func carryFolder(from legacy: URL, to current: URL,
                            fileManager: FileManager = .default,
                            log: (String) -> Void = { Diagnostics.log($0) }) -> URL {
        carryFolderOutcome(from: legacy, to: current, fileManager: fileManager, log: log)?.directory ?? legacy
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

    // MARK: - Verified Descriptor-Relative POSIX Folder Migration

    private enum EntryState: Equatable {
        case missing
        case present(mode_t, TrustedDirectoryWalk.FileIdentity)
        case unreadable(Int32)
    }

    private enum CurrentFolderDisposition {
        case holdsHistory
        case clearedForRemoval
        case keepLegacy(String)
    }

    typealias ExclusiveRename = (Int32, UnsafePointer<CChar>, Int32, UnsafePointer<CChar>, UInt32) -> Int32

    /// Nil means neither path can be selected safely for launch.
    private static func carryFolderOutcome(
        from legacy: URL,
        to current: URL,
        fileManager: FileManager,
        renameExclusive: ExclusiveRename = renameatx_np,
        log: (String) -> Void
    ) -> (directory: URL, completed: Bool)? {
        _ = fileManager

        guard let legacyComponents = TrustedDirectoryWalk.validatedComponents(for: legacy),
              let legacyName = legacyComponents.last else {
            log("\(legacy.lastPathComponent) has an unsafe path, so migration did not complete")
            return (current, false)
        }
        let legacyParentComponents = Array(legacyComponents.dropLast())
        let legacyParentLabel = legacyParentComponents.last ?? "/"

        let legacyParentFD: Int32
        switch TrustedDirectoryWalk.openDirectory(components: legacyParentComponents, createMissing: false) {
        case .opened(let fd):
            legacyParentFD = fd
        case .missing:
            return validateWhenLegacyMissing(
                current: current,
                knownMissingParent: legacyParentComponents,
                existingParent: nil,
                log: log
            )
        case .unsafe:
            log("\(legacyParentLabel) is a link or unsafe path, so \(legacyName) was not moved")
            return (current, false)
        case .unavailable(let err):
            log("\(legacyParentLabel) could not be checked (errno \(err)), so \(legacyName) was not moved")
            return (current, false)
        }
        defer { close(legacyParentFD) }

        var legacyParentInfo = stat()
        guard TrustedDirectoryWalk.retryOnInterrupt({ fstat(legacyParentFD, &legacyParentInfo) }) == 0,
              (legacyParentInfo.st_mode & S_IFMT) == S_IFDIR else {
            log("\(legacyParentLabel) is not a folder, so \(legacyName) was not moved")
            return (current, false)
        }

        let legacyIdentity: TrustedDirectoryWalk.FileIdentity
        switch entryState(inParentFD: legacyParentFD, name: legacyName) {
        case .missing:
            return validateWhenLegacyMissing(
                current: current,
                knownMissingParent: nil,
                existingParent: (legacyParentComponents, legacyParentFD),
                log: log
            )
        case .present(let mode, _) where mode == S_IFLNK:
            log("\(legacyName) is a link, so it was not followed or moved")
            return (current, false)
        case .present(let mode, let identity) where mode == S_IFDIR:
            legacyIdentity = identity
        case .present:
            log("\(legacyName) is not a folder, so it was not moved")
            return (current, false)
        case .unreadable(let err):
            log("\(legacyName) could not be checked (errno \(err)), so it was not moved")
            return (current, false)
        }

        guard let currentComponents = TrustedDirectoryWalk.validatedComponents(for: current),
              let currentName = currentComponents.last else {
            log("\(current.lastPathComponent) has an unsafe path, so \(legacyName) stays in use")
            return (legacy, false)
        }
        let currentParentComponents = Array(currentComponents.dropLast())
        let currentParentLabel = currentParentComponents.last ?? "/"

        let currentParentFD: Int32
        let ownsCurrentParentFD: Bool
        if currentParentComponents == legacyParentComponents {
            if legacyName == currentName {
                return (current, true)
            }
            currentParentFD = legacyParentFD
            ownsCurrentParentFD = false
        } else {
            switch TrustedDirectoryWalk.openDirectory(components: currentParentComponents, createMissing: false) {
            case .opened(let fd):
                currentParentFD = fd
                ownsCurrentParentFD = true
            case .missing:
                log("\(currentParentLabel) is missing, so \(legacyName) stays in use")
                return (legacy, false)
            case .unsafe:
                log("\(currentParentLabel) is a link or unsafe path, so \(legacyName) stays in use")
                return (legacy, false)
            case .unavailable(let err):
                log("\(currentParentLabel) could not be checked (errno \(err)), so \(legacyName) stays in use")
                return (legacy, false)
            }
        }
        defer {
            if ownsCurrentParentFD {
                close(currentParentFD)
            }
        }

        if ownsCurrentParentFD {
            var currentParentInfo = stat()
            guard TrustedDirectoryWalk.retryOnInterrupt({ fstat(currentParentFD, &currentParentInfo) }) == 0,
                  (currentParentInfo.st_mode & S_IFMT) == S_IFDIR else {
                log("\(currentParentLabel) is not a folder, so \(legacyName) stays in use")
                return (legacy, false)
            }
            if legacyParentInfo.st_dev == currentParentInfo.st_dev
                && legacyParentInfo.st_ino == currentParentInfo.st_ino
                && legacyName == currentName {
                return (current, true)
            }
        }

        if InstanceLock.isHeld(inParentFD: legacyParentFD,
                               directoryName: legacyName,
                               expectedIdentity: legacyIdentity)
            || InstanceLock.isFallbackHeld(for: legacy) {
            log("\(legacyName) is in use by a running copy, so it stays where it is")
            return (legacy, false)
        }

        // A fallback owner can be using even an empty or missing folder.
        guard !InstanceLock.isFallbackHeld(for: current) else {
            log("could not establish exclusive access to \(currentName), so migration stopped")
            return nil
        }
        switch entryState(inParentFD: currentParentFD, name: currentName) {
        case .missing:
            break
        case .present(let mode, _) where mode == S_IFLNK:
            // Never inspect or follow a link at `current`.
            log("\(currentName) is a link, so it is not replaced and \(legacyName) stays in use")
            return (legacy, false)
        case .present(let mode, let currentIdentity) where mode == S_IFDIR:
            guard !InstanceLock.isHeld(inParentFD: currentParentFD, directoryName: currentName,
                                       expectedIdentity: currentIdentity) else {
                log("could not establish exclusive access to \(currentName), so migration stopped")
                return nil
            }
            switch inspectAndClearCurrentDirectory(
                parentFD: currentParentFD,
                name: currentName,
                expectedIdentity: currentIdentity,
                legacyName: legacyName
            ) {
            case .holdsHistory:
                log("both \(legacyName) and \(currentName) hold history; "
                    + "using \(currentName) and leaving the other as it is")
                return (current, true)
            case .keepLegacy(let message):
                log(message)
                return (legacy, false)
            case .clearedForRemoval:
                // Revalidate that `currentName` still names the exact inspected
                // directory before descriptor-relative removal.
                guard case .present(let verifiedMode, let verifiedIdentity) =
                        entryState(inParentFD: currentParentFD, name: currentName),
                      verifiedMode == S_IFDIR,
                      verifiedIdentity == currentIdentity else {
                    log("\(currentName) changed before it could be cleared, so \(legacyName) stays in use")
                    return (legacy, false)
                }
                if TrustedDirectoryWalk.retryOnInterrupt({
                    unlinkat(currentParentFD, currentName, AT_REMOVEDIR)
                }) != 0 {
                    let err = errno
                    log("could not clear the empty \(currentName) folder, so "
                        + "\(legacyName) stays in use: errno \(err)")
                    return (legacy, false)
                }
            }
        case .present:
            log("\(currentName) is not a folder, so \(legacyName) stays in use")
            return (legacy, false)
        case .unreadable(let err):
            log("\(currentName) could not be checked (errno \(err)), so \(legacyName) stays in use")
            return (legacy, false)
        }

        // Revalidate `legacy` immediately before moving it.
        guard case .present(let verifiedLegacyMode, let verifiedLegacyIdentity) =
                entryState(inParentFD: legacyParentFD, name: legacyName),
              verifiedLegacyMode == S_IFDIR,
              verifiedLegacyIdentity == legacyIdentity else {
            log("\(legacyName) changed during migration, so launch stopped")
            return nil
        }

        // A separate existence check cannot make a plain rename exclusive.
        let result = legacyName.withCString { source in
            currentName.withCString { destination in
                TrustedDirectoryWalk.retryOnInterrupt {
                    renameExclusive(legacyParentFD, source, currentParentFD, destination, UInt32(RENAME_EXCL))
                }
            }
        }
        guard result == 0 else {
            let renameErr = errno
            log("could not rename \(legacyName) to \(currentName), so it stays in use where it is: errno \(renameErr)")
            return (legacy, false)
        }
        guard entryState(inParentFD: currentParentFD, name: currentName) == .present(mode_t(S_IFDIR), legacyIdentity) else {
            log("could not verify the moved \(currentName) folder, so launch stopped")
            return nil
        }
        return (current, true)
    }

    private static func validateWhenLegacyMissing(
        current: URL,
        knownMissingParent: [String]?,
        existingParent: (components: [String], fd: Int32)?,
        log: (String) -> Void
    ) -> (directory: URL, completed: Bool) {
        guard let currentComponents = TrustedDirectoryWalk.validatedComponents(for: current),
              let currentName = currentComponents.last else {
            log("\(current.lastPathComponent) has an unsafe path, so migration did not complete")
            return (current, false)
        }
        let currentParentComponents = Array(currentComponents.dropLast())
        let currentParentLabel = currentParentComponents.last ?? "/"

        if let knownMissingParent, knownMissingParent == currentParentComponents {
            return (current, true)
        }

        let currentParentFD: Int32
        let ownsCurrentParentFD: Bool
        if let existingParent, existingParent.components == currentParentComponents {
            currentParentFD = existingParent.fd
            ownsCurrentParentFD = false
        } else {
            switch TrustedDirectoryWalk.openDirectory(components: currentParentComponents, createMissing: false) {
            case .opened(let fd):
                currentParentFD = fd
                ownsCurrentParentFD = true
            case .missing:
                return (current, true)
            case .unsafe:
                log("\(currentParentLabel) is a link or unsafe path, so migration did not complete")
                return (current, false)
            case .unavailable(let err):
                log("\(currentParentLabel) could not be checked (errno \(err)), so migration did not complete")
                return (current, false)
            }
        }
        defer {
            if ownsCurrentParentFD {
                close(currentParentFD)
            }
        }

        switch entryState(inParentFD: currentParentFD, name: currentName) {
        case .missing:
            return (current, true)
        case .present(let mode, _) where mode == S_IFDIR:
            return (current, true)
        case .present(let mode, _) where mode == S_IFLNK:
            log("\(currentName) is a link, so migration did not complete")
            return (current, false)
        case .present:
            log("\(currentName) is not a folder, so migration did not complete")
            return (current, false)
        case .unreadable(let err):
            log("\(currentName) could not be checked (errno \(err)), so migration did not complete")
            return (current, false)
        }
    }

    /// Inspects `name` under `parentFD` via an `O_DIRECTORY | O_NOFOLLOW`
    /// descriptor verified against `expectedIdentity` and, if it holds only
    /// `.`, `..`, and optionally a regular `.DS_Store`, unlinks `.DS_Store`
    /// via `unlinkat` so the caller can remove the directory descriptor-relative
    /// via `unlinkat(parentFD, name, AT_REMOVEDIR)`.
    private static func inspectAndClearCurrentDirectory(
        parentFD: Int32,
        name: String,
        expectedIdentity: TrustedDirectoryWalk.FileIdentity,
        legacyName: String
    ) -> CurrentFolderDisposition {
        let dirFD = TrustedDirectoryWalk.retryOnInterrupt {
            openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard dirFD >= 0 else {
            let err = errno
            return .keepLegacy("could not inspect \(name) (errno \(err)), so \(legacyName) stays in use")
        }
        defer { close(dirFD) }

        var dirInfo = stat()
        guard TrustedDirectoryWalk.retryOnInterrupt({ fstat(dirFD, &dirInfo) }) == 0,
              (dirInfo.st_mode & S_IFMT) == S_IFDIR,
              dirInfo.st_dev == expectedIdentity.dev,
              dirInfo.st_ino == expectedIdentity.ino else {
            return .keepLegacy("\(name) is not the verified folder, so \(legacyName) stays in use")
        }

        let dupFD = TrustedDirectoryWalk.retryOnInterrupt { fcntl(dirFD, F_DUPFD_CLOEXEC, 0) }
        guard dupFD >= 0 else {
            let err = errno
            return .keepLegacy("could not inspect \(name) (errno \(err)), so \(legacyName) stays in use")
        }
        guard let dirStream = fdopendir(dupFD) else {
            let err = errno
            close(dupFD)
            return .keepLegacy("could not list \(name) (errno \(err)), so \(legacyName) stays in use")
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
                    return .keepLegacy("could not list \(name) (errno \(readErr)), so \(legacyName) stays in use")
                }
                break
            }
            let itemName = entryName(entry)
            if itemName == "." || itemName == ".." { continue }

            var entryInfo = stat()
            let statOK = TrustedDirectoryWalk.retryOnInterrupt {
                fstatat(dirFD, itemName, &entryInfo, AT_SYMLINK_NOFOLLOW)
            } == 0
            let isRegularFile = statOK && (entryInfo.st_mode & S_IFMT) == S_IFREG

            if historyFiles.contains(itemName) && isRegularFile {
                hasHistory = true
            } else if itemName == ".DS_Store" && isRegularFile {
                hasDSStore = true
            } else {
                hasOtherEntry = true
            }
        }

        if hasHistory {
            return .holdsHistory
        }
        if hasOtherEntry {
            return .keepLegacy("\(name) holds other files, so \(legacyName) stays in use")
        }
        if hasDSStore {
            if TrustedDirectoryWalk.retryOnInterrupt({ unlinkat(dirFD, ".DS_Store", 0) }) != 0 {
                let err = errno
                if err != ENOENT {
                    return .keepLegacy("could not clear the empty \(name) folder, so "
                        + "\(legacyName) stays in use: errno \(err)")
                }
            }
        }
        return .clearedForRemoval
    }

    /// Distinguishes genuinely missing (`ENOENT`) from links, folders, other
    /// file types, and `fstatat` errors (`EACCES`, `ELOOP`, `ENOTDIR`, etc.).
    private static func entryState(inParentFD parentFD: Int32, name: String) -> EntryState {
        var info = stat()
        if TrustedDirectoryWalk.retryOnInterrupt({
            fstatat(parentFD, name, &info, AT_SYMLINK_NOFOLLOW)
        }) == 0 {
            return .present(
                info.st_mode & S_IFMT,
                TrustedDirectoryWalk.FileIdentity(dev: info.st_dev, ino: info.st_ino)
            )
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
