// MCPTransport.swift — local Unix socket transport for the MCP control server
// and the stdio-to-socket proxy used by `ADP Master --mcp`.
//
// The server binds an exclusive AF_UNIX socket. The proxy forwards
// newline-delimited JSON-RPC from stdin to that socket. Both sides use newline
// framing with a 1 MiB line guard. No component logs anything.

import Darwin
import Foundation

// MARK: - Shared limits

enum MCPTransportLimits {
    /// Maximum bytes in one newline-delimited message, without the newline.
    static let maxLineBytes = 1024 * 1024
    /// Maximum queued lines behind the line that is currently processing.
    static let maxPendingLines = 8
}

// MARK: - Configuration

public enum MCPConfiguration {

    /// Environment variable that overrides the socket path for tests and development.
    public static let socketPathEnvironmentKey = "ADP_MASTER_MCP_SOCKET"

    /// Returns the MCP socket path. The environment override wins when non-empty.
    /// Otherwise the path is `~/Library/Application Support/ADPMaster/mcp.sock`.
    public static func defaultSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> String {
        if let override = environment[socketPathEnvironmentKey], !override.isEmpty {
            return (override as NSString).expandingTildeInPath
        }
        let home = fileManager.homeDirectoryForCurrentUser.path
        return (home as NSString).appendingPathComponent("Library/Application Support/ADPMaster/mcp.sock")
    }
}

// MARK: - Errors

public enum MCPControlServerError: Error, LocalizedError, Equatable, Sendable {
    case alreadyRunning
    case socketPathEmpty
    case socketPathTooLong
    case socketPathOccupied(path: String, message: String)
    case socketDirectoryCreationFailed(path: String, message: String)
    case system(code: Int32, operation: String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            return "An MCP control server is already running on this socket."
        case .socketPathEmpty:
            return "The MCP socket path is empty."
        case .socketPathTooLong:
            return "The MCP socket path is too long. The maximum length is \(MCPControlServer.maxSocketPathLength) bytes."
        case let .socketPathOccupied(path, message):
            return "Cannot use the MCP socket path \(path): \(message)"
        case let .socketDirectoryCreationFailed(path, message):
            return "Cannot create the MCP socket directory \(path): \(message)"
        case let .system(code, operation):
            return "\(operation) failed: \(POSIXErrorText.describe(code)) (errno \(code))."
        }
    }
}

enum POSIXErrorText {
    static func describe(_ code: Int32) -> String {
        guard let pointer = strerror(code) else { return "Unknown error" }
        return String(cString: pointer)
    }
}

// MARK: - POSIX helpers

private struct Deadline {
    private let endNanoseconds: UInt64

    init(milliseconds: Int) {
        let delta = UInt64(max(0, milliseconds)) * 1_000_000
        endNanoseconds = DispatchTime.now().uptimeNanoseconds + delta
    }

    var remainingMilliseconds: Int32 {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < endNanoseconds else { return 0 }
        let milliseconds = (endNanoseconds - now + 999_999) / 1_000_000
        return Int32(min(milliseconds, UInt64(Int32.max)))
    }
}

private enum SocketWaitResult {
    case ready
    case timeout
    case failed
}

/// Waits for socket readiness until `deadline`.
private func waitForSocketEventResult(fd: Int32, events: Int16, deadline: Deadline) -> SocketWaitResult {
    while true {
        let remaining = deadline.remainingMilliseconds
        if remaining <= 0 { return .timeout }
        var descriptor = pollfd(fd: fd, events: events, revents: 0)
        let ready = poll(&descriptor, 1, remaining)
        if ready > 0 { return .ready }
        if ready == 0 { return .timeout }
        if errno == EINTR { continue }
        return .failed
    }
}

private func waitForSocketEvent(fd: Int32, events: Int16, deadline: Deadline) -> Bool {
    waitForSocketEventResult(fd: fd, events: events, deadline: deadline) == .ready
}

