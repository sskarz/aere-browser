@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 5, pane-ui) Watch mode: the chat's agent tab in the pane's Watch tab is the LIVE web view (moved, never
/// reloaded), counts as "in front" for watch-mode sites, isn't pulled away by the driver's input hosting, and goes back
/// to the agent window's pane on the Chat tab. The monitor's Expand opens the pane on the session's tab, and other
/// agents' sessions show as condensed rows with Watch / Take over / Stop.
extension AgentPaneE2ETests {
    /// The chat's session opens an agent tab on the fixture page (as the agent would through its MCP server).
    private func paneAgentTab(_ session: AgentSession) async throws -> WebKitTab {
        _ = try await session.navigate(fixtureURL("/pane/agent").absoluteString, tab: nil, newTab: true)
        let tab = try XCTUnwrap(session.liveTabs.last)
        let loaded = await waitUntil(timeout: 10) { tab.state.title == "Agent Work" && tab.state.isLoading == false }
        XCTAssertTrue(loaded, "the agent tab loaded")
        _ = await waitUntil(timeout: 3) { tab.webView?.superview is TabPaneView }
        return tab
    }

    func testPaneWatchShowsTheLiveAgentTabWithoutReloadAndGivesItBack() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let sessionID = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions[sessionID])
        let tab = try await paneAgentTab(session)
        let webView = try XCTUnwrap(tab.webView)
        let source = try XCTUnwrap(webView.superview as? TabPaneView)
        let agentWindow = try XCTUnwrap(webView.window)
        XCTAssertFalse(agentWindow === window, "the agent tab lives in the agent window")
        let token = try await loadToken(of: tab)
        let requests = fixtureServer.requestCount(matchingPath: "/pane/agent")

        _ = await waitUntil(timeout: 3) { pane.showsTabs }
        let watchTab = try paneFind("aere.agentPane.watchTab", in: window)
        _ = await waitUntil(timeout: 2) { (watchTab as? ScribbleNSButton)?.title == "Agent Work" }
        XCTAssertEqual((watchTab as? ScribbleNSButton)?.title, "Agent Work")
        paneClick(watchTab, in: window)
        XCTAssertTrue(controller.agentPaneController.isWatching)
        XCTAssertTrue(controller.agentPaneController.watchedWebView === webView, "the live web view, not a copy")
        XCTAssertTrue(webView.superview === pane.watchPane)
        XCTAssertTrue(webView.window === window)
        XCTAssertEqual(webView.frame.size, pane.watchPane.bounds.size)
        XCTAssertEqual(webView.layer?.transform.m11 ?? 1, 1, "no scale transform")
        XCTAssertTrue(source.hostedWebView == nil || source.hostedWebView !== webView || webView.superview !== source)

        // In front for watch-mode sites; the driver's input hosting leaves it where it is.
        AgentWatchMode.isOnScreen = { _ in true }
        XCTAssertTrue(AgentWatchMode.isInFront(tab))
        AgentInputHosting.host(tab)
        XCTAssertTrue(webView.superview === pane.watchPane, "input hosting doesn't pull the page out of the pane")
        // The agent window showing the tab again leaves it in the pane too.
        if let agentController = AereAppController.shared.browserControllers.first(where: { $0.window === agentWindow }) {
            agentController.selectTab(id: tab.id)
            XCTAssertTrue(webView.superview === pane.watchPane)
        }
        // The marking (ring, Take over) is drawn on the pane's copy of the card.
        _ = await waitUntil(timeout: 2) { AgentMarkingHooks.cardSlot(for: tab.id)?.isDescendant(of: pane.watchPane) == true }
        XCTAssertTrue(AgentMarkingHooks.cardSlot(for: tab.id)?.isDescendant(of: pane.watchPane) == true)
        await paneSnapshot(window, "agent-pane-watch-light")

        // Same page: no reload.
        let tokenWatching = try await loadToken(of: tab)
        XCTAssertEqual(tokenWatching, token)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pane/agent"), requests)

        // Chat tab: the web view goes back to the agent window's pane, still the same page.
        paneClick(try paneFind("aere.agentPane.chatTab", in: window), in: window)
        XCTAssertFalse(controller.agentPaneController.isWatching)
        XCTAssertTrue(webView.superview === source, "given back to the pane it came from")
        XCTAssertTrue(webView.window === agentWindow)
        XCTAssertFalse(AgentWatchMode.isInFront(tab), "the agent window is behind")
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, token)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pane/agent"), requests)
        _ = await waitUntil(timeout: 2) { AgentMarkingHooks.cardSlot(for: tab.id)?.isDescendant(of: source) == true }
        XCTAssertTrue(AgentMarkingHooks.cardSlot(for: tab.id)?.isDescendant(of: source) == true, "the marking is back")

        // Watching again, then closing the pane, also gives it back.
        paneClick(try paneFind("aere.agentPane.watchTab", in: window), in: window)
        XCTAssertTrue(webView.superview === pane.watchPane)
        controller.agentPaneController.close(animated: false)
        XCTAssertTrue(webView.superview === source)
    }

    func testMonitorExpandOpensThePaneOnTheSessionsTab() async throws {
        let rig = paneRig()
        _ = rig
        let (controller, window) = try paneWindow()
        AgentMonitorController.enabledUnderTests = true
        AgentMonitorController.pressGuardSeconds = 0
        AgentPaneFeature.routesExpandUnderTests = true
        // Another agent's (MCP) session with a tab, as the monitor shows it.
        let provider = try XCTUnwrap(AgentServices.shared.sessions)
        let handle = try await provider.openSession(for: .test("Claude Code"))
        let session = try XCTUnwrap(handle as? AgentSession)
        let tab = try await paneAgentTab(session)
        let webView = try XCTUnwrap(tab.webView)
        let token = try await loadToken(of: tab)
        AgentMonitorCenter.shared.upsert(AgentMonitorEntry(sessionID: session.id, agentName: "Claude Code",
                                                           colorHex: session.colorHex, tabID: tab.id,
                                                           caption: "Reading the page", state: .working, isPaused: false,
                                                           startedAt: Date()))
        _ = await waitUntil(timeout: 5) { AgentMonitorController.shared.panel != nil }
        let panel = try XCTUnwrap(AgentMonitorController.shared.panel)
        _ = await waitUntil(timeout: 3) { panel.acceptsPresses }
        let expand = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.expand", in: panel))
        panel.layoutIfNeeded()
        driver.clickInWindow(at: expand.convert(NSPoint(x: expand.bounds.midX, y: expand.bounds.midY), to: nil), in: panel)

        _ = await waitUntil(timeout: 3) { controller.isAgentPaneOpen && controller.agentPaneController.isWatching }
        XCTAssertTrue(controller.isAgentPaneOpen, "Expand opened the pane in the person's window")
        let pane = try paneView(controller)
        XCTAssertTrue(webView.superview === pane.watchPane, "on the session's tab")
        XCTAssertFalse(AgentMonitorController.shared.lentWebView === webView, "the lens and the pane never both hold it")
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, token, "no reload")

        // Back on the Chat tab, the other agent's session is a condensed row with Watch / Take over / Stop.
        paneClick(try paneFind("aere.agentPane.chatTab", in: window), in: window)
        let row = try paneFind("aere.agentPane.external.0", in: window)
        XCTAssertTrue((row as? ScribbleNSButton)?.title.contains("Claude Code · Reading the page") ?? false)
        paneClick(row, in: window)
        XCTAssertEqual(row.accessibilityValue() as? String, "expanded")
        await paneSnapshot(window, "agent-pane-external")
        paneClick(try paneFind("aere.agentPane.external.takeOver.0", in: window), in: window)
        _ = await waitUntil(timeout: 2) { tab.state.agentControl?.isPaused == true }
        XCTAssertEqual(tab.state.agentControl?.isPaused, true, "Take over paused the agent")
        XCTAssertTrue(controller.agentPaneController.isWatching, "and shows its tab")
        paneClick(try paneFind("aere.agentPane.chatTab", in: window), in: window)
        paneClick(try paneFind("aere.agentPane.external.stop.0", in: window), in: window)
        XCTAssertTrue(controller.isAgentPaneOpen)
    }

    /// (2026-12-12) The agent opens a page "in a new tab" (signed-in sessions off: the separate agent window, behind
    /// others): the Watch chip stays, follows the agent to its new tab, and a press shows that tab in the pane. While
    /// the person watches the earlier page, Watch moves with the agent too.
    func testPaneWatchChipFollowsTheAgentToANewTab() async throws {
        let rig = paneRig()
        fixtureServer.registerRoute("/pane/agent-next") { _ in .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Next Page</title></head><body><p>next</p></body></html>
            """) }
        fixtureServer.registerRoute("/pane/agent-third") { _ in .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Third Page</title></head><body><p>third</p></body></html>
            """) }
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let sessionID = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions[sessionID])
        XCTAssertFalse(session.usesSignedInSessions, "the agent's own profile and window")
        let first = try await paneAgentTab(session)
        _ = await waitUntil(timeout: 3) { pane.showsTabs }
        let watchTab = try XCTUnwrap(try paneFind("aere.agentPane.watchTab", in: window) as? ScribbleNSButton)
        _ = await waitUntil(timeout: 2) { watchTab.title == "Agent Work" }
        XCTAssertEqual(watchTab.title, "Agent Work")

        // A new tab: the chip stays and names the new page.
        _ = try await session.navigate(fixtureURL("/pane/agent-next").absoluteString, tab: nil, newTab: true)
        let next = try XCTUnwrap(session.liveTabs.last)
        XCTAssertFalse(next.id == first.id)
        _ = await waitUntil(timeout: 10) { next.state.title == "Next Page" && !next.state.isLoading }
        let followed = await waitUntil(timeout: 3) { pane.showsTabs && !watchTab.isHidden && watchTab.title == "Next Page" }
        XCTAssertTrue(followed, "the Watch chip follows the agent's new tab (shown \(pane.showsTabs), title \(watchTab.title))")
        XCTAssertEqual(controller.agentPaneController.chatAgentTabID, next.id)

        // A press shows that tab, live, in the pane.
        paneClick(watchTab, in: window)
        XCTAssertTrue(controller.agentPaneController.isWatching)
        let nextWeb = try XCTUnwrap(next.webView)
        XCTAssertTrue(controller.agentPaneController.watchedWebView === nextWeb, "the agent's current tab, not the earlier one")
        XCTAssertTrue(nextWeb.superview === pane.watchPane)

        // Watching, the agent opens yet another tab: Watch moves with it, and the page it left goes home.
        _ = try await session.navigate(fixtureURL("/pane/agent-third").absoluteString, tab: nil, newTab: true)
        let third = try XCTUnwrap(session.liveTabs.last)
        _ = await waitUntil(timeout: 10) { third.state.title == "Third Page" && !third.state.isLoading }
        let moved = await waitUntil(timeout: 3) {
            controller.agentPaneController.watchedWebView === third.webView && watchTab.title == "Third Page"
        }
        XCTAssertTrue(moved, "Watch follows the agent to its new tab")
        XCTAssertTrue(controller.agentPaneController.isWatching)
        XCTAssertFalse(nextWeb.superview === pane.watchPane, "the earlier page was given back")
        paneClick(try paneFind("aere.agentPane.chatTab", in: window), in: window)
        XCTAssertFalse(controller.agentPaneController.isWatching)
    }
}
