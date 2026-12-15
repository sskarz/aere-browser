@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest

/// (M18 Phase 0) The agent groundwork: identity and socket paths, the `aere.agents.*` settings and the Agents tab,
/// schema v29, hidden (Agent) profiles, and the cross-cutting hooks (marking slots, navigation gate incl. redirects and
/// pop-ups, user input / stop, never sleep, autofill off, agent-only page-world scripts). Owned by Phase 0 only; the
/// area teams test their own work in their own classes.
@MainActor
final class AgentsGroundworkE2ETests: AereE2ETestCase {
    private final class ProbeFeature: AerePageFeature {
        func install(in controller: WKUserContentController, for tab: WebKitTab) {}
        func userScripts(for tab: WebKitTab, url: URL?) -> [WKUserScript] { [] }
        func agentPageWorldScripts(for tab: WebKitTab) -> [AgentPageWorldScript] {
            [AgentPageWorldScript(source: "window.__aereAgentProbe = 'page-world';", forMainFrameOnly: true)]
        }
    }

    private var probe: ProbeFeature?
    /// The driver's own, set once at launch and by no reset: later tests need it back.
    private var restoreOpenPanel: (() -> Void)?

    override func setUpWithError() throws {
        try super.setUpWithError()
        let installed = AgentDriverHooks.openPanel
        restoreOpenPanel = { AgentDriverHooks.openPanel = installed }
        fixtureServer.registerRoute("/agents/page") { _ in
            .html("""
            <!doctype html><html><head><title>Agent Page</title></head><body>
            <a id="pop" href="/agents/other" target="_blank">pop</a>
            <form id="f" method="post" action="/agents/other"><input name="q" value="x"></form>
            <p>Agent groundwork page.</p></body></html>
            """)
        }
        fixtureServer.registerRoute("/agents/other") { _ in
            .html("<!doctype html><html><head><title>Agent Other</title></head><body><p>Other.</p></body></html>")
        }
        fixtureServer.registerRoute("/agents/blocked") { _ in
            .html("<!doctype html><html><head><title>Agent Blocked</title></head><body><p>Blocked.</p></body></html>")
        }
    }

    override func tearDownWithError() throws {
        AgentNavigationHooks.gate = nil
        AgentNavigationHooks.askUser = nil
        AgentNavigationHooks.tabDidOpenChild = nil
        AgentNavigationHooks.didDecide = nil
        AgentMarkingHooks.decorateRow = nil
        AgentMarkingHooks.decorateCard = nil
        AgentMarkingHooks.decoratePill = nil
        AgentMarkingHooks.drawCursor = nil
        AgentMarkingHooks.drawCursorAction = nil
        AgentInputHooks.userInput = nil
        AgentInputHooks.stopRequested = nil
        restoreOpenPanel?()
        AgentNavigationHooks.userTypedAddress = nil
        AgentNavigationHooks.contentRuleListsDidReset = nil
        AgentDataHooks.showsAgentActivityOption = nil
        AgentDataHooks.clearAgentActivity = nil
        if let probe { AerePageFeatures.unregister(probe) }
        probe = nil
        try super.tearDownWithError()
    }

    // MARK: Identity

