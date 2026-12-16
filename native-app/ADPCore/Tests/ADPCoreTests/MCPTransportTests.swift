// MCPTransportTests — Unix socket server, permissions and stdio proxy.

import Darwin
import Foundation
import XCTest
@testable import ADPCore

// MARK: - Test helpers

private enum TestClientError: Error, CustomStringConvertible {
    case socketCall(String, Int32)
    case io(Int32)
    case timeout
    case unexpectedEOF

    var description: String {
        switch self {
        case let .socketCall(name, code):
            return "\(name) failed (errno \(code))"
        case let .io(code):
            return "read/write failed (errno \(code))"
        case .timeout:
            return "timed out"
        case .unexpectedEOF:
            return "unexpected EOF"
        }
    }
}

private final class TestClient {
    private var fd: Int32
    private var buffer = Data()

    init(path: String) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        bytes.withUnsafeBytes { source in
            withUnsafeMutableBytes(of: &address.sun_path) { destination in
                destination.copyBytes(from: source)
            }
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TestClientError.socketCall("socket", errno) }
        var enabled: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw TestClientError.socketCall("connect", code)
        }
        self.fd = fd
    }

    deinit {
        closeClient()
    }

    func closeClient() {
        if fd >= 0 {
            _ = close(fd)
            fd = -1
        }
    }

    func send(_ string: String) throws {
        try send(Data(string.utf8))
    }

    func send(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = write(fd, base.advanced(by: offset), raw.count - offset)
                if written > 0 {
                    offset += written
                    continue
                }
                if written < 0 && errno == EINTR { continue }
                throw TestClientError.io(errno)
            }
        }
    }

    func shutdownWrite() {
        _ = shutdown(fd, SHUT_WR)
    }

    func readLine(timeoutMs: Int32 = 3_000) throws -> String {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer.prefix(upTo: newline))
                let next = buffer.index(after: newline)
                buffer = Data(buffer.suffix(from: next))
                return String(decoding: line, as: UTF8.self)
            }
            let chunk = try readAvailableChunk(timeoutMs: timeoutMs)
            if chunk.isEmpty {
                throw TestClientError.unexpectedEOF
            }
            buffer.append(chunk)
        }
    }

    func readRemainingUntilEOF(timeoutMs: Int32 = 3_000) throws -> Data {
        var result = buffer
        buffer.removeAll()
        while true {
            let chunk = try readAvailableChunk(timeoutMs: timeoutMs)
            if chunk.isEmpty { return result }
            result.append(chunk)
        }
    }

    private func readAvailableChunk(timeoutMs: Int32) throws -> Data {
        while true {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, timeoutMs)
            if ready == 0 { throw TestClientError.timeout }
            if ready < 0 && errno == EINTR { continue }
            if ready < 0 { throw TestClientError.io(errno) }
            break
        }

        var chunk = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return read(fd, base, raw.count)
            }
            if count > 0 { return Data(chunk[0..<count]) }
            if count == 0 { return Data() }
            if errno == EINTR { continue }
            throw TestClientError.io(errno)
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private final class ValueBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ value: T) {
        self.storage = value
    }

    var value: T {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }
}

private final class ContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var resumed = false

    func set(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        if resumed {
            lock.unlock()
            continuation.resume()
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume() {
        lock.lock()
        resumed = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}

private func makeTempDirectory() throws -> String {
    let path = FileManager.default.temporaryDirectory
        .appendingPathComponent("m-\(UUID().uuidString.prefix(12))", isDirectory: true)
        .path
    try FileManager.default.createDirectory(
        atPath: path,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
    )
    return path
}

private func posixPermissions(atPath path: String) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    return try XCTUnwrap((attributes[.posixPermissions] as? NSNumber)?.intValue)
}

private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        Thread.sleep(forTimeInterval: 0.01)
    }
    return condition()
}

private func createStaleSocketFile(at path: String) throws {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let bytes = Array(path.utf8)
    bytes.withUnsafeBytes { source in
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: source)
        }
    }

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw TestClientError.socketCall("socket", errno) }
    defer { close(fd) }
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard result == 0 else { throw TestClientError.socketCall("bind", errno) }
}

private func echoServerHandler() -> @Sendable (Data) async -> Data? {
    { line in
        let text = String(decoding: line, as: UTF8.self)
        if text == "notify" { return nil }
        return Data("reply:\(text)".utf8)
    }
}

private func runProxyInBackground(
    socketPath: String,
    inputFD: Int32,
    outputFD: Int32,
    readTimeoutMilliseconds: Int32? = nil
) -> (done: DispatchSemaphore, code: ValueBox<Int32>) {
    let done = DispatchSemaphore(value: 0)
    let code = ValueBox<Int32>(-999)
    Thread.detachNewThread {
        if let readTimeoutMilliseconds {
            code.value = MCPStdioProxy.run(
                socketPath: socketPath,
                inputFD: inputFD,
                outputFD: outputFD,
                readTimeoutMilliseconds: readTimeoutMilliseconds
            )
        } else {
            code.value = MCPStdioProxy.run(socketPath: socketPath, inputFD: inputFD, outputFD: outputFD)
        }
        done.signal()
    }
    return (done, code)
}

private func outputLines(_ data: Data) -> [String] {
    String(decoding: data, as: UTF8.self)
        .split(separator: "\n", omittingEmptySubsequences: true)
        .map(String.init)
}

