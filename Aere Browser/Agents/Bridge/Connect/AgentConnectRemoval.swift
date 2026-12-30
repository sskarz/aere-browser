//
//  AgentConnectRemoval.swift
//  Aere Browser
//
//  (Managing things, part 5) Disconnect: takes Aere's own entry out of an agent's settings file, and Aere's own skills out of
//  its skills folder. Nothing else in the file changes, not one byte. What Aere can't read for sure it refuses to edit: the
//  entry then stays, and the person is told why.
//
//  An `aere` entry that runs something else than an Aere app's helper is the person's own and is never removed.
//

import Foundation

nonisolated enum AgentConnectRemoval {
    /// Whether an `aere` entry with this command is one Aere wrote (by this copy or another one).
    static func isOurs(_ command: String?, helper: String) -> Bool {
        guard let command else { return false }
        return command == helper || AgentConnectPlacement.isAereHelper(command)
    }

    static let notOurs = "its “aere” entry runs something else, so it isn’t Aere’s to remove"
    static let wontGuess = "it defines the aere server in a way Aere won’t guess at"

    // MARK: Skills

    /// (Tests) What moves a file to the Trash. Tests never reach the person's own Trash.
    nonisolated(unsafe) static var trash: @Sendable (URL) throws -> Void = { file in
        if AereBuildIdentity.isTestProcess { throw AgentError(code: .unsupported, message: "No Trash in tests.") }
        try FileManager.default.trashItem(at: file, resultingItemURL: nil)
    }

    /// One of Aere's skills in an agent's skills folder: its `SKILL.md`, and what Aere put beside it (the browsing skill's `aere` command, a guide).
    struct Skill: Equatable, Sendable {
        var name: String
        var folder: URL
    }

    private enum File { case unchanged, edited }

    /// The files in the skill's folder that Aere wrote. One without Aere's mark is someone else's and isn't listed.
    private static func ownFiles(of skill: Skill) throws -> [(url: URL, state: File)] {
        func text(_ name: String) throws -> String? {
            try AgentConnectFiles.read(skill.folder.appendingPathComponent(name)).map { String(decoding: $0, as: UTF8.self) }
        }
        var files: [(url: URL, state: File)] = []
        if let text = try text("SKILL.md"), text.hasPrefix("---\nname: \(skill.name)\n") {
            files.append((skill.folder.appendingPathComponent("SKILL.md"), AgentSkillVersions.isShipped(text, skill: skill.name) ? .unchanged : .edited))
        }
        if skill.name == ArtifactSkill.folderName, let guide = ArtifactSkill.file.guide, let text = try text(guide.file), text.hasPrefix(guide.start) {
            let isOurs = AgentSkillVersions.isShipped(text, skill: "\(skill.name)/\(guide.file)")
            files.append((skill.folder.appendingPathComponent(guide.file), isOurs ? .unchanged : .edited))
        }
        if skill.name == "aere", let text = try text("aere"), text.contains("# Written by Aere Browser") {
            files.append((skill.folder.appendingPathComponent("aere"), AgentSkillVersions.isShippedCommand(text) ? .unchanged : .edited))
        }
        return files
    }

    static func exists(_ skill: Skill) -> Bool { (try? ownFiles(of: skill).isEmpty) == false }

    /// Takes Aere's own files out of one skill's folder, and the folder when nothing else is in it. A file that isn't as Aere
    /// wrote it holds someone's work: it goes to the Trash. Returns whether one did.
    static func remove(_ skill: Skill, home: URL) throws -> Bool {
        guard AgentConnectFiles.exists(skill.folder) else { return false }
        try AgentConnectFiles.checkInside(skill.folder, home: home)
        var wasEdited = false
        for file in try ownFiles(of: skill) {
            switch file.state {
            case .unchanged: try FileManager.default.removeItem(at: file.url)
            case .edited:
                try trash(file.url)
                wasEdited = true
            }
        }
        // (Only an empty folder goes: `rmdir` refuses any other.)
        rmdir(skill.folder.path)
        return wasEdited
    }
}

// MARK: - JSON(C)

