//
//  PhoneCode.swift
//  AerePhoneKit
//
//  (2026-12-27) What is colored in a block of code: comments, strings, keywords and numbers, as on the Mac (`AgentPaneSyntax`).
//

import AereAgentKit
import Foundation

public enum PhoneCode {
    public enum Kind: Equatable, Sendable { case plain, comment, string, keyword, number }

    /// Above the code: the language, as it was named.
    public static func title(_ language: String) -> String { language.isEmpty ? "code" : RemoteNames.oneLine(language, limit: 30) }

    /// Longer blocks stay plain: coloring is a nicety and never a wait.
    static let most = 20_000

    /// All of `code` in pieces.
    public static func pieces(_ code: String, language: String) -> [(kind: Kind, text: String)] {
        let language = language.lowercased(), bytes = Array(code.utf8), count = bytes.count
        guard count <= most, !plain.contains(language) else { return [(.plain, code)] }
        let hasHash = hashed.contains(language), hasDashes = ["sql", "lua", "haskell"].contains(language)
        var pieces: [(kind: Kind, text: String)] = [], from = 0, at = 0
        /// What stands between the pieces is plain.
        func add(_ kind: Kind, _ range: Range<Int>) {
            if from < range.lowerBound { pieces.append((.plain, String(decoding: bytes[from..<range.lowerBound], as: UTF8.self))) }
            if !range.isEmpty { pieces.append((kind, String(decoding: bytes[range], as: UTF8.self))) }
            from = range.upperBound
        }
        func isWord(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 95 }
        func isTwice(_ byte: UInt8) -> Bool { bytes[at] == byte && at + 1 < count && bytes[at + 1] == byte }
        while at < count {
            let byte = bytes[at], start = at
            if isTwice(UInt8(ascii: "/")) || hasHash && byte == UInt8(ascii: "#") || hasDashes && isTwice(UInt8(ascii: "-")) {
                while at < count, bytes[at] != 10 { at += 1 }
                add(.comment, start..<at)
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") || byte == UInt8(ascii: "`") {
                at += 1
                while at < count, bytes[at] != byte, bytes[at] != 10 { at += bytes[at] == UInt8(ascii: "\\") ? 2 : 1 }
                // (With its end. A line's end doesn't belong to it.)
                at = min(count, at < count && bytes[at] == 10 ? at : at + 1)
                add(.string, start..<at)
            } else if isWord(byte) {
                while at < count, isWord(bytes[at]) { at += 1 }
                if (48...57).contains(byte) { add(.number, start..<at) } else if keywords.contains(String(decoding: bytes[start..<at], as: UTF8.self)) { add(.keyword, start..<at) }
            } else {
                at += 1
            }
        }
        add(.plain, count..<count)
        return pieces
    }

    private static let hashed: Set<String> = ["py", "python", "sh", "bash", "zsh", "shell", "rb", "ruby", "yaml", "yml", "toml", "r", "perl", "make", "dockerfile", "conf", "ini"]
    /// Words, not code: "for" and "in" are no keywords there.
    private static let plain: Set<String> = ["", "text", "txt", "plaintext", "plain", "markdown", "md", "mdx", "output", "log"]
    private static let keywords: Set<String> = [
        "func", "let", "var", "if", "else", "for", "while", "return", "class", "struct", "enum", "import", "def", "const",
        "function", "async", "await", "try", "catch", "throw", "throws", "new", "public", "private", "static", "self",
        "true", "false", "nil", "null", "None", "True", "False", "in", "of", "from", "export", "default", "case", "switch",
        "break", "continue", "guard", "do", "then", "fn", "pub", "use", "mut", "impl", "type", "interface", "extends",
        "implements", "package", "go", "defer", "elif", "fi", "lambda", "with", "as", "yield", "where", "extension",
        "protocol", "override", "final", "init", "deinit", "and", "or", "not", "is", "match", "val", "object", "this",
        "super", "void", "int", "string", "bool", "select", "insert", "update", "delete", "create", "table", "echo",
    ]
}
