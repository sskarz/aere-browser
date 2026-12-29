//
//  AgentToolsConfigEdit.swift
//  Aere Browser
//
//  Changes one thing in an agent's JSON(C) settings file and leaves every other byte as it was: comments, order, trailing commas
//  and line endings stay (`AgentConnectJSON` finds the places). For what an agent has no command for: taking a server out of
//  OpenCode's settings, and (Plugins & Skills in Settings, 2026-12-29) a skill, tool or plugin that is on or off.
//

import Foundation

// MARK: - Editing a JSON(C) config file in place

nonisolated enum AgentToolsConfigEdit {
    /// `data` without the member at `path` (its key, value and one comma; comments, order and everything else as they
    /// were). Nil when there is no such member.
    static func removing(_ path: [String], from data: Data) throws -> Data? {
        guard !path.isEmpty, !data.allSatisfy({ isWhite($0) }) else { return nil }
        let scan = try AgentConnectJSON.scan(data)
        var object = scan.root
        guard var open = scan.clean.firstIndex(of: UInt8(ascii: "{")) else { return nil }
        for (depth, key) in path.enumerated() {
            guard let index = object.members.lastIndex(where: { $0.key == key }) else { return nil }
            let member = object.members[index]
            if depth == path.count - 1 { return Data(removing(index, of: object, open: open, in: scan)) }
            guard let nested = try? AgentConnectJSON.object(at: member.valueRange.lowerBound, in: scan) else { return nil }
            open = member.valueRange.lowerBound
            object = nested
        }
        return nil
    }

    private static let space = UInt8(ascii: " "), tab = UInt8(ascii: "\t"), newline = UInt8(ascii: "\n"), cr = UInt8(ascii: "\r")
    private static let comma = UInt8(ascii: ","), slash = UInt8(ascii: "/"), star = UInt8(ascii: "*")

    private static func isWhite(_ byte: UInt8) -> Bool { byte == space || byte == tab || byte == newline || byte == cr }

    /// The first byte from `start` (before `limit`) that is neither white space nor inside a comment.
    private static func skipTrivia(_ b: [UInt8], from start: Int, to limit: Int) -> Int {
        var i = start
        while i < limit {
            if isWhite(b[i]) {
                i += 1
            } else if b[i] == slash, i + 1 < limit, b[i + 1] == slash {
                while i < limit, b[i] != newline, b[i] != cr { i += 1 }
            } else if b[i] == slash, i + 1 < limit, b[i + 1] == star {
                i += 2
                while i + 1 < limit, !(b[i] == star && b[i + 1] == slash) { i += 1 }
                i = min(limit, i + 2)
            } else {
                break
            }
        }
        return i
    }

    /// The object's bytes without member `index`: its key and value, its comma (the one after it, a trailing one
    /// included; for the last member without one, the comma before it) and, when it had its line to itself, that line.
    /// A comment before, after or beside it stays. Nothing else left: the object reads "{}".
    private static func removing(_ index: Int, of object: AgentConnectJSON.ObjectInfo, open: Int,
                                 in scan: AgentConnectJSON.Scan) -> [UInt8] {
        let b = scan.bytes
        let member = object.members[index]
        let limit = index + 1 < object.members.count ? object.members[index + 1].keyRange.lowerBound : object.close
        let afterValue = skipTrivia(b, from: member.valueRange.upperBound, to: limit)
        let commaAfter: Int? = afterValue < limit && b[afterValue] == comma ? afterValue : nil
        var commaBefore: Int?
        if commaAfter == nil, index > 0 {
            let before = skipTrivia(b, from: object.members[index - 1].valueRange.upperBound, to: member.keyRange.lowerBound)
            if before < member.keyRange.lowerBound, b[before] == comma { commaBefore = before }
        }
        // A comment between the value and its comma stays: only up to the value then.
        let ownEnd = commaAfter.map { gap in
            (member.valueRange.upperBound..<gap).allSatisfy { isWhite(b[$0]) } ? gap + 1 : member.valueRange.upperBound
        } ?? member.valueRange.upperBound
        var start = member.keyRange.lowerBound
        var lineStart = start
        while lineStart > open + 1, b[lineStart - 1] == space || b[lineStart - 1] == tab { lineStart -= 1 }
        var lineEnd = ownEnd
        while lineEnd < limit, b[lineEnd] == space || b[lineEnd] == tab { lineEnd += 1 }
        let startsLine = b[lineStart - 1] == newline || b[lineStart - 1] == cr
        var end: Int
        if startsLine, lineEnd < b.count, b[lineEnd] == newline || b[lineEnd] == cr {
            // Its own line: the whole line goes (no blank line left).
            start = lineStart
            end = lineEnd + (b[lineEnd] == cr && lineEnd + 1 < b.count && b[lineEnd + 1] == newline ? 2 : 1)
        } else {
            // It shares its line (with a comment, the brace or another member): only it, its comma and the blanks after
            // (or, when the comma before it goes, the blanks between that comma and it).
            end = lineEnd
            if let commaBefore, lineStart == commaBefore + 1 { start = lineStart }
        }
        // A comma kept by the comment rule above (after a comment): it goes on its own.
        let strayComma = ownEnd == member.valueRange.upperBound ? commaAfter : nil
        let removed: (Int) -> Bool = { ($0 >= start && $0 < end) || $0 == commaBefore || $0 == strayComma }
        // Nothing but white space left between the brackets: "{}", or "[]" for a list.
        if ((open + 1)..<object.close).allSatisfy({ removed($0) || isWhite(b[$0]) }) {
            start = open + 1
            end = object.close
            commaBefore = nil
        }
        var drop = Set(start..<end)
        if let commaBefore { drop.insert(commaBefore) }
        if let strayComma { drop.insert(strayComma) }
        return b.indices.filter { !drop.contains($0) }.map { b[$0] }
    }

    // MARK: Setting

    /// `data` with `value` at `path`; the objects on the way are made when they aren't there. An empty file is `{}`.
    static func setting(_ value: Any, at path: [String], in data: Data) throws -> Data {
        guard let key = path.last else { return data }
        let data = data.allSatisfy({ isWhite($0) }) ? Data("{}\n".utf8) : data
        let scan = try AgentConnectJSON.scan(data)
        var object = scan.root, open = scan.clean.firstIndex(of: UInt8(ascii: "{")) ?? 0
        for (depth, name) in path.enumerated() {
            guard let member = object.members.last(where: { $0.key == name }) else {
                // What is missing, from here down.
                var made = value
                for key in path[(depth + 1)...].reversed() { made = [key: made] }
                let text = AgentConnectJSON.quoted(name) + ": " + json(made)
                return inserting(text, after: object.members.last, open: open, close: object.close, in: scan)
            }
            if depth == path.count - 1 {
                var bytes = scan.bytes
                bytes.replaceSubrange(member.valueRange, with: Array(json(value).utf8))
                return Data(bytes)
            }
            guard let nested = try? AgentConnectJSON.object(at: member.valueRange.lowerBound, in: scan) else {
                throw AgentToolsFailure("“\(name)” in the settings isn’t what Aere expects, so \(key) was left as it is.")
            }
            open = member.valueRange.lowerBound
            object = nested
        }
        return data
    }

    // MARK: Lists

    /// `data` with `element` at the end of the list at `path`, which is made when it isn't there.
    static func appending(_ element: Any, toListAt path: [String], in data: Data) throws -> Data {
        guard !data.allSatisfy({ isWhite($0) }) else { return try setting([element], at: path, in: data) }
        let scan = try AgentConnectJSON.scan(data)
        guard let place = try valueRange(at: path, in: scan) else { return try setting([element], at: path, in: data) }
        let list = try list(place, in: scan)
        return inserting(json(element), after: list.members.last, open: place.lowerBound, close: list.close, in: scan)
    }

    /// `data` without the elements of the list at `path` that `matches` says; nil when none does.
    static func removing(fromListAt path: [String], in data: Data, where matches: (Any) -> Bool) throws -> Data? {
        guard !data.allSatisfy({ isWhite($0) }) else { return nil }
        var data = data, isChanged = false
        while true {
            let scan = try AgentConnectJSON.scan(data)
            guard let place = try valueRange(at: path, in: scan) else { break }
            let list = try list(place, in: scan)
            let index = list.members.lastIndex { member in
                (try? JSONSerialization.jsonObject(with: Data(scan.clean[member.valueRange]), options: [.fragmentsAllowed])).map(matches) == true
            }
            guard let index else { break }
            data = Data(removing(index, of: list, open: place.lowerBound, in: scan))
            isChanged = true
        }
        return isChanged ? data : nil
    }

    private static func valueRange(at path: [String], in scan: AgentConnectJSON.Scan) throws -> Range<Int>? {
        var object = scan.root
        for (depth, key) in path.enumerated() {
            guard let member = object.members.last(where: { $0.key == key }) else { return nil }
            if depth == path.count - 1 { return member.valueRange }
            object = try AgentConnectJSON.object(at: member.valueRange.lowerBound, in: scan)
        }
        return nil
    }

    /// A list's elements, as members without a key.
    private static func list(_ range: Range<Int>, in scan: AgentConnectJSON.Scan) throws -> AgentConnectJSON.ObjectInfo {
        let b = scan.clean, close = range.upperBound - 1
        guard b[range.lowerBound] == UInt8(ascii: "["), close > range.lowerBound else { throw AgentToolsFailure("A list in the settings isn’t one, so Aere left it as it is.") }
        var elements: [Range<Int>] = [], depth = 0, isInText = false, start: Int?, end = range.lowerBound
        var i = range.lowerBound + 1
        func finish() { if let first = start { elements.append(first..<end) } }
        while i < close {
            let byte = b[i]
            if isInText {
                if byte == UInt8(ascii: "\\") { i += 1 } else if byte == UInt8(ascii: "\"") { isInText = false }
                end = i + 1
            } else if byte == comma, depth == 0 {
                finish()
                start = nil
            } else if !isWhite(byte) {
                if start == nil { start = i }
                if byte == UInt8(ascii: "\"") { isInText = true }
                if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") { depth += 1 }
                if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") { depth -= 1 }
                end = i + 1
            }
            i += 1
        }
        finish()
        return .init(close: close, members: elements.map { .init(key: "", keyRange: $0, valueRange: $0) })
    }

    /// `text` as the last thing between two brackets: on a line of its own when the one before it has one.
    private static func inserting(_ text: String, after last: AgentConnectJSON.Member?, open: Int, close: Int, in scan: AgentConnectJSON.Scan) -> Data {
        var bytes = scan.bytes
        let line = AgentConnectJSON.newlineStyle(of: bytes)
        if let last {
            let own = indent(before: last.keyRange.lowerBound, in: bytes)
            bytes.insert(contentsOf: Array((own.map { "," + line + $0 } ?? ", ").utf8) + Array(text.utf8), at: last.valueRange.upperBound)
            return Data(bytes)
        }
        let outer = lineStart(of: open, in: bytes)
        let unit = scan.root.members.first.flatMap { indent(before: $0.keyRange.lowerBound, in: bytes) }.flatMap { $0.isEmpty ? nil : $0 } ?? "  "
        // (Up to a comment that is in there, or the closing bracket.)
        let rest = (open + 1)..<close
        let isBlank = rest.allSatisfy { isWhite(bytes[$0]) }
        bytes.replaceSubrange(isBlank ? rest : (open + 1)..<(open + 1), with: Array((line + outer + unit + text + (isBlank ? line + outer : "")).utf8))
        return Data(bytes)
    }

    /// The white space before `index` when nothing else is before it on its line.
    private static func indent(before index: Int, in b: [UInt8]) -> String? {
        var i = index
        while i > 0, b[i - 1] == space || b[i - 1] == tab { i -= 1 }
        return i > 0 && (b[i - 1] == newline || b[i - 1] == cr) ? String(decoding: b[i..<index], as: UTF8.self) : nil
    }

    /// The white space the line of `index` starts with.
    private static func lineStart(of index: Int, in b: [UInt8]) -> String {
        var start = index
        while start > 0, b[start - 1] != newline, b[start - 1] != cr { start -= 1 }
        var end = start
        while end < index, b[end] == space || b[end] == tab { end += 1 }
        return String(decoding: b[start..<end], as: UTF8.self)
    }

    private static func json(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes, .sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
}