nonisolated extension AgentConnectJSON {
    /// The file's new bytes without Aere's own `mcpServers.aere` (and the key it held); nil when there is no `aere` entry.
    static func removing(helper: String, from original: Scan) throws -> (data: Data, token: String?)? {
        guard let entry = try existingEntry(in: original) else { return nil }
        guard AgentConnectRemoval.isOurs(entry.command, helper: helper) else { throw Failure(reason: AgentConnectRemoval.notOurs) }
        var scan = original
        // A file can name it twice; the last one counts. Each of Aere's goes, or an older one would come back to life.
        while let next = try existingEntry(in: scan), AgentConnectRemoval.isOurs(next.command, helper: helper) {
            let found = try locate(in: scan)
            guard let object = found.serversObject, let index = object.members.lastIndex(where: { $0.key == "aere" }) else { break }
            scan = try Self.scan(removing(member: index, of: object, from: scan.bytes))
        }
        guard try sameWithoutAere(original, scan) else { throw Failure(reason: "Aere couldn’t take its entry out and keep the rest as it is") }
        return (Data(scan.bytes), entry.token)
    }

    /// Everything but the `aere` server reads the same in both.
    private static func sameWithoutAere(_ old: Scan, _ new: Scan) throws -> Bool {
        func rest(_ scan: Scan) throws -> NSDictionary {
            var root = try parse(scan)
            if var servers = root["mcpServers"] as? [String: Any] {
                servers["aere"] = nil
                root["mcpServers"] = servers
            }
            return root as NSDictionary
        }
        return try rest(old).isEqual(rest(new))
    }

    private static func isBlank(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 }
    private static func isSpace(_ byte: UInt8) -> Bool { isBlank(byte) || byte == 0x0A || byte == 0x0D }

    /// The comma after the value that ends at `index`, past spaces and comments.
    private static func comma(after index: Int, in bytes: [UInt8]) -> Int? {
        var i = index
        while i < bytes.count {
            if isSpace(bytes[i]) { i += 1; continue }
            if bytes[i] == UInt8(ascii: ",") { return i }
            guard bytes[i] == UInt8(ascii: "/"), i + 1 < bytes.count else { return nil }
            if bytes[i + 1] == UInt8(ascii: "/") {
                while i < bytes.count, bytes[i] != 0x0A, bytes[i] != 0x0D { i += 1 }
            } else {
                i += 2
                while i + 1 < bytes.count, !(bytes[i] == UInt8(ascii: "*") && bytes[i + 1] == UInt8(ascii: "/")) { i += 1 }
                i += 2
            }
        }
        return nil
    }

    private static func removing(member index: Int, of object: ObjectInfo, from bytes: [UInt8]) throws -> Data {
        let member = object.members[index]
        let isLast = index == object.members.count - 1
        var lower = member.keyRange.lowerBound, upper = member.valueRange.upperBound
        var alone: [Int] = []  // commas that go by themselves
        if !isLast || object.trailingComma {
            guard let own = comma(after: upper, in: bytes) else { throw Failure(reason: "a comma is missing") }
            if bytes[upper..<own].allSatisfy(isSpace) { upper = own + 1 } else { alone.append(own) }
        } else if index > 0 {
            guard let before = comma(after: object.members[index - 1].valueRange.upperBound, in: bytes) else {
                throw Failure(reason: "a comma is missing")
            }
            alone.append(before)
        }
        var lineStart = lower, lineEnd = upper
        while lineStart > 0, isBlank(bytes[lineStart - 1]) { lineStart -= 1 }
        while lineEnd < bytes.count, isBlank(bytes[lineEnd]) { lineEnd += 1 }
        let startsLine = lineStart == 0 || bytes[lineStart - 1] == 0x0A || bytes[lineStart - 1] == 0x0D
        let endsLine = lineEnd < bytes.count && (bytes[lineEnd] == 0x0A || bytes[lineEnd] == 0x0D)
        if startsLine, endsLine {
            // It has its lines to itself: they go whole.
            lower = lineStart
            upper = lineEnd + (bytes[lineEnd] == 0x0D && lineEnd + 1 < bytes.count && bytes[lineEnd + 1] == 0x0A ? 2 : 1)
        } else if !isLast {
            upper = lineEnd
        } else if !startsLine {
            lower = lineStart
        }
        var result = bytes
        var removed = 0
        // (Back to front, so the places before stay right.)
        for range in ([lower..<upper] + alone.map { $0..<($0 + 1) }).sorted(by: { $0.lowerBound > $1.lowerBound }) {
            result.removeSubrange(range)
            removed += range.count
        }
        if object.members.count == 1 {
            // Nothing but spaces left between the braces: `{}`.
            let close = object.close - removed
            var open = close
            while open > 0, isSpace(result[open - 1]) { open -= 1 }
            if open > 0, result[open - 1] == UInt8(ascii: "{") { result.removeSubrange(open..<close) }
        }
        return Data(result)
    }
}

