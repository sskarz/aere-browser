//
//  AgentOpenCodeFollow.swift
//  AereAgentKit
//
//  (PR 2, agent commands) OpenCode 2.6.1's ACP server answers a prompt that is one of its commands (`/review`, `/init`,
//  `/goal`, a custom command or an MCP prompt; not `/compact` and not a skill) as soon as the command is submitted:
//  `packages/cli/src/acp/turn.ts`, `execute`: `if (prompt.command) return "succeeded"`, and the turn's event feed is
//  closed with it. The command then runs in the same session with nothing sent over ACP, so a `/review` looked like it
//  did nothing (play-test, 2026-12-17). Its run is in OpenCode's own session store, which OpenCode's HTTP API reads:
//  `opencode api --standalone GET /api/session/<id>/message` (newest first; a run ends with a message of type `idle`
//  and its `outcome`). `ACPClient` follows such a command with it until that end, as the turn it is: the answer's text
//  and its tool calls come as the usual events, Stop interrupts it (`session/cancel` interrupts an idle OpenCode
//  session too). `--standalone` reads the store in a short-lived server of its own and starts no background service.
//

import Foundation

nonisolated public enum AgentOpenCodeFollow {
    /// How often the store is read while a command runs (tests make it shorter), and for how long at most.
    nonisolated(unsafe) public static var interval: Duration = .milliseconds(1500)
    static let longest: TimeInterval = 30 * 60
    static let readTimeout: TimeInterval = 20

    /// What was already turned into events: each message's text so far, each tool call's last state.
    public struct Seen {
        public init() {}
        var texts: [String: Int] = [:]
        var tools: [String: AgentChatToolStatus] = [:]
        var wroteText = false
    }

    /// The command's run from a page of messages (newest first): events for what is new since `seen`, and the run's end
    /// (`idle`) with its outcome when it came. Only messages made at or after `since` (ms since 1970) count.
    /// How long a stopped run's end is waited for.
    public static let stopGrace: TimeInterval = 5

    public static func events(from messages: [[String: Any]], since: Double, seen: inout Seen) -> (events: [AgentChatEvent], outcome: String?) {
        let step = run(from: messages, since: since, seen: &seen)
        return (step.events, step.outcome)
    }

    /// As `events(from:since:seen:)`, plus what OpenCode said went wrong when the run failed ("Free usage limit
    /// reached. …", its `error.message`).
    public static func run(from messages: [[String: Any]], since: Double, seen: inout Seen)
        -> (events: [AgentChatEvent], outcome: String?, error: String?) {
        var events: [AgentChatEvent] = []
        var outcome: String?
        var error: String?
        // Only an end after the command's own message counts: a run that ended just before it (within `since`'s slack)
        // isn't this one.
        var asked = false
        for message in messages.reversed() {
            guard let created = (message["time"] as? [String: Any])?["created"] as? Double, created >= since else { continue }
            switch message["type"] as? String {
            case "user":
                asked = true
                outcome = nil
                error = nil
            case "idle":
                guard asked else { continue }
                outcome = (message["outcome"] as? String) ?? "succeeded"
                error = ((message["error"] as? [String: Any])?["message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            case "assistant":
                let id = (message["id"] as? String) ?? "\(created)"
                for (index, part) in ((message["content"] as? [[String: Any]]) ?? []).enumerated() {
                    switch part["type"] as? String {
                    case "text":
                        let key = "\(id)#\(index)"
                        let text = (part["text"] as? String) ?? ""
                        let shown = seen.texts[key] ?? 0
                        guard text.count > shown else { continue }
                        seen.texts[key] = text.count
                        // A new piece of text after earlier ones is a new paragraph.
                        events.append(.messageChunk((shown == 0 && seen.wroteText ? "\n\n" : "") + String(text.dropFirst(shown))))
                        seen.wroteText = true
                    case "tool":
                        guard let call = toolCall(part) else { continue }
                        let before = seen.tools[call.id]
                        guard before != call.status else { continue }
                        seen.tools[call.id] = call.status
                        events.append(before == nil ? .toolCall(call) : .toolCallUpdate(call))
                    default:
                        continue
                    }
                }
            default:
                continue
            }
        }
        return (events, outcome, error)
    }

    /// One of OpenCode's tool parts as a tool call.
    public static func toolCall(_ part: [String: Any]) -> AgentChatToolCall? {
        guard let id = part["id"] as? String, let name = part["name"] as? String else { return nil }
        let state = (part["state"] as? [String: Any]) ?? [:]
        let input = (state["input"] as? [String: Any]) ?? [:]
        let status: AgentChatToolStatus
        switch state["status"] as? String {
        case "completed": status = .completed
        case "error", "failed": status = .failed
        case "running": status = .inProgress
        default: status = .pending
        }
        let kind: String
        var title = name
        switch name {
        case "shell", "bash":
            kind = "execute"
            if let command = input["command"] as? String { title = command }
        case "read":
            kind = "read"
            if let path = (input["filePath"] ?? input["path"]) as? String { title = "Read " + path }
        case "edit", "write", "patch", "apply_patch":
            kind = "edit"
            if let path = (input["filePath"] ?? input["path"]) as? String { title = "Edit " + path }
        case "grep", "glob", "list", "codesearch":
            kind = "search"
        case "webfetch", "websearch":
            kind = "fetch"
        default:
            kind = "other"
        }
        var call = AgentChatToolCall(id: "opencode-" + id, title: AgentChatText.line(title), kind: kind, status: status,
                                     detail: AgentChatText.compactJSON(input, limit: 4096))
        let output = ((state["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        if !output.isEmpty { call.output = String(output.prefix(16 * 1024)) }
        return call
    }

    /// `opencode api --standalone GET /api/session/<id>/message`: the session's newest messages, or nil when OpenCode
    /// couldn't say (no such command in this version, the store unreadable).
    static func messages(program: URL, environment: [String: String], folder: URL?, session: String) async -> [[String: Any]]? {
        guard session.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
        let process = Process()
        process.executableURL = program
        process.arguments = ["api", "--standalone", "GET", "/api/session/\(session)/message"]
        process.environment = environment
        if let folder { process.currentDirectoryURL = folder }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let data: Data? = await withCheckedContinuation { done in
            let reader = Task.detached { output.fileHandleForReading.readDataToEndOfFile() }
            process.terminationHandler = { _ in
                Task { done.resume(returning: await reader.value) }
            }
            do {
                try process.run()
            } catch {
                reader.cancel()
                try? output.fileHandleForWriting.close()
                done.resume(returning: nil)
                return
            }
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + readTimeout) { if process.isRunning, process.processIdentifier == pid { process.terminate() } }
        }
        guard let data, process.terminationStatus == 0,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["data"] as? [[String: Any]]
    }
}
