//
//  RemoteBytesPump.swift
//  AereAgentKit
//
//  (Agents on other machines, 2026-12-29) Carries what comes and goes on a socket of this machine over a stream to another one
//  (RemoteBytes.swift). It reads no more than the other side takes, so a slow line slows the program down instead of filling memory; and
//  each direction ends by itself, as `ssh` and what runs through it need.
//

import Dispatch
import Foundation

@MainActor
public final class RemoteBytesPump {
    /// Once: both directions are done, or it broke. The socket is closed by then or soon.
    public var onEnd: ((RemoteBytesProblem?) -> Void)?
    private let end: RemoteBytesEnd
    private let io: DispatchIO
    private var isReading = false, hasRead = false, isOver = false
    /// Pieces the socket hasn't taken yet, and that no more come.
    private var writing = 0, isLast = false

    /// Takes `socket`, and closes it.
    public init(_ socket: Int32, _ end: RemoteBytesEnd) {
        self.end = end
#if canImport(Darwin)
        // A write to a program that is gone is an error, not the end of Aere.
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
#endif
        io = DispatchIO(type: .stream, fileDescriptor: socket, queue: .main) { _ in close(socket) }
        io.setLimit(lowWater: 1)
        self.socket = socket
    }
    private let socket: Int32

    /// `first`: what came over the stream before.
    public func start(first: [(data: Data, through: () -> Void)] = []) {
        end.onBytes = { [weak self] in self?.write($0, $1) }
        end.onRoom = { [weak self] in self?.read() }
        end.onFinish = { [weak self] in self?.finishWriting() }
        end.onEnd = { [weak self] in self?.over($0) }
        for piece in first { write(piece.data, piece.through) }
        if end.isOver { return over(.lost) }
        read()
    }

    /// Over at once, on both sides.
    public func stop() {
        guard !isOver else { return }
        end.end()
        over(.lost)
    }

    private func read() {
        guard !isReading, !hasRead, !isOver, end.hasRoom else { return }
        isReading = true
        io.read(offset: 0, length: RemoteBytes.maxPiece, queue: .main) { [weak self] done, data, error in
            MainActor.assumeIsolated {
                guard let self, !self.isOver else { return }
                let data = data.map { Data($0) } ?? Data()
                if !data.isEmpty { self.end.send(data) }
                guard done else { return }
                self.isReading = false
                if error != 0 || data.isEmpty {
                    // A program that is gone has said all it had to say.
                    self.hasRead = true
                    self.end.finish()
                } else {
                    self.read()
                }
            }
        }
    }

    private func write(_ data: Data, _ through: @escaping () -> Void) {
        guard !isOver else { return }
        writing += 1
        io.write(offset: 0, data: data.withUnsafeBytes { DispatchData(bytes: $0) }, queue: .main) { [weak self] done, _, error in
            MainActor.assumeIsolated {
                guard let self, done, !self.isOver else { return }
                self.writing -= 1
                // What it can't take any more is lost, but what it said still goes over.
                if error == 0 || error == EPIPE || error == ECONNRESET { through() } else { return self.stop() }
                self.shutWhenWritten()
            }
        }
    }

    /// After everything before it.
    private func finishWriting() {
        isLast = true
        shutWhenWritten()
    }

    /// (No barrier of `io`: it would wait for the read too, which a program that waits for this never ends.)
    private func shutWhenWritten() {
        guard isLast, writing == 0, !isOver else { return }
        shutdown(socket, Int32(SHUT_WR))
    }

    private func over(_ problem: RemoteBytesProblem?) {
        guard !isOver else { return }
        isOver = true
        io.close(flags: problem == nil ? [] : .stop)
        let told = onEnd
        onEnd = nil
        told?(problem)
    }
}
