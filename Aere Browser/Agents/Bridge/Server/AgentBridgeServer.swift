//
//  AgentBridgeServer.swift
//  Aere Browser
//
//  (M18 Phase 3, socket-mcp) The bridge: listens on this launch's agent socket while Settings ▸ Agents is on, checks
//  every peer, reads the helper's hello and hands the connection to the MCP server (`AgentMCPServer`) or the command
//  line (`AgentBridgeCLI`). Socket I/O stays on private queues (`AgentBridgeSocket.swift`); this class only runs on the
//  main actor when a line arrives.
//
//  Wire protocol 1 (helper → app, newline-delimited JSON):
//    1. `{"hello":{"protocol":1,"mode":"mcp"|"cli","parent":"<name>","token":"aere_…"?,"argv":[…],"files":{…}}}`
//       (`token`: the agent's Connect key from `AERE_CLIENT_TOKEN`, #1660; `parent` is display-only and unused for
//       decisions: Aere works the caller out itself, `AgentBridgeCaller`);
//    2. `{"ready":true}`, or `{"error":{"code","message","nextStep"}}` and close;
//    3. MCP: JSON-RPC lines both ways, unchanged; the helper's `{"aere":"endOfInput"}` line (its stdin ended) is
//       followed by a half-close, and Aere answers the calls still running before it closes (#1663). CLI: one
//       `{"output","exitCode","png"?}` line, then close.
//

import Darwin
import Foundation

@MainActor
final class AgentBridgeServer {
    static let shared = AgentBridgeServer()
    static let protocolVersion = 1

    private var listener: AgentBridgeListener?
    private var rule: AgentBridgePeerRule?
    private var clients: [UUID: AgentBridgeClient] = [:]
    /// Live connections (checked on the listener's queue too, for the 16-connection limit).
    private let live = AgentBridgeCounter()

    /// The socket path being listened on, or nil.
    private(set) var socketPath: String?
    var isRunning: Bool { listener != nil }
    /// Peers refused by the signature check (tests).
    private(set) var refusedPeers = 0
    private(set) var lastRefusal: String?
    /// Connections refused because 16 were open (tests).
    private(set) var refusedBusy = 0
    /// Tests: every hello's parent / mode, in order, with the caller Aere worked out and whether a known key came.
    private(set) var hellos: [(mode: String, parent: String)] = []
    private(set) var callers: [AgentBridgeCaller?] = []
    private(set) var helloClientIDs: [String?] = []
    var connectionCount: Int { clients.count }

    private init() {}

    // MARK: Start / stop

    /// Starts listening on `path` (this launch's `AereLaunchOptions.agentSocketPath`). Restarts when the path changed
    /// (a test session). Throws when the socket can't be made.
    func start(path: String) throws {
        if listener != nil, socketPath == path { return }
        stop()
        guard let rule = rule ?? AgentBridgePeerRule.current() else {
            throw AgentBridgeSocketError(call: "signing requirement", code: EINVAL)
        }
        self.rule = rule
        let counter = live
        let listener = AgentBridgeListener(path: path) { [weak self] client in
            // The listener's queue: peer check first, before a byte is read.
            let verdict = AgentBridgePeerCheck.check(client, rule: rule)
            guard verdict == .allowed else {
                AgentBridgeListener.refuse(client, line: AgentBridgeWire.errorLine(
                    code: "notAllowed", message: "Only Aere's own aere helper may connect.", nextStep: nil))
                let reason: String
                if case .refused(let why) = verdict { reason = why } else { reason = "" }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.noteRefusal(reason) } }
                return
            }
            guard counter.increment(limit: AgentBridgeLimits.maxConnections) else {
                AgentBridgeListener.refuse(client, line: AgentBridgeWire.errorLine(
                    code: "busy", message: "Aere already has \(AgentBridgeLimits.maxConnections) agent connections.",
                    nextStep: "Close another agent's connection and try again."))
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refusedBusy += 1 } }
                return
            }
            // Who started the helper, worked out here (never trusted from the hello).
            let caller = AgentBridgeCaller.of(peer: client)
            let holder = AgentBridgeClientBox()
            let connection = AgentBridgeConnection(fd: client) { event in
                DispatchQueue.main.async { MainActor.assumeIsolated { holder.client?.handle(event) } }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.listener != nil else {
                        counter.decrement()
                        connection.close(graceful: false)
                        return
                    }
                    let entry = AgentBridgeClient(connection: connection, server: self, caller: caller)
                    holder.client = entry
                    self.clients[connection.id] = entry
                    connection.start()
                }
            }
        }
        try listener.start()
        self.listener = listener
        socketPath = path
    }

    /// Stops listening, removes the socket file and closes every connection (their sessions end).
    func stop() {
        listener?.stop()
        listener = nil
        socketPath = nil
        let all = Array(clients.values)
        for client in all { client.end(forced: true) }
    }

    private func noteRefusal(_ reason: String) {
        refusedPeers += 1
        lastRefusal = reason
    }

    func clientDidClose(_ client: AgentBridgeClient) {
        guard clients.removeValue(forKey: client.connection.id) != nil else { return }
        live.decrement()
    }

    func noteHello(mode: String, parent: String, caller: AgentBridgeCaller?, clientID: String?) {
        hellos.append((mode, parent))
        callers.append(caller)
        helloClientIDs.append(clientID)
    }

    /// Tests: forgets the counters (call with Agents off).
    func resetForTests() {
        stop()
        refusedPeers = 0
        refusedBusy = 0
        lastRefusal = nil
        hellos = []
        callers = []
        helloClientIDs = []
    }
}

