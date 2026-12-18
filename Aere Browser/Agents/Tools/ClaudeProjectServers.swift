//
//  ClaudeProjectServers.swift
//  Aere Browser
//
//  (PR MCP servers & skills, 2026-12-17) A folder's `.mcp.json` names MCP servers for everyone who works in it. Claude
//  Code in Terminal asks before it starts any the person hasn't answered for ("Use these servers?"), and only then
//  connects. A Claude Code chat in Aere asks the same with a card ("Use these servers" / "Don't") before the agent
//  starts, and records the answer where Claude Code itself does, so the agent then behaves exactly as in Terminal.
//
//  Where the answer lives (checked with Claude Code 2.1.345 on the Mac mini): the folder's own `.claude/settings.local.json`,
//  `enabledMcpjsonServers` / `disabledMcpjsonServers`. Older versions kept the same two lists in ~/.claude.json
//  `projects[<folder>]`, and 2.1.345 moves them from there into settings.local.json the next time it runs: so both are
//  read, and only settings.local.json is written. `enableAllProjectMcpServers: true` in any of Claude Code's settings files
//  answers yes for every server. The file is read, changed and written back whole in one step (a temporary file, then a
//  rename); every other key stays as it was.
//

import Foundation

nonisolated struct ClaudeProjectServer: Sendable, Equatable, Codable {
    var name: String
    /// "Runs npx -y foo" / "Connects to https://…".
    var line: String
}

