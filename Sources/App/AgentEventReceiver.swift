#if !MAS_BUILD
import Darwin
import Foundation

/// Per-user local Unix domain socket receiver (`AF_UNIX`, `SOCK_STREAM`) for
/// AI coding agent activity and human handoff events.
///
/// Security & safety guarantees:
/// - Never opens a TCP/network listening port; local filesystem socket only.
/// - Enforces per-user access (`0700` parent folder, `0600` socket file, plus
///   `getpeereid` UID verification matching the current user).
/// - Strict byte cap (`AgentEventValidator.maxPayloadBytes`) per message and
///   short per-client read deadline (`clientReadTimeoutSeconds`) driven by
///   non-blocking `DispatchSourceRead` on a dedicated serial queue — zero
///   blocking worker threads and zero dependence on libdispatch's shared
///   concurrent pool.
/// - Sensitive fields are stripped at the boundary during normalization before
///   any event is dispatched to the main actor.
final class AgentEventReceiver {
    private final class ClientConnection {
        let fd: Int32
        let readSource: DispatchSourceRead
        let timeoutTimer: DispatchSourceTimer
        let peerHost: AgentHostEvidence?
        var buffer: Data
        var oversized = false

        init(fd: Int32,
             readSource: DispatchSourceRead,
             timeoutTimer: DispatchSourceTimer,
             peerHost: AgentHostEvidence?) {
            self.fd = fd
            self.readSource = readSource
            self.timeoutTimer = timeoutTimer
            self.peerHost = peerHost
            self.buffer = Data()
            self.buffer.reserveCapacity(min(4_096, AgentEventValidator.maxPayloadBytes + 1))
        }

        func cancel() {
            timeoutTimer.cancel()
            readSource.cancel()
        }
    }

    let socketURL: URL

    private let queue = DispatchQueue(label: "com.prabesh.daybook.agent-event-receiver", qos: .userInitiated)
    private let maxConcurrentClients = 16
    private let clientReadTimeoutSeconds = 1
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var activeClients: [Int32: ClientConnection] = [:]
    private let stateLock = NSLock()
    private var running = false

    private let onEvents: ([AgentActivityEvent]) -> Void
    private let onRejected: ((AgentEventValidationError) -> Void)?
    private let now: () -> Date
    private let hostResolver: (Int32, TimeInterval?) -> AgentHostEvidence?

    var isListening: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    init(socketURL: URL = SessionArchive.defaultDirectory.appendingPathComponent(AgentAdapterRegistry.socketFileName),
         now: @escaping () -> Date = Date.init,
         hostResolver: @escaping (Int32, TimeInterval?) -> AgentHostEvidence? = WaitingAgentOpener.resolveHostProcess,
         onEvents: @escaping ([AgentActivityEvent]) -> Void,
         onRejected: ((AgentEventValidationError) -> Void)? = nil) {
        self.socketURL = socketURL
        self.now = now
        self.hostResolver = hostResolver
        self.onEvents = onEvents
        self.onRejected = onRejected
    }

    deinit {
        stop()
    }

    /// Starts listening on the per-user Unix domain socket. Returns false if the
    /// path exceeds macOS `sockaddr_un.sun_path` bounds or binding fails.
    @discardableResult
    func start() -> Bool {
        stateLock.lock()
        if running {
            stateLock.unlock()
            return true
        }
        stateLock.unlock()

        let parent = socketURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent,
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            Diagnostics.log("agent receiver could not prepare socket directory: \(error)")
            return false
        }

        let path = socketURL.path
        var addr = sockaddr_un()
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxPathLen else {
            Diagnostics.log("agent receiver socket path exceeds sockaddr_un limit (\(pathBytes.count) bytes)")
            return false
        }