    /// Keychain prefix and socket path are per build identity / slot / test session, and a long storage root falls
    /// back to a short hashed path in the per-user temporary folder.
    func testIdentityKeychainPrefixAndSocketPaths() throws {
        let current = AereBuildIdentity.current
        XCTAssertTrue(current.isDev)
        XCTAssertEqual(current.agentKeychainServicePrefix, "\(current.bundleIdentifier).agents.")
        XCTAssertNotEqual(current.agentKeychainServicePrefix, current.keychainServicePrefix)
        let release = AereBuildIdentity(flavor: .release, bundleIdentifier: AereBuildIdentity.releaseBundleIdentifier)
        XCTAssertEqual(release.agentKeychainServicePrefix, "com.sanskarthapa.Aere-Browser.agents.")
        let slot = AereBuildIdentity(flavor: .dev, bundleIdentifier: "com.sanskarthapa.Aere-Browser.dev.slot3",
                                     bundleSuffix: ".slot3")
        XCTAssertEqual(slot.agentKeychainServicePrefix, "com.sanskarthapa.Aere-Browser.dev.slot3.agents.")

        // The test session's socket lives in its own storage, never in Application Support.
        let options = AereAppController.shared.launchOptions
        let socket = options.agentSocketPath
        XCTAssertTrue(socket.hasPrefix("/tmp/aere-uitest-") || socket.hasPrefix("/private/tmp/aere-uitest-"), socket)
        XCTAssertTrue(socket.hasSuffix("/Agents/aere.sock"), socket)
        XCTAssertTrue(socket.contains(options.storageID), socket)
        XCTAssertLessThanOrEqual(socket.utf8.count, 103)
        XCTAssertFalse(socket.contains("Application Support"))

        // A root too long for sun_path: a short, deterministic path in the per-user temp folder, one per root.
        let longRoot = URL(fileURLWithPath: "/tmp/" + String(repeating: "x", count: 120), isDirectory: true)
        let otherLongRoot = URL(fileURLWithPath: "/tmp/" + String(repeating: "y", count: 120), isDirectory: true)
        let fallback = current.agentSocketPath(storageRoot: longRoot)
        XCTAssertLessThanOrEqual(fallback.utf8.count, 103, fallback)
        XCTAssertEqual(fallback, current.agentSocketPath(storageRoot: longRoot), "deterministic")
        XCTAssertNotEqual(fallback, current.agentSocketPath(storageRoot: otherLongRoot))
        XCTAssertTrue((fallback as NSString).lastPathComponent.hasPrefix("aere-"), fallback)
        XCTAssertTrue(fallback.hasSuffix(".sock"), fallback)
        XCTAssertFalse(fallback.hasPrefix("/tmp/") || fallback.hasPrefix("/private/tmp/"),
                       "per-user temp folder, not the shared /tmp: \(fallback)")
        print("AGENT-METRIC socket=\(socket.utf8.count)B fallback=\(fallback)")
    }

    // MARK: Settings, schema, Agent profile

    /// Both switches are off by default; the master switch is on the 8th Settings tab and posts its own notification.
    func testSettingsDefaultsAndAgentsTab() async throws {
        let settings = AereSettings.shared
        XCTAssertFalse(settings.agentsEnabled)
        XCTAssertFalse(settings.agentsUseSignedInSessions)
        XCTAssertNil(settings.agentsSignedInConsentAt)
        XCTAssertTrue(AgentsFeature.isInstalled)
        XCTAssertTrue(AgentServices.shared.driver === AgentDriver.shared, "the driver area installs its driver")

        XCTAssertEqual(AereSettingsTabsView.pages.map(\.id).last, "agents")
        XCTAssertLessThanOrEqual(AereSettingsTabsView.sidebarHeight, AereSettingsTabsView.size(for: "agents").height,
                                 "every tab fits the Settings window's sidebar")

        let page = AgentsSettingsPage.makeView()
        page.frame = NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: AgentsSettingsPage.height())
        page.layoutSubtreeIfNeeded()
        let toggle = try XCTUnwrap(page.subviews.first { $0.identifier?.rawValue == "aere.settings.agents.enabled" } as? ScribbleToggle)
        XCTAssertFalse(toggle.isOn)
        var posted: Bool?
        let token = NotificationCenter.default.addObserver(forName: AereSettings.agentsEnabledDidChange, object: nil,
                                                           queue: nil) { note in
            posted = note.userInfo?["enabled"] as? Bool
        }
        defer { NotificationCenter.default.removeObserver(token) }
        toggle.performClick(nil)
        XCTAssertTrue(settings.agentsEnabled)
        XCTAssertEqual(posted, true)
        settings.setAgentsEnabled(false)
        page.refresh()
        XCTAssertFalse(toggle.isOn)

