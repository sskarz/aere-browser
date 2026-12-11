@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Review round 2026-12-11, #1685–#1689) Signed-in sessions end when the switch goes off, watch mode needs a page a
/// person can see, a task grant keeps a held session grant, a deleted profile's folder grants leave the cache, and
/// safety's per-tab bookkeeping goes with the tab.
extension AgentSafetyE2ETests {
    // MARK: #1685 signed-in sessions switched off

    /// A signed-in session with a tab in the user's window: turning the switch off ends it at once (the tab is no longer
    /// agent-controlled, the session is gone) and its next call fails with "This session ended"; an Agent-profile
    /// session opened beside it goes on.
    func testReviewSignedInSwitchOffEndsSignedInSessions() async throws {
        let rig = makeRig()
        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())
        addTeardownBlock { @MainActor in AereSettings.shared.setAgentsUseSignedInSessions(false) }
        let signedIn = try await openAgentSession("Signed In")
        XCTAssertTrue(signedIn.usesSignedInSessions)
        let tab = try await navigateAgent(signedIn)
        XCTAssertNotNil(tab.state.agentControl)
        AereSettings.shared.setAgentsUseSignedInSessions(false)
        let agentOnly = try await openAgentSession("Agent Profile")
        XCTAssertFalse(agentOnly.usesSignedInSessions)
        _ = try await navigateAgent(agentOnly)
        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())
        let second = try await openAgentSession("Signed In 2")
        let secondTab = try await navigateAgent(second)

        let authorizedBefore = rig.checker.authorized.count
        AereSettings.shared.setAgentsUseSignedInSessions(false)
        XCTAssertNil(AgentSessionManager.shared.sessions[second.id], "the signed-in session ended")
        XCTAssertNil(secondTab.state.agentControl, "its tab is the user's again")
        XCTAssertNotNil(AgentSessionManager.shared.sessions[agentOnly.id], "the Agent-profile session goes on")
        do {
            _ = try await second.perform(AgentStep(tool: .read))
            XCTFail("an ended session must refuse")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .noSession, "\(error)")
        }
        XCTAssertEqual(rig.checker.authorized.count, authorizedBefore, "nothing was authorized or acted after the switch")
        XCTAssertNil(AgentSessionManager.shared.sessions[signedIn.id])
    }

    /// Belt and braces: a signed-in session whose consent went without the notification (the defaults changed under it)
    /// still refuses in preflight, with a clear message.
    func testReviewSignedInSessionRefusedWithoutConsentInPreflight() async throws {
        let rig = makeRig()
        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())
        addTeardownBlock { @MainActor in AereSettings.shared.setAgentsUseSignedInSessions(false) }
        let session = try await openAgentSession("Signed In")
        _ = try await navigateAgent(session)
        AereSettings.shared.defaults.removeObject(forKey: AereSettings.agentsSignedInConsentAtKey)
        let before = rig.checker.authorized.count
        do {
            _ = try await session.perform(AgentStep(tool: .read))
            XCTFail("no consent: refused")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .noSession)
            XCTAssertTrue(error.description.contains("signed-in"), "\(error)")
        }
        XCTAssertEqual(rig.checker.authorized.count, before)
    }

    // MARK: #1686 watch mode needs a page a person can see

    /// The agent window sits behind the user's windows (`isVisible`, never key): its tab is not in front even when the
    /// window counts as on screen; nor is a web view in the off-screen input host. A user's window on screen is.
    func testReviewWatchModeAgentWindowIsNotInFront() async throws {
        _ = makeRig()
        AgentWatchMode.isOnScreen = { $0.isVisible }
        addTeardownBlock { @MainActor in AgentWatchMode.resetForTests() }
        let session = try await openAgentSession()
        let tab = try await navigateAgent(session)
        let window = try agentWindow()
        XCTAssertTrue(window.isVisible, "the agent window is ordered in (behind)")
        XCTAssertTrue(tab.webView?.window === window)
        XCTAssertFalse(AgentWatchMode.isInFront(tab), "the agent window behind the user's windows is not in front")

        // The off-screen input host: nobody sees it.
        let webView = try XCTUnwrap(tab.webView)
        AgentOffscreenHost.shared.host(webView, size: NSSize(width: 800, height: 600))
        XCTAssertTrue(webView.window === AgentOffscreenHost.shared.window)
        XCTAssertFalse(AgentWatchMode.isInFront(tab), "the off-screen host is never in front")
        AgentOffscreenHost.shared.close()

        // A tab in the user's window on screen is; the same window not on screen isn't.
        let opened = try await openTabAndWait(fixtureURL("/agents/other"))
        let userTab = try XCTUnwrap(opened as? WebKitTab)
        XCTAssertTrue(AgentWatchMode.isInFront(userTab))
        AgentWatchMode.isOnScreen = { _ in false }
        XCTAssertFalse(AgentWatchMode.isInFront(userTab), "a covered or ordered-out window isn't in front")
    }

    // MARK: #1687 a task grant keeps a held session grant

    func testReviewTaskActGrantKeepsSessionReadGrant() throws {
        let session = try startSafety()
        let grants = safety.grants
        grants.add(origin: originA, level: .read, scope: .session, session: session)
        grants.add(origin: originA, level: .act, scope: .task, session: session)
        XCTAssertEqual(grants.coverage(origin: originA, needed: .act, session: session)?.scope, .task)
        XCTAssertEqual(grants.coverage(origin: originA, needed: .read, session: session)?.scope, .session,
                       "the broader source answers read")
        safety.taskDidEnd(session.id)
        XCTAssertNil(grants.coverage(origin: originA, needed: .act, session: session), "the task grant ended")
        XCTAssertEqual(grants.coverage(origin: originA, needed: .read, session: session)?.scope, .session,
                       "the session read grant survived the task (it used to be wiped)")
        XCTAssertEqual(grants.grantedOrigins(session: session), [originA])

        // The converse: a task act held, a session read arriving, then the task ends: read stays.
        grants.add(origin: originB, level: .act, scope: .task, session: session)
        grants.add(origin: originB, level: .read, scope: .session, session: session)
        XCTAssertEqual(grants.coverage(origin: originB, needed: .act, session: session)?.scope, .task)
        session.taskID = UUID()
        XCTAssertNil(grants.coverage(origin: originB, needed: .act, session: session))
        XCTAssertEqual(grants.coverage(origin: originB, needed: .read, session: session)?.scope, .session)

        // Within a scope a held act isn't narrowed by a read; a once grant is spent alone.
        grants.add(origin: originC, level: .act, scope: .session, session: session)
        grants.add(origin: originC, level: .read, scope: .session, session: session)
        XCTAssertEqual(grants.heldLevel(origin: originC, session: session), .act)
        grants.add(origin: originC, level: .read, scope: .once, session: session)
        let coverage = try XCTUnwrap(grants.coverage(origin: originC, needed: .read, session: session))
        XCTAssertEqual(coverage.scope, .session, "the strongest source first")
        grants.consume(coverage, origin: originC, session: session.id)
        XCTAssertEqual(grants.heldLevel(origin: originC, session: session), .act, "consuming a session grant changes nothing")
    }

    // MARK: #1688 a deleted profile's folder grants

    func testReviewDeletedProfileFolderGrantsLeaveTheCache() throws {
        _ = try startSafety()
        let gone = UUID()
        let kept = try XCTUnwrap(try workspace.visibleProfiles.first?.id)
        safety.grants.setFolderGrant(AgentStoredGrant(profileID: gone, origin: originA, level: .act, createdAt: Date(), expiresAt: nil))
        safety.grants.setFolderGrant(AgentStoredGrant(profileID: kept, origin: originB, level: .read, createdAt: Date(), expiresAt: nil))
        addTeardownBlock { @MainActor in AgentSafety.shared?.grants.removeFolderGrant(origin: self.originB, profileID: kept) }
        XCTAssertEqual(Set(safety.grants.folderGrants(profileID: nil).map(\.profileID)), [gone, kept])
        // The chain `Workspace.deleteProfile` calls (set at launch by Agents/Settings).
        if AgentProfileHooks.profileWasDeleted == nil { AgentProfileHooks.profileWasDeleted = AgentSettingsFeature.profileDeletedHook }
        let hook = try XCTUnwrap(AgentProfileHooks.profileWasDeleted)
        hook(gone)
        XCTAssertEqual(safety.grants.folderGrants(profileID: nil).map(\.profileID), [kept], "the deleted profile's grants are gone")
        XCTAssertNil(safety.grants.folderGrant(origin: originA, profileID: gone))
    }

    // MARK: #1689 per-tab bookkeeping goes with the tab

    func testReviewPerTabSafetyStateIsPurged() async throws {
        let session = try startSafety()
        let driver = SafetyFakeDriver()
        let savedDriver = AgentServices.shared.driver
        AgentServices.shared.driver = driver
        addTeardownBlock { @MainActor in AgentServices.shared.driver = savedDriver }
        let rig = try await makeRig(urlA("/safety/home"), session: session)
        let other = try await makeRig(urlA("/safety/a-other"), session: session)
        preGrant(originA, .act, session: session)
        driver.targets["b1"] = AgentTargetInfo(ref: "b1", frameOrigin: originA, isMainFrame: true, fieldKind: .text)
        _ = try await safety.authorize(step(.click, ref: "b1"), on: rig.tab, session: session)
        _ = try await safety.authorize(step(.click, ref: "b1"), on: other.tab, session: session)
        // Not audited (a call that ended before its audit): the entries stay until the tab or session goes.
        XCTAssertEqual(safety.tabStateCounts.fieldKinds, 2)
        XCTAssertEqual(safety.tabStateCounts.frameOrigins, 2)
        XCTAssertEqual(safety.tabStateCounts.authorizedOrigins, 2)
        safety.gateNotes["\(ObjectIdentifier(rig.tab).hashValue)|navigation|true|x"] = AgentSafety.GateNote(decision: "allowed")

        // A live tab's entries survive a purge; a closed tab's don't.
        safety.purgeTabState()
        XCTAssertEqual(safety.tabStateCounts.fieldKinds, 2)
        XCTAssertEqual(safety.tabStateCounts.gateNotes, 1)
        try workspace.closeItem(rig.tab.id)
        _ = await waitUntil(timeout: 3) { rig.tab.isClosed }
        safety.purgeTabState()
        XCTAssertEqual(safety.tabStateCounts.fieldKinds, 1)
        XCTAssertEqual(safety.tabStateCounts.frameOrigins, 1)
        XCTAssertEqual(safety.tabStateCounts.authorizedOrigins, 1)
        XCTAssertEqual(safety.tabStateCounts.gateNotes, 0, "the closed tab's unanswered gate note went")

        // The session ends (its tabs lose control first, as `AgentSession.end` does): nothing is left.
        other.tab.state.agentControl = nil
        safety.sessionDidEnd(session.id)
        XCTAssertEqual(safety.tabStateCounts.fieldKinds, 0)
        XCTAssertEqual(safety.tabStateCounts.frameOrigins, 0)
        XCTAssertEqual(safety.tabStateCounts.authorizedOrigins, 0)
    }
}
