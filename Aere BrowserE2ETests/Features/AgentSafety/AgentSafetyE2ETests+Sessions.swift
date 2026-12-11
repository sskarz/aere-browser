@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 2, sessions-profile) Session lifecycle, the Agent profile, agent tabs and the agent window.
extension AgentSafetyE2ETests {
    /// Off: sessions refuse, and nothing was created (no Agent profile, no agent window).
    func testSessionsAreOffWhileAgentsAreOff() async throws {
        _ = makeRig(agentsOn: false)
        let provider = try XCTUnwrap(AgentServices.shared.sessions)
        await expectAgentError(.agentsOff) { _ = try await provider.openSession(for: .test()) }
        XCTAssertNil(try workspace.agentProfileID, "no Agent profile while Agents are off")
        XCTAssertNil(agentWindowController)
        XCTAssertEqual(AereAppController.shared.browserControllers.count, 1)
        XCTAssertTrue(provider.openSessionIDs.isEmpty)
    }

    /// Switching Agents on makes the hidden Agent profile with its Agents Space once; a session's first navigation
    /// opens a marked tab in the agent window, behind the user's window; the audit hears about it.
    func testNavigateCreatesProfileSpaceAndMarkedTab() async throws {
        let rig = makeRig()
        let workspace = try self.workspace
        let profileID = try XCTUnwrap(workspace.agentProfileID, "the Agent profile exists once Agents are on")
        let profile = try XCTUnwrap(workspace.profile(profileID))
        XCTAssertEqual(profile.name, "Agent")
        XCTAssertTrue(workspace.isProfileHidden(profileID))
        XCTAssertFalse(workspace.visibleProfiles.contains { $0.id == profileID })
        let agentSpaces = workspace.spaces.filter { $0.profileID == profileID }
        XCTAssertEqual(agentSpaces.map(\.name), ["Agents"])
        XCTAssertNil(agentWindowController, "no window until a session needs one")

        let session = try await openAgentSession()
        XCTAssertEqual(session.profileID, profileID)
        XCTAssertFalse(session.usesSignedInSessions)
        let userWindow = try XCTUnwrap(try browser.window)
        let tab = try await navigateAgent(session)

        XCTAssertEqual(tab.profile.id, profileID, "the tab lives in the Agent profile")
        let item = try XCTUnwrap(workspace.items[tab.id])
        XCTAssertEqual(item.spaceID, agentSpaces.first?.id)
        XCTAssertEqual(tab.state.agentControl?.sessionID, session.id)
        XCTAssertEqual(tab.state.agentControl?.agentName, "Test Agent")
        XCTAssertEqual(tab.state.title, "Agent Page")
        XCTAssertEqual(rig.driver.attached, [AgentTabID(tab.id)])
        XCTAssertEqual(AereAppController.shared.browserControllers.count, 2, "one agent window besides the user's")
        let agent = try XCTUnwrap(agentWindowController)
        XCTAssertNotEqual(agent.window, userWindow)
        XCTAssertEqual(agent.currentSpace.id, agentSpaces.first?.id)
        XCTAssertEqual(agent.selectedTabID, tab.id)
        XCTAssertEqual(try browser.currentSpace.profileID, workspace.visibleSpaces.first?.profileID, "the user's window stays on theirs")
        XCTAssertFalse(workspace.visibleSpaces.contains { $0.id == agent.currentSpace.id })

        XCTAssertEqual(rig.checker.navigations.map(\.path), ["/agents/page"])
        XCTAssertEqual(rig.checker.audits.map(\.tool), [.navigate])
        XCTAssertEqual(rig.checker.audits.first?.decision, "allowed")

        let tabs = try await session.tabs()
        XCTAssertEqual(tabs.map(\.tab), [AgentTabID(tab.id)])
        XCTAssertTrue(tabs[0].isAgentControlled)
        XCTAssertTrue(tabs[0].isActive)
        XCTAssertEqual(tabs[0].title, "Agent Page")

        // A second navigate without a tab reuses the session's tab; newTab opens another in the same window.
        _ = try await session.navigate(fixtureURL("/agents/other").absoluteString, tab: nil, newTab: false)
        XCTAssertEqual(session.liveTabs.count, 1)
        XCTAssertEqual(tab.state.title, "Agent Other")
        let second = try await navigateAgent(session)
        XCTAssertNotEqual(second.id, tab.id)
        XCTAssertEqual(AereAppController.shared.browserControllers.count, 2, "the agent window is reused")
        XCTAssertEqual(second.state.agentControl?.sessionID, session.id)
    }

    /// The agent window is reopened when the user closes it, and the tabs stay in the Agents Space.
    func testAgentWindowIsReopenedWhenClosed() async throws {
        _ = makeRig()
        let session = try await openAgentSession()
        let first = try await navigateAgent(session)
        let window = try agentWindow()
        window.close()
        XCTAssertEqual(AereAppController.shared.browserControllers.count, 1)
        XCTAssertNotNil(try workspace.items[first.id], "closing the window keeps the tab")
        let second = try await navigateAgent(session)
        XCTAssertEqual(AereAppController.shared.browserControllers.count, 2)
        XCTAssertNotEqual(try agentWindow(), window)
        XCTAssertEqual(agentWindowController?.selectedTabID, second.id)
    }

