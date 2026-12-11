@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18) Agents/Sessions adopting the Lead's Core additions: `AgentTargetInfo` / `AgentFieldKind` / `AgentStoredGrant`,
/// `driver.target`, `read(…allowedFrameOrigins:)`, `AgentGrantEditing` / `AgentAuditReading` in `AgentServices`, the
/// typed-address and rule-list hooks, the background agent window, upload folders, Take over dismissing grant cards.
extension AgentSafetyE2ETests {
    // MARK: Reads and frame origins

    /// Every `read` passes the origins the session holds (granted page origin in, an ungranted iframe origin out, a grant
    /// added later appears), also for a `once` grant its own call spends.
    func testReadPassesTheGrantedFrameOrigins() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        _ = try await formTab(session, level: .read)

        guard case .snapshot = try await session.perform(agentStep(.read)) else { return XCTFail("a snapshot") }
        var allowed = try XCTUnwrap(fake.readAllowedOrigins.last ?? nil, "the filter is passed, never nil")
        XCTAssertTrue(allowed.contains(originA), "the granted page origin is allowed")
        XCTAssertFalse(allowed.contains(originB), "an ungranted (iframe) origin is not")

        grantDirectly(originB, .read, scope: .task, to: session)
        _ = try await session.perform(agentStep(.read))
        allowed = try XCTUnwrap(fake.readAllowedOrigins.last ?? nil)
        XCTAssertEqual(allowed, [originA, originB], "a grant added later appears")

