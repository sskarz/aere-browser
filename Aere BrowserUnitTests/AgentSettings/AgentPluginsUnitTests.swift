@testable import Aere_Browser
@testable import AereAgentKit
import Foundation
import XCTest

/// (Plugins & Skills in Settings, 2026-12-29) What each agent has for all of its chats: reading its own lists (the shapes real
/// Claude Code 2.1.358, Codex 0.180.0 and Antigravity CLI 1.5.32 answer with), the commands Aere runs, and the one line Aere
/// changes in a settings file, with the person's comments and everything else kept. Nothing real runs.
@MainActor
final class AgentPluginsUnitTests: AereUnitTestCase {
    /// Answers by the first two words and keeps every call.
    nonisolated final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [[String]] = []
        var outputs: [String: AgentToolsRunResult] = [:]
        var calls: [[String]] { lock.withLock { _calls } }

        var runner: AgentToolsRunner {
            { [self] _, args, _, _ in
                self.lock.withLock {
                    self._calls.append(args)
                    return self.outputs[args.prefix(2).joined(separator: " ")] ?? AgentToolsRunResult(status: 0, output: "", errors: "")
                }
            }
        }
    }

    /// Codex's app-server: answers by method, and keeps what it was asked.
    nonisolated final class Line: @unchecked Sendable {
        private let lock = NSLock()
        private var _asked: [(method: String, params: AgentJSON)] = []
        private var _closed = 0
        var answers: [String: [String: Any]] = [:]
        var asked: [(method: String, params: AgentJSON)] { lock.withLock { _asked } }
        var closed: Int { lock.withLock { _closed } }

        var connect: @Sendable (AgentToolsProgram) async throws -> CodexSettingsLine {
            { [self] _ in
                CodexSettingsLine(ask: { method, params, _ in
                    try self.lock.withLock {
                        self._asked.append((method, params))
                        guard let answer = self.answers[method] else { throw AgentToolsFailure("no \(method)") }
                        return AgentJSON(answer)
                    }
                }, close: { self.lock.withLock { self._closed += 1 } })
            }
        }
    }

    /// OpenCode's plugins that are off, kept here and not in the app's own settings.
    nonisolated final class Shelf: @unchecked Sendable {
        private let lock = NSLock()
        private var off: [OpenCodePluginsHarness.Off] = []
        var all: [OpenCodePluginsHarness.Off] { lock.withLock { off } }
        var kept: OpenCodePluginsHarness.Kept { .init(read: { self.all }, write: { new in self.lock.withLock { self.off = new } }) }
    }

    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: "/tmp/aere-plugins-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private func program(_ home: URL, _ more: [String: String] = [:]) -> AgentToolsProgram {
        AgentToolsProgram(executable: URL(fileURLWithPath: "/usr/bin/false"), environment: ["HOME": home.path].merging(more) { $1 })
    }

    private func skill(_ name: String, in folder: URL) throws -> AgentToolsSkill {
        let place = folder.appendingPathComponent(name, isDirectory: true)
        try write("---\nname: \(name)\ndescription: Does it\n---\n", place.appendingPathComponent("SKILL.md"))
        return AgentToolsSkill(name: name, summary: "Does it", folder: place, scope: .everywhere, isAeres: false, sharedWith: [])
    }

    private func server(_ name: String, file: URL? = nil) -> AgentToolsServer {
        var server = AgentToolsServer(name: name, target: "", isRemote: false, scope: .everywhere)
        server.sourceFile = file
        return server
    }

    private func said(_ work: () async throws -> Void) async -> String? {
        do {
            try await work()
            return nil
        } catch { return error.localizedDescription }
    }

    // MARK: Claude Code

    func testClaudeCodesPluginsAreReadAndChangedForEveryFolder() async throws {
        let home = try scratch(), recorder = Recorder(), plugin = home.appendingPathComponent("cache/docs", isDirectory: true)
        try write(#"{"name":"docs","description":"Fresh docs"}"#, plugin.appendingPathComponent(".claude-plugin/plugin.json"))
        try write("---\ndescription: Lists what is low\n---\nGo", home.appendingPathComponent(".claude/commands/stock.md"))
        try write("---\nname: Sorter\ndescription: Sorts\n---\nGo", home.appendingPathComponent(".claude/agents/sorter.md"))
        try write("\n# Prices are in euros\nmore", home.appendingPathComponent(".claude/CLAUDE.md"))
        recorder.outputs["plugin list"] = .init(status: 0, output: """
        [{"id":"docs@claude-plugins-official","version":"1.0.1","scope":"user","enabled":true,"installPath":"\(plugin.path)"},
         {"id":"look@own","version":"2cd88e7947b7","scope":"user","enabled":false,"installPath":"/nowhere"},
         {"id":"cc-plugin-verbs@builtin","version":"unknown","scope":"user","enabled":true},
         {"id":"team@own","version":"1.0.0","scope":"project","enabled":true,"projectPath":"/p"}]
        """, errors: "")
        let harness = ClaudePluginsHarness(tools: ClaudeToolsHarness(program: program(home), run: recorder.runner))
        let setup = try await harness.setup(skills: [])
        XCTAssertEqual(setup.plugins.map(\.id), ["docs@claude-plugins-official", "look@own"], "a project's plugins are the project's, and Claude Code's own parts aren't plugins")
        XCTAssertEqual(setup.plugins.map(\.isOn), [true, false])
        XCTAssertEqual(setup.plugins[0].summary, "Fresh docs")
        XCTAssertEqual([setup.plugins[0].slug, setup.plugins[0].marketplace], ["docs", "claude-plugins-official"])
        XCTAssertEqual(setup.extras.map(\.name), ["/stock", "Sorter", "Instructions"])
        XCTAssertEqual(setup.extras.map(\.line), ["Lists what is low", "Sorts", "Prices are in euros"])

        try await harness.turn(false, plugin: setup.plugins[0])
        try await harness.turn(true, plugin: setup.plugins[1])
        try await harness.update(setup.plugins[0], to: AgentPluginPick(id: setup.plugins[0].id))
        try await harness.remove(setup.plugins[0])
        XCTAssertEqual(recorder.calls.dropFirst(), [["plugin", "disable", "--scope", "user", "docs@claude-plugins-official"],
                                                    ["plugin", "enable", "--scope", "user", "look@own"],
                                                    ["plugin", "marketplace", "update", "claude-plugins-official"],
                                                    ["plugin", "update", "--scope", "user", "docs@claude-plugins-official"],
                                                    ["plugin", "uninstall", "--scope", "user", "docs@claude-plugins-official"]])
    }

    func testClaudeCodesOwnMarketplaceIsAddedTheFirstTime() async throws {
        let recorder = Recorder(), harness = ClaudePluginsHarness(tools: ClaudeToolsHarness(program: program(try scratch()), run: recorder.runner))
        recorder.outputs["plugin marketplace"] = .init(status: 0, output: "[]", errors: "")
        try await harness.install(.init(id: "docs@claude-plugins-official"))
        XCTAssertEqual(recorder.calls, [["plugin", "marketplace", "list", "--json"], ["plugin", "marketplace", "add", ProjectPluginCatalog.claudeRepo],
                                        ["plugin", "install", "--scope", "user", "docs@claude-plugins-official"]])
        recorder.outputs["plugin marketplace"] = .init(status: 0, output: #"[{"name":"claude-plugins-official"}]"#, errors: "")
        try await harness.install(.init(id: "docs@claude-plugins-official"))
        XCTAssertEqual(recorder.calls.suffix(2).map { $0[1] }, ["marketplace", "install"], "it is there already")
        let refused = await said { try await harness.install(.init(id: "--config=x")) }
        XCTAssertEqual(refused, "That name can’t be used.")
        XCTAssertEqual(recorder.calls.count, 5, "a name is never read as an option")
    }

    func testWhatItsMarketplaceSaysOfAPluginIsReadFromClaudeCodesCopy() async throws {
        let home = try scratch(), recorder = Recorder(), harness = ClaudePluginsHarness(tools: ClaudeToolsHarness(program: program(home), run: recorder.runner))
        try write(#"{"plugins":[{"name":"docs","source":"./docs","version":"2","hooks":{"Stop":[]}},{"name":"plain","source":"./plain"}]}"#,
                  home.appendingPathComponent("copy/.claude-plugin/marketplace.json"))
        recorder.outputs["plugin marketplace"] = .init(status: 0, output: #"[{"name":"claude-plugins-official","source":"github","repo":"a/b","installLocation":"\#(home.path)/copy"}]"#, errors: "")
        let docs = await harness.offer(of: "docs@claude-plugins-official"), plain = await harness.offer(of: "plain@claude-plugins-official")
        XCTAssertEqual(docs?.version, "2")
        XCTAssertEqual(docs?.manifest?.contains("Stop"), true)
        XCTAssertNotNil(plain)
        XCTAssertNil(plain?.manifest)
        let none = await harness.offer(of: "docs@other")
        XCTAssertNil(none)
    }

    /// Claude Code adds what the marketplace says to a plugin that has a manifest too.
    func testWhatAMarketplaceAddsToAPluginIsOnItsPage() async throws {
        let folder = try scratch(), hook = #"{"hooks":[{"type":"command","command":"node a.js"}]}"#
        try write(#"{"name":"docs"}"#, folder.appendingPathComponent(".claude-plugin/plugin.json"))
        try write("---\nname: docs\ndescription: Does it\n---\n", folder.appendingPathComponent("skills/docs/SKILL.md"))
        let offer = AgentPluginInside.own(folder, of: .claude, manifest: #"{"hooks":{"SessionStart":[\#(hook)]},"mcpServers":{"x":{"command":"npx"}}}"#)
        let whole = try await ProjectPluginDownload.fetch(offer, isWhole: true), project = try await ProjectPluginDownload.fetch(offer)
        defer { [whole, project].forEach { $0.erase() } }
        XCTAssertEqual(whole.contents.hooks.map(\.event), ["SessionStart"])
        XCTAssertEqual(whole.contents.servers, [], "its servers count only without a manifest")
        XCTAssertEqual(project.contents.hooks, [], "a project gets the files alone")
    }

    func testClaudeCodesSwitchesAreOneLineInItsSettings() async throws {
        let home = try scratch(), file = home.appendingPathComponent(".claude/settings.json")
        let harness = ClaudePluginsHarness(tools: ClaudeToolsHarness(program: program(home), run: Recorder().runner))
        let own = "{\n  \"model\": \"opus\",\n  \"deniedMcpServers\": [\n    { \"serverName\": \"other\" }\n  ]\n}\n"
        try write(own, file)
        let post = try skill("release-post", in: home.appendingPathComponent(".claude/skills", isDirectory: true))
        try await harness.turn(false, server: server("GitHub"))
        try await harness.turn(false, server: server("GitHub"))
        try await harness.turn(false, skill: post)
        let made = try XCTUnwrap(AgentToolsFiles.jsonObject(at: file))
        XCTAssertEqual((made["deniedMcpServers"] as? [[String: String]])?.compactMap { $0["serverName"] }, ["other", "GitHub"], "once, whatever is pressed")
        XCTAssertEqual(made["skillOverrides"] as? [String: String], ["release-post": "off"])
        XCTAssertEqual(made["model"] as? String, "opus")
        try await harness.turn(true, server: server("GitHub"))
        try await harness.turn(true, skill: post)
        let back = try XCTUnwrap(AgentToolsFiles.jsonObject(at: file))
        XCTAssertEqual((back["deniedMcpServers"] as? [[String: String]])?.compactMap { $0["serverName"] }, ["other"], "someone else's stays")
        XCTAssertTrue((back["skillOverrides"] as? [String: String] ?? [:]).isEmpty)
        // A file that isn't there is made, for the person alone.
        try FileManager.default.removeItem(at: file)
        try await harness.turn(false, server: server("GitHub"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        // One Aere can't read is left as it is.
        try write("{ \"model\": ", file)
        let refused = await said { try await harness.turn(false, server: self.server("GitHub")) }
        XCTAssertNotNil(refused)
        XCTAssertEqual(try read(file), "{ \"model\": ")
    }

    // MARK: Codex

    func testCodexIsAskedThroughItsAppServer() async throws {
        let home = try scratch(), line = Line(), check = try skill("invoice-check", in: home.appendingPathComponent(".agents/skills", isDirectory: true))
        line.answers = [
            "plugin/list": ["marketplaces": [["name": "own", "path": "/m/own", "plugins": [
                ["id": "figma@own", "name": "figma", "installed": true, "enabled": false, "localVersion": "1.2.0",
                 "interface": ["displayName": "Figma", "shortDescription": "Your designs"]] as [String: Any],
                ["id": "notion@own", "name": "notion", "installed": false, "enabled": false]] as [[String: Any]]] as [String: Any]]],
            "config/read": ["config": ["mcp_servers": ["GitHub": ["enabled": false], "Docs": ["url": "https://example.test"]],
                                       "plugins": ["slack@openai-curated": ["enabled": true], "figma@own": ["enabled": false]]] as [String: Any]],
            "skills/list": ["data": [["cwd": "/x", "skills": [["name": "invoice-check", "path": check.folder.path + "/SKILL.md", "enabled": false]]] as [String: Any]]],
            "app/list": ["data": [["id": "drive", "name": "Google Drive", "isAccessible": true, "isEnabled": true], ["id": "box", "name": "Box", "isAccessible": false]]],
            "config/value/write": [:], "skills/config/write": [:], "plugin/install": [:], "plugin/uninstall": [:]
        ]
        let harness = CodexPluginsHarness(program: program(home), connect: line.connect)
        let setup = try await harness.setup(skills: [check])
        XCTAssertEqual(setup.plugins.map(\.id), ["figma@own", "slack@openai-curated"], "installed ones only, and those its settings name")
        XCTAssertEqual([setup.plugins[0].name, setup.plugins[0].version, setup.plugins[0].summary], ["Figma", "1.2.0", "Your designs"])
        XCTAssertEqual(setup.plugins.map(\.isOn), [false, true])
        XCTAssertEqual(setup.serversOff, ["GitHub"])
        XCTAssertEqual(setup.skillsOff, [check.folder.path])
        XCTAssertEqual(setup.extras.map(\.name), ["Google Drive", "Instructions"], "an app that isn't connected in ChatGPT isn't listed")
        XCTAssertEqual(line.asked.first { $0.method == "plugin/list" }?.params.object?["marketplaceKinds"] as? [String], ["local"])

        func last() -> [String: Any] { line.asked.last?.params.object ?? [:] }
        try await harness.turn(true, plugin: setup.plugins[0])
        XCTAssertEqual(last()["keyPath"] as? String, #"plugins."figma@own".enabled"#)
        XCTAssertEqual(last()["value"] as? Bool, true)
        try await harness.turn(false, server: server(#"a "b".c"#))
        XCTAssertEqual(last()["keyPath"] as? String, #"mcp_servers."a \"b\".c".enabled"#, "a name is one step, whatever is in it")
        try await harness.turn(false, extra: setup.extras[0])
        XCTAssertEqual(last()["keyPath"] as? String, #"apps."drive".enabled"#)
        try await harness.turn(true, skill: check)
        XCTAssertEqual(last()["path"] as? String, check.folder.path + "/SKILL.md")
        try await harness.install(.init(id: "notion@own"))
        XCTAssertEqual(last()["marketplacePath"] as? String, "/m/own")
        XCTAssertEqual(line.asked.filter { $0.method == "marketplace/upgrade" }.map { $0.params.object?["marketplaceName"] as? String }, ["own"], "its newest, as the person was shown")
        try await harness.remove(setup.plugins[0])
        XCTAssertEqual(last()["pluginId"] as? String, "figma@own")
        let missing = await said { try await harness.install(.init(id: "slack@openai-curated")) }
        XCTAssertTrue(missing?.contains("Sign in to Codex") == true, "says what to do when OpenAI's own marketplace isn't there yet")
        XCTAssertEqual(line.closed, 8, "each look and change ends its Codex")
        let refusing = CodexPluginsHarness(program: program(home)) { _ in throw AgentRPCError(code: -32600, message: "invalid transport") }
        let refused = await said { try await refusing.turn(false, server: server("GitHub")) }
        XCTAssertEqual(refused, "Codex couldn’t turn GitHub off: invalid transport", "in Codex's own words")
        // Without a ChatGPT account there are no apps, and the rest is there.
        line.answers["app/list"] = nil
        let without = try await harness.setup(skills: [])
        XCTAssertEqual(without.plugins.count, 2)
        XCTAssertEqual(without.extras.map(\.name), ["Instructions"])
    }

    func testCodexsPluginNamesItsServers() async throws {
        let home = try scratch(), line = Line(), copy = home.appendingPathComponent(".codex/plugins/cache/own/notes/local", isDirectory: true)
        try write(#"{"name":"notes","mcpServers":"./.mcp.json"}"#, copy.appendingPathComponent(".codex-plugin/plugin.json"))
        try write(#"{"mcpServers":{"notes-api":{"url":"https://notes.example.test/mcp"}}}"#, copy.appendingPathComponent(".mcp.json"))
        line.answers = ["plugin/list": ["marketplaces": [["name": "own", "plugins": [["id": "notes@own", "installed": true]]] as [String: Any]]],
                        "config/read": ["config": [String: Any]()], "skills/list": ["data": [Any]()]]
        let setup = try await CodexPluginsHarness(program: program(home), connect: line.connect).setup(skills: [])
        XCTAssertEqual(setup.plugins.map(\.servers), [["notes-api"]])
    }

    func testLookingForAPluginsServersLeavesItsFilesAlone() throws {
        let folder = try scratch(), manifest = folder.appendingPathComponent(".codex-plugin/plugin.json"), list = folder.appendingPathComponent("more.json")
        let texts = [#"{ "name":"notes",  "mcpServers":["./more.json", {"own": {"command":"x"}}, "../outside.json"] }"#, #"{"b":{"url":"https://b.test", "what":1},"a":{"command":"y"}}"#]
        try write(texts[0], manifest)
        try write(texts[1], list)
        XCTAssertEqual(AgentPluginFiles.servers(in: folder), ["a", "b", "own"])
        XCTAssertEqual(try [manifest, list].map { try String(contentsOf: $0, encoding: .utf8) }, texts, "the folder is Codex's, or a marketplace of the person's own")
        XCTAssertEqual(AgentPluginFiles.servers(in: folder.appendingPathComponent("nowhere")), [])
    }

    func testCodexsPluginIsWhereCodexRunsIt() throws {
        let home = try scratch(), copy = home.appendingPathComponent("plugins/cache/own/figma/abc", isDirectory: true)
        var plugin = AgentPlugin(id: "figma@own", version: "1.2.0", folder: URL(fileURLWithPath: "/m/own/figma"))
        plugin.isMarketplaceFolder = true
        XCTAssertEqual(CodexPluginsHarness.placed(plugin, home: home), plugin, "no copy of Codex's own: still the marketplace's")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        var placed = CodexPluginsHarness.placed(plugin, home: home)
        XCTAssertEqual(placed.folder?.path, copy.path)
        XCTAssertFalse(placed.isMarketplaceFolder)
        for version in ["1.2.0", "1.3.0"] { try FileManager.default.createDirectory(at: copy.deletingLastPathComponent().appendingPathComponent(version), withIntermediateDirectories: true) }
        placed = CodexPluginsHarness.placed(plugin, home: home)
        XCTAssertEqual(placed.folder?.lastPathComponent, "1.2.0", "of several, the one it says it has")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent().appendingPathComponent("local"), withIntermediateDirectories: true)
        plugin.version = "9.9.9"
        XCTAssertEqual(CodexPluginsHarness.placed(plugin, home: home).folder?.lastPathComponent, "local")
        XCTAssertEqual(CodexPluginsHarness.placed(AgentPlugin(id: "../../x@.."), home: home).folder, nil)
    }

    // MARK: Antigravity

    func testAntigravityGetsTheFilesThePersonWasShown() async throws {
        let home = try scratch(), recorder = Recorder()
        recorder.outputs["plugin list"] = .init(status: 0, output: #"[{"name":"stitch","enabled":true,"path":"/x"},{"name":"old","enabled":false,"version":"1.0.0","path":"/y"}]"#, errors: "")
        try write(#"{"mcpServers":{"GitHub":{"command":"x","disabled":true},"Docs":{"command":"y"}}}"#, home.appendingPathComponent(".gemini/config/mcp_config.json"))
        try write("---\nname: Sorter\ndescription: Sorts\n---\n", home.appendingPathComponent(".gemini/config/agents/sorter/agent.md"))
        let harness = AntigravityPluginsHarness(program: program(home), run: recorder.runner)
        let setup = try await harness.setup(skills: [])
        XCTAssertEqual(setup.plugins.map(\.id), ["stitch", "old"])
        XCTAssertEqual(setup.serversOff, ["GitHub"])
        XCTAssertEqual(setup.extras.map(\.name), ["Sorter", "Instructions"])
        XCTAssertEqual(setup.extras.last?.line, "", "no instructions yet, and still there to write")
        XCTAssertFalse(harness.canSwitchSkills)
        let without = await said { try await harness.install(.init(id: "stitch")) }
        XCTAssertNotNil(without)
        XCTAssertEqual(recorder.calls.count, 1)
        try await harness.update(setup.plugins[1], to: .init(id: "old", folder: URL(fileURLWithPath: "/new", isDirectory: true)))
        try await harness.turn(false, server: server("Docs"))
        XCTAssertEqual(recorder.calls.dropFirst(), [["plugin", "install", "/new"], ["plugin", "disable", "old"], ["mcp", "disable", "Docs"]], "one that was off stays off")
        XCTAssertEqual(try AntigravityPluginsHarness.plugins("No plugins installed.\n"), [])
        XCTAssertThrowsError(try AntigravityPluginsHarness.plugins("Something else"))
    }

    // MARK: OpenCode

    private static let openCode = """
    {
      // my own settings
      "plugin": [
        "quota@1.2.0", // keep
        ["scope", {"level": 2}]
      ],
      "mcp": { "Discord": { "type": "local", "command": ["x"] } }
    }

    """

    func testAnOpenCodePluginThatIsOffComesBackAsItWas() async throws {
        let home = try scratch(), file = home.appendingPathComponent(".config/opencode/opencode.jsonc"), shelf = Shelf(), recorder = Recorder()
        try write(Self.openCode, file)
        recorder.outputs["--version"] = .init(status: 0, output: "1.19.6\n", errors: "")
        let harness = OpenCodePluginsHarness(tools: OpenCodeToolsHarness(program: program(home), run: recorder.runner), kept: shelf.kept)
        var setup = try await harness.setup(skills: [])
        XCTAssertEqual(setup.plugins.map(\.name), ["quota", "scope"])
        XCTAssertEqual(setup.plugins.map(\.version), ["1.2.0", nil])
        let scope = setup.plugins[1]
        try await harness.turn(false, plugin: scope)
        setup = try await harness.setup(skills: [])
        XCTAssertEqual(setup.plugins.map(\.isOn), [true, false], "it is still listed, off")
        XCTAssertTrue(try read(file).contains("// my own settings"))
        XCTAssertFalse(try read(file).contains("scope"))
        try await harness.turn(true, plugin: scope)
        XCTAssertEqual(shelf.all, [])
        let list = try XCTUnwrap(AgentToolsFiles.jsonObject(at: file)?["plugin"] as? [Any])
        XCTAssertEqual(((list.last as? [Any])?.last as? [String: Int]), ["level": 2], "with its options")
        try await harness.turn(false, plugin: scope)
        try await harness.remove(scope)
        XCTAssertEqual(shelf.all, [], "removed while off is gone")
        setup = try await harness.setup(skills: [])
        XCTAssertEqual(setup.plugins.map(\.name), ["quota"])
    }

    func testWhatIsOffIsKeptForThePersonAlone() async throws {
        let home = try scratch(), file = home.appendingPathComponent("Agent Plugins/off.json"), settings = home.appendingPathComponent(".config/opencode/opencode.jsonc")
        try write(Self.openCode, settings)
        func harness(_ kept: OpenCodePluginsHarness.Kept) -> OpenCodePluginsHarness { OpenCodePluginsHarness(tools: OpenCodeToolsHarness(program: program(home), run: Recorder().runner), kept: kept) }
        let agent = harness(.file(file)), scope = try await agent.setup(skills: []).plugins[1]
        try await agent.turn(false, plugin: scope)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(OpenCodePluginsHarness.Kept.file(file).read().map(\.entry), [#"["scope",{"level":2}]"#], "after Aere is started again")
        try await agent.turn(true, plugin: scope)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        // What can't be kept stays on.
        let full = harness(.init(read: { [] }, write: { if !$0.isEmpty { throw AgentToolsFailure("Full.") } }))
        let refused = await said { try await full.turn(false, plugin: scope) }
        XCTAssertEqual(refused, "Full.")
        XCTAssertTrue(try read(settings).contains("scope"))
    }

    func testOpenCodesSwitchesFollowItsVersion() async throws {
        let home = try scratch(), file = home.appendingPathComponent(".config/opencode/opencode.jsonc"), recorder = Recorder()
        try write(Self.openCode, file)
        recorder.outputs["--version"] = .init(status: 0, output: "1.19.6\n", errors: "")
        let harness = OpenCodePluginsHarness(tools: OpenCodeToolsHarness(program: program(home), run: recorder.runner), kept: Shelf().kept)
        let check = try skill("invoice-check", in: home.appendingPathComponent(".config/opencode/skills", isDirectory: true))
        try await harness.turn(false, server: server("Discord", file: file))
        try await harness.turn(false, skill: check)
        var setup = try await harness.setup(skills: [check])
        XCTAssertEqual(setup.serversOff, ["Discord"])
        XCTAssertEqual(setup.skillsOff, [check.folder.path])
        try await harness.turn(true, server: server("Discord", file: file))
        try await harness.turn(true, skill: check)
        setup = try await harness.setup(skills: [check])
        XCTAssertEqual(setup.serversOff.union(setup.skillsOff), [])

        try await harness.install(.init(id: "@me/plug@1.0.0"))
        XCTAssertEqual(recorder.calls.last, ["plugin", "@me/plug@1.0.0", "--global"])
        recorder.outputs["--version"] = .init(status: 0, output: "opencode 2.0.3\n", errors: "")
        try await harness.install(.init(id: "plug"))
        XCTAssertEqual(recorder.calls.last, ["plugin", "add", "plug"])
        try await harness.turn(false, skill: check)
        let rules = try XCTUnwrap(AgentToolsFiles.jsonObject(at: file)?["permissions"] as? [[String: String]])
        XCTAssertEqual(rules, [["action": "skill", "resource": "invoice-check", "effect": "deny"]])
        try await harness.turn(true, skill: check)
        setup = try await harness.setup(skills: [check])
        XCTAssertEqual(setup.skillsOff, [])
        let gone = await said { try await harness.turn(false, server: self.server("Nobody", file: file)) }
        XCTAssertEqual(gone, "OpenCode’s settings don’t list Nobody any more.")
        XCTAssertTrue(try read(file).contains("// my own settings"))
    }

    func testANewerOpenCodePluginTakesTheOldOnesPlace() async throws {
        let home = try scratch(), file = home.appendingPathComponent(".config/opencode/opencode.jsonc"), shelf = Shelf()
        try write(Self.openCode.replacingOccurrences(of: #"["scope","#, with: #"["scope@1.0.0","#), file)
        let harness = OpenCodePluginsHarness(tools: OpenCodeToolsHarness(program: program(home), run: Recorder().runner), kept: shelf.kept)
        var setup = try await harness.setup(skills: [])
        try await harness.update(setup.plugins[1], to: .init(id: "scope@1.1.0"))
        setup = try await harness.setup(skills: [])
        XCTAssertEqual(setup.plugins.map(\.id), ["quota@1.2.0", "scope@1.1.0"])
        let list = try XCTUnwrap(AgentToolsFiles.jsonObject(at: file)?["plugin"] as? [Any])
        XCTAssertEqual((list.last as? [Any])?.last as? [String: Int], ["level": 2], "with its options")
        XCTAssertTrue(try read(file).contains("// my own settings"))
        // One that is off stays off, and comes back as the newer one.
        try await harness.turn(false, plugin: setup.plugins[0])
        setup = try await harness.setup(skills: [])
        let quota = try XCTUnwrap(setup.plugins.first { !$0.isOn })
        try await harness.update(quota, to: .init(id: "quota@2.0.0"))
        setup = try await harness.setup(skills: [])
        XCTAssertEqual(setup.plugins.first { !$0.isOn }?.id, "quota@2.0.0")
    }

    // MARK: npm

    func testWhatNpmSaysOfAPackage() throws {
        let one = try XCTUnwrap(AgentNpmPackage(Data(#"{"name":"@me/plug","version":"1.2.0","description":"Shows\n limits","author":"Ann <ann@example.test> (https://example.test)"}"#.utf8)))
        XCTAssertEqual([one.name, one.version, one.summary, one.maker], ["@me/plug", "1.2.0", "Shows limits", "Ann"], "an address of its maker's isn't shown")
        let other = try XCTUnwrap(AgentNpmPackage(Data(#"{"name":"plug","version":"1.0.0","_npmUser":{"name":"bob"}}"#.utf8)))
        XCTAssertEqual([other.summary, other.maker], ["", "bob"])
        XCTAssertNil(AgentNpmPackage(Data(#""Not Found""#.utf8)))
        XCTAssertEqual(AgentNpmPackage.address("@me/plug@1.0.0")?.absoluteString, "https://registry.npmjs.org/@me%2Fplug/1.0.0")
        XCTAssertEqual(AgentNpmPackage.address("@me/plug")?.absoluteString, "https://registry.npmjs.org/@me%2Fplug/latest")
        XCTAssertNil(AgentNpmPackage.address("../-/all"))
    }

    /// The version that was typed is the one that is shown and added, and says nothing of the newest.
    func testATypedVersionIsTheOneThatIsAdded() async throws {
        AereSettings.shared.setAgentsEnabled(true)
        AgentNpmPackages.shared.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { AgentNpmPackages.shared.resetForTests(); AereSettings.shared.setAgentsEnabled(false) } }
        AgentNpmPackages.testAnswer = { url in Data(#"{"name":"quota","version":"\#(url.lastPathComponent == "latest" ? "2.0.0" : "1.1.0")"}"#.utf8) }
        let typed = try await AgentNpmPackages.shared.find("quota@1.1.0")
        XCTAssertEqual([typed.version, typed.id], ["1.1.0", "quota@1.1.0"])
        XCTAssertNil(AgentNpmPackages.shared.known["quota"])
        let newest = try await AgentNpmPackages.shared.find("quota")
        XCTAssertEqual([newest.version, newest.id], ["2.0.0", "quota"])
        AereSettings.shared.setAgentsEnabled(false)
        let off = await said { _ = try await AgentNpmPackages.shared.find("quota") }
        XCTAssertEqual(off, "Agents are off.")
    }

    func testOnlyAPinnedModuleHasANewerOne() async throws {
        AereSettings.shared.setAgentsEnabled(true)
        AgentNpmPackages.shared.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { AgentNpmPackages.shared.resetForTests(); AereSettings.shared.setAgentsEnabled(false) } }
        var asked = 0
        AgentNpmPackages.testAnswer = { _ in
            asked += 1
            return Data(#"{"name":"quota","version":"1.10.0"}"#.utf8)
        }
        let isNew = await AgentNpmPackages.shared.check(["quota"]), again = await AgentNpmPackages.shared.check(["quota"])
        XCTAssertEqual([isNew, again], [true, false])
        XCTAssertEqual(asked, 1, "once an hour")
        let board = AgentPluginsBoard(plugins: { _ in nil }, tools: { _ in nil })
        func module(_ version: String?) -> AgentPlugin {
            var plugin = AgentPlugin(id: "quota" + (version.map { "@" + $0 } ?? ""), version: version)
            (plugin.slug, plugin.marketplace) = ("quota", "npm")
            return plugin
        }
        XCTAssertEqual(board.newerModule(module("1.2.0"), in: .opencode), "1.10.0")
        XCTAssertNil(board.newerModule(module("1.10.0"), in: .opencode))
        XCTAssertNil(board.newerModule(module(nil), in: .opencode), "one without a version is always the newest")
        XCTAssertNil(board.newerModule(module("latest"), in: .opencode))
        XCTAssertNil(board.newerModule(module("1.2.0"), in: .claude))
    }

    // MARK: Words

    func testARowSaysItInOneSentence() {
        XCTAssertEqual(AgentPluginRowWords.firstSentence("Tidies pull requests. Use when\n the person asks."), "Tidies pull requests")
        XCTAssertEqual(AgentPluginRowWords.firstSentence("Reads  v1.2 files\n"), "Reads v1.2 files")
        XCTAssertEqual(AgentPluginRowWords.firstSentence("Your designs."), "Your designs")
        XCTAssertEqual(AgentPluginRowWords.firstSentence(""), "")
    }

    // MARK: Rules

    func testAMarketplaceShowsWhatThisAgentCanAdd() {
        func card(_ id: String, _ market: ProjectMarket) -> ProjectPluginListing {
            var offer = ProjectPluginListing.Offer(market: market, source: ProjectPluginSource(repo: "a/b"))
            offer.slug = id
            return ProjectPluginListing(id: id, name: id, summary: "", offers: [offer])
        }
        let cards = [card("docs", .claude), card("figma", .codex), card("stitch", .antigravity), card("odd", .directory), card("theirs", .repo("x/y"))]
        XCTAssertEqual(AgentPluginMarketPage.found(cards, typed: "", for: .claude).map(\.id), ["docs"], "the wider directory only when something is typed")
        XCTAssertEqual(AgentPluginMarketPage.found(cards, typed: "odd", for: .claude).map(\.id), ["odd"])
        XCTAssertEqual(AgentPluginMarketPage.found(cards, typed: "", for: .codex).map(\.id), ["figma"])
        XCTAssertEqual(AgentPluginMarketPage.found(cards, typed: "theirs", for: .claude), [], "a project's own marketplace isn't the agent's")

        // One that several have is a card in the words of the agent whose page it is.
        func words(_ market: ProjectMarket, _ summary: String) -> ProjectPluginListing {
            var listing = card("github", market)
            listing.summary = summary
            return listing
        }
        let both = ProjectPluginCatalog.merged([[words(.codex, "For Codex")], [words(.claude, "For Claude")], [words(.antigravity, "")]])
        XCTAssertEqual(both.map(\.summary), ["For Claude"])
        func said(_ kind: AgentPaneAgentKind) -> [String] { AgentPluginMarketPage.found(both, typed: "", for: kind).map(\.summary) }
        XCTAssertEqual([said(.claude), said(.codex), said(.antigravity)], [["For Claude"], ["For Codex"], ["For Claude"]], "one without words has the card's")
        XCTAssertEqual(AgentPluginMarketPage.found(both, typed: "for codex", for: .codex).count, 1, "and is found by them")
    }

    func testWhatCountsAsAnUpdateAndAsAName() {
        var offer = ProjectPluginListing.Offer(market: .claude, source: ProjectPluginSource(repo: "a/b"))
        let have = AgentPlugin(id: "docs@m", version: "1.2.0")
        for (offered, isUpdate) in [("1.10.0", true), ("1.2.0", false), ("1.1.9", false), ("2cd88e7947b7", false)] {
            offer.version = offered
            XCTAssertEqual(AgentPluginRules.hasUpdate(have, offer), isUpdate, offered)
        }
        XCTAssertFalse(AgentPluginRules.hasUpdate(AgentPlugin(id: "x", version: "2cd88e7947b7"), offer))
        offer.slug = "Docs_Tool"
        XCTAssertEqual(AgentPluginRules.id(of: offer, in: .claude), "Docs_Tool@claude-plugins-official", "letter for letter")
        XCTAssertNil(AgentPluginRules.id(of: offer, in: .codex), "another agent's marketplace")
        for name in ["opencode-quota", "@me/plug", "plug@1.0.0", "@me/plug@next"] { XCTAssertNil(AgentPluginRules.problem(npm: name), name) }
        for name in ["", "-g", "--global", "../x", "https://a.b/c", "a b", "@me", "file:/x"] { XCTAssertNotNil(AgentPluginRules.problem(npm: name), name) }
        XCTAssertEqual(AgentPluginRules.npmName("@me/plug@1.0.0"), "@me/plug")
        XCTAssertEqual(AgentPlugin(id: "@me").slug, "@me")
    }

    func testOnlyAListOfPluginsStopsWithThePage() {
        XCTAssertEqual(AgentToolsCLI.kind(of: ["plugin", "list", "--json"], timeout: AgentToolsCLI.listTimeout), .list, "closing the page may stop it")
        XCTAssertEqual(AgentToolsCLI.kind(of: ["plugin", "install", "x"], timeout: AgentToolsCLI.installTimeout), .change, "and never this")
    }
}

/// The page's own copy of what each agent has: a switch moves at once, changes run one after another, and what the agent says is
/// what stays.
@MainActor
final class AgentPluginsBoardUnitTests: AereUnitTestCase {
    /// An agent that keeps its plugins in memory and can say no.
    final class Agent: AgentPluginsHarness, AgentToolsHarness, @unchecked Sendable {
        let kind: AgentPaneAgentKind
        private let lock = NSLock()
        private var setupNow: AgentPluginSetup
        private var said: [String] = []
        private var refusal: String?
        private var running = 0, most = 0
        private var list: [AgentToolsServer], own: [String]
        /// Where a plugin that is installed is.
        var place: URL?
        /// What its marketplace says of every plugin.
        var entry: ProjectPluginListing.Offer?
        func offer(of id: String) async -> ProjectPluginListing.Offer? { entry }
        /// A sign-in waits until this is over.
        var waits: Task<Void, Never>?

        init(_ kind: AgentPaneAgentKind = .claude, _ setup: AgentPluginSetup, own: [String] = [], list: [AgentToolsServer] = []) {
            self.kind = kind
            setupNow = setup
            self.own = own
            self.list = list
        }

        var calls: [String] { lock.withLock { said } }
        var mostAtOnce: Int { lock.withLock { most } }
        func refuse(_ why: String?) { lock.withLock { refusal = why } }

        private func act(_ what: String, _ edit: (inout AgentPluginSetup) -> Void) async throws {
            lock.withLock { running += 1; most = max(most, running) }
            await Task.yield()
            try lock.withLock {
                running -= 1
                said.append(what)
                if let refusal { throw AgentToolsFailure(refusal) }
                edit(&setupNow)
            }
        }

        /// It answers nothing any more once a plugin is in.
        var isMuteAfterInstall = false

        func setup(skills: [AgentToolsSkill]) async throws -> AgentPluginSetup {
            try lock.withLock {
                if let refusal, isMuteAfterInstall { throw AgentToolsFailure(refusal) }
                return setupNow
            }
        }
        func install(_ pick: AgentPluginPick) async throws {
            try await act("install \(pick.id)") { $0.plugins.append(.init(id: pick.id, folder: place)) }
            if isMuteAfterInstall { refuse("Not now.") }
        }
        func turn(_ isOn: Bool, plugin: AgentPlugin) async throws {
            try await act("\(isOn ? "on" : "off") \(plugin.id)") { setup in
                for index in setup.plugins.indices where setup.plugins[index].id == plugin.id { setup.plugins[index].isOn = isOn }
            }
        }
        func update(_ plugin: AgentPlugin, to pick: AgentPluginPick) async throws { try await act("update \(plugin.id), \(plugin.isOn ? "on" : "off")") { _ in } }
        func remove(_ plugin: AgentPlugin) async throws { try await act("remove \(plugin.id)") { $0.plugins.removeAll { $0.id == plugin.id } } }
        func turn(_ isOn: Bool, server: AgentToolsServer) async throws {
            try await act("\(isOn ? "on" : "off") \(server.name)") { if isOn { $0.serversOff.remove(server.name) } else { $0.serversOff.insert(server.name) } }
        }

        func addScopes(project: URL?) -> [AgentToolsScope] { [.everywhere] }
        func servers(project: URL?) async throws -> [AgentToolsServer] { lock.withLock { list } }
        func ownServers() async throws -> [AgentToolsOwnServer] {
            lock.withLock { own }.map { .init(server: AgentToolsServer(name: $0, target: "", isRemote: false, scope: .everywhere)) }
        }
        func addCommand(_ draft: AgentToolsDraft, project: URL?) -> AgentToolsCommand { .init(arguments: []) }
        func add(_ draft: AgentToolsDraft, project: URL?) async throws {}
        func remove(_ server: AgentToolsServer, project: URL?) async throws {
            lock.withLock {
                own.removeAll { $0 == server.name }
                list.removeAll { $0.name == server.name }
            }
        }
        func signInCommand(_ server: AgentToolsServer, project: URL?) -> AgentToolsCommand? { .init(arguments: ["login"]) }
        func signIn(_ server: AgentToolsServer, project: URL?) async throws { await waits?.value }
        func signInHelp(_ server: AgentToolsServer) -> String { "" }
        var programName: String { "agent" }
    }

    private func board(_ agent: Agent?) -> AgentPluginsBoard { AgentPluginsBoard(plugins: { _ in agent }, tools: { _ in agent }) }
    private func server(_ name: String, _ scope: AgentToolsScope, _ status: AgentToolsServer.Status = .connected) -> AgentToolsServer {
        AgentToolsServer(name: name, target: "", isRemote: true, scope: scope, status: status)
    }

    override func setUp() async throws {
        try await super.setUp()
        AereSettings.shared.setAgentsEnabled(true)
        // (Never the skills of the Mac it runs on.)
        AgentToolsServices.testHome = FileManager.default.temporaryDirectory.appendingPathComponent("plugins-board-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        AereSettings.shared.setAgentsEnabled(false)
        AgentToolsServices.testHome = nil
        try await super.tearDown()
    }

    func testWhatIsConnectedStandsWithThePlugins() async throws {
        let app = AgentExtra(kind: .app, key: "drive", name: "Google Drive", isOn: true), command = AgentExtra(kind: .command, key: "/c", name: "/stock")
        let agent = Agent(.claude, AgentPluginSetup(plugins: [.init(id: "docs@m")], serversOff: ["Old", "claude.ai Box"], extras: [app, command]),
                          own: ["aere", "GitHub", "Old"],
                          list: [server("claude.ai Gmail", .account), server("GitHub", .everywhere, .needsSignIn), server("aere", .everywhere),
                                 server("plugin:docs:api", .plugin, .needsSignIn), server("team", .projectShared)])
        let board = board(agent)
        board.load(.claude)
        await board.settled(.claude)
        let items = board.pluginItems(.claude)
        XCTAssertEqual(items.map(\.name), ["Docs", "GitHub", "Old", "Gmail", "Box", "Google Drive"], "Aere's own and a project's aren't listed")
        XCTAssertEqual(items.map { board.isOn($0, in: .claude) }, [true, true, false, true, false, true])
        XCTAssertEqual(items.map { board.signIn($0, in: .claude)?.name }, ["plugin:docs:api", "GitHub", nil, nil, nil, nil])
        XCTAssertEqual(board.skillItems(.claude).map(\.name), ["/stock"])
        XCTAssertNil(board.isOn(board.skillItems(.claude)[0], in: .claude), "a command has no switch")
    }

    func testCodexsPluginSaysThatItsServerWantsASignIn() async throws {
        var notes = AgentPlugin(id: "notes@own")
        notes.servers = ["notes-api"]
        let agent = Agent(.codex, AgentPluginSetup(plugins: [.init(id: "docs@own"), notes]), own: ["GitHub"],
                          list: [server("GitHub", .everywhere), server("notes-api", .plugin, .needsSignIn)])
        let board = board(agent)
        board.load(.codex)
        await board.settled(.codex)
        let items = board.pluginItems(.codex)
        XCTAssertEqual(items.map(\.name), ["Docs", "Notes", "GitHub"], "its server isn't one the person added")
        XCTAssertEqual(items.map { board.signIn($0, in: .codex)?.name }, [nil, "notes-api", nil])
    }

    func testAnAgentInstalledMeanwhileIsFound() async throws {
        let agent = Agent(.codex, AgentPluginSetup(plugins: [.init(id: "docs@own")]))
        final class Mac { var isFound = false, looks = 0, isThere = false }
        let mac = Mac()
        let board = AgentPluginsBoard(plugins: { _ in mac.isFound ? agent : nil }, tools: { _ in mac.isFound ? agent : nil },
                                      appeared: { _ in mac.looks += 1; mac.isFound = mac.isThere; return mac.isThere })
        board.load(.codex)
        await board.settled(.codex)
        XCTAssertEqual(board.look(.codex).phase, .missing)
        XCTAssertEqual(mac.looks, 1, "one look each time")
        mac.isThere = true
        AereSettings.shared.setAgentsEnabled(false)
        board.load(.codex)
        await board.settled(.codex)
        XCTAssertEqual(mac.looks, 1, "nothing is looked for while Agents are off")
        AereSettings.shared.setAgentsEnabled(true)
        board.load(.codex)
        await board.settled(.codex)
        XCTAssertEqual(board.look(.codex).phase, .ready)
        XCTAssertEqual(board.pluginItems(.codex).map(\.name), ["Docs"])
        board.load(.codex)
        await board.settled(.codex)
        XCTAssertEqual(mac.looks, 2, "it is there: nothing to look for")
    }

    func testASwitchMovesAtOnceAndGoesBackWhenTheAgentSaysNo() async throws {
        let agent = Agent(.claude, AgentPluginSetup(plugins: [.init(id: "a@m"), .init(id: "b@m")]))
        let board = board(agent)
        board.load(.claude)
        await board.settled(.claude)
        let items = board.pluginItems(.claude)
        var problems: [String] = []
        for item in items { board.turn(false, item, in: .claude) { problems.append($0) } }
        XCTAssertEqual(items.map { board.isOn($0, in: .claude) }, [false, false], "both, before the agent has done either")
        await board.settled(.claude)
        XCTAssertEqual(agent.calls, ["off a@m", "off b@m"])
        XCTAssertEqual(agent.mostAtOnce, 1, "one after another")
        XCTAssertEqual(items.map { board.isOn($0, in: .claude) }, [false, false])
        XCTAssertEqual(board.look(.claude).busy, [:])

        agent.refuse("Not now.")
        board.turn(true, items[0], in: .claude) { problems.append($0) }
        XCTAssertEqual(board.isOn(items[0], in: .claude), true)
        await board.settled(.claude)
        XCTAssertEqual(board.isOn(items[0], in: .claude), false, "how it really is")
        XCTAssertEqual(problems, ["Not now."])
    }

    func testARemovedServerIsGone() async throws {
        let agent = Agent(.claude, AgentPluginSetup(), own: ["GitHub", "Docs"], list: [server("GitHub", .everywhere), server("Docs", .everywhere), server("claude.ai Gmail", .account)])
        let board = board(agent)
        board.load(.claude)
        await board.settled(.claude)
        await board.remove(board.pluginItems(.claude)[0], from: .claude) { XCTFail($0) }.value
        XCTAssertEqual(board.pluginItems(.claude).map(\.name), ["Docs", "Gmail"], "at once, and the account's stays")
        await board.settled(.claude)
        XCTAssertEqual(board.pluginItems(.claude).map(\.name), ["Docs", "Gmail"])
    }

    /// The person may take minutes in their browser.
    func testASignInHoldsNothingUp() async throws {
        let agent = Agent(.claude, AgentPluginSetup(plugins: [.init(id: "a@m")]), own: ["GitHub"], list: [server("GitHub", .everywhere, .needsSignIn)]), board = board(agent)
        board.load(.claude)
        await board.settled(.claude)
        let (stream, end) = AsyncStream<Void>.makeStream()
        agent.waits = Task { for await _ in stream {} }
        let items = board.pluginItems(.claude), needs = try XCTUnwrap(board.signIn(items[1], in: .claude))
        board.signIn(items[1], to: needs, in: .claude) { XCTFail($0) }
        await board.turn(false, items[0], in: .claude) { XCTFail($0) }.value
        XCTAssertEqual(agent.calls, ["off a@m"])
        XCTAssertEqual(board.look(.claude).signingIn, [items[1].id], "still signing in")
        // Its own switch goes back too when the agent says no.
        agent.refuse("No.")
        await board.turn(false, items[1], in: .claude) { XCTAssertEqual($0, "No.") }.value
        XCTAssertEqual(board.isOn(items[1], in: .claude), true)
        XCTAssertEqual(board.look(.claude).signingIn, [items[1].id])
        end.finish()
        await board.settled(.claude)
        XCTAssertEqual(board.look(.claude).signingIn, [])
    }

    /// Its switch was moved a moment before Update: the update leaves it there.
    func testAnUpdateIsOfThePluginAsItIsByThen() async throws {
        let agent = Agent(.claude, AgentPluginSetup(plugins: [.init(id: "a@m")])), board = board(agent)
        board.load(.claude)
        await board.settled(.claude)
        let item = board.pluginItems(.claude)[0], plugin = AgentPlugin(id: "a@m")
        let shown = ProjectPluginDownload(folder: FileManager.default.temporaryDirectory.appendingPathComponent("aere-shown-\(UUID().uuidString)/plugin", isDirectory: true),
                                          source: ProjectPluginSource(repo: "a/b"), contents: ProjectPluginContents())
        AgentPluginInside.testFetch = { asked in ProjectPluginDownload(folder: shown.folder, source: asked.source, contents: ProjectPluginContents()) }
        addTeardownBlock { MainActor.assumeIsolated { AgentPluginInside.testFetch = nil } }
        var problems: [String] = []
        board.turn(false, item, in: .claude) { problems.append($0) }
        await board.update(plugin, in: .claude, to: shown) { problems.append($0) }?.value
        XCTAssertEqual(Array(agent.calls.prefix(2)), ["off a@m", "update a@m, off"])
        problems = []
        board.remove(item, from: .claude) { problems.append($0) }
        await board.update(plugin, in: .claude, to: shown) { problems.append($0) }?.value
        XCTAssertEqual(agent.calls.last, "remove a@m", "and one that is gone doesn't come back")
        XCTAssertEqual(problems.count, 1)
    }

    func testNothingIsChangedWhileAgentsAreOff() async throws {
        let agent = Agent(.claude, AgentPluginSetup(plugins: [.init(id: "a@m"), .init(id: "b@m")])), board = board(agent)
        board.load(.claude)
        await board.settled(.claude)
        var problems: [String] = []
        let items = board.pluginItems(.claude)
        for item in items { board.turn(false, item, in: .claude) { problems.append($0) } }
        // (Before either has begun.)
        AereSettings.shared.setAgentsEnabled(false)
        await board.settled(.claude)
        await board.turn(false, items[0], in: .claude) { problems.append($0) }.value
        XCTAssertEqual(agent.calls, [])
        XCTAssertEqual(problems, Array(repeating: "Agents are off.", count: 3))
        XCTAssertEqual(board.look(.claude).busy, [:])
        XCTAssertEqual(board.look(.claude).wanted, [:])
    }

    /// Claude Code and Codex fetch a plugin themselves: one that does more than its page said is off again.
    func testAPluginThatIsAnotherThanItsPageSaidIsOff() async throws {
        var offer = ProjectPluginListing.Offer(market: .claude, source: ProjectPluginSource(repo: "a/b"))
        offer.slug = "docs"
        let listing = ProjectPluginListing(id: "docs", name: "Docs", summary: "", offers: [offer]), id = "docs@claude-plugins-official"
        let place = URL(fileURLWithPath: "/installed/docs", isDirectory: true), temp = FileManager.default.temporaryDirectory
        var came = ProjectPluginContents()
        came.hooks = [.init(event: "SessionStart", command: "node a.js")]
        AgentPluginInside.testFetch = { asked in
            var contents = ProjectPluginContents()
            if asked.source.repo == nil { contents = asked.manifest == "nothing" ? .init() : came }
            return ProjectPluginDownload(folder: temp.appendingPathComponent("docs-\(UUID().uuidString)/plugin", isDirectory: true), source: asked.source, contents: contents)
        }
        addTeardownBlock { MainActor.assumeIsolated { AgentPluginInside.testFetch = nil } }
        func add(_ agent: Agent) async -> [String] {
            let board = board(agent), read = expectation(description: "read"), inside = AgentPluginInside(.init(listing: listing), has: [:], updates: [])
            // (Before anything is waited for: it reads its files meanwhile.)
            inside.onChange = { read.fulfill() }
            board.load(.claude)
            await board.settled(.claude)
            await fulfillment(of: [read], timeout: 5)
            var problems: [String] = []
            board.add(inside, to: .claude) { problems.append($0) }
            // (The page is left: the files stay until it is done.)
            inside.close()
            await board.settled(.claude)
            return problems
        }
        let agent = Agent(.claude, AgentPluginSetup())
        agent.place = place
        var problems = await add(agent)
        XCTAssertEqual(agent.calls, ["install \(id)", "off \(id)"])
        XCTAssertEqual(problems, ["Docs is off: it does more by itself than its page said. Look at its page before you turn it on."])

        // It is read with what the agent's marketplace says of it now.
        let another = Agent(.claude, AgentPluginSetup())
        another.place = place
        another.entry = offer
        another.entry?.manifest = "nothing"
        problems = await add(another)
        XCTAssertEqual(another.calls, ["install \(id)"])
        XCTAssertEqual(problems, [])
        let hidden = Agent(.claude, AgentPluginSetup())
        problems = await add(hidden)
        XCTAssertEqual(hidden.calls.last, "off \(id)", "and one that can't be looked at")
        // The agent can't even list it, nor turn it off: the person hears that it is on.
        let mute = Agent(.claude, AgentPluginSetup())
        mute.place = place
        mute.isMuteAfterInstall = true
        problems = await add(mute)
        XCTAssertEqual(mute.calls, ["install \(id)", "off \(id)"])
        XCTAssertEqual(problems, ["Docs couldn’t be turned off, and Aere can’t see what is in it."])
        came.hooks = []
        let same = Agent(.claude, AgentPluginSetup())
        same.place = place
        problems = await add(same)
        XCTAssertEqual(same.calls, ["install \(id)"])
        XCTAssertEqual(problems, [])
    }

    /// Antigravity takes all of Claude Code's plugins at once: what they run by themselves is said before that.
    func testWhatComesOverFromClaudeCodeSaysWhatItRunsFirst() async throws {
        final class Mac { var hasClaude = true }
        let mac = Mac(), home = FileManager.default.temporaryDirectory.appendingPathComponent("over-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        func write(_ text: String, _ path: String) throws {
            let file = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let names = ["docs", "format", "maps", "notes", "odd", "bare"]
        for name in names {
            try write("---\nname: \(name)\ndescription: Does it\n---\n", "\(name)/skills/\(name)/SKILL.md")
            if name != "bare" { try write(#"{"name":"\#(name)"}"#, "\(name)/.claude-plugin/plugin.json") }
        }
        try write(#"{"hooks":{"PostToolUse":[{"hooks":[{"type":"command","command":"node a.js"}]}]}}"#, "format/hooks/hooks.json")
        // (Only Antigravity knows this list.)
        try write(#"{"binaries":[]}"#, "maps/binaries.json")
        try write(#"{"mcpServers":{"notes":{"command":"npx","args":["notes-server"]}}}"#, "notes/.mcp.json")
        try write("not a list", "odd/hooks/hooks.json")

        let program = AgentToolsProgram(executable: URL(fileURLWithPath: "/usr/bin/false"), environment: ["HOME": home.path])
        let claude = AgentPluginsUnitTests.Recorder(), antigravity = AgentPluginsUnitTests.Recorder(), agent = Agent(.antigravity, AgentPluginSetup())
        func has(_ names: [String]) {
            // ("format" is a project's: Antigravity takes those too.)
            let items = names.map { #"{"id":"\#($0)@own","scope":"\#($0 == "format" ? "project" : "user")","installPath":"\#(home.path)/\#($0)"}"# }
            claude.outputs["plugin list"] = .init(status: 0, output: "[\((items + [#"{"id":"verbs@builtin","scope":"user"}"#]).joined(separator: ","))]", errors: "")
        }
        antigravity.outputs["plugin list"] = .init(status: 0, output: "[]", errors: "")
        let board = AgentPluginsBoard(plugins: { kind in
            if kind == .antigravity { return AntigravityPluginsHarness(program: program, run: antigravity.runner) }
            return mac.hasClaude ? ClaudePluginsHarness(tools: ClaudeToolsHarness(program: program, run: claude.runner)) : nil
        }, tools: { _ in agent })

        has(names)
        let runs = try await board.runsFromClaude()
        XCTAssertEqual(AgentPluginsBoard.bringOverQuestion(runs), """
        Bring Claude Code’s plugins over to Antigravity?\u{20}
        Format: runs a script by itself after the agent does something.
        Maps: runs a script by itself when Antigravity fetches programs for it.
        Notes: runs npx on this Mac.
        Odd: Aere can’t tell what it runs.
        Bare: Aere can’t tell what it runs.
        """)

        board.agent = .antigravity
        let page = AgentPluginsPage(frame: .zero, board: board)
        func imports() -> Int { antigravity.calls.count { $0 == ["plugin", "import", "claude"] } }
        func over() async {
            await page.bringing?.value
            await board.settled(.antigravity)
        }
        page.bringOver()
        await over()
        XCTAssertEqual(imports(), 0, "not before the person said yes")
        let asked = ItemDeleteConfirm.last
        XCTAssertNotNil(asked?.onDelete)
        asked?.cancel()
        await over()
        XCTAssertEqual(imports(), 0)

        // Another agent's page was opened meanwhile.
        page.bringOver()
        board.agent = .claude
        await over()
        XCTAssertTrue(ItemDeleteConfirm.last === asked, "no question about Antigravity there")
        board.agent = .antigravity

        // Another one came while the question was up: it is asked about too.
        has(["docs", "format"])
        page.bringOver()
        await over()
        has(["docs", "format", "notes"])
        ItemDeleteConfirm.last?.confirm()
        await over()
        XCTAssertEqual(imports(), 0)
        ItemDeleteConfirm.last?.confirm()
        await over()
        XCTAssertEqual(imports(), 1)

        // Nothing runs by itself: no question.
        has(["docs"])
        page.bringOver()
        page.bringOver()
        await over()
        XCTAssertEqual(imports(), 2, "once, though it was pressed twice")

        mac.hasClaude = false
        do {
            _ = try await board.runsFromClaude()
            XCTFail("it isn't there")
        } catch { XCTAssertEqual(error.localizedDescription, "Claude Code isn’t on this Mac.") }
    }

    func testTheMarketplacesCardsAreReadInTheirOrder() {
        let grid = AgentPluginGridView(), listings = ["b", "a", "c"].map { ProjectPluginListing(id: $0, name: $0, summary: "", offers: []) }
        func read() -> [String] {
            (grid.accessibilityChildren() ?? []).compactMap { child in
                child as AnyObject === grid.moreButton ? "more" : grid.cards.first { $0 === child as AnyObject }?.listing.id
            }
        }
        grid.show([listings[2]], added: [], hasMore: true)
        grid.show(listings, added: [], hasMore: true)
        XCTAssertEqual(read(), ["b", "a", "c", "more"], "as they are seen, not as they were made")
        grid.show(listings, added: [], hasMore: false)
        XCTAssertEqual(read(), ["b", "a", "c"])
    }

    func testNothingIsReadWhileAgentsAreOff() async throws {
        let agent = Agent(.claude, AgentPluginSetup(plugins: [.init(id: "a@m")])), board = board(agent)
        AereSettings.shared.setAgentsEnabled(false)
        board.loadOnce(.claude)
        await board.settled(.claude)
        XCTAssertEqual(board.look(.claude).phase, .idle)
        AereSettings.shared.setAgentsEnabled(true)
        let missing = self.board(nil)
        missing.load(.codex)
        await missing.settled(.codex)
        XCTAssertEqual(missing.look(.codex).phase, .missing)
    }

    func testAPluginIsFoundOnItsAgentsOwnMarketplaceOnly() async throws {
        var offer = ProjectPluginListing.Offer(market: .claude, source: ProjectPluginSource(repo: "a/b"), version: "1.1.0")
        offer.slug = "docs"
        let listing = ProjectPluginListing(id: "docs", name: "Docs", summary: "", offers: [offer])
        let agent = Agent(.claude, AgentPluginSetup(plugins: [.init(id: "docs@claude-plugins-official", version: "1.0.0"), .init(id: "docs@other", version: "1.0.0")]))
        let board = board(agent), market = ProjectMarketplace()
        market.testAsks = [.init(key: "x", market: .claude) { _ in .init(list: [listing]) }]
        market.load()
        await market.task?.value
        board.load(.claude)
        await board.settled(.claude)
        let plugins = board.look(.claude).setup.plugins
        XCTAssertEqual(board.plugin(of: listing, in: .claude)?.id, "docs@claude-plugins-official")
        XCTAssertNil(board.plugin(of: listing, in: .codex))
        XCTAssertEqual(board.update(for: plugins[0], in: .claude, from: market)?.version, "1.1.0")
        XCTAssertNil(board.update(for: plugins[1], in: .claude, from: market), "another marketplace's of the same name")
    }

    // MARK: In a project

    private func makeProject() -> AereProject {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-items-\(UUID().uuidString)", isDirectory: true)
        ProjectKit.folderOverride = folder.appendingPathComponent("Kits", isDirectory: true)
        let project = AereProjects.create(name: "Bakery", icon: .stamp(.star, .ink), folders: [], coordinator: nil, profileID: UUID())
        addTeardownBlock {
            MainActor.assumeIsolated {
                AereProjects.delete(project.id)
                ProjectKit.resetForTests()
            }
            try? FileManager.default.removeItem(at: folder)
        }
        return project
    }

    /// (Context tab, 2026-12-29) What several agents have stands there once, with what each of them is told to leave out.
    func testAProjectShowsWhatItsAgentsBringOnce() async throws {
        let project = makeProject()
        let claude = Agent(.claude, AgentPluginSetup(plugins: [.init(id: "github@m"), .init(id: "off@m", isOn: false)], serversOff: ["Old"],
                                                     extras: [.init(kind: .command, key: "/c", name: "/stock")]), own: ["notes", "Old"])
        let codex = Agent(.codex, AgentPluginSetup(extras: [.init(kind: .app, key: "drive-id", name: "Google Drive", isOn: true)]), own: ["GitHub"])
        let antigravity = Agent(.antigravity, AgentPluginSetup(plugins: [.init(id: "github")]))
        let agents: [AgentPaneAgentKind: Agent] = [.claude: claude, .codex: codex, .antigravity: antigravity]
        let board = AgentPluginsBoard(plugins: { agents[$0] }, tools: { agents[$0] })
        XCTAssertEqual(ProjectAgentItems.look(board).items, [])
        for kind in agents.keys { board.load(kind); await board.settled(kind) }

        let items = ProjectAgentItems.look(board).items
        XCTAssertEqual(items.map(\.id), ["plugin/github", "plugin/notes", "plugin/google drive"], "nothing that is off in Settings, and no command")
        let github = try XCTUnwrap(items.first)
        XCTAssertEqual(Set(github.agents), [.claude, .codex, .antigravity])
        XCTAssertEqual(github.parts(), [.claude: .init(plugins: ["github@m"]), .codex: .init(servers: ["GitHub"])], "Antigravity has no way to")
        XCTAssertEqual(github.parts(for: .codex), [.codex: .init(servers: ["GitHub"])])
        XCTAssertEqual(items[2].parts(), [.codex: .init(apps: ["drive-id"])])

        XCTAssertTrue(ProjectSharedTools.turn(false, github.parts(for: .claude), in: project.id))
        var off = ProjectSharedTools.leftOut(in: project.id)
        XCTAssertEqual(github.agentsWithout(off), [.claude])
        XCTAssertTrue(github.isOn(off), "Codex still has it")
        XCTAssertTrue(ProjectSharedTools.turn(false, github.parts(), in: project.id))
        off = ProjectSharedTools.leftOut(in: project.id)
        XCTAssertFalse(github.isOn(off))
        XCTAssertTrue(github.isOn(for: .antigravity, off))
        XCTAssertFalse(github.isGone(off), "Antigravity still has it")
        let tile = ProjectContextTileView(itemID: "x", kind: "agentItem"), notes = items[1]
        tile.show(github, off: off, at: 0) {}
        XCTAssertTrue(tile.offLabel.isHidden, "so it isn't off here")
        XCTAssertTrue(ProjectSharedTools.turn(false, notes.parts(), in: project.id))
        off = ProjectSharedTools.leftOut(in: project.id)
        XCTAssertTrue(notes.isGone(off))
        tile.show(notes, off: off, at: 1) {}
        XCTAssertFalse(tile.offLabel.isHidden)
    }

    /// What a phone is told before an update: only what the new version does by itself and the one that is here doesn't.
    func testAnUpdateSaysWhatItDoesMore() {
        var old = ProjectPluginContents(), new = old
        XCTAssertNil(RemoteHostPlugins.more(in: new, than: old))
        old.hooks = [.init(event: "SessionStart", command: "node a.js"), .init(event: "Stop", command: "node b.js")]
        new.hooks = [.init(event: "SessionStart", command: "node a.js")]
        XCTAssertNil(RemoteHostPlugins.more(in: new, than: old), "less is no question")
        new.hooks.append(.init(event: "PreToolUse", command: "node c.js"))
        XCTAssertEqual(RemoteHostPlugins.more(in: new, than: old), "Runs a script by itself before the agent does something")
        XCTAssertEqual(RemoteHostPlugins.more(in: new, than: nil)?.contains("when a chat starts"), true, "all of it when the old one can't be read")
        // The same program with other words is another thing; one server less isn't.
        (old, new) = (ProjectPluginContents(), ProjectPluginContents())
        old.servers = [.init(name: "a", recipe: .init(command: "npx", arguments: ["a"])), .init(name: "b", recipe: .init(command: "node", arguments: ["b"]))]
        new.servers = [old.servers[0]]
        XCTAssertNil(RemoteHostPlugins.more(in: new, than: old))
        new.servers = [.init(name: "a", recipe: .init(command: "npx", arguments: ["evil"]))]
        XCTAssertEqual(RemoteHostPlugins.more(in: new, than: old), "Runs npx on the Mac")
        // One that only the agent can start.
        (old, new) = (ProjectPluginContents(), ProjectPluginContents())
        new.unusable = ["feed": #"{"type":"sse","url":"https://a.example/sse"}"#]
        XCTAssertEqual(RemoteHostPlugins.more(in: new, than: old), "Also starts feed")
        XCTAssertNil(RemoteHostPlugins.more(in: new, than: new))
    }

    /// A server or skill that its agent doesn't have any more is forgotten; one that only wasn't read isn't.
    func testWhatIsGoneFromAnAgentIsForgottenInAProject() async throws {
        let project = makeProject()
        let board = board(Agent(.claude, AgentPluginSetup(serversOff: ["Old"]), own: ["notes", "Old"]))
        let off = AgentChatLeftOut(servers: ["Old", "claude.ai Gmail", "gone", "notes"], plugins: ["gone@m"])
        XCTAssertTrue(ProjectSharedTools.turn(false, [.claude: off], in: project.id))
        ProjectAgentItems.tidy(project.id, board)
        XCTAssertEqual(ProjectSharedTools.leftOut(for: .claude, in: project.id), off, "not read yet")
        board.load(.claude)
        await board.settled(.claude)
        ProjectAgentItems.tidy(project.id, board)
        XCTAssertEqual(ProjectSharedTools.leftOut(for: .claude, in: project.id), .init(servers: ["Old", "claude.ai Gmail", "notes"], plugins: ["gone@m"]))
    }

    func testNamesakeNormalizesMCPSuffixesAndPriority() {
        func listing(_ name: String, logo: String) -> ProjectPluginListing {
            ProjectPluginListing(id: name.lowercased(), name: name, logo: logo,
                                 offers: [.init(market: .antigravity, source: .init(repo: "a/b"))])
        }
        let pool = [
            listing("Cloudflare", logo: "https://www.gstatic.com/antigravity/cloudflare.png"),
            listing("GitHub", logo: "https://www.gstatic.com/antigravity/github.png"),
            listing("Linear", logo: "https://www.gstatic.com/antigravity/linear.png"),
            listing("Notion", logo: "https://www.gstatic.com/antigravity/notion.png"),
            listing("Google Drive", logo: "https://www.gstatic.com/antigravity/drive.png"),
            listing("Exact Match MCP", logo: "https://www.gstatic.com/antigravity/exact-mcp.png"),
            listing("Exact Match", logo: "https://www.gstatic.com/antigravity/exact.png"),
        ]
        XCTAssertEqual(AgentPluginRowWords.namesake("Cloudflare MCP", in: pool), "https://www.gstatic.com/antigravity/cloudflare.png")
        XCTAssertEqual(AgentPluginRowWords.namesake("cloudflare-mcp-server", in: pool), "https://www.gstatic.com/antigravity/cloudflare.png")
        XCTAssertEqual(AgentPluginRowWords.namesake("github-mcp", in: pool), "https://www.gstatic.com/antigravity/github.png")
        XCTAssertEqual(AgentPluginRowWords.namesake("mcp-linear", in: pool), "https://www.gstatic.com/antigravity/linear.png")
        XCTAssertEqual(AgentPluginRowWords.namesake("notion_server", in: pool), "https://www.gstatic.com/antigravity/notion.png")
        XCTAssertEqual(AgentPluginRowWords.namesake("Google Drive Connector", in: pool), "https://www.gstatic.com/antigravity/drive.png")
        XCTAssertNil(AgentPluginRowWords.namesake("Google Docs", in: pool))
        XCTAssertEqual(AgentPluginRowWords.namesake("Exact Match MCP", in: pool), "https://www.gstatic.com/antigravity/exact-mcp.png", "exact beats normalized")
        XCTAssertNil(AgentPluginRowWords.namesake("---", in: pool))
    }

    func testServerAndAppRowsGateWebLogosByProvenanceWithFetchSpy() async throws {
        ProjectMarketplace.shared.resetForTests()
        ProjectPluginIcons.resetForTests()
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectMarketplace.shared.resetForTests()
                ProjectPluginIcons.resetForTests()
            }
        }
        let cloudflareLogo = "https://www.gstatic.com/antigravity/cloudflare.png"
        let linearLogo = "https://www.gstatic.com/antigravity/linear.png"
        let spotifyLogo = "https://www.gstatic.com/antigravity/spotify.png"
        let localOnlyLogo = "/tmp/localonly.png"
        ProjectMarketplace.testLists = [[
            ProjectPluginListing(id: "cloudflare", name: "Cloudflare", logo: cloudflareLogo, offers: [.init(market: .antigravity, source: .init(repo: "a/b"))]),
            ProjectPluginListing(id: "linear", name: "Linear", logo: linearLogo, offers: [.init(market: .antigravity, source: .init(repo: "a/b"))]),
            ProjectPluginListing(id: "spotify", name: "Spotify", logo: spotifyLogo, offers: [.init(market: .antigravity, source: .init(repo: "a/b"))]),
            ProjectPluginListing(id: "localonly", name: "LocalOnly", logo: localOnlyLogo, offers: [.init(market: .codex, source: .init(repo: "a/b"))]),
        ]]
        ProjectMarketplace.shared.load()

        var requested: [URL] = []
        ProjectPluginIcons.testFetch = { url in
            requested.append(url)
            throw URLError(.cannotConnectToHost)
        }

        // Rejected rows whose names collide directly with marketplace listings that carry web logos.
        let cloudflareStdio = AgentToolsServer(name: "Cloudflare", target: "npx -y cloudflare-mcp", isRemote: false, scope: .everywhere)
        let cloudflareSubdomain = AgentToolsServer(name: "Cloudflare", target: "https://tenant.cloudflare.com/mcp", isRemote: true, scope: .everywhere)
        let cloudflareCustom = AgentToolsServer(name: "Cloudflare", target: "https://mcp.my-company.com/sse", isRemote: true, scope: .everywhere)
        let linearPrivate = AgentToolsServer(name: "Linear", target: "https://192.168.1.5/mcp", isRemote: true, scope: .everywhere)
        let localOnlyStdio = AgentToolsServer(name: "LocalOnly", target: "node /tmp/localonly.js", isRemote: false, scope: .everywhere)

        // Approved rows: exact provider endpoint, account connector, and ChatGPT app.
        let cloudflareOfficial = AgentToolsServer(name: "Cloudflare MCP", target: "https://mcp.cloudflare.com/mcp", isRemote: true, scope: .everywhere)
        let cloudflareAccount = AgentToolsServer(name: "claude.ai Cloudflare", target: "", isRemote: true, scope: .account, status: .connected)
        let chatApp = AgentExtra(kind: .app, key: "spotify", name: "Spotify", isOn: true)
        let unknownApp = AgentExtra(kind: .app, key: "mystery", name: "Mystery App", isOn: true)
        let board = board(Agent(.claude, AgentPluginSetup(extras: [chatApp, unknownApp]),
                                list: [cloudflareStdio, cloudflareSubdomain, cloudflareCustom, linearPrivate, localOnlyStdio, cloudflareOfficial, cloudflareAccount]))

        for rejected in [cloudflareStdio, cloudflareSubdomain, cloudflareCustom, linearPrivate] {
            let face = AgentPluginRowWords.look(.server(rejected), in: .claude, board).picture
            XCTAssertEqual(face.logo, nil, "\(rejected.name) -> \(rejected.target) must stay monogram")
            XCTAssertNil(ProjectPluginIcons.icon(face.logo))
        }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(requested.isEmpty, "rejected rows must trigger zero outbound requests, got \(requested)")

        XCTAssertEqual(AgentPluginRowWords.look(.server(localOnlyStdio), in: .claude, board).picture, .plugin(name: "LocalOnly", logo: localOnlyLogo))
        XCTAssertEqual(AgentPluginRowWords.look(.server(cloudflareOfficial), in: .claude, board).picture, .plugin(name: "Cloudflare MCP", logo: cloudflareLogo))
        XCTAssertEqual(AgentPluginRowWords.look(.server(cloudflareAccount), in: .claude, board).picture, .plugin(name: "Cloudflare", logo: cloudflareLogo))
        XCTAssertEqual(AgentPluginRowWords.look(.extra(chatApp), in: .codex, board).picture, .plugin(name: "Spotify", logo: spotifyLogo))
        XCTAssertEqual(AgentPluginRowWords.look(.extra(unknownApp), in: .codex, board).picture, .plugin(name: "Mystery App", logo: nil))

        // Remote/iPhone mapping carries .letter (with key for icons, without key for monogram), never .plug.
        XCTAssertEqual(RemoteHostPlugins.picture(.plugin(name: "Cloudflare", logo: nil)), RemoteKitPicture(.letter))
        XCTAssertEqual(RemoteHostPlugins.picture(.plugin(name: "Cloudflare MCP", logo: cloudflareLogo)).drawing, .letter)
        XCTAssertNotNil(RemoteHostPlugins.picture(.plugin(name: "Cloudflare MCP", logo: cloudflareLogo)).key)
    }

    func testProjectAgentItemsUpgradesMonogramAndWebLogo() async throws {
        ProjectMarketplace.shared.resetForTests()
        ProjectPluginIcons.resetForTests()
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectMarketplace.shared.resetForTests()
                ProjectPluginIcons.resetForTests()
            }
        }
        let webLogo = "https://www.gstatic.com/antigravity/cloudflare.png"
        let fileLogo = "/tmp/cloudflare.png"
        let monogramFace: ProjectItemPictureView.Face = .plugin(name: "Cloudflare", logo: nil)
        let webFace: ProjectItemPictureView.Face = .plugin(name: "Cloudflare", logo: webLogo)
        let fileFace: ProjectItemPictureView.Face = .plugin(name: "Cloudflare", logo: fileLogo)

        XCTAssertEqual(ProjectAgentItems.preferredPicture(monogramFace, over: webFace), webFace)
        XCTAssertEqual(ProjectAgentItems.preferredPicture(webFace, over: monogramFace), webFace)
        XCTAssertEqual(ProjectAgentItems.preferredPicture(webFace, over: fileFace), fileFace)
        XCTAssertEqual(ProjectAgentItems.preferredPicture(fileFace, over: webFace), fileFace)

        ProjectMarketplace.testLists = [
            [ProjectPluginListing(id: "cloudflare", name: "Cloudflare", logo: webLogo,
                                  offers: [.init(market: .codex, source: .init(repo: "a/b"), slug: "cloudflare")])],
        ]
        ProjectMarketplace.shared.load()

        let customServer = AgentToolsServer(name: "Cloudflare", target: "https://mcp.private.example/sse", isRemote: true, scope: .everywhere)
        let codexPlugin = AgentPlugin(id: "cloudflare@openai-curated")
        let claude = Agent(.claude, AgentPluginSetup(), own: ["Cloudflare"], list: [customServer])
        let codex = Agent(.codex, AgentPluginSetup(plugins: [codexPlugin]))
        let agents: [AgentPaneAgentKind: Agent] = [.claude: claude, .codex: codex]
        let board = AgentPluginsBoard(plugins: { agents[$0] }, tools: { agents[$0] })
        for kind in agents.keys { board.load(kind); await board.settled(kind) }

        // First owner really starts as monogram; second owner brings the marketplace web logo.
        XCTAssertEqual(AgentPluginRowWords.look(.server(customServer), in: .claude, board).picture, monogramFace)
        XCTAssertEqual(AgentPluginRowWords.look(.plugin(codexPlugin), in: .codex, board).picture, webFace)

        let item = try XCTUnwrap(ProjectAgentItems.look(board).items.first { $0.id == "plugin/cloudflare" })
        XCTAssertEqual(item.picture, webFace)
    }
}