    /// Cookies set in an agent tab live in the Agent profile's store only, and the Personal profile's stay out of it.
    func testAgentProfileIsIsolated() async throws {
        _ = makeRig()
        let workspace = try self.workspace
        let session = try await openAgentSession()
        let tab = try await navigateAgent(session)
        // The page sets a cookie when its button is clicked: the fake driver clicks it in the real page.
        _ = try await session.perform({ var step = AgentStep(tool: .click); step.ref = "c1"; return step }())
        let personalTab = try await openTabAndWait(fixtureURL("/agents/other"))
        _ = try await evaluateJavaScript("document.cookie = 'personalcookie=1; path=/'; 0", in: webView(of: personalTab))

        let engine = AereAppController.shared.engine
        let agentProfile = try XCTUnwrap(workspace.profile(session.profileID))
        let personal = try XCTUnwrap(workspace.visibleProfiles.first)
        XCTAssertNotEqual(agentProfile.id, personal.id)
        XCTAssertNotEqual(agentProfile.dataStoreID, personal.dataStoreID)
        let agentCookies = await engine.dataStore(for: agentProfile.tabProfile).httpCookieStore.allCookies().map(\.name)
        let personalCookies = await engine.dataStore(for: personal.tabProfile).httpCookieStore.allCookies().map(\.name)
        XCTAssertTrue(agentCookies.contains("agentcookie"), "\(agentCookies)")
        XCTAssertFalse(agentCookies.contains("personalcookie"), "\(agentCookies)")
        XCTAssertTrue(personalCookies.contains("personalcookie"), "\(personalCookies)")
        XCTAssertFalse(personalCookies.contains("agentcookie"), "\(personalCookies)")
        XCTAssertEqual(tab.profile.id, agentProfile.id)
    }

    /// With "use my signed-in sessions" on and consented, the tab opens in the user's current profile and Space (still
    /// marked, still asked about); without the consent time it stays in the Agent profile.
    func testSignedInSessionsUseTheUsersProfile() async throws {
        let rig = makeRig()
        let workspace = try self.workspace
        let userSpace = try browser.currentSpace
        AereSettings.shared.setAgentsUseSignedInSessions(true)  // no consent time: not enough
        let unconsented = try await openAgentSession()
        XCTAssertFalse(unconsented.usesSignedInSessions)
        XCTAssertEqual(unconsented.profileID, workspace.agentProfileID)
        AgentSessionManager.shared.closeAllSessions()

        AereSettings.shared.setAgentsUseSignedInSessions(false)
        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())
        let session = try await openAgentSession()
        XCTAssertTrue(session.usesSignedInSessions)
        XCTAssertEqual(session.profileID, userSpace.profileID)
        let tab = try await navigateAgent(session)
        XCTAssertEqual(tab.profile.id, userSpace.profileID)
        XCTAssertEqual(workspace.items[tab.id]?.spaceID, userSpace.id)
        XCTAssertNil(agentWindowController, "no agent window: the tab is in the user's window")
        XCTAssertEqual(AereAppController.shared.browserControllers.count, 1)
        XCTAssertNotNil(tab.state.agentControl)
        XCTAssertTrue(rig.checker.contexts.allSatisfy { $0.signedIn }, "safety is told the session is signed-in")
        let window = try XCTUnwrap(try browser.window)
        let ring = await waitUntil(timeout: 3) { !self.slotViews("aere.agentRing.row", in: window).isEmpty }
        XCTAssertTrue(ring, "the row in the user's sidebar is marked")
    }

    /// Private windows are off limits: a tab there can't be addressed, and a signed-in session never opens one there.
    func testIncognitoIsRefused() async throws {
        _ = makeRig()
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let privateTab = try XCTUnwrap(incognito.openTab(url: fixtureURL("/agents/other")) as? WebKitTab)
        AereAppController.shared.frontBrowserForTests = incognito
        defer { AereAppController.shared.frontBrowserForTests = nil }

        let session = try await openAgentSession()
        var step = AgentStep(tool: .read)
        step.tab = AgentTabID(privateTab.id)
        await expectAgentError(.blocked) { _ = try await session.perform(step) }
        await expectAgentError(.blocked) {
            _ = try await session.navigate(self.fixtureURL("/agents/page").absoluteString, tab: AgentTabID(privateTab.id),
                                           newTab: false)
        }
        XCTAssertNil(privateTab.state.agentControl)

        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())
        let signedIn = try await openAgentSession("Second")
        let tab = try await navigateAgent(signedIn)
        XCTAssertFalse(tab.profile.isIncognito, "never opened in the private window that happens to be in front")
        XCTAssertNil(try workspace.items[privateTab.id]?.tab?.state.agentControl)
    }

    /// Two open sessions get different ring colours; a closed session's colour is free again.
    func testSessionsGetDistinctColours() async throws {
        _ = makeRig()
        let first = try await openAgentSession("One")
        let second = try await openAgentSession("Two")
        XCTAssertNotEqual(first.colorHex, second.colorHex)
        XCTAssertEqual(Set(AgentServices.shared.sessions?.openSessionIDs ?? []), [first.id, second.id])
        let freed = first.colorHex
        first.close()
        let third = try await openAgentSession("Three")
        XCTAssertEqual(third.colorHex, freed)
    }
}