private func parseJSONObject(_ text: String) throws -> [String: Any] {
    let data = Data(text.utf8)
    return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func normalizedJSONData(_ object: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

private func toolErrorText(_ response: [String: Any]) throws -> String {
    XCTAssertNil(response["error"])
    let result = try XCTUnwrap(response["result"] as? [String: Any])
    XCTAssertEqual(result["isError"] as? Bool, true)
    let content = try XCTUnwrap(result["content"] as? [[String: Any]])
    XCTAssertEqual(content.count, 1)
    XCTAssertEqual(content.first?["type"] as? String, "text")
    return try XCTUnwrap(content.first?["text"] as? String)
}

private final class PipeLineReader {
    private let fd: Int32
    private var buffer = Data()

    init(fd: Int32) {
        self.fd = fd
    }

    func readLine(timeoutMs: Int32 = 3_000) throws -> String {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer.prefix(upTo: newline))
                let next = buffer.index(after: newline)
                buffer = Data(buffer.suffix(from: next))
                return String(decoding: line, as: UTF8.self)
            }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, timeoutMs)
            if ready == 0 { throw TestClientError.timeout }
            if ready < 0 {
                if errno == EINTR { continue }
                throw TestClientError.io(errno)
            }
            var chunk = [UInt8](repeating: 0, count: 4_096)
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return read(fd, base, raw.count)
            }
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                continue
            }
            if count == 0 { throw TestClientError.unexpectedEOF }
            if errno == EINTR { continue }
            throw TestClientError.io(errno)
        }
    }
}

private func makeUnixAddress(_ path: String) -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let bytes = Array(path.utf8)
    bytes.withUnsafeBytes { source in
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: source)
        }
    }
    return address
}

private func makeListeningUnixSocket(at path: String) throws -> Int32 {
    var address = makeUnixAddress(path)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw TestClientError.socketCall("socket", errno) }
    var enabled: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    let bindResult = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard bindResult == 0 else {
        let code = errno
        close(fd)
        throw TestClientError.socketCall("bind", code)
    }
    guard listen(fd, 4) == 0 else {
        let code = errno
        close(fd)
        _ = unlink(path)
        throw TestClientError.socketCall("listen", code)
    }
    return fd
}

/// Starts a raw listener that accepts one client, reads one request, writes
/// `response` verbatim and closes. Used for partial-response tests.
private func startRawServer(path: String, response: Data, done: DispatchSemaphore) throws {
    let fd = try makeListeningUnixSocket(at: path)

    DispatchQueue.global().async {
        defer { done.signal() }
        let client = accept(fd, nil, nil)
        if client >= 0 {
            var buffer = [UInt8](repeating: 0, count: 4_096)
            _ = read(client, &buffer, buffer.count)
            response.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let written = write(client, base.advanced(by: offset), raw.count - offset)
                    if written > 0 {
                        offset += written
                        continue
                    }
                    if written < 0 && errno == EINTR { continue }
                    break
                }
            }
            _ = shutdown(client, SHUT_WR)
            close(client)
        }
        close(fd)
    }
}

/// Starts a raw listener that accepts one client, reads one request and pauses
/// before closing. Used for read-timeout tests.
private func startHangingServer(
    path: String,
    accepted: DispatchSemaphore,
    release: DispatchSemaphore,
    done: DispatchSemaphore
) throws {
    let fd = try makeListeningUnixSocket(at: path)

    DispatchQueue.global().async {
        defer { done.signal() }
        let client = accept(fd, nil, nil)
        if client >= 0 {
            var buffer = [UInt8](repeating: 0, count: 4_096)
            _ = read(client, &buffer, buffer.count)
            accepted.signal()
            release.wait()
            close(client)
        }
        close(fd)
    }
}

private func runProxyWithInput(
    _ input: String,
    socketPath: String,
    readTimeoutMilliseconds: Int32? = nil
) throws -> (code: Int32, output: Data) {
    let inputPipe = Pipe()
    let outputPipe = Pipe()
    try inputPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
    try inputPipe.fileHandleForWriting.close()

    let run = runProxyInBackground(
        socketPath: socketPath,
        inputFD: inputPipe.fileHandleForReading.fileDescriptor,
        outputFD: outputPipe.fileHandleForWriting.fileDescriptor,
        readTimeoutMilliseconds: readTimeoutMilliseconds
    )
    guard run.done.wait(timeout: .now() + 5) == .success else {
        try? inputPipe.fileHandleForReading.close()
        try? outputPipe.fileHandleForWriting.close()
        try? outputPipe.fileHandleForReading.close()
        throw TestClientError.timeout
    }
    try? inputPipe.fileHandleForReading.close()
    try? outputPipe.fileHandleForWriting.close()
    let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
    try? outputPipe.fileHandleForReading.close()
    return (run.code.value, outputData)
}

@MainActor
private final class MinimalMCPBackend: MCPAppBackend {
    var serverVersion: String { "1.0 (1)" }

    private var statusPayload: MCPStatusPayload {
        MCPStatusPayload(
            session: "valid",
            valid: true,
            isRefreshing: false,
            isPunching: false
        )
    }

    func currentStatus() -> MCPStatusPayload {
        statusPayload
    }

    func refresh() async -> MCPStatusPayload {
        statusPayload
    }

    func punch(direction: String?, time: String?) async throws -> MCPPunchResult {
        MCPPunchResult(
            status: statusPayload,
            direction: direction ?? "in",
            time: time ?? "09:00",
            message: "Punched."
        )
    }

    func currentSettings() -> MCPSettingsPayload {
        MCPSettingsPayload(
            targetHours: 7,
            targetMinutes: 24,
            lunchMinutes: 45,
            lang: "fr",
            notifyEnabled: true,
            lunchReminderEnabled: false
        )
    }

    func updateSettings(_ patch: MCPSettingsPatch) throws -> MCPSettingsPayload {
        MCPSettingsPayload(
            targetHours: patch.targetHours ?? 7,
            targetMinutes: patch.targetMinutes ?? 24,
            lunchMinutes: patch.lunchMinutes ?? 45,
            lang: patch.lang ?? "fr",
            notifyEnabled: patch.notifyEnabled ?? true,
            lunchReminderEnabled: patch.lunchReminderEnabled ?? false
        )
    }

    func scheduleLunchReminder() async throws -> MCPReminderResult {
        MCPReminderResult(status: statusPayload, message: "Scheduled.")
    }

    func cancelLunchReminder() throws -> MCPReminderResult {
        MCPReminderResult(status: statusPayload, message: "Cancelled.")
    }
}

// MARK: - Tests

final class MCPTransportTests: XCTestCase {

    // MARK: - Configuration

