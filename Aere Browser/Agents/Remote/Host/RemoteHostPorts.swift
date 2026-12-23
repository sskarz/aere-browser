//
//  RemoteHostPorts.swift
//  Aere Browser
//
//  (Your Machines, step 4, 2026-12-23) The home Mac's side of opening its sites on another Mac: a connection to this Mac's own
//  loopback address for each one a page there makes. Never to another machine, never to a port of the system's.
//

import AereAgentKit
import Foundation
import Network

@MainActor
final class RemoteHostPorts {
    private var pumps: [Int: RemotePortPump] = [:]
    private let say: (Int, RemotePortMessage) -> Void

    init(say: @escaping (Int, RemotePortMessage) -> Void) { self.say = say }

    var count: Int { pumps.count }

    func hear(_ message: RemotePortMessage, on stream: Int) {
        guard case .open(let port) = message else {
            pumps[stream]?.hear(message)
            if case .took = message { readOn() }
            return
        }
        guard pumps[stream] == nil else { return }
        guard pumps.count < RemotePort.maxStreams, RemotePort.isOpenToOthers(port), let number = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return say(stream, .shut(problem: .refused))
        }
        let parameters = NWParameters.tcp
        parameters.preferNoProxies = true
        // By name: some servers listen only on ::1, others only on 127.0.0.1.
        let pump = RemotePortPump(NWConnection(host: "localhost", port: number, using: parameters), isOutgoing: true)
        pumps[stream] = pump
        pump.onSay = { [weak self] message in self?.say(stream, message) }
        pump.lineHasRoom = { [weak self] in self.map { $0.pumps.values.reduce(0) { $0 + $1.underWay } < RemotePort.lineWindow } ?? false }
        pump.onEnd = { [weak self] _ in
            self?.pumps[stream] = nil
            self?.readOn()
        }
        pump.start()
    }

    /// The ones that waited for room on the line.
    private func readOn() { for pump in pumps.values { pump.read() } }

    func endAll() {
        let all = pumps.values
        pumps = [:]
        for pump in all {
            pump.onSay = nil
            pump.end(nil)
        }
    }
}
