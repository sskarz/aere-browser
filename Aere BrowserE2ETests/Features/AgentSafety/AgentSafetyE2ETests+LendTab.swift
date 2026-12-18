@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Lend a tab) The person hands one of their own tabs to a running agent session ("Let an Agent Use This Tab" in the
/// tab's right-click menu, `AgentSessionManager.lend`) and gets it back, open, when the session ends or they take it
/// back ("Take This Tab Back", `AgentSession.takeBack`). REAL sessions and safety, the fake driver.
extension AgentSafetyE2ETests {
    // MARK: Helpers

    /// A tab of the person's own, on A's `/safety/home`, in the first window.
    func personsTab(_ path: String = "/safety/home") async throws -> WebKitTab {
        let opened = try await openTabAndWait(urlA(path))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        XCTAssertNil(tab.state.agentControl, "the person's own tab")
        return tab
    }

    /// `AgentSessionManager.lend` refuses with `code`, and the tab is left as it was (the person's, when it was).
    func expectLendRefused(_ tab: WebKitTab, to session: AgentSession, _ code: AgentError.Code,
                           file: StaticString = #filePath, line: UInt = #line) async {
        let before = tab.state.agentControl
        await expectAgentError(code, file: file, line: line) { try await AgentSessionManager.shared.lend(tab, to: session) }
        XCTAssertEqual(tab.state.agentControl, before, "the tab's control is unchanged", file: file, line: line)
        guard before == nil else { return }
        XCTAssertFalse(session.isLent(tab.id), file: file, line: line)
        XCTAssertFalse(session.liveTabs.contains { $0 === tab }, file: file, line: line)
    }

    // MARK: Lending

    /// Lending marks the tab as the session's, the driver attaches, the session's `tabs` lists it, the session holds read
    /// (not act) on its origin for the session and reads it without a card; the tab keeps its window, Space and data.
    func testLendingATabMarksItAndGrantsReadOnItsOrigin() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab()
        let item = try XCTUnwrap(try workspace.items[tab.id])
        let spaceID = item.spaceID

        try await AgentSessionManager.shared.lend(tab, to: session)

        XCTAssertEqual(tab.state.agentControl, session.controlState)
        XCTAssertTrue(session.isLent(tab.id))
        XCTAssertTrue(session.liveTabs.contains { $0 === tab })
        XCTAssertFalse(session.ownTabIDs.contains(tab.id), "not one of the agent's own tabs")
        XCTAssertTrue(fake.attached.contains(AgentTabID(tab.id)), "the driver attached")
        let read = safety.grants.coverage(origin: originA, needed: .read, session: session)
        XCTAssertEqual(read?.scope, .session, "read on the page's origin, for the session")
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .act, session: session), "acting still asks")

        // Where it is and whose data it uses: unchanged.
        XCTAssertTrue(try workspace.items[tab.id] === item)
        XCTAssertEqual(try workspace.items[tab.id]?.spaceID, spaceID)
        XCTAssertNil(try workspace.items[tab.id]?.dataProfileID, "the person's own data, never the Agent profile's")

        // The agent learns about it through `tabs`, and can read it with no card.
        let listed = try await session.tabs()
        XCTAssertEqual(listed.map(\.tab), [AgentTabID(tab.id)])
        XCTAssertEqual(listed.first?.isAgentControlled, true)
        var step = agentStep(.read)
        step.tab = AgentTabID(tab.id)
        guard case .snapshot(let snapshot) = try await session.perform(step) else { return XCTFail("a snapshot") }
        XCTAssertTrue(snapshot.text.contains("Safety Home"))
        XCTAssertNil(safety.presenter.shownCard)
    }

    /// Refused, and the tab left alone: a tab in a private window, a tab another agent already uses (or this one), a
    /// page agents may never open, an ended session, Agents off.
    func testLendingRefusesPrivateControlledAndBlockedTabs() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let other = try await openAgentSession("Other Agent")

        // A tab an agent already uses: lent to another session, or the agent's own tab.
        let lent = try await personsTab()
        try await AgentSessionManager.shared.lend(lent, to: other)
        await expectLendRefused(lent, to: session, .blocked)
        await expectLendRefused(lent, to: other, .blocked)
        XCTAssertEqual(lent.state.agentControl?.sessionID, other.id, "still the other agent's")
        let own = try await formTab(other)
        await expectLendRefused(own, to: session, .blocked)

        // A hard-blocked page (a checkout).
        let checkout = try await personsTab("/checkout")
        await expectLendRefused(checkout, to: session, .blocked)
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .read, session: session))

        // An ended session.
        let plain = try await personsTab("/safety/a-other")
        let ended = try await openAgentSession("Ended Agent")
        AgentSessionManager.shared.closeSession(ended.id)
        await expectLendRefused(plain, to: ended, .noSession)

        // A tab in a private window.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let privateTab = try XCTUnwrap(incognito.openTab(url: urlA("/safety/home")) as? WebKitTab)
        await expectLendRefused(privateTab, to: session, .blocked)
        XCTAssertNil(privateTab.state.agentControl)

        // Agents off.
        AereSettings.shared.setAgentsEnabled(false)
        await expectLendRefused(plain, to: session, .agentsOff)
    }

    /// A driver that can't attach: the lend fails and the tab is the person's again, unmarked and open.
    func testLendingUndoesItselfWhenTheDriverCantAttach() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab()
        fake.attachError = AgentError.make(.internalError, "no attach")
        await expectAgentError(.internalError) { try await AgentSessionManager.shared.lend(tab, to: session) }
        XCTAssertNil(tab.state.agentControl)
        XCTAssertNil(tab.state.agentAwakeUntil)
        XCTAssertFalse(session.isLent(tab.id))
        XCTAssertTrue(session.tabIDs.isEmpty)
        XCTAssertFalse(tab.isClosed)
        XCTAssertNotNil(try workspace.items[tab.id])
    }

    // MARK: Giving it back

    /// The session ends: the lent tab goes back to the person, open and unmarked, while an agent's own tab of a pane
    /// chat (Agent profile data in the person's sidebar) closes with it as before.
    func testEndingTheSessionGivesALentTabBackOpen() async throws {
        let fake = realRig()
        let browser = try self.browser
        let handle = try await AgentSessionManager.shared.openSession(for: .test("Pane Agent"), homeWindow: browser)
        let session = try XCTUnwrap(handle as? AgentSession)
        XCTAssertTrue(session.homeWindow === browser)
        let own = try await formTab(session)
        XCTAssertNotNil(try workspace.items[own.id]?.dataProfileID, "the agent's own tab uses the Agent profile's data")
        let tab = try await personsTab()
        try await AgentSessionManager.shared.lend(tab, to: session)
        XCTAssertEqual(Set(session.liveTabs.map(\.id)), [own.id, tab.id])

        AgentSessionManager.shared.closeSession(session.id)

        let ownClosed = await waitUntil(timeout: 3) { (try? self.workspace.items[own.id]) == nil }
        XCTAssertTrue(ownClosed, "the agent's own tab closed with the chat")
        XCTAssertFalse(tab.isClosed, "the lent tab is still open")
        XCTAssertNotNil(try workspace.items[tab.id], "still in the person's sidebar")
        XCTAssertNil(tab.state.agentControl, "unmarked")
        XCTAssertNil(tab.state.agentAwakeUntil)
        XCTAssertTrue(session.lentTabIDs.isEmpty)
        let detached = await waitUntil(timeout: 3) { fake.detached.contains(AgentTabID(tab.id)) }
        XCTAssertTrue(detached, "the driver let it go")
        XCTAssertEqual(tab.state.title, "Safety Home", "the page is untouched")
    }

    /// The same for a session from outside (no home window, its own tabs in the Agents Space): the lent tab stays open.
    func testEndingAnOutsideSessionLeavesALentTabOpen() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let own = try await formTab(session)
        let tab = try await personsTab()
        try await AgentSessionManager.shared.lend(tab, to: session)

        AgentSessionManager.shared.closeSession(session.id)

        XCTAssertFalse(tab.isClosed)
        XCTAssertNotNil(try workspace.items[tab.id])
        XCTAssertNil(tab.state.agentControl)
        XCTAssertNil(own.state.agentControl, "the agent's own tab lost control as before")
    }

    /// Stop pauses a lent tab like any of the session's tabs; it stays open and lent.
    func testStopPausesALentTabAndKeepsItOpen() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab()
        try await AgentSessionManager.shared.lend(tab, to: session)
        session.stop()
        XCTAssertEqual(tab.state.agentControl?.isPaused, true)
        XCTAssertFalse(tab.isClosed)
        XCTAssertTrue(session.isLent(tab.id))
    }

    /// Take back: the tab is unmarked and open where it was, the driver detaches, `tabs` no longer lists it and the
    /// session's next call on it fails. A tab that isn't lent can't be "taken back" (the agent's own tab stays).
    func testTakingATabBackUnmarksItAndTheAgentsNextCallFails() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        let own = try await formTab(session)
        let tab = try await personsTab()
        try await AgentSessionManager.shared.lend(tab, to: session)

        XCTAssertFalse(session.takeBack(own.id), "the agent's own tab isn't the person's to take back")
        XCTAssertEqual(own.state.agentControl?.sessionID, session.id)

        XCTAssertTrue(session.takeBack(tab.id))
        XCTAssertNil(tab.state.agentControl)
        XCTAssertNil(tab.state.agentAwakeUntil)
        XCTAssertFalse(tab.isClosed)
        XCTAssertNotNil(try workspace.items[tab.id], "open where it was")
        XCTAssertFalse(session.isLent(tab.id))
        XCTAssertFalse(session.tabIDs.contains(tab.id))
        let detached = await waitUntil(timeout: 3) { fake.detached.contains(AgentTabID(tab.id)) }
        XCTAssertTrue(detached)

        let listed = try await session.tabs()
        XCTAssertEqual(listed.map(\.tab), [AgentTabID(own.id)], "only the agent's own tab")
        var step = agentStep(.read)
        step.tab = AgentTabID(tab.id)
        await expectAgentError(.noSuchTab) { _ = try await session.perform(step) }
        XCTAssertFalse(session.takeBack(tab.id), "already back")

        // The session goes on with its own tab; ending it later leaves the taken-back tab alone.
        AgentSessionManager.shared.closeSession(session.id)
        XCTAssertFalse(tab.isClosed)
    }

    // MARK: The sidebar's menu

    /// The tab's right-click menu: "Let an Agent Use This Tab ▸" lists the running sessions (a second one of the same
    /// agent numbered), or one disabled "No agent is running"; choosing one lends the tab; a lent tab offers "Take This
    /// Tab Back" instead. Nothing with Agents off, in a private window, on an agent's own tab or a hard-blocked page.
    func testSidebarMenuLendsAndTakesBackATab() async throws {
        _ = realRig()
        let browser = try self.browser
        let tab = try await personsTab()
        let target = SidebarMenuTarget.item(tab.id)

        var menu = try XCTUnwrap(browser.menu(for: target))
        let none = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.lendTab.none"))
        XCTAssertEqual(none.title, "No agent is running")
        XCTAssertFalse(none.isEnabled)
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.lendTab")?.title, "Let an Agent Use This Tab")
        XCTAssertNil(menu.item(withIdentifier: "aere.menu.takeTabBack"))

        let first = try await openAgentSession()
        let second = try await openAgentSession()
        menu = try XCTUnwrap(browser.menu(for: target))
        XCTAssertNil(menu.item(withIdentifier: "aere.menu.lendTab.none"))
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.lendTab.1")?.title, "Test Agent")
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.lendTab.2")?.title, "Test Agent · 2")
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.lendTab.2")?.isEnabled, true)

        try press("aere.menu.lendTab.2", in: menu)
        let lent = await waitUntil(timeout: 3) { tab.state.agentControl?.sessionID == second.id }
        XCTAssertTrue(lent, "the second session has the tab")
        XCTAssertNil(first.liveTabs.first)
        XCTAssertTrue(second.isLent(tab.id))

        menu = try XCTUnwrap(browser.menu(for: target))
        XCTAssertNil(menu.item(withIdentifier: "aere.menu.lendTab"), "a tab an agent uses can't be lent again")
        try press("aere.menu.takeTabBack", in: menu)
        XCTAssertNil(tab.state.agentControl)
        XCTAssertFalse(tab.isClosed)
        XCTAssertNotNil(try XCTUnwrap(browser.menu(for: target)).item(withIdentifier: "aere.menu.lendTab"), "offered again")

        // An agent's own tab: neither entry.
        let own = try await formTab(first)
        let agentController = try XCTUnwrap(AgentSessionManager.shared.windows.controllers.first { $0.workspace.items[own.id] != nil })
        let ownIDs = menuIdentifiers(for: .item(own.id), in: agentController)
        XCTAssertFalse(ownIDs.contains { $0.hasPrefix("aere.menu.lendTab") || $0 == "aere.menu.takeTabBack" }, "\(ownIDs)")

        // A hard-blocked page: no entry.
        let checkout = try await personsTab("/checkout")
        XCTAssertFalse(menuIdentifiers(for: .item(checkout.id), in: browser).contains("aere.menu.lendTab"))

        // A private window: no entry.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let privateTab = try XCTUnwrap(incognito.openTab(url: urlA("/safety/home")) as? WebKitTab)
        _ = await waitForLoad(of: privateTab)
        XCTAssertFalse(menuIdentifiers(for: .item(privateTab.id), in: incognito).contains("aere.menu.lendTab"))

        // Agents off: no entry.
        AereSettings.shared.setAgentsEnabled(false)
        XCTAssertFalse(menuIdentifiers(for: target, in: browser).contains("aere.menu.lendTab"))
    }
}
