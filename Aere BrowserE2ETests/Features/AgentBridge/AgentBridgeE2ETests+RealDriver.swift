@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 3, real-driver) End to end with the REAL driver: the built `aere` helper (MCP and the command line) →
/// the socket → real agent sessions and safety → `AgentDriver` (the driver area's) → a fixture page on
/// `LocalHTTPFixtureServer` in an agent tab of the ordered-back agent window. Nothing here calls the driver itself:
/// every action goes through the helper, and the page is checked from the fixture's request log and the tab's own DOM.
extension AgentBridgeE2ETests {
    // MARK: Helpers

    /// Puts the real driver back (setUp installed the fake) and checks it is the driver area's type.
    func useRealDriver() throws {
        AgentServices.shared.driver = savedDriver
        XCTAssertTrue(AgentServices.shared.driver is AgentDriver,
                      "the real driver is installed: \(String(describing: AgentServices.shared.driver))")
        XCTAssertFalse(AgentServices.shared.driver is BridgeFakeDriver)
        BridgeRealPages.register(on: fixtureServer)
    }

    /// The ref on the line `<ref> <role> "<name>"` of a snapshot (removed `- ` diff lines are skipped, #1456).
    func realRef(_ role: String, _ name: String, in text: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = try! NSRegularExpression(pattern: #"(?m)^(?!- )[ +]*([a-z]+\d+) "# + role + #" ""# + escaped + #"""#)
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// The body of the single `<untrusted nonce>` block of a reply (nil when there isn't exactly one).
    func untrustedBody(_ text: String) -> String? {
        let pattern = try! NSRegularExpression(pattern: #"<untrusted nonce="([0-9a-f]{16})">\n([\s\S]*?)\n</untrusted nonce="\1">"#)
        let matches = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let range = Range(matches[0].range(at: 2), in: text) else { return nil }
        return String(text[range])
    }

    /// The agent tab of the MCP session (the bridge's handle lists it).
    func realAgentTab() async throws -> WebKitTab {
        let server = try XCTUnwrap(AgentMCPServer.liveServers.first)
        let session = try XCTUnwrap(server.session)
        let tabs = try await session.tabs()
        let id = try XCTUnwrap(tabs.first(where: \.isAgentControlled)?.tab, "the session has an agent tab")
        return try XCTUnwrap(AgentTabLookup.tab(id))
    }

    /// The page's own value of a JS expression (page world), read by the test, not through the bridge.
    func pageValue(_ tab: WebKitTab, _ js: String) async throws -> Any? {
        let webView = try XCTUnwrap(tab.webView)
        return try await webView.evaluateJavaScript(js)
    }

    func submittedQueries() -> [String] {
        fixtureServer.recordedRequests.filter { $0.path == BridgeRealPages.submitted }.map(\.query)
    }

    /// Presses a button of the grant card (safety's) the way a click does.
    func pressGrantCard(_ identifier: String) async throws {
        let identifier = ["aere.agentGrant.read", "aere.agentGrant.act"].contains(identifier) ? "aere.agentGrant.allow" : identifier
        let safety = try XCTUnwrap(AgentSafety.shared)
        _ = await waitUntil(timeout: 10) { safety.presenter.shownCard != nil }
        let card = try XCTUnwrap(safety.presenter.shownCard, "the grant card appears")
        let ready = await waitUntil(timeout: 3) { card.isGuardOver }
        XCTAssertTrue(ready, "the grant card guard elapsed")
        let window = try XCTUnwrap(card.window)
        let button = try XCTUnwrap(driver.findViews(identifier: identifier, in: window).first as? NSControl, "no \(identifier)")
        window.layoutIfNeeded()
        let point = window.contentView?.superview?.convert(windowCenter(of: button), from: nil) ?? .zero
        XCTAssertTrue(window.contentView?.hitTest(point) === button, "\(identifier) is what the window hit-tests at its centre")
        button.performClick(nil)
    }

    private func milliseconds(since start: Date) -> Int { Int((Date().timeIntervalSince(start) * 1000).rounded()) }

    // MARK: MCP

    /// navigate, read (real refs, wrapped), click (diff + request + DOM), type, fill, select, key Enter (a submit the
    /// fixture sees), find, batch, wait, screenshot (a real PNG through resources/read), console; then the hard blocks:
    /// typing into a password field is refused with nothing reaching the page, and an ungranted cross-origin navigate is
    /// refused when the user denies the card.
    func testRealDriverThroughMCP() async throws {
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        let pageURL = fixtureURL(BridgeRealPages.page).absoluteString

        // navigate.
        let navigate = try required(await client.call("navigate", ["url": pageURL]))
        XCTAssertFalse(navigate.isToolError, navigate.resultText)
        XCTAssertTrue(navigate.resultText.hasPrefix("ok navigate"), navigate.resultText)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: BridgeRealPages.page), 1)
        let tab = try await realAgentTab()
        XCTAssertTrue(AgentServices.shared.driver is AgentDriver, "still the real driver")
        XCTAssertNotNil(tab.webView?.window, "the agent tab is shown in a window (real input needs one)")

        // read: real refs from the real snapshot, inside one untrusted block.
        var started = Date()
        let read = try required(await client.call("read"))
        let readMs = milliseconds(since: started)
        XCTAssertFalse(read.isToolError, read.resultText)
        XCTAssertTrue(read.resultText.hasPrefix("snapshot r"), read.resultText)
        let snapshot = try XCTUnwrap(untrustedBody(read.resultText), "one untrusted block: \(read.resultText)")
        XCTAssertTrue(snapshot.hasPrefix("page r"), snapshot)
        XCTAssertTrue(snapshot.contains("\"Bridge Real\""), snapshot)
        XCTAssertTrue(snapshot.contains("Ready"), snapshot)
        let go = try XCTUnwrap(realRef("button", "Go", in: snapshot), snapshot)
        let name = try XCTUnwrap(realRef("textbox", "Name", in: snapshot), snapshot)
        let city = try XCTUnwrap(realRef("textbox", "City", in: snapshot), snapshot)
        let colour = try XCTUnwrap(realRef("combobox", "Colour", in: snapshot), snapshot)
        let secret = try XCTUnwrap(realRef("textbox", "Secret", in: snapshot), snapshot)
        XCTAssertTrue(go.hasPrefix("b") && name.hasPrefix("t") && colour.hasPrefix("s"), "\(go) \(name) \(colour)")
        let readBytes = read.resultText.utf8.count
        print("AGENT-METRIC bridge.real.mcp.read roundTripMs=\(readMs) replyBytes=\(readBytes)")

        // click: the reply's diff shows the change, the fixture saw the request, a fresh read shows the new text.
        started = Date()
        let click = try required(await client.call("click", ["ref": go]))
        let clickMs = milliseconds(since: started)
        XCTAssertFalse(click.isToolError, click.resultText)
        XCTAssertTrue(click.resultText.hasPrefix("ok click \(go)"), click.resultText)
        let diff = try XCTUnwrap(untrustedBody(click.resultText), "the diff is wrapped: \(click.resultText)")
        XCTAssertTrue(diff.contains("Clicked 1"), diff)
        print("AGENT-METRIC bridge.real.mcp.click roundTripMs=\(clickMs) replyBytes=\(click.resultText.utf8.count)")
        let sawClick = await waitUntil(timeout: 5) { self.fixtureServer.requestCount(matchingPath: BridgeRealPages.clicked) == 1 }
        XCTAssertTrue(sawClick, "the page's click handler ran once (fixture request)")
        let afterClick = try required(await client.call("read"))
        XCTAssertTrue(afterClick.resultText.contains("Clicked 1"), afterClick.resultText)
        let status = try await pageValue(tab, "document.getElementById('status').textContent") as? String
        XCTAssertEqual(status, "Clicked 1")

        // wait: text the click scheduled 300 ms later.
        let wait = try required(await client.call("wait", ["wait": ["kind": "text", "value": "Late done"], "timeout": 5]))
        XCTAssertFalse(wait.isToolError, wait.resultText)
        let late = try await pageValue(tab, "document.getElementById('late').textContent") as? String
        XCTAssertEqual(late, "Late done")
        let waitTimeout = try required(await client.call("wait", ["wait": ["kind": "text", "value": "Never shown"], "timeout": 0.5]))
        XCTAssertTrue(waitTimeout.isToolError, waitTimeout.resultText)
        XCTAssertTrue(waitTimeout.resultText.hasPrefix("timeout:"), waitTimeout.resultText)

        // type, fill, select.
        let typed = try required(await client.call("type", ["ref": name, "text": "Ada"]))
        XCTAssertFalse(typed.isToolError, typed.resultText)
        XCTAssertTrue(typed.resultText.hasPrefix("ok type \(name)"), typed.resultText)
        let nameValue = try await pageValue(tab, "document.querySelector('[name=name]').value") as? String
        XCTAssertEqual(nameValue, "Ada")
        let fill = try required(await client.call("fill", ["fields": [["ref": name, "value": "Grace"], ["ref": city, "value": "London"]]]))
        XCTAssertFalse(fill.isToolError, fill.resultText)
        let filled = try await pageValue(tab, "[document.querySelector('[name=name]').value, document.querySelector('[name=city]').value].join('|')") as? String
        XCTAssertEqual(filled, "Grace|London")
        let select = try required(await client.call("select", ["ref": colour, "values": ["Blue"]]))
        XCTAssertFalse(select.isToolError, select.resultText)
        let chosen = try await pageValue(tab, "document.querySelector('[name=colour]').value") as? String
        XCTAssertEqual(chosen, "Blue")
        let afterForm = try required(await client.call("read"))
        XCTAssertTrue(afterForm.resultText.contains("London"), afterForm.resultText)

        // key Enter in the focused field submits the form: the fixture sees the GET with every value.
        XCTAssertEqual(submittedQueries(), [])
        let focus = try required(await client.call("click", ["ref": city]))
        XCTAssertFalse(focus.isToolError, focus.resultText)
        let enter = try required(await client.call("key", ["key": "Enter"]))
        XCTAssertFalse(enter.isToolError, enter.resultText)
        XCTAssertTrue(enter.resultText.hasPrefix("ok key"), enter.resultText)
        let submitted = await waitUntil(timeout: 5) { !self.submittedQueries().isEmpty }
        XCTAssertTrue(submitted, "Enter submitted the form")
        XCTAssertEqual(submittedQueries().first, "name=Grace&city=London&colour=Blue")

        // Back to the page (a new document: refs from a fresh read).
        let back = try required(await client.call("navigate", ["url": pageURL]))
        XCTAssertFalse(back.isToolError, back.resultText)
        let fresh = try required(await client.call("read"))
        let freshSnapshot = try XCTUnwrap(untrustedBody(fresh.resultText), fresh.resultText)
        let go2 = try XCTUnwrap(realRef("button", "Go", in: freshSnapshot), freshSnapshot)
        let name2 = try XCTUnwrap(realRef("textbox", "Name", in: freshSnapshot), freshSnapshot)
        let secret2 = try XCTUnwrap(realRef("textbox", "Secret", in: freshSnapshot), freshSnapshot)
        XCTAssertNotEqual(go2, go, "a new document never reuses a ref")
        XCTAssertNotEqual(secret2, secret)
        let tabNow = try await realAgentTab()

        // find.
        let find = try required(await client.call("find", ["query": "Go"]))
        XCTAssertFalse(find.isToolError, find.resultText)
        XCTAssertTrue(find.resultText.hasPrefix("find r"), find.resultText)
        let found = try XCTUnwrap(untrustedBody(find.resultText), find.resultText)
        XCTAssertTrue(found.contains(go2), found)

        // batch: type then click, one reply.
        let batch = try required(await client.call("batch", ["steps": [["tool": "type", "ref": name2, "text": "Batch"],
                                                                      ["tool": "click", "ref": go2]]]))
        XCTAssertFalse(batch.isToolError, batch.resultText)
        XCTAssertTrue(batch.resultText.hasPrefix("ok batch"), batch.resultText)
        let batchState = try await pageValue(tabNow, "document.querySelector('[name=name]').value + '|' + document.getElementById('status').textContent") as? String
        XCTAssertEqual(batchState, "Batch|Clicked 1")

        // console: the page's own lines, wrapped.
        let console = try required(await client.call("console"))
        XCTAssertFalse(console.isToolError, console.resultText)
        let lines = try XCTUnwrap(untrustedBody(console.resultText), console.resultText)
        XCTAssertTrue(lines.contains("go clicked 1"), lines)
        print("AGENT-METRIC bridge.real.mcp.console replyBytes=\(console.resultText.utf8.count)")

        // screenshot: a resource link whose blob is a real PNG of the page.
        let shot = try required(await client.call("screenshot"))
        XCTAssertFalse(shot.isToolError, shot.resultText)
        let uri = try XCTUnwrap(shot.blocks(ofType: "resource_link").first?["uri"] as? String, shot.resultText)
        let readShot = await client.request("resources/read", ["uri": uri])
        let contents = ((readShot?["result"] as? [String: Any])?["contents"] as? [[String: Any]]) ?? []
        XCTAssertEqual(contents.first?["mimeType"] as? String, "image/png")
        let png = try XCTUnwrap((contents.first?["blob"] as? String).flatMap { Data(base64Encoded: $0) }, "a base64 blob")
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], "PNG signature")
        XCTAssertGreaterThan(png.count, 1_000, "a real picture, not a placeholder")
        let width = png.count >= 24 ? png[16..<20].reduce(0) { $0 << 8 | Int($1) } : 0
        let height = png.count >= 24 ? png[20..<24].reduce(0) { $0 << 8 | Int($1) } : 0
        XCTAssertGreaterThan(width, 100)
        XCTAssertGreaterThan(height, 100)
        XCTAssertLessThanOrEqual(width, 1_280, "scaled to ≤ 1,280 px")
        XCTAssertTrue(shot.resultText.hasPrefix("screenshot \(width)x\(height) px, \(png.count) bytes"), shot.resultText)
        print("AGENT-METRIC bridge.real.mcp.screenshot pngBytes=\(png.count) size=\(width)x\(height)")

