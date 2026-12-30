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
//    1. `{"hello":{"protocol":1,"mode":"mcp"|"cli"|"script","parent":"<name>","token":"aere_…"?,"argv":[…],"files":{…}}}`
//       (`token`: the agent's Connect key from `AERE_CLIENT_TOKEN`, #1660; `parent` is display-only and unused for
//       decisions: Aere works the caller out itself, `AgentBridgeCaller`);
//    2. `{"ready":true}`, or `{"error":{"code","message","nextStep"}}` and close;
//    3. MCP: JSON-RPC lines both ways, unchanged; the helper's `{"aere":"endOfInput"}` line (its stdin ended) is
//       followed by a half-close, and Aere answers the calls still running before it closes (#1663). CLI: one
//       `{"output","exitCode","png"?}` line, then close. Script (2026-12-17, `aere script`): any number of
//       `{"argv":[…],"files":{…}}` lines (`"quiet": true`: a read that would ask the person is answered with ""), each answered by one CLI answer line (a read's also has `"whole"`: everything, with
//       nothing folded, for the script to work with), one at a time and in order; the
//       connection ends when the helper's input ends and the last call was answered.
//

import Darwin
import AereAgentKit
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
    /// Connections refused because `AgentBridgeLimits.maxConnections` were open (tests).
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
                    entry.box = holder
                    self.clients[connection.id] = entry
                    connection.start()
                }
            }
        }
        AgentOpenFiles.makeRoom()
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
    enum Mode { case hello, mcp(AgentMCPServer), cli, script, tool, attach(RemoteHostConnection), devices(code: String), machine(run: UUID), closed }

    /// Calls an `aere script` connection may have queued before Aere answered the running one (its helper sends one at a
    /// time, so more is a misbehaving client).
    static let maxQueuedScriptCalls = 16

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
    /// `aere script`: the session key without a Connect key (nil with one), the key, the display name, the calls not
    /// yet run, and whether the helper's input ended.
    private var scriptSession: String?
    /// (PR 2) `browser_script`'s child helper: the MCP connection's session, from its one-time script key; (step 3) or
    /// the chat's session for a script run under an Aere chat's agent.
    private var scriptFixedSession: (any AgentSessionHandle)?
    /// The script is MCP's `browser_script` (its pictures aren't saved).
    private var scriptFromMCP = false
    /// (2026-12-18) The script helper reads `waiting` lines (its hello said `"cardWaits": true`).
    private var scriptHearsCardWaits = false
    private var scriptClient: AgentClientTokens.Entry?
    private var scriptParent = "shell"
    private var scriptQueue: [Data] = []
    private var scriptInputEnded = false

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
            switch mode {
            case .mcp(let server): server.inputEnded()
            case .script:
                scriptInputEnded = true
                runNextScriptCall()
            default: end(forced: false)
            }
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
            case .script:
                guard scriptQueue.count < Self.maxQueuedScriptCalls else {
                    connection.send(AgentBridgeWire.errorLine(code: "protocol", message: "Too many calls waiting.", nextStep: nil))
                    return end(forced: false)
                }
                scriptQueue.append(data)
                runNextScriptCall()
            case .attach(let remote): remote.receive(data)
            case .devices(let code):
                // The person's answer, typed in Terminal.
                guard let answer = RemoteWire.read(RemoteDeviceAnswer.self, from: data), answer.code == code else { return end(forced: false) }
                let problem = RemoteHost.shared.answer(allow: answer.allow, code: code)
                connection.send(RemoteWire.line(RemoteDeviceResult(problem: problem)))
                end(forced: false)
            case .cli, .tool, .machine, .closed: break  // one request per command-line connection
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
        let token = hello["token"] as? String
        // (2026-12-18) A script helper that reads `waiting` lines says so (an older one would take one for its answer).
        scriptHearsCardWaits = hello["cardWaits"] as? Bool == true
        // (2026-12-17, PR 2) A one-time key of MCP's browser_script: only for script mode, only from a helper Aere itself
        // started (its parent is this process), and only while that call runs.
        if AgentScriptKeys.isScriptKey(token) {
            guard modeName == "script", caller?.parentPID == getpid(),
                  let session = AgentScriptKeys.shared.session(forKey: token) else {
                return refuse("notAllowed", "This script key isn't valid here.", nil)
            }
            // (Review) One connection per key: the child connects once, so the key is spent now.
            if let token { AgentScriptKeys.shared.revoke(token) }
            server?.noteHello(mode: modeName, parent: parent, caller: caller, clientID: nil)
            mode = .script
            scriptFixedSession = session
            scriptFromMCP = true
            scriptParent = callerName(parent: parent)
            connection.send(AgentBridgeWire.line(["ready": true]))
            return
        }
        // (Project tools, 2026-12-22) A one-time key of the tool card's Check: the same rules as a script key.
        if ProjectToolStarter.isCheckKey(token) {
            guard modeName == "tool", caller?.parentPID == getpid(), let answer = ProjectToolStarter.takeCheck(token) else {
                return refuse("notAllowed", "This key isn't valid here.", nil)
            }
            mode = .tool
            connection.send(AgentBridgeWire.line(["ready": true]))
            connection.send(AgentBridgeWire.line(answer.line))
            return end(forced: false)
        }
        // (Your Machines, 2026-12-22) Another Mac's Aere, over the person's SSH: it proves who it is in its own lines
        // (`RemoteHandshake`), and a key of an agent means nothing here.
        if modeName == "attach" {
            server?.noteHello(mode: modeName, parent: parent, caller: caller, clientID: nil)
            connection.send(AgentBridgeWire.line(["ready": true]))
            let opened = RemoteHost.shared.open(caller: caller, send: { [connection] in connection.send($0) },
                                                close: { [weak self] in self?.end(forced: false) })
            guard let opened else { return end(forced: false) }
            mode = .attach(opened)
            return
        }
        if modeName == "devices" {
            server?.noteHello(mode: modeName, parent: parent, caller: caller, clientID: nil)
            guard RemoteHost.mayAnswerInTerminal(caller) else {
                return refuse("notAllowed", "Allow it on this Mac's screen, or run this yourself over SSH (ssh -t).")
            }
            guard let asking = RemoteHost.shared.asking else { return refuse("nothingWaits", "No Mac is asking right now.") }
            mode = .devices(code: asking.code)
            connection.send(AgentBridgeWire.line(["ready": true]))
            connection.send(RemoteWire.line(RemoteDeviceQuestion(name: asking.name, code: asking.code)))
            return
        }
        // (Agents on other machines, 2026-12-29) An `ssh` with Aere's file wants to reach one of the person's Macs.
        if modeName == "machine" {
            server?.noteHello(mode: modeName, parent: parent, caller: caller, clientID: nil)
            return reachMachine((hello["argv"] as? [Any])?.first as? String ?? "")
        }
        // (Phase 5) A chat key of the Agent pane: MCP only, and only while that chat's session is open.
        var paneSession: (any AgentSessionHandle)?
        let keys = AgentPaneKeys.shared
        if keys.isPaneKey(token) {
            guard modeNameIsMCP(hello["mode"]) || modeName == "tool" else {
                return refuse("notAllowed", "A chat's key works for MCP only.", "Use the command line with a key from Settings ▸ Agents ▸ Connect.")
            }
            guard let sessionID = keys.session(forKey: token),
                  let live = AgentSessionManager.shared.sessions[sessionID] else {
                return refuse("notAllowed", "This chat has ended.", "Start a new chat in Aere's Agent pane.")
            }
            // (Nightly 2026-12-15, SEC-B3; 2026-12-26 for browsing too) The key is in the helper's environment, which other
            // programs of the same user can read: it is good only under the agent program it was made for, and not where that can't
            // be told (the helper's starter exited, which leaves no chain). A helper that Aere itself started is Aere's; not for
            // a project's tool, whose answer holds the tool's own keys.
            let agentPID = keys.agentProcessIdentifier(of: sessionID)
            let chain = caller.map { AgentSessionCallers.chain(from: $0.parentPID) }
            let from = AgentSessionCallers.paneKeyCaller(agentPID: agentPID, callerChain: chain)
            guard from == .chatsOwnAgent || (modeName != "tool" && caller?.parentPID == getpid()) else {
                AgentPaneLog.notice("chat key refused: \(from) (agent \(agentPID ?? 0), parent \(caller?.parentPID ?? 0))")
                return refuse("notAllowed", modeName == "tool" ? "This tool can only be started by its chat's agent." : "A chat's key works only for its own agent.", nil)
            }
            paneSession = live
        }
        // A key Connect issued makes the client verified; anything else (none, malformed, unknown) is no key.
        let known = paneSession == nil ? AgentClientTokens.shared.entry(forToken: token) : nil
        // (Lean agent tools, step 3) The command line or a script run under an Aere chat's own agent is that chat's.
        // (2026-12-18) So is the agent's global `aere mcp` server (its Connect entry, beside the chat's own server): an
        // agent that picks it still works in its chat's session, with no consent card and no tabs outside the chat.
        let chatSession = paneSession == nil && AgentSessionCallers.modeBindsToChat(modeName)
            ? AgentSessionCallers.chatSession(underCaller: caller?.parentPID) : nil
        server?.noteHello(mode: modeName, parent: parent, caller: caller, clientID: known?.clientID)
        switch modeName {
        case "mcp":
            let mcp = AgentMCPServer(send: { [connection] in connection.send(encoding: $0) },
                                     close: { [weak self] in self?.end(forced: false) },
                                     client: known, caller: caller,
                                     paneSession: paneSession ?? chatSession, boundByCaller: paneSession == nil && chatSession != nil)
            mode = .mcp(mcp)
            connection.send(AgentBridgeWire.line(["ready": true]))
        case "cli":
            mode = .cli
            let argv = (hello["argv"] as? [Any])?.compactMap { $0 as? String } ?? []
            let files = (hello["files"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
            connection.send(AgentBridgeWire.line(["ready": true]))
            let name = callerName(parent: parent)
            cliTask = Task { @MainActor [weak self] in
                let answer = await AgentBridgeCLI.shared.run(argv: argv, files: files, parent: name,
                                                             client: known, caller: self?.caller, fixedSession: chatSession)
                guard let self, case .cli = self.mode else { return }
                self.sendAnswer(answer)
                self.end(forced: false)
            }
        case "script":
            mode = .script
            if let chatSession {
                scriptFixedSession = chatSession
            } else {
                scriptClient = known
                scriptSession = known == nil ? "cli-script:" + UUID().uuidString.lowercased() : nil
            }
            scriptParent = callerName(parent: parent)
            connection.send(AgentBridgeWire.line(["ready": true]))
        case "tool":
            guard let paneSession else {
                return refuse("notAllowed", "A project's tools work in that project's chats only.", nil)
            }
            mode = .tool
            connection.send(AgentBridgeWire.line(["ready": true]))
            let tool = hello["tool"] as? String ?? "", refused = hello["refused"] as? String
            let problem = (hello["problem"] as? String).map { why in
                ProjectToolWebBridge.Problem(why: why, signIn: ProjectToolSignInChallenge(object: hello["signIn"]), isOpen: hello["isOpen"] as? Bool ?? false)
            }
            cliTask = Task { @MainActor [weak self] in
                let answer = await ProjectToolStarter.answer(tool: tool, problem: problem, refused: refused, session: paneSession.id)
                guard let self, case .tool = self.mode else { return }
                self.connection.send(AgentBridgeWire.line(answer.line))
                self.end(forced: false)
            }
        default:
            refuse("protocol", "Unknown mode \"\(modeName)\".", "Use aere mcp or aere <command>.")
        }
    }

    /// Which chat asks is what this Mac's process list says, never what the helper does.
    private func reachMachine(_ id: String) {
        let chats = ProjectSpaces.allChats
        guard let caller, let index = AgentSessionCallers.chatIndex(callerChain: AgentSessionCallers.chain(from: caller.parentPID),
                                                                    agentPIDs: chats.map(\.agentProcessIdentifier)) else {
            return refuse("notAllowed", "Only an agent in one of Aere's chats can use this.")
        }
        let run = UUID(), work = AgentMachineWork.shared
        mode = .machine(run: run)
        work.open(id, for: chats[index], run: run, command: work.command(under: caller, for: id)) { [weak self] result in
            guard let self, case .machine = self.mode else {
                if case .success(let opened) = result { opened.end.end() }
                return
            }
            switch result {
            case .failure(let problem): self.refuse("machine", problem.text)
            case .success(let opened):
                let isTaken = self.connection.handOver(after: AgentBridgeWire.line(["ready": true])) { socket in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard socket >= 0 else {
                                opened.end.end()
                                return work.left(run)
                            }
                            opened.carry(RemoteBytesPump(socket, opened.end))
                        }
                    }
                }
                guard isTaken else { return self.end(forced: false) }
                self.mode = .closed
                self.server?.clientDidClose(self)
                self.box?.client = nil
            }
        }
    }
    /// What hands it the connection's events.
    fileprivate weak var box: AgentBridgeClientBox?

    private func callerName(parent: String) -> String {
        let name = caller.map { AgentBridgeText.cleaned($0.name, limit: 60) } ?? parent
        return name.isEmpty ? "shell" : name
    }

    /// (Perf) The picture's base64 and the JSON are made on the connection's write queue, in order with what follows.
    /// `userWait` (script calls, 2026-12-18): seconds the call waited on one of its cards, which the helper leaves out of
    /// the script's `--timeout`.
    private func sendAnswer(_ answer: AgentBridgeCLI.Answer, userWait: TimeInterval = 0) {
        let output = answer.output, exitCode = answer.exitCode, png = answer.png, whole = answer.whole
        connection.send(encoding: {
            var line: [String: Any] = ["output": output, "exitCode": exitCode]
            if let png { line["png"] = png.base64EncodedString() }
            if let whole { line["whole"] = whole }
            if userWait > 0 { line["userWait"] = (userWait * 1000).rounded() / 1000 }
            return AgentBridgeWire.line(line)
        })
    }

    /// (2026-12-18, card waits) While a script call runs: a `{"waiting": true|false, "userWait": s}` line whenever one
    /// of its cards (its session's grant cards, its client's consent card) starts or stops waiting on the person, so the
    /// helper's `--timeout` pauses meanwhile. Returns the stop function and the call's card seconds so far.
    private func watchCardWaits(clientKey: String?, fixed: (any AgentSessionHandle)?, clientID: String?)
        -> (stop: () -> Void, seconds: () -> TimeInterval) {
        let started = Date()
        let waits = AgentUserWait.shared
        let keys: @MainActor () -> [String] = {
            var keys = clientKey.map { [$0] } ?? []
            if let id = fixed?.id ?? clientID.flatMap({ AgentBridgeCLI.shared.sessionIDs[$0] }) {
                keys.append(AgentUserWait.key(session: id))
            }
            return keys
        }
        final class Last { var waiting = false }
        let last = Last()
        let report: @MainActor () -> Void = { [weak self] in
            let waiting = waits.isWaiting(keys())
            guard waiting != last.waiting, let self, case .script = self.mode, self.scriptHearsCardWaits else { return }
            last.waiting = waiting
            let seconds = (waits.seconds(keys(), from: started) * 1000).rounded() / 1000
            self.connection.send(AgentBridgeWire.line(["waiting": waiting, "userWait": seconds]))
        }
        let token = waits.observe(report)
        // A card already up when the call starts (an earlier call's) pauses the limit from the start.
        report()
        return ({ waits.stopObserving(token) }, { waits.seconds(keys(), from: started) })
    }

    /// `aere script`: runs the oldest queued call when none is running; ends the connection once the helper's input
    /// ended and nothing is left.
    private func runNextScriptCall() {
        guard case .script = mode, cliTask == nil else { return }
        guard !scriptQueue.isEmpty else {
            if scriptInputEnded { end(forced: false) }
            return
        }
        let data = scriptQueue.removeFirst()
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let argv = (object["argv"] as? [Any])?.compactMap({ $0 as? String }) else {
            sendAnswer(.init(output: "Expected {\"argv\": [...]}.", exitCode: 64))
            return runNextScriptCall()
        }
        let files = (object["files"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
        let quiet = object["quiet"] as? Bool == true
        let client = scriptClient, session = scriptSession, name = scriptParent, fixed = scriptFixedSession, keyScript = scriptFromMCP
        let clientID = fixed == nil ? (client?.clientID ?? session) : nil
        let watch = watchCardWaits(clientKey: clientID.map(AgentUserWait.key(client:)), fixed: fixed, clientID: clientID)
        cliTask = Task { @MainActor [weak self] in
            let answer = await AgentBridgeCLI.shared.run(argv: argv, files: files, parent: name, client: client,
                                                         caller: self?.caller, scriptSession: session, fixedSession: fixed,
                                                         savesPictures: !keyScript, forScript: true, quiet: quiet)
            let userWait = watch.seconds()
            watch.stop()
            guard let self, case .script = self.mode else {
                // (Review) The connection ended while this call ran (the helper was killed right after Allow): the
                // session the call may have just opened must not outlive it.
                if let session { AgentBridgeCLI.shared.closeSessions(clientIDs: [session]) }
                return
            }
            self.sendAnswer(answer, userWait: userWait)
            self.cliTask = nil
            self.runNextScriptCall()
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
        if case .attach(let remote) = mode { remote.closed() }
        if case .machine(let run) = mode { AgentMachineWork.shared.left(run) }
        cliTask?.cancel()
        // A script without a Connect key had a session of its own: it ends with the script (tabs it opened close).
        if case .script = mode, let scriptSession {
            scriptQueue.removeAll()
            AgentBridgeCLI.shared.closeSessions(clientIDs: [scriptSession])
        }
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