private struct SocketIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    init(device: dev_t, inode: ino_t) {
        self.device = device
        self.inode = inode
    }

    init(_ info: stat) {
        self.device = info.st_dev
        self.inode = info.st_ino
    }
}

private enum SocketProbeResult {
    case active
    case stale
    case failure(Int32)
}

private enum UnixSocketSupport {

    static let addressLength = socklen_t(MemoryLayout<sockaddr_un>.size)

    /// Builds a `sockaddr_un` for a path. Returns nil when the path does not fit.
    static func address(for path: String) -> sockaddr_un? {
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        guard !bytes.isEmpty, bytes.count < capacity else { return nil }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        bytes.withUnsafeBytes { source in
            withUnsafeMutableBytes(of: &address.sun_path) { destination in
                destination.copyBytes(from: source)
            }
        }
        return address
    }

    static func withSockaddr<R>(
        _ address: inout sockaddr_un,
        _ body: (UnsafePointer<sockaddr>) -> R
    ) -> R {
        withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0) }
        }
    }

    static func setCloseOnExec(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }

    static func setNonBlocking(_ fd: Int32) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0 else { return false }
        return fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
    }

    static func setNoSigPipe(_ fd: Int32) {
        var enabled: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    }

    static func isDirectory(_ mode: mode_t) -> Bool {
        (mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
    }

    static func isSocket(_ mode: mode_t) -> Bool {
        (mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK)
    }

    /// Probes a Unix socket with a nonblocking connect and a short poll timeout.
    /// EAGAIN, a full backlog or a probe timeout count as active.
    static func probe(_ path: String) -> SocketProbeResult {
        guard var address = address(for: path) else { return .failure(ENAMETOOLONG) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .failure(errno) }
        defer { close(fd) }
        setCloseOnExec(fd)
        guard setNonBlocking(fd) else { return .failure(errno) }

        let result = withSockaddr(&address) { pointer in
            connect(fd, pointer, addressLength)
        }
        if result == 0 { return .active }
        let code = errno
        if code == EAGAIN || code == EWOULDBLOCK { return .active }
        if code == ECONNREFUSED || code == ENOENT { return .stale }
        guard code == EINPROGRESS || code == EALREADY || code == EINTR else {
            return .failure(code)
        }

        let deadline = Deadline(milliseconds: 250)
        guard waitForSocketEvent(fd: fd, events: Int16(POLLOUT), deadline: deadline) else {
            return .active
        }
        var socketError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0 else {
            return .failure(errno)
        }
        if socketError == 0 { return .active }
        if socketError == ECONNREFUSED || socketError == ENOENT { return .stale }
        if socketError == EAGAIN || socketError == EWOULDBLOCK { return .active }
        return .failure(socketError)
    }
}

/// Unlinks a socket path only when it is still the same socket inode.
private func unlinkSocketIfSame(_ path: String, identity: SocketIdentity) {
    var info = stat()
    guard lstat(path, &info) == 0,
          UnixSocketSupport.isSocket(info.st_mode),
          SocketIdentity(info) == identity else {
        return
    }
    _ = unlink(path)
}

/// Writes all bytes to `fd`. SO_NOSIGPIPE guards sockets. The caller handles
/// SIGPIPE for pipes. A non-nil deadline bounds EAGAIN waits.
private func writeAllBytes(_ fd: Int32, _ data: Data, deadline: Deadline? = nil) -> Bool {
    if data.isEmpty { return true }
    return data.withUnsafeBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return true }
        var offset = 0
        while offset < raw.count {
            let written = write(fd, base.advanced(by: offset), raw.count - offset)
            if written > 0 {
                offset += written
                continue
            }
            if written < 0 {
                let code = errno
                if code == EINTR { continue }
                if code == EAGAIN || code == EWOULDBLOCK {
                    if let deadline {
                        guard waitForSocketEvent(fd: fd, events: Int16(POLLOUT), deadline: deadline) else {
                            return false
                        }
                    } else {
                        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        let ready = poll(&descriptor, 1, 1_000)
                        if ready < 0 && errno == EINTR { continue }
                        if ready <= 0 { return false }
                    }
                    continue
                }
            }
            return false
        }
        return true
    }
}

