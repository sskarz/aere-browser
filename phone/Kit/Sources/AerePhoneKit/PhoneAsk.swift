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
        /// Said about it: "Also: timeout: 600000".
        case note(String)
    }

    /// "run this", for "Let t4 run this?".
    public var verb: String
    /// "It will run exactly this on Mac mini".
    public var lead: String
    public var parts: [Part] = []
    /// The agent's own words for it.
    public var why: String?
    /// It didn't come whole.
    public var isCut = false
    /// In the agent's order. Those that last stay on the Mac (`RemotePhoneLimits`).
    public var allow: [RemoteAsk.Option] = []
    public var deny: RemoteAsk.Option?
    /// Something was left out of `allow`.
    public var hasMoreOnTheMac = false

    /// Where the Mac cuts a title (`AgentChatText.line`); a cut just after a word loses the space too. What else it cuts it says
    /// itself (`RemoteTool.isCut`).
    static let titleLimit = 299

    public init(_ ask: RemoteAsk, mac: String) {
        let tool = ask.tool
        let title = tool.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = (tool.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // With a reason in `detail` (Codex), the input stands apart.
        let whole = (tool.input ?? tool.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var input = Self.object(whole)
        let reason = tool.input != nil && Self.object(detail) == nil && !Self.looksLikeJSON(detail) ? detail : ""
        let kind = tool.kind.lowercased()
        (verb, lead) = switch kind {
        case "execute": ("run this", "It will run exactly this on \(mac)")
        case "edit": ("change this", "It will change this on \(mac)")
        case "delete": ("delete this", "It will delete this on \(mac)")
        case "move": ("move this", "It will move this on \(mac)")
        case "read": ("read this", "It will read this on \(mac)")
        case "search": ("search for this", "It will search on \(mac)")
        case "fetch": ("open this", "It will open this from \(mac)")
        default: ("do this", "It asks \(mac) for exactly this")
        }
        isCut = tool.isCut == true
        why = (!reason.isEmpty ? reason : tool.summary ?? input?["description"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }

        // The input has the command as it is; the title may be a shortened one.
        let command = kind == "execute" ? Self.command(in: input) : nil
        if let command {
            parts.append(.code(PhoneText.visible(command)))
            for name in Self.commandNames { input?[name] = nil }
            input?["description"] = nil
            if !Self.folded(command).hasPrefix(Self.folded(title)), !title.isEmpty { parts.append(.note("It calls this: " + PhoneText.visible(title))) }
        } else {
            if !title.isEmpty { parts.append(.code(PhoneText.visible(tool.words.map { $0 + "\n" + title } ?? title))) }
            // A shell's command only in the title has lost its line breaks there: "a # b" may be two lines.
            if title.count >= Self.titleLimit || (kind == "execute" && input == nil) { isCut = true }
        }
        for change in tool.changes ?? [] {
            let lines = PhoneDiffLine.lines(old: change.old, new: change.new).map { PhoneDiffLine(kind: $0.kind, text: PhoneText.visible($0.text)) }
            parts.append(.change(path: PhoneText.visible(change.path), lines: lines))
        }
        if let input {
            // The changes show what these say.
            let shown: Set<String> = tool.changes?.isEmpty == false ? ["old_string", "new_string", "content", "file_path", "edits", "patch"] : []
            let lines = input.keys.sorted().filter { !shown.contains($0) }.map { "\($0): \(Self.text(input[$0]))" }
            if !lines.isEmpty { parts.append(command == nil ? .code(PhoneText.visible(lines.joined(separator: "\n"))) : .note("Also: " + PhoneText.visible(lines.joined(separator: ", ")))) }
        } else if !whole.isEmpty, !["{}", "[]", "null", "\"\""].contains(whole), whole != title {
            // Codex puts its reason here when it changes files.
            parts.append(.note(PhoneText.visible(whole)))
            // JSON that can't be read was cut in the middle.
            if whole.hasPrefix("{"), Self.looksLikeJSON(whole) { isCut = true }
        }
        if parts.isEmpty || (kind == "edit" && input == nil && tool.changes?.isEmpty != false) { isCut = true }

        let usable = ask.options.filter { RemotePhoneLimits.mayAnswer(kind: $0.kind) }
        allow = isCut ? [] : usable.filter { $0.kind == "allow_once" }
        deny = usable.first { $0.kind == "reject_once" } ?? usable.first { $0.kind == "reject_always" }
        hasMoreOnTheMac = isCut || ask.options.contains { $0.kind.hasPrefix("allow") && $0.kind != "allow_once" }
    }

    private static let commandNames = ["command", "cmd", "CommandLine"]
    private static func looksLikeJSON(_ text: String) -> Bool { text.hasPrefix("{") || text.hasPrefix("[") }

    private static func object(_ text: String) -> [String: Any]? {
        guard text.hasPrefix("{"), text.hasSuffix("}") else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static func command(in input: [String: Any]?) -> String? {
        // Two of them: it isn't clear which one runs, so all of the input is shown.
        let given = commandNames.compactMap { input?[$0] }
        guard given.count == 1 else { return nil }
        if let text = given[0] as? String { return text.isEmpty ? nil : text }
        // ["bash", "-lc", "…"]: each part apart, so that none hides in another.
        return (given[0] as? [String]).flatMap { $0.isEmpty ? nil : $0.map { $0.contains(" ") ? "\u{201C}\($0)\u{201D}" : $0 }.joined(separator: " ") }
    }

    private static func text(_ value: Any?) -> String {
        if let text = value as? String { return text }
        guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func folded(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
