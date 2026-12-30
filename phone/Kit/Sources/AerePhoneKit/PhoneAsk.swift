//
//  PhoneAsk.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) What an agent wants to be allowed, as the phone shows it before the person says yes. All of it, word for
//  word: a command isn't shortened, characters that don't show are written out, and what the Mac itself sent only in part
//  can't be allowed from here.
//

import AereAgentKit
import Foundation

public struct PhoneAsk: Equatable, Sendable {
    public enum Part: Equatable, Sendable {
        /// A command, an address, a tool's input.
        case code(String)
        case change(path: String, lines: [PhoneDiffLine])
        /// A plan to approve, as Markdown.
        case plan(String)
        /// Said about it: "Also: timeout: 600000".
        case note(String)
    }

    /// "run this", for "Let it run this?".
    public var verb: String
    public var parts: [Part] = []
    /// The agent's own words for it.
    public var why: String?
    /// It didn't come whole.
    public var isCut = false
    /// Once first, then what allows it for good. Of a plan in the agent's order.
    public var allow: [RemoteAsk.Option] = []
    public var deny: RemoteAsk.Option?
    /// Its answers say what comes after the plan ("Yes, manually approve edits"), so they keep the agent's words.
    public var isPlan: Bool { parts.contains { if case .plan = $0 { true } else { false } } }
    /// The agent's own reviewer refused it, and the agent went on without it.
    public var isHeld = false
    /// This answer allows more than this one time.
    public static func lasts(_ option: RemoteAsk.Option) -> Bool { option.kind != "allow_once" }
    /// Aere there asks whether the chat may work on this machine.
    public var machine: String?
    /// Something was left out of `allow`.
    public var hasMoreOnTheMac = false

    /// Where the Mac cuts a title (`AgentChatText.line`); a cut just after a word loses the space too. What else it cuts it says
    /// itself (`RemoteTool.isCut`).
    static let titleLimit = 299

    /// `takesLasting`: that Mac lets a phone allow it for good (`PhoneLink.takesFreeModes`).
    public init(_ ask: RemoteAsk, takesLasting: Bool = false) {
        var tool = ask.tool
        let hasWholePlan = tool.takePlanFromDetail()
        let title = tool.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = (tool.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let machine = ask.machine {
            // Aere's own question, in Aere's words.
            (verb, self.machine) = ("work there", PhoneText.visible(machine))
            parts = [.note("Commands there run as you, without asking.")] + (detail.isEmpty ? [] : [.code(PhoneText.visible(detail))])
            isCut = tool.isCut == true
            answers(ask, takesLasting)
            return
        }
        // With a reason in `detail` (Codex), the input stands apart.
        let whole = (tool.input ?? tool.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var input = RemoteAskText.object(whole)
        let reason = tool.input != nil && RemoteAskText.object(detail) == nil && !Self.looksLikeJSON(detail) ? detail : ""
        let kind = tool.kind.lowercased()
        verb = switch kind {
        case "execute": "run this"
        case "edit": "change this"
        case "delete": "delete this"
        case "move": "move this"
        case "read": "read this"
        case "search": "search for this"
        case "fetch": "open this"
        default: "do this"
        }
        isHeld = ask.isHeld == true
        isCut = tool.isCut == true || !hasWholePlan
        if tool.plan != nil { verb = "go ahead with its plan" }
        why = (!reason.isEmpty ? reason : tool.summary ?? input?["description"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }

        // The page says where the chat works.
        if ask.isHere == true { input?["cwd"] = nil }
        // The input has the command as it is; the title may be a shortened one.
        let command = kind == "execute" ? RemoteAskText.command(in: input) : nil
        if let command {
            parts.append(.code(PhoneText.visible(command)))
            for name in RemoteAskText.commandNames { input?[name] = nil }
            input?["description"] = nil
            if !Self.folded(command).hasPrefix(Self.folded(title)), !title.isEmpty { parts.append(.note("It calls this: " + PhoneText.visible(title))) }
        } else if let plan = tool.plan {
            parts.append(.plan(PhoneText.visible(plan.replacingOccurrences(of: "\r\n", with: "\n"))))
            // Where the agent keeps it.
            input?["planFilePath"] = nil
        } else {
            if !title.isEmpty { parts.append(.code(PhoneText.visible(tool.words.map { $0 + "\n" + title } ?? title))) }
            // A shell's command only in the title has lost its line breaks there: "a # b" may be two lines.
            if title.count >= Self.titleLimit || (kind == "execute" && input == nil) { isCut = true }
        }
        for change in tool.changes ?? [] {
            let lines = PhoneDiffLine.lines(change).map { PhoneDiffLine(kind: $0.kind, text: PhoneText.visible($0.text)) }
            parts.append(.change(path: PhoneText.visible(change.path), lines: lines))
        }
        if let input {
            // The changes show what these say.
            let shown: Set<String> = tool.changes?.isEmpty == false ? ["old_string", "new_string", "content", "file_path", "edits", "patch"] : []
            let lines = input.keys.sorted().filter { !shown.contains($0) }.map { "\($0): \(Self.text(input[$0]))" }
            if !lines.isEmpty, tool.plan != nil { parts.append(.note("Sent with the plan:")) }
            if !lines.isEmpty { parts.append(command == nil ? .code(PhoneText.visible(lines.joined(separator: "\n"))) : .note("Also: " + PhoneText.visible(lines.joined(separator: ", ")))) }
        } else if !whole.isEmpty, !["{}", "[]", "null", "\"\""].contains(whole), whole != title {
            // Codex puts its reason here when it changes files.
            parts.append(.note(PhoneText.visible(whole)))
            // JSON that can't be read was cut in the middle.
            if whole.hasPrefix("{"), Self.looksLikeJSON(whole) { isCut = true }
        }
        if parts.isEmpty || (kind == "edit" && input == nil && tool.changes?.isEmpty != false) { isCut = true }

        answers(ask, takesLasting)
    }

    /// "Let it run this?". `agent`: its name, where there is room for it.
    public func heading(_ agent: String = "It") -> String {
        if let machine { return "Let this chat work on \(machine)?" }
        return isHeld ? "\(agent) held this back" : "Let it \(verb)?"
    }

    private mutating func answers(_ ask: RemoteAsk, _ takesLasting: Bool) {
        let usable = ask.options.filter { RemotePhoneLimits.mayAnswer(kind: $0.kind) }
        let once = usable.filter { $0.kind == "allow_once" }, lasting = takesLasting ? usable.filter { $0.kind == "allow_always" } : []
        allow = isCut ? [] : ask.tool.plan != nil ? usable.filter { once.contains($0) || lasting.contains($0) } : once + lasting
        deny = usable.first { $0.kind == "reject_once" } ?? usable.first { $0.kind == "reject_always" }
        hasMoreOnTheMac = isCut || ask.options.contains { option in option.kind.hasPrefix("allow") && !once.contains(option) && !lasting.contains(option) }
    }

    private static func looksLikeJSON(_ text: String) -> Bool { text.hasPrefix("{") || text.hasPrefix("[") }

    private static func text(_ value: Any?) -> String {
        if let text = value as? String { return text }
        guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func folded(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