/// True for an empty line or a line with only ASCII whitespace.
private func isBlankLine(_ data: Data) -> Bool {
    data.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
}

private func strippingTrailingCarriageReturn(_ data: Data) -> Data {
    if data.last == 0x0D {
        return Data(data.dropLast())
    }
    return data
}

// MARK: - Control server

/// Local Unix-socket server for newline-delimited JSON-RPC messages.
public final class MCPControlServer: @unchecked Sendable {

    /// Maximum socket path length in UTF-8 bytes, excluding the terminating NUL.
    public static let maxSocketPathLength = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    private let socketPath: String
    private let handler: @Sendable (Data) async -> Data?
    private let queue: DispatchQueue
    private let lock = NSLock()

    // All mutable state is guarded by `lock`.
    private var running = false
    private var listenerFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var ownsSocketFile = false
    private var boundSocketIdentity: SocketIdentity?
    private var activeConnections: [ObjectIdentifier: Connection] = [:]

    public init(socketPath: String, handler: @escaping @Sendable (Data) async -> Data?) {
        self.socketPath = socketPath
        self.handler = handler
        self.queue = DispatchQueue(label: "ADPMaster.MCPControlServer", qos: .utility)
    }

    deinit {
        stop()
    }

    /// True while the server listens on the socket.
    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    /// Starts listening. Throws when the server runs or another listener owns the path.
    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { throw MCPControlServerError.alreadyRunning }

