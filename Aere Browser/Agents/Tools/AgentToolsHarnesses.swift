//
//  AgentToolsHarnesses.swift
//  Aere Browser
//
//  (PR MCP servers & skills, 2026-12-17) Each agent's MCP servers, through its own command line (checked on the Mac mini
//  with Claude Code 2.1.345, Codex 0.178.0, Antigravity CLI 1.5.29, OpenCode 2.6.1):
//
//    Claude Code  `claude mcp list` prints "name: target - ✔ Connected" per line (no JSON). Names may hold spaces and
//                 colons ("claude.ai Gmail", "plugin:engineering:slack"). The scope isn't printed, so it is read from
//                 Claude Code's own files, read only: ~/.claude.json `mcpServers` (user) and `projects[<folder>].mcpServers`
//                 (local), the folder's `.mcp.json` (project). Adding: `claude mcp add --scope local|user …` (local is its
//                 default). claude.ai connectors and plugins' servers can't be removed with `claude mcp remove`: the row
//                 says where instead.
//    Codex        `codex mcp list --json`; `codex mcp add NAME -- CMD…` / `--url URL`; `codex mcp remove`; `codex mcp login`.
//                 User scope only (~/.codex/config.toml); a project's `.codex/config.toml` servers are listed as shared.
//    Antigravity  `agy mcp list` prints a table (NAME TYPE STATUS COMMAND/URL); `agy mcp add NAME -- CMD…` / `NAME URL`;
//                 `agy mcp remove`. User scope only (~/.gemini/config/mcp_config.json). No sign-in command.
//    OpenCode     `opencode mcp list` asks its running service which servers it has CONNECTED (none, standalone), so the
//                 list is read from its config files: ~/.config/opencode/opencode.json(c) or config.json, the project's
//                 opencode.json(c) and .opencode/opencode.json(c), `mcp.servers.<name>` (2.6) or `mcp.<name>` (older).
//                 `opencode mcp add [--global] NAME -- CMD…` / `--url URL` (project is its default). It has no remove, so Aere
//                 takes that one entry out of the file (`AgentToolsConfigEdit`), nothing else in it changes.
//

import Foundation

// MARK: - Claude Code

