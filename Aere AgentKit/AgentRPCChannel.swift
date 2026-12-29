//
//  AgentRPCChannel.swift
//  AereAgentKit
//
//  (M18 Phase 5, acp-client) JSON-RPC 2.0 over an `AgentChatProcess`, shared by the ACP and the codex clients.
//
//  The channel numbers requests, keeps the pending ones (with their own timeouts), writes replies to the program's own
//  requests and parses lines strictly. It does NOT resolve responses by itself: the owning client reads `messages` in
//  order and calls `complete(...)` for each `.response`, so a turn's last update is always handled before the turn's
//  answer (updates and answers travel the same ordered stream).
//
//  Codex's app-server speaks the same shape without the `"jsonrpc":"2.0"` member; incoming messages are accepted with
//  or without it, outgoing ones carry it only when `sendsVersionMember` is set.
//

import Foundation

/// A JSON value that crosses actors (the strict parse builds it, handlers read it). Not mutated after creation.
nonisolated public struct AgentJSON: @unchecked Sendable {
    public let value: Any
    public init(_ value: Any) { self.value = value }
    public var object: [String: Any]? { value as? [String: Any] }
    public var array: [Any]? { value as? [Any] }
    public var string: String? { value as? String }
}

nonisolated public enum AgentRPCMessage: Sendable {
    /// A request from the program (it expects an answer).
    case request(id: AgentJSON, method: String, params: AgentJSON)
    case notification(method: String, params: AgentJSON)
    case response(id: Int, result: AgentJSON?, error: AgentRPCError?)
    /// A line that isn't a JSON-RPC object, or one whose shape is wrong.
    case invalid(String)
    case oversize
    case exited(Int32?)
}

nonisolated public struct AgentRPCError: Error, Sendable, Equatable {
    public var code: Int
    public var message: String
    /// (Project sign-in, 2026-12-22) What a tool's helper added for Aere: the sign-in it wants.
    public var signIn: ProjectToolSignInChallenge?

    /// What the chat shows for this error answer: the agent's own words (`.agentError`) when it said something, or
    /// `.protocolError` for a bare JSON-RPC text ("Internal error", "Method not found"…) that tells the person nothing.
    var chatError: AgentChatError {
        let line = AgentChatText.line(message)
        var bare = line.lowercased().trimmingCharacters(in: .whitespaces)
        if bare.hasSuffix(".") { bare.removeLast() }
        let generic: Set<String> = ["", "internal error", "method not found", "invalid params", "invalid request", "parse error"]
        return generic.contains(bare) ? .protocolError(line.isEmpty ? "error \(code)" : line) : .agentError(line)
    }
}

