//
//  AgentConnectTOML.swift
//  Aere Browser
//
//  (M18 Phase 3, connect-setup) A line-based editor for Codex's `~/.codex/config.toml`. It changes only the `command`
//  and `args` lines of `[mcp_servers.aere]` (or appends that table) and leaves every other byte alone.
//

import Foundation

nonisolated struct AgentConnectTOML {
    struct Failure: Error { var reason: String }

    struct Line {
        var text: String        // without the line ending
        var ending: String      // "\n", "\r\n" or ""
        /// True when the line starts inside a multi-line string (so it can't be a header or a key).
        var inString: Bool
    }

    struct Table {
        var headerIndex: Int
        /// Lines after the header up to the next header.
        var bodyRange: Range<Int>
    }

    /// The editor's view of a file.
    struct Document {
        var lines: [Line]
        var newline: String

        init(_ text: String) {
            newline = text.contains("\r\n") ? "\r\n" : "\n"
            lines = []
            var rest = Substring(text)
            var inMulti: Character? = nil   // the quote character of an open """ or '''
            while !rest.isEmpty {
                var end = rest.startIndex
                var ending = ""
                while end < rest.endIndex {
                    if rest[end] == "\r\n" { ending = "\r\n"; break }
                    if rest[end] == "\n" { ending = "\n"; break }
                    end = rest.index(after: end)
                }
                let body = String(rest[rest.startIndex..<end])
                let startedInString = inMulti != nil
                inMulti = Self.multilineState(after: body, state: inMulti)
                lines.append(Line(text: body, ending: ending, inString: startedInString))
                rest = end < rest.endIndex ? rest[rest.index(after: end)...] : ""
            }
        }

        /// Tracks `"""` / `'''` strings across lines (a rough but sufficient scan of one line).
        static func multilineState(after line: String, state: Character?) -> Character? {
            var state = state
            let chars = Array(line)
            var k = 0
            var basic = false      // inside a single-line "..." string
            var literal = false    // inside a single-line '...' string
            while k < chars.count {
                let c = chars[k]
                if let open = state {
                    if open == "\"", c == "\\" { k += 2; continue }
                    if c == open, k + 2 < chars.count, chars[k + 1] == open, chars[k + 2] == open {
                        state = nil
                        k += 3
                        continue
                    }
                    k += 1
                    continue
                }
                if basic {
                    if c == "\\" { k += 2; continue }
                    if c == "\"" { basic = false }
                    k += 1
                    continue
                }
                if literal {
                    if c == "'" { literal = false }
                    k += 1
                    continue
                }
                if c == "#" { break }
                if (c == "\"" || c == "'"), k + 2 < chars.count, chars[k + 1] == c, chars[k + 2] == c {
                    state = c
                    k += 3
                    continue
                }
                if c == "\"" { basic = true } else if c == "'" { literal = true }
                k += 1
            }
            return state
        }

        var text: String { lines.map { $0.text + $0.ending }.joined() }
    }

    // MARK: Headers and keys

    /// `[a.b."c"]` → ["a","b","c"]; nil when the line isn't a table header.
    static func headerPath(_ line: Line) -> (path: [String], isArray: Bool)? {
        guard !line.inString else { return nil }
        let trimmed = line.text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[") else { return nil }
        let isArray = trimmed.hasPrefix("[[")
        var chars = Array(trimmed)
        chars.removeFirst(isArray ? 2 : 1)
        var path: [String] = []
        var current = ""
        var k = 0
        var closed = false
        var sawKey = false
        while k < chars.count {
            let c = chars[k]
            if c == "\"" || c == "'" {
                var value = ""
                k += 1
                while k < chars.count, chars[k] != c {
                    if c == "\"", chars[k] == "\\", k + 1 < chars.count {
                        value.append(unescape(chars[k + 1]))
                        k += 2
                        continue
                    }
                    value.append(chars[k])
                    k += 1
                }
                current = value
                sawKey = true
                k += 1
                continue
            }
            if c == "." {
                path.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                sawKey = false
                k += 1
                continue
            }
            if c == "]" {
                closed = true
                break
            }
            if c == "#" { return nil }
            if !sawKey { current.append(c) } else if c != " " && c != "\t" { return nil }
            k += 1
        }
        guard closed else { return nil }
        path.append(current.trimmingCharacters(in: .whitespaces))
        return (path, isArray)
    }

    private static func unescape(_ c: Character) -> Character {
        switch c {
        case "n": "\n"
        case "t": "\t"
        case "r": "\r"
        default: c
        }
    }

    /// The bare or quoted key at the start of a `key = value` line.
    static func keyName(of line: Line) -> String? {
        guard !line.inString else { return nil }
        let trimmed = line.text.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, first != "#", first != "[" else { return nil }
        guard let equals = trimmed.firstIndex(of: "=") else { return nil }
        var key = String(trimmed[trimmed.startIndex..<equals]).trimmingCharacters(in: .whitespaces)
        if key.count >= 2, let q = key.first, q == "\"" || q == "'", key.last == q { key = String(key.dropFirst().dropLast()) }
        return key
    }

    static func find(table path: [String], in document: Document) -> Table? {
        var k = 0
        while k < document.lines.count {
            if let header = headerPath(document.lines[k]), !header.isArray, header.path == path {
                var end = k + 1
                while end < document.lines.count, headerPath(document.lines[end]) == nil { end += 1 }
                return Table(headerIndex: k, bodyRange: (k + 1)..<end)
            }
            k += 1
        }
        return nil
    }

    /// Refuses an inline-table definition of `aere` (or of all of `mcp_servers`).
    static func checkNoInlineForm(_ document: Document) throws {
        var currentPath: [String]? = []
        for line in document.lines {
            if let header = headerPath(line) {
                if header.isArray, header.path.first == "mcp_servers" {
                    throw Failure(reason: "it defines mcp_servers as an array of tables, which Aere won't guess at")
                }
                currentPath = header.path
                continue
            }
            guard let key = keyName(of: line) else { continue }
            let path = currentPath ?? []
            if path.isEmpty, key == "mcp_servers" || key.hasPrefix("mcp_servers.") {
                throw Failure(reason: "it defines mcp_servers inline, which Aere won't guess at")
            }
            if path == ["mcp_servers"], key == "aere" || key.hasPrefix("aere.") {
                throw Failure(reason: "it defines the aere server as an inline table, which Aere won't guess at")
            }
        }
    }

    // MARK: Values

    static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// The line without a trailing `# comment` (a `#` inside a string doesn't count).
    static func stripComment(_ line: String) -> String {
        var quote: Character? = nil
        var k = line.startIndex
        while k < line.endIndex {
            let c = line[k]
            if let q = quote {
                if q == "\"", c == "\\" { k = line.index(after: k); if k < line.endIndex { k = line.index(after: k) }; continue }
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "#" {
                return String(line[line.startIndex..<k])
            }
            k = line.index(after: k)
        }
        return line
    }

    /// The value text of `key = value` (comments stripped), joined across the lines of a multi-line array or string. A bracket
    /// inside a string, a `"""` one too, opens nothing.
    static func valueText(startingAt index: Int, in document: Document, limit: Int) -> (text: String, lineCount: Int) {
        let line = document.lines[index].text
        guard let equals = line.firstIndex(of: "=") else { return ("", 1) }
        var text = ""
        var depth = 0
        var multiline: Character?   // the quote of an open """ or '''
        func read(_ part: String) {
            let chars = Array(part)
            var quote: Character?
            var k = 0
            while k < chars.count {
                let c = chars[k]
                func isTriple() -> Bool { k + 2 < chars.count && chars[k + 1] == c && chars[k + 2] == c }
                if let open = multiline ?? quote {
                    if open == "\"", c == "\\", k + 1 < chars.count {
                        text += String(chars[k...(k + 1)])
                        k += 2
                        continue
                    }
                    if multiline != nil, c == open, isTriple() {
                        multiline = nil
                        text += String(chars[k...(k + 2)])
                        k += 3
                        continue
                    }
                    if multiline == nil, c == open { quote = nil }
                } else if c == "\"" || c == "'" {
                    if isTriple() {
                        multiline = c
                        text += String(chars[k...(k + 2)])
                        k += 3
                        continue
                    }
                    quote = c
                } else if c == "#" {
                    return
                } else if c == "[" {
                    depth += 1
                } else if c == "]" {
                    depth -= 1
                }
                text.append(c)
                k += 1
            }
        }
        read(String(line[line.index(after: equals)...]))
        var count = 1
        while depth > 0 || multiline != nil, index + count < limit {
            text += multiline == nil ? " " : "\n"
            read(document.lines[index + count].text)
            count += 1
        }
        return (text, count)
    }

    /// Parses a TOML basic or literal string at the start of `text` (leading space allowed).
    static func parseString(_ text: Substring) -> (value: String, rest: Substring)? {
        let chars = Array(text)
        var k = 0
        while k < chars.count, chars[k] == " " || chars[k] == "\t" { k += 1 }
        guard k < chars.count, chars[k] == "\"" || chars[k] == "'" else { return nil }
        let quote = chars[k]
        k += 1
        var value = ""
        while k < chars.count {
            let c = chars[k]
            if quote == "\"", c == "\\", k + 1 < chars.count {
                let n = chars[k + 1]
                if n == "u" || n == "U" {
                    let width = n == "u" ? 4 : 8
                    if k + 2 + width <= chars.count, let scalar = UInt32(String(chars[(k + 2)..<(k + 2 + width)]), radix: 16),
                       let u = Unicode.Scalar(scalar) {
                        value.unicodeScalars.append(u)
                        k += 2 + width
                        continue
                    }
                    return nil
                }
                value.append(unescape(n))
                k += 2
                continue
            }
            if c == quote {
                return (value, Substring(String(chars[(k + 1)...])))
            }
            value.append(c)
            k += 1
        }
        return nil
    }

    static func parseStringValue(_ text: String) -> String? {
        guard let (value, rest) = parseString(Substring(text)) else { return nil }
        let tail = rest.trimmingCharacters(in: .whitespaces)
        return tail.isEmpty || tail.hasPrefix("#") ? value : nil
    }

    static func parseStringArray(_ text: String) -> [String]? {
        var rest = Substring(text.trimmingCharacters(in: .whitespaces))
        guard rest.hasPrefix("[") else { return nil }
        rest = rest.dropFirst()
        var out: [String] = []
        while true {
            rest = Substring(rest.drop(while: { $0 == " " || $0 == "\t" }))
            if rest.hasPrefix("]") { return out }
            guard let (value, remaining) = parseString(rest) else { return nil }
            out.append(value)
            rest = Substring(remaining.drop(while: { $0 == " " || $0 == "\t" }))
            if rest.hasPrefix(",") { rest = rest.dropFirst() }
        }
    }

    // MARK: Reading and editing

    static func entry(in document: Document) -> (command: String?, args: [String]?, token: String?)? {
        guard let table = find(table: ["mcp_servers", "aere"], in: document) else { return nil }
        var command: String?
        var args: [String]?
        var token: String?
        var k = table.bodyRange.lowerBound
        while k < table.bodyRange.upperBound {
            let key = keyName(of: document.lines[k])
            let (text, count) = valueText(startingAt: k, in: document, limit: table.bodyRange.upperBound)
            if key == "command" { command = parseStringValue(text) }
            if key == "args" { args = parseStringArray(text) }
            if key == "env" { token = parseInlineToken(text) }
            k += max(1, count)
        }
        if let env = find(table: ["mcp_servers", "aere", "env"], in: document) {
            for k in env.bodyRange where keyName(of: document.lines[k]) == AgentClientTokens.environmentName {
                let (text, _) = valueText(startingAt: k, in: document, limit: env.bodyRange.upperBound)
                token = parseStringValue(text)
            }
        }
        return (command, args, token)
    }

    /// `AERE_CLIENT_TOKEN` of an inline table `{ AERE_CLIENT_TOKEN = "…", … }` (bare or quoted key), else nil.
    static func parseInlineToken(_ text: String) -> String? {
        var rest = Substring(stripComment(text).trimmingCharacters(in: .whitespaces))
        guard rest.hasPrefix("{") else { return nil }
        rest = rest.dropFirst()
        let name = AgentClientTokens.environmentName
        while true {
            rest = rest.drop(while: { $0 == " " || $0 == "\t" || $0 == "," })
            if rest.isEmpty || rest.hasPrefix("}") { return nil }
            let key: String
            if rest.hasPrefix("\"") || rest.hasPrefix("'") {
                guard let (value, remaining) = parseString(rest) else { return nil }
                key = value
                rest = remaining
            } else {
                let bare = rest.prefix(while: { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" })
                guard !bare.isEmpty else { return nil }
                key = String(bare)
                rest = rest.dropFirst(bare.count)
            }
            rest = rest.drop(while: { $0 == " " || $0 == "\t" })
            guard rest.hasPrefix("=") else { return nil }
            rest = rest.dropFirst()
            guard let (value, remaining) = parseString(rest) else { return nil }
            if key == name { return value }
            rest = remaining
        }
    }

    /// Runs `helper mcp` with a key Aere knows (`knownClientIDs`: the target's live keys, #1660).
    static func isConnected(_ document: Document, helper: String, knownClientIDs: Set<String>) -> Bool {
        guard let found = entry(in: document) else { return false }
        return found.command == helper && found.args == ["mcp"] && found.token.flatMap(AgentClientTokens.clientID(inSettings:)).map {
            knownClientIDs.contains($0)
        } == true
    }

    /// The document's new text with `[mcp_servers.aere]` running `helper mcp` with `env = { AERE_CLIENT_TOKEN = … }`
    /// (an `env` key there is replaced; with a `[mcp_servers.aere.env]` table the key is set in that table instead).
    static func setting(helper: String, token: String, in original: Document) throws -> String {
        try checkNoInlineForm(original)
        let envTable = find(table: ["mcp_servers", "aere", "env"], in: original)
        var document = original
        let nl = document.newline
        let commandLine = "command = " + quoted(helper)
        let argsLine = "args = [\"mcp\"]"
        let envLine = "env = { " + AgentClientTokens.environmentName + " = " + quoted(token) + " }"
        let tokenLine = AgentClientTokens.environmentName + " = " + quoted(token)

        guard let table = find(table: ["mcp_servers", "aere"], in: document) else {
            if envTable != nil { throw Failure(reason: "it has an [mcp_servers.aere.env] table without [mcp_servers.aere]") }
            var text = document.text
            if !text.isEmpty {
                if !text.hasSuffix("\n") { text += nl }
                if !(document.lines.last?.text.trimmingCharacters(in: .whitespaces).isEmpty ?? true) { text += nl }
            }
            return text + "[mcp_servers.aere]" + nl + commandLine + nl + argsLine + nl + envLine + nl
        }

        var commandIndex: (start: Int, count: Int)?
        var argsIndex: (start: Int, count: Int)?
        var envIndex: (start: Int, count: Int)?
        var k = table.bodyRange.lowerBound
        while k < table.bodyRange.upperBound {
            let (_, count) = valueText(startingAt: k, in: document, limit: table.bodyRange.upperBound)
            switch keyName(of: document.lines[k]) {
            case "command": commandIndex = (k, max(1, count))
            case "args": argsIndex = (k, max(1, count))
            case "env":
                if envTable != nil { throw Failure(reason: "it sets the aere server's env twice, which Aere won't guess at") }
                if count > 1 { throw Failure(reason: "the aere server's env spans several lines, which Aere won't merge into") }
                envIndex = (k, max(1, count))
            case let key? where key.hasPrefix("env."):
                throw Failure(reason: "it sets the aere server's env with dotted keys, which Aere won't merge into")
            default: break
            }
            k += max(1, count)
        }

        func replacement(for old: Line, new: String) -> Line {
            // Keep the line's indentation and ending.
            let indent = String(old.text.prefix(while: { $0 == " " || $0 == "\t" }))
            return Line(text: indent + new, ending: old.ending, inString: false)
        }

        // Back to front so the indices stay valid.
        var edits: [(start: Int, count: Int, lines: [Line])] = []
        if let c = commandIndex { edits.append((c.start, c.count, [replacement(for: document.lines[c.start], new: commandLine)])) }
        if let a = argsIndex { edits.append((a.start, a.count, [replacement(for: document.lines[a.start], new: argsLine)])) }
        if let e = envIndex {
            // The other variables of an inline env stay; only the key is set (#1660).
            let (value, _) = valueText(startingAt: e.start, in: document, limit: table.bodyRange.upperBound)
            let inline = stripComment(value).trimmingCharacters(in: .whitespaces)
            guard inline.hasPrefix("{"), inline.hasSuffix("}") else {
                throw Failure(reason: "the aere server's env isn't an inline table Aere can read")
            }
            var merged = envLine
            if let old = parseInlineToken(inline) {
                guard let spelled = [quoted(old), "'" + old + "'"].first(where: { inline.contains($0) }) else {
                    throw Failure(reason: "the aere server's env has a key Aere can't replace")
                }
                merged = "env = " + inline.replacingOccurrences(of: spelled, with: quoted(token))
            } else {
                let inner = inline.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty { merged = "env = { " + tokenLine + ", " + inner + " }" }
            }
            edits.append((e.start, e.count, [replacement(for: document.lines[e.start], new: merged)]))
        }
        var added: [Line] = []
        if commandIndex == nil { added.append(Line(text: commandLine, ending: nl, inString: false)) }
        if argsIndex == nil { added.append(Line(text: argsLine, ending: nl, inString: false)) }
        if envIndex == nil, envTable == nil { added.append(Line(text: envLine, ending: nl, inString: false)) }
        if let envTable {
            // The key goes into the existing [mcp_servers.aere.env] table (its line replaced, or added after the header).
            if let k = envTable.bodyRange.first(where: { keyName(of: document.lines[$0]) == AgentClientTokens.environmentName }) {
                let (_, count) = valueText(startingAt: k, in: document, limit: envTable.bodyRange.upperBound)
                edits.append((k, max(1, count), [replacement(for: document.lines[k], new: tokenLine)]))
            } else {
                if document.lines[envTable.headerIndex].ending.isEmpty { document.lines[envTable.headerIndex].ending = nl }
                edits.append((envTable.headerIndex + 1, 0, [Line(text: tokenLine, ending: nl, inString: false)]))
            }
        }
        if !added.isEmpty {
            // The header line must end with a newline for the new lines to start on their own line.
            if document.lines[table.headerIndex].ending.isEmpty { document.lines[table.headerIndex].ending = nl }
            let after = [commandIndex, argsIndex, envIndex].compactMap { $0 }.map { $0.start + $0.count }.max() ?? (table.headerIndex + 1)
            if after > 0, after <= document.lines.count, document.lines[after - 1].ending.isEmpty {
                document.lines[after - 1].ending = nl
                // A replacement of that very line was built from the old ending.
                for k in edits.indices where edits[k].start + edits[k].count == after && !edits[k].lines.isEmpty {
                    if edits[k].lines[edits[k].lines.count - 1].ending.isEmpty { edits[k].lines[edits[k].lines.count - 1].ending = nl }
                }
            }
            edits.append((after, 0, added))
        }
        for edit in edits.sorted(by: { $0.start > $1.start }) {
            document.lines.replaceSubrange(edit.start..<(edit.start + edit.count), with: edit.lines)
        }
        return document.text
    }
}
