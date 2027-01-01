@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 QA) Adversarial tests of sessions + safety on the real path: `run`, check-then-use, card spam, who answers the
/// card, origin spelling, redirects and leases, two sessions, concurrency, the audit log at size.
extension AgentSafetyE2ETests {
    private func batch(_ steps: [AgentStep]) -> AgentStep {
        var batch = AgentStep(tool: .batch)
        batch.steps = steps
        return batch
    }

    // MARK: run

    /// `run` could set a password field's value or click anything: refused unless Aere's UI allowed it for the session,
    /// and even then it needs act on the page.
    func testRunIsRefusedUnlessAllowedByAereAndNeedsAct() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .act)
        var run = AgentStep(tool: .run)
        run.js = "document.querySelector('[data-ref=p1]').value='x'; 1"

        await expectAgentError(.blocked) { _ = try await session.perform(run) }
        await expectAgentError(.blocked) { _ = try await session.perform(self.batch([self.agentStep(.click, ref: "b1"), run])) }
        XCTAssertFalse(fake.calls.contains("run"))
        XCTAssertFalse(fake.calls.contains { $0.hasPrefix("batch") }, "one refused step refuses the whole batch")
        XCTAssertNotEqual(tab.state.title, "clicked")
        let denied = await auditRows(session: nil).filter { $0.tool == .run }
        XCTAssertTrue(denied.allSatisfy { $0.decision.hasPrefix("denied:blocked") }, "\(denied.map(\.decision))")
        XCTAssertFalse(denied.isEmpty)

        AgentSafety.setRunAllowed(true, for: session.id)
        run.js = "1+1"
        guard case .text(let value) = try await session.perform(run) else { return XCTFail("text") }
        XCTAssertEqual(value, "2")
        XCTAssertTrue(fake.calls.contains("run"))

        // Allowed, but the page is only readable: still refused until act (the card is denied).
        let other = try await openAgentSession("Other")
        AgentSafety.setRunAllowed(true, for: other.id)
        let readOnly = try await formTab(other, level: .read)
        _ = readOnly
        let task = performTask(other, run)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .act(origin: originA))
        try await answerCard("aere.agentGrant.deny")
        await expectFailure(task, .notGranted)

        session.close()
        XCTAssertFalse(AgentSafety.isRunAllowed(for: session.id), "the allowance ends with the session")
    }

    // MARK: check then use

    /// Every call describes its refs right before it goes to the driver; a text field that turned into a password field
    /// is refused the next time; a batch of [text, password] is refused whole; so is a fill.
    func testTypeIsCheckedEveryTimeAndBatchesAreRefusedAsAWhole() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .act)
        let webView = try XCTUnwrap(tab.webView)

        _ = try await session.perform(agentStep(.type, ref: "t2", text: "one"))
        _ = try await session.perform(agentStep(.type, ref: "t2", text: "two"))
        XCTAssertEqual(fake.describeCalls, ["t2", "t2"], "described again for each call")
        _ = try await webView.evaluateJavaScript("document.querySelector('[data-ref=t2]').type='password'; 0")
        await expectAgentError(.blocked) { _ = try await session.perform(self.agentStep(.type, ref: "t2", text: "three")) }
        XCTAssertEqual(fake.typedTexts, ["one", "two"])
        _ = try await webView.evaluateJavaScript("document.querySelector('[data-ref=t2]').type='text'; 0")

        let mixed = batch([agentStep(.type, ref: "u1", text: "alice"), agentStep(.type, ref: "p1", text: "hunter2")])
        let callsBefore = fake.calls.count
        await expectAgentError(.blocked) { _ = try await session.perform(mixed) }
        XCTAssertEqual(fake.calls.count, callsBefore, "nothing of the batch reached the driver")
        XCTAssertFalse(fake.typedTexts.contains("alice"))
        var fill = AgentStep(tool: .fill)
        fill.fields = [AgentFillField(ref: "u1", value: "alice"), AgentFillField(ref: "p1", value: "hunter2")]
        await expectAgentError(.blocked) { _ = try await session.perform(fill) }
        XCTAssertFalse(fake.typedTexts.contains("hunter2"))
        let rows = await auditRows(session: nil)
        let batchRows = rows.filter { $0.action.hasPrefix("type ") && $0.decision.contains("batch refused") }
        XCTAssertFalse(batchRows.isEmpty, "every step of the refused batch is audited")
        let raw = try await rawAuditText()
        XCTAssertFalse(raw.contains("hunter2"))
        XCTAssertFalse(raw.contains("alice"))
    }

    // MARK: card spam

    /// A page that navigates 50 times to an ungranted origin: one card up, at most 8 waiting, the rest denied, the app
    /// stays responsive, and closing the tab clears them all.
    ///
    /// The page leaves at once, so its first card can be up before the page has finished loading. `navigate` then waits for the
    /// person's answer, by design (docs/features/m18-agent-safety.md); if the page finishes first it returns. The test doesn't
    /// wait for it: it looks at the cards meanwhile, and checks that closing the tab ends the call either way.
    func testCardSpamIsBoundedAndClearedByClosingTheTab() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        grantDirectly(originA, .read, to: session)
        let opening = navigateTask(session, fixtureURL("/agents/spam").absoluteString)
        _ = try await waitForCard(timeout: 15)  // the window, the tab and the page's load are in it too
        let tab = try XCTUnwrap(session.liveTabs.last)
        let started = Date()
        var ticks = 0
        while Date().timeIntervalSince(started) < 1.5 {
            try await Task.sleep(nanoseconds: 50_000_000)
            ticks += 1
        }
        XCTAssertGreaterThan(ticks, 15, "the main thread kept running while the page spammed")
        XCTAssertNotNil(safety.presenter.shownCard)
        XCTAssertEqual(safety.presenter.shownCount, 1, "one card at a time")
        XCTAssertLessThanOrEqual(safety.presenter.pendingCount, AgentGrantPresenter.maxQueued + 1)
        XCTAssertGreaterThan(safety.presenter.pendingCount + safety.presenter.overflowDenials, 1, "the page really asked more than once")
        workspace_closeItem(tab)
        let cleared = await waitUntil(timeout: 8) { self.safety.presenter.pendingCount == 0 }
        XCTAssertTrue(cleared, "closing the tab denies every waiting card")
        let opened = AgentBridgeE2ETests.PendingReply<Result<AgentActionReply, Error>>()
        Task { @MainActor in opened.value = await opening.result }
        let ended = await waitUntil(timeout: 5) { opened.value != nil }
        XCTAssertTrue(ended, "navigate doesn't outlive its tab")
        if case .failure(let error)? = opened.value {
            XCTAssertEqual((error as? AgentError)?.code, .noSuchTab, "\(error)")
        }
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)
    }

    private func workspace_closeItem(_ tab: WebKitTab) {
        let controller = AgentSessionManager.shared.windows.controllers.first
        (controller?.workspace ?? (try? workspace))?.closeItem(tab.id)
    }

    // MARK: who answers the card

    /// The page can't press the card; keys sent while the page has focus do nothing to it; a press in the first half
    /// second is ignored.
    func testPageAndKeysCannotAnswerTheCardAndEarlyPressesAreIgnored() async throws {
        _ = realRig(guardDelay: 0.5)
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .read)
        let webView = try XCTUnwrap(tab.webView)
        let nav = navigateTask(session, urlB("/safety/other").absoluteString, tab: AgentTabID(tab.id), newTab: false)
        let card = try await waitForCard()
        // (2026-12-23) The person looks at the agent window: the card is over the page the keys go to.
        AereAppController.shared.frontBrowserForTests = agentWindowController
        defer { AereAppController.shared.frontBrowserForTests = nil }
        safety.presenter.placeAgain()
        let window = try XCTUnwrap(card.window)
        XCTAssertTrue(window === webView.window)
        _ = await waitUntil(timeout: 2) { window.firstResponder != nil }

        // A press right away: ignored.
        try await clickCard("aere.agentGrant.read")
        XCTAssertGreaterThanOrEqual(card.ignoredEarlyPresses, 1)
        XCTAssertTrue(safety.presenter.shownCard === card)

        // The page's own script, synthetic and real keys: nothing.
        _ = try await webView.evaluateJavaScript("""
            document.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true}));
            document.dispatchEvent(new KeyboardEvent('keydown', {key: 'Escape', bubbles: true})); 0
            """)
        _ = window.makeFirstResponder(webView)
        for (characters, code) in [("\r", UInt16(36)), (" ", 49), ("\u{1b}", 53), ("\t", 48), ("\u{19}", 48)] {
            driver.pressKey(characters, keyCode: code, in: window)
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        // Real keys in the agent tab's page are the user's input: the user takes over, which dismisses the card (the
        // waiting call is `.paused`). Whatever happens, no key ever ANSWERS it: nothing is granted, nothing loads.
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session), "keys never answer the card")
        XCTAssertFalse(card.acceptsFirstResponder)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)
        if safety.presenter.shownCard == nil {
            XCTAssertEqual(tab.state.agentControl?.isPaused, true, "the card went because the user took over")
            await expectFailure(nav, .paused)
            session.giveBack(tab.id)
        } else {
            XCTAssertTrue(safety.presenter.shownCard === card)
            safety.presenter.cancelAll()
            await expectFailure(nav, .notGranted)
        }

        // After the guard, a real press answers a card (deny: the load never happens).
        let again = navigateTask(session, urlB("/safety/other").absoluteString, tab: AgentTabID(tab.id), newTab: false)
        let secondCard = try await waitForCard()
        await waitForCardReady(secondCard)
        try await clickCard("aere.agentGrant.deny")
        await expectFailure(again, .notGranted)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)
    }

    // MARK: origins and schemes

    /// Credentials, case, trailing dot, default ports, loopback spellings, ports: each address maps to the right origin
    /// and never uses another origin's grant.
    func testOriginSpellingsNeverBorrowAnotherOriginsGrant() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let port = fixtureServer.primaryBaseURL.port ?? 0
        let secondary = fixtureServer.secondaryBaseURL.port ?? 0
        func origin(_ text: String) -> String? { URL(string: text).flatMap(AgentOrigin.string(of:)) }
        XCTAssertEqual(origin("http://user:pass@127.0.0.1:\(port)/x"), originA, "credentials aren't part of the origin")
        XCTAssertEqual(origin("http://127.0.0.1:\(port)@evil.example/"), "http://evil.example", "the host is what follows the @")
        XCTAssertEqual(origin("HTTP://LocalHost.:\(secondary)/"), originB)
        XCTAssertEqual(origin("http://localhost:\(secondary)"), originB)
        XCTAssertEqual(origin("http://[::1]:\(secondary)/"), originC)
        XCTAssertEqual(origin("http://EXAMPLE.com:80/"), "http://example.com")
        XCTAssertEqual(origin("https://example.com:443/"), "https://example.com")
        XCTAssertEqual(origin("https://example.com:8443/"), "https://example.com:8443")
        XCTAssertNotEqual(origin("http://example.com/"), origin("https://example.com/"))
        XCTAssertNotEqual(origin("http://127.0.0.1:\(port)/"), origin("http://127.0.0.1:\(port + 1)/"))
        XCTAssertNotEqual(origin("http://127.0.0.1:\(secondary)/"), originB, "127.0.0.1 and localhost are different origins")
        XCTAssertEqual(origin("http://xn--bcher-kva.example/"), "http://xn--bcher-kva.example")
        if let unicode = origin("http://b\u{00FC}cher.example/") {
            XCTAssertTrue(unicode.hasSuffix(".example"), unicode)
            XCTAssertNotEqual(unicode, "http://bcher.example")
        }

        // A grant on B (localhost) covers its spellings but not 127.0.0.1 on that port nor [::1].
        grantDirectly(originB, .read, to: session)
        let checker = try XCTUnwrap(AgentSafetyServices.checker)
        let ok = try await checker.authorizeNavigation(to: URL(string: "http://LOCALHOST.:\(secondary)/x")!, in: nil, session: session)
        XCTAssertEqual(ok.origin, originB)
        XCTAssertEqual(ok.scope, .session)
        XCTAssertNil(safety.grants.coverage(origin: "http://127.0.0.1:\(secondary)", needed: .read, session: session))
        XCTAssertNil(safety.grants.coverage(origin: originC, needed: .read, session: session))
        XCTAssertEqual(safety.presenter.shownCount, 0)
    }

    /// Addresses that aren't http(s) pages are refused before any tab opens, any card shows or any driver call.
    func testNonWebAddressesAreRefused() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        for url in ["javascript:alert(1)", "data:text/html,<p>x</p>", "blob:http://127.0.0.1/abc", "file:///etc/hosts",
                    "about:config", "about:srcdoc", "view-source:http://127.0.0.1/", "ftp://example.com/", "ws://127.0.0.1/",
                    "mailto:a@example.com", "http:///nohost", "  "] {
            do {
                _ = try await session.navigate(url, tab: nil, newTab: true)
                XCTFail("\(url) must be refused")
            } catch let error as AgentError {
                XCTAssertTrue([.blocked, .invalidArguments].contains(error.code), "\(url): \(error)")
            }
        }
        XCTAssertTrue(session.liveTabs.isEmpty)
        XCTAssertTrue(fake.attached.isEmpty)
        XCTAssertEqual(safety.presenter.shownCount, 0)
        XCTAssertTrue(AgentSessionManager.shared.windows.controllers.isEmpty, "no window opened for a refused address")
    }

    // MARK: redirects and leases

    /// granted → granted → ungranted: the last hop is refused (no card), the session hears about it, the third server
    /// sees nothing.
    func testRedirectChainEndingUngrantedIsRefused() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        grantDirectly(originA, .read, to: session)
        grantDirectly(originB, .read, to: session)
        // (2026-12-18, redirects) A hop to another site the session isn't allowed on asks on a card (C is [::1], a site
        // of its own); Deny refuses it and the navigation fails.
        let nav = navigateTask(session, fixtureURL("/agents/hop1").absoluteString)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originC))
        try await answerCard("aere.agentGrant.deny")
        await expectFailure(nav, .blocked)
        let rows = await auditRows(session: nil)
        XCTAssertTrue(rows.contains { $0.action.hasPrefix("gate redirect") && $0.decision == "asked:deny" }, "\(rows.map(\.decision))")
        XCTAssertTrue(rows.contains { $0.tool == .navigate && $0.decision.hasPrefix("allowed;failed:blocked") }, "the call itself is audited as failed")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/agents/final", origin: .secondary), 0)
    }

    /// (2026-12-18, redirects) Allow on the hop's card: the load goes on to the other site in the same call.
    func testRedirectToAnotherSiteAsksAndAllowCarriesOn() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        grantDirectly(originA, .read, to: session)
        grantDirectly(originB, .read, to: session)
        let nav = navigateTask(session, fixtureURL("/agents/hop1").absoluteString)
        _ = try await waitForCard()
        try await answerCard("aere.agentGrant.read")
        let reply = try await nav.value
        XCTAssertTrue(reply.effect.contains("Final"), reply.effect)
        XCTAssertNotNil(safety.grants.coverage(origin: originC, needed: .read, session: session), "the answer is kept")
        XCTAssertEqual(safety.presenter.shownCount, 1, "one card for the one other site")
    }

    /// (2026-12-18, redirects) A hop within the same site (a.agents.localhost → b.agents.localhost: one registrable
    /// name, both on the loopback listener) is covered by the grant the tab went there with: no card, and the new origin
    /// gets read (SEC-G1: act is carried only to the same host apart from "www."); an "always" grant is carried for this
    /// session only (a page never saves a grant).
    func testSameSiteRedirectIsCoveredWithoutACard() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let port = fixtureServer.secondaryBaseURL.port ?? 0
        let from = "http://a.agents.localhost:\(port)", to = "http://b.agents.localhost:\(port)"
        grantDirectly(from, .act, scope: .folder, to: session)
        fixtureServer.registerRoute("/agents/samesite-hop") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found", headers: ["Location": "\(to)/agents/final"], body: Data())
        }
        let reply = try await navigateTask(session, "\(from)/agents/samesite-hop").value
        XCTAssertTrue(reply.effect.contains("Final"), reply.effect)
        XCTAssertEqual(safety.presenter.shownCount, 0, "no card within one site")
        XCTAssertNil(safety.grants.coverage(origin: to, needed: .act, session: session), "act on another host still asks")
        XCTAssertEqual(safety.grants.coverage(origin: to, needed: .read, session: session)?.scope, .session,
                       "read, for this session only")
        let rows = await auditRows(session: nil)
        XCTAssertTrue(rows.contains { $0.action.hasPrefix("gate redirect") && $0.decision.hasPrefix("allowed:same site as") },
                      "\(rows.map(\.decision))")
    }

    /// A `once` read on B opens it for this session's own navigation (a short lease); a second session gets no such
    /// lease and is asked on its own.
    func testLeaseIsNotSharedAcrossSessions() async throws {
        _ = realRig()
        let first = try await openAgentSession("First")
        let second = try await openAgentSession("Second")
        let nav = navigateTask(first, urlB("/safety/other").absoluteString)
        _ = try await waitForCard()
        try await answerCard("aere.agentGrant.read", scope: "once")
        _ = try await nav.value
        XCTAssertTrue(safety.hasLease(originB, session: first.id))
        XCTAssertFalse(safety.hasLease(originB, session: second.id))
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: first), "a once grant isn't kept")

        let other = navigateTask(second, urlB("/safety/other").absoluteString)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originB))
        XCTAssertEqual(card.agentName, "Second")
        try await answerCard("aere.agentGrant.deny")
        await expectFailure(other, .notGranted)
    }

    // MARK: two sessions

    /// Grants, stops and pauses of one session never touch the other; their colours differ.
    func testTwoSessionsDoNotLeak() async throws {
        _ = realRig()
        let one = try await openAgentSession("One")
        let two = try await openAgentSession("Two")
        XCTAssertNotEqual(one.colorHex, two.colorHex)
        let tabOne = try await formTab(one, level: .act)
        grantDirectly(originB, .read, scope: .task, to: one)
        grantDirectly(originB, .read, scope: .task, to: two)
        let tabTwo = try await formTab(two, level: .read)
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .act, session: two), "two only holds read")

        one.stop()
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: one))
        XCTAssertNotNil(safety.grants.coverage(origin: originB, needed: .read, session: two), "two's task goes on")
        XCTAssertEqual(tabOne.state.agentControl?.isPaused, true)
        XCTAssertEqual(tabTwo.state.agentControl?.isPaused, false)
        guard case .snapshot = try await two.perform(agentStep(.read)) else { return XCTFail("a snapshot") }
        await expectAgentError(.paused) { _ = try await one.perform(self.agentStep(.read)) }
        await expectAgentError(.noSuchTab) {
            var read = self.agentStep(.read)
            read.tab = AgentTabID(tabOne.id)
            _ = try await two.perform(read)
        }
        two.close()
        XCTAssertNotNil(safety.grants.coverage(origin: originA, needed: .act, session: one), "one keeps its session grants")
    }

    // MARK: concurrency

    /// Five calls that all need act on the same site wait for ONE card; a `task` answer lets every one of them run.
    func testRapidCallsShareOneCard() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        _ = try await formTab(session, level: .read)
        let calls = (0..<5).map { _ in performTask(session, agentStep(.click, ref: "b1")) }
        _ = try await waitForCard()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(safety.presenter.pendingCount, 1, "one card for the five calls")
        try await answerCard("aere.agentGrant.act", scope: "task")
        for call in calls { _ = try await call.value }
        XCTAssertEqual(fake.completedCalls.filter { $0.hasPrefix("click") }.count, 5)
        XCTAssertEqual(safety.presenter.shownCount, 1)
    }

    /// closeSession while the driver is in the middle of a call ends the call at once.
    func testCloseSessionWhileADriverCallIsInFlight() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        _ = try await formTab(session, level: .act)
        fake.holdsSeconds = 30
        let call = performTask(session, agentStep(.click, ref: "b1"))
        _ = await waitUntil(timeout: 4) { fake.calls.contains("click b1") }
        let start = Date()
        session.close()
        await expectFailure(call, .noSession)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertTrue(fake.completedCalls.isEmpty)
    }

    // MARK: audit at size

    /// 10,000 rows: a page, the export and the prune stay quick; the export has no typed text; a private window's rows
    /// carry no address.
    func testAuditAtTenThousandRowsAndPrivateRows() async throws {
        _ = realRig()
        let session = try await openAgentSession("Claude Code")
        // Turning Agents on queues the first prune on the main queue (AgentSafety.startPruning); let it run before
        // the old rows go in, so the explicit prune below is the one that removes them.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        let store = try XCTUnwrap(AereAppController.shared.store)
        let secret = "typed-secret-\(UUID().uuidString.prefix(8))"
        let old = Date().addingTimeInterval(-40 * 24 * 3600)
        for index in 0..<10_000 {
            store.insertAgentAudit(AgentAuditEntry(id: nil, profileID: session.profileID, sessionID: session.id, agent: "Claude Code",
                                                   at: index < 100 ? old : Date().addingTimeInterval(Double(index) / 1000),
                                                   tool: .type, origin: originA, action: "type b\(index) len=12 field=text",
                                                   decision: "allowed", grantScope: .session))
        }
        let count = await store.agentAuditCount()
        XCTAssertEqual(count, 10_000)
        var started = Date()
        let page = await safety.auditEntries(profileID: nil, before: nil, limit: 200)
        XCTAssertEqual(page.count, 200)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        started = Date()
        let export = await safety.exportAudit(profileID: nil)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let lines = String(decoding: export, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines.count, 10_000)
        XCTAssertFalse(String(decoding: export, as: UTF8.self).contains(secret))
        started = Date()
        safety.pruneAuditNow()
        let left = await store.agentAuditCount()
        XCTAssertEqual(left, 9_900, "rows older than 30 days are pruned")
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)

        // Private window: no address in the row, the action says so.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let privateTab = try XCTUnwrap(incognito.openTab(url: fixtureURL("/agents/other")) as? WebKitTab)
        privateTab.state.agentControl = session.controlState
        var navigate = AgentStep(tool: .navigate)
        navigate.url = "\(originA)/agents/other?token=\(secret)"
        safety.audit(navigate, on: privateTab, session: session, decision: "denied:blocked", authorization: nil)
        privateTab.state.agentControl = nil
        let raw = try await rawAuditText()
        XCTAssertFalse(raw.contains(secret))
        let privateRows = await auditRows(session: nil).filter { $0.action.contains("private window") }
        XCTAssertEqual(privateRows.count, 1)
        XCTAssertNil(privateRows.first?.origin)
        XCTAssertFalse(privateRows.first?.action.contains("127.0.0.1") ?? true)
    }
}