nonisolated public final class AgentRPCChannel: @unchecked Sendable {
    public let process = AgentChatProcess()
    public let messages: AsyncStream<AgentRPCMessage>
    private let continuation: AsyncStream<AgentRPCMessage>.Continuation
    private let lock = NSLock()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<AgentJSON?, Error>] = [:]
    private var pump: Task<Void, Never>?
    private let sendsVersionMember: Bool

    public init(sendsVersionMember: Bool) {
        self.sendsVersionMember = sendsVersionMember
        var captured: AsyncStream<AgentRPCMessage>.Continuation!
        messages = AsyncStream(bufferingPolicy: .unbounded) { captured = $0 }
        continuation = captured
    }

    deinit {
        pump?.cancel()
        continuation.finish()
    }

    public func start(_ launch: AgentChatLaunch) throws {
        try process.start(launch)
        let continuation = continuation
        let source = process.items
        pump = Task.detached {
            for await item in source {
                switch item {
                case .line(let data): continuation.yield(Self.parse(data))
                case .oversize: continuation.yield(.oversize)
                case .exited(let code): continuation.yield(.exited(code))
                }
            }
            continuation.finish()
        }
    }

    // MARK: Parsing

    static func parse(_ data: Data) -> AgentRPCMessage {
        guard let parsed = try? JSONSerialization.jsonObject(with: data), let object = parsed as? [String: Any] else {
            return .invalid("A line from the agent wasn't a JSON object.")
        }
        if let method = object["method"] as? String {
            let params = AgentJSON(object["params"] ?? [String: Any]())
            if let id = object["id"], !(id is NSNull) {
                guard id is String || (id is NSNumber && CFGetTypeID(id as CFTypeRef) != CFBooleanGetTypeID()) else {
                    return .invalid("A request from the agent had an id that isn't text or a number.")
                }
                return .request(id: AgentJSON(id), method: method, params: params)
            }
            return .notification(method: method, params: params)
        }
        // (tear, 2026-12-13) A boolean id is not a number: `true` used to answer request 1 and `false` request 0.
        if let raw = object["id"] as? NSNumber, CFGetTypeID(raw) != CFBooleanGetTypeID(), let id = object["id"] as? Int {
            if let error = object["error"] as? [String: Any] {
                let code = (error["code"] as? Int) ?? -32603
                let message = (error["message"] as? String) ?? "The agent answered with an error."
                return .response(id: id, result: nil, error: AgentRPCError(
                    code: code, message: message,
                    signIn: ProjectToolSignInChallenge(object: (error["data"] as? [String: Any])?[ProjectToolLaunch.signInKey])))
            }
            return .response(id: id, result: object["result"].map { AgentJSON($0) }, error: nil)
        }
        return .invalid("A message from the agent had no method and no matching id.")
    }

    // MARK: Requests

    /// Sends a request and waits for `complete(id:…)`. `timeout` nil = no limit (a prompt). Throws `AgentRPCError`
    /// for an error answer, `AgentChatError.closed` when the program ended, `.timedOut(method)` on a timeout.
    public func request(_ method: String, _ params: [String: Any], timeout: TimeInterval?) async throws -> AgentJSON? {
        let id: Int = lock.withLock { defer { nextID += 1 }; return nextID }
        var message: [String: Any] = ["id": id, "method": method, "params": params]
        if sendsVersionMember { message["jsonrpc"] = "2.0" }
        let line = Self.encode(message)
        var timer: Task<Void, Never>?
        defer { timer?.cancel() }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<AgentJSON?, Error>) in
            lock.withLock { pending[id] = continuation }
            // The timer starts only once the request waits in `pending`: one started earlier could fire first, find
            // nothing to fail, and leave the request waiting with no limit.
            if let timeout {
                timer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard !Task.isCancelled else { return }
                    self?.complete(id: id, result: nil, error: AgentChatError.timedOut(method))
                }
            }
            if !process.send(line: line) {
                complete(id: id, result: nil, error: AgentChatError.closed)
            }
        }
    }

    /// Resolves a pending request (the owner calls it for each `.response`, in order). Unknown ids are ignored.
    public func complete(id: Int, result: AgentJSON?, error: Error?) {
        let continuation = lock.withLock { pending.removeValue(forKey: id) }
        guard let continuation else { return }
        if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: result) }
    }

    /// Fails every pending request (the program ended).
    public func failAll(_ error: Error) {
        let all = lock.withLock { () -> [CheckedContinuation<AgentJSON?, Error>] in
            let list = Array(pending.values)
            pending.removeAll()
            return list
        }
        for continuation in all { continuation.resume(throwing: error) }
    }

    public func notify(_ method: String, _ params: [String: Any]?) {
        var message: [String: Any] = ["method": method]
        if let params { message["params"] = params }
        if sendsVersionMember { message["jsonrpc"] = "2.0" }
        process.send(line: Self.encode(message))
    }

    /// Answers a request of the program.
    public func reply(to id: AgentJSON, result: Any) {
        var message: [String: Any] = ["id": id.value, "result": result]
        if sendsVersionMember { message["jsonrpc"] = "2.0" }
        process.send(line: Self.encode(message))
    }

    public func replyError(to id: AgentJSON, code: Int, message text: String) {
        var message: [String: Any] = ["id": id.value, "error": ["code": code, "message": text] as [String: Any]]
        if sendsVersionMember { message["jsonrpc"] = "2.0" }
        process.send(line: Self.encode(message))
    }

    static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
    }

    public func close() async {
        await process.close()
    }
}

// MARK: - Text helpers shared by the clients

nonisolated enum AgentChatText {
    /// One clean line for a `.failed` event: control, bidi and line characters dropped, whitespace folded, ≤ 300 characters.
    static func line(_ text: String) -> String {
        // (tear, 2026-12-13) A cut just after a word left a trailing space.
        var line = String(uncut(text).prefix(300))
        while line.hasSuffix(" ") { line.removeLast() }
        return line
    }

    /// `secret`, or enough of it to matter: `text` may have been cut in the middle of it.
    static func mayHold(_ secret: String, in text: String) -> Bool { text.contains(secret.prefix(12)) }

    /// The same, at its full length.
    static func uncut(_ text: String) -> String {
        let scalars = text.unicodeScalars.map { scalar -> Character in
            let category = scalar.properties.generalCategory
            if category == .control || category == .format || category == .lineSeparator || category == .paragraphSeparator {
                return " "
            }
            return Character(scalar)
        }
        return String(scalars).split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }

    /// `value` as compact JSON text, capped.
    static func compactJSON(_ value: Any?, limit: Int) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = value as? String { return String(text.prefix(limit)) }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes, .sortedKeys]) else { return nil }
        return String(String(decoding: data, as: UTF8.self).prefix(limit))
    }

    static let signedOutMarkers = ["not logged in", "not signed in", "please log in", "please login", "please sign in", "login required",
                                   "sign in required", "authentication required", "auth_required", "unauthorized", "not authenticated",
                                   "run `codex login`", "codex login", "claude login", "/login", "invalid api key", "no api key"]

    static func looksSignedOut(_ text: String) -> Bool {
        let lower = text.lowercased()
        return signedOutMarkers.contains { lower.contains($0) }
    }
}