/// A lock-protected count shared by the listener's queue and the main actor.
nonisolated final class AgentBridgeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment(limit: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard value < limit else { return false }
        value += 1
        return true
    }

    func decrement() {
        lock.lock()
        value = max(0, value - 1)
        lock.unlock()
    }
}

/// Lets the connection's event closure find its client once the main actor made it.
@MainActor
final class AgentBridgeClientBox: @unchecked Sendable {
    nonisolated init() {}
    var client: AgentBridgeClient?
}

/// (Perf) A JSON object handed to the connection's write queue to be encoded there. Built on the main actor and never
/// changed after (strings, numbers, `NSNull`, arrays and dictionaries of them).
nonisolated struct AgentBridgeWireObject: @unchecked Sendable {
    let object: [String: Any]
    init(_ object: [String: Any]) { self.object = object }
}

/// JSON lines of the wire.
nonisolated enum AgentBridgeWire {
    /// (Context budget, 2026-12-15) Keys are sorted: a Swift dictionary's order changes with every launch (hashing is
    /// seeded per process), and harnesses put tool schemas into the prompt in the order they arrive, so unsorted
    /// `tools/list` bytes broke prompt caching for every chat reopened after Aere restarted.
    static func line(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys])) ?? Data("{}".utf8)
    }

    static func errorLine(code: String, message: String, nextStep: String?) -> Data {
        var error: [String: Any] = ["code": code, "message": message]
        if let nextStep { error["nextStep"] = nextStep }
        return line(["error": error])
    }
}

/// One accepted connection: waits for the hello, then is an MCP or a command-line client.
@MainActor
final class AgentBridgeClient {
    enum Mode { case hello, mcp(AgentMCPServer), cli, closed }

    /// A connection that hasn't said hello after this long is closed (a stuck or hostile client can't hold one of the 16
    /// slots for ever; tests shorten it).
    static var helloTimeout: TimeInterval = 10

    let connection: AgentBridgeConnection
    /// The program that started the helper (nil when it couldn't be read).
    let caller: AgentBridgeCaller?
    private weak var server: AgentBridgeServer?
    private(set) var mode: Mode = .hello
    private var cliTask: Task<Void, Never>?
    private var helloDeadline: DispatchWorkItem?

