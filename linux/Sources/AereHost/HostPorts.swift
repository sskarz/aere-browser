//
//  HostPorts.swift
//
//  (Linux host, 2026-12-23) Opening this machine's sites on the person's Mac: a connection to this machine's own loopback address
//  for each one a page there makes (RemotePort.swift, and RemoteHostPorts.swift on a Mac).
//

import AereAgentKit
import Foundation
#if canImport(Musl)
import Musl
#else
import Glibc
#endif

@MainActor
final class HostPorts {
    @MainActor
    private final class Pump {
        let socket: HostSocket
        var flow = RemotePortFlow()
        var saidShut = false
        var heardShut = false
        /// Bytes that came over the line and aren't through yet: told to the Mac as they go.
        init(_ socket: HostSocket) { self.socket = socket }
    }

    private var pumps: [Int: Pump] = [:]
    /// On their way to the server; nil in the end: it wasn't there.
    private var connecting: [Int: [RemotePortMessage]] = [:]
    private let say: (Int, RemotePortMessage) -> Void

    init(say: @escaping (Int, RemotePortMessage) -> Void) { self.say = say }

    func hear(_ message: RemotePortMessage, on stream: Int) {
        if case .open(let port) = message { return open(port, stream) }
        if connecting[stream] != nil {
            connecting[stream]?.append(message)
            return
        }
        guard let pump = pumps[stream] else { return }
        switch message {
        case .open: break
        case .took(let count):
            pump.flow.took(count)
            follow()
        case .bytes(let data): if !pump.heardShut { pump.socket.send(data) }
        case .shut(let problem):
            guard problem == nil else { return end(stream) }
            pump.heardShut = true
            pump.socket.finish()
            endIfDone(stream)
        }
    }

    private func open(_ port: Int, _ stream: Int) {
        guard pumps[stream] == nil, connecting[stream] == nil else { return }
        guard pumps.count + connecting.count < RemotePort.maxStreams, RemotePort.isOpenToOthers(port) else { return say(stream, .shut(problem: .refused)) }
        connecting[stream] = []
        Task { [weak self] in
            let fd = await Self.connect(to: UInt16(port))
            guard let self, let early = self.connecting.removeValue(forKey: stream) else { if fd >= 0 { _ = systemClose(fd) }; return }
            guard fd >= 0 else { return self.say(stream, .shut(problem: .nothingThere)) }
            let pump = Pump(HostSocket(fd))
            self.pumps[stream] = pump
            pump.socket.onBytes = { [weak self, weak pump] data in
                guard let self, let pump else { return }
                pump.flow.sent(data.count)
                self.say(stream, .bytes(data))
                self.follow()
            }
            pump.socket.onSent = { [weak self] count in self?.say(stream, .took(count)) }
            pump.socket.onEnd = { [weak self, weak pump] in
                guard let self, let pump, !pump.saidShut else { return }
                pump.saidShut = true
                self.say(stream, .shut(problem: pump.socket.isClosed ? .lost : nil))
                if pump.socket.isClosed { self.end(stream) } else { self.endIfDone(stream) }
            }
            self.follow()
            for message in early { self.hear(message, on: stream) }
        }
    }

    /// Some servers listen only on ::1, others only on 127.0.0.1. A loopback connection is made or refused at once.
    nonisolated private static func connect(to port: UInt16) async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var four = sockaddr_in()
                four.sin_family = sa_family_t(AF_INET)
                four.sin_port = port.bigEndian
                four.sin_addr.s_addr = inet_addr("127.0.0.1")
                let fd = HostAddress.stream(AF_INET)
                let is4 = fd >= 0 && withUnsafePointer(to: &four) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { systemConnect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
                if is4 { return continuation.resume(returning: fd) }
                if fd >= 0 { _ = systemClose(fd) }
                var six = sockaddr_in6()
                six.sin6_family = sa_family_t(AF_INET6)
                six.sin6_port = port.bigEndian
                six.sin6_addr = in6addr_loopback
                let other = HostAddress.stream(AF_INET6)
                let is6 = other >= 0 && withUnsafePointer(to: &six) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { systemConnect(other, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } } == 0
                if !is6, other >= 0 { _ = systemClose(other) }
                continuation.resume(returning: is6 ? other : -1)
            }
        }
    }

    /// Reads on where there is room: each may always have a little, and all together no more than the line's share.
    private func follow() {
        let all = pumps.values.reduce(0) { $0 + $1.flow.underWay }
        for pump in pumps.values where !pump.saidShut {
            pump.flow.hasRoom && (pump.flow.underWay < RemotePort.maxPiece || all < RemotePort.lineWindow) ? pump.socket.resume() : pump.socket.pause()
        }
    }

    private func endIfDone(_ stream: Int) {
        guard let pump = pumps[stream], pump.saidShut, pump.heardShut else { return }
        pumps[stream] = nil
        pump.socket.closeWhenSent()
        follow()
    }
    private func end(_ stream: Int) {
        pumps.removeValue(forKey: stream)?.socket.close()
        follow()
    }
    func endAll() {
        connecting = [:]
        for pump in pumps.values { pump.socket.close() }
        pumps = [:]
    }
}

nonisolated func systemConnect(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ size: socklen_t) -> Int32 { connect(fd, address, size) }