        let path = socketPath
        guard !path.isEmpty else { throw MCPControlServerError.socketPathEmpty }
        guard path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path),
              var address = UnixSocketSupport.address(for: path) else {
            throw MCPControlServerError.socketPathTooLong
        }

        try prepareParentDirectory(for: path)
        try clearStaleSocket(at: path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw MCPControlServerError.system(code: errno, operation: "socket")
        }
        UnixSocketSupport.setCloseOnExec(fd)

        let bindResult = UnixSocketSupport.withSockaddr(&address) { pointer in
            bind(fd, pointer, UnixSocketSupport.addressLength)
        }
        guard bindResult == 0 else {
            let code = errno
            close(fd)
            throw MCPControlServerError.system(code: code, operation: "bind")
        }

        var boundInfo = stat()
        guard lstat(path, &boundInfo) == 0, UnixSocketSupport.isSocket(boundInfo.st_mode) else {
            let code = errno
            close(fd)
            throw MCPControlServerError.system(code: code, operation: "inspect bound socket")
        }
        let identity = SocketIdentity(boundInfo)

        guard chmod(path, 0o600) == 0 else {
            let code = errno
            unlinkSocketIfSame(path, identity: identity)
            close(fd)
            throw MCPControlServerError.system(code: code, operation: "chmod socket")
        }
        guard UnixSocketSupport.setNonBlocking(fd) else {
            let code = errno
            unlinkSocketIfSame(path, identity: identity)
            close(fd)
            throw MCPControlServerError.system(code: code, operation: "fcntl socket")
        }
        guard listen(fd, 64) == 0 else {
            let code = errno
            unlinkSocketIfSame(path, identity: identity)
            close(fd)
            throw MCPControlServerError.system(code: code, operation: "listen")
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptAvailable()
        }
        source.setCancelHandler {
            close(fd)
        }
        listenerFD = fd
        acceptSource = source
        ownsSocketFile = true
        boundSocketIdentity = identity
        running = true
        source.resume()
    }

    /// Stops listening, closes active connections and removes the owned socket file.
    public func stop() {
        lock.lock()
        running = false
        let source = acceptSource
        acceptSource = nil
        listenerFD = -1
        let ownedPath: String?
        let ownedIdentity: SocketIdentity?
        if ownsSocketFile, let identity = boundSocketIdentity {
            ownedPath = socketPath
            ownedIdentity = identity
        } else {
            ownedPath = nil
            ownedIdentity = nil
        }
        ownsSocketFile = false
        boundSocketIdentity = nil
        let connections = Array(activeConnections.values)
        activeConnections.removeAll()
        lock.unlock()

        source?.cancel()
        if let ownedPath, let ownedIdentity {
            unlinkSocketIfSame(ownedPath, identity: ownedIdentity)
        }
        for connection in connections {
            connection.cancel()
        }
    }

    private func prepareParentDirectory(for path: String) throws {
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty else { return }

        var info = stat()
        if lstat(parent, &info) == 0 {
            guard UnixSocketSupport.isDirectory(info.st_mode) else {
                throw MCPControlServerError.socketDirectoryCreationFailed(
                    path: parent,
                    message: "The path is not a directory."
                )
            }
            guard info.st_uid == geteuid() else {
                throw MCPControlServerError.socketDirectoryCreationFailed(
                    path: parent,
                    message: "The directory is owned by another user."
                )
            }
            if chmod(parent, 0o700) != 0 {
                throw MCPControlServerError.system(code: errno, operation: "chmod socket directory")
            }
            return
        }
        let inspectCode = errno
        guard inspectCode == ENOENT else {
            throw MCPControlServerError.system(code: inspectCode, operation: "lstat socket directory")
        }

        do {
            try FileManager.default.createDirectory(
                atPath: parent,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw MCPControlServerError.socketDirectoryCreationFailed(
                path: parent,
                message: error.localizedDescription
            )
        }
        if chmod(parent, 0o700) != 0 {
            throw MCPControlServerError.system(code: errno, operation: "chmod socket directory")
        }
        var created = stat()
        guard lstat(parent, &created) == 0, UnixSocketSupport.isDirectory(created.st_mode),
              created.st_uid == geteuid() else {
            throw MCPControlServerError.socketDirectoryCreationFailed(
                path: parent,
                message: "The created directory failed validation."
            )
        }
    }

    /// Removes a stale socket owned by this user. Refuses other path types.
    private func clearStaleSocket(at path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return }
            throw MCPControlServerError.system(code: code, operation: "lstat socket path")
        }
        guard UnixSocketSupport.isSocket(info.st_mode) else {
            throw MCPControlServerError.socketPathOccupied(
                path: path,
                message: "The path exists and is not a Unix socket."
            )
        }
        guard info.st_uid == geteuid() else {
            throw MCPControlServerError.socketPathOccupied(
                path: path,
                message: "The path is owned by another user."
            )
        }

        switch UnixSocketSupport.probe(path) {
        case .active:
            throw MCPControlServerError.alreadyRunning
        case let .failure(code):
            throw MCPControlServerError.system(code: code, operation: "probe socket")
        case .stale:
            let identity = SocketIdentity(info)
            var current = stat()
            guard lstat(path, &current) == 0,
                  UnixSocketSupport.isSocket(current.st_mode),
                  current.st_uid == geteuid(),
                  SocketIdentity(current) == identity else {
                throw MCPControlServerError.socketPathOccupied(
                    path: path,
                    message: "The path changed during stale socket cleanup."
                )
            }
            if unlink(path) != 0 {
                throw MCPControlServerError.system(code: errno, operation: "unlink stale socket")
            }
        }
    }

    private func acceptAvailable() {
        lock.lock()
        guard running, listenerFD >= 0 else {
            lock.unlock()
            return
        }
        let fd = listenerFD
        lock.unlock()

        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                let code = errno
                if code == EINTR || code == ECONNABORTED { continue }
                if code == EAGAIN || code == EWOULDBLOCK { break }
                break
            }
            UnixSocketSupport.setCloseOnExec(client)
            UnixSocketSupport.setNoSigPipe(client)
            _ = UnixSocketSupport.setNonBlocking(client)

            let connection = Connection(
                fd: client,
                handler: handler,
                maxLineBytes: MCPTransportLimits.maxLineBytes,
                maxPendingLines: MCPTransportLimits.maxPendingLines,
                onClose: { [weak self] connection in
                    self?.removeConnection(connection)
                }
            )

            lock.lock()
            let accepted = running
            if accepted {
                activeConnections[ObjectIdentifier(connection)] = connection
            }
            lock.unlock()

            if accepted {
                connection.start()
            } else {
                shutdown(client, SHUT_RDWR)
                close(client)
            }

            lock.lock()
            let keepAccepting = running
            lock.unlock()
            if !keepAccepting { break }
        }
    }

    private func removeConnection(_ connection: Connection) {
        lock.lock()
        activeConnections.removeValue(forKey: ObjectIdentifier(connection))
        lock.unlock()
    }
}

