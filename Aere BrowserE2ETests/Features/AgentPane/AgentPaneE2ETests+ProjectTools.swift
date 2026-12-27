@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Project tools, 2026-12-22) A project's own MCP servers: only its chats are given them, Aere's REAL helper starts them
/// (a program and a web address) with keys the agent never sees, one that can't start says so and stops nothing, and the
/// person adds, changes, turns off and removes them in the Context tab.
extension AgentPaneE2ETests {
    /// A small MCP server in `sh`: `say` answers with its key and with whether Aere's own key reached it.
    private static let serverScript = #"""
    #!/bin/sh
    while read -r line; do
      id=$(printf '%s' "$line" | sed -n 's/.*"id": *\([0-9][0-9]*\).*/\1/p')
      case "$line" in
        *'"initialize"'*) echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"tiny\",\"version\":\"1\"}}}" ;;
        *tools*list*) echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"tools\":[{\"name\":\"say\",\"inputSchema\":{\"type\":\"object\"}}]}}" ;;
        *tools*call*) echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"key=$TOKEN aere=${AERE_CLIENT_TOKEN:-none}${AERE_SOCKET:+socket} $1\"}]}}" ;;
      esac
    done
    """#

    private func toolsProject(_ name: String) throws -> (BrowserWindowController, NSWindow, Space, InMemoryProjectToolKeyStore) {
        let kits = FileManager.default.temporaryDirectory.appendingPathComponent("kits-\(UUID().uuidString)", isDirectory: true)
        let keys = InMemoryProjectToolKeyStore()
        ProjectKit.folderOverride = kits
        ProjectKit.keys = keys
        ProjectToolStarter.testEnvironment = ["PATH": "/usr/bin:/bin"]
        addTeardownBlock {
            MainActor.assumeIsolated { ProjectSpaces.resetForTests() }
            try? FileManager.default.removeItem(at: kits)
        }
        // (Never this Mac's own agents.)
        AgentToolsServices.testHarness = { _ in nil }
        addTeardownBlock { MainActor.assumeIsolated { AgentToolsServices.testHarness = nil } }
        paneUseProjectChatFolder()
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: nil, name: name)
        ProjectSides.set(.agents, for: space.id)
        return (controller, window, space, keys)
    }

    private func makeServer(_ scratch: AgentPaneScratch) throws -> String {
        let path = scratch.path("tiny server.sh")
        try Self.serverScript.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    private func text(_ reply: [String: Any]?) -> String { reply?.resultText ?? "no answer" }

    /// The line a tool that couldn't start answers `initialize` with.
    private func problem(_ reply: [String: Any]?) -> String? { (reply?["result"] as? [String: Any])?[ProjectToolLaunch.problemKey] as? String }

    func testAProjectsToolsStartThroughAeresHelperForItsOwnChatsOnly() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let rig = paneRig()
        let (controller, _, space, keys) = try toolsProject("Community")
        let server = try makeServer(scratch)
        let tool = ProjectTool(name: "Discord", target: "/bin/sh '\(server)' hi", keyNames: ["TOKEN"])
        let saved = await ProjectKit.save(tool, keys: ["TOKEN": "secret-token"], in: space.id)
        XCTAssertNil(saved)
        let broken = ProjectTool(name: "Calendar", target: "no-such-program-here --port 1")
        _ = await ProjectKit.save(broken, keys: [:], in: space.id)

        // The project's chat is given both, by Aere's helper, with no key of theirs in sight.
        let coordinator = try await paneCoordinator(controller, space.id)
        let client = try XCTUnwrap(rig.launcher.clients.last)
        let options = try XCTUnwrap(client.sessionOptions)
        XCTAssertEqual(options.projectServers.map(\.name), [tool.serverName, broken.serverName])
        XCTAssertEqual(options.projectServers.map(\.arguments), [["project-tool", tool.id.uuidString.lowercased()], ["project-tool", broken.id.uuidString.lowercased()]])
        XCTAssertTrue(options.projectServers.allSatisfy { $0.command == options.mcpServer.command && $0.environment == options.mcpServer.environment })
        XCTAssertFalse("\(options.projectServers)".contains("secret-token"))

        // The chat's agent "runs" as this process, and starts the helper as the chat was told.
        client.fakeProcessIdentifier = getpid()
        let sessionID = try XCTUnwrap(coordinator.openSessionID)
        let key = AgentPaneKeys.shared.issueKey(for: sessionID)
        AgentPaneKeys.shared.noteAgent(client, of: sessionID)
        func start(_ id: UUID, key chatKey: String?) throws -> BridgeMCPClient {
            BridgeMCPClient(helper: try startHelper(["project-tool", id.uuidString.lowercased()], scratch: scratch, key: chatKey))
        }
        let mcp = try start(tool.id, key: key)
        let hello = await mcp.initialize()
        XCTAssertNil(problem(hello), "\(String(describing: hello))")
        let said = await mcp.call("say")
        XCTAssertEqual(text(said), "key=secret-token aere=none hi", "the tool has its key and nothing of Aere's")
        mcp.helper.closeInput()
        let gone = await waitUntil(timeout: 10) { mcp.helper.exitCode != nil }
        XCTAssertTrue(gone, "it ends with its agent")

        // One that can't start is a server with no tools that says why; the row and the chat say it too.
        let bad = try start(broken.id, key: key)
        let why = problem(await bad.initialize())
        XCTAssertEqual(why, "Calendar couldn't start: There is no program called no-such-program-here on this Mac.")
        let listed = await bad.request("tools/list")
        XCTAssertEqual(((listed?["result"] as? [String: Any])?["tools"] as? [Any])?.count, 0)
        XCTAssertNotNil(ProjectKit.tool(broken.id, in: space.id)?.problem)
        func notices() -> [String] { coordinator.entries.compactMap { if case .notice(let text, _) = $0.kind { text } else { nil } } }
        XCTAssertEqual(notices().filter { $0.hasPrefix("Calendar couldn't start") }.count, 1, "\(notices())")
        _ = await (try start(broken.id, key: key)).initialize()
        XCTAssertEqual(notices().filter { $0.hasPrefix("Calendar couldn't start") }.count, 1, "said once in a chat")

        // Refused: turned off, not of this project, from outside the chat's agent, with no key.
        ProjectKit.setOn(false, tool.id, in: space.id)
        let off = problem(await (try start(tool.id, key: key)).initialize())
        XCTAssertEqual(off, "Discord is turned off in this project.")
        ProjectKit.setOn(true, tool.id, in: space.id)
        let foreign = problem(await (try start(UUID(), key: key)).initialize())
        XCTAssertEqual(foreign, "This tool isn't in the project any more.")
        let noKey = problem(await (try start(tool.id, key: nil)).initialize())
        XCTAssertNotNil(noKey)
        XCTAssertNil(AgentBridgeConsent.shared.shownCard, "a tool never asks for a way in")
        let other = try startHelper(["mcp"], scratch: scratch, key: key)
        client.fakeProcessIdentifier = other.process.processIdentifier
        let outside = problem(await (try start(tool.id, key: key)).initialize())
        XCTAssertEqual(outside, "This tool can only be started by its chat's agent.")
        client.fakeProcessIdentifier = nil
        let untold = problem(await (try start(tool.id, key: key)).initialize())
        XCTAssertEqual(untold, "This tool can only be started by its chat's agent.", "nor when Aere can't tell who asks")
        client.fakeProcessIdentifier = getpid()

        // Removed: its key is gone, and a chat that still has it is refused.
        XCTAssertNotNil(ProjectKit.remove(tool.id, in: space.id))
        _ = await ProjectKit.takeKeys(of: tool.id, in: space.id)
        XCTAssertEqual(keys.count, 0)
        let removed = problem(await (try start(tool.id, key: key)).initialize())
        XCTAssertEqual(removed, "This tool isn't in the project any more.")
    }

    func testAChatOutsideTheProjectNeverHearsOfItsTools() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let kits = FileManager.default.temporaryDirectory.appendingPathComponent("kits-\(UUID().uuidString)", isDirectory: true)
        ProjectKit.folderOverride = kits
        addTeardownBlock {
            MainActor.assumeIsolated { ProjectKit.resetForTests() }
            try? FileManager.default.removeItem(at: kits)
        }
        let elsewhere = AereProjects.create(name: "Community", icon: .stamp(.star, .ink), folders: [], coordinator: nil, profileID: controller.currentSpace.profileID)
        addTeardownBlock { MainActor.assumeIsolated { AereProjects.delete(elsewhere.id) } }
        let saved = await ProjectKit.save(ProjectTool(name: "Discord", target: "npx -y mcp-discord"), keys: [:], in: elsewhere.id)
        XCTAssertNil(saved)
        let client = try await paneOpenChat(rig, in: controller, window: window)
        XCTAssertEqual(client.sessionOptions?.projectServers, [])
        XCTAssertEqual(client.sessionOptions?.allServers.count, 1, "Aere's own server only")
    }

    /// "Check" starts the tool as an agent would, with the real helper and a one-time key.
    func testCheckingAToolStartsItForRealAndSaysWhatItFound() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        ProjectToolStarter.testEnvironment = ["PATH": "/usr/bin:/bin"]
        addTeardownBlock { MainActor.assumeIsolated { ProjectKit.resetForTests() } }
        let server = try makeServer(scratch)

        let works = await ProjectToolStarter.check(ProjectTool(name: "Tiny", target: "sh \"\(server)\"", keyNames: ["TOKEN"]), keys: ["TOKEN": "secret-token"])
        XCTAssertEqual(works, .init(tools: ["say"]))
        let crash = scratch.path("crash.sh")
        try "echo \"Error: $TOKEN is not a token\" >&2; exit 1\n".write(toFile: crash, atomically: true, encoding: .utf8)
        let crashed = await ProjectToolStarter.check(ProjectTool(name: "Crash", target: "sh \(crash)", keyNames: ["TOKEN"]), keys: ["TOKEN": "secret-token"])
        XCTAssertEqual(crashed.problem, "It stopped right after it started: Error: ••• is not a token")
        let missing = await ProjectToolStarter.check(ProjectTool(name: "Missing", target: "no-such-program-here"), keys: [:])
        XCTAssertEqual(missing.problem, "There is no program called no-such-program-here on this Mac.")

        // A made-up one-time key opens nothing.
        let forged = BridgeMCPClient(helper: try startHelper(["project-tool", UUID().uuidString], scratch: scratch,
                                                             key: ProjectToolStarter.checkKeyPrefix + String(repeating: "0", count: 64)))
        let refused = problem(await forged.initialize())
        XCTAssertEqual(refused, "This key isn't valid here.")
    }

    /// A web address: the helper carries the agent's lines there with the tool's key in its header.
    func testAToolAtAWebAddressIsReachedWithItsKey() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        ProjectToolStarter.testEnvironment = ["PATH": "/usr/bin:/bin"]
        addTeardownBlock { MainActor.assumeIsolated { ProjectKit.resetForTests() } }
        fixtureServer.registerRoute("/tools/mcp") { request in
            func answer(_ object: [String: Any], headers: [String: String] = [:]) -> LocalHTTPFixtureServer.HTTPResponse {
                .init(contentType: "text/event-stream", headers: headers,
                      body: Data("event: message\ndata: ".utf8) + ((try? JSONSerialization.data(withJSONObject: object)) ?? Data()) + Data("\n\n".utf8))
            }
            let header = request.headers.first { $0.key.lowercased() == "authorization" }?.value
            guard header == "Bearer secret-token" else { return .init(statusCode: 401, statusText: "Unauthorized", body: Data("no".utf8)) }
            guard let message = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any], let id = message["id"] else {
                return .init(statusCode: 202, statusText: "Accepted", body: Data())
            }
            switch message["method"] as? String {
            case "initialize":
                return answer(["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": "2025-06-18", "capabilities": ["tools": [:] as [String: Any]],
                                                                       "serverInfo": ["name": "web", "version": "1"]] as [String: Any]], headers: ["Mcp-Session-Id": "s1"])
            case "tools/list":
                return answer(["jsonrpc": "2.0", "id": id, "result": ["tools": [["name": "look"], ["name": "write"]]]])
            default:
                return answer(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "No."] as [String: Any]])
            }
        }
        let tool = ProjectTool(name: "Site", target: fixtureURL("/tools/mcp").absoluteString, keyNames: ["Authorization"])
        let works = await ProjectToolStarter.check(tool, keys: ["Authorization": "Bearer secret-token"])
        XCTAssertEqual(works, .init(tools: ["look", "write"]))
        let wrong = await ProjectToolStarter.check(tool, keys: ["Authorization": "Bearer wrong-token"])
        XCTAssertEqual(wrong.problem?.contains("refused the key (401)"), true, "\(wrong)")
    }

    func testThePersonAddsChangesTurnsOffAndRemovesAToolInTheContextTab() async throws {
        let rig = paneRig()
        let (controller, window, space, keys) = try toolsProject("Community tools")
        ItemUndo.seconds = 60
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        _ = try await paneCoordinator(controller, space.id)
        let pane = try paneView(controller)
        pane.composer.insertText("half a message", replacementRange: pane.composer.selectedRange())
        controller.showProjectContext()
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let context = controller.projectDesk.threadsPanel.context
        XCTAssertEqual(context.noToolsLine, "No tools yet.")

        // + Add: what is missing is said in the card; a tool that doesn't work isn't added by the first press.
        press("aere.context.tools.add", in: window)
        press("aere.market.ownTool", in: window)
        XCTAssertTrue(controller.rootView.overlay?.card is ProjectAddToolCard, "a new one, or one of the agents' own")
        press("aere.addToolCard.new", in: window)
        let card = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectToolCard)
        press("aere.toolCard.save", in: window)
        XCTAssertEqual(card.status, .problem("Give it a name."))
        driver.typeText("Discord", into: card.nameBox.field)
        XCTAssertEqual(card.status, .idle, "typing clears it")
        driver.typeText("npx -y mcp-discord", into: card.targetBox.field)
        card.addKeyButton.performClick(nil)
        let row = try XCTUnwrap(card.keyRows.first)
        XCTAssertTrue(row.valueBox.field is NSSecureTextField, "a key shows as dots")
        XCTAssertTrue(row.valueBox.field.clipsToBounds, "a long key stays inside its box")
        driver.typeText("DISCORD_TOKEN", into: row.nameBox.field)
        press("aere.toolCard.save", in: window)
        XCTAssertEqual(card.status, .problem("Paste the key for DISCORD_TOKEN."))
        driver.typeText("wrong-token", into: row.valueBox.field)
        var checkedWith: [[String: String]] = []
        ProjectToolStarter.testCheck = { _, keys in
            checkedWith.append(keys)
            return keys["DISCORD_TOKEN"] == "secret-token" ? .init(tools: ["send_message", "read_messages"]) : .init(problem: "It stopped right after it started: bad token")
        }
        press("aere.toolCard.save", in: window)
        let failed = await waitUntil { if case .failed = card.status { true } else { false } }
        XCTAssertTrue(failed, "\(card.status)")
        XCTAssertEqual(card.saveButton.title, "Add Anyway")
        XCTAssertTrue(ProjectKit.tools(in: space.id).isEmpty)
        await paneSnapshot(window, "project-tools-card-light")
        await paneSnapshot(window, "project-tools-card-dark")

        driver.typeText("secret-token", into: row.valueBox.field)
        XCTAssertEqual(card.saveButton.title, "Add to Project", "another key is another try")
        press("aere.toolCard.save", in: window)
        let added = await waitUntil { controller.rootView.overlay == nil }
        XCTAssertTrue(added, "checked, added and closed")
        XCTAssertEqual(row.valueBox.field.stringValue, "", "the typed key doesn't stay in the field")
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let tool = try XCTUnwrap(ProjectKit.tools(in: space.id).first)
        XCTAssertEqual(tool.keyNames, ["DISCORD_TOKEN"])
        var stored = await keys.keys(of: tool.id, project: space.id)
        XCTAssertEqual(stored, ["DISCORD_TOKEN": "secret-token"])
        XCTAssertEqual(context.toolRows.map(\.item.line), ["2 tools · this project only"])
        XCTAssertEqual(context.toolRows.map(\.item.detail), ["Runs npx · key in your Keychain"])
        XCTAssertNil(context.noToolsLine)
        // The project's box had started before the tool was there, and nothing was sent in it: it starts again with the
        // tool, and what is typed stays.
        func boxIsGiven(_ names: [String]) async -> Bool {
            await waitUntil { rig.launcher.clients.last?.sessionOptions?.projectServers.map(\.name) == names
                && controller.agentPaneController.chat?.phase == .ready }
        }
        let given = await boxIsGiven([tool.serverName])
        XCTAssertTrue(given, "\(String(describing: rig.launcher.clients.last?.sessionOptions?.projectServers))")
        XCTAssertEqual(try paneView(controller).composer.string, "half a message")
        await paneSnapshot(window, "project-tools-row-light")
        await paneSnapshot(window, "project-tools-row-dark")

        // Edit…: the key isn't shown; another name keeps it.
        var menu = try rightClickMenu(on: context.toolRows[0])
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.delete]), [], "\(menu.items.map(\.title))")
        try press("aere.context.tools.0.edit", in: menu)
        let edit = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectToolCard)
        XCTAssertEqual(edit.keyRows.map(\.nameBox.field.stringValue), ["DISCORD_TOKEN"])
        XCTAssertEqual(edit.keyRows[0].valueBox.field.stringValue, "")
        driver.typeText("Our Discord", into: edit.nameBox.field)
        press("aere.toolCard.save", in: window)
        let changed = await waitUntil { controller.rootView.overlay == nil }
        XCTAssertTrue(changed, "\(edit.status)")
        XCTAssertEqual(checkedWith.last, ["DISCORD_TOKEN": "secret-token"], "checked with the saved key")
        XCTAssertEqual(ProjectKit.tools(in: space.id).map(\.name), ["Our Discord"])

        // Off and on.
        controller.refreshProjectDesk()
        menu = try rightClickMenu(on: context.toolRows[0])
        try press("aere.context.tools.0.switch", in: menu)
        XCTAssertEqual(ProjectKit.tools(in: space.id).map(\.isOn), [false])
        XCTAssertEqual(context.toolRows[0].item.line, "Off · chats don’t load it")
        let taken = await boxIsGiven([])
        XCTAssertTrue(taken, "a new chat doesn't load one that is off")
        menu = try rightClickMenu(on: context.toolRows[0])
        XCTAssertNotNil(menu.items.first { $0.title == "Turn On" })
        try press("aere.context.tools.0.switch", in: menu)
        XCTAssertEqual(ProjectKit.tools(in: space.id).map(\.isOn), [true])

        // ⌫ removes it with its key; Undo gives both back.
        window.layoutIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(context.toolRows[0]))
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        XCTAssertTrue(ProjectKit.tools(in: space.id).isEmpty)
        let noKey = await waitUntil { keys.count == 0 }
        XCTAssertTrue(noKey, "its key left the Keychain")
        XCTAssertEqual(controller.undoToasts.last?.message, "Removed Our Discord from the project")
        controller.undoToasts.last?.onUndo?()
        XCTAssertEqual(ProjectKit.tools(in: space.id).map(\.name), ["Our Discord"])
        let keyBack = await waitUntil { keys.count == 1 }
        XCTAssertTrue(keyBack)
        stored = await keys.keys(of: tool.id, project: space.id)
        XCTAssertEqual(stored, ["DISCORD_TOKEN": "secret-token"])
    }
}
