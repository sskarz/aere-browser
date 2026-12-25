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

    /// (SEC-H2) Lending needs "Let agents use my signed-in sessions" (a lent tab runs on the person's signed-in data):
    /// turned on (with its consent) for the test, off again at teardown. Sessions opened before keep the Agent profile.
    func allowLending() {
        guard !AereSettings.shared.agentsMayUseSignedInSessions else { return }
        AereSettings.shared.setAgentsUseSignedInSessions(false)
        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())
        addTeardownBlock { @MainActor in AereSettings.shared.setAgentsUseSignedInSessions(false) }
    }

    /// A tab of the person's own, on A's `/safety/home`, in the first window. Lending is allowed from here on
    /// (`allowLending`).
    func personsTab(_ path: String = "/safety/home") async throws -> WebKitTab {
        allowLending()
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

    /// Lending marks the tab as the session's (and as lent), the driver attaches, the session's `tabs` lists it, the tab
    /// holds read (not act) on its origin for the session, kept for that tab only, and the agent reads it without a card;
    /// the tab keeps its window, Space and data, and still asks before it leaves a page.
    func testLendingATabMarksItAndGrantsReadOnItsOrigin() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab()
        let item = try XCTUnwrap(try workspace.items[tab.id])
        let spaceID = item.spaceID

        try await AgentSessionManager.shared.lend(tab, to: session)

        var expected = session.controlState
        expected.lentTabID = tab.id
        XCTAssertEqual(tab.state.agentControl, expected)
        XCTAssertTrue(session.isLent(tab.id))
        XCTAssertTrue(session.liveTabs.contains { $0 === tab })
        XCTAssertFalse(session.ownTabIDs.contains(tab.id), "not one of the agent's own tabs")
        XCTAssertTrue(fake.attached.contains(AgentTabID(tab.id)), "the driver attached")
        let read = safety.grants.coverage(origin: originA, needed: .read, session: session, lentTab: tab.id)
        XCTAssertEqual(read?.scope, .session, "read on the page's origin, for the session")
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .act, session: session, lentTab: tab.id), "acting still asks")
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .read, session: session),
                     "kept for the lent tab, never one of the session's own grants")
        XCTAssertFalse(tab.isAgentsOwnTab)
        XCTAssertEqual(LeavePageGate.tabsThatMayAsk([tab]).count, 1, "the person's page still asks before it goes")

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
        XCTAssertFalse(safety.grants.holdsLentGrants(checkout.id, session: session.id))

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
    /// chat (Agent profile data in the person's sidebar) closes with it as before. (Review) `closeEndedAgentTabs` closes
    /// any tab of the list whose row carries a data profile; the lent tab's row is given the own tab's here, so only
    /// leaving lent tabs out of that list (`end()`) keeps it open. The grants kept for it go with the session.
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
        let lentItem = try XCTUnwrap(try workspace.items[tab.id])
        lentItem.dataProfileID = try XCTUnwrap(try workspace.items[own.id]?.dataProfileID)
        defer { lentItem.dataProfileID = nil }
        XCTAssertTrue(safety.grants.holdsLentGrants(tab.id, session: session.id))

        AgentSessionManager.shared.closeSession(session.id)

        let ownClosed = await waitUntil(timeout: 3) { (try? self.workspace.items[own.id]) == nil }
        XCTAssertTrue(ownClosed, "the agent's own tab closed with the chat")
        XCTAssertFalse(tab.isClosed, "the lent tab is still open")
        XCTAssertNotNil(try workspace.items[tab.id], "still in the person's sidebar")
        XCTAssertNil(tab.state.agentControl, "unmarked")
        XCTAssertNil(tab.state.agentAwakeUntil)
        XCTAssertTrue(session.lentTabIDs.isEmpty)
        XCTAssertFalse(safety.grants.holdsLentGrants(tab.id, session: session.id), "its grants ended with the session")
        let detached = await waitUntil(timeout: 3) { fake.detached.contains(AgentTabID(tab.id)) }
        XCTAssertTrue(detached, "the driver let it go")
        XCTAssertEqual(tab.state.title, "Safety Home", "the page is untouched")
    }

    /// Bug class (#2415): a project's thread that woke while its window showed a Space of another profile got that profile's logins.
    func testAChatsSessionUsesItsOwnProfileWhateverTheWindowShows() async throws {
        _ = realRig()
        let settings = AereSettings.shared, was = settings.agentsUseSignedInSessions
        settings.setAgentsUseSignedInSessions(true, consentAt: Date())
        defer { settings.setAgentsUseSignedInSessions(was, consentAt: was ? Date() : nil) }
        let browser = try self.browser, own = browser.currentSpace
        let work = try workspace.createProfileWithSpace(name: "Work").space
        browser.switchToSpace(work.id)
        XCTAssertEqual(browser.currentSpace.profileID, work.profileID)
        func profile(_ wanted: UUID?) async throws -> AgentSession {
            let handle = try await AgentSessionManager.shared.openSession(for: .test("Pane Agent"), homeWindow: browser, profileID: wanted)
            return try XCTUnwrap(handle as? AgentSession)
        }
        let chats = try await profile(own.profileID)
        XCTAssertEqual(chats.profileID, own.profileID)
        XCTAssertTrue(chats.usesSignedInSessions)
        let new = try await profile(nil)
        XCTAssertEqual(new.profileID, work.profileID, "a new chat: the one the window shows")
        let gone = try await profile(UUID())
        XCTAssertFalse(gone.usesSignedInSessions, "its profile was deleted: nobody's logins")
        for session in [chats, new, gone] { AgentSessionManager.shared.closeSession(session.id) }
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

    /// (Review) Take back drops the grants kept for the tab (the read from lending it included) and takes strict mode's
    /// list off it; the session never held them itself.
    func testTakingATabBackDropsItsGrantsAndStrictList() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        AereSettings.shared.setAgentsStrict(true)
        defer { AereSettings.shared.setAgentsStrict(false) }
        await safety.followStrictSetting(session)
        let tab = try await personsTab()
        try await AgentSessionManager.shared.lend(tab, to: session)
        XCTAssertNotNil(safety.grants.coverage(origin: originA, needed: .read, session: session, lentTab: tab.id))
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .read, session: session))
        XCTAssertTrue(safety.grants.strictOrigins(session: session).contains(originA), "strict mode lets the lent tab's origin through")
        let attached = await waitUntil(timeout: 5) { self.safety.strict.isAttached(tab, session: session.id) }
        XCTAssertTrue(attached, "strict mode's list is on the lent tab")

        XCTAssertTrue(session.takeBack(tab.id))

        XCTAssertFalse(safety.grants.holdsLentGrants(tab.id, session: session.id))
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .read, session: session, lentTab: tab.id))
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .read, session: session), "nor does the session hold it")
        XCTAssertFalse(safety.grants.strictOrigins(session: session).contains(originA))
        XCTAssertFalse(safety.strict.isAttached(tab, session: session.id), "strict mode's list is off the returned tab")
        try await settle()  // the recompile after the take back doesn't put it back
        XCTAssertFalse(safety.strict.isAttached(tab, session: session.id))
    }

    /// (Review) What the session holds from its own tabs (act on the same site, a profile's "Always") doesn't count on a
    /// tab the person lent: acting there still raises the card, which offers no "Always allow", and an "Always" answered
    /// there is kept for that tab for the session, never saved for the profile.
    func testTheSessionsOwnGrantsDontCoverALentTab() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let own = try await formTab(session)  // act on A for the session, from its own tab
        XCTAssertNotNil(safety.grants.coverage(origin: originA, needed: .act, session: session))
        let tab = try await personsTab("/agents/form")
        try await AgentSessionManager.shared.lend(tab, to: session)

        var click = agentStep(.click, ref: "b1")
        click.tab = AgentTabID(tab.id)
        let task = performTask(session, click)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .act(origin: originA), "acting on the lent tab asks, whatever the session holds")
        let window = try XCTUnwrap(card.window)
        XCTAssertTrue(driver.findViews(identifier: "aere.agentGrant.always", in: window).isEmpty, "no Always allow")
        XCTAssertFalse(driver.findViews(identifier: "aere.agentGrant.allow", in: window).isEmpty)
        try await answerCard("aere.agentGrant.act", scope: "always")
        _ = try await task.value
        let clicked = await waitUntil(timeout: 3) { tab.state.title == "clicked" }
        XCTAssertTrue(clicked)
        XCTAssertEqual(safety.grants.coverage(origin: originA, needed: .act, session: session, lentTab: tab.id)?.scope, .session,
                       "kept for the lent tab, for the session")
        XCTAssertNil(safety.grants.folderGrant(origin: originA, profileID: session.profileID), "no Always grant saved")
        XCTAssertNil(safety.grants.folderGrant(origin: originA, profileID: tab.profile.id))
        XCTAssertEqual(own.state.title, "Agent Form", "the agent's own tab is untouched")

        // A profile's Always grant doesn't count there either; nor do run or the session's upload folders.
        grantDirectly(originA, .act, scope: .folder, to: session)
        let profileID = session.profileID
        defer { AgentSafety.shared?.grants.removeFolderGrant(origin: originA, profileID: profileID) }
        XCTAssertNotNil(safety.grants.coverage(origin: originA, needed: .act, session: session))
        XCTAssertEqual(safety.grants.coverage(origin: originA, needed: .act, session: session, lentTab: tab.id)?.scope, .session)
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session, lentTab: tab.id))
        AgentSafety.setRunAllowed(true, for: session.id)
        var run = agentStep(.run)
        run.js = "1"
        run.tab = AgentTabID(tab.id)
        await expectAgentError(.blocked) { _ = try await session.perform(run) }
        let folder = FileManager.default.temporaryDirectory
        XCTAssertTrue(AgentSafety.grantUploadFolder(folder, for: session.id))
        XCTAssertTrue(safety.uploadFolders(for: AgentTabID(tab.id)).isEmpty)
        XCTAssertFalse(safety.uploadFolders(for: AgentTabID(own.id)).isEmpty)
    }

    /// (Review) A call waiting on the card of a lent tab ends as `.noSuchTab` when the person takes the tab back.
    func testTakingATabBackEndsTheCallWaitingOnItsCard() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab("/agents/form")
        try await AgentSessionManager.shared.lend(tab, to: session)
        var click = agentStep(.click, ref: "b1")
        click.tab = AgentTabID(tab.id)
        let task = performTask(session, click)
        _ = try await waitForCard()
        XCTAssertTrue(session.takeBack(tab.id))
        await expectFailure(task, .noSuchTab)
        let gone = await cardIsGone()
        XCTAssertTrue(gone, "its card went")
        XCTAssertNotEqual(tab.state.title, "clicked")
    }

    /// (Review) A pop-up a lent tab's page opens runs on the person's data too: it is lent with it (its own "Take This
    /// Tab Back", never one of the agent's own tabs) and goes back, open, when the person takes the tab back.
    func testAPopupFromALentTabIsLentAndGoesBackWithIt() async throws {
        _ = realRig()
        let browser = try self.browser
        let session = try await openAgentSession()
        let tab = try await personsTab("/agents/form")
        try await AgentSessionManager.shared.lend(tab, to: session)

        let clicked = try await clickElement("#pop", in: try XCTUnwrap(tab.webView))
        XCTAssertTrue(clicked)
        let joined = await waitUntil(timeout: 8) { session.liveTabs.count == 2 }
        XCTAssertTrue(joined, "a pop-up to the lent tab's own site opens and joins the session")
        let child = try XCTUnwrap(session.liveTabs.first { $0 !== tab })
        XCTAssertTrue(session.isLent(child.id), "lent with the tab that opened it")
        XCTAssertEqual(child.state.agentControl?.lentTabID, tab.id, "under the lent tab's grants")
        XCTAssertFalse(session.ownTabIDs.contains(child.id))
        XCTAssertNil(try workspace.items[child.id]?.dataProfileID, "the person's data, like the tab that opened it")
        XCTAssertTrue(menuIdentifiers(for: .item(child.id), in: browser).contains("aere.menu.takeTabBack"))

        XCTAssertTrue(session.takeBack(tab.id))
        XCTAssertNil(tab.state.agentControl)
        XCTAssertNil(child.state.agentControl, "the pop-up went back with it")
        XCTAssertFalse(child.isClosed, "open")
        XCTAssertNotNil(try workspace.items[child.id])
        XCTAssertTrue(session.tabIDs.isEmpty)
        XCTAssertTrue(session.lentTabIDs.isEmpty)
        XCTAssertFalse(safety.grants.holdsLentGrants(tab.id, session: session.id))
    }

    /// (Review) A call with no tab never takes the person's lent tab while the session has a tab of its own, and
    /// `navigate` with no tab opens the session's own tab rather than taking the lent page elsewhere.
    func testNavigateWithNoTabNeverTakesTheLentTab() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab()
        try await AgentSessionManager.shared.lend(tab, to: session)

        // With only the lent tab, a read with no tab reads it.
        guard case .snapshot(let lentPage) = try await session.perform(agentStep(.read)) else { return XCTFail("a snapshot") }
        XCTAssertTrue(lentPage.text.contains("Safety Home"))

        grantDirectly(originA, .read, to: session)  // the session may open A in its own tabs
        _ = try await session.navigate(urlA("/safety/a-other").absoluteString, tab: nil, newTab: false)
        XCTAssertEqual(tab.state.title, "Safety Home", "the person's page stayed where it was")
        XCTAssertEqual(tab.state.currentItemURL, urlA("/safety/home"))
        let ownID = try XCTUnwrap(session.ownTabIDs.first, "the session opened a tab of its own")
        XCTAssertNotEqual(ownID, tab.id)
        let own = try XCTUnwrap(session.liveTabs.first { $0.id == ownID })
        let loaded = await waitUntil(timeout: 8) { own.state.title == "Safety A Other" }
        XCTAssertTrue(loaded)

        // Now a call with no tab uses the session's own tab; a second navigate with no tab goes there too.
        guard case .snapshot(let ownPage) = try await session.perform(agentStep(.read)) else { return XCTFail("a snapshot") }
        XCTAssertTrue(ownPage.text.contains("Safety A Other"))
        _ = try await session.navigate(urlA("/safety/home").absoluteString, tab: nil, newTab: false)
        XCTAssertEqual(session.ownTabIDs, [ownID], "no other tab opened")
        XCTAssertEqual(session.liveTabs.count, 2)
        XCTAssertEqual(tab.state.currentItemURL, urlA("/safety/home"))
    }

    // MARK: Leases, the person's own browsing, waiting calls (review 2)

    /// (Review 2) Leases are per session AND lent tab: the agent's own tab going to B under the session's grant gets a
    /// short lease there, which never lets the person's lent tab load B without a card within those 30 s.
    func testAnOwnTabsLeaseDoesntOpenTheLentTab() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab()
        try await AgentSessionManager.shared.lend(tab, to: session)
        grantDirectly(originB, .read, to: session)  // the session's own grant: its own tabs may open B
        _ = try await session.navigate(urlB("/safety/other").absoluteString, tab: nil, newTab: true)
        let ownID = try XCTUnwrap(session.ownTabIDs.first, "the session opened a tab of its own")
        XCTAssertNotEqual(ownID, tab.id)
        XCTAssertTrue(safety.hasLease(originB, session: session.id), "the own tab's navigation leased B")
        XCTAssertFalse(safety.hasLease(originB, session: session.id, lentTab: tab.id), "not for the lent tab")
        XCTAssertEqual(tab.state.currentItemURL, urlA("/safety/home"), "the person's page stayed where it was")
        let requests = fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary)

        // Within the lease, the lent tab's page goes to B: the gate asks, and Deny keeps it on A.
        let webView = try XCTUnwrap(tab.webView)
        _ = try await evaluateJavaScript("location.href = '\(urlB("/safety/other").absoluteString)'; 0", in: webView)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originB), "the own tab's lease doesn't cover the lent tab")
        try await answerCard("aere.agentGrant.deny")
        try await settle()
        XCTAssertEqual(tab.state.title, "Safety Home")
        XCTAssertEqual(tab.state.currentItemURL, urlA("/safety/home"))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), requests,
                       "B saw nothing from the person's tab")
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session, lentTab: tab.id))
    }

    /// (Review 2) The person clicks a link in their lent tab: the click takes over (the agent is paused there) and
    /// the page goes to another site as in any tab of theirs, with no card, no grant and no lease for the agent; the tab
    /// is still lent. Once they give it back, the agent's next read there asks.
    func testThePersonsOwnBrowsingInALentTabAsksNothingAndGrantsNothing() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab()
        try await AgentSessionManager.shared.lend(tab, to: session)
        let webView = try XCTUnwrap(tab.webView)

        let clicked = try await clickElement("#toB", in: webView)
        XCTAssertTrue(clicked)
        XCTAssertEqual(tab.state.agentControl?.isPaused, true, "the person's click took over")
        XCTAssertEqual(tab.state.agentControl?.personHasControl, true, "the person, not the agent, paused it")
        XCTAssertTrue(safety.isPersonBrowsing(tab))
        let loaded = await waitUntil(timeout: 8) { tab.state.title == "Safety Other" }
        XCTAssertTrue(loaded, "the person's own navigation went through")
        XCTAssertEqual(safety.presenter.shownCount, 0, "no card for the person's own browsing")
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session, lentTab: tab.id),
                     "nothing recorded for the lent tab")
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session), "nor for the session")
        XCTAssertFalse(safety.hasLease(originB, session: session.id, lentTab: tab.id))
        XCTAssertFalse(safety.hasLease(originB, session: session.id))
        XCTAssertEqual(tab.state.agentControl?.lentTabID, tab.id, "still lent")
        XCTAssertTrue(session.isLent(tab.id))

        // Given back: the agent's read on B asks (the lent tab holds nothing there).
        AgentSessionManager.shared.giveBack(tab: tab.id)
        XCTAssertEqual(tab.state.agentControl?.isPaused, false)
        XCTAssertEqual(tab.state.agentControl?.personHasControl, false)
        var read = agentStep(.read)
        read.tab = AgentTabID(tab.id)
        let call = performTask(session, read)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originB))
        try await answerCard("aere.agentGrant.deny")
        await expectFailure(call, .notGranted)
    }

    /// (Review 4) Typing an address in a lent tab (the Command Bar, not web-view input) is the person taking it over,
    /// also after the agent's `handoff`: no grant or lease for the agent, no card, the load is their own browsing.
    func testTypingAnAddressInALentTabIsThePersonTakingItOver() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab()
        try await AgentSessionManager.shared.lend(tab, to: session)
        var handoff = agentStep(.handoff)
        handoff.tab = AgentTabID(tab.id)
        _ = try await session.perform(handoff)
        XCTAssertEqual(tab.state.agentControl?.isPaused, true)
        XCTAssertEqual(tab.state.agentControl?.personHasControl, false, "the agent's handoff isn't the person's control")

        let typed = urlB("/safety/other")
        AgentSafety.userTyped(typed, in: tab)
        tab.load(typed)
        XCTAssertEqual(tab.state.agentControl?.personHasControl, true, "typing an address took the tab over")
        XCTAssertTrue(safety.isPersonBrowsing(tab))
        let loaded = await waitUntil(timeout: 8) { tab.state.title == "Safety Other" }
        XCTAssertTrue(loaded, "the typed address loaded")
        XCTAssertEqual(safety.presenter.shownCount, 0, "no card for the person's own address")
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session, lentTab: tab.id))
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session))
        XCTAssertFalse(safety.hasLease(originB, session: session.id, lentTab: tab.id))
        XCTAssertFalse(safety.hasLease(originB, session: session.id))
    }

    /// (Review 2) Two calls need act on the lent tab: one card, the second waiting behind it. The person takes the tab
    /// back: both end `.noSuchTab`, the waiting call raises no card of its own afterwards and nothing is recorded.
    func testACallWaitingBehindALentTabsCardRaisesNoCardAfterTakeBack() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab("/agents/form")
        try await AgentSessionManager.shared.lend(tab, to: session)
        var click = agentStep(.click, ref: "b1")
        click.tab = AgentTabID(tab.id)
        let first = performTask(session, click)
        let second = performTask(session, click)
        _ = try await waitForCard()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(safety.presenter.pendingCount, 1, "one card for both calls")

        XCTAssertTrue(session.takeBack(tab.id))
        await expectFailure(first, .noSuchTab)
        await expectFailure(second, .noSuchTab)
        try await settle()
        XCTAssertNil(safety.presenter.shownCard, "no card came up for the waiting call")
        XCTAssertEqual(safety.presenter.shownCount, 1)
        XCTAssertFalse(safety.grants.holdsLentGrants(tab.id, session: session.id))
        XCTAssertNotEqual(tab.state.title, "clicked")
    }

    // MARK: Who paused the lent tab (review 3)

    /// (Review 3) The agent's own `handoff` pauses the lent tab but never makes it the person's own browsing: a script
    /// navigation to another, ungranted site still raises the card, and Deny keeps the page where it was. Once the person
    /// clicks in the page themselves it is theirs (no card), and Give back ends that.
    func testTheAgentsHandoffOnALentTabKeepsTheGateOn() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab()
        try await AgentSessionManager.shared.lend(tab, to: session)
        var handoff = agentStep(.handoff)
        handoff.tab = AgentTabID(tab.id)
        _ = try await session.perform(handoff)
        XCTAssertEqual(tab.state.agentControl?.isPaused, true, "the handoff paused the tab")
        XCTAssertEqual(tab.state.agentControl?.personHasControl, false, "the agent paused it, not the person")
        XCTAssertFalse(safety.isPersonBrowsing(tab))
        let requests = fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary)

        let webView = try XCTUnwrap(tab.webView)
        _ = try await evaluateJavaScript("location.href = '\(urlB("/safety/other").absoluteString)'; 0", in: webView)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originB), "the gate still asks after the agent's own handoff")
        try await answerCard("aere.agentGrant.deny")
        try await settle()
        XCTAssertEqual(tab.state.title, "Safety Home")
        XCTAssertEqual(tab.state.currentItemURL, urlA("/safety/home"))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), requests,
                       "B saw nothing from the person's tab")
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session, lentTab: tab.id))
        let shown = safety.presenter.shownCount

        // The person clicks in the page: from then on it is their own browsing.
        let clicked = try await clickElement("#toB", in: webView)
        XCTAssertTrue(clicked)
        XCTAssertEqual(tab.state.agentControl?.personHasControl, true, "the person's click gave them control")
        XCTAssertTrue(safety.isPersonBrowsing(tab))
        let loaded = await waitUntil(timeout: 8) { tab.state.title == "Safety Other" }
        XCTAssertTrue(loaded, "the person's own navigation went through")
        XCTAssertEqual(safety.presenter.shownCount, shown, "no card for the person's own browsing")
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session, lentTab: tab.id))

        AgentSessionManager.shared.giveBack(tab: tab.id)
        XCTAssertEqual(tab.state.agentControl?.isPaused, false)
        XCTAssertEqual(tab.state.agentControl?.personHasControl, false, "Give back ends the person's control")
        XCTAssertFalse(safety.isPersonBrowsing(tab))
    }

    /// (Review 3) A pop-up the person's own click opens while they browse their lent tab is their browsing too (paused,
    /// theirs); giving the lent tab back gives the pop-up back with it, so its page is gated again: a script navigation
    /// there to another, ungranted site raises the card.
    func testAPopupThePersonOpenedIsGivenBackWithTheLentTab() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab("/agents/form")
        try await AgentSessionManager.shared.lend(tab, to: session)

        let clicked = try await clickElement("#pop", in: try XCTUnwrap(tab.webView))
        XCTAssertTrue(clicked)
        XCTAssertTrue(safety.isPersonBrowsing(tab), "the person's click took over")
        let joined = await waitUntil(timeout: 8) { session.liveTabs.count == 2 }
        XCTAssertTrue(joined, "the pop-up opened and joined the session")
        let child = try XCTUnwrap(session.liveTabs.first { $0 !== tab })
        XCTAssertEqual(child.state.agentControl?.lentTabID, tab.id)
        XCTAssertEqual(child.state.agentControl?.isPaused, true, "opened while the person browses")
        XCTAssertTrue(safety.isPersonBrowsing(child), "their own click opened it: their browsing too")
        _ = await waitUntil(timeout: 8) { child.state.title == "Agent Other" }
        XCTAssertEqual(safety.presenter.shownCount, 0)

        AgentSessionManager.shared.giveBack(tab: tab.id)
        XCTAssertEqual(tab.state.agentControl?.isPaused, false)
        XCTAssertEqual(child.state.agentControl?.isPaused, false, "given back with the lent tab")
        XCTAssertEqual(child.state.agentControl?.personHasControl, false)
        XCTAssertFalse(safety.isPersonBrowsing(child))
        XCTAssertEqual(child.state.agentControl?.lentTabID, tab.id, "still lent")

        let requests = fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary)
        let childView = try XCTUnwrap(child.webView)
        _ = try await evaluateJavaScript("location.href = '\(urlB("/safety/other").absoluteString)'; 0", in: childView)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originB), "the pop-up is gated again")
        try await answerCard("aere.agentGrant.deny")
        try await settle()
        XCTAssertNotEqual(child.state.title, "Safety Other")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), requests)
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session, lentTab: tab.id))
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
        XCTAssertNil(menu.item(withIdentifier: "aere.menu.lendTab.signedInOff"))

        // (SEC-H2) "Let agents use my signed-in sessions" off: the submenu only says why, no session to choose. The
        // sessions are opened with it off, so they keep the Agent profile (their own tabs in the agent window).
        AereSettings.shared.setAgentsUseSignedInSessions(false)
        let first = try await openAgentSession()
        let second = try await openAgentSession()
        menu = try XCTUnwrap(browser.menu(for: target))
        let off = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.lendTab.signedInOff"))
        XCTAssertFalse(off.isEnabled)
        XCTAssertNil(menu.item(withIdentifier: "aere.menu.lendTab.1"), "no session offered while the switch is off")
        XCTAssertNil(menu.item(withIdentifier: "aere.menu.lendTab.none"))
        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())

        menu = try XCTUnwrap(browser.menu(for: target))
        XCTAssertNil(menu.item(withIdentifier: "aere.menu.lendTab.signedInOff"))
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
