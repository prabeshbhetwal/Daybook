#if !MAS_BUILD
import Darwin
import Foundation
import os
import SQLite3

/// Reads active turns in T3 Code's local run projection (never prompts or chat content).
enum T3AgentPresenceReader {
    enum Reading: Equatable {
        case working, idle, unavailable
    }

    struct ActiveTurn: Equatable, Hashable {
        let id: String
        let workspacePath: String?
        /// The coding tool T3 Code runs the turn with, by T3's own name for it.
        var driver: String? = nil
        var startedAt: Date? = nil
    }

    enum SnapshotReading: Equatable {
        case active([ActiveTurn])
        case idle
        case unavailable

        var presenceReading: Reading {
            switch self {
            case .active: return .working
            case .idle: return .idle
            case .unavailable: return .unavailable
            }
        }
    }

    /// Thread-safe cancellation handle that interrupts any active SQLite read
    /// promptly via `sqlite3_interrupt` and VFS cancellation checks without
    /// racing against `sqlite3_close`.
    final class ActiveReadHandle {
        private let lock = NSLock()
        private var connection: OpaquePointer?
        private var cancelled = false

        #if DAYBOOK_VERIFICATION
        var didOpenDatabaseForTesting: (() -> Void)?
        var didReadRowForTesting: (() -> Void)?
        #endif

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

    private static let maxRuntimeFileBytes = 16_384
    /// The file can pass a gigabyte, and a Mac busy with several agents can take
    /// a second to read its first pages. Reads stay off the main thread, two at most.
    private static let liveDeadlineNanoseconds: UInt64 = 2_000_000_000
    private static let vfsName = "daybook_t3_ro"
    private static let tokenPrefix = "/daybook-t3/"
    // SQLite Unix byte ranges (lockingv3.html and walformat.html).
    private static let pendingByte: off_t = 0x4000_0000
    private static let reservedByte = pendingByte + 1
    private static let sharedFirst = pendingByte + 2
    private static let sharedSize: off_t = 510
    private static let unixShmLockBase: off_t = 120
    private static let deadManSwitch = unixShmLockBase + off_t(SQLITE_SHM_NLOCK)
    private static let sqliteReadonlyCantInit: Int32 = SQLITE_READONLY | (5 << 8)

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
        let mainIdentity: JournalFile.FileIdentity
        let deadline: UInt64

        var interrupted: Bool {
            DispatchTime.now().uptimeNanoseconds >= deadline || handle?.isCancelled == true
        }

