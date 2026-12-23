@testable import Aere_Browser
import AereAgentKit
import Foundation
import os
import XCTest

/// (Project tools, 2026-12-22) The rules a project's own tools keep: what may be typed, what agents are told, where the keys
/// go, what a card says, and that nothing outlives the tool or its project.
@MainActor
final class ProjectToolsUnitTests: AereUnitTestCase {
    private var root: URL!
    private var keys: InMemoryProjectToolKeyStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tools-unit-\(UUID().uuidString)", isDirectory: true)
        root = folder
        keys = InMemoryProjectToolKeyStore()
        ProjectKit.folderOverride = folder
        ProjectKit.keys = keys
        addTeardownBlock {
            MainActor.assumeIsolated { ProjectKit.resetForTests() }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func makeProject() -> UUID {
        let made = AereProjects.create(name: "Community", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]), folders: [],
                                       coordinator: nil, profileID: UUID())
        addTeardownBlock { MainActor.assumeIsolated { if AereProjects.project(made.id) != nil { AereProjects.delete(made.id) } } }
        return made.id
    }

    private func discord(_ keyNames: [String] = ["DISCORD_TOKEN"]) -> ProjectTool {
        ProjectTool(id: UUID(uuidString: "3F9A0000-0000-4000-8000-000000000001")!, name: "Discord", target: "npx -y mcp-discord", keyNames: keyNames)
    }

    // MARK: What agents are told

    func testServerNamesAreSafeStableAndNeverAeresOwn() {
        XCTAssertEqual(discord().serverName, "discord_3f9a")
        for (name, slug) in [("Google Calendar", "google-calendar"), ("  Café №1! ", "cafe-1"), ("日本", "tool"), ("a__b", "a-b"),
                             ("An unusually long name for one", "an-unusually-long-na"), ("aere", "my-aere"), ("Aere_5bf1d3d7", "my-aere-5bf1d3d7")] {
            XCTAssertEqual(ProjectTool.slug(name), slug, name)
        }
    }

    func testAChatGetsOneHelperPerToolThatIsOnAndNoKeys() async throws {
        let project = makeProject(), aere = AgentChatMCPServer(name: "aere", command: "/A/aere", arguments: ["mcp"], environment: ["AERE_AGENT_KEY": "chat"])
        XCTAssertEqual(ProjectToolStarter.servers(for: nil, beside: aere), [], "a chat outside a project gets none")
        XCTAssertEqual(ProjectToolStarter.servers(for: project, beside: aere), [])
        let tool = discord()
        var off = ProjectTool(name: "Calendar", target: "https://calendar.example.com/mcp")
        off.isOn = false
        let saved = await ProjectKit.save(tool, keys: ["DISCORD_TOKEN": "secret-token"], in: project)
        XCTAssertNil(saved)
        let savedOff = await ProjectKit.save(off, keys: [:], in: project)
        XCTAssertNil(savedOff)

        let servers = ProjectToolStarter.servers(for: project, beside: aere)
        XCTAssertEqual(servers, [AgentChatMCPServer(name: "discord_3f9a", command: "/A/aere", arguments: ["project-tool", tool.id.uuidString.lowercased()],
                                                    environment: ["AERE_AGENT_KEY": "chat"])])
        XCTAssertEqual(ProjectToolStarter.servers(for: makeProject(), beside: aere), [], "another project never hears of it")

        var options = AgentChatSessionOptions(mcpServer: aere)
        XCTAssertEqual(options.allServers, [aere])
        options.projectServers = servers
        XCTAssertEqual(options.allServers.map(\.name), ["aere", "discord_3f9a"])
    }

    // MARK: What may be typed

    func testTheCardSaysWhatIsWrong() {
        func problem(_ name: String = "Discord", _ target: String = "npx -y mcp-discord", _ keys: [(String, String?)] = [],
                     others: [ProjectTool] = [], saved: Set<String> = []) -> String? {
            ProjectToolDraft(name: name, target: target, keys: keys.map { .init(name: $0.0, value: $0.1) }).problem(others: others, savedKeys: saved)
        }
        XCTAssertNil(problem())
        XCTAssertNil(problem("Discord", "npx -y mcp-discord", [("DISCORD_TOKEN", "abc"), ("", "")]), "an empty row is nothing")
        XCTAssertNil(problem("Site", "https://example.com/mcp", [("Authorization", "Bearer abc")]))
        XCTAssertNil(problem("Site", "http://localhost:8000/mcp", [("X-Key", "abc")]), "this Mac needs no certificate")
        XCTAssertNil(problem("Discord", "~/bin/server --port 1"))
        XCTAssertNil(problem("Discord", "npx x", [("TOKEN", nil)], saved: ["TOKEN"]))
        XCTAssertEqual(problem("  "), "Give it a name.")
        XCTAssertEqual(problem("discord", others: [discord()]), "This project already has a tool called discord.")
        XCTAssertEqual(problem("Discord", " "), "Type the command it runs, or its web address.")
        XCTAssertEqual(problem("Discord", "./server"), "Type the program's whole path, starting with / or ~/.")
        XCTAssertEqual(problem("Discord", "npx a\nrm b"), "Type the command on one line.")
        XCTAssertEqual(problem("Site", "http://example.com/mcp"), "Use an address that starts with https.")
        XCTAssertEqual(problem("Discord", "npx x", [("TOKEN", nil)]), "Paste the key for TOKEN.")
        XCTAssertEqual(problem("Discord", "npx x", [("TOKEN", "")]), "Paste the key for TOKEN.")
        XCTAssertEqual(problem("Discord", "npx x", [("", "abc")]), "Type each key's name, like DISCORD_TOKEN.")
        XCTAssertEqual(problem("Discord", "npx x", [("A", "1"), ("a", "2")]), "a is there twice.")
        XCTAssertNotNil(problem("Discord", "npx x", [("MY KEY", "1")]))
        XCTAssertNotNil(problem("Discord", "npx x", [("TOKEN", "line\nbreak")]))
        for name in ["PATH", "HOME", "DYLD_INSERT_LIBRARIES", "AERE_AGENT_KEY"] {
            XCTAssertEqual(problem("Discord", "npx x", [(name, "1")]), "“\(name)” can't be set here.")
        }
        XCTAssertEqual(problem("Site", "https://example.com", [("Host", "1")]), "“Host” can't be set here.")
        XCTAssertNotNil(problem("Many", others: (0..<ProjectToolDraft.maxTools).map { ProjectTool(name: "T\($0)", target: "x") }))
    }

    func testAWebToolIsAtHTTPSOrNearby() throws {
        for (address, may) in [("https://example.com", true), ("http://example.com", false), ("http://127.0.0.1:3000", true), ("http://[::1]:3000", true),
                               ("http://mini.local/mcp", true), ("http://192.168.1.4", true), ("http://172.20.0.1", true), ("http://172.40.0.1", false),
                               ("http://10.0.0.1.example.com", false), ("http://localhost.example.com", false), ("http://fd.example.com", false)] {
            XCTAssertEqual(ProjectToolLaunch.mayReach(try XCTUnwrap(URL(string: address))), may, address)
        }
    }

    func testWhatIsStartedKeepsItsShapeAndNeverPrintsAKey() throws {
        let program = try XCTUnwrap(discord().launch(keys: ["DISCORD_TOKEN": "secret-token", "OTHER": "dropped"], searchPath: "/opt/bin:/usr/bin"))
        XCTAssertEqual(program, .program(command: "npx", arguments: ["-y", "mcp-discord"], environment: ["DISCORD_TOKEN": "secret-token"], searchPath: "/opt/bin:/usr/bin"))
        let web = try XCTUnwrap(ProjectTool(name: "Site", target: "https://example.com/mcp", keyNames: ["Authorization"]).launch(keys: ["Authorization": "secret-token"], searchPath: nil))
        for launch in [program, web] {
            let wire = try JSONSerialization.data(withJSONObject: launch.object)
            let back = try XCTUnwrap(try JSONSerialization.jsonObject(with: wire) as? [String: Any])
            XCTAssertEqual(ProjectToolLaunch(object: back), launch)
            XCTAssertFalse("\(launch)".contains("secret-token"), "\(launch)")
        }
        XCTAssertNil(ProjectToolLaunch(object: ["url": "file:///etc/passwd"]))
        XCTAssertNil(ProjectToolLaunch(object: [:]))
        XCTAssertEqual(ProjectToolLaunch.program("sh", searchPath: "relative:/nowhere:/bin"), "/bin/sh")
        XCTAssertNil(ProjectToolLaunch.program("./sh", searchPath: "/bin"), "a path that depends on the folder never runs")
        XCTAssertNil(ProjectToolLaunch.program("bin/sh", searchPath: "/"))
        XCTAssertNil(ProjectToolLaunch.program("/bin", searchPath: nil), "a folder isn't a program")
    }

    // MARK: Keeping them

    func testToolsAreKeptWithTheirKeysOutOfTheFile() async throws {
        let project = makeProject(), tool = discord()
        let saved = await ProjectKit.save(tool, keys: ["DISCORD_TOKEN": "secret-token"], in: project)
        XCTAssertNil(saved)
        let file = ProjectKit.folder(for: project).appendingPathComponent("tools.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("DISCORD_TOKEN"), text)
        XCTAssertFalse(text.contains("secret-token"), "the key is in the Keychain only")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        // Read again as after a relaunch.
        ProjectKit.folderOverride = root
        XCTAssertEqual(ProjectKit.tools(in: project), [tool])

        // Changed: the kept key stays, a key that was taken out goes, the place in the list stays.
        let second = await ProjectKit.save(ProjectTool(name: "Second", target: "second"), keys: [:], in: project)
        XCTAssertNil(second)
        var edited = tool
        edited.name = "Our Discord"
        edited.keyNames = ["DISCORD_TOKEN", "GUILD"]
        let kept = await ProjectKit.save(edited, keys: ["GUILD": "7"], in: project)
        XCTAssertNil(kept)
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.name), ["Our Discord", "Second"])
        var stored = await keys.keys(of: tool.id, project: project)
        XCTAssertEqual(stored, ["DISCORD_TOKEN": "secret-token", "GUILD": "7"])
        edited.keyNames = ["GUILD"]
        let fewer = await ProjectKit.save(edited, keys: [:], in: project)
        XCTAssertNil(fewer)
        stored = await keys.keys(of: tool.id, project: project)
        XCTAssertEqual(stored, ["GUILD": "7"])

        // A locked Keychain changes nothing.
        keys.fails.withLock { $0 = true }
        var locked = edited
        locked.name = "Locked"
        let refused = await ProjectKit.save(locked, keys: [:], in: project)
        XCTAssertEqual(refused, ProjectKit.keyFailure)
        XCTAssertEqual(ProjectKit.tools(in: project).first?.name, "Our Discord")
    }

    func testRemovingTakesTheKeysAndUndoGivesThemBack() async throws {
        let project = makeProject(), tool = discord()
        _ = await ProjectKit.save(tool, keys: ["DISCORD_TOKEN": "secret-token"], in: project)
        _ = await ProjectKit.save(ProjectTool(name: "Second", target: "second"), keys: [:], in: project)
        let removed = try XCTUnwrap(ProjectKit.remove(tool.id, in: project))
        let taken = await ProjectKit.takeKeys(of: tool.id, in: project)
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.name), ["Second"])
        XCTAssertEqual(keys.count, 0, "nothing is left in the Keychain")
        XCTAssertTrue(ProjectKit.putBack(removed, in: project))
        await ProjectKit.giveBackKeys(taken, of: tool.id, in: project)
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.name), ["Discord", "Second"])
        let stored = await keys.keys(of: tool.id, project: project)
        XCTAssertEqual(stored, ["DISCORD_TOKEN": "secret-token"])
        XCTAssertFalse(ProjectKit.putBack(removed, in: project), "never twice")

        // The project goes: so do its tools, their file and their keys.
        AereProjects.delete(project)
        XCTAssertEqual(ProjectKit.tools(in: project), [])
        let folder = ProjectKit.folder(for: project), store = try XCTUnwrap(keys)
        let gone = await waitUntil { store.count == 0 && !FileManager.default.fileExists(atPath: folder.path) }
        XCTAssertTrue(gone)
        let late = await ProjectKit.save(tool, keys: [:], in: project)
        XCTAssertNotNil(late, "a card left open can't bring it back")
        XCTAssertEqual(keys.count, 0)
    }

    func testNothingIsLostToALockedKeychainAndADeletionIsFinishedAtTheNextLaunch() async throws {
        let project = makeProject(), tool = discord()
        _ = await ProjectKit.save(tool, keys: ["DISCORD_TOKEN": "secret-token"], in: project)
        keys.fails.withLock { $0 = true }
        XCTAssertNotNil(ProjectKit.remove(tool.id, in: project))
        let taken = await ProjectKit.takeKeys(of: tool.id, in: project)
        XCTAssertEqual(taken, .init())
        XCTAssertEqual(keys.count, 1, "a key that couldn't be read for Undo isn't thrown away")
        keys.fails.withLock { $0 = false }

        // Aere quit before the Keychain was asked: the folder still says it was deleted.
        let folder = ProjectKit.folder(for: project)
        try FileManager.default.moveItem(at: folder, to: folder.appendingPathExtension("deleted"))
        await ProjectKit.finishForgetting()
        XCTAssertEqual(keys.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testAProblemGoesAwayOnlyWhenAStartProvesIt() async {
        let project = makeProject(), tool = discord([])
        _ = await ProjectKit.save(tool, keys: [:], in: project)
        ProjectKit.note(count: 14, problem: nil, of: tool.id, in: project)
        ProjectKit.note(count: nil, problem: "It stopped right after it started.", of: tool.id, in: project)
        ProjectKit.noteStart(of: tool.id, in: project)
        XCTAssertNotNil(ProjectKit.tool(tool.id, in: project)?.problem, "only a check can see that one is over")
        ProjectKit.note(count: nil, problem: "Its key TOKEN is missing.", startsClearIt: true, of: tool.id, in: project)
        ProjectKit.noteStart(of: tool.id, in: project)
        XCTAssertNil(ProjectKit.tool(tool.id, in: project)?.problem)
        XCTAssertEqual(ProjectKit.tool(tool.id, in: project)?.toolCount, 14)
    }

    // MARK: Words

    func testRowsSayWhatTheToolIsAndWhetherItWorks() {
        var tool = discord()
        XCTAssertEqual(ProjectContextView.ToolItem(tool).line, "This project only")
        XCTAssertEqual(ProjectContextView.ToolItem(tool).detail, "Runs npx · key in your Keychain")
        tool.toolCount = 1
        XCTAssertEqual(ProjectContextView.ToolItem(tool).line, "1 tool · this project only")
        tool.problem = "There is no program called npx on this Mac."
        XCTAssertEqual(ProjectContextView.ToolItem(tool).line, "Couldn’t start: There is no program called npx on this Mac.")
        XCTAssertTrue(ProjectContextView.ToolItem(tool).hasProblem)
        tool.isOn = false
        XCTAssertEqual(ProjectContextView.ToolItem(tool).line, "Off · chats don’t load it")
        XCTAssertFalse(ProjectContextView.ToolItem(tool).hasProblem)
        XCTAssertEqual(ProjectContextView.ToolItem(ProjectTool(name: "Site", target: "https://example.com/mcp?key=1", keyNames: ["A", "B"])).detail,
                       "example.com · 2 keys in your Keychain")
    }

    func testEveryAgentsCallToAProjectToolReadsInWords() {
        let tools = [discord()]
        func words(_ title: String, kind: String = "other", detail: String? = nil) -> String? {
            ProjectToolNames.words(for: AgentChatToolCall(id: "1", title: title, kind: kind, status: .pending, detail: detail), among: tools)
        }
        for title in ["mcp__discord_3f9a__send_message", "discord_3f9a.send_message", "discord_3f9a_send_message", "discord_3f9a/send-message"] {
            XCTAssertEqual(words(title), "Discord: send message", title)
        }
        XCTAssertEqual(words("MCP Tool send_message", detail: #"{"ServerName":"discord_3f9a","ToolName":"send_message","Arguments":{"text":"hi"}}"#), "Discord: send message")
        XCTAssertNil(words("MCP Tool send_message", detail: #"{"ServerName":"discord","ToolName":"send_message"}"#), "the person's own global server")
        XCTAssertNil(words("discord_3f9a_send; rm -rf ~", kind: "other"), "anything more is shown as it came")
        XCTAssertNil(words("discord_3f9a_send", kind: "execute"), "a command is a command")
        XCTAssertNil(words("mcp__discord__send_message"))
    }

    func testACheckSaysWhatWentWrongWithoutTheKey() {
        let errors = "npm notice new version\nError: 401 Unauthorized for secret-token\n    at main (index.js:3)\n"
        XCTAssertEqual(ProjectToolCheck.problem(AgentChatError.closed, errors: errors, secrets: ["secret-token"], timeout: 9),
                       "It stopped right after it started: Error: 401 Unauthorized for •••")
        XCTAssertEqual(ProjectToolCheck.problem(AgentChatError.closed, errors: "", secrets: [], timeout: 9), "It stopped right after it started.")
        XCTAssertEqual(ProjectToolCheck.problem(AgentChatError.timedOut("initialize"), errors: "", secrets: [], timeout: 9), "It didn't answer within 9 seconds.")
        XCTAssertEqual(ProjectToolCheck.line("bad Bearer abcdef-1", secrets: ["Bearer abcdef-1"]), "bad •••")
        XCTAssertEqual(ProjectToolCheck.line("used abcdef-1", secrets: ["Bearer abcdef-1"]), "used •••", "the key without its scheme")
    }

    /// Against a real program that speaks just enough MCP.
    func testACheckListsEveryPageOfToolsAndStopsAProgramThatHangs() async throws {
        func check(_ script: String, timeout: TimeInterval = 20) async -> ProjectToolStarter.Checked {
            let launch = AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                                         environment: ["PATH": "/usr/bin:/bin"], workingDirectory: FileManager.default.temporaryDirectory)
            return await ProjectToolCheck.run(launch, secrets: ["secret-token"], timeout: timeout)
        }
        let hello = #"read a; echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-11-25"}}'; read b; read c; "#
        let pages = await check(hello + #"echo '{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"send"},{"name":"read"}],"nextCursor":"n"}}'; read d; case "$d" in *cursor*) echo '{"jsonrpc":"2.0","id":3,"result":{"tools":[{"name":"last"}]}}';; esac; read e"#)
        XCTAssertEqual(pages, .init(tools: ["send", "read", "last"]))
        let none = await check(hello + #"echo '{"jsonrpc":"2.0","id":2,"result":{"tools":[]}}'; read d"#)
        XCTAssertEqual(none.problem, "It started, but it has no tools.")
        let said = await check(#"read a; echo '{"jsonrpc":"2.0","id":1,"result":{"aereProblem":"example.com refused secret-token"}}'; read b"#)
        XCTAssertEqual(said, .init(problem: "example.com refused •••"))
        let crash = await check(#"echo "Error: secret-token is wrong" >&2; exit 1"#)
        XCTAssertEqual(crash.problem, "It stopped right after it started: Error: ••• is wrong")
        let silent = await check("exec sleep 60", timeout: 0.5)
        XCTAssertTrue(silent.problem?.hasPrefix("It didn't answer within") == true, "\(silent)")

        // The card was closed: the program stops at once.
        let mark = root.path + ".started"
        addTeardownBlock { try? FileManager.default.removeItem(atPath: mark) }
        let task = Task { await check("touch '\(mark)'; exec sleep 60", timeout: 60) }
        let isRunning = await waitUntil { FileManager.default.fileExists(atPath: mark) }
        XCTAssertTrue(isRunning)
        let begun = Date()
        task.cancel()
        _ = await task.value
        XCTAssertLessThan(Date().timeIntervalSince(begun), 15)
    }

    func testServerSentEventsComeOutWholeHoweverTheyAreCut() {
        let stream = ": hello\r\nevent: message\r\ndata: {\"a\":\r\ndata: 1}\r\n\r\ndata:{\"b\":2}\n\nid: 3\n\ndata: cut"
        for size in [1, 2, 7, 1000] {
            var parser = ServerSentEventParser(), events: [String] = []
            let bytes = Data(stream.utf8)
            for start in stride(from: 0, to: bytes.count, by: size) {
                events += parser.add(bytes[start..<min(start + size, bytes.count)]).map { String(decoding: $0, as: UTF8.self) }
            }
            XCTAssertEqual(events, ["{\"a\":\n1}", "{\"b\":2}"], "\(size) bytes at a time")
        }
    }
}
