//
//  AgentConnectJSON.swift
//  Aere Browser
//
//  (M18 Phase 3, connect-setup) A small tolerant JSON(C) editor for the agents' config files (Gemini CLI, Antigravity
//  and the read-only look at Claude Code's `.claude.json`). It never re-serialises a file: it finds the byte
//  ranges it must change and edits only those, so comments, trailing commas, indentation, line endings, a BOM, key
//  order and every other server stay exactly as they were.
//

import Foundation

nonisolated struct AgentConnectJSON {
    struct Member {
        var key: String
        var keyRange: Range<Int>
        var valueRange: Range<Int>
    }

    struct ObjectInfo {
        var close: Int
        var members: [Member]
        var trailingComma = false
    }

    /// What `scan` found: the file's bytes with comments, trailing commas and a BOM blanked (same length, so every
    /// range also fits the original) and the root object.
    struct Scan {
        var bytes: [UInt8]
        var clean: [UInt8]
        var root: ObjectInfo
    }

    struct Failure: Error { var reason: String }

    // MARK: Scanning

    static func scan(_ data: Data) throws -> Scan {
        var scanner = Scanner(bytes: [UInt8](data))
        return try scanner.run()
    }

    private struct Scanner {
        let bytes: [UInt8]
        var clean: [UInt8]
        var i = 0

        init(bytes: [UInt8]) {
            self.bytes = bytes
            self.clean = bytes
        }

        mutating func run() throws -> Scan {
            if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
                for k in 0..<3 { clean[k] = 0x20 }
                i = 3
            }
            try skipTrivia()
            guard i < bytes.count, bytes[i] == UInt8(ascii: "{") else {
                throw Failure(reason: "the top level isn't a JSON object")
            }
            let root = try object(depth: 0)
            try skipTrivia()
            guard i == bytes.count else { throw Failure(reason: "there is text after the closing brace") }
            return Scan(bytes: bytes, clean: clean, root: root)
        }

        mutating func skipTrivia() throws {
            while i < bytes.count {
                let c = bytes[i]
                if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                    i += 1
                } else if c == UInt8(ascii: "/"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "/") {
                    while i < bytes.count, bytes[i] != 0x0A, bytes[i] != 0x0D {
                        clean[i] = 0x20
                        i += 1
                    }
                } else if c == UInt8(ascii: "/"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "*") {
                    let start = i
                    i += 2
                    var closed = false
                    while i + 1 < bytes.count {
                        if bytes[i] == UInt8(ascii: "*"), bytes[i + 1] == UInt8(ascii: "/") {
                            i += 2
                            closed = true
                            break
                        }
                        i += 1
                    }
                    if !closed { throw Failure(reason: "a comment is never closed") }
                    for k in start..<i where clean[k] != 0x0A && clean[k] != 0x0D { clean[k] = 0x20 }
                } else {
                    return
                }
            }
        }

        mutating func string() throws -> Range<Int> {
            let start = i
            guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw Failure(reason: "a string was expected") }
            i += 1
            while i < bytes.count {
                let c = bytes[i]
                if c == UInt8(ascii: "\\") {
                    i += 2
                } else if c == UInt8(ascii: "\"") {
                    i += 1
                    return start..<i
                } else if c == 0x0A || c == 0x0D {
                    throw Failure(reason: "a string runs past the end of its line")
                } else {
                    i += 1
                }
            }
            throw Failure(reason: "a string is never closed")
        }

        mutating func value(depth: Int) throws -> Range<Int> {
            guard depth < 64 else { throw Failure(reason: "it is nested too deeply") }
            try skipTrivia()
            guard i < bytes.count else { throw Failure(reason: "it ends where a value was expected") }
            let start = i
            switch bytes[i] {
            case UInt8(ascii: "{"):
                _ = try object(depth: depth + 1)
            case UInt8(ascii: "["):
                try array(depth: depth + 1)
            case UInt8(ascii: "\""):
                _ = try string()
            default:
                while i < bytes.count {
                    let c = bytes[i]
                    if c == UInt8(ascii: ",") || c == UInt8(ascii: "}") || c == UInt8(ascii: "]") || c == 0x20
                        || c == 0x09 || c == 0x0A || c == 0x0D || c == UInt8(ascii: "/") { break }
                    i += 1
                }
                if i == start { throw Failure(reason: "a value was expected") }
            }
            return start..<i
        }

        /// Blanks a comma that only precedes the closing bracket.
        mutating func trailingCommaCheck(commaAt: Int, closer: UInt8) throws -> Bool {
            try skipTrivia()
            if i < bytes.count, bytes[i] == closer {
                clean[commaAt] = 0x20
                return true
            }
            return false
        }

        mutating func array(depth: Int) throws {
            i += 1
            try skipTrivia()
            if i < bytes.count, bytes[i] == UInt8(ascii: "]") {
                i += 1
                return
            }
            while true {
                _ = try value(depth: depth)
                try skipTrivia()
                guard i < bytes.count else { throw Failure(reason: "an array is never closed") }
                if bytes[i] == UInt8(ascii: ",") {
                    let comma = i
                    i += 1
                    if try trailingCommaCheck(commaAt: comma, closer: UInt8(ascii: "]")) {
                        i += 1
                        return
                    }
                } else if bytes[i] == UInt8(ascii: "]") {
                    i += 1
                    return
                } else {
                    throw Failure(reason: "an array has text where a comma was expected")
                }
            }
        }

        mutating func object(depth: Int) throws -> ObjectInfo {
            i += 1
            var members: [Member] = []
            try skipTrivia()
            if i < bytes.count, bytes[i] == UInt8(ascii: "}") {
                i += 1
                return ObjectInfo(close: i - 1, members: [])
            }
            while true {
                try skipTrivia()
                let keyRange = try string()
                try skipTrivia()
                guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw Failure(reason: "a colon is missing") }
                i += 1
                let valueRange = try value(depth: depth)
                let keyText = try JSONSerialization.jsonObject(with: Data(bytes[keyRange]), options: [.fragmentsAllowed])
                members.append(Member(key: keyText as? String ?? "", keyRange: keyRange, valueRange: valueRange))
                try skipTrivia()
                guard i < bytes.count else { throw Failure(reason: "an object is never closed") }
                if bytes[i] == UInt8(ascii: ",") {
                    let comma = i
                    i += 1
                    if try trailingCommaCheck(commaAt: comma, closer: UInt8(ascii: "}")) {
                        i += 1
                        return ObjectInfo(close: i - 1, members: members, trailingComma: true)
                    }
                } else if bytes[i] == UInt8(ascii: "}") {
                    i += 1
                    return ObjectInfo(close: i - 1, members: members)
                } else {
                    throw Failure(reason: "an object has text where a comma was expected")
                }
            }
        }
    }

    // MARK: Reading

    /// The whole document as Foundation values (comments and trailing commas ignored).
    static func parse(_ scan: Scan) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: Data(scan.clean)) as? [String: Any] else {
            throw Failure(reason: "the top level isn't a JSON object")
        }
        return root
    }

    /// The member's value range and the rest of the structure for `mcpServers` / `aere`.
    struct Locations {
        var servers: Member?
        var serversObject: ObjectInfo?
        /// The last `aere` member inside `mcpServers` (the one parsers use).
        var aere: Member?
        var aereCount: Int
    }

    static func locate(in scan: Scan) throws -> Locations {
        let serversMembers = scan.root.members.filter { $0.key == "mcpServers" }
        guard let servers = serversMembers.last else { return Locations(servers: nil, serversObject: nil, aere: nil, aereCount: 0) }
        guard scan.clean[servers.valueRange.lowerBound] == UInt8(ascii: "{") else {
            throw Failure(reason: "\"mcpServers\" isn't an object")
        }
        var sub = Scanner(bytes: scan.bytes)
        sub.i = servers.valueRange.lowerBound
        let object = try sub.object(depth: 1)
        let aeres = object.members.filter { $0.key == "aere" }
        return Locations(servers: servers, serversObject: object, aere: aeres.last, aereCount: aeres.count)
    }

    /// (PR MCP servers & skills) The object whose `{` is at `index` (a member's value), with its members' ranges in the
    /// whole file.
    static func object(at index: Int, in scan: Scan) throws -> ObjectInfo {
        guard index < scan.clean.count, scan.clean[index] == UInt8(ascii: "{") else { throw Failure(reason: "that value isn't an object") }
        var sub = Scanner(bytes: scan.bytes)
        sub.i = index
        return try sub.object(depth: 1)
    }

    /// `command` / `args` / `env.AERE_CLIENT_TOKEN` (as it is written: "file:<path>", or an older entry's key) of the `aere`
    /// entry, when there is one.
    static func existingEntry(in scan: Scan) throws -> (command: String?, args: [String]?, raw: String, token: String?)? {
        let locations = try locate(in: scan)
        guard let aere = locations.aere else { return nil }
        let raw = String(decoding: scan.bytes[aere.valueRange], as: UTF8.self)
        let value = try? JSONSerialization.jsonObject(with: Data(scan.clean[aere.valueRange]), options: [.fragmentsAllowed])
        let dict = value as? [String: Any]
        let token = (dict?["env"] as? [String: Any])?[AgentClientTokens.environmentName] as? String
        return (dict?["command"] as? String, dict?["args"] as? [String], raw, token)
    }

    /// Runs `helper mcp` with a key Aere knows (`knownClientIDs`: the target's live keys, #1660).
    static func isConnected(_ scan: Scan, helper: String, knownClientIDs: Set<String>) -> Bool {
        guard let entry = try? existingEntry(in: scan) else { return false }
        return entry.command == helper && entry.args == ["mcp"] && entry.token.flatMap(AgentClientTokens.clientID(inSettings:)).map {
            knownClientIDs.contains($0)
        } == true
    }

    // MARK: Writing

    static func quoted(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
              let string = String(data: data, encoding: .utf8) else { return "\"\"" }
        return string
    }

    /// The `{ "command": …, "args": ["mcp"], "env": { "AERE_CLIENT_TOKEN": … } }` value; `indent` is the indentation
    /// of the line it starts on.
    static func entryValue(helper: String, token: String, indent: String, unit: String, newline: String) -> String {
        "{" + newline + indent + unit + "\"command\": " + quoted(helper) + "," + newline
            + indent + unit + "\"args\": [\"mcp\"]," + newline
            + indent + unit + "\"env\": { \"" + AgentClientTokens.environmentName + "\": " + quoted(token) + " }" + newline
            + indent + "}"
    }

    static func newlineStyle(of bytes: [UInt8]) -> String {
        for (k, c) in bytes.enumerated() where c == 0x0A { return k > 0 && bytes[k - 1] == 0x0D ? "\r\n" : "\n" }
        return "\n"
    }

    /// The whitespace between the start of `index`'s line and `index`, when only whitespace precedes it on the line.
    private static func lineIndent(before index: Int, in bytes: [UInt8]) -> String? {
        var k = index
        while k > 0, bytes[k - 1] == 0x20 || bytes[k - 1] == 0x09 { k -= 1 }
        if k == 0 || bytes[k - 1] == 0x0A || bytes[k - 1] == 0x0D { return String(decoding: bytes[k..<index], as: UTF8.self) }
        return nil
    }

    private static func lastNonSpace(before index: Int, in bytes: [UInt8]) -> Int {
        var k = index
        while k > 0, bytes[k - 1] == 0x20 || bytes[k - 1] == 0x09 || bytes[k - 1] == 0x0A || bytes[k - 1] == 0x0D { k -= 1 }
        return k
    }

    /// Returns the file's new bytes with `aere` set to run `helper mcp`. Nothing else changes.
    static func setting(helper: String, token: String, in scan: Scan) throws -> Data {
        let locations = try locate(in: scan)
        let newline = newlineStyle(of: scan.bytes)
        var bytes = scan.bytes

        // The indentation unit: the root members' own indentation, else two spaces.
        let rootIndent = scan.root.members.first.flatMap { lineIndent(before: $0.keyRange.lowerBound, in: scan.bytes) }
        let unit = rootIndent.flatMap { $0.isEmpty ? nil : $0 } ?? "  "

        if let aere = locations.aere {
            let keyIndent = lineIndent(before: aere.keyRange.lowerBound, in: scan.bytes) ?? ""
            let text = entryValue(helper: helper, token: token, indent: keyIndent, unit: unit, newline: newline)
            bytes.replaceSubrange(aere.valueRange, with: Array(text.utf8))
            return Data(bytes)
        }

        if let serversObject = locations.serversObject, let servers = locations.servers {
            let serversIndent = lineIndent(before: servers.keyRange.lowerBound, in: scan.bytes) ?? ""
            let memberIndent = serversObject.members.first.flatMap { lineIndent(before: $0.keyRange.lowerBound, in: scan.bytes) }
                ?? serversIndent + unit
            let member = "\"aere\": " + entryValue(helper: helper, token: token, indent: memberIndent, unit: unit, newline: newline)
            insert(member: member, memberIndent: memberIndent, closingIndent: serversIndent, into: serversObject, scan: scan,
                   newline: newline, bytes: &bytes)
            return Data(bytes)
        }

        let member = "\"mcpServers\": {" + newline + unit + unit + "\"aere\": "
            + entryValue(helper: helper, token: token, indent: unit + unit, unit: unit, newline: newline) + newline + unit + "}"
        insert(member: member, memberIndent: unit, closingIndent: "", into: scan.root, scan: scan, newline: newline, bytes: &bytes)
        return Data(bytes)
    }

    private static func insert(member: String, memberIndent: String, closingIndent: String, into object: ObjectInfo, scan: Scan,
                               newline: String, bytes: inout [UInt8]) {
        if object.members.isEmpty {
            // `{}` or `{ /* c */ }`: put the member on its own lines before the closing brace.
            let position = lastNonSpace(before: object.close, in: scan.bytes)
            let text = newline + memberIndent + member + newline + closingIndent
            bytes.replaceSubrange(position..<object.close, with: Array(text.utf8))
            return
        }
        let trailing = object.trailingComma
        let last = object.members[object.members.count - 1]
        let position = lastNonSpace(before: object.close, in: scan.bytes)
        let text = newline + memberIndent + member + (trailing ? "," : "")
        // Back to front so the first position stays valid.
        bytes.insert(contentsOf: Array(text.utf8), at: position)
        if !trailing {
            bytes.insert(UInt8(ascii: ","), at: last.valueRange.upperBound)
        }
    }

    /// A new file's whole text.
    static func newFile(helper: String, token: String) -> Data {
        let value = entryValue(helper: helper, token: token, indent: "    ", unit: "  ", newline: "\n")
        return Data(("{\n  \"mcpServers\": {\n    \"aere\": " + value + "\n  }\n}\n").utf8)
    }
}