        init?(borrowingDirFD sourceFD: Int32,
              mainFileName: String,
              handle: ActiveReadHandle?,
              mainIdentity: JournalFile.FileIdentity,
              deadline: UInt64) {
            let duplicated = fcntl(sourceFD, F_DUPFD_CLOEXEC, 0)
            guard duplicated >= 0 else { return nil }
            self.dirFD = duplicated
            self.mainFileName = mainFileName
            self.handle = handle
            self.mainIdentity = mainIdentity
            self.deadline = deadline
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

        func matches(_ name: String, identity: JournalFile.FileIdentity) -> Bool {
            var st = stat()
            return fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0
                && st.st_dev == identity.device && st.st_ino == identity.inode
                && (st.st_mode & S_IFMT) == S_IFREG && st.st_nlink == 1 && st.st_uid == geteuid()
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

    // Darwin open-file-description locks coordinate with SQLite's Unix byte
    // locks, but each openat owns its own locks. Closing a cancelled lane cannot
    // unlock another lane's DB or WAL. Never fall back to process-wide F_SETLK.
    private static func setLock(_ fd: Int32, at start: off_t, length: off_t = 1,
                                unlock: Bool = false, failure: Int32) -> Int32 {
        var request = flock()
        request.l_type = Int16(unlock ? F_UNLCK : F_RDLCK)
        request.l_whence = Int16(SEEK_SET)
        request.l_start = start
        request.l_len = length
        if fcntl(fd, F_OFD_SETLK, &request) == 0 { return SQLITE_OK }
        if !unlock && (errno == EAGAIN || errno == EACCES) { return SQLITE_BUSY }
        return failure
    }

    private static func conflictingLock(_ fd: Int32, at start: off_t) -> Int16? {
        var request = flock()
        request.l_type = Int16(F_WRLCK)
        request.l_whence = Int16(SEEK_SET)
        request.l_start = start
        request.l_len = 1
        guard fcntl(fd, F_OFD_GETLK, &request) == 0 else { return nil }
        return request.l_type
    }

    private final class ROFileState {
        let context: ReadSessionContext
        let fileName: String
        let fileIdentity: JournalFile.FileIdentity
        let fd: Int32
        var shared = false
        var shmFD: Int32 = -1
        private var holdsDMS = false
        var shmRegions: [Int32: (ptr: UnsafeMutableRawPointer, length: Int)] = [:]
        private var barrierLock = os_unfair_lock()

        init(context: ReadSessionContext, fileName: String, fileIdentity: JournalFile.FileIdentity, fd: Int32) {
            self.context = context
            self.fileName = fileName
            self.fileIdentity = fileIdentity
            self.fd = fd
        }

        deinit {
            unmapShm()
            close(fd)
        }

        func lockShared() -> Int32 {
            if shared { return SQLITE_OK }
            // Honor a pending writer before locking the entire shared range.
            let pending = setLock(fd, at: pendingByte, failure: sqliteIOErrLock)
            guard pending == SQLITE_OK else { return pending }
            let result = setLock(fd, at: sharedFirst, length: sharedSize, failure: sqliteIOErrLock)
            let released = setLock(fd, at: pendingByte, unlock: true, failure: sqliteIOErrLock)
            shared = result == SQLITE_OK
            return released == SQLITE_OK ? result : released
        }

        func unlockShared() -> Int32 {
            guard shared else { return SQLITE_OK }
            let result = setLock(fd, at: sharedFirst, length: sharedSize, unlock: true, failure: sqliteIOErrLock)
            if result == SQLITE_OK { shared = false }
            return result
        }

        func prepareSharedMemory() -> Int32 {
            if holdsDMS { return SQLITE_OK }
            if shmFD < 0 {
                let name = context.mainFileName + "-shm"
                guard let opened = try? JournalFile.openRegularFile(
                    inDirFD: context.dirFD, fileName: name, flags: O_RDONLY) else { return SQLITE_CANTOPEN }
                shmFD = opened.fd
                let identity = JournalFile.FileIdentity(device: opened.stat.st_dev, inode: opened.stat.st_ino)
                guard context.matches(name, identity: identity) else { return SQLITE_CANTOPEN }
            }

            // Follow unixLockSharedMemory's read-only protocol. With no live
            // shared holder the index may be stale. Let SQLite recover privately
            // from the WAL and recheck the DMS on its next mapping request.
            guard let existing = conflictingLock(shmFD, at: deadManSwitch) else { return sqliteIOErrShmLock }
            if existing == F_UNLCK { return sqliteReadonlyCantInit }
            guard existing == F_RDLCK else { return SQLITE_BUSY }
            let result = setLock(shmFD, at: deadManSwitch, failure: sqliteIOErrShmLock)
            holdsDMS = result == SQLITE_OK
            return result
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
                holdsDMS = false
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
                    Unmanaged<ROFileState>.fromOpaque(rawState).release()
                }
                return SQLITE_OK
            },
            xRead: { pFile, zBuf, iAmt, iOfst in
                guard let state = T3AgentPresenceReader.fileState(from: pFile) else {
                    return T3AgentPresenceReader.sqliteIOErrRead
                }
                if state.context.interrupted {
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
                if state.context.interrupted {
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
                if state.context.interrupted {
                    return T3AgentPresenceReader.sqliteIOErrLock
                }
                guard eLock == SQLITE_LOCK_SHARED else { return SQLITE_READONLY }
                return state.lockShared()
            },
            xUnlock: { pFile, eLock in
                guard let state = T3AgentPresenceReader.fileState(from: pFile) else { return SQLITE_OK }
                return eLock == SQLITE_LOCK_NONE ? state.unlockShared() : SQLITE_OK
            },
            xCheckReservedLock: { pFile, pResOut in
                guard let state = T3AgentPresenceReader.fileState(from: pFile), !state.context.interrupted,
                      let conflict = T3AgentPresenceReader.conflictingLock(
                        state.fd, at: T3AgentPresenceReader.reservedByte) else {
                    return T3AgentPresenceReader.sqliteIOErrCheckReservedLock
                }
                pResOut?.pointee = conflict == F_UNLCK ? 0 : 1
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
                    let unchanged = state.context.matches(state.fileName, identity: state.fileIdentity)
                    pArg?.assumingMemoryBound(to: Int32.self).pointee = unchanged ? 0 : 1
                    return SQLITE_OK
                case SQLITE_FCNTL_LOCKSTATE:
                    pArg?.assumingMemoryBound(to: Int32.self).pointee = state.shared ? SQLITE_LOCK_SHARED : SQLITE_LOCK_NONE
                    return SQLITE_OK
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
                if state.context.interrupted {
                    return T3AgentPresenceReader.sqliteIOErrShmMap
                }
                guard iPg >= 0, pgsz > 0 else {
                    return T3AgentPresenceReader.sqliteIOErrShmMap
                }
                if isWrite != 0 {
                    return SQLITE_READONLY
                }

                let ready = state.prepareSharedMemory()
                guard ready == SQLITE_OK else { return ready }
                if let existing = state.shmRegions[iPg] {
                    guard existing.length == Int(pgsz) else { return T3AgentPresenceReader.sqliteIOErrShmMap }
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

                let requiredBytes = (Int64(iPg) + 1) * Int64(pgsz)
                guard Int64(st.st_size) >= requiredBytes else {
                    return SQLITE_OK
                }

                let offset = off_t(Int64(iPg) * Int64(pgsz))
                let mapped = mmap(nil, Int(pgsz), PROT_READ, MAP_SHARED, state.shmFD, offset)
                guard let mapped, mapped != MAP_FAILED else {
                    return T3AgentPresenceReader.sqliteIOErrShmMap
                }
                state.shmRegions[iPg] = (ptr: mapped, length: Int(pgsz))
                pp?.pointee = mapped
                return SQLITE_READONLY
            },
            xShmLock: { pFile, offset, n, flags in
                guard let state = T3AgentPresenceReader.fileState(from: pFile) else {
                    return T3AgentPresenceReader.sqliteIOErrShmLock
                }
                let failure = T3AgentPresenceReader.sqliteIOErrShmLock
                guard state.shmFD >= 0, offset >= 0, n >= 1, n <= SQLITE_SHM_NLOCK,
                      offset <= SQLITE_SHM_NLOCK - n else { return failure }
                let unlocking = flags & SQLITE_SHM_UNLOCK != 0
                if !unlocking {
                    guard flags & SQLITE_SHM_LOCK != 0, !state.context.interrupted else { return failure }
                    if flags & SQLITE_SHM_EXCLUSIVE != 0 { return SQLITE_BUSY }
                }
                return T3AgentPresenceReader.setLock(
                    state.shmFD, at: T3AgentPresenceReader.unixShmLockBase + off_t(offset),
                    length: off_t(n), unlock: unlocking, failure: failure)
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
            xOpen: { _, zName, pFile, flags, pOutFlags in
                guard let pFile else { return SQLITE_CANTOPEN }
                let roFile = UnsafeMutableRawPointer(pFile).assumingMemoryBound(to: ROFile.self)
                roFile.pointee.base.pMethods = nil
                roFile.pointee.statePtr = nil

                guard let zName else { return SQLITE_CANTOPEN }
                let path = String(cString: zName)
                guard let match = SessionRegistry.shared.lookup(path: path) else {
                    return SQLITE_CANTOPEN
                }
                let context = match.context
                let requestedName = match.fileName

                if context.interrupted {
                    return SQLITE_CANTOPEN
                }

                let forbiddenFlags = SQLITE_OPEN_READWRITE
                    | SQLITE_OPEN_CREATE
                    | SQLITE_OPEN_DELETEONCLOSE
                    | SQLITE_OPEN_EXCLUSIVE
                guard (flags & forbiddenFlags) == 0 else {
                    return SQLITE_CANTOPEN
                }

                guard let opened = try? JournalFile.openRegularFile(
                    inDirFD: context.dirFD, fileName: requestedName, flags: O_RDONLY) else {
                    return SQLITE_CANTOPEN
                }
                let identity = JournalFile.FileIdentity(device: opened.stat.st_dev, inode: opened.stat.st_ino)
                let state = ROFileState(context: context, fileName: requestedName,
                                        fileIdentity: identity, fd: opened.fd)
                if flags & SQLITE_OPEN_MAIN_DB != 0 {
                    guard requestedName == context.mainFileName, identity == context.mainIdentity else {
                        return SQLITE_CANTOPEN
                    }
                    #if DAYBOOK_VERIFICATION
                    context.handle?.didOpenDatabaseForTesting?()
                    #endif
                }
                guard context.matches(requestedName, identity: identity) else { return SQLITE_CANTOPEN }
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
                if match.context.interrupted {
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

    // MARK: - Public Readers

    static func read(in directory: URL, handle: ActiveReadHandle? = nil) -> Reading {
        readSnapshot(in: directory, handle: handle).presenceReading
    }

    static func readSnapshot(in directory: URL, handle: ActiveReadHandle? = nil) -> SnapshotReading {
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

        return readActiveTurns(
            inDirFD: dirFD,
            fileName: "statev2.sqlite",
            serverStartedAt: started,
            deadlineNanoseconds: liveDeadlineNanoseconds,
            handle: handle)
    }

    /// A current provider turn proves work. A queued run, an unresolved human
    /// request, a completed or superseded attempt, and a stale turn do not.
    static func readTurn(in database: URL,
                         serverStartedAt: Date,
                         deadlineNanoseconds: UInt64 = 500_000_000,
                         handle: ActiveReadHandle? = nil) -> Reading {
        readActiveTurns(
            in: database,
            serverStartedAt: serverStartedAt,
            deadlineNanoseconds: deadlineNanoseconds,
            handle: handle).presenceReading
    }

    /// Reads every currently running non-waiting turn (and its project workspace root,
    /// when the projection includes threads/projects tables) without reading prompts,
    /// thread titles, or message content.
    static func readActiveTurns(in database: URL,
                                serverStartedAt: Date,
                                deadlineNanoseconds: UInt64 = 500_000_000,
                                handle: ActiveReadHandle? = nil) -> SnapshotReading {
        if handle?.isCancelled == true { return .unavailable }
        let fileName = database.lastPathComponent
        guard isValidLeafName(fileName) else { return .unavailable }
        guard let dirFD = try? JournalFile.openVerifiedDirectory(
            at: database.deletingLastPathComponent(),
            createIfMissing: false) else {
            return .unavailable
        }
        defer { close(dirFD) }
        return readActiveTurns(
            inDirFD: dirFD,
            fileName: fileName,
            serverStartedAt: serverStartedAt,
            deadlineNanoseconds: deadlineNanoseconds,
            handle: handle)
    }

    /// How much a T3 Code database can tell about a turn, fullest first.
    private enum TurnDetail: CaseIterable {
        case provider, project, turn
    }

    /// Starts from the turns, which T3 Code indexes while they are live, and
    /// walks outwards by key. The first `IN` list repeats that index's own
    /// condition so SQLite can use it. Starting from the runs read the day's whole history,
    /// which on a large file outlasted the deadline and lost the agents' time.
    private static func turnSQL(_ detail: TurnDetail) -> String {
        var columns = "turn.provider_turn_id, CAST(turn.started_at AS TEXT)"
        var joins = ""
        if detail != .turn {
            columns += """
                , CASE WHEN length(CAST(project.workspace_root AS BLOB)) <= \(AgentEventValidator.maxWorkspacePathBytes)
                       THEN project.workspace_root END
                """
            joins += """

                LEFT JOIN orchestration_v2_projection_threads AS thread
                    ON thread.thread_id = turn.thread_id
                LEFT JOIN projection_projects AS project
                    ON project.project_id = thread.project_id
                """
        }
        if detail == .provider {
            columns += ", CASE WHEN length(CAST(agent.driver AS BLOB)) <= 64 THEN agent.driver END"
            joins += """

                LEFT JOIN orchestration_v2_projection_provider_threads AS agent
                    ON agent.provider_thread_id = turn.provider_thread_id
                """
        }
        return """
            SELECT \(columns)
            FROM orchestration_v2_projection_provider_turns AS turn
            CROSS JOIN orchestration_v2_projection_run_attempts AS attempt
                ON attempt.attempt_id = turn.run_attempt_id
            CROSS JOIN orchestration_v2_projection_runs AS run
                ON run.run_id = attempt.run_id
            \(joins)
            WHERE turn.status IN ('starting', 'running', 'waiting')
                AND turn.status = 'running'
                AND turn.completed_at IS NULL
                AND run.status IN ('running', 'waiting')
                AND run.completed_at IS NULL
                AND attempt.status IN ('running', 'waiting')
                AND julianday(turn.started_at) >= julianday(?)
                AND NOT EXISTS (
                    SELECT 1 FROM orchestration_v2_projection_runtime_requests AS request
                    WHERE request.provider_turn_id = turn.provider_turn_id
                        AND request.status = 'pending' AND request.resolved_at IS NULL
                )
            LIMIT 257
            """
    }

    private static func readActiveTurns(inDirFD dirFD: Int32,
                                        fileName: String,
                                        serverStartedAt: Date,
                                        deadlineNanoseconds: UInt64,
                                        handle: ActiveReadHandle?) -> SnapshotReading {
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

        let (sum, overflow) = DispatchTime.now().uptimeNanoseconds.addingReportingOverflow(deadlineNanoseconds)
        let deadline = overflow ? UInt64.max : sum
        guard let sessionContext = ReadSessionContext(
            borrowingDirFD: dirFD,
            mainFileName: fileName,
            handle: handle,
            mainIdentity: JournalFile.FileIdentity(device: preStat.st_dev, inode: preStat.st_ino),
            deadline: deadline) else {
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

        sqlite3_busy_timeout(connection, Int32(min(250, deadlineNanoseconds / 1_000_000)))

        // The session registry retains this context until after the handler
        // is removed, the statement is finalized and the connection is closed.
        sqlite3_progress_handler(connection, 1_000, { rawContext -> Int32 in
            guard let rawContext else { return 1 }
            let context = Unmanaged<ReadSessionContext>.fromOpaque(rawContext).takeUnretainedValue()
            return context.interrupted ? 1 : 0
        }, Unmanaged.passUnretained(sessionContext).toOpaque())
        defer { sqlite3_progress_handler(connection, 0, nil, nil) }

        guard !sessionContext.interrupted else { return .unavailable }
        return AgentTimestampParser.format(serverStartedAt).withCString { threshold in
            var statement: OpaquePointer?
            var detail = TurnDetail.provider
            for candidate in TurnDetail.allCases {
                detail = candidate
                let prepared = sqlite3_prepare_v2(connection, turnSQL(candidate), -1, &statement, nil)
                if prepared == SQLITE_OK { break }
                sqlite3_finalize(statement)
                statement = nil
                // Only a missing table or column is worth a plainer question.
                guard prepared == SQLITE_ERROR, candidate != .turn else { return .unavailable }
            }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_bind_text(statement, 1, threshold, -1, nil) == SQLITE_OK else { return .unavailable }

            var turns: [ActiveTurn] = []
            #if DAYBOOK_VERIFICATION
            var notifiedRow = false
            #endif
            while true {
                let result = sqlite3_step(statement)
                guard !sessionContext.interrupted,
                      sessionContext.matches(fileName, identity: sessionContext.mainIdentity) else {
                    return .unavailable
                }
                if result == SQLITE_ROW {
                    #if DAYBOOK_VERIFICATION
                    if !notifiedRow {
                        notifiedRow = true
                        handle?.didReadRowForTesting?()
                    }
                    #endif
                    // T3's nested IDs can exceed the hook protocol's identifier limit.
                    guard let idBytes = sqlite3_column_text(statement, 0) else { return .unavailable }
                    let idLength = Int(sqlite3_column_bytes(statement, 0))
                    guard (1...4096).contains(idLength),
                          let id = String(bytes: UnsafeBufferPointer(start: idBytes, count: idLength), encoding: .utf8),
                          !id.utf8.contains(0) else {
                        return .unavailable
                    }
                    func text(_ column: Int32) -> String? {
                        sqlite3_column_text(statement, column).map { String(cString: $0) }
                    }
                    // A partial reading cannot establish that an omitted turn stopped.
                    guard turns.count < 256 else { return .unavailable }
                    turns.append(ActiveTurn(id: id, workspacePath: detail == .turn ? nil : text(2),
                                            driver: detail == .provider ? text(3) : nil,
                                            startedAt: text(1).flatMap(AgentTimestampParser.parse)))
                    continue
                }
                if result == SQLITE_DONE {
                    return turns.isEmpty ? .idle : .active(turns.sorted { $0.id < $1.id })
                }
                return .unavailable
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
        guard let opened = try? JournalFile.openRegularFile(
            inDirFD: dirFD, fileName: fileName, flags: O_RDONLY) else { return nil }
        defer { close(opened.fd) }
        let size = opened.stat.st_size
        guard size >= 0, size <= off_t(maxBytes) else { return nil }

        let limit = maxBytes + 1
        var data = Data()
        data.reserveCapacity(Int(size))
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while data.count < limit {
            let toRead = min(buffer.count, limit - data.count)
            let count = buffer.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.read(opened.fd, base, toRead)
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