        // Remove any stale socket left by an earlier crash before binding.
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            Diagnostics.log("agent receiver failed to open AF_UNIX socket: errno=\(errno)")
            return false
        }

        // Prevent FD inheritance by child processes and avoid SIGPIPE crashes.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { cPtr in
                for (i, byte) in pathBytes.enumerated() {
                    cPtr[i] = CChar(bitPattern: byte)
                }
                cPtr[pathBytes.count] = 0
            }
        }

        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + pathBytes.count + 1)
        addr.sun_len = UInt8(addrLen)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, addrLen)
            }
        }
        guard bindResult == 0 else {
            Diagnostics.log("agent receiver failed to bind socket: errno=\(errno)")
            close(fd)
            return false
        }

        // Strict per-user socket permissions (owner read/write only).
        chmod(path, 0o600)

        guard listen(fd, 32) == 0 else {
            Diagnostics.log("agent receiver failed to listen: errno=\(errno)")
            close(fd)
            unlink(path)
            return false
        }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler {
            close(fd)
        }

        stateLock.lock()
        serverFD = fd
        acceptSource = source
        running = true
        source.resume()
        stateLock.unlock()
        return true
    }

    func stop() {
        stateLock.lock()
        let wasRunning = running
        let source = acceptSource
        let clients = Array(activeClients.values)
        running = false
        acceptSource = nil
        serverFD = -1
        activeClients.removeAll()
        stateLock.unlock()

        source?.cancel()
        for client in clients {
            client.cancel()
        }
        if wasRunning {
            unlink(socketURL.path)
        }
    }

    private func acceptPendingConnections() {
        stateLock.lock()
        let fd = serverFD
        let isRunning = running
        stateLock.unlock()
        guard isRunning, fd >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(fd, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { break }
                break
            }

            // Enforce per-user peer UID check on macOS.
            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(clientFD, &peerUID, &peerGID) == 0, peerUID == getuid() else {
                close(clientFD)
                continue
            }

            // Capture kernel-verified sender PID while connected and resolve its
            // owning regular app immediately before a short-lived hook exits.
            let peerHost = Self.peerPID(of: clientFD).flatMap { hostResolver($0, nil) }
            attachClient(clientFD, peerHost: peerHost)
        }
    }

    private static func peerPID(of fd: Int32) -> Int32? {
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0, pid > 1 else {
            return nil
        }
        return Int32(pid)
    }

    private func attachClient(_ clientFD: Int32, peerHost: AgentHostEvidence?) {
        _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
        let flags = fcntl(clientFD, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(clientFD, F_SETFL, flags | O_NONBLOCK)
        }
        var noSigPipe: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let readSource = DispatchSource.makeReadSource(fileDescriptor: clientFD, queue: queue)
        readSource.setEventHandler { [weak self] in
            self?.drainClient(fd: clientFD)
        }
        readSource.setCancelHandler {
            close(clientFD)
        }

        let timeoutTimer = DispatchSource.makeTimerSource(queue: queue)
        timeoutTimer.schedule(deadline: .now() + .seconds(clientReadTimeoutSeconds),
                              leeway: .milliseconds(50))
        timeoutTimer.setEventHandler { [weak self] in
            self?.finishClient(fd: clientFD)
        }

        let connection = ClientConnection(fd: clientFD,
                                          readSource: readSource,
                                          timeoutTimer: timeoutTimer,
                                          peerHost: peerHost)
        stateLock.lock()
        let accepted = running && activeClients.count < maxConcurrentClients
        if accepted {
            activeClients[clientFD] = connection
            timeoutTimer.resume()
            readSource.resume()
        }
        stateLock.unlock()

        if !accepted {
            // Cancelled sources must still be resumed before deallocation.
            timeoutTimer.cancel()
            timeoutTimer.resume()
            readSource.cancel()
            readSource.resume()
        }
    }

    private func drainClient(fd: Int32) {
        stateLock.lock()
        let connection = activeClients[fd]
        stateLock.unlock()
        guard let connection else { return }

        let hardCap = AgentEventValidator.maxPayloadBytes + 1
        var chunk = [UInt8](repeating: 0, count: 4_096)

        while true {
            let count = read(fd, &chunk, chunk.count)
            if count > 0 {
                if connection.buffer.count + count > hardCap {
                    connection.oversized = true
                    finishClient(fd: fd)
                    return
                }
                connection.buffer.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                finishClient(fd: fd)
                return
            } else {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK { return }
                finishClient(fd: fd)
                return
            }
        }
    }

    private func finishClient(fd: Int32) {
        stateLock.lock()
        let connection = activeClients.removeValue(forKey: fd)
        stateLock.unlock()
        guard let connection else { return }
        connection.cancel()

        let hardCap = AgentEventValidator.maxPayloadBytes + 1
        if connection.oversized {
            onRejected?(.payloadTooLarge(bytes: hardCap))
            return
        }
        guard !connection.buffer.isEmpty else { return }

        // Support single JSON object OR newline-delimited JSON lines.
        let lines = connection.buffer.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        var collected: [AgentActivityEvent] = []
        let moment = now()
        for line in lines {
            let frame = Data(line)
            switch AgentAdapterRawEnvelope.normalizeIncoming(frame, fallbackTimestamp: moment) {
            case .success(let events):
                collected.append(contentsOf: events.map { resolveEventHost($0, peerHost: connection.peerHost) })
            case .failure(let error):
                onRejected?(error)
            }
        }
        if !collected.isEmpty {
            onEvents(collected)
        }
    }

    /// Combines kernel-verified peer process lineage with untrusted event host hints.
    /// Untrusted event PIDs are validated against the live process tree (including
    /// birth time when supplied); failed PID claims are dropped rather than trusted.
    private func resolveEventHost(_ event: AgentActivityEvent, peerHost: AgentHostEvidence?) -> AgentActivityEvent {
        var copy = event
        if let peerHost {
            copy.host = AgentHostEvidence.merge(existing: peerHost, incoming: event.host)
            return copy
        }
        guard let reported = event.host else { return copy }
        if let reportedProcess = reported.process {
            guard let resolved = hostResolver(reportedProcess.pid, reportedProcess.startTime) else {
                // Untrusted PID could not be verified (exited, reused, or foreign): drop it.
                copy.host = nil
                return copy
            }
            if let expectedBundle = reported.bundleID, resolved.bundleID != expectedBundle {
                copy.host = nil
                return copy
            }
            copy.host = AgentHostEvidence.merge(existing: resolved, incoming: reported)
            return copy
        }
        return copy
    }
}
#endif
