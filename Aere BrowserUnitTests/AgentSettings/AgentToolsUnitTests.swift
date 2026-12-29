@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (PR MCP servers & skills, 2026-12-17) "Tools & skills": reading each agent's own `mcp list` output (the real outputs
/// of Claude Code 2.1.345, Codex 0.178.0, Antigravity CLI 1.5.29 on the Mac mini), the commands Aere runs to add, remove
/// and sign in (through a recording runner, nothing real runs), OpenCode's config edits, skills, the `.mcp.json` approval
/// that Claude Code keeps in the folder's settings.local.json, and the "/mcp" command in a chat.
@MainActor
final class AgentToolsUnitTests: AereUnitTestCase {
    /// A recording runner: answers `outputs[first two words]` and keeps every call.
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [(args: [String], folder: URL?)] = []
        var outputs: [String: AgentToolsRunResult] = [:]
        var calls: [(args: [String], folder: URL?)] { lock.withLock { _calls } }

        var runner: AgentToolsRunner {
            { [self] _, args, folder, _ in
                self.lock.withLock { self._calls.append((args, folder)) }
                let key = args.prefix(2).joined(separator: " ")
                return self.lock.withLock { self.outputs[key] } ?? AgentToolsRunResult(status: 0, output: "", errors: "")
            }
        }
    }

    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: "/tmp/aere-tools-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func program(home: URL, extra: [String: String] = [:]) -> AgentToolsProgram {
        AgentToolsProgram(executable: URL(fileURLWithPath: "/usr/bin/false"), environment: ["HOME": home.path].merging(extra) { $1 })
    }

    // MARK: Claude Code

    static let claudeList = """
    Checking MCP server health…

    claude.ai Gmail: https://gmailmcp.googleapis.com/mcp/v1 - ✔ Connected
    claude.ai Cloudflare MCP: https://mcp.cloudflare.com/mcp - ! Needs authentication
    plugin:engineering:slack: https://mcp.slack.com/mcp (HTTP) - ! Needs authentication
    plugin:engineering:gmail:  (HTTP) - - Not configured
    aere: /Applications/Aere Browser.app/Contents/Helpers/aere mcp - ✔ Connected
    mine: npx -y some-server - ✘ Failed to connect — CONNECTION_CLOSED: Connection closed
    team: https://example.test/mcp (HTTP) - ⏸ Pending approval (run `claude` to approve)
    here: /bin/echo a b -x - - Not checked (folder not trusted; run `claude` here)
    """

    func testClaudeListIsReadAsClaudeCodePrintsIt() {
        let lines = ClaudeToolsHarness.parseList(Self.claudeList)
        XCTAssertEqual(lines.map(\.name), ["claude.ai Gmail", "claude.ai Cloudflare MCP", "plugin:engineering:slack",
                                           "plugin:engineering:gmail", "aere", "mine", "team", "here"])
        XCTAssertEqual(lines[0].status, .connected)
        XCTAssertTrue(lines[0].isRemote)
        XCTAssertEqual(lines[1].status, .needsSignIn)
        XCTAssertEqual(lines[2].target, "https://mcp.slack.com/mcp")
        XCTAssertTrue(lines[2].isRemote)
        XCTAssertEqual(lines[3].target, "")
        XCTAssertEqual(lines[4].target, "/Applications/Aere Browser.app/Contents/Helpers/aere mcp", "a path with spaces stays whole")
        XCTAssertFalse(lines[4].isRemote)
        XCTAssertEqual(lines[5].status, .failed("CONNECTION_CLOSED: Connection closed"))
        XCTAssertEqual(lines[6].status, .pendingApproval)
        XCTAssertEqual(lines[7].target, "/bin/echo a b -x", "a dash in the command isn't the status")
        XCTAssertEqual(lines[7].status, .notChecked)
        XCTAssertTrue(ClaudeToolsHarness.parseList("No MCP servers configured. Use `claude mcp add` to add a server.\n").isEmpty)
    }

    func testClaudeScopesComeFromItsOwnFilesAndCommandsAreItsOwn() async throws {
        let home = try scratch()
        let project = home.appendingPathComponent("proj", isDirectory: true)
        try write(#"{"mcpServers":{"aere":{"command":"x"}},"projects":{"\#(project.path)":{"mcpServers":{"here":{"command":"y"}}}}}"#,
                  home.appendingPathComponent(".claude.json"))
        try write(#"{"mcpServers":{"team":{"url":"https://example.test/mcp"}}}"#, project.appendingPathComponent(".mcp.json"))
        let recorder = Recorder()
        recorder.outputs["mcp list"] = AgentToolsRunResult(status: 0, output: Self.claudeList, errors: "")
        let harness = ClaudeToolsHarness(program: program(home: home), run: recorder.runner)
        let servers = try await harness.servers(project: project)
        func scope(_ name: String) -> AgentToolsScope? { servers.first { $0.name == name }?.scope }
        XCTAssertEqual(scope("aere"), .everywhere)
        XCTAssertEqual(scope("here"), .project)
        XCTAssertEqual(scope("team"), .projectShared)
        XCTAssertEqual(scope("claude.ai Gmail"), .account)
        XCTAssertEqual(scope("plugin:engineering:slack"), .plugin)
        XCTAssertFalse(try XCTUnwrap(servers.first { $0.name == "claude.ai Gmail" }).isRemovable)
        XCTAssertTrue(try XCTUnwrap(servers.first { $0.name == "claude.ai Gmail" }).managedElsewhere!.contains("claude.ai/customize/connectors"))
        XCTAssertEqual(recorder.calls.first?.folder, project, "listed in the project, so its own servers count")

        XCTAssertEqual(harness.addScopes(project: project), [.project, .everywhere], "Claude Code's default (local) first")
        XCTAssertEqual(harness.addScopes(project: nil), [.everywhere])
        let local = harness.addCommand(AgentToolsDraft(name: "probe", commandOrURL: "npx -y 'my server' --flag", scope: .project), project: project)
        XCTAssertEqual(local.arguments, ["mcp", "add", "--scope", "local", "probe", "--", "npx", "-y", "my server", "--flag"])
        XCTAssertEqual(local.folder, project)
        let web = harness.addCommand(AgentToolsDraft(name: "web", commandOrURL: "https://example.test/mcp", scope: .everywhere), project: project)
        XCTAssertEqual(web.arguments, ["mcp", "add", "--scope", "user", "--transport", "http", "web", "https://example.test/mcp"])
        XCTAssertNil(web.folder)

        try await harness.remove(try XCTUnwrap(servers.first { $0.name == "here" }), project: project)
        XCTAssertEqual(recorder.calls.last?.args, ["mcp", "remove", "--scope", "local", "--", "here"], "the name after --")
        XCTAssertEqual(recorder.calls.last?.folder, project)
        do {
            try await harness.remove(try XCTUnwrap(servers.first { $0.name == "claude.ai Gmail" }), project: project)
            XCTFail("a claude.ai connector isn't removed here")
        } catch {}
        let cloud = try XCTUnwrap(servers.first { $0.name == "claude.ai Cloudflare MCP" })
        XCTAssertEqual(harness.signInCommand(cloud, project: nil)?.arguments, ["mcp", "login", "claude.ai Cloudflare MCP"])
        XCTAssertNil(harness.signInCommand(try XCTUnwrap(servers.first { $0.name == "aere" }), project: nil), "a local program has no sign-in")

        recorder.outputs["mcp list"] = AgentToolsRunResult(status: 1, output: "", errors: "Error: something broke\nmore")
        do {
            _ = try await harness.servers(project: nil)
            XCTFail("a failed list says so")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Claude Code couldn't list its servers: Error: something broke.")
        }
    }

    // MARK: Codex

    func testCodexReadsItsJSONAndUsesItsOwnCommands() async throws {
        let home = try scratch()
        let project = home.appendingPathComponent("proj", isDirectory: true)
        try write("[mcp_servers.shared]\ncommand = \"x\"\n", project.appendingPathComponent(".codex/config.toml"))
        let json = """
        [
          {"name": "aere", "enabled": true, "transport": {"type": "stdio", "command": "/Applications/Aere Browser.app/Contents/Helpers/aere", "args": ["mcp"], "env": {"AERE_CLIENT_TOKEN": "secret"}}, "auth_status": "unsupported"},
          {"name": "docs", "enabled": true, "transport": {"type": "streamable_http", "url": "https://docs.example.test/mcp"}, "auth_status": "not_logged_in"},
          {"name": "off", "enabled": false, "transport": {"type": "stdio", "command": "echo", "args": []}, "auth_status": "unsupported"},
          {"name": "shared", "enabled": true, "transport": {"type": "stdio", "command": "x", "args": []}, "auth_status": "unsupported"}
        ]
        """
        let recorder = Recorder()
        recorder.outputs["mcp list"] = AgentToolsRunResult(status: 0, output: json, errors: "")
        // (A server its settings don't name is a plugin's.)
        try write(["aere", "docs", "off"].map { "[mcp_servers.\($0)]\n" }.joined(), home.appendingPathComponent("codex/config.toml"))
        let harness = CodexToolsHarness(program: program(home: home, extra: ["CODEX_HOME": home.appendingPathComponent("codex").path]), run: recorder.runner)
        let servers = try await harness.servers(project: project)
        XCTAssertEqual(recorder.calls.first?.args, ["mcp", "list", "--json"])
        XCTAssertEqual(servers.map(\.name), ["aere", "docs", "off", "shared"])
        XCTAssertEqual(servers[0].target, "'/Applications/Aere Browser.app/Contents/Helpers/aere' mcp")
        XCTAssertFalse(servers[0].target.contains("secret"), "a key in its environment is never shown")
        XCTAssertEqual(servers[1].status, .needsSignIn)
        XCTAssertTrue(servers[1].isRemote)
        XCTAssertEqual(servers[2].status, .disabled)
        XCTAssertEqual(servers[3].scope, .projectShared)
        XCTAssertFalse(servers[3].isRemovable)
        XCTAssertEqual(harness.addScopes(project: project), [.everywhere], "Codex adds to its user config only")
        XCTAssertEqual(harness.addCommand(AgentToolsDraft(name: "p", commandOrURL: "uvx thing", scope: .everywhere), project: nil).arguments,
                       ["mcp", "add", "p", "--", "uvx", "thing"])
        XCTAssertEqual(harness.addCommand(AgentToolsDraft(name: "w", commandOrURL: "https://w.test/mcp", scope: .everywhere), project: nil).arguments,
                       ["mcp", "add", "w", "--url", "https://w.test/mcp"])
        try await harness.signIn(servers[1], project: nil)
        XCTAssertEqual(recorder.calls.last?.args, ["mcp", "login", "docs"])
        try await harness.remove(servers[2], project: nil)
        XCTAssertEqual(recorder.calls.last?.args, ["mcp", "remove", "--", "off"])
        // With no project it runs in the agent's own config folder (else one of Aere's own), never the home folder.
        XCTAssertNotEqual(recorder.calls.last?.folder?.standardizedFileURL, home.standardizedFileURL)
        XCTAssertEqual(recorder.calls.last?.folder?.lastPathComponent, "aere-agent-tools", "no ~/.codex yet")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        let made = try XCTUnwrap(AgentToolsServices.makeHarness(.codex, program: program(home: home), runner: recorder.runner))
        try await made.remove(servers[2], project: nil)
        XCTAssertEqual(recorder.calls.last?.folder?.standardizedFileURL.path, home.appendingPathComponent(".codex").standardizedFileURL.path)
    }

    func testCodexsPluginsServersAreItsPlugins() async throws {
        let home = try scratch(), project = home.appendingPathComponent("proj", isDirectory: true), recorder = Recorder()
        recorder.outputs["mcp list"] = AgentToolsRunResult(status: 0, output: """
        [{"name": "mine", "enabled": true, "transport": {"type": "stdio", "command": "x", "args": []}},
         {"name": "notes-api", "enabled": true, "transport": {"type": "streamable_http", "url": "https://n.test/mcp"}, "auth_status": "not_logged_in"},
         {"name": "team", "enabled": true, "transport": {"type": "stdio", "command": "y", "args": []}}]
        """, errors: "")
        let harness = CodexToolsHarness(program: program(home: home), run: recorder.runner)
        let file = home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try "[mcp_servers.team]\ncommand = \"y\"\n".write(to: project.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)

        try "[mcp_servers.mine]\ncommand = \"x\"\n".write(to: file, atomically: true, encoding: .utf8)
        let servers = try await harness.servers(project: project)
        XCTAssertEqual(servers.map(\.scope), [.everywhere, .plugin, .projectShared])
        XCTAssertEqual(servers[1].managedElsewhere, "It comes with one of Codex's plugins: remove the plugin in Settings ▸ Plugins & Skills.")
        XCTAssertEqual(servers[1].status, .needsSignIn)
        var own = try await harness.ownServers()
        XCTAssertEqual(own.map(\.name), ["mine"])

        for unclear in ["[mcp_servers.mine\n", "mcp_servers = { mine = { command = \"x\" } }\n"] {
            try unclear.write(to: file, atomically: true, encoding: .utf8)
            let all = try await harness.servers(project: nil)
            XCTAssertEqual(all.map(\.scope), [.everywhere, .everywhere, .everywhere], "which are the person's isn't known")
            own = try await harness.ownServers()
            XCTAssertEqual(own.map(\.name), ["mine", "notes-api", "team"])
        }

        try FileManager.default.removeItem(at: file)
        let none = try await harness.servers(project: nil)
        XCTAssertEqual(none.map(\.scope), [.plugin, .plugin, .plugin], "without settings none is the person's")
        own = try await harness.ownServers()
        XCTAssertEqual(own.map(\.name), [])
    }

    // MARK: Antigravity

    func testAntigravityTableIsReadByItsColumns() {
        let table = """
        NAME             TYPE   STATUS    COMMAND/URL
        aere-pr3-probe   stdio  disabled  /bin/echo hello world
        aere-pr3-probe2  http   enabled   https://example.invalid/mcp
        """
        let servers = AntigravityToolsHarness.parseList(table)
        XCTAssertEqual(servers.map(\.name), ["aere-pr3-probe", "aere-pr3-probe2"])
        XCTAssertEqual(servers[0].target, "/bin/echo hello world")
        XCTAssertEqual(servers[0].status, .disabled)
        XCTAssertTrue(servers[1].isRemote)
        XCTAssertTrue(AntigravityToolsHarness.parseList("No MCP servers configured.\n").isEmpty)
        let harness = AntigravityToolsHarness(program: program(home: URL(fileURLWithPath: "/tmp")), run: Recorder().runner)
        XCTAssertEqual(harness.addCommand(AgentToolsDraft(name: "fs", commandOrURL: "npx -y fs /work", scope: .everywhere), project: nil).arguments,
                       ["mcp", "add", "fs", "--", "npx", "-y", "fs", "/work"])
        XCTAssertNil(harness.signInCommand(servers[1], project: nil), "agy has no sign-in command: the sheet says where instead")
        XCTAssertFalse(harness.signInHelp(servers[1]).isEmpty)
    }

    func testAntigravityRemovesANameThatLooksLikeAnOption() async throws {
        let recorder = Recorder()
        let harness = AntigravityToolsHarness(program: program(home: URL(fileURLWithPath: "/tmp")), run: recorder.runner)
        try await harness.remove(AgentToolsServer(name: "-x", target: "", isRemote: false, scope: .everywhere), project: nil)
        XCTAssertEqual(recorder.calls.last?.args, ["mcp", "remove", "--", "-x"])
    }

    // MARK: OpenCode

    func testOpenCodeListsItsConfigFilesAndRemovesOnlyThatEntry() async throws {
        let home = try scratch()
        let project = home.appendingPathComponent("proj", isDirectory: true)
        let global = """
        {
          // my servers
          "theme": "dark",
          "mcp": {
            "servers": {
              "first": { "type": "local", "command": ["npx", "-y", "first"] }, // keep me
              "web": { "type": "remote", "url": "https://web.test/mcp", "enabled": false },
            },
          },
        }
        """
        try write(global, home.appendingPathComponent(".config/opencode/opencode.jsonc"))
        try write(#"{"mcp":{"old":{"type":"local","command":["old-server"]}}}"#, project.appendingPathComponent("opencode.json"))
        let recorder = Recorder()
        let harness = OpenCodeToolsHarness(program: program(home: home), run: recorder.runner)
        let servers = try await harness.servers(project: project)
        XCTAssertEqual(servers.map(\.name), ["first", "old", "web"])
        XCTAssertEqual(servers.first { $0.name == "old" }?.scope, .project, "the older mcp.<name> form is read too")
        XCTAssertEqual(servers.first { $0.name == "web" }?.status, .disabled)
        XCTAssertTrue(recorder.calls.isEmpty, "OpenCode's list asks its running service, so Aere reads the files")
        XCTAssertEqual(harness.addScopes(project: project), [.project, .everywhere], "OpenCode's default is the project")
        XCTAssertEqual(harness.addCommand(AgentToolsDraft(name: "g", commandOrURL: "https://g.test/mcp", scope: .everywhere), project: project).arguments,
                       ["mcp", "add", "--global", "--url", "https://g.test/mcp", "g"])
        let local = harness.addCommand(AgentToolsDraft(name: "l", commandOrURL: "uvx l", scope: .project), project: project)
        XCTAssertEqual(local.arguments, ["mcp", "add", "l", "--", "uvx", "l"])
        XCTAssertEqual(local.folder, project)

        try await harness.remove(try XCTUnwrap(servers.first { $0.name == "web" }), project: project)
        let after = try String(contentsOf: home.appendingPathComponent(".config/opencode/opencode.jsonc"), encoding: .utf8)
        XCTAssertTrue(after.contains("// my servers") && after.contains("// keep me") && after.contains("\"theme\": \"dark\""), after)
        XCTAssertFalse(after.contains("web.test"))
        try await harness.remove(try XCTUnwrap(servers.first { $0.name == "old" }), project: project)
        let projectAfter = try String(contentsOf: project.appendingPathComponent("opencode.json"), encoding: .utf8)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(projectAfter.utf8)), projectAfter)
        let again = try await harness.servers(project: project)
        XCTAssertEqual(again.map(\.name), ["first"])
    }

    /// A server named "servers" is removed where the list found it, never the whole `mcp.servers` block of another file.
    func testOpenCodeRemovesAServerOnlyWhereItWasListed() async throws {
        let home = try scratch()
        let folder = home.appendingPathComponent(".config/opencode")
        let first = #"{"mcp":{"servers":{"keep":{"type":"local","command":["keep"]}}}}"#
        try write(first, folder.appendingPathComponent("opencode.json"))
        try write(#"{"mcp":{"servers":{"servers":{"type":"local","command":["s"]},"other":{"type":"local","command":["o"]}}}}"#,
                  folder.appendingPathComponent("opencode.jsonc"))
        let harness = OpenCodeToolsHarness(program: program(home: home), run: Recorder().runner)
        let servers = try await harness.servers(project: nil)
        XCTAssertEqual(servers.map(\.name), ["keep", "other", "servers"])
        let named = try XCTUnwrap(servers.first { $0.name == "servers" })
        XCTAssertEqual(named.sourceFile?.lastPathComponent, "opencode.jsonc")
        XCTAssertEqual(named.sourcePath, ["mcp", "servers", "servers"])
        try await harness.remove(named, project: nil)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("opencode.json"), encoding: .utf8), first, "the other file stays")
        let left = try await harness.servers(project: nil)
        XCTAssertEqual(left.map(\.name), ["keep", "other"])
        // Without where it was listed, the same rules: mcp.servers is never taken for a server called "servers".
        let unknown = AgentToolsServer(name: "servers", target: "", isRemote: false, scope: .everywhere)
        do {
            try await harness.remove(unknown, project: nil)
            XCTFail("nothing called servers is left")
        } catch {}
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("opencode.json"), encoding: .utf8), first)
        XCTAssertNil(OpenCodeToolsHarness.path(of: "servers", in: ["mcp": ["servers": ["a": ["type": "local"]]]]))
        XCTAssertNil(OpenCodeToolsHarness.path(of: "theme", in: ["mcp": ["theme": ["dark": true]]]), "an older entry must say what it runs")
        XCTAssertEqual(OpenCodeToolsHarness.path(of: "old", in: ["mcp": ["old": ["url": "https://o.test"]]]), ["mcp", "old"])
    }

    // MARK: The agent's programs

    private func shell(_ script: String, home: URL) -> AgentToolsProgram {
        AgentToolsProgram(executable: URL(fileURLWithPath: "/bin/sh"), prefix: ["-c", script, "sh"], environment: ["HOME": home.path])
    }

    /// A closed sheet stops its lists and sign-ins; an add or remove runs to its end (never cut off mid-write).
    func testAClosedSheetStopsListsAndSignInsButNotAChange() async throws {
        XCTAssertEqual(AgentToolsCLI.kind(of: ["mcp", "list", "--json"], timeout: AgentToolsCLI.listTimeout), .list)
        XCTAssertEqual(AgentToolsCLI.kind(of: ["mcp", "add", "x", "--", "y"], timeout: AgentToolsCLI.changeTimeout), .change)
        XCTAssertEqual(AgentToolsCLI.kind(of: ["mcp", "remove", "--", "list"], timeout: AgentToolsCLI.changeTimeout), .change)
        XCTAssertEqual(AgentToolsCLI.kind(of: ["mcp", "login", "x"], timeout: AgentToolsCLI.signInTimeout), .signIn)
        let home = try scratch()
        let done = home.appendingPathComponent("change-done")
        let waiting = shell("exec sleep 30", home: home)
        let change = shell("sleep 1; echo done > '\(done.path)'", home: home)
        let sheet = UUID()
        let list = Task { await AgentToolsCLI.$owner.withValue(sheet) { await AgentToolsCLI.run(waiting, ["mcp", "list"], home, 30) } }
        let signIn = Task { await AgentToolsCLI.$owner.withValue(sheet) { await AgentToolsCLI.run(waiting, ["mcp", "login", "x"], home, AgentToolsCLI.signInTimeout) } }
        let edit = Task { await AgentToolsCLI.run(change, ["mcp", "add", "x"], home, 30) }
        addTeardownBlock { AgentToolsCLI.stopAll() }
        let started = await waitUntil(timeout: 5) { AgentToolsCLI.runningKinds.count == 3 }
        XCTAssertTrue(started, "\(AgentToolsCLI.runningKinds)")
        AgentToolsCLI.stopOnClose(of: UUID())
        XCTAssertEqual(AgentToolsCLI.runningKinds.count, 3, "another sheet's, or Settings', go on")
        AgentToolsCLI.stopOnClose(of: sheet)
        XCTAssertEqual(AgentToolsCLI.runningKinds, [.change])
        let listed = await list.value
        let signedIn = await signIn.value
        XCTAssertFalse(listed.succeeded, "the list stopped")
        XCTAssertFalse(signedIn.succeeded, "the sign-in stopped")
        let changed = await edit.value
        XCTAssertTrue(changed.succeeded, "the change ran to its end: \(changed.reason)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: done.path))
        XCTAssertEqual(AgentToolsCLI.runningKinds, [])
    }

    /// A program that took too long goes with its whole process group, also a child that ignored the polite ask after
    /// the program itself ended on it.
    func testATimedOutProgramsGroupIsKilled() async throws {
        let home = try scratch()
        let pidFile = home.appendingPathComponent("child")
        let program = shell("(trap '' TERM; exec sleep 30) & echo $! > '\(pidFile.path)'; wait", home: home)
        let result = await AgentToolsCLI.run(program, ["mcp", "add", "x"], home, 0.5)
        XCTAssertTrue(result.timedOut)
        let text = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let child = try XCTUnwrap(pid_t(text))
        addTeardownBlock { kill(child, SIGKILL) }
        let gone = await waitUntil(timeout: 3) { kill(child, 0) != 0 }
        XCTAssertTrue(gone, "the child that ignored SIGTERM is killed with its group")
    }

    /// The write keeps a 0600 file 0600, and leaves a file changed meanwhile as it is.
    func testAWriteKeepsPermissionsAndRefusesAFileChangedMeanwhile() throws {
        let home = try scratch()
        let file = home.appendingPathComponent("config.json")
        try write(#"{"a":1}"#, file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let original = try Data(contentsOf: file)
        try AgentToolsFiles.replace(file, with: Data(#"{"a":2}"#.utf8), unchangedFrom: original)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), #"{"a":2}"#)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        do {
            try AgentToolsFiles.replace(file, with: Data(#"{"a":3}"#.utf8), unchangedFrom: original)
            XCTFail("the file changed since it was read")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("changed while Aere was editing it"), error.localizedDescription)
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), #"{"a":2}"#)
        let left = try FileManager.default.contentsOfDirectory(atPath: home.path).filter { $0.contains(".aere-") }
        XCTAssertEqual(left, [], "no temporary file left behind")
    }

    /// Comments before, after and between members stay, and every result still reads as JSONC.
    func testConfigEditKeepsCommentsAndStaysReadable() throws {
        func remove(_ text: String, _ path: [String]) throws -> String {
            let out = try XCTUnwrap(AgentToolsConfigEdit.removing(path, from: Data(text.utf8)))
            let result = String(decoding: out, as: UTF8.self)
            XCTAssertNotNil(AgentToolsFiles.jsonObject(from: out), "still JSONC: \(result)")
            return result
        }
        let before = "{\n  \"mcp\": {\n    // GitHub tools\n    \"github\": { \"type\": \"local\" }\n  }\n}"
        XCTAssertEqual(try remove(before, ["mcp", "github"]), "{\n  \"mcp\": {\n    // GitHub tools\n  }\n}", "a comment before the only one")
        let after = "{\n  \"mcp\": {\n    \"github\": { \"type\": \"local\" } // tools\n  }\n}"
        XCTAssertEqual(try remove(after, ["mcp", "github"]), "{\n  \"mcp\": {\n    // tools\n  }\n}", "a comment after it, on its line")
        let below = "{\n  \"mcp\": {\n    \"github\": { \"type\": \"local\" },\n    // more to come\n  }\n}"
        XCTAssertEqual(try remove(below, ["mcp", "github"]), "{\n  \"mcp\": {\n    // more to come\n  }\n}", "a comment on the next line")
        let block = "{\"mcp\": {/* only */ \"github\": 1}}"
        XCTAssertEqual(try remove(block, ["mcp", "github"]), "{\"mcp\": {/* only */ }}", "a comment before it on its line")
        let between = "{\n  \"a\": 1,\n  // about b\n  \"b\": 2,\n  // about c\n  \"c\": 3\n}"
        XCTAssertEqual(try remove(between, ["b"]), "{\n  \"a\": 1,\n  // about b\n  // about c\n  \"c\": 3\n}")
        XCTAssertEqual(try remove(between, ["c"]), "{\n  \"a\": 1,\n  // about b\n  \"b\": 2\n  // about c\n}", "the last: the comma before it goes")
        XCTAssertEqual(try remove(between, ["a"]), "{\n  // about b\n  \"b\": 2,\n  // about c\n  \"c\": 3\n}")
        let trailing = "{\n  \"a\": 1,\n  \"b\": 2,\n}"
        XCTAssertEqual(try remove(trailing, ["b"]), "{\n  \"a\": 1,\n}", "a trailing comma goes with the last one")
        XCTAssertEqual(try remove("{\"a\": 1, \"b\": 2}", ["b"]), "{\"a\": 1}")
        XCTAssertEqual(try remove("{\"a\": 1, \"b\": 2}", ["a"]), "{\"b\": 2}")
        XCTAssertEqual(try remove("{\r\n  \"a\": {\r\n    \"y\": 2\r\n  }\r\n}", ["a", "y"]), "{\r\n  \"a\": {}\r\n}", "Windows line ends")
    }

    func testConfigEditKeepsEverythingElse() throws {
        func remove(_ text: String, _ path: [String]) throws -> String? {
            try AgentToolsConfigEdit.removing(path, from: Data(text.utf8)).map { String(decoding: $0, as: UTF8.self) }
        }
        XCTAssertEqual(try remove(#"{"a":{"x":1,"y":2,"z":3}}"#, ["a", "y"]), #"{"a":{"x":1,"z":3}}"#)
        XCTAssertEqual(try remove(#"{"a":{"x":1,"y":2}}"#, ["a", "y"]), #"{"a":{"x":1}}"#)
        XCTAssertEqual(try remove(#"{"a":{"y":2}}"#, ["a", "y"]), #"{"a":{}}"#)
        XCTAssertEqual(try remove("{\"a\":{\"y\":2,}}", ["a", "y"]), #"{"a":{}}"#, "a trailing comma goes with the only member")
        XCTAssertEqual(try remove("{\n  \"a\": {\n    \"y\": 2\n  }\n}", ["a", "y"]), "{\n  \"a\": {}\n}", "as opencode writes it: no blank lines left")
        XCTAssertEqual(try remove("{\n  \"a\": 1,\n  // about b\n  \"b\": 2\n}", ["a"]), "{\n  // about b\n  \"b\": 2\n}",
                       "a comment about the next member stays")
        XCTAssertNil(try remove(#"{"a":{"x":1}}"#, ["a", "q"]))
        XCTAssertNil(try remove(#"{"a":1}"#, ["a", "q"]), "not an object: nothing to remove")
    }

    // MARK: The form

    func testDraftSplitsAsAShellWouldAndSaysWhatIsMissing() {
        XCTAssertEqual(AgentToolsDraft.split(#"npx -y "my pkg" 'a b' c\ d"#), ["npx", "-y", "my pkg", "a b", "c d"])
        XCTAssertEqual(AgentToolsDraft.split(##"grep "\d+" "say \"hi\"""##), ["grep", #"\d+"#, #"say "hi""#], "as a shell reads double quotes")
        XCTAssertEqual(AgentToolsDraft.shellQuoted("a b"), "'a b'")
        XCTAssertEqual(AgentToolsDraft.shellQuoted("-y"), "-y")
        let existing = [AgentToolsServer(name: "taken", target: "x", isRemote: false, scope: .everywhere)]
        XCTAssertEqual(AgentToolsDraft(name: "", commandOrURL: "x", scope: .everywhere).problem(existing: []), "Give it a name.")
        XCTAssertNotNil(AgentToolsDraft(name: "bad name", commandOrURL: "x", scope: .everywhere).problem(existing: []))
        XCTAssertNotNil(AgentToolsDraft(name: "ok", commandOrURL: " ", scope: .everywhere).problem(existing: []))
        XCTAssertEqual(AgentToolsDraft(name: "taken", commandOrURL: "x", scope: .everywhere).problem(existing: existing),
                       "There's already a server called taken.")
        XCTAssertNil(AgentToolsDraft(name: "ok-1", commandOrURL: "npx ok", scope: .everywhere).problem(existing: existing))
        XCTAssertTrue(AgentToolsDraft(name: "w", commandOrURL: "https://x.test/mcp", scope: .everywhere).isURL)
        XCTAssertFalse(AgentToolsDraft(name: "w", commandOrURL: "curl https://x.test", scope: .everywhere).isURL)
    }

    // MARK: Skills

    func testSkillsAreListedAddedAndTrashedWithUndo() throws {
        let home = try scratch()
        let source = try scratch()
        try write("---\nname: Tidy PRs\ndescription: \"Cleans up pull requests\"\n---\nBody", home.appendingPathComponent(".claude/skills/tidy/SKILL.md"))
        try write("---\nname: aere\n---\n", home.appendingPathComponent(".claude/skills/aere/SKILL.md"))
        try write("no skill here", home.appendingPathComponent(".claude/skills/notes/README.md"))
        try write("---\nname: shared\n---\n", home.appendingPathComponent(".agents/skills/shared/SKILL.md"))
        let claude = AgentToolsSkills.list(.claude, home: home, project: nil)
        XCTAssertEqual(claude.map(\.name), ["aere", "Tidy PRs"], "only folders with a SKILL.md")
        XCTAssertTrue(claude[0].isAeres)
        XCTAssertEqual(claude[1].summary, "Cleans up pull requests")
        XCTAssertEqual(claude[1].sharedWith, ["OpenCode"], "OpenCode reads ~/.claude/skills too")
        let codex = AgentToolsSkills.list(.codex, home: home, project: nil)
        XCTAssertEqual(codex.map(\.name), ["shared"])
        XCTAssertEqual(Set(codex[0].sharedWith), ["OpenCode", "Antigravity"])
        XCTAssertEqual(AgentToolsSkills.list(.opencode, home: home, project: nil).count, 3)

        // Add a skill: a folder with SKILL.md, copied into the agent's own folder.
        let skill = source.appendingPathComponent("lint-helper", isDirectory: true)
        try write("---\nname: Lint helper\n---\n", skill.appendingPathComponent("SKILL.md"))
        let destination = try XCTUnwrap(AgentToolsSkills.destination(.antigravity, home: home, project: nil, scope: .everywhere))
        XCTAssertEqual(destination.path, home.appendingPathComponent(".gemini/skills").path)
        let added = try AgentToolsSkills.add(skill, to: destination)
        XCTAssertTrue(FileManager.default.fileExists(atPath: added.appendingPathComponent("SKILL.md").path))
        XCTAssertNotNil(AgentToolsSkills.problem(adding: skill, to: destination), "the same one twice")
        XCTAssertNotNil(AgentToolsSkills.problem(adding: source, to: destination), "a folder without SKILL.md isn't a skill")

        // Move to Trash, then Undo.
        let listed = try XCTUnwrap(AgentToolsSkills.list(.antigravity, home: home, project: nil).first { $0.name == "Lint helper" })
        let trashed = try XCTUnwrap(try AgentToolsSkills.trash(listed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: added.path))
        XCTAssertTrue(AgentToolsSkills.putBack(trashed, to: added))
        XCTAssertTrue(FileManager.default.fileExists(atPath: added.appendingPathComponent("SKILL.md").path))
        XCTAssertFalse(AgentToolsSkills.putBack(trashed, to: added), "a second Undo finds nothing")
    }

    /// (Review) Tools & skills reads SKILL.md as the "/" menu does: a folded description shows its words, not ">".
    func testASkillsFoldedDescriptionIsRead() throws {
        let home = try scratch()
        let file = home.appendingPathComponent(".claude/skills/tidy/SKILL.md")
        try write("---\nname: tidy-up\ndescription: >\n  Tidies the\n  README\n---\nBody", file)
        let meta = AgentToolsSkills.frontMatter(file)
        XCTAssertEqual(meta.name, "tidy-up")
        XCTAssertEqual(meta.description, "Tidies the README")
        XCTAssertEqual(AgentToolsSkills.list(.claude, home: home, project: nil).first?.summary, "Tidies the README")
        // An empty or missing value is none; a file without front matter has neither.
        try write("---\nname: \"\"\n---\n", file)
        XCTAssertNil(AgentToolsSkills.frontMatter(file).name)
        try write("just text", file)
        XCTAssertNil(AgentToolsSkills.frontMatter(file).description)
    }

    // MARK: A folder's .mcp.json

    func testProjectServersAreAskedAboutOnceAndRecordedWhereClaudeCodeKeepsThem() throws {
        let home = try scratch()
        let folder = home.appendingPathComponent("proj", isDirectory: true)
        try write(#"{"mcpServers":{"probe":{"command":"/bin/echo","args":["hi there"]},"web":{"type":"http","url":"https://w.test/mcp"}}}"#,
                  folder.appendingPathComponent(".mcp.json"))
        XCTAssertEqual(ClaudeProjectServers.unanswered(in: folder, home: home).map(\.name), ["probe", "web"])
        XCTAssertEqual(ClaudeProjectServers.servers(in: folder).map(\.line), ["Runs /bin/echo 'hi there'", "Connects to https://w.test/mcp"])
        // The older place (~/.claude.json projects[<folder>]) still counts as an answer.
        try write(#"{"projects":{"\#(folder.path)":{"disabledMcpjsonServers":["web"]}},"other":1}"#, home.appendingPathComponent(".claude.json"))
        XCTAssertEqual(ClaudeProjectServers.unanswered(in: folder, home: home).map(\.name), ["probe"])
        // Recorded in the folder's settings.local.json; every other key kept.
        try write(#"{"permissions":{"allow":["Bash(ls)"]},"disabledMcpjsonServers":["probe"]}"#, ClaudeProjectServers.localSettings(folder))
        try ClaudeProjectServers.record(["probe"], use: true, in: folder)
        let saved = try XCTUnwrap(AgentToolsFiles.jsonObject(at: ClaudeProjectServers.localSettings(folder)))
        XCTAssertEqual(saved["enabledMcpjsonServers"] as? [String], ["probe"])
        XCTAssertEqual(saved["disabledMcpjsonServers"] as? [String], [], "a yes takes it off the no list")
        XCTAssertEqual((saved["permissions"] as? [String: Any])?["allow"] as? [String], ["Bash(ls)"])
        XCTAssertTrue(ClaudeProjectServers.unanswered(in: folder, home: home).isEmpty)
        let claudeJSON = try String(contentsOf: home.appendingPathComponent(".claude.json"), encoding: .utf8)
        XCTAssertTrue(claudeJSON.contains("\"other\":1"), "~/.claude.json is only read")
        // enableAllProjectMcpServers answers for every server.
        let other = home.appendingPathComponent("other", isDirectory: true)
        try write(#"{"mcpServers":{"x":{"command":"x"}}}"#, other.appendingPathComponent(".mcp.json"))
        XCTAssertEqual(ClaudeProjectServers.unanswered(in: other, home: home).count, 1)
        try write(#"{"enableAllProjectMcpServers":true}"#, home.appendingPathComponent(".claude/settings.json"))
        XCTAssertTrue(ClaudeProjectServers.unanswered(in: other, home: home).isEmpty)
        // A new file is made when there was none.
        let fresh = home.appendingPathComponent("fresh", isDirectory: true)
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        try ClaudeProjectServers.record(["a"], use: false, in: fresh)
        XCTAssertEqual(AgentToolsFiles.jsonObject(at: ClaudeProjectServers.localSettings(fresh))?["disabledMcpjsonServers"] as? [String], ["a"])
    }

    /// CLAUDE_CONFIG_DIR moves Claude Code's settings.json, .claude.json and skills: they are read (and skills added) there.
    func testClaudeConfigDirMovesItsSettingsAndSkills() throws {
        let home = try scratch()
        let dir = home.appendingPathComponent("elsewhere/claude", isDirectory: true)
        let folder = home.appendingPathComponent("proj", isDirectory: true)
        try write(#"{"mcpServers":{"probe":{"command":"x"}}}"#, folder.appendingPathComponent(".mcp.json"))
        try write(#"{"enableAllProjectMcpServers":true}"#, home.appendingPathComponent(".claude/settings.json"))
        XCTAssertEqual(ClaudeProjectServers.unanswered(in: folder, home: home, claudeDir: dir).count, 1, "~/.claude isn't Claude Code's then")
        try write(#"{"projects":{"\#(folder.path)":{"enabledMcpjsonServers":["probe"]}}}"#, dir.appendingPathComponent(".claude.json"))
        XCTAssertTrue(ClaudeProjectServers.unanswered(in: folder, home: home, claudeDir: dir).isEmpty)
        try write("---\nname: moved\n---\n", dir.appendingPathComponent("skills/moved/SKILL.md"))
        try write("---\nname: home\n---\n", home.appendingPathComponent(".claude/skills/home/SKILL.md"))
        XCTAssertEqual(AgentToolsSkills.list(.claude, home: home, project: nil, claudeDir: dir).map(\.name), ["moved"])
        XCTAssertEqual(AgentToolsSkills.destination(.claude, home: home, project: nil, scope: .everywhere, claudeDir: dir)?.path,
                       dir.appendingPathComponent("skills").path)
        XCTAssertEqual(AgentToolsSkills.list(.opencode, home: home, project: nil, claudeDir: dir).map(\.name), ["home"],
                       "OpenCode reads ~/.claude/skills whatever Claude Code's own folder is")
    }

    // MARK: "/mcp" in a chat

    func testAnAnswerInACopyIsNotWorkThatKeepsTheCopy() throws {
        let copy = try scratch()
        try write("{}", copy.appendingPathComponent(".claude/settings.local.json"))
        XCTAssertEqual(AgentWorktrees.workStatus("?? .claude/\n", in: copy), "")
        XCTAssertEqual(AgentWorktrees.workStatus("?? .claude/settings.local.json\n M a.txt\n", in: copy), " M a.txt")
        try write("x", copy.appendingPathComponent(".claude/agents/mine.md"))
        XCTAssertEqual(AgentWorktrees.workStatus("?? .claude/\n", in: copy), "?? .claude/", "anything else in it is work")
    }

    func testMcpInAChatOpensToolsOnlyWhenTheAgentDoesntTakeIt() {
        XCTAssertTrue(AgentToolsChatCommand.opensTools("/mcp", kind: .claude, agentCommands: []))
        XCTAssertTrue(AgentToolsChatCommand.opensTools(" /MCP \n", kind: .codex, agentCommands: []))
        XCTAssertFalse(AgentToolsChatCommand.opensTools("/mcp", kind: .claude, agentCommands: [AgentChatCommand(name: "mcp", description: "")]),
                       "the agent's own /mcp runs, as in its terminal")
        XCTAssertFalse(AgentToolsChatCommand.opensTools("/mcp add x", kind: .claude, agentCommands: []), "words after it go to the agent")
        XCTAssertTrue(AgentToolsChatCommand.opensTools("/mcps", kind: .opencode, agentCommands: []))
        XCTAssertFalse(AgentToolsChatCommand.opensTools("/mcps", kind: .codex, agentCommands: []))
        XCTAssertFalse(AgentToolsChatCommand.opensTools("/mcp", kind: .copilot, agentCommands: []), "only the four agents")
        XCTAssertFalse(AgentToolsChatCommand.opensTools("mcp", kind: .claude, agentCommands: []))
    }
}
