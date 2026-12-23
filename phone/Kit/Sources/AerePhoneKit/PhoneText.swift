//
//  PhoneText.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) An agent's answer as blocks to draw, read by the Mac app's own parser. The text is the agent's, so it is
//  never trusted: no pictures, no HTML, and only web and mail links can be pressed.
//

import AereAgentKit
import Foundation

public enum PhoneBlock: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        /// "1.", or nil for a bullet.
        public var number: String?
        public var depth: Int
        /// Nil: it has no checkbox.
        public var isChecked: Bool?
        public var text: String
    }

    case heading(level: Int, String)
    case paragraph(String)
    case list([Item])
    case quote(String)
    case code(language: String, String)
    case table(header: [String], rows: [[String]])
    case rule

    public static func read(_ text: String, isStreaming: Bool = false) -> [PhoneBlock] {
        AgentPaneMarkdownParser.parse(text, finished: !isStreaming).map { block in
            switch block {
            case .heading(let level, let text): .heading(level: level, text)
            case .paragraph(let text): .paragraph(text)
            case .list(let items): .list(items.map { Item(number: $0.number, depth: $0.depth, isChecked: $0.checked, text: $0.text) })
            case .quote(let text): .quote(text)
            case .code(let language, let text): .code(language: language, text)
            case .table(let header, let rows, _): .table(header: header, rows: rows)
            case .rule: .rule
            }
        }
    }
}

public enum PhoneText {
    public static func mayOpen(_ url: URL) -> Bool { ["http", "https", "mailto"].contains(url.scheme?.lowercased()) }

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

    /// One step of an agent's work, in the words that say most.
    public static func step(_ tool: RemoteTool) -> String {
        let text = [tool.summary, tool.words, tool.title].lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        return RemoteNames.oneLine(text ?? "Used a tool")
    }

    /// "4 steps", "Thought for 12 s, 4 steps": an activity that is over, when the Mac sent no words for it.
    public static func activity(_ entry: RemoteEntry) -> String {
        guard let activity = entry.activity else { return entry.text }
        if activity.isRunning { return activity.tools.last { $0.status == "inProgress" || $0.status == "pending" }.map(step) ?? "Thinking" }
        if !entry.text.isEmpty { return entry.text }
        let count = activity.tools.count + max(0, activity.dropped)
        return count == 0 ? "Thought about it" : count == 1 ? "1 step" : "\(count) steps"
    }
}

extension RemoteNames {
    static func oneLine(_ text: String, limit: Int = 200) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit)) + "\u{2026}" : line
    }
}

/// What changed in a file, as lines.
public struct PhoneDiffLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case same, removed, added, skipped }
    public var kind: Kind
    public var text: String

    /// All that went and all that came, with a little of what is around it. Long unchanged parts are left out.
    public static func lines(old: String?, new: String, around: Int = 2) -> [PhoneDiffLine] {
        func split(_ text: String) -> [Substring] { text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false) }
        let before = split(old ?? ""), after = split(new)
        var start = 0
        while start < min(before.count, after.count), before[start] == after[start] { start += 1 }
        var end = 0
        while end < min(before.count, after.count) - start, before[before.count - 1 - end] == after[after.count - 1 - end] { end += 1 }
        var lines: [PhoneDiffLine] = []
        func add(_ kind: Kind, _ texts: some Sequence<Substring>) { lines += texts.map { PhoneDiffLine(kind: kind, text: String($0)) } }
        if start > around { lines.append(.init(kind: .skipped, text: "\u{2026}")) }
        add(.same, before[max(0, start - around)..<start])
        add(.removed, before[start..<before.count - end])
        add(.added, after[start..<after.count - end])
        add(.same, after[(after.count - end)..<min(after.count, after.count - end + around)])
        if end > around { lines.append(.init(kind: .skipped, text: "\u{2026}")) }
        return lines
    }
}
