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
///   short socket read timeout (`SO_RCVTIMEO`) so malformed or oversized clients
///   fail safely without stalling Daybook or blocking any agent hook.
/// - Sensitive fields are stripped at the boundary during normalization before
///   any event is dispatched to the main actor.
final class AgentEventReceiver {
    let socketURL: URL

    private let queue = DispatchQueue(label: "com.prabesh.daybook.agent-event-receiver", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "com.prabesh.daybook.agent-event-clients",
                                            qos: .userInitiated,
                                            attributes: .concurrent)
    private let maxConcurrentClients = 16
    private let clientSemaphore: DispatchSemaphore
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let stateLock = NSLock()
    private var running = false

    private let onEvents: ([AgentActivityEvent]) -> Void
    private let onRejected: ((AgentEventValidationError) -> Void)?
    private let now: () -> Date

    var isListening: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    init(socketURL: URL = SessionArchive.defaultDirectory.appendingPathComponent(AgentAdapterRegistry.socketFileName),
         now: @escaping () -> Date = Date.init,
         onEvents: @escaping ([AgentActivityEvent]) -> Void,
         onRejected: ((AgentEventValidationError) -> Void)? = nil) {
        self.socketURL = socketURL
        self.now = now
        self.onEvents = onEvents
        self.onRejected = onRejected
        self.clientSemaphore = DispatchSemaphore(value: maxConcurrentClients)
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
        stateLock.unlock()

        source.resume()
        return true
    }

    func stop() {
        stateLock.lock()
        let wasRunning = running
        let source = acceptSource
        running = false
        acceptSource = nil
        serverFD = -1
        stateLock.unlock()

        source?.cancel()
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

            guard clientSemaphore.wait(timeout: .now()) == .success else {
                close(clientFD)
                continue
            }

            // Capture the semaphore directly so deallocating `self` while a
            // client block is in flight never releases a DispatchSemaphore with
            // its count below the initial value (which traps in libdispatch).
            let semaphore = clientSemaphore
            clientQueue.async { [weak self] in
                defer {
                    close(clientFD)
                    semaphore.signal()
                }
                self?.handleClient(clientFD)
            }
        }
    }

    private func handleClient(_ clientFD: Int32) {
        _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
        // On macOS/BSD, accept() inherits O_NONBLOCK from the listening socket.
        // Clear O_NONBLOCK so SO_RCVTIMEO governs async clients (e.g., Bun/Node
        // net.createConnection) instead of returning EAGAIN before the first write.
        let flags = fcntl(clientFD, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
        }
        var noSigPipe: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        // Short receive deadline so a slow or stalled sender cannot hold a slot,
        // while allowing async clients (Node/Bun) and loaded CI VMs enough headroom
        // between connect() and the first write().
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let hardCap = AgentEventValidator.maxPayloadBytes + 1
        var buffer = Data()
        buffer.reserveCapacity(min(4_096, hardCap))
        var chunk = [UInt8](repeating: 0, count: 4_096)
        var oversized = false

        while true {
            let count = read(clientFD, &chunk, chunk.count)
            if count > 0 {
                if buffer.count + count > hardCap {
                    oversized = true
                    break
                }
                buffer.append(contentsOf: chunk[0..<count])
            } else if count < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }

        if oversized {
            onRejected?(.payloadTooLarge(bytes: hardCap))
            return
        }
        guard !buffer.isEmpty else { return }

        // Support single JSON object OR newline-delimited JSON lines.
        let lines = buffer.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        var collected: [AgentActivityEvent] = []
        let moment = now()
        for line in lines {
            let frame = Data(line)
            switch AgentAdapterRawEnvelope.normalizeIncoming(frame, fallbackTimestamp: moment) {
            case .success(let events):
                collected.append(contentsOf: events)
            case .failure(let error):
                onRejected?(error)
            }
        }
        if !collected.isEmpty {
            onEvents(collected)
        }
    }
}
#endif
