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

    /// Where AereAgentKit cuts what an agent sends (`AgentChatText.line`, and a call's input). A cut just after a word loses
    /// the space too.
    static let titleLimit = 299, inputLimit = 4_096

    public init(_ ask: RemoteAsk, mac: String) {
        let tool = ask.tool
        let title = tool.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = (tool.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var input = Self.object(detail)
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
        why = (tool.summary ?? input?["description"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }

        // The input has the command as it is; the title may be a shortened one.
        let command = kind == "execute" ? Self.command(in: input) : nil
        if let command {
            parts.append(.code(PhoneText.visible(command)))
            input?["command"] = nil
            input?["description"] = nil
            if !Self.folded(command).hasPrefix(Self.folded(title)), !title.isEmpty { parts.append(.note("It calls this: " + PhoneText.visible(title))) }
        } else {
            if !title.isEmpty { parts.append(.code(PhoneText.visible(tool.words.map { $0 + "\n" + title } ?? title))) }
            isCut = title.count >= Self.titleLimit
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
        } else if !detail.isEmpty, !["{}", "[]", "null", "\"\""].contains(detail), detail != title {
            // Codex puts its reason here.
            parts.append(.note(PhoneText.visible(detail)))
        }
        // Cut in the middle, JSON can't be read any more, and it is as long as it may get.
        if detail.count >= Self.inputLimit - 1 { isCut = true }
        if parts.isEmpty { isCut = true }

        let usable = ask.options.filter { RemotePhoneLimits.mayAnswer(kind: $0.kind) }
        allow = isCut ? [] : usable.filter { $0.kind == "allow_once" }
        deny = usable.first { $0.kind == "reject_once" } ?? usable.first { $0.kind == "reject_always" }
        hasMoreOnTheMac = isCut || ask.options.contains { $0.kind.hasPrefix("allow") && $0.kind != "allow_once" }
    }

    private static func object(_ text: String) -> [String: Any]? {
        guard text.hasPrefix("{"), text.hasSuffix("}") else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static func command(in input: [String: Any]?) -> String? {
        if let text = input?["command"] as? String { return text.isEmpty ? nil : text }
        // ["bash", "-lc", "…"]: each part apart, so that none hides in another.
        return (input?["command"] as? [String]).flatMap { $0.isEmpty ? nil : $0.map { $0.contains(" ") ? "\u{201C}\($0)\u{201D}" : $0 }.joined(separator: " ") }
    }

    private static func text(_ value: Any?) -> String {
        if let text = value as? String { return text }
        guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func folded(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
