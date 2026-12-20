#if !MAS_BUILD
import Darwin
import Foundation
import os
import SQLite3

/// Reads whether any turn in T3 Code's local run projection is working.
enum T3AgentPresenceReader {
    enum Reading: Equatable {
        case working, idle, unavailable
    }

    /// Thread-safe cancellation handle that interrupts any active SQLite read
    /// promptly via `sqlite3_interrupt` and VFS cancellation checks without
    /// racing against `sqlite3_close`.
    final class ActiveReadHandle {
        private let lock = NSLock()
        private var connection: OpaquePointer?
        private var cancelled = false

        init() {}

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            if let connection {
                sqlite3_interrupt(connection)
            }
            lock.unlock()
        }

        fileprivate func attach(_ connection: OpaquePointer) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            self.connection = connection
            return true
        }

        fileprivate func detach() {
            lock.lock()
            connection = nil
            lock.unlock()
        }
    }

    private struct Runtime: Decodable {
        let pid: Int32
        let startedAt: String
    }

    private struct ProgressContext {
        let deadline: UInt64
        let handle: Unmanaged<ActiveReadHandle>?
    }

    private static let maxRuntimeFileBytes = 16_384
    private static let vfsName = "daybook_t3_ro"
    private static let tokenPrefix = "/daybook-t3/"
    private static let unixShmLockBase: Int64 = 120

    // Extended SQLite I/O error codes (C shift macros not imported into Swift).
    private static let sqliteIOErrRead: Int32 = SQLITE_IOERR | (1 << 8)
    private static let sqliteIOErrShortRead: Int32 = SQLITE_IOERR | (2 << 8)
    private static let sqliteIOErrFstat: Int32 = SQLITE_IOERR | (7 << 8)
    private static let sqliteIOErrAccess: Int32 = SQLITE_IOERR | (13 << 8)
    private static let sqliteIOErrCheckReservedLock: Int32 = SQLITE_IOERR | (14 << 8)
    private static let sqliteIOErrLock: Int32 = SQLITE_IOERR | (15 << 8)
    private static let sqliteIOErrShmLock: Int32 = SQLITE_IOERR | (20 << 8)
    private static let sqliteIOErrShmMap: Int32 = SQLITE_IOERR | (21 << 8)

    // MARK: - Read-Only Descriptor-Backed SQLite VFS

    private final class ReadSessionContext {
        let dirFD: Int32
        let mainFileName: String
        let handle: ActiveReadHandle?
        let canonicalParent: String

        init?(borrowingDirFD sourceFD: Int32,
              mainFileName: String,
              handle: ActiveReadHandle?,
              canonicalParent: String) {
            let duplicated = dup(sourceFD)
            guard duplicated >= 0 else { return nil }
            _ = fcntl(duplicated, F_SETFD, FD_CLOEXEC)
            self.dirFD = duplicated
            self.mainFileName = mainFileName
            self.handle = handle
            self.canonicalParent = canonicalParent
        }

        deinit {
            close(dirFD)
        }

        func isAllowedFileName(_ name: String) -> Bool {
            name == mainFileName
                || name == mainFileName + "-wal"
                || name == mainFileName + "-shm"
                || name == mainFileName + "-journal"
        }

        func canonicalPath(for fileName: String) -> String {
            canonicalParent == "/" ? "/\(fileName)" : "\(canonicalParent)/\(fileName)"
        }
    }

    private final class SessionRegistry {
        static let shared = SessionRegistry()
        private let lock = NSLock()
        private var sessions: [String: ReadSessionContext] = [:]

        func register(_ context: ReadSessionContext) -> String {
            let tokenID = UUID().uuidString
            lock.lock()
            sessions[tokenID] = context
            lock.unlock()
            return tokenID
        }

        func unregister(_ tokenID: String) {
            lock.lock()
            sessions.removeValue(forKey: tokenID)
            lock.unlock()
        }

        func lookup(path: String) -> (context: ReadSessionContext, fileName: String)? {
            guard path.hasPrefix(T3AgentPresenceReader.tokenPrefix) else { return nil }
            let remainder = path.dropFirst(T3AgentPresenceReader.tokenPrefix.count)
            let parts = remainder.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let tokenID = String(parts[0])
            let fileName = String(parts[1])
            guard !tokenID.isEmpty, T3AgentPresenceReader.isValidLeafName(fileName) else { return nil }

            lock.lock()
            let context = sessions[tokenID]
            lock.unlock()
            guard let context, context.isAllowedFileName(fileName) else { return nil }
            return (context, fileName)
        }
    }

    private struct ROFile {
        var base: sqlite3_file
        var statePtr: UnsafeMutableRawPointer?
    }

    private final class ROFileState {
        let context: ReadSessionContext
        let fileName: String
        let fileIdentity: JournalFile.FileIdentity
        var fd: Int32
        var lockFile: UnsafeMutablePointer<sqlite3_file>?
        var lockFileRaw: UnsafeMutableRawPointer?
        var shmFD: Int32 = -1
        var shmRegions: [Int32: (ptr: UnsafeMutableRawPointer, length: Int)] = [:]
        private var barrierLock = os_unfair_lock()

        init(context: ReadSessionContext,
             fileName: String,
             fileIdentity: JournalFile.FileIdentity,
             fd: Int32,
             lockFile: UnsafeMutablePointer<sqlite3_file>?,
             lockFileRaw: UnsafeMutableRawPointer?) {
            self.context = context
            self.fileName = fileName
            self.fileIdentity = fileIdentity
            self.fd = fd
            self.lockFile = lockFile
            self.lockFileRaw = lockFileRaw
        }

        deinit {
            closeAll()
        }

        func shmBarrier() {
            os_unfair_lock_lock(&barrierLock)
            os_unfair_lock_unlock(&barrierLock)
        }

        func unmapShm() {
            for (_, region) in shmRegions {
                _ = munmap(region.ptr, region.length)
            }
            shmRegions.removeAll()
            if shmFD >= 0 {
                close(shmFD)
                shmFD = -1
            }
        }

        func closeAll() {
            unmapShm()
            if let lockFile {
                _ = lockFile.pointee.pMethods?.pointee.xClose?(lockFile)
                self.lockFile = nil
            }
            if let lockFileRaw {
                free(lockFileRaw)
                self.lockFileRaw = nil
            }
            if fd >= 0 {
                close(fd)
                fd = -1
            }
        }
    }

    private static let roIOMethodsPtr: UnsafePointer<sqlite3_io_methods> = {
        let methods = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 1)
        methods.initialize(to: sqlite3_io_methods(
            iVersion: 2,
            xClose: { pFile in
                guard let pFile else { return SQLITE_OK }
                let roFile = UnsafeMutableRawPointer(pFile).assumingMemoryBound(to: ROFile.self)
                roFile.pointee.base.pMethods = nil
                if let rawState = roFile.pointee.statePtr {
                    roFile.pointee.statePtr = nil
                    let state = Unmanaged<ROFileState>.fromOpaque(rawState).takeRetainedValue()
                    state.closeAll()
                }
                return SQLITE_OK
            },
            xRead: { pFile, zBuf, iAmt, iOfst in
                guard let state = T3AgentPresenceReader.fileState(from: pFile) else {
                    return T3AgentPresenceReader.sqliteIOErrRead
                }
                if state.context.handle?.isCancelled == true {
                    return T3AgentPresenceReader.sqliteIOErrRead
                }
                guard iAmt >= 0, iOfst >= 0, let zBuf else {
                    return T3AgentPresenceReader.sqliteIOErrRead
                }
                if iAmt == 0 { return SQLITE_OK }

                let requested = Int(iAmt)
                var totalRead = 0
                while totalRead < requested {
                    let count = pread(
                        state.fd,
                        zBuf.advanced(by: totalRead),
                        requested - totalRead,
                        off_t(iOfst) + off_t(totalRead))
                    if count > 0 {
                        totalRead += count
                    } else if count == 0 {
                        memset(zBuf.advanced(by: totalRead), 0, requested - totalRead)
                        return T3AgentPresenceReader.sqliteIOErrShortRead
                    } else {
                        if errno == EINTR { continue }
                        return T3AgentPresenceReader.sqliteIOErrRead
                    }
                }
                return SQLITE_OK
            },
            xWrite: { _, _, _, _ in SQLITE_READONLY },
            xTruncate: { _, _ in SQLITE_READONLY },
            xSync: { _, _ in SQLITE_READONLY },
            xFileSize: { pFile, pSize in
                guard let state = T3AgentPresenceReader.fileState(from: pFile) else {
                    return T3AgentPresenceReader.sqliteIOErrFstat
                }
                if state.context.handle?.isCancelled == true {
                    return T3AgentPresenceReader.sqliteIOErrFstat
                }
                var st = stat()
                guard fstat(state.fd, &st) == 0 else {
                    return T3AgentPresenceReader.sqliteIOErrFstat
                }
                pSize?.pointee = sqlite3_int64(st.st_size)
                return SQLITE_OK
            },
            xLock: { pFile, eLock in
                guard let state = T3AgentPresenceReader.fileState(from: pFile) else {
                    return T3AgentPresenceReader.sqliteIOErrLock
                }
                if state.context.handle?.isCancelled == true {
                    return T3AgentPresenceReader.sqliteIOErrLock
                }
                if eLock > SQLITE_LOCK_SHARED {
                    return SQLITE_READONLY
                }
                if let lockFile = state.lockFile,
                   let lockFn = lockFile.pointee.pMethods?.pointee.xLock {
                    return lockFn(lockFile, eLock)
                }
                return SQLITE_OK
            },
            xUnlock: { pFile, eLock in
                guard let state = T3AgentPresenceReader.fileState(from: pFile) else {
                    return SQLITE_OK
                }
                if let lockFile = state.lockFile,
                   let unlockFn = lockFile.pointee.pMethods?.pointee.xUnlock {
                    return unlockFn(lockFile, eLock)
                }
                return SQLITE_OK
            },
            xCheckReservedLock: { pFile, pResOut in
                pResOut?.pointee = 0
                guard let state = T3AgentPresenceReader.fileState(from: pFile) else {
                    return T3AgentPresenceReader.sqliteIOErrCheckReservedLock
                }
                if state.context.handle?.isCancelled == true {
                    return T3AgentPresenceReader.sqliteIOErrCheckReservedLock
                }
                if let lockFile = state.lockFile,
                   let checkFn = lockFile.pointee.pMethods?.pointee.xCheckReservedLock {
                    return checkFn(lockFile, pResOut)
                }
                return SQLITE_OK
            },
            xFileControl: { pFile, op, pArg in
                guard let state = T3AgentPresenceReader.fileState(from: pFile) else {
                    return SQLITE_NOTFOUND
                }
                switch op {
                case SQLITE_FCNTL_SIZE_HINT:
                    return SQLITE_OK
                case SQLITE_FCNTL_MMAP_SIZE:
                    if let pArg {
                        pArg.assumingMemoryBound(to: sqlite3_int64.self).pointee = 0
                    }
                    return SQLITE_OK
                case SQLITE_FCNTL_HAS_MOVED:
                    var curStat = stat()
                    let moved: Int32
                    if fstatat(state.context.dirFD, state.fileName, &curStat, AT_SYMLINK_NOFOLLOW) == 0,
                       curStat.st_dev == state.fileIdentity.device,
                       curStat.st_ino == state.fileIdentity.inode,
                       (curStat.st_mode & S_IFMT) == S_IFREG,
                       curStat.st_nlink == 1,
                       curStat.st_uid == geteuid() {
                        moved = 0
                    } else {
                        moved = 1
                    }
                    pArg?.assumingMemoryBound(to: Int32.self).pointee = moved
                    return SQLITE_OK
                case SQLITE_FCNTL_LOCKSTATE:
                    if let lockFile = state.lockFile,
                       let fcntlFn = lockFile.pointee.pMethods?.pointee.xFileControl {
                        return fcntlFn(lockFile, op, pArg)
                    }
                    return SQLITE_NOTFOUND
                default:
                    return SQLITE_NOTFOUND
                }
            },
            xSectorSize: { _ in 4_096 },
            xDeviceCharacteristics: { _ in 0 },
            xShmMap: { pFile, iPg, pgsz, isWrite, pp in
                pp?.pointee = nil
                guard let state = T3AgentPresenceReader.fileState(from: pFile) else {
                    return T3AgentPresenceReader.sqliteIOErrShmMap
                }
                if state.context.handle?.isCancelled == true {
                    return T3AgentPresenceReader.sqliteIOErrShmMap
                }
                guard iPg >= 0, pgsz > 0 else {
                    return T3AgentPresenceReader.sqliteIOErrShmMap
                }
                if isWrite != 0 {
                    return SQLITE_READONLY
                }

                if state.shmFD < 0 {
                    let shmName = state.context.mainFileName + "-shm"
                    var fd: Int32 = -1
                    while true {
                        fd = openat(state.context.dirFD, shmName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                        if fd < 0 && errno == EINTR { continue }
                        break
                    }
                    if fd < 0 {
                        return errno == ENOENT ? SQLITE_OK : SQLITE_CANTOPEN
                    }
                    var st = stat()
                    guard fstat(fd, &st) == 0,
                          (st.st_mode & S_IFMT) == S_IFREG,
                          st.st_nlink == 1,
                          st.st_uid == geteuid() else {
                        close(fd)
                        return SQLITE_CANTOPEN
                    }
                    let currentFlags = fcntl(fd, F_GETFL)
                    guard currentFlags >= 0,
                          fcntl(fd, F_SETFL, currentFlags & ~O_NONBLOCK) >= 0 else {
                        close(fd)
                        return SQLITE_CANTOPEN
                    }
                    state.shmFD = fd
                }

                if let existing = state.shmRegions[iPg], existing.length == Int(pgsz) {
                    pp?.pointee = existing.ptr
                    return SQLITE_READONLY
                }

                var st = stat()
                guard fstat(state.shmFD, &st) == 0,
                      (st.st_mode & S_IFMT) == S_IFREG,
                      st.st_nlink == 1,
                      st.st_uid == geteuid() else {
                    return SQLITE_CANTOPEN
                }

                let requiredBytes = Int64(iPg + 1) * Int64(pgsz)
                guard Int64(st.st_size) >= requiredBytes else {
                    return SQLITE_OK
                }

                let offset = off_t(Int64(iPg) * Int64(pgsz))
                let mapped = mmap(nil, Int(pgsz), PROT_READ, MAP_SHARED, state.shmFD, offset)
                guard let mapped, mapped != MAP_FAILED else {
                    return T3AgentPresenceReader.sqliteIOErrShmMap
                }
                if let previous = state.shmRegions[iPg] {
                    _ = munmap(previous.ptr, previous.length)
                }
                state.shmRegions[iPg] = (ptr: mapped, length: Int(pgsz))
                pp?.pointee = mapped
                return SQLITE_READONLY
            },
            xShmLock: { pFile, offset, n, flags in
                guard let state = T3AgentPresenceReader.fileState(from: pFile) else {
                    return T3AgentPresenceReader.sqliteIOErrShmLock
                }
                guard offset >= 0, n >= 1, offset + n <= SQLITE_SHM_NLOCK else {
                    return T3AgentPresenceReader.sqliteIOErrShmLock
                }
                if (flags & SQLITE_SHM_LOCK) != 0 {
                    if state.context.handle?.isCancelled == true {
                        return T3AgentPresenceReader.sqliteIOErrShmLock
                    }
                    if (flags & SQLITE_SHM_EXCLUSIVE) != 0 {
                        return SQLITE_BUSY
                    }
                    guard state.shmFD >= 0 else { return T3AgentPresenceReader.sqliteIOErrShmLock }
                    var fl = flock()
                    fl.l_type = Int16(F_RDLCK)
                    fl.l_whence = Int16(SEEK_SET)
                    fl.l_start = off_t(T3AgentPresenceReader.unixShmLockBase + Int64(offset))
                    fl.l_len = off_t(n)
                    if fcntl(state.shmFD, F_SETLK, &fl) != 0 {
                        let err = errno
                        if err == EACCES || err == EAGAIN { return SQLITE_BUSY }
                        return T3AgentPresenceReader.sqliteIOErrShmLock
                    }
                    return SQLITE_OK
                } else if (flags & SQLITE_SHM_UNLOCK) != 0 {
                    if state.shmFD >= 0 {
                        var fl = flock()
                        fl.l_type = Int16(F_UNLCK)
                        fl.l_whence = Int16(SEEK_SET)
                        fl.l_start = off_t(T3AgentPresenceReader.unixShmLockBase + Int64(offset))
                        fl.l_len = off_t(n)
                        _ = fcntl(state.shmFD, F_SETLK, &fl)
                    }
                    return SQLITE_OK
                }
                return T3AgentPresenceReader.sqliteIOErrShmLock
            },
            xShmBarrier: { pFile in
                T3AgentPresenceReader.fileState(from: pFile)?.shmBarrier()
            },
            xShmUnmap: { pFile, _ in
                T3AgentPresenceReader.fileState(from: pFile)?.unmapShm()
                return SQLITE_OK
            },
            xFetch: nil,
            xUnfetch: nil
        ))
        return UnsafePointer(methods)
    }()

    private static let vfsRegistered: Bool = {
        guard let baseVFS = sqlite3_vfs_find("unix") else { return false }
        guard let nameCopy = strdup(vfsName) else { return false }

        let vfs = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
        vfs.initialize(to: sqlite3_vfs(
            iVersion: 2,
            szOsFile: Int32(MemoryLayout<ROFile>.size),
            mxPathname: 1_024,
            pNext: nil,
            zName: UnsafePointer(nameCopy),
            pAppData: UnsafeMutableRawPointer(baseVFS),
            xOpen: { pVfs, zName, pFile, flags, pOutFlags in
                guard let pFile else { return SQLITE_CANTOPEN }
                let roFile = UnsafeMutableRawPointer(pFile).assumingMemoryBound(to: ROFile.self)
                roFile.pointee.base.pMethods = nil
                roFile.pointee.statePtr = nil

                guard let pVfs,
                      let basePtr = pVfs.pointee.pAppData?.assumingMemoryBound(to: sqlite3_vfs.self),
                      let zName else {
                    return SQLITE_CANTOPEN
                }

                let path = String(cString: zName)
                guard let match = SessionRegistry.shared.lookup(path: path) else {
                    return SQLITE_CANTOPEN
                }
                let context = match.context
                let requestedName = match.fileName

                if context.handle?.isCancelled == true {
                    return SQLITE_CANTOPEN
                }

                let forbiddenFlags = SQLITE_OPEN_READWRITE
                    | SQLITE_OPEN_CREATE
                    | SQLITE_OPEN_DELETEONCLOSE
                    | SQLITE_OPEN_EXCLUSIVE
                guard (flags & forbiddenFlags) == 0 else {
                    return SQLITE_CANTOPEN
                }

                var fd: Int32 = -1
                while true {
                    fd = openat(context.dirFD, requestedName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    if fd < 0 && errno == EINTR { continue }
                    break
                }
                guard fd >= 0 else { return SQLITE_CANTOPEN }

                var st = stat()
                guard fstat(fd, &st) == 0,
                      (st.st_mode & S_IFMT) == S_IFREG,
                      st.st_nlink == 1,
                      st.st_uid == geteuid() else {
                    close(fd)
                    return SQLITE_CANTOPEN
                }

                let currentFlags = fcntl(fd, F_GETFL)
                guard currentFlags >= 0,
                      fcntl(fd, F_SETFL, currentFlags & ~O_NONBLOCK) >= 0 else {
                    close(fd)
                    return SQLITE_CANTOPEN
                }

                var lockFilePtr: UnsafeMutablePointer<sqlite3_file>?
                var lockFileRaw: UnsafeMutableRawPointer?
                if (flags & SQLITE_OPEN_MAIN_DB) != 0 {
                    let lockSize = Int(basePtr.pointee.szOsFile)
                    guard lockSize >= MemoryLayout<sqlite3_file>.size,
                          let baseOpen = basePtr.pointee.xOpen,
                          let rawBuf = calloc(1, lockSize) else {
                        close(fd)
                        return SQLITE_CANTOPEN
                    }
                    let typedBuf = rawBuf.assumingMemoryBound(to: sqlite3_file.self)
                    var lockOutFlags: Int32 = 0
                    let canonicalPath = context.canonicalPath(for: requestedName)
                    let openRC = canonicalPath.withCString { cPath in
                        baseOpen(
                            basePtr,
                            cPath,
                            typedBuf,
                            SQLITE_OPEN_MAIN_DB | SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW,
                            &lockOutFlags)
                    }
                    guard openRC == SQLITE_OK, typedBuf.pointee.pMethods != nil else {
                        free(rawBuf)
                        close(fd)
                        return SQLITE_CANTOPEN
                    }

                    // Confirm the leaf inside dirFD and dirFD's canonical path still match
                    // our verified openat descriptor (abort if anything moved or swapped).
                    var postStat = stat()
                    let currentParent = T3AgentPresenceReader.canonicalPath(forDirFD: context.dirFD)
                    guard currentParent == context.canonicalParent,
                          fstatat(context.dirFD, requestedName, &postStat, AT_SYMLINK_NOFOLLOW) == 0,
                          postStat.st_dev == st.st_dev,
                          postStat.st_ino == st.st_ino,
                          (postStat.st_mode & S_IFMT) == S_IFREG,
                          postStat.st_nlink == 1,
                          postStat.st_uid == geteuid() else {
                        _ = typedBuf.pointee.pMethods?.pointee.xClose?(typedBuf)
                        free(rawBuf)
                        close(fd)
                        return SQLITE_CANTOPEN
                    }

                    lockFilePtr = typedBuf
                    lockFileRaw = rawBuf
                }

                let state = ROFileState(
                    context: context,
                    fileName: requestedName,
                    fileIdentity: JournalFile.FileIdentity(device: st.st_dev, inode: st.st_ino),
                    fd: fd,
                    lockFile: lockFilePtr,
                    lockFileRaw: lockFileRaw)
                roFile.pointee.statePtr = Unmanaged.passRetained(state).toOpaque()
                roFile.pointee.base.pMethods = T3AgentPresenceReader.roIOMethodsPtr
                pOutFlags?.pointee = (flags & ~forbiddenFlags) | SQLITE_OPEN_READONLY
                return SQLITE_OK
            },
            xDelete: { _, _, _ in SQLITE_READONLY },
            xAccess: { _, zName, flags, pResOut in
                pResOut?.pointee = 0
                guard let zName else { return T3AgentPresenceReader.sqliteIOErrAccess }
                let path = String(cString: zName)
                guard let match = SessionRegistry.shared.lookup(path: path) else {
                    return T3AgentPresenceReader.sqliteIOErrAccess
                }
                if match.context.handle?.isCancelled == true {
                    return T3AgentPresenceReader.sqliteIOErrAccess
                }
                var st = stat()
                if fstatat(match.context.dirFD, match.fileName, &st, AT_SYMLINK_NOFOLLOW) != 0 {
                    if errno == ENOENT {
                        pResOut?.pointee = 0
                        return SQLITE_OK
                    }
                    return T3AgentPresenceReader.sqliteIOErrAccess
                }
                guard (st.st_mode & S_IFMT) == S_IFREG,
                      st.st_nlink == 1,
                      st.st_uid == geteuid() else {
                    pResOut?.pointee = 0
                    return T3AgentPresenceReader.sqliteIOErrAccess
                }
                pResOut?.pointee = (flags == SQLITE_ACCESS_READWRITE) ? 0 : 1
                return SQLITE_OK
            },
            xFullPathname: { _, zName, nOut, zOut in
                guard let zName, let zOut, nOut > 0 else { return SQLITE_CANTOPEN }
                let length = strlen(zName)
                guard length < Int(nOut) else { return SQLITE_CANTOPEN }
                memcpy(zOut, zName, length + 1)
                return SQLITE_OK
            },
            xDlOpen: nil,
            xDlError: nil,
            xDlSym: nil,
            xDlClose: nil,
            xRandomness: { pVfs, nByte, zOut in
                guard let base = pVfs?.pointee.pAppData?.assumingMemoryBound(to: sqlite3_vfs.self),
                      let fn = base.pointee.xRandomness else {
                    return 0
                }
                return fn(base, nByte, zOut)
            },
            xSleep: { pVfs, microseconds in
                guard let base = pVfs?.pointee.pAppData?.assumingMemoryBound(to: sqlite3_vfs.self),
                      let fn = base.pointee.xSleep else {
                    return 0
                }
                return fn(base, microseconds)
            },
            xCurrentTime: { pVfs, pTime in
                guard let base = pVfs?.pointee.pAppData?.assumingMemoryBound(to: sqlite3_vfs.self),
                      let fn = base.pointee.xCurrentTime else {
                    return SQLITE_ERROR
                }
                return fn(base, pTime)
            },
            xGetLastError: { _, nBuf, zBuf in
                if let zBuf, nBuf > 0 { zBuf.pointee = 0 }
                return 0
            },
            xCurrentTimeInt64: { pVfs, pTime in
                guard let base = pVfs?.pointee.pAppData?.assumingMemoryBound(to: sqlite3_vfs.self),
                      let fn = base.pointee.xCurrentTimeInt64 else {
                    return SQLITE_ERROR
                }
                return fn(base, pTime)
            },
            xSetSystemCall: nil,
            xGetSystemCall: nil,
            xNextSystemCall: nil
        ))

        let rc = sqlite3_vfs_register(vfs, 0)
        if rc != SQLITE_OK {
            free(nameCopy)
            vfs.deinitialize(count: 1)
            vfs.deallocate()
            return false
        }
        return true
    }()

    private static func fileState(from pFile: UnsafeMutablePointer<sqlite3_file>?) -> ROFileState? {
        guard let pFile else { return nil }
        let roFile = UnsafeMutableRawPointer(pFile).assumingMemoryBound(to: ROFile.self)
        guard let rawState = roFile.pointee.statePtr else { return nil }
        return Unmanaged<ROFileState>.fromOpaque(rawState).takeUnretainedValue()
    }

    private static func canonicalPath(forDirFD dirFD: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(dirFD, F_GETPATH, &buffer) == 0 else { return nil }
        let path = String(cString: buffer)
        return path.isEmpty ? nil : path
    }

    // MARK: - Public Readers

    static func read(in directory: URL, handle: ActiveReadHandle? = nil) -> Reading {
        if handle?.isCancelled == true { return .unavailable }
        guard let dirFD = try? JournalFile.openVerifiedDirectory(at: directory, createIfMissing: false) else {
            return .idle
        }
        defer { close(dirFD) }

        if handle?.isCancelled == true { return .unavailable }
        guard let data = readBoundedRegularFile(inDirFD: dirFD, fileName: "server-runtime.json", maxBytes: maxRuntimeFileBytes),
              let runtime = try? JSONDecoder().decode(Runtime.self, from: data), runtime.pid > 1,
              let started = AgentTimestampParser.parse(runtime.startedAt) else { return .idle }

        // A crash can leave both the runtime file and a "running" row behind.
        // Match the process birth time as well as its PID to reject reused PIDs.
        var process = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(runtime.pid, PROC_PIDTBSDINFO, 0, &process, size) == size,
              process.pbi_uid == geteuid(), process.pbi_status != SZOMB else { return .idle }
        let birth = Double(process.pbi_start_tvsec) + Double(process.pbi_start_tvusec) / 1_000_000
        let born = Date(timeIntervalSince1970: birth)
        guard (-5..<300).contains(started.timeIntervalSince(born)) else { return .idle }

        return readTurn(
            inDirFD: dirFD,
            fileName: "statev2.sqlite",
            serverStartedAt: started,
            deadlineNanoseconds: 500_000_000,
            handle: handle)
    }

    /// A current provider turn proves work. A queued run, an unresolved human
    /// request, a completed or superseded attempt, and a stale turn do not.
    static func readTurn(in database: URL,
                         serverStartedAt: Date,
                         deadlineNanoseconds: UInt64 = 500_000_000,
                         handle: ActiveReadHandle? = nil) -> Reading {
        if handle?.isCancelled == true { return .unavailable }
        let fileName = database.lastPathComponent
        guard isValidLeafName(fileName) else { return .unavailable }
        guard let dirFD = try? JournalFile.openVerifiedDirectory(
            at: database.deletingLastPathComponent(),
            createIfMissing: false) else {
            return .unavailable
        }
        defer { close(dirFD) }
        return readTurn(
            inDirFD: dirFD,
            fileName: fileName,
            serverStartedAt: serverStartedAt,
            deadlineNanoseconds: deadlineNanoseconds,
            handle: handle)
    }

    private static func readTurn(inDirFD dirFD: Int32,
                                 fileName: String,
                                 serverStartedAt: Date,
                                 deadlineNanoseconds: UInt64,
                                 handle: ActiveReadHandle?) -> Reading {
        if handle?.isCancelled == true { return .unavailable }
        guard vfsRegistered, isValidLeafName(fileName) else { return .unavailable }

        var preStat = stat()
        guard fstatat(dirFD, fileName, &preStat, AT_SYMLINK_NOFOLLOW) == 0,
              (preStat.st_mode & S_IFMT) == S_IFREG,
              preStat.st_nlink == 1,
              preStat.st_uid == geteuid() else {
            return .unavailable
        }
        guard validateOptionalSidecars(inDirFD: dirFD, fileName: fileName) else {
            return .unavailable
        }

        guard let canonicalParent = canonicalPath(forDirFD: dirFD) else {
            return .unavailable
        }
        guard let sessionContext = ReadSessionContext(
            borrowingDirFD: dirFD,
            mainFileName: fileName,
            handle: handle,
            canonicalParent: canonicalParent) else {
            return .unavailable
        }

        let tokenID = SessionRegistry.shared.register(sessionContext)
        defer { SessionRegistry.shared.unregister(tokenID) }

        let tokenPath = "\(tokenPrefix)\(tokenID)/\(fileName)"
        if handle?.isCancelled == true { return .unavailable }

        var connection: OpaquePointer?
        let opened = sqlite3_open_v2(
            tokenPath,
            &connection,
            SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW,
            vfsName)
        defer {
            handle?.detach()
            sqlite3_close(connection)
        }
        guard opened == SQLITE_OK, let connection else { return .unavailable }
        if let handle, !handle.attach(connection) {
            return .unavailable
        }

        guard validateOptionalSidecars(inDirFD: dirFD, fileName: fileName) else {
            return .unavailable
        }

        sqlite3_busy_timeout(connection, 250)

        let sql = """
            SELECT 1
            FROM orchestration_v2_projection_runs AS run
            JOIN orchestration_v2_projection_run_attempts AS attempt USING (run_id)
            JOIN orchestration_v2_projection_provider_turns AS turn
                ON turn.run_attempt_id = attempt.attempt_id
            WHERE run.status IN ('running', 'waiting')
                AND run.completed_at IS NULL
                AND attempt.status IN ('running', 'waiting')
                AND turn.status = 'running'
                AND turn.completed_at IS NULL
                AND julianday(turn.started_at) >= julianday(?)
                AND NOT EXISTS (
                    SELECT 1 FROM orchestration_v2_projection_runtime_requests AS request
                    WHERE request.provider_turn_id = turn.provider_turn_id
                        AND request.status = 'pending' AND request.resolved_at IS NULL
                )
            LIMIT 1
            """

        let (sum, overflow) = DispatchTime.now().uptimeNanoseconds.addingReportingOverflow(deadlineNanoseconds)
        let deadline = overflow ? UInt64.max : sum
        return withExtendedLifetime(handle) {
            var progressContext = ProgressContext(
                deadline: deadline,
                handle: handle.map(Unmanaged.passUnretained))
            return withUnsafeMutablePointer(to: &progressContext) { contextPtr in
                sqlite3_progress_handler(connection, 1_000, { rawContext -> Int32 in
                    guard let rawContext else { return 0 }
                    let ctx = rawContext.assumingMemoryBound(to: ProgressContext.self).pointee
                    if DispatchTime.now().uptimeNanoseconds >= ctx.deadline { return 1 }
                    if ctx.handle?.takeUnretainedValue().isCancelled == true { return 1 }
                    return 0
                }, contextPtr)
                defer { sqlite3_progress_handler(connection, 0, nil, nil) }

                if handle?.isCancelled == true { return .unavailable }
                return AgentTimestampParser.format(serverStartedAt).withCString { threshold in
                    var statement: OpaquePointer?
                    guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return .unavailable }
                    defer { sqlite3_finalize(statement) }
                    guard sqlite3_bind_text(statement, 1, threshold, -1, nil) == SQLITE_OK else { return .unavailable }
                    switch sqlite3_step(statement) {
                    case SQLITE_ROW: return .working
                    case SQLITE_DONE: return .idle
                    default: return .unavailable
                    }
                }
            }
        }
    }

    private static func validateOptionalSidecars(inDirFD dirFD: Int32, fileName: String) -> Bool {
        for suffix in ["-wal", "-shm", "-journal"] {
            let sidecar = fileName + suffix
            var sideStat = stat()
            if fstatat(dirFD, sidecar, &sideStat, AT_SYMLINK_NOFOLLOW) == 0 {
                guard (sideStat.st_mode & S_IFMT) == S_IFREG,
                      sideStat.st_nlink == 1,
                      sideStat.st_uid == geteuid() else {
                    return false
                }
            } else if errno != ENOENT {
                return false
            }
        }
        return true
    }

    private static func isValidLeafName(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.contains("/")
            && !name.contains("\u{0}")
    }

    private static func readBoundedRegularFile(inDirFD dirFD: Int32, fileName: String, maxBytes: Int) -> Data? {
        guard isValidLeafName(fileName) else { return nil }
        var fd: Int32 = -1
        while true {
            fd = openat(dirFD, fileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 && errno == EINTR { continue }
            break
        }
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_nlink == 1,
              st.st_uid == geteuid(),
              st.st_size >= 0,
              st.st_size <= off_t(maxBytes) else {
            return nil
        }

        let currentFlags = fcntl(fd, F_GETFL)
        if currentFlags < 0 || fcntl(fd, F_SETFL, currentFlags & ~O_NONBLOCK) < 0 {
            return nil
        }

        let limit = maxBytes + 1
        var data = Data()
        data.reserveCapacity(min(Int(st.st_size), maxBytes))
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while data.count < limit {
            let toRead = min(buffer.count, limit - data.count)
            let count = buffer.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if count > 0 {
                data.append(buffer, count: count)
            } else if count == 0 {
                break
            } else {
                if errno == EINTR { continue }
                return nil
            }
        }
        guard data.count <= maxBytes else { return nil }
        return data
    }
}
#endif
