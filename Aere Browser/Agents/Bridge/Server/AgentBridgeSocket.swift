//
//  AgentBridgeSocket.swift
//  Aere Browser
//
//  (M18 Phase 3, socket-mcp) The bridge's Unix socket: the listening socket and one connection per `aere` helper.
//  BSD sockets on private serial queues, never the main actor: the listener is one `DispatchSource` read source (no
//  timers, no polling), every accepted connection is checked (`AgentBridgePeerCheck`) before a byte is read, and
//  frames are newline-delimited UTF-8 JSON of at most 8 MiB. Lines reach the main actor in order through
//  `DispatchQueue.main.async`.
//

import Darwin
import Foundation

/// Limits of the wire (docs/features/m18-agent-bridge.md).
nonisolated enum AgentBridgeLimits {
    /// A longer line is a protocol error and closes the connection.
    static let maxLineBytes = 8 * 1024 * 1024
    /// More live connections are refused with an error line. (2026-12-29) Every agent that runs holds one, and there is no limit
    /// on those, so this only stops a program that connects without end. Tests lower it.
    nonisolated(unsafe) static var maxConnections = 512
    /// Connections that may wait to be accepted (macOS caps it at `kern.ipc.somaxconn`, 128).
    static let backlog: Int32 = 128
    static let readChunk = 64 * 1024
}

/// A socket error with the failing call and errno.
nonisolated struct AgentBridgeSocketError: Error, CustomStringConvertible {
    var call: String
    var code: Int32
    var description: String { "\(call) failed: \(String(cString: strerror(code))) (\(code))" }
}

/// One line-framed connection. Reads on `readQueue` (a read source), writes on `writeQueue` (blocking writes with a
/// 30 s send timeout); the descriptor is closed on `writeQueue` after every queued write.
nonisolated final class AgentBridgeConnection: @unchecked Sendable {
    /// `inputEnded`: the helper's end-of-input line came (its stdin closed, it half-closes next); the read side then
    /// ends without closing the connection, so answers still go out (#1663).
    enum Event { case line(Data), oversize, inputEnded, closed }

    /// The helper's end-of-input line (exact bytes).
    static let endOfInputLine = Data(#"{"aere":"endOfInput"}"#.utf8)

    let id = UUID()
    private let fd: Int32
    private let readQueue = DispatchQueue(label: "aere.agentBridge.read")
    private let writeQueue = DispatchQueue(label: "aere.agentBridge.write")
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var scanned = 0
    /// Set after an oversize line: later bytes are dropped (the main actor answers and closes).
    private var stopsReading = false
    private var isClosed = false
    private var descriptorClosed = false
    /// After the end-of-input line (read queue only): later lines are dropped and end of file doesn't close.
    private var inputEnded = false
    /// The read source was cancelled at end of file after end of input: the descriptor stays open until `close`.
    private var readEnded = false
    /// (`handOver`) What takes the socket once nothing here reads it any more.
    private var heir: (line: Data, take: @Sendable (Int32) -> Void)?
    /// Until then it stays, whoever else has let go of it.
    private var itself: AgentBridgeConnection?
    /// Gets every event on the main actor, in order (set before `start`).
    private let deliver: @Sendable (Event) -> Void

    init(fd: Int32, deliver: @escaping @Sendable (Event) -> Void) {
        self.fd = fd
        self.deliver = deliver
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: readQueue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { [fd, writeQueue, weak self] in
            writeQueue.async {
                guard let self else { Darwin.close(fd); return }
                self.lock.lock()
                // Read side ended after end of input: the connection still writes; `close` closes the descriptor.
                if self.readEnded, !self.isClosed { self.lock.unlock(); return }
                let already = self.descriptorClosed
                self.descriptorClosed = true
                let heir = self.heir
                self.heir = nil
                self.itself = nil
                self.lock.unlock()
                if let heir, !already {
                    // Its own descriptor, so that nothing left here can close it.
                    let own = fcntl(fd, F_DUPFD_CLOEXEC, 0)
                    let line = heir.line + Data([0x0A])
                    if own >= 0 { _ = line.withUnsafeBytes { Darwin.write(own, $0.baseAddress, $0.count) } }
                    heir.take(own)
                }
                if !already { Darwin.close(fd) }
            }
        }
        lock.lock()
        self.source = source
        lock.unlock()
        source.resume()
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: AgentBridgeLimits.readChunk)
        let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, AgentBridgeLimits.readChunk) }
        if count <= 0 {
            if count < 0, errno == EINTR || errno == EAGAIN { return }
            if count == 0, inputEnded {
                lock.lock()
                readEnded = true
                let source = self.source
                lock.unlock()
                source?.cancel()
                return
            }
            close(graceful: false)
            return
        }
        if stopsReading || inputEnded { return }
        buffer.append(contentsOf: chunk[0..<count])
        while let newline = buffer[(buffer.startIndex + scanned)...].firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            scanned = 0
            guard line.count <= AgentBridgeLimits.maxLineBytes else { return tooLong() }
            if line == Self.endOfInputLine {
                inputEnded = true
                buffer.removeAll()
                scanned = 0
                emit(.inputEnded)
                return
            }
            if !line.isEmpty, !(line.count == 1 && line.first == 0x0D) { emit(.line(line)) }
        }
        scanned = buffer.count
        if buffer.count > AgentBridgeLimits.maxLineBytes { tooLong() }
    }

    private func tooLong() {
        buffer.removeAll()
        scanned = 0
        stopsReading = true
        emit(.oversize)
    }

    private func emit(_ event: Event) {
        lock.lock()
        let closed = isClosed
        lock.unlock()
        if closed, case .line = event { return }
        deliver(event)
    }

    /// Queues `line` (a newline is added).
    func send(_ line: Data) {
        send(encoding: { line })
    }

    /// (Perf) Queues a line that `make` builds on the write queue, in order with every other send and `close`: a large
    /// answer (a screenshot's base64, a resource of several MB) is encoded off the main actor.
    func send(encoding make: @escaping @Sendable () -> Data) {
        writeQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let gone = self.descriptorClosed
            self.lock.unlock()
            guard !gone else { return }
            var data = make()
            data.append(0x0A)
            data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(self.fd, raw.baseAddress! + offset, raw.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        // A half-written line would corrupt the framing of the next one (a stalled reader hit the send
                        // timeout): end the connection, the read side then sees end of file and closes.
                        shutdown(self.fd, SHUT_RDWR)
                        return
                    }
                    offset += written
                }
            }
        }
    }

    /// (Agents on other machines, 2026-12-29) `line` goes out as the last one, and the socket itself is `take`'s from then on, which closes
    /// it. Its other end says nothing before it has read `line`. `take` gets -1 when there is none any more. False: it is closed already.
    /// No `.closed` comes for it.
    func handOver(after line: Data, _ take: @escaping @Sendable (Int32) -> Void) -> Bool {
        lock.lock()
        guard !isClosed, !readEnded, let source else { lock.unlock(); return false }
        isClosed = true
        heir = (line, take)
        itself = self
        lock.unlock()
        source.cancel()
        return true
    }

    /// Ends the connection. `graceful`: queued writes go out first; otherwise both directions are shut at once (a
    /// helper that stopped reading can't hold Aere's writer).
    func close(graceful: Bool) {
        lock.lock()
        guard !isClosed else { lock.unlock(); return }
        isClosed = true
        let source = self.source
        let descriptorGone = descriptorClosed
        let halfClosed = readEnded
        lock.unlock()
        if graceful {
            writeQueue.async { [fd, weak self] in
                guard let self else { return }
                self.lock.lock()
                let gone = self.descriptorClosed
                self.lock.unlock()
                if !gone { shutdown(fd, SHUT_RDWR) }
            }
        } else if !descriptorGone {
            shutdown(fd, SHUT_RDWR)
        }
        if let source, !halfClosed {
            source.cancel()
        } else {
            writeQueue.async { [fd, weak self] in
                guard let self else { Darwin.close(fd); return }
                self.lock.lock()
                let already = self.descriptorClosed
                self.descriptorClosed = true
                self.lock.unlock()
                if !already { Darwin.close(fd) }
            }
        }
        deliver(.closed)
    }
}

