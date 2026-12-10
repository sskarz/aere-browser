import Foundation
import Network
import Security
import XCTest
import os

/// (Privacy round 2026-12-10) Loopback servers for the HTTPS-First tests, all on 127.0.0.1 only:
/// • `TLSFixtureServer`: a real https server (NWListener + TLS) with a self-signed certificate made at test time by
///   `/usr/bin/openssl` and imported in memory only (`kSecImportToMemoryOnly`, never the keychain). A trusted one
///   (its certificate registered with `HTTPSUpgradePolicy.setTestTrustedCertificate`) answers routes; an untrusted
///   one is a site with a bad certificate.
/// • `RawTCPFixture`: `.hang` accepts and never answers (an https server that hangs); `.garbage` answers any bytes
///   with a plain-text HTTP error at once (no TLS at all: the handshake fails).
/// • `closedLoopbackPort()`: a port nothing listens on (connection refused).
nonisolated enum PrivacyTestCertificates {
    struct Identity: @unchecked Sendable {
        let identity: SecIdentity
        let certificateDER: Data
    }

    /// Makes a fresh self-signed identity for 127.0.0.1 / localhost (valid one day).
    static func makeIdentity() throws -> Identity {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aere-privacy-tls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func openssl(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = args
            process.currentDirectoryURL = dir
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "PrivacyTestCertificates", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: "openssl \(args.first ?? "") failed"])
            }
        }
        try openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-out", "cert.pem",
                     "-days", "1", "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=IP:127.0.0.1,DNS:localhost"])
        try openssl(["pkcs12", "-export", "-out", "id.p12", "-inkey", "key.pem", "-in", "cert.pem", "-passout", "pass:aere"])
        let p12 = try Data(contentsOf: dir.appendingPathComponent("id.p12"))
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: "aere", kSecImportToMemoryOnly as String: true] as CFDictionary
        let status = SecPKCS12Import(p12 as CFData, options, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first,
              let anyIdentity = first[kSecImportItemIdentity as String] else {
            throw NSError(domain: "PrivacyTestCertificates", code: Int(status))
        }
        let identity = anyIdentity as! SecIdentity  // swiftlint:disable:this force_cast
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity, &certificate)
        let der = certificate.map { SecCertificateCopyData($0) as Data } ?? Data()
        return Identity(identity: identity, certificateDER: der)
    }
}

/// A tiny https server. Routes are matched on the path; every request's path + query is recorded.
nonisolated final class TLSFixtureServer: @unchecked Sendable {
    struct Response: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = ""
        static func html(_ title: String, _ body: String = "") -> Response {
            Response(body: "<!doctype html><html><head><title>\(title)</title></head><body>\(body)</body></html>")
        }
        static func redirect(_ location: String) -> Response {
            Response(status: 301, headers: ["Location": location], body: "")
        }
    }

    private struct State {
        var routes: [String: @Sendable (String) -> Response] = [:]
        var requests: [String] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "aere.privacy.tls-fixture")
    private var listener: NWListener?
    let identity: PrivacyTestCertificates.Identity
    private(set) var port: Int = 0

    init(identity: PrivacyTestCertificates.Identity) { self.identity = identity }

    var baseURL: URL { URL(string: "https://127.0.0.1:\(port)")! }
    var requests: [String] { state.withLock { $0.requests } }
    func requestCount(path: String) -> Int { requests.filter { $0 == path || $0.hasPrefix(path + "?") }.count }

    /// `handler(query)` answers `path`.
    func route(_ path: String, _ handler: @escaping @Sendable (String) -> Response) {
        state.withLock { $0.routes[path] = handler }
    }

    func start() throws {
        let tls = NWProtocolTLS.Options()
        guard let secIdentity = sec_identity_create(identity.identity) else { throw NSError(domain: "TLSFixture", code: 1) }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        let parameters = NWParameters(tls: tls)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        guard let port = listener.port?.rawValue, port > 0 else { throw NSError(domain: "TLSFixture", code: 2) }
        self.port = Int(port)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || error != nil { connection.cancel() } else { self.receive(on: connection, buffer: buffer) }
                return
            }
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            let target = head.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
            let query = target.contains("?") ? String(target.split(separator: "?", maxSplits: 1)[1]) : ""
            let handler = self.state.withLock { state -> (@Sendable (String) -> Response)? in
                state.requests.append(target)
                return state.routes[path]
            }
            let response = handler?(query) ?? Response(status: 404, body: "<title>Not found</title>")
            var text = "HTTP/1.1 \(response.status) \(response.status == 200 ? "OK" : "Moved")\r\n"
            text += "Content-Type: text/html; charset=utf-8\r\nContent-Length: \(response.body.utf8.count)\r\n"
            text += "Connection: close\r\nCache-Control: no-store\r\n"
            for (key, value) in response.headers { text += "\(key): \(value)\r\n" }
            text += "\r\n" + response.body
            connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

/// A plain TCP listener on 127.0.0.1 that either never answers or answers garbage (no TLS).
nonisolated final class RawTCPFixture: @unchecked Sendable {
    enum Mode { case hang, garbage }
    private let mode: Mode
    private let queue = DispatchQueue(label: "aere.privacy.raw-fixture")
    private var listener: NWListener?
    private var held: [NWConnection] = []
    private(set) var port: Int = 0
    private let accepted = OSAllocatedUnfairLock(initialState: 0)
    var acceptedConnections: Int { accepted.withLock { $0 } }

    init(mode: Mode) { self.mode = mode }

    func start() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.accepted.withLock { $0 += 1 }
            connection.start(queue: self.queue)
            switch self.mode {
            case .hang:
                self.held.append(connection)
            case .garbage:
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                    let reply = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        guard let port = listener.port?.rawValue, port > 0 else { throw NSError(domain: "RawTCPFixture", code: 1) }
        self.port = Int(port)
        self.listener = listener
    }

    func stop() {
        queue.sync {
            held.forEach { $0.cancel() }
            held.removeAll()
        }
        listener?.cancel()
        listener = nil
    }
}

/// A loopback port that was just free (bound, then released): connecting to it is refused.
nonisolated func closedLoopbackPort() throws -> Int {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    let ready = DispatchSemaphore(value: 0)
    listener.stateUpdateHandler = { state in if case .ready = state { ready.signal() } }
    listener.newConnectionHandler = { $0.cancel() }
    listener.start(queue: DispatchQueue(label: "aere.privacy.closed-port"))
    _ = ready.wait(timeout: .now() + 5)
    let port = Int(listener.port?.rawValue ?? 0)
    listener.cancel()
    return port
}
