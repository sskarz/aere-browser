//
//  AgentConnectTOMLScan.swift
//  Aere Browser
//
//  (Managing things, part 5; review) Reads a whole TOML file, statement by statement, before and after Disconnect edits it. The
//  line editor (`AgentConnectTOML.Document`) only has to find its own table; taking one out needs to know where every value ends,
//  so a bracket or a header inside a string is never taken for one. What isn't plain TOML is a `Failure`, and then nothing is
//  edited.
//

import Foundation

nonisolated extension AgentConnectTOML {
    /// One `[table]`, `[[table]]` or `key = value`.
    struct Statement: Equatable {
        enum Kind: Equatable { case table, arrayTable, key }
        var kind: Kind
        /// The whole path: a key's starts with its table's.
        var path: [String]
        /// The value as it is written (empty for a table).
        var value: String
        /// The lines it is on.
        var lines: Range<Int>

        /// The same statement, wherever it is in the file.
        func says(_ other: Statement) -> Bool { kind == other.kind && path == other.path && value == other.value }
    }

    /// The file's text, with a byte order mark apart (it belongs to the file, not to its first line). nil: it isn't UTF-8.
    static func text(of data: Data) -> (mark: Data, text: String)? {
        let mark = Data([0xEF, 0xBB, 0xBF])
        let hasMark = data.starts(with: mark)
        let rest = Data(hasMark ? data.dropFirst(3) : data)
        guard let text = String(data: rest, encoding: .utf8), Data(text.utf8) == rest else { return nil }
        return (hasMark ? mark : Data(), text)
    }

    static func statements(_ text: String) throws -> [Statement] {
        var scanner = StatementScanner(bytes: Array(text.utf8))
        return try scanner.run()
    }

    private struct StatementScanner {
        let bytes: [UInt8]
        var i = 0
        var line = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        private func at(_ offset: Int = 0) -> UInt8? { i + offset < bytes.count ? bytes[i + offset] : nil }
        private func isAt(_ text: StaticString) -> Bool {
            let wanted = UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)
            return i + wanted.count <= bytes.count && wanted.indices.allSatisfy { bytes[i + $0] == wanted[$0] }
        }
        private func failure(_ what: String) -> Failure { Failure(reason: "line \(line + 1) \(what)") }

        mutating func run() throws -> [Statement] {
            var found: [Statement] = []
            var table: [String] = []
            while true {
                try skipBlank(lines: true)
                guard let c = at() else { return found }
                let first = line
                if c == UInt8(ascii: "[") {
                    let isArray = at(1) == UInt8(ascii: "[")
                    i += isArray ? 2 : 1
                    let path = try keyPath()
                    guard isArray ? isAt("]]") : at() == UInt8(ascii: "]") else { throw failure("isn’t a table Aere can read") }
                    i += isArray ? 2 : 1
                    try endOfLine()
                    table = path
                    found.append(Statement(kind: isArray ? .arrayTable : .table, path: path, value: "", lines: first..<(line + 1)))
                } else {
                    let key = try keyPath()
                    guard at() == UInt8(ascii: "=") else { throw failure("isn’t something Aere can read") }
                    i += 1
                    try skipBlank(lines: false)
                    let start = i
                    try value(depth: 0)
                    let written = String(decoding: bytes[start..<i], as: UTF8.self)
                    let last = line
                    try endOfLine()
                    found.append(Statement(kind: .key, path: table + key, value: written, lines: first..<(last + 1)))
                }
            }
        }

        /// Spaces and comments, and with `lines` line ends too.
        private mutating func skipBlank(lines: Bool) throws {
            while let c = at() {
                if c == 0x20 || c == 0x09 {
                    i += 1
                } else if c == UInt8(ascii: "#") {
                    while let next = at(), next != 0x0A { i += 1 }
                } else if lines, c == 0x0A {
                    i += 1
                    line += 1
                } else if c == 0x0D, at(1) == 0x0A {
                    guard lines else { return }
                    i += 1
                } else {
                    return
                }
            }
        }

        /// Nothing but a comment may follow on the line. (The line end itself stays, so `line` is still this one.)
        private mutating func endOfLine() throws {
            try skipBlank(lines: false)
            guard at() == nil || at() == 0x0A || isAt("\r\n") else { throw failure("has something after its value that Aere can’t read") }
        }

        private static func isBare(_ c: UInt8) -> Bool {
            switch c {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "_"), UInt8(ascii: "-"): true
            default: false
            }
        }

        private mutating func keyPath() throws -> [String] {
            var path: [String] = []
            while true {
                try skipBlank(lines: false)
                guard let c = at() else { throw failure("isn’t something Aere can read") }
                if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
                    let start = i
                    try string(allowsLines: false)
                    let written = String(decoding: bytes[start..<i], as: UTF8.self)
                    guard let name = AgentConnectTOML.parseString(Substring(written))?.value else { throw failure("isn’t something Aere can read") }
                    path.append(name)
                } else {
                    let start = i
                    while let next = at(), Self.isBare(next) { i += 1 }
                    guard i > start else { throw failure("isn’t something Aere can read") }
                    path.append(String(decoding: bytes[start..<i], as: UTF8.self))
                }
                try skipBlank(lines: false)
                guard at() == UInt8(ascii: ".") else { return path }
                i += 1
            }
        }

        private mutating func string(allowsLines: Bool) throws {
            let quote = bytes[i]
            let isBasic = quote == UInt8(ascii: "\"")
            let first = line
            if at(1) == quote, at(2) == quote {
                guard allowsLines else { throw failure("isn’t something Aere can read") }
                i += 3
                while let c = at() {
                    if isBasic, c == UInt8(ascii: "\\") {
                        if at(1) == 0x0A { line += 1 }
                        i += 2
                    } else if c == quote, at(1) == quote, at(2) == quote {
                        i += 3
                        // (Up to two more quotes belong to the text itself.)
                        for _ in 0..<2 where at() == quote { i += 1 }
                        return
                    } else {
                        if c == 0x0A { line += 1 }
                        i += 1
                    }
                }
                line = first
                throw failure("has a string that is never closed")
            }
            i += 1
            while let c = at(), c != 0x0A {
                if isBasic, c == UInt8(ascii: "\\") { i += 2; continue }
                i += 1
                if c == quote { return }
            }
            throw failure("has a string that is never closed")
        }

        private mutating func value(depth: Int) throws {
            guard depth < 64 else { throw failure("is nested too deeply") }
            guard let c = at() else { throw failure("has no value") }
            switch c {
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                try string(allowsLines: true)
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                let isArray = c == UInt8(ascii: "[")
                let close = isArray ? UInt8(ascii: "]") : UInt8(ascii: "}")
                let first = line
                i += 1
                while true {
                    try skipBlank(lines: true)
                    if at() == close { i += 1; return }
                    if !isArray {
                        _ = try keyPath()
                        guard at() == UInt8(ascii: "=") else { throw failure("has a value Aere can’t read") }
                        i += 1
                        try skipBlank(lines: false)
                    }
                    guard at() != nil else { line = first; throw failure("has a value that isn’t complete") }
                    try value(depth: depth + 1)
                    try skipBlank(lines: true)
                    if at() == UInt8(ascii: ",") { i += 1; continue }
                    guard at() == close else { line = first; throw failure("has a value that isn’t complete") }
                }
            default:
                let start = i
                func isPlain(_ c: UInt8) -> Bool { Self.isBare(c) || c == UInt8(ascii: "+") || c == UInt8(ascii: ".") || c == UInt8(ascii: ":") }
                while let next = at(), isPlain(next) { i += 1 }
                guard i > start else { throw failure("has no value Aere can read") }
                // "1979-05-27 07:32:00": a date and a time with a space between.
                if i - start == 10, bytes[start + 4] == UInt8(ascii: "-"), at() == 0x20, let next = at(1), (0x30...0x39).contains(next) {
                    i += 1
                    while let next = at(), isPlain(next) { i += 1 }
                }
            }
        }
    }
}
