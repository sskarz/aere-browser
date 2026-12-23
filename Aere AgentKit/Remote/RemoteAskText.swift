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

    /// One line for an alert. `input`: the tool's, as JSON. A command as it is; anything else in quotes, as the agent's words.
    public static func line(kind: String, title: String, input: String?) -> String {
        let title = visible(title.trimmingCharacters(in: .whitespacesAndNewlines))
        if kind.lowercased() == "execute", let command = command(in: input.flatMap { object($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
            // A second line doesn't look like the end of the first.
            return "Wants to run: " + visible(command).split(whereSeparator: \.isNewline).joined(separator: " \u{21B5} ")
        }
        let what = switch kind.lowercased() {
        case "execute": "run a command"
        case "edit": "change a file"
        case "delete": "delete something"
        case "move": "move something"
        case "read": "read something"
        case "search": "search"
        case "fetch": "open an address"
        default: "do something"
        }
        return title.isEmpty ? "Wants to \(what)" : "Wants to \(what): \u{201C}\(title)\u{201D}"
    }
}