nonisolated struct ClaudeToolsHarness: AgentToolsHarness {
    let program: AgentToolsProgram
    let run: AgentToolsRunner
    var kind: AgentPaneAgentKind { .claude }
    var programName: String { "claude" }

    func addScopes(project: URL?) -> [AgentToolsScope] { project == nil ? [.everywhere] : [.project, .everywhere] }

    /// Claude Code's own config file (`$CLAUDE_CONFIG_DIR/.claude.json`, else ~/.claude.json).
    var configFile: URL {
        if let dir = program.environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(".claude.json")
        }
        return program.home.appendingPathComponent(".claude.json")
    }

    func servers(project: URL?) async throws -> [AgentToolsServer] {
        let result = await run(program, ["mcp", "list"], project ?? program.workFolder, AgentToolsCLI.listTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Claude Code couldn't list its servers: \(result.reason).") }
        // ~/.claude.json can be large: read and parsed off the main thread.
        let configFile = configFile
        let (user, local, shared) = await AgentToolsFiles.offMain { () -> (Set<String>, Set<String>, Set<String>) in
            let config = AgentToolsFiles.jsonObject(at: configFile) ?? [:]
            let user = Set(((config["mcpServers"] as? [String: Any]) ?? [:]).keys)
            var local: Set<String> = []
            var shared: Set<String> = []
            if let project {
                let projects = config["projects"] as? [String: Any] ?? [:]
                for path in Self.keys(for: project) {
                    if let entry = projects[path] as? [String: Any], let servers = entry["mcpServers"] as? [String: Any] {
                        local.formUnion(servers.keys)
                    }
                }
                let file = AgentToolsFiles.jsonObject(at: project.appendingPathComponent(".mcp.json"))
                shared = Set(((file?["mcpServers"] as? [String: Any]) ?? [:]).keys)
            }
            return (user, local, shared)
        }
        return Self.parseList(result.output).map { line in
            var server = AgentToolsServer(name: line.name, target: line.target, isRemote: line.isRemote, scope: .everywhere,
                                          status: line.status)
            if line.name.hasPrefix("claude.ai ") {
                server.scope = .account
                server.managedElsewhere = "It comes from your Claude account: turn it off or remove it at claude.ai/customize/connectors."
            } else if line.name.hasPrefix("plugin:") {
                server.scope = .plugin
                let plugin = line.name.split(separator: ":").dropFirst().first.map(String.init) ?? "a plugin"
                server.managedElsewhere = "It comes with Claude Code's \(plugin) plugin: remove the plugin with /plugin in Claude Code."
            } else if local.contains(line.name) {
                server.scope = .project
            } else if shared.contains(line.name) {
                server.scope = .projectShared
            } else if user.contains(line.name) {
                server.scope = .everywhere
            }
            return server
        }
    }

    /// The ways Claude Code may have written the folder's path (as given, and with links resolved: /tmp is /private/tmp).
    static func keys(for folder: URL) -> [String] {
        let plain = folder.standardizedFileURL.path
        let real = folder.resolvingSymlinksInPath().path
        return plain == real ? [plain] : [plain, real]
    }

    static func scopeWord(_ scope: AgentToolsScope) -> String {
        switch scope {
        case .everywhere: "user"
        case .projectShared: "project"
        default: "local"
        }
    }

    func addCommand(_ draft: AgentToolsDraft, project: URL?) -> AgentToolsCommand {
        var words = ["mcp", "add", "--scope", Self.scopeWord(draft.scope)]
        if draft.isURL {
            words += ["--transport", "http", draft.trimmedName, draft.trimmedTarget] + draft.keyWords("--header", ": ")
        } else {
            words += [draft.trimmedName] + draft.keyWords("-e", "=") + ["--"] + draft.words
        }
        return AgentToolsCommand(arguments: words, folder: draft.scope == .everywhere ? nil : project)
    }

    func ownServers() async throws -> [AgentToolsOwnServer] {
        let file = configFile
        return await AgentToolsFiles.offMain {
            let entries = AgentToolsFiles.jsonObject(at: file)?["mcpServers"] as? [String: Any] ?? [:]
            return AgentToolsOwnServers.servers(entries, AgentToolsOwnServers.claude) {
                AgentToolsServer(name: $0, target: "", isRemote: false, scope: .everywhere)
            }
        }
    }

    func add(_ draft: AgentToolsDraft, project: URL?) async throws {
        let command = addCommand(draft, project: project)
        let result = await run(program, command.arguments, command.folder ?? program.workFolder, AgentToolsCLI.changeTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Claude Code couldn't add \(draft.trimmedName): \(result.reason).") }
    }

    func remove(_ server: AgentToolsServer, project: URL?) async throws {
        guard server.isRemovable else { throw AgentToolsFailure(server.managedElsewhere ?? "") }
        let folder = server.scope == .everywhere ? program.workFolder : (project ?? program.workFolder)
        // "--" before the name: a name starting with "-" is a name, not an option (Claude Code 2.1.345 takes it).
        let result = await run(program, ["mcp", "remove", "--scope", Self.scopeWord(server.scope), "--", server.name], folder,
                               AgentToolsCLI.changeTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Claude Code couldn't remove \(server.name): \(result.reason).") }
    }

    func signInCommand(_ server: AgentToolsServer, project: URL?) -> AgentToolsCommand? {
        server.isRemote || server.scope == .account ? AgentToolsCommand(arguments: ["mcp", "login", server.name], folder: project) : nil
    }

    func signIn(_ server: AgentToolsServer, project: URL?) async throws {
        guard let command = signInCommand(server, project: project) else { throw AgentToolsFailure(signInHelp(server)) }
        let result = await run(program, command.arguments, command.folder ?? program.workFolder, AgentToolsCLI.signInTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Claude Code couldn't sign in to \(server.name): \(result.reason).") }
    }

    func signInHelp(_ server: AgentToolsServer) -> String {
        "Sign in from Claude Code in Terminal: type /mcp, pick \(server.name), then Authenticate."
    }

    // MARK: Reading `claude mcp list`

    struct Line: Equatable {
        var name: String
        var target: String
        var isRemote: Bool
        var status: AgentToolsServer.Status
    }

    /// "name: target - ✔ Connected", one per line; the header ("Checking MCP server health…") and blank lines skipped.
    static func parseList(_ text: String) -> [Line] {
        var lines: [Line] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("Checking MCP"), !line.hasPrefix("No MCP servers"),
                  let colon = line.range(of: ": ") else { continue }
            let name = String(line[..<colon.lowerBound])
            let rest = String(line[colon.upperBound...])
            // The status is after the first " - " that a status mark follows (a target may hold dashes of its own).
            var target = rest
            var statusText = ""
            if let mark = rest.range(of: "\\s-\\s(?=[✔✓!✘✗⏸⚠○-]\\s)", options: .regularExpression) {
                target = String(rest[..<mark.lowerBound])
                statusText = String(rest[mark.upperBound...])
            }
            target = " " + target.trimmingCharacters(in: .whitespaces)
            var remote = false
            for suffix in [" (HTTP)", " (SSE)", " (WS)", " (WebSocket)"] where target.hasSuffix(suffix) {
                target = String(target.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                remote = true
            }
            target = target.trimmingCharacters(in: .whitespaces)
            if target.lowercased().hasPrefix("http://") || target.lowercased().hasPrefix("https://") { remote = true }
            lines.append(Line(name: name, target: target, isRemote: remote, status: status(statusText)))
        }
        return lines
    }

    static func status(_ text: String) -> AgentToolsServer.Status {
        let lower = text.lowercased()
        if lower.contains("connected") && !lower.contains("failed") { return .connected }
        if lower.contains("needs auth") || lower.contains("authentication") { return .needsSignIn }
        if lower.contains("pending approval") { return .pendingApproval }
        if lower.contains("disabled") { return .disabled }
        if lower.contains("not checked") { return .notChecked }
        if lower.contains("failed") {
            let why = text.components(separatedBy: "— ").dropFirst().joined(separator: "— ").trimmingCharacters(in: .whitespaces)
            return .failed(why.isEmpty ? nil : why)
        }
        return .unknown
    }
}

// MARK: - Codex

nonisolated struct CodexToolsHarness: AgentToolsHarness {
    let program: AgentToolsProgram
    let run: AgentToolsRunner
    var kind: AgentPaneAgentKind { .codex }
    var programName: String { "codex" }

    func addScopes(project: URL?) -> [AgentToolsScope] { [.everywhere] }

    func servers(project: URL?) async throws -> [AgentToolsServer] {
        let result = await run(program, ["mcp", "list", "--json"], project ?? program.workFolder, AgentToolsCLI.listTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Codex couldn't list its servers: \(result.reason).") }
        let projectConfig = await AgentToolsFiles.offMain {
            project.flatMap { try? String(contentsOf: $0.appendingPathComponent(".codex/config.toml"), encoding: .utf8) }
        }
        return Self.parseList(result.output).map { server in
            var server = server
            if let projectConfig, Self.declares(server.name, in: projectConfig) {
                server.scope = .projectShared
                server.managedElsewhere = "It's in this project's .codex/config.toml: remove it there."
            }
            return server
        }
    }

    static func declares(_ name: String, in toml: String) -> Bool {
        toml.contains("[mcp_servers.\(name)]") || toml.contains("[mcp_servers.\"\(name)\"]")
    }

    static func parseList(_ text: String) -> [AgentToolsServer] {
        guard let start = text.firstIndex(of: "["),
              let array = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [[String: Any]] else { return [] }
        return array.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            let transport = item["transport"] as? [String: Any] ?? [:]
            let url = transport["url"] as? String
            let command = transport["command"] as? String
            let args = transport["args"] as? [String] ?? []
            let target = url ?? ([command ?? ""] + args).map(AgentToolsDraft.shellQuoted).joined(separator: " ")
            var status: AgentToolsServer.Status = .unknown
            if (item["enabled"] as? Bool) == false { status = .disabled }
            else if (item["auth_status"] as? String) == "not_logged_in" { status = .needsSignIn }
            return AgentToolsServer(name: name, target: target, isRemote: url != nil, scope: .everywhere, status: status)
        }
    }

    func addCommand(_ draft: AgentToolsDraft, project: URL?) -> AgentToolsCommand {
        let words = draft.isURL ? ["mcp", "add", draft.trimmedName, "--url", draft.trimmedTarget]
                                : ["mcp", "add", draft.trimmedName] + draft.keyWords("--env", "=") + ["--"] + draft.words
        return AgentToolsCommand(arguments: words, folder: nil)
    }

    func ownServers() async throws -> [AgentToolsOwnServer] {
        let result = await run(program, ["mcp", "list", "--json"], program.workFolder, AgentToolsCLI.listTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Codex couldn't list its servers: \(result.reason).") }
        let folder = program.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? program.home.appendingPathComponent(".codex", isDirectory: true)
        let settings = await AgentToolsFiles.offMain {
            (try? String(contentsOf: folder.appendingPathComponent("config.toml"), encoding: .utf8)).flatMap(AgentToolsOwnServers.codexSettings)
        }
        return AgentToolsOwnServers.codex(result.output, settings: settings)
    }

    func add(_ draft: AgentToolsDraft, project: URL?) async throws {
        let result = await run(program, addCommand(draft, project: project).arguments, program.workFolder, AgentToolsCLI.changeTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Codex couldn't add \(draft.trimmedName): \(result.reason).") }
    }

    func remove(_ server: AgentToolsServer, project: URL?) async throws {
        guard server.isRemovable else { throw AgentToolsFailure(server.managedElsewhere ?? "") }
        // "--": a name starting with "-" stays a name (Codex 0.178 takes it).
        let result = await run(program, ["mcp", "remove", "--", server.name], program.workFolder, AgentToolsCLI.changeTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Codex couldn't remove \(server.name): \(result.reason).") }
    }

    func signInCommand(_ server: AgentToolsServer, project: URL?) -> AgentToolsCommand? {
        server.isRemote ? AgentToolsCommand(arguments: ["mcp", "login", server.name], folder: nil) : nil
    }

    func signIn(_ server: AgentToolsServer, project: URL?) async throws {
        guard let command = signInCommand(server, project: project) else { throw AgentToolsFailure(signInHelp(server)) }
        let result = await run(program, command.arguments, program.workFolder, AgentToolsCLI.signInTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Codex couldn't sign in to \(server.name): \(result.reason).") }
    }

    func signInHelp(_ server: AgentToolsServer) -> String {
        "Codex signs in only to servers it reaches by address. In Terminal: codex mcp login \(server.name)"
    }
}

// MARK: - Antigravity

nonisolated struct AntigravityToolsHarness: AgentToolsHarness {
    let program: AgentToolsProgram
    let run: AgentToolsRunner
    var kind: AgentPaneAgentKind { .antigravity }
    var programName: String { "agy" }

    func addScopes(project: URL?) -> [AgentToolsScope] { [.everywhere] }

    func servers(project: URL?) async throws -> [AgentToolsServer] {
        let result = await run(program, ["mcp", "list"], program.workFolder, AgentToolsCLI.listTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Antigravity couldn't list its servers: \(result.reason).") }
        return Self.parseList(result.output)
    }

    /// "NAME  TYPE  STATUS  COMMAND/URL" and a row per server, each column starting where its heading does.
    static func parseList(_ text: String) -> [AgentToolsServer] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard let headerIndex = lines.firstIndex(where: { $0.hasPrefix("NAME") && $0.contains("COMMAND") }) else { return [] }
        let header = lines[headerIndex]
        func column(_ title: String) -> Int? { header.range(of: title).map { header.distance(from: header.startIndex, to: $0.lowerBound) } }
        guard let typeAt = column("TYPE"), let statusAt = column("STATUS"), let commandAt = column("COMMAND") else { return [] }
        func cut(_ line: String, _ from: Int, _ to: Int?) -> String {
            let chars = Array(line)
            guard from < chars.count else { return "" }
            let end = min(to ?? chars.count, chars.count)
            return String(chars[from..<max(from, end)]).trimmingCharacters(in: .whitespaces)
        }
        return lines[(headerIndex + 1)...].compactMap { line in
            let name = cut(line, 0, typeAt)
            guard !name.isEmpty else { return nil }
            let type = cut(line, typeAt, statusAt).lowercased()
            let status = cut(line, statusAt, commandAt).lowercased()
            let target = cut(line, commandAt, nil)
            return AgentToolsServer(name: name, target: target, isRemote: type == "http" || type == "sse",
                                    scope: .everywhere, status: status == "disabled" ? .disabled : .unknown)
        }
    }

    func addCommand(_ draft: AgentToolsDraft, project: URL?) -> AgentToolsCommand {
        // (Its flags go before the name.)
        let words = draft.isURL ? ["mcp", "add"] + draft.keyWords("--header", ": ") + [draft.trimmedName, draft.trimmedTarget]
                                : ["mcp", "add"] + draft.keyWords("--env", "=") + [draft.trimmedName, "--"] + draft.words
        return AgentToolsCommand(arguments: words, folder: nil)
    }

    func ownServers() async throws -> [AgentToolsOwnServer] {
        let file = program.home.appendingPathComponent(".gemini/config/mcp_config.json")
        return await AgentToolsFiles.offMain {
            let entries = AgentToolsFiles.jsonObject(at: file)?["mcpServers"] as? [String: Any] ?? [:]
            return AgentToolsOwnServers.servers(entries, AgentToolsOwnServers.antigravity) {
                AgentToolsServer(name: $0, target: "", isRemote: false, scope: .everywhere)
            }
        }
    }

    func add(_ draft: AgentToolsDraft, project: URL?) async throws {
        let result = await run(program, addCommand(draft, project: project).arguments, program.workFolder, AgentToolsCLI.changeTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Antigravity couldn't add \(draft.trimmedName): \(result.reason).") }
    }

    func remove(_ server: AgentToolsServer, project: URL?) async throws {
        // "--": a name starting with "-" stays a name (agy 1.5.29 takes it).
        let result = await run(program, ["mcp", "remove", "--", server.name], program.workFolder, AgentToolsCLI.changeTimeout)
        guard result.succeeded else { throw AgentToolsFailure("Antigravity couldn't remove \(server.name): \(result.reason).") }
    }

    func signInCommand(_ server: AgentToolsServer, project: URL?) -> AgentToolsCommand? { nil }

    func signIn(_ server: AgentToolsServer, project: URL?) async throws { throw AgentToolsFailure(signInHelp(server)) }

    func signInHelp(_ server: AgentToolsServer) -> String {
        "Antigravity has no command to sign in to a server. Add the server again with its key as a header (agy mcp add -H \"Authorization: Bearer …\"), or sign in from the Antigravity app."
    }
}

// MARK: - OpenCode

nonisolated struct OpenCodeToolsHarness: AgentToolsHarness {
    let program: AgentToolsProgram
    let run: AgentToolsRunner
    var kind: AgentPaneAgentKind { .opencode }
    var programName: String { "opencode" }

    func addScopes(project: URL?) -> [AgentToolsScope] { project == nil ? [.everywhere] : [.project, .everywhere] }

    /// OpenCode's own settings folder ($XDG_CONFIG_HOME/opencode, else ~/.config/opencode).
    var configFolder: URL {
        if let xdg = program.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("opencode", isDirectory: true)
        }
        return program.home.appendingPathComponent(".config/opencode", isDirectory: true)
    }

    func files(for scope: AgentToolsScope, project: URL?) -> [URL] {
        switch scope {
        case .everywhere:
            return ["opencode.json", "opencode.jsonc", "config.json"].map { configFolder.appendingPathComponent($0) }
        default:
            guard let project else { return [] }
            return ["opencode.json", "opencode.jsonc", ".opencode/opencode.json", ".opencode/opencode.jsonc"].map {
                project.appendingPathComponent($0)
            }
        }
    }

    func servers(project: URL?) async throws -> [AgentToolsServer] {
        let places = [AgentToolsScope.project, .everywhere].map { ($0, files(for: $0, project: project)) }
        // The files are read and parsed off the main thread.
        return await AgentToolsFiles.offMain {
            var found: [AgentToolsServer] = []
            for (scope, files) in places {
                for file in files {
                    guard let object = AgentToolsFiles.jsonObject(at: file) else { continue }
                    for var server in Self.servers(in: object, scope: scope) where !found.contains(where: { $0.name == server.name }) {
                        server.sourceFile = file
                        found.append(server)
                    }
                }
            }
            return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    /// The servers of one config file: `mcp.servers.<name>` (OpenCode 2.6), or `mcp.<name>` (before), each with where it
    /// is in the file (`sourcePath`).
    static func servers(in object: [String: Any], scope: AgentToolsScope) -> [AgentToolsServer] {
        guard let mcp = object["mcp"] as? [String: Any] else { return [] }
        var entries: [(String, [String: Any], [String])] = []
        if let servers = mcp["servers"] as? [String: Any] {
            entries += servers.compactMap { key, value in (value as? [String: Any]).map { (key, $0, ["mcp", "servers", key]) } }
        }
        for (key, value) in mcp where key != "servers" {
            if let entry = value as? [String: Any], isServer(entry) { entries.append((key, entry, ["mcp", key])) }
        }
        return entries.map { name, entry, path in
            let url = entry["url"] as? String
            let command: [String] = (entry["command"] as? [String]) ?? (entry["command"] as? String).map { [$0] + ((entry["args"] as? [String]) ?? []) } ?? []
            let target = url ?? command.map(AgentToolsDraft.shellQuoted).joined(separator: " ")
            // (`enabled: false` before OpenCode 2, `disabled: true` since.)
            let off = AgentToolsOwnServers.isOff(entry)
            var server = AgentToolsServer(name: name, target: target, isRemote: url != nil, scope: scope, status: off ? .disabled : .unknown)
            server.sourcePath = path
            return server
        }.sorted { $0.name < $1.name }
    }

    /// An older `mcp.<name>` entry is a server only when it says what it runs or where it connects (`mcp.servers` is
    /// the newer form's block, never a server).
    static func isServer(_ entry: [String: Any]) -> Bool {
        entry["type"] != nil || entry["command"] != nil || entry["url"] != nil
    }

    /// Where `name` is in one config file's object, by the same rules as the list (nil: not there).
    static func path(of name: String, in object: [String: Any]) -> [String]? {
        guard let mcp = object["mcp"] as? [String: Any] else { return nil }
        if (mcp["servers"] as? [String: Any])?[name] is [String: Any] { return ["mcp", "servers", name] }
        if name != "servers", let entry = mcp[name] as? [String: Any], isServer(entry) { return ["mcp", name] }
        return nil
    }

    func addCommand(_ draft: AgentToolsDraft, project: URL?) -> AgentToolsCommand {
        var words = ["mcp", "add"]
        if draft.scope == .everywhere { words.append("--global") }
        if draft.isURL {
            words += ["--url", draft.trimmedTarget] + draft.keyWords("--header", "=") + [draft.trimmedName]
        } else {
            words += [draft.trimmedName] + draft.keyWords("--env", "=") + ["--"] + draft.words
        }
        return AgentToolsCommand(arguments: words, folder: draft.scope == .everywhere ? nil : project)
    }

    func ownServers() async throws -> [AgentToolsOwnServer] {
        let files = files(for: .everywhere, project: nil)
        return await AgentToolsFiles.offMain {
            var found: [AgentToolsOwnServer] = []
            for file in files {
                guard let object = AgentToolsFiles.jsonObject(at: file) else { continue }
                for var server in Self.servers(in: object, scope: .everywhere) where !found.contains(where: { $0.name == server.name }) {
                    server.sourceFile = file
                    var entry: Any? = object
                    for key in server.sourcePath ?? [] { entry = (entry as? [String: Any])?[key] }
                    guard let entry = entry as? [String: Any] else { continue }
                    found.append(AgentToolsOwnServers.read(entry, server, AgentToolsOwnServers.openCode))
                }
            }
            return found.sorted { $0.name < $1.name }
        }
    }

    func add(_ draft: AgentToolsDraft, project: URL?) async throws {
        let command = addCommand(draft, project: project)
        let result = await run(program, command.arguments, command.folder ?? program.workFolder, AgentToolsCLI.changeTimeout)
        guard result.succeeded else { throw AgentToolsFailure("OpenCode couldn't add \(draft.trimmedName): \(result.reason).") }
    }

    /// OpenCode has no remove command: the entry is taken out of the file the list found it in, at the place it was
    /// found (`sourceFile`, `sourcePath`), nothing else changes. Off the main thread; a file changed meanwhile is left
    /// as it is.
    func remove(_ server: AgentToolsServer, project: URL?) async throws {
        let candidates = server.sourceFile.map { [$0] } ?? files(for: server.scope, project: project)
        try await AgentToolsFiles.offMain {
            for file in candidates {
                guard let data = try? Data(contentsOf: file), let object = AgentToolsFiles.jsonObject(from: data),
                      let path = Self.path(of: server.name, in: object),
                      server.sourcePath == nil || server.sourcePath == path else { continue }
                guard let edited = try AgentToolsConfigEdit.removing(path, from: data) else { continue }
                try AgentToolsFiles.replace(file, with: edited, unchangedFrom: data)
                return
            }
            throw AgentToolsFailure("OpenCode's settings don't list \(server.name) any more.")
        }
    }

    func signInCommand(_ server: AgentToolsServer, project: URL?) -> AgentToolsCommand? { nil }

    func signIn(_ server: AgentToolsServer, project: URL?) async throws { throw AgentToolsFailure(signInHelp(server)) }

    func signInHelp(_ server: AgentToolsServer) -> String {
        "OpenCode signs in to a server in Terminal: opencode mcp auth \(server.name)"
    }
}

// MARK: - Editing a JSON(C) config file in place

nonisolated enum AgentToolsConfigEdit {
    /// `data` without the member at `path` (its key, value and one comma; comments, order and everything else as they
    /// were). Nil when there is no such member.
    static func removing(_ path: [String], from data: Data) throws -> Data? {
        guard !path.isEmpty else { return nil }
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
        // Nothing but white space left between the braces: "{}".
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
}