    func testDefaultSocketPathUsesOverrideOrApplicationSupport() {
        XCTAssertEqual(MCPConfiguration.socketPathEnvironmentKey, "ADP_MASTER_MCP_SOCKET")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let expected = (home as NSString).appendingPathComponent("Library/Application Support/ADPMaster/mcp.sock")

        XCTAssertEqual(MCPConfiguration.defaultSocketPath(environment: [:]), expected)
        XCTAssertEqual(
            MCPConfiguration.defaultSocketPath(environment: [MCPConfiguration.socketPathEnvironmentKey: ""]),
            expected
        )
        XCTAssertEqual(
            MCPConfiguration.defaultSocketPath(environment: [MCPConfiguration.socketPathEnvironmentKey: "/tmp/adp-custom.sock"]),
            "/tmp/adp-custom.sock"
        )
        XCTAssertEqual(
            MCPConfiguration.defaultSocketPath(environment: [MCPConfiguration.socketPathEnvironmentKey: "~/adp-custom.sock"]),
            ("~/adp-custom.sock" as NSString).expandingTildeInPath
        )
    }

    // MARK: - Server basics

    func testServerCreatesParentDirectoryAndSocketWithPermissions() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let parent = (base as NSString).appendingPathComponent("nested/state")
        let socketPath = (parent as NSString).appendingPathComponent("mcp.sock")

        let server = MCPControlServer(socketPath: socketPath, handler: echoServerHandler())
        defer { server.stop() }

