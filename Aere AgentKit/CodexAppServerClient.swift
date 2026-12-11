//
//  CodexAppServerClient.swift
//  AereAgentKit
//
//  (M18 Phase 5, acp-client) `codex app-server` (OpenAI's own JSON-RPC over stdio, lines without the `"jsonrpc"`
//  member; the protocol was read from `codex app-server generate-json-schema`, codex-cli 0.167). One child process
//  per chat, ephemeral thread, nothing written to `~/.codex`.
//
//  Flow: `initialize` + `initialized`, `account/read` (no account → `notSignedIn`) → `thread/start` {cwd, approvalPolicy
//  "on-request", sandbox read-only (no project folder) or workspace-write (the folder), ephemeral, model?, config:
//  {mcp_servers:{aere:{command, args, env}}}} → `turn/start` {threadId, input:[text]} with `item/*` / `turn/*`
//  notifications turned into `AgentChatEvent`s → `turn/completed` ends the turn. Approvals (`item/commandExecution/
//  requestApproval`, `item/fileChange/requestApproval`, `mcpServer/elicitation/request`) become `.permissionRequest`;
//  `turn/interrupt` is cancel.
//
//  Aere's MCP server reaches codex through the PER-THREAD `config` of `thread/start` (the same override as
//  `-c mcp_servers.aere.…`, but over the pipe): the chat key travels in that JSON line, never in argv (`ps`) and never in
//  a config file. Context chips arrive as text with a header (`acceptsEmbeddedContext` false).
//

import Foundation