        // A `once` grant is spent by the call that used it: that call still reads its page.
        safety.grants.add(origin: originA, level: .read, scope: .once, session: session)
        _ = try await session.perform(agentStep(.read))
        allowed = try XCTUnwrap(fake.readAllowedOrigins.last ?? nil)
        XCTAssertTrue(allowed.contains(originA))
        XCTAssertEqual(fake.readAllowedOrigins.count, 3)
    }

    // MARK: driver.target

    /// A driver whose `target` is Core's default (`.unsupported`) keeps the old fail-closed behaviour; other target errors
    /// (a stale ref) pass through; a described field kind is audited.
    func testTargetUnsupportedFailsClosedAndStaleRefPassesThrough() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .act)

        fake.unsupportedTargets = true
        await expectAgentError(.blocked) { _ = try await session.perform(self.agentStep(.type, ref: "t2", text: "hello")) }
        XCTAssertTrue(fake.typedTexts.isEmpty, "nothing typed without a description")
        _ = try await session.perform(agentStep(.click, ref: "b1"))
        XCTAssertEqual(tab.state.title, "clicked", "a click is checked against the page's origin only")

        fake.unsupportedTargets = false
        await expectAgentError(.staleRef) { _ = try await session.perform(self.agentStep(.click, ref: "gone")) }
        _ = try await session.perform(agentStep(.type, ref: "t2", text: "hello"))
        XCTAssertEqual(fake.typedTexts, ["hello"])
    }

    // MARK: Grant editor and audit slots

    func testGrantEditorAndAuditAreInstalledInTheServices() async throws {
        _ = realRig()
        let editor = try XCTUnwrap(AgentServices.shared.grantEditor)
        let audit = try XCTUnwrap(AgentServices.shared.audit)
        XCTAssertTrue(editor === safety)
        XCTAssertTrue(audit === safety)
        let profile = try XCTUnwrap(try workspace.visibleProfiles.first?.id)
        try await editor.setStoredGrant(AgentStoredGrant(profileID: profile, origin: originB, level: .read, createdAt: Date(),
                                                         expiresAt: nil))
        let listed = await editor.storedGrants(profileID: profile)
        XCTAssertEqual(listed.map(\.origin), [originB])
        await editor.removeStoredGrant(origin: originB, profileID: profile)
        let after = await editor.storedGrants(profileID: profile)
        XCTAssertTrue(after.isEmpty)

        let session = SafetyFakeSession(profileID: profile)
        safety.writeAudit(session: session, tool: .read, origin: originA, action: "read", decision: "allowed", scope: nil)
        let store = try XCTUnwrap(AereAppController.shared.store)
        _ = await store.agentAuditCount()
        let entries = await audit.auditEntries(profileID: nil, before: nil, limit: 10)
        XCTAssertEqual(entries.count, 1)
        let exported = await audit.exportAudit(profileID: nil)
        XCTAssertEqual(String(decoding: exported, as: UTF8.self).split(separator: "\n").count, 1)
        await audit.clearAudit(since: nil)
        let cleared = await store.agentAuditCount()
        XCTAssertEqual(cleared, 0)

        // resetForTests puts every hook and slot back as install left them, and drops overrides tests set.
        AgentDataHooks.clearAgentActivity = { _ in }
        AgentDataHooks.showsAgentActivityOption = { true }
        AgentNavigationHooks.userTypedAddress = nil
        AgentSafety.resetForTests()
        XCTAssertNil(AgentDataHooks.clearAgentActivity)
        XCTAssertNil(AgentDataHooks.showsAgentActivityOption)
        XCTAssertNotNil(AgentNavigationHooks.userTypedAddress)
        XCTAssertNotNil(AgentNavigationHooks.contentRuleListsDidReset)
        XCTAssertTrue(AgentServices.shared.grantEditor === safety)
    }

    /// The real Clear Browsing Data path with "Agent activity log" ticked (and nothing else) empties the log through the
    /// audit slot.
    func testClearBrowsingDataClearsTheAgentLogThroughTheSlot() async throws {
        _ = realRig()
        let profile = try XCTUnwrap(try workspace.visibleProfiles.first?.id)
        let session = SafetyFakeSession(profileID: profile)
        safety.writeAudit(session: session, tool: .read, origin: originA, action: "read", decision: "allowed", scope: nil)
        let store = try XCTUnwrap(AereAppController.shared.store)
        let before = await store.agentAuditCount()
        XCTAssertEqual(before, 1)

        let browser = try self.browser
        let window = try XCTUnwrap(browser.window)
        browser.showClearBrowsingData()
        let card = try XCTUnwrap(driver.findView(identifier: "aere.clearDataCard", in: window) as? ClearBrowsingDataCard)
        for id in ["aere.clearDataHistory", "aere.clearDataSiteData", "aere.clearDataCache"] {
            let box = try toggle(id, in: window)
            if box.isOn { box.performClick(nil) }
        }
        try toggle("aere.clearData.agentActivity", in: window).performClick(nil)
        card.clearButton.performClick(nil)
        let done = await waitUntil(timeout: 10) { !browser.isClearingBrowsingData
            && self.driver.findView(identifier: "aere.clearDataCard", in: window) == nil }
        XCTAssertTrue(done)
        let left = await store.agentAuditCount()
        XCTAssertEqual(left, 0, "the agent activity rows went through AgentServices.shared.audit")
    }

    // MARK: Typed address

    func testTypedAddressHookGrantsReadForAnAgentTabOnly() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .read)
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session))
        let hook = try XCTUnwrap(AgentNavigationHooks.userTypedAddress)
        hook(tab, urlB("/safety/other"))
        let held = safety.grants.coverage(origin: originB, needed: .read, session: session)
        XCTAssertEqual(held?.scope, .session)
        hook(tab, URL(string: "https://checkout.stripe.com/pay")!)
        XCTAssertNil(safety.grants.coverage(origin: "https://checkout.stripe.com", needed: .read, session: session), "hard blocks still win")

        let plain = try await openTabAndWait(fixtureURL("/agents/other"))
        hook(try XCTUnwrap(plain as? WebKitTab), urlC("/safety/other"))
        XCTAssertNil(safety.grants.coverage(origin: originC, needed: .read, session: session), "an ordinary tab grants nothing")
    }

    // MARK: Background window

    func testAgentWindowIsOpenedInTheBackground() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        _ = try await formTab(session)
        let window = try agentWindow()
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertFalse(window.isMainWindow)
        XCTAssertFalse(window.isRestorable)
    }

    // MARK: Upload folders

    /// Upload folders: none by default, granted only by Aere's UI (standardized, symlinks resolved, folders only), per
    /// session, dropped when the session ends; set on the driver before it attaches.
    func testUploadFoldersAreGrantedByUIOnlyAndPerSession() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session)
        let tabID = AgentTabID(tab.id)
        let closure = try XCTUnwrap(fake.uploadFolders, "wired when the session first used the driver")
        XCTAssertEqual(closure(tabID), [], "default: every upload refused")
        XCTAssertEqual(closure(AgentTabID(UUID())), [])

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-upload-\(UUID().uuidString)", isDirectory: true)
        let real = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let file = real.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        XCTAssertFalse(AgentSafety.grantUploadFolder(file, for: session.id), "a file isn't a folder")
        XCTAssertFalse(AgentSafety.grantUploadFolder(URL(string: "https://example.com/x")!, for: session.id))
        XCTAssertFalse(AgentSafety.grantUploadFolder(root.appendingPathComponent("missing"), for: session.id))
        XCTAssertEqual(closure(tabID), [])

        XCTAssertTrue(AgentSafety.grantUploadFolder(link.appendingPathComponent("../real/."), for: session.id))
        XCTAssertTrue(AgentSafety.grantUploadFolder(link, for: session.id))
        let expected = real.standardizedFileURL.resolvingSymlinksInPath()
        XCTAssertEqual(closure(tabID), [expected], "standardized, symlinks resolved, no duplicates")

        // Another session's tab gets nothing.
        let other = try await openAgentSession("Other Agent")
        grantDirectly(originA, .read, to: other)
        let otherTab = try await navigateAgent(other, "/agents/form")
        XCTAssertEqual(closure(AgentTabID(otherTab.id)), [])

        AgentSafety.revokeUploadFolders(for: session.id)
        XCTAssertEqual(closure(tabID), [])
        AgentSafety.grantUploadFolder(real, for: session.id)
        XCTAssertEqual(closure(tabID), [expected])
        safety.sessionDidEnd(session.id)
        XCTAssertEqual(closure(tabID), [], "dropped at sessionDidEnd")
    }

    // MARK: Take over and grant cards

    /// Take over dismisses that tab's open grant card; the waiting call returns `.paused`, not `.notGranted`.
    func testTakeOverDismissesTheTabsGrantCards() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .read)
        let nav = navigateTask(session, urlB("/safety/other").absoluteString, tab: AgentTabID(tab.id), newTab: false)
        _ = try await waitForCard()
        session.takeOver(tab.id)
        let gone = await cardIsGone()
        XCTAssertTrue(gone, "the card is dismissed")
        await expectFailure(nav, .paused)
        XCTAssertEqual(safety.presenter.pendingCount, 0)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)

        // Queued cards of that tab go too.
        session.giveBack(tab.id)
        let first = navigateTask(session, urlB("/safety/other").absoluteString, tab: AgentTabID(tab.id), newTab: false)
        _ = try await waitForCard()
        let second = performTask(session, agentStep(.click, ref: "b1"))
        try await settle(0.3)  // the act question is queued behind the first card
        XCTAssertEqual(safety.presenter.pendingCount, 2)
        session.takeOver(tab.id)
        await expectFailure(first, .paused)
        await expectFailure(second, .paused)
        XCTAssertEqual(safety.presenter.pendingCount, 0)
    }
}