// MARK: - Connection

private final class Connection: @unchecked Sendable {

    private let fd: Int32
    private let handler: @Sendable (Data) async -> Data?
    private let maxLineBytes: Int
    private let maxPendingLines: Int
    private let queue: DispatchQueue
    private let lock = NSLock()
    private let onClose: @Sendable (Connection) -> Void

    // Guarded by `lock`.
    private var closed = false
    private var source: DispatchSourceRead?

    // Confined to `queue`.
    private var readBuffer = Data()
    private var pendingLines: [Data] = []
    private var eof = false
    private var processing = false

    init(
        fd: Int32,
        handler: @escaping @Sendable (Data) async -> Data?,
        maxLineBytes: Int,
        maxPendingLines: Int,
        onClose: @escaping @Sendable (Connection) -> Void
    ) {
        self.fd = fd
        self.handler = handler
        self.maxLineBytes = maxLineBytes
        self.maxPendingLines = maxPendingLines
        self.onClose = onClose
        self.queue = DispatchQueue(label: "ADPMaster.MCPControlServer.connection", qos: .utility)
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            if self.closed {
                self.lock.unlock()
                return
            }
            let source = DispatchSource.makeReadSource(fileDescriptor: self.fd, queue: self.queue)
            source.setEventHandler { [weak self] in
                self?.readAvailable()
            }
            source.setCancelHandler { [self] in
                self.sourceDidCancel()
            }
            self.source = source
            self.lock.unlock()
            source.resume()
        }
    }

    func cancel() {
        lock.lock()
        if !closed {
            _ = shutdown(fd, SHUT_RDWR)
        }
        lock.unlock()
        // Retain the connection until `finish` runs, even after the server drops it.
        queue.async {
            self.finish()
        }
    }

    private func finish() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        let source = self.source
        self.source = nil
        lock.unlock()

        if let source {
            // The cancel handler closes the descriptor after Dispatch releases it.
            source.cancel()
            return
        }
        close(fd)
        onClose(self)
    }

    /// Runs on the connection queue after the read source is fully cancelled.
    private func sourceDidCancel() {
        close(fd)
        onClose(self)
    }

    private func readAvailable() {
        lock.lock()
        let isClosed = closed
        lock.unlock()
        guard !isClosed else { return }

        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return read(fd, base, raw.count)
            }
            if count > 0 {
                readBuffer.append(contentsOf: chunk[0..<count])
                guard extractLines() else { return }
                continue
            }
            if count == 0 {
                eof = true
                break
            }
            let code = errno
            if code == EINTR { continue }
            if code == EAGAIN || code == EWOULDBLOCK { break }
            finish()
            return
        }
        drain()
    }

    /// Splits complete lines out of `readBuffer`. Returns false when the connection closes.
    private func extractLines() -> Bool {
        while let newline = readBuffer.firstIndex(of: 0x0A) {
            let prefix = readBuffer.prefix(upTo: newline)
            let next = readBuffer.index(after: newline)
            let remainder = readBuffer.suffix(from: next)
            readBuffer = Data(remainder)

            let line = strippingTrailingCarriageReturn(Data(prefix))
            if isBlankLine(line) { continue }
            guard line.count <= maxLineBytes else {
                closeWithParseError()
                return false
            }
            guard pendingLines.count < maxPendingLines else {
                finish()
                return false
            }
            pendingLines.append(line)
        }
        if readBuffer.count > maxLineBytes {
            closeWithParseError()
            return false
        }
        return true
    }

    /// Sends a parse error for an overlong line, then closes the connection.
    private func closeWithParseError() {
        let data = MCPJSONRPC.errorLine(
            id: NSNull(),
            code: -32700,
            message: MCPJSONRPC.parseErrorMessage
        )
        _ = writeAllBytes(fd, data)
        finish()
    }

    private func drain() {
        guard !processing else { return }
        processing = true
        processNext()
    }

    private func processNext() {
        lock.lock()
        let isClosed = closed
        lock.unlock()
        if isClosed { return }

        guard !pendingLines.isEmpty else {
            processing = false
            if eof {
                finish()
            }
            return
        }

        let line = pendingLines.removeFirst()
        let handler = self.handler
        Task { [weak self] in
            let response = await handler(line)
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let isClosed = self.closed
                self.lock.unlock()
                if isClosed { return }
                if let response, !self.writeLine(response) {
                    return
                }
                self.processNext()
            }
        }
    }

    private func writeLine(_ line: Data) -> Bool {
        var output = line
        output.append(0x0A)
        if writeAllBytes(fd, output) {
            return true
        }
        finish()
        return false
    }
}

