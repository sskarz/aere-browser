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
        RemoteAskText.visible(text)
    }

    /// One step of an agent's work, in the words that say most.
    public static func step(_ tool: RemoteTool) -> String {
        let text = [tool.summary, tool.words, tool.title].lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        return RemoteNames.oneLine(text ?? "Used a tool")
    }

    /// What the person has to do at the Mac, where nothing here can answer it: its browser waits for a site, or a folder brings tools
    /// of its own. Nil: nothing, or it is a question with a page.
    public static func waitsAtTheMac(_ state: RemoteChatState) -> String? {
        guard state.status == "needsYou", state.ask == nil else { return nil }
        let what = state.line.split(separator: "\u{00B7}", maxSplits: 1).dropFirst().first?.trimmingCharacters(in: .whitespaces) ?? ""
        return what.isEmpty ? "Its browser asks about a site, a download or a sign-in." : what
    }

    /// A turn runs there, or waits for its place: there is something to stop. Not for work left in the background, nor for a question
    /// after the turn.
    public static func canStop(_ state: RemoteChatState) -> Bool { state.turnSeconds != nil || state.status == "waiting" }

    /// The end of what a step printed, where it says how it went.
    public static func output(_ tool: RemoteTool, lines most: Int = 12) -> String? {
        let text = (tool.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lines = text.split(omittingEmptySubsequences: false) { $0.isNewline }
        return (lines.count > most ? "\u{2026}\n" : "") + lines.suffix(most).joined(separator: "\n")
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
        // Windows' "\r\n" is one character of its own.
        func split(_ text: String) -> [Substring] { text.isEmpty ? [] : text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" } }
        let before = split(old ?? ""), after = split(new)
        if old == nil, let read = unified(after) { return read }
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
        // Nothing of it shows in the lines above.
        if let old, before.count > 1, after.count > 1, old.contains("\r\n") != new.contains("\r\n") {
            lines.append(.init(kind: .skipped, text: "The line ends change in the whole file"))
        }
        return lines
    }

    /// Codex sends no old text, but a change as `diff -u` writes it: "@@ -1,3 +1,3 @@", then a sign before each line. Nil: it is
    /// none, so a new file. A line that has no sign is shown as it came.
    private static func unified(_ all: [Substring]) -> [PhoneDiffLine]? {
        var rest = all.drop { $0.isEmpty }
        if rest.first?.hasPrefix("--- ") == true, rest.dropFirst().first?.hasPrefix("+++ ") == true { rest = rest.dropFirst(2) }
        guard rest.first?.hasPrefix("@@ -") == true else { return nil }
        while rest.last?.isEmpty == true { rest.removeLast() }
        return rest.map { line in
            switch line.first {
            case "+": PhoneDiffLine(kind: .added, text: String(line.dropFirst()))
            case "-": PhoneDiffLine(kind: .removed, text: String(line.dropFirst()))
            case " ": PhoneDiffLine(kind: .same, text: String(line.dropFirst()))
            case nil: PhoneDiffLine(kind: .same, text: "")
            case "@" where line.hasPrefix("@@ -"):
                // After the second "@@" stands which part of the file it is.
                PhoneDiffLine(kind: .skipped, text: line.dropFirst(4).range(of: " @@").map { "\u{2026}" + line[$0.upperBound...] } ?? String(line))
            default: PhoneDiffLine(kind: .skipped, text: String(line))
            }
        }
    }
}
