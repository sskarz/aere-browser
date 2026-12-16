@testable import Aere_Browser
import AereAgentKit
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// (M18 Phase 5, pane-ui) The pane on the REAL path: the real `AgentPaneLauncher` and `AgentPaneKeys`, the fake agent
/// script as a real child process speaking ACP (`AgentPaneFakeACPAgent.py`, acp-client stream), the real socket and the
/// built `aere` helper with the chat's own key, the real session manager, safety and driver. Only the agent's brain is
/// fake (keywords in the message pick its behaviour). Everything a person does is a real key press or click.
extension AgentPaneE2ETests {
    /// Agents on with the socket up, the real launcher in the pane's slots, its choices fixed (no detection process), and
    /// every chat started as the fake agent (pid in `agent.pid`, a new file per chat).
    private func realPaneSetup(scratch: AgentPaneScratch) async throws {
        fixtureServer.registerRoute("/pane/page") { _ in .html(AgentPaneUIFixtures.pageHTML) }
        fixtureServer.registerRoute("/pane/agent") { _ in .html(AgentPaneUIFixtures.agentPageHTML) }
        try await startAgentsForPane(scratch: scratch)
        AgentPaneLauncher.install()
        AgentPaneServices.testChoicesOverride = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: false, unavailableReason: "codex isn't installed",
                                 models: []),
        ]
        var launches = 0
        AgentPaneServices.testLaunchOverride = { [weak self] _ in
            launches += 1
            return try? self?.fakeLaunch(["--pidfile", scratch.path("agent-\(launches).pid")], scratch: scratch)
        }
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPaneFeature.resetForTests()
                AgentPaneServices.resetForTests()
                AgentWatchMode.resetForTests()
            }
        }
    }

    /// ⇧⌘A, then a real click on Claude Code; waits for the chat and returns the agent process's pid.
    private func realOpenChat(_ controller: BrowserWindowController, window: NSWindow, scratch: AgentPaneScratch,
                              number: Int) async throws -> pid_t {
        if !controller.isAgentPaneOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        let pane = try paneView(controller)
        try await panePickAgent(.claude, window: window)
        let ready = await waitUntil(timeout: 15) { controller.agentPaneController.chat?.phase == .ready }
        XCTAssertTrue(ready, "the agent process started: \(paneTranscriptText(controller))")
        let pid = await scratch.awaitPid("agent-\(number).pid")
        return try XCTUnwrap(pid, "the fake agent wrote its pid")
    }

    func testPaneRealProcessStreamsToolsPlanPermissionStopAndEnds() async throws {
        let scratch = try makeScratch()
        try await realPaneSetup(scratch: scratch)
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        let pid = try await realOpenChat(controller, window: window, scratch: scratch, number: 1)
        XCTAssertEqual(kill(pid, 0), 0, "the agent process runs")
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        let sessionID = try XCTUnwrap(chat.openSessionID)
        XCTAssertNotNil(AgentServices.shared.sessions?.openSessionIDs.contains(sessionID))
        let pane = try paneView(controller)

        // Streamed reply.
        try await paneSend("stream please", controller: controller, window: window)
        let streamed = await paneWaitTurn(controller, timeout: 10)
        XCTAssertTrue(streamed)
        XCTAssertTrue(paneTranscriptText(controller).contains("A: Hello, world"), paneTranscriptText(controller))

        // A tool call: one condensed line, expanded by a click.
        try await paneSend("tool time", controller: controller, window: window)
        _ = await paneWaitTurn(controller, timeout: 10)
        let activity = try XCTUnwrap(chat.entries.last { if case .activity = $0.kind { true } else { false } })
        paneClick(try paneFind("aere.agentPane.activity.\(activity.id)", in: window), in: window)
        let details = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.activityDetails.\(activity.id)", in: window))
        let detailsText = (details.accessibilityValue() as? String) ?? ""
        XCTAssertTrue(detailsText.contains("Read a file"), detailsText)
        XCTAssertTrue(paneTranscriptText(controller).contains("A: tool done"))

        // A plan.
        try await paneSend("plan it", controller: controller, window: window)
        _ = await paneWaitTurn(controller, timeout: 10)
        XCTAssertEqual(try paneFind("aere.agentPane.plan", in: window).accessibilityValue() as? String, "1/3")

        // A permission question: an early press is ignored, a later real click answers.
        try await paneSend("permission please", controller: controller, window: window)
        _ = await waitUntil(timeout: 10) { pane.permissionCard != nil }
        let allow = try paneFind("aere.agentPane.permission.allow_once", in: window)
        paneClick(allow, in: window)
        XCTAssertEqual(pane.permissionCard?.ignoredEarlyPresses, 1)
        try await Task.sleep(nanoseconds: 600_000_000)
        paneClick(allow, in: window)
        _ = await paneWaitTurn(controller, timeout: 10)
        XCTAssertTrue(paneTranscriptText(controller).contains("A: permission: allow"), paneTranscriptText(controller))

        // A turn that waits: Esc in the composer cancels it at the agent.
        try await paneSend("cancel me", controller: controller, window: window)
        _ = await waitUntil(timeout: 10) { self.paneTranscriptText(controller).contains("A: waiting") }
        window.makeFirstResponder(pane.composer)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        let cancelled = await paneWaitTurn(controller, timeout: 10)
        XCTAssertTrue(cancelled)
        XCTAssertTrue(paneTranscriptText(controller).hasSuffix("N: Stopped."), paneTranscriptText(controller))

        // The next turn after a cancel works.
        try await paneSend("stream again", controller: controller, window: window)
        _ = await paneWaitTurn(controller, timeout: 10)
        XCTAssertTrue(paneTranscriptText(controller).hasSuffix("A: Hello, world"), paneTranscriptText(controller))

        // What the agent got with a message: the tab's title + address as one text line (echoed back by the agent).
        try await paneSend("echo", controller: controller, window: window)
        _ = await paneWaitTurn(controller, timeout: 10)
        XCTAssertFalse(paneTranscriptText(controller).contains("The page I'm looking at"),
                       "nothing about the page rides along: \(paneTranscriptText(controller))")
        XCTAssertTrue(paneTranscriptText(controller).contains("[text] echo"), paneTranscriptText(controller))

        // Closing the chat (the strip's ×) ends the process, the key and the session. The pane's × keeps a chat that
        // was talked in (Project Spaces, step 1).
        XCTAssertEqual(AgentPaneKeys.shared.liveKeyCount, 1, "the chat holds one key")
        XCTAssertTrue(AgentPaneKeys.shared.hasLiveKey(for: sessionID))
        paneClick(try paneFind("aere.agentPane.chatClose", in: window), in: window)
        let gone = await processIsGone(pid, timeout: 6)
        XCTAssertTrue(gone, "closing the chat ends the agent process")
        // (This chat's own key: the empty pane starts a new chat by itself, which may hold a key of its own by now.)
        XCTAssertFalse(AgentPaneKeys.shared.hasLiveKey(for: sessionID), "the chat's key is revoked")
        XCTAssertFalse(AgentServices.shared.sessions?.openSessionIDs.contains(sessionID) ?? false, "its session ended")
    }

    func testPaneRealAgentDrivesAereThroughItsKeyAndWatchShowsTheLiveTab() async throws {
        let scratch = try makeScratch()
        try await realPaneSetup(scratch: scratch)
        let (controller, window) = try paneWindow()
        let pid = try await realOpenChat(controller, window: window, scratch: scratch, number: 1)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        let sessionID = try XCTUnwrap(chat.openSessionID)
        let target = fixtureURL("/pane/agent").absoluteString

        // The agent (a real process) starts the built helper with the chat's key and navigates.
        try await paneSend("mcp:navigate \(target)", controller: controller, window: window)
        // Its navigation asks the grant card (the chat's own session): answered by a real click on Allow.
        let safety = try XCTUnwrap(AgentSafety.shared)
        let shown = await waitUntil(timeout: 20) { safety.presenter.shownCard != nil }
        XCTAssertTrue(shown, "the grant card appears: \(paneTranscriptText(controller))")
        if let card = safety.presenter.shownCard, let cardWindow = card.window {
            try await Task.sleep(for: .milliseconds(150))
            let allow = try XCTUnwrap(driver.findViews(identifier: "aere.agentGrant.allow", in: cardWindow).first
                                      ?? driver.findViews(identifier: "aere.agentGrant.act", in: cardWindow).first,
                                      "the card has a Read button")
            cardWindow.layoutIfNeeded()
            driver.clickInWindow(at: allow.convert(NSPoint(x: allow.bounds.midX, y: allow.bounds.midY), to: nil), in: cardWindow)
        }
        let answered = await waitUntil(timeout: 30) {
            chat.phase == .ready && self.paneTranscriptText(controller).contains("mcp result")
        }
        XCTAssertTrue(answered, paneTranscriptText(controller))
        XCTAssertFalse(paneTranscriptText(controller).contains("mcp error"), paneTranscriptText(controller))
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions[sessionID], "the call used the chat's own session")
        let tab = try XCTUnwrap(session.liveTabs.last)
        _ = await waitUntil(timeout: 10) { tab.state.title == "Agent Work" && !tab.state.isLoading }
        XCTAssertEqual(AgentServices.shared.sessions?.openSessionIDs ?? [], [sessionID], "no other session was opened")
        let token = try await loadToken(of: tab)
        let requests = fixtureServer.requestCount(matchingPath: "/pane/agent")

        // (2026-12-12) The agent's page is a tab in this window's sidebar: selecting it shows the live web view in the
        // page card, no reload, and counts as in front.
        XCTAssertNotNil(controller.workspace.items[tab.id], "the agent's page is a tab of the pane's window")
        XCTAssertTrue(controller.workspace.isItem(try XCTUnwrap(controller.workspace.items[tab.id]), visibleIn: controller.currentSpace))
        controller.selectTab(id: tab.id)
        let webView = try XCTUnwrap(tab.webView)
        _ = await waitUntil(timeout: 3) { webView.window === window }
        XCTAssertTrue(webView.window === window, "the page card shows the agent's live page")
        AgentWatchMode.isOnScreen = { _ in true }
        XCTAssertTrue(AgentWatchMode.isInFront(tab), "the selected agent tab counts as in front")
        let tokenWatching = try await loadToken(of: tab)
        XCTAssertEqual(tokenWatching, token)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pane/agent"), requests, "no reload")
        await paneSnapshot(window, "agent-pane-real-agent-tab")

        // Agents off ends everything.
        AereSettings.shared.setAgentsEnabled(false)
        let gone = await processIsGone(pid, timeout: 6)
        XCTAssertTrue(gone)
        XCTAssertEqual(try paneView(controller).mode, .unavailable)
    }

    func testPaneRealAgentExitAndNoProcessWithAgentsOff() async throws {
        let scratch = try makeScratch()
        try await realPaneSetup(scratch: scratch)
        let (controller, window) = try paneWindow()
        let pid = try await realOpenChat(controller, window: window, scratch: scratch, number: 1)
        let sessionID = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        try await paneSend("exit now", controller: controller, window: window)
        _ = await waitUntil(timeout: 10) {
            if case .failed = controller.agentPaneController.chat?.phase { return true }
            return false
        }
        XCTAssertTrue(paneTranscriptText(controller).contains("exit 3"), paneTranscriptText(controller))
        let exited = await processIsGone(pid)
        XCTAssertTrue(exited)
        XCTAssertFalse(AgentServices.shared.sessions?.openSessionIDs.contains(sessionID) ?? false)
        controller.agentPaneController.close(animated: false)

        // Agents off: the pane opens, offers nothing and starts no process.
        AereSettings.shared.setAgentsEnabled(false)
        XCTAssertTrue(panePressShortcut(in: window))
        XCTAssertEqual(try paneView(controller).mode, .unavailable)
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.agent.claude", in: window))
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertNil(scratch.pid("agent-2.pid", timeout: 0), "no agent process with Agents off")
    }
}