// MARK: - Stdio proxy

/// Bridges newline-delimited JSON-RPC on stdin/stdout to the app's Unix socket.
/// Static MCP methods answer locally. Tools/call forwards to the app socket.
public enum MCPStdioProxy {

    public static let unavailableMessage = "ADP Master is not running or MCP access is disabled. Open ADP Master, enable Settings → General → MCP access, then retry."
    public static let timeoutMessage = "ADP Master did not answer in time. The request may still be running. Call get_status before retrying."
    public static let connectionClosedMessage = "ADP Master closed the connection before the request completed. The request may have been received. Call get_status before retrying."

    static let connectTimeoutMilliseconds: Int32 = 1_500
    static let writeTimeoutMilliseconds: Int32 = 5_000
    static let readTimeoutMilliseconds: Int32 = 60_000

    /// Runs the blocking stdio loop. The CLI entry must ignore SIGPIPE
    /// (for example `signal(SIGPIPE, SIG_IGN)`) before it calls `run`.
    /// Socket I/O uses SO_NOSIGPIPE and bounded deadlines.
    /// Returns 0 on EOF or clean shutdown. Returns non-zero on input read
    /// errors or output write failures.
    public static func run(
        socketPath: String = MCPConfiguration.defaultSocketPath(),
        inputFD: Int32 = STDIN_FILENO,
        outputFD: Int32 = STDOUT_FILENO
    ) -> Int32 {
        run(
            socketPath: socketPath,
            inputFD: inputFD,
            outputFD: outputFD,
            readTimeoutMilliseconds: Self.readTimeoutMilliseconds
        )
    }

