//
//  AgentPickUp.swift
//  AereAgentKit
//
//  (2026-12-27) Where another agent picks a chat up: the note it gets about what was said before (`BrowserWindowController.handOffNote`
//  writes it), read back into the few short rows the chat shows of it. The chat itself has one line, "Codex picks up": `AgentPickUpRow` on
//  the Mac, `PickUpLine` in Aere Agents on an iPhone.
//

import Foundation

nonisolated public struct AgentPickUp: Equatable, Sendable {
    // MARK: The note's own words

    public static let start = "Picking up from \""
    public static let workIn = "Work in "
    public static let asked = "What it was asked:\n"
    public static let askedLast = "What it was asked last:\n"
    public static let gotTo = "Where it got to:\n"
    public static let summary = "This is only a summary: "
    public static let unread = "What was said there can't be read: "
    /// How it ends when a message follows in the same turn: the person's, or in a project whoever's comes first.
    public static let personFollows = "What the person writes next comes right after this note."
    public static let messageFollows = "The next message comes right after this note."
    /// How it ends when the agent is to go on by itself.
    public static let carryOn = "Please carry on from here."
    /// The same when the one before couldn't open the chat: there is nothing to go on with.
    public static let askFirst = "Ask what to go on with."
    public static let endings = [personFollows, messageFollows, carryOn, askFirst]

    private static let parts = [asked, askedLast, gotTo, summary, unread]

    /// What was said, as the note quotes it: it can't look like the note's next part, and so not end the note early.
    public static func quoted(_ text: String) -> String {
        parts.reduce(text) { $0.replacingOccurrences(of: "\\n{2,}(?=\(NSRegularExpression.escapedPattern(for: $1)))", with: "\n", options: .regularExpression) }
    }

    // MARK: What it says

    /// The agent before, as the note names it ("Claude Code").
    public var agent: String?
    /// What the chat was asked first and last, where its agent got to, and where it works.
    public var asked: String?
    public var last: String?
    public var gotTo: String?
    public var folder: String?
    /// The agent before couldn't open the chat: nothing of it went along.
    public var isUnread = false

    /// Nil: `note` is no such note.
    public init?(note: String) {
        guard note.hasPrefix(Self.start) else { return nil }
        let first = note.prefix { !$0.isNewline }
        if first.hasSuffix(")."), let open = first.lastIndex(of: "(") {
            let name = first[first.index(after: open)...].dropLast(2)
            agent = name.isEmpty ? nil : String(name)
        }
        // What was asked can hold blank lines: a part ends where the next one of the note begins, not at the next blank line.
        let marks = Self.parts.map { "\n\n" + $0 }
        var rest = note[first.endIndex...]
        func part(_ mark: String) -> String? {
            guard let begins = rest.range(of: mark) else { return nil }
            // (Only those that come after it, so what was asked can't hide the rest by quoting an earlier one.)
            let later = marks.drop { $0 != mark }.dropFirst().compactMap { rest.range(of: $0, range: begins.upperBound..<rest.endIndex)?.lowerBound }
            let end = later.min() ?? rest.endIndex
            defer { rest = rest[end...] }
            let words = rest[begins.upperBound..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            return words.isEmpty ? nil : words
        }
        let place = "\n\n" + Self.workIn
        if rest.hasPrefix(place) {
            let line = rest.dropFirst(place.count).prefix { !$0.isNewline }
            folder = line.hasSuffix(".") ? String(line.dropLast()) : String(line)
            rest = rest[line.endIndex...]
        }
        isUnread = rest.hasPrefix("\n\n" + Self.unread)
        guard !isUnread else { return }
        asked = part(marks[0])
        last = part(marks[1])
        gotTo = part(marks[2])
    }

    public enum Row: String, CaseIterable, Sendable {
        case asked, last, gotTo, folder

        public var label: String {
            switch self {
            case .asked: "Asked"
            case .last: "Last"
            case .gotTo: "Got to"
            case .folder: "Folder"
            }
        }
    }

    /// The rows it opens to, each in one paragraph. `home`: written as "~".
    public func rows(home: String? = nil) -> [(row: Row, text: String)] {
        Row.allCases.compactMap { row in
            let text = switch row {
            case .asked: asked
            case .last: last
            case .gotTo: isUnread ? "\(agent ?? "The agent before") couldn't open what was said." : gotTo.map(Self.plain)
            // (A folder that Aere made for a project without one says nothing to the person: a long made-up name.)
            case .folder: folder.flatMap { $0.contains("/scratch/project-") ? nil : Self.short($0, home: home) }
            }
            return text.map { (row, $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")) }
        }
    }

    /// An agent's Markdown as the words alone: a row has no room for headings, lists, tables or pictures, and their marks would stand in it.
    private static func plain(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("```"), !line.hasPrefix("~~~") else { return nil }
            guard line.hasPrefix("|") else { return line.replacingOccurrences(of: #"^(#{1,6}\s+|[-*+]\s+|>\s*)"#, with: "", options: .regularExpression) }
            let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return cells.allSatisfy { $0.allSatisfy("-:".contains) } ? nil : cells.joined(separator: ", ") + "."
        }
        let marks = [(#"!\[[^\]]*\]\([^)]*\)"#, ""), (#"\[([^\]]+)\]\([^)]*\)"#, "$1"), (#"\*\*(.+?)\*\*"#, "$1"),
                     (#"(?<![\w*])\*([^*\s][^*]*)\*(?![\w*])"#, "$1"), ("`+", "")]
        return marks.reduce(lines.joined(separator: "\n")) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
    }

    private static func short(_ path: String, home: String?) -> String {
        guard let home, !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    /// Where the note ends in `text`, which may go on with the message that went with it. Nil: it doesn't begin with one.
    public static func end(in text: String) -> String.Index? {
        guard text.hasPrefix(start) else { return nil }
        // What was asked may have the same words: the note's own come after its line about the summary.
        let from = [summary, unread].compactMap { text.range(of: "\n\n" + $0)?.lowerBound }.min() ?? text.startIndex
        return endings.compactMap { text.range(of: $0, range: from..<text.endIndex)?.upperBound }.min()
    }

    /// "Codex picks up".
    public static func line(_ agent: String) -> String { "\(agent) picks up" }

    // MARK: Whom to pick

    /// Who gets what was said once an agent is picked for a chat that has begun: this under the agents, and each with who makes it.
    public static let footnote = "The one you pick reads this chat."
    /// By the agent's kind ("claude").
    public static func maker(of kind: String) -> String? {
        switch kind {
        case "claude": "Anthropic"
        case "codex": "OpenAI"
        case "antigravity": "Google"
        case "copilot": "GitHub"
        case "opencode": "Your provider"
        default: nil
        }
    }
}