    init(connection: AgentBridgeConnection, server: AgentBridgeServer, caller: AgentBridgeCaller?) {
        self.connection = connection
        self.server = server
        self.caller = caller
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, case .hello = self.mode else { return }
                self.refuse("protocol", "No hello arrived in time.", "Use the aere helper inside the running Aere app.")
            }
        }
        helloDeadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.helloTimeout, execute: work)
    }

    func handle(_ event: AgentBridgeConnection.Event) {
        switch event {
        case .closed:
            finish()
        case .inputEnded:
            if case .mcp(let server) = mode { server.inputEnded() } else { end(forced: false) }
        case .oversize:
            if case .mcp = mode {
                connection.send(AgentBridgeWire.line(["jsonrpc": "2.0", "id": NSNull(),
                                                      "error": ["code": -32700, "message": "A message is longer than 8 MiB."]]))
            } else {
                connection.send(AgentBridgeWire.errorLine(code: "protocol", message: "A line is longer than 8 MiB.", nextStep: nil))
            }
            end(forced: false)
        case .line(let data):
            switch mode {
            case .hello: hello(data)
            case .mcp(let server): server.receive(data)
            case .cli, .closed: break  // one request per command-line connection
            }
        }
    }

    private func modeNameIsMCP(_ value: Any?) -> Bool { (value as? String) == "mcp" }

    private func refuse(_ code: String, _ message: String, _ next: String? = nil) {
        connection.send(AgentBridgeWire.errorLine(code: code, message: message, nextStep: next))
        end(forced: false)
    }

    private func hello(_ data: Data) {
        helloDeadline?.cancel()
        helloDeadline = nil
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hello = object["hello"] as? [String: Any] else {
            return refuse("protocol", "Expected a hello first.", "Update the aere helper to match this Aere.")
        }
        guard (hello["protocol"] as? Int) == AgentBridgeServer.protocolVersion else {
            return refuse("protocol", "This aere helper speaks another protocol than Aere (\(AgentBridgeServer.protocolVersion)).",
                          "Use the aere helper inside the running Aere app.")
        }
        let parent = AgentBridgeText.cleaned(hello["parent"] as? String ?? "", limit: 60)
        let modeName = hello["mode"] as? String ?? ""
        // (Phase 5) A chat key of the Agent pane: MCP only, and only while that chat's session is open.
        let token = hello["token"] as? String
        var paneSession: (any AgentSessionHandle)?
        let keys = AgentPaneKeys.shared
        if keys.isPaneKey(token) {
            guard modeNameIsMCP(hello["mode"]) else {
                return refuse("notAllowed", "A chat's key works for MCP only.", "Use the command line with a key from Settings ▸ Agents ▸ Connect.")
            }
            guard let sessionID = keys.session(forKey: token),
                  let live = AgentSessionManager.shared.sessions[sessionID] else {
                return refuse("notAllowed", "This chat has ended.", "Start a new chat in Aere's Agent pane.")
            }
            // (Nightly 2026-12-15, SEC-B3) The key is in the helper's environment, which other processes of the same
            // user can read: it works only for a helper running under the chat's own agent program. When either side
            // isn't known, it works as before and the case is logged.
            let agentPID = ProjectSpaces.allChats.first { $0.sessionID == sessionID }?.agentProcessIdentifier
            let chain = caller.map { AgentSessionCallers.chain(from: $0.parentPID) }
            switch AgentSessionCallers.paneKeyCaller(agentPID: agentPID, callerChain: chain) {
            case .chatsOwnAgent:
                break
            case .unknown:
                AgentPaneLog.notice("chat key used where its agent can't be checked (agent \(agentPID ?? 0), parent \(caller?.parentPID ?? 0))")
            case .outside:
                AgentPaneLog.notice("refused a chat key from outside its agent (agent \(agentPID ?? 0), parent \(caller?.parentPID ?? 0))")
                return refuse("notAllowed", "This chat's key works only for the agent Aere started for it.",
                              "Start a new chat in Aere's Agent pane.")
            }
            paneSession = live
        }
        // A key Connect issued makes the client verified; anything else (none, malformed, unknown) is no key.
        let known = paneSession == nil ? AgentClientTokens.shared.entry(forToken: token) : nil
        server?.noteHello(mode: modeName, parent: parent, caller: caller, clientID: known?.clientID)
        switch modeName {
        case "mcp":
            let mcp = AgentMCPServer(send: { [connection] in connection.send(encoding: $0) },
                                     close: { [weak self] in self?.end(forced: false) },
                                     client: known, caller: caller, paneSession: paneSession)
            mode = .mcp(mcp)
            connection.send(AgentBridgeWire.line(["ready": true]))
        case "cli":
            mode = .cli
            let argv = (hello["argv"] as? [Any])?.compactMap { $0 as? String } ?? []
            let files = (hello["files"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
            connection.send(AgentBridgeWire.line(["ready": true]))
            cliTask = Task { @MainActor [weak self] in
                let caller = self?.caller
                let name = caller.map { AgentBridgeText.cleaned($0.name, limit: 60) } ?? (parent.isEmpty ? "shell" : parent)
                let answer = await AgentBridgeCLI.shared.run(argv: argv, files: files, parent: name.isEmpty ? "shell" : name,
                                                             client: known, caller: caller)
                guard let self, case .cli = self.mode else { return }
                // (Perf) The picture's base64 and the JSON are made on the connection's write queue, before the close
                // queued right after.
                let output = answer.output, exitCode = answer.exitCode, png = answer.png
                self.connection.send(encoding: {
                    var line: [String: Any] = ["output": output, "exitCode": exitCode]
                    if let png { line["png"] = png.base64EncodedString() }
                    return AgentBridgeWire.line(line)
                })
                self.end(forced: false)
            }
        default:
            refuse("protocol", "Unknown mode \"\(modeName)\".", "Use aere mcp or aere <command>.")
        }
    }

    /// Ends the connection (forced: Agents went off, nothing more is written).
    func end(forced: Bool) {
        connection.close(graceful: !forced)
        finish()
    }

    private func finish() {
        helloDeadline?.cancel()
        helloDeadline = nil
        if case .closed = mode { return }
        if case .mcp(let server) = mode { server.connectionClosed() }
        cliTask?.cancel()
        mode = .closed
        server?.clientDidClose(self)
    }
}

/// Text rules shared by the bridge.
nonisolated enum AgentBridgeText {
    /// `Workspace.cleanedName` (control / bidi / zero-width characters dropped, whitespace folded), then at most `limit`
    /// characters.
    static func cleaned(_ text: String, limit: Int) -> String {
        String(Workspace.cleanedName(text).prefix(limit)).trimmingCharacters(in: .whitespaces)
    }
}
