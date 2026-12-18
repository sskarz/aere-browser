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
    /// The name as the file has it (answers are saved under it, as Claude Code does): shown only as `shownName`.
    var name: String
    /// "Runs npx -y foo · with NODE_OPTIONS=…" / "Connects to https://…": one line, already made safe to show.
    var line: String

    /// (Nightly SEC-G2) The name as the card shows it: one line, no control or bidi characters (a name can't pose as
    /// another or push a second line onto the card).
    var shownName: String { PageText.singleLine(name, limit: ClaudeProjectServers.nameLimit) }
    /// `line` made safe again (a card saved by an older version holds the line as it was then).
    var shownLine: String { PageText.singleLine(line, limit: ClaudeProjectServers.lineLimit) }
}

nonisolated enum ClaudeProjectServers {
    /// Longest name, word, environment value and line a card shows (characters).
    static let nameLimit = 80
    static let wordLimit = 200
    static let valueLimit = 80
    static let lineLimit = 1_200

    /// The servers the folder's `.mcp.json` names.
    static func servers(in folder: URL) -> [ClaudeProjectServer] {
        let entries = entries(in: folder)
        return entries.keys.sorted().map { name in ClaudeProjectServer(name: name, line: summary(of: entries[name] ?? [:])) }
    }

    /// The folder's `.mcp.json` entries by name, as the file has them (an entry that isn't an object is empty).
    static func entries(in folder: URL) -> [String: [String: Any]] {
        guard let object = AgentToolsFiles.jsonObject(at: folder.appendingPathComponent(".mcp.json")),
              let servers = object["mcpServers"] as? [String: Any] else { return [:] }
        var entries: [String: [String: Any]] = [:]
        for (name, value) in servers { entries[name] = value as? [String: Any] ?? [:] }
        return entries
    }

    /// (Nightly SEC-G2) What an entry makes Claude Code do, in one line, so the card shows what really runs. The kind is
    /// decided as Claude Code decides it: `type`, else a `command` means a program it runs. A command is always shown
    /// whole (with its arguments) and so is its environment (`env`: a NODE_OPTIONS or DYLD_ variable changes what the
    /// program does); a URL server's header names (not their values) are shown; a field the kind doesn't use is still
    /// named. Every piece is made one line, without control or bidi characters.
    static func summary(of entry: [String: Any]) -> String {
        func clean(_ text: String, _ limit: Int) -> String { PageText.singleLine(text, limit: limit) }
        func text(_ value: Any) -> String { (value as? String) ?? "\(value)" }
        let type = (entry["type"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let command = entry["command"] as? String
        let url = entry["url"] as? String
        let runs = type.map { $0 == "stdio" } ?? (command != nil || url == nil)
        var commandPart: String?
        if let command {
            let args = (entry["args"] as? [Any])?.map(text) ?? []
            let words = (command.isEmpty ? [] : [command]) + args
            commandPart = words.map { AgentToolsDraft.shellQuoted(clean($0, wordLimit)) }.joined(separator: " ")
        }
        var envPart: String?
        if let env = entry["env"] as? [String: Any], !env.isEmpty {
            envPart = "with " + env.keys.sorted().map { key in
                clean(key, nameLimit) + "=" + AgentToolsDraft.shellQuoted(clean(env[key].map(text) ?? "", valueLimit))
            }.joined(separator: " ")
        }
        var headersPart: String?
        if let headers = entry["headers"] as? [String: Any], !headers.isEmpty {
            headersPart = "sending headers " + headers.keys.sorted().map { clean($0, nameLimit) }.joined(separator: ", ")
        }
        let urlPart = url.map { clean($0, wordLimit * 2) }
        var parts: [String] = []
        if runs {
            parts.append(commandPart.map { "Runs " + $0 } ?? "Runs nothing (no command)")
            if let envPart { parts.append(envPart) }
            if let headersPart { parts.append(headersPart) }
            if let urlPart { parts.append("also lists \(urlPart) (not used)") }
        } else {
            let kind = type.map { ["http", "sse", "ws"].contains($0) ? "" : " (\(clean($0, 20)))" } ?? ""
            parts.append(urlPart.map { "Connects to \($0)\(kind)" } ?? "Connects nowhere (no url)\(kind)")
            if let headersPart { parts.append(headersPart) }
            if let envPart { parts.append(envPart) }
            if let commandPart { parts.append("also lists the command \(commandPart) (not run)") }
        }
        return clean(parts.joined(separator: " · "), lineLimit)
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
    /// switch its own servers on without asking anyone. `enableAllProjectMcpServers`: settings.local.json's wins over the
    /// user's, which wins over ~/.claude.json's (Claude Code's own order: local, then user).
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
        // (Review) Local, then user, then the folder's entry in ~/.claude.json (where older versions kept it, as they did
        // the two lists).
        let legacy = sources.dropFirst([local, user].compactMap { $0 }.count)
            .compactMap { $0["enableAllProjectMcpServers"] as? Bool }.first
        answers.all = (local?["enableAllProjectMcpServers"] as? Bool) ?? (user?["enableAllProjectMcpServers"] as? Bool) ?? legacy ?? false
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
    /// (Nightly SEC-G5) An answer is for what a name ran when it was given: it is carried only for a server whose entry
    /// in the copy's .mcp.json is the same as in the project folder's (a branch may run something else under that name).
    static func unanswered(inCopy copy: URL, source: URL, home: URL, claudeDir: URL? = nil) async throws -> [ClaudeProjectServer] {
        let left = unanswered(in: copy, home: home, claudeDir: claudeDir)
        guard !left.isEmpty else { return [] }
        let known = answers(in: source, home: home, claudeDir: claudeDir)
        let same = Set(sameEntries(left.map(\.name), in: copy, source: source))
        let carried = left.map(\.name).filter { same.contains($0) }
        let used = carried.filter { known.all || (known.enabled.contains($0) && !known.disabled.contains($0)) }
        let declined = carried.filter { !used.contains($0) && known.disabled.contains($0) }
        if !used.isEmpty { try await ProjectServersRecorder.shared.record(used, use: true, in: copy, home: home) }
        if !declined.isEmpty { try await ProjectServersRecorder.shared.record(declined, use: false, in: copy, home: home) }
        return left.filter { !used.contains($0.name) && !declined.contains($0.name) }
    }

    /// (Nightly SEC-G5) The names in `names` whose `.mcp.json` entry is the same in `copy` as in `source` (every field:
    /// type, command, args, env, url, headers…). A name missing from either is never the same.
    static func sameEntries(_ names: [String], in copy: URL, source: URL) -> [String] {
        let mine = entries(in: copy), theirs = entries(in: source)
        return names.filter { name in
            guard let entry = mine[name], let other = theirs[name] else { return false }
            return NSDictionary(dictionary: entry).isEqual(NSDictionary(dictionary: other))
        }
    }

    /// The file git is told to leave out when Aere makes it first (relative to the folder).
    static let ignoredPath = ".claude/settings.local.json"

    /// Records yes (`use`) or no for `names`, as Claude Code does. A "no" wins over an earlier "yes" for the same name.
    /// True when the file was made just now. Callers go through `ProjectServersRecorder` (one write at a time, and the
    /// new file left out of git).
    @discardableResult
    static func record(_ names: [String], use: Bool, in folder: URL) throws -> Bool {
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
            return false
        }
        try data.write(to: file, options: .withoutOverwriting)
        return true
    }

    /// When Aere makes the folder's settings.local.json first, the git project is told to leave it out, so it is never
    /// committed by accident: a line in the project's own `.git/info/exclude` (local to this Mac, never committed; for a
    /// worktree, the shared git folder's), unless git already ignores it or the folder isn't in a git project. Claude Code
    /// 2.1.345 does this with git's global ignore file instead; Aere changes nothing outside the project.
    /// (Review) git runs only in a git project, only once git is really there (`AgentWorktrees.gitPath`: no Apple
    /// install dialog), with the person's environment minus any git overrides, and with a time limit.
    static func ignoreInGit(_ folder: URL, home: URL) async {
        guard isInGitProject(folder), let git = await AgentWorktrees.gitPath() else { return }
        var environment = AgentWorktrees.environment
        if home.standardizedFileURL.path != URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path {
            // A test's own home: git's global settings are read there, never the person's.
            environment["HOME"] = home.path
            environment["XDG_CONFIG_HOME"] = home.appendingPathComponent(".config").path
            environment["GIT_CONFIG_NOSYSTEM"] = "1"
        }
        func git_(_ arguments: [String]) async -> AgentDetector.RunResult {
            await AgentDetector.run(git, ["-C", folder.path] + arguments, environment: environment, timeout: 10)
        }
        // Already left out (the project's .gitignore, the person's global ignore file…): nothing to add.
        if await git_(["check-ignore", "-q", ignoredPath]).status == 0 { return }
        let common = await git_(["rev-parse", "--path-format=absolute", "--git-common-dir"])
        let place = common.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard common.status == 0, !place.isEmpty else { return }
        let prefix = await git_(["rev-parse", "--show-prefix"])
        guard prefix.status == 0 else { return }
        let line = "/" + prefix.output.trimmingCharacters(in: .whitespacesAndNewlines) + ignoredPath
        appendLine(line, to: URL(fileURLWithPath: place, isDirectory: true).appendingPathComponent("info/exclude"))
    }

    /// Whether `folder` or a folder above it holds a `.git` (folder or file: a worktree's).
    static func isInGitProject(_ folder: URL) -> Bool {
        var path = folder.standardizedFileURL.path
        // Up one folder at a time, by the path's text (a URL's parent of "/" isn't "/"), to the top.
        for _ in 0..<256 {
            if FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) { return true }
            if path == "/" || path.isEmpty { return false }
            path = (path as NSString).deletingLastPathComponent
        }
        return false
    }

    /// Adds `line` to the end of `file` (made when missing), unless it is there already. Appended, never rewritten, so
    /// a link, the file's permissions and lines another program adds meanwhile all stay; a file that can't be read
    /// as text is left alone.
    static func appendLine(_ line: String, to file: URL) {
        var existing = Data()
        if FileManager.default.fileExists(atPath: file.path) {
            guard let data = try? Data(contentsOf: file), String(data: data, encoding: .utf8) != nil else { return }
            existing = data
        }
        let text = String(decoding: existing, as: UTF8.self)
        // By newline characters ("\r\n" is one Character in Swift, so a split on "\n" would miss it).
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !lines.contains(line) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = Darwin.open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { return }
        defer { Darwin.close(descriptor) }
        let adding = Data(((existing.last.map { $0 != 0x0A } ?? false) ? "\n" : "") .utf8) + Data((line + "\n").utf8)
        _ = adding.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
    }
}

/// (Review) Answers are saved one at a time (two chats answering the same folder at once both get saved), and a file
/// changed meanwhile is read again once before Aere gives up.
actor ProjectServersRecorder {
    static let shared = ProjectServersRecorder()

    func record(_ names: [String], use: Bool, in folder: URL, home: URL) async throws {
        let created: Bool
        do {
            created = try ClaudeProjectServers.record(names, use: use, in: folder)
        } catch {
            // Changed by Claude Code or the person while it was being saved: once more, from what is there now.
            guard FileManager.default.fileExists(atPath: ClaudeProjectServers.localSettings(folder).path) else { throw error }
            created = try ClaudeProjectServers.record(names, use: use, in: folder)
        }
        if created { await ClaudeProjectServers.ignoreInGit(folder, home: home) }
    }
}
