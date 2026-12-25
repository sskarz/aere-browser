@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 5, pane-ui) Chatting in the pane with real clicks and keys: picking an agent, typing and Return, the
/// streamed answer (gathered per frame), thoughts and tools condensed to one line and expanded by a click, the plan,
/// the permission card (early presses ignored, a real click answers, Esc cancels), Stop / Esc, the context chips
/// (address + title by default; page text, selection and tabs for one message; never a typed password; audited by
/// size), and closing the chat / pane / Agents ending the agent's process, key and session.
extension AgentPaneE2ETests {
    func testPaneChatStreamsCondensesToolsAndShowsThePlan() async throws {
        let rig = paneRig()
        rig.launcher.chunkDelay = 0.002
        // The drawing clock stands still until the test draws: the answer is only two chunks, so on a busy Mac a frame of
        // its own passed for each. From before the chat exists, so no earlier frame is still on its way.
        AgentPaneChat.flushDelay = 3_600
        let (controller, window) = try paneWindow()
        let page = try await openTabAndWait(fixtureURL("/pane/page"))
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        XCTAssertEqual(pane.mode, .chat)
        XCTAssertTrue(window.firstResponder === pane.composer, "the composer has the focus after picking")
        let sessionID = try XCTUnwrap(chat.openSessionID)
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions[sessionID])
        XCTAssertEqual(session.agent.kind, .pane, "the chat is a pane session")
        XCTAssertEqual(rig.launcher.serversIssued, [sessionID], "the agent got the chat's own MCP server")
        XCTAssertNotNil(rig.keys.issued[sessionID])
        XCTAssertEqual(client.sessionOptions?.mcpServer.environment["AERE_SESSION_KEY"], rig.keys.issued[sessionID])

        // Typed + Return.
        chat.flush()
        let drawnBefore = chat.flushCount, chunksBefore = chat.chunkCount
        try await paneSend("hello pane", controller: controller, window: window)
        let finished = await paneWaitTurn(controller)
        XCTAssertTrue(finished)
        XCTAssertGreaterThanOrEqual(chat.chunkCount - chunksBefore, 2, "the answer came in pieces")
        XCTAssertEqual(chat.flushCount, drawnBefore, "a chunk waits for the next frame, it isn't drawn by itself")
        AgentPaneChat.flushDelay = 1.0 / 60
        chat.flush()
        XCTAssertEqual(chat.flushCount, drawnBefore + 1, "one frame draws every chunk that waited")
        let text = paneTranscriptText(controller)
        XCTAssertTrue(text.contains("U: hello pane"), text)
        XCTAssertTrue(text.contains("A: You said: hello pane."), text)
        XCTAssertTrue(pane.composer.string.isEmpty, "the composer empties after sending")
        // (2026-12-12) Nothing is spoonfed: the agent asks for the page through its tools.
        XCTAssertFalse(client.allSentText.contains(fixtureURL("/pane/page").absoluteString))
        XCTAssertFalse(client.allSentText.contains("quick brown fox"), "no page text goes with the message")
        _ = page

        // ⇧Return makes a new line, Return sends.
        window.makeFirstResponder(pane.composer)
        driver.typeKeys("line one", in: window)
        driver.pressKey("\r", keyCode: 36, modifiers: .shift, in: window)
        XCTAssertTrue(pane.composer.string.contains("\n"), "⇧Return adds a line")
        pane.composer.string = ""
        // (2026-12-22) In a numbered list it adds the next number.
        driver.typeKeys("1. line one", in: window)
        driver.pressKey("\r", keyCode: 36, modifiers: .shift, in: window)
        driver.typeKeys("line two", in: window)
        XCTAssertEqual(pane.composer.string, "1. line one\n2. line two")
        pane.composer.string = ""

        // Tools and thoughts: one line, expanded by a click; the plan as a checklist.
        try await paneSend("[tools] look", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        chat.flush()  // its rows come with the next frame: don't race it on a busy Mac
        let activityEntry = try XCTUnwrap(chat.entries.first { if case .activity = $0.kind { true } else { false } })
        guard case .activity(let activity) = activityEntry.kind else { return XCTFail("no activity") }
        XCTAssertEqual(activity.tools.count, 3)
        XCTAssertTrue(activity.summary.hasPrefix("Read a file, used 2 tools · thought "), activity.summary)
        let row = try XCTUnwrap(pane.transcript.activityRow(activityEntry.id))
        XCTAssertEqual(row.toggle.accessibilityValue() as? String, "collapsed")
        let toggle = try paneFind("aere.agentPane.activity.\(activityEntry.id)", in: window)
        paneClick(toggle, in: window)
        XCTAssertEqual(row.toggle.accessibilityValue() as? String, "expanded")
        let details = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.activityDetails.\(activityEntry.id)", in: window))
        let detailsText = (details.accessibilityValue() as? String) ?? ""
        XCTAssertTrue(detailsText.contains("Read the page"), detailsText)
        XCTAssertTrue(detailsText.contains("heading “Fixture”"), "a tool's output shows when expanded")
        XCTAssertTrue(detailsText.contains("Looking at the page."))
        XCTAssertTrue(paneTranscriptText(controller).contains("A: Done with tools."))
        let plan = try paneFind("aere.agentPane.plan", in: window)
        XCTAssertFalse(plan.isHidden)
        XCTAssertEqual(plan.accessibilityValue() as? String, "1/3")
        await paneSnapshot(window, "agent-pane-chat-light")
        _ = client
    }

