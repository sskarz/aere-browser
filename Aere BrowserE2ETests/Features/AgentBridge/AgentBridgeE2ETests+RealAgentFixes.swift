@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 finish) Deterministic regressions for what real agents failed (RealAgentsE2ETests, 2026-12-10: 14 / 16), on the
/// real-agent fixture pages, through the built helper → socket → real sessions and safety → the real driver:
/// - scenario 2 (#1550–#1552): a `<details>` summary had no role, so closed shelves had no ref to click, every shelf's
///   text vanished from overview reads (a fold said "30 items, showing 8" over nothing), and `find` said "0 matches" for
///   an item inside a closed shelf;
///   and opening shelf 19 changed nothing past the fold (#1557);
/// - scenario 7 (#1553): `batch` steps in the shapes agents send first (`{"fill":{…}}`, `"type"` for `"tool"`, `args`)
///   failed with "The data couldn't be read because it is missing", or ran as silent no-ops.
extension AgentBridgeE2ETests {
    func realAgentLine(_ pattern: String, in text: String) -> String? {
        let regex = try! NSRegularExpression(pattern: pattern)
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    func testRealDriverFoldedDetailsShelves() async throws {
        try useRealDriver()
        RealAgentPages.register(on: fixtureServer)
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        let listURL = fixtureURL(RealAgentPages.list).absoluteString

        let navigate = try required(await client.call("navigate", ["url": listURL]))
        XCTAssertFalse(navigate.isToolError, navigate.resultText)
        // (2026-12-24) 30 closed shelves are a short page, shown whole: with 120 empty ones more the list folds.
        let shelves = try await realAgentTab()
        _ = try await pageValue(shelves, "document.body.insertAdjacentHTML('beforeend', '<details><summary>Spare shelf</summary></details>'.repeat(120)); 0")

        // Interactive read: every shown shelf is a collapsed disclosure button with a ref; the fold counts the rest.
        let interactive = try required(await client.call("read", ["mode": "interactive", "inline": true]))
        let interactiveBody = try XCTUnwrap(untrustedBody(interactive.resultText), interactive.resultText)
        let shelf1 = try XCTUnwrap(realRef("button", "Shelf 1", in: interactiveBody), interactiveBody)
        XCTAssertTrue(shelf1.hasPrefix("b"), shelf1)
        XCTAssertTrue(interactiveBody.contains("\(shelf1) button \"Shelf 1\" collapsed"), interactiveBody)
        XCTAssertNotNil(realRef("button", "Shelf 8", in: interactiveBody), interactiveBody)
        let fold = try XCTUnwrap(realAgentLine(#"150 items, showing 8 \(more: (L\d+)\)"#, in: interactiveBody), interactiveBody)

        // Overview read: the shelves are there too (their text used to vanish).
        let overview = try required(await client.call("read", ["inline": true]))
        let overviewBody = try XCTUnwrap(untrustedBody(overview.resultText), overview.resultText)
        XCTAssertNotNil(realRef("button", "Shelf 2", in: overviewBody), overviewBody)

        // The fold's L ref unfolds every shelf.
        let unfolded = try required(await client.call("read", ["ref": fold, "mode": "interactive", "inline": true]))
        let unfoldedBody = try XCTUnwrap(untrustedBody(unfolded.resultText), unfolded.resultText)
        XCTAssertNotNil(realRef("button", "Shelf 30", in: unfoldedBody), unfoldedBody)

        // find names the collapsed shelf that hides the item (it used to answer "0 matches").
        let find = try required(await client.call("find", ["query": RealAgentPages.targetItemName]))
        XCTAssertFalse(find.isToolError, find.resultText)
        let found = try XCTUnwrap(untrustedBody(find.resultText), find.resultText)
        let toggle = try XCTUnwrap(realAgentLine(#"(?m)^(b\d+) button "Shelf 19" collapsed, hides "Quartz Lantern": click b\d+, then find again$"#,
                                                 in: found), found)
        XCTAssertTrue(find.resultText.contains("1 match"), find.resultText)

        // Clicking the toggle opens the shelf (the diff shows its items); find now gives the link's ref.
        let open = try required(await client.call("click", ["ref": toggle]))
        XCTAssertFalse(open.isToolError, open.resultText)
        // The opened shelf stays shown past the fold (#1557), so the click's diff shows its items.
        XCTAssertTrue(open.resultText.contains(RealAgentPages.targetItemName), "the diff shows the opened shelf: \(open.resultText)")
        let tab = try await realAgentTab()
        let isOpen = try await pageValue(tab, "document.querySelectorAll('details')[18].open") as? Bool
        XCTAssertEqual(isOpen, true)
        let again = try required(await client.call("find", ["query": RealAgentPages.targetItemName]))
        let againBody = try XCTUnwrap(untrustedBody(again.resultText), again.resultText)
        XCTAssertFalse(againBody.contains("hides"), againBody)
        let link = try XCTUnwrap(realAgentLine(#"(?m)^(a\d+) link "Quartz Lantern""#, in: againBody), againBody)
        let read = try required(await client.call("read", ["inline": true]))
        XCTAssertTrue(read.resultText.contains("button \"Shelf 19\" expanded"), read.resultText)

        // The link's ref navigates to the item's page.
        let click = try required(await client.call("click", ["ref": link]))
        XCTAssertFalse(click.isToolError, click.resultText)
        let opened = await waitUntil(timeout: 5) {
            self.fixtureServer.recordedRequests.contains { $0.path == RealAgentPages.item && $0.query == "id=\(RealAgentPages.targetItemID)" }
        }
        XCTAssertTrue(opened, "the item page was requested")
        XCTAssertEqual(fixtureServer.recordedRequests.filter { $0.path == RealAgentPages.item }.count, 1)
        try await Task.sleep(for: .seconds(4))  // the last step navigated: let WebKit release the data store (bridge lessons)
    }

    func testRealDriverBatchStepShapes() async throws {
        try useRealDriver()
        RealAgentPages.register(on: fixtureServer)
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        _ = try required(await client.call("navigate", ["url": fixtureURL(RealAgentPages.steps).absoluteString]))
        let read = try required(await client.call("read", ["inline": true]))
        let body = try XCTUnwrap(untrustedBody(read.resultText), read.resultText)
        let first = try XCTUnwrap(realRef("textbox", "First name", in: body), body)
        let last = try XCTUnwrap(realRef("textbox", "Last name", in: body), body)
        let team = try XCTUnwrap(realRef("combobox", "Team", in: body), body)
        let subscribe = try XCTUnwrap(realRef("checkbox", "Subscribe", in: body), body)
        let save = try XCTUnwrap(realRef("button", "Save", in: body), body)
        let tab = try await realAgentTab()
        func saved() -> [String] { fixtureServer.recordedRequests.filter { $0.path == RealAgentPages.stepsSaved }.map(\.query) }

        // The schema says what a step is.
        // (2026-12-17) batch is no longer listed (browser_script took its place) but still answers: its own definition.
        let batchTool = try XCTUnwrap(AgentMCPTools.definitions([.batch]).first)
        XCTAssertTrue((batchTool["description"] as? String ?? "").contains(#"{"tool":"click","ref":"b7"}"#))
        let items = (((batchTool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?["steps"] as? [String: Any])?["items"] as? [String: Any]
        XCTAssertEqual(items?["required"] as? [String], ["tool"])

        // A bad step refuses the whole batch with its number and the shape, before anything runs.
        let unknown = await client.request("tools/call", ["name": "batch", "arguments": ["steps": [
            ["tool": "type", "ref": first, "text": "Nope"], ["tool": "fill", "bogus": 1]]]])
        let unknownError = ((unknown?["error"] as? [String: Any])?["message"] as? String) ?? ""
        XCTAssertTrue(unknownError.contains("batch: step 2 (fill) has unknown key bogus"), unknownError)
        XCTAssertTrue(unknownError.contains(#"{"tool":"click","ref":"b7"}"#), unknownError)
        let noTool = await client.request("tools/call", ["name": "batch", "arguments": ["steps": [["ref": save]]]])
        let noToolError = ((noTool?["error"] as? [String: Any])?["message"] as? String) ?? ""
        XCTAssertTrue(noToolError.contains("batch: step 1 has no \"tool\""), noToolError)
        XCTAssertFalse(noToolError.contains("couldn’t be read"), noToolError)
        let untouched = try await pageValue(tab, "document.getElementById('first').value") as? String
        XCTAssertEqual(untouched, "", "a refused batch ran nothing")
        XCTAssertEqual(saved(), [])

        // Codex's first shape: {"<tool>": {arguments}}.
        let nested = try required(await client.call("batch", ["steps": [
            ["fill": ["fields": [["ref": first, "value": "Grace"], ["ref": last, "value": "Hopper"]]]],
            ["select": ["ref": team, "values": ["Kernels"]]],
            ["click": ["ref": subscribe]],
            ["click": ["ref": save]],
        ]]))
        XCTAssertFalse(nested.isToolError, nested.resultText)
        XCTAssertTrue(nested.resultText.hasPrefix("ok batch"), nested.resultText)
        let sawSave = await waitUntil(timeout: 5) { !saved().isEmpty }
        XCTAssertTrue(sawSave, "Save was pressed")
        XCTAssertEqual(saved().first, "first=Grace&last=Hopper&team=Kernels&subscribe=1")

        // "type" for "tool" (flat), and the arguments wrapped in "args"; "value" for type's text and select's values.
        let aliased = try required(await client.call("batch", ["steps": [
            ["type": "type", "ref": first, "value": "Ada"],
            ["tool": "fill", "args": ["fields": [["ref": last, "value": "Lovelace"]]]],
            ["name": "select", "ref": team, "value": "Networking"],
            ["action": "click", "ref": save],
        ]]))
        XCTAssertFalse(aliased.isToolError, aliased.resultText)
        let sawSecond = await waitUntil(timeout: 5) { saved().count == 2 }
        XCTAssertTrue(sawSecond, "Save was pressed again")
        XCTAssertEqual(saved().last, "first=Ada&last=Lovelace&team=Networking&subscribe=1")

        // The command line's batch file takes the same shapes.
        let direct = try AgentBridgeCLI.batchSteps(#"[{"click":{"ref":"b7"}},{"type":"key","key":"Enter"}]"#)
        XCTAssertEqual(direct.map(\.tool), [.click, .key])
        XCTAssertThrowsError(try AgentBridgeCLI.batchSteps(#"[{"tool":"click","ref":"b7","colour":"red"}]"#))
    }

    /// (#1556) `notifications/cancelled` stops the driver, not only the answer: a batch cancelled during its first step
    /// (a 2 s wait) never runs its click; the session stays usable.
    func testRealDriverCancelledCallStopsTheDriver() async throws {
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        _ = try required(await client.call("navigate", ["url": fixtureURL(BridgeRealPages.page).absoluteString]))
        let read = try required(await client.call("read", ["inline": true]))
        let go = try XCTUnwrap(realRef("button", "Go", in: try XCTUnwrap(untrustedBody(read.resultText))), read.resultText)
        let server = try XCTUnwrap(AgentMCPServer.liveServers.first)

        let id = client.send("tools/call", ["name": "batch", "arguments": ["steps": [
            ["tool": "wait", "wait": ["kind": "time", "value": "2"]], ["tool": "click", "ref": go]]]])
        try await Task.sleep(for: .milliseconds(400))
        client.notify("notifications/cancelled", ["requestId": id, "reason": "user pressed Esc"])
        let counted = await waitUntil(timeout: 2) { server.cancelledCalls == 1 }
        XCTAssertTrue(counted)
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: BridgeRealPages.clicked), 0, "the cancelled batch never clicked")
        let late = await client.response(id, timeout: 0.5)
        XCTAssertNil(late, "a cancelled call gets no answer")

        let click = try required(await client.call("click", ["ref": go]))
        XCTAssertFalse(click.isToolError, click.resultText)
        let clicked = await waitUntil(timeout: 5) { self.fixtureServer.requestCount(matchingPath: BridgeRealPages.clicked) == 1 }
        XCTAssertTrue(clicked, "the session still works after a cancelled call")
    }
}
