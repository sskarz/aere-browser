@testable import Aere_Browser
import AereAgentKit
import AppKit
import Darwin
import Foundation
import XCTest

/// (M18 Phase 5, acp-client QA) Secrets and keys under attack: nothing secret in a child's argv or in a printed launch,
/// chat keys through revocation, closed sessions, second helpers, Agents turned off in the middle of a chat.
/// Lessons #1720–#1729 (docs/features/m18-agent-pane.md).
extension AgentPaneE2ETests {
    /// `ps -o command= -p <pid>`: what any program of this user can read about that process.
    func visibleCommandLine(of pid: pid_t) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-o", "command=", "-p", String(pid)]
        let pipe = Pipe()
        process.standardOutput = pipe
        try? process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    func testQAKeyReachesTheChildOnlyThroughItsEnvironment() async throws {
        let scratch = try makeScratch()
        let secret = "gemini-QA-secret-\(UUID().uuidString.lowercased())"
        setenv("OPENAI_API_KEY", "leaked-from-the-app-environment", 1)
        setenv("ANTHROPIC_API_KEY", "leaked-from-the-app-environment", 1)
        addTeardownBlock { unsetenv("OPENAI_API_KEY"); unsetenv("ANTHROPIC_API_KEY") }
        let plan = AgentPaneLauncher.Plan(kind: .antigravity, protocolKind: .acp, executable: URL(fileURLWithPath: "/usr/bin/python3"),
                                          arguments: [try hostileScript.path, "--acp", "--pidfile", scratch.path("k.pid")],
                                          keyVariable: "GEMINI_API_KEY", loginPath: "/usr/bin:/bin")
        let launch = try AgentPaneLauncher.launch(plan: plan, credential: secret, workingDirectory: scratch.folder)
        XCTAssertFalse("\(launch)".contains(secret), "a printed launch shows names, never values")
        XCTAssertFalse(String(reflecting: launch).contains(secret))
        XCTAssertTrue("\(launch)".contains("GEMINI_API_KEY"))
        XCTAssertFalse(launch.arguments.joined(separator: " ").contains(secret))

        let client = ACPClient(launch: launch)
        let log = AgentChatLog(client)
        _ = try await client.start()
        _ = try await client.newSession(AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]), projectFolder: nil))
        let pid = try XCTUnwrap(scratch.pid("k.pid"))
        let ps = visibleCommandLine(of: pid)
        XCTAssertFalse(ps.isEmpty, "ps saw the agent")
        XCTAssertFalse(ps.contains(secret), "`ps` shows no key: \(ps)")
        try await ask(client, "secret")
        let reported = await waitUntil { log.text.contains("argv=") }
        XCTAssertTrue(reported, log.text)
        XCTAssertFalse(log.text.contains(secret), "the agent's own argv holds no key")
        XCTAssertTrue(log.text.contains("GEMINI_API_KEY"), "the delivered key is in its environment: \(log.text)")
        XCTAssertFalse(log.text.contains("OPENAI_API_KEY"), "the app's own variables never reach the agent: \(log.text)")
        XCTAssertFalse(log.text.contains("ANTHROPIC_API_KEY"), log.text)
        XCTAssertFalse(log.failures.contains { $0.contains(secret) })
        await client.close()
    }

    func testQAMCPEntryAndHelperNeverShowTheChatKey() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let session = try await openPaneSession()
        let server = try AgentPaneLauncher.shared.mcpServer(for: session.id)
        let key = try XCTUnwrap(server.environment[AgentClientTokens.environmentName])
        let options = AgentChatSessionOptions(mcpServer: server, projectFolder: nil)
        for text in ["\(server)", String(describing: options), String(reflecting: server), server.description] {
            XCTAssertFalse(text.contains(key), "the chat key is not printable: \(text)")
        }
        XCTAssertFalse(server.arguments.joined(separator: " ").contains(key), "never in the helper's arguments")
        let helper = try startHelper(["mcp"], scratch: scratch, key: key)
        let client = BridgeMCPClient(helper: helper)
        _ = await client.initialize()
        let command = visibleCommandLine(of: helper.process.processIdentifier)
        XCTAssertFalse(command.isEmpty)
        XCTAssertFalse(command.contains(key), "`ps` doesn't show the helper's key: \(command)")
        AgentServices.shared.sessions?.closeSession(session.id)
    }

    func testQAHundredsOfRevokedKeysStayRefusedAndLiveOnesAreNotConfusedWithThem() throws {
        let keys = AgentPaneKeys.shared
        keys.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneKeys.shared.resetForTests() } }
        var issued: [String] = []
        for _ in 0..<500 {
            let session = AgentSessionID.make()
            issued.append(keys.issueKey(for: session))
            keys.revokeKey(for: session)
        }
        XCTAssertEqual(keys.liveKeyCount, 0)
        XCTAssertTrue(keys.isRevoked(issued[0]), "the oldest of 500 revoked keys is still refused by name")
        XCTAssertTrue(issued.allSatisfy { keys.isRevoked($0) && keys.session(forKey: $0) == nil })
        let live = AgentSessionID.make()
        let key = keys.issueKey(for: live)
        XCTAssertEqual(keys.session(forKey: key), live)
        XCTAssertFalse(keys.isRevoked(key))
        // Shapes that are not keys at all.
        for bad in [nil, "", "aere_", "aere_short", "AERE_" + String(repeating: "a", count: 30), "aere_" + String(repeating: "é", count: 30),
                    key + "x", String(key.dropLast()), "aere_" + String(repeating: "a", count: 101)] as [String?] {
            XCTAssertNil(keys.session(forKey: bad), "\(String(describing: bad))")
            XCTAssertFalse(keys.isPaneKey(bad))
        }
        // A key Connect issued is not a chat key (and a chat key is not a Connect key).
        let connect = AgentClientTokens.newToken()
        XCTAssertFalse(keys.isPaneKey(connect))
        XCTAssertNil(keys.session(forKey: connect))
        XCTAssertNil(AgentClientTokens.shared.entry(forToken: key))
    }

    func testQAChatsSessionClosingWhileACallWaitsEndsTheCall() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let session = try await openPaneSession()
        let key = AgentPaneKeys.shared.issueKey(for: session.id)
        let mcp = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: key))
        _ = await mcp.initialize()
        fixtureServer.registerRoute("/qa/page") { _ in .html("<html><head><title>QA</title></head><body>hi</body></html>") }
        mcp.send("tools/call", ["name": "navigate", "arguments": ["url": fixtureURL("/qa/page").absoluteString]])
        let safety = try XCTUnwrap(AgentSafety.shared)
        let shown = await waitUntil(timeout: 15) { safety.presenter.shownCard != nil }
        XCTAssertTrue(shown, "the call waits on its grant card")
        // The chat ends while the card is up.
        AgentPaneKeys.shared.revokeKey(for: session.id)
        AgentServices.shared.sessions?.closeSession(session.id)
        let reply = await mcp.response(2, timeout: 20)
        if let reply, let result = reply["result"] as? [String: Any] {
            XCTAssertTrue(result.isToolError, "the call ended with an error: \(result.resultText)")
        }
        // either an error answer or the connection ended: nothing loaded, nothing hangs
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/qa/page"), 0)
        let settled = await waitUntil(timeout: 10) { AgentMCPServer.liveServers.isEmpty }
        XCTAssertTrue(settled, "the connection of a closed chat ends")
    }

    func testQATwoHelpersWithOneKeyAreBothEndedByRevoking() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let session = try await openPaneSession()
        let key = AgentPaneKeys.shared.issueKey(for: session.id)
        let first = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: key))
        let second = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: key))
        _ = await first.initialize()
        _ = await second.initialize()
        for client in [first, second] {
            let reply = await client.call("tabs")
            XCTAssertEqual(reply?.isToolError, false, "both helpers work on the chat's one session")
        }
        XCTAssertEqual(AgentMCPServer.liveServers.count, 2)
        XCTAssertEqual(AgentServices.shared.sessions?.openSessionIDs ?? [], [session.id], "one session, not one per helper")
        AgentPaneKeys.shared.revokeKey(for: session.id)
        let ended = await waitUntil(timeout: 10) { AgentMCPServer.liveServers.isEmpty }
        XCTAssertTrue(ended, "both connections end")
        // Replay of the revoked key: refused by name, no consent card.
        let replay = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: key))
        _ = await replay.initialize()
        let answer = await replay.request("tools/call", ["name": "tabs", "arguments": [:] as [String: Any]])
        let message = ((answer?["error"] as? [String: Any])?["message"] as? String ?? "").lowercased()
        XCTAssertTrue(message.contains("chat has ended"), message)
        XCTAssertNil(AgentBridgeConsent.shared.shownCard)
        AgentServices.shared.sessions?.closeSession(session.id)
    }

    func testQAAgentsSwitchedOffMidChatRevokesKeysAndEndsTheProgram() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let session = try await openPaneSession()
        // A chat through the launcher, as the pane makes one (the test launch stands in for the installed program).
        let launch = try fakeLaunch(["--pidfile", scratch.path("o.pid")], scratch: scratch)
        AgentPaneServices.testLaunchOverride = { _ in launch }
        let mcp = try AgentPaneLauncher.shared.mcpServer(for: session.id)
        let key = try XCTUnwrap(mcp.environment[AgentClientTokens.environmentName])
        let client = try AgentPaneLauncher.shared.makeClient(for: .codex, model: nil, projectFolder: nil, profileID: nil)
        let log = AgentChatLog(client)
        _ = try await client.start()
        _ = try await client.newSession(AgentChatSessionOptions(mcpServer: mcp, projectFolder: nil))
        let pid = try XCTUnwrap(scratch.pid("o.pid"))
        let helper = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: key))
        _ = await helper.initialize()
        let working = await helper.call("tabs")
        XCTAssertEqual(working?.isToolError, false)
        XCTAssertEqual(AgentPaneLauncher.shared.trackedClientCount, 1)

        AereSettings.shared.setAgentsEnabled(false)

        let gone = await processIsGone(pid, timeout: 8)
        XCTAssertTrue(gone, "the agent program is gone")
        let finished = await waitUntil(timeout: 8) { log.finished }
        XCTAssertTrue(finished, "the pane sees the chat end")
        XCTAssertNil(AgentPaneKeys.shared.session(forKey: key))
        XCTAssertTrue(AgentPaneKeys.shared.isRevoked(key))
        XCTAssertEqual(AgentPaneKeys.shared.liveKeyCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paneSocketPath), "the socket is gone")
        let helperEnded = await waitUntil(timeout: 10) { AgentMCPServer.liveServers.isEmpty }
        XCTAssertTrue(helperEnded)
        // Switched on again: the old chat's key is still dead.
        AereSettings.shared.setAgentsEnabled(true)
        let back = await waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: self.paneSocketPath) }
        XCTAssertTrue(back)
        let replay = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: key))
        _ = await replay.initialize()
        let answer = await replay.request("tools/call", ["name": "tabs", "arguments": [:] as [String: Any]])
        let message = ((answer?["error"] as? [String: Any])?["message"] as? String ?? "").lowercased()
        XCTAssertTrue(message.contains("chat has ended"), message)
        await client.close()
    }

    func testQAClosedClientsAreNotKeptAliveByTheLauncher() async throws {
        let scratch = try makeScratch()
        let launch = try fakeLaunch(scratch: scratch)
        AgentPaneServices.testLaunchOverride = { _ in launch }
        AgentPaneLauncher.shared.closeAllClients()
        var client: (any AgentChatClient)? = try AgentPaneLauncher.shared.makeClient(for: .claude, model: nil, projectFolder: nil, profileID: nil)
        XCTAssertEqual(AgentPaneLauncher.shared.trackedClientCount, 1)
        client = nil
        XCTAssertEqual(AgentPaneLauncher.shared.trackedClientCount, 0, "the launcher holds clients weakly: the pane owns them")
        _ = client
    }
}
