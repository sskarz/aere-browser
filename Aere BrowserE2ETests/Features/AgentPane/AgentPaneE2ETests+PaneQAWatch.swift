@testable import Aere_Browser
import AereAgentKit
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// (M18 Phase 5, pane-ui QA) Watch mode races and the pane's layout at its extremes: two windows' panes on one agent
/// tab, the tab navigating / crashing / closing while watched, a permission card while watching, the window closing,
/// layout changes around a watched page, and the divider in tiny / huge windows, the sidebar on the right or collapsed,
/// bad stored widths and one width for every window. Lessons #1737–#1759.
extension AgentPaneE2ETests {
    /// The chat's session opens an agent tab on `path` (as the agent would through its MCP server).
    func qaAgentTab(_ controller: BrowserWindowController, path: String = "/pane/agent") async throws -> WebKitTab {
        let sessionID = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions[sessionID])
        _ = try await session.navigate(fixtureURL(path).absoluteString, tab: nil, newTab: true)
        let tab = try XCTUnwrap(session.liveTabs.last)
        let loaded = await waitUntil(timeout: 10) { tab.state.title == "Agent Work" && tab.state.isLoading == false }
        XCTAssertTrue(loaded, "the agent tab loaded")
        _ = await waitUntil(timeout: 3) { tab.webView?.superview is TabPaneView }
        return tab
    }

    func testQAWatchFromTwoWindowsAlwaysGivesThePageBackHome() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let tab = try await qaAgentTab(controller)
        let webView = try XCTUnwrap(tab.webView)
        let home = try XCTUnwrap(webView.superview as? TabPaneView, "the agent window's pane")
        let token = try await loadToken(of: tab)
        let requests = fixtureServer.requestCount(matchingPath: "/pane/agent")
        let paneA = try paneView(controller)
        _ = await waitUntil(timeout: 3) { paneA.showsTabs }
        paneClick(try paneFind("aere.agentPane.watchTab", in: window), in: window)
        XCTAssertTrue(webView.superview === paneA.watchPane)

        // A second window's pane watches the same tab (the monitor's Expand would do this): one borrower at a time.
        let other = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let otherWindow = try XCTUnwrap(other.window)
        XCTAssertTrue(other.openAgentPane(animated: false))
        XCTAssertTrue(other.agentPaneController.watch(tabID: tab.id, session: controller.agentPaneController.chat?.openSessionID))
        let paneB = try paneView(other)
        XCTAssertTrue(webView.superview === paneB.watchPane)
        XCTAssertTrue(webView.window === otherWindow)
        XCTAssertFalse(controller.agentPaneController.isWatching, "the first pane let go")
        XCTAssertNil(paneA.watchPane.hostedWebView, "the first pane holds nothing")
        XCTAssertTrue(TabPaneView.borrower(of: tab.id) === paneB.watchPane)

        // B lets go: the page goes HOME (the agent window's pane), not to A's pane and not into nowhere (#1743).
        paneClick(try paneFind("aere.agentPane.chatTab", in: otherWindow), in: otherWindow)
        XCTAssertTrue(webView.superview === home, "given back to the agent window's pane")
        XCTAssertNil(TabPaneView.borrower(of: tab.id))

        // A watches again, then B takes it, then A's window... B's window closes while B watches: home again.
        paneClick(try paneFind("aere.agentPane.watchTab", in: window), in: window)
        XCTAssertTrue(webView.superview === paneA.watchPane)
        XCTAssertTrue(other.agentPaneController.watch(tabID: tab.id, session: nil))
        XCTAssertTrue(webView.superview === paneB.watchPane)
        otherWindow.close()
        XCTAssertTrue(webView.superview === home, "a closed window gives the page back")
        XCTAssertNil(TabPaneView.borrower(of: tab.id))
        // A's pane still offers Watch and can take it again.
        paneClick(try paneFind("aere.agentPane.watchTab", in: window), in: window)
        XCTAssertTrue(webView.superview === paneA.watchPane)
        controller.agentPaneController.close(animated: false)
        XCTAssertTrue(webView.superview === home)

        // Never reloaded through all of it.
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, token)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pane/agent"), requests)
    }

    func testQAWatchedTabNavigatesCrashesAndClosesAndAQuestionComesWhileWatching() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let tab = try await qaAgentTab(controller)
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.showsTabs }
        paneClick(try paneFind("aere.agentPane.watchTab", in: window), in: window)
        let webView = try XCTUnwrap(tab.webView)
        XCTAssertTrue(webView.superview === pane.watchPane)

        // The agent navigates the watched tab: the same live web view stays, the Watch tab's title follows.
        fixtureServer.registerRoute("/pane/agent2") { _ in .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Second Page</title></head><body>two</body></html>
            """) }
        let sessionID = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions[sessionID])
        _ = try await session.navigate(fixtureURL("/pane/agent2").absoluteString, tab: AgentTabID(tab.id), newTab: false)
        _ = await waitUntil(timeout: 5) { tab.state.title == "Second Page" }
        XCTAssertTrue(tab.webView === webView && webView.superview === pane.watchPane)
        _ = await waitUntil(timeout: 2) { pane.watchTab.title == "Second Page" }
        XCTAssertEqual(pane.watchTab.title, "Second Page")

        // A permission question while watching: the pane goes back to Chat so the card is seen; the page goes home.
        try await paneSend("[ask] while watching", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { pane.permissionCard != nil }
        XCTAssertFalse(controller.agentPaneController.isWatching, "the card is never hidden behind Watch")
        XCTAssertFalse(pane.permissionCard?.isHidden ?? true)
        XCTAssertFalse(webView.superview === pane.watchPane)
        controller.agentPaneController.cancelTurn()
        _ = await paneWaitTurn(controller)

        // The watched page's web process crashes: the pane keeps the tab (its crash card), nothing hangs; Chat gives it back.
        paneClick(try paneFind("aere.agentPane.watchTab", in: window), in: window)
        XCTAssertTrue(webView.superview === pane.watchPane)
        let pid = try XCTUnwrap(webView.value(forKey: "_webProcessIdentifier") as? Int32)
        kill(pid, SIGKILL)
        _ = await waitUntil(timeout: 5) { tab.state.isCrashed }
        XCTAssertTrue(controller.agentPaneController.isWatching)
        paneClick(try paneFind("aere.agentPane.chatTab", in: window), in: window)
        XCTAssertFalse(controller.agentPaneController.isWatching)

        // The tab closes while watched: Watch ends at once, nothing stays lent, no close watcher is left (#1744).
        paneClick(try paneFind("aere.agentPane.watchTab", in: window), in: window)
        XCTAssertTrue(controller.agentPaneController.isWatching)
        let workspace = try XCTUnwrap(AereAppController.shared.openWorkspaces.first { $0.items[tab.id] != nil })
        workspace.closeItem(tab.id)
        XCTAssertTrue(tab.isClosed)
        XCTAssertFalse(controller.agentPaneController.isWatching, "Watch ended with the tab")
        XCTAssertNil(controller.agentPaneController.watchTabID)
        XCTAssertNil(TabPaneView.borrower(of: tab.id), "no lending record is left")
        XCTAssertNil(pane.watchPane.hostedWebView)
        XCTAssertEqual(controller.agentPaneController.watchCloseRegistrations, 0, "the close watcher went with it")
        XCTAssertEqual(tab.closeWatcherCount, 0)
        XCTAssertEqual(pane.mode, .chat, "the chat is still there")
    }

    func testQAWatchedPageSurvivesLayoutChangesAndTakeOver() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        window.setContentSize(NSSize(width: 1300, height: 820))
        let page = try await openTabAndWait(fixtureURL("/pane/page"))
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let tab = try await qaAgentTab(controller)
        let token = try await loadToken(of: tab)
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.showsTabs }
        paneClick(try paneFind("aere.agentPane.watchTab", in: window), in: window)
        let webView = try XCTUnwrap(tab.webView)
        let root = controller.rootView

        func checkFit(_ what: String) {
            root.layoutSubtreeIfNeeded()
            XCTAssertTrue(webView.superview === pane.watchPane, "\(what): still watched")
            XCTAssertEqual(webView.frame.size, pane.watchPane.bounds.size, "\(what): fills the Watch tab")
            let card = root.settledCardRect
            XCTAssertGreaterThanOrEqual(card.width, SidebarWidth.minimumPageWidth - 0.5, "\(what): the page keeps its room")
            XCTAssertFalse(pane.frame.intersects(card), "\(what): the pane never covers the page card")
            XCTAssertTrue(root.bounds.contains(pane.frame.insetBy(dx: 1, dy: 1)), "\(what): the pane is inside the window")
        }
        checkFit("docked")
        // Animated sidebar collapse and expand (the real path, landed).
        BrowserRootView.sidebarAnimationOverride = 0.15
        root.setSidebarCollapsed(true, animated: true)
        root.finishTransition()
        checkFit("collapsed")
        root.setSidebarCollapsed(false, animated: true)
        root.finishTransition()
        checkFit("expanded")
        // The sidebar on the right: the pane moves to the left of the card.
        root.isSidebarOnRight = true
        checkFit("sidebar right")
        XCTAssertLessThan(pane.frame.maxX, root.settledCardRect.minX, "the pane is on the side away from the sidebar")
        root.isSidebarOnRight = false
        checkFit("sidebar left")
        XCTAssertGreaterThan(pane.frame.minX, root.settledCardRect.maxX)
        // Split View in the person's window, and a tab switch there.
        let second = try await openTabAndWait(fixtureURL("/pane/page?b=1"))
        controller.selectTab(id: page.id)
        controller.selectTab(id: second.id)
        checkFit("tab switch")
        // The pane's own open / close motion with a watched page: opening again starts on Chat; nothing reloaded.
        controller.agentPaneController.close(animated: true)
        root.landAgentPaneMotion()
        XCTAssertFalse(webView.superview === pane.watchPane)
        XCTAssertTrue(panePressShortcut(in: window))
        root.landAgentPaneMotion()
        XCTAssertFalse(controller.agentPaneController.isWatching)
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, token, "never reloaded")
    }

    func testQAExternalRowsKeepUniqueIDsAsSessionsComeAndGo() async throws {
        let rig = paneRig()
        _ = rig
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let provider = try XCTUnwrap(AgentServices.shared.sessions)
        var sessions: [AgentSession] = []
        for name in ["Claude Code", "Codex", "Antigravity"] {
            let handle = try await provider.openSession(for: .test(name))
            let session = try XCTUnwrap(handle as? AgentSession)
            sessions.append(session)
            AgentMonitorCenter.shared.upsert(AgentMonitorEntry(sessionID: session.id, agentName: name, colorHex: session.colorHex,
                                                               tabID: nil, caption: "\u{202E}gnikrow \(name)", state: .working,
                                                               isPaused: false, startedAt: Date()))
        }
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.externalRows.count == 3 }
        // The first one ends, a fourth comes: every row keeps its own id (#1746: the fourth reused "external.2").
        AgentMonitorCenter.shared.remove(sessions[0].id)
        let fourthHandle = try await provider.openSession(for: .test("Copilot"))
        let fourth = try XCTUnwrap(fourthHandle as? AgentSession)
        AgentMonitorCenter.shared.upsert(AgentMonitorEntry(sessionID: fourth.id, agentName: "Copilot", colorHex: fourth.colorHex,
                                                           tabID: nil, caption: "reading", state: .working, isPaused: false,
                                                           startedAt: Date()))
        _ = await waitUntil(timeout: 3) { pane.externalRows.count == 3 && pane.externalRows.contains { $0.sessionID == fourth.id } }
        let ids = pane.externalRows.map { $0.line.accessibilityIdentifier() }
        XCTAssertEqual(Set(ids).count, ids.count, "row ids are unique: \(ids)")
        for row in pane.externalRows {
            XCTAssertFalse(row.line.title.unicodeScalars.contains("\u{202E}"), "captions are one clean line")
            XCTAssertTrue(row.watchButton.isHidden, "no Watch without a tab")
        }
        for session in sessions.dropFirst() + [fourth] { AgentMonitorCenter.shared.remove(session.id) }
    }

    // MARK: Divider and width

    func qaDoubleClick(at point: NSPoint, in window: NSWindow) {
        window.layoutIfNeeded()
        let uptime = ProcessInfo.processInfo.systemUptime
        for (index, clicks) in [1, 2].enumerated() {
            for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseUp, 0.02)] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                  timestamp: uptime + Double(index) * 0.1 + offset,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                  clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0) {
                    window.sendEvent(event)
                }
            }
        }
    }

    func testQADividerAndWidthAtTheExtremes() async throws {
        let rig = paneRig()
        _ = rig
        let (controller, window) = try paneWindow()
        let root = controller.rootView
        window.setContentSize(NSSize(width: 1300, height: 820))
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)

        func sane(_ what: String) {
            root.layoutSubtreeIfNeeded()
            pane.layoutSubtreeIfNeeded()
            let card = root.settledCardRect
            XCTAssertGreaterThanOrEqual(card.width, min(SidebarWidth.minimumPageWidth, root.bounds.width) - 40,
                                        "\(what): the page card keeps its room (card \(card.width))")
            if !pane.isHidden {
                XCTAssertFalse(pane.frame.intersects(card), "\(what): pane \(pane.frame) vs card \(card)")
                XCTAssertGreaterThan(pane.frame.width, 0)
            }
            // No view of the pane is laid out with a negative or non-finite size.
            var stack: [NSView] = [pane]
            while let view = stack.popLast() {
                let f = view.frame
                XCTAssertTrue(f.width.isFinite && f.height.isFinite && f.width >= 0 && f.height >= 0,
                              "\(what): \(view.accessibilityIdentifier()) frame \(f)")
                stack.append(contentsOf: view.subviews)
            }
        }
        sane("normal")
        XCTAssertEqual(root.effectiveAgentPaneWidth, AgentPaneWidth.default)

        // A real drag far past the maximum clamps; far past the minimum clamps.
        let divider = root.agentPaneDivider
        let start = divider.convert(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)
        driver.dragPath(from: start, to: NSPoint(x: start.x - 2000, y: start.y), steps: 8, in: window)
        sane("dragged wide")
        XCTAssertLessThanOrEqual(root.effectiveAgentPaneWidth, AgentPaneWidth.maximum)
        XCTAssertGreaterThanOrEqual(root.settledCardRect.width, SidebarWidth.minimumPageWidth - 0.5)
        let start2 = divider.convert(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)
        driver.dragPath(from: start2, to: NSPoint(x: start2.x + 3000, y: start2.y), steps: 8, in: window)
        sane("dragged narrow")
        XCTAssertEqual(root.effectiveAgentPaneWidth, AgentPaneWidth.minimum)
        XCTAssertEqual(AereSettings.shared.agentPaneWidth, AgentPaneWidth.minimum, "the drag's result is saved")

        // A second window's pane follows the shared width at once (#1745), and its own drag moves this one back.
        let other = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        defer { other.window?.close() }
        let otherWindow = try XCTUnwrap(other.window)
        otherWindow.setContentSize(NSSize(width: 1300, height: 820))
        XCTAssertTrue(other.openAgentPane(animated: false))
        XCTAssertEqual(other.rootView.effectiveAgentPaneWidth, AgentPaneWidth.minimum)
        let otherDivider = other.rootView.agentPaneDivider
        otherWindow.layoutIfNeeded()
        let doubleClickAt = otherDivider.convert(NSPoint(x: otherDivider.bounds.midX, y: otherDivider.bounds.midY), to: nil)
        qaDoubleClick(at: doubleClickAt, in: otherWindow)
        XCTAssertEqual(other.rootView.effectiveAgentPaneWidth, AgentPaneWidth.default, "double click resets")
        XCTAssertEqual(root.agentPaneWidth, AgentPaneWidth.default, "the first window followed the shared width")
        sane("followed")

        // Bad stored widths read as something sane.
        for bad: Any in [Double.nan, Double.infinity, -50.0, 1e12, "wide"] {
            AereSettings.shared.defaults.set(bad, forKey: AereSettings.agentPaneWidthKey)
            let width = AereSettings.shared.agentPaneWidth
            XCTAssertTrue(width.isFinite && width >= AgentPaneWidth.minimum && width <= AgentPaneWidth.maximum, "\(bad) → \(width)")
        }
        AereSettings.shared.defaults.removeObject(forKey: AereSettings.agentPaneWidthKey)

        // A tiny window: the page keeps its room, the pane gives way (down to nothing), nothing is laid out negative.
        for size in [NSSize(width: 700, height: 500), NSSize(width: 520, height: 360), NSSize(width: 330, height: 260)] {
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
            sane("window \(Int(size.width))×\(Int(size.height))")
            XCTAssertGreaterThanOrEqual(root.settledCardRect.width, min(SidebarWidth.minimumPageWidth, root.bounds.width) - 40)
        }
        // Collapsed sidebar and sidebar on the right in a small window.
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 820, height: 560)), display: true)
        root.setSidebarCollapsed(true, animated: false)
        sane("collapsed, small")
        root.isSidebarOnRight = true
        sane("collapsed, right")
        root.setSidebarCollapsed(false, animated: false)
        sane("docked, right")
        XCTAssertLessThan(pane.frame.maxX, root.settledCardRect.minX)
        root.isSidebarOnRight = false
        // Very large: the pane keeps its set width.
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 2400, height: 1400)), display: true)
        sane("huge")
        XCTAssertEqual(root.effectiveAgentPaneWidth, AgentPaneWidth.default)
        await paneSnapshot(window, "qa-agent-pane-huge-window")
        window.setContentSize(NSSize(width: 1300, height: 820))
    }
}
