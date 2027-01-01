@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-12, agent pane overhaul) The pane no longer shows pages: the chat's agent pages are normal tabs in the
/// person's sidebar (marked as the agent's), the chat itself can open as a full-width tab, the history button lists the
/// agent's OWN earlier chats, and opening the pane again goes back to the last chat. Replaces the Watch tests.
extension AgentPaneE2ETests {
    /// The chat's session opens an agent tab on the fixture page (as the agent would through its MCP server).
    private func agentTab(_ session: AgentSession) async throws -> WebKitTab {
        _ = try await session.navigate(fixtureURL("/pane/agent").absoluteString, tab: nil, newTab: true)
        let tab = try XCTUnwrap(session.liveTabs.last)
        let loaded = await waitUntil(timeout: 10) { tab.state.title == "Agent Work" && tab.state.isLoading == false }
        XCTAssertTrue(loaded, "the agent tab loaded")
        return tab
    }

    private func chatSession(_ controller: BrowserWindowController) throws -> AgentSession {
        let id = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        return try XCTUnwrap(AgentSessionManager.shared.sessions[id])
    }

    // MARK: Agent pages are sidebar tabs

    func testAgentPagesAreTabsInThePersonsSidebarNotInThePane() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let mine = try await openTabAndWait(fixtureURL("/pane/page"))
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let tab = try await agentTab(try chatSession(controller))

        // No tab strip, no Watch, no page inside the pane.
        for gone in ["aere.agentPane.watchTab", "aere.agentPane.chatTab"] {
            XCTAssertNil(driver.findView(identifier: gone, in: window), gone)
        }
        // The agent's page is a tab of this window, in the Space the person is looking at, kept with the Agent profile's
        // data (never the person's cookies), and marked as the agent's.
        let item = try XCTUnwrap(controller.workspace.items[tab.id], "a tab of the pane's window")
        XCTAssertTrue(controller.workspace.isItem(item, visibleIn: controller.currentSpace))
        XCTAssertNotNil(tab.state.agentControl, "marked as the agent's")
        let agentProfile = try AgentProfile.ensure(in: controller.workspace).profile
        XCTAssertEqual(tab.profile.id, agentProfile.id, "the Agent profile's cookies and storage, never the person's")
        XCTAssertNotEqual(tab.profile.id, controller.currentSpace.profileID)
        XCTAssertEqual(item.dataProfileID, agentProfile.id, "so it isn't saved (no relaunch with the person's cookies)")
        // Its visits stay out of the person's history.
        let personsHistory = await controller.workspace.historyEntries(profileID: controller.currentSpace.profileID)
        XCTAssertFalse(personsHistory.contains { $0.url.path == "/pane/agent" }, "the agent's page isn't in the person's history")
        XCTAssertFalse(tab.webView?.isDescendant(of: pane) ?? false, "never drawn inside the pane")
        XCTAssertTrue(controller.selectedTab === mine, "opening it doesn't take the person's page away")

