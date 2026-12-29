//
//  AgentChatHeld.swift
//  Aere AgentKit
//
//  (2026-12-27) What the agent's own reviewer held back: in Auto, Codex checks by itself what it wants to do outside its
//  sandbox, and does without what its reviewer refuses (`item/autoApprovalReview/completed`, status "denied"; checked against
//  codex-cli 0.180.0). Its turn goes on, so this waits like a question that holds no turn. Allowed by the person, the same
//  review goes back to Codex (`thread/approveGuardianDeniedAction`, what its terminal's /approve sends), which then may try that
//  very thing again. That starts no turn, so a message has to follow.
//

import Foundation

nonisolated public struct AgentChatHeld: Sendable, Equatable {
    /// As the person is asked. Its `toolCall` has the step's id when the review was about a step.
    public var request: AgentChatPermissionRequest
    /// For `AgentChatClient.allowHeld`, as the agent takes it. It names its chat, so it holds after the program ended too.
    public var approval: Data
    /// It was about the whole step, which then didn't run (not about something a running command tried).
    public var isWholeStep: Bool
    /// What exactly it was about: tried again and refused again, it is the same.
    private var action: String

    /// The message that follows a yes. In Aere's words only: Codex's reviewer goes by what the person says, so nothing of the
    /// agent's stands in it, and it is no leave for anything that the review before it doesn't name.
    public static let goAhead = "Go ahead with what you were just told I allow, this once. Nothing else that was refused is allowed."

    public func isSame(as other: AgentChatHeld) -> Bool {
        func shown(_ held: AgentChatHeld) -> AgentChatToolCall { held.request.toolCall }
        return action == other.action && shown(self).input == shown(other).input && shown(self).diffs == shown(other).diffs
    }

    public static let options: [AgentChatPermissionRequest.Option] = [
        .init(id: "decline", name: "Don't allow", kind: "reject_once"),
        .init(id: "accept", name: "Allow once", kind: "allow_once"),
    ]
    /// Codex's word for a yes names the files of a change, not what changes, and of a tool only its name.
    private static let wider = ["applyPatch": "Allow these files once", "mcpToolCall": "Allow this tool once"]

    /// `steps`: the chat's steps by id. Nil: nothing was refused, or it can't be read (nothing half read is offered).
    init?(codexReview params: [String: Any], steps: [String: AgentChatToolCall]) {
        guard let review = params["review"] as? [String: Any], review["status"] as? String == "denied",
              let thread = params["threadId"] as? String, let id = params["reviewId"] as? String, !id.isEmpty,
              let action = params["action"] as? [String: Any], let type = action["type"] as? String else { return nil }
        let step = params["targetItemId"] as? String
        var call = AgentChatToolCall(id: step ?? id, title: "", kind: "execute", status: .failed)
        // (Asked about once more after it ran inside the sandbox: then it did run.)
        isWholeStep = step != nil && ["command", "applyPatch", "mcpToolCall"].contains(type) && !id.hasPrefix("sandbox-retry:")
        self.action = AgentChatText.compactJSON(action, limit: .max) ?? ""
        func text(_ key: String) -> String? { (action[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        switch type {
        case "command":
            guard let command = text("command").map(Self.unwrapped) else { return nil }
            call.title = AgentChatText.line(command)
            call.take(input: ["command": command, "cwd": text("cwd") ?? ""])
        case "execve":
            guard let program = text("program"), let words = action["argv"] as? [String], let called = words.first else { return nil }
            // Some programs do what the name they are called by says.
            func file(_ path: String) -> Substring? { path.split(separator: "/").last }
            let name = file(called) == file(program) ? [] : ["exec", "-a", called]
            let command = (name + [program] + words.dropFirst()).map(Self.quoted).joined(separator: " ")
            call.title = AgentChatText.line(command)
            call.take(input: ["command": command, "cwd": text("cwd") ?? ""])
        case "writeStdin":
            guard let typed = text("stdin") else { return nil }
            call.kind = "other"
            call.title = AgentChatText.line("Type into a running command: " + typed)
            // (What runs is in its step.)
            let running = step.flatMap { steps[$0] }.flatMap(Self.command)
            call.take(input: ["text": typed, "into": running.map(Self.unwrapped) ?? "", "cwd": text("cwd") ?? ""])
            if running == nil { call.isInputCut = true }
        case "applyPatch":
            let files = action["files"] as? [String] ?? []
            guard !files.isEmpty else { return nil }
            if let step, let known = steps[step] { call = known }
            call.kind = "edit"
            call.title = AgentChatText.line("Change " + files.joined(separator: ", "))
            call.paths = Array(files.prefix(20))
            if call.diffs.isEmpty || files.count > 20 { call.areChangesCut = true }
        case "networkAccess":
            guard let host = text("host") else { return nil }
            call.kind = "fetch"
            let port = (action["port"] as? Int).map { ":\($0)" } ?? ""
            call.title = AgentChatText.line("Connect to \(host)\(port)")
        case "mcpToolCall":
            guard let server = text("server"), let tool = text("toolName") else { return nil }
            call.kind = "mcp"
            call.title = AgentChatText.line("\(text("connectorName") ?? server).\(tool)")
            // What it would send is in its step.
            if let step, let known = steps[step] {
                (call.detail, call.input, call.isInputCut) = (known.detail, known.input, known.isInputCut)
            } else { call.isInputCut = true }
        case "requestPermissions":
            guard let wanted = AgentChatText.compactJSON(action["permissions"], limit: AgentChatToolCall.maxInputCharacters) else { return nil }
            call.kind = "other"
            call.title = "More access"
            call.take(input: wanted)
        default: return nil
        }
        call.giveReason((review["rationale"] as? String).map(AgentChatText.uncut))
        call.status = .failed
        call.permission = .refused
        call.output = nil
        guard let event = Self.event(id: id, params: params, review: review, action: action),
              let approval = try? JSONSerialization.data(withJSONObject: ["threadId": thread, "event": event]) else { return nil }
        self.approval = approval
        // What nobody could read whole can't be allowed.
        var options = Self.options.filter { $0.id == "decline" || !(call.isInputCut || call.areChangesCut) }
        if options.count > 1, let wider = Self.wider[type] { options[1].name = wider }
        request = AgentChatPermissionRequest(id: "held-" + id, toolCall: call, options: options)
        request.isHeld = true
    }

    /// The review as `thread/approveGuardianDeniedAction` wants it: the same in Codex's older spelling (`turn_id`, `apply_patch`).
    private static func event(id: String, params: [String: Any], review: [String: Any], action: [String: Any]) -> [String: Any]? {
        var event: [String: Any] = ["id": id, "status": "denied"]
        for key in ["turnId", "startedAtMs", "completedAtMs", "targetItemId", "decisionSource"] {
            if let value = params[key], !(value is NSNull) { event[snake(key)] = value }
        }
        for key in ["riskLevel", "userAuthorization", "rationale"] {
            if let value = review[key], !(value is NSNull) { event[snake(key)] = value }
        }
        guard var spelled = snakeKeys(action) as? [String: Any] else { return nil }
        for key in ["type", "source", "protocol"] { if let value = spelled[key] as? String { spelled[key] = snake(value) } }
        // Two it spells differently inside: a folder as an address, and files by `entries` alone (it says them twice).
        if spelled["type"] as? String == "write_stdin" {
            guard let folder = (spelled["cwd"] as? String).flatMap(fileAddress) else { return nil }
            spelled["cwd"] = folder
        }
        if var wanted = spelled["permissions"] as? [String: Any], var files = wanted["file_system"] as? [String: Any] {
            if files["entries"] is [Any] { (files["read"], files["write"]) = (nil, nil) } else { files["entries"] = nil }
            wanted["file_system"] = files
            spelled["permissions"] = wanted
        }
        event["action"] = spelled
        return event
    }

    /// What a step of the chat runs, if all of it was kept.
    private static func command(of step: AgentChatToolCall) -> String? {
        let input = (try? JSONSerialization.jsonObject(with: Data((step.input ?? step.detail ?? "").utf8))) as? [String: Any]
        return input?["command"] as? String
    }

    private static func fileAddress(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        return "file://" + path.utf8.map { byte in
            let isPlain = byte < 128 && (CharacterSet.alphanumerics.contains(Unicode.Scalar(byte)) || "-_.~/".utf8.contains(byte))
            return isPlain ? String(Unicode.Scalar(byte)) : String(format: "%%%02X", byte)
        }.joined()
    }

    private static func snakeKeys(_ value: Any) -> Any {
        if let object = value as? [String: Any] {
            return Dictionary(object.map { (snake($0.key), snakeKeys($0.value)) }, uniquingKeysWith: { first, _ in first })
        }
        if let list = value as? [Any] { return list.map(snakeKeys) }
        return value
    }

    static func snake(_ word: String) -> String {
        word.reduce(into: "") { $0 += $1.isUppercase ? "_" + $1.lowercased() : String($1) }
    }

    /// What a plain shell is given to run, without the shell: `/bin/zsh -lc 'git push'` is `git push`. Only where all of it is
    /// that one word; anything else stays as it is.
    public static func unwrapped(_ command: String) -> String {
        let words = command.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard words.count == 3, ["bash", "zsh", "sh"].flatMap({ ["/bin/" + $0, "/usr/bin/" + $0] }).contains(String(words[0])), ["-lc", "-c"].contains(words[1]) else { return command }
        var word = "", quote: Character?, rest = words[2]
        while let next = rest.popFirst() {
            switch (next, quote) {
            case ("'", "'"), ("\"", "\""): quote = nil
            case ("'", nil), ("\"", nil): quote = next
            case ("\\", nil), ("\\", "\""):
                guard let escaped = rest.popFirst(), "\"\\$`'!".contains(escaped), quote == nil || escaped != "'" && escaped != "!" else { return command }
                word.append(escaped)
            case (_, nil) where !(next.isASCII && (next.isLetter || next.isNumber || "-_./:=@%+,".contains(next))): return command
            case ("$", "\""), ("`", "\""), ("!", "\""): return command
            default: word.append(next)
            }
        }
        return quote == nil && !word.isEmpty ? word : command
    }

    /// A word of a command as a shell would take it.
    private static func quoted(_ word: String) -> String {
        let plain = word.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_./:=@%+,".unicodeScalars.contains($0)) }
        return plain && !word.isEmpty ? word : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
