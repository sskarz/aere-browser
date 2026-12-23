@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Project tools, part 3, 2026-12-22) The agents' own MCP servers seen from a project: what each agent's settings say, which can
/// move, turning one off here, and that moving never loses one: it is always in the project or in the agents' settings.
@MainActor
final class ProjectSharedToolsUnitTests: AereUnitTestCase {
    private var root: URL!
    private var keys: InMemoryProjectToolKeyStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shared-unit-\(UUID().uuidString)", isDirectory: true)
        root = folder
        keys = InMemoryProjectToolKeyStore()
        ProjectKit.folderOverride = folder.appendingPathComponent("Kits", isDirectory: true)
        ProjectKit.keys = keys
        ProjectToolStarter.testCheck = { _, _ in .init(tools: ["one", "two"]) }
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectKit.resetForTests()
                AgentToolsServices.testHarness = nil
            }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func makeProject() -> UUID {
        let made = AereProjects.create(name: "Community", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]), folders: [],
                                       coordinator: nil, profileID: UUID())
        addTeardownBlock { MainActor.assumeIsolated { if AereProjects.project(made.id) != nil { AereProjects.delete(made.id) } } }
        return made.id
    }

    private func own(_ name: String, _ command: [String] = ["npx", "-y", "mcp-discord"], url: String? = nil, keys: [String: String] = [:],
                     isOn: Bool = true) -> AgentToolsOwnServer {
        var own = AgentToolsOwnServer(server: AgentToolsServer(name: name, target: "", isRemote: url != nil, scope: .everywhere), isOn: isOn)
        own.command = url == nil ? command : []
        own.url = url
        own.keys = keys
        own.server.target = own.line
        return own
    }

    /// Agents with settings of their own, in memory.
    private func useAgents(_ settings: [AgentPaneAgentKind: [AgentToolsOwnServer]]) -> [AgentPaneAgentKind: OwnToolsAgent] {
        let agents = Dictionary(uniqueKeysWithValues: settings.map { ($0.key, OwnToolsAgent(kind: $0.key, servers: $0.value)) })
        AgentToolsServices.testHarness = { agents[$0] }
        return agents
    }

    private func reason(_ work: () async throws -> Void) async -> String? {
        do { try await work() } catch { return error.localizedDescription }
        return nil
    }

    // MARK: What each agent's settings say

    private func write(_ text: String, _ path: String) throws {
        let file = root.appendingPathComponent("Home/" + path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func harness(_ kind: AgentPaneAgentKind, _ recorder: AgentToolsUnitTests.Recorder) throws -> any AgentToolsHarness {
        let program = AgentToolsProgram(executable: URL(fileURLWithPath: "/usr/bin/false"), environment: ["HOME": root.appendingPathComponent("Home").path])
        return try XCTUnwrap(AgentToolsServices.makeHarness(kind, program: program, runner: recorder.runner))
    }

    /// (Play-test) With all four agents the line is longer than the row: it wraps, nothing is cut off.
    @MainActor func testTheAgentsOfAMovableToolAreNeverCutOff() {
        func row(_ kinds: [AgentPaneAgentKind]) -> ProjectMovableToolRowView {
            let server = AgentToolsOwnServer(server: AgentToolsServer(name: "thimble", target: "", isRemote: false, scope: .everywhere))
            let row = ProjectMovableToolRowView(ProjectSharedTool(name: "thimble", owners: kinds.map { .init(kind: $0, server: server) }),
                                                index: 0, target: NSObject(), action: Selector(("move")))
            row.frame = NSRect(x: 0, y: 0, width: 400, height: row.height(width: 400))
            row.layoutSubtreeIfNeeded()
            return row
        }
        let one = row([.claude]), all = row([.claude, .codex, .opencode, .antigravity])
        XCTAssertEqual(one.lineLabel.frame.height, 15)
        XCTAssertGreaterThan(all.frame.height, one.frame.height)
        let needed = all.lineLabel.sizeThatFits(NSSize(width: all.lineLabel.frame.width, height: 1_000))
        XCTAssertGreaterThanOrEqual(all.lineLabel.frame.height, needed.height)
        XCTAssertLessThanOrEqual(all.lineLabel.frame.maxX, all.moveButton.frame.minX)
        XCTAssertLessThanOrEqual(all.lineLabel.frame.maxY, all.bounds.maxY)
    }

    func testEachAgentsOwnServersAreReadWithoutStartingThem() async throws {
        let recorder = AgentToolsUnitTests.Recorder()
        try write(#"""
        {"mcpServers": {
          "discord": {"type": "stdio", "command": "npx", "args": ["-y", "mcp-discord"], "env": {"DISCORD_TOKEN": "secret-token"}},
          "site": {"type": "http", "url": "https://example.com/mcp", "headers": {"Authorization": "Bearer secret-token"}},
          "old": {"type": "sse", "url": "https://example.com/sse"},
          "expands": {"command": "npx", "env": {"TOKEN": "${MY_TOKEN}"}},
          "helper": {"type": "http", "url": "https://example.com/mcp", "headersHelper": "/bin/print-token"}
        }, "projects": {"/x": {"mcpServers": {"only-there": {"command": "x"}}}}}
        """#, ".claude.json")
        let claude = try await harness(.claude, recorder).ownServers()
        XCTAssertEqual(claude.map(\.name), ["discord", "expands", "helper", "old", "site"])
        XCTAssertEqual(claude[0].command, ["npx", "-y", "mcp-discord"])
        XCTAssertEqual(claude[0].keys, ["DISCORD_TOKEN": "secret-token"])
        XCTAssertNil(claude[0].obstacle)
        XCTAssertFalse("\(claude)".contains("secret-token"), "a key is never printed")
        XCTAssertEqual(claude[1].obstacle, "Claude Code fills in part of it (like ${TOKEN}) when it starts.")
        XCTAssertEqual(claude[2].obstacle, "It has a setting (headersHelper) that only Claude Code understands.")
        XCTAssertEqual(claude[3].obstacle, "It connects in a way (sse) that Aere’s own tools can’t.")
        XCTAssertEqual(claude[4].line, "https://example.com/mcp")
        XCTAssertEqual(claude[4].keys, ["Authorization": "Bearer secret-token"])
        XCTAssertNil(claude[4].obstacle)

        try write(#"{"mcpServers": {"files": {"command": "/x/my server", "args": ["a b"], "env": {}}, "web": {"serverUrl": "https://example.com/mcp"}, "off": {"command": "x", "disabled": true}}}"#,
                  ".gemini/config/mcp_config.json")
        let antigravity = try await harness(.antigravity, recorder).ownServers()
        XCTAssertEqual(antigravity.map(\.name), ["files", "off", "web"])
        XCTAssertEqual(antigravity[0].line, "'/x/my server' 'a b'", "as a terminal needs it typed")
        XCTAssertEqual(antigravity.map(\.isOn), [true, false, true])
        XCTAssertEqual(antigravity[2].url, "https://example.com/mcp")
        XCTAssertEqual(antigravity.compactMap(\.obstacle), [])

        try write(#"""
        { // mine
          "mcp": {"servers": {
            "notes": {"type": "local", "command": ["node", "notes.js"], "environment": {"KEY": "k"}},
            "off": {"type": "local", "command": ["x"], "disabled": true},
            "slow": {"type": "remote", "url": "https://example.com/mcp", "timeout": 9}
          }}
        }
        """#, ".config/opencode/opencode.jsonc")
        let openCode = try await harness(.opencode, recorder).ownServers()
        XCTAssertEqual(openCode.map(\.name), ["notes", "off", "slow"])
        XCTAssertEqual(openCode[0].command, ["node", "notes.js"])
        XCTAssertEqual(openCode[0].keys, ["KEY": "k"])
        XCTAssertNil(openCode[0].obstacle)
        XCTAssertNotNil(openCode[0].server.sourceFile, "so it can be taken out there")
        XCTAssertFalse(openCode[1].isOn)
        XCTAssertEqual(openCode[2].obstacle, "It has a setting (timeout) that only OpenCode understands.")
        XCTAssertTrue(recorder.calls.isEmpty, "only their files are read")
    }

    func testCodexsOwnServersAreReadWithTheSettingsOnlyItUnderstands() async throws {
        let recorder = AgentToolsUnitTests.Recorder()
        recorder.outputs["mcp list"] = AgentToolsRunResult(status: 0, output: """
        [
          {"name": "web", "enabled": true, "transport": {"type": "streamable_http", "url": "https://example.com/mcp", "bearer_token_env_var": "TOKEN"}},
          {"name": "discord", "enabled": true, "transport": {"type": "stdio", "command": "npx", "args": ["-y", "mcp-discord"], "env": {"DISCORD_TOKEN": "secret-token"}, "env_vars": [], "cwd": null}},
          {"name": "slow", "enabled": true, "transport": {"type": "stdio", "command": "x", "args": []}},
          {"name": "inline", "enabled": true, "transport": {"type": "stdio", "command": "x", "args": []}},
          {"name": "off", "enabled": false, "transport": {"type": "stdio", "command": "x", "args": []}}
        ]
        """, errors: "")
        try write("""
        [mcp_servers.discord]
        command = "npx"
        args = ["-y", "mcp-discord"]
        [mcp_servers.discord.env]
        DISCORD_TOKEN = "secret-token"
        [mcp_servers.web]
        url = "https://example.com/mcp"
        bearer_token_env_var = "TOKEN"
        [mcp_servers.slow]
        command = "x"
        startup_timeout_sec = 60
        [mcp_servers.off]
        command = "x"
        enabled = false
        [mcp_servers]
        inline = { command = "x", cwd = "/y" }
        """, ".codex/config.toml")
        let codex = try await harness(.codex, recorder).ownServers()
        XCTAssertEqual(codex.map(\.name), ["discord", "inline", "off", "slow", "web"])
        XCTAssertNil(codex[0].obstacle, codex[0].obstacle ?? "")
        XCTAssertEqual(codex[0].keys, ["DISCORD_TOKEN": "secret-token"])
        XCTAssertNotNil(codex[1].obstacle, "what a one-line entry holds isn't read")
        XCTAssertEqual(codex.map(\.isOn), [true, true, false, true, true])
        XCTAssertEqual(codex[3].obstacle, "It has a setting (startup_timeout_sec) that only Codex understands.")
        XCTAssertEqual(codex[4].obstacle, "It has a setting (bearer_token_env_var) that only Codex understands.")
        XCTAssertEqual(recorder.calls.map(\.args), [["mcp", "list", "--json"]])

        recorder.outputs["mcp list"] = AgentToolsRunResult(status: 1, output: "", errors: "Error: bad config")
        let failed = await reason { _ = try await self.harness(.codex, recorder).ownServers() }
        XCTAssertEqual(failed, "Codex couldn't list its servers: Error: bad config.")
    }

    /// The order each agent's own command wants (tried with Claude Code 2.1.x, Codex 0.179, Antigravity 1.5.32, OpenCode 2.6.1).
    func testEachAgentIsGivenKeysTheWayItsOwnCommandTakesThem() throws {
        let recorder = AgentToolsUnitTests.Recorder()
        func words(_ kind: AgentPaneAgentKind, _ target: String, _ keys: [String: String]) throws -> [String] {
            try harness(kind, recorder).addCommand(AgentToolsDraft(name: "t", commandOrURL: target, scope: .everywhere, keys: keys), project: nil).arguments
        }
        let line = "npx -y 'my server'", site = "https://example.com/mcp", env = ["B": "2", "A": "1 x"], header = ["Authorization": "Bearer x"]
        XCTAssertEqual(try words(.claude, line, env), ["mcp", "add", "--scope", "user", "t", "-e", "A=1 x", "-e", "B=2", "--", "npx", "-y", "my server"])
        XCTAssertEqual(try words(.claude, site, header), ["mcp", "add", "--scope", "user", "--transport", "http", "t", site, "--header", "Authorization: Bearer x"])
        XCTAssertEqual(try words(.codex, line, env), ["mcp", "add", "t", "--env", "A=1 x", "--env", "B=2", "--", "npx", "-y", "my server"])
        XCTAssertEqual(try words(.antigravity, line, env), ["mcp", "add", "--env", "A=1 x", "--env", "B=2", "t", "--", "npx", "-y", "my server"])
        XCTAssertEqual(try words(.antigravity, site, header), ["mcp", "add", "--header", "Authorization: Bearer x", "t", site])
        XCTAssertEqual(try words(.opencode, line, env), ["mcp", "add", "--global", "t", "--env", "A=1 x", "--env", "B=2", "--", "npx", "-y", "my server"])
        XCTAssertEqual(try words(.opencode, site, header), ["mcp", "add", "--global", "--url", site, "--header", "Authorization=Bearer x", "t"])
    }

    // MARK: The list and its switches

    func testAgentsThatHaveTheSameOneShareARow() async {
        let agents = useAgents([
            .claude: [own("GitHub", keys: ["TOKEN": "a"]), own("aere"), own("notes")],
            .codex: [own("GitHub", keys: ["TOKEN": "a"]), own("off", isOn: false)],
            .opencode: [own("GitHub", keys: ["TOKEN": "b"])],
            .antigravity: [],
        ])
        agents[.antigravity]?.listFails = true
        let found = await ProjectSharedTools.find()
        XCTAssertEqual(found.tools.map(\.name), ["GitHub", "GitHub", "notes"], "not Aere's own, nor one that is off anyway")
        XCTAssertEqual(found.tools.map(\.agents), [[.claude, .codex], [.opencode], [.claude]], "another key is another server")
        XCTAssertEqual(found.unread, [.antigravity])
        XCTAssertEqual(ProjectSharedTools.names([.claude, .codex, .opencode]), "Claude Code, Codex and OpenCode")
    }

    func testOneIsTurnedOffForAProjectAndNowhereElse() async throws {
        let project = makeProject(), other = makeProject()
        let agents = useAgents([.claude: [own("GitHub"), own("notes")], .codex: [own("GitHub")], .antigravity: [own("GitHub")]])
        let found = await ProjectSharedTools.find().tools
        let tool = try XCTUnwrap(found.first)
        XCTAssertEqual(tool.agents, [.claude, .codex, .antigravity])
        XCTAssertTrue(ProjectSharedTools.isOn(tool, off: ProjectSharedTools.off(in: project)))

        XCTAssertTrue(ProjectSharedTools.turn(false, tool, in: project))
        XCTAssertFalse(ProjectSharedTools.isOn(tool, off: ProjectSharedTools.off(in: project)))
        XCTAssertEqual(ProjectSharedTools.off(for: .claude, in: project), ["GitHub"])
        XCTAssertEqual(ProjectSharedTools.off(for: .codex, in: project), ["GitHub"])
        XCTAssertEqual(ProjectSharedTools.off(for: .antigravity, in: project), [], "it can't leave one out")
        XCTAssertEqual(ProjectSharedTools.off(for: .claude, in: other), [])
        XCTAssertEqual(agents[.claude]?.servers.map(\.name), ["GitHub", "notes"], "the agent's settings stay")

        XCTAssertTrue(ProjectSharedTools.turn(true, tool, in: project))
        XCTAssertEqual(ProjectSharedTools.off(in: project), [:])
    }

    func testAnAgentThatGetsItLaterStillLoadsItAndTheRowSaysSo() async throws {
        let project = makeProject()
        let agents = useAgents([.claude: [own("GitHub")], .codex: []])
        var tools = await ProjectSharedTools.find().tools
        XCTAssertTrue(ProjectSharedTools.turn(false, tools[0], in: project))
        agents[.codex]?.servers = [own("GitHub")]
        tools = await ProjectSharedTools.find().tools
        let off = ProjectSharedTools.off(in: project)
        XCTAssertTrue(ProjectSharedTools.isOn(tools[0], off: off), "Codex has it")
        XCTAssertEqual(ProjectSharedTools.agentsWithout(tools[0], off: off), [.claude])
    }

    /// Another server that is given the name later isn't off without the person knowing.
    func testANameItsAgentDoesntHaveAnyMoreIsForgotten() async throws {
        let project = makeProject()
        let agents = useAgents([.claude: [own("GitHub"), own("notes")], .codex: [own("GitHub")]])
        for tool in await ProjectSharedTools.find().tools { XCTAssertTrue(ProjectSharedTools.turn(false, tool, in: project)) }
        agents[.claude]?.servers = [own("notes", isOn: false)]
        agents[.codex]?.listFails = true
        ProjectSharedTools.tidy(await ProjectSharedTools.find(), in: project)
        XCTAssertEqual(ProjectSharedTools.off(in: project), ["claude": ["notes"], "codex": ["GitHub"]],
                       "one that is only off there, and one in settings that couldn't be read, stay")
    }

    // MARK: Moving

    func testMovingTakesItFromTheAgentsAndMovingBackReturnsIt() async throws {
        let project = makeProject(), secret = ["DISCORD_TOKEN": "secret-token"]
        let agents = useAgents([.claude: [own("discord", keys: secret), own("notes")], .codex: [own("discord", keys: secret)]])
        let found = await ProjectSharedTools.find().tools
        let tool = try XCTUnwrap(found.first)
        let (moved, left) = try await ProjectSharedTools.move(tool, to: project)
        XCTAssertEqual(left, [])
        XCTAssertEqual(moved.target, "npx -y mcp-discord")
        XCTAssertEqual(moved.toolCount, 2)
        XCTAssertEqual(moved.origin, .init(name: "discord", agents: [.claude, .codex]))
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [moved.id])
        var stored = await keys.keys(of: moved.id, project: project)
        XCTAssertEqual(stored, secret)
        XCTAssertEqual(agents[.claude]?.servers.map(\.name), ["notes"])
        XCTAssertEqual(agents[.codex]?.servers.map(\.name), [])

        let back = try await ProjectSharedTools.moveBack(moved.id, from: project)
        XCTAssertEqual(back.id, moved.id)
        XCTAssertEqual(ProjectKit.tools(in: project), [])
        stored = await keys.keys(of: moved.id, project: project)
        XCTAssertEqual(stored ?? [:], [:], "its key leaves the Keychain")
        XCTAssertEqual(agents[.codex]?.servers, [own("discord", keys: secret)])
        XCTAssertEqual(agents[.claude]?.servers.map(\.name), ["notes", "discord"])
    }

    func testNothingMovesWhenItDoesntWorkFromHereOrCantBeTakenOut() async throws {
        let project = makeProject()
        var broken = own("special")
        broken.obstacle = "It has a setting (cwd) that only Codex understands."
        let agents = useAgents([.claude: [own("discord", keys: ["T": "k"])], .codex: [broken]])
        let tools = await ProjectSharedTools.find().tools
        let special = await reason { _ = try await ProjectSharedTools.move(tools[1], to: project) }
        XCTAssertEqual(special, broken.obstacle)

        ProjectToolStarter.testCheck = { _, _ in .init(problem: "It stopped right after it started.") }
        let stopped = await reason { _ = try await ProjectSharedTools.move(tools[0], to: project) }
        XCTAssertEqual(stopped, "It didn’t start from here, so it stays where it is: It stopped right after it started.")

        // Changed in Terminal while it was tried.
        ProjectToolStarter.testCheck = { _, _ in
            agents[.claude]?.servers[0].keys["T"] = "another"
            return .init(tools: [])
        }
        let changed = await reason { _ = try await ProjectSharedTools.move(tools[0], to: project) }
        XCTAssertEqual(changed, "Its settings changed just now. Try again.")

        ProjectToolStarter.testCheck = { _, _ in .init(tools: []) }
        agents[.claude]?.removeFails = true
        let now = await ProjectSharedTools.find().tools
        let stuck = await reason { _ = try await ProjectSharedTools.move(now[0], to: project) }
        XCTAssertEqual(stuck, "Claude Code won't let it go.")
        XCTAssertEqual(ProjectKit.tools(in: project), [], "not in both places")
        XCTAssertEqual(keys.count, 0)
        XCTAssertEqual(agents[.claude]?.servers.count, 1)
    }

    /// One agent keeps it: the project has it, and it goes back only to the agents it left.
    func testAnAgentThatKeepsItIsNamed() async throws {
        let project = makeProject()
        let agents = useAgents([.claude: [own("discord")], .codex: [own("discord")]])
        agents[.codex]?.removeFails = true
        let found = await ProjectSharedTools.find().tools
        let tool = try XCTUnwrap(found.first)
        let (moved, left) = try await ProjectSharedTools.move(tool, to: project)
        XCTAssertEqual(left, ["Codex won't let it go."])
        XCTAssertEqual(moved.origin?.agents, [.claude])
        _ = try await ProjectSharedTools.moveBack(moved.id, from: project)
        XCTAssertEqual(agents[.claude]?.servers.map(\.name), ["discord"])
        XCTAssertEqual(agents[.codex]?.servers.count, 1)
    }

    /// What the agent's settings say counts, not how its command ended.
    func testACommandThatWorkedButSaidItDidntLosesNothing() async throws {
        let project = makeProject(), secret = ["T": "secret-token"]
        let agents = useAgents([.claude: [own("discord", keys: secret)]])
        agents[.claude]?.failsAfterwards = true
        let tools = await ProjectSharedTools.find().tools
        XCTAssertTrue(ProjectSharedTools.turn(false, tools[0], in: project))
        let (moved, left) = try await ProjectSharedTools.move(tools[0], to: project)
        XCTAssertEqual(left, [])
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [moved.id])
        XCTAssertEqual(keys.count, 1)
        XCTAssertEqual(ProjectSharedTools.off(in: project), [:], "off here meant this one")

        _ = try await ProjectSharedTools.moveBack(moved.id, from: project)
        XCTAssertEqual(agents[.claude]?.servers, [own("discord", keys: secret)])
        XCTAssertEqual(ProjectKit.tools(in: project), [])

        // Its settings can't be read afterwards: the project keeps it, and says so.
        let agent = try XCTUnwrap(agents[.claude])
        agent.during = { agent.listFails = true }
        let (kept, unsure) = try await ProjectSharedTools.move(tools[0], to: project)
        XCTAssertEqual(unsure, ["Aere can’t tell whether Claude Code still has it."])
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [kept.id])
        XCTAssertEqual(kept.origin?.agents, [.claude])
    }

    func testAProjectDeletedWhileItMovesGivesItBack() async throws {
        let project = makeProject(), secret = ["T": "secret-token"]
        let agents = useAgents([.claude: [own("discord", keys: secret)], .codex: [own("discord", keys: secret)]])
        agents[.claude]?.during = { AereProjects.delete(project) }
        let tools = await ProjectSharedTools.find().tools
        let why = await reason { _ = try await ProjectSharedTools.move(tools[0], to: project) }
        XCTAssertEqual(why, "It was removed from the project meanwhile, so it is back with Claude Code and Codex.")
        XCTAssertEqual(agents[.claude]?.servers, [own("discord", keys: secret)])
        XCTAssertEqual(agents[.codex]?.servers.count, 1)
    }

    func testOnlyOneMovesAtATime() async throws {
        let project = makeProject()
        let agents = useAgents([.claude: [own("discord"), own("notes", ["notes"])]])
        let tools = await ProjectSharedTools.find().tools
        var second: String?
        let tried = expectation(description: "the second one was refused")
        agents[.claude]?.during = {
            Task { @MainActor in
                second = await self.reason { _ = try await ProjectSharedTools.move(tools[1], to: project) }
                tried.fulfill()
            }
        }
        agents[.claude]?.waits = tried
        let (moved, _) = try await ProjectSharedTools.move(tools[0], to: project)
        XCTAssertEqual(second, "Another tool is moving right now. Try again in a moment.")
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [moved.id])
    }

    /// Settings that can't be read aren't empty ones: some agents would replace a server of the same name.
    func testSettingsThatCantBeReadAreSaid() async throws {
        let recorder = AgentToolsUnitTests.Recorder()
        for (kind, file) in [(AgentPaneAgentKind.claude, ".claude.json"), (.antigravity, ".gemini/config/mcp_config.json"), (.opencode, ".config/opencode/opencode.json")] {
            let none = try await harness(kind, recorder).ownServers()
            XCTAssertEqual(none, [], "no file yet")
            try write("{ \"mcpServers\": ", file)
            let why = await reason { _ = try await self.harness(kind, recorder).ownServers() }
            XCTAssertEqual(why, "Aere can't read \(URL(fileURLWithPath: file).lastPathComponent): it isn't valid JSON.")
        }
        recorder.outputs["mcp list"] = AgentToolsRunResult(status: 0, output: "No servers.", errors: "")
        let codex = await reason { _ = try await self.harness(.codex, recorder).ownServers() }
        XCTAssertEqual(codex, "Aere can't read Codex's list of servers.")
    }

    func testMovingBackIsAllOrNothing() async throws {
        let project = makeProject()
        let agents = useAgents([.claude: [own("discord")], .codex: [own("discord")]])
        let found = await ProjectSharedTools.find().tools
        let tool = try XCTUnwrap(found.first)
        let (moved, _) = try await ProjectSharedTools.move(tool, to: project)

        // Another one took its name meanwhile: it is never replaced.
        agents[.codex]?.servers = [own("discord", ["other"])]
        let taken = await reason { _ = try await ProjectSharedTools.moveBack(moved.id, from: project) }
        XCTAssertEqual(taken, "Codex already has another discord.")
        XCTAssertEqual(agents[.claude]?.servers, [])

        // The second agent refuses: the first one is as it was, and the project still has it.
        agents[.codex]?.servers = []
        agents[.codex]?.addFails = true
        let refused = await reason { _ = try await ProjectSharedTools.moveBack(moved.id, from: project) }
        XCTAssertEqual(refused, "Codex won't take it.")
        XCTAssertEqual(agents[.claude]?.servers, [])
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [moved.id])

        // It wrote something else before it failed, and repeats the key: that goes too, and the key isn't shown.
        agents[.codex]?.addFails = false
        agents[.codex]?.failsAfterwards = true
        agents[.codex]?.garbles = true
        let withKey = ProjectTool(name: "keyed", target: "~/bin/run", keyNames: ["T"])
        var keyed = withKey
        keyed.origin = .init(name: "keyed", agents: [.claude, .codex])
        let saved = await ProjectKit.save(keyed, keys: ["T": "secret-token"], in: project)
        XCTAssertNil(saved)
        let garbled = await reason { _ = try await ProjectSharedTools.moveBack(keyed.id, from: project) }
        XCTAssertEqual(garbled, "Codex took too long: --env T=•••")
        XCTAssertEqual(agents[.claude]?.servers, [])
        XCTAssertEqual(agents[.codex]?.servers, [])
        agents[.codex]?.garbles = false
        _ = try await ProjectSharedTools.moveBack(keyed.id, from: project)
        XCTAssertEqual(agents[.claude]?.servers.map(\.command), [[NSHomeDirectory() + "/bin/run"]], "an agent takes ~/ as it is written")

        // Gone from this Mac.
        AgentToolsServices.testHarness = { $0 == .claude ? agents[.claude] : nil }
        let missing = await reason { _ = try await ProjectSharedTools.moveBack(moved.id, from: project) }
        XCTAssertEqual(missing, "Codex isn’t on this Mac any more.")
    }
}

/// An agent with MCP servers of its own, in memory.
@MainActor
final class OwnToolsAgent: AgentToolsHarness {
    nonisolated let kind: AgentPaneAgentKind
    nonisolated var programName: String { kind.rawValue }
    var servers: [AgentToolsOwnServer]
    var listFails = false
    var addFails = false
    var removeFails = false
    /// Its command does its work, then ends as if it hadn't (it ran out of time, say).
    var failsAfterwards = false
    /// Runs while its command does.
    var during: (() -> Void)?
    /// Its command isn't done before this.
    var waits: XCTestExpectation?
    /// It saves something else than it was given.
    var garbles = false
    private var name: String { AereAgent(kind: kind).displayName }

    init(kind: AgentPaneAgentKind, servers: [AgentToolsOwnServer]) {
        self.kind = kind
        self.servers = servers
    }

    nonisolated func addScopes(project: URL?) -> [AgentToolsScope] { [.everywhere] }
    @MainActor func servers(project: URL?) async throws -> [AgentToolsServer] { servers.map(\.server) }

    @MainActor func ownServers() async throws -> [AgentToolsOwnServer] {
        if listFails { throw AgentToolsFailure("\(name) can't be read.") }
        return servers
    }

    nonisolated func addCommand(_ draft: AgentToolsDraft, project: URL?) -> AgentToolsCommand { AgentToolsCommand(arguments: ["mcp", "add"], folder: nil) }

    @MainActor func add(_ draft: AgentToolsDraft, project: URL?) async throws {
        if addFails { throw AgentToolsFailure("\(name) won't take it.") }
        var own = AgentToolsOwnServer(server: AgentToolsServer(name: draft.name, target: draft.commandOrURL, isRemote: draft.isURL, scope: draft.scope))
        own.command = draft.isURL ? [] : draft.words
        own.url = draft.isURL ? draft.commandOrURL : nil
        own.keys = garbles ? [:] : draft.keys
        servers.append(own)
        if failsAfterwards { throw AgentToolsFailure("\(name) took too long: --env T=\(draft.keys["T"] ?? "")") }
    }

    @MainActor func remove(_ server: AgentToolsServer, project: URL?) async throws {
        if removeFails { throw AgentToolsFailure("\(name) won't let it go.") }
        during?()
        if let waits { await XCTWaiter().fulfillment(of: [waits], timeout: 5) }
        servers.removeAll { $0.name == server.name }
        if failsAfterwards { throw AgentToolsFailure("\(name) took too long.") }
    }

    nonisolated func signInCommand(_ server: AgentToolsServer, project: URL?) -> AgentToolsCommand? { nil }
    @MainActor func signIn(_ server: AgentToolsServer, project: URL?) async throws {}
    nonisolated func signInHelp(_ server: AgentToolsServer) -> String { "" }
}