        // Selecting it shows the live page (no reload) in the page card, in front for watch-mode sites.
        let token = try await loadToken(of: tab)
        let requests = fixtureServer.requestCount(matchingPath: "/pane/agent")
        controller.selectTab(id: tab.id)
        let webView = try XCTUnwrap(tab.webView)
        _ = await waitUntil(timeout: 3) { webView.window === window }
        XCTAssertTrue(webView.window === window)
        AgentWatchMode.isOnScreen = { _ in true }
        XCTAssertTrue(AgentWatchMode.isInFront(tab))
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, token, "the same page, not a copy")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pane/agent"), requests, "no reload")
        // The pill never writes a caption over the sidebar's address bar.
        XCTAssertEqual((driver.findView(identifier: "aere.agentPillCaption", in: window) as? NSTextField)?.stringValue ?? "", "")
        await paneSnapshot(window, "agent-pane-agent-tab")

        // Back on the person's page: the chat goes on, the agent's tab stays in the sidebar.
        controller.selectTab(id: mine.id)
        XCTAssertTrue(controller.selectedTab === mine)
        XCTAssertNotNil(controller.workspace.items[tab.id])
    }

    func testOtherAgentsSessionsStillShowAsRowsWithTakeOverAndStop() async throws {
        let rig = paneRig()
        _ = rig
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        // Another agent's (MCP) session with a tab, as the monitor shows it.
        let provider = try XCTUnwrap(AgentServices.shared.sessions)
        let handle = try await provider.openSession(for: .test("Claude Code"))
        let session = try XCTUnwrap(handle as? AgentSession)
        let tab = try await agentTab(session)
        AgentMonitorCenter.shared.upsert(AgentMonitorEntry(sessionID: session.id, agentName: "Claude Code",
                                                           colorHex: session.colorHex, tabID: tab.id,
                                                           caption: "Reading the page", state: .working, isPaused: false,
                                                           startedAt: Date()))
        let row = try await waitForView("aere.agentPane.external.0", in: window)
        XCTAssertTrue((row as? NSButton)?.title.contains("Claude Code · Reading the page") ?? false)
        paneClick(row, in: window)
        XCTAssertEqual(row.accessibilityValue() as? String, "expanded")
        await paneSnapshot(window, "agent-pane-external")
        paneClick(try paneFind("aere.agentPane.external.takeOver.0", in: window), in: window)
        _ = await waitUntil(timeout: 2) { tab.state.agentControl?.isPaused == true }
        XCTAssertEqual(tab.state.agentControl?.isPaused, true, "Take over paused the agent")
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.watchTab", in: window), "and never pulls the page into the pane")
        paneClick(try paneFind("aere.agentPane.external.stop.0", in: window), in: window)
        XCTAssertTrue(controller.isAgentPaneOpen)
    }

    private func waitForView(_ id: String, in window: NSWindow, timeout: TimeInterval = 3) async throws -> NSView {
        _ = await waitUntil(timeout: timeout) { self.driver.findView(identifier: id, in: window) != nil }
        return try paneFind(id, in: window)
    }

    // MARK: The chat as a tab

    func testChatOpensAsAFullWidthTabAndMovesBackToTheSide() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let mine = try await openTabAndWait(fixtureURL("/pane/page"))
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let sideWidth = pane.frame.width
        let placement = try paneFind("aere.agentPane.placement", in: window)
        XCTAssertEqual(placement.accessibilityValue() as? String, "side")

        // Open as a tab: a row in the sidebar, the chat fills the page card, the side column is gone.
        paneClick(placement, in: window)
        _ = await waitUntil(timeout: 3) { controller.isShowingAgentChat }
        XCTAssertTrue(controller.isShowingAgentChat)
        XCTAssertTrue(controller.agentPaneController.isInTab)
        XCTAssertEqual(try paneFind("aere.agentPane.placement", in: window).accessibilityValue() as? String, "tab")
        let chatRow = try await waitForView("aere.agentChatRow", in: window)
        XCTAssertNotNil(chatRow)
        let tabPane = try paneView(controller)
        window.layoutIfNeeded()
        XCTAssertGreaterThan(tabPane.frame.width, sideWidth + 100, "full width, like a page")
        XCTAssertEqual(AereSettings.shared.defaults.string(forKey: AgentPaneController.placementKey), "tab")
        await paneSnapshot(window, "agent-pane-chat-tab")

        // Another tab in front, then the chat row again: the same chat, nothing restarted.
        let clientsBefore = rig.launcher.clients.count
        controller.selectTab(id: mine.id)
        XCTAssertFalse(controller.isShowingAgentChat)
        XCTAssertTrue(controller.selectedTab === mine)
        XCTAssertNotNil(driver.findView(identifier: "aere.agentChatRow", in: window), "the chat stays in the sidebar")
        paneClick(try paneFind("aere.agentChatRow", in: window), in: window)
        _ = await waitUntil(timeout: 3) { controller.isShowingAgentChat }
        XCTAssertTrue(controller.isShowingAgentChat)
        XCTAssertEqual(rig.launcher.clients.count, clientsBefore)
        XCTAssertEqual(controller.agentPaneController.chat?.phase, .ready)

        // A chat that the agent opens a page for: the agent's tab and the chat tab are both in the sidebar.
        let tab = try await agentTab(try chatSession(controller))
        XCTAssertNotNil(controller.workspace.items[tab.id])
        controller.selectTab(id: tab.id)
        XCTAssertFalse(controller.isShowingAgentChat)
        controller.selectTab(id: controller.agentChatRowID)
        XCTAssertTrue(controller.isShowingAgentChat)

        // Closed and opened again (⇧⌘A): back as a tab, where the person left it.
        controller.agentPaneController.close(animated: false)
        XCTAssertNil(driver.findView(identifier: "aere.agentChatRow", in: window), "closing removes the chat tab")
        XCTAssertFalse(controller.isShowingAgentChat)
        XCTAssertTrue(panePressShortcut(in: window))
        _ = await waitUntil(timeout: 3) { controller.isShowingAgentChat }
        XCTAssertTrue(controller.agentPaneController.isInTab, "the placement is remembered")

        // Move to the side: the row goes, the side column comes back.
        paneClick(try paneFind("aere.agentPane.placement", in: window), in: window)
        _ = await waitUntil(timeout: 3) { !controller.agentPaneController.isInTab }
        XCTAssertFalse(controller.agentPaneController.isInTab)
        XCTAssertTrue(controller.isAgentPaneOpen)
        XCTAssertNil(driver.findView(identifier: "aere.agentChatRow", in: window))
        XCTAssertNil(AereSettings.shared.defaults.string(forKey: AgentPaneController.placementKey))
        XCTAssertEqual(try paneFind("aere.agentPane.placement", in: window).accessibilityValue() as? String, "side")
    }

    // MARK: History and the last chat

    private func sampleHistory() -> [AgentChatSessionSummary] {
        let now = Date()
        return [
            AgentChatSessionSummary(id: "s-1", title: "Plan the trip", cwd: "/tmp", updatedAt: now.addingTimeInterval(-60)),
            AgentChatSessionSummary(id: "s-2", title: "Fix the login bug", cwd: "/Users/someone/code/site",
                                    updatedAt: now.addingTimeInterval(-3600)),
            AgentChatSessionSummary(id: "s-3", title: "", cwd: nil, updatedAt: nil),
        ]
    }

    func testHistoryMenuListsTheAgentsOwnChatsAndReopensOne() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = sampleHistory()
        rig.launcher.replay["s-2"] = [(user: "the login is broken", agent: "Found it in auth.js")]
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let foreign = UUID()  // (PR 550) a session known to belong to another profile stays hidden from this one
        AgentChatProfiles.set(foreign, of: "s-2", kind: .claude)
        window.layoutIfNeeded()
        XCTAssertFalse(pane.historyButton.isHidden, "the agent lists its chats, so the history button shows")

        try paneOpenMenu("history", in: window)
        _ = try await waitForView("aere.agentPane.history.0", in: window)
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.history.1", in: window), "another profile's chat is hidden")
        XCTAssertEqual(client.listCalls, 1, "asked the agent, once")

        let logins = controller.currentSpace.profileID
        AgentChatProfiles.set(logins, of: "s-2", kind: .claude)
        pane.closeMenu()
        try paneOpenMenu("history", in: window)
        _ = try await waitForView("aere.agentPane.history.1", in: window)
        XCTAssertEqual(client.listCalls, 1, "asked the agent, once")
        XCTAssertNotNil(driver.findView(identifier: "aere.agentPane.history.more", in: window), "two a page")
        let more = try paneFind("aere.agentPane.history.more", in: window)
        let menu = try XCTUnwrap(pane.popUpMenu)
        let before = "menu \(menu.frame) more \(more.convert(more.bounds, to: pane)) pane \(pane.bounds)"
        paneClick(more, in: window)
        let paged = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.agentPane.history.2", in: window) != nil }
        XCTAssertTrue(paged, "the next page: listCalls=\(client.listCalls) open=\(String(describing: controller.agentPaneController.openMenuName)) "
                      + "rows=\(pane.popUpMenu.map { m in m.subviews.count } ?? -1) \(before)")
        _ = try paneFind("aere.agentPane.history.2", in: window)
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.history.more", in: window), "all listed")
        await paneSnapshot(window, "agent-pane-history-menu")

        // Reopen one: a new process that loads that session, its messages shown as they were.
        paneClick(try paneFind("aere.agentPane.history.1", in: window), in: window)
        let reopened = await waitUntil(timeout: 5) {
            controller.agentPaneController.chat?.agentSessionID == "s-2" && controller.agentPaneController.chat?.phase == .ready
        }
        XCTAssertTrue(reopened)
        let next = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertFalse(next === client)
        XCTAssertEqual(next.loaded, ["s-2"])
        XCTAssertFalse(client.isAlive, "the earlier chat's process ended")
        let text = paneTranscriptText(controller)
        XCTAssertTrue(text.contains("the login is broken"), text)
        XCTAssertTrue(text.contains("Found it in auth.js"), text)
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, "s-2")
        XCTAssertEqual(controller.agentPaneController.chat?.profileID, logins, "reopened chat keeps its profile")
    }

    /// (Fix: endless "Asking Antigravity for its chats…") An agent that never answers the list: the menu says so after
    /// the time limit and offers Try again, which lists the chats once the agent answers.
    func testHistoryMenuThatGetsNoAnswerSaysSoAndTriesAgain() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = sampleHistory()
        let oldTimeout = AgentPaneController.historyTimeout
        AgentPaneController.historyTimeout = 0.5
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneController.historyTimeout = oldTimeout } }
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        client.listHangs = true

        try paneOpenMenu("history", in: window)
        let retry = try await waitForView(AgentPaneController.historyRetryID, in: window)
        let menuText = (try paneView(controller).popUpMenu?.rows.map(\.item.title) ?? []).joined(separator: " | ")
        XCTAssertTrue(menuText.contains("didn't answer in time"), menuText)
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.history.0", in: window))

        client.listHangs = false
        paneClick(retry, in: window)
        _ = try await waitForView("aere.agentPane.history.0", in: window)
        XCTAssertNil(driver.findView(identifier: AgentPaneController.historyRetryID, in: window), "the error went")
        XCTAssertEqual(client.listCalls, 2, "asked again")
    }

    /// (Fix: endless "Asking…") A resting chat (its agent's program closed) wakes when the history menu opens, and the
    /// menu lists the chats once it's back; it never sits on "Asking…".
    func testHistoryMenuOnARestingChatWakesItAndListsTheChats() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = sampleHistory()
        AgentPaneChat.restAfter = 0.3
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneChat.restAfter = 600 } }
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        try await paneSend("remember me", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let rested = await waitUntil(timeout: 3) { chat.phase == .resting }
        XCTAssertTrue(rested, "idle past restAfter, it rests")
        AgentPaneChat.restAfter = 600  // stays awake once woken

        try paneOpenMenu("history", in: window)
        _ = try await waitForView("aere.agentPane.history.0", in: window, timeout: 5)
        XCTAssertEqual(chat.wakeCount, 1, "opening the menu woke it")
        XCTAssertEqual(chat.phase, .ready)
        let lister = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertEqual(lister.listCalls, 1, "the woken agent was asked")
    }

    /// (Review R3-2) The menu closed while the chat woke, and the chat came back: its time limit passing later never says
    /// "didn't start in time"; the next open lists the chats.
    func testHistoryMenuClosedWhileTheChatWakesListsTheChatsLater() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = sampleHistory()
        let oldTimeout = AgentPaneController.historyTimeout
        AgentPaneController.historyTimeout = 0.5
        AgentPaneChat.restAfter = 0.3
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPaneController.historyTimeout = oldTimeout
                AgentPaneChat.restAfter = 600
            }
        }
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        try await paneSend("remember me", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let rested = await waitUntil(timeout: 3) { chat.phase == .resting }
        XCTAssertTrue(rested, "idle past restAfter, it rests")
        AgentPaneChat.restAfter = 600

        try paneOpenMenu("history", in: window)
        try paneView(controller).closeMenu()
        let ready = await waitUntil(timeout: 5) { chat.phase == .ready }
        XCTAssertTrue(ready, "it woke with the menu closed")
        try await Task.sleep(for: .seconds(1.5))  // past twice the time limit

        try paneOpenMenu("history", in: window)
        _ = try await waitForView("aere.agentPane.history.0", in: window, timeout: 5)
        let menuText = (try paneView(controller).popUpMenu?.rows.map(\.item.title) ?? []).joined(separator: " | ")
        XCTAssertFalse(menuText.contains("didn't start in time"), menuText)
        XCTAssertNil(driver.findView(identifier: AgentPaneController.historyRetryID, in: window))
    }

    func testHistoryNewestFirstSortsUndatedLast() {
        let now = Date()
        let list = [
            AgentChatSessionSummary(id: "old", title: "a", cwd: nil, updatedAt: now.addingTimeInterval(-500)),
            AgentChatSessionSummary(id: "none1", title: "b", cwd: nil, updatedAt: nil),
            AgentChatSessionSummary(id: "new", title: "c", cwd: nil, updatedAt: now),
            AgentChatSessionSummary(id: "none2", title: "d", cwd: nil, updatedAt: nil),
        ]
        XCTAssertEqual(AgentPaneController.newestFirst(list).map(\.id), ["new", "old", "none1", "none2"])
    }

    func testAnAgentWithoutHistoryHasNoHistoryButtonAndIsNotReopened() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        window.layoutIfNeeded()
        XCTAssertTrue(pane.historyButton.isHidden)
        XCTAssertNil(AgentPaneLastChat.load(), "nothing to reopen")
        controller.agentPaneController.close(animated: false)
        XCTAssertTrue(panePressShortcut(in: window))
        let reopenedPane = try paneView(controller)
        let fresh = await waitUntil(timeout: 3) { controller.agentPaneController.chat?.isNewChat == true }
        XCTAssertTrue(fresh, "a new chat, as before")
        XCTAssertTrue(reopenedPane.recentList.rows.isEmpty, "nothing in Recent")
    }

    func testOpeningThePaneAgainGoesBackToTheLastChat() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = sampleHistory()
        rig.launcher.choiceList[1] = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil,
                                                          models: [])
        let (controller, window) = try paneWindow()
        let first = try await paneOpenChat(rig, in: controller, window: window)
        // (The fake names every new session alike: the box's own chat is Codex's, so it can't pass for the old one.)
        AgentPaneLastAgent.save(.codex)
        try await paneSend("remember me", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let id = try XCTUnwrap(controller.agentPaneController.chat?.agentSessionID)
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, id)
        XCTAssertEqual(AgentPaneLastChat.load()?.kind, .claude)

        // (Agents redesign PR 2) Closed (the agent ends), then opened: a new chat, with that chat first in Recent; a
        // click goes straight back into that session ("Keep going").
        controller.agentPaneController.close(animated: false)
        let ended = await waitUntil(timeout: 3) { !first.isAlive }
        XCTAssertTrue(ended, "the agent ended with the pane")
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        let listed = await waitUntil(timeout: 5) { pane.recentList.rows.count == 1 && controller.agentPaneController.chat != nil }
        XCTAssertTrue(listed, "Recent: \(pane.recentList.items)")
        XCTAssertEqual(pane.recentList.items.first?.title, "remember me")
        XCTAssertEqual(pane.recentList.items.first?.state, "Today")
        window.layoutIfNeeded()
        paneClick(try paneFind("aere.agentPane.recent.0", in: window), in: window)
        let back = await waitUntil(timeout: 5) {
            controller.agentPaneController.chat?.agentSessionID == id && controller.agentPaneController.chat?.phase == .ready
        }
        XCTAssertTrue(back, "reopened the last chat")
        let second = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertFalse(second === first)
        XCTAssertEqual(second.loaded, [id], "\(rig.launcher.clients.map { "\($0.kind) loaded \($0.loaded) closed \($0.closed)" })")
        XCTAssertEqual(controller.agentPaneController.chats.count, 1, "the empty new chat gave way")

        // New Chat: another new chat (the reopened one stays).
        let reopenedChat = try XCTUnwrap(controller.agentPaneController.chat)
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        let fresh = await waitUntil(timeout: 3) {
            controller.agentPaneController.chat?.isNewChat == true && controller.agentPaneController.chat !== reopenedChat
        }
        XCTAssertTrue(fresh, "a new chat box")
    }

    /// (Bug 2026-12-13) A saved last chat the agent can't find ("Resource not found") used to open the pane on a red
    /// "Couldn't reopen that chat" line. Now the pane quietly starts a new chat and forgets the stale one.
    func testOpeningThePaneWithAStaleLastChatQuietlyStartsANewOne() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = sampleHistory()
        let (controller, window) = try paneWindow()
        var old = AgentPaneLastChat(kind: .claude, sessionID: "gone-1", cwd: "/tmp", title: "Old")
        old.profileID = controller.currentSpace.profileID
        AgentPaneLastChat.save(old)
        XCTAssertTrue(panePressShortcut(in: window))
        let ready = await waitUntil(timeout: 5) { controller.agentPaneController.chat?.phase == .ready }
        XCTAssertTrue(ready, "a new chat")
        XCTAssertNotEqual(controller.agentPaneController.chat?.agentSessionID, "gone-1", "nothing reopens by itself")
        // (Agents redesign PR 2) Recent lists it; reopening it when the agent no longer has it quietly starts a new one.
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.recentList.rows.count == 1 }
        XCTAssertEqual(pane.recentList.items.first?.title, "Old")
        window.layoutIfNeeded()
        paneClick(try paneFind("aere.agentPane.recent.0", in: window), in: window)
        let reopened = await waitUntil(timeout: 5) {
            rig.launcher.clients.count == 2 && controller.agentPaneController.chat?.phase == .ready
        }
        XCTAssertTrue(reopened)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        XCTAssertNotEqual(chat.agentSessionID, "gone-1")
        XCTAssertEqual(rig.launcher.clients.last?.loaded, [], "the stale session wasn't loaded")
        XCTAssertTrue(paneTranscriptText(controller).hasPrefix("N: Couldn't reopen that chat"), "one plain line, as it was asked for")
        XCTAssertNil(AgentPaneLastChat.load(), "the stale chat is forgotten")
        XCTAssertTrue(AgentPaneRecentChats.load().isEmpty, "and gone from Recent")
        await paneSnapshot(window, "agent-pane-stale-last-chat")
    }

    // MARK: Review round

    /// When the chat ends, its pages (on the Agent profile's data) close: none stays as an unmarked tab the person might
    /// sign in on, and ⇧⌘T doesn't bring one back with the person's cookies.
    func testAnEndedChatsAgentTabsCloseAndDontComeBackWithShiftCmdT() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let mine = try await openTabAndWait(fixtureURL("/pane/page"))
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let tab = try await agentTab(try chatSession(controller))
        XCTAssertNotNil(controller.workspace.items[tab.id])
        let closedBefore = controller.recentlyClosedURLs.count
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        let gone = await waitUntil(timeout: 3) { controller.workspace.items[tab.id] == nil }
        XCTAssertTrue(gone, "the ended chat's page closed")
        XCTAssertNotNil(controller.workspace.items[mine.id], "the person's own tab stays")
        XCTAssertEqual(controller.recentlyClosedURLs.count, closedBefore, "nothing for ⇧⌘T to reopen")
    }

    /// A pinned agent tab becomes the person's ordinary tab (it is saved, and no longer on the Agent profile's data).
    func testPinningAnAgentTabMakesItThePersons() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let tab = try await agentTab(try chatSession(controller))
        controller.workspace.pin(tab.id)
        let item = try XCTUnwrap(controller.workspace.items[tab.id])
        XCTAssertEqual(item.section, .pinned)
        XCTAssertNil(item.dataProfileID, "now an ordinary tab of the person's profile")
    }

    /// (Review) Favorites keep an agent tab the same way: by the menu (`addToFavorites`) or by dragging (`move`).
    func testMakingAnAgentTabAFavoriteMakesItThePersons() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let session = try chatSession(controller)
        let first = try await agentTab(session)
        controller.workspace.addToFavorites(first.id)
        let favorite = try XCTUnwrap(controller.workspace.items[first.id])
        XCTAssertEqual(favorite.section, .favorite)
        XCTAssertNil(favorite.dataProfileID, "Add to Favorites makes it the person's")
        let second = try await agentTab(session)
        XCTAssertNotNil(controller.workspace.items[second.id]?.dataProfileID)
        controller.workspace.move(second.id, to: .favorite, parentID: nil, index: nil, in: controller.currentSpace)
        let moved = try XCTUnwrap(controller.workspace.items[second.id])
        XCTAssertEqual(moved.section, .favorite)
        XCTAssertNil(moved.dataProfileID, "dragging it to Favorites makes it the person's")
    }

    /// (Security review 2026-12-16, SEC-D1) An agent tab in a Today folder (a tidy or a drag puts it there) doesn't come back
    /// as the person's tab when the folder is deleted and brought back (⇧⌘T, Undo), and archiving one keeps nothing of it.
    func testAnAgentTabNeverComesBackAsThePersonsFromAFolderOrTheArchive() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let session = try chatSession(controller)
        let first = try await agentTab(session)
        let folder = controller.workspace.newTodayFolder(in: controller.currentSpace, containing: first.id)
        XCTAssertEqual(controller.workspace.items[first.id]?.parentID, folder.id)
        XCTAssertNotNil(controller.workspace.items[first.id]?.dataProfileID, "still on the agent's data inside the folder")
        controller.deleteItem(folder.id)
        XCTAssertNil(controller.workspace.items[first.id])
        controller.reopenClosedTab()
        await controller.waitForReopens()
        XCTAssertNil(controller.workspace.items[first.id], "not brought back as the person's tab")
        XCTAssertNil(controller.workspace.items[folder.id], "nor its folder, with nothing in it")
        XCTAssertFalse(controller.workspace.items.values.contains { $0.url?.path == "/pane/agent" }, "nor its page")

        let second = try await agentTab(session)
        controller.archiveTab(id: second.id)
        XCTAssertNil(controller.workspace.items[second.id], "closed")
        let archived = await controller.workspace.archivedTabs(for: controller.currentSpace.profileID)
        XCTAssertFalse(archived.contains { $0.id == second.id || $0.url?.contains("/pane/agent") == true },
                       "nothing of it in the person's archive")
    }

    /// (Review) A pop-up from an agent tab is an agent tab too: it closes with the chat, kept off ⇧⌘T, and the window
    /// says how many agent tabs closed.
    func testAnAgentTabsPopUpClosesWithTheChat() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let tab = try await agentTab(try chatSession(controller))
        let before = Set(controller.workspace.items.keys)
        _ = try await evaluateJavaScript("window.open('\(fixtureURL("/pane/page").absoluteString)'); 0", in: try webView(of: tab))
        var popupID: UUID?
        let opened = await waitUntil(timeout: 5) {
            popupID = controller.workspace.items.values.first { !before.contains($0.id) && $0.kind == .tab }?.id
            return popupID != nil
        }
        XCTAssertTrue(opened, "the pop-up opened as a sidebar tab")
        let popup = try XCTUnwrap(popupID)
        XCTAssertEqual(controller.workspace.items[popup]?.dataProfileID, controller.workspace.items[tab.id]?.dataProfileID,
                       "on the agent's data, like its opener")
        XCTAssertNotNil(controller.workspace.items[popup]?.dataProfileID)
        let closedBefore = controller.recentlyClosedURLs.count
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        let gone = await waitUntil(timeout: 3) {
            controller.workspace.items[popup] == nil && controller.workspace.items[tab.id] == nil
        }
        XCTAssertTrue(gone, "the pop-up closed with the chat")
        XCTAssertEqual(controller.recentlyClosedURLs.count, closedBefore, "nothing for ⇧⌘T to reopen")
        XCTAssertEqual(controller.rootView.pageNotice.message, "2 agent tabs closed with the chat. Pin a tab to keep it.")
    }

    /// A live echo of the person's message (not a replay) doesn't add a second user row.
    func testALiveUserEchoIsIgnored() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("hello once", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        client.emitForTests(.userMessageChunk("hello once"))
        try await Task.sleep(for: .milliseconds(200))
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        chat.flush()
        let users = chat.entries.filter { if case .user = $0.kind { true } else { false } }
        XCTAssertEqual(users.count, 1, "\(paneTranscriptText(controller))")
    }
}
