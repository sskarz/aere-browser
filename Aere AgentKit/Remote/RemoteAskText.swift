//
//  RemoteAskText.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-23) What an agent wants to do, in letters that can be trusted: on the phone's page about it (`PhoneAsk`) and in
//  an alert (`RemoteHostAlerts`).
//

import Foundation

nonisolated public enum RemoteAskText {
    /// Where agents put the command in a tool's input.
    public static let commandNames = ["command", "cmd", "CommandLine"]

    public static func object(_ text: String) -> [String: Any]? {
        guard text.hasPrefix("{"), text.hasSuffix("}") else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    /// Whether a tool's input (its detail, where that is all of it) names just this folder to run in. (`RemoteAsk.isHere`)
    public static func isHere(_ input: String?, folder: String?) -> Bool {
        guard let input, let folder, !folder.isEmpty, let named = object(input)?["cwd"] as? String else { return false }
        // (Byte by byte: two ways to write an é are two folders on Linux.)
        return named.utf8.elementsEqual(folder.utf8)
    }

    /// The command itself. A title is the agent's own words for it, which may be others. Nil: there is none, or several.
    public static func command(in input: [String: Any]?) -> String? {
        // Two of them: it isn't clear which one runs, so all of the input is shown.
        let given = commandNames.compactMap { input?[$0] }
        guard given.count == 1 else { return nil }
        if let text = given[0] as? String { return text.isEmpty ? nil : text }
        // ["bash", "-lc", "…"]: each part apart, so that none hides in another.
        return (given[0] as? [String]).flatMap { $0.isEmpty ? nil : $0.map { $0.contains(" ") ? "\u{201C}\($0)\u{201D}" : $0 }.joined(separator: " ") }
    }

    /// `text` with every character that wouldn't show, or that turns the text around, written out: "⟨U+202E⟩". For what the
    /// person is asked to allow.
    public static func visible(_ text: String) -> String {
        guard !text.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F || $0 == 0x0A || $0 == 0x09 }) else { return text }
        return text.reduce(into: "") { out, character in
            // The joiners inside an emoji belong to it.
            let isEmoji = character.unicodeScalars.count > 1 && character.unicodeScalars.first?.properties.isEmoji == true && character.unicodeScalars.first?.isASCII == false
            for scalar in character.unicodeScalars { add(scalar, to: &out, inEmoji: isEmoji) }
        }
    }

    private static func add(_ scalar: Unicode.Scalar, to out: inout String, inEmoji: Bool) {
        let isJoiner = inEmoji && [0x200D, 0xFE0F].contains(scalar.value)
        let isOddSpace = scalar.properties.generalCategory == .spaceSeparator && scalar != " "
        let hides = !isJoiner && (isOddSpace || scalar.properties.isDefaultIgnorableCodePoint || scalar.value == 0x2800 || AgentChatQuestion.hidesText(String(scalar)))
        if hides { out += "\u{27E8}U+" + String(format: "%04X", scalar.value) + "\u{27E9}" } else { out.unicodeScalars.append(scalar) }
    }

    /// What a notification says when an agent waits (2026-12-29): who, and roughly what for. The command itself stands on the card a
    /// tap opens, where it can be allowed. Only `chat`, its name, may be an agent's words: it stands in quotes.
    /// `what`: "run a command", in Aere's words. Nil: whatever `kind` is. `isHeld`: the agent went on without it (`AgentChatHeld`).
    public static func notice(agent: String, kind: String, what: String? = nil, isHeld: Bool = false, chat: String) -> (title: String, line: String) {
        let built = noticeWithTruncation(agent: agent, kind: kind, what: what, isHeld: isHeld, chat: chat)
        return (built.title, built.line)
    }

    /// Same wording as `notice`, plus an explicit `isTruncated` flag covering every shortening step (including quoted chat names).
    public static func noticeWithTruncation(agent: String, kind: String, what: String? = nil, isHeld: Bool = false, chat: String) -> (title: String, line: String, isTruncated: Bool) {
        let what = what ?? self.what(kind), quotedChat = quotedWithTruncation(chat)
        return (
            isHeld ? "\(agent) held a step back" : "\(agent) needs your approval",
            "It \(isHeld ? "wanted" : "wants") to \(what)\(quotedChat.text.isEmpty ? "" : " in " + quotedChat.text).",
            quotedChat.isTruncated
        )
    }

    /// What an agent wrote, a chat's name say, in quotes that it can't close itself. Empty: there is nothing.
    public static func quoted(_ text: String, limit: Int = 60) -> String {
        quotedWithTruncation(text, limit: limit).text
    }

    /// Same as `quoted`, also reporting whether `text` was shortened to fit `limit`.
    public static func quotedWithTruncation(_ text: String, limit: Int = 60) -> (text: String, isTruncated: Bool) {
        let shown = visible(text)
        let full = AgentStepWords.oneLine(shown, limit: nil)
        let shortened = AgentStepWords.oneLine(shown, limit: limit)
        let isTruncated = shortened != full
        // (By scalar: a mark with an accent on it is another character.)
        let name = String(String.UnicodeScalarView(shortened.unicodeScalars.map { quotes.contains($0) ? "'" : $0 }))
        return (name.isEmpty ? "" : "\u{201C}\(name)\u{201D}", isTruncated)
    }
    private static let quotes: Set<Unicode.Scalar> = ["\"", "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{275D}", "\u{275E}", "\u{2760}", "\u{301D}", "\u{301E}", "\u{301F}", "\u{FF02}"]

    private static func what(_ kind: String) -> String {
        switch kind.lowercased() {
        case "execute": "run a command"
        case "edit": "change a file"
        case "delete": "delete something"
        case "move": "move something"
        case "read": "read something"
        case "search": "search for something"
        case "fetch": "open a website"
        default: "do something"
        }
    }
}

extension RemoteTool {
    /// (Plan card) For what is sent: an Aere from before `plan` (betas 46 to 48) shows the input, so the plan stands there too.
    nonisolated public mutating func putPlanInDetail() {
        guard let plan else { return }
        var input = detail.flatMap(RemoteAskText.object) ?? [:]
        input["plan"] = plan
        detail = Self.json(input)
    }

    /// (Plan card) For what arrives: the plan in `plan` and the rest in `detail`, also from an older Aere. False: only a part of
    /// what it sends is here, so it can't be approved here.
    nonisolated public mutating func takePlanFromDetail() -> Bool {
        guard kind == "switch_mode", let whole = input ?? detail else { return true }
        if var fields = RemoteAskText.object(whole), let inside = fields["plan"] as? String,
           plan != nil || inside.contains(where: { !$0.isWhitespace }) {
            fields["plan"] = nil
            plan = plan ?? inside
            detail = fields.isEmpty ? nil : Self.json(fields)
            input = nil
            return isCut != true
        }
        // An older Aere cuts the input without a word: what can't be read as a whole isn't one.
        return isCut != true && (plan != nil || !whole.hasPrefix("{") || RemoteAskText.object(whole) != nil)
    }

    private nonisolated static func json(_ fields: [String: Any]) -> String? {
        (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) }
    }
}