// MARK: - TOML

nonisolated extension AgentConnectTOML {
    private static let aerePath = ["mcp_servers", "aere"]

    /// The file's new bytes without `[mcp_servers.aere]` and the tables under it (and the key it held); nil when there is none.
    static func removing(helper: String, from data: Data) throws -> (data: Data, token: String?)? {
        guard let (mark, text) = text(of: data) else { throw Failure(reason: "it isn’t UTF-8 text") }
        return try removing(helper: helper, from: text).map { (mark + Data($0.text.utf8), $0.token) }
    }

    static func removing(helper: String, from text: String) throws -> (text: String, token: String?)? {
        let document = Document(text)
        let all = try statements(text)
        let ours = tables(all).filter { $0.path.starts(with: aerePath) }
        // All servers in one value or an array, or a key that reaches into Aere's from outside (`mcp_servers.aere.command = …`).
        let inOurTables = ours.flatMap { Array($0.lines) }
        guard !all.contains(where: { statement in
            switch statement.kind {
            case .table: false
            case .arrayTable: statement.path == ["mcp_servers"] || statement.path == aerePath
            case .key: statement.path == ["mcp_servers"] || statement.path.starts(with: aerePath)
                && !inOurTables.contains(statement.lines.lowerBound)
            }
        }) else { throw Failure(reason: AgentConnectRemoval.wontGuess) }
        // Connect finds its table line by line, this reads the whole file: an edit needs both to mean the same one.
        let found = entry(in: document)
        guard !ours.isEmpty else {
            guard found == nil, find(table: aerePath, in: document) == nil else { throw Failure(reason: unclear) }
            return nil
        }
        let servers = ours.filter { $0.path.count == 2 && !$0.isArray }
        guard servers.count == 1, let server = servers.first else {
            throw Failure(reason: "it doesn’t define the aere server exactly once")
        }
        let command = all.first { $0.kind == .key && $0.path == aerePath + ["command"] }.flatMap { parseStringValue($0.value) }
        guard let found, found.command == command, find(table: aerePath, in: document)?.headerIndex == server.lines.lowerBound,
              ours.allSatisfy({ $0.lines.upperBound <= document.lines.count }) else { throw Failure(reason: unclear) }
        guard AgentConnectRemoval.isOurs(command, helper: helper) else { throw Failure(reason: AgentConnectRemoval.notOurs) }
        var result = document
        // What comes after a table's last key (empty lines, a comment over the next table) isn't its own.
        for table in ours.reversed() { result.lines.removeSubrange(table.lines) }
        // The edit is proved before anything is written: Aere's server is gone both ways, every other statement says the same.
        let new = result.text
        let left = try statements(new), others = all.filter { !$0.path.starts(with: aerePath) }
        let rescanned = Document(new)
        guard find(table: aerePath, in: rescanned) == nil, entry(in: rescanned) == nil, left.count == others.count,
              zip(left, others).allSatisfy({ $0.says($1) }) else {
            throw Failure(reason: "Aere couldn’t take its entry out and keep the rest as it is")
        }
        return (new, found.token)
    }

    private static let unclear = "Aere can’t tell for sure which lines are its own"

    struct Outlined {
        var path: [String]
        var isArray: Bool
        /// Its header up to its last key's last line.
        var lines: Range<Int>
    }

    private static func tables(_ statements: [Statement]) -> [Outlined] {
        var tables: [Outlined] = []
        for statement in statements {
            if statement.kind != .key {
                tables.append(Outlined(path: statement.path, isArray: statement.kind == .arrayTable, lines: statement.lines))
            } else if !tables.isEmpty {
                tables[tables.count - 1].lines = tables[tables.count - 1].lines.lowerBound..<statement.lines.upperBound
            }
        }
        return tables
    }
}