        // Hard block: typing into the password field is refused before any key reaches the page.
        let password = try required(await client.call("type", ["ref": secret2, "text": "hunter2"]))
        XCTAssertTrue(password.isToolError, password.resultText)
        XCTAssertTrue(password.resultText.hasPrefix("blocked:"), password.resultText)
        let pwState = try await pageValue(tabNow, "document.getElementById('pw').value.length + '|' + (window.pwEvents || 0)") as? String
        XCTAssertEqual(pwState, "0|0", "no character and no key event reached the password field")
        let fillPassword = try required(await client.call("fill", ["fields": [["ref": name2, "value": "x"], ["ref": secret2, "value": "y"]]]))
        XCTAssertTrue(fillPassword.isToolError, fillPassword.resultText)
        XCTAssertTrue(fillPassword.resultText.hasPrefix("blocked:"), fillPassword.resultText)
        let afterFill = try await pageValue(tabNow, "document.querySelector('[name=name]').value + '|' + document.getElementById('pw').value.length") as? String
        XCTAssertEqual(afterFill, "Batch|0", "a fill with a password field changes nothing")

        // Hard block: an ungranted cross-origin navigate asks; denied, nothing is loaded.
        let other = fixtureServer.secondaryBaseURL.appendingPathComponent("bridge/real").absoluteString
        let otherID = client.send("tools/call", ["name": "navigate", "arguments": ["url": other]])
        try await pressGrantCard("aere.agentGrant.deny")
        let refused = try required(await client.response(otherID, timeout: 15)?["result"] as? [String: Any])
        XCTAssertTrue(refused.isToolError, refused.resultText)
        XCTAssertTrue(refused.resultText.hasPrefix("notGranted:"), refused.resultText)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: BridgeRealPages.page, origin: .secondary), 0, "nothing was loaded")
        XCTAssertEqual(tabNow.state.currentItemURL.flatMap { AgentOrigin.string(of: $0) }, originA, "the tab stayed on the granted page")
    }

    // MARK: Command line

    /// `aere navigate` / `aere read` / `aere click <ref>` / `aere batch file.json` on the real page.
    func testRealDriverThroughCommandLine() async throws {
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways(cliClientID, name: "Aere Browser Dev (aere command line)")

        let navigate = try await runCLI(["navigate", fixtureURL(BridgeRealPages.page).absoluteString])
        XCTAssertEqual(navigate.code, 0, navigate.stderr)
        XCTAssertTrue(navigate.stdout.hasPrefix("ok navigate"), navigate.stdout)

        var started = Date()
        let read = try await runCLI(["read"])
        let readMs = milliseconds(since: started)
        XCTAssertEqual(read.code, 0, read.stderr)
        let snapshot = try XCTUnwrap(untrustedBody(read.stdout), read.stdout)
        let go = try XCTUnwrap(realRef("button", "Go", in: snapshot), snapshot)
        let name = try XCTUnwrap(realRef("textbox", "Name", in: snapshot), snapshot)
        let colour = try XCTUnwrap(realRef("combobox", "Colour", in: snapshot), snapshot)
        print("AGENT-METRIC bridge.real.cli.read roundTripMs=\(readMs) replyBytes=\(read.stdout.utf8.count)")

        started = Date()
        let click = try await runCLI(["click", go])
        let clickMs = milliseconds(since: started)
        XCTAssertEqual(click.code, 0, click.stderr)
        XCTAssertTrue(click.stdout.hasPrefix("ok click \(go)"), click.stdout)
        XCTAssertTrue(click.stdout.contains("Clicked 1"), "the diff shows the change: \(click.stdout)")
        print("AGENT-METRIC bridge.real.cli.click roundTripMs=\(clickMs) replyBytes=\(click.stdout.utf8.count)")
        let sawClick = await waitUntil(timeout: 5) { self.fixtureServer.requestCount(matchingPath: BridgeRealPages.clicked) == 1 }
        XCTAssertTrue(sawClick, "the click reached the page")

        // batch from a file: type + select + Enter in the name field submits the form.
        let steps = #"{"steps":[{"tool":"type","ref":"\#(name)","text":"Cli"},{"tool":"select","ref":"\#(colour)","values":["Green"]},"#
            + #"{"tool":"click","ref":"\#(name)"},{"tool":"key","key":"Enter"}]}"#
        try steps.write(to: tempHome.appendingPathComponent("real-steps.json"), atomically: true, encoding: .utf8)
        let batch = try await runCLI(["batch", "real-steps.json"])
        XCTAssertEqual(batch.code, 0, batch.stderr)
        XCTAssertTrue(batch.stdout.hasPrefix("ok batch"), batch.stdout)
        let submitted = await waitUntil(timeout: 5) { !self.submittedQueries().isEmpty }
        XCTAssertTrue(submitted, "the batch's Enter submitted the form")
        XCTAssertEqual(submittedQueries().first, "name=Cli&city=&colour=Green")

        // The page after the batch: read through the command line shows the submitted page.
        let after = try await runCLI(["read"])
        XCTAssertEqual(after.code, 0, after.stderr)
        XCTAssertTrue(after.stdout.contains("Submitted"), after.stdout)

        // A stale ref (the old document's) is an actionable error, exit 1.
        let stale = try await runCLI(["click", go])
        XCTAssertEqual(stale.code, 1, stale.stdout)
        XCTAssertTrue(stale.stderr.hasPrefix("staleRef:"), stale.stderr)
    }

    /// (2026-12-22, fewer calls) `browser_act` with the real driver: a call before there is a tab says what the person has
    /// open, `navigate` answers with the page, elements are called by name (a password field still refuses), a picture
    /// comes in the answer.
    func testBrowserActNeedsFewerCalls() async throws {
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        func act(_ command: String, _ args: [String] = []) async throws -> [String: Any] {
            try required(await client.call(AgentMCPTools.actTool, ["command": command, "args": args]))
        }

        let early = try await act("read")
        XCTAssertTrue(early.isToolError, early.resultText)
        XCTAssertTrue(early.resultText.hasPrefix("noSuchTab:"), early.resultText)
        XCTAssertTrue(early.resultText.contains("or page for the one the user has in front"), early.resultText)
        XCTAssertGreaterThan(early.resultText.split(separator: "\n").count, 1, "what is open comes along: \(early.resultText)")

        let navigate = try await act("navigate", [fixtureURL(BridgeRealPages.page).absoluteString])
        XCTAssertFalse(navigate.isToolError, navigate.resultText)
        XCTAssertTrue(navigate.resultText.hasPrefix("ok navigate"), navigate.resultText)
        let page = try XCTUnwrap(untrustedBlocks(navigate.resultText).last?.body, navigate.resultText)
        XCTAssertNotNil(realRef("button", "Go", in: page), "the page comes with the answer: \(navigate.resultText)")

        let click = try await act("click", ["button \"Go\""])
        XCTAssertFalse(click.isToolError, click.resultText)
        XCTAssertTrue(click.resultText.contains("Clicked 1"), click.resultText)
        let fill = try await act("fill", ["Name=Ada", "City=Paris"])
        XCTAssertFalse(fill.isToolError, fill.resultText)
        let tab = try await realAgentTab()
        let filled = try await pageValue(tab, "[document.querySelector('[name=name]').value, document.querySelector('[name=city]').value].join('|')") as? String
        XCTAssertEqual(filled, "Ada|Paris")
        let password = try await act("type", ["Secret", "hunter2"])
        XCTAssertTrue(password.isToolError && password.resultText.hasPrefix("blocked:"), password.resultText)
        let missing = try await act("click", ["button \"Teleport\""])
        XCTAssertTrue(missing.isToolError && missing.resultText.hasPrefix("staleRef:"), missing.resultText)

        let shot = try await act("screenshot")
        XCTAssertEqual(shot.blocks(ofType: "image").count, 1, shot.resultText)
    }

    /// (2026-12-23) The first read of a session means the page the user has in front: its address opens in a tab of the session's
    /// own, only where the agent could have opened and read it without a question. The user's tab is never touched.
    func testTheFirstReadOpensTheUsersAddress() async throws {
        try useRealDriver()
        try await startAgents()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        func read(_ args: [String] = []) async throws -> [String: Any] {
            try required(await client.call(AgentMCPTools.actTool, ["command": "read", "args": args]))
        }
        func expectRefused(_ why: String) async throws {
            let reply = try await read()
            XCTAssertTrue(reply.isToolError && reply.resultText.hasPrefix("noSuchTab:"), "\(why): \(reply.resultText)")
            XCTAssertTrue(reply.resultText.contains("Tab in front"), "\(why): \(reply.resultText)")
            XCTAssertNil(AgentSafety.shared?.presenter.shownCard, "\(why): nobody is asked")
        }
        let page = fixtureURL(BridgeRealPages.page).absoluteString
        _ = try await openTabAndWait(URL(string: page)!)
        try await expectRefused("a site the user hasn't allowed")
        try await grantFixtureOrigin()
        _ = try await openTabAndWait(URL(string: page + "?token=abc")!)
        try await expectRefused("an address with a query, which is never told")
        XCTAssertFalse(fixtureServer.recordedRequests.filter { $0.path == BridgeRealPages.page }.count > 2, "no tab of the agent's opened")

        let opened = try await openTabAndWait(URL(string: page + "#part")!)
        let front = try XCTUnwrap(opened as? WebKitTab)
        let first = try await read()
        XCTAssertFalse(first.isToolError, first.resultText)
        XCTAssertTrue(first.resultText.hasPrefix(AgentMCPServer.openedUsersAddress), first.resultText)
        XCTAssertTrue(first.resultText.contains("ok navigate \(page) "), first.resultText)
        let body = try XCTUnwrap(untrustedBlocks(first.resultText).last?.body, first.resultText)
        XCTAssertNotNil(realRef("button", "Go", in: body), "the page comes with the answer: \(first.resultText)")
        let own = try await realAgentTab()
        XCTAssertNotEqual(own.id, front.id)
        XCTAssertFalse(front.isAgentControlled, "the user's own tab stays theirs")
        let second = try await read()
        XCTAssertFalse(second.isToolError || second.resultText.contains(AgentMCPServer.openedUsersAddress), second.resultText)
    }

    /// A first `page` on a site the agent may open does the same instead of a card nobody may be there to answer. The second one
    /// asks for the person's own tab, and so does the first where the address isn't all of it (something after a #).
    func testTheFirstPageOpensTheUsersAddress() async throws {
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        useAgentKey(name: "Claude Code", always: true)
        let page = fixtureURL(BridgeRealPages.page).absoluteString
        for (address, asks) in [(page, false), (page + "#part", true)] {
            let opened = try await openTabAndWait(URL(string: address)!)
            let front = try XCTUnwrap(opened as? WebKitTab)
            let client = try mcpClient()
            _ = await client.initialize()
            if !asks {
                let first = try required(await client.call(AgentMCPTools.actTool, ["command": "page", "args": [String]()]))
                XCTAssertTrue(first.resultText.hasPrefix(AgentMCPServer.openedInsteadOfPage), first.resultText)
                let body = try XCTUnwrap(untrustedBlocks(first.resultText).last?.body, first.resultText)
                XCTAssertNotNil(realRef("button", "Go", in: body), "the page comes with the answer: \(first.resultText)")
                XCTAssertFalse(front.isAgentControlled, "the user's own tab stays theirs")
                XCTAssertNil(AgentSafety.shared?.presenter.shownCard, "nobody is asked")
            }
            let id = client.send("tools/call", ["name": AgentMCPTools.actTool, "arguments": ["command": "page", "args": [String]()]])
            let presenter = try XCTUnwrap(AgentSafety.shared?.presenter)
            _ = await waitUntil(timeout: 10) { presenter.shownCard != nil }
            XCTAssertEqual(presenter.shownCard?.question, .userPage(origin: originA), address)
            try await pressGrantCard("aere.agentGrant.deny")
            let refused = try required(await client.response(id, timeout: 15)?["result"] as? [String: Any])
            XCTAssertTrue(refused.isToolError && refused.resultText.hasPrefix("notGranted:"), "\(address): \(refused.resultText)")
        }
    }

    /// (Review) Stop while that address still opens ends the call; it doesn't bring up the question about the person's tab.
    func testStoppingTheFirstPageAsksNothing() async throws {
        let path = "/bridge/slow"
        fixtureServer.registerRoute(path) { _ in .html("<!doctype html><title>Slow</title><p>Hello</p>") }
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        useAgentKey(name: "Claude Code", always: true)
        let client = try mcpClient()
        _ = await client.initialize()
        _ = try await openTabAndWait(fixtureURL(path))
        fixtureServer.registerRoute(path) { _ in
            LocalHTTPFixtureServer.HTTPResponse(body: Data("<!doctype html><title>Slow</title><p>Hello</p>".utf8), delay: 20)
        }
        let shown = AgentSafety.shared?.presenter.shownCount
        let id = client.send("tools/call", ["name": AgentMCPTools.actTool, "arguments": ["command": "page", "args": [String]()]])
        let asked = await waitUntil(timeout: 10) { self.fixtureServer.requestCount(matchingPath: path) == 2 }
        XCTAssertTrue(asked, "the agent's tab is loading")
        let sessionID = try XCTUnwrap(AgentMCPServer.liveServers.first?.session?.id)
        try XCTUnwrap(AgentSessionManager.shared.sessions[sessionID]).stop()
        let reply = try required(await client.response(id, timeout: 15)?["result"] as? [String: Any])
        XCTAssertTrue(reply.isToolError && reply.resultText.hasPrefix("paused:"), reply.resultText)
        XCTAssertEqual(AgentSafety.shared?.presenter.shownCount, shown, "nobody is asked")
    }

    /// (Review) The person is signed in, the agent's tab isn't, and the site sends it to a sign-in elsewhere: nobody asked to go
    /// there, so no card comes up, the tab goes, and the agent hears what the person has open. That was the only try.
    func testTheFirstReadNeverAsksAboutARedirect() async throws {
        let path = "/bridge/dashboard", elsewhere = fixtureServer.secondaryBaseURL.absoluteString + "/bridge/sign-in"
        fixtureServer.registerRoute("/bridge/sign-in") { _ in .html("<!doctype html><title>Sign In</title><p>Who are you?</p>") }
        fixtureServer.registerRoute(path) { _ in .html("<!doctype html><title>Dashboard</title><p>Hello</p>") }
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        _ = try await openTabAndWait(fixtureURL(path))
        fixtureServer.registerRoute(path) { _ in .html("", statusCode: 302, statusText: "Found", headers: ["Location": elsewhere]) }
        let shown = AgentSafety.shared?.presenter.shownCount
        for round in 1...2 {
            let reply = try required(await client.call(AgentMCPTools.actTool, ["command": "read", "args": [String]()]))
            XCTAssertTrue(reply.isToolError && reply.resultText.hasPrefix("noSuchTab:"), "\(round): \(reply.resultText)")
            XCTAssertTrue(reply.resultText.contains("Tab in front"), "\(round): \(reply.resultText)")
        }
        XCTAssertEqual(AgentSafety.shared?.presenter.shownCount, shown, "nobody is asked")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/bridge/sign-in"), 0)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: path), 2, "the person's load and one try")
        let session = try XCTUnwrap(AgentMCPServer.liveServers.first?.session)
        let tabs = try await session.tabs()
        XCTAssertFalse(tabs.contains(where: \.isAgentControlled), "the tab is gone")
    }

    /// (Play-test) An agent that quits while its upload card is up: the card goes, so a late Allow can't send the file.
    func testAnUploadCardGoesWhenItsAgentQuits() async throws {
        let path = "/bridge/upload"
        fixtureServer.registerRoute(path) { _ in
            .html("<!doctype html><title>Upload</title><label>Resume <input type=\"file\" id=\"up\"></label>")
        }
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        useAgentKey(name: "Claude Code", always: true)
        let file = tempHome.appendingPathComponent("resume.txt")
        try Data("hello".utf8).write(to: file)
        let client = try mcpClient()
        _ = await client.initialize()
        _ = await client.call("navigate", ["url": fixtureURL(path).absoluteString])
        let tab = try await realAgentTab()
        client.send("tools/call", ["name": AgentMCPTools.actTool, "arguments": ["command": "select", "args": ["Resume", file.path]]], id: 41)
        let asked = await waitUntil(timeout: 10) { AgentSafety.shared?.presenter.shownCard != nil }
        XCTAssertTrue(asked, "the card comes up")
        let page = try XCTUnwrap(tab.webView)
        client.helper.closeInput()
        let gone = await waitUntil(timeout: 10) { AgentSafety.shared?.presenter.pendingCount == 0 }
        XCTAssertTrue(gone, "the card goes with the agent")
        let files = try await evaluateJavaScript("document.getElementById('up').files.length", in: page) as? Int
        XCTAssertEqual(files, 0)
        let code = await waitForExit(client.helper, timeout: 30)
        XCTAssertEqual(code, 0, client.helper.stderrText)
    }

    /// (Review 2) The same from a script, after the page has loaded and the read has begun. Once the agent goes on with that tab
    /// itself, its page can ask again.
    func testTheFirstReadNeverAsksAboutAScriptThatLeaves() async throws {
        let path = "/bridge/app", elsewhere = fixtureServer.secondaryBaseURL.absoluteString + "/bridge/sign-in"
        fixtureServer.registerRoute("/bridge/sign-in") { _ in .html("<!doctype html><title>Sign In</title><p>Who are you?</p>") }
        fixtureServer.registerRoute(path) { _ in .html("<!doctype html><title>App</title><p>Hello</p>") }
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        _ = try await openTabAndWait(fixtureURL(path))
        fixtureServer.registerRoute(path) { _ in
            .html("<!doctype html><title>App</title><p>Loading…</p><button onclick=\"location = '\(elsewhere)'\">Leave</button>"
                + "<script>setTimeout(function () { window.left = true; location = '\(elsewhere)' }, 200)</script>")
        }
        let shown = AgentSafety.shared?.presenter.shownCount
        let first = try required(await client.call(AgentMCPTools.actTool, ["command": "read", "args": [String]()]))
        XCTAssertTrue(first.resultText.hasPrefix(AgentMCPServer.openedUsersAddress), first.resultText)
        let tab = try await realAgentTab()
        let left = await waitUntilAsync(timeout: 5) {
            (try? await self.evaluateJavaScript("window.left === true", in: try XCTUnwrap(tab.webView)) as? Bool) == true
        }
        XCTAssertTrue(left, "the page tried to leave")
        XCTAssertEqual(AgentSafety.shared?.presenter.shownCount, shown, "nobody is asked")
        XCTAssertEqual(tab.state.title, "App")

        let body = try XCTUnwrap(untrustedBlocks(first.resultText).last?.body, first.resultText)
        let leave = try XCTUnwrap(realRef("button", "Leave", in: body), body)
        let click = Task { @MainActor in await client.call(AgentMCPTools.actTool, ["command": "click", "args": [leave]]) }
        let asked = await waitUntil(timeout: 5) { AgentSafety.shared?.presenter.shownCard != nil }
        XCTAssertTrue(asked, "the agent's own click asks as ever")
        AgentSafety.shared?.presenter.cancelAll()
        _ = await click.value
    }

    /// (Review) A batch step gets the checks of a call of its own when it runs: on a checkout page the click before it opened, the
    /// person is asked, and nothing is pressed without their OK.
    func testABatchCantNameItsWayIntoACheckout() async throws {
        fixtureServer.registerRoute("/bridge/shop") { _ in
            .html("""
            <!doctype html><html><head><title>Bridge Shop</title></head><body><script>
            function add(name, work) { var b = document.createElement('button'); b.textContent = name; b.onclick = work; document.body.appendChild(b) }
            window.ordered = 0;
            add('Show details', function () { add('Add a note', function () { window.noted = 1 }) });
            add('Go to checkout', function () { history.pushState(null, '', '/checkout'); add('Place order', function () { window.ordered = 1 }) });
            </script></body></html>
            """)
        }
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        _ = try required(await client.call("navigate", ["url": fixtureURL("/bridge/shop").absoluteString]))
        let tab = try await realAgentTab()
        func click(_ names: String...) async throws -> String {
            let steps = names.map { ["tool": "click", "ref": "button \"\($0)\""] }
            return try required(await client.call("batch", ["steps": steps])).resultText
        }
        let fine = try await click("Show details", "Add a note")
        XCTAssertTrue(fine.hasPrefix("ok batch"), fine)
        let noted = try await pageValue(tab, "window.noted") as? Int
        XCTAssertEqual(noted, 1)
        /// The same steps with the person's answer to the card the second one raises.
        func order(_ answer: String) async throws -> String {
            let pending = PendingReply<String>()
            let call = Task { @MainActor in pending.value = try await click("Go to checkout", "Place order") }
            let presenter = try XCTUnwrap(AgentSafety.shared?.presenter)
            _ = await waitUntil(timeout: 15) { presenter.shownCard != nil }
            XCTAssertEqual(presenter.shownCard?.question, AgentOrigin.string(of: fixtureURL("/")).map { .checkout(origin: $0) })
            try await pressGrantCard(answer)
            try await call.value
            return try XCTUnwrap(pending.value)
        }
        let refused = try await order("aere.agentGrant.deny")
        XCTAssertTrue(refused.contains("batch step 2 of 2") && refused.contains("didn't allow this checkout"), refused)
        // The reply names the step in the agent's own words; that is all it may say of the button.
        let ownWords = "(click button \"Place order\")"
        XCTAssertTrue(refused.contains(ownWords), refused)
        XCTAssertFalse(refused.replacingOccurrences(of: ownWords, with: "").contains("Place order"),
                       "nothing of the page they didn't allow: \(refused)")
        let ordered = try await pageValue(tab, "window.ordered") as? Int
        XCTAssertEqual(ordered, 0, "nothing was ordered: \(refused)")
        // Nor does a wrong name there tell what the page has.
        let peeking = PendingReply<[String: Any]>()
        let call = Task { @MainActor in peeking.value = await client.call("click", ["ref": "Place an order"]) }
        try await pressGrantCard("aere.agentGrant.deny")
        await call.value
        let peek = try XCTUnwrap(peeking.value)
        XCTAssertTrue(peek.isToolError && peek.resultText.hasPrefix("notGranted:"), peek.resultText)
        XCTAssertFalse(peek.resultText.contains("Place order"), peek.resultText)
        // With their OK the order goes through.
        _ = try required(await client.call("navigate", ["url": fixtureURL("/bridge/shop").absoluteString]))
        let done = try await order("aere.agentGrant.allow")
        XCTAssertTrue(done.hasPrefix("ok batch"), done)
        let placed = try await pageValue(tab, "window.ordered") as? Int
        XCTAssertEqual(placed, 1, done)
    }

    /// A list that reuses its rows: once the first is deleted, the second's button belongs to the third.
    func testABatchNeverActsOnARowThatChangedUnderIt() async throws {
        fixtureServer.registerRoute("/bridge/rows") { _ in
            .html("""
            <!doctype html><html><head><title>Rows</title></head><body><ul><li><span></span><button>Delete</button></li>
            <li><span></span><button>Delete</button></li><li><span></span><button>Delete</button></li></ul><button>Refresh</button><button>Pay</button><script>
            window.left = ['Apples', 'Bananas', 'Cherries'];
            var rows = document.querySelectorAll('li');
            function draw() { rows.forEach(function (row, i) { row.hidden = i >= left.length; row.firstElementChild.textContent = left[i] || '' }) }
            rows.forEach(function (row, i) { row.lastElementChild.onclick = function () { left.splice(i, 1); draw() } });
            draw();
            var pay = document.querySelectorAll('ul ~ button');
            pay[0].onclick = function () { if (window.paid === undefined) { window.paid = 0; var b = document.createElement('button'); b.textContent = 'Pay'; b.onclick = function () { paid = 100 }; document.body.appendChild(b) } };
            pay[1].onclick = function () { window.paid += 1 };
            </script></body></html>
            """)
        }
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        _ = try required(await client.call("navigate", ["url": fixtureURL("/bridge/rows").absoluteString]))
        let tab = try await realAgentTab()
        func click(_ names: String...) async throws -> String {
            try required(await client.call("batch", ["steps": names.map { ["tool": "click", "ref": $0] }])).resultText
        }
        func left() async throws -> String? { try await pageValue(tab, "window.left.join()") as? String }
        let refused = try await click("\"Delete\" in \"Apples\"", "\"Delete\" in \"Bananas\"")
        XCTAssertTrue(refused.contains("batch step 2 of 2") && refused.contains("changed what"), refused)
        var now = try await left()
        XCTAssertEqual(now, "Bananas,Cherries")
        // What an earlier step left alone is still pressed.
        let fine = try await click("button \"Refresh\"", "\"Delete\" in \"Cherries\"")
        XCTAssertTrue(fine.hasPrefix("ok batch"), fine)
        now = try await left()
        XCTAssertEqual(now, "Bananas")
        // Nor does a second button of that name, which the first step brought, take the first one's place or stop it.
        _ = try required(await client.call("navigate", ["url": fixtureURL("/bridge/rows").absoluteString]))
        let paid = try await click("button \"Refresh\"", "button \"Pay\"")
        XCTAssertTrue(paid.hasPrefix("ok batch"), paid)
        let sum = try await pageValue(tab, "window.paid") as? Int
        XCTAssertEqual(sum, 1)
    }

    /// (2026-12-22) A CSV export opened by the agent comes back line by line, and `find` searches its rows.
    func testNavigateReadsACSVExport() async throws {
        let rows = (1...300).map { "\($0),Person \($0),\($0 * 3)" }.joined(separator: "\n")
        fixtureServer.registerRoute("/bridge/export.csv") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "text/csv", headers: ["Content-Disposition": "attachment"],
                                                body: Data("id,name,total\n\(rows)\n".utf8))
        }
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        func act(_ command: String, _ args: String...) async throws -> String {
            try required(await client.call(AgentMCPTools.actTool, ["command": command, "args": args])).resultText
        }
        let page = try await act("navigate", fixtureURL("/bridge/export.csv").absoluteString)
        XCTAssertTrue(page.contains("id,name,total\n1,Person 1,3\n2,Person 2,6\n"), page)
        XCTAssertTrue(page.contains("301 lines, showing 100 (more: x"), page)
        let whole = try await act("read", "--mode", "text")
        XCTAssertTrue(whole.contains("\n300,Person 300,900"), String(whole.suffix(200)))
        let found = try await act("find", "Person 250")
        XCTAssertTrue(found.contains("250,Person 250,750"), found)
    }

    /// (2026-12-23) A script works with the whole page and with rows; what it prints as it is stays short, and a script that
    /// fails says what it had already done.
    func testScriptsWorkWithTheWholePage() async throws {
        fixtureServer.registerRoute("/bridge/invoices") { _ in
            let rows = (1...400).map { "<tr><td>INV-\($0)</td><td>\($0 % 4 == 0 ? "Late" : "Paid")</td></tr>" }.joined()
            return .html("""
            <!doctype html><html><head><title>Invoices</title></head><body><main><h1>Invoices</h1>
            <table><tr><th>Number</th><th>Status</th></tr>\(rows)</table><button onclick="this.textContent = 'Sent'">Remind</button></main></body></html>
            """)
        }
        try useRealDriver()
        try await startAgents()
        try await grantFixtureOrigin()
        useAgentKey(name: "Aere Browser Dev (aere command line)", always: true, via: "cli")
        let open = "aere.navigate(\(String(reflecting: fixtureURL("/bridge/invoices").absoluteString)));"
        let ran = try await runCLI(["script", "-e", """
        \(open)
        const page = aere.read();
        print("late in the page", page.split("\\n").filter((l) => l.includes("Late")).length);
        const late = aere.rows().filter((r) => r.Status === "Late");
        print("late rows", late.length, late[9].Number);
        print("Page: " + page);
        """])
        XCTAssertEqual(ran.code, 0, ran.stderr)
        XCTAssertTrue(ran.stdout.contains("late in the page 100") && ran.stdout.contains("late rows 100 INV-40"), ran.stdout)
        XCTAssertTrue(ran.stdout.contains("401 items, showing 8 (more: L"), "printed as it is: short\n\(ran.stdout)")
        XCTAssertFalse(ran.stdout.contains("INV-39"), ran.stdout)
        XCTAssertEqual(ran.stdout.components(separatedBy: "<untrusted nonce=").count, 2, "one fence around all of it\n\(ran.stdout)")

        // It ends on what navigate said: the page comes along.
        let opened = try await runCLI(["script", "-e", "return " + open])
        XCTAssertTrue(opened.stdout.contains("ok navigate") && opened.stdout.contains("button \"Remind\""), opened.stdout)

        let failed = try await runCLI(["script", "-e", """
        \(open)
        aere.click('button "Remind"');
        aere.read();
        aere.click('button "Not there"');
        """])
        XCTAssertEqual(failed.code, 1)
        XCTAssertTrue(failed.stderr.hasPrefix("Script failed at line 4: staleRef"), failed.stderr)
        XCTAssertTrue(failed.stderr.contains("Already done before that: navigate, click."), failed.stderr)

        // An error of Aere's that the script put page text into is fenced like the script's own.
        let rethrown = try await runCLI(["script", "-e", #"try { aere.click("Nowhere") } catch (e) { e.message += "\nPage: " + aere.read(); throw e }"#])
        XCTAssertEqual(rethrown.code, 1)
        let fence = try XCTUnwrap(rethrown.stderr.range(of: "<untrusted nonce="), rethrown.stderr)
        XCTAssertTrue(rethrown.stderr[fence.upperBound...].contains("Invoices"), rethrown.stderr)
        XCTAssertFalse(rethrown.stderr[..<fence.lowerBound].contains("Invoices"), rethrown.stderr)
    }
}
