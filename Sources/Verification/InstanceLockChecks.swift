import Foundation

/// One Daybook at a time: a second copy cannot take the data folder's lock
/// while the first holds it, and gets it once the first is gone.
enum InstanceLockChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A second copy cannot take the data folder while one runs, and can once it ends", secondCopyRefused),
        ("Authoritative fallback locks enforce cross-lock coherence as lock availability changes",
         authoritativeFallbackCoherence),
    ]

    private static func secondCopyRefused() -> [String] {
        var problems: [String] = []
        let folder = SelfTest.scratchDirectory()
        guard case .acquired(let first) = InstanceLock.acquire(in: folder) else {
            return ["the first copy did not get the lock"]
        }
        // A separate open is a separate lock, as it is in another process.
        let second = InstanceLock.acquire(in: folder)
        expect(second == .heldElsewhere, "a second copy is refused while the first runs, got \(second)", &problems)
        close(first)
        let third = InstanceLock.acquire(in: folder)
        if case .acquired(let descriptor) = third { close(descriptor) } else {
            problems.append("once the first copy ends the lock is free, got \(third)")
        }
        let file = folder.appendingPathComponent("not-a-folder")
        try? Data().write(to: file)
        let blocked = InstanceLock.acquire(in: file)
        expect(blocked == .unsafe, "a non-directory in place of the lock folder fails closed as unsafe, got \(blocked)",
               &problems)

        let readOnly = SelfTest.scratchDirectory()
        try? FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnly.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnly.path) }
        let unavailable = InstanceLock.acquire(in: readOnly)
        expect(unavailable == .unavailable,
               "a read-only folder with no lock file reports benign unavailable, got \(unavailable)", &problems)
        return problems
    }

    private static func authoritativeFallbackCoherence() -> [String] {
        var problems: [String] = []
        let manager = FileManager.default

        // 1. Primary starts read-only -> Copy A acquires fallback; primary recovers ->
        //    Copy B sees heldElsewhere and leaves primary unlocked; Copy A ends -> Copy C acquires primary.
        let fallbackRoot = SelfTest.scratchDirectory()
        let primary = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: primary, withIntermediateDirectories: true)
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: primary.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: primary.path) }

        let copyA = InstanceLock.acquireAuthoritative(in: primary, fallbackRoot: fallbackRoot)
        guard case .acquiredFallback(let fdA) = copyA else {
            return ["expected acquiredFallback on read-only primary, got \(copyA)"]
        }
        var closedA = false
        defer { if !closedA { close(fdA) } }

        var fallbackDirInfo = stat()
        let fallbackDir = InstanceLock.fallbackLockDirectory(under: fallbackRoot)
        expect(lstat(fallbackDir.path, &fallbackDirInfo) == 0 && (fallbackDirInfo.st_mode & 0o777) == 0o700,
               "fallback lock directory must be user-private (0o700)", &problems)

        // While primary is still read-only, another copy collides on the same fallback lock.
        let copyBReadOnly = InstanceLock.acquireAuthoritative(in: primary, fallbackRoot: fallbackRoot)
        expect(copyBReadOnly == .heldElsewhere,
               "second copy on read-only primary must see heldElsewhere, got \(copyBReadOnly)", &problems)

        // Primary recovers to writable while Copy A still holds the fallback lock.
        try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: primary.path)
        let copyBRecovered = InstanceLock.acquireAuthoritative(in: primary, fallbackRoot: fallbackRoot)
        expect(copyBRecovered == .heldElsewhere,
               "primary recovery while fallback lock is held must return heldElsewhere, got \(copyBRecovered)",
               &problems)
        expect(!InstanceLock.isHeld(in: primary),
               "primary descriptor must be closed when cross-lock check refuses launch", &problems)

        close(fdA)
        closedA = true

        let copyC = InstanceLock.acquireAuthoritative(in: primary, fallbackRoot: fallbackRoot)
        if case .acquired(let fdC) = copyC {
            close(fdC)
        } else {
            problems.append("once fallback holder exits, primary should acquire cleanly, got \(copyC)")
        }

        // 2. Primary starts writable -> Copy A acquires primary; primary becomes read-only
        //    (both 0o555 dir and 0o400 lock file forcing fallback probe) -> Copy B gets heldElsewhere.
        let writablePrimary = SelfTest.scratchDirectory()
        let fallbackRoot2 = SelfTest.scratchDirectory()
        let lockFile = writablePrimary.appendingPathComponent(InstanceLock.fileName)
        defer {
            try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: writablePrimary.path)
            try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockFile.path)
        }
        let primaryHolder = InstanceLock.acquireAuthoritative(in: writablePrimary, fallbackRoot: fallbackRoot2)
        guard case .acquired(let primaryFD) = primaryHolder else {
            problems.append("expected acquired on writable primary, got \(primaryHolder)")
            return problems
        }
        defer { close(primaryFD) }

        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: writablePrimary.path)
        let contenderDirRO = InstanceLock.acquireAuthoritative(in: writablePrimary, fallbackRoot: fallbackRoot2)
        expect(contenderDirRO == .heldElsewhere,
               "second copy sees heldElsewhere when primary dir becomes read-only, got \(contenderDirRO)", &problems)

        try? manager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: lockFile.path)
        let contenderFileRO = InstanceLock.acquireAuthoritative(in: writablePrimary, fallbackRoot: fallbackRoot2)
        expect(contenderFileRO == .heldElsewhere,
               "second copy sees heldElsewhere via primary O_RDONLY cross-check when primary O_RDWR is unavailable, got \(contenderFileRO)",
               &problems)
        expect(!InstanceLock.isFallbackHeld(for: writablePrimary, fallbackRoot: fallbackRoot2),
               "fallback lock descriptor must be closed when primary cross-check refuses launch", &problems)

        try? manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockFile.path)
        let unverified = InstanceLock.acquireAuthoritative(in: writablePrimary, fallbackRoot: fallbackRoot2)
        expect(unverified == .unavailable && !InstanceLock.isFallbackHeld(for: writablePrimary, fallbackRoot: fallbackRoot2),
               "an unreadable held primary must refuse ownership and release the fallback, got \(unverified)", &problems)
        if let fd = unverified.acquiredDescriptor { close(fd) }

        // 3. Non-private (0o755) fallback lock directory fails closed as .unsafe.
        let looseFallbackRoot = SelfTest.scratchDirectory()
        let looseFallbackDir = InstanceLock.fallbackLockDirectory(under: looseFallbackRoot)
        try? manager.createDirectory(at: looseFallbackDir, withIntermediateDirectories: true)
        try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: looseFallbackDir.path)
        let roPrimary = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: roPrimary, withIntermediateDirectories: true)
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roPrimary.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roPrimary.path) }
        let looseOutcome = InstanceLock.acquireAuthoritative(in: roPrimary, fallbackRoot: looseFallbackRoot)
        expect(looseOutcome == .unsafe,
               "a non-private (0o755) fallback lock directory must fail closed as unsafe, got \(looseOutcome)",
               &problems)

        // 4. Both primary and fallback unavailable -> returns .unavailable (caller fails closed).
        let roFallbackRoot = SelfTest.scratchDirectory()
        try? manager.createDirectory(at: roFallbackRoot, withIntermediateDirectories: true)
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roFallbackRoot.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roFallbackRoot.path) }
        let bothUnavailable = InstanceLock.acquireAuthoritative(in: roPrimary, fallbackRoot: roFallbackRoot)
        expect(bothUnavailable == .unavailable,
               "both read-only primary and fallback must return unavailable, got \(bothUnavailable)", &problems)

        return problems
    }
}
