//
//  AgentLoopbackReceiver.swift
//  AereAgentKit
//
//  (M18 Phase 4) The redirect target of a browser sign-in: a listener bound to 127.0.0.1 only that takes ONE valid
//  callback (`GET <path>?code=…&state=…`), answers with a tiny page and stops listening. A request with the wrong
//  state or path is refused and does not end the wait; a second callback finds nothing listening. Times out.
//

import Foundation
import Network
import os

nonisolated public enum AgentSignInError: Error, Equatable, Sendable {
    case timedOut
    case cancelled
    case denied(String)
    case couldNotListen
    case badResponse(String)
    case secretInArguments
}

nonisolated public final class AgentLoopbackReceiver: @unchecked Sendable {
    public let path: String
    private let expectedState: String?
    private let issuer: Issuer?
    private let requestedPort: UInt16
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowser.agent-loopback")

    private struct State {
        var listener: NWListener?
        var continuation: CheckedContinuation<String, Error>?
        var outcome: Result<String, Error>?
        var finished = false
        var connections: [ObjectIdentifier: NWConnection] = [:]
        /// Accept order (oldest first), to drop the oldest idle connection when the cap is reached.
        var order: [ObjectIdentifier] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// (Project sign-in, 2026-12-22) Who the answer has to be from (`iss`, RFC 9207), for a sign-in at a service a tool named: an
    /// answer of another one isn't taken for it. `isAlwaysSaid`: the service says it always sends `iss`.
    public struct Issuer: Sendable {
        var name: String
        var isAlwaysSaid: Bool

        public init(name: String, isAlwaysSaid: Bool) {
            self.name = name
            self.isAlwaysSaid = isAlwaysSaid
        }
    }

    /// `port` 0 = any free port. `expectedState`: nil when the provider returns none (the path is then the secret).
    public init(path: String, expectedState: String?, port: UInt16 = 0, timeout: TimeInterval = 300,
                issuer: Issuer? = nil) {
        self.path = path.hasPrefix("/") ? path : "/" + path
        self.expectedState = expectedState
        self.issuer = issuer
        requestedPort = port
        self.timeout = timeout
    }

    /// Starts listening on 127.0.0.1; returns the port. The timeout starts now.
    public func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let port = requestedPort == 0 ? NWEndpoint.Port.any : (NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        // Only the HOST is pinned: with a port in the endpoint as well, NWListener(on: <fixed port>) throws EINVAL, which made
        // every sign-in on a fixed redirect port (ChatGPT's) fail with `couldNotListen`.
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener: NWListener
        do { listener = try NWListener(using: parameters, on: port) } catch { throw AgentSignInError.couldNotListen }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        let bound: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            listener.stateUpdateHandler = { newState in
                switch newState {
                case .ready:
                    guard !resumed.withLock({ let was = $0; $0 = true; return was }) else { return }
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed:
                    listener.cancel()
                    guard !resumed.withLock({ let was = $0; $0 = true; return was }) else { return }
                    continuation.resume(throwing: AgentSignInError.couldNotListen)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        guard bound != 0 else { listener.cancel(); throw AgentSignInError.couldNotListen }
        // One listener per receiver, and none after the wait already ended (cancel before start, start twice).
        let accepted = state.withLock { state -> Bool in
            guard !state.finished, state.listener == nil else { return false }
            state.listener = listener
            return true
        }
        guard accepted else { listener.cancel(); throw AgentSignInError.couldNotListen }
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(.failure(AgentSignInError.timedOut)) }
        return bound
    }

    /// Tests: whether a wait is registered and waiting for the callback (or the end).
    public var isWaitingForCode: Bool { state.withLock { $0.continuation != nil } }

    /// The authorization code of the one valid callback, or the error that ended the wait.
    public func waitForCode() async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                let ready: Result<String, Error>? = state.withLock { state in
                    if let outcome = state.outcome { return outcome }
                    // A second concurrent wait would orphan the first one's continuation.
                    if state.continuation != nil { return .failure(AgentSignInError.cancelled) }
                    state.continuation = continuation
                    return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: {
            self.finish(.failure(AgentSignInError.cancelled))
        }
    }

    public func cancel() { finish(.failure(AgentSignInError.cancelled)) }

    private func finish(_ result: Result<String, Error>) {
        let (continuation, listener, connections): (CheckedContinuation<String, Error>?, NWListener?, [NWConnection]) =
            state.withLock { state in
                guard !state.finished else { return (nil, nil, []) }
                state.finished = true
                let continuation = state.continuation
                state.continuation = nil
                // Kept even when a waiter takes it now: a wait asked for later gets the same answer instead of hanging.
                state.outcome = result
                let listener = state.listener
                state.listener = nil
                return (continuation, listener, Array(state.connections.values))
            }
        listener?.cancel()
        // Replies already written finish on their own; this just frees connections that never completed.
        queue.asyncAfter(deadline: .now() + 2) { connections.forEach { $0.cancel() } }
        continuation?.resume(with: result)
    }

    // MARK: - Connections

    /// Idle or slow connections (a local process opening many sockets and sending nothing) are dropped after this long,
    /// and no more than `maxConnections` are held at once (the OLDEST goes when a new one arrives, so a flood of idle
    /// sockets can never keep the real callback out); neither can end or delay the wait for the real callback.
    static let maxConnections = 32
    static let connectionSeconds: TimeInterval = 10

    private func accept(_ connection: NWConnection) {
        var evicted: NWConnection?
        let refused = state.withLock { state -> Bool in
            if state.finished { return true }
            state.order.removeAll { state.connections[$0] == nil }
            if state.connections.count >= Self.maxConnections, let oldest = state.order.first {
                state.order.removeFirst()
                evicted = state.connections.removeValue(forKey: oldest)
            }
            state.connections[ObjectIdentifier(connection)] = connection
            state.order.append(ObjectIdentifier(connection))
            return false
        }
        evicted?.cancel()
        if refused { connection.cancel(); return }
        connection.start(queue: queue)
        let id = ObjectIdentifier(connection)
        queue.asyncAfter(deadline: .now() + Self.connectionSeconds) { [weak self] in
            let stillOpen = self?.state.withLock { $0.connections.removeValue(forKey: id) != nil } ?? false
            if stillOpen { connection.cancel() }
        }
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) ?? buffer.range(of: Data("\n\n".utf8)) {
                self.handle(requestHead: String(decoding: buffer[..<end.lowerBound], as: UTF8.self), on: connection)
            } else if error != nil || isComplete || buffer.count > 16_384 {
                connection.cancel()
            } else {
                self.read(connection, buffer: buffer)
            }
        }
    }

    private func handle(requestHead: String, on connection: NWConnection) {
        let line = requestHead.split(separator: "\r\n", maxSplits: 1, omittingEmptySubsequences: true).first
            ?? requestHead.split(separator: "\n").first ?? ""
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET", let components = URLComponents(string: String(parts[1])) else {
            return reply(connection, status: "400 Bad Request", message: "That request was not understood.")
        }
        guard components.path == path else {
            return reply(connection, status: "404 Not Found", message: "Nothing here.")
        }
        let queryItems = components.queryItems ?? []
        // A repeated code / state / error is ambiguous (which one does the page mean?): refuse it.
        let names = queryItems.map(\.name)
        if Set(names).count != names.count {
            return reply(connection, status: "400 Bad Request", message: "That request was not understood.")
        }
        let items = Dictionary(queryItems.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        if let expectedState, items["state"] != expectedState {
            return reply(connection, status: "400 Bad Request", message: "This sign-in link does not match. Go back to Aere and start again.")
        }
        // The first valid callback wins; anything later is told so (and the listener is gone by then).
        let first = state.withLock { state -> Bool in
            guard !state.finished else { return false }
            return true
        }
        guard first else { return reply(connection, status: "410 Gone", message: "This sign-in already finished.") }
        // (Also before an error is believed. The state was right, so this is the sign-in's one answer.)
        if let issuer, items["iss"].map({ $0 != issuer.name }) ?? issuer.isAlwaysSaid {
            reply(connection, status: "400 Bad Request", message: "This answer is from another sign-in service. Go back to Aere and start again.")
            return finish(.failure(AgentSignInError.badResponse("The answer came from another sign-in service, so Aere didn’t take it. Try again.")))
        }
        if let error = items["error"], !error.isEmpty {
            reply(connection, status: "200 OK", message: "Sign-in was cancelled. You can close this tab.")
            return finish(.failure(AgentSignInError.denied(String(error.prefix(80)))))
        }
        guard let code = items["code"], !code.isEmpty, code.count <= 4096 else {
            return reply(connection, status: "400 Bad Request", message: "No code arrived. Go back to Aere and start again.")
        }
        reply(connection, status: "200 OK", message: "You are signed in. You can close this tab and go back to Aere.")
        finish(.success(code))
    }

    private func reply(_ connection: NWConnection, status: String, message: String) {
        let escaped = message.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        let html = "<!doctype html><meta charset=\"utf-8\"><title>Aere</title>"
            + "<body style=\"font:16px -apple-system,sans-serif;margin:3em auto;max-width:28em\"><p>\(escaped)</p></body>"
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\n"
            + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        let id = ObjectIdentifier(connection)
        connection.send(content: Data((head + html).utf8), contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in
            connection.cancel()
            self?.state.withLock { _ = $0.connections.removeValue(forKey: id) }
        })
    }
}
