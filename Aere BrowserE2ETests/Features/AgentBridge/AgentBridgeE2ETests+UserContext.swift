@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-12) The user-context tools (`browser`, `page`, `history`): the agent looks up what the user has open,
/// reads or visited instead of the Agent pane sending it with a message. Through the real built helper (MCP and the
/// command line) into real sessions and real safety: fixture pages in the test's own browser window, a private window
/// next to it, an agent's tab, real clicks on the grant card, rows read back from the real audit log. Each test has its
/// own session storage (history rows and stored grants go with it).
extension AgentBridgeE2ETests {
    // MARK: Helpers

    private func registerUserContextPages() {
        fixtureServer.registerRoute("/ctx/front") { _ in .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Front Page</title></head><body>
            <p id="pick">Picked sentence about the copper kettle.</p>
            <p>Other words on the front page.</p>
            <input id="field" type="text">
            </body></html>
            """) }
        fixtureServer.registerRoute("/ctx/other") { _ in
            .html("<!doctype html><html><head><title>Other Page</title></head><body><p>Second tab.</p></body></html>")
        }
        fixtureServer.registerRoute("/ctx/private") { _ in
            .html("<!doctype html><html><head><title>Private Page</title></head><body><p>Not for agents.</p></body></html>")
        }
        fixtureServer.registerRoute("/ctx/marked") { _ in
            .html("<!doctype html><html><head><title>Marked Agent Tab</title></head><body><p>An agent's tab.</p></body></html>")
        }
        fixtureServer.registerRoute("/ctx/page") { _ in .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Context Page</title></head><body>
            <h1>Lantern report</h1>
            <p>Readable words about the quartz lantern, number 4821. The lantern was found on the third shelf.</p>
            <form><label>Name <input id="name" type="text"></label><label>Password <input id="pw" type="password"></label></form>
            </body></html>
            """) }
    }

    /// Rows of `tool` in the real audit log (waits for the store's write queue).
    private func userContextAuditRows(_ tool: AgentTool, atLeast count: Int = 1) async -> [AgentAuditEntry] {
        var rows: [AgentAuditEntry] = []
        _ = await waitUntilAsync(timeout: 5) {
            rows = await AgentServices.shared.audit?.auditEntries(profileID: nil, before: nil, limit: 500) ?? []
            return rows.filter { $0.tool == tool }.count >= count
        }
        return rows.filter { $0.tool == tool }
    }

    private var grantPresenter: AgentGrantPresenter? { AgentSafety.shared?.presenter }

    // MARK: browser

    /// browser lists the front tab (address with its query, no fragment or password), the selection, the window's
    /// other tabs (no query), and never a private window's tab or a tab an agent controls; a selection inside a field
    /// is never read. One audit row per call with counts only.
    func testUserContextBrowserListsTheUsersTabsAndSelection() async throws {
        registerUserContextPages()
        try await startAgents()
        try await grantFixtureOrigin()  // the agent's own navigate below asks nothing
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        let window = try browser

        // An agent's tab (real: the session opens it through navigate) and a user-window tab an agent controls.
        let navigate = try required(await client.call("navigate", ["url": fixtureURL("/ctx/marked?agent=1").absoluteString]))
        XCTAssertFalse(navigate.isToolError, navigate.resultText)
        let sessionID = try XCTUnwrap(AgentMCPServer.liveServers.first?.session?.id)
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions[sessionID])
        let markedHandle = try await openTabAndWait(fixtureURL("/ctx/marked?user=1"))
        let marked = try XCTUnwrap(markedHandle as? WebKitTab)
        marked.state.agentControl = session.controlState
        defer { marked.state.agentControl = nil }

        _ = try await openTabAndWait(fixtureURL("/ctx/other?token=abc#frag"))
        let front = try await openTabAndWait(URL(string: fixtureURL("/ctx/front?q=kettle").absoluteString + "#top")!)
        XCTAssertEqual(window.selectedTabID, front.id, "the front page is the selected tab")

        // A private window with its own page: never listed.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let privateTab = incognito.openTab(url: fixtureURL("/ctx/private"))
        _ = await waitForLoad(of: privateTab, title: "Private Page")

        // Select a sentence on the front page (page world: the selection is the document's).
        let webView = try webView(of: front)
        _ = try await evaluateJavaScript("window.getSelection().selectAllChildren(document.getElementById('pick')); 0", in: webView)

        // (Review) The selection only once the user let the agent read their page on that site.
        let ungranted = try required(await client.call("browser"))
        XCTAssertFalse(ungranted.resultText.contains("Picked sentence about the copper kettle."), ungranted.resultText)
        XCTAssertTrue(ungranted.resultText.contains("Call page to ask"), ungranted.resultText)
        let frontOrigin = try XCTUnwrap(AgentOrigin.string(of: fixtureURL("/ctx/front")))
        try XCTUnwrap(AgentSafety.shared).grants.add(origin: AgentOrigin.pageKey(frontOrigin, profileID: try browser.currentSpace.profileID), level: .read, scope: .session, session: session)
        let first = try required(await client.call("browser"))
        XCTAssertFalse(first.isToolError, first.resultText)
        let text = first.resultText
        XCTAssertTrue(text.hasPrefix("browser:\n<untrusted nonce="), "the whole answer is page-made, fenced: \(text)")
        XCTAssertTrue(text.contains("Tab in front: “Front Page” — \(fixtureURL("/ctx/front").absoluteString)"), text)
        XCTAssertFalse(text.contains("q=kettle"), "the front tab loses its query too (it can carry tokens)")
        XCTAssertFalse(text.contains("#top"), "no fragment")
        XCTAssertTrue(text.contains("Picked sentence about the copper kettle."), text)
        XCTAssertTrue(text.contains("Other Page — \(fixtureURL("/ctx/other").absoluteString)"), text)
        XCTAssertFalse(text.contains("token=abc"), "other tabs lose their query")
        XCTAssertFalse(text.contains("frag"))
        XCTAssertFalse(text.contains("Private Page"), "a private window is never read")
        XCTAssertFalse(text.contains("/ctx/private"))
        XCTAssertFalse(text.contains("Marked Agent Tab"), "tabs an agent controls are not the user's")
        XCTAssertFalse(text.contains("/ctx/marked"))

        // A selection while the focus is in a field (it could be a typed password) is never read.
        _ = try await evaluateJavaScript("""
            const f = document.getElementById('field'); f.value = 'hunter2field'; f.focus(); f.select(); 0
            """, in: webView)
        let second = try required(await client.call("browser"))
        XCTAssertFalse(second.isToolError, second.resultText)
        XCTAssertTrue(second.resultText.contains("Nothing is selected on it."), second.resultText)
        XCTAssertFalse(second.resultText.contains("hunter2field"))

        // The command line has the same tool.
        allowAlways(cliClientID, name: "Aere Browser Dev (aere command line)")
        let cli = try await runCLI(["browser"])
        XCTAssertEqual(cli.code, 0, cli.stderr)
        XCTAssertTrue(cli.stdout.contains("Tab in front: “Front Page”"), cli.stdout)

        // Audit: one row per call, counts only.
        let rows = await userContextAuditRows(.browser, atLeast: 3)
        XCTAssertGreaterThanOrEqual(rows.count, 3)
        for row in rows {
            XCTAssertTrue(row.action.hasPrefix("browser front=web tabs="), row.action)
            XCTAssertEqual(row.decision, "allowed")
            XCTAssertFalse(row.action.contains("kettle") || row.action.contains("Other Page") || row.action.contains("hunter2"), row.action)
        }
        XCTAssertTrue(rows.contains { $0.action.contains("selection=\("Picked sentence about the copper kettle.".utf8.count) B") },
                      rows.map(\.action).joined(separator: " | "))
        XCTAssertEqual(grantPresenter?.shownCount ?? 0, 0, "browser asks nothing")
    }

    // MARK: page

    /// page asks the grant card in the user's window; a real click on Deny refuses, a real click on Allow returns the
    /// page's text (never a form value), the next call doesn't ask again; audit rows hold the address and byte count,
    /// never the text. An agent's tab in front is refused.
    func testUserContextPageAsksTheCardAndNeverReadsFields() async throws {
        registerUserContextPages()
        try await startAgents()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        let window = try browser
        let tab = try await openTabAndWait(fixtureURL("/ctx/page"))
        let webView = try webView(of: tab)
        _ = try await evaluateJavaScript("""
            document.getElementById('pw').value = 'hunter2secret'; document.getElementById('name').value = 'formvalue-typed'; 0
            """, in: webView)
        let presenter = try XCTUnwrap(grantPresenter)

        // Deny.
        var id = client.send("tools/call", ["name": "page", "arguments": [String: Any]()])
        _ = await waitUntil(timeout: 10) { presenter.shownCard != nil }
        let card = try XCTUnwrap(presenter.shownCard, "the read card asks")
        XCTAssertEqual(card.question, .userPage(origin: originA), "its own read-only question, not the site's open card")
        XCTAssertTrue(card.window === window.window, "the card is in the user's window, where they are looking")
        try await pressGrantCard("aere.agentGrant.deny")
        let denied = try required(await client.response(id, timeout: 15)?["result"] as? [String: Any])
        XCTAssertTrue(denied.isToolError, denied.resultText)
        XCTAssertTrue(denied.resultText.hasPrefix("notGranted:"), denied.resultText)
        XCTAssertFalse(denied.resultText.contains("quartz"))

        // Allow.
        id = client.send("tools/call", ["name": "page", "arguments": [String: Any]()])
        try await pressGrantCard("aere.agentGrant.allow")
        let allowed = try required(await client.response(id, timeout: 15)?["result"] as? [String: Any])
        XCTAssertFalse(allowed.isToolError, allowed.resultText)
        XCTAssertTrue(allowed.resultText.hasPrefix("page:\n<untrusted nonce="), allowed.resultText)
        XCTAssertTrue(allowed.resultText.contains("“Context Page” — \(fixtureURL("/ctx/page").absoluteString)"), allowed.resultText)
        XCTAssertTrue(allowed.resultText.contains("quartz lantern, number 4821"), allowed.resultText)
        XCTAssertFalse(allowed.resultText.contains("hunter2secret"), "a password field's value never appears")
        XCTAssertFalse(allowed.resultText.contains("formvalue-typed"), "nor any form value")
        let shown = presenter.shownCount

        // Allowed for the session: no card again.
        let again = try required(await client.call("page"))
        XCTAssertFalse(again.isToolError, again.resultText)
        XCTAssertEqual(presenter.shownCount, shown, "Allow covers the rest of the session")
        // ...and only for reading the user's page: the agent's own tabs on that site still ask, and nothing acts.
        let safety = try XCTUnwrap(AgentSafety.shared)
        let liveSession = try XCTUnwrap(AgentSessionManager.shared.sessions[try XCTUnwrap(AgentMCPServer.liveServers.first?.session?.id)])
        XCTAssertNil(safety.grants.heldLevel(origin: originA, session: liveSession), "no grant for the site itself")
        XCTAssertEqual(safety.grants.heldLevel(origin: AgentOrigin.pageKey(originA, profileID: window.currentSpace.profileID),
                                               session: liveSession), .read)
        // (Review) Keyed by the profile read: the same site's page in another profile still asks.
        XCTAssertNil(safety.grants.heldLevel(origin: AgentOrigin.pageKey(originA, profileID: UUID()), session: liveSession),
                     "another profile's page on the same site is not covered")
        XCTAssertFalse(safety.maySeeUserSelection(origin: originA, profileID: UUID(), session: liveSession))
        XCTAssertTrue(safety.maySeeUserSelection(origin: originA, profileID: window.currentSpace.profileID, session: liveSession))

        // An agent's tab in front is not the user's page.
        let sessionID = try XCTUnwrap(AgentMCPServer.liveServers.first?.session?.id)
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions[sessionID])
        let agentTab = try XCTUnwrap(tab as? WebKitTab)
        agentTab.state.agentControl = session.controlState
        let refused = try required(await client.call("page"))
        agentTab.state.agentControl = nil
        XCTAssertTrue(refused.isToolError, refused.resultText)
        XCTAssertTrue(refused.resultText.hasPrefix("blocked:"), refused.resultText)

        // Audit: the card's answers, the reads with the address and size, never the text.
        let rows = await userContextAuditRows(.page, atLeast: 5)
        let actions = rows.map(\.action)
        XCTAssertTrue(rows.contains { $0.action == "card page \(originA)" && $0.decision == "asked:deny" }, actions.joined(separator: " | "))
        XCTAssertTrue(rows.contains { $0.action == "card page \(originA)" && $0.decision.hasPrefix("asked:") && $0.decision != "asked:deny" },
                      actions.joined(separator: " | "))
        XCTAssertTrue(rows.contains { $0.action.hasPrefix("page \(originA)/ctx/page text=") && $0.decision == "allowed" },
                      actions.joined(separator: " | "))
        XCTAssertTrue(rows.contains { $0.decision.hasPrefix("denied:notGranted") }, actions.joined(separator: " | "))
        for row in rows {
            XCTAssertFalse(row.action.contains("quartz") || row.action.contains("hunter2") || row.action.contains("Lantern"), row.action)
        }
    }

    // MARK: history

    /// history asks its own card ("… wants to search your history"); Deny says the user declined; Always allow returns
    /// the matching visits (cleaned addresses, last visit), is stored under the reserved key, shows as "Your history"
    /// in Settings ▸ Agents ▸ Sites and asks nothing next time (the command line too). Audit rows carry the query's
    /// length and the number of results, never the words.
    func testUserContextHistoryAsksItsOwnCard() async throws {
        try await startAgents()
        allowAlways("claude code", name: "Claude Code")
        let client = try mcpClient()
        _ = await client.initialize()
        let window = try browser
        let store = try XCTUnwrap(window.workspace.store)
        let profileID = window.currentSpace.profileID
        let zebra = URL(string: "https://user:pw@zebra-notes.example/a?q=secret#x")!
        let other = URL(string: "https://unrelated.example/garden")!
        store.recordVisit(profileID: profileID, url: zebra, title: "Zebra field notes")
        store.recordVisit(profileID: profileID, url: other, title: "Garden diary")
        let recorded = await waitUntilAsync(timeout: 5) {
            await store.historyEntries(profileID: profileID, text: "zebra", limit: 5).contains { $0.title == "Zebra field notes" }
        }
        XCTAssertTrue(recorded, "the visit is in the user's history")
        let presenter = try XCTUnwrap(grantPresenter)

        // Deny.
        var id = client.send("tools/call", ["name": "history", "arguments": ["query": "zebra"]])
        _ = await waitUntil(timeout: 10) { presenter.shownCard != nil }
        let card = try XCTUnwrap(presenter.shownCard, "the history card asks")
        XCTAssertEqual(card.question, .history)
        XCTAssertEqual(card.accessibilityValue() as? String, "Claude Code wants to search your history")
        XCTAssertTrue(card.window === window.window, "in the user's window")
        try await pressGrantCard("aere.agentGrant.deny")
        let denied = try required(await client.response(id, timeout: 15)?["result"] as? [String: Any])
        XCTAssertTrue(denied.isToolError, denied.resultText)
        XCTAssertTrue(denied.resultText.hasPrefix("notGranted: The user declined to let you search their history."), denied.resultText)
        XCTAssertFalse(denied.resultText.contains("Zebra"))

        // Always allow.
        id = client.send("tools/call", ["name": "history", "arguments": ["query": "zebra", "limit": 5]])
        try await pressGrantCard("aere.agentGrant.always")
        let allowed = try required(await client.response(id, timeout: 15)?["result"] as? [String: Any])
        XCTAssertFalse(allowed.isToolError, allowed.resultText)
        let text = allowed.resultText
        XCTAssertTrue(text.hasPrefix("history:\n<untrusted nonce="), text)
        XCTAssertTrue(text.contains("1 visit matching the words, latest first:"), text)
        XCTAssertTrue(text.contains("- Zebra field notes — https://zebra-notes.example/a (last visit "), text)
        XCTAssertFalse(text.contains("q=secret") || text.contains("#x") || text.contains("user:pw"), "cleaned addresses")
        XCTAssertFalse(text.contains("Garden diary"), "only matching visits")
        let shown = presenter.shownCount

        // Stored under the reserved key, read only; Settings shows it readably.
        let editor = try XCTUnwrap(AgentServices.shared.grantEditor)
        let stored = await editor.storedGrants(profileID: nil)
        let historyGrant = try XCTUnwrap(stored.first { AgentOrigin.isHistoryKey($0.origin) }, "Always allow is remembered")
        // (Review) Keyed by the profile whose history was searched: another profile's history still asks.
        XCTAssertEqual(historyGrant.origin, AgentOrigin.historyKey(profileID: profileID))
        XCTAssertFalse(stored.contains { $0.origin == AgentOrigin.historyKey(profileID: UUID()) || $0.origin == AgentOrigin.history })
        XCTAssertEqual(AgentOrigin.display(historyGrant.origin), "Your history")
        XCTAssertEqual(historyGrant.level, .read)
        XCTAssertEqual(AgentOrigin.display(AgentOrigin.history), "Your history")
        XCTAssertNil(AgentOrigin.normalized(AgentOrigin.history), "never a web origin")
        // An expiry edit from Settings keeps the key as it is.
        var edited = historyGrant
        edited.expiresAt = Date().addingTimeInterval(86_400)
        edited.level = .act
        try await editor.setStoredGrant(edited)
        let afterEdit = await editor.storedGrants(profileID: nil).first { $0.origin == historyGrant.origin }
        XCTAssertEqual(afterEdit?.level, .read, "history is only ever read")
        XCTAssertNotNil(afterEdit?.expiresAt)
        try await assertSitesListShowsYourHistory()

        // Asks nothing next time; the empty search says so plainly; the command line uses the stored grant too.
        let none = try required(await client.call("history", ["query": "nothing-like-this-anywhere"]))
        XCTAssertFalse(none.isToolError, none.resultText)
        XCTAssertTrue(none.resultText.contains("No visits match those words."), none.resultText)
        XCTAssertEqual(presenter.shownCount, shown, "Always allow: no card")
        allowAlways(cliClientID, name: "Aere Browser Dev (aere command line)")
        let cli = try await runCLI(["history", "zebra", "--limit", "5"])
        XCTAssertEqual(cli.code, 0, cli.stderr)
        XCTAssertTrue(cli.stdout.contains("Zebra field notes"), cli.stdout)
        let usage = try await runCLI(["history", "--limit", "none"])
        XCTAssertEqual(usage.code, 64, usage.stderr + usage.stdout)

        // Audit: the card, the searches with the query's length and result count, never the words.
        let rows = await userContextAuditRows(.history, atLeast: 4)
        let actions = rows.map(\.action)
        XCTAssertTrue(rows.contains { $0.action == "card history" && $0.decision == "asked:deny" }, actions.joined(separator: " | "))
        XCTAssertTrue(rows.contains { $0.action == "card history" && $0.grantScope == .folder }, actions.joined(separator: " | "))
        XCTAssertTrue(rows.contains { $0.action.hasPrefix("history query len=5 results=1 (") && $0.decision == "allowed" },
                      actions.joined(separator: " | "))
        for row in rows {
            XCTAssertFalse(row.action.lowercased().contains("zebra") || row.action.contains("Garden"), row.action)
        }
    }

    /// Settings ▸ Agents ▸ Sites (the real page and the real grant editor) lists the history grant as "Your history",
    /// without a Read / Read and act menu.
    private func assertSitesListShowsYourHistory() async throws {
        AereSettings.shared.setSelectedSettingsTab("agents")
        AereSettings.shared.defaults.set(true, forKey: AgentsSettingsPageView.showAdvancedKey)
        defer { AereSettings.shared.defaults.removeObject(forKey: AgentsSettingsPageView.showAdvancedKey) }
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.size(for: "agents")))
        let settings = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        settings.animationBehavior = .none
        settings.contentView = view
        settings.orderBack(nil)
        defer { settings.orderOut(nil); settings.contentView = nil }
        view.layoutSubtreeIfNeeded()
        var row: NSView?
        _ = await waitUntil(timeout: 5) {
            row = (0..<20).lazy.compactMap { self.driver.findView(identifier: "aere.settings.agents.grant.\($0)", in: settings) }
                .first { ($0.accessibilityValue() as? String) == "Your history" }
            return row != nil
        }
        let found = try XCTUnwrap(row, "the Sites list shows the history grant as \"Your history\"")
        let index = try XCTUnwrap(found.identifier?.rawValue.split(separator: ".").last)
        let level = driver.findView(identifier: "aere.settings.agents.grantLevel.\(index)", in: settings)
        XCTAssertTrue(level?.isHiddenOrHasHiddenAncestor ?? true, "no Read / Read and act menu for history")
        XCTAssertFalse(found.accessibilityValue() as? String == AgentOrigin.history, "never the raw key")
    }
}
