//
//  ProjectShellPlace.swift
//  Aere Browser
//
//  (2026-12-29) Which folder an agent's command runs in when the agent doesn't say (Claude Code): the chat's, as long as nothing
//  the agent ran could have taken its shell somewhere else. The rules for a project's commands go by it (`ProjectCoordinator.rule`).
//  Aere only reads the steps that the agent reports. What it can't read counts as having left.
//

import AereAgentKit
import Foundation

nonisolated struct ProjectShellPlace: Sendable {
    /// Once left, a shell counts as elsewhere for the rest of the chat.
    private(set) var hasLeft = false
    /// Steps that haven't ended and leave the folder, or don't say yet what they run.
    private var open: Set<String> = []
    /// The step read last: an agent sends the same one with every bit of its output.
    private var last: (id: String, kind: String, input: String?)?
    private static let maxOpen = 100
    /// A longer command isn't read (some agents send one again with every word they add).
    private static let maxRead = 16_000

    /// Whether the shell may be somewhere else than in the chat's folder. `id`: the step that is asked about, which hasn't run.
    func mayHaveLeft(besides id: String) -> Bool { hasLeft || open.contains { $0 != id } }

    /// A step of the agent's arrived or changed.
    mutating func note(_ call: AgentChatToolCall, folder: String?) {
        guard !hasLeft else { return }
        let input = call.input ?? call.detail
        if last?.id != call.id || last?.kind != call.kind || last?.input != input {
            last = (call.id, call.kind, input)
            // (An update that no longer says which step it is takes nothing back.)
            if Self.leaves(call, folder: folder) { open.insert(call.id) } else if call.kind == "execute" { open.remove(call.id) }
        }
        if open.count > Self.maxOpen || !call.isOpen && open.contains(call.id) {
            hasLeft = true
            (open, last) = ([], nil)
        }
    }

    /// Whether the agent may stand somewhere else than in `folder` after this step.
    static func leaves(_ call: AgentChatToolCall, folder: String?) -> Bool {
        guard call.kind == "execute" else {
            // (Claude Code: EnterWorktree and ExitWorktree, and helpers in a folder of their own whose steps may not say whose they are.)
            if call.isHelper { return (call.input ?? call.detail)?.contains("\"isolation\"") == true }
            return ["", "other", "think", "switch_mode"].contains(call.kind) && (call.title.lowercased().contains("worktree") || call.title.hasPrefix("Workflow"))
        }
        guard let input = call.input ?? call.detail, input.utf8.count <= maxRead, let data = input.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return true }
        let value = object["command"] ?? object["cmd"]
        guard let command = value as? String ?? (value as? [String])?.joined(separator: " ") else { return true }
        return leaves(command, folder: folder)
    }

    // MARK: One command

    /// Whether a shell that stood in `folder` may stand somewhere else after `command`. A program can't move the shell it was
    /// started from: only what the shell does itself counts.
    static func leaves(_ command: String, folder: String?) -> Bool {
        // "cd /the/chats/folder && …" stays.
        if let folder, let start = start(of: command), trimmed(start.folder) == trimmed(folder) { return moves(start.rest) }
        return moves(command)
    }

    /// Whether `command` says itself where all of it runs, so that it doesn't matter where the shell is: "cd /a/folder && npm test".
    static func namesItsFolder(_ command: String) -> Bool {
        guard let start = start(of: command), !start.rest.isEmpty, !start.rest.contains("\\"), !moves(start.rest) else { return false }
        // Without the folder nothing may run: no `;`, `||`, `&` or new line after it.
        let rest = start.rest.replacingOccurrences(of: ">&", with: "").replacingOccurrences(of: "&&", with: "")
        return !rest.contains("||") && !rest.unicodeScalars.contains { ";&\n\r".unicodeScalars.contains($0) }
    }

    private static func trimmed(_ folder: String) -> Substring { folder.count > 1 && folder.hasSuffix("/") ? folder.dropLast() : folder[...] }

    /// The whole path that `command` goes to first, written out, and what follows its "&&".
    private static func start(of command: String) -> (folder: String, rest: String)? {
        let whole = NSRange(command.startIndex..., in: command)
        guard let found = goes.firstMatch(in: command, range: whole), let all = Range(found.range, in: command),
              let folder = (1...3).lazy.compactMap({ Range(found.range(at: $0), in: command) }).first else { return nil }
        return (String(command[folder]), String(command[all.upperBound...]))
    }

    private static let goes = try! NSRegularExpression(
        pattern: #"\A[ \t]*cd[ \t]+(?:"(/[^"$`\\!\r\n]*)"|'(/[^'\r\n]*)'|(/[A-Za-z0-9_./@%+,:-]*))[ \t]*(?:\z|&&(?!&))"#)

    /// What moves a shell, wherever it stands in a line, also in quotes.
    private static let movers: Set<String> = ["cd", "chdir", "pushd", "popd", "eval", "autoload", "zoxide", "autojump", "mkcd", "cdr"]
    /// What can hide one, or make another word one.
    private static let hiders: Set<String> = ["source", "alias", "aliases", "builtin", "function", "functions", "trap", "setopt", "shopt",
                                              "enable", "emulate", "zmodload", "fc"]
    /// Names that many shells have for one. Only as the command itself.
    private static let short: Set<String> = [".", "z", "zi", "j", "take", "repeat"]
    /// Words before a command's name.
    private static let prefixes: Set<String> = ["do", "then", "else", "elif", "if", "while", "until", "time", "command", "exec", "noglob",
                                                "nocorrect", "coproc", "!", "-"]

    static func moves(_ command: String) -> Bool {
        if command.contains("$'") || command.contains("$\\\n'") { return true }
        // (A line that goes on after a backslash is one line, but not in a comment.)
        let bare = [command, command.replacingOccurrences(of: "\\\n", with: "")].map { text in
            String(String.UnicodeScalarView(text.unicodeScalars.filter { !"\"'\\".unicodeScalars.contains($0) }))
        }
        if bare.contains(where: { words(of: $0).contains(where: movers.contains) }) { return true }
        // Without quotes that end, or with text for a command below it, what stands in quotes can't be told.
        let text = withoutQuoted(command).flatMap { $0.contains("<<") ? nil : [$0] } ?? bare
        return text.contains { text in
            // Where a line's words go is no command: `2>&1`, `>|file`.
            let plain = [(">&", ">"), ("<&", "<"), (">|", ">")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
            return words(of: text).contains(where: hiders.contains) || defines(text) || (names(in: text) + names(in: plain)).contains(where: mayMove)
        }
    }

    private static func words(of text: String) -> [String] {
        text.unicodeScalars.split { !($0.properties.isAlphabetic || $0.properties.numericType != nil || "_./-".unicodeScalars.contains($0)) }.map { String($0) }
    }

    /// `line` without its comments and quotes: what stood in those is no space and no sign of the shell's any more. Nil: one doesn't end.
    private static func withoutQuoted(_ line: String) -> String? {
        var out = String.UnicodeScalarView(), quote: Unicode.Scalar?, isEscaped = false, isComment = false, startsWord = true
        func isSign(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isWhitespace || ";&|(){}<>!#,*?[]~".unicodeScalars.contains(scalar) }
        for scalar in line.unicodeScalars {
            if isComment {
                guard scalar == "\n" else { continue }
                isComment = false
            } else if quote == nil, !isEscaped, startsWord, scalar == "#" {
                isComment = true
                continue
            }
            let isJoined = isEscaped && scalar == "\n"
            // (After a line that goes on, a word may too.)
            if !isJoined, isEscaped || scalar != "\\" { startsWord = quote == nil && !isEscaped && (scalar.properties.isWhitespace || ";&|()".unicodeScalars.contains(scalar)) }
            if isEscaped {
                isEscaped = false
                if isJoined { continue }
                out.append(isSign(scalar) || "$`\"'\\".unicodeScalars.contains(scalar) ? "_" : scalar)
            } else if scalar == "\\", quote != "'" {
                isEscaped = true
            } else if quote == nil, scalar == "\"" || scalar == "'" {
                quote = scalar
            } else if scalar == quote {
                quote = nil
            } else if quote != nil {
                out.append(isSign(scalar) || quote == "'" && (scalar == "$" || scalar == "`") ? "_" : scalar)
            } else {
                out.append(scalar)
            }
        }
        return quote == nil && !isEscaped ? String(out) : nil
    }

    /// A function: `name() { … }`.
    private static func defines(_ text: String) -> Bool {
        var isAfterOpening = false
        for scalar in text.unicodeScalars where !scalar.properties.isWhitespace {
            if isAfterOpening, scalar == ")" { return true }
            isAfterOpening = scalar == "("
        }
        return false
    }

    /// The names of the commands in `text`.
    private static func names(in text: String) -> [String] {
        text.unicodeScalars.split { ";&|()\n\r".unicodeScalars.contains($0) }.flatMap { command in
            var names: [String] = [], isAfterPrefix = false, isAfterRedirect = false, hasName = false
            for part in command.split(whereSeparator: \.properties.isWhitespace) {
                let word = String(part)
                // Another command may follow in the same line: `if [[ -f a ]] { … }`.
                if ["{", "}", "]]"].contains(word) { (isAfterPrefix, isAfterRedirect, hasName) = (false, false, false); continue }
                if hasName { continue }
                if isAfterRedirect { isAfterRedirect = false; continue }
                if prefixes.contains(word) { isAfterPrefix = true; continue }
                if isAfterPrefix, word.hasPrefix("-") { continue }
                // `A=1`, and where what it says goes: `>file`, `2> file`.
                let name = word.prefix { $0 != "=" }
                if name.count < word.count, !name.isEmpty, name.unicodeScalars.allSatisfy({ $0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == "_" || $0 == "+" }) { continue }
                let redirect = word.drop { $0.isNumber }
                if let first = redirect.first, "<>".contains(first) {
                    isAfterRedirect = redirect.allSatisfy { "<>".contains($0) }
                    continue
                }
                names.append(word)
                hasName = true
            }
            return names
        }
    }

    /// Whether a command of this name may move the shell: one that the shell fills in, or a shortcut of the person's.
    private static func mayMove(_ name: String) -> Bool {
        if name == "[" || name == "[[" { return false }
        return short.contains(name) || name.hasPrefix("..") && name.allSatisfy { $0 == "." } || !name.contains("/") && name.contains("cd")
            || name.unicodeScalars.contains { "$`*?[{".unicodeScalars.contains($0) }
    }
}
