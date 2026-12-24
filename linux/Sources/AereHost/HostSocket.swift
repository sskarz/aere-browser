//
//  HostSocket.swift
//
//  (Linux host, 2026-12-23) A connected socket, read and written without blocking anyone: lines on the socket the commands use,
//  plain bytes for a site that runs here (`HostPorts`).
//

import AereAgentKit
import CAereLinux
import Foundation
#if canImport(Musl)
import Musl
#else
import Glibc
#endif

@MainActor
final class HostSocket {
    /// More than this waiting to be written: the other side stopped reading.
    static let maxWaiting = 64 * 1024 * 1024

    var onBytes: ((Data) -> Void)?
    /// The other side is done writing, or the socket broke.
    var onEnd: (() -> Void)?
    /// It is closed, whoever did that: said once, and always.
    var onClose: (() -> Void)?
    /// So many bytes of what was sent are through.
    var onSent: ((Int) -> Void)?

    private let fd: Int32
    private let reader: any DispatchSourceRead
    private let writer: any DispatchSourceWrite
    private var isReading = false
    private var isWriting = false
    private var waiting: [Data] = []
    private var waitingBytes = 0
    private var shutsAfter = false
    private var closesAfter = false
    private var hasEnded = false
    private(set) var isClosed = false
    /// Until it is closed it lives without an owner: the last words go out after everyone let go of it.
    private var itself: HostSocket?

    init(_ fd: Int32) {
        self.fd = fd
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        writer = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
        // The number may only be used again once both are done with it.
        let both = DispatchGroup()
        both.enter()
        both.enter()
        reader.setCancelHandler { both.leave() }
        writer.setCancelHandler { both.leave() }
        both.notify(queue: .main) { _ = systemClose(fd) }
        reader.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.read() } }
        writer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.write() } }
        itself = self
    }

    func resume() {
        guard !isReading, !isClosed, !hasEnded else { return }
        isReading = true
        reader.resume()
    }
    func pause() {
        guard isReading, !isClosed, !hasEnded else { return }
        isReading = false
        reader.suspend()
    }

    private func read() {
        guard isReading, !isClosed else { return }
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let count = systemRead(fd, &chunk, chunk.count)
        if count > 0 { onBytes?(Data(chunk[0..<count])); return }
        if count < 0, [EAGAIN, EINTR].contains(errno) { return }
        // Nothing more comes: without this the source would fire for ever.
        pause()
        hasEnded = true
        onEnd?()
    }

    func send(_ data: Data) {
        guard !isClosed, !closesAfter, !data.isEmpty else { return }
        waiting.append(data)
        waitingBytes += data.count
        if waitingBytes > Self.maxWaiting { return close() }
        wantToWrite()
    }
    private func wantToWrite() {
        guard !isWriting, !isClosed else { return }
        isWriting = true
        writer.resume()
    }

    private func write() {
        guard isWriting, !isClosed else { return }
        while let first = waiting.first {
            let count = first.withUnsafeBytes { systemWrite(fd, $0.baseAddress!, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN { return }
                waiting = []
                // The reader finds out too; one that is paused wouldn't.
                let end = onEnd
                close()
                end?()
                return
            }
            waitingBytes -= count
            if count == first.count { waiting.removeFirst() } else { waiting[0] = Data(first.dropFirst(count)) }
            onSent?(count)
            guard !isClosed else { return }
        }
        isWriting = false
        writer.suspend()
        if closesAfter { close() } else if shutsAfter { shutdown(fd, Int32(SHUT_WR)) }
    }

    /// Nothing more goes out after what waits.
    func finish() {
        shutsAfter = true
        if waiting.isEmpty { shutdown(fd, Int32(SHUT_WR)) }
    }
    func closeWhenSent() {
        closesAfter = true
        if waiting.isEmpty { close() }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        defer { itself = nil }
        onBytes = nil
        onSent = nil
        reader.cancel()
        writer.cancel()
        // A source that is suspended never gets to its cancel handler.
        if !isReading { reader.resume() }
        if !isWriting { writer.resume() }
        let closed = onClose
        onClose = nil
        onEnd = nil
        closed?()
    }
}

nonisolated func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int { read(fd, buffer, count) }
nonisolated func systemWrite(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int { write(fd, buffer, count) }
nonisolated func systemClose(_ fd: Int32) -> Int32 { close(fd) }

nonisolated enum HostAddress {
    /// Runs `body` with `path` as an address of a Unix socket. Nil: the path is too long.
    static func unix<R>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }

    static func stream(_ family: Int32) -> Int32 {
        #if canImport(Musl)
        let fd = socket(family, SOCK_STREAM, 0)
        #else
        let fd = socket(family, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        if fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return fd
    }
}