        try server.start()
        XCTAssertTrue(server.isRunning)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath))
        XCTAssertEqual(try posixPermissions(atPath: socketPath), 0o600)
        XCTAssertEqual(try posixPermissions(atPath: parent), 0o700)

        let client = try TestClient(path: socketPath)
        defer { client.closeClient() }
        try client.send("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")
        let line = try client.readLine()
        XCTAssertEqual(line, "reply:{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}")
    }

    func testServerFramesMultipleLinesAndServesMultipleClients() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")

        let server = MCPControlServer(socketPath: socketPath, handler: echoServerHandler())
        defer { server.stop() }
        try server.start()

        let first = try TestClient(path: socketPath)
        defer { first.closeClient() }
        try first.send("\n   \none\nnotify\ntwo\n")
        XCTAssertEqual(try first.readLine(), "reply:one")
        XCTAssertEqual(try first.readLine(), "reply:two")

        let second = try TestClient(path: socketPath)
        defer { second.closeClient() }
        try first.send("three\n")
        try second.send("alpha\n")
        XCTAssertEqual(try first.readLine(), "reply:three")
        XCTAssertEqual(try second.readLine(), "reply:alpha")

        first.closeClient()
        let third = try TestClient(path: socketPath)
        defer { third.closeClient() }
        try third.send("after-close\n")
        XCTAssertEqual(try third.readLine(), "reply:after-close")
    }

    // MARK: - EOF and shutdown semantics

    func testNotificationWithShutdownWriteGetsNoResponseAndCloses() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")
        let calls = Counter()

        let server = MCPControlServer(socketPath: socketPath) { line in
            calls.increment()
            if String(decoding: line, as: UTF8.self) == "notify" { return nil }
            return Data("reply".utf8)
        }
        defer { server.stop() }
        try server.start()

        let client = try TestClient(path: socketPath)
        defer { client.closeClient() }
        try client.send("notify\n")
        client.shutdownWrite()
        let remaining = try client.readRemainingUntilEOF()
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(calls.value, 1)
    }

    func testRequestWithShutdownWriteStillReceivesResponseBeforeClose() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")

        let server = MCPControlServer(socketPath: socketPath, handler: echoServerHandler())
        defer { server.stop() }
        try server.start()

        let client = try TestClient(path: socketPath)
        defer { client.closeClient() }
        try client.send("hello\n")
        client.shutdownWrite()
        XCTAssertEqual(try client.readLine(), "reply:hello")
        XCTAssertTrue(try client.readRemainingUntilEOF().isEmpty)
    }

    // MARK: - Lifecycle and errors

    func testStaleSocketIsReplacedAndActiveServerIsRejected() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")

        let first = MCPControlServer(socketPath: socketPath, handler: echoServerHandler())
        defer { first.stop() }
        try first.start()

        XCTAssertThrowsError(try first.start()) { error in
            XCTAssertEqual(error as? MCPControlServerError, .alreadyRunning)
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }

        let second = MCPControlServer(socketPath: socketPath, handler: echoServerHandler())
        XCTAssertThrowsError(try second.start()) { error in
            XCTAssertEqual(error as? MCPControlServerError, .alreadyRunning)
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertTrue(first.isRunning)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath))

        // Stopping the rejected server must not remove the active server's socket file.
        second.stop()
        XCTAssertFalse(second.isRunning)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath))

        let client = try TestClient(path: socketPath)
        try client.send("still-alive\n")
        XCTAssertEqual(try client.readLine(), "reply:still-alive")
        client.closeClient()

        first.stop()
        XCTAssertFalse(first.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
        first.stop()

        // Restart the same server instance on the same path.
        try first.start()
        XCTAssertTrue(first.isRunning)
        let restartedClient = try TestClient(path: socketPath)
        try restartedClient.send("restarted\n")
        XCTAssertEqual(try restartedClient.readLine(), "reply:restarted")
        restartedClient.closeClient()
        first.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))

        // Leave a stale socket file behind, then start a fresh server on it.
        try createStaleSocketFile(at: socketPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath))

        let third = MCPControlServer(socketPath: socketPath, handler: echoServerHandler())
        defer { third.stop() }
        try third.start()
        XCTAssertTrue(third.isRunning)
        XCTAssertEqual(try posixPermissions(atPath: socketPath), 0o600)
        let staleClient = try TestClient(path: socketPath)
        try staleClient.send("replaced\n")
        XCTAssertEqual(try staleClient.readLine(), "reply:replaced")
        staleClient.closeClient()
    }

    func testStopClosesActiveConnectionsAndIsIdempotent() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")
        let calls = Counter()

        let server = MCPControlServer(socketPath: socketPath) { _ in
            calls.increment()
            return nil
        }
        defer { server.stop() }
        try server.start()

        let client = try TestClient(path: socketPath)
        defer { client.closeClient() }
        try client.send("notify\n")
        XCTAssertTrue(waitUntil { calls.value == 1 })

        server.stop()
        XCTAssertFalse(server.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
        XCTAssertTrue(try client.readRemainingUntilEOF().isEmpty)

        server.stop()
        server.stop()
        XCTAssertFalse(server.isRunning)
    }

    func testInvalidSocketPathsThrowClearErrors() {
        let empty = MCPControlServer(socketPath: "", handler: { _ in nil })
        XCTAssertThrowsError(try empty.start()) { error in
            XCTAssertEqual(error as? MCPControlServerError, .socketPathEmpty)
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertFalse(empty.isRunning)
        empty.stop()

        let longPath = "/tmp/" + String(repeating: "a", count: 200) + ".sock"
        let tooLong = MCPControlServer(socketPath: longPath, handler: { _ in nil })
        XCTAssertThrowsError(try tooLong.start()) { error in
            XCTAssertEqual(error as? MCPControlServerError, .socketPathTooLong)
            XCTAssertTrue(error.localizedDescription.contains("\(MCPControlServer.maxSocketPathLength)"))
        }
        XCTAssertFalse(tooLong.isRunning)
        tooLong.stop()
    }

    func testMaxSocketPathLengthMatchesUnixLimit() {
        XCTAssertEqual(MCPControlServer.maxSocketPathLength, 103)
    }

    // MARK: - Stdio proxy

    // MARK: - Follow-up regression tests

    func testExistingParentDirectoryIsRestrictedTo0700() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let parent = (base as NSString).appendingPathComponent("existing")
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent)
        XCTAssertEqual(try posixPermissions(atPath: parent), 0o755)

        let socketPath = (parent as NSString).appendingPathComponent("mcp.sock")
        let server = MCPControlServer(socketPath: socketPath, handler: echoServerHandler())
        defer { server.stop() }
        try server.start()

        XCTAssertTrue(server.isRunning)
        XCTAssertEqual(try posixPermissions(atPath: parent), 0o700)
        XCTAssertEqual(try posixPermissions(atPath: socketPath), 0o600)
    }

    func testStaleRegularFileAndSymlinkAreLeftUntouched() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let regularPath = (base as NSString).appendingPathComponent("regular.sock")
        let contents = Data("keep-me".utf8)
        try contents.write(to: URL(fileURLWithPath: regularPath))

        let fileServer = MCPControlServer(socketPath: regularPath, handler: echoServerHandler())
        defer { fileServer.stop() }
        XCTAssertThrowsError(try fileServer.start()) { error in
            XCTAssertNotNil(error as? MCPControlServerError)
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertFalse(fileServer.isRunning)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: regularPath)), contents)

        let linkPath = (base as NSString).appendingPathComponent("link.sock")
        try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: regularPath)
        let linkServer = MCPControlServer(socketPath: linkPath, handler: echoServerHandler())
        defer { linkServer.stop() }
        XCTAssertThrowsError(try linkServer.start()) { error in
            XCTAssertNotNil(error as? MCPControlServerError)
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertFalse(linkServer.isRunning)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: linkPath), regularPath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: regularPath)), contents)
    }

    func testStopDoesNotRemoveReplacedSocketPath() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")
        let server = MCPControlServer(socketPath: socketPath, handler: echoServerHandler())
        defer { server.stop() }
        try server.start()

        _ = unlink(socketPath)
        let replacement = Data("replacement".utf8)
        try replacement.write(to: URL(fileURLWithPath: socketPath))

        server.stop()
        XCTAssertFalse(server.isRunning)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: socketPath)), replacement)
    }

    func testServerHandlesCRLFLineEndings() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")
        let server = MCPControlServer(socketPath: socketPath, handler: echoServerHandler())
        defer { server.stop() }
        try server.start()

        let client = try TestClient(path: socketPath)
        defer { client.closeClient() }
        try client.send("crlf-one\r\n\r\nnotify\r\ncrlf-two\r\n")
        XCTAssertEqual(try client.readLine(), "reply:crlf-one")
        XCTAssertEqual(try client.readLine(), "reply:crlf-two")
    }

    func testServerOverlongLineReturnsParseErrorAndCloses() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")
        let calls = Counter()
        let server = MCPControlServer(socketPath: socketPath) { _ in
            calls.increment()
            return Data("ok".utf8)
        }
        defer { server.stop() }
        try server.start()

        let client = try TestClient(path: socketPath)
        defer { client.closeClient() }
        var payload = Data(repeating: 0x78, count: MCPTransportLimits.maxLineBytes + 1)
        payload.append(0x0A)
        try? client.send(payload)

        let line = try client.readLine(timeoutMs: 5_000)
        let response = try parseJSONObject(line)
        XCTAssertTrue(response["id"] is NSNull)
        let error = try XCTUnwrap(response["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32700)
        XCTAssertEqual(error["message"] as? String, "Parse error")
        XCTAssertTrue(try client.readRemainingUntilEOF().isEmpty)
        XCTAssertEqual(calls.value, 0)
    }

    func testServerClosesConnectionWhenPendingLinesExceedCap() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")
        let calls = Counter()
        let server = MCPControlServer(socketPath: socketPath) { _ in
            calls.increment()
            return Data("ok".utf8)
        }
        defer { server.stop() }
        try server.start()

        let client = try TestClient(path: socketPath)
        defer { client.closeClient() }
        let burst = String(repeating: "notify\n", count: MCPTransportLimits.maxPendingLines + 5)
        try client.send(burst)

        let remaining = try client.readRemainingUntilEOF(timeoutMs: 5_000)
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertLessThanOrEqual(calls.value, MCPTransportLimits.maxPendingLines)
    }

    func testStopClosesConnectionWithInFlightAsyncHandler() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let gate = ContinuationBox()

        let server = MCPControlServer(socketPath: socketPath) { _ in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                gate.set(continuation)
                started.signal()
            }
            finished.signal()
            return Data("late-response".utf8)
        }
        try server.start()
        let client = try TestClient(path: socketPath)
        defer {
            client.closeClient()
            server.stop()
        }

        try client.send("hold\n")
        XCTAssertEqual(started.wait(timeout: .now() + 3), .success)

        server.stop()
        XCTAssertFalse(server.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
        XCTAssertTrue(try client.readRemainingUntilEOF().isEmpty)

        gate.resume()
        XCTAssertEqual(finished.wait(timeout: .now() + 3), .success)
    }


    // MARK: - Stdio proxy

    func testProxyAnswersStaticMethodsLocallyAndForwardsToolsCall() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")
        let calls = Counter()

        let handler: @Sendable (Data) async -> Data? = { _ in
            calls.increment()
            return Data("{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"forwarded\":true}}".utf8)
        }
        let server = MCPControlServer(socketPath: socketPath, handler: handler)
        defer { server.stop() }
        try server.start()

        let input = [
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\"}}",
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",
            "{\"jsonrpc\":\"2.0\",\"id\":\"two\",\"method\":\"ping\"}",
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"get_status\",\"arguments\":{}}}"
        ].joined(separator: "\n") + "\n"

        let result = try runProxyWithInput(input, socketPath: socketPath)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(calls.value, 1)

        let lines = outputLines(result.output)
        XCTAssertEqual(lines.count, 3)

        let initialize = try parseJSONObject(lines[0])
        XCTAssertEqual(initialize["id"] as? Int, 1)
        let initResult = try XCTUnwrap(initialize["result"] as? [String: Any])
        XCTAssertEqual(initResult["protocolVersion"] as? String, "2024-11-05")
        let serverInfo = try XCTUnwrap(initResult["serverInfo"] as? [String: Any])
        XCTAssertEqual(serverInfo["name"] as? String, "adp-master")
        XCTAssertEqual(serverInfo["title"] as? String, "ADP Master")
        XCTAssertEqual(serverInfo["version"] as? String, MCPAppInfo.version)

        let ping = try parseJSONObject(lines[1])
        XCTAssertEqual(ping["id"] as? String, "two")
        let pingResult = try XCTUnwrap(ping["result"] as? [String: Any])
        XCTAssertTrue(pingResult.isEmpty)

        let toolCall = try parseJSONObject(lines[2])
        XCTAssertEqual(toolCall["id"] as? Int, 3)
        let toolResult = try XCTUnwrap(toolCall["result"] as? [String: Any])
        XCTAssertEqual(toolResult["forwarded"] as? Bool, true)
    }

    func testProxyWithoutServerAnswersStaticRequestsAndSkipsNotifications() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let missingSocket = (base as NSString).appendingPathComponent("missing.sock")

        let input = [
            "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/list\"}",
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",
            "{broken json",
            "{\"jsonrpc\":\"2.0\",\"id\":\"abc\",\"method\":\"ping\"}",
            "{\"jsonrpc\":\"2.0\",\"id\":null,\"method\":\"ping\"}"
        ].joined(separator: "\n") + "\n"

        let result = try runProxyWithInput(input, socketPath: missingSocket)
        XCTAssertEqual(result.code, 0)
        let lines = outputLines(result.output)
        XCTAssertEqual(lines.count, 4)

        let toolsList = try parseJSONObject(lines[0])
        XCTAssertEqual(toolsList["id"] as? Int, 7)
        let toolsResult = try XCTUnwrap(toolsList["result"] as? [String: Any])
        let tools = try XCTUnwrap(toolsResult["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 7)

        let parseError = try parseJSONObject(lines[1])
        XCTAssertTrue(parseError["id"] is NSNull)
        let parseErrorBody = try XCTUnwrap(parseError["error"] as? [String: Any])
        XCTAssertEqual(parseErrorBody["code"] as? Int, -32700)
        XCTAssertEqual(parseErrorBody["message"] as? String, "Parse error")

        let pingString = try parseJSONObject(lines[2])
        XCTAssertEqual(pingString["id"] as? String, "abc")
        XCTAssertEqual((pingString["result"] as? [String: Any])?.isEmpty, true)

        let pingNull = try parseJSONObject(lines[3])
        XCTAssertTrue(pingNull["id"] is NSNull)
        XCTAssertEqual((pingNull["result"] as? [String: Any])?.isEmpty, true)
    }

    func testProxyWithoutServerAndNotificationOnlyReturnsZeroWithNoOutput() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let missingSocket = (base as NSString).appendingPathComponent("missing.sock")

        let result = try runProxyWithInput(
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n",
            socketPath: missingSocket
        )
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(result.output.isEmpty)
    }

    func testProxyReturnsNonZeroOnOutputFailure() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let missingSocket = (base as NSString).appendingPathComponent("missing.sock")

        let inputPipe = Pipe()
        try inputPipe.fileHandleForWriting.write(contentsOf: Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n".utf8))
        try inputPipe.fileHandleForWriting.close()

        let code = MCPStdioProxy.run(
            socketPath: missingSocket,
            inputFD: inputPipe.fileHandleForReading.fileDescriptor,
            outputFD: -1
        )
        try? inputPipe.fileHandleForReading.close()
        XCTAssertNotEqual(code, 0)
    }

    func testProxyOverlongLineEmitsParseError() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("missing.sock")
        let inputPath = (base as NSString).appendingPathComponent("input.jsonl")
        let outputPath = (base as NSString).appendingPathComponent("output.jsonl")

        var payload = Data(repeating: 0x78, count: MCPTransportLimits.maxLineBytes + 1)
        payload.append(0x0A)
        FileManager.default.createFile(atPath: inputPath, contents: payload)
        FileManager.default.createFile(atPath: outputPath, contents: Data())

        let inputHandle = try FileHandle(forReadingFrom: URL(fileURLWithPath: inputPath))
        let outputHandle = try FileHandle(forWritingTo: URL(fileURLWithPath: outputPath))
        defer {
            try? inputHandle.close()
            try? outputHandle.close()
        }

        let run = runProxyInBackground(
            socketPath: socketPath,
            inputFD: inputHandle.fileDescriptor,
            outputFD: outputHandle.fileDescriptor
        )
        guard run.done.wait(timeout: .now() + 5) == .success else {
            XCTFail("Proxy did not finish")
            return
        }
        let outputData = try Data(contentsOf: URL(fileURLWithPath: outputPath))

        XCTAssertEqual(run.code.value, 0)
        let lines = outputLines(outputData)
        XCTAssertEqual(lines.count, 1)
        let response = try parseJSONObject(try XCTUnwrap(lines.first))
        XCTAssertTrue(response["id"] is NSNull)
        let error = try XCTUnwrap(response["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32700)
        XCTAssertEqual(error["message"] as? String, "Parse error")
    }

    func testProxyTreatsPartialResponseWithoutNewlineAsConnectionClosed() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("raw.sock")
        let listenerDone = DispatchSemaphore(value: 0)
        try startRawServer(
            path: socketPath,
            response: Data("{\"jsonrpc\":\"2.0\",\"id\":1".utf8),
            done: listenerDone
        )

        let result = try runProxyWithInput(
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"get_status\"}}\n",
            socketPath: socketPath
        )
        XCTAssertEqual(listenerDone.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(result.code, 0)
        let lines = outputLines(result.output)
        XCTAssertEqual(lines.count, 1)
        let response = try parseJSONObject(try XCTUnwrap(lines.first))
        XCTAssertEqual(response["id"] as? Int, 1)
        XCTAssertEqual(try toolErrorText(response), MCPStdioProxy.connectionClosedMessage)
    }

    func testProxyWithoutServerMirrorsDispatcherValidation() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let missingSocket = (base as NSString).appendingPathComponent("missing.sock")

        let input = [
            "not json",
            "[]",
            "{\"jsonrpc\":\"1.0\",\"id\":9,\"method\":\"ping\"}",
            "{\"jsonrpc\":\"2.0\",\"method\":\"\"}",
            "{\"jsonrpc\":\"2.0\",\"id\":\"n1\",\"method\":\"notifications/initialized\"}",
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",
            "{\"jsonrpc\":\"2.0\",\"id\":true,\"method\":\"ping\"}",
            "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}"
        ].joined(separator: "\n") + "\n"

        let result = try runProxyWithInput(input, socketPath: missingSocket)
        XCTAssertEqual(result.code, 0)
        let lines = outputLines(result.output)
        XCTAssertEqual(lines.count, 7)

        let parseError = try parseJSONObject(lines[0])
        XCTAssertTrue(parseError["id"] is NSNull)
        XCTAssertEqual((parseError["error"] as? [String: Any])?["code"] as? Int, -32700)

        let nonObject = try parseJSONObject(lines[1])
        XCTAssertTrue(nonObject["id"] is NSNull)
        XCTAssertEqual((nonObject["error"] as? [String: Any])?["code"] as? Int, -32600)

        let malformedWithID = try parseJSONObject(lines[2])
        XCTAssertEqual(malformedWithID["id"] as? Int, 9)
        XCTAssertEqual((malformedWithID["error"] as? [String: Any])?["code"] as? Int, -32600)

        let malformedWithoutID = try parseJSONObject(lines[3])
        XCTAssertTrue(malformedWithoutID["id"] is NSNull)
        XCTAssertEqual((malformedWithoutID["error"] as? [String: Any])?["code"] as? Int, -32600)

        let notificationWithID = try parseJSONObject(lines[4])
        XCTAssertEqual(notificationWithID["id"] as? String, "n1")
        let notificationError = try XCTUnwrap(notificationWithID["error"] as? [String: Any])
        XCTAssertEqual(notificationError["code"] as? Int, -32600)
        XCTAssertEqual(notificationError["message"] as? String, "Notification methods must not include an id.")

        let invalidID = try parseJSONObject(lines[5])
        XCTAssertTrue(invalidID["id"] is NSNull)
        XCTAssertEqual((invalidID["error"] as? [String: Any])?["code"] as? Int, -32600)

        let ping = try parseJSONObject(lines[6])
        XCTAssertEqual(ping["id"] as? Int, 7)
        XCTAssertNil(ping["error"])
        let pingResult = try XCTUnwrap(ping["result"] as? [String: Any])
        XCTAssertTrue(pingResult.isEmpty)
    }

    func testProxyReturnsNonZeroOnInputReadError() {
        let code = MCPStdioProxy.run(
            socketPath: "/tmp/adp-mcp-unused-input-test.sock",
            inputFD: -1,
            outputFD: -1
        )
        XCTAssertNotEqual(code, 0)
    }

    func testProxyInitializeLocalValidationAndVersion() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let missingSocket = (base as NSString).appendingPathComponent("missing.sock")

        let input = [
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\"}}",
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2099-01-01\"}}",
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"initialize\",\"params\":{\"protocolVersion\":2025}}",
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"initialize\",\"params\":\"not-an-object\"}",
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"initialize\"}"
        ].joined(separator: "\n") + "\n"

        let result = try runProxyWithInput(input, socketPath: missingSocket)
        XCTAssertEqual(result.code, 0)
        let lines = outputLines(result.output)
        XCTAssertEqual(lines.count, 5)

        let supported = try parseJSONObject(lines[0])
        let supportedResult = try XCTUnwrap(supported["result"] as? [String: Any])
        XCTAssertEqual(supportedResult["protocolVersion"] as? String, "2024-11-05")
        XCTAssertTrue((supportedResult["instructions"] as? String)?.isEmpty == false)
        let capabilities = try XCTUnwrap(supportedResult["capabilities"] as? [String: Any])
        let toolsCapability = try XCTUnwrap(capabilities["tools"] as? [String: Any])
        XCTAssertEqual(toolsCapability["listChanged"] as? Bool, false)
        let serverInfo = try XCTUnwrap(supportedResult["serverInfo"] as? [String: Any])
        XCTAssertEqual(serverInfo["name"] as? String, "adp-master")
        XCTAssertEqual(serverInfo["title"] as? String, "ADP Master")
        XCTAssertEqual(serverInfo["version"] as? String, MCPAppInfo.version)

        let fallback = try parseJSONObject(lines[1])
        let fallbackResult = try XCTUnwrap(fallback["result"] as? [String: Any])
        XCTAssertEqual(fallbackResult["protocolVersion"] as? String, "2025-06-18")

        let badVersion = try parseJSONObject(lines[2])
        XCTAssertEqual(badVersion["id"] as? Int, 3)
        let badVersionError = try XCTUnwrap(badVersion["error"] as? [String: Any])
        XCTAssertEqual(badVersionError["code"] as? Int, -32602)
        XCTAssertEqual(badVersionError["message"] as? String, "Invalid params: protocolVersion must be a string.")

        let badParams = try parseJSONObject(lines[3])
        XCTAssertEqual(badParams["id"] as? Int, 4)
        let badParamsError = try XCTUnwrap(badParams["error"] as? [String: Any])
        XCTAssertEqual(badParamsError["code"] as? Int, -32602)
        XCTAssertEqual(badParamsError["message"] as? String, "Invalid params: expected an object.")

        let noParams = try parseJSONObject(lines[4])
        let noParamsResult = try XCTUnwrap(noParams["result"] as? [String: Any])
        XCTAssertEqual(noParamsResult["protocolVersion"] as? String, "2025-06-18")
    }

    func testProxyUnknownMethodReturnsMethodNotFoundLocally() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let missingSocket = (base as NSString).appendingPathComponent("missing.sock")

        let input = [
            "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"resources/list\"}",
            "{\"jsonrpc\":\"2.0\",\"method\":\"resources/list\"}"
        ].joined(separator: "\n") + "\n"
        let result = try runProxyWithInput(input, socketPath: missingSocket)
        XCTAssertEqual(result.code, 0)
        let lines = outputLines(result.output)
        XCTAssertEqual(lines.count, 1)
        let response = try parseJSONObject(try XCTUnwrap(lines.first))
        XCTAssertEqual(response["id"] as? Int, 8)
        let error = try XCTUnwrap(response["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32601)
        XCTAssertEqual(error["message"] as? String, "Method not found")
    }

    @MainActor
    func testProxyToolsListMatchesDispatcherToolsList() async throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let missingSocket = (base as NSString).appendingPathComponent("missing.sock")

        let dispatcher = MCPDispatcher(backend: MinimalMCPBackend())
        let request = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}".utf8)
        let appResponseData = await dispatcher.handle(line: request)
        let appResponseJSON = try XCTUnwrap(appResponseData)
        let appResponse = try parseJSONObject(String(decoding: appResponseJSON, as: UTF8.self))
        let appResult = try XCTUnwrap(appResponse["result"] as? [String: Any])

        let proxyResult = try runProxyWithInput(
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}\n",
            socketPath: missingSocket
        )
        XCTAssertEqual(proxyResult.code, 0)
        let lines = outputLines(proxyResult.output)
        XCTAssertEqual(lines.count, 1)
        let proxyResponse = try parseJSONObject(try XCTUnwrap(lines.first))
        let proxyToolsResult = try XCTUnwrap(proxyResponse["result"] as? [String: Any])

        XCTAssertEqual(try normalizedJSONData(proxyToolsResult), try normalizedJSONData(appResult))
        let tools = try XCTUnwrap(proxyToolsResult["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, [
            "get_status",
            "refresh",
            "punch",
            "get_settings",
            "update_settings",
            "schedule_lunch_reminder",
            "cancel_lunch_reminder"
        ])
    }

    func testProxyConnectFailureReturnsUnavailableToolError() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let missingSocket = (base as NSString).appendingPathComponent("missing.sock")

        let result = try runProxyWithInput(
            "{\"jsonrpc\":\"2.0\",\"id\":42,\"method\":\"tools/call\",\"params\":{\"name\":\"get_status\",\"arguments\":{}}}\n",
            socketPath: missingSocket
        )
        XCTAssertEqual(result.code, 0)
        let lines = outputLines(result.output)
        XCTAssertEqual(lines.count, 1)
        let response = try parseJSONObject(try XCTUnwrap(lines.first))
        XCTAssertEqual(response["id"] as? Int, 42)
        XCTAssertEqual(try toolErrorText(response), MCPStdioProxy.unavailableMessage)
    }

    func testProxyReadTimeoutReturnsTimeoutToolError() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("hanging.sock")
        let accepted = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let serverDone = DispatchSemaphore(value: 0)
        try startHangingServer(path: socketPath, accepted: accepted, release: release, done: serverDone)

        let request = "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"punch\",\"arguments\":{}}}\n"
        let result = try runProxyWithInput(
            request,
            socketPath: socketPath,
            readTimeoutMilliseconds: 150
        )
        release.signal()
        XCTAssertEqual(accepted.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(serverDone.wait(timeout: .now() + 3), .success)

        XCTAssertEqual(result.code, 0)
        let lines = outputLines(result.output)
        XCTAssertEqual(lines.count, 1)
        let response = try parseJSONObject(try XCTUnwrap(lines.first))
        XCTAssertEqual(response["id"] as? Int, 9)
        XCTAssertEqual(try toolErrorText(response), MCPStdioProxy.timeoutMessage)
    }

    func testProxyNotificationsDoNotConnectOrExecute() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")
        let calls = Counter()
        let server = MCPControlServer(socketPath: socketPath) { _ in
            calls.increment()
            return Data("{}".utf8)
        }
        defer { server.stop() }
        try server.start()

        let input = [
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",
            "{\"jsonrpc\":\"2.0\",\"method\":\"tools/call\",\"params\":{\"name\":\"punch\"}}",
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}"
        ].joined(separator: "\n") + "\n"

        let result = try runProxyWithInput(input, socketPath: socketPath)
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(result.output.isEmpty)
        XCTAssertEqual(calls.value, 0)
    }

    func testProxyEOFWithoutResponseReturnsClosedToolError() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("raw.sock")
        let listenerDone = DispatchSemaphore(value: 0)
        try startRawServer(path: socketPath, response: Data(), done: listenerDone)

        let result = try runProxyWithInput(
            "{\"jsonrpc\":\"2.0\",\"id\":\"eof\",\"method\":\"tools/call\",\"params\":{\"name\":\"get_status\"}}\n",
            socketPath: socketPath
        )
        XCTAssertEqual(listenerDone.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(result.code, 0)
        let lines = outputLines(result.output)
        XCTAssertEqual(lines.count, 1)
        let response = try parseJSONObject(try XCTUnwrap(lines.first))
        XCTAssertEqual(response["id"] as? String, "eof")
        XCTAssertEqual(try toolErrorText(response), MCPStdioProxy.connectionClosedMessage)
    }

    func testProxyOversizedResponseReturnsClosedToolError() throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("large.sock")
        let listenerDone = DispatchSemaphore(value: 0)
        var oversized = Data(repeating: 0x78, count: MCPTransportLimits.maxLineBytes + 1)
        oversized.append(0x0A)
        try startRawServer(path: socketPath, response: oversized, done: listenerDone)

        let result = try runProxyWithInput(
            "{\"jsonrpc\":\"2.0\",\"id\":\"big\",\"method\":\"tools/call\",\"params\":{\"name\":\"get_status\"}}\n",
            socketPath: socketPath
        )
        XCTAssertEqual(listenerDone.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(result.code, 0)
        let lines = outputLines(result.output)
        XCTAssertEqual(lines.count, 1)
        let response = try parseJSONObject(try XCTUnwrap(lines.first))
        XCTAssertEqual(response["id"] as? String, "big")
        XCTAssertEqual(try toolErrorText(response), MCPStdioProxy.connectionClosedMessage)
    }

    @MainActor
    func testEndToEndProxyStartsWithoutServerThenRetriesToolsCallAfterServerStart() async throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let socketPath = (base as NSString).appendingPathComponent("mcp.sock")

        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let inputWrite = inputPipe.fileHandleForWriting
        let inputRead = inputPipe.fileHandleForReading
        let outputRead = outputPipe.fileHandleForReading
        let outputWrite = outputPipe.fileHandleForWriting
        defer {
            try? inputWrite.close()
            try? inputRead.close()
            try? outputWrite.close()
            try? outputRead.close()
        }

        let run = runProxyInBackground(
            socketPath: socketPath,
            inputFD: inputRead.fileDescriptor,
            outputFD: outputWrite.fileDescriptor
        )
        let reader = PipeLineReader(fd: outputRead.fileDescriptor)

        let stageOne = [
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\"}}",
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}",
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"get_status\",\"arguments\":{}}}"
        ].joined(separator: "\n") + "\n"
        try inputWrite.write(contentsOf: Data(stageOne.utf8))

        let initialize = try parseJSONObject(try reader.readLine())
        XCTAssertEqual(initialize["id"] as? Int, 1)
        let initResult = try XCTUnwrap(initialize["result"] as? [String: Any])
        XCTAssertEqual(initResult["protocolVersion"] as? String, "2025-06-18")
        let serverInfo = try XCTUnwrap(initResult["serverInfo"] as? [String: Any])
        XCTAssertEqual(serverInfo["name"] as? String, "adp-master")
        XCTAssertEqual(serverInfo["version"] as? String, MCPAppInfo.version)

        let toolsList = try parseJSONObject(try reader.readLine())
        XCTAssertEqual(toolsList["id"] as? Int, 2)
        let toolsResult = try XCTUnwrap(toolsList["result"] as? [String: Any])
        let tools = try XCTUnwrap(toolsResult["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, [
            "get_status",
            "refresh",
            "punch",
            "get_settings",
            "update_settings",
            "schedule_lunch_reminder",
            "cancel_lunch_reminder"
        ])
        XCTAssertEqual(
            try normalizedJSONData(toolsResult),
            try normalizedJSONData(MCPStaticProtocol.toolsListResult())
        )

        let failure = try parseJSONObject(try reader.readLine())
        XCTAssertEqual(failure["id"] as? Int, 3)
        XCTAssertEqual(try toolErrorText(failure), MCPStdioProxy.unavailableMessage)

        // Start the app socket after the proxy answered static methods and failed one tools/call.
        let backend = MinimalMCPBackend()
        let dispatcher = MCPDispatcher(backend: backend)
        let server = MCPControlServer(socketPath: socketPath) { line in
            await dispatcher.handle(line: line)
        }
        try server.start()
        defer { server.stop() }

        let stageTwo = [
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"get_status\",\"arguments\":{}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ping\"}"
        ].joined(separator: "\n") + "\n"
        try inputWrite.write(contentsOf: Data(stageTwo.utf8))
        try inputWrite.close()

        let waitResult = await withCheckedContinuation { (continuation: CheckedContinuation<DispatchTimeoutResult, Never>) in
            DispatchQueue.global().async {
                continuation.resume(returning: run.done.wait(timeout: .now() + 5))
            }
        }
        guard waitResult == .success else {
            XCTFail("Proxy did not finish")
            return
        }
        XCTAssertEqual(run.code.value, 0)

        let status = try parseJSONObject(try reader.readLine())
        XCTAssertEqual(status["id"] as? Int, 4)
        XCTAssertNil(status["error"])
        let statusResult = try XCTUnwrap(status["result"] as? [String: Any])
        XCTAssertEqual(statusResult["isError"] as? Bool, false)
        let structured = try XCTUnwrap(statusResult["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["session"] as? String, "valid")
        XCTAssertEqual(structured["valid"] as? Bool, true)

        let ping = try parseJSONObject(try reader.readLine())
        XCTAssertEqual(ping["id"] as? Int, 5)
        let pingResult = try XCTUnwrap(ping["result"] as? [String: Any])
        XCTAssertTrue(pingResult.isEmpty)
    }
}