public actor CodexAppServerClient: AgentChatClient {
    public nonisolated static let initializeTimeout: TimeInterval = 20
    public nonisolated static let requestTimeout: TimeInterval = 30

    public nonisolated let events: AsyncStream<AgentChatEvent>
    private let continuation: AsyncStream<AgentChatEvent>.Continuation
    private let channel = AgentRPCChannel(sendsVersionMember: false)
    private let launch: AgentChatLaunch
    private let hasProjectFolder: Bool

    private var consumer: Task<Void, Never>?
    private var threadID: String?
    private var started = false
    private var exitedEmitted = false
    private var closed = false
    private var nextPermission = 1
    private enum PermissionKind { case command, fileChange, elicitation }
    private var permissions: [String: (id: AgentJSON, kind: PermissionKind, options: Set<String>)] = [:]
    private var tools: [String: AgentChatToolCall] = [:]
    private var toolOrder: [String] = []
    private nonisolated static let maxTrackedTools = 500
    public nonisolated static let maxPendingPermissions = 16

    private final class Turn {
        var id: String?
        /// (#1719) `cancel()` came before `turn/start` was answered: interrupt as soon as the turn has an id.
        var cancelRequested = false
        var finished: (status: String, message: String?)?
        var waiter: CheckedContinuation<(status: String, message: String?), Never>?
    }
    private var activeTurn: Turn?

    public init(launch: AgentChatLaunch, projectFolder: URL? = nil) {
        self.launch = launch
        self.hasProjectFolder = projectFolder != nil
        var captured: AsyncStream<AgentChatEvent>.Continuation!
        events = AsyncStream(bufferingPolicy: .unbounded) { captured = $0 }
        continuation = captured
    }

    deinit {
        if !exitedEmitted {
            continuation.yield(.exited(nil))
            continuation.finish()
        }
        consumer?.cancel()
    }

    // MARK: AgentChatClient

    public func start() async throws -> AgentChatAgentInfo {
        guard !closed else { throw AgentChatError.closed }  // (#1717)
        guard !started else { throw AgentChatError.protocolError("The agent was already started.") }
        started = true
        do {
            try channel.start(launch)
        } catch {
            finishEvents(status: nil)
            throw error
        }
        let stream = channel.messages
        consumer = Task { [weak self] in
            for await message in stream {
                guard let self else { break }
                await self.handle(message)
            }
        }
        let initialize: AgentJSON?
        do {
            initialize = try await call("initialize", [
                "clientInfo": ["name": "aere", "title": "Aere Browser", "version": "1"],
                "capabilities": ["experimentalApi": false],
            ], timeout: Self.initializeTimeout)
        } catch {
            await close()  // (#1718)
            throw error
        }
        channel.notify("initialized", nil)
        let agent = initialize?.object?["userAgent"] as? String
        // "aere/0.167.0 (Mac OS …)": the codex version follows the client's name.
        let version = agent.flatMap { $0.split(separator: " ").first?.split(separator: "/").last.map(String.init) }
        // No account = not signed in (the answer has `account` null / absent).
        if let account = try? await call("account/read", [:], timeout: Self.requestTimeout)?.object {
            if account["account"] == nil || account["account"] is NSNull {
                await close()  // (#1718)
                throw AgentChatError.notSignedIn("Codex isn't signed in. Run codex login in a terminal.")
            }
        }
        return AgentChatAgentInfo(name: "Codex", version: version, acceptsImages: false, acceptsEmbeddedContext: false)
    }

    public func newSession(_ options: AgentChatSessionOptions) async throws -> String {
        let server = options.mcpServer
        var params: [String: Any] = [
            "approvalPolicy": "on-request",
            "sandbox": (options.projectFolder != nil && hasProjectFolder) ? "workspace-write" : "read-only",
            "ephemeral": true,
            "config": ["mcp_servers": [server.name: [
                "command": server.command, "args": server.arguments, "env": server.environment,
            ] as [String: Any]]],
        ]
        if let cwd = options.projectFolder ?? launch.workingDirectory { params["cwd"] = cwd.path }
        if let model = options.model, !model.isEmpty { params["model"] = model }
        let answer = try await call("thread/start", params, timeout: Self.requestTimeout)
        guard let id = (answer?.object?["thread"] as? [String: Any])?["id"] as? String, !id.isEmpty else {
            throw AgentChatError.protocolError("codex didn't return a thread id.")
        }
        threadID = id
        return id
    }

    public func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
        guard let threadID else { throw AgentChatError.protocolError("No session yet.") }
        guard activeTurn == nil else { throw AgentChatError.protocolError("The agent is still answering.") }
        let turn = Turn()
        activeTurn = turn
        defer { activeTurn = nil }
        let text = content.map { item -> String in
            switch item {
            case .text(let text): return text
            case .resource(let uri, let title, _, let body): return "[\(title)] (\(uri))\n\(body)"
            }
        }.joined(separator: "\n\n")
        let answer: AgentJSON?
        do {
            answer = try await call("turn/start", [
                "threadId": threadID,
                "input": [["type": "text", "text": text, "text_elements": [] as [Any]]],
            ], timeout: nil)
        } catch let error as AgentRPCError {
            if AgentChatText.looksSignedOut(error.message) { throw AgentChatError.notSignedIn(AgentChatText.line(error.message)) }
            throw AgentChatError.protocolError(AgentChatText.line(error.message))
        }
        turn.id = ((answer?.object?["turn"] as? [String: Any])?["id"] as? String)
        if turn.cancelRequested, turn.finished == nil, let turnID = turn.id {
            _ = try? await call("turn/interrupt", ["threadId": threadID, "turnId": turnID], timeout: Self.requestTimeout)
        }
        let outcome: (status: String, message: String?)
        if let done = turn.finished {
            outcome = done
        } else {
            outcome = await withCheckedContinuation { turn.waiter = $0 }
        }
        switch outcome.status {
        case "interrupted":
            continuation.yield(.turnEnded(.cancelled))
            return .cancelled
        case "failed":
            let message = AgentChatText.line(outcome.message ?? "The turn failed.")
            if AgentChatText.looksSignedOut(message) { throw AgentChatError.notSignedIn(message) }
            throw AgentChatError.protocolError(message)
        default:
            continuation.yield(.turnEnded(.endTurn))
            return .endTurn
        }
    }

    public func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {
        guard let waiting = permissions.removeValue(forKey: requestID) else { return }
        reply(waiting, answer)
    }

    private func reply(_ waiting: (id: AgentJSON, kind: PermissionKind, options: Set<String>), _ answer: AgentChatPermissionAnswer) {
        var choice = "cancel"
        if case .selected(let optionID) = answer, waiting.options.contains(optionID) { choice = optionID }
        switch waiting.kind {
        case .command, .fileChange:
            channel.reply(to: waiting.id, result: ["decision": choice])
        case .elicitation:
            channel.reply(to: waiting.id, result: ["action": choice])
        }
    }

    public func cancel() async {
        for (key, waiting) in permissions {
            reply(waiting, .cancelled)
            permissions[key] = nil
        }
        activeTurn?.cancelRequested = true
        guard let threadID, let turnID = activeTurn?.id else { return }
        _ = try? await call("turn/interrupt", ["threadId": threadID, "turnId": turnID], timeout: Self.requestTimeout)
    }

    public func close() async {
        closed = true
        for (_, waiting) in permissions { reply(waiting, .cancelled) }
        permissions.removeAll()
        await channel.close()
        await consumer?.value
        if !exitedEmitted { finishEvents(status: nil) }
    }

    // MARK: Requests

    private func call(_ method: String, _ params: [String: Any], timeout: TimeInterval?) async throws -> AgentJSON? {
        do {
            return try await channel.request(method, params, timeout: timeout)
        } catch let error as AgentChatError where error == .closed {
            let tail = channel.process.stderrTail
            if AgentChatText.looksSignedOut(tail) {
                throw AgentChatError.notSignedIn(AgentChatText.line(tail.split(separator: "\n").last.map(String.init) ?? "Not signed in."))
            }
            throw error
        }
    }

    // MARK: Incoming

    private func handle(_ message: AgentRPCMessage) async {
        switch message {
        case .response(let id, let result, let error):
            channel.complete(id: id, result: result, error: error)
        case .notification(let method, let params):
            notification(method, params.object ?? [:])
        case .request(let id, let method, let params):
            serverRequest(id: id, method: method, params: params.object ?? [:])
        case .invalid(let reason):
            continuation.yield(.failed(AgentChatText.line(reason)))
        case .oversize:
            continuation.yield(.failed("The agent sent a line longer than 8 MiB; it was dropped."))
        case .exited(let status):
            channel.failAll(AgentChatError.closed)
            if let turn = activeTurn, turn.finished == nil {
                let done = (status: "failed", message: Optional("codex ended before the turn finished."))
                turn.finished = done
                turn.waiter?.resume(returning: done)
                turn.waiter = nil
            }
            permissions.removeAll()
            finishEvents(status: status)
        }
    }

    private func finishEvents(status: Int32?) {
        guard !exitedEmitted else { return }
        exitedEmitted = true
        continuation.yield(.exited(status))
        continuation.finish()
    }

    private func notification(_ method: String, _ params: [String: Any]) {
        switch method {
        case "item/agentMessage/delta":
            if let delta = params["delta"] as? String, !delta.isEmpty { continuation.yield(.messageChunk(delta)) }
        case "item/reasoning/textDelta", "item/reasoning/summaryTextDelta":
            if let delta = params["delta"] as? String, !delta.isEmpty { continuation.yield(.thoughtChunk(delta)) }
        case "item/started":
            if let item = params["item"] as? [String: Any], let call = tool(from: item, finished: false) {
                continuation.yield(.toolCall(call))
            }
        case "item/completed":
            if let item = params["item"] as? [String: Any], let call = tool(from: item, finished: true) {
                continuation.yield(.toolCallUpdate(call))
            }
        case "turn/plan/updated":
            let entries: [AgentChatPlanEntry] = (params["plan"] as? [[String: Any]] ?? []).prefix(50).compactMap {
                guard let step = $0["step"] as? String else { return nil }
                let status: AgentChatPlanEntry.Status
                switch $0["status"] as? String {
                case "inProgress": status = .inProgress
                case "completed": status = .completed
                default: status = .pending
                }
                return AgentChatPlanEntry(content: String(step.prefix(500)), status: status)
            }
            continuation.yield(.plan(entries))
        case "error":
            let retry = (params["willRetry"] as? Bool) ?? false
            if !retry, let error = params["error"] as? [String: Any], let message = error["message"] as? String {
                continuation.yield(.failed(AgentChatText.line(message)))
            }
        case "turn/completed":
            guard let turn = params["turn"] as? [String: Any] else { return }
            let status = (turn["status"] as? String) ?? "completed"
            let message = (turn["error"] as? [String: Any])?["message"] as? String
            let done = (status: status, message: message)
            guard let active = activeTurn else { return }
            if let id = active.id, let completed = turn["id"] as? String, id != completed { return }
            active.finished = done
            active.waiter?.resume(returning: done)
            active.waiter = nil
        default:
            break
        }
    }

    // MARK: Items → tool calls

    private func tool(from item: [String: Any], finished: Bool) -> AgentChatToolCall? {
        guard let type = item["type"] as? String, let id = item["id"] as? String else { return nil }
        var call = tools[id] ?? AgentChatToolCall(id: id, title: "", kind: type, status: .inProgress)
        switch type {
        case "commandExecution":
            call.title = AgentChatText.line((item["command"] as? String) ?? "Run a command")
            call.kind = "execute"
            call.detail = AgentChatText.compactJSON(["command": item["command"] as Any, "cwd": item["cwd"] as Any], limit: 4096)
            if let output = item["aggregatedOutput"] as? String { call.output = String(output.prefix(16 * 1024)) }
            call.status = Self.status(item["status"] as? String)
        case "fileChange":
            let paths = (item["changes"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            call.title = paths.isEmpty ? "Change files" : "Change " + paths.prefix(3).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
            call.kind = "edit"
            call.detail = paths.isEmpty ? nil : String(paths.joined(separator: "\n").prefix(4096))
            call.status = Self.status(item["status"] as? String)
        case "mcpToolCall":
            let server = (item["server"] as? String) ?? "mcp"
            call.title = AgentChatText.line("\(server).\((item["tool"] as? String) ?? "tool")")
            call.kind = "mcp"
            call.detail = AgentChatText.compactJSON(item["arguments"], limit: 4096)
            call.status = Self.status(item["status"] as? String)
            if let result = item["result"] as? [String: Any] {
                let texts = (result["content"] as? [[String: Any]] ?? []).compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }
                if !texts.isEmpty { call.output = String(texts.joined(separator: "\n").prefix(16 * 1024)) }
            } else if let error = item["error"] as? [String: Any], let message = error["message"] as? String {
                call.output = AgentChatText.line(message)
            }
        case "webSearch":
            call.title = AgentChatText.line("Search: " + ((item["query"] as? String) ?? ""))
            call.kind = "fetch"
            call.status = finished ? .completed : .inProgress
        case "dynamicToolCall":
            call.title = AgentChatText.line((item["tool"] as? String) ?? "Tool")
            call.kind = "other"
            call.detail = AgentChatText.compactJSON(item["arguments"], limit: 4096)
            call.status = Self.status(item["status"] as? String)
        default:
            return nil  // user / agent messages, reasoning, plan, … have their own events
        }
        if finished, call.status == .inProgress { call.status = .completed }
        if tools[id] == nil {
            toolOrder.append(id)
            if toolOrder.count > Self.maxTrackedTools { tools[toolOrder.removeFirst()] = nil }
        }
        tools[id] = call
        return call
    }

    private nonisolated static func status(_ text: String?) -> AgentChatToolStatus {
        switch text {
        case "completed": .completed
        case "failed", "declined": .failed
        case "inProgress": .inProgress
        default: .pending
        }
    }

    // MARK: Requests from codex

    private func serverRequest(id: AgentJSON, method: String, params: [String: Any]) {
        switch method {
        case "item/commandExecution/requestApproval":
            let itemID = (params["itemId"] as? String) ?? "command"
            var call = tools[itemID] ?? AgentChatToolCall(id: itemID, title: "", kind: "execute", status: .pending)
            if call.title.isEmpty { call.title = AgentChatText.line((params["command"] as? String) ?? "Run a command") }
            if let reason = params["reason"] as? String { call.detail = String(reason.prefix(4096)) }
            ask(id: id, kind: .command, call: call, options: Self.commandOptions)
        case "item/fileChange/requestApproval":
            let itemID = (params["itemId"] as? String) ?? "file"
            var call = tools[itemID] ?? AgentChatToolCall(id: itemID, title: "Change files", kind: "edit", status: .pending)
            if let reason = params["reason"] as? String { call.detail = String(reason.prefix(4096)) }
            ask(id: id, kind: .fileChange, call: call, options: Self.commandOptions)
        case "mcpServer/elicitation/request":
            // Only the approval form (no fields to fill in) is shown; anything else is declined.
            let schema = params["requestedSchema"] as? [String: Any]
            let fields = (schema?["properties"] as? [String: Any]) ?? [:]
            guard fields.isEmpty, (params["mode"] as? String) != "url" else {
                channel.reply(to: id, result: ["action": "decline"])
                return
            }
            let server = (params["serverName"] as? String) ?? "mcp"
            let message = AgentChatText.line((params["message"] as? String) ?? "Allow \(server) to continue?")
            let call = AgentChatToolCall(id: "elicitation-\(nextPermission)", title: message, kind: "mcp", status: .pending,
                                         detail: AgentChatText.line("Server: \(server)"))
            ask(id: id, kind: .elicitation, call: call, options: [
                .init(id: "accept", name: "Allow", kind: "allow_once"),
                .init(id: "decline", name: "Don't allow", kind: "reject_once"),
            ])
        case "item/permissions/requestApproval":
            channel.reply(to: id, result: ["permissions": [String: Any](), "scope": "turn"])
        case "item/tool/requestUserInput":
            channel.reply(to: id, result: ["answers": [String: Any]()])
        case "applyPatchApproval", "execCommandApproval":
            channel.reply(to: id, result: ["decision": "denied"])
        default:
            channel.replyError(to: id, code: -32601, message: "Method not found: \(method).")
        }
    }

    private nonisolated static let commandOptions: [AgentChatPermissionRequest.Option] = [
        .init(id: "accept", name: "Allow", kind: "allow_once"),
        .init(id: "acceptForSession", name: "Allow for this chat", kind: "allow_always"),
        .init(id: "decline", name: "Don't allow", kind: "reject_once"),
    ]

    private func ask(id: AgentJSON, kind: PermissionKind, call: AgentChatToolCall, options: [AgentChatPermissionRequest.Option]) {
        guard permissions.count < Self.maxPendingPermissions else {  // (#1716)
            reply((id, kind, []), .cancelled)
            return
        }
        let key = "perm-\(nextPermission)"
        nextPermission += 1
        permissions[key] = (id, kind, Set(options.map(\.id)))
        continuation.yield(.permissionRequest(AgentChatPermissionRequest(id: key, toolCall: call, options: options)))
    }
}
