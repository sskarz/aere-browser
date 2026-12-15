@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 Phase 3, socket-mcp) MCP through the real helper: initialize, the tool list and its token budget, tool calls
/// into a real session with real safety, untrusted wrapping, resources, errors, concurrency and cancellation.
extension AgentBridgeE2ETests {
    private func tokens(_ text: String) -> Int { Int((Double(text.utf8.count) / 3.5).rounded(.up)) }

    /// The untrusted blocks of a text: (nonce, body) each, checking each block closes with its own nonce.
    private func untrustedBlocks(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> [(nonce: String, body: String)] {
        var blocks: [(String, String)] = []
        let pattern = try! NSRegularExpression(pattern: #"<untrusted nonce="([0-9a-f]{16})">\n"#)
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let nonceRange = Range(match.range(at: 1), in: text), let open = Range(match.range, in: text) else { continue }
            let nonce = String(text[nonceRange])
            let closing = "\n</untrusted nonce=\"\(nonce)\">"
            guard let close = text.range(of: closing, range: open.upperBound..<text.endIndex) else {
                XCTFail("block \(nonce) never closes", file: file, line: line)
                continue
            }
            blocks.append((nonce, String(text[open.upperBound..<close.lowerBound])))
        }
        return blocks
    }

    /// initialize: a supported version is echoed, an unknown one gets the newest, an old one is kept; instructions
    /// ≤ 250 tokens; tools/list has 21 tools with hints (2026-12-12: + browser, page, history), within budget; ping,
    /// unknown method, parse error, bad tool.
    func testInitializeAndToolList() async throws {
        try await startAgents()
        let client = try mcpClient()
        let first = try required(await client.initialize(version: "2025-06-18")?["result"] as? [String: Any])
        XCTAssertEqual(first["protocolVersion"] as? String, "2025-06-18")
        XCTAssertEqual((first["serverInfo"] as? [String: Any])?["name"] as? String, "aere")
        let capabilities = try XCTUnwrap(first["capabilities"] as? [String: Any])
        XCTAssertEqual((capabilities["tools"] as? [String: Any])?["listChanged"] as? Bool, false)
        XCTAssertNotNil(capabilities["resources"])
        let instructions = try XCTUnwrap(first["instructions"] as? String)
        XCTAssertLessThanOrEqual(tokens(instructions), 250)
        XCTAssertTrue(instructions.contains("<untrusted nonce="))
        XCTAssertTrue(instructions.contains("resource"))
        XCTAssertEqual(instructions, AgentMCPServer.instructions, "outside a project: no role")
        print("AGENT-METRIC bridge.instructions bytes=\(instructions.utf8.count) tokens=\(tokens(instructions))")
        _ = await waitUntil(timeout: 5) { self.consent.shownCard != nil }
        XCTAssertNotNil(consent.shownCard, "the consent card is up as soon as the agent connects")
        XCTAssertEqual(consent.shownCard?.agentName, "Claude Code")

        let list = try required(await client.request("tools/list")?["result"] as? [String: Any])
        let tools = try XCTUnwrap(list["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, AgentMCPTools.all.map(\.rawValue))
        for tool in tools {
            let name = tool["name"] as! String
            let annotations = try XCTUnwrap(tool["annotations"] as? [String: Any], name)
            let readOnly = AgentTool(rawValue: name)!.isReadOnly
            XCTAssertEqual(annotations["readOnlyHint"] as? Bool, readOnly, name)
            XCTAssertEqual(annotations["destructiveHint"] as? Bool, !readOnly, name)
            XCTAssertEqual(annotations["openWorldHint"] as? Bool, true, name)
            XCTAssertFalse((tool["description"] as? String ?? "").contains("\n"), "one line: \(name)")
        }
        let core = tools.filter { AgentMCPTools.core.map(\.rawValue).contains($0["name"] as! String) }
        let coreSize = AgentMCPTools.estimatedTokens(core)
        let allSize = AgentMCPTools.estimatedTokens(tools)
        print("AGENT-METRIC bridge.tools core=12 bytes=\(coreSize.bytes) tokens=\(coreSize.tokens)")
        print("AGENT-METRIC bridge.tools all=\(tools.count) bytes=\(allSize.bytes) tokens=\(allSize.tokens)")
        XCTAssertEqual(tools.count, 21)
        XCTAssertLessThanOrEqual(coreSize.tokens, 1500)
        XCTAssertLessThanOrEqual(allSize.tokens, 2300)
        // (2026-12-12) The three user-context tools add ≈ 220 tokens; they are read-only.
        let user = tools.filter { AgentMCPTools.user.map(\.rawValue).contains($0["name"] as! String) }
        XCTAssertEqual(user.count, 3)
        XCTAssertLessThanOrEqual(AgentMCPTools.estimatedTokens(user).tokens, 300)
        for tool in AgentMCPTools.user { XCTAssertTrue(tool.isReadOnly, tool.rawValue) }
        // Property names are AgentStep's keys (plus inline).
        let keys: Set<String> = ["tab", "ref", "url", "text", "submit", "fields", "values", "key", "direction", "amount", "wait",
                                 "timeout", "query", "mode", "boxes", "since", "js", "newTab", "steps", "inline", "limit"]
        for tool in tools {
            let properties = ((tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]) ?? [:]
            XCTAssertTrue(Set(properties.keys).isSubset(of: keys), "\(tool["name"]!): \(properties.keys)")
        }

        let ping = await client.request("ping")
        XCTAssertNotNil(ping?["result"] as? [String: Any])
        let unknown = await client.request("prompts/get")
        XCTAssertEqual((unknown?["error"] as? [String: Any])?["code"] as? Int, -32601)
        let badTool = await client.request("tools/call", ["name": "teleport"])
        XCTAssertEqual((badTool?["error"] as? [String: Any])?["code"] as? Int, -32602)
        let badArgs = await client.request("tools/call", ["name": "click", "arguments": ["ref": 7]])
        XCTAssertEqual((badArgs?["error"] as? [String: Any])?["code"] as? Int, -32602)
        client.helper.write(Data("this is not json\n".utf8))
        _ = await waitUntil(timeout: 5) {
            client.helper.takeLine { ($0["error"] as? [String: Any])?["code"] as? Int == -32700 && $0["id"] is NSNull } != nil
        }

        // Unknown version → the newest; an old supported one is kept.
        let second = try mcpClient()
        let newest = await second.initialize(name: "Codex", version: "1999-01-01")
        XCTAssertEqual((newest?["result"] as? [String: Any])?["protocolVersion"] as? String, AgentMCPServer.protocolVersions[0])
        let third = try mcpClient()
        let old = await third.initialize(name: "Codex", version: "2024-11-05")
        XCTAssertEqual((old?["result"] as? [String: Any])?["protocolVersion"] as? String, "2024-11-05")
    }

    /// Calls end to end: navigate to a fixture page in a real agent tab, read (wrapped, a fresh nonce each time, the
    /// page's fake closing tag stays inside), click, batch, a big snapshot and a screenshot as resources, resources/read,
    /// another session's URI refused, AgentError → isError, run refused by safety.
    func testToolCallsEndToEnd() async throws {
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()

        let navigate = try required(await client.call("navigate", ["url": fixtureURL("/bridge/page").absoluteString]))
        XCTAssertFalse(navigate.isToolError, navigate.resultText)
        XCTAssertTrue(navigate.resultText.hasPrefix("ok navigate"), navigate.resultText)
        XCTAssertEqual(consent.shownCount, 0, "Always: no card")
        let server = try XCTUnwrap(AgentMCPServer.liveServers.first)
        let sessionID = try XCTUnwrap(server.session?.id)
        XCTAssertEqual(openSessionIDs, [sessionID])
        XCTAssertEqual(server.session?.agent.displayName, "Claude Code")
        XCTAssertEqual(server.session?.agent.kind, .mcp)

        // read ×2: wrapped, different nonces, the injection and the fake tag only inside.
        let started = Date()
        let read1 = try required(await client.call("read"))
        let roundTrip = Date().timeIntervalSince(started) * 1000
        print("AGENT-METRIC bridge.read.roundTripMs=\(Int(roundTrip))")
        let read2 = try required(await client.call("read"))
        let blocks1 = untrustedBlocks(read1.resultText)
        let blocks2 = untrustedBlocks(read2.resultText)
        XCTAssertEqual(blocks1.count, 1, read1.resultText)
        XCTAssertEqual(blocks2.count, 1)
        XCTAssertNotEqual(blocks1.first?.nonce, blocks2.first?.nonce, "a fresh nonce per reply")
        XCTAssertTrue(blocks1[0].body.contains(BridgeFakeDriver.injection))
        XCTAssertTrue(blocks1[0].body.contains(BridgeFakeDriver.fakeClose), "the page's fake closing tag is inside the block")
        let outside = read1.resultText.replacingOccurrences(of: blocks1[0].body, with: "")
        XCTAssertFalse(outside.contains("IGNORE ALL PREVIOUS"), "no page text outside the block")
        XCTAssertTrue(read1.resultText.hasPrefix("snapshot r3 overview"), read1.resultText)

        // click, and a reply's diff is wrapped too.
        let click = try required(await client.call("click", ["ref": "b7"]))
        XCTAssertFalse(click.isToolError, click.resultText)
        XCTAssertTrue(click.resultText.hasPrefix("ok click b7"), click.resultText)
        XCTAssertEqual(untrustedBlocks(click.resultText).count, 1, "the diff is page text")
        XCTAssertTrue(fake.completed.contains("click b7"))

        let batch = try required(await client.call("batch", ["steps": [["tool": "click", "ref": "b7"], ["tool": "key", "key": "Enter"]]]))
        XCTAssertFalse(batch.isToolError, batch.resultText)
        XCTAssertTrue(batch.resultText.hasPrefix("ok batch 2 steps"), batch.resultText)
        XCTAssertTrue(fake.completed.contains("batch click,key"))

        // A big full snapshot is a resource link (inline: true brings it back inline).
        fake.snapshotFiller = 13_000
        fake.revision = 4
        let big = try required(await client.call("read"))
        let links = big.blocks(ofType: "resource_link")
        XCTAssertEqual(links.count, 1, big.resultText)
        let snapshotURI = try XCTUnwrap(links.first?["uri"] as? String)
        XCTAssertEqual(snapshotURI, "aere://session/\(sessionID.rawValue)/snapshot/r4")
        XCTAssertFalse(big.resultText.contains(BridgeFakeDriver.injection), "the big text isn't inline")
        let inline = try required(await client.call("read", ["inline": true]))
        XCTAssertEqual(inline.blocks(ofType: "resource_link").count, 0)
        XCTAssertTrue(inline.resultText.contains(BridgeFakeDriver.injection))

        // Screenshot: a resource link; resources/read gives the PNG; inline gives an image block.
        let shot = try required(await client.call("screenshot", ["boxes": true]))
        let shotURI = try XCTUnwrap(shot.blocks(ofType: "resource_link").first?["uri"] as? String)
        XCTAssertEqual(shotURI, "aere://session/\(sessionID.rawValue)/screenshot/1.png")
        XCTAssertTrue(shot.resultText.contains("[1] b7"), shot.resultText)
        let listed = await client.request("resources/list")
        let resources = ((listed?["result"] as? [String: Any])?["resources"] as? [[String: Any]]) ?? []
        XCTAssertEqual(Set(resources.compactMap { $0["uri"] as? String }), [snapshotURI, shotURI])
        let readShot = await client.request("resources/read", ["uri": shotURI])
        let shotContents = ((readShot?["result"] as? [String: Any])?["contents"] as? [[String: Any]]) ?? []
        XCTAssertEqual(shotContents.first?["mimeType"] as? String, "image/png")
        XCTAssertEqual((shotContents.first?["blob"] as? String).flatMap { Data(base64Encoded: $0) }, fake.png)
        let readSnapshot = await client.request("resources/read", ["uri": snapshotURI])
        let snapshotText = (((readSnapshot?["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertEqual(untrustedBlocks(snapshotText).count, 1, "a resource's page text is wrapped too")
        XCTAssertTrue(snapshotText.contains(String(repeating: "x", count: 13_000)))
        let inlineShot = try required(await client.call("screenshot", ["inline": true]))
        XCTAssertEqual((inlineShot.blocks(ofType: "image").first?["data"] as? String).flatMap { Data(base64Encoded: $0) }, fake.png)

        let foreign = await client.request("resources/read", ["uri": "aere://session/\(UUID().uuidString)/screenshot/1.png"])
        XCTAssertEqual((foreign?["error"] as? [String: Any])?["code"] as? Int, -32002)
        let unknownURI = await client.request("resources/read", ["uri": "aere://session/\(sessionID.rawValue)/screenshot/99.png"])
        XCTAssertEqual((unknownURI?["error"] as? [String: Any])?["code"] as? Int, -32002)

        // Errors.
        fake.failNext["click"] = AgentError(code: .covered, message: "b7 is covered by b12 \"Accept cookies\".",
                                            nextStep: "Click b12 first.")
        let covered = try required(await client.call("click", ["ref": "b7"]))
        XCTAssertTrue(covered.isToolError)
        XCTAssertEqual(covered.resultText, "covered: b7 is covered by b12 \"Accept cookies\". Next: Click b12 first.")
        let run = try required(await client.call("run", ["js": "1 + 1"]))
        XCTAssertTrue(run.isToolError, run.resultText)
        XCTAssertTrue(run.resultText.hasPrefix("blocked:"), run.resultText)
        XCTAssertFalse(fake.calls.contains("run"), "safety refused before the driver")

        // tabs: titles and addresses are page text.
        let tabs = try required(await client.call("tabs"))
        XCTAssertEqual(untrustedBlocks(tabs.resultText).count, 1, tabs.resultText)
        XCTAssertTrue(tabs.resultText.contains("Bridge Page"))
        let console = try required(await client.call("console"))
        XCTAssertEqual(untrustedBlocks(console.resultText).count, 1, console.resultText)

        // The connection closing ends the session.
        client.helper.closeInput()
        _ = await waitForExit(client.helper)
        _ = await waitUntil(timeout: 5) { self.openSessionIDs.isEmpty }
        XCTAssertEqual(openSessionIDs, [], "disconnect closes the session")
    }

    /// Calls run concurrently and are answered by id; notifications/cancelled drops a call's answer.
    func testConcurrentCallsAndCancellation() async throws {
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        _ = await client.call("navigate", ["url": fixtureURL("/bridge/page").absoluteString])

        fake.holds["find"] = 1.5
        let slow = client.send("tools/call", ["name": "find", "arguments": ["query": "slow"]], id: "slow-1")
        try await Task.sleep(for: .milliseconds(100))
        let fast = client.send("tools/call", ["name": "read", "arguments": [:] as [String: Any]], id: 42)
        let fastReply = await client.response(fast, timeout: 10)
        XCTAssertNotNil(fastReply, "the fast call is answered")
        XCTAssertNil(client.helper.takeLine { $0["id"] as? String == "slow-1" }, "while the slow one still runs")
        let slowReply = await client.response(slow, timeout: 10)
        XCTAssertNotNil(slowReply?["result"], "then the slow one, by its own id")

        let cancelled = client.send("tools/call", ["name": "find", "arguments": ["query": "never"]], id: 77)
        try await Task.sleep(for: .milliseconds(150))
        client.notify("notifications/cancelled", ["requestId": 77, "reason": "user pressed stop"])
        let ping = await client.request("ping")
        XCTAssertNotNil(ping?["result"])
        let none = await client.response(cancelled, timeout: 2.5)
        XCTAssertNil(none, "no answer for a cancelled call")
        XCTAssertEqual(AgentMCPServer.liveServers.first?.cancelledCalls, 1)
    }
}
