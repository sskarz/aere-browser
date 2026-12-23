//
//  RemotePortPump.swift
//  Aere Browser
//
//  (Your Machines, step 4, 2026-12-23) One connection's bytes, between a socket of this Mac and the line to the other one
//  (RemotePort.swift). The same on both Macs: here the socket is the page's, there it is the server's.
//

import AereAgentKit
import Foundation
import Network

@MainActor
final class RemotePortPump {
    /// For the other Mac.
    var onSay: ((RemotePortMessage) -> Void)?
    /// Once, when both directions are done or it broke. `problem`: why nothing came from the other Mac at all.
    var onEnd: ((RemotePortProblem?) -> Void)?

    private let connection: NWConnection
    /// It is made to a server here, which may not be there.
    private let isOutgoing: Bool
    private var flow = RemotePortFlow()
    var underWay: Int { flow.underWay }
    /// False while the streams of this line together have enough under way. `read()` once that is over.
    var lineHasRoom: () -> Bool = { true }
    private var isReady = false
    private var isReading = false
    private var saidShut = false
    private var heardShut = false
    private(set) var isOver = false
    /// Something of the other Mac's reached the socket.
    private(set) var hasDelivered = false

    init(_ connection: NWConnection, isOutgoing: Bool) {
        self.connection = connection
        self.isOutgoing = isOutgoing
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, !self.isOver else { return }
                switch state {
                case .ready:
                    self.isReady = true
                    self.read()
                // Nobody listens there; the system would go on trying.
                case .waiting, .failed: self.fail(self.isReady || !self.isOutgoing ? .lost : .nothingThere)
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    func read() {
        guard isReady, !isReading, !saidShut, !isOver, flow.hasRoom,
              // Each may always have a little, or two videos nobody plays would hold up everything else.
              flow.underWay < RemotePort.maxPiece || lineHasRoom() else { return }
        isReading = true
        connection.receive(minimumIncompleteLength: 1, maximumLength: RemotePort.maxPiece) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !self.isOver else { return }
                self.isReading = false
                if let data, !data.isEmpty {
                    self.flow.sent(data.count)
                    self.onSay?(.bytes(data))
                }
                if error != nil { return self.fail(.lost) }
                guard isComplete else { return self.read() }
                self.saidShut = true
                self.onSay?(.shut(problem: nil))
                self.endIfDone()
            }
        }
    }

    /// What the other Mac says about this stream.
    func hear(_ message: RemotePortMessage) {
        guard !isOver else { return }
        switch message {
        case .open: break
        case .took(let count):
            flow.took(count)
            read()
        case .bytes(let data):
            guard !heardShut, !data.isEmpty else { return }
            hasDelivered = true
            let count = data.count
            connection.send(content: data, completion: .contentProcessed { [weak self] error in
                MainActor.assumeIsolated {
                    guard let self, !self.isOver else { return }
                    if error == nil { self.onSay?(.took(count)) } else { self.fail(.lost) }
                }
            })
        case .shut(let problem?): end(problem)
        case .shut(nil):
            guard !heardShut else { return }
            heardShut = true
            // After everything before it.
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                MainActor.assumeIsolated { self?.endIfDone() }
            })
        }
    }

    private func endIfDone() {
        guard saidShut, heardShut else { return }
        end(nil)
    }

    private func fail(_ problem: RemotePortProblem) {
        guard !isOver else { return }
        onSay?(.shut(problem: problem))
        end(problem)
    }

    /// `problem` with nothing delivered yet leaves the socket open: `onEnd` may still answer on it.
    func end(_ problem: RemotePortProblem?) {
        guard !isOver else { return }
        isOver = true
        connection.stateUpdateHandler = nil
        if isOutgoing || problem == nil || hasDelivered { connection.cancel() }
        let done = onEnd
        onSay = nil
        onEnd = nil
        done?(problem)
    }
}