    /// Internal overload with a read-timeout seam for tests.
    static func run(
        socketPath: String,
        inputFD: Int32,
        outputFD: Int32,
        readTimeoutMilliseconds: Int32
    ) -> Int32 {
        let maxLine = MCPTransportLimits.maxLineBytes
        var buffer = Data()
        var discardingOverlong = false
        var chunk = [UInt8](repeating: 0, count: 16_384)

        while true {
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return read(inputFD, base, raw.count)
            }
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let rawLine = Data(buffer.prefix(upTo: newline))
                    let next = buffer.index(after: newline)
                    buffer = Data(buffer.suffix(from: next))
                    if discardingOverlong {
                        discardingOverlong = false
                        guard emitParseError(to: outputFD) else { return 1 }
                        continue
                    }
                    let line = strippingTrailingCarriageReturn(rawLine)
                    if isBlankLine(line) { continue }
                    if line.count > maxLine {
                        guard emitParseError(to: outputFD) else { return 1 }
                        continue
                    }
                    guard processLine(
                        line,
                        socketPath: socketPath,
                        outputFD: outputFD,
                        readTimeoutMilliseconds: readTimeoutMilliseconds
                    ) else {
                        return 1
                    }
                }
                if buffer.count > maxLine {
                    buffer.removeAll(keepingCapacity: true)
                    discardingOverlong = true
                }
                continue
            }
            if count == 0 {
                if discardingOverlong {
                    return emitParseError(to: outputFD) ? 0 : 1
                }
                if !buffer.isEmpty {
                    let line = strippingTrailingCarriageReturn(Data(buffer))
                    if !isBlankLine(line) {
                        if line.count > maxLine {
                            return emitParseError(to: outputFD) ? 0 : 1
                        }
                        guard processLine(
                            line,
                            socketPath: socketPath,
                            outputFD: outputFD,
                            readTimeoutMilliseconds: readTimeoutMilliseconds
                        ) else {
                            return 1
                        }
                    }
                }
                return 0
            }
            if errno == EINTR { continue }
            return 1
        }
    }

    // MARK: Private helpers

    private enum FailureKind {
        case timeout
        case connectionClosed
    }

    /// Handles one complete line. Returns false only when writing to `outputFD` fails.
    private static func processLine(
        _ line: Data,
        socketPath: String,
        outputFD: Int32,
        readTimeoutMilliseconds: Int32
    ) -> Bool {
        switch MCPJSONRPC.classify(line) {
        case .parseError:
            return writeErrorLine(
                id: NSNull(),
                code: -32700,
                message: MCPJSONRPC.parseErrorMessage,
                to: outputFD
            )
        case let .invalidRequest(id, message):
            return writeErrorLine(id: id, code: -32600, message: message, to: outputFD)
        case .notification:
            return true
        case let .request(id, method, params):
            do {
                if let result = try MCPStaticProtocol.result(
                    for: method,
                    params: params,
                    version: MCPAppInfo.version
                ) {
                    return writeLine(MCPJSONRPC.responseData(id: id, result: result), to: outputFD)
                }
            } catch let error as MCPProtocolError {
                return writeErrorLine(id: id, code: error.code, message: error.message, to: outputFD)
            } catch {
                let internalError = MCPProtocolError.internalError
                return writeErrorLine(
                    id: id,
                    code: internalError.code,
                    message: internalError.message,
                    to: outputFD
                )
            }
            if method == "tools/call" {
                return forwardToolCall(
                    line: line,
                    id: id,
                    socketPath: socketPath,
                    outputFD: outputFD,
                    readTimeoutMilliseconds: readTimeoutMilliseconds
                )
            }
            let notFound = MCPProtocolError.methodNotFound
            return writeErrorLine(id: id, code: notFound.code, message: notFound.message, to: outputFD)
        }
    }

    /// Forwards one tools/call request to the app socket.
    /// Connection and response failures become normal tool results with isError true.
    /// Returns false only when writing to `outputFD` fails.
    private static func forwardToolCall(
        line: Data,
        id: Any,
        socketPath: String,
        outputFD: Int32,
        readTimeoutMilliseconds: Int32
    ) -> Bool {
        let connectDeadline = Deadline(milliseconds: Int(connectTimeoutMilliseconds))
        guard let fd = connectSocket(to: socketPath, deadline: connectDeadline) else {
            return writeToolError(id: id, message: unavailableMessage, to: outputFD)
        }

        var payload = line
        payload.append(0x0A)
        let writeDeadline = Deadline(milliseconds: Int(writeTimeoutMilliseconds))
        guard writeAllBytes(fd, payload, deadline: writeDeadline) else {
            close(fd)
            return writeToolError(id: id, message: connectionClosedMessage, to: outputFD)
        }
        _ = shutdown(fd, SHUT_WR)

        let maxLine = MCPTransportLimits.maxLineBytes
        let readDeadline = Deadline(milliseconds: Int(readTimeoutMilliseconds))
        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4_096)
        var sawNewline = false
        var failure: FailureKind?
        readLoop: while true {
            switch waitForSocketEventResult(fd: fd, events: Int16(POLLIN), deadline: readDeadline) {
            case .ready:
                break
            case .timeout:
                failure = .timeout
                break readLoop
            case .failed:
                failure = .connectionClosed
                break readLoop
            }
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return read(fd, base, raw.count)
            }
            if count > 0 {
                response.append(contentsOf: chunk[0..<count])
                if let newline = response.firstIndex(of: 0x0A) {
                    if response.distance(from: response.startIndex, to: newline) > maxLine {
                        failure = .connectionClosed
                        break readLoop
                    }
                    response = Data(response.prefix(upTo: newline))
                    sawNewline = true
                    break readLoop
                }
                if response.count > maxLine {
                    failure = .connectionClosed
                    break readLoop
                }
                continue
            }
            if count == 0 {
                break readLoop
            }
            let code = errno
            if code == EINTR || code == EAGAIN || code == EWOULDBLOCK { continue }
            failure = .connectionClosed
            break readLoop
        }
        close(fd)

        if let failure {
            switch failure {
            case .timeout:
                return writeToolError(id: id, message: timeoutMessage, to: outputFD)
            case .connectionClosed:
                return writeToolError(id: id, message: connectionClosedMessage, to: outputFD)
            }
        }
        guard sawNewline else {
            return writeToolError(id: id, message: connectionClosedMessage, to: outputFD)
        }
        let trimmed = strippingTrailingCarriageReturn(response)
        if trimmed.isEmpty {
            return writeToolError(id: id, message: connectionClosedMessage, to: outputFD)
        }
        var output = trimmed
        output.append(0x0A)
        return writeAllBytes(outputFD, output)
    }

    private static func connectSocket(to path: String, deadline: Deadline) -> Int32? {
        guard var address = UnixSocketSupport.address(for: path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        UnixSocketSupport.setCloseOnExec(fd)
        UnixSocketSupport.setNoSigPipe(fd)
        guard UnixSocketSupport.setNonBlocking(fd) else {
            close(fd)
            return nil
        }

        let result = UnixSocketSupport.withSockaddr(&address) { pointer in
            connect(fd, pointer, UnixSocketSupport.addressLength)
        }
        if result == 0 { return fd }

        let code = errno
        guard code == EINPROGRESS || code == EALREADY || code == EINTR else {
            close(fd)
            return nil
        }
        guard waitForSocketEvent(fd: fd, events: Int16(POLLOUT), deadline: deadline) else {
            close(fd)
            return nil
        }
        var socketError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0, socketError == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    private static func writeToolError(id: Any, message: String, to outputFD: Int32) -> Bool {
        writeLine(
            MCPJSONRPC.responseData(id: id, result: MCPStaticProtocol.toolErrorResult(message)),
            to: outputFD
        )
    }

    private static func writeLine(_ data: Data, to fd: Int32) -> Bool {
        var output = data
        output.append(0x0A)
        return writeAllBytes(fd, output)
    }

    private static func writeErrorLine(id: Any, code: Int, message: String, to fd: Int32) -> Bool {
        writeLine(MCPJSONRPC.errorData(id: id, code: code, message: message), to: fd)
    }

    private static func emitParseError(to outputFD: Int32) -> Bool {
        writeErrorLine(
            id: NSNull(),
            code: -32700,
            message: MCPJSONRPC.parseErrorMessage,
            to: outputFD
        )
    }
}