    func testPanePermissionCardIsGuardedAndEscCancels() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)

        try await paneSend("[ask] may I", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { pane.permissionCard != nil }
        let card = try XCTUnwrap(pane.permissionCard)
        XCTAssertFalse(card.acceptsFirstResponder)
        XCTAssertFalse(window.firstResponder === card)
        let allow = try paneFind("aere.agentPane.permission.allow_once", in: window)
        XCTAssertNotNil(driver.findView(identifier: "aere.agentPane.permission.reject_once", in: window))
        // A press in the first half second is ignored (the card may have appeared under the pointer).
        paneClick(allow, in: window)
        XCTAssertEqual(card.ignoredEarlyPresses, 1)
        XCTAssertNotNil(chat.pendingPermission, "the early press didn't answer")
        // Return doesn't answer either.
        driver.pressReturn(in: window)
        XCTAssertNotNil(chat.pendingPermission)
        await paneSnapshot(window, "agent-pane-permission")
        try await Task.sleep(nanoseconds: 600_000_000)
        paneClick(allow, in: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(client.answers.last, .selected(optionID: "allow"))
        XCTAssertTrue(paneTranscriptText(controller).contains("A: Answer: allow"))
        XCTAssertNil(pane.permissionCard)

        // Esc while a card is up cancels the turn (the question is answered `cancelled`).
        pane.composer.string = ""
        try await paneSend("[ask] again", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { pane.permissionCard != nil }
        window.makeFirstResponder(nil)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(client.answers.last, .cancelled)
        XCTAssertNil(pane.permissionCard)
        XCTAssertTrue(paneTranscriptText(controller).hasSuffix("N: Stopped."), paneTranscriptText(controller))

        // A long turn: Stop shows instead of Send; Esc in the composer stops it.
        try await paneSend("[slow] go", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { chat.isRunning && pane.isTurnRunning }
        window.layoutIfNeeded()  // Send / Stop swap in the composer's layout
        let stop = try paneFind("aere.agentPane.stop", in: window)
        XCTAssertFalse(stop.isHidden)
        XCTAssertTrue(try paneFind("aere.agentPane.send", in: window).isHidden)
        XCTAssertTrue(controller.agentPaneController.statusValue == "running")
        window.makeFirstResponder(pane.composer)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        let stopped = await paneWaitTurn(controller)
        XCTAssertTrue(stopped)
        XCTAssertEqual(controller.agentPaneController.escCancels, 2)
        XCTAssertGreaterThanOrEqual(client.cancels, 2)

        // Stop by a click too.
        try await paneSend("[slow] again", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { pane.isTurnRunning }
        paneClick(try paneFind("aere.agentPane.stop", in: window), in: window)
        let stoppedByClick = await paneWaitTurn(controller)
        XCTAssertTrue(stoppedByClick)
    }

    func testPaneContextChipsSendOnceAndNeverFormValues() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let page = try await openTabAndWait(fixtureURL("/pane/page"))
        let other = try await openTabAndWait(fixtureURL("/pane/agent?token=SECRET123#frag"))
        controller.selectTab(id: page.id)
        _ = await waitUntil(timeout: 3) { controller.selectedTabID == page.id }
        let webView = try webView(of: page)
        // A password and a street typed into the page with real keys.
        _ = await waitUntil(timeout: 3) { webView.window != nil }
        // Real keys into each field; wait until WebKit handled them before the next click (lesson #126).
        for (selector, text) in [("#pw", "hunter2secret"), ("#street", "1 Infinite Loop")] {
            let clicked = try await clickElement(selector, in: webView)
            XCTAssertTrue(clicked)
            driver.typeKeys(text, in: window)
            let typed = await waitUntilAsync(timeout: 5) { (try? await self.inputValue(selector, in: page)) == text }
            XCTAssertTrue(typed, "typed into \(selector) by real keys")
        }
        // A selection of the paragraph (focus out of the fields first).
        _ = try await evaluateJavaScript("""
            document.activeElement.blur();
            const r = document.createRange(); r.selectNodeContents(document.getElementById('para'));
            getSelection().removeAllRanges(); getSelection().addRange(r); 0
            """, in: webView)
        _ = other

        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        // (2026-12-12) Nothing rides along by default: no This page / All tabs / History toggles. The agent asks for
        // the page, tabs and history through its MCP tools. Only a selection picked from the page's popup goes.
        XCTAssertTrue(controller.agentPaneController.visibleChips.isEmpty)
        XCTAssertTrue(pane.composerCard.tokens.isEmpty)
        controller.agentPaneController.attachSelection("The quick brown fox reads the agent pane fixture.",
                                                       url: fixtureURL("/pane/page").absoluteString, title: "Pane Fixture")
        XCTAssertEqual(pane.composerCard.tokens.map(\.kind), [.selection])
        await paneSnapshot(window, "agent-pane-chips")
        try await paneSend("with context", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let sent = client.allSentText
        XCTAssertTrue(sent.contains("quick brown fox reads the agent pane fixture"), "the selection went")
        XCTAssertFalse(sent.contains("My open tabs:"), "no tab list")
        XCTAssertFalse(sent.contains("SECRET123"), "nothing from other tabs")
        XCTAssertFalse(sent.contains("hunter2secret"), "never a typed password")
        XCTAssertFalse(sent.contains("1 Infinite Loop"), "never a typed form value")
        XCTAssertTrue(paneTranscriptText(controller).contains("A: You said: with context."), paneTranscriptText(controller))
        // The selection goes once.
        XCTAssertTrue(pane.composerCard.tokens.isEmpty)
        XCTAssertFalse(controller.agentPaneController.visibleChips.contains(.selection))
        // One audit row: kinds and byte counts, not the text.
        let row = try XCTUnwrap(AgentPaneContext.auditedRows.last)
        XCTAssertTrue(row.action.hasPrefix("pane context: "), row.action)
        XCTAssertTrue(row.action.contains("selection("))
        XCTAssertFalse(row.action.contains("quick brown fox"))
        XCTAssertEqual(row.sessionID, controller.agentPaneController.chat?.openSessionID)

        // A selection while the focus is in a field is not read.
        _ = try await evaluateJavaScript("document.getElementById('pw').focus(); document.getElementById('pw').select(); 0", in: webView)
        let selected = await AgentUserContext.selection(in: try XCTUnwrap(page as? WebKitTab))
        XCTAssertNil(selected, "nothing is read from a focused field")

        // The second message carries only the message.
        let before = client.prompts.count
        try await paneSend("second", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(client.prompts.count, before + 1)
        XCTAssertEqual(client.prompts.last?.count, 1, "just the message")
    }

    func testPaneClosingEndsTheAgentProcessKeyAndSession() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let first = try await paneOpenChat(rig, in: controller, window: window)
        let firstSession = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        XCTAssertTrue(first.isAlive)

        // New Chat: the old (empty) chat's process, key and session end; a new chat starts.
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 3) { first.closed }
        XCTAssertTrue(first.closed)
        XCTAssertTrue(rig.keys.revoked.contains(firstSession))
        XCTAssertNil(AgentSessionManager.shared.sessions[firstSession])
        XCTAssertEqual(try paneView(controller).mode, .chat)

        // The pane's ×.
        let second = try await paneOpenChat(rig, in: controller, window: window)
        let secondSession = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        paneClick(try paneFind("aere.agentPane.close", in: window), in: window)
        _ = await waitUntil(timeout: 3) { second.closed }
        XCTAssertTrue(second.closed)
        XCTAssertFalse(controller.isAgentPaneOpen)
        XCTAssertTrue(rig.keys.revoked.contains(secondSession))
        XCTAssertNil(AgentSessionManager.shared.sessions[secondSession])

        // Agents off while a chat runs.
        let third = try await paneOpenChat(rig, in: controller, window: window)
        AereSettings.shared.setAgentsEnabled(false)
        _ = await waitUntil(timeout: 3) { third.closed }
        XCTAssertTrue(third.closed)
        XCTAssertEqual(try paneView(controller).mode, .unavailable)
        XCTAssertTrue(rig.launcher.liveClients.isEmpty, "no agent process is left")
        XCTAssertTrue(AgentSessionManager.shared.sessions.isEmpty)

        // The agent exiting on its own: the chat says so and its session ends.
        AereSettings.shared.setAgentsEnabled(true)
        let fourth = try await paneOpenChat(rig, in: controller, window: window)
        let fourthSession = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        try await paneSend("[exit] now", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) {
            if case .failed = controller.agentPaneController.chat?.phase { return true }
            return false
        }
        XCTAssertTrue(paneTranscriptText(controller).contains("exit 3"), paneTranscriptText(controller))
        XCTAssertNil(AgentSessionManager.shared.sessions[fourthSession])
        XCTAssertTrue(rig.keys.revoked.contains(fourthSession))
        XCTAssertEqual(controller.agentPaneController.statusValue, "failed")
        _ = fourth
    }

    /// (2026-12-12) An error the agent itself reports shows once, in its own words, and the chat stays usable.
    func testPaneAgentErrorShowsOnceInItsOwnWords() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("[agent-error] hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let text = paneTranscriptText(controller)
        let why = "The 'gpt-x' model is not supported when using Codex with a ChatGPT account."
        XCTAssertEqual(text.components(separatedBy: why).count - 1, 1, "shown once: \(text)")
        XCTAssertFalse(text.contains("doesn't understand"), text)
        try await paneSend("hello again", controller: controller, window: window)
        let finished = await paneWaitTurn(controller)
        XCTAssertTrue(finished)
        XCTAssertTrue(paneTranscriptText(controller).contains("A: You said: hello again."))
    }
}
