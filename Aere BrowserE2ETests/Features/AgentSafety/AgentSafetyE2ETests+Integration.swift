@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 QA) The two halves of Agents/Sessions together: the REAL `AgentSessionManager` / `AgentSession` with the REAL
/// `AgentSafety` (no fake checker), a driver that describes refs from the real DOM, real WebKit loads, real clicks on
/// the guarded grant card.
extension AgentSafetyE2ETests {
    // MARK: Helpers

    /// Real sessions + real safety + the DOM-describing fake driver, Agents on, a short card guard.
    func realRig(guardDelay: TimeInterval = 0.05) -> FakeAgentDriver {
        registerSafetyRoutes()
        registerIntegrationRoutes()
        AgentSessionManager.resetForTests()
        AgentSafety.resetForTests()
        let fake = FakeAgentDriver()
        let savedDriver = AgentServices.shared.driver
        AgentServices.shared.driver = fake
        addTeardownBlock { @MainActor in
            AgentServices.shared.driver = savedDriver
            AgentSafety.leaseSeconds = 30
            AgentSafety.resetForTests()
        }
        AereSettings.shared.setAgentsEnabled(true)
        AgentGrantCardView.answerGuardDelay = guardDelay
        return fake
    }

    func registerIntegrationRoutes() {
        let b = originB
        fixtureServer.registerRoute("/agents/form") { _ in
            .html("""
            <!doctype html><html><head><title>Agent Form</title></head><body>
            <input data-ref="u1" type="text" autocomplete="username">
            <input data-ref="t2" type="text">
            <input data-ref="p1" type="password">
            <input data-ref="cc1" autocomplete="cc-number">
            <input data-ref="otp1" autocomplete="one-time-code">
            <button data-ref="b1" style="width:120px;height:40px" onclick="document.title='clicked'">go</button>
            <a id="pop" target="_blank" href="/agents/other">pop</a>
            <a id="popB" target="_blank" href="\(b)/safety/other">popB</a>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/agents/spam") { _ in
            var script = ""
            for index in 0..<50 { script += "setTimeout(function(){ location.href='\(b)/safety/other?n=\(index)'; }, \(index * 4));\n" }
            return .html("<!doctype html><html><head><title>Agent Spam</title></head><body><script>\(script)</script></body></html>")
        }
        let c = originC
        fixtureServer.registerRoute("/agents/hop1") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found", headers: ["Location": "\(b)/agents/hop2"], body: Data())
        }
        fixtureServer.registerRoute("/agents/hop2") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found", headers: ["Location": "\(c)/agents/final"], body: Data())
        }
        fixtureServer.registerRoute("/agents/final") { _ in .html("<!doctype html><title>Final</title>final") }
    }

    func navigateTask(_ session: AgentSession, _ url: String, tab: AgentTabID? = nil, newTab: Bool = true)
        -> Task<AgentActionReply, Error> {
        Task { @MainActor in try await session.navigate(url, tab: tab, newTab: newTab) }
    }

    func performTask(_ session: AgentSession, _ step: AgentStep) -> Task<AgentToolResult, Error> {
        Task { @MainActor in try await session.perform(step) }
    }

    func expectFailure<T>(_ task: Task<T, Error>, _ code: AgentError.Code, file: StaticString = #filePath,
                          line: UInt = #line) async {
        do {
            _ = try await task.value
            XCTFail("expected \(code)", file: file, line: line)
        } catch let error as AgentError {
            XCTAssertEqual(error.code, code, "\(error)", file: file, line: line)
        } catch {
            XCTFail("expected AgentError \(code), got \(error)", file: file, line: line)
        }
    }

    func agentStep(_ tool: AgentTool, ref: String? = nil, text: String? = nil) -> AgentStep {
        var step = AgentStep(tool: tool)
        step.ref = ref.map { AgentRef(rawValue: $0) }
        step.text = text
        return step
    }

    /// Grants without a card, for setting a test up (the same call the card's answer makes).
    func grantDirectly(_ origin: String, _ level: AgentGrantLevel, scope: AgentGrantScope = .session, to session: AgentSession) {
        safety.grants.add(origin: origin, level: level, scope: scope, session: session)
    }

    /// Opens a granted agent tab on A's `/agents/form`.
    func formTab(_ session: AgentSession, level: AgentGrantLevel = .act) async throws -> WebKitTab {
        grantDirectly(originA, level, to: session)
        let tab = try await navigateAgent(session, "/agents/form")
        _ = await waitUntil(timeout: 8) { tab.state.title == "Agent Form" }
        return tab
    }

    // MARK: Tests

    /// navigate to an ungranted origin shows the card, a real press on Read lets it load, the marks are up; a click on a
    /// read-only grant asks for act in the window the person has in front (and goes along to the tab's own); typing into a password field is refused and audited; typed
    /// text is nowhere in the database; every row carries the session id and the agent name.
    func testRealPathCardReadThenActThenPasswordRefused() async throws {
        let fake = realRig()
        let session = try await openAgentSession("Claude Code")
        let nav = navigateTask(session, fixtureURL("/agents/form").absoluteString)
        let first = try await waitForCard()
        XCTAssertEqual(first.question, .open(origin: originA))
        XCTAssertEqual(first.agentName, "Claude Code")
        try await answerCard("aere.agentGrant.read", scope: "session")
        let reply = try await nav.value
        XCTAssertEqual(reply.navigated, true)
        let tab = try XCTUnwrap(session.liveTabs.last)
        _ = await waitUntil(timeout: 8) { tab.state.title == "Agent Form" }
        XCTAssertEqual(tab.state.title, "Agent Form")
        let window = try agentWindow()
        let marked = await waitUntil(timeout: 4) {
            ["aere.agentRing.row", "aere.agentRing.card", "aere.agentChip"].allSatisfy {
                !self.slotViews($0, in: window).isEmpty
            }
        }
        XCTAssertTrue(marked, "row, card, chip and pill are marked")

        // Read works on the read grant; a click needs act. (2026-12-23) The agent window is behind the person's, so the card
        // is in the person's window; it goes along when they bring the tab in front.
        guard case .snapshot = try await session.perform(agentStep(.read)) else { return XCTFail("a snapshot") }
        let click = performTask(session, agentStep(.click, ref: "b1"))
        let actCard = try await waitForCard()
        XCTAssertEqual(actCard.question, .act(origin: originA))
        let personsWindow = try browser.window
        XCTAssertTrue(actCard.window === personsWindow, "the act card is drawn in the person's window")
        let guardBefore = AgentGrantCardView.answerGuardDelay
        AgentGrantCardView.answerGuardDelay = 60
        AereAppController.shared.frontBrowserForTests = agentWindowController
        safety.presenter.placeAgain()
        XCTAssertTrue(actCard.window === window && safety.presenter.shownCard === actCard, "it goes along when the agent window is in front")
        XCTAssertFalse(actCard.isGuardOver, "its buttons wait again where it came up")
        AgentGrantCardView.answerGuardDelay = guardBefore
        AereAppController.shared.frontBrowserForTests = nil
        safety.presenter.placeAgain()
        XCTAssertTrue(actCard.window === personsWindow, "and back")
        // The window it is in closes: the question stays, in another one.
        let extra = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        AereAppController.shared.frontBrowserForTests = extra
        safety.presenter.placeAgain()
        XCTAssertTrue(actCard.window === extra.window)
        extra.window?.close()
        AereAppController.shared.frontBrowserForTests = nil
        XCTAssertTrue(actCard.window === personsWindow && safety.presenter.shownCard === actCard, "the card outlives its window")
        try await answerCard("aere.agentGrant.act", scope: "task")
        _ = try await click.value
        let clicked = await waitUntil(timeout: 3) { tab.state.title == "clicked" }
        XCTAssertTrue(clicked, "the click reached the page: \(tab.state.title)")

        // Password / card / code fields: refused, audited, nothing typed.
        let secret = "Hunter2-secret-\(UUID().uuidString.prefix(6))"
        for ref in ["p1", "cc1", "otp1"] {
            await expectAgentError(.blocked) { _ = try await session.perform(self.agentStep(.type, ref: ref, text: secret)) }
        }
        _ = try await session.perform(agentStep(.type, ref: "u1", text: secret))
        XCTAssertEqual(fake.typedTexts, [secret], "only the ordinary field was typed into")
        let rows = await auditRows(session: nil)
        XCTAssertFalse(rows.isEmpty)
        XCTAssertTrue(rows.allSatisfy { $0.sessionID == session.id && $0.agent == "Claude Code" }, "\(rows.map(\.sessionID))")
        XCTAssertGreaterThanOrEqual(rows.filter { $0.decision.hasPrefix("denied:blocked") && $0.action.hasPrefix("type p1") }.count, 1)
        XCTAssertTrue(rows.contains { $0.action == "type u1 len=\(secret.count) field=text" && $0.decision == "allowed" })
        XCTAssertTrue(rows.contains { $0.decision == "asked:read" && $0.action.hasPrefix("card open") })
        XCTAssertTrue(rows.contains { $0.decision == "asked:act" && $0.action.hasPrefix("card act") })
        let raw = try await rawAuditText()
        XCTAssertFalse(raw.contains(secret), "typed text is nowhere in the database")
        XCTAssertFalse(raw.contains("Hunter2"))
    }

    /// (2026-12-23) A page that asks while its agent does nothing asks in its own window, not over the person's; the agent's
    /// question goes before it, and the page's comes back after.
    func testAPagesOwnQuestionStaysWithItsTabAndWaitsForTheAgents() async throws {
        _ = realRig()
        let grace = AgentAttentionCall.afterCall
        AgentAttentionCall.afterCall = 0
        defer { AgentAttentionCall.afterCall = grace }
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .read)
        let webView = try XCTUnwrap(tab.webView)
        _ = try await webView.evaluateJavaScript("setTimeout(function () { location.href = '\(urlB("/safety/other").absoluteString)' }, 0); 0")
        let pages = try await waitForCard()
        XCTAssertEqual(pages.question, .open(origin: originB))
        XCTAssertTrue(pages.window === (try agentWindow()), "a page's own question stays with its tab")

        // The agent works in another tab: this page still doesn't ask in its name.
        _ = try await formTab(session, level: .read)
        XCTAssertTrue(pages.window === (try agentWindow()))
        let click = performTask(session, agentStep(.click, ref: "b1"))
        let agents = try await waitForCardChange(from: pages)
        XCTAssertEqual(agents.question, .act(origin: originA))
        XCTAssertTrue(agents.window === (try browser.window), "the agent's is where the person looks, and first")
        try await answerCard("aere.agentGrant.deny")
        await expectFailure(click, .notGranted)
        let back = try await waitForCardChange(from: agents)
        XCTAssertEqual(back.question, .open(origin: originB), "the page's question comes back")
        XCTAssertTrue(back.window === (try agentWindow()))

        // A call works on that tab: its page's question comes to the person too.
        var read = agentStep(.read)
        read.tab = AgentTabID(tab.id)
        let reading = performTask(session, read)
        let moved = await waitUntil(timeout: 5) { back.window === (try? self.browser.window) }
        XCTAssertTrue(moved && safety.presenter.shownCard === back)
        _ = await reading.result

        // What the call itself needs still goes first, also over that one.
        var press = agentStep(.click, ref: "b1")
        press.tab = AgentTabID(tab.id)
        let pressing = performTask(session, press)
        let own = try await waitForCardChange(from: back)
        XCTAssertEqual(own.question, .act(origin: originA))
        try await answerCard("aere.agentGrant.deny")
        await expectFailure(pressing, .notGranted)
        let again = try await waitForCardChange(from: own)
        XCTAssertEqual(again.question, .open(origin: originB))
        safety.presenter.cancelAll()
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)
    }

    /// A pop-up from the session's page (a granted destination) joins `tabs()`; an ungranted one doesn't open.
    func testPopupJoinsTheSessionsTabs() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .read)
        let before = try await session.tabs().count
        XCTAssertEqual(before, 1)
        let denied = try await clickElement("#popB", in: try XCTUnwrap(tab.webView))
        XCTAssertTrue(denied)
        try await settle()
        let still = try await session.tabs().count
        XCTAssertEqual(still, 1, "an ungranted pop-up doesn't open and can't ask")
        let ok = try await clickElement("#pop", in: try XCTUnwrap(tab.webView))
        XCTAssertTrue(ok)
        let joined = await waitUntil(timeout: 8) { session.liveTabs.count == 2 }
        XCTAssertTrue(joined)
        let tabs = try await session.tabs()
        XCTAssertEqual(tabs.count, 2)
        XCTAssertEqual(safety.adoptedChildren, 1)
        XCTAssertTrue(tabs.allSatisfy { $0.isAgentControlled })
    }

    /// Stop (⌘.) ends the task: task grants go (session grants stay), the next call is refused as paused.
    func testStopEndsTheTaskAndItsGrants() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .read)
        grantDirectly(originB, .read, scope: .task, to: session)
        XCTAssertNotNil(safety.grants.coverage(origin: originB, needed: .read, session: session))
        let window = try agentWindow()
        XCTAssertTrue(driver.sendKeyEquivalent(characters: ".", modifierFlags: .command, keyCode: 47, in: window))
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session), "task grants end with the task")
        XCTAssertNotNil(safety.grants.coverage(origin: originA, needed: .read, session: session), "session grants stay")
        XCTAssertEqual(tab.state.agentControl?.isPaused, true)
        await expectAgentError(.paused) { _ = try await session.perform(self.agentStep(.read)) }
    }

    /// Stop while a card is up: the card goes and the waiting call returns .paused.
    func testStopWhileACardIsUp() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .read)
        let nav = navigateTask(session, urlB("/safety/other").absoluteString, tab: AgentTabID(tab.id), newTab: false)
        _ = try await waitForCard()
        session.stop()
        let gone = await cardIsGone()
        XCTAssertTrue(gone)
        await expectFailure(nav, .paused)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)
    }

    /// closeSession ends the session's grants and removes every mark; the tab stays open.
    func testCloseSessionEndsGrantsAndUnmarks() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session)
        let window = try agentWindow()
        _ = await waitUntil(timeout: 4) { !self.slotViews("aere.agentRing.card", in: window).isEmpty }
        session.close()
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .read, session: session))
        XCTAssertNil(tab.state.agentControl)
        let gone = await waitUntil(timeout: 4) { self.slotViews("aere.agentRing.card", in: window).isEmpty }
        XCTAssertTrue(gone)
        XCTAssertNotNil(try workspace.items[tab.id])
        await expectAgentError(.noSession) { _ = try await session.perform(self.agentStep(.read)) }
    }

    /// Switching Agents off while a card is up closes every session, window and card; the waiting call ends.
    func testDisablingAgentsClosesEverything() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .read)
        let nav = navigateTask(session, urlB("/safety/other").absoluteString, tab: AgentTabID(tab.id), newTab: false)
        _ = try await waitForCard()
        AereSettings.shared.setAgentsEnabled(false)
        let gone = await cardIsGone()
        XCTAssertTrue(gone)
        do { _ = try await nav.value; XCTFail("the call must fail") } catch {}
        XCTAssertTrue(AgentSessionManager.shared.openSessionIDs.isEmpty)
        XCTAssertEqual(safety.presenter.pendingCount, 0)
        XCTAssertNil(tab.state.agentControl)
    }

    /// (2026-12-22) An address that is a file, not a page, answers as soon as Aere knows (it used to wait out the 30 s):
    /// the download still needs the person's OK and nothing is saved.
    func testNavigatingToAFileAnswersAtOnceAndStillAsks() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session)
        let before = AereAppController.shared.engine.downloads.items.count
        let started = Date()
        do {
            _ = try await session.navigate(fixtureURL("/safety/file.bin").absoluteString, tab: AgentTabID(tab.id), newTab: false)
            XCTFail("a file isn't a page")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .pageError)
            XCTAssertTrue(error.message.contains("is a file (file.bin)"), error.message)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "not the 30 s of a page that never loads")
        XCTAssertEqual(AereAppController.shared.engine.downloads.items.count, before, "nothing saved without an OK")
        XCTAssertEqual(tab.state.title, "Agent Form", "the page stays")
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .download(origin: originA, fileName: "file.bin"))
        try await answerCard("aere.agentGrant.deny")
    }
}