/// The listening socket at `path`. The folder is created 0700 (when it is Aere's `Agents` folder), a stale socket file is
/// removed first (only a socket, never another file), the socket file is 0600 and removed again by `stop()`.
nonisolated final class AgentBridgeListener: @unchecked Sendable {
    let path: String
    private let queue = DispatchQueue(label: "aere.agentBridge.listen")
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var inode: ino_t = 0
    private let onAccept: @Sendable (Int32) -> Void

    init(path: String, onAccept: @escaping @Sendable (Int32) -> Void) {
        self.path = path
        self.onAccept = onAccept
    }

    func start() throws {
        let folder = (path as NSString).deletingLastPathComponent
        let manager = FileManager.default
        if !manager.fileExists(atPath: folder) {
            try manager.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        }
        if (folder as NSString).lastPathComponent == "Agents" { chmod(folder, 0o700) }
        var info = stat()
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw AgentBridgeSocketError(call: "stale file check", code: EEXIST) }
            unlink(path)
        }
        let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFD >= 0 else { throw AgentBridgeSocketError(call: "socket", code: errno) }
        // (Security audit 2026-12-12, BR-1) Never inherited by a program Aere starts.
        _ = fcntl(socketFD, F_SETFD, FD_CLOEXEC)
        // Accepted sockets inherit it. Set on them it is too late: macOS refuses it (EINVAL) once the caller has hung up,
        // and the first answer then ended Aere with SIGPIPE (#2351).
        var on: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            Darwin.close(socketFD)
            throw AgentBridgeSocketError(call: "path length", code: ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else {
            let code = errno
            Darwin.close(socketFD)
            throw AgentBridgeSocketError(call: "bind", code: code)
        }
        chmod(path, 0o600)
        if lstat(path, &info) == 0 { inode = info.st_ino }
        guard listen(socketFD, AgentBridgeLimits.backlog) == 0 else {
            let code = errno
            Darwin.close(socketFD)
            unlink(path)
            throw AgentBridgeSocketError(call: "listen", code: code)
        }
        _ = fcntl(socketFD, F_SETFL, fcntl(socketFD, F_GETFL) | O_NONBLOCK)
        fd = socketFD
        let source = DispatchSource.makeReadSource(fileDescriptor: socketFD, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptAll() }
        source.setCancelHandler { Darwin.close(socketFD) }
        self.source = source
        source.resume()
    }

    private func acceptAll() {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { return }  // EAGAIN: nothing more waiting
            // Accepted sockets inherit O_NONBLOCK from the listener on Darwin: connections use blocking I/O.
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            onAccept(client)
        }
    }

    /// Stops listening and removes the socket file (only if it is still the one this listener made).
    func stop() {
        source?.cancel()
        source = nil
        var info = stat()
        if lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFSOCK, info.st_ino == inode { unlink(path) }
    }

    /// Writes one line to a socket that is about to be closed (refusals before a connection object exists).
    static func refuse(_ client: Int32, line: Data) {
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var data = line
        data.append(0x0A)
        _ = data.withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
        shutdown(client, SHUT_RDWR)
        Darwin.close(client)
    }
}