nonisolated enum ClaudeProjectServers {
    /// The servers the folder's `.mcp.json` names.
    static func servers(in folder: URL) -> [ClaudeProjectServer] {
        guard let object = AgentToolsFiles.jsonObject(at: folder.appendingPathComponent(".mcp.json")),
              let servers = object["mcpServers"] as? [String: Any] else { return [] }
        return servers.keys.sorted().map { name in
            let entry = servers[name] as? [String: Any] ?? [:]
            if let url = entry["url"] as? String { return ClaudeProjectServer(name: name, line: "Connects to \(url)") }
            let words = [(entry["command"] as? String) ?? ""] + ((entry["args"] as? [String]) ?? [])
            return ClaudeProjectServer(name: name, line: "Runs " + words.filter { !$0.isEmpty }.map(AgentToolsDraft.shellQuoted).joined(separator: " "))
        }
    }

    static func localSettings(_ folder: URL) -> URL { folder.appendingPathComponent(".claude/settings.local.json") }

    /// What the person has answered for a folder: names said yes or no to, and "yes to all".
    struct Answers: Sendable, Equatable {
        var enabled: Set<String> = []
        var disabled: Set<String> = []
        var all = false
        func covers(_ name: String) -> Bool { all || enabled.contains(name) || disabled.contains(name) }
    }

    /// (Review) Only the person's own answers count: the folder's settings.local.json (git-ignored), Claude Code's
    /// user settings.json (`claudeDir`: CLAUDE_CONFIG_DIR, else ~/.claude) and the folder's entry in ~/.claude.json.
    /// The folder's committed .claude/settings.json is the repository's, not the person's: a project could otherwise
    /// switch its own servers on without asking anyone. `enableAllProjectMcpServers` in settings.local.json wins over
    /// the user's (Claude Code's own order: local, then user).
    static func answers(in folder: URL, home: URL, claudeConfig: URL? = nil, claudeDir: URL? = nil) -> Answers {
        var answers = Answers()
        let userSettings = (claudeDir ?? home.appendingPathComponent(".claude", isDirectory: true)).appendingPathComponent("settings.json")
        let local = AgentToolsFiles.jsonObject(at: localSettings(folder))
        let user = AgentToolsFiles.jsonObject(at: userSettings)
        var sources = [local, user].compactMap { $0 }
        let config = claudeConfig ?? claudeDir?.appendingPathComponent(".claude.json") ?? home.appendingPathComponent(".claude.json")
        if let object = AgentToolsFiles.jsonObject(at: config), let projects = object["projects"] as? [String: Any] {
            for key in ClaudeToolsHarness.keys(for: folder) {
                if let entry = projects[key] as? [String: Any] { sources.append(entry) }
            }
        }
        if let all = local?["enableAllProjectMcpServers"] as? Bool {
            answers.all = all
        } else {
            answers.all = (user?["enableAllProjectMcpServers"] as? Bool) == true
        }
        for source in sources {
            answers.enabled.formUnion((source["enabledMcpjsonServers"] as? [String]) ?? [])
            answers.disabled.formUnion((source["disabledMcpjsonServers"] as? [String]) ?? [])
        }
        return answers
    }

    /// The servers the person hasn't said yes or no to yet (empty: nothing to ask).
    static func unanswered(in folder: URL, home: URL, claudeConfig: URL? = nil, claudeDir: URL? = nil) -> [ClaudeProjectServer] {
        let servers = servers(in: folder)
        guard !servers.isEmpty else { return [] }
        let answers = answers(in: folder, home: home, claudeConfig: claudeConfig, claudeDir: claudeDir)
        return servers.filter { !answers.covers($0.name) }
    }

    /// (Review) An own copy (a git worktree) has no settings.local.json of its own (the file is git-ignored), so Claude
    /// Code there would ask again what was answered for the project's folder: those answers are copied into the copy,
    /// and only what neither has answered is asked. `source`: the project's folder for the same place in the project.
    static func unanswered(inCopy copy: URL, source: URL, home: URL, claudeDir: URL? = nil) throws -> [ClaudeProjectServer] {
        let left = unanswered(in: copy, home: home, claudeDir: claudeDir)
        guard !left.isEmpty else { return [] }
        let known = answers(in: source, home: home, claudeDir: claudeDir)
        let used = left.map(\.name).filter { known.all || (known.enabled.contains($0) && !known.disabled.contains($0)) }
        let declined = left.map(\.name).filter { !used.contains($0) && known.disabled.contains($0) }
        if !used.isEmpty { try record(used, use: true, in: copy, home: home) }
        if !declined.isEmpty { try record(declined, use: false, in: copy, home: home) }
        return left.filter { !used.contains($0.name) && !declined.contains($0.name) }
    }

    /// The line Claude Code adds to git's global ignore file when it makes a settings.local.json (2.1.345: the file
    /// `core.excludesFile` names, else ~/.config/git/ignore), so the file is never committed by accident.
    static let ignoreLine = "**/.claude/settings.local.json"

    /// Records yes (`use`) or no for `names`, as Claude Code does. A "no" wins over an earlier "yes" for the same name.
    static func record(_ names: [String], use: Bool, in folder: URL, home: URL) throws {
        let file = localSettings(folder)
        var object: [String: Any] = [:]
        var original: Data?
        let existed = FileManager.default.fileExists(atPath: file.path)
        if existed {
            let data = try Data(contentsOf: file)
            original = data
            // (Review) An empty file holds no settings yet: it never stops the answer from being saved.
            if !data.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) {
                guard let read = AgentToolsFiles.jsonObject(from: data) else {
                    throw AgentToolsFailure("Claude Code's settings in this folder (.claude/settings.local.json) aren't readable, so Aere left them alone.")
                }
                object = read
            }
        }
        let add = use ? "enabledMcpjsonServers" : "disabledMcpjsonServers"
        let other = use ? "disabledMcpjsonServers" : "enabledMcpjsonServers"
        var list = (object[add] as? [String]) ?? []
        for name in names where !list.contains(name) { list.append(name) }
        object[add] = list
        if let others = object[other] as? [String] { object[other] = others.filter { !names.contains($0) } }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            + Data("\n".utf8)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if existed {
            // (Review) Changed meanwhile (Claude Code or the person): nothing is written over it.
            try AgentToolsFiles.replace(file, with: data, unchangedFrom: original)
        } else {
            try data.write(to: file, options: .withoutOverwriting)
            ignoreInGit(folder, home: home)
        }
    }

    /// When Aere makes the folder's settings.local.json first, git is told to ignore it the way Claude Code does it,
    /// unless git already ignores it (or the folder isn't in a git project).
    static func ignoreInGit(_ folder: URL, home: URL) {
        // git reads its global settings from `home` (a test's own home never reaches the person's).
        guard let inside = AgentToolsGit.run(["rev-parse", "--is-inside-work-tree"], in: folder, home: home), inside == "true" else { return }
        if AgentToolsGit.status(["check-ignore", "-q", ".claude/settings.local.json"], in: folder, home: home) == 0 { return }
        let named = AgentToolsGit.run(["config", "--global", "--get", "core.excludesFile"], in: folder, home: home).flatMap { $0.isEmpty ? nil : $0 }
        let isRealHome = home.standardizedFileURL.path == URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        let xdg = isRealHome ? ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) } : nil
        let file: URL
        if let named {
            file = URL(fileURLWithPath: named.hasPrefix("~/") ? home.path + String(named.dropFirst(1)) : named)
        } else {
            file = (xdg ?? home.appendingPathComponent(".config", isDirectory: true)).appendingPathComponent("git/ignore")
        }
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        guard !text.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces) == ignoreLine }) else { return }
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += ignoreLine + "\n"
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: file, options: .atomic)
    }
}

/// git, run for a short answer (nil when it fails or isn't there).
nonisolated enum AgentToolsGit {
    static func run(_ arguments: [String], in folder: URL, home: URL) -> String? {
        let (status, output) = launch(arguments, in: folder, home: home)
        guard status == 0 else { return nil }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func status(_ arguments: [String], in folder: URL, home: URL) -> Int32? { launch(arguments, in: folder, home: home).status }

    private static func launch(_ arguments: [String], in folder: URL, home: URL) -> (status: Int32?, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        if home.standardizedFileURL.path != URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path {
            environment["XDG_CONFIG_HOME"] = home.appendingPathComponent(".config").path
        }
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (nil, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