        let consent = Date(timeIntervalSince1970: 1_800_000_000)
        settings.setAgentsUseSignedInSessions(true, consentAt: consent)
        XCTAssertEqual(settings.agentsSignedInConsentAt, consent)
        settings.setAgentsUseSignedInSessions(false)
        XCTAssertNil(settings.agentsSignedInConsentAt)
    }

    /// Schema v29 creates `agent_grants` (unique per profile + origin, level checked) and `agent_audit` (index on `at`).
    func testSchemaV29Tables() async throws {
        let workspace = try self.workspace
        XCTAssertGreaterThanOrEqual(AereStore.schemaVersion, 29)
        let profileID = try XCTUnwrap(workspace.visibleProfiles.first?.id)
        workspace.store?.setMeta("m18.flush", "1")
        _ = await workspace.store?.storedMeta("m18.flush")  // the queue has applied the writes before
        let file = AereAppController.shared.launchOptions.databaseURL.path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(file, &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        func exec(_ sql: String) -> Int32 { sqlite3_exec(db, sql, nil, nil, nil) }
        sqlite3_busy_timeout(db, 2000)
        XCTAssertEqual(exec("PRAGMA foreign_keys = ON"), SQLITE_OK)
        let id = profileID.uuidString
        XCTAssertEqual(exec("INSERT INTO agent_grants(profile_id, origin, level, created_at) VALUES ('\(id)', 'https://a.test', 'read', 1)"), SQLITE_OK)
        XCTAssertNotEqual(exec("INSERT INTO agent_grants(profile_id, origin, level, created_at) VALUES ('\(id)', 'https://a.test', 'act', 1)"),
                          SQLITE_OK, "one grant per profile + origin")
        XCTAssertNotEqual(exec("INSERT INTO agent_grants(profile_id, origin, level, created_at) VALUES ('\(id)', 'https://b.test', 'admin', 1)"),
                          SQLITE_OK, "level is read or act")
        XCTAssertEqual(exec("INSERT INTO agent_audit(profile_id, session_id, agent, at, tool, origin, action, decision) VALUES ('\(id)', 's', 'Claude Code', 1, 'click', 'https://a.test', 'b7', 'allowed')"), SQLITE_OK)
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT count(*) FROM sqlite_master WHERE name IN ('agent_grants_origin', 'agent_audit_at')", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(statement, 0), 2)
        sqlite3_finalize(statement)
        XCTAssertEqual(exec("DELETE FROM agent_grants; DELETE FROM agent_audit;"), SQLITE_OK)
    }

    /// The Agent profile is a real profile hidden from people (switcher lists, Space dots, swipe targets), kept across
    /// a relaunch through meta, and people can't delete their last visible profile.
    func testHiddenAgentProfile() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage)
        var workspace = try self.workspace
        let browser = try self.browser
        let personal = try XCTUnwrap(workspace.visibleProfiles.first)
        let (agent, agentSpace) = try workspace.createProfileWithSpace(name: "Agent")
        XCTAssertEqual(workspace.visibleSpaces.count, 2)
        workspace.setAgentProfile(agent.id)
        XCTAssertEqual(workspace.agentProfileID, agent.id)
        XCTAssertEqual(workspace.visibleProfiles.map(\.id), [personal.id])
        XCTAssertFalse(workspace.visibleSpaces.contains { $0.id == agentSpace.id })
        XCTAssertTrue(workspace.spaces.contains { $0.id == agentSpace.id }, "still a normal Space of a normal profile")
        XCTAssertTrue(workspace.persistentProfiles.contains { $0.id == agent.id })
        XCTAssertNil(browser.swipeTarget(1), "the Agent Space is no swipe target")
        let window = try XCTUnwrap(browser.window)
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        let dotShown = await waitUntil(timeout: 2) { self.driver.findView(identifier: "aere.spaceButton.Agent", in: window) != nil }
        XCTAssertFalse(dotShown, "no Space dot for the Agent profile's Space")
        XCTAssertThrowsError(try workspace.deleteProfile(personal.id), "the last visible profile stays")
        let stored = await workspace.store?.agentProfileID()
        XCTAssertEqual(stored, agent.id)

        _ = relaunchSession(storageID: storage)
        workspace = try self.workspace
        XCTAssertEqual(workspace.agentProfileID, agent.id, "kept across a relaunch")
        XCTAssertEqual(workspace.visibleProfiles.map(\.id), [personal.id])
        XCTAssertTrue(workspace.isProfileHidden(agent.id))

        workspace.setAgentProfile(nil)
        XCTAssertEqual(Set(workspace.visibleProfiles.map(\.id)), [personal.id, agent.id])
        XCTAssertEqual(workspace.visibleSpaces.count, workspace.spaces.count)
        let cleared = await workspace.store?.agentProfileID()
        XCTAssertNil(cleared)
    }

    // MARK: Hooks

    func control() -> AgentControlState {
        AgentControlState(sessionID: AgentSessionID(rawValue: "test-session"), agentName: "Test Agent", colorHex: "#C0392B")
    }

    /// Marking slots appear on the row, page card and pill only while the tab is agent-controlled, their decorators are
    /// called, the cursor reaches the card slot; the tab never sleeps; autofill refuses it.
    func testMarkingSlotsNeverSleepAndAutofillOff() async throws {
        let window = try XCTUnwrap(try browser.window)
        let opened = try await openTabAndWait(fixtureURL("/agents/page"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        var calls: [AgentDecorationSlot.Surface: [Bool]] = [:]
        AgentMarkingHooks.decorateRow = { slot, state in calls[slot.surface, default: []].append(state != nil) }
        AgentMarkingHooks.decorateCard = { slot, state in calls[slot.surface, default: []].append(state != nil) }
        AgentMarkingHooks.decoratePill = { slot, state in calls[slot.surface, default: []].append(state != nil) }
        var cursor: CGPoint?
        AgentMarkingHooks.drawCursor = { _, point in cursor = point }

        XCTAssertNil(driver.findView(identifier: "aere.agentSlot.card", in: window))
        XCTAssertTrue(Workspace.mayUnloadUnderPressure(tab.state))
        tab.state.agentControl = control()
        let shown = await waitUntil(timeout: 3) {
            ["row", "card", "pill"].allSatisfy { self.driver.findViews(identifier: "aere.agentSlot.\($0)", in: window).count == 1 }
        }
        XCTAssertTrue(shown, "a slot on the row, the page card and the pill")
        XCTAssertEqual(calls[.row]?.last, true)
        XCTAssertEqual(calls[.card]?.last, true)
        XCTAssertEqual(calls[.pill]?.last, true)
        XCTAssertTrue(AgentMarkingHooks.showCursor(at: CGPoint(x: 40, y: 50), tabID: tab.id))
        XCTAssertEqual(cursor, CGPoint(x: 40, y: 50))
        // The card slot lets clicks through to the page.
        let slot = try XCTUnwrap(driver.findViews(identifier: "aere.agentSlot.card", in: window).first)
        XCTAssertNil(slot.hitTest(NSPoint(x: slot.bounds.midX, y: slot.bounds.midY)))

        // (Review round 2026-12-11, #1696) An agent tab stays awake while its session holds it (a call in flight, the
        // current tab, then 60 s); once the hold has passed it sleeps like any background tab.
        tab.state.agentAwakeUntil = .distantFuture
        XCTAssertFalse(Workspace.mayUnloadUnderPressure(tab.state), "a held agent tab never sleeps")
        tab.state.agentAwakeUntil = Date().addingTimeInterval(-1)
        XCTAssertTrue(Workspace.mayUnloadUnderPressure(tab.state), "a released agent tab may sleep")
        tab.state.agentAwakeUntil = .distantFuture
        var canHibernate: Bool?
        tab.checkCanHibernate { canHibernate = $0 }
        XCTAssertEqual(canHibernate, false)

        tab.state.passwordSuggestions = nil
        let origin = PasswordPolicy.origin(of: tab.webView?.url) ?? ""
        AereAppController.shared.passwords?.tab(tab, didFocusLoginFieldAt: .zero, origin: origin, sequence: 1)
        XCTAssertNil(tab.state.passwordSuggestions, "no password suggestions in an agent tab")

        tab.state.agentControl = nil
        let gone = await waitUntil(timeout: 3) {
            ["row", "card", "pill"].allSatisfy { self.driver.findViews(identifier: "aere.agentSlot.\($0)", in: window).isEmpty }
        }
        XCTAssertTrue(gone, "slots removed when the tab leaves agent control")
        XCTAssertEqual(calls[.card]?.last, false, "decorators hear the end")
        XCTAssertFalse(AgentMarkingHooks.showCursor(at: .zero, tabID: tab.id))
    }

    /// The gate sees navigations, server redirects, form posts and pop-ups of an agent tab only; a refusal stops each.
    func testNavigationGateRedirectsFormsAndPopups() async throws {
        let opened = try await openTabAndWait(fixtureURL("/agents/page"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        let webView = try XCTUnwrap(tab.webView)
        var seen: [(AgentNavigationKind, String, Bool)] = []
        AgentNavigationHooks.gate = { _, request in
            let path = request.url?.path ?? ""
            return path.contains("blocked") || (request.kind == .popup) ? .deny(reason: "test") : .allow
        }
        AgentNavigationHooks.didDecide = { _, request, allowed in
            seen.append((request.kind, request.url?.path ?? "", allowed))
        }

        // Not agent-controlled: the gate is never asked.
        tab.load(fixtureURL("/agents/other"))
        _ = await waitForLoad(of: tab, title: "Agent Other")
        XCTAssertTrue(seen.isEmpty, "\(seen)")

        tab.state.agentControl = control()
        tab.load(fixtureURL("/redirect-1"))
        let redirected = await waitUntil(timeout: 10) { tab.state.url?.path == "/redirect-final" && !tab.state.isLoading }
        XCTAssertTrue(redirected)
        XCTAssertTrue(seen.contains { $0.0 == .navigation && $0.1 == "/redirect-1" }, "\(seen)")
        XCTAssertTrue(seen.contains { $0.0 == .redirect && $0.1 == "/redirect-2" }, "every redirect is asked: \(seen)")
        XCTAssertTrue(seen.contains { $0.0 == .redirect && $0.1 == "/redirect-final" }, "\(seen)")
        print("AGENT-METRIC gate-redirect-kinds=\(seen.map { "\($0.0.rawValue):\($0.1)" })")

        // A refused navigation never leaves the page.
        tab.load(fixtureURL("/agents/page"))
        _ = await waitForLoad(of: tab, title: "Agent Page")
        try await evaluateJavaScript("location.href = '/agents/blocked'; 0", in: webView)
        _ = await waitUntil(timeout: 2) { seen.contains { $0.1 == "/agents/blocked" } }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(tab.state.url?.path, "/agents/page")
        XCTAssertTrue(seen.contains { $0.0 == .navigation && $0.1 == "/agents/blocked" && !$0.2 })

        // A form post is asked as a form submission.
        try await evaluateJavaScript("document.getElementById('f').submit(); 0", in: webView)
        let posted = await waitUntil(timeout: 5) { seen.contains { $0.0 == .formSubmission } }
        XCTAssertTrue(posted, "\(seen)")
        _ = await waitForLoad(of: tab, title: "Agent Other")

        // A pop-up is refused at once; a refused popup opens no tab.
        tab.load(fixtureURL("/agents/page"))
        _ = await waitForLoad(of: tab, title: "Agent Page")
        let workspace = try self.workspace
        let before = workspace.items.count
        let clicked = try await clickElement("#pop", in: webView)
        XCTAssertTrue(clicked)
        let asked = await waitUntil(timeout: 5) { seen.contains { $0.0 == .popup } }
        XCTAssertTrue(asked, "\(seen)")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(workspace.items.count, before, "no new tab")

        // Allowed pop-ups inherit the session.
        var child: WebKitTab?
        AgentNavigationHooks.gate = { _, _ in .allow }
        AgentNavigationHooks.tabDidOpenChild = { _, opened in child = opened }
        let clickedAgain = try await clickElement("#pop", in: webView)
        XCTAssertTrue(clickedAgain)
        let inherited = await waitUntil(timeout: 5) { child != nil }
        XCTAssertTrue(inherited)
        XCTAssertEqual(child?.state.agentControl?.sessionID, tab.state.agentControl?.sessionID)
        child?.state.agentControl = nil
        tab.state.agentControl = nil
    }

    /// Real presses reach `userInput` (not the driver's own events); ⌘. asks `stopRequested` first.
    func testUserInputAndStopHooks() async throws {
        let opened = try await openTabAndWait(fixtureURL("/agents/page"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        let webView = try XCTUnwrap(tab.webView)
        var inputs: [AgentInputHooks.Input] = []
        AgentInputHooks.userInput = { _, input in inputs.append(input) }
        var stops = 0
        AgentInputHooks.stopRequested = { _ in stops += 1; return true }
        let point = webView.convert(NSPoint(x: webView.bounds.midX, y: webView.bounds.midY), to: nil)

        driver.clickDirectly(webView, at: point)
        XCTAssertTrue(inputs.isEmpty, "not agent-controlled: no hook")
        XCTAssertFalse(AgentInputHooks.stop(tab))

        tab.state.agentControl = control()
        driver.clickDirectly(webView, at: point)
        XCTAssertEqual(inputs.count, 1)
        AgentInputHooks.deliveringAgentInput { self.driver.clickDirectly(webView, at: point) }
        XCTAssertEqual(inputs.count, 1, "the driver's own events don't pause the agent")
        XCTAssertTrue(AgentInputHooks.stop(tab))
        XCTAssertEqual(stops, 1)
        tab.state.agentControl = nil
    }

    /// The page-world script exception: added only to agent-controlled tabs (from the next document on).
    func testAgentPageWorldScriptsOnlyInAgentTabs() async throws {
        // Safety's launch-time navigation gate would deny this agent tab's reload (no session owns it).
        let savedGate = AgentNavigationHooks.gate
        AgentNavigationHooks.gate = nil
        defer { AgentNavigationHooks.gate = savedGate }
        let feature = ProbeFeature()
        probe = feature
        AerePageFeatures.register(feature)
        let opened = try await openTabAndWait(fixtureURL("/agents/page"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        let webView = try XCTUnwrap(tab.webView)
        AerePageFeatures.refreshUserScripts(of: tab)
        tab.reload()
        _ = await waitForLoad(of: tab, title: "Agent Page")
        let plain = try await evaluateJavaScript("typeof window.__aereAgentProbe", in: webView) as? String
        XCTAssertEqual(plain, "undefined", "never in a normal tab")

        tab.state.agentControl = control()
        AerePageFeatures.refreshUserScripts(of: tab)
        tab.reload()
        let present = await waitUntilAsync(timeout: 5) {
            (try? await self.evaluateJavaScript("window.__aereAgentProbe || ''", in: webView) as? String) == "page-world"
        }
        XCTAssertTrue(present, "the page world sees it in an agent tab")

        tab.state.agentControl = nil
        AerePageFeatures.refreshUserScripts(of: tab)
        tab.reload()
        _ = await waitForLoad(of: tab, title: "Agent Page")
        let after = await waitUntilAsync(timeout: 5) {
            (try? await self.evaluateJavaScript("typeof window.__aereAgentProbe", in: webView) as? String) == "undefined"
        }
        XCTAssertTrue(after, "removed once the tab leaves agent control")
    }
}
