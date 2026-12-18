@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-17, lean agent tools PR 2) MCP's two listed browser tools end to end through the real helper:
/// `browser_act` (one command in the command line's grammar) and `browser_script` (Aere runs its own `aere script` child
/// in the connection's session, with a one-time key no other program can use).
extension AgentBridgeE2ETests {
    func testBrowserAct() async throws {
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()

        let navigate = try required(await client.call(AgentMCPTools.actTool,
                                                      ["command": "navigate", "args": [fixtureURL("/bridge/page").absoluteString]]))
        XCTAssertFalse(navigate.isToolError, navigate.resultText)
        XCTAssertTrue(navigate.resultText.hasPrefix("ok navigate"), navigate.resultText)

        // A whole line works too; the reply carries what changed, fenced.
        let click = try required(await client.call(AgentMCPTools.actTool, ["command": "click b7"]))
        XCTAssertFalse(click.isToolError, click.resultText)
        XCTAssertTrue(click.resultText.hasPrefix("ok click b7"), click.resultText)
        XCTAssertEqual(untrustedBlocks(click.resultText).count, 1, "the diff is page text")
        let typed = try required(await client.call(AgentMCPTools.actTool, ["command": #"type t2 "two words" --submit"#]))
        XCTAssertFalse(typed.isToolError, typed.resultText)
        XCTAssertTrue(fake.completed.contains("type t2"), "\(fake.completed)")

        // Screenshots as for the old tool (a resource link, or an image with inline).
        let shot = try required(await client.call(AgentMCPTools.actTool, ["command": "screenshot", "inline": true]))
        XCTAssertEqual((shot.blocks(ofType: "image").first?["data"] as? String).flatMap { Data(base64Encoded: $0) }, fake.png)

        // help lists the commands; batch / run / close and usage errors are refused before anything runs.
        let help = try required(await client.call(AgentMCPTools.actTool, ["command": "help"]))
        XCTAssertTrue(help.resultText.contains("navigate <url>"), help.resultText)
        let callsBefore = fake.calls.count
        for arguments: [String: Any] in [["command": "batch", "args": ["-"]], ["command": "run", "args": ["-"]],
                                         ["command": "close"], ["command": "click"], ["command": "teleport"],
                                         ["command": "click", "args": [["ref": "b7"]]], ["command": #"type "open"#], [:]] {
            let reply = await client.request("tools/call", ["name": AgentMCPTools.actTool, "arguments": arguments])
            XCTAssertEqual((reply?["error"] as? [String: Any])?["code"] as? Int, -32602, "\(arguments)")
        }
        XCTAssertEqual(fake.calls.count, callsBefore)

        // A tool error is an isError result with the error's words.
        fake.failNext["click"] = AgentError(code: .staleRef, message: "b7 is from an older page.", nextStep: "Read again.")
        let stale = try required(await client.call(AgentMCPTools.actTool, ["command": "click", "args": ["b7"]]))
        XCTAssertTrue(stale.isToolError)
        XCTAssertEqual(stale.resultText, "staleRef: b7 is from an older page. Next: Read again.")
    }

    func testBrowserScript() async throws {
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()

        let code = """
        aere.navigate(\(String(reflecting: fixtureURL("/bridge/page").absoluteString)));
        print("clicked:", aere.click("b7").split("\\n")[0]);
        return aere.read().includes("Bridge Page") ? "found the page" : "missing";
        """
        let ran = try required(await client.call(AgentMCPTools.scriptTool, ["code": code], timeout: 60))
        XCTAssertFalse(ran.isToolError, ran.resultText)
        XCTAssertTrue(ran.resultText.contains("clicked: ok click b7"), ran.resultText)
        XCTAssertTrue(ran.resultText.contains("found the page"), ran.resultText)
        XCTAssertFalse(ran.resultText.contains(BridgeFakeDriver.injection), "what the script read stayed in the script")
        XCTAssertEqual(untrustedBlocks(ran.resultText).count, 1, ran.resultText)
        // The script ran in this connection's session: one session, no card, no key left behind.
        let server = try XCTUnwrap(AgentMCPServer.liveServers.first)
        XCTAssertEqual(openSessionIDs, [try XCTUnwrap(server.session?.id)])
        XCTAssertEqual(consent.shownCount, 0)
        XCTAssertTrue(fake.completed.contains("click b7"), "\(fake.completed)")
        XCTAssertEqual(AgentScriptKeys.shared.count, 0, "the one-time key is gone with the call")
        XCTAssertEqual(AgentBridgeServer.shared.hellos.last?.mode, "script")

        // No picture is saved from a script (its folder is removed, and an agent mustn't write files through Aere).
        let target = tempHome.appendingPathComponent("from-script.png").path
        let shot = try required(await client.call(AgentMCPTools.scriptTool, ["code": "return aere.screenshot({out: \(String(reflecting: target))})"]))
        XCTAssertFalse(shot.isToolError, shot.resultText)
        XCTAssertTrue(shot.resultText.contains("Screenshots aren't saved from a browser_script"), shot.resultText)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target))

        // A failure is an isError result with the script's line; close is refused inside a script.
        fake.failNext["click"] = AgentError(code: .staleRef, message: "b7 is from an older page.", nextStep: "Read again.")
        let failed = try required(await client.call(AgentMCPTools.scriptTool, ["code": "print('before');\naere.click('b7')"]))
        XCTAssertTrue(failed.isToolError)
        XCTAssertTrue(failed.resultText.contains("before"), failed.resultText)
        XCTAssertTrue(failed.resultText.contains("Script failed at line 2: staleRef: b7 is from an older page."), failed.resultText)
        let close = try required(await client.call(AgentMCPTools.scriptTool, ["code": "aere.close()"]))
        XCTAssertTrue(close.isToolError)
        XCTAssertTrue(close.resultText.contains("close isn't available"), close.resultText)
        XCTAssertFalse(openSessionIDs.isEmpty, "the connection's session stays open")

        // The time limit stops a script; no code is refused before it runs.
        let looping = try required(await client.call(AgentMCPTools.scriptTool, ["code": "while (true) {}", "timeout": 1], timeout: 30))
        XCTAssertTrue(looping.isToolError)
        XCTAssertTrue(looping.resultText.contains("Script stopped after 1 s"), looping.resultText)
        let empty = await client.request("tools/call", ["name": AgentMCPTools.scriptTool, "arguments": ["code": "  "]])
        XCTAssertEqual((empty?["error"] as? [String: Any])?["code"] as? Int, -32602)
    }

    /// A script key works only in script mode and only while its call runs (the third rule, a helper whose parent is
    /// Aere, can't be told apart here: the tests run inside Aere, so their helpers are Aere's children too).
    func testScriptKeyIsOnlyForItsCall() async throws {
        try await startAgents()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        _ = try required(await client.call("tabs"))
        let session = try XCTUnwrap(AgentMCPServer.liveServers.first?.session)
        let key = AgentScriptKeys.shared.issue(for: session)
        let env = environment([AgentClientTokens.environmentName: key])

        // A live key as a command or an MCP server: refused (the MCP helper falls back to a server with no tools).
        let command = try await runCLI(["tabs"], env: env)
        XCTAssertEqual(command.code, 2, command.stderr)
        XCTAssertTrue(command.stderr.contains("isn't valid here"), command.stderr)
        let mcp = try mcpClient(env: env)
        _ = await mcp.initialize()
        let list = await mcp.request("tools/list")
        XCTAssertEqual(((list?["result"] as? [String: Any])?["tools"] as? [Any])?.count, 0)

        // The call ended (key revoked), or a made-up key: refused in script mode too.
        AgentScriptKeys.shared.revoke(key)
        let late = try await runCLI(["script", "-e", "aere.tabs()"], env: env)
        XCTAssertEqual(late.code, 2, late.stderr)
        let madeUp = try await runCLI(["script", "-e", "aere.tabs()"],
                                      env: environment([AgentClientTokens.environmentName: AgentScriptKeys.prefix + String(repeating: "0", count: 64)]))
        XCTAssertEqual(madeUp.code, 2, madeUp.stderr)
        XCTAssertEqual(openSessionIDs, [session.id], "no other session was opened")
    }
}
